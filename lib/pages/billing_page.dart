part of '../main.dart';

// ─────────────────────────────────────────────
// 請求・受領管理（統括管理者専用）
// ─────────────────────────────────────────────

int _billingRoundDivide(int numerator, int denominator) {
  if (denominator <= 0) return 0;
  if (numerator >= 0) {
    return (numerator + denominator ~/ 2) ~/ denominator;
  }
  return -((-numerator + denominator ~/ 2) ~/ denominator);
}

int _billingTaxExcludedFromTaxIncludedGross(int grossTotal, int taxRate) {
  return _billingRoundDivide(grossTotal * 100, 100 + taxRate);
}

int _billingTaxFromTaxExcludedSubtotal(int subtotal, int taxRate) {
  return _billingRoundDivide(subtotal * taxRate, 100);
}

int _billingTaxFromTaxIncludedGross(int grossTotal, int taxRate) {
  return grossTotal -
      _billingTaxExcludedFromTaxIncludedGross(grossTotal, taxRate);
}

class BillingPage extends StatefulWidget {
  const BillingPage({super.key});

  @override
  State<BillingPage> createState() => _BillingPageState();
}

// 手入力の宛先で発行した書類の storeId。宛先マスタには登録しない。
const _manualRecipientId = 'manual_recipient';

class _BillingPageState extends State<BillingPage> {
  bool _loading = true;
  // 発注バッチ（明細ライン）の読み込み中フラグ。
  // ページシェル（請求書一覧・フォーム）を先に表示し、重いバッチ読み取りは
  // 背景で行う二段階ローディング用。
  bool _linesLoading = false;
  String? _monthLoadError;
  int _monthLoadGeneration = 0;
  bool _saving = false;
  bool _showBilled = false;
  String? _error;
  String _selectedStoreId = '';
  DateTime _selectedMonth = DateTime(DateTime.now().year, DateTime.now().month);
  final Set<String> _selectedBillingTypes = <String>{'商品', 'テスター', '備品'};
  List<LegacyStore> _orgStores = [];
  // 請求情報が非開示になっている店舗ID。統括管理者からもこの画面上では
  // 店舗選択・請求書一覧・受領書一覧・未請求ライン全てから除外する。
  Set<String> _hiddenStoreIds = <String>{};
  // 店舗側が開示(hidden: false)にしたものの、統括管理者がまだ
  // 「確認して見る」操作を行っていない(superAdminAcknowledged: false)店舗。
  // これらも_hiddenStoreIdsと同様に一覧等からは除外しつつ、専用バナーで
  // 確認操作を促す。
  List<LegacyStore> _pendingAckStores = [];
  final List<_BillingLine> _lines = [];
  final Map<String, List<_BillingLine>> _monthLinesCache = {};
  Set<String> _excludedBillingStoreIds = {};
  final List<_BillingInvoiceSummary> _invoices = [];
  final Set<String> _billedKeys = <String>{};
  final Set<String> _issuedMonthStoreKeys = <String>{};
  final Set<String> _selectedBillingLineKeys = <String>{};
  final Map<String, LegacyItem> _manualItemMastersByCode = {};
  final Map<String, _BillingPrice> _billingPrices = {};
  final Map<String, Map<String, int>> _storePurchaseRates = {};
  final Map<String, _BillingRecipient> _storeRecipients = {};
  final Map<String, _BillingRecipientEntry> _personalRecipients = {};
  _BillingIssuerProfile? _issuerProfile;
  final Map<String, TextEditingController> _priceControllers = {};
  final Map<String, TextEditingController> _purchaseRateControllers = {};
  final TextEditingController _repaymentCurrentController =
      TextEditingController();
  final TextEditingController _repaymentTotalController =
      TextEditingController();
  final TextEditingController _repaymentAmountController =
      TextEditingController();
  final TextEditingController _recipientNameController =
      TextEditingController();
  final TextEditingController _recipientPostalController =
      TextEditingController();
  final TextEditingController _recipientAddress1Controller =
      TextEditingController();
  final TextEditingController _recipientAddress2Controller =
      TextEditingController();
  bool _repaymentEnabled = false;

  // 入り口の2段階選択フロー：①書類種別 → ②発行方法（月次/任意）。
  // 両方nullの間は選択画面を表示し、揃ったら対応するフォームを表示する。
  _BillingPdfKind? _entryDocKind;
  bool? _entryIsMonthly;
  final GlobalKey _invoicesSectionKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final controller in _priceControllers.values) {
      controller.dispose();
    }
    for (final controller in _purchaseRateControllers.values) {
      controller.dispose();
    }
    _repaymentCurrentController.dispose();
    _repaymentTotalController.dispose();
    _repaymentAmountController.dispose();
    _recipientNameController.dispose();
    _recipientPostalController.dispose();
    _recipientAddress1Controller.dispose();
    _recipientAddress2Controller.dispose();
    super.dispose();
  }

  int _toInt(dynamic value) => inventoryIntValue(value);

  bool get _isPersonalBilling => !AppSession.isSuperAdmin;

  Future<void> _load() async {
    if (_isPersonalBilling) {
      await _loadPersonalBilling();
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      // 五感上の開きの速さ優先設計:
      // ①先にマスタ読み取りのFutureだけ起動して待たない（店舗マスタ・商品マスタ等は
      //   まとめて1コレクション1ドキュメントで重い。シェル表示には不要）。
      // ②軽い読み取り（可視性・請求書一覧・単価マスタ）を並列で待って
      //   ページシェルを即表示（_loading=false / _linesLoading=true）。
      // ③最も重い発注バッチ（全日の発注明細配列）を②と並行ではなく
      //   その後で取得し、明細リストだけ後から差し込む。
      // 非開示/確認待ち店舗の除外は取得後のクライアント側フィルタで行う。
      // Firestoreのwhere-not-inは10件までの制約があるため、対象が
      // 11件以上ある場合はクエリ側の絞り込みを諦め、取得後のクライアント側
      // フィルタ(下のexcludedStoreIds.contains(...)チェック)のみに頼る。
      final masterFuture = _loadMasterData();
      final loadResults = await Future.wait<dynamic>([
        AppSession.doc('stores').collection('billing_visibility').get(),
        AppSession.billingInvoices
            .orderBy('createdAt', descending: true)
            .limit(20)
            .get(),
        AppSession.doc('billing_prices').get(),
        // 店舗マスタだけはシェル表示（店舗候補・宛名フォールバック）に必要なため
        // 軽い読み取り側で取得する。商品/テスター/備品マスタは重いので
        // 後続（バッチ読み取りと並行）で待つ。
        AppSession.doc('stores').get(),
        AppSession.billingRecipients
            .where('createdByUid', isEqualTo: AppSession.uid)
            .get(),
        AppSession.billingIssuerProfiles.doc(AppSession.uid).get(),
      ]);
      final billingVisibilitySnap =
          loadResults[0] as QuerySnapshot<Map<String, dynamic>>;
      final hiddenStoreIds = <String>{
        for (final doc in billingVisibilitySnap.docs)
          if (doc.data()['hidden'] == true) doc.id,
      };
      // 店舗側が開示(hidden: false)にしたが、統括管理者がまだ確認操作
      // (superAdminAcknowledged: true への更新)を行っていない店舗。
      // hiddenと同様、確認前はこの画面には一切表示しない。
      final pendingAckStoreIds = <String>{
        for (final doc in billingVisibilitySnap.docs)
          if (doc.data()['hidden'] != true &&
              doc.data()['superAdminAcknowledged'] != true)
            doc.id,
      };
      final excludedStoreIds = <String>{
        ...hiddenStoreIds,
        ...pendingAckStoreIds,
      };
      // whereNotIn + orderBy(createdAt) は複合インデックスが必要になり、
      // 端末によって請求・受領管理ページがエラー停止するため使わない。
      // 一覧は新しい順で軽めに取得し、非開示/確認待ち店舗は取得後に除外する。
      final invoiceSnap = loadResults[1] as QuerySnapshot<Map<String, dynamic>>;
      final priceDoc = loadResults[2] as DocumentSnapshot<Map<String, dynamic>>;
      final storesDoc =
          loadResults[3] as DocumentSnapshot<Map<String, dynamic>>;
      final personalRecipientSnap =
          loadResults[4] as QuerySnapshot<Map<String, dynamic>>;
      final issuerProfileSnap =
          loadResults[5] as DocumentSnapshot<Map<String, dynamic>>;
      // シェル表示用に店舗マスタだけ先行解析する（商品マスタ系は後続）。
      final allParsedStores = _parseStores(
        storesDoc.data() ?? <String, dynamic>{},
      );
      final billedKeys = <String>{};
      final issuedMonthStoreKeys = <String>{};
      final invoices = <_BillingInvoiceSummary>[];
      for (final doc in invoiceSnap.docs) {
        final data = doc.data();
        // 発行者本人には、非開示設定に関わらず自分の発行履歴を常に表示する。
        // createdByUid が保存されていない過去データは従来どおり非開示ルールに従う。
        final entryUid = (data['createdByUid'] ?? '').toString();
        final isOwnEntry = entryUid.isNotEmpty && entryUid == AppSession.uid;
        if (!isOwnEntry &&
            excludedStoreIds.contains((data['storeId'] ?? '').toString())) {
          continue;
        }
        if ((data['status'] ?? '').toString() == 'canceled') continue;
        final rawKeys = data['lineKeys'];
        if (rawKeys is List) {
          billedKeys.addAll(rawKeys.map((e) => e.toString()));
        }
        final summary = _BillingInvoiceSummary.fromDoc(doc.id, data);
        invoices.add(summary);
        if (summary.monthStoreKey.isNotEmpty) {
          issuedMonthStoreKeys.add(summary.monthStoreKey);
        }
      }

      final priceData = priceDoc.data() ?? <String, dynamic>{};
      final billingPrices = <String, _BillingPrice>{};
      final rawEntries = priceData['entries'];
      if (rawEntries is Map) {
        for (final entry in rawEntries.entries) {
          final value = entry.value;
          if (value is! Map) continue;
          final map = Map<String, dynamic>.from(
            value.map((k, v) => MapEntry(k.toString(), v)),
          );
          billingPrices[entry.key.toString()] = _BillingPrice.fromMap(map);
        }
      }
      final storePurchaseRates = <String, Map<String, int>>{};
      final rawStorePurchaseRates = priceData['storePurchaseRates'];
      if (rawStorePurchaseRates is Map) {
        for (final storeEntry in rawStorePurchaseRates.entries) {
          final value = storeEntry.value;
          if (value is! Map) continue;
          storePurchaseRates[storeEntry.key.toString()] = {
            for (final rateEntry in value.entries)
              rateEntry.key.toString(): inventoryIntValue(rateEntry.value),
          };
        }
      }
      final storeRecipients = <String, _BillingRecipient>{};
      final rawRecipients = priceData['storeRecipients'];
      if (rawRecipients is Map) {
        for (final entry in rawRecipients.entries) {
          final value = entry.value;
          if (value is! Map) continue;
          final map = Map<String, dynamic>.from(
            value.map((k, v) => MapEntry(k.toString(), v)),
          );
          storeRecipients[entry.key.toString()] = _BillingRecipient.fromMap(
            map,
          );
        }
      }

      final rawRepayment = priceData['repayment'];
      final repayment = rawRepayment is Map
          ? Map<String, dynamic>.from(
              rawRepayment.map((k, v) => MapEntry(k.toString(), v)),
            )
          : <String, dynamic>{};
      final repaymentEnabled = repayment['enabled'] == true;
      final repaymentCurrent = inventoryIntValue(repayment['current']);
      final repaymentTotal = inventoryIntValue(repayment['total']);
      final repaymentAmount = inventoryIntValue(repayment['monthlyAmount']);
      _repaymentCurrentController.text = repaymentCurrent > 0
          ? repaymentCurrent.toString()
          : '';
      _repaymentTotalController.text = repaymentTotal > 0
          ? repaymentTotal.toString()
          : '';
      _repaymentAmountController.text = repaymentAmount > 0
          ? repaymentAmount.toString()
          : '';

      // 宛先設定・任意作成・編集の店舗候補は店舗マスタ全件から出す。
      // 請求明細・発行済み一覧の表示だけは下の処理で非開示/確認待ち店舗を除外する。
      final orgStores = allParsedStores.toList();
      final personalRecipients = <String, _BillingRecipientEntry>{};
      for (final doc in personalRecipientSnap.docs) {
        final entry = _BillingRecipientEntry.fromDoc(doc.id, doc.data());
        if (!entry.archived) personalRecipients[entry.id] = entry;
      }

      // ページシェルを先に表示する。発注明細は選択月だけを後から取得し、
      // 過去24か月分を一括で読まない。
      setState(() {
        _billedKeys
          ..clear()
          ..addAll(billedKeys);
        _invoices
          ..clear()
          ..addAll(invoices);
        _issuedMonthStoreKeys
          ..clear()
          ..addAll(issuedMonthStoreKeys);
        _billingPrices
          ..clear()
          ..addAll(billingPrices);
        _storePurchaseRates
          ..clear()
          ..addAll(storePurchaseRates);
        _storeRecipients
          ..clear()
          ..addAll(storeRecipients);
        _personalRecipients
          ..clear()
          ..addAll(personalRecipients);
        _issuerProfile = issuerProfileSnap.exists
            ? _BillingIssuerProfile.fromMap(issuerProfileSnap.data() ?? {})
            : null;
        _repaymentEnabled = repaymentEnabled;
        _orgStores = orgStores;
        _hiddenStoreIds = hiddenStoreIds;
        _excludedBillingStoreIds = excludedStoreIds;
        if (_selectedStoreId.isEmpty) {
          final stores = _storesForMonth(_selectedMonth);
          if (stores.isNotEmpty) _selectedStoreId = stores.keys.first;
        }
        _applyRecipientToControllers(_selectedStoreId);
        _loading = false;
        _linesLoading = true;
        _monthLoadError = null;
      });

      // 商品マスタと選択月の明細を並列取得する。月明細側は一度開いた月を
      // 最大6か月までメモリキャッシュする。
      final selectedMonthAtLoad = _selectedMonth;
      final heavyResults = await Future.wait<dynamic>([
        masterFuture,
        _loadMonthData(selectedMonthAtLoad, forceRefresh: true),
      ]);
      final masterData = heavyResults[0] as _MasterDataSnapshot;
      final manualItemMastersByCode = <String, LegacyItem>{};
      for (final item in [
        ...masterData.products,
        ...masterData.testers,
        ...masterData.equipments,
      ]) {
        final normalizedCode = _normalizeBillingKeyPart(item.code);
        if (normalizedCode.isEmpty) continue;
        manualItemMastersByCode.putIfAbsent(normalizedCode, () => item);
      }
      final pendingAckStores = allParsedStores
          .where((s) => pendingAckStoreIds.contains(s.id))
          .toList();

      setState(() {
        _manualItemMastersByCode
          ..clear()
          ..addAll(manualItemMastersByCode);
        _pendingAckStores = pendingAckStores;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
          _linesLoading = false;
        });
      }
    }
  }

  Future<void> _loadMonthData(
    DateTime month, {
    bool forceRefresh = false,
  }) async {
    final normalizedMonth = DateTime(month.year, month.month);
    final monthKey = _monthKey(normalizedMonth);
    final generation = ++_monthLoadGeneration;

    if (!forceRefresh) {
      final cached = _monthLinesCache.remove(monthKey);
      if (cached != null) {
        _monthLinesCache[monthKey] = cached;
        if (!mounted || generation != _monthLoadGeneration) return;
        _applyLoadedMonthLines(normalizedMonth, cached);
        return;
      }
    }

    if (mounted) {
      setState(() {
        _linesLoading = true;
        _monthLoadError = null;
        _lines.clear();
        _selectedBillingLineKeys.clear();
      });
    }

    try {
      final start = DateTime(normalizedMonth.year, normalizedMonth.month);
      final next = DateTime(normalizedMonth.year, normalizedMonth.month + 1);
      final results = await Future.wait<dynamic>([
        AppSession.orderBatches
            .where(
              'createdAt',
              isGreaterThanOrEqualTo: Timestamp.fromDate(start),
            )
            .where('createdAt', isLessThan: Timestamp.fromDate(next))
            .orderBy('createdAt', descending: true)
            .get(),
        AppSession.billingInvoices
            .where('billingMonth', isEqualTo: monthKey)
            .get(),
      ]);
      final batchSnap = results[0] as QuerySnapshot<Map<String, dynamic>>;
      final invoiceSnap = results[1] as QuerySnapshot<Map<String, dynamic>>;

      final billedKeys = <String>{};
      for (final doc in invoiceSnap.docs) {
        final data = doc.data();
        if ((data['status'] ?? '').toString() == 'canceled') continue;
        final rawKeys = data['lineKeys'];
        if (rawKeys is List) {
          billedKeys.addAll(rawKeys.map((e) => e.toString()));
        }
      }

      final lines = <_BillingLine>[];
      for (final batch in batchSnap.docs) {
        final data = batch.data();
        final canceled = (data['status'] ?? '').toString() == 'canceled';
        final canceledBy = (data['canceledBy'] ?? '').toString();
        // Phase 3 migration marked historical batches as canceled only to clear
        // outstanding delivery state. They remain valid billing source records.
        if (canceled && canceledBy != 'system-phase3') continue;
        final orderDate = _batchDate(data);
        final rawItems = data['items'];
        if (rawItems is! List) continue;
        for (var i = 0; i < rawItems.length; i++) {
          final raw = rawItems[i];
          if (raw is! Map) continue;
          final item = Map<String, dynamic>.from(
            raw.map((key, value) => MapEntry(key.toString(), value)),
          );
          final qty = _toInt(item['qty']);
          if (qty <= 0) continue;
          final storeId = (item['storeId'] ?? '').toString();
          if (_excludedBillingStoreIds.contains(storeId)) continue;
          final lineKey = '${batch.id}_$i';
          lines.add(
            _BillingLine(
              key: lineKey,
              batchId: batch.id,
              batchTitle: _batchTitle(data),
              orderDate: orderDate,
              storeId: storeId,
              storeName: (item['storeName'] ?? '').toString(),
              itemType: inventoryTypeLabelFromKey(
                normalizeInventoryTypeKey(
                  typeKey: (item['typeKey'] ?? '').toString(),
                  itemType: (item['itemType'] ?? '').toString(),
                ),
              ),
              itemCode: (item['itemCode'] ?? '').toString(),
              itemName: (item['itemName'] ?? '').toString(),
              qty: qty,
              billed: billedKeys.contains(lineKey),
            ),
          );
        }
      }
      lines.addAll(_umesatoShippingLines(lines, billedKeys));
      lines.sort((a, b) {
        final billedCompare = a.billed == b.billed ? 0 : (a.billed ? 1 : -1);
        if (billedCompare != 0) return billedCompare;
        final dateCompare = b.orderDate.compareTo(a.orderDate);
        if (dateCompare != 0) return dateCompare;
        final storeCompare = a.storeName.compareTo(b.storeName);
        if (storeCompare != 0) return storeCompare;
        final codeCompare = _naturalCompare(a.itemCode, b.itemCode);
        if (codeCompare != 0) return codeCompare;
        return _naturalCompare(a.itemName, b.itemName);
      });

      _monthLinesCache.remove(monthKey);
      while (_monthLinesCache.length >= 6) {
        _monthLinesCache.remove(_monthLinesCache.keys.first);
      }
      _monthLinesCache[monthKey] = List<_BillingLine>.unmodifiable(lines);

      if (!mounted || generation != _monthLoadGeneration) return;
      _billedKeys
        ..clear()
        ..addAll(billedKeys);
      _applyLoadedMonthLines(normalizedMonth, lines);
    } catch (e) {
      if (!mounted || generation != _monthLoadGeneration) return;
      setState(() {
        _linesLoading = false;
        _monthLoadError = '対象月の明細を読み込めませんでした: $e';
      });
    }
  }

  static const String _shippingItemCode = 'SHIPPING';
  static const int _umesatoShippingFee = 770;
  static const Set<String> _umesatoShippingTargetCodes = {'2910', '5320'};

  /// 梅郷店が備品 2910(コットン)・5320(純水) を発注した場合、1個につき送料770円を
  /// 発注バッチごとに自動で追加する。他店舗は対象外。
  List<_BillingLine> _umesatoShippingLines(
    List<_BillingLine> source,
    Set<String> billedKeys,
  ) {
    final qtyByBatchStore = <String, int>{};
    final sample = <String, _BillingLine>{};
    for (final line in source) {
      if (!line.storeName.contains('梅郷')) continue;
      final type = inventoryTypeLabelFromKey(
        normalizeInventoryTypeKey(itemType: line.itemType),
      );
      if (type != '備品') continue;
      final code = _normalizeBillingKeyPart(line.itemCode);
      if (!_umesatoShippingTargetCodes.contains(code)) continue;
      final k = '${line.batchId}__${line.storeId}';
      qtyByBatchStore[k] = (qtyByBatchStore[k] ?? 0) + line.qty;
      sample.putIfAbsent(k, () => line);
    }
    final result = <_BillingLine>[];
    qtyByBatchStore.forEach((k, qty) {
      final base = sample[k]!;
      final key = '${base.batchId}_shipping_${base.storeId}';
      result.add(
        _BillingLine(
          key: key,
          batchId: base.batchId,
          batchTitle: base.batchTitle,
          orderDate: base.orderDate,
          storeId: base.storeId,
          storeName: base.storeName,
          itemType: '備品',
          itemCode: _shippingItemCode,
          itemName: '送料',
          qty: qty,
          billed: billedKeys.contains(key),
        ),
      );
    });
    return result;
  }

  void _applyLoadedMonthLines(DateTime month, List<_BillingLine> lines) {
    if (!mounted || _monthKey(month) != _monthKey(_selectedMonth)) return;
    for (final line in lines) {
      final priceKey = _priceKeyFor(line);
      final rateKey = _purchaseRateKeyFor(line);
      final master = _billingPrices[priceKey];
      final priceController = _priceControllers.putIfAbsent(priceKey, () {
        final controller = TextEditingController();
        controller.addListener(() {
          if (mounted) setState(() {});
        });
        return controller;
      });
      if ((priceController.text.trim().isEmpty || line.billed) &&
          master != null &&
          master.unitPrice > 0) {
        priceController.text = master.unitPrice.toString();
      }
      final rateController = _purchaseRateControllers.putIfAbsent(rateKey, () {
        final controller = TextEditingController();
        controller.addListener(() {
          if (mounted) setState(() {});
        });
        return controller;
      });
      final savedStoreRate = _storePurchaseRates[line.storeId]?[priceKey] ?? 0;
      final fallbackRate = savedStoreRate > 0
          ? savedStoreRate
          : (master?.purchaseRate ?? 0);
      if ((rateController.text.trim().isEmpty || line.billed) &&
          fallbackRate > 0) {
        rateController.text = fallbackRate.toString();
      }
    }

    setState(() {
      _lines
        ..clear()
        ..addAll(lines);
      _selectedBillingLineKeys.clear();
      final stores = _storesForMonth(month);
      if (_selectedStoreId.isEmpty || !stores.containsKey(_selectedStoreId)) {
        _selectedStoreId = stores.isEmpty ? '' : stores.keys.first;
        _applyRecipientToControllers(_selectedStoreId);
      }
      _linesLoading = false;
      _monthLoadError = null;
    });
  }

  Future<void> _loadPersonalBilling() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait<dynamic>([
        AppSession.billingInvoices
            .where('createdByUid', isEqualTo: AppSession.uid)
            .limit(200)
            .get(),
        AppSession.billingRecipients
            .where('createdByUid', isEqualTo: AppSession.uid)
            .get(),
        AppSession.billingIssuerProfiles.doc(AppSession.uid).get(),
        AppSession.doc('stores').get(),
        AppSession.doc('billing_prices').get(),
        _loadMasterData(),
      ]);
      final invoiceSnap = results[0] as QuerySnapshot<Map<String, dynamic>>;
      final recipientSnap = results[1] as QuerySnapshot<Map<String, dynamic>>;
      final issuerSnap = results[2] as DocumentSnapshot<Map<String, dynamic>>;
      final storesSnap = results[3] as DocumentSnapshot<Map<String, dynamic>>;
      final priceSnap = results[4] as DocumentSnapshot<Map<String, dynamic>>;
      final masterData = results[5] as _MasterDataSnapshot;

      final invoices = <_BillingInvoiceSummary>[];
      for (final doc in invoiceSnap.docs) {
        final data = doc.data();
        if ((data['status'] ?? '').toString() == 'canceled') continue;
        invoices.add(_BillingInvoiceSummary.fromDoc(doc.id, data));
      }
      invoices.sort((a, b) => b.createdAt.compareTo(a.createdAt));

      final recipients = <String, _BillingRecipientEntry>{};
      for (final doc in recipientSnap.docs) {
        final entry = _BillingRecipientEntry.fromDoc(doc.id, doc.data());
        if (!entry.archived) recipients[entry.id] = entry;
      }

      final priceData = priceSnap.data() ?? <String, dynamic>{};
      final savedRecipients = <String, _BillingRecipient>{};
      final rawRecipients = priceData['storeRecipients'];
      if (rawRecipients is Map) {
        for (final entry in rawRecipients.entries) {
          if (entry.value is! Map) continue;
          savedRecipients[entry.key.toString()] = _BillingRecipient.fromMap(
            Map<String, dynamic>.from(
              (entry.value as Map).map(
                (key, value) => MapEntry(key.toString(), value),
              ),
            ),
          );
        }
      }

      final masters = <String, LegacyItem>{};
      for (final item in [
        ...masterData.products,
        ...masterData.testers,
        ...masterData.equipments,
      ]) {
        final code = _normalizeBillingKeyPart(item.code);
        if (code.isNotEmpty) masters.putIfAbsent(code, () => item);
      }

      if (!mounted) return;
      setState(() {
        _invoices
          ..clear()
          ..addAll(invoices);
        _personalRecipients
          ..clear()
          ..addAll(recipients);
        _issuerProfile = issuerSnap.exists
            ? _BillingIssuerProfile.fromMap(issuerSnap.data() ?? {})
            : null;
        _orgStores = _parseStores(storesSnap.data() ?? {}).toList();
        _storeRecipients
          ..clear()
          ..addAll(savedRecipients);
        _manualItemMastersByCode
          ..clear()
          ..addAll(masters);
        _lines.clear();
        _hiddenStoreIds = {};
        _pendingAckStores = [];
        _linesLoading = false;
        _loading = false;
        _entryIsMonthly = _entryDocKind == null ? null : false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _linesLoading = false;
        _error = e.toString();
      });
    }
  }

  // 店舗側が開示した請求情報を、統括管理者が確認済みとしてマークする。
  // これにより初めてsuperAdminAcknowledgedがtrueになり、この画面や
  // Firestoreルール上でその店舗のデータが表示・読み取り可能になる。
  Future<void> _acknowledgeBillingDisclosure(LegacyStore store) async {
    try {
      await AppSession.doc('stores')
          .collection('billing_visibility')
          .doc(store.id)
          .update({'hidden': false, 'superAdminAcknowledged': true});
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${store.name} の請求情報を確認しました'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('エラー: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  DateTime _batchDate(Map<String, dynamic> data) {
    final ts = data['createdAt'];
    if (ts is Timestamp) return ts.toDate();
    return DateTime.tryParse((data['createdAtLocal'] ?? '').toString()) ??
        DateTime.now();
  }

  String _batchTitle(Map<String, dynamic> data) {
    final d = _batchDate(data);
    return '${d.year}年${d.month}月${d.day}日の発注分';
  }

  String _dateText(DateTime dt) => '${dt.year}年${dt.month}月${dt.day}日';

  String _invoiceNo(int sequence) {
    final prefix =
        (_issuerProfile?.documentPrefix ??
                (AppSession.isSuperAdmin ? 'AQU' : 'INV'))
            .trim()
            .toUpperCase();
    return '${prefix.isEmpty ? 'INV' : prefix}-${sequence.toString().padLeft(5, '0')}';
  }

  int _nextInvoiceSequence() {
    var maxSeq = 0;
    for (final invoice in _invoices) {
      if (invoice.invoiceSeq > maxSeq) maxSeq = invoice.invoiceSeq;
    }
    if (maxSeq <= 0) maxSeq = _invoices.length;
    return maxSeq + 1;
  }

  String _monthKey(DateTime month) {
    return '${month.year}${month.month.toString().padLeft(2, '0')}';
  }

  String _monthInputText(DateTime month) {
    return '${month.year}-${month.month.toString().padLeft(2, '0')}';
  }

  // 任意請求書・任意受領書の「対象月」欄用。空欄なら対象月なし（null）として扱う。
  DateTime? _parseOptionalMonth(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final normalized = text.replaceAll('/', '-');
    final parts = normalized.split('-');
    if (parts.length < 2) return null;
    final year = int.tryParse(parts[0].trim());
    final month = int.tryParse(parts[1].trim());
    if (year == null || month == null || month < 1 || month > 12) return null;
    return DateTime(year, month);
  }

  DateTime _monthStart(DateTime month) => DateTime(month.year, month.month, 1);

  DateTime _monthEnd(DateTime month) =>
      DateTime(month.year, month.month + 1, 0, 23, 59, 59, 999);

  bool _isSameMonth(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month;

  bool _inSelectedMonth(_BillingLine line) =>
      _isSameMonth(line.orderDate, _selectedMonth);

  String _periodText(DateTime month) {
    final end = _monthEnd(month);
    return '${month.year}年${month.month}月1日〜${end.month}月${end.day}日';
  }

  String _monthStoreKey(DateTime month, String storeId) =>
      '${_monthKey(month)}__$storeId';

  DateTime _paymentDueDateForMonth(DateTime month) =>
      DateTime(month.year, month.month + 1, 25);

  String _paymentDueTextForMonth(DateTime month) =>
      _dateText(_paymentDueDateForMonth(month));

  List<DateTime> _availableMonths() {
    final now = DateTime.now();
    final currentMonth = DateTime(now.year, now.month);
    return List<DateTime>.generate(
      24,
      (index) => DateTime(currentMonth.year, currentMonth.month - index),
    );
  }

  Map<String, String> _storesForMonth(DateTime month) {
    final map = <String, String>{
      for (final store in _orgStores) store.id: store.name,
    };
    for (final line in _lines) {
      if (!_isSameMonth(line.orderDate, month)) continue;
      if (line.storeId.isNotEmpty && line.storeName.isNotEmpty) {
        map[line.storeId] = line.storeName;
      }
    }
    final entries = map.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    return Map<String, String>.fromEntries(entries);
  }

  Map<String, String> _allBillingStores() {
    final map = <String, String>{
      for (final store in _orgStores) store.id: store.name,
      for (final entry in _personalRecipients.values)
        entry.optionId: entry.displayLabel,
    };
    for (final line in _lines) {
      if (line.storeId.isNotEmpty && line.storeName.isNotEmpty) {
        map[line.storeId] = line.storeName;
      }
    }
    for (final invoice in _invoices) {
      if (invoice.storeId != _manualRecipientId &&
          invoice.storeId.isNotEmpty &&
          invoice.storeName.isNotEmpty) {
        map[invoice.storeId] = invoice.storeName;
      }
    }
    final entries = map.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    return Map<String, String>.fromEntries(entries);
  }

  // 任意請求書・任意受領書の店舗選択用。請求実績（_lines/_invoices）ではなく
  // 実際の店舗マスタ（org_{orgId}__stores）から取得するため、請求実績がまだ
  // 一件も無い店舗・組織でも選択できる。
  Map<String, String> _manualIssuanceStoreOptions() {
    final map = <String, String>{
      for (final store in _orgStores) store.id: store.name,
      for (final entry in _personalRecipients.values)
        entry.optionId: entry.displayLabel,
    };
    final entries = map.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    return Map<String, String>.fromEntries(entries);
  }

  _BillingRecipient _recipientForStoreWithName(
    String storeId,
    String storeName,
  ) {
    if (storeId.startsWith(_BillingRecipientEntry.optionPrefix)) {
      final recipientId = storeId.substring(
        _BillingRecipientEntry.optionPrefix.length,
      );
      final external = _personalRecipients[recipientId];
      if (external != null) return external.recipient;
    }
    final saved = _storeRecipients[storeId];
    if (saved != null && saved.name.trim().isNotEmpty) return saved;
    final fallbackName = storeName.trim().isEmpty ? '店舗名未設定' : storeName.trim();
    return _BillingRecipient(
      name: '$fallbackName 様',
      postal: '',
      address1: '',
      address2: '',
    );
  }

  String _recipientTypeForOption(String optionId) =>
      optionId == _manualRecipientId
      ? 'manual_entry'
      : optionId.startsWith(_BillingRecipientEntry.optionPrefix)
      ? (_personalRecipients[optionId.substring(
                  _BillingRecipientEntry.optionPrefix.length,
                )]
                ?.type ??
            'external')
      : 'store';

  _BillingIssuerProfile get _currentIssuer =>
      _issuerProfile ?? _BillingIssuerProfile.reStart;

  _BillingRecipient _recipientFromData(Map<String, dynamic> data) {
    final raw = data['recipient'];
    return _BillingRecipient.fromMap(
      raw is Map
          ? raw.map((key, value) => MapEntry(key.toString(), value))
          : <String, dynamic>{},
    );
  }

  _BillingIssuerProfile? _issuerSnapshot(Map<String, dynamic> data) {
    final raw = data['issuer'];
    if (raw is! Map) return null;
    return _BillingIssuerProfile.fromMap(
      Map<String, dynamic>.from(
        raw.map((key, value) => MapEntry(key.toString(), value)),
      ),
    );
  }

  String _selectedStoreName() {
    return _storesForMonth(_selectedMonth)[_selectedStoreId] ?? '';
  }

  _BillingRecipient _recipientForStore(String storeId) {
    final storeName = _storesForMonth(_selectedMonth)[storeId] ?? '店舗名未設定';
    return _recipientForStoreWithName(storeId, storeName);
  }

  _BillingRecipient _currentRecipientFromControllers() => _BillingRecipient(
    name: _recipientNameController.text.trim(),
    postal: _recipientPostalController.text.trim(),
    address1: _recipientAddress1Controller.text.trim(),
    address2: _recipientAddress2Controller.text.trim(),
  );

  void _applyRecipientToControllers(String storeId) {
    if (storeId.isEmpty) return;
    final recipient = _recipientForStore(storeId);
    _recipientNameController.text = recipient.name;
    _recipientPostalController.text = recipient.postal;
    _recipientAddress1Controller.text = recipient.address1;
    _recipientAddress2Controller.text = recipient.address2;
  }

  void _selectStore(String storeId) {
    setState(() {
      _selectedStoreId = storeId;
      _applyRecipientToControllers(storeId);
    });
  }

  Future<void> _saveRecipientForSelectedStore() async {
    if (_selectedStoreId.isEmpty) return;
    final recipient = _currentRecipientFromControllers();
    if (recipient.name.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('宛名を入力してください'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await AppSession.doc('billing_prices').set({
        'storeRecipients': {_selectedStoreId: recipient.toMap()},
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedAtLocal': DateTime.now().toIso8601String(),
        'updatedBy': AppSession.nickname,
      }, SetOptions(merge: true));
      setState(() => _storeRecipients[_selectedStoreId] = recipient);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('店舗の宛名を保存しました'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('宛名保存失敗: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  List<_BillingLine> _withPrices(List<_BillingLine> lines) {
    return lines
        .map(
          (line) => line.copyWith(
            unitPrice: _billingUnitPriceFor(line),
            listPrice: _priceFor(line),
            purchaseRate: _purchaseRateFor(line),
            taxRate: _taxRateFor(line),
            taxIncluded: line.itemCode == _shippingItemCode,
          ),
        )
        .toList();
  }

  String _normalizeBillingKeyPart(String value) {
    final buffer = StringBuffer();
    const fullWidthDigits = '０１２３４５６７８９';
    const fullWidthUpper = 'ＡＢＣＤＥＦＧＨＩＪＫＬＭＮＯＰＱＲＳＴＵＶＷＸＹＺ';
    const fullWidthLower = 'ａｂｃｄｅｆｇｈｉｊｋｌｍｎｏｐｑｒｓｔｕｖｗｘｙｚ';
    for (final codePoint in value.runes) {
      final char = String.fromCharCode(codePoint);
      final digitIndex = fullWidthDigits.indexOf(char);
      if (digitIndex >= 0) {
        buffer.write(digitIndex);
        continue;
      }
      final upperIndex = fullWidthUpper.indexOf(char);
      if (upperIndex >= 0) {
        buffer.write(String.fromCharCode('A'.codeUnitAt(0) + upperIndex));
        continue;
      }
      final lowerIndex = fullWidthLower.indexOf(char);
      if (lowerIndex >= 0) {
        buffer.write(String.fromCharCode('a'.codeUnitAt(0) + lowerIndex));
        continue;
      }
      buffer.write(char);
    }
    return buffer
        .toString()
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll('　', '')
        .trim();
  }

  String _priceKeyFor(_BillingLine line) {
    final normalizedType = inventoryTypeLabelFromKey(
      normalizeInventoryTypeKey(itemType: line.itemType),
    );
    final codeOrName = line.itemCode.trim().isEmpty
        ? line.itemName.trim()
        : line.itemCode.trim();
    return '${normalizedType}__${_normalizeBillingKeyPart(codeOrName)}';
  }

  String _purchaseRateKeyFor(_BillingLine line) {
    return '${line.storeId}__${_priceKeyFor(line)}';
  }

  String _normalizeBillingNumberText(String raw) {
    final buffer = StringBuffer();
    const fullWidthDigits = '０１２３４５６７８９';
    for (final codePoint in raw.runes) {
      final char = String.fromCharCode(codePoint);
      final fullWidthIndex = fullWidthDigits.indexOf(char);
      if (fullWidthIndex >= 0) {
        buffer.write(fullWidthIndex);
      } else if (char == 'ー' || char == '－' || char == '−' || char == '―') {
        buffer.write('-');
      } else if (RegExp(r'[0-9-]').hasMatch(char)) {
        buffer.write(char);
      }
    }
    return buffer.toString();
  }

  void _normalizeBillingController(TextEditingController controller) {
    // 日本語入力の変換中（未確定文字あり）に text を書き換えると、
    // IME の変換が途切れて以降の入力でも変換できなくなるため、確定後に整形する。
    if (controller.value.composing.isValid) {
      if (mounted) setState(() {});
      return;
    }
    final normalized = _normalizeBillingNumberText(controller.text);
    if (controller.text != normalized) {
      controller.value = TextEditingValue(
        text: normalized,
        selection: TextSelection.collapsed(offset: normalized.length),
      );
    }
    if (mounted) setState(() {});
  }

  int _billingInputInt(String raw) {
    final normalized = _normalizeBillingNumberText(raw);
    return int.tryParse(normalized) ?? 0;
  }

  int _purchaseRateFor(_BillingLine line) {
    final priceKey = _priceKeyFor(line);
    final raw = _purchaseRateControllers[_purchaseRateKeyFor(line)]?.text ?? '';
    final input = _billingInputInt(raw);
    if (input > 0) return input;
    final storeRate = _storePurchaseRates[line.storeId]?[priceKey] ?? 0;
    if (storeRate > 0) return storeRate;
    return _billingPrices[priceKey]?.purchaseRate ?? 0;
  }

  int _billingUnitPriceFor(_BillingLine line) {
    final listPrice = _priceFor(line);
    final rate = _purchaseRateFor(line);
    if (rate <= 0) return listPrice;
    return (listPrice * rate / 100).round();
  }

  int _taxRateFor(_BillingLine line) {
    return _billingPrices[_priceKeyFor(line)]?.taxRate ?? 10;
  }

  int _subtotalForRate(List<_BillingLine> lines, int taxRate) {
    var taxExcludedSubtotal = 0;
    var taxIncludedGrossTotal = 0;
    for (final line in lines.where((line) => line.taxRate == taxRate)) {
      if (line.taxIncluded && line.listPrice != 0 && line.qty != 0) {
        taxIncludedGrossTotal += line.listPrice * line.qty;
      } else {
        taxExcludedSubtotal += line.qty * line.unitPrice;
      }
    }
    if (taxIncludedGrossTotal > 0) {
      taxExcludedSubtotal += _billingTaxExcludedFromTaxIncludedGross(
        taxIncludedGrossTotal,
        taxRate,
      );
    }
    return taxExcludedSubtotal;
  }

  int _taxIncludedGrossForRate(List<_BillingLine> lines, int taxRate) {
    return lines
        .where(
          (line) =>
              line.taxRate == taxRate &&
              line.taxIncluded &&
              line.listPrice != 0,
        )
        .fold<int>(0, (total, line) => total + line.listPrice * line.qty);
  }

  int _taxForLines(List<_BillingLine> lines, int taxRate) {
    final subtotal = _subtotalForRate(lines, taxRate);
    final includedGross = _taxIncludedGrossForRate(lines, taxRate);
    if (includedGross > 0) {
      final excludedTax = lines
          .where(
            (line) =>
                line.taxRate == taxRate &&
                (!line.taxIncluded || line.listPrice == 0),
          )
          .fold<int>(0, (total, line) => total + line.qty * line.unitPrice);
      final grossTax = _billingTaxFromTaxIncludedGross(includedGross, taxRate);
      return grossTax +
          _billingTaxFromTaxExcludedSubtotal(excludedTax, taxRate);
    }
    return _billingTaxFromTaxExcludedSubtotal(subtotal, taxRate);
  }

  int _taxExcludedAmountFromInput({
    required int inputUnit,
    required int qty,
    required int taxRate,
    required bool taxIncluded,
  }) {
    if (!taxIncluded) return inputUnit * qty;
    final grossTotal = inputUnit * qty;
    return _billingTaxExcludedFromTaxIncludedGross(grossTotal, taxRate);
  }

  int _taxExcludedUnitFromInput({
    required int inputUnit,
    required int taxRate,
    required bool taxIncluded,
  }) {
    if (!taxIncluded) return inputUnit;
    return _billingTaxExcludedFromTaxIncludedGross(inputUnit, taxRate);
  }

  Future<void> _saveBillingPriceForLine(_BillingLine line) async {
    final key = _priceKeyFor(line);
    final storeRate = _purchaseRateFor(line);
    final entry = _BillingPrice(
      itemType: line.itemType,
      itemCode: line.itemCode,
      itemName: line.itemName,
      unitPrice: _priceFor(line),
      purchaseRate: 0,
      taxRate: _taxRateFor(line),
    );
    if (entry.unitPrice <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('単価を入力してください'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await AppSession.doc('billing_prices').set({
        'entries': {key: entry.toMap()},
        'storePurchaseRates': {
          line.storeId: {key: storeRate},
        },
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedAtLocal': DateTime.now().toIso8601String(),
        'updatedBy': AppSession.nickname,
      }, SetOptions(merge: true));
      setState(() {
        _billingPrices[key] = entry;
        _storePurchaseRates.putIfAbsent(line.storeId, () => {})[key] =
            storeRate;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('単価マスタを保存しました'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('単価マスタ保存失敗: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveRepaymentSettings() async {
    setState(() => _saving = true);
    try {
      await AppSession.doc('billing_prices').set({
        'repayment': {
          'enabled': _repaymentEnabled,
          'current': inventoryIntValue(_repaymentCurrentController.text),
          'total': inventoryIntValue(_repaymentTotalController.text),
          'monthlyAmount': _billingInputInt(_repaymentAmountController.text),
        },
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedAtLocal': DateTime.now().toIso8601String(),
        'updatedBy': AppSession.nickname,
      }, SetOptions(merge: true));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('定期返済設定を保存しました'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('定期返済設定保存失敗: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _yen(int value) {
    final s = value.toString();
    final b = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
      b.write(s[i]);
    }
    return b.toString();
  }

  int _priceFor(_BillingLine line) {
    if (line.itemCode == _shippingItemCode) return _umesatoShippingFee;
    final key = _priceKeyFor(line);
    final raw = _priceControllers[key]?.text ?? '';
    final input = _billingInputInt(raw);
    if (input > 0) return input;
    return _billingPrices[key]?.unitPrice ?? 0;
  }

  List<String> get _billingTypeOrder => const ['商品', 'テスター', '備品'];

  String get _selectedBillingTypeText {
    final selected = _billingTypeOrder
        .where((type) => _selectedBillingTypes.contains(type))
        .toList();
    return selected.isEmpty ? '未選択' : selected.join('・');
  }

  List<_BillingLine> get _invoiceCandidateLines => _lines.where((line) {
    if (line.billed) return false;
    if (line.storeId != _selectedStoreId) return false;
    if (!_inSelectedMonth(line)) return false;
    if (!_isSelectedBillingType(line)) return false;
    return true;
  }).toList();

  List<_BillingLine> get _invoiceTargetLines => _invoiceCandidateLines
      .where((line) => _selectedBillingLineKeys.contains(line.key))
      .toList();

  bool _isSelectedBillingType(_BillingLine line) {
    final normalized = inventoryTypeLabelFromKey(
      normalizeInventoryTypeKey(itemType: line.itemType),
    );
    return _selectedBillingTypes.contains(normalized);
  }

  List<_BillingLine> get _visibleLines {
    return _lines.where((line) {
      if (!_showBilled && line.billed) return false;
      if (!_isSelectedBillingType(line)) return false;
      if (!_inSelectedMonth(line)) return false;
      if (_selectedStoreId.isNotEmpty && line.storeId != _selectedStoreId) {
        return false;
      }
      return true;
    }).toList();
  }

  List<_BillingLine> get _targetPricedLines => _withPrices(_invoiceTargetLines);

  int get _targetSubtotal => _targetSubtotal10 + _targetSubtotal8;

  int get _targetSubtotal10 => _subtotalForRate(_targetPricedLines, 10);
  int get _targetSubtotal8 => _subtotalForRate(_targetPricedLines, 8);
  int get _targetTax10 => _taxForLines(_targetPricedLines, 10);
  int get _targetTax8 => _taxForLines(_targetPricedLines, 8);
  int get _monthlyRepaymentAmount =>
      _repaymentEnabled ? _billingInputInt(_repaymentAmountController.text) : 0;

  bool get _repaymentOnlyInvoice =>
      _invoiceTargetLines.isEmpty && _monthlyRepaymentAmount > 0;

  int get _targetTotal =>
      _targetSubtotal +
      _targetTax10 +
      _targetTax8 +
      (_repaymentOnlyInvoice ? _monthlyRepaymentAmount : 0);

  bool get _alreadyIssuedForSelectedMonthStore => false;

  Future<pw.MemoryImage> _assetImage(String path) async {
    final data = await rootBundle.load(path);
    return pw.MemoryImage(data.buffer.asUint8List());
  }

  // PDFフォント・画像は毎回ネット/アセットから読み直すと請求書・受領書の
  // 作成が数秒遅くなるため、一度読んだらキャッシュして使い回す。
  // 画面を開き直しても再読み込みしないよう static で保持する。
  static _BillingPdfAssets? _pdfAssetsCache;
  static Future<_BillingPdfAssets>? _pdfAssetsLoading;

  Future<_BillingPdfAssets> _loadPdfAssets() {
    final cached = _pdfAssetsCache;
    if (cached != null) return Future.value(cached);
    final loading = _pdfAssetsLoading;
    if (loading != null) return loading;
    final future = Future<_BillingPdfAssets>(() async {
      final logo = await _assetImage('assets/billing/restart_logo.png');
      // 印影・マスコットはPDF上で約60pt角の表示のため、300px版を使う。
      // 原寸(約2000px)だとPDF生成のたびにPNG展開・再圧縮で数秒かかる。
      final stamp = await _assetImage('assets/billing/corporate_stamp_300.png');
      final mascotInvoice = await _assetImage(
        'assets/billing/mascot_invoice_300.png',
      );
      final mascotReceipt = await _assetImage(
        'assets/billing/mascot_receipt_300.png',
      );
      final font = await PdfGoogleFonts.notoSansJPRegular();
      final boldFont = await PdfGoogleFonts.notoSansJPBold();
      final assets = _BillingPdfAssets(
        logo: logo,
        stamp: stamp,
        mascotInvoice: mascotInvoice,
        mascotReceipt: mascotReceipt,
        font: font,
        boldFont: boldFont,
      );
      _pdfAssetsCache = assets;
      return assets;
    });
    _pdfAssetsLoading = future;
    return future.whenComplete(() {
      if (identical(_pdfAssetsLoading, future)) {
        _pdfAssetsLoading = null;
      }
    });
  }

  Future<void> _createInvoice() async {
    if (_selectedStoreId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('先に店舗を選択してください'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    if (_alreadyIssuedForSelectedMonthStore) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${_selectedStoreName()} / ${_periodText(_selectedMonth)} は請求書作成済みです',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final lines = _invoiceTargetLines;
    final repaymentOnly = _repaymentOnlyInvoice;
    if (_selectedBillingTypes.isEmpty && !repaymentOnly) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('商品・テスター・備品のいずれかを選択してください'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    if (lines.isEmpty && !repaymentOnly) {
      if (!mounted) return;
      final message = _invoiceCandidateLines.isEmpty
          ? 'この店舗・この月の未請求明細がありません。定期返済のみ請求する場合は毎月返済額を入力してください'
          : '請求する明細にチェックを入れてください';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: Colors.orange),
      );
      return;
    }
    final missingPrice = lines.where((line) => _priceFor(line) <= 0).toList();
    if (missingPrice.isNotEmpty) {
      final first = missingPrice.first;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('単価未入力: ${first.itemName}（コード:${first.itemCode}）'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final storeName = _selectedStoreName();
    final recipient = _currentRecipientFromControllers();
    final periodText = _periodText(_selectedMonth);
    final dueText = _paymentDueTextForMonth(_selectedMonth);
    final pricedLines = _withPrices(lines);
    final subtotal10 = _subtotalForRate(pricedLines, 10);
    final subtotal8 = _subtotalForRate(pricedLines, 8);
    final totalWithTax =
        subtotal10 +
        _taxForLines(pricedLines, 10) +
        subtotal8 +
        _taxForLines(pricedLines, 8) +
        (repaymentOnly ? _monthlyRepaymentAmount : 0);
    final confirmationText = repaymentOnly
        ? '$storeName / $periodText の定期返済 ￥${_yen(_monthlyRepaymentAmount)} を請求します。'
        : '$storeName / $periodText の発注明細 ${lines.length} 件をまとめます。';
    if (repaymentOnly) {
      try {
        final existing = await AppSession.billingInvoices
            .where(
              'monthStoreKey',
              isEqualTo: _monthStoreKey(_selectedMonth, _selectedStoreId),
            )
            .get();
        if (existing.docs.any((doc) {
          final data = doc.data();
          return data['billingMode'] == 'monthly_repayment_only' &&
              data['status'] == 'issued';
        })) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('この店舗・対象月の定期返済のみの請求書は発行済みです'),
              backgroundColor: Colors.orange,
            ),
          );
          return;
        }
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('発行済み請求書の確認に失敗: $e')));
        return;
      }
    }
    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('月次請求書を作成しますか？'),
        content: Text(
          '$confirmationText\n'
          'お支払期限: $dueText\n'
          '合計 ￥${_yen(totalWithTax)} の請求書PDFを作成して保存します。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('作成する'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _saving = true);
    _reservePdfWindow();
    try {
      final issuedAt = DateTime.now();
      final invoiceSeq = _nextInvoiceSequence();
      final invoiceNo = _invoiceNo(invoiceSeq);
      final asset = await _loadPdfAssets();
      final pdfBytes = await _buildBillingPdf(
        kind: _BillingPdfKind.invoice,
        assets: asset,
        no: invoiceNo,
        date: issuedAt,
        billingMonth: _selectedMonth,
        storeName: storeName,
        billingTypeText: repaymentOnly ? '定期返済' : _selectedBillingTypeText,
        recipient: recipient,
        paymentDueTextOverride: null,
        repaymentEnabled: _repaymentEnabled,
        repaymentCurrent: inventoryIntValue(_repaymentCurrentController.text),
        repaymentTotal: inventoryIntValue(_repaymentTotalController.text),
        repaymentMonthlyAmount: _monthlyRepaymentAmount,
        lines: pricedLines,
        includeRepaymentInTotal: repaymentOnly,
      );
      final invoiceRef = AppSession.billingInvoices.doc();
      final invoiceData = _invoiceData(
        invoiceRef.id,
        invoiceNo,
        invoiceSeq,
        issuedAt,
        _selectedMonth,
        _selectedStoreId,
        storeName,
        recipient,
        pricedLines,
        repaymentOnly: repaymentOnly,
      );
      await invoiceRef.set(invoiceData);
      final pdfFileName = buildPdfFileName(
        documentType: '請求書',
        storeName: storeName,
        periodEnd: _selectedMonth,
      );
      await AppSession.billingInvoicePdfs.doc(invoiceRef.id).set({
        'invoiceId': invoiceRef.id,
        'invoiceNo': invoiceNo,
        'billingMonth': _monthKey(_selectedMonth),
        'storeId': _selectedStoreId,
        'storeName': storeName,
        'createdAt': FieldValue.serverTimestamp(),
        'createdAtLocal': issuedAt.toIso8601String(),
        'createdBy': AppSession.nickname,
        'createdByUid': AppSession.uid,
        'createdByEmail': AppSession.email,
        'pdfBase64': base64Encode(pdfBytes),
        'pdfFileName': pdfFileName,
      });
      await _openBillingPdfBytes(bytes: pdfBytes, filename: pdfFileName);
      unawaited(_load());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('月次請求書を作成して保存しました'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('請求書作成失敗: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      _releasePdfWindow();
      if (mounted) setState(() => _saving = false);
    }
  }

  // 月次自動集計だが、請求書を介さず「領収書」として直接発行する。
  // 対象明細は請求書発行時と同様に lineKeys で請求済み扱いにする。
  Future<void> _createMonthlyShuryoshuu() async {
    if (_selectedStoreId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('先に店舗を選択してください'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    if (_alreadyIssuedForSelectedMonthStore) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${_selectedStoreName()} / ${_periodText(_selectedMonth)} は領収書作成済みです',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    if (_selectedBillingTypes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('商品・テスター・備品のいずれかを選択してください'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final lines = _invoiceTargetLines;
    if (lines.isEmpty) {
      if (!mounted) return;
      final message = _invoiceCandidateLines.isEmpty
          ? 'この店舗・この月の未請求明細がありません'
          : '請求する明細にチェックを入れてください';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: Colors.orange),
      );
      return;
    }
    final missingPrice = lines.where((line) => _priceFor(line) <= 0).toList();
    if (missingPrice.isNotEmpty) {
      final first = missingPrice.first;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('単価未入力: ${first.itemName}（コード:${first.itemCode}）'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final storeName = _selectedStoreName();
    final recipient = _currentRecipientFromControllers();
    final periodText = _periodText(_selectedMonth);
    final pricedLines = _withPrices(lines);
    final subtotal10 = _subtotalForRate(pricedLines, 10);
    final subtotal8 = _subtotalForRate(pricedLines, 8);
    final tax10 = _taxForLines(pricedLines, 10);
    final tax8 = _taxForLines(pricedLines, 8);
    final totalWithTax = subtotal10 + tax10 + subtotal8 + tax8;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('月次領収書を作成しますか？'),
        content: Text(
          '$storeName / $periodText の発注明細 ${lines.length} 件をまとめます。\n'
          '合計 ￥${_yen(totalWithTax)} の領収書PDFを作成して保存します。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('作成する'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _saving = true);
    _reservePdfWindow();
    try {
      final issuedAt = DateTime.now();
      final invoiceSeq = _nextInvoiceSequence();
      final receiptNo = _invoiceNo(invoiceSeq);
      final assets = await _loadPdfAssets();
      final pdfBytes = await _buildBillingPdf(
        kind: _BillingPdfKind.shuryoshuu,
        assets: assets,
        no: receiptNo,
        date: issuedAt,
        billingMonth: _selectedMonth,
        storeName: storeName,
        billingTypeText: _selectedBillingTypeText,
        recipient: recipient,
        paymentDueTextOverride: null,
        repaymentEnabled: _repaymentEnabled,
        repaymentCurrent: inventoryIntValue(_repaymentCurrentController.text),
        repaymentTotal: inventoryIntValue(_repaymentTotalController.text),
        repaymentMonthlyAmount: inventoryIntValue(
          _repaymentAmountController.text,
        ),
        lines: pricedLines,
      );
      final billingItemTypes = _billingTypeOrder
          .where((type) => _selectedBillingTypes.contains(type))
          .toList();
      final monthStoreKey = _monthStoreKey(_selectedMonth, _selectedStoreId);
      final itemsMap = pricedLines
          .map((line) => line.toInvoiceMap(line.unitPrice))
          .toList();
      final receiptRef = AppSession.billingReceipts.doc();
      await receiptRef.set({
        'id': receiptRef.id,
        'invoiceId': '',
        'invoiceNo': receiptNo,
        'invoiceSeq': invoiceSeq,
        'billingMode': 'monthly_shuryoshuu',
        'billingItemTypes': billingItemTypes,
        'billingMonth': _monthKey(_selectedMonth),
        'storeId': _selectedStoreId,
        'storeName': storeName,
        'recipient': recipient.toMap(),
        'monthStoreKey': monthStoreKey,
        'createdAt': FieldValue.serverTimestamp(),
        'createdAtLocal': issuedAt.toIso8601String(),
        'createdBy': AppSession.nickname,
        'createdByUid': AppSession.uid,
        'createdByEmail': AppSession.email,
        'status': 'issued',
        'subtotal': subtotal10 + subtotal8,
        'subtotal10': subtotal10,
        'subtotal8': subtotal8,
        'tax10': tax10,
        'tax8': tax8,
        'total': totalWithTax,
        'repaymentEnabled': _repaymentEnabled,
        'repaymentCurrent': inventoryIntValue(_repaymentCurrentController.text),
        'repaymentTotal': inventoryIntValue(_repaymentTotalController.text),
        'repaymentMonthlyAmount': inventoryIntValue(
          _repaymentAmountController.text,
        ),
        'items': itemsMap,
        'hasSavedPdf': true,
      });
      final pdfFileName = buildPdfFileName(
        documentType: '領収書',
        storeName: storeName,
        periodEnd: _selectedMonth,
      );
      await AppSession.billingReceiptPdfs.doc(receiptRef.id).set({
        'receiptId': receiptRef.id,
        'invoiceId': '',
        'invoiceNo': receiptNo,
        'invoiceSeq': invoiceSeq,
        'billingMode': 'monthly_shuryoshuu',
        'billingMonth': _monthKey(_selectedMonth),
        'storeId': _selectedStoreId,
        'storeName': storeName,
        'recipient': recipient.toMap(),
        'monthStoreKey': monthStoreKey,
        'createdAt': FieldValue.serverTimestamp(),
        'createdAtLocal': issuedAt.toIso8601String(),
        'createdBy': AppSession.nickname,
        'createdByUid': AppSession.uid,
        'createdByEmail': AppSession.email,
        'pdfBase64': base64Encode(pdfBytes),
        'pdfFileName': pdfFileName,
      });
      final summaryRef = AppSession.billingInvoices.doc();
      await summaryRef.set({
        'id': summaryRef.id,
        'invoiceNo': receiptNo,
        'invoiceSeq': invoiceSeq,
        'createdAt': FieldValue.serverTimestamp(),
        'createdAtLocal': issuedAt.toIso8601String(),
        'createdBy': AppSession.nickname,
        'createdByUid': AppSession.uid,
        'createdByEmail': AppSession.email,
        'status': 'issued',
        'billingMode': 'monthly_shuryoshuu',
        'billingItemTypes': billingItemTypes,
        'billingMonth': _monthKey(_selectedMonth),
        'storeId': _selectedStoreId,
        'storeName': storeName,
        'recipient': recipient.toMap(),
        'monthStoreKey': monthStoreKey,
        'lineKeys': pricedLines.map((line) => line.key).toList(),
        'subtotal': subtotal10 + subtotal8,
        'subtotal10': subtotal10,
        'subtotal8': subtotal8,
        'tax10': tax10,
        'tax8': tax8,
        'total': totalWithTax,
        'repaymentEnabled': _repaymentEnabled,
        'repaymentCurrent': inventoryIntValue(_repaymentCurrentController.text),
        'repaymentTotal': inventoryIntValue(_repaymentTotalController.text),
        'repaymentMonthlyAmount': inventoryIntValue(
          _repaymentAmountController.text,
        ),
        'items': itemsMap,
        'receiptId': receiptRef.id,
        'hasSavedPdf': true,
      });
      await _openBillingPdfBytes(bytes: pdfBytes, filename: pdfFileName);
      unawaited(_load());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('月次領収書を作成して保存しました'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('領収書作成失敗: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      _releasePdfWindow();
      if (mounted) setState(() => _saving = false);
    }
  }

  Map<String, dynamic> _invoiceData(
    String id,
    String invoiceNo,
    int invoiceSeq,
    DateTime issuedAt,
    DateTime billingMonth,
    String storeId,
    String storeName,
    _BillingRecipient recipient,
    List<_BillingLine> lines, {
    bool repaymentOnly = false,
  }) {
    final subtotal10 = _subtotalForRate(lines, 10);
    final subtotal8 = _subtotalForRate(lines, 8);
    final subtotal = subtotal10 + subtotal8;
    final tax10 = _taxForLines(lines, 10);
    final tax8 = _taxForLines(lines, 8);
    final dueDate = _paymentDueDateForMonth(billingMonth);
    return {
      'id': id,
      'invoiceNo': invoiceNo,
      'invoiceSeq': invoiceSeq,
      'createdAt': FieldValue.serverTimestamp(),
      'createdAtLocal': issuedAt.toIso8601String(),
      'createdBy': AppSession.nickname,
      'createdByUid': AppSession.uid,
      'createdByEmail': AppSession.email,
      'issuer': _currentIssuer.toMap(),
      'status': 'issued',
      'paymentStatus': 'unpaid',
      'caseStatus': 'open',
      'billingMode': repaymentOnly
          ? 'monthly_repayment_only'
          : 'monthly_store_type_filter',
      'billingItemTypes': repaymentOnly
          ? ['定期返済']
          : _billingTypeOrder
                .where((type) => _selectedBillingTypes.contains(type))
                .toList(),
      'billingMonth': _monthKey(billingMonth),
      'billingYear': billingMonth.year,
      'billingMonthNumber': billingMonth.month,
      'billingPeriodStartLocal': _monthStart(billingMonth).toIso8601String(),
      'billingPeriodEndLocal': _monthEnd(billingMonth).toIso8601String(),
      'paymentDueDateLocal': dueDate.toIso8601String(),
      'paymentDueText': _dateText(dueDate),
      'storeId': storeId,
      'storeName': storeName,
      'recipient': recipient.toMap(),
      'monthStoreKey': _monthStoreKey(billingMonth, storeId),
      'lineKeys': lines.map((line) => line.key).toList(),
      'subtotal': subtotal,
      'subtotal10': subtotal10,
      'subtotal8': subtotal8,
      'tax10': tax10,
      'tax8': tax8,
      'total':
          subtotal +
          tax10 +
          tax8 +
          (repaymentOnly ? _monthlyRepaymentAmount : 0),
      'repaymentEnabled': _repaymentEnabled,
      'repaymentCurrent': inventoryIntValue(_repaymentCurrentController.text),
      'repaymentTotal': inventoryIntValue(_repaymentTotalController.text),
      'repaymentMonthlyAmount': _monthlyRepaymentAmount,
      'repaymentIncludedInTotal': repaymentOnly,
      'items': lines.map((line) => line.toInvoiceMap(line.unitPrice)).toList(),
      'hasSavedPdf': true,
    };
  }

  // PDFを表示するタブは、ボタン押下の直後（ユーザー操作の直後）に先に開いておく。
  // PDF生成・Firestore読み書きの後でタブを開いたりダウンロードさせたりすると、
  // ブラウザにユーザー操作と見なされずブロックされ、エラーも出ずに何も起きない。
  html.WindowBase? _pendingPdfWindow;

  void _reservePdfWindow() {
    _releasePdfWindow();
    try {
      _pendingPdfWindow = html.window.open('pdf_loading.html', '_blank');
    } catch (_) {
      _pendingPdfWindow = null;
    }
  }

  // 失敗・中断時に、先に開いた読み込み中タブを閉じる（PDF表示済みなら何もしない）。
  void _releasePdfWindow() {
    final win = _pendingPdfWindow;
    _pendingPdfWindow = null;
    if (_isPdfWindowOpen(win)) {
      try {
        win!.close();
      } catch (_) {}
    }
  }

  // ポップアップブロック時は null や操作不能なウィンドウが返るため、例外も含めて判定する。
  bool _isPdfWindowOpen(html.WindowBase? win) {
    if (win == null) return false;
    try {
      return win.closed != true;
    } catch (_) {
      return false;
    }
  }

  // 先に開いたタブがあればそこにPDFを表示する。
  // タブを開けなかった場合（ポップアップブロック等）は Printing.sharePdf の
  // ダウンロードにフォールバックする。
  Future<void> _openBillingPdfBytes({
    required List<int> bytes,
    required String filename,
  }) async {
    final safeFileName = filename.trim().isEmpty
        ? 'document.pdf'
        : filename.trim();
    final win = _pendingPdfWindow;
    _pendingPdfWindow = null;
    if (_isPdfWindowOpen(win)) {
      final blob = html.Blob([Uint8List.fromList(bytes)], 'application/pdf');
      final url = html.Url.createObjectUrlFromBlob(blob);
      win!.location.href = pdfViewerPageUrl(url, safeFileName);
      // 新しいタブがPDFを読み込み終えるまでURLを有効にしておく。
      Future<void>.delayed(
        const Duration(minutes: 2),
        () => html.Url.revokeObjectUrl(url),
      );
      return;
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            '新しいタブを開けなかったため、PDFをダウンロードします。'
            'ブラウザでこのサイトのポップアップを許可してください',
          ),
          backgroundColor: Colors.orange,
        ),
      );
    }
    await Printing.sharePdf(
      bytes: Uint8List.fromList(bytes),
      filename: safeFileName,
    );
  }

  // スマホでは、タブが裏に回る・スリープする等で Firestore の通信が切れたまま
  // get() が応答せず、エラーも出ずにボタンがグレーのまま待ち続けることがある。
  // 一定時間で打ち切ってエラー表示し、再読み込みを促す。
  Future<DocumentSnapshot<Map<String, dynamic>>> _getBillingDoc(
    DocumentReference<Map<String, dynamic>> ref,
  ) async {
    try {
      return await ref.get().timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw Exception('通信がタイムアウトしました。ページを再読み込みしてから、もう一度お試しください');
    }
  }

  Future<void> _openInvoicePdf(_BillingInvoiceSummary invoice) async {
    await _openSavedBillingPdf(
      collection: AppSession.billingInvoicePdfs,
      docId: invoice.id,
      invoice: invoice,
      isCompletion: false,
      emptyMessage: '保存済み請求書PDFがありません',
    );
  }

  Future<void> _regenerateInvoicePdf(_BillingInvoiceSummary invoice) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('請求書PDFを再生成しますか？'),
        content: Text(
          '${invoice.invoiceNo} の保存済みPDFを、現在のレイアウトで置き換えます。'
          '\n請求番号・請求データ・金額は変更しません。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('再生成する'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _saving = true);
    _reservePdfWindow();
    try {
      final invoiceDoc = await _getBillingDoc(
        AppSession.billingInvoices.doc(invoice.id),
      );
      final data = invoiceDoc.data();
      if (data == null) throw Exception('請求書データが見つかりません');
      final lines = _BillingLine.fromInvoiceItems(data['items']);
      final includesRepayment =
          invoice.billingMode == 'manual' ||
          invoice.billingMode == 'monthly_repayment_only';
      final repaymentAddition = includesRepayment && invoice.repaymentEnabled
          ? invoice.repaymentMonthlyAmount
          : 0;
      final calculatedTotal =
          _subtotalForRate(lines, 10) +
          _subtotalForRate(lines, 8) +
          _taxForLines(lines, 10) +
          _taxForLines(lines, 8) +
          repaymentAddition;
      if (calculatedTotal != inventoryIntValue(data['total'])) {
        throw Exception('保存済みの請求金額と明細が一致しません。請求編集で内容を確認してください');
      }
      final recipientRaw = data['recipient'];
      final recipient = _BillingRecipient.fromMap(
        recipientRaw is Map
            ? Map<String, dynamic>.from(
                recipientRaw.map(
                  (key, value) => MapEntry(key.toString(), value),
                ),
              )
            : <String, dynamic>{},
      );
      final savedPdfRef = AppSession.billingInvoicePdfs.doc(invoice.id);
      final fileName = buildPdfFileName(
        documentType: '請求書',
        storeName: invoice.storeName,
        periodEnd: pdfBillingMonth(
          (data['billingMonth'] ?? invoice.billingMonth).toString(),
        ),
        issuedAt: _dateFromLocalField(data, 'pdfDateLocal', invoice.createdAt),
      );
      final pdfBytes = await _buildBillingPdf(
        kind: _BillingPdfKind.invoice,
        assets: await _loadPdfAssets(),
        no: invoice.invoiceNo,
        date: _dateFromLocalField(data, 'pdfDateLocal', invoice.createdAt),
        billingMonth: _billingMonthFromData(data, invoice),
        storeName: invoice.storeName,
        billingTypeText: invoice.billingItemTypesText,
        recipient: recipient,
        paymentDueTextOverride: (data['paymentDueText'] ?? '').toString(),
        repaymentEnabled: invoice.repaymentEnabled,
        repaymentCurrent: invoice.repaymentCurrent,
        repaymentTotal: invoice.repaymentTotal,
        repaymentMonthlyAmount: invoice.repaymentMonthlyAmount,
        lines: lines,
        includeRepaymentInTotal: includesRepayment,
      );
      await savedPdfRef.set({
        'invoiceId': invoice.id,
        'invoiceNo': invoice.invoiceNo,
        'pdfBase64': base64Encode(pdfBytes),
        'pdfFileName': fileName,
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedAtLocal': DateTime.now().toIso8601String(),
        'updatedBy': AppSession.nickname,
      }, SetOptions(merge: true));
      await _openBillingPdfBytes(bytes: pdfBytes, filename: fileName);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('請求書PDFを再生成しました')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('請求書PDFの再生成に失敗: $e')));
      }
    } finally {
      _releasePdfWindow();
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openReceiptPdf(_BillingInvoiceSummary invoice) async {
    if (invoice.receiptId.isEmpty) return;
    final label = invoice.isShuryoshuu ? '領収書' : '受領書';
    await _openSavedBillingPdf(
      collection: AppSession.billingReceiptPdfs,
      docId: invoice.receiptId,
      invoice: invoice,
      isCompletion: true,
      emptyMessage: '保存済み${label}PDFがありません',
    );
  }

  Future<void> _openSavedBillingPdf({
    required CollectionReference<Map<String, dynamic>> collection,
    required String docId,
    required _BillingInvoiceSummary invoice,
    required bool isCompletion,
    required String emptyMessage,
  }) async {
    _reservePdfWindow();
    try {
      final doc = await _getBillingDoc(collection.doc(docId));
      final data = doc.data() ?? <String, dynamic>{};
      final raw = (data['pdfBase64'] ?? '').toString();
      if (raw.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(emptyMessage), backgroundColor: Colors.orange),
        );
        return;
      }
      await _openBillingPdfBytes(
        bytes: base64Decode(raw),
        filename: await _savedBillingPdfName(
          invoice: invoice,
          saved: data,
          isCompletion: isCompletion,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('PDFを開けません: $e'), backgroundColor: Colors.red),
      );
    } finally {
      _releasePdfWindow();
    }
  }

  Future<void> _createReceipt(_BillingInvoiceSummary invoice) async {
    if (invoice.receiptId.isNotEmpty) {
      await _openReceiptPdf(invoice);
      return;
    }
    if (!await _ensureIssuerReady()) return;
    if (!mounted) return;
    var selectedKind = _BillingPdfKind.receipt;
    var paymentMethod = '振込';
    String? completionError;
    final paidDate = TextEditingController(
      text: _dateInputText(DateTime.now()),
    );
    final paidAmount = TextEditingController(text: invoice.total.toString());
    final paymentMemo = TextEditingController();
    final input = await showDialog<_BillingCompletionInput>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('入金確認・完了書類の発行'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('請求書 ${invoice.invoiceNo} / ￥${_yen(invoice.total)}'),
                  const SizedBox(height: 12),
                  SegmentedButton<_BillingPdfKind>(
                    segments: const [
                      ButtonSegment(
                        value: _BillingPdfKind.receipt,
                        label: Text('受領書'),
                      ),
                      ButtonSegment(
                        value: _BillingPdfKind.shuryoshuu,
                        label: Text('領収書'),
                      ),
                    ],
                    selected: {selectedKind},
                    onSelectionChanged: (values) =>
                        setDialogState(() => selectedKind = values.first),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: paidDate,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: '入金日（例：2026-10-20）',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: paidAmount,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: '入金額',
                    ),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: paymentMethod,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: '支払方法',
                    ),
                    items: const [
                      DropdownMenuItem(value: '振込', child: Text('振込')),
                      DropdownMenuItem(value: '現金', child: Text('現金')),
                      DropdownMenuItem(value: 'カード', child: Text('カード')),
                      DropdownMenuItem(value: 'その他', child: Text('その他')),
                    ],
                    onChanged: (value) =>
                        paymentMethod = value ?? paymentMethod,
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: paymentMemo,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: '入金メモ（任意）',
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'この案件では受領書・領収書のどちらか一方だけを発行できます。',
                    style: TextStyle(fontSize: 12, color: Colors.deepOrange),
                  ),
                  if (completionError != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      completionError!,
                      style: const TextStyle(color: Colors.red),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('キャンセル'),
            ),
            ElevatedButton(
              onPressed: () {
                final date = _parseOptionalDateInput(paidDate.text);
                final amount = inventoryIntValue(paidAmount.text);
                if (date == null) {
                  setDialogState(() => completionError = '入金日を正しく入力してください');
                  return;
                }
                if (amount != invoice.total) {
                  setDialogState(
                    () => completionError =
                        '完了にするには請求額 ￥${_yen(invoice.total)} と同額を入力してください',
                  );
                  return;
                }
                Navigator.of(ctx).pop(
                  _BillingCompletionInput(
                    kind: selectedKind,
                    paidAt: date,
                    amount: amount,
                    method: paymentMethod,
                    memo: paymentMemo.text.trim(),
                  ),
                );
              },
              child: const Text('入金確認して発行'),
            ),
          ],
        ),
      ),
    );
    paidDate.dispose();
    paidAmount.dispose();
    paymentMemo.dispose();
    if (input == null) return;

    setState(() => _saving = true);
    _reservePdfWindow();
    try {
      final invoiceDoc = await _getBillingDoc(
        AppSession.billingInvoices.doc(invoice.id),
      );
      final invoiceData = invoiceDoc.data();
      if (invoiceData == null) throw Exception('請求書データが見つかりません');
      final lines = _BillingLine.fromInvoiceItems(invoiceData['items']);
      final recipient = _BillingRecipient.fromMap(
        invoiceData['recipient'] is Map
            ? Map<String, dynamic>.from(
                (invoiceData['recipient'] as Map).map(
                  (k, v) => MapEntry(k.toString(), v),
                ),
              )
            : <String, dynamic>{},
      );
      final issuedAt = DateTime.now();
      final assets = await _loadPdfAssets();
      final pdfBytes = await _buildBillingPdf(
        kind: input.kind,
        assets: assets,
        no: invoice.invoiceNo,
        date: issuedAt,
        billingMonth: invoice.billingMonthDate,
        storeName: invoice.storeName,
        billingTypeText: invoice.billingItemTypesText,
        recipient: recipient,
        paymentDueTextOverride: null,
        repaymentEnabled: invoice.repaymentEnabled,
        repaymentCurrent: invoice.repaymentCurrent,
        repaymentTotal: invoice.repaymentTotal,
        repaymentMonthlyAmount: invoice.repaymentMonthlyAmount,
        lines: lines,
        includeRepaymentInTotal:
            invoice.billingMode == 'monthly_repayment_only',
        issuerOverride: _issuerSnapshot(invoiceData),
      );
      final receiptRef = AppSession.billingReceipts.doc();
      final documentLabel = input.kind == _BillingPdfKind.shuryoshuu
          ? '領収書'
          : '受領書';
      final documentKind = input.kind == _BillingPdfKind.shuryoshuu
          ? 'shuryoshuu'
          : 'receipt';
      final receiptData = <String, dynamic>{
        'id': receiptRef.id,
        'invoiceId': invoice.id,
        'invoiceNo': invoice.invoiceNo,
        'invoiceSeq': invoice.invoiceSeq,
        'billingMonth': invoice.billingMonth,
        'storeId': invoice.storeId,
        'storeName': invoice.storeName,
        'recipient': recipient.toMap(),
        'monthStoreKey': invoice.monthStoreKey,
        'createdAt': FieldValue.serverTimestamp(),
        'createdAtLocal': issuedAt.toIso8601String(),
        'createdBy': AppSession.nickname,
        'createdByUid': AppSession.uid,
        'createdByEmail': AppSession.email,
        'issuer': (_issuerSnapshot(invoiceData) ?? _currentIssuer).toMap(),
        'billingMode': 'linked_$documentKind',
        'documentKind': documentKind,
        'paymentStatus': 'paid',
        'paidAtLocal': input.paidAt.toIso8601String(),
        'paidAmount': input.amount,
        'paymentMethod': input.method,
        'paymentMemo': input.memo,
        'status': 'issued',
        'subtotal': invoice.subtotal,
        'tax10': invoice.tax10,
        'tax8': invoice.tax8,
        'total': invoice.total,
        'repaymentEnabled': invoice.repaymentEnabled,
        'repaymentCurrent': invoice.repaymentCurrent,
        'repaymentTotal': invoice.repaymentTotal,
        'repaymentMonthlyAmount': invoice.repaymentMonthlyAmount,
        'items': invoiceData['items'],
        'hasSavedPdf': true,
      };
      final receiptPdfRef = AppSession.billingReceiptPdfs.doc(receiptRef.id);
      final pdfFileName = buildPdfFileName(
        documentType: documentLabel,
        storeName: invoice.storeName,
        periodEnd: pdfBillingMonth(invoice.billingMonth),
        issuedAt: issuedAt,
      );
      final receiptPdfData = <String, dynamic>{
        'receiptId': receiptRef.id,
        'invoiceId': invoice.id,
        'invoiceNo': invoice.invoiceNo,
        'invoiceSeq': invoice.invoiceSeq,
        'billingMonth': invoice.billingMonth,
        'storeId': invoice.storeId,
        'storeName': invoice.storeName,
        'recipient': recipient.toMap(),
        'monthStoreKey': invoice.monthStoreKey,
        'createdAt': FieldValue.serverTimestamp(),
        'createdAtLocal': issuedAt.toIso8601String(),
        'createdBy': AppSession.nickname,
        'createdByUid': AppSession.uid,
        'createdByEmail': AppSession.email,
        'documentKind': documentKind,
        'pdfBase64': base64Encode(pdfBytes),
        'pdfFileName': pdfFileName,
      };
      final invoiceUpdate = <String, dynamic>{
        'receiptId': receiptRef.id,
        'receiptCreatedAt': FieldValue.serverTimestamp(),
        'receiptCreatedAtLocal': issuedAt.toIso8601String(),
        'paymentStatus': 'paid',
        'caseStatus': 'completed',
        'completionDocumentKind': documentKind,
        'paidAtLocal': input.paidAt.toIso8601String(),
        'paidAmount': input.amount,
        'paymentMethod': input.method,
        'paymentMemo': input.memo,
      };
      final auditRef = AppSession.billingAuditLogs.doc();
      final auditData = <String, dynamic>{
        'action': 'payment_confirmed_and_document_issued',
        'invoiceId': invoice.id,
        'invoiceNo': invoice.invoiceNo,
        'documentKind': documentKind,
        'paidAtLocal': input.paidAt.toIso8601String(),
        'paidAmount': input.amount,
        'paymentMethod': input.method,
        'createdAt': FieldValue.serverTimestamp(),
        'createdAtLocal': DateTime.now().toIso8601String(),
        'createdBy': AppSession.nickname,
        'createdByUid': AppSession.uid,
        'createdByEmail': AppSession.email,
      };
      final invoiceRef = AppSession.billingInvoices.doc(invoice.id);
      await FirebaseFirestore.instance.runTransaction((transaction) async {
        final latestInvoice = await transaction.get(invoiceRef);
        if (!latestInvoice.exists ||
            (latestInvoice.data()?['receiptId'] ?? '').toString().isNotEmpty) {
          throw Exception('この請求案件はすでに完了しています');
        }
        transaction.set(receiptRef, receiptData);
        transaction.set(receiptPdfRef, receiptPdfData);
        transaction.update(invoiceRef, invoiceUpdate);
        transaction.set(auditRef, auditData);
      });
      await _openBillingPdfBytes(bytes: pdfBytes, filename: pdfFileName);
      unawaited(_load());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$documentLabelを作成し、入金済みとして完了しました'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('受領書作成失敗: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      _releasePdfWindow();
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<Uint8List> _buildBillingPdf({
    required _BillingPdfKind kind,
    required _BillingPdfAssets assets,
    required String no,
    required DateTime date,
    required DateTime? billingMonth,
    required String storeName,
    required String billingTypeText,
    required _BillingRecipient recipient,
    String? paymentDueTextOverride,
    required bool repaymentEnabled,
    required int repaymentCurrent,
    required int repaymentTotal,
    required int repaymentMonthlyAmount,
    required List<_BillingLine> lines,
    // 任意書類と返済のみの月次請求では、返済額を合計に含める。
    bool includeRepaymentInTotal = false,
    _BillingIssuerProfile? issuerOverride,
  }) async {
    final issuer = issuerOverride ?? _currentIssuer;
    final useRestartBranding = AppSession.isSuperAdmin;
    final pdf = pw.Document();
    final isInvoice = kind == _BillingPdfKind.invoice;
    final isShuryoshuu = kind == _BillingPdfKind.shuryoshuu;
    // 受領書・領収書は内容・レイアウトが同一で、名称と関連文言のみが異なる。
    final docNoun = isInvoice ? '請求書' : (isShuryoshuu ? '領収書' : '受領書');
    final actionNoun = isInvoice ? '発行' : (isShuryoshuu ? '領収' : '受領');
    final subtotal10 = _subtotalForRate(lines, 10);
    final subtotal8 = _subtotalForRate(lines, 8);
    final subtotal = subtotal10 + subtotal8;
    final tax10 = _taxForLines(lines, 10);
    final tax8 = _taxForLines(lines, 8);
    final repaymentAddition = includeRepaymentInTotal && repaymentEnabled
        ? repaymentMonthlyAmount
        : 0;
    final total = subtotal + tax10 + tax8 + repaymentAddition;
    final repaymentOnly = lines.isEmpty && repaymentAddition > 0;
    final title = isInvoice ? 'ご請求書' : docNoun;
    final mascot = isInvoice ? assets.mascotInvoice : assets.mascotReceipt;
    final effectivePaymentDueText =
        (paymentDueTextOverride ?? '').trim().isNotEmpty
        ? (paymentDueTextOverride ?? '').trim()
        : (billingMonth != null ? _paymentDueTextForMonth(billingMonth) : '-');

    final lineChunks = <List<_BillingLine>>[];
    if (lines.isEmpty) {
      lineChunks.add(const <_BillingLine>[]);
    } else {
      for (var i = 0; i < lines.length; i += 6) {
        final end = i + 6 > lines.length ? lines.length : i + 6;
        lineChunks.add(lines.sublist(i, end));
      }
    }

    for (var pageIndex = 0; pageIndex < lineChunks.length; pageIndex++) {
      final pageLines = lineChunks[pageIndex];
      final pageText = lineChunks.length <= 1
          ? ''
          : '${pageIndex + 1} / ${lineChunks.length} ページ';
      final isLastPage = pageIndex == lineChunks.length - 1;
      pdf.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: pw.EdgeInsets.zero,
          theme: pw.ThemeData.withFont(
            base: assets.font,
            bold: assets.boldFont,
          ),
          build: (_) => pw.Stack(
            children: [
              _billingPdfBackground(
                assets.logo,
                mascot,
                showRestartLogo: useRestartBranding,
              ),
              pw.Positioned(
                left: 58,
                right: 58,
                top: 52,
                bottom: 42,
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                  children: [
                    pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Container(
                          width: 250,
                          child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.start,
                            children: [
                              pw.Text(
                                title,
                                style: pw.TextStyle(
                                  font: assets.boldFont,
                                  fontSize: 32,
                                  color: PdfColor.fromHex('#2D2522'),
                                ),
                              ),
                              if (pageText.isNotEmpty)
                                pw.Text(
                                  pageText,
                                  style: const pw.TextStyle(fontSize: 9),
                                ),
                              if (isInvoice)
                                pw.Text(
                                  'Invoice',
                                  style: pw.TextStyle(
                                    fontSize: 12,
                                    color: PdfColor.fromHex('#5F5A56'),
                                  ),
                                ),
                              pw.Container(
                                width: 160,
                                height: 2,
                                margin: const pw.EdgeInsets.only(top: 6),
                                color: PdfColor.fromHex('#5A4A40'),
                              ),
                            ],
                          ),
                        ),
                        pw.Spacer(),
                        pw.Container(
                          width: 180,
                          child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.end,
                            children: [
                              pw.Text(
                                '$actionNoun日：${_dateText(date)}',
                                style: const pw.TextStyle(fontSize: 9),
                              ),
                              pw.Text(
                                '${docNoun}No. $no',
                                style: const pw.TextStyle(fontSize: 9),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    pw.SizedBox(height: 24),
                    pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Expanded(
                          child: _billingAddressBlock(
                            title: recipient.name.isEmpty
                                ? '$storeName 様'
                                : recipient.name,
                            lines: recipient.pdfLines,
                            dotColor: PdfColor.fromHex('#2B9BDA'),
                            fontBold: assets.boldFont,
                          ),
                        ),
                        pw.SizedBox(width: 28),
                        pw.Expanded(
                          child: pw.Container(
                            height: 110,
                            child: pw.Stack(
                              children: [
                                _billingAddressBlock(
                                  title: issuer.name,
                                  lines: issuer.pdfAddressLines,
                                  dotColor: PdfColor.fromHex('#E785A1'),
                                  fontBold: assets.boldFont,
                                ),
                                if (useRestartBranding)
                                  pw.Positioned(
                                    right: 6,
                                    top: 48,
                                    child: pw.Opacity(
                                      opacity: 0.92,
                                      child: pw.Image(
                                        assets.stamp,
                                        width: 59.5,
                                        height: 59.5,
                                        fit: pw.BoxFit.contain,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    pw.SizedBox(height: 10),
                    pw.Container(
                      margin: const pw.EdgeInsets.symmetric(horizontal: 8),
                      padding: const pw.EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 8,
                      ),
                      decoration: pw.BoxDecoration(
                        color: PdfColor.fromHex('#FFF1F3'),
                        borderRadius: pw.BorderRadius.circular(2),
                      ),
                      child: pw.Text(
                        isInvoice
                            ? '平素は格別のお引き立てを賜り、誠にありがとうございます。\n下記の通りご請求申し上げます。'
                            : '平素は格別のお引き立てを賜り、誠にありがとうございます。\n下記の内容を$actionNounいたしました。',
                        style: const pw.TextStyle(
                          fontSize: 10.2,
                          lineSpacing: 5,
                        ),
                      ),
                    ),
                    pw.SizedBox(height: 12),
                    pw.Row(
                      children: [
                        pw.Expanded(
                          child: _billingAmountBox(
                            repaymentOnly
                                ? (isInvoice ? 'ご請求金額' : '$actionNoun金額')
                                : (isInvoice
                                      ? 'ご請求金額(税込10%)'
                                      : '$actionNoun金額(税込10%)'),
                            total,
                            assets.boldFont,
                          ),
                        ),
                        pw.SizedBox(width: 34),
                        pw.Expanded(
                          child: _billingDateBox(
                            isInvoice ? 'お支払期限' : '$actionNoun日',
                            isInvoice
                                ? effectivePaymentDueText
                                : _dateText(date),
                            assets.boldFont,
                          ),
                        ),
                      ],
                    ),
                    pw.SizedBox(height: 9),
                    pw.Container(
                      padding: const pw.EdgeInsets.symmetric(horizontal: 8),
                      child: pw.Text(
                        repaymentEnabled
                            ? '宛先：$storeName　種別：$billingTypeText　対象期間：${billingMonth != null ? _periodText(billingMonth) : '指定なし'}　定期返済：第$repaymentCurrent回 / 全$repaymentTotal回　毎月 ￥${_yen(repaymentMonthlyAmount)}'
                            : '宛先：$storeName　種別：$billingTypeText　対象期間：${billingMonth != null ? _periodText(billingMonth) : '指定なし'}',
                        style: pw.TextStyle(
                          font: assets.boldFont,
                          fontSize: 9.0,
                        ),
                      ),
                    ),
                    pw.SizedBox(height: 6),
                    _billingPdfTable(
                      pageLines,
                      assets.boldFont,
                      repaymentAmount: repaymentOnly ? repaymentAddition : 0,
                    ),
                    if (isLastPage) ...[
                      pw.SizedBox(height: 8),
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.end,
                        children: [
                          _billingTotalsBox(
                            subtotal,
                            tax10,
                            tax8,
                            total,
                            assets.boldFont,
                            repaymentAddition: repaymentAddition,
                          ),
                        ],
                      ),
                      pw.SizedBox(height: 12),
                      if (isInvoice) _billingBankInfo(assets.boldFont, issuer),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    return pdf.save();
  }

  pw.Widget _billingPdfBackground(
    pw.MemoryImage logo,
    pw.MemoryImage mascot, {
    required bool showRestartLogo,
  }) {
    final sky = PdfColor.fromHex('#DDF4FF');
    final green = PdfColor.fromHex('#8FD35F');
    final brown = PdfColor.fromHex('#5A4A40');
    return pw.FullPage(
      ignoreMargins: true,
      child: pw.Stack(
        children: [
          pw.Positioned(
            left: 0,
            top: 0,
            right: 0,
            bottom: PdfPageFormat.a4.height - 84,
            child: pw.Container(color: sky),
          ),
          pw.Positioned(
            left: -18,
            top: 24,
            right: -18,
            child: pw.Container(
              height: 28,
              decoration: pw.BoxDecoration(
                color: PdfColors.white,
                borderRadius: pw.BorderRadius.circular(50),
              ),
            ),
          ),
          for (final d in const [
            [65.0, 26.0, 8.0],
            [205.0, 56.0, 7.0],
            [310.0, 22.0, 5.0],
            [442.0, 42.0, 4.5],
            [516.0, 20.0, 4.0],
          ])
            pw.Positioned(
              left: d[0],
              top: d[1],
              child: pw.Container(
                width: d[2] * 2,
                height: d[2] * 2,
                decoration: const pw.BoxDecoration(
                  color: PdfColors.white,
                  shape: pw.BoxShape.circle,
                ),
              ),
            ),
          pw.Positioned(
            left: 0,
            top: PdfPageFormat.a4.height - 104,
            right: 0,
            bottom: 0,
            child: pw.Container(color: PdfColors.white),
          ),
          pw.Positioned(
            left: 78,
            bottom: 28,
            right: 78,
            child: pw.Container(
              height: 38,
              decoration: pw.BoxDecoration(
                color: green,
                borderRadius: pw.BorderRadius.circular(45),
              ),
            ),
          ),
          pw.Positioned(
            left: 0,
            top: PdfPageFormat.a4.height - 34,
            right: 0,
            bottom: 0,
            child: pw.Container(color: brown),
          ),
          pw.Positioned(left: 92, bottom: 38, child: _billingFlowers()),
          pw.Positioned(
            left: 340,
            bottom: 36,
            child: _billingFlowers(small: true),
          ),
          pw.Positioned(
            right: 86,
            bottom: 31,
            child: pw.Opacity(
              opacity: 0.92,
              child: pw.Image(
                mascot,
                width: 56,
                height: 56,
                fit: pw.BoxFit.contain,
              ),
            ),
          ),
          if (showRestartLogo)
            pw.Positioned(
              left: 205,
              right: 205,
              bottom: 13,
              child: pw.Container(
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: pw.BoxDecoration(
                  color: PdfColors.white,
                  borderRadius: pw.BorderRadius.circular(16),
                ),
                child: pw.Image(logo, height: 30, fit: pw.BoxFit.contain),
              ),
            ),
          pw.Positioned(
            left: 84,
            bottom: 10,
            child: pw.Row(
              children: [
                _billingDot(PdfColor.fromHex('#F5A000'), 5),
                pw.SizedBox(width: 18),
                _billingDot(PdfColor.fromHex('#E4007F'), 4),
                pw.SizedBox(width: 18),
                _billingDot(PdfColor.fromHex('#9ED8F6'), 5),
              ],
            ),
          ),
          pw.Positioned(
            right: 82,
            bottom: 11,
            child: pw.Row(
              children: [
                _billingDot(PdfColor.fromHex('#F7C6D8'), 4),
                pw.SizedBox(width: 18),
                _billingDot(PdfColor.fromHex('#FFCE4A'), 5),
                pw.SizedBox(width: 18),
                _billingDot(PdfColors.white, 3.5),
              ],
            ),
          ),
        ],
      ),
    );
  }

  pw.Widget _billingFlowers({bool small = false}) {
    final scale = small ? 0.72 : 1.0;
    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.end,
      children: [
        _billingFlower(PdfColor.fromHex('#E4007F'), 19 * scale),
        pw.SizedBox(width: 6 * scale),
        _billingFlower(PdfColor.fromHex('#FFCE4A'), 26 * scale),
        pw.SizedBox(width: 6 * scale),
        _billingFlower(PdfColor.fromHex('#2B9BDA'), 15 * scale),
      ],
    );
  }

  pw.Widget _billingFlower(PdfColor color, double h) => pw.Container(
    width: 10,
    height: h,
    child: pw.Stack(
      children: [
        pw.Positioned(
          left: 4.5,
          bottom: 0,
          child: pw.Container(
            width: 1.2,
            height: h,
            color: PdfColor.fromHex('#59483F'),
          ),
        ),
        pw.Positioned(
          left: 1.5,
          top: 0,
          child: pw.Container(
            width: 7,
            height: 7,
            decoration: pw.BoxDecoration(
              color: color,
              shape: pw.BoxShape.circle,
            ),
          ),
        ),
      ],
    ),
  );

  pw.Widget _billingDot(PdfColor color, double size) => pw.Container(
    width: size,
    height: size,
    decoration: pw.BoxDecoration(color: color, shape: pw.BoxShape.circle),
  );

  pw.Widget _billingAddressBlock({
    required String title,
    required List<String> lines,
    required PdfColor dotColor,
    required pw.Font fontBold,
  }) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            pw.Container(width: 140, height: 1, color: PdfColors.grey600),
            _billingDot(dotColor, 6),
          ],
        ),
        pw.SizedBox(height: 9),
        for (final line in lines)
          pw.Text(line, style: const pw.TextStyle(fontSize: 8.8)),
        pw.SizedBox(height: 12),
        pw.Text(title, style: pw.TextStyle(font: fontBold, fontSize: 10.5)),
      ],
    );
  }

  pw.Widget _billingAmountBox(
    String label,
    int total,
    pw.Font fontBold,
  ) => pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          pw.Text(label, style: pw.TextStyle(font: fontBold, fontSize: 9.5)),
          pw.SizedBox(width: 8),
          pw.Expanded(child: pw.Container(height: 1, color: PdfColors.grey600)),
          _billingDot(PdfColor.fromHex('#E4007F'), 6),
        ],
      ),
      pw.SizedBox(height: 5),
      pw.Text(
        '￥${_yen(total)}',
        style: pw.TextStyle(font: fontBold, fontSize: 18),
      ),
    ],
  );

  pw.Widget _billingDateBox(
    String label,
    String date,
    pw.Font fontBold,
  ) => pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          pw.Text(label, style: pw.TextStyle(font: fontBold, fontSize: 9.5)),
          pw.SizedBox(width: 8),
          pw.Expanded(child: pw.Container(height: 1, color: PdfColors.grey600)),
          _billingDot(PdfColor.fromHex('#9ED8F6'), 6),
        ],
      ),
      pw.SizedBox(height: 5),
      pw.Text(date, style: pw.TextStyle(font: fontBold, fontSize: 12)),
    ],
  );

  pw.Widget _billingPdfTable(
    List<_BillingLine> rows,
    pw.Font fontBold, {
    int repaymentAmount = 0,
  }) {
    return pw.Table(
      border: pw.TableBorder.symmetric(
        inside: const pw.BorderSide(color: PdfColors.grey500, width: .45),
        outside: pw.BorderSide.none,
      ),
      columnWidths: const {
        0: pw.FlexColumnWidth(2.2),
        1: pw.FlexColumnWidth(.65),
        2: pw.FlexColumnWidth(.6),
        3: pw.FlexColumnWidth(.7),
        4: pw.FlexColumnWidth(1.35),
        5: pw.FlexColumnWidth(1.9),
      },
      children: [
        pw.TableRow(
          decoration: pw.BoxDecoration(color: PdfColor.fromHex('#F9C5C8')),
          children: ['商品名', '数量', '単位', '税率', '単価', '金額']
              .map(
                (e) => pw.Padding(
                  padding: const pw.EdgeInsets.all(5),
                  child: pw.Text(
                    e,
                    style: pw.TextStyle(font: fontBold, fontSize: 8.2),
                    textAlign: pw.TextAlign.center,
                  ),
                ),
              )
              .toList(),
        ),
        for (int i = 0; i < rows.length; i++)
          pw.TableRow(
            decoration: i.isOdd
                ? pw.BoxDecoration(color: PdfColor.fromHex('#FDE8E9'))
                : null,
            children: [
              _billingPdfCell('${rows[i].itemName}（コード:${rows[i].itemCode}）'),
              _billingPdfCell('${rows[i].qty}', right: true),
              _billingPdfCell('個', center: true),
              _billingPdfCell('${rows[i].taxRate}%', center: true),
              _billingPdfCell('￥${_yen(rows[i].unitPrice)}', right: true),
              _billingPdfCell('￥${_yen(rows[i].amount)}', right: true),
            ],
          ),
        if (repaymentAmount > 0)
          pw.TableRow(
            children: [
              _billingPdfCell('定期返済'),
              _billingPdfCell('1', right: true),
              _billingPdfCell('回', center: true),
              _billingPdfCell('-', center: true),
              _billingPdfCell('￥${_yen(repaymentAmount)}', right: true),
              _billingPdfCell('￥${_yen(repaymentAmount)}', right: true),
            ],
          ),
      ],
    );
  }

  pw.Widget _billingPdfCell(
    String text, {
    bool center = false,
    bool right = false,
  }) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 4.5),
    child: pw.Text(
      text,
      style: const pw.TextStyle(fontSize: 8),
      textAlign: right
          ? pw.TextAlign.right
          : center
          ? pw.TextAlign.center
          : pw.TextAlign.left,
    ),
  );

  pw.Widget _billingTotalsBox(
    int subtotal,
    int tax10,
    int tax8,
    int total,
    pw.Font fontBold, {
    int repaymentAddition = 0,
  }) {
    pw.Widget row(
      String label,
      int value, {
      bool bold = false,
      bool fill = false,
    }) => pw.Container(
      color: fill ? PdfColor.fromHex('#F9C5C8') : null,
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            label,
            style: pw.TextStyle(
              font: bold ? fontBold : null,
              fontSize: bold ? 9.5 : 8.8,
            ),
          ),
          pw.Text(
            '￥${_yen(value)}',
            style: pw.TextStyle(
              font: bold ? fontBold : null,
              fontSize: bold ? 9.5 : 8.8,
            ),
          ),
        ],
      ),
    );
    return pw.Container(
      width: 196,
      child: pw.Column(
        children: [
          row('小計', subtotal),
          row('消費税(10%)', tax10),
          row('消費税(8%)', tax8),
          if (repaymentAddition > 0) row('定期返済（毎月返済額）', repaymentAddition),
          row('合計', total, bold: true, fill: true),
        ],
      ),
    );
  }

  pw.Widget _billingBankInfo(pw.Font fontBold, _BillingIssuerProfile issuer) =>
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Expanded(
            child: _billingBankBlock(
              'お振込先',
              issuer.primaryBankLines,
              PdfColor.fromHex('#D86510'),
              fontBold,
            ),
          ),
          if (issuer.secondaryBankLines.isNotEmpty) ...[
            pw.SizedBox(width: 24),
            pw.Expanded(
              child: _billingBankBlock(
                'お振込み先２',
                issuer.secondaryBankLines,
                PdfColor.fromHex('#2B9BDA'),
                fontBold,
              ),
            ),
          ],
        ],
      );

  pw.Widget _billingBankBlock(
    String title,
    List<String> lines,
    PdfColor color,
    pw.Font fontBold,
  ) => pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.Row(
        children: [
          pw.Container(width: 5, height: 5, color: color),
          pw.SizedBox(width: 3),
          pw.Text(title, style: pw.TextStyle(font: fontBold, fontSize: 8.5)),
        ],
      ),
      for (final line in lines)
        pw.Text(line, style: const pw.TextStyle(fontSize: 8)),
      pw.Text(
        '※恐れ入りますが、振込手数料はご負担願います。',
        style: const pw.TextStyle(fontSize: 6.3),
      ),
    ],
  );

  Future<bool> _ensureIssuerReady() async {
    if (!_isPersonalBilling || (_issuerProfile?.isComplete ?? false)) {
      return true;
    }
    await _editIssuerProfile();
    return _issuerProfile?.isComplete ?? false;
  }

  Future<void> _editIssuerProfile() async {
    final initial =
        _issuerProfile ??
        (AppSession.isSuperAdmin
            ? _BillingIssuerProfile.reStart
            : const _BillingIssuerProfile(
                name: '',
                documentPrefix: 'INV',
                postal: '',
                address1: '',
                address2: '',
                registrationNumber: '',
                primaryBankLines: [],
              ));
    final name = TextEditingController(text: initial.name);
    final documentPrefix = TextEditingController(text: initial.documentPrefix);
    final postal = TextEditingController(text: initial.postal);
    final address1 = TextEditingController(text: initial.address1);
    final address2 = TextEditingController(text: initial.address2);
    final registration = TextEditingController(
      text: initial.registrationNumber,
    );
    final bank = TextEditingController(
      text: initial.primaryBankLines.join('\n'),
    );
    final bank2 = TextEditingController(
      text: initial.secondaryBankLines.join('\n'),
    );
    final result = await showDialog<_BillingIssuerProfile>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('発行者・振込先設定'),
        content: SizedBox(
          width: 620,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: '発行者名（必須）'),
                ),
                TextField(
                  controller: documentPrefix,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: '書類番号の接頭辞（例：ABC）',
                  ),
                ),
                TextField(
                  controller: postal,
                  decoration: const InputDecoration(labelText: '郵便番号'),
                ),
                TextField(
                  controller: address1,
                  decoration: const InputDecoration(labelText: '住所1'),
                ),
                TextField(
                  controller: address2,
                  decoration: const InputDecoration(labelText: '住所2・建物名'),
                ),
                TextField(
                  controller: registration,
                  decoration: const InputDecoration(labelText: '適格事業者登録番号'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: bank,
                  minLines: 3,
                  maxLines: 5,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: '振込先（必須・1行ずつ入力）',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: bank2,
                  minLines: 2,
                  maxLines: 5,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: '振込先2（任意・1行ずつ入力）',
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            onPressed: () {
              final bankLines = bank.text
                  .split('\n')
                  .map((e) => e.trim())
                  .where((e) => e.isNotEmpty)
                  .toList();
              if (name.text.trim().isEmpty || bankLines.isEmpty) return;
              Navigator.of(ctx).pop(
                _BillingIssuerProfile(
                  name: name.text.trim(),
                  documentPrefix: documentPrefix.text.trim().toUpperCase(),
                  postal: postal.text.trim(),
                  address1: address1.text.trim(),
                  address2: address2.text.trim(),
                  registrationNumber: registration.text.trim(),
                  primaryBankLines: bankLines,
                  secondaryBankLines: bank2.text
                      .split('\n')
                      .map((e) => e.trim())
                      .where((e) => e.isNotEmpty)
                      .toList(),
                ),
              );
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    for (final controller in [
      name,
      documentPrefix,
      postal,
      address1,
      address2,
      registration,
      bank,
      bank2,
    ]) {
      controller.dispose();
    }
    if (result == null) return;
    await AppSession.billingIssuerProfiles.doc(AppSession.uid).set({
      ...result.toMap(),
      'createdByUid': AppSession.uid,
      'createdByEmail': AppSession.email,
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedAtLocal': DateTime.now().toIso8601String(),
    }, SetOptions(merge: true));
    if (mounted) setState(() => _issuerProfile = result);
  }

  Future<void> _manageRecipients() async {
    final selected = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('外部・個人の宛名台帳'),
        content: SizedBox(
          width: 520,
          child: _personalRecipients.isEmpty
              ? const Text('登録済みの宛名はありません')
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final entry in _personalRecipients.values)
                      ListTile(
                        title: Text(entry.recipient.name),
                        subtitle: Text(
                          entry.type == 'individual' ? '個人' : '外部事業者',
                        ),
                        trailing: const Icon(Icons.edit_outlined),
                        onTap: () => Navigator.of(ctx).pop(entry.id),
                      ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('閉じる'),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.of(ctx).pop('__new__'),
            icon: const Icon(Icons.add),
            label: const Text('新規追加'),
          ),
        ],
      ),
    );
    if (selected == null) return;
    await _editRecipient(
      selected == '__new__' ? null : _personalRecipients[selected],
    );
  }

  Future<void> _editRecipient(_BillingRecipientEntry? existing) async {
    var type = existing?.type ?? 'external';
    final recipient =
        existing?.recipient ??
        const _BillingRecipient(
          name: '',
          postal: '',
          address1: '',
          address2: '',
        );
    final name = TextEditingController(text: recipient.name);
    final postal = TextEditingController(text: recipient.postal);
    final address1 = TextEditingController(text: recipient.address1);
    final address2 = TextEditingController(text: recipient.address2);
    final result = await showDialog<(_BillingRecipient, String)>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null ? '宛名を追加' : '宛名を編集'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'external', label: Text('外部事業者')),
                      ButtonSegment(value: 'individual', label: Text('個人')),
                    ],
                    selected: {type},
                    onSelectionChanged: (values) =>
                        setDialogState(() => type = values.first),
                  ),
                  TextField(
                    controller: name,
                    decoration: const InputDecoration(labelText: '宛名（必須）'),
                  ),
                  TextField(
                    controller: postal,
                    decoration: const InputDecoration(labelText: '郵便番号'),
                  ),
                  TextField(
                    controller: address1,
                    decoration: const InputDecoration(labelText: '住所1'),
                  ),
                  TextField(
                    controller: address2,
                    decoration: const InputDecoration(labelText: '住所2・建物名'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            if (existing != null)
              TextButton(
                onPressed: () async {
                  await AppSession.billingRecipients.doc(existing.id).set({
                    'archived': true,
                    'updatedAt': FieldValue.serverTimestamp(),
                  }, SetOptions(merge: true));
                  if (ctx.mounted) Navigator.of(ctx).pop();
                  await _load();
                },
                child: const Text('削除'),
              ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('キャンセル'),
            ),
            ElevatedButton(
              onPressed: () {
                if (name.text.trim().isEmpty) return;
                Navigator.of(ctx).pop((
                  _BillingRecipient(
                    name: name.text.trim(),
                    postal: postal.text.trim(),
                    address1: address1.text.trim(),
                    address2: address2.text.trim(),
                  ),
                  type,
                ));
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    for (final controller in [name, postal, address1, address2]) {
      controller.dispose();
    }
    if (result == null) return;
    final ref = existing == null
        ? AppSession.billingRecipients.doc()
        : AppSession.billingRecipients.doc(existing.id);
    await ref.set({
      'id': ref.id,
      'type': result.$2,
      ...result.$1.toMap(),
      'archived': false,
      'createdByUid': AppSession.uid,
      'createdByEmail': AppSession.email,
      if (existing == null) 'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedAtLocal': DateTime.now().toIso8601String(),
    }, SetOptions(merge: true));
    await _load();
  }

  // ── 入り口の2段階選択フロー ──────────────────────
  // ①書類種別（請求書/受領書/領収書）→②発行方法（月次/任意）→③対応するフォーム。

  void _backToDocKindStep() => setState(() {
    _entryDocKind = null;
    _entryIsMonthly = null;
  });

  void _backToModeStep() => setState(() => _entryIsMonthly = null);

  String _docKindLabel(_BillingPdfKind kind) => switch (kind) {
    _BillingPdfKind.invoice => '請求書',
    _BillingPdfKind.receipt => '受領書',
    _BillingPdfKind.shuryoshuu => '領収書',
  };

  IconData _docKindIcon(_BillingPdfKind kind) => switch (kind) {
    _BillingPdfKind.invoice => Icons.request_page,
    _BillingPdfKind.receipt => Icons.fact_check,
    _BillingPdfKind.shuryoshuu => Icons.receipt,
  };

  String _docKindDescription(_BillingPdfKind kind) => switch (kind) {
    _BillingPdfKind.invoice => '発注明細をもとに金額を請求する書類',
    _BillingPdfKind.receipt => '金銭の受け取りを証明する書類（受領書）',
    _BillingPdfKind.shuryoshuu => '金銭の受け取りを証明する書類（領収書）',
  };

  Widget _buildEntryFlow() {
    if (_entryDocKind == null) return _buildDocKindStep();
    if (_entryIsMonthly == null) return _buildModeStep();
    return _buildIssueStep();
  }

  Widget _buildDocKindStep() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '① 書類の種類を選択してください',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            for (final kind in _BillingPdfKind.values) ...[
              Card(
                margin: EdgeInsets.zero,
                color: const Color(0xFFFFF7FF),
                child: ListTile(
                  leading: Icon(_docKindIcon(kind)),
                  title: Text(_docKindLabel(kind)),
                  subtitle: Text(_docKindDescription(kind)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => setState(() {
                    _entryDocKind = kind;
                    _entryIsMonthly = null;
                  }),
                ),
              ),
              const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildModeStep() {
    final kind = _entryDocKind!;
    final isReceipt = kind == _BillingPdfKind.receipt;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IconButton(
                  onPressed: _backToDocKindStep,
                  icon: const Icon(Icons.arrow_back),
                  tooltip: '戻る',
                ),
                Text(
                  '② 発行方法を選択（${_docKindLabel(kind)}）',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (!_isPersonalBilling) ...[
              Card(
                margin: EdgeInsets.zero,
                color: const Color(0xFFFFF7FF),
                child: ListTile(
                  leading: const Icon(Icons.calendar_month),
                  title: const Text('月次請求（自動集計）'),
                  subtitle: Text(
                    isReceipt
                        ? '発行済み請求書一覧から個別に発行します'
                        : '対象月・店舗を選んで発注明細から自動集計します',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => setState(() => _entryIsMonthly = true),
                ),
              ),
              const SizedBox(height: 8),
            ],
            Card(
              margin: EdgeInsets.zero,
              color: const Color(0xFFFFF7FF),
              child: ListTile(
                leading: const Icon(Icons.edit_note),
                title: const Text('任意項目（手入力）'),
                subtitle: const Text('品目・数量・金額を手入力して作成します'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => setState(() => _entryIsMonthly = false),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildIssueStep() {
    final kind = _entryDocKind!;
    final monthly = _entryIsMonthly!;
    if (kind == _BillingPdfKind.receipt && monthly) {
      return _buildReceiptFromInvoiceGuide();
    }
    if (monthly) {
      return _buildMonthlyAggregationForm(kind: kind);
    }
    return _buildManualEntryLauncher(kind: kind);
  }

  Widget _buildManualEntryLauncher({required _BillingPdfKind kind}) {
    final label = _docKindLabel(kind);
    final onCreate = switch (kind) {
      _BillingPdfKind.invoice => _createManualInvoice,
      _BillingPdfKind.receipt => _createManualReceiptOnly,
      _BillingPdfKind.shuryoshuu => _createManualShuryoshuuOnly,
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IconButton(
                  onPressed: _backToModeStep,
                  icon: const Icon(Icons.arrow_back),
                  tooltip: '戻る',
                ),
                Text(
                  '③ 任意項目の$labelを作成',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text('店舗・品目・金額などを手入力して$labelを作成します。'),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _saving ? null : onCreate,
                icon: const Icon(Icons.edit_note),
                label: const Text('入力フォームを開く'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReceiptFromInvoiceGuide() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IconButton(
                  onPressed: _backToModeStep,
                  icon: const Icon(Icons.arrow_back),
                  tooltip: '戻る',
                ),
                const Text(
                  '③ 月次受領書の発行',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              '受領書は、発行済みの請求書に対して個別に発行します。\n'
              '下記の「発行済み請求書・受領書・領収書」一覧から対象の請求書を選び、'
              '「受領書作成」ボタンを押してください。',
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    final ctx = _invoicesSectionKey.currentContext;
                    if (ctx != null) {
                      Scrollable.ensureVisible(
                        ctx,
                        duration: const Duration(milliseconds: 300),
                      );
                    }
                  });
                },
                icon: const Icon(Icons.list_alt),
                label: const Text('発行済み一覧へ移動'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMonthlyAggregationForm({required _BillingPdfKind kind}) {
    final months = _availableMonths();
    final stores = _storesForMonth(_selectedMonth);
    final currentStoreMissing =
        _selectedStoreId.isNotEmpty && !stores.containsKey(_selectedStoreId);
    if (currentStoreMissing) {
      _selectedStoreId = stores.isEmpty ? '' : stores.keys.first;
    }
    final isShuryoshuu = kind == _BillingPdfKind.shuryoshuu;
    final docLabel = isShuryoshuu ? '領収書' : '請求書';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IconButton(
                  onPressed: _backToModeStep,
                  icon: const Icon(Icons.arrow_back),
                  tooltip: '戻る',
                ),
                Text(
                  '③ 月次$docLabelを作成',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: _monthKey(_selectedMonth),
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: '対象月',
                prefixIcon: Icon(Icons.calendar_month),
              ),
              items: [
                for (final month in months)
                  DropdownMenuItem(
                    value: _monthKey(month),
                    child: Text('${month.year}年${month.month}月'),
                  ),
              ],
              onChanged: (value) {
                if (value == null || value.length != 6) return;
                final year = int.tryParse(value.substring(0, 4));
                final month = int.tryParse(value.substring(4, 6));
                if (year == null || month == null) return;
                setState(() {
                  _selectedMonth = DateTime(year, month);
                  _selectedBillingLineKeys.clear();
                });
                unawaited(_loadMonthData(_selectedMonth));
              },
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: _selectedStoreId,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: '店舗',
                prefixIcon: Icon(Icons.store),
              ),
              items: [
                for (final entry in stores.entries)
                  DropdownMenuItem(value: entry.key, child: Text(entry.value)),
              ],
              onChanged: (value) => _selectStore(value ?? ''),
            ),

            const SizedBox(height: 10),
            Text(
              '$docLabelの宛名',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _recipientNameController,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: '宛名',
                hintText: '例：本店 様',
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _recipientPostalController,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: '郵便番号',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _recipientAddress1Controller,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: '住所1',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _recipientAddress2Controller,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: '住所2・建物名など',
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton.icon(
                onPressed: _saving ? null : _saveRecipientForSelectedStore,
                icon: const Icon(Icons.save),
                label: const Text('宛名を保存'),
              ),
            ),

            const SizedBox(height: 10),
            const Text('請求する種別', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final type in _billingTypeOrder)
                  FilterChip(
                    selected: _selectedBillingTypes.contains(type),
                    label: Text(type),
                    onSelected: (selected) {
                      setState(() {
                        if (selected) {
                          _selectedBillingTypes.add(type);
                        } else {
                          _selectedBillingTypes.remove(type);
                        }
                      });
                    },
                  ),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _showBilled,
              title: const Text('請求済みも表示する'),
              onChanged: (value) => setState(() => _showBilled = value),
            ),

            const Divider(height: 20),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _repaymentEnabled,
              title: const Text('定期返済あり'),
              onChanged: (value) => setState(() => _repaymentEnabled = value),
            ),
            if (_repaymentEnabled)
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _repaymentCurrentController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        labelText: '何回目',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _repaymentTotalController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        labelText: '全何回',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _repaymentAmountController,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        labelText: '毎月返済額',
                        prefixText: '￥',
                      ),
                    ),
                  ),
                ],
              ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton.icon(
                onPressed: _saving ? null : _saveRepaymentSettings,
                icon: const Icon(Icons.save),
                label: const Text('返済設定を保存'),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _invoiceCandidateLines.isEmpty
                        ? null
                        : () {
                            setState(() {
                              _selectedBillingLineKeys.addAll(
                                _invoiceCandidateLines.map((line) => line.key),
                              );
                            });
                          },
                    icon: const Icon(Icons.check_box),
                    label: const Text('表示分を全選択'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _invoiceCandidateLines.isEmpty
                        ? null
                        : () {
                            setState(() {
                              _selectedBillingLineKeys.removeAll(
                                _invoiceCandidateLines.map((line) => line.key),
                              );
                            });
                          },
                    icon: const Icon(Icons.check_box_outline_blank),
                    label: const Text('表示分を全解除'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.blue.shade50,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '対象: ${_selectedStoreName().isEmpty ? '店舗未選択' : _selectedStoreName()} / ${_periodText(_selectedMonth)}\n'
                '選択 ${_invoiceTargetLines.length}件 / 表示 ${_invoiceCandidateLines.length}件 / 合計 ￥${_yen(_targetTotal)}${_repaymentOnlyInvoice ? '（定期返済のみ）' : ''}\n'
                '税10% ￥${_yen(_targetTax10)} / 軽減8% ￥${_yen(_targetTax8)}\n'
                '締切: ${_paymentDueTextForMonth(_selectedMonth)}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed:
                    _saving ||
                        _alreadyIssuedForSelectedMonthStore ||
                        (isShuryoshuu && _invoiceTargetLines.isEmpty)
                    ? null
                    : (isShuryoshuu
                          ? _createMonthlyShuryoshuu
                          : _createInvoice),
                icon: const Icon(Icons.picture_as_pdf),
                label: Text(
                  _selectedBillingTypes.isEmpty && !_repaymentOnlyInvoice
                      ? '種別を選択してください'
                      : _repaymentOnlyInvoice && !isShuryoshuu
                      ? '定期返済のみで請求書PDF作成'
                      : '選択種別で${docLabel}PDF作成',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  TextEditingController _billingControllerFor({
    required Map<String, TextEditingController> controllers,
    required String key,
    required int initialValue,
  }) {
    return controllers.putIfAbsent(key, () {
      final controller = TextEditingController(
        text: initialValue > 0 ? initialValue.toString() : '',
      );
      controller.addListener(() {
        if (mounted) setState(() {});
      });
      return controller;
    });
  }

  Widget _buildLineCard(_BillingLine line) {
    final priceKey = _priceKeyFor(line);
    final rateKey = _purchaseRateKeyFor(line);
    final fallbackPrice = _billingPrices[priceKey]?.unitPrice ?? 0;
    final fallbackRate =
        _storePurchaseRates[line.storeId]?[priceKey] ??
        _billingPrices[priceKey]?.purchaseRate ??
        0;
    final priceController = _billingControllerFor(
      controllers: _priceControllers,
      key: priceKey,
      initialValue: fallbackPrice,
    );
    final rateController = _billingControllerFor(
      controllers: _purchaseRateControllers,
      key: rateKey,
      initialValue: fallbackRate,
    );
    return Card(
      color: line.billed ? Colors.grey.shade100 : null,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!line.billed)
                  Checkbox(
                    value: _selectedBillingLineKeys.contains(line.key),
                    onChanged: _alreadyIssuedForSelectedMonthStore
                        ? null
                        : (checked) {
                            setState(() {
                              if (checked == true) {
                                _selectedBillingLineKeys.add(line.key);
                              } else {
                                _selectedBillingLineKeys.remove(line.key);
                              }
                            });
                          },
                  ),
                Expanded(
                  child: Text(
                    line.itemName,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                    ),
                  ),
                ),
                if (line.billed)
                  const Chip(
                    label: Text('請求済み'),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
            Text('${line.storeName} / ${line.itemType} / コード:${line.itemCode}'),
            Text('${line.batchTitle} / 数量 ${line.qty}個'),
            const SizedBox(height: 8),
            Row(
              children: [
                SizedBox(
                  width: 120,
                  child: TextField(
                    controller: priceController,
                    enabled:
                        !line.billed && !_alreadyIssuedForSelectedMonthStore,
                    keyboardType: TextInputType.number,
                    onChanged: (_) =>
                        _normalizeBillingController(priceController),
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: '定価',
                      prefixText: '￥',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 100,
                  child: TextField(
                    controller: rateController,
                    enabled:
                        !line.billed && !_alreadyIssuedForSelectedMonthStore,
                    keyboardType: TextInputType.number,
                    onChanged: (_) =>
                        _normalizeBillingController(rateController),
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: '仕入率',
                      suffixText: '%',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _BillingLiveAmountText(
                    priceController: priceController,
                    rateController: rateController,
                    fallbackPrice: fallbackPrice,
                    fallbackRate: fallbackRate,
                    qty: line.qty,
                    parseInt: _billingInputInt,
                    yen: _yen,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                FilterChip(
                  label: const Text('軽減税率8%'),
                  selected: _taxRateFor(line) == 8,
                  onSelected: line.billed || _alreadyIssuedForSelectedMonthStore
                      ? null
                      : (selected) {
                          final key = _priceKeyFor(line);
                          final current =
                              _billingPrices[key] ??
                              _BillingPrice.fromLine(line);
                          setState(() {
                            _billingPrices[key] = current.copyWith(
                              taxRate: selected ? 8 : 10,
                              unitPrice: _priceFor(line),
                              purchaseRate: 0,
                            );
                            _storePurchaseRates.putIfAbsent(
                              line.storeId,
                              () => {},
                            )[key] = _purchaseRateFor(
                              line,
                            );
                          });
                        },
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: _saving || line.billed
                      ? null
                      : () => _saveBillingPriceForLine(line),
                  icon: const Icon(Icons.save),
                  label: const Text('単価・率保存'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _cancelInvoice(_BillingInvoiceSummary invoice) async {
    final isManual =
        invoice.billingMode == 'manual' ||
        invoice.billingMode == 'manual_receipt_only' ||
        invoice.isShuryoshuu;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isManual ? '任意請求書を削除しますか？' : '請求書を取り消しますか？'),
        content: Text(
          isManual
              ? '${invoice.invoiceNo} を削除扱いにします。発注明細への巻き戻しはありません。'
              : '${invoice.invoiceNo} を取り消します。対象明細は未請求に戻ります。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: Text(isManual ? '削除する' : '取り消す'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _saving = true);
    try {
      await AppSession.billingInvoices.doc(invoice.id).set({
        'status': 'canceled',
        'canceledAt': FieldValue.serverTimestamp(),
        'canceledAtLocal': DateTime.now().toIso8601String(),
        'canceledBy': AppSession.nickname,
      }, SetOptions(merge: true));
      if (invoice.receiptId.isNotEmpty) {
        await AppSession.billingReceipts.doc(invoice.receiptId).set({
          'status': 'canceled',
          'canceledAt': FieldValue.serverTimestamp(),
          'canceledAtLocal': DateTime.now().toIso8601String(),
          'canceledBy': AppSession.nickname,
        }, SetOptions(merge: true));
      }
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(isManual ? '任意請求書を削除しました' : '請求書を取り消しました'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('取消失敗: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  DateTime? _parseOptionalDateInput(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final normalized = text
        .replaceAll('/', '-')
        .replaceAll('.', '-')
        .replaceAll('年', '-')
        .replaceAll('月', '-')
        .replaceAll('日', '');
    final strict = DateTime.tryParse(normalized);
    if (strict != null) return strict;

    final match = RegExp(
      r'^(\d{4})-(\d{1,2})-(\d{1,2})$',
    ).firstMatch(normalized);
    if (match == null) return null;
    final year = int.tryParse(match.group(1)!);
    final month = int.tryParse(match.group(2)!);
    final day = int.tryParse(match.group(3)!);
    if (year == null || month == null || day == null) return null;
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    final parsed = DateTime(year, month, day);
    if (parsed.year != year || parsed.month != month || parsed.day != day) {
      return null;
    }
    return parsed;
  }

  DateTime _manualDueDate(DateTime baseMonth, String raw) {
    return _parseOptionalDateInput(raw) ??
        DateTime(baseMonth.year, baseMonth.month + 1, 0);
  }

  DateTime _manualIssueDate(String raw) {
    return _parseOptionalDateInput(raw) ?? DateTime.now();
  }

  // 空欄は許容（当日／末日として扱う）が、何か入力されているのに
  // 解釈できない場合は不正とみなす。2026-7-31 のような月日1桁も許容する。
  bool _isValidOptionalDateInput(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return true;
    return _parseOptionalDateInput(text) != null;
  }

  void _applyManualItemMasterByCode(
    _ManualBillingLineControllers row,
    void Function(void Function()) dialogSetState,
  ) {
    // 変換中に商品名欄を書き換えると IME が壊れるため、確定後に反映する。
    if (row.code.value.composing.isValid) return;
    final normalizedCode = _normalizeBillingKeyPart(row.code.text);
    if (normalizedCode.isEmpty) return;
    final item = _manualItemMastersByCode[normalizedCode];
    if (item == null) return;
    dialogSetState(() {
      row.name.text = item.name;
      if (item.taxExcludedPrice > 0) {
        row.unitPrice.text = item.taxExcludedPrice.toString();
      }
      row.taxRate = item.reducedTax ? 8 : 10;
      row.taxIncluded = false;
    });
  }

  Widget _manualLineEditor(
    _ManualBillingLineControllers row,
    int index,
    void Function(void Function()) dialogSetState,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${index + 1}行目',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          Row(
            children: [
              Expanded(
                flex: 2,
                child: TextField(
                  controller: row.code,
                  onChanged: (_) =>
                      _applyManualItemMasterByCode(row, dialogSetState),
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: '商品コード',
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 3,
                child: TextField(
                  controller: row.name,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: '商品名欄',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: row.qty,
                  keyboardType: TextInputType.number,
                  onChanged: (_) => dialogSetState(() {}),
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: '数量',
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: row.unitPrice,
                  keyboardType: TextInputType.number,
                  onChanged: (_) => dialogSetState(() {}),
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: '単価',
                  ),
                ),
              ),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<int>(
                  initialValue: row.taxRate,
                  decoration: const InputDecoration(labelText: '税率'),
                  items: const [
                    DropdownMenuItem(value: 10, child: Text('10%')),
                    DropdownMenuItem(value: 8, child: Text('8%')),
                  ],
                  onChanged: (value) => dialogSetState(() {
                    row.taxRate = value ?? 10;
                  }),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  dense: true,
                  title: const Text('税込単価'),
                  value: row.taxIncluded,
                  onChanged: (value) => dialogSetState(() {
                    row.taxIncluded = value == true;
                  }),
                ),
              ),
            ],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Container(
              width: 240,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFEAF6FF),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFF64B5F6)),
              ),
              child: Text(
                '金額（税抜） ￥${_yen(_manualPreviewAmount(row))}',
                textAlign: TextAlign.right,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<_BillingLine> _manualLinesFromRows(
    List<_ManualBillingLineControllers> rows,
    String storeId,
    String storeName,
  ) {
    final nowMicros = DateTime.now().microsecondsSinceEpoch;
    final lines = <_BillingLine>[];
    for (int i = 0; i < rows.length; i++) {
      final row = rows[i];
      final name = row.name.text.trim();
      if (name.isEmpty) continue;
      final qty = inventoryIntValue(row.qty.text);
      final inputUnit = inventoryIntValue(row.unitPrice.text);
      if (qty == 0 || inputUnit == 0) continue;
      final taxRate = row.taxRate == 8 ? 8 : 10;
      final unitPrice = _taxExcludedUnitFromInput(
        inputUnit: inputUnit,
        taxRate: taxRate,
        taxIncluded: row.taxIncluded,
      );
      lines.add(
        _BillingLine(
          key: 'manual_${nowMicros}_$i',
          batchId: 'manual',
          batchTitle: '任意項目',
          orderDate: DateTime.now(),
          storeId: storeId,
          storeName: storeName,
          itemType: row.type.text.trim().isEmpty ? '任意' : row.type.text.trim(),
          itemCode: row.code.text.trim(),
          itemName: name,
          qty: qty,
          unitPrice: unitPrice,
          listPrice: inputUnit,
          taxRate: taxRate,
          taxIncluded: row.taxIncluded,
        ),
      );
    }
    return lines;
  }

  int _manualPreviewAmount(_ManualBillingLineControllers row) {
    final qty = inventoryIntValue(row.qty.text);
    final inputUnit = inventoryIntValue(row.unitPrice.text);
    if (qty == 0 || inputUnit == 0) return 0;
    final taxRate = row.taxRate == 8 ? 8 : 10;
    return _taxExcludedAmountFromInput(
      inputUnit: inputUnit,
      qty: qty,
      taxRate: taxRate,
      taxIncluded: row.taxIncluded,
    );
  }

  String _dateInputText(DateTime date) {
    return '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }

  DateTime _dateFromLocalField(
    Map<String, dynamic> data,
    String key,
    DateTime fallback,
  ) {
    return DateTime.tryParse((data[key] ?? '').toString()) ?? fallback;
  }

  Map<String, int> _totalsForLines(List<_BillingLine> lines) {
    final subtotal10 = _subtotalForRate(lines, 10);
    final subtotal8 = _subtotalForRate(lines, 8);
    final subtotal = subtotal10 + subtotal8;
    final tax10 = _taxForLines(lines, 10);
    final tax8 = _taxForLines(lines, 8);
    return {
      'subtotal': subtotal,
      'subtotal10': subtotal10,
      'subtotal8': subtotal8,
      'tax10': tax10,
      'tax8': tax8,
      'total': subtotal + tax10 + tax8,
    };
  }

  List<_BillingLine> _billingLinesFromEditRows(
    List<_ManualBillingLineControllers> rows,
    String fallbackStoreName,
  ) {
    final nowMicros = DateTime.now().microsecondsSinceEpoch;
    final lines = <_BillingLine>[];
    for (int i = 0; i < rows.length; i++) {
      final row = rows[i];
      final name = row.name.text.trim();
      if (name.isEmpty) continue;
      final qty = inventoryIntValue(row.qty.text);
      final inputUnit = inventoryIntValue(row.unitPrice.text);
      if (qty == 0 || inputUnit == 0) continue;
      final taxRate = row.taxRate == 8 ? 8 : 10;
      final unitPrice = _taxExcludedUnitFromInput(
        inputUnit: inputUnit,
        taxRate: taxRate,
        taxIncluded: row.taxIncluded,
      );
      lines.add(
        _BillingLine(
          key: row.sourceKey.isEmpty ? 'edited_${nowMicros}_$i' : row.sourceKey,
          batchId: row.batchId.isEmpty ? 'edited' : row.batchId,
          batchTitle: row.batchTitle.isEmpty ? '編集明細' : row.batchTitle,
          orderDate: row.orderDate ?? DateTime.now(),
          storeId: row.storeId.isEmpty ? _selectedStoreId : row.storeId,
          storeName: row.storeName.isEmpty ? fallbackStoreName : row.storeName,
          itemType: row.type.text.trim().isEmpty ? '任意' : row.type.text.trim(),
          itemCode: row.code.text.trim(),
          itemName: name,
          qty: qty,
          unitPrice: unitPrice,
          listPrice: inputUnit,
          purchaseRate: row.purchaseRate,
          taxRate: taxRate,
          taxIncluded: row.taxIncluded,
        ),
      );
    }
    return lines;
  }

  Future<_ManualEditInput?> _showEditBillingDialog({
    required String title,
    required DateTime initialDate,
    required bool showDueDate,
    String initialDueText = '',
    required String initialRecipientStoreId,
    required String initialRecipientStoreName,
    required _BillingRecipient initialRecipient,
    required List<_BillingLine> initialLines,
  }) async {
    final dateController = TextEditingController(
      text: _dateInputText(initialDate),
    );
    final dueController = TextEditingController(text: initialDueText);
    final recipientStores = _allBillingStores();
    if (initialRecipientStoreId.isNotEmpty &&
        initialRecipientStoreName.isNotEmpty) {
      recipientStores[initialRecipientStoreId] = initialRecipientStoreName;
    }
    recipientStores[_manualRecipientId] = '手入力する（宛先は保存しない）';
    final manualRecipient = _ManualRecipientControllers(initialRecipient);
    String selectedRecipientStoreId = initialRecipientStoreId.isNotEmpty
        ? initialRecipientStoreId
        : (recipientStores.isEmpty ? '' : recipientStores.keys.first);
    final rows = initialLines.isEmpty
        ? <_ManualBillingLineControllers>[_ManualBillingLineControllers()]
        : initialLines
              .map((line) => _ManualBillingLineControllers.fromLine(line))
              .toList();
    final result = await showDialog<_ManualEditInput>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, dialogSetState) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 760,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: dateController,
                    decoration: InputDecoration(
                      border: const OutlineInputBorder(),
                      labelText: showDueDate ? '請求書の発行日' : '受領書の発行日',
                      hintText: '例：2026-07-29',
                    ),
                  ),
                  if (showDueDate) ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: dueController,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        labelText: '支払い期限',
                        hintText: '例：2026-08-25',
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '宛先の差し替え',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<String>(
                    initialValue: selectedRecipientStoreId.isEmpty
                        ? null
                        : selectedRecipientStoreId,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: '保存済み宛先を使う店舗・手入力',
                    ),
                    items: [
                      for (final entry in recipientStores.entries)
                        DropdownMenuItem(
                          value: entry.key,
                          child: Text(entry.value),
                        ),
                    ],
                    onChanged: (value) => dialogSetState(() {
                      selectedRecipientStoreId =
                          value ?? selectedRecipientStoreId;
                    }),
                  ),
                  if (selectedRecipientStoreId == _manualRecipientId)
                    ..._manualRecipientFields(manualRecipient),
                  const SizedBox(height: 8),
                  Builder(
                    builder: (_) {
                      if (selectedRecipientStoreId == _manualRecipientId) {
                        return const SizedBox.shrink();
                      }
                      final selectedStoreName =
                          recipientStores[selectedRecipientStoreId] ??
                          initialRecipientStoreName;
                      final selectedRecipient = _recipientForStoreWithName(
                        selectedRecipientStoreId,
                        selectedStoreName,
                      );
                      final hasSaved =
                          _storeRecipients[selectedRecipientStoreId] != null &&
                          (_storeRecipients[selectedRecipientStoreId]?.name
                                  .trim()
                                  .isNotEmpty ??
                              false);
                      return Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: hasSaved
                              ? const Color(0xFFEAF6FF)
                              : const Color(0xFFFFF8E1),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: hasSaved
                                ? const Color(0xFF64B5F6)
                                : Colors.orange,
                          ),
                        ),
                        child: Text(
                          [
                            selectedRecipient.name,
                            ...selectedRecipient.pdfLines,
                            if (!hasSaved) '※この店舗の保存済み宛先がないため、店舗名のみを使います',
                          ].where((line) => line.trim().isNotEmpty).join('\n'),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 12),
                  for (int i = 0; i < rows.length; i++)
                    Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  '${i + 1}行目',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const Spacer(),
                                IconButton(
                                  tooltip: 'この行を削除',
                                  onPressed: rows.length <= 1
                                      ? null
                                      : () => dialogSetState(() {
                                          final removed = rows.removeAt(i);
                                          removed.dispose();
                                        }),
                                  icon: const Icon(
                                    Icons.delete_outline,
                                    color: Colors.red,
                                  ),
                                ),
                              ],
                            ),
                            TextField(
                              controller: rows[i].name,
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                labelText: '商品名欄',
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: rows[i].code,
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                labelText: '商品コード',
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: rows[i].qty,
                              keyboardType: TextInputType.number,
                              onChanged: (_) => dialogSetState(() {}),
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                labelText: '数量',
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: rows[i].unitPrice,
                              keyboardType: TextInputType.number,
                              onChanged: (_) => dialogSetState(() {}),
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                labelText: '単価',
                              ),
                            ),
                            const SizedBox(height: 8),
                            DropdownButtonFormField<int>(
                              initialValue: rows[i].taxRate,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                labelText: '税率',
                              ),
                              items: const [
                                DropdownMenuItem(value: 10, child: Text('10%')),
                                DropdownMenuItem(value: 8, child: Text('8%')),
                              ],
                              onChanged: (value) => dialogSetState(() {
                                rows[i].taxRate = value ?? 10;
                              }),
                            ),
                            const SizedBox(height: 4),
                            CheckboxListTile(
                              contentPadding: EdgeInsets.zero,
                              controlAffinity: ListTileControlAffinity.leading,
                              dense: true,
                              title: const Text('税込単価'),
                              value: rows[i].taxIncluded,
                              onChanged: (value) => dialogSetState(() {
                                rows[i].taxIncluded = value == true;
                              }),
                            ),
                            Align(
                              alignment: Alignment.centerRight,
                              child: Container(
                                width: 260,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFEAF6FF),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: const Color(0xFF64B5F6),
                                  ),
                                ),
                                child: Text(
                                  '金額（税抜） ￥${_yen(_manualPreviewAmount(rows[i]))}',
                                  textAlign: TextAlign.right,
                                  style: const TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: () => dialogSetState(() {
                        rows.add(_ManualBillingLineControllers());
                      }),
                      icon: const Icon(Icons.add),
                      label: const Text('行を追加'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('キャンセル'),
            ),
            ElevatedButton(
              onPressed: () {
                if (selectedRecipientStoreId == _manualRecipientId &&
                    !_ensureManualRecipientName(
                      manualRecipient.toRecipient(),
                    )) {
                  return;
                }
                Navigator.of(ctx).pop(
                  _ManualEditInput(
                    dateText: dateController.text,
                    dueText: dueController.text,
                    recipient: selectedRecipientStoreId == _manualRecipientId
                        ? manualRecipient.toRecipient()
                        : _recipientForStoreWithName(
                            selectedRecipientStoreId,
                            recipientStores[selectedRecipientStoreId] ??
                                initialRecipientStoreName,
                          ),
                    rows: rows,
                  ),
                );
              },
              child: const Text('保存してPDF再作成'),
            ),
          ],
        ),
      ),
    );
    dateController.dispose();
    dueController.dispose();
    if (result == null) {
      for (final row in rows) {
        row.dispose();
      }
    }
    return result;
  }

  DateTime _billingMonthFromData(
    Map<String, dynamic> data,
    _BillingInvoiceSummary invoice,
  ) {
    final raw = (data['billingMonth'] ?? invoice.billingMonth).toString();
    if (raw.length == 6) {
      final year = int.tryParse(raw.substring(0, 4));
      final month = int.tryParse(raw.substring(4, 6));
      if (year != null && month != null) return DateTime(year, month);
    }
    return invoice.billingMonthDate;
  }

  Future<void> _editInvoicePdf(_BillingInvoiceSummary invoice) async {
    setState(() => _saving = true);
    List<_ManualBillingLineControllers> rowsToDispose = const [];
    try {
      final doc = await _getBillingDoc(
        AppSession.billingInvoices.doc(invoice.id),
      );
      final data = doc.data();
      if (data == null) throw Exception('請求書データが見つかりません');
      final lines = _BillingLine.fromInvoiceItems(data['items']);
      final currentDate = _dateFromLocalField(
        data,
        'pdfDateLocal',
        invoice.createdAt,
      );
      final currentDueDate = _dateFromLocalField(
        data,
        'paymentDueDateLocal',
        _manualDueDate(_billingMonthFromData(data, invoice), ''),
      );
      final currentDue = _dateInputText(currentDueDate);
      if (mounted) setState(() => _saving = false);
      final input = await _showEditBillingDialog(
        title: '請求書を編集: ${invoice.invoiceNo}',
        initialDate: currentDate,
        showDueDate: true,
        initialDueText: currentDue == '-' ? '' : currentDue,
        initialRecipientStoreId: invoice.storeId,
        initialRecipientStoreName: invoice.storeName,
        initialRecipient: _recipientFromData(data),
        initialLines: lines,
      );
      if (input == null) return;
      rowsToDispose = input.rows;
      final isManualRecipient = invoice.storeId == _manualRecipientId;
      final storeName = isManualRecipient
          ? input.recipient.name
          : invoice.storeName;
      final editedLines = _billingLinesFromEditRows(input.rows, storeName);
      if (editedLines.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('明細を1つ以上入力してください'),
            backgroundColor: Colors.orange,
          ),
        );
        return;
      }
      if (mounted) setState(() => _saving = true);
      _reservePdfWindow();
      final issuedAt = _manualIssueDate(input.dateText);
      final dueDate = _manualDueDate(
        _billingMonthFromData(data, invoice),
        input.dueText,
      );
      final dueText = _dateText(dueDate);
      final editedAt = DateTime.now();
      final editedPdfFileName = buildPdfFileName(
        documentType: '請求書',
        storeName: storeName,
        periodEnd: pdfBillingMonth(
          (data['billingMonth'] ?? invoice.billingMonth).toString(),
        ),
        issuedAt: issuedAt,
      );
      final recipient = input.recipient;
      final assets = await _loadPdfAssets();
      final pdfBytes = await _buildBillingPdf(
        kind: _BillingPdfKind.invoice,
        assets: assets,
        no: invoice.invoiceNo,
        date: issuedAt,
        billingMonth: _billingMonthFromData(data, invoice),
        storeName: storeName,
        billingTypeText: invoice.billingItemTypesText,
        recipient: recipient,
        paymentDueTextOverride: dueText,
        repaymentEnabled: invoice.repaymentEnabled,
        repaymentCurrent: invoice.repaymentCurrent,
        repaymentTotal: invoice.repaymentTotal,
        repaymentMonthlyAmount: invoice.repaymentMonthlyAmount,
        lines: editedLines,
      );
      final totals = _totalsForLines(editedLines);
      await AppSession.billingInvoices.doc(invoice.id).set({
        'items': editedLines
            .map((line) => line.toInvoiceMap(line.unitPrice))
            .toList(),
        'subtotal': totals['subtotal'],
        'subtotal10': totals['subtotal10'],
        'subtotal8': totals['subtotal8'],
        'tax10': totals['tax10'],
        'tax8': totals['tax8'],
        'total': totals['total'],
        'paymentDueDateLocal': dueDate.toIso8601String(),
        'paymentDueText': dueText,
        'recipient': recipient.toMap(),
        'storeName': storeName,
        'pdfDateLocal': issuedAt.toIso8601String(),
        'editedAt': FieldValue.serverTimestamp(),
        'editedAtLocal': editedAt.toIso8601String(),
        'editedBy': AppSession.nickname,
      }, SetOptions(merge: true));
      await AppSession.billingInvoicePdfs.doc(invoice.id).set({
        'invoiceId': invoice.id,
        'invoiceNo': invoice.invoiceNo,
        'billingMonth': invoice.billingMonth,
        'storeId': invoice.storeId,
        'storeName': storeName,
        'recipient': recipient.toMap(),
        'paymentDueDateLocal': dueDate.toIso8601String(),
        'paymentDueText': dueText,
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedAtLocal': editedAt.toIso8601String(),
        'updatedBy': AppSession.nickname,
        'pdfBase64': base64Encode(pdfBytes),
        'pdfFileName': editedPdfFileName,
      }, SetOptions(merge: true));
      await _openBillingPdfBytes(bytes: pdfBytes, filename: editedPdfFileName);
      unawaited(_load());
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('請求書PDFを編集・上書き保存しました'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('請求書編集失敗: $e'), backgroundColor: Colors.red),
      );
    } finally {
      for (final row in rowsToDispose) {
        row.dispose();
      }
      _releasePdfWindow();
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _editReceiptPdf(_BillingInvoiceSummary invoice) async {
    final label = invoice.isShuryoshuu ? '領収書' : '受領書';
    if (invoice.receiptId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('編集できる$labelがまだありません'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    setState(() => _saving = true);
    List<_ManualBillingLineControllers> rowsToDispose = const [];
    try {
      final doc = await _getBillingDoc(
        AppSession.billingReceipts.doc(invoice.receiptId),
      );
      final data = doc.data();
      if (data == null) throw Exception('$labelデータが見つかりません');
      final lines = _BillingLine.fromInvoiceItems(data['items']);
      final currentDate = _dateFromLocalField(
        data,
        'pdfDateLocal',
        _dateFromLocalField(data, 'createdAtLocal', invoice.createdAt),
      );
      if (mounted) setState(() => _saving = false);
      final input = await _showEditBillingDialog(
        title: '$labelを編集: ${invoice.invoiceNo}',
        initialDate: currentDate,
        showDueDate: false,
        initialRecipientStoreId: invoice.storeId,
        initialRecipientStoreName: invoice.storeName,
        initialRecipient: _recipientFromData(data),
        initialLines: lines,
      );
      if (input == null) return;
      rowsToDispose = input.rows;
      final isManualRecipient = invoice.storeId == _manualRecipientId;
      final storeName = isManualRecipient
          ? input.recipient.name
          : invoice.storeName;
      final editedLines = _billingLinesFromEditRows(input.rows, storeName);
      if (editedLines.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('明細を1つ以上入力してください'),
            backgroundColor: Colors.orange,
          ),
        );
        return;
      }
      if (mounted) setState(() => _saving = true);
      _reservePdfWindow();
      final issuedAt = _manualIssueDate(input.dateText);
      final recipient = input.recipient;
      final billingMonth = _billingMonthFromData(data, invoice);
      final assets = await _loadPdfAssets();
      final pdfBytes = await _buildBillingPdf(
        kind: invoice.isShuryoshuu
            ? _BillingPdfKind.shuryoshuu
            : _BillingPdfKind.receipt,
        assets: assets,
        no: invoice.invoiceNo,
        date: issuedAt,
        billingMonth: billingMonth,
        storeName: storeName,
        billingTypeText: invoice.billingItemTypesText,
        recipient: recipient,
        paymentDueTextOverride: null,
        repaymentEnabled: invoice.repaymentEnabled,
        repaymentCurrent: invoice.repaymentCurrent,
        repaymentTotal: invoice.repaymentTotal,
        repaymentMonthlyAmount: invoice.repaymentMonthlyAmount,
        lines: editedLines,
      );
      final totals = _totalsForLines(editedLines);
      final pdfFileName = buildPdfFileName(
        documentType: label,
        storeName: storeName,
        periodEnd: pdfBillingMonth(
          (data['billingMonth'] ?? invoice.billingMonth).toString(),
        ),
        issuedAt: issuedAt,
      );
      final updateData = {
        'items': editedLines
            .map((line) => line.toInvoiceMap(line.unitPrice))
            .toList(),
        'subtotal': totals['subtotal'],
        'subtotal10': totals['subtotal10'],
        'subtotal8': totals['subtotal8'],
        'tax10': totals['tax10'],
        'tax8': totals['tax8'],
        'total': totals['total'],
        'recipient': recipient.toMap(),
        'storeName': storeName,
        'pdfDateLocal': issuedAt.toIso8601String(),
        'editedAt': FieldValue.serverTimestamp(),
        'editedAtLocal': DateTime.now().toIso8601String(),
        'editedBy': AppSession.nickname,
      };
      await AppSession.billingReceipts
          .doc(invoice.receiptId)
          .set(updateData, SetOptions(merge: true));
      await AppSession.billingReceiptPdfs.doc(invoice.receiptId).set({
        'receiptId': invoice.receiptId,
        'invoiceId': data['invoiceId'] ?? invoice.id,
        'invoiceNo': invoice.invoiceNo,
        'billingMonth': invoice.billingMonth,
        'storeId': invoice.storeId,
        'storeName': storeName,
        'recipient': recipient.toMap(),
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedAtLocal': DateTime.now().toIso8601String(),
        'updatedBy': AppSession.nickname,
        'pdfBase64': base64Encode(pdfBytes),
        'pdfFileName': pdfFileName,
      }, SetOptions(merge: true));
      if (invoice.billingMode == 'manual_receipt_only' ||
          invoice.isShuryoshuu) {
        await AppSession.billingInvoices
            .doc(invoice.id)
            .set(updateData, SetOptions(merge: true));
      }
      await _openBillingPdfBytes(bytes: pdfBytes, filename: pdfFileName);
      unawaited(_load());
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${label}PDFを編集・上書き保存しました'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$label編集失敗: $e'), backgroundColor: Colors.red),
      );
    } finally {
      for (final row in rowsToDispose) {
        row.dispose();
      }
      _releasePdfWindow();
      if (mounted) setState(() => _saving = false);
    }
  }

  CollectionReference<Map<String, dynamic>> get _manualTemplateCollection =>
      AppSession.doc('manual_billing_templates').collection('entries');

  List<Map<String, dynamic>> _manualTemplateRowsFromControllers(
    List<_ManualBillingLineControllers> rows,
  ) {
    final result = <Map<String, dynamic>>[];
    for (final row in rows) {
      final name = row.name.text.trim();
      final qty = inventoryIntValue(row.qty.text);
      final unitPrice = inventoryIntValue(row.unitPrice.text);
      if (name.isEmpty && unitPrice == 0) continue;
      result.add({
        'type': row.type.text.trim().isEmpty ? '任意' : row.type.text.trim(),
        'code': row.code.text.trim(),
        'name': name,
        'qty': qty == 0 ? 1 : qty,
        'unitPrice': unitPrice,
        'taxRate': row.taxRate == 8 ? 8 : 10,
        'taxIncluded': row.taxIncluded,
      });
    }
    return result;
  }

  void _applyManualTemplateRows(
    List<_ManualBillingLineControllers> rows,
    List<dynamic> templateRows,
  ) {
    for (final row in rows) {
      row.type.text = '任意';
      row.code.clear();
      row.name.clear();
      row.qty.text = '1';
      row.unitPrice.clear();
      row.taxRate = 10;
      row.taxIncluded = false;
    }
    for (int i = 0; i < rows.length && i < templateRows.length; i++) {
      final raw = templateRows[i];
      if (raw is! Map) continue;
      final map = Map<String, dynamic>.from(
        raw.map((k, v) => MapEntry(k.toString(), v)),
      );
      rows[i].type.text = (map['type'] ?? '任意').toString();
      rows[i].code.text = (map['code'] ?? '').toString();
      rows[i].name.text = (map['name'] ?? '').toString();
      rows[i].qty.text =
          '${inventoryIntValue(map['qty']) == 0 ? 1 : inventoryIntValue(map['qty'])}';
      rows[i].unitPrice.text = inventoryIntValue(map['unitPrice']) == 0
          ? ''
          : '${inventoryIntValue(map['unitPrice'])}';
      rows[i].taxRate = inventoryIntValue(map['taxRate']) == 8 ? 8 : 10;
      rows[i].taxIncluded = map['taxIncluded'] == true;
    }
  }

  Future<void> _saveManualBillingTemplate(
    BuildContext dialogContext,
    List<_ManualBillingLineControllers> rows,
  ) async {
    final templateRows = _manualTemplateRowsFromControllers(rows);
    if (templateRows.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('保存する内容を1行以上入力してください'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final nameController = TextEditingController(
      text: (templateRows.first['name'] ?? '任意項目テンプレート').toString(),
    );
    final templateName = await showDialog<String>(
      context: dialogContext,
      builder: (ctx) => AlertDialog(
        title: const Text('この内容を保存'),
        content: TextField(
          controller: nameController,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '保存名',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(nameController.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    nameController.dispose();
    if (templateName == null || templateName.trim().isEmpty) return;

    try {
      await _manualTemplateCollection.add({
        'name': templateName.trim(),
        'items': templateRows,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedAtLocal': DateTime.now().toIso8601String(),
        'createdBy': AppSession.nickname,
        'createdByUid': AppSession.uid,
        'createdByEmail': AppSession.email,
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('任意項目テンプレートを保存しました'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('テンプレート保存失敗: $e'), backgroundColor: Colors.red),
      );
    }
  }

  Future<void> _selectManualBillingTemplate(
    BuildContext dialogContext,
    List<_ManualBillingLineControllers> rows,
    StateSetter dialogSetState,
  ) async {
    try {
      final snap = await _manualTemplateCollection.get();
      final docs = snap.docs.toList()
        ..sort((a, b) {
          final ad = (a.data()['updatedAtLocal'] ?? '').toString();
          final bd = (b.data()['updatedAtLocal'] ?? '').toString();
          return bd.compareTo(ad);
        });
      if (docs.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('保存済みテンプレートはありません'),
            backgroundColor: Colors.orange,
          ),
        );
        return;
      }
      if (!dialogContext.mounted) return;
      final selected =
          await showDialog<QueryDocumentSnapshot<Map<String, dynamic>>>(
            context: dialogContext,
            builder: (ctx) => SimpleDialog(
              title: const Text('保存済み内容を呼び出す'),
              children: [
                for (final doc in docs)
                  SimpleDialogOption(
                    onPressed: () => Navigator.of(ctx).pop(doc),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          (doc.data()['name'] ?? '無題').toString(),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        Text(
                          '${(doc.data()['items'] as List?)?.length ?? 0}行',
                          style: TextStyle(
                            color: Colors.grey.shade600,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          );
      if (selected == null) return;
      final items = selected.data()['items'];
      if (items is! List) return;
      dialogSetState(() {
        _applyManualTemplateRows(rows, items);
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('テンプレート読込失敗: $e'), backgroundColor: Colors.red),
      );
    }
  }

  List<Widget> _manualRecipientFields(_ManualRecipientControllers input) => [
    for (final field in [
      (input.name, '宛名（必須、例：山田太郎 様）'),
      (input.postal, '郵便番号（空欄可）'),
      (input.address1, '住所1（空欄可）'),
      (input.address2, '住所2・建物名など（空欄可）'),
    ]) ...[
      const SizedBox(height: 8),
      TextField(
        controller: field.$1,
        decoration: InputDecoration(
          border: const OutlineInputBorder(),
          labelText: field.$2,
        ),
      ),
    ],
  ];

  bool _ensureManualRecipientName(_BillingRecipient recipient) {
    if (recipient.name.isNotEmpty) return true;
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('宛名を入力してください'),
          backgroundColor: Colors.orange,
        ),
      );
    }
    return false;
  }

  Future<void> _createManualInvoice() async {
    if (!await _ensureIssuerReady()) return;
    if (!mounted) return;
    final availableStores = {
      ..._manualIssuanceStoreOptions(),
      _manualRecipientId: '手入力する（宛先は保存しない）',
    };
    var dialogStoreId = availableStores.containsKey(_selectedStoreId)
        ? _selectedStoreId
        : availableStores.keys.first;
    final manualRecipient = _ManualRecipientControllers();
    final dueController = TextEditingController();
    final monthController = TextEditingController(
      text: _monthInputText(_selectedMonth),
    );
    var dialogRepaymentEnabled = false;
    final repaymentCurrentController = TextEditingController();
    final repaymentTotalController = TextEditingController();
    final repaymentAmountController = TextEditingController();
    final rows = List.generate(8, (_) => _ManualBillingLineControllers());
    final result = await showDialog<_ManualInvoiceInput>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, dialogSetState) {
          final dialogRecipient = _recipientForStoreWithName(
            dialogStoreId,
            availableStores[dialogStoreId] ?? '',
          );
          return AlertDialog(
            title: const Text('任意請求書を作成'),
            content: SizedBox(
              width: 720,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: dialogStoreId,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        labelText: '宛先（店舗・保存済み宛先・手入力）',
                      ),
                      items: [
                        for (final entry in availableStores.entries)
                          DropdownMenuItem(
                            value: entry.key,
                            child: Text(entry.value),
                          ),
                      ],
                      onChanged: (value) => dialogSetState(() {
                        if (value != null) dialogStoreId = value;
                      }),
                    ),
                    if (dialogStoreId == _manualRecipientId)
                      ..._manualRecipientFields(manualRecipient)
                    else ...[
                      const SizedBox(height: 8),
                      Text('宛名: ${dialogRecipient.name}'),
                    ],
                    const SizedBox(height: 8),
                    TextField(
                      controller: monthController,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        labelText: '対象月（空欄可、例：2026-08）',
                        hintText: '空欄の場合は対象月なしとして扱われます',
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: dueController,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        labelText: '支払い期限（未入力なら対象月の末日）',
                        hintText: '例：2026-08-31',
                      ),
                    ),
                    const Divider(height: 20),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: dialogRepaymentEnabled,
                      title: const Text('定期返済あり'),
                      onChanged: (value) =>
                          dialogSetState(() => dialogRepaymentEnabled = value),
                    ),
                    if (dialogRepaymentEnabled)
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: repaymentCurrentController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                labelText: '何回目',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: repaymentTotalController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                labelText: '全何回',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: repaymentAmountController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                labelText: '毎月返済額',
                                prefixText: '￥',
                              ),
                            ),
                          ),
                        ],
                      ),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => _selectManualBillingTemplate(
                              ctx,
                              rows,
                              dialogSetState,
                            ),
                            icon: const Icon(Icons.folder_open),
                            label: const Text('保存済み内容を呼び出す'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () =>
                                _saveManualBillingTemplate(ctx, rows),
                            icon: const Icon(Icons.save_alt),
                            label: const Text('この内容を保存'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    for (int i = 0; i < rows.length; i++)
                      _manualLineEditor(rows[i], i, dialogSetState),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('キャンセル'),
              ),
              ElevatedButton(
                onPressed: () {
                  if (dialogStoreId == _manualRecipientId &&
                      !_ensureManualRecipientName(
                        manualRecipient.toRecipient(),
                      )) {
                    return;
                  }
                  Navigator.of(ctx).pop(
                    _ManualInvoiceInput(
                      storeId: dialogStoreId,
                      monthText: monthController.text,
                      dueText: dueController.text,
                      repaymentEnabled: dialogRepaymentEnabled,
                      repaymentCurrentText: repaymentCurrentController.text,
                      repaymentTotalText: repaymentTotalController.text,
                      repaymentAmountText: repaymentAmountController.text,
                      rows: rows,
                    ),
                  );
                },
                child: const Text('作成する'),
              ),
            ],
          );
        },
      ),
    );
    if (result == null) {
      dueController.dispose();
      monthController.dispose();
      repaymentCurrentController.dispose();
      repaymentTotalController.dispose();
      repaymentAmountController.dispose();
      for (final row in rows) {
        row.dispose();
      }
      return;
    }
    if (!_isValidOptionalDateInput(result.dueText)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('支払い期限の形式が正しくありません（例：2026-08-31）'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      dueController.dispose();
      monthController.dispose();
      repaymentCurrentController.dispose();
      repaymentTotalController.dispose();
      repaymentAmountController.dispose();
      for (final row in result.rows) {
        row.dispose();
      }
      return;
    }

    final storeId = result.storeId;
    final isManualRecipient = storeId == _manualRecipientId;
    final typedRecipient = manualRecipient.toRecipient();
    final storeName = isManualRecipient
        ? typedRecipient.name
        : availableStores[storeId] ?? '';
    final recipient = isManualRecipient
        ? typedRecipient
        : _recipientForStoreWithName(storeId, storeName);
    final billingMonth = _parseOptionalMonth(result.monthText);
    final dueBaseMonth =
        billingMonth ?? DateTime(DateTime.now().year, DateTime.now().month);
    final dueDate = _manualDueDate(dueBaseMonth, result.dueText);
    final lines = <_BillingLine>[];
    for (int i = 0; i < result.rows.length; i++) {
      final row = result.rows[i];
      final name = row.name.text.trim();
      if (name.isEmpty) continue;
      final qty = inventoryIntValue(row.qty.text);
      final inputUnit = inventoryIntValue(row.unitPrice.text);
      if (qty == 0 || inputUnit == 0) continue;
      final taxRate = row.taxRate == 8 ? 8 : 10;
      final unitPrice = _taxExcludedUnitFromInput(
        inputUnit: inputUnit,
        taxRate: taxRate,
        taxIncluded: row.taxIncluded,
      );
      lines.add(
        _BillingLine(
          key: 'manual_${DateTime.now().microsecondsSinceEpoch}_$i',
          batchId: 'manual',
          batchTitle: '任意請求',
          orderDate: DateTime.now(),
          storeId: storeId,
          storeName: storeName,
          itemType: '任意',
          itemCode: '',
          itemName: name,
          qty: qty,
          unitPrice: unitPrice,
          listPrice: inputUnit,
          taxRate: taxRate,
          taxIncluded: row.taxIncluded,
        ),
      );
    }
    if (lines.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('請求項目を1つ以上入力してください'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    setState(() => _saving = true);
    _reservePdfWindow();
    try {
      final issuedAt = DateTime.now();
      final invoiceSeq = _nextInvoiceSequence();
      final invoiceNo = _invoiceNo(invoiceSeq);
      final assets = await _loadPdfAssets();
      final billingMonthKey = billingMonth == null
          ? ''
          : _monthKey(billingMonth);
      final repaymentCurrent = inventoryIntValue(result.repaymentCurrentText);
      final repaymentTotal = inventoryIntValue(result.repaymentTotalText);
      final repaymentMonthlyAmount = inventoryIntValue(
        result.repaymentAmountText,
      );
      final pdfBytes = await _buildBillingPdf(
        kind: _BillingPdfKind.invoice,
        assets: assets,
        no: invoiceNo,
        date: issuedAt,
        billingMonth: billingMonth,
        storeName: storeName,
        billingTypeText: '任意',
        recipient: recipient,
        paymentDueTextOverride: _dateText(dueDate),
        repaymentEnabled: result.repaymentEnabled,
        repaymentCurrent: repaymentCurrent,
        repaymentTotal: repaymentTotal,
        repaymentMonthlyAmount: repaymentMonthlyAmount,
        lines: lines,
        includeRepaymentInTotal: true,
      );
      final invoiceRef = AppSession.billingInvoices.doc();
      final subtotal = lines.fold<int>(0, (total, line) => total + line.amount);
      final subtotal10 = _subtotalForRate(lines, 10);
      final subtotal8 = _subtotalForRate(lines, 8);
      final tax10 = _taxForLines(lines, 10);
      final tax8 = _taxForLines(lines, 8);
      final repaymentAddition = result.repaymentEnabled
          ? repaymentMonthlyAmount
          : 0;
      await invoiceRef.set({
        'id': invoiceRef.id,
        'invoiceNo': invoiceNo,
        'invoiceSeq': invoiceSeq,
        'createdAt': FieldValue.serverTimestamp(),
        'createdAtLocal': issuedAt.toIso8601String(),
        'createdBy': AppSession.nickname,
        'createdByUid': AppSession.uid,
        'createdByEmail': AppSession.email,
        'status': 'issued',
        'billingMode': 'manual',
        'issuer': _currentIssuer.toMap(),
        'paymentStatus': 'unpaid',
        'caseStatus': 'open',
        'billingItemTypes': ['任意'],
        'billingMonth': billingMonthKey,
        'paymentDueDateLocal': dueDate.toIso8601String(),
        'paymentDueText': _dateText(dueDate),
        'storeId': storeId,
        'storeName': storeName,
        'recipientType': _recipientTypeForOption(storeId),
        'recipientOptionId': storeId,
        'recipient': recipient.toMap(),
        'lineKeys': <String>[],
        'subtotal': subtotal,
        'subtotal10': subtotal10,
        'subtotal8': subtotal8,
        'tax10': tax10,
        'tax8': tax8,
        'total': subtotal + tax10 + tax8 + repaymentAddition,
        'repaymentEnabled': result.repaymentEnabled,
        'repaymentCurrent': repaymentCurrent,
        'repaymentTotal': repaymentTotal,
        'repaymentMonthlyAmount': repaymentMonthlyAmount,
        'items': lines
            .map((line) => line.toInvoiceMap(line.unitPrice))
            .toList(),
        'hasSavedPdf': true,
      });
      final pdfFileName = buildPdfFileName(
        documentType: '請求書',
        storeName: storeName,
        periodEnd: billingMonth,
        issuedAt: issuedAt,
      );
      await AppSession.billingInvoicePdfs.doc(invoiceRef.id).set({
        'invoiceId': invoiceRef.id,
        'invoiceNo': invoiceNo,
        'billingMonth': billingMonthKey,
        'storeId': storeId,
        'storeName': storeName,
        'createdAt': FieldValue.serverTimestamp(),
        'createdAtLocal': issuedAt.toIso8601String(),
        'createdBy': AppSession.nickname,
        'createdByUid': AppSession.uid,
        'createdByEmail': AppSession.email,
        'pdfBase64': base64Encode(pdfBytes),
        'pdfFileName': pdfFileName,
      });
      await _openBillingPdfBytes(bytes: pdfBytes, filename: pdfFileName);
      unawaited(_load());
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('任意請求書作成失敗: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      for (final row in rows) {
        row.dispose();
      }
      dueController.dispose();
      monthController.dispose();
      repaymentCurrentController.dispose();
      repaymentTotalController.dispose();
      repaymentAmountController.dispose();
      _releasePdfWindow();
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _createManualReceiptOnly() =>
      _createManualReceiptOrShuryoshuu(_BillingPdfKind.receipt);

  Future<void> _createManualShuryoshuuOnly() =>
      _createManualReceiptOrShuryoshuu(_BillingPdfKind.shuryoshuu);

  // 受領書・領収書は内容・保存構造が同一で、名称と関連文言のみが異なるため
  // kind で分岐する共通実装とする（billingMode: manual_receipt_only / manual_shuryoshuu_only）。
  Future<void> _createManualReceiptOrShuryoshuu(_BillingPdfKind kind) async {
    if (!await _ensureIssuerReady()) return;
    if (!mounted) return;
    final isShuryoshuu = kind == _BillingPdfKind.shuryoshuu;
    final billingMode = isShuryoshuu
        ? 'manual_shuryoshuu_only'
        : 'manual_receipt_only';
    final docLabel = isShuryoshuu ? '任意領収書' : '任意受領書';
    final actionNoun = isShuryoshuu ? '領収' : '受領';
    final billingTypeLabel = isShuryoshuu ? '任意領収' : '任意受領';
    final availableStores = {
      ..._manualIssuanceStoreOptions(),
      _manualRecipientId: '手入力する（宛先は保存しない）',
    };
    var dialogStoreId = availableStores.containsKey(_selectedStoreId)
        ? _selectedStoreId
        : availableStores.keys.first;
    final manualRecipient = _ManualRecipientControllers();
    final issueDateController = TextEditingController();
    final monthController = TextEditingController(
      text: _monthInputText(_selectedMonth),
    );
    var dialogRepaymentEnabled = false;
    final repaymentCurrentController = TextEditingController();
    final repaymentTotalController = TextEditingController();
    final repaymentAmountController = TextEditingController();
    final rows = List.generate(8, (_) => _ManualBillingLineControllers());
    final result = await showDialog<_ManualReceiptInput>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, dialogSetState) {
          final dialogRecipient = _recipientForStoreWithName(
            dialogStoreId,
            availableStores[dialogStoreId] ?? '',
          );
          return AlertDialog(
            title: Text('$docLabelを作成'),
            content: SizedBox(
              width: 720,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: dialogStoreId,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        labelText: '宛先（店舗・保存済み宛先・手入力）',
                      ),
                      items: [
                        for (final entry in availableStores.entries)
                          DropdownMenuItem(
                            value: entry.key,
                            child: Text(entry.value),
                          ),
                      ],
                      onChanged: (value) => dialogSetState(() {
                        if (value != null) dialogStoreId = value;
                      }),
                    ),
                    if (dialogStoreId == _manualRecipientId)
                      ..._manualRecipientFields(manualRecipient)
                    else ...[
                      const SizedBox(height: 8),
                      Text('宛名: ${dialogRecipient.name}'),
                    ],
                    const SizedBox(height: 8),
                    TextField(
                      controller: monthController,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        labelText: '対象月（空欄可、例：2026-08）',
                        hintText: '空欄の場合は対象月なしとして扱われます',
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: issueDateController,
                      decoration: InputDecoration(
                        border: const OutlineInputBorder(),
                        labelText: '発行日・$actionNoun日（未入力なら当日）',
                        hintText: '例：2026-07-29',
                      ),
                    ),
                    const Divider(height: 20),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: dialogRepaymentEnabled,
                      title: const Text('定期返済あり'),
                      onChanged: (value) =>
                          dialogSetState(() => dialogRepaymentEnabled = value),
                    ),
                    if (dialogRepaymentEnabled)
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: repaymentCurrentController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                labelText: '何回目',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: repaymentTotalController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                labelText: '全何回',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: repaymentAmountController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                labelText: '毎月返済額',
                                prefixText: '￥',
                              ),
                            ),
                          ),
                        ],
                      ),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => _selectManualBillingTemplate(
                              ctx,
                              rows,
                              dialogSetState,
                            ),
                            icon: const Icon(Icons.folder_open),
                            label: const Text('保存済み内容を呼び出す'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () =>
                                _saveManualBillingTemplate(ctx, rows),
                            icon: const Icon(Icons.save_alt),
                            label: const Text('この内容を保存'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    for (int i = 0; i < rows.length; i++)
                      _manualLineEditor(rows[i], i, dialogSetState),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('キャンセル'),
              ),
              ElevatedButton(
                onPressed: () {
                  if (dialogStoreId == _manualRecipientId &&
                      !_ensureManualRecipientName(
                        manualRecipient.toRecipient(),
                      )) {
                    return;
                  }
                  Navigator.of(ctx).pop(
                    _ManualReceiptInput(
                      storeId: dialogStoreId,
                      monthText: monthController.text,
                      issueDateText: issueDateController.text,
                      repaymentEnabled: dialogRepaymentEnabled,
                      repaymentCurrentText: repaymentCurrentController.text,
                      repaymentTotalText: repaymentTotalController.text,
                      repaymentAmountText: repaymentAmountController.text,
                      rows: rows,
                    ),
                  );
                },
                child: const Text('作成する'),
              ),
            ],
          );
        },
      ),
    );
    if (result == null) {
      issueDateController.dispose();
      monthController.dispose();
      repaymentCurrentController.dispose();
      repaymentTotalController.dispose();
      repaymentAmountController.dispose();
      for (final row in rows) {
        row.dispose();
      }
      return;
    }
    if (!_isValidOptionalDateInput(result.issueDateText)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('発行日・$actionNoun日の形式が正しくありません（例：2026-07-29）'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      issueDateController.dispose();
      monthController.dispose();
      repaymentCurrentController.dispose();
      repaymentTotalController.dispose();
      repaymentAmountController.dispose();
      for (final row in result.rows) {
        row.dispose();
      }
      return;
    }

    final storeId = result.storeId;
    final isManualRecipient = storeId == _manualRecipientId;
    final typedRecipient = manualRecipient.toRecipient();
    final storeName = isManualRecipient
        ? typedRecipient.name
        : availableStores[storeId] ?? '';
    final recipient = isManualRecipient
        ? typedRecipient
        : _recipientForStoreWithName(storeId, storeName);
    final billingMonth = _parseOptionalMonth(result.monthText);
    final issuedAt = _manualIssueDate(result.issueDateText);
    final lines = _manualLinesFromRows(result.rows, storeId, storeName);
    if (lines.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$actionNoun項目を1つ以上入力してください'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    setState(() => _saving = true);
    _reservePdfWindow();
    try {
      final invoiceSeq = _nextInvoiceSequence();
      final receiptNo = _invoiceNo(invoiceSeq);
      final assets = await _loadPdfAssets();
      final billingMonthKey = billingMonth == null
          ? ''
          : _monthKey(billingMonth);
      final repaymentCurrent = inventoryIntValue(result.repaymentCurrentText);
      final repaymentTotal = inventoryIntValue(result.repaymentTotalText);
      final repaymentMonthlyAmount = inventoryIntValue(
        result.repaymentAmountText,
      );
      final pdfBytes = await _buildBillingPdf(
        kind: kind,
        assets: assets,
        no: receiptNo,
        date: issuedAt,
        billingMonth: billingMonth,
        storeName: storeName,
        billingTypeText: billingTypeLabel,
        recipient: recipient,
        paymentDueTextOverride: null,
        repaymentEnabled: result.repaymentEnabled,
        repaymentCurrent: repaymentCurrent,
        repaymentTotal: repaymentTotal,
        repaymentMonthlyAmount: repaymentMonthlyAmount,
        lines: lines,
        includeRepaymentInTotal: true,
      );
      final subtotal = lines.fold<int>(0, (total, line) => total + line.amount);
      final subtotal10 = _subtotalForRate(lines, 10);
      final subtotal8 = _subtotalForRate(lines, 8);
      final tax10 = _taxForLines(lines, 10);
      final tax8 = _taxForLines(lines, 8);
      final repaymentAddition = result.repaymentEnabled
          ? repaymentMonthlyAmount
          : 0;
      final total = subtotal + tax10 + tax8 + repaymentAddition;
      final receiptRef = AppSession.billingReceipts.doc();
      await receiptRef.set({
        'id': receiptRef.id,
        'invoiceId': '',
        'invoiceNo': receiptNo,
        'invoiceSeq': invoiceSeq,
        'billingMode': billingMode,
        'billingItemTypes': [billingTypeLabel],
        'billingMonth': billingMonthKey,
        'storeId': storeId,
        'storeName': storeName,
        'recipient': recipient.toMap(),
        'createdAt': FieldValue.serverTimestamp(),
        'createdAtLocal': issuedAt.toIso8601String(),
        'createdBy': AppSession.nickname,
        'createdByUid': AppSession.uid,
        'createdByEmail': AppSession.email,
        'status': 'issued',
        'paymentStatus': 'paid',
        'issuer': _currentIssuer.toMap(),
        'caseStatus': 'completed',
        'completionDocumentKind': kind == _BillingPdfKind.shuryoshuu
            ? 'shuryoshuu'
            : 'receipt',
        'subtotal': subtotal,
        'subtotal10': subtotal10,
        'subtotal8': subtotal8,
        'tax10': tax10,
        'tax8': tax8,
        'total': total,
        'repaymentEnabled': result.repaymentEnabled,
        'repaymentCurrent': repaymentCurrent,
        'repaymentTotal': repaymentTotal,
        'repaymentMonthlyAmount': repaymentMonthlyAmount,
        'items': lines
            .map((line) => line.toInvoiceMap(line.unitPrice))
            .toList(),
        'hasSavedPdf': true,
      });
      final pdfFileName = buildPdfFileName(
        documentType: isShuryoshuu ? '領収書' : '受領書',
        storeName: storeName,
        periodEnd: billingMonth,
        issuedAt: issuedAt,
      );
      await AppSession.billingReceiptPdfs.doc(receiptRef.id).set({
        'receiptId': receiptRef.id,
        'invoiceId': '',
        'invoiceNo': receiptNo,
        'invoiceSeq': invoiceSeq,
        'billingMode': billingMode,
        'billingMonth': billingMonthKey,
        'storeId': storeId,
        'storeName': storeName,
        'recipientType': _recipientTypeForOption(storeId),
        'recipientOptionId': storeId,
        'recipient': recipient.toMap(),
        'createdAt': FieldValue.serverTimestamp(),
        'createdAtLocal': issuedAt.toIso8601String(),
        'createdBy': AppSession.nickname,
        'createdByUid': AppSession.uid,
        'createdByEmail': AppSession.email,
        'pdfBase64': base64Encode(pdfBytes),
        'pdfFileName': pdfFileName,
      });
      final summaryRef = AppSession.billingInvoices.doc();
      await summaryRef.set({
        'id': summaryRef.id,
        'invoiceNo': receiptNo,
        'invoiceSeq': invoiceSeq,
        'createdAt': FieldValue.serverTimestamp(),
        'createdAtLocal': issuedAt.toIso8601String(),
        'createdBy': AppSession.nickname,
        'createdByUid': AppSession.uid,
        'createdByEmail': AppSession.email,
        'status': 'issued',
        'billingMode': billingMode,
        'issuer': _currentIssuer.toMap(),
        'paymentStatus': 'paid',
        'caseStatus': 'completed',
        'completionDocumentKind': kind == _BillingPdfKind.shuryoshuu
            ? 'shuryoshuu'
            : 'receipt',
        'billingItemTypes': [billingTypeLabel],
        'billingMonth': billingMonthKey,
        'storeId': storeId,
        'storeName': storeName,
        'recipientType': _recipientTypeForOption(storeId),
        'recipientOptionId': storeId,
        'recipient': recipient.toMap(),
        'lineKeys': <String>[],
        'subtotal': subtotal,
        'subtotal10': subtotal10,
        'subtotal8': subtotal8,
        'tax10': tax10,
        'tax8': tax8,
        'total': total,
        'repaymentEnabled': result.repaymentEnabled,
        'repaymentCurrent': repaymentCurrent,
        'repaymentTotal': repaymentTotal,
        'repaymentMonthlyAmount': repaymentMonthlyAmount,
        'items': lines
            .map((line) => line.toInvoiceMap(line.unitPrice))
            .toList(),
        'receiptId': receiptRef.id,
        'hasSavedPdf': true,
      });
      await _openBillingPdfBytes(bytes: pdfBytes, filename: pdfFileName);
      unawaited(_load());
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$docLabel作成失敗: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      for (final row in rows) {
        row.dispose();
      }
      issueDateController.dispose();
      monthController.dispose();
      repaymentCurrentController.dispose();
      repaymentTotalController.dispose();
      repaymentAmountController.dispose();
      _releasePdfWindow();
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _buildInvoices() {
    if (_invoices.isEmpty) {
      return const Card(child: ListTile(title: Text('発行済みの請求書はまだありません')));
    }
    return Card(
      child: ExpansionTile(
        initiallyExpanded: false,
        leading: const Icon(Icons.receipt_long),
        title: const Text('発行済み請求書・受領書・領収書'),
        subtitle: Text('${_invoices.length}件'),
        children: [
          for (final invoice in _invoices)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF7FF),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFE6D9EA)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${invoice.invoiceNo} / ${invoice.storeName}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '￥${_yen(invoice.total)}',
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Chip(
                      avatar: Icon(
                        invoice.isCompleted
                            ? Icons.check_circle
                            : Icons.schedule,
                        size: 17,
                      ),
                      label: Text(
                        invoice.isCompleted
                            ? '完了（${invoice.isShuryoshuu ? '領収書' : '受領書'}発行済み）'
                            : '未入金',
                      ),
                      backgroundColor: invoice.isCompleted
                          ? Colors.green.shade50
                          : Colors.orange.shade50,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${invoice.billingMonthLabel} / ${invoice.billingItemTypesText} / 締切 ${invoice.paymentDueText} / ${invoice.billingMode == 'monthly_repayment_only' ? '定期返済のみ' : '${invoice.itemCount}明細'}',
                      softWrap: true,
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (invoice.billingMode != 'manual_receipt_only' &&
                            !invoice.isShuryoshuu) ...[
                          OutlinedButton(
                            onPressed: _saving
                                ? null
                                : () => _openInvoicePdf(invoice),
                            child: const Text('請求書'),
                          ),
                          if (invoice.billingMode != 'monthly_repayment_only')
                            OutlinedButton(
                              onPressed: _saving || !_canModifyInvoice(invoice)
                                  ? null
                                  : () => _editInvoicePdf(invoice),
                              child: const Text('請求編集'),
                            ),
                          OutlinedButton(
                            onPressed: _saving || !_canModifyInvoice(invoice)
                                ? null
                                : () => _regenerateInvoicePdf(invoice),
                            child: const Text('PDF再生成'),
                          ),
                        ],
                        ElevatedButton(
                          onPressed:
                              _saving ||
                                  (invoice.receiptId.isEmpty &&
                                      !_canModifyInvoice(invoice))
                              ? null
                              : () => _createReceipt(invoice),
                          child: Text(
                            invoice.receiptId.isEmpty
                                ? '入金確認・書類発行'
                                : (invoice.isShuryoshuu ? '領収書' : '受領書'),
                          ),
                        ),
                        if (invoice.receiptId.isNotEmpty &&
                            invoice.billingMode != 'monthly_repayment_only')
                          OutlinedButton(
                            onPressed: _saving || !_canModifyInvoice(invoice)
                                ? null
                                : () => _editReceiptPdf(invoice),
                            child: Text(invoice.isShuryoshuu ? '領収編集' : '受領編集'),
                          ),
                        TextButton(
                          onPressed: _saving || !_canModifyInvoice(invoice)
                              ? null
                              : () => _cancelInvoice(invoice),
                          child: Text(
                            invoice.billingMode == 'manual' ||
                                    invoice.billingMode ==
                                        'manual_receipt_only' ||
                                    invoice.isShuryoshuu
                                ? '削除'
                                : '取消',
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  bool _canModifyInvoice(_BillingInvoiceSummary invoice) =>
      invoice.createdByUid == AppSession.uid ||
      (AppSession.isSuperAdmin && invoice.createdByUid.isEmpty);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFFFF7FF),
      appBar: AppBar(
        title: const Text('請求・受領管理'),
        actions: [
          IconButton(
            onPressed: _saving ? null : _manageRecipients,
            icon: const Icon(Icons.contact_page_outlined),
            tooltip: '外部・個人の宛名台帳',
          ),
          IconButton(
            onPressed: _saving ? null : _editIssuerProfile,
            icon: const Icon(Icons.account_balance_outlined),
            tooltip: '発行者・振込先設定',
          ),
          if (!_isPersonalBilling)
            IconButton(
              onPressed: _saving
                  ? null
                  : () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const BillingArchivePage(),
                      ),
                    ),
              icon: const Icon(Icons.folder_open_outlined),
              tooltip: '過去の保存書類',
            ),
          IconButton(
            onPressed: _saving ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: SelectableText(_error!),
              )
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text(
                    _isPersonalBilling ? '本人が発行した書類だけを表示・編集します' : '統括管理者',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.deepPurple,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (_hiddenStoreIds.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade50,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.orange.shade200),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.visibility_off_outlined,
                            size: 16,
                            color: Colors.orange.shade800,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '請求情報が非開示になっている店舗が'
                              '${_hiddenStoreIds.length}件あり、'
                              '他の担当者が発行した請求情報は表示されていません。',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.orange.shade900,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (_pendingAckStores.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    for (final store in _pendingAckStores)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.blue.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.blue.shade200),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.visibility_outlined,
                              size: 16,
                              color: Colors.blue.shade800,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '${store.name}：開示されました。内容を確認しますか？',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.blue.shade900,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                minimumSize: const Size(0, 32),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: () =>
                                  _acknowledgeBillingDisclosure(store),
                              child: const Text('確認して見る'),
                            ),
                          ],
                        ),
                      ),
                  ],
                  const SizedBox(height: 8),
                  // 明細の後読み込み完了時に上の案内バナーが増えても、
                  // 入力欄が作り直されて入力中の日本語変換が切れないよう key で固定する。
                  KeyedSubtree(
                    key: const ValueKey('billing-entry-flow'),
                    child: _buildEntryFlow(),
                  ),
                  const SizedBox(height: 8),
                  Container(key: _invoicesSectionKey, child: _buildInvoices()),
                  if (_entryIsMonthly == true &&
                      _entryDocKind != _BillingPdfKind.receipt) ...[
                    const SizedBox(height: 8),
                    if (_linesLoading)
                      const Card(
                        child: Padding(
                          padding: EdgeInsets.all(20),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                      )
                    else if (_monthLoadError != null)
                      Card(
                        child: ListTile(
                          leading: const Icon(Icons.error_outline),
                          title: Text(_monthLoadError!),
                          trailing: IconButton(
                            onPressed: () => _loadMonthData(
                              _selectedMonth,
                              forceRefresh: true,
                            ),
                            icon: const Icon(Icons.refresh),
                            tooltip: '再読み込み',
                          ),
                        ),
                      )
                    else if (_visibleLines.isEmpty)
                      const Card(
                        child: ListTile(title: Text('表示できる未請求明細がありません')),
                      )
                    else
                      for (final line in _visibleLines) _buildLineCard(line),
                  ],
                ],
              ),
      ),
    );
  }
}

class _BillingLiveAmountText extends StatelessWidget {
  const _BillingLiveAmountText({
    required this.priceController,
    required this.rateController,
    required this.fallbackPrice,
    required this.fallbackRate,
    required this.qty,
    required this.parseInt,
    required this.yen,
  });

  final TextEditingController? priceController;
  final TextEditingController? rateController;
  final int fallbackPrice;
  final int fallbackRate;
  final int qty;
  final int Function(String raw) parseInt;
  final String Function(int value) yen;

  @override
  Widget build(BuildContext context) {
    final listenables = <Listenable>[?priceController, ?rateController];
    return AnimatedBuilder(
      animation: Listenable.merge(listenables),
      builder: (context, _) {
        final rawPrice = priceController == null
            ? 0
            : parseInt(priceController!.text);
        final rawRate = rateController == null
            ? 0
            : parseInt(rateController!.text);
        final price = rawPrice > 0 ? rawPrice : fallbackPrice;
        final rate = rawRate > 0 ? rawRate : fallbackRate;
        final billingUnitPrice = rate > 0
            ? (price * rate / 100).round()
            : price;
        final amount = billingUnitPrice * qty;
        return Text(
          '請求単価 ￥${yen(billingUnitPrice)} / 金額 ￥${yen(amount)}',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        );
      },
    );
  }
}

enum _BillingPdfKind { invoice, receipt, shuryoshuu }

class _BillingPdfAssets {
  const _BillingPdfAssets({
    required this.logo,
    required this.stamp,
    required this.mascotInvoice,
    required this.mascotReceipt,
    required this.font,
    required this.boldFont,
  });

  final pw.MemoryImage logo;
  final pw.MemoryImage stamp;
  final pw.MemoryImage mascotInvoice;
  final pw.MemoryImage mascotReceipt;
  final pw.Font font;
  final pw.Font boldFont;
}

class _BillingLine {
  const _BillingLine({
    required this.key,
    required this.batchId,
    required this.batchTitle,
    required this.orderDate,
    required this.storeId,
    required this.storeName,
    required this.itemType,
    required this.itemCode,
    required this.itemName,
    required this.qty,
    this.unitPrice = 0,
    this.listPrice = 0,
    this.purchaseRate = 0,
    this.taxRate = 10,
    this.taxIncluded = false,
    this.billed = false,
  });

  final String key;
  final String batchId;
  final String batchTitle;
  final DateTime orderDate;
  final String storeId;
  final String storeName;
  final String itemType;
  final String itemCode;
  final String itemName;
  final int qty;
  final int unitPrice;
  final int listPrice;
  final int purchaseRate;
  final int taxRate;
  final bool taxIncluded;
  final bool billed;

  int get amount {
    if (!taxIncluded) return qty * unitPrice;
    if (listPrice == 0 || qty == 0) return qty * unitPrice;
    final grossTotal = listPrice * qty;
    return _billingTaxExcludedFromTaxIncludedGross(grossTotal, taxRate);
  }

  _BillingLine copyWith({
    int? unitPrice,
    int? listPrice,
    int? purchaseRate,
    int? taxRate,
    bool? taxIncluded,
    bool? billed,
  }) {
    return _BillingLine(
      key: key,
      batchId: batchId,
      batchTitle: batchTitle,
      orderDate: orderDate,
      storeId: storeId,
      storeName: storeName,
      itemType: itemType,
      itemCode: itemCode,
      itemName: itemName,
      qty: qty,
      unitPrice: unitPrice ?? this.unitPrice,
      listPrice: listPrice ?? this.listPrice,
      purchaseRate: purchaseRate ?? this.purchaseRate,
      taxRate: taxRate ?? this.taxRate,
      taxIncluded: taxIncluded ?? this.taxIncluded,
      billed: billed ?? this.billed,
    );
  }

  Map<String, dynamic> toInvoiceMap(int price) {
    return {
      'lineKey': key,
      'batchId': batchId,
      'batchTitle': batchTitle,
      'orderDateLocal': orderDate.toIso8601String(),
      'storeId': storeId,
      'storeName': storeName,
      'itemType': itemType,
      'itemCode': itemCode,
      'itemName': itemName,
      'qty': qty,
      'unitPrice': price,
      'listPrice': listPrice,
      'purchaseRate': purchaseRate,
      'taxRate': taxRate,
      'taxIncluded': taxIncluded,
      'inputUnitPrice': listPrice,
      'amount': amount,
    };
  }

  static List<_BillingLine> fromInvoiceItems(dynamic raw) {
    if (raw is! List) return <_BillingLine>[];
    return raw.whereType<Map>().map((item) {
      final map = Map<String, dynamic>.from(
        item.map((k, v) => MapEntry(k.toString(), v)),
      );
      final price = inventoryIntValue(map['unitPrice']);
      final qty = inventoryIntValue(map['qty']);
      final taxIncluded = map['taxIncluded'] == true;
      final savedListPrice = inventoryIntValue(map['listPrice']);
      final listPrice = savedListPrice != 0
          ? savedListPrice
          : inventoryIntValue(map['inputUnitPrice']);
      return _BillingLine(
        key: (map['lineKey'] ?? '').toString(),
        batchId: (map['batchId'] ?? '').toString(),
        batchTitle: (map['batchTitle'] ?? '').toString(),
        orderDate:
            DateTime.tryParse((map['orderDateLocal'] ?? '').toString()) ??
            DateTime.now(),
        storeId: (map['storeId'] ?? '').toString(),
        storeName: (map['storeName'] ?? '').toString(),
        itemType: inventoryTypeLabelFromKey(
          normalizeInventoryTypeKey(
            itemType: (map['itemType'] ?? '').toString(),
          ),
        ),
        itemCode: (map['itemCode'] ?? '').toString(),
        itemName: (map['itemName'] ?? '').toString(),
        qty: qty,
        unitPrice: price,
        listPrice: listPrice,
        purchaseRate: inventoryIntValue(map['purchaseRate']),
        taxRate: inventoryIntValue(map['taxRate']) == 8 ? 8 : 10,
        taxIncluded: taxIncluded,
      );
    }).toList();
  }
}

class _BillingPrice {
  const _BillingPrice({
    required this.itemType,
    required this.itemCode,
    required this.itemName,
    required this.unitPrice,
    required this.purchaseRate,
    required this.taxRate,
  });

  final String itemType;
  final String itemCode;
  final String itemName;
  final int unitPrice;
  final int purchaseRate;
  final int taxRate;

  factory _BillingPrice.fromLine(_BillingLine line) => _BillingPrice(
    itemType: line.itemType,
    itemCode: line.itemCode,
    itemName: line.itemName,
    unitPrice: line.unitPrice,
    purchaseRate: line.purchaseRate,
    taxRate: line.taxRate,
  );

  factory _BillingPrice.fromMap(Map<String, dynamic> map) => _BillingPrice(
    itemType: (map['itemType'] ?? '').toString(),
    itemCode: (map['itemCode'] ?? '').toString(),
    itemName: (map['itemName'] ?? '').toString(),
    unitPrice: inventoryIntValue(map['unitPrice']),
    purchaseRate: inventoryIntValue(map['purchaseRate']),
    taxRate: inventoryIntValue(map['taxRate']) == 8 ? 8 : 10,
  );

  _BillingPrice copyWith({int? unitPrice, int? purchaseRate, int? taxRate}) {
    return _BillingPrice(
      itemType: itemType,
      itemCode: itemCode,
      itemName: itemName,
      unitPrice: unitPrice ?? this.unitPrice,
      purchaseRate: purchaseRate ?? this.purchaseRate,
      taxRate: taxRate ?? this.taxRate,
    );
  }

  Map<String, dynamic> toMap() => {
    'itemType': itemType,
    'itemCode': itemCode,
    'itemName': itemName,
    'unitPrice': unitPrice,
    'purchaseRate': purchaseRate,
    'taxRate': taxRate,
  };
}

class _BillingRecipient {
  const _BillingRecipient({
    required this.name,
    required this.postal,
    required this.address1,
    required this.address2,
  });

  final String name;
  final String postal;
  final String address1;
  final String address2;

  List<String> get pdfLines => [
    if (postal.trim().isNotEmpty) postal.trim(),
    if (address1.trim().isNotEmpty) address1.trim(),
    if (address2.trim().isNotEmpty) address2.trim(),
  ];

  factory _BillingRecipient.fromMap(Map<String, dynamic> map) =>
      _BillingRecipient(
        name: (map['name'] ?? '').toString(),
        postal: (map['postal'] ?? '').toString(),
        address1: (map['address1'] ?? '').toString(),
        address2: (map['address2'] ?? '').toString(),
      );

  Map<String, dynamic> toMap() => {
    'name': name,
    'postal': postal,
    'address1': address1,
    'address2': address2,
  };
}

class _ManualRecipientControllers {
  _ManualRecipientControllers([_BillingRecipient? initial])
    : name = TextEditingController(text: initial?.name ?? ''),
      postal = TextEditingController(text: initial?.postal ?? ''),
      address1 = TextEditingController(text: initial?.address1 ?? ''),
      address2 = TextEditingController(text: initial?.address2 ?? '');

  final TextEditingController name;
  final TextEditingController postal;
  final TextEditingController address1;
  final TextEditingController address2;

  _BillingRecipient toRecipient() => _BillingRecipient(
    name: name.text.trim(),
    postal: postal.text.trim(),
    address1: address1.text.trim(),
    address2: address2.text.trim(),
  );
}

class _ManualBillingLineControllers {
  _ManualBillingLineControllers();

  _ManualBillingLineControllers.fromLine(_BillingLine line) {
    sourceKey = line.key;
    batchId = line.batchId;
    batchTitle = line.batchTitle;
    orderDate = line.orderDate;
    storeId = line.storeId;
    storeName = line.storeName;
    type.text = line.itemType.isEmpty ? '任意' : line.itemType;
    code.text = line.itemCode;
    name.text = line.itemName;
    qty.text = line.qty.toString();
    taxIncluded = line.taxIncluded;
    unitPrice.text = line.taxIncluded && line.listPrice > 0
        ? line.listPrice.toString()
        : line.unitPrice.toString();
    purchaseRate = line.purchaseRate;
    taxRate = line.taxRate == 8 ? 8 : 10;
  }

  final TextEditingController type = TextEditingController(text: '任意');
  final TextEditingController code = TextEditingController();
  final TextEditingController name = TextEditingController();
  final TextEditingController qty = TextEditingController(text: '1');
  final TextEditingController unitPrice = TextEditingController();
  String sourceKey = '';
  String batchId = '';
  String batchTitle = '';
  DateTime? orderDate;
  String storeId = '';
  String storeName = '';
  int purchaseRate = 0;
  int taxRate = 10;
  bool taxIncluded = false;

  void dispose() {
    type.dispose();
    code.dispose();
    name.dispose();
    qty.dispose();
    unitPrice.dispose();
  }
}

class _ManualEditInput {
  const _ManualEditInput({
    required this.dateText,
    required this.dueText,
    required this.recipient,
    required this.rows,
  });

  final String dateText;
  final String dueText;
  final _BillingRecipient recipient;
  final List<_ManualBillingLineControllers> rows;
}

class _ManualInvoiceInput {
  const _ManualInvoiceInput({
    required this.storeId,
    required this.monthText,
    required this.dueText,
    required this.repaymentEnabled,
    required this.repaymentCurrentText,
    required this.repaymentTotalText,
    required this.repaymentAmountText,
    required this.rows,
  });

  final String storeId;
  final String monthText;
  final String dueText;
  final bool repaymentEnabled;
  final String repaymentCurrentText;
  final String repaymentTotalText;
  final String repaymentAmountText;
  final List<_ManualBillingLineControllers> rows;
}

class _ManualReceiptInput {
  const _ManualReceiptInput({
    required this.storeId,
    required this.monthText,
    required this.issueDateText,
    required this.repaymentEnabled,
    required this.repaymentCurrentText,
    required this.repaymentTotalText,
    required this.repaymentAmountText,
    required this.rows,
  });

  final String storeId;
  final String monthText;
  final String issueDateText;
  final bool repaymentEnabled;
  final String repaymentCurrentText;
  final String repaymentTotalText;
  final String repaymentAmountText;
  final List<_ManualBillingLineControllers> rows;
}

class _BillingRecipientEntry {
  const _BillingRecipientEntry({
    required this.id,
    required this.type,
    required this.recipient,
    required this.archived,
  });

  static const optionPrefix = 'recipient__';
  final String id;
  final String type;
  final _BillingRecipient recipient;
  final bool archived;

  String get optionId => '$optionPrefix$id';
  String get displayLabel =>
      '${type == 'individual' ? '個人' : '外部事業者'}：${recipient.name}';

  factory _BillingRecipientEntry.fromDoc(
    String id,
    Map<String, dynamic> data,
  ) => _BillingRecipientEntry(
    id: id,
    type: (data['type'] ?? 'external').toString(),
    recipient: _BillingRecipient.fromMap(data),
    archived: data['archived'] == true,
  );
}

class _BillingCompletionInput {
  const _BillingCompletionInput({
    required this.kind,
    required this.paidAt,
    required this.amount,
    required this.method,
    required this.memo,
  });

  final _BillingPdfKind kind;
  final DateTime paidAt;
  final int amount;
  final String method;
  final String memo;
}

class _BillingIssuerProfile {
  const _BillingIssuerProfile({
    required this.name,
    required this.documentPrefix,
    required this.postal,
    required this.address1,
    required this.address2,
    required this.registrationNumber,
    required this.primaryBankLines,
    this.secondaryBankLines = const [],
  });

  static const reStart = _BillingIssuerProfile(
    name: '株式会社Re,stArt',
    documentPrefix: 'AQU',
    postal: '942-0061',
    address1: '新潟県上越市春日新田2-2-2',
    address2: '',
    registrationNumber: 'T4110001034998',
    primaryBankLines: [
      '楽天銀行　第四営業支店',
      '普通　7019450',
      '口座名義　株式会社Re,stArt',
      '（カブ リスタート）代表取締役　清水 広美',
    ],
    secondaryBankLines: [
      'GMOあおぞら銀行　法人営業部',
      '普通　1589610',
      '株式会社Re,stArt',
      'カ）リスタート',
    ],
  );

  final String name;
  final String documentPrefix;
  final String postal;
  final String address1;
  final String address2;
  final String registrationNumber;
  final List<String> primaryBankLines;
  final List<String> secondaryBankLines;

  bool get isComplete => name.trim().isNotEmpty && primaryBankLines.isNotEmpty;

  List<String> get pdfAddressLines => [
    if (postal.trim().isNotEmpty) '〒${postal.trim()}',
    if (address1.trim().isNotEmpty) address1.trim(),
    if (address2.trim().isNotEmpty) address2.trim(),
    if (registrationNumber.trim().isNotEmpty)
      '適格事業者登録番号：${registrationNumber.trim()}',
  ];

  Map<String, dynamic> toMap() => {
    'name': name,
    'documentPrefix': documentPrefix,
    'postal': postal,
    'address1': address1,
    'address2': address2,
    'registrationNumber': registrationNumber,
    'primaryBankLines': primaryBankLines,
    'secondaryBankLines': secondaryBankLines,
  };

  factory _BillingIssuerProfile.fromMap(Map<String, dynamic> data) {
    List<String> lines(dynamic value) => value is List
        ? value
              .map((e) => e.toString())
              .where((e) => e.trim().isNotEmpty)
              .toList()
        : <String>[];
    return _BillingIssuerProfile(
      name: (data['name'] ?? '').toString(),
      documentPrefix: (data['documentPrefix'] ?? 'INV').toString(),
      postal: (data['postal'] ?? '').toString(),
      address1: (data['address1'] ?? '').toString(),
      address2: (data['address2'] ?? '').toString(),
      registrationNumber: (data['registrationNumber'] ?? '').toString(),
      primaryBankLines: lines(data['primaryBankLines']),
      secondaryBankLines: lines(data['secondaryBankLines']),
    );
  }
}

class _BillingInvoiceSummary {
  const _BillingInvoiceSummary({
    required this.id,
    required this.invoiceNo,
    required this.invoiceSeq,
    required this.createdAt,
    required this.billingMonth,
    required this.storeId,
    required this.storeName,
    required this.monthStoreKey,
    required this.paymentDueText,
    required this.billingItemTypes,
    required this.billingMode,
    required this.subtotal,
    required this.tax10,
    required this.tax8,
    required this.total,
    required this.repaymentEnabled,
    required this.repaymentCurrent,
    required this.repaymentTotal,
    required this.repaymentMonthlyAmount,
    required this.itemCount,
    required this.receiptId,
    required this.paymentStatus,
    required this.caseStatus,
    required this.completionDocumentKind,
    required this.createdByUid,
  });

  final String id;
  final String invoiceNo;
  final int invoiceSeq;
  final DateTime createdAt;
  final String billingMonth;
  final String storeId;
  final String storeName;
  final String monthStoreKey;
  final String paymentDueText;
  final List<String> billingItemTypes;
  final String billingMode;
  final int subtotal;
  final int tax10;
  final int tax8;
  final int total;
  final bool repaymentEnabled;
  final int repaymentCurrent;
  final int repaymentTotal;
  final int repaymentMonthlyAmount;
  final int itemCount;
  final String receiptId;
  final String paymentStatus;
  final String caseStatus;
  final String completionDocumentKind;
  final String createdByUid;

  DateTime get billingMonthDate {
    if (billingMonth.length == 6) {
      final year = int.tryParse(billingMonth.substring(0, 4));
      final month = int.tryParse(billingMonth.substring(4, 6));
      if (year != null && month != null) return DateTime(year, month);
    }
    return DateTime(createdAt.year, createdAt.month);
  }

  String get billingMonthLabel =>
      '${billingMonthDate.year}年${billingMonthDate.month}月分';

  String get billingItemTypesText =>
      billingItemTypes.isEmpty ? '商品・テスター・備品' : billingItemTypes.join('・');

  bool get isShuryoshuu =>
      billingMode == 'manual_shuryoshuu_only' ||
      completionDocumentKind == 'shuryoshuu';

  bool get isCompleted => caseStatus == 'completed' || receiptId.isNotEmpty;

  factory _BillingInvoiceSummary.fromDoc(String id, Map<String, dynamic> data) {
    final ts = data['createdAt'];
    final createdAt = ts is Timestamp
        ? ts.toDate()
        : DateTime.tryParse((data['createdAtLocal'] ?? '').toString()) ??
              DateTime.now();
    final rawItems = data['items'];
    final invoiceNo = (data['invoiceNo'] ?? id).toString();
    final parsedSeq = RegExp(r'-(\d+)$').firstMatch(invoiceNo);
    final invoiceSeq = inventoryIntValue(data['invoiceSeq']) > 0
        ? inventoryIntValue(data['invoiceSeq'])
        : (parsedSeq == null ? 0 : int.tryParse(parsedSeq.group(1)!) ?? 0);
    final billingMonth = (data['billingMonth'] ?? '').toString();
    final storeId = (data['storeId'] ?? '').toString();
    final storeName = (data['storeName'] ?? '').toString();
    final monthStoreKey = (data['monthStoreKey'] ?? '').toString();
    final dueText = (data['paymentDueText'] ?? '').toString();
    final rawTypes = data['billingItemTypes'];
    final billingItemTypes = rawTypes is List
        ? rawTypes.map((e) => e.toString()).where((e) => e.isNotEmpty).toList()
        : <String>[];
    return _BillingInvoiceSummary(
      id: id,
      invoiceNo: invoiceNo,
      invoiceSeq: invoiceSeq,
      createdAt: createdAt,
      billingMonth: billingMonth,
      storeId: storeId,
      storeName: storeName.isEmpty ? '店舗未設定' : storeName,
      monthStoreKey: monthStoreKey,
      paymentDueText: dueText.isEmpty ? '-' : dueText,
      billingItemTypes: billingItemTypes,
      billingMode: (data['billingMode'] ?? '').toString(),
      subtotal: inventoryIntValue(data['subtotal']),
      tax10: inventoryIntValue(data['tax10']),
      tax8: inventoryIntValue(data['tax8']),
      total: inventoryIntValue(data['total']),
      repaymentEnabled: data['repaymentEnabled'] == true,
      repaymentCurrent: inventoryIntValue(data['repaymentCurrent']),
      repaymentTotal: inventoryIntValue(data['repaymentTotal']),
      repaymentMonthlyAmount: inventoryIntValue(data['repaymentMonthlyAmount']),
      itemCount: rawItems is List
          ? rawItems.length
          : (data['lineKeys'] is List ? (data['lineKeys'] as List).length : 0),
      receiptId: (data['receiptId'] ?? '').toString(),
      paymentStatus: (data['paymentStatus'] ?? '').toString(),
      caseStatus: (data['caseStatus'] ?? '').toString(),
      completionDocumentKind: (data['completionDocumentKind'] ?? '').toString(),
      createdByUid: (data['createdByUid'] ?? '').toString(),
    );
  }
}
