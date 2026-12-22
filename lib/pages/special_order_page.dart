part of '../main.dart';

// ─────────────────────────────────────────────
// 特別発注・新商品発注ページ
//   顧客リスト … 全員
//   発注期間   … 統括管理者のみ
// ─────────────────────────────────────────────

enum _MasterAddResult { added, alreadyExists, skipped }

class SpecialOrderPage extends StatefulWidget {
  const SpecialOrderPage({
    super.key,
    this.showExpiredOnly = false,
    this.focusProductKey,
  });

  /// 販売終了分のCSV保存と削除（統括管理者のみ）。
  final bool showExpiredOnly;

  /// 通知から開く場合の対象商品。発注期間タブの先頭に表示する。
  final String? focusProductKey;

  @override
  State<SpecialOrderPage> createState() => _SpecialOrderPageState();
}

class _SpecialOrderPageState extends State<SpecialOrderPage> {
  SpecialOrderData? _data;
  StreamSubscription<SpecialOrderData>? _subscription;
  List<LegacyStore> _stores = [];
  String? _error;
  // 販売終了ページで保存したCSVと、その対象の商品ID。削除はこの組にだけ行う。
  String? _archivedCsv;
  Set<String> _archivedIds = {};
  bool _archiveBusy = false;
  // 販売終了からこの月数がたつまでは、削除の対象にしない。
  int _archiveKeepMonths = 6;
  // 発注期間タブの並び順。開いている間は変えない（操作した商品が移動しないように）。
  final List<String> _periodOrder = [];

  // 発注期間タブの種類の絞り込み。null はすべて。
  String? _group;
  String? _roundTab; // RoundState の名前。null=自動
  bool _byRound = true;
  CustomerFocus? _focus; // 顧客リストで移る先
  int _focusSeq = 0;
  TabController? _tabCtl;

  List<SpecialOrderItem> get _items => _data?.items ?? const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final storesDocument = await _loadMasterDocument('stores');
      final allStores = _parseStores(
        storesDocument.data() ?? <String, dynamic>{},
      );
      final viewable = AppSession.operationalStoreIds(
        allStores.map((s) => s.id).toList(),
      ).toSet();
      _stores = allStores.where((s) => viewable.contains(s.id)).toList();
      await _subscription?.cancel();
      if (!mounted) return;
      _subscription =
          _watchSpecialOrders(
            allStores: AppSession.isAdmin || AppSession.isSuperAdmin,
            storeIds: viewable.toList(),
          ).listen(
            (data) => setState(() {
              _data = data;
              _error = null;
            }),
            onError: (Object e) => setState(() => _error = '$e'),
          );
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  /// 発注期間・スケジュールから、顧客リストのお客様のカードへ移る。
  void _focusOrders(
    List<CustomerOrder> orders,
    void Function(BuildContext context)? reopen,
  ) {
    setState(
      () => _focus = CustomerFocus(
        ids: [for (final o in orders) o.id],
        nonce: ++_focusSeq,
        reopen: reopen,
      ),
    );
    _tabCtl?.animateTo(0);
  }

  Future<SpecialOrderData> _loadArchiveSource() async {
    final snapshot = await AppSession.doc('special_orders').get();
    final orders = [
      for (final d in (await _customerOrdersRef.get()).docs)
        CustomerOrder(d.id, d.data()),
    ];
    final raw = Map<String, dynamic>.from(snapshot.data() ?? {});
    for (final kind in [_kHomeCareKind, _kNewProductKind]) {
      raw[_customerOrdersFieldOf(kind)] = {
        for (final o in orders)
          if (o.kind == kind) o.id: o.data,
      };
    }
    return SpecialOrderData(raw, orders);
  }

  String _fmtDateSlash(DateTime d) =>
      '${d.year}/${d.month.toString().padLeft(2, '0')}/'
      '${d.day.toString().padLeft(2, '0')}';
  String _normalizeCode(String s) => String.fromCharCodes(
    s.runes.map((r) {
      if (r >= 0xFF01 && r <= 0xFF5E) return r - 0xFEE0;
      if (r == 0x3000) return 0x20;
      return r;
    }),
  ).toLowerCase().trim();
  Future<void> _addItem({SpecialOrderItem? template}) async {
    final result = await _showRegistrationDialog(
      initial: template,
      duplicateMode: template != null,
    );
    if (result == null) return;

    final newId = FirebaseFirestore.instance.collection('_').doc().id;
    final newItem = SpecialOrderItem(
      id: newId,
      type: result['type'] as String,
      name: result['name'] as String,
      code: result['code'] as String,
      salesStart: result['salesStart'] as DateTime,
      salesEnd: result['salesEnd'] as DateTime,
      arrival: result['arrival'] as DateTime,
      createdAt: DateTime.now(),
      taxExcludedPrice: result['taxExcludedPrice'] as int,
      reducedTax: result['reducedTax'] as bool,
    );

    try {
      await AppSession.doc('special_orders').set({
        'items': FieldValue.arrayUnion([newItem.toMap()]),
      }, SetOptions(merge: true));

      final masterAddResult = result['type'] == 'その他'
          ? _MasterAddResult.skipped
          : await _addToProductAndTesterMastersIfMissing(newItem);

      if (mounted) {
        final masterMessage = switch (masterAddResult) {
          _MasterAddResult.added => '（商品・テスターマスタに追加済み）',
          _MasterAddResult.alreadyExists => '（商品・テスターマスタは既存コードのため追加なし）',
          _MasterAddResult.skipped => '',
        };
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${newItem.name} を登録しました$masterMessage'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('登録失敗: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  /// リスタートAIからコピーした行を貼り付けて、特別発注・新商品発注をまとめて登録する。
  Future<void> _pasteImport() async {
    final toAdd = await showDialog<List<SpecialOrderItem>>(
      context: context,
      builder: (ctx) => _SpecialOrderPasteDialog(existing: _items),
    );
    if (toAdd == null || toAdd.isEmpty) return;
    try {
      await AppSession.doc('special_orders').set({
        'items': FieldValue.arrayUnion([for (final i in toAdd) i.toMap()]),
      }, SetOptions(merge: true));
      var masterAdded = 0;
      for (final item in toAdd) {
        final result = await _addToProductAndTesterMastersIfMissing(item);
        if (result == _MasterAddResult.added) masterAdded += 1;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${toAdd.length}件を登録しました（マスタ追加 $masterAdded件）'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('一括登録失敗: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<_MasterAddResult> _addToProductAndTesterMastersIfMissing(
    SpecialOrderItem item,
  ) async {
    final normalizedCode = _normalizeCode(item.code);
    if (normalizedCode.isEmpty) return _MasterAddResult.skipped;

    final results = await Future.wait([
      AppSession.doc('products').get(),
      AppSession.doc('testers').get(),
    ]);

    final products = _parseItemsFromDoc(results[0]);
    final testers = _parseItemsFromDoc(results[1]);

    LegacyItem? existingProduct;
    for (final product in products) {
      if (_normalizeCode(product.code) == normalizedCode) {
        existingProduct = product;
        break;
      }
    }

    LegacyItem? existingTester;
    for (final tester in testers) {
      if (_normalizeCode(tester.code) == normalizedCode) {
        existingTester = tester;
        break;
      }
    }

    final masterId = existingProduct?.id ?? existingTester?.id ?? item.id;
    final masterItem = {
      'id': masterId,
      'code': item.code,
      'name': item.name,
      'taxExcludedPrice': item.taxExcludedPrice,
      'reducedTax': item.reducedTax,
    };

    final writes = <Future<void>>[];
    if (existingProduct == null) {
      writes.add(
        AppSession.doc('products').set({
          'items': FieldValue.arrayUnion([masterItem]),
        }, SetOptions(merge: true)),
      );
    }
    if (existingTester == null) {
      writes.add(
        AppSession.doc('testers').set({
          'items': FieldValue.arrayUnion([masterItem]),
        }, SetOptions(merge: true)),
      );
    }

    if (writes.isEmpty) return _MasterAddResult.alreadyExists;
    await Future.wait(writes);
    _clearMasterDataCache();
    return _MasterAddResult.added;
  }

  Future<void> _reflectExistingItemsToMasters() async {
    final targetItems = _items
        .where((item) => item.type != 'その他')
        .where((item) => _normalizeCode(item.code).isNotEmpty)
        .toList();

    if (targetItems.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('反映対象がありません'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('既存分をマスタへ反映'),
        content: Text(
          '特別発注・新商品発注の既存登録 ${targetItems.length} 件を確認し、\n'
          '商品マスタ・テスターマスタに未登録のコードだけ追加します。\n\n'
          '同一コードがあるものは追加しません。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('反映する'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      final results = await Future.wait([
        AppSession.doc('products').get(),
        AppSession.doc('testers').get(),
      ]);

      final products = _parseItemsFromDoc(results[0]);
      final testers = _parseItemsFromDoc(results[1]);

      final productByCode = <String, LegacyItem>{};
      for (final product in products) {
        final code = _normalizeCode(product.code);
        if (code.isNotEmpty) productByCode[code] = product;
      }

      final testerByCode = <String, LegacyItem>{};
      for (final tester in testers) {
        final code = _normalizeCode(tester.code);
        if (code.isNotEmpty) testerByCode[code] = tester;
      }

      final productAdds = <Map<String, dynamic>>[];
      final testerAdds = <Map<String, dynamic>>[];
      final productAddCodes = <String>{};
      final testerAddCodes = <String>{};

      for (final item in targetItems) {
        final code = _normalizeCode(item.code);
        final existingProduct = productByCode[code];
        final existingTester = testerByCode[code];
        final masterId = existingProduct?.id ?? existingTester?.id ?? item.id;
        final masterItem = {
          'id': masterId,
          'code': item.code,
          'name': item.name,
          'taxExcludedPrice': item.taxExcludedPrice,
          'reducedTax': item.reducedTax,
        };

        if (existingProduct == null && !productAddCodes.contains(code)) {
          productAdds.add(masterItem);
          productAddCodes.add(code);
        }
        if (existingTester == null && !testerAddCodes.contains(code)) {
          testerAdds.add(masterItem);
          testerAddCodes.add(code);
        }
      }

      final writes = <Future<void>>[];
      if (productAdds.isNotEmpty) {
        writes.add(
          AppSession.doc('products').set({
            'items': FieldValue.arrayUnion(productAdds),
          }, SetOptions(merge: true)),
        );
      }
      if (testerAdds.isNotEmpty) {
        writes.add(
          AppSession.doc('testers').set({
            'items': FieldValue.arrayUnion(testerAdds),
          }, SetOptions(merge: true)),
        );
      }

      if (writes.isNotEmpty) {
        await Future.wait(writes);
        _clearMasterDataCache();
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '反映完了：商品 ${productAdds.length} 件、テスター ${testerAdds.length} 件を追加しました',
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('反映失敗: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _editItem(SpecialOrderItem item) async {
    final result = await _showRegistrationDialog(initial: item);
    if (result == null) return;

    final updated = SpecialOrderItem(
      id: item.id,
      type: result['type'] as String,
      name: result['name'] as String,
      code: result['code'] as String,
      salesStart: result['salesStart'] as DateTime,
      salesEnd: result['salesEnd'] as DateTime,
      arrival: result['arrival'] as DateTime,
      createdAt: item.createdAt,
      taxExcludedPrice: result['taxExcludedPrice'] as int,
      reducedTax: result['reducedTax'] as bool,
    );

    try {
      final doc = await AppSession.doc('special_orders').get();
      final raw = doc.data() ?? {};
      final rawItems = (raw['items'] as List? ?? []).map((e) {
        if (e is Map && (e['id'] ?? '').toString() == item.id) {
          return updated.toMap();
        }
        return e;
      }).toList();
      await AppSession.doc('special_orders').update({'items': rawItems});

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('編集しました'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('編集失敗: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _deleteItem(SpecialOrderItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('削除確認'),
        content: Text('${item.name} を削除しますか？\n顧客の希望は残ります。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('削除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      final doc = await AppSession.doc('special_orders').get();
      final raw = doc.data() ?? {};
      final rawItems = (raw['items'] as List? ?? [])
          .where((e) => !(e is Map && (e['id'] ?? '').toString() == item.id))
          .toList();
      final updates = <String, dynamic>{'items': rawItems};
      if ((raw['orders'] as Map?)?.containsKey(item.id) == true) {
        updates['orders.${item.id}'] = FieldValue.delete();
      }
      if ((raw['deliveries'] as Map?)?.containsKey(item.id) == true) {
        updates['deliveries.${item.id}'] = FieldValue.delete();
      }
      await AppSession.doc('special_orders').update(updates);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('削除しました'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('削除失敗: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<Map<String, dynamic>?> _showRegistrationDialog({
    SpecialOrderItem? initial,
    bool duplicateMode = false,
  }) async {
    String selectedType = initial?.type ?? '特別発注';
    final nameCtrl = TextEditingController(text: initial?.name ?? '');
    final codeCtrl = TextEditingController(text: initial?.code ?? '');
    final priceCtrl = TextEditingController(
      text: (initial != null && initial.taxExcludedPrice > 0)
          ? initial.taxExcludedPrice.toString()
          : '',
    );
    bool reducedTax = initial?.reducedTax ?? false;
    DateTime salesStart = initial?.salesStart ?? DateTime.now();
    DateTime salesEnd =
        initial?.salesEnd ?? DateTime.now().add(const Duration(days: 90));
    DateTime arrival =
        initial?.arrival ?? DateTime.now().add(const Duration(days: 14));
    final isEdit = initial != null && !duplicateMode;

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          Future<void> pickDate(String field) async {
            final init = field == 'start'
                ? salesStart
                : (field == 'end' ? salesEnd : arrival);
            final picked = await showDatePicker(
              context: ctx,
              initialDate: init,
              firstDate: DateTime(2020),
              lastDate: DateTime(2035),
              locale: const Locale('ja'),
            );
            if (picked == null) return;
            setS(() {
              if (field == 'start') {
                salesStart = picked;
              } else if (field == 'end') {
                salesEnd = picked;
              } else {
                arrival = picked;
              }
            });
          }

          String fmtD(DateTime d) =>
              '${d.year}/${d.month.toString().padLeft(2, '0')}/'
              '${d.day.toString().padLeft(2, '0')}';

          Future<void> autoFillPriceFromCode(String rawCode) async {
            final normalized = _normalizeCode(rawCode);
            if (normalized.isEmpty) return;

            final masterData = await _loadMasterData();
            LegacyItem? matchedProduct;
            for (final product in masterData.products) {
              if (_normalizeCode(product.code) == normalized) {
                matchedProduct = product;
                break;
              }
            }

            int? foundPrice;
            bool? foundReducedTax;
            if (matchedProduct != null) {
              foundPrice = matchedProduct.taxExcludedPrice;
              foundReducedTax = matchedProduct.reducedTax;
            } else {
              SpecialOrderItem? matchedSpecialItem;
              for (final existingItem in _items) {
                if (_normalizeCode(existingItem.code) == normalized) {
                  matchedSpecialItem = existingItem;
                  break;
                }
              }
              if (matchedSpecialItem != null) {
                foundPrice = matchedSpecialItem.taxExcludedPrice;
                foundReducedTax = matchedSpecialItem.reducedTax;
              }
            }

            if (foundPrice == null) return;
            setS(() {
              priceCtrl.text = foundPrice! > 0 ? foundPrice.toString() : '';
              reducedTax = foundReducedTax ?? false;
            });
          }

          return AlertDialog(
            title: Text(
              isEdit
                  ? '発注情報を編集'
                  : (duplicateMode ? '複製して新規登録' : '特別発注・新商品発注 登録'),
            ),
            content: SizedBox(
              width: 340,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      '種別',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      children: _kRegisterTypes.map((t) {
                        // 編集では、在庫のまとまりが変わる種類には切り替えられない。
                        final locked =
                            isEdit &&
                            _isHomeCareType(t, initial.name) !=
                                _isHomeCareItem(initial);
                        return ChoiceChip(
                          label: Text(_specialOrderTypeLabel(t)),
                          selected: selectedType == t,
                          onSelected: locked
                              ? null
                              : (_) => setS(() => selectedType = t),
                        );
                      }).toList(),
                    ),
                    if (isEdit)
                      const Padding(
                        padding: EdgeInsets.only(top: 4),
                        child: Text(
                          'ホームケアセットかどうかは、在庫が分かれるため編集では変えられません。',
                          style: TextStyle(fontSize: 11, color: Colors.grey),
                        ),
                      ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(
                        labelText: '商品名',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: codeCtrl,
                      onChanged: autoFillPriceFromCode,
                      decoration: const InputDecoration(
                        labelText: '商品コード',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: priceCtrl,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setS(() {}),
                      decoration: const InputDecoration(
                        labelText: '税抜価格',
                        prefixText: '￥',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Builder(
                      builder: (_) {
                        final price = inventoryIntValue(priceCtrl.text);
                        final taxRate = reducedTax ? 8 : 10;
                        final included = (price * (100 + taxRate) / 100)
                            .round();
                        return Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            price > 0
                                ? '税込価格：￥${included.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',')}（$taxRate%）'
                                : '税込価格：未設定',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey.shade700,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        );
                      },
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: reducedTax,
                      onChanged: (value) {
                        setS(() {
                          reducedTax = value == true;
                        });
                      },
                      title: const Text('軽減税率（8%）'),
                      subtitle: const Text('チェックなしは10%で計算'),
                      controlAffinity: ListTileControlAffinity.leading,
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      '販売期間',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => pickDate('start'),
                            child: Text(
                              fmtD(salesStart),
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 6),
                          child: Text('〜'),
                        ),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => pickDate('end'),
                            child: Text(
                              fmtD(salesEnd),
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      '本店に届く予定日',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 4),
                    OutlinedButton(
                      onPressed: () => pickDate('arrival'),
                      child: Text(fmtD(arrival)),
                    ),
                    if (selectedType == '新規発注')
                      Container(
                        margin: const EdgeInsets.only(top: 12),
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: Colors.blue.shade50,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: Colors.blue.shade200),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.info_outline,
                              size: 14,
                              color: Colors.blue.shade700,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '登録と同時に商品マスタ・テスターマスタに追加されます',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.blue.shade700,
                                ),
                              ),
                            ),
                          ],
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
                  final name = nameCtrl.text.trim();
                  if (name.isEmpty) return;
                  Navigator.of(ctx).pop({
                    'type': selectedType,
                    'name': name,
                    'code': codeCtrl.text.trim(),
                    'salesStart': salesStart,
                    'salesEnd': salesEnd,
                    'arrival': arrival,
                    'taxExcludedPrice': inventoryIntValue(priceCtrl.text),
                    'reducedTax': reducedTax,
                  });
                },
                child: Text(isEdit ? '保存' : '新規登録'),
              ),
            ],
          );
        },
      ),
    );
    nameCtrl.dispose();
    codeCtrl.dispose();
    return result;
  }

  Future<void> _editHomeCareLegacyOrder(
    SpecialOrderItem item,
    String storeId,
    String storeName,
    int currentQty,
  ) async {
    final ctrl = TextEditingController(text: '$currentQty');
    try {
      final result = await showDialog<int?>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('前のやり方で入力された発注分を修正'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.name,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(storeName),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                keyboardType: TextInputType.number,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '発注数',
                  suffixText: '個',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                '0にすると削除します。これは前のやり方で入力された数だけを修正します。',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(null),
              child: const Text('キャンセル'),
            ),
            ElevatedButton(
              onPressed: () {
                final value = int.tryParse(ctrl.text.trim());
                if (value == null || value < 0) return;
                Navigator.of(ctx).pop(value);
              },
              child: const Text('保存'),
            ),
          ],
        ),
      );
      if (result == null) return;
      if (!mounted) return;

      if (result <= 0) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('前のやり方で入力された発注分を削除'),
            content: Text('$storeName の ${item.name} の前のやり方で入力された発注分を削除しますか？'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('キャンセル'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('削除する'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
        await AppSession.doc(
          'special_orders',
        ).update({'orders.${item.id}.$storeId': FieldValue.delete()});
      } else {
        await AppSession.doc('special_orders').set({
          'orders': {
            item.id: {storeId: result},
          },
        }, SetOptions(merge: true));
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('前のやり方で入力された発注分を修正しました'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('修正失敗: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      ctrl.dispose();
    }
  }

  Widget _buildArchiveBar(List<SpecialOrderItem> items) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ElevatedButton.icon(
            onPressed: _archiveBusy || items.isEmpty
                ? null
                : () => _selectArchiveItems(items),
            icon: const Icon(Icons.checklist, size: 18),
            label: const Text('商品を選んでCSVで保存'),
          ),
          OutlinedButton.icon(
            onPressed: _archiveBusy || _archivedCsv == null
                ? null
                : _deleteArchived,
            style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
            icon: const Icon(Icons.delete_outline, size: 18),
            label: Text(
              _archivedCsv == null
                  ? '保存した分を削除'
                  : '保存した${_archivedIds.length}件を削除',
            ),
          ),
          Text(
            '削除できるのは、CSVに保存した商品だけです。',
            style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
          ),
        ],
      ),
    );
  }

  Future<void> _selectArchiveItems(List<SpecialOrderItem> items) async {
    final selected = <String>{};
    var months = _archiveKeepMonths;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final now = DateTime.now();
          final candidates = items
              .where((i) => isSpecialOrderArchivable(i.salesEnd, months, now))
              .toList();
          final keptCount = items.length - candidates.length;
          final allSelected =
              candidates.isNotEmpty && selected.length == candidates.length;
          return AlertDialog(
            title: const Text('削除する商品を選ぶ'),
            content: SizedBox(
              width: 520,
              height: 480,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Text('残す期間: '),
                      DropdownButton<int>(
                        value: months,
                        items: const [
                          DropdownMenuItem(value: 1, child: Text('1か月')),
                          DropdownMenuItem(value: 3, child: Text('3か月')),
                          DropdownMenuItem(value: 6, child: Text('6か月')),
                          DropdownMenuItem(value: 12, child: Text('1年')),
                          DropdownMenuItem(value: 24, child: Text('2年')),
                          DropdownMenuItem(value: 0, child: Text('指定なし')),
                        ],
                        onChanged: (value) => setDialogState(() {
                          months = value ?? months;
                          // 対象外になった商品は選択から外す。
                          selected.removeWhere(
                            (id) => !items.any(
                              (i) =>
                                  i.id == id &&
                                  isSpecialOrderArchivable(
                                    i.salesEnd,
                                    months,
                                    now,
                                  ),
                            ),
                          );
                        }),
                      ),
                    ],
                  ),
                  if (keptCount > 0)
                    Text(
                      '販売終了から期間がたっていない $keptCount 件は表示していません。',
                      style: const TextStyle(fontSize: 12),
                    ),
                  CheckboxListTile(
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text('すべて選択（${candidates.length}件）'),
                    value: allSelected,
                    onChanged: candidates.isEmpty
                        ? null
                        : (v) => setDialogState(() {
                            selected.clear();
                            if (v == true) {
                              selected.addAll(candidates.map((i) => i.id));
                            }
                          }),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: candidates.isEmpty
                        ? const Center(child: Text('対象の商品はありません'))
                        : ListView.builder(
                            itemCount: candidates.length,
                            itemBuilder: (_, index) {
                              final item = candidates[index];
                              return CheckboxListTile(
                                dense: true,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                title: Text(item.name),
                                subtitle: Text(
                                  'コード: ${item.code}　'
                                  '販売期間: ${_fmtDateSlash(item.salesStart)}'
                                  ' 〜 ${_fmtDateSlash(item.salesEnd)}',
                                ),
                                value: selected.contains(item.id),
                                onChanged: (v) => setDialogState(() {
                                  if (v == true) {
                                    selected.add(item.id);
                                  } else {
                                    selected.remove(item.id);
                                  }
                                }),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('戻る'),
              ),
              ElevatedButton(
                onPressed: selected.isEmpty
                    ? null
                    : () => Navigator.of(ctx).pop(true),
                child: Text('${selected.length}件をCSVで保存'),
              ),
            ],
          );
        },
      ),
    );
    if (!mounted) return;
    _archiveKeepMonths = months;
    if (confirmed != true) return;
    await _saveArchiveCsv(items.where((i) => selected.contains(i.id)).toList());
  }

  Map<String, String> get _storeNamesById => {
    for (final store in _stores) store.id: store.name,
  };

  Future<void> _saveArchiveCsv(List<SpecialOrderItem> items) async {
    final ids = items.map((i) => i.id).toSet();
    setState(() => _archiveBusy = true);
    try {
      final current = await _loadArchiveSource();
      final csv = buildSpecialOrderArchiveCsv(
        current.raw,
        ids,
        _storeNamesById,
      );
      final blob = html.Blob([
        utf8.encode('\ufeff$csv'),
      ], 'text/csv;charset=utf-8');
      final url = html.Url.createObjectUrlFromBlob(blob);
      final now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      html.AnchorElement(href: url)
        ..download =
            '販売終了発注_${now.year}${two(now.month)}${two(now.day)}_'
            '${two(now.hour)}${two(now.minute)}.csv'
        ..click();
      html.Url.revokeObjectUrl(url);
      if (!mounted) return;
      setState(() {
        _archivedCsv = csv;
        _archivedIds = ids;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('CSVを保存しました。中身を確認してから削除してください。')),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('CSV保存失敗: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _archiveBusy = false);
    }
  }

  Future<void> _deleteArchived() async {
    final savedCsv = _archivedCsv;
    if (savedCsv == null || !AppSession.isSuperAdmin) return;
    final ids = _archivedIds;
    setState(() => _archiveBusy = true);
    try {
      final ref = AppSession.doc('special_orders');
      final current = await _loadArchiveSource();
      final plan = planSpecialOrderPurge(current.raw, ids);
      if (!mounted) return;
      if (!await _confirmArchiveDelete(ids.length, plan)) return;

      // CSV保存の後に内容が変わっていたら、保存し直してもらう。
      final latest = await _loadArchiveSource();
      final done =
          buildSpecialOrderArchiveCsv(latest.raw, ids, _storeNamesById) ==
          savedCsv;
      if (done) {
        final updates = planSpecialOrderPurge(latest.raw, ids).updates;
        final batch = FirebaseFirestore.instance.batch();
        // 顧客注文の旧データは private/legacy に移してあるので、分けて消す。
        bool isLegacyOrder(String path) => [
          _kHomeCareKind,
          _kNewProductKind,
        ].any((k) => path.startsWith('${_customerOrdersFieldOf(k)}.'));
        batch.update(ref, {
          for (final e in updates.entries)
            if (!isLegacyOrder(e.key)) e.key: e.value ?? FieldValue.delete(),
        });
        final legacyRef = ref.collection('private').doc('legacy');
        final legacyDeletes = {
          for (final path in updates.keys)
            if (isLegacyOrder(path)) path: FieldValue.delete(),
        };
        if (legacyDeletes.isNotEmpty && (await legacyRef.get()).exists) {
          batch.update(legacyRef, legacyDeletes);
        }
        for (final order in latest.orders) {
          final field = _customerOrdersFieldOf(order.kind);
          if (updates.containsKey('$field.${order.id}')) {
            batch.delete(_customerOrdersRef.doc(order.id));
          }
        }
        await batch.commit();
      }
      if (!mounted) return;
      setState(() {
        _archivedCsv = null;
        _archivedIds = {};
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(done ? '削除しました' : 'CSVを保存した後に内容が変わっています。もう一度保存してください。'),
          backgroundColor: done ? Colors.green : Colors.orange,
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('削除失敗: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _archiveBusy = false);
    }
  }

  Future<bool> _confirmArchiveDelete(
    int count,
    SpecialOrderPurgePlan plan,
  ) async {
    final force = plan.warnings.isNotEmpty;
    var checked = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(force ? '残っている分も削除しますか？' : '削除しますか？'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('CSVに保存した $count 件を削除します。元に戻せません。'),
                for (final note in plan.notes) ...[
                  const SizedBox(height: 8),
                  Text(note),
                ],
                for (final warning in plan.warnings) ...[
                  const SizedBox(height: 8),
                  Text(warning, style: TextStyle(color: Colors.red.shade700)),
                ],
                if (force)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: checked,
                    onChanged: (v) =>
                        setDialogState(() => checked = v ?? false),
                    title: const Text('CSVの中身と上の内容を確認しました'),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('戻る'),
            ),
            ElevatedButton(
              onPressed: force && !checked
                  ? null
                  : () => Navigator.of(ctx).pop(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
              ),
              child: Text(force ? '強制削除する' : '削除する'),
            ),
          ],
        ),
      ),
    );
    return confirmed == true;
  }

  Future<void> _addCustomerOrder() async {
    final data = _data;
    if (data == null) return;
    final input = await showCustomerOrderDialog(
      context,
      data: data,
      stores: _stores,
    );
    if (input == null || !mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('この内容で登録しますか？'),
        content: Text(
          '${input['itemName']}\n${input['customerCode']} / '
          '${input['customerName']}\n${input['storeName']}　${input['qty']} 個'
          '${AppSession.isSuperAdmin ? '' : '\n\n登録後は自分で取り消せません'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('登録する'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final ref = _customerOrdersRef.doc();
    try {
      await ref.set({
        ...input,
        'id': ref.id,
        'lottery': 'undecided',
        'reserved': false,
        'delivered': false,
        'paid': false,
        'orderedAt': FieldValue.serverTimestamp(),
        'createdBy': AppSession.uid,
        'createdByName': AppSession.nickname,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('登録しました'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('登録失敗: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Widget _buildPeriods(SpecialOrderData data) {
    final focus = widget.focusProductKey;
    final added =
        data.products.keys.where((k) => !_periodOrder.contains(k)).toList()
          ..sort((a, b) {
            if (a == focus) return -1;
            if (b == focus) return 1;
            final need = (data.demandOf(b).required > 0 ? 1 : 0).compareTo(
              data.demandOf(a).required > 0 ? 1 : 0,
            );
            if (need != 0) return need;
            return _naturalCompare(
              data.products[a]!.last.code,
              data.products[b]!.last.code,
            );
          });
    _periodOrder.addAll(added);
    final all = _periodOrder.where(data.products.containsKey).toList();
    final keys = all
        .where((k) => _group == null || data.groupOfProduct(k) == _group)
        .toList();

    final today = jstDate(DateTime.now());
    final rounds = [
      for (final r in buildRounds(data, today))
        if (r.items.any((i) => keys.contains(_productKeyOf(i)))) r,
    ];
    final counts = {
      for (final s in RoundState.values)
        s: rounds.where((r) => r.state == s).length,
    };
    // 要発注のある回の数。受付中・次回でなくても見落とさないように札に出す。
    final alerts = {
      for (final s in RoundState.values)
        s: rounds
            .where(
              (r) =>
                  r.state == s &&
                  (roundMetrics(data, r, today, withRequired: true).required ??
                          0) >
                      0,
            )
            .length,
    };
    // 商品がいま発注する先の回（受付中、なければ次回、なければ最後の回）。
    String homeItemId(String key) {
      final periods = data.periodsOf(key);
      final target = activePeriod(periods, today) ?? nextPeriod(periods, today);
      return target?.id ?? data.products[key]!.last.id;
    }

    var tab =
        _roundTab != null && RoundState.values.any((s) => s.name == _roundTab)
        ? RoundState.values.byName(_roundTab!)
        : defaultRoundState(rounds);

    // 通知から開いたときは、その商品の回を開く。
    if (_roundTab == null &&
        focus != null &&
        data.products.containsKey(focus)) {
      final id = homeItemId(focus);
      final r = rounds.where((r) => r.itemIds.contains(id)).firstOrNull;
      if (r != null) tab = r.state;
    }

    final content = <Widget>[];
    if (_byRound) {
      for (final r in roundsInState(rounds, tab)) {
        final inRound = [
          for (final k in keys)
            if (data.products[k]!.any((i) => r.itemIds.contains(i.id))) k,
        ];
        content.add(
          RoundBand(
            round: r,
            today: today,
            metrics: roundMetrics(data, r, today, withRequired: true),
            pendingCount: roundHasPendingLink(r.state)
                ? pendingCustomerCount(
                    pendingOrders(data, _stores, itemIds: r.itemIds),
                  )
                : 0,
            onPending: () => openPendingOrders(
              context,
              orders: pendingOrders(data, _stores, itemIds: r.itemIds),
              stores: _stores,
              onFocus: _focusOrders,
            ),
            children: [
              for (final key in inRound)
                if (r.itemIds.contains(homeItemId(key)))
                  ProductPeriodCard(
                    key: ValueKey('${r.key}|$key'),
                    data: data,
                    productKey: key,
                    stores: _stores,
                    highlighted: key == focus,
                    showPeriodList: false,
                    onEditPeriod: _editItem,
                    onDuplicatePeriod: (item) => _addItem(template: item),
                    onDeletePeriod: _deleteItem,
                    onEditLegacy: _editHomeCareLegacyOrder,
                  )
                else
                  _roundProductLine(data, key, r),
            ],
          ),
        );
      }
    } else {
      for (final key in keys) {
        if (!rounds.any(
          (r) =>
              r.state == tab &&
              data.products[key]!.any((i) => r.itemIds.contains(i.id)),
        )) {
          continue;
        }
        content.add(
          ProductPeriodCard(
            key: ValueKey(key),
            data: data,
            productKey: key,
            stores: _stores,
            highlighted: key == focus,
            onEditPeriod: _editItem,
            onDuplicatePeriod: (item) => _addItem(template: item),
            onDeletePeriod: _deleteItem,
            onEditLegacy: _editHomeCareLegacyOrder,
          ),
        );
      }
    }

    return ListView(
      // 右下の登録ボタンに隠れないよう、下に十分な余白を取る。
      padding: const EdgeInsets.only(bottom: 140),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RoundStateTabs(
                selected: tab.name,
                counts: counts,
                alerts: alerts,
                onSelected: (v) => setState(() => _roundTab = v),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                    ),
                    segments: const [
                      ButtonSegment(value: true, label: Text('期間別')),
                      ButtonSegment(value: false, label: Text('商品別')),
                    ],
                    selected: {_byRound},
                    onSelectionChanged: (v) =>
                        setState(() => _byRound = v.first),
                  ),
                  _groupButton(data, all),
                ],
              ),
            ],
          ),
        ),
        if (content.isEmpty)
          const Padding(
            padding: EdgeInsets.all(32),
            child: Center(child: Text('この状態の回はありません')),
          ),
        ...content,
      ],
    );
  }

  /// 発注の操作は別の回の帯で行う商品。この回での希望の数だけを1行で見せる。
  Widget _roundProductLine(
    SpecialOrderData data,
    String key,
    OrderRound round,
  ) {
    final latest = data.products[key]!.last;
    final orders = ordersInRound(data, round, data.ordersOf(key));
    final wish = orders
        .where((o) => !o.isLost)
        .fold(0, (total, o) => total + o.qty);
    final today = jstDate(DateTime.now());
    final periods = data.periodsOf(key);
    final target = activePeriod(periods, today) ?? nextPeriod(periods, today);
    final home = target == null
        ? null
        : data.items.where((i) => i.id == target.id).firstOrNull;
    final canLink = roundHasPendingLink(round.state);
    return ListTile(
      dense: true,
      trailing: canLink ? const Icon(Icons.chevron_right) : null,
      onTap: canLink
          ? () => openPendingOrders(
              context,
              orders: pendingOrders(
                data,
                _stores,
                itemIds: round.itemIds,
                productKey: key,
              ),
              stores: _stores,
              onFocus: _focusOrders,
            )
          : null,
      title: Text('${latest.name}（${latest.code}）'),
      subtitle: Text(
        'この回の希望 $wish個'
        '${home == null ? '' : '　発注は${roundNameOf(calendarDate(home.arrival))}で行います'}',
      ),
    );
  }

  /// 種類の絞り込み。1つのボタンに畳む。
  Widget _groupButton(SpecialOrderData data, List<String> all) {
    final entries = <String?, String>{null: 'すべて', ..._kGroupLabels}.entries
        .where(
          (e) =>
              e.key == null || all.any((k) => data.groupOfProduct(k) == e.key),
        )
        .toList();
    int countOf(String? g) =>
        all.where((k) => g == null || data.groupOfProduct(k) == g).length;
    // 今すぐ発注が必要な商品の数。選択肢にも添えて、見落とさないようにする。
    int urgentOf(String? g) => all
        .where(
          (k) =>
              (g == null || data.groupOfProduct(k) == g) &&
              data.demandOf(k).required > 0,
        )
        .length;
    final current = _group == null ? 'すべて' : (_kGroupLabels[_group] ?? 'すべて');
    return PopupMenuButton<String?>(
      key: const ValueKey('group-filter'),
      tooltip: '種類で絞り込む',
      onSelected: (g) => setState(() => _group = g),
      itemBuilder: (_) => [
        for (final e in entries)
          CheckedPopupMenuItem<String?>(
            value: e.key,
            checked: _group == e.key,
            child: Text(
              '${e.value} ${countOf(e.key)}'
              '${urgentOf(e.key) > 0 ? '（要発注あり ${urgentOf(e.key)}）' : ''}',
            ),
          ),
      ],
      child: IgnorePointer(
        child: OutlinedButton.icon(
          onPressed: () {},
          icon: const Icon(Icons.filter_list, size: 18),
          label: Text('種類: $current'),
        ),
      ),
    );
  }

  Widget _buildExpired() {
    final items = _items.where((i) => i.isExpired).toList()
      ..sort((a, b) => b.salesEnd.compareTo(a.salesEnd));
    return Column(
      children: [
        _buildArchiveBar(items),
        Expanded(
          child: ListView(
            children: [
              for (final item in items)
                ListTile(
                  title: Text('${item.name}（${item.code}）'),
                  subtitle: Text(
                    '${_fmtDateSlash(item.salesStart)} 〜 '
                    '${_fmtDateSlash(item.salesEnd)}',
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _message(String text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(text, textAlign: TextAlign.center),
    ),
  );

  Widget _body(Widget Function(SpecialOrderData) build) {
    final data = _data;
    if (_error != null) return _message('読み込みエラー: $_error');
    if (data == null) return const Center(child: CircularProgressIndicator());
    if (_stores.isEmpty) {
      return _message('閲覧できる店舗がありません。\n管理者にお問い合わせください。');
    }
    return build(data);
  }

  @override
  Widget build(BuildContext context) {
    final isSuperAdmin = AppSession.isSuperAdmin;
    final refresh = IconButton(
      icon: const Icon(Icons.refresh),
      tooltip: '再読み込み',
      onPressed: _load,
    );

    final schedule = IconButton(
      icon: const Icon(Icons.event_note),
      tooltip: '発注スケジュール（商品ごとの受付期間・届く予定）',
      onPressed: _data == null
          ? null
          : () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => SpecialOrderSchedulePage(
                  data: _data!,
                  stores: _stores,
                  onFocusOrders: _focusOrders,
                ),
              ),
            ),
    );

    if (widget.showExpiredOnly && isSuperAdmin) {
      return Scaffold(
        appBar: AppBar(title: const Text('販売終了'), actions: [refresh]),
        body: _body((_) => _buildExpired()),
      );
    }

    final customers = _body(
      (data) =>
          CustomerOrderList(data: data, stores: _stores, focus: _focus),
    );
    if (!isSuperAdmin) {
      return Scaffold(
        backgroundColor: const Color(0xFFFFF7FF),
        appBar: AppBar(
          title: const Text('特別発注・新商品発注'),
          actions: [schedule, refresh],
        ),
        body: customers,
        floatingActionButton: FloatingActionButton(
          onPressed: _addCustomerOrder,
          tooltip: '新規登録',
          child: const Icon(Icons.add),
        ),
      );
    }

    return DefaultTabController(
      length: 2,
      initialIndex: widget.focusProductKey == null ? 0 : 1,
      child: Builder(
        builder: (context) {
          final tabs = DefaultTabController.of(context);
          _tabCtl = tabs;
          return Scaffold(
            backgroundColor: const Color(0xFFFFF7FF),
            appBar: AppBar(
              title: const Text('特別発注・新商品発注'),
              bottom: const TabBar(
                tabs: [
                  Tab(text: '顧客リスト'),
                  Tab(text: '発注期間'),
                ],
              ),
              actions: [
                IconButton(
                  icon: const Icon(Icons.archive_outlined),
                  tooltip: '販売終了ページ',
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) =>
                          const SpecialOrderPage(showExpiredOnly: true),
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.content_paste_go),
                  tooltip: '期間を貼り付けて一括登録',
                  onPressed: _pasteImport,
                ),
                IconButton(
                  icon: const Icon(Icons.sync),
                  tooltip: '既存分を商品・テスターへ反映',
                  onPressed: _reflectExistingItemsToMasters,
                ),
                schedule,
                refresh,
              ],
            ),
            body: TabBarView(children: [customers, _body(_buildPeriods)]),
            floatingActionButton: AnimatedBuilder(
              animation: tabs,
              builder: (context, _) => FloatingActionButton.extended(
                onPressed: tabs.index == 0 ? _addCustomerOrder : _addItem,
                icon: const Icon(Icons.add),
                label: Text(tabs.index == 0 ? '希望を登録' : '発注期間を登録'),
              ),
            ),
          );
        },
      ),
    );
  }
}

String _customerOrdersFieldOf(String kind) => kind == _kHomeCareKind
    ? 'homeCareCustomerOrders'
    : 'newProductCustomerOrders';

DateTime _readLogTimestamp(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is String && value.isNotEmpty) {
    return DateTime.tryParse(value) ?? DateTime.fromMillisecondsSinceEpoch(0);
  }
  return DateTime.fromMillisecondsSinceEpoch(0);
}

// ─────────────────────────────────────────────
// ロット発注の記録（homeCareLotOrders / newProductLotOrders 共通）
// ─────────────────────────────────────────────

class _LotOrderEntry {
  const _LotOrderEntry({
    required this.id,
    required this.lotKey,
    required this.itemCode,
    required this.lotCount,
    required this.lotSize,
    required this.qty,
    required this.status,
    required this.orderedAt,
    required this.orderedBy,
    this.arrivedAt,
    this.arrivedBy = '',
  });

  final String id;
  final String lotKey;
  final String itemCode;
  final int lotCount;
  final int lotSize; // 発注時点のロットサイズのスナップショット
  final int qty; // lotCount * lotSize
  final String status; // 'ordered' | 'arrived'
  final DateTime orderedAt;
  final String orderedBy;
  final DateTime? arrivedAt;
  final String arrivedBy;

  bool get isArrived => status == 'arrived';

  factory _LotOrderEntry.fromMap(String fallbackId, Map<String, dynamic> map) {
    return _LotOrderEntry(
      id: (map['id'] ?? fallbackId).toString(),
      lotKey: (map['lotKey'] ?? map['key'] ?? '').toString(),
      itemCode: (map['itemCode'] ?? map['code'] ?? '').toString(),
      lotCount: max(0, inventoryIntValue(map['lotCount'])),
      lotSize: max(0, inventoryIntValue(map['lotSize'])),
      qty: max(0, inventoryIntValue(map['qty'])),
      status: (map['status'] ?? 'ordered').toString() == 'arrived'
          ? 'arrived'
          : 'ordered',
      orderedAt: _readLogTimestamp(map['orderedAt']),
      orderedBy: (map['orderedBy'] ?? '').toString(),
      arrivedAt: map['arrivedAt'] == null
          ? null
          : _readLogTimestamp(map['arrivedAt']),
      arrivedBy: (map['arrivedBy'] ?? '').toString(),
    );
  }

  _LotOrderEntry copyWith({
    String? status,
    DateTime? arrivedAt,
    String? arrivedBy,
  }) {
    return _LotOrderEntry(
      id: id,
      lotKey: lotKey,
      itemCode: itemCode,
      lotCount: lotCount,
      lotSize: lotSize,
      qty: qty,
      status: status ?? this.status,
      orderedAt: orderedAt,
      orderedBy: orderedBy,
      arrivedAt: arrivedAt ?? this.arrivedAt,
      arrivedBy: arrivedBy ?? this.arrivedBy,
    );
  }
}
