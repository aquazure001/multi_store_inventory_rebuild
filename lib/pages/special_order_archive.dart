part of '../main.dart';

// ─────────────────────────────────────────────
// 特別発注・新商品発注: 販売終了分のCSV保存と削除
// CSVの内容と削除内容は、special_orders ドキュメントの生データから
// 画面に依存せず組み立てる。
// ─────────────────────────────────────────────

String specialOrderHomeCareLotKey(String code, String name) {
  final normalized = normalizeSpecialOrderCode(code);
  final base = normalized.isNotEmpty ? normalized : name.trim().toLowerCase();
  return base64Url.encode(utf8.encode(base)).replaceAll('=', '');
}

String specialOrderNewProductLotKey(String code, String name) =>
    'np_${specialOrderHomeCareLotKey(code, name)}';

/// 販売終了から [months] か月以上たっているか。0 は期間の指定なし。
bool isSpecialOrderArchivable(DateTime salesEnd, int months, DateTime now) {
  if (months <= 0) return true;
  // 月末をまたぐ場合は、その月の末日にそろえる（8/31の6か月前は2/28）。
  final lastDay = DateTime(now.year, now.month - months + 1, 0).day;
  final cutoff = DateTime(now.year, now.month - months, min(now.day, lastDay));
  return !DateTime(salesEnd.year, salesEnd.month, salesEnd.day).isAfter(cutoff);
}

/// 削除内容。[updates] の値が null の項目はドキュメントから消す。
class SpecialOrderPurgePlan {
  const SpecialOrderPurgePlan({
    required this.updates,
    required this.warnings,
    required this.notes,
  });

  final Map<String, Object?> updates;

  /// 強制削除の確認が必要な内容。
  final List<String> warnings;

  /// 確認は不要だが、削除前に知らせる内容。
  final List<String> notes;
}

class _SpecialOrderKind {
  const _SpecialOrderKind(this.customerOrders, this.lots, this.lotOrders);

  final String customerOrders;
  final String lots;
  final String lotOrders;

  bool get isHomeCare => lots == 'homeCareLots';

  String lotKey(String code, String name) => isHomeCare
      ? specialOrderHomeCareLotKey(code, name)
      : specialOrderNewProductLotKey(code, name);
}

const _specialOrderKinds = [
  _SpecialOrderKind(
    'homeCareCustomerOrders',
    'homeCareLots',
    'homeCareLotOrders',
  ),
  _SpecialOrderKind(
    'newProductCustomerOrders',
    'newProductLots',
    'newProductLotOrders',
  ),
];

Map<String, Map<String, dynamic>> _specialOrderEntries(dynamic source) {
  if (source is! Map) return {};
  return {
    for (final e in source.entries)
      if (e.value is Map)
        e.key.toString(): {
          for (final f in (e.value as Map).entries) f.key.toString(): f.value,
        },
  };
}

List<SpecialOrderItem> _specialOrderItems(Map<String, dynamic> raw) => [
  for (final e in (raw['items'] as List? ?? []))
    if (e is Map)
      SpecialOrderItem.fromMap(e.map((k, v) => MapEntry(k.toString(), v))),
];

/// 削除対象の商品にひもづくロットキーと、対象の顧客注文・ロット発注。
({
  Set<String> keys,
  Set<String> sharedKeys,
  Map<String, Map<String, dynamic>> customerOrders,
  Map<String, Map<String, dynamic>> lotOrders,
})
_specialOrderScope(
  Map<String, dynamic> raw,
  Set<String> ids,
  _SpecialOrderKind kind,
) {
  final items = _specialOrderItems(raw);
  final keys = {
    for (final i in items)
      if (ids.contains(i.id)) kind.lotKey(i.code, i.name),
  };
  final sharedKeys = {
    for (final i in items)
      if (!ids.contains(i.id) && keys.contains(kind.lotKey(i.code, i.name)))
        kind.lotKey(i.code, i.name),
  };
  final deadKeys = keys.difference(sharedKeys);
  final allCustomerOrders = _specialOrderEntries(raw[kind.customerOrders]);
  final customerOrders = {
    for (final e in allCustomerOrders.entries)
      if (ids.contains(e.value['itemId']) ||
          deadKeys.contains(e.value['lotKey']))
        e.key: e.value,
  };
  final allLotOrders = _specialOrderEntries(raw[kind.lotOrders]);
  final lotOrders = {
    for (final e in allLotOrders.entries)
      if (keys.contains(e.value['lotKey'])) e.key: e.value,
  };
  return (
    keys: keys,
    sharedKeys: sharedKeys,
    customerOrders: customerOrders,
    lotOrders: lotOrders,
  );
}

SpecialOrderPurgePlan planSpecialOrderPurge(
  Map<String, dynamic> raw,
  Set<String> ids,
) {
  final items = _specialOrderItems(raw);
  final updates = <String, Object?>{
    'items': [
      for (final e in (raw['items'] as List? ?? []))
        if (!(e is Map && ids.contains((e['id'] ?? '').toString()))) e,
    ],
  };
  for (final field in ['orders', 'deliveries']) {
    final map = raw[field];
    if (map is! Map) continue;
    for (final id in ids) {
      if (map.containsKey(id)) updates['$field.$id'] = null;
    }
  }

  var undeliveredCount = 0;
  var undeliveredQty = 0;
  var orderedCount = 0;
  var orderedQty = 0;
  final activeShared = <String>{};
  var adjustedQty = 0;

  for (final kind in _specialOrderKinds) {
    final scope = _specialOrderScope(raw, ids, kind);
    final removedDelivered = <String, int>{};
    for (final e in scope.customerOrders.entries) {
      updates['${kind.customerOrders}.${e.key}'] = null;
      final qty = inventoryIntValue(e.value['qty']);
      if (e.value['delivered'] == true) {
        final key = (e.value['lotKey'] ?? '').toString();
        removedDelivered[key] = (removedDelivered[key] ?? 0) + qty;
      } else {
        undeliveredCount++;
        undeliveredQty += qty;
      }
    }

    final lots = _specialOrderEntries(raw[kind.lots]);
    for (final key in scope.keys.difference(scope.sharedKeys)) {
      if (lots.containsKey(key)) updates['${kind.lots}.$key'] = null;
      for (final e in scope.lotOrders.entries) {
        if (e.value['lotKey'] != key) continue;
        updates['${kind.lotOrders}.${e.key}'] = null;
        if (e.value['status'] != 'arrived') {
          orderedCount++;
          orderedQty += inventoryIntValue(e.value['qty']);
        }
      }
    }

    for (final item in items) {
      if (!ids.contains(item.id) &&
          !item.isExpired &&
          scope.sharedKeys.contains(kind.lotKey(item.code, item.name))) {
        activeShared.add('${item.name}（${item.code}）');
      }
    }

    // ホームケアの在庫は「入荷済み累計 − 引渡し済み」なので、在庫を共有したまま
    // 引渡し済みの注文を消すと在庫が増えて見える。同じ数を累計からも引く。
    if (!kind.isHomeCare) continue;
    for (final key in scope.sharedKeys) {
      final qty = removedDelivered[key] ?? 0;
      if (qty == 0 || !lots.containsKey(key)) continue;
      final remaining = inventoryIntValue(lots[key]!['remaining']);
      updates['${kind.lots}.$key.remaining'] = max(0, remaining - qty);
      adjustedQty += min(remaining, qty);
    }
  }

  return SpecialOrderPurgePlan(
    updates: updates,
    warnings: [
      if (undeliveredCount > 0)
        '未引渡しの顧客注文: $undeliveredCount 件（$undeliveredQty 個）',
      if (orderedCount > 0) '発注中のロット: $orderedCount 件（$orderedQty 個）',
      if (activeShared.isNotEmpty)
        '同じコードで販売中の期間が残っています: ${activeShared.join('、')}\n'
            '（在庫と発注履歴は残し、この期間の分だけ削除します）',
    ],
    notes: [
      if (adjustedQty > 0) '在庫の数が変わらないように、引渡し済みの $adjustedQty 個を入荷済み累計から引きます。',
    ],
  );
}

String _specialOrderCsvCell(Object? value) {
  var s = (value ?? '').toString();
  // 表計算ソフトで数式として実行されないようにする。
  if (value is String && s.startsWith(RegExp(r'[=+\-@]'))) s = "'$s";
  return '"${s.replaceAll('"', '""')}"';
}

String _specialOrderCsvDate(dynamic value) {
  if (value == null) return '';
  final d = _readLogTimestamp(value);
  if (d.millisecondsSinceEpoch == 0) return '';
  return '${d.year}/${d.month.toString().padLeft(2, '0')}/'
      '${d.day.toString().padLeft(2, '0')}';
}

String buildSpecialOrderArchiveCsv(
  Map<String, dynamic> raw,
  Set<String> ids,
  Map<String, String> storeNames,
) {
  final rows = <List<Object?>>[
    [
      '区分', '商品名', 'コード', '販売開始', '販売終了', //
      '顧客コード', '顧客名', '店舗', '個数', '状態',
      '注文・発注日', '引渡・入荷日', '担当者',
      '抽選結果', '入金',
    ],
  ];
  final items = _specialOrderItems(raw).where((i) => ids.contains(i.id));
  final sorted = items.toList()
    ..sort((a, b) {
      final c = a.code.compareTo(b.code);
      return c != 0 ? c : a.salesStart.compareTo(b.salesStart);
    });
  final byId = {for (final i in sorted) i.id: i};

  for (final item in sorted) {
    rows.add([
      '商品',
      item.name,
      item.code,
      _specialOrderCsvDate(item.salesStart.toIso8601String()),
      _specialOrderCsvDate(item.salesEnd.toIso8601String()),
      '',
      '',
      '',
      '',
      _kGroupLabels[_specialOrderGroupOf(item)],
      '',
      '',
      '',
    ]);
    for (final (field, label) in [
      ('orders', '店舗別発注'),
      ('deliveries', '店舗別納品'),
    ]) {
      final byStore = (raw[field] as Map?)?[item.id];
      if (byStore is! Map) continue;
      for (final e in byStore.entries) {
        rows.add([
          label, item.name, item.code, '', '', '', '', //
          storeNames[e.key.toString()] ?? e.key.toString(),
          inventoryIntValue(e.value), '', '', '', '',
        ]);
      }
    }
  }

  for (final kind in _specialOrderKinds) {
    final scope = _specialOrderScope(raw, ids, kind);
    final customerOrders = scope.customerOrders.values.toList()
      ..sort(
        (a, b) => _readLogTimestamp(
          a['orderedAt'] ?? a['at'],
        ).compareTo(_readLogTimestamp(b['orderedAt'] ?? b['at'])),
      );
    for (final o in customerOrders) {
      final item = byId[o['itemId']];
      rows.add([
        '顧客注文',
        item?.name ?? o['itemName'],
        item?.code ?? o['itemCode'],
        item == null
            ? ''
            : _specialOrderCsvDate(item.salesStart.toIso8601String()),
        item == null
            ? ''
            : _specialOrderCsvDate(item.salesEnd.toIso8601String()),
        o['customerCode'],
        o['customerName'],
        o['storeName'],
        inventoryIntValue(o['qty']),
        o['delivered'] == true
            ? '引渡し済み'
            : (o['reserved'] == true ? '取置き' : '未引渡し'),
        _specialOrderCsvDate(o['orderedAt'] ?? o['at']),
        _specialOrderCsvDate(o['deliveredAt']),
        o['staffName'],
        _kLotteryLabels[o['lottery']] ?? '未定',
        o['paid'] == true ? '入金済み' : '未入金',
      ]);
    }

    final lots = _specialOrderEntries(raw[kind.lots]);
    for (final key in scope.keys) {
      final matches = sorted.where((i) => kind.lotKey(i.code, i.name) == key);
      if (matches.isEmpty) continue;
      final item = matches.first;
      if (lots.containsKey(key)) {
        rows.add([
          kind.isHomeCare ? '入荷済み累計' : '発注済みの在庫',
          item.name, item.code, '', '', '', '', '', //
          inventoryIntValue(lots[key]!['remaining']), '', '', '', '',
        ]);
      }
      final lotOrders =
          scope.lotOrders.values.where((o) => o['lotKey'] == key).toList()
            ..sort(
              (a, b) => _readLogTimestamp(
                a['orderedAt'],
              ).compareTo(_readLogTimestamp(b['orderedAt'])),
            );
      for (final o in lotOrders) {
        final arrived = o['status'] == 'arrived';
        rows.add([
          'ロット発注', item.name, item.code, '', '', '', '', '', //
          inventoryIntValue(o['qty']),
          arrived ? '入荷済' : '発注中',
          _specialOrderCsvDate(o['orderedAt']),
          _specialOrderCsvDate(o['arrivedAt']),
          arrived ? o['arrivedBy'] : o['orderedBy'],
        ]);
      }
    }
  }

  return rows.map((r) => r.map(_specialOrderCsvCell).join(',')).join('\r\n');
}
