part of '../main.dart';

// ─────────────────────────────────────────────
// 特別発注・新商品発注: データの読み書き
//
// org_{orgId}__special_orders
//   items / *Lots / *LotOrders … 発注期間・在庫・発注（書き込みは統括管理者のみ）
//   customer_orders/{id}       … 顧客の希望（1件1ドキュメント）
//   private/legacy             … 移行前の旧データ（統括管理者のみ）。画面では使わない。
// ─────────────────────────────────────────────

const _kHomeCareKind = 'homeCare';
const _kNewProductKind = 'newProduct';

const Map<String, String> _kLotteryLabels = {
  'undecided': 'まだ決まっていない',
  'won': '当たり',
  'lost': 'はずれ',
};

/// 画面で操作する2つのフラグ（「渡した」が最後の段階）。保存済みの入金データ（paid）は消さず、画面には出さない。
const Map<String, String> _kOrderFlagLabels = {
  'reserved': '取っておいた',
  'delivered': '渡した',
};

CollectionReference<Map<String, dynamic>> get _customerOrdersRef =>
    AppSession.doc('special_orders').collection('customer_orders');

const _kTypeHomeCare = 'ホームケアセット';

/// 登録時に選ぶ種類。保存する値は従来のまま（新商品は '新規発注'）。
const _kRegisterTypes = [_kTypeHomeCare, '新規発注', '特別発注', 'その他'];

String _specialOrderTypeLabel(String type) => type == '新規発注' ? '新商品' : type;

/// ホームケアセットとして扱うか。昔の登録（種類が「特別発注」で
/// 商品名に「ホームケア」を含む）も、そのままホームケアセットに入れる。
bool _isHomeCareType(String type, String name) {
  if (type == _kTypeHomeCare) return true;
  final lower = name.toLowerCase();
  return type == '特別発注' &&
      (lower.contains('ホームケア') ||
          lower.contains('homecare') ||
          lower.contains('home care'));
}

bool _isHomeCareItem(SpecialOrderItem item) =>
    _isHomeCareType(item.type, item.name);

/// 画面の分け方。ホームケアセット / 新商品 / 特別発注 / その他。
const Map<String, String> _kGroupLabels = {
  'homecare': 'ホームケアセット',
  'new': '新商品',
  'special': '特別発注',
  'other': 'その他',
};

String _specialOrderGroupOf(SpecialOrderItem item) {
  if (_isHomeCareItem(item)) return 'homecare';
  return switch (item.type) {
    '新規発注' => 'new',
    '特別発注' => 'special',
    _ => 'other',
  };
}

String _productKeyOf(SpecialOrderItem item) => _isHomeCareItem(item)
    ? specialOrderHomeCareLotKey(item.code, item.name)
    : specialOrderNewProductLotKey(item.code, item.name);

class CustomerOrder {
  const CustomerOrder(this.id, this.data);

  final String id;
  final Map<String, dynamic> data;

  String _text(String key) => (data[key] ?? '').toString();

  String get kind => _text('kind');
  String get itemId => _text('itemId');
  String get productKey => _text('lotKey');
  String get itemCode => _text('itemCode');
  String get itemName => _text('itemName');
  String get customerCode => _text('customerCode');
  String get customerName => _text('customerName');
  String get storeId => _text('storeId');
  String get storeName => _text('storeName');
  String get staffName => _text('staffName');
  int get qty => max(0, inventoryIntValue(data['qty']));
  // 登録直後はサーバー時刻がまだ届いていないので、いまの時刻とみなす。
  DateTime get receivedAt => data['orderedAt'] == null
      ? DateTime.now()
      : _readLogTimestamp(data['orderedAt']);
  String get lottery => _kLotteryLabels.containsKey(data['lottery'])
      ? _text('lottery')
      : 'undecided';
  bool get isLost => lottery == 'lost';
  bool flag(String name) => data[name] == true;
  bool get reserved => flag('reserved');
  bool get delivered => flag('delivered');
  bool get paid => flag('paid');

  /// 「実行者 日時」の表示。記録がなければ空（移行前のデータ）。
  String history(String name) {
    final who = _text('${name}ByName');
    final at = data['${name}At'];
    final when = at == null ? '' : _fmtDateTime(_readLogTimestamp(at));
    return '$who $when'.trim();
  }
}

String _fmtDateTime(DateTime d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year}/${two(d.month)}/${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}

/// 画面と通知で使う、特別発注ドキュメント全体と顧客の希望。
class SpecialOrderData {
  SpecialOrderData(this.raw, this.orders);

  final Map<String, dynamic> raw;
  final List<CustomerOrder> orders;

  late final List<SpecialOrderItem> items = _specialOrderItems(raw);

  late final Map<String, List<SpecialOrderItem>> products = () {
    final result = <String, List<SpecialOrderItem>>{};
    for (final item in items) {
      result.putIfAbsent(_productKeyOf(item), () => []).add(item);
    }
    for (final list in result.values) {
      list.sort((a, b) => a.salesStart.compareTo(b.salesStart));
    }
    return result;
  }();

  String groupOfProduct(String productKey) {
    final list = products[productKey];
    return list == null || list.isEmpty
        ? 'other'
        : _specialOrderGroupOf(list.last);
  }

  String groupOfOrder(CustomerOrder order) {
    if (products.containsKey(order.productKey)) {
      return groupOfProduct(order.productKey);
    }
    return order.kind == _kHomeCareKind ? 'homecare' : 'other';
  }

  List<OrderPeriod> periodsOf(String productKey) => [
    for (final i in products[productKey] ?? const <SpecialOrderItem>[])
      OrderPeriod(
        id: i.id,
        productKey: productKey,
        start: i.salesStart,
        end: i.salesEnd,
        arrival: i.arrival,
      ),
  ];

  List<CustomerOrder> ordersOf(String productKey) =>
      orders.where((o) => o.productKey == productKey).toList();

  /// この注文が入る期間のID。期間が未登録なら空。
  String periodIdOf(CustomerOrder order) {
    if (items.any((i) => i.id == order.itemId)) return order.itemId;
    final periods = periodsOf(order.productKey);
    return periodForDay(periods, jstDate(order.receivedAt))?.id ?? '';
  }

  String _lotsField(String productKey) =>
      productKey.startsWith('np_') ? 'newProductLots' : 'homeCareLots';

  String lotOrdersField(String productKey) => productKey.startsWith('np_')
      ? 'newProductLotOrders'
      : 'homeCareLotOrders';

  Map<String, dynamic> lotOf(String productKey) {
    final lot = (raw[_lotsField(productKey)] as Map?)?[productKey];
    return lot is Map ? Map<String, dynamic>.from(lot) : {};
  }

  int lotSizeOf(String productKey) =>
      max(1, inventoryIntValue(lotOf(productKey)['lotSize']));

  // ignore: library_private_types_in_public_api
  List<_LotOrderEntry> lotOrdersOf(String productKey) {
    final source = raw[lotOrdersField(productKey)];
    if (source is! Map) return [];
    return [
      for (final e in source.entries)
        if (e.value is Map && (e.value as Map)['lotKey'] == productKey)
          _LotOrderEntry.fromMap(
            e.key.toString(),
            Map<String, dynamic>.from(e.value as Map),
          ),
    ]..sort((a, b) => b.orderedAt.compareTo(a.orderedAt));
  }

  ProductDemand demandOf(String productKey) {
    var undelivered = 0;
    var delivered = 0;
    for (final o in ordersOf(productKey)) {
      if (o.delivered) {
        delivered += o.qty;
      } else if (!o.isLost) {
        undelivered += o.qty;
      }
    }
    return ProductDemand(
      undelivered: undelivered,
      delivered: delivered,
      arrivedTotal: max(0, inventoryIntValue(lotOf(productKey)['remaining'])),
      incoming: lotOrdersOf(
        productKey,
      ).where((o) => !o.isArrived).fold(0, (total, o) => total + o.qty),
      lotSize: lotSizeOf(productKey),
    );
  }

  List<OrderAlert> alerts(DateTime now) {
    final result = <OrderAlert>[];
    for (final entry in products.entries) {
      final latest = entry.value.last;
      final alert = evaluateOrderAlert(
        productKey: entry.key,
        code: latest.code,
        name: latest.name,
        demand: demandOf(entry.key),
        periods: periodsOf(entry.key),
        now: now,
      );
      if (alert != null) result.add(alert);
    }
    return result;
  }
}

/// ドキュメントと顧客の希望を合わせて購読する。
///
/// [allStores] が false の場合は [storeIds] の店舗の希望だけを読む
/// （セキュリティルールも、この絞り込みがない一覧取得を拒否する）。
Stream<SpecialOrderData> _watchSpecialOrders({
  required bool allStores,
  List<String> storeIds = const [],
}) {
  final queries = <Query<Map<String, dynamic>>>[
    if (allStores)
      _customerOrdersRef
    else
      // whereIn は30件まで。
      for (var i = 0; i < storeIds.length; i += 30)
        _customerOrdersRef.where(
          'storeId',
          whereIn: storeIds.sublist(i, min(i + 30, storeIds.length)),
        ),
  ];
  final subscriptions = <StreamSubscription<Object?>>[];
  Map<String, dynamic>? raw;
  final results = List<List<CustomerOrder>?>.filled(queries.length, null);
  late final StreamController<SpecialOrderData> controller;

  void emit() {
    if (raw == null || results.any((r) => r == null)) return;
    final orders = [for (final r in results) ...r!]
      ..sort((a, b) => b.receivedAt.compareTo(a.receivedAt));
    controller.add(SpecialOrderData(raw!, orders));
  }

  controller = StreamController<SpecialOrderData>(
    onListen: () {
      subscriptions.add(
        AppSession.doc('special_orders').snapshots().listen((snapshot) {
          raw = snapshot.data() ?? <String, dynamic>{};
          emit();
        }, onError: controller.addError),
      );
      for (var i = 0; i < queries.length; i++) {
        subscriptions.add(
          queries[i].snapshots().listen((snapshot) {
            results[i] = [
              for (final doc in snapshot.docs)
                CustomerOrder(doc.id, doc.data()),
            ];
            emit();
          }, onError: controller.addError),
        );
      }
    },
    onCancel: () async {
      for (final s in subscriptions) {
        await s.cancel();
      }
    },
  );
  return controller.stream;
}
