part of '../main.dart';

// ─────────────────────────────────────────────
// 特別発注・新商品発注: 発注期間・発注数（統括管理者のみ）
// ─────────────────────────────────────────────

/// 「発注した」の保存。サーバーに届かなければ失敗するようトランザクションで書く。
Future<void> _saveLotOrder({
  required SpecialOrderData data,
  required String productKey,
  required int lotCount,
}) async {
  final ref = AppSession.doc('special_orders');
  final size = data.lotSizeOf(productKey);
  final latest = data.products[productKey]!.last;
  final id = 'lo_${DateTime.now().microsecondsSinceEpoch}';
  final periodId =
      activePeriod(data.periodsOf(productKey), jstDate(DateTime.now()))?.id ??
      '';
  await FirebaseFirestore.instance.runTransaction((tx) async {
    tx.set(ref, {
      data.lotOrdersField(productKey): {
        id: {
          'id': id,
          'lotKey': productKey,
          'periodId': periodId,
          'itemCode': latest.code,
          'lotCount': lotCount,
          'lotSize': size,
          'qty': lotCount * size,
          'status': 'ordered',
          'orderedAt': FieldValue.serverTimestamp(),
          'orderedBy': AppSession.nickname,
        },
      },
    }, SetOptions(merge: true));
  });
}

/// 「届いた」（[arrived] が true）とその取り消し。在庫の加算も同時に行う。
Future<String?> _setLotOrderArrived({
  required String ordersField,
  required _LotOrderEntry entry,
  required bool arrived,
}) {
  final ref = AppSession.doc('special_orders');
  final lotsField = ordersField == 'newProductLotOrders'
      ? 'newProductLots'
      : 'homeCareLots';
  return FirebaseFirestore.instance.runTransaction<String?>((tx) async {
    final data = (await tx.get(ref)).data() ?? <String, dynamic>{};
    final order = (data[ordersField] as Map?)?[entry.id] as Map?;
    // 二重に加算しないよう、最新の状態を確かめる。
    if (order == null || (order['status'] == 'arrived') == arrived) {
      return 'この発注はすでに変更されています。';
    }
    final lot = (data[lotsField] as Map?)?[entry.lotKey] as Map?;
    final total = inventoryIntValue(lot?['remaining']);
    if (!arrived && total < entry.qty) {
      return '在庫（$total 個）が ${entry.qty} 個より少ないため取り消せません。';
    }
    tx.set(ref, {
      ordersField: {
        entry.id: {
          'status': arrived ? 'arrived' : 'ordered',
          'arrivedAt': arrived
              ? FieldValue.serverTimestamp()
              : FieldValue.delete(),
          'arrivedBy': arrived ? AppSession.nickname : FieldValue.delete(),
        },
      },
      lotsField: {
        entry.lotKey: {
          'remaining': arrived ? total + entry.qty : total - entry.qty,
          'updatedAt': FieldValue.serverTimestamp(),
        },
      },
    }, SetOptions(merge: true));
    return null;
  });
}

/// 店にある数の訂正（統括管理者）。入荷済み累計は「お渡し済み + 店にある数」になる。
/// 表示していた値から変わっていた場合は保存しない。
Future<String?> _saveStockCount({
  required SpecialOrderData data,
  required String productKey,
  required int actual,
  required String reason,
}) {
  final ref = AppSession.doc('special_orders');
  final lotsField = productKey.startsWith('np_')
      ? 'newProductLots'
      : 'homeCareLots';
  final demand = data.demandOf(productKey);
  final latest = data.products[productKey]!.last;
  final id = 'adj_${DateTime.now().microsecondsSinceEpoch}';
  return FirebaseFirestore.instance.runTransaction<String?>((tx) async {
    final current = (await tx.get(ref)).data() ?? <String, dynamic>{};
    final lot = (current[lotsField] as Map?)?[productKey] as Map?;
    final total = max(0, inventoryIntValue(lot?['remaining']));
    if (total != demand.arrivedTotal) return '数が変わっています。もう一度確認してください。';
    final next = demand.delivered + actual;
    tx.set(ref, {
      lotsField: {
        productKey: {
          'code': latest.code,
          'name': latest.name,
          'remaining': next,
          'updatedAt': FieldValue.serverTimestamp(),
        },
      },
      'stockAdjustments': {
        id: {
          'lotKey': productKey,
          'before': demand.stock,
          'after': actual,
          'delta': next - total,
          'reason': reason,
          'by': AppSession.nickname,
          'at': FieldValue.serverTimestamp(),
        },
      },
    }, SetOptions(merge: true));
    return null;
  });
}

/// 訂正の取り消し。その訂正で増減した分だけを戻す（後の入荷は残る）。
Future<String?> _undoStockCount({
  required String productKey,
  required String id,
}) {
  final ref = AppSession.doc('special_orders');
  final lotsField = productKey.startsWith('np_')
      ? 'newProductLots'
      : 'homeCareLots';
  return FirebaseFirestore.instance.runTransaction<String?>((tx) async {
    final current = (await tx.get(ref)).data() ?? <String, dynamic>{};
    final entry = (current['stockAdjustments'] as Map?)?[id] as Map?;
    if (entry == null || entry['undoneAt'] != null) return 'すでに取り消されています。';
    final lot = (current[lotsField] as Map?)?[productKey] as Map?;
    final next =
        inventoryIntValue(lot?['remaining']) -
        ((entry['delta'] as num?)?.toInt() ?? 0);
    if (next < 0) return '数が足りないため取り消せません。店にある数を入力し直してください。';
    tx.set(ref, {
      lotsField: {
        productKey: {
          'remaining': next,
          'updatedAt': FieldValue.serverTimestamp(),
        },
      },
      'stockAdjustments': {
        id: {
          'undoneBy': AppSession.nickname,
          'undoneAt': FieldValue.serverTimestamp(),
        },
      },
    }, SetOptions(merge: true));
    return null;
  });
}

class ProductPeriodCard extends StatefulWidget {
  const ProductPeriodCard({
    super.key,
    required this.data,
    required this.productKey,
    required this.stores,
    required this.highlighted,
    required this.onEditPeriod,
    required this.onDuplicatePeriod,
    required this.onDeletePeriod,
    required this.onEditLegacy,
    this.saveLotOrder = _saveLotOrder,
    this.saveStockCount = _saveStockCount,
    this.showPeriodList = true,
  });

  /// false にすると、商品の中の期間の一覧を出さない（回ごとの帯で見せるとき）。
  final bool showPeriodList;

  final Future<String?> Function({
    required SpecialOrderData data,
    required String productKey,
    required int actual,
    required String reason,
  })
  saveStockCount;

  final SpecialOrderData data;
  final String productKey;
  final List<LegacyStore> stores;
  final bool highlighted;
  final void Function(SpecialOrderItem) onEditPeriod;
  final void Function(SpecialOrderItem) onDuplicatePeriod;
  final void Function(SpecialOrderItem) onDeletePeriod;
  final void Function(SpecialOrderItem, String, String, int) onEditLegacy;

  /// テストで保存の失敗を再現できるようにしている。
  final Future<void> Function({
    required SpecialOrderData data,
    required String productKey,
    required int lotCount,
  })
  saveLotOrder;

  @override
  State<ProductPeriodCard> createState() => _ProductPeriodCardState();
}

class _ProductPeriodCardState extends State<ProductPeriodCard> {
  final _lotCount = TextEditingController();
  bool _busy = false;
  bool _showPast = false;

  @override
  void dispose() {
    _lotCount.dispose();
    super.dispose();
  }

  void _snack(String message, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message), backgroundColor: color));
  }

  Future<bool> _confirm(String title, String body) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('戻る'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('実行する'),
          ),
        ],
      ),
    );
    return result == true;
  }

  Future<void> _run(Future<String?> Function() action, String done) async {
    setState(() => _busy = true);
    try {
      final error = await action();
      _snack(error ?? done, error == null ? Colors.green : Colors.orange);
    } catch (e) {
      _snack('保存できませんでした: $e', Colors.red);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _order(ProductDemand demand) async {
    final typed = _lotCount.text.trim();
    final count = typed.isEmpty ? demand.requiredLots : int.tryParse(typed);
    if (count == null || count <= 0) {
      _snack('発注ロット数は1以上で入力してください', Colors.orange);
      return;
    }
    final ok = await _confirm(
      '発注しましたか？',
      '$count ロット × ${demand.lotSize} 個 = ${count * demand.lotSize} 個\n\n'
          '「まだ届いていない」として記録します。',
    );
    if (!ok) return;
    await _run(() async {
      await widget.saveLotOrder(
        data: widget.data,
        productKey: widget.productKey,
        lotCount: count,
      );
      _lotCount.clear();
      return null;
    }, '発注を記録しました');
  }

  Future<void> _arrive(_LotOrderEntry entry, bool arrived) async {
    final ok = await _confirm(
      arrived ? '届きましたか？' : '「届いた」を取り消しますか？',
      '${entry.lotCount} ロット × ${entry.lotSize} 個 = ${entry.qty} 個',
    );
    if (!ok) return;
    await _run(
      () => _setLotOrderArrived(
        ordersField: widget.data.lotOrdersField(widget.productKey),
        entry: entry,
        arrived: arrived,
      ),
      arrived ? '在庫に ${entry.qty} 個を加えました' : '「まだ届いていない」に戻しました',
    );
  }

  Future<void> _cancelOrder(_LotOrderEntry entry) async {
    final ok = await _confirm('発注を取り消しますか？', '${entry.qty} 個の発注記録を削除します。');
    if (!ok) return;
    await _run(() async {
      await AppSession.doc('special_orders').update({
        '${widget.data.lotOrdersField(widget.productKey)}.${entry.id}':
            FieldValue.delete(),
      });
      return null;
    }, '発注を取り消しました');
  }

  Future<void> _saveLotSize(int current) async {
    final ctrl = TextEditingController(text: '$current');
    final value = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('1ロットの個数'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            onPressed: () =>
                Navigator.of(ctx).pop(int.tryParse(ctrl.text.trim())),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (value == null || value <= 0) return;
    final latest = widget.data.products[widget.productKey]!.last;
    await _run(() async {
      await AppSession.doc('special_orders').set({
        widget.productKey.startsWith('np_')
            ? 'newProductLots'
            : 'homeCareLots': {
          widget.productKey: {
            'code': latest.code,
            'name': latest.name,
            'lotSize': value,
            'updatedAt': FieldValue.serverTimestamp(),
          },
        },
      }, SetOptions(merge: true));
      return null;
    }, '1ロットの個数を保存しました');
  }

  Future<void> _correctStock(ProductDemand demand) async {
    final input = await showDialog<(int, String)>(
      context: context,
      builder: (_) => const _StockCountDialog(),
    );
    if (input == null || !mounted) return;
    final (actual, reason) = input;
    final after = ProductDemand(
      undelivered: demand.undelivered,
      delivered: demand.delivered,
      arrivedTotal: demand.delivered + actual,
      incoming: demand.incoming,
      lotSize: demand.lotSize,
    );
    final diff = actual - demand.stock;
    final ok = await _confirm(
      'この数に直しますか？',
      '店にある数: ${demand.stock} 個 → $actual 個（${diff >= 0 ? '+' : ''}$diff）\n'
          '在庫: ${demand.spare} 個 → ${after.spare} 個\n'
          '必要数: ${demand.required} 個 → ${after.required} 個',
    );
    if (!ok) return;
    await _run(
      () => widget.saveStockCount(
        data: widget.data,
        productKey: widget.productKey,
        actual: actual,
        reason: reason,
      ),
      '店にある数を直しました',
    );
  }

  /// この商品の訂正の記録（新しい順）。
  List<MapEntry<String, Map>> get _adjustments {
    final source = widget.data.raw['stockAdjustments'];
    if (source is! Map) return [];
    DateTime at(Map m) =>
        m['at'] == null ? DateTime.now() : _readLogTimestamp(m['at']);
    return [
      for (final e in source.entries)
        if (e.value is Map && (e.value as Map)['lotKey'] == widget.productKey)
          MapEntry(e.key.toString(), e.value as Map),
    ]..sort((a, b) => at(b.value).compareTo(at(a.value)));
  }

  Widget _adjustmentRow(MapEntry<String, Map> entry, bool canUndo) {
    final m = entry.value;
    final when = m['at'] == null
        ? ''
        : _fmtDateTime(_readLogTimestamp(m['at']));
    final reason = (m['reason'] ?? '').toString();
    return Row(
      children: [
        Expanded(
          child: Text(
            '訂正 $when ${m['by'] ?? ''}: ${m['before']} → ${m['after']} 個'
            '${reason.isEmpty ? '' : '（$reason）'}'
            '${m['undoneAt'] == null ? '' : '　取り消し済み'}',
            style: const TextStyle(fontSize: 11),
          ),
        ),
        if (canUndo)
          TextButton(
            onPressed: _busy
                ? null
                : () async {
                    if (!await _confirm(
                      'この訂正を取り消しますか？',
                      '${m['after']} 個に直した分を戻します。',
                    )) {
                      return;
                    }
                    await _run(
                      () => _undoStockCount(
                        productKey: widget.productKey,
                        id: entry.key,
                      ),
                      '訂正を取り消しました',
                    );
                  },
            child: const Text('取り消す'),
          ),
      ],
    );
  }

  /// 発注に記録された回。記録がなければ null（推測で割り当てない）。
  SpecialOrderItem? _savedPeriodOf(_LotOrderEntry entry) {
    final raw =
        (widget.data.raw[widget.data.lotOrdersField(widget.productKey)]
            as Map?)?[entry.id];
    final saved = (raw is Map ? raw['periodId'] ?? '' : '').toString();
    if (saved.isEmpty) return null;
    return widget.data.products[widget.productKey]
        ?.where((i) => i.id == saved)
        .firstOrNull;
  }

  /// 「11/15発注｜12/1〜12/15受付分」。回が分からなければ「回の指定なし」。
  String _entryLabel(_LotOrderEntry entry) {
    final period = _savedPeriodOf(entry);
    final round = period == null
        ? '回の指定なし'
        : '${_fmtMd(period.salesStart)}〜${_fmtMd(period.salesEnd)}受付分';
    return '${entry.orderedAt.month}/${entry.orderedAt.day}発注｜$round　'
        '${entry.qty}個　${entry.isArrived ? '届いた' : 'まだ届いていない'}';
  }

  Widget _periodTile(
    SpecialOrderItem item,
    List<SpecialOrderItem> items,
    DateTime today,
  ) {
    String d(DateTime v) => '${v.year}/${v.month}/${v.day}';
    final orders = widget.data
        .ordersOf(widget.productKey)
        .where((o) => widget.data.periodIdOf(o) == item.id)
        .toList();
    int sum(bool Function(CustomerOrder) test) =>
        orders.where(test).fold(0, (total, o) => total + o.qty);
    final ordered = widget.data
        .lotOrdersOf(widget.productKey)
        .where((o) => _savedPeriodOf(o)?.id == item.id)
        .fold(0, (total, o) => total + o.qty);
    final start = calendarDate(item.salesStart);
    final end = calendarDate(item.salesEnd);
    final state = today.isBefore(start)
        ? 'まだ始まっていない'
        : (today.isAfter(end) ? '終わった' : '受付中');
    final legacy =
        (widget.data.raw['orders'] as Map?)?[item.id] as Map? ?? const {};
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '[$state] ${d(item.salesStart)}〜${d(item.salesEnd)}　'
                  '届く予定 ${d(item.arrival)}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              PopupMenuButton<String>(
                onSelected: (v) => switch (v) {
                  'edit' => widget.onEditPeriod(item),
                  'duplicate' => widget.onDuplicatePeriod(item),
                  _ => widget.onDeletePeriod(item),
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'edit', child: Text('編集')),
                  PopupMenuItem(value: 'duplicate', child: Text('複製して次の期間を登録')),
                  PopupMenuItem(value: 'delete', child: Text('削除')),
                ],
              ),
            ],
          ),
          Text(
            '希望 ${sum((o) => !o.isLost)} 個　発注した数 $ordered 個　'
            'くじ: まだ ${sum((o) => o.lottery == 'undecided')}・'
            '当たり ${sum((o) => o.lottery == 'won')}・'
            'はずれ ${sum((o) => o.isLost)}　'
            '取っておいた ${sum((o) => o.reserved)}　'
            '渡した ${sum((o) => o.delivered)}　'
            'お金をもらった ${sum((o) => o.paid)}',
            style: const TextStyle(fontSize: 12),
          ),
          for (final store in widget.stores)
            if (inventoryIntValue(legacy[store.id]) > 0)
              TextButton(
                onPressed: () => widget.onEditLegacy(
                  item,
                  store.id,
                  store.name,
                  inventoryIntValue(legacy[store.id]),
                ),
                child: Text(
                  '前のやり方で入力された分: ${store.name} '
                  '${inventoryIntValue(legacy[store.id])} 個（修正）',
                ),
              ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.data.products[widget.productKey]!;
    final latest = items.last;
    final demand = widget.data.demandOf(widget.productKey);
    final today = jstDate(DateTime.now());
    final visible = items
        .where((i) => _showPast || !calendarDate(i.salesEnd).isBefore(today))
        .toList();
    final lotOrders = widget.data.lotOrdersOf(widget.productKey);
    final pending = lotOrders.where((o) => !o.isArrived);
    final arrived = lotOrders
        .where((o) => o.isArrived)
        .take(_showPast ? 100 : 1);
    final waiting = activePeriod(
      widget.data.periodsOf(widget.productKey),
      today,
    );
    final next = nextPeriod(widget.data.periodsOf(widget.productKey), today);

    final needs = demand.required > 0;
    final unspecified = lotOrders
        .where((o) => _savedPeriodOf(o) == null)
        .fold(0, (total, o) => total + o.qty);

    final badge = needs
        ? Container(
            key: const ValueKey('need-badge'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.red.shade700,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              '要発注 ${demand.required}個',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
          )
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              border: Border.all(color: Colors.grey.shade400),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              '発注は不要',
              style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
            ),
          );

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      shape: widget.highlighted
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: Colors.red.shade700, width: 2),
            )
          : needs
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: Colors.red.shade200),
            )
          : null,
      child: ExpansionTile(
        // 発注が必要な商品は開いておく。0個の商品は1行に縮めておく。
        key: ValueKey('product_${widget.productKey}'),
        initiallyExpanded: needs || widget.highlighted,
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 12),
        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        title: Row(
          children: [
            Expanded(
              child: Text(
                '${latest.name}（${latest.code}）',
                style: TextStyle(
                  fontWeight: needs ? FontWeight.bold : FontWeight.normal,
                  fontSize: needs ? 16 : 14,
                ),
              ),
            ),
            badge,
          ],
        ),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'あと ${demand.required} 個の発注が必要　→　${demand.requiredLots} ロット'
            '（1ロット ${demand.lotSize} 個）',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: needs ? Colors.red.shade700 : null,
            ),
          ),
          if (needs && waiting == null)
            Text(
              next == null
                  ? '発注期間を登録してください'
                  : '${next.start.month}/${next.start.day}から発注できます',
              style: TextStyle(color: Colors.orange.shade800),
            ),
          PageStorage(
            // 外側の開閉の記憶と混ざらないように分ける。
            bucket: PageStorageBucket(),
            child: Theme(
              data: Theme.of(
                context,
              ).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                dense: true,
                visualDensity: VisualDensity.compact,
                title: const Text('くわしい数（内訳）', style: TextStyle(fontSize: 12)),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                childrenPadding: const EdgeInsets.only(bottom: 6),
                children: [
                  Text(
                    'あまり（お客様の希望がない分） ${demand.spare} 個'
                    '${demand.spareIncoming > 0 ? '（うち まだ届いていない ${demand.spareIncoming} 個）' : ''}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  Text(
                    '内訳: まだ渡していない希望 ${demand.undelivered}個　店にある数 ${demand.stock}個　'
                    '発注済みでまだ届いていない数 ${demand.incoming}個',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 120,
                child: TextField(
                  controller: _lotCount,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'ロット数',
                    hintText: '${demand.requiredLots}',
                    floatingLabelBehavior: FloatingLabelBehavior.always,
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
              ElevatedButton(
                onPressed: _busy ? null : () => _order(demand),
                child: const Text('発注した'),
              ),
              PopupMenuButton<String>(
                tooltip: 'その他の操作',
                enabled: !_busy,
                onSelected: (v) => v == 'lot'
                    ? _saveLotSize(demand.lotSize)
                    : _correctStock(demand),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'lot', child: Text('1ロット個数を変更')),
                  PopupMenuItem(value: 'stock', child: Text('店にある数を直す')),
                ],
              ),
            ],
          ),
          for (final entry in [...pending, ...arrived])
            Row(
              children: [
                Expanded(
                  child: Text(
                    _entryLabel(entry),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                if (!entry.isArrived)
                  TextButton(
                    onPressed: _busy ? null : () => _arrive(entry, true),
                    child: const Text('届いた'),
                  ),
                PopupMenuButton<String>(
                  tooltip: 'その他の操作',
                  enabled: !_busy,
                  iconSize: 18,
                  onSelected: (v) => v == 'cancel'
                      ? _cancelOrder(entry)
                      : _arrive(entry, false),
                  itemBuilder: (_) => [
                    if (!entry.isArrived)
                      const PopupMenuItem(value: 'cancel', child: Text('発注取消'))
                    else
                      const PopupMenuItem(
                        value: 'undo',
                        child: Text('届いたを取り消す'),
                      ),
                  ],
                ),
              ],
            ),
          if (unspecified > 0)
            Text(
              '回の指定なし: 発注 $unspecified個（古い記録で、どの回か分かりません）',
              style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
            ),
          for (final (i, entry)
              in _adjustments.take(_showPast ? 20 : 1).indexed)
            _adjustmentRow(entry, i == 0 && entry.value['undoneAt'] == null),
          if (widget.showPeriodList) ...[
            const Divider(),
            for (final item in visible) _periodTile(item, items, today),
          ],
          TextButton(
            onPressed: () => setState(() => _showPast = !_showPast),
            child: Text(
              widget.showPeriodList
                  ? (_showPast ? '終了した期間と履歴を隠す' : '終了した期間と履歴も表示')
                  : (_showPast ? '以前の履歴を隠す' : '以前の履歴も表示'),
            ),
          ),
        ],
      ),
    );
  }
}

class _StockCountDialog extends StatefulWidget {
  const _StockCountDialog();

  @override
  State<_StockCountDialog> createState() => _StockCountDialogState();
}

class _StockCountDialogState extends State<_StockCountDialog> {
  final _count = TextEditingController();
  final _reason = TextEditingController();

  @override
  void dispose() {
    _count.dispose();
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('店にある数を直す'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'いま実際に手元にある数を数えて入力してください。'
            '取っておいた分は入れて、渡した分と、まだ届いていない分は入れません。',
          ),
          TextField(
            controller: _count,
            keyboardType: TextInputType.number,
            autofocus: true,
            decoration: const InputDecoration(labelText: '店にある数'),
          ),
          TextField(
            controller: _reason,
            decoration: const InputDecoration(labelText: '理由（任意）'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('キャンセル'),
        ),
        ElevatedButton(
          onPressed: () {
            final value = int.tryParse(_count.text.trim());
            if (value == null || value < 0) return;
            Navigator.of(context).pop((value, _reason.text.trim()));
          },
          child: const Text('内容を確認'),
        ),
      ],
    );
  }
}
