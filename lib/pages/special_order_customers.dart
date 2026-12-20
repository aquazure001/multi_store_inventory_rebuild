part of '../main.dart';

// ─────────────────────────────────────────────
// 特別発注・新商品発注: 顧客リスト
// スタッフは新規登録と各フラグのONだけ。それ以外は統括管理者のみ。
// ─────────────────────────────────────────────

const Map<String, String> _kStatusFilters = {
  'lottery:undecided': 'くじ: まだ決まっていない',
  'lottery:won': 'くじ: 当たり',
  'lottery:lost': 'くじ: はずれ',
  'on:reserved': '取っておいた',
  'off:reserved': 'まだ取っていない',
  'on:delivered': '渡した',
  'off:delivered': 'まだ渡していない',
  'on:paid': 'お金をもらった',
  'off:paid': 'まだもらっていない',
};

bool _matchesStatus(CustomerOrder order, String filter) {
  final parts = filter.split(':');
  return switch (parts[0]) {
    'lottery' => order.lottery == parts[1],
    'on' => order.flag(parts[1]),
    'off' => !order.flag(parts[1]) && !(parts[1] != 'paid' && order.isLost),
    _ => true,
  };
}

String _fmtMd(DateTime d) => '${d.month}/${d.day}';

/// 1件分の表示（商品と受付期間の下に並べる）。操作できる内容は [isSuperAdmin] で変わる。
class CustomerOrderRow extends StatelessWidget {
  const CustomerOrderRow({
    super.key,
    required this.order,
    required this.isSuperAdmin,
    required this.onFlag,
    required this.onLottery,
    required this.onEdit,
    required this.onDelete,
    this.selected = false,
    this.onSelected,
  });

  final CustomerOrder order;
  final bool isSuperAdmin;
  final void Function(String flag, bool value) onFlag;
  final void Function(String lottery) onLottery;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final bool selected;
  final ValueChanged<bool>? onSelected;

  @override
  Widget build(BuildContext context) {
    final name = order.customerName.isEmpty ? '-' : order.customerName;
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Colors.grey.shade300)),
        color: selected ? Colors.blue.withValues(alpha: 0.06) : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (onSelected != null)
            Checkbox(
              value: selected,
              visualDensity: VisualDensity.compact,
              onChanged: (v) => onSelected!(v ?? false),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${order.customerCode}　$name',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                    Text(
                      '${order.qty} 個',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    if (isSuperAdmin) ...[
                      IconButton(
                        icon: const Icon(Icons.edit, size: 18),
                        tooltip: '編集',
                        visualDensity: VisualDensity.compact,
                        onPressed: onEdit,
                      ),
                      IconButton(
                        icon: const Icon(
                          Icons.delete,
                          size: 18,
                          color: Colors.red,
                        ),
                        tooltip: '削除',
                        visualDensity: VisualDensity.compact,
                        onPressed: onDelete,
                      ),
                    ],
                  ],
                ),
                Text(
                  'お店: ${order.storeName.isEmpty ? '-' : order.storeName}　'
                  '受けた人: ${order.staffName.isEmpty ? '-' : order.staffName}　'
                  '受けた日: ${_fmtDateTime(order.receivedAt)}',
                  style: const TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (isSuperAdmin)
                      DropdownButton<String>(
                        value: order.lottery,
                        isDense: true,
                        items: [
                          for (final e in _kLotteryLabels.entries)
                            DropdownMenuItem(
                              value: e.key,
                              child: Text('くじ: ${e.value}'),
                            ),
                        ],
                        onChanged: (v) {
                          if (v != null && v != order.lottery) onLottery(v);
                        },
                      )
                    else
                      Chip(
                        visualDensity: VisualDensity.compact,
                        label: Text('くじ: ${_kLotteryLabels[order.lottery]}'),
                      ),
                    for (final e in _kOrderFlagLabels.entries)
                      FilterChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(e.value),
                        selected: order.flag(e.key),
                        // スタッフはONにするだけ。不当選は取り分け・お渡し不可。
                        onSelected:
                            (!isSuperAdmin && order.flag(e.key)) ||
                                (order.isLost &&
                                    e.key != 'paid' &&
                                    !order.flag(e.key))
                            ? null
                            : (value) => onFlag(e.key, value),
                      ),
                  ],
                ),
                for (final e in {
                  'lottery': 'くじの結果',
                  ..._kOrderFlagLabels,
                }.entries)
                  if (order.history(e.key).isNotEmpty)
                    Text(
                      '${e.value}の操作: ${order.history(e.key)}',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey.shade700,
                      ),
                    ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 顧客リスト。商品ごと、その中を受付期間（発注期間）ごとにまとめて並べる。
class CustomerOrderList extends StatefulWidget {
  const CustomerOrderList({
    super.key,
    required this.data,
    required this.stores,
  });

  final SpecialOrderData data;
  final List<LegacyStore> stores;

  @override
  State<CustomerOrderList> createState() => _CustomerOrderListState();
}

class _CustomerOrderListState extends State<CustomerOrderList> {
  String _query = '';
  String? _group;
  String? _product;
  String? _storeId;
  String? _staff;
  String? _status;
  final Set<String> _selected = {};

  void _showError(String label, Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$label: $error'), backgroundColor: Colors.red),
    );
  }

  void _showInfo(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<bool> _confirm(String title, String body, {String ok = '実行する'}) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(ok),
          ),
        ],
      ),
    );
    return result == true;
  }

  Map<String, Object?> _stamp(String name) => {
    '${name}By': AppSession.uid,
    '${name}ByName': AppSession.nickname,
    '${name}At': FieldValue.serverTimestamp(),
  };

  String _summary(CustomerOrder o) =>
      '${o.customerCode} / ${o.customerName.isEmpty ? '-' : o.customerName}\n'
      '${o.itemName}　${o.qty} 個';

  Future<void> _setFlag(CustomerOrder order, String flag, bool value) async {
    final label = _kOrderFlagLabels[flag]!;
    final ok = await _confirm(
      value ? '$labelにしますか？' : '$labelを取り消しますか？',
      AppSession.isSuperAdmin
          ? _summary(order)
          : '${_summary(order)}\n\n登録後は自分で取り消せません',
    );
    if (!ok) return;
    try {
      await _customerOrdersRef.doc(order.id).update({
        flag: value,
        ..._stamp(flag),
      });
    } catch (e) {
      _showError('更新失敗', e);
    }
  }

  Future<void> _setLottery(CustomerOrder order, String lottery) async {
    if (lottery == 'lost' && (order.reserved || order.delivered)) {
      _showError('変更できません', '先に「取っておいた」「渡した」をはずしてください');
      return;
    }
    try {
      await _customerOrdersRef.doc(order.id).update({
        'lottery': lottery,
        ..._stamp('lottery'),
      });
    } catch (e) {
      _showError('更新失敗', e);
    }
  }

  /// 選んだ分をまとめて変更する。[action] は 'lot:won' / 'on:reserved' / 'off:paid' など。
  Future<void> _bulk(String action) async {
    final parts = action.split(':');
    final kind = parts[0], value = parts[1];
    final all = widget.data.orders.where((o) => _selected.contains(o.id));
    bool eligible(CustomerOrder o) => switch (kind) {
      'lot' =>
        o.lottery != value && !(value == 'lost' && (o.reserved || o.delivered)),
      'on' => !o.flag(value) && !(o.isLost && value != 'paid'),
      _ => o.flag(value),
    };
    final targets = all.where(eligible).toList();
    final skipped = all.length - targets.length;
    if (targets.isEmpty) {
      _showInfo('対象がありません（もう同じ状態か、はずれの人か、取っておいた分です）');
      return;
    }
    final label = kind == 'lot'
        ? '抽選を「${_kLotteryLabels[value]}」に'
        : (kind == 'on'
              ? '${_kOrderFlagLabels[value]}を済みに'
              : '${_kOrderFlagLabels[value]}を未に戻');
    final ok = await _confirm(
      '$labelしますか？',
      '${targets.length}件'
          '${skipped > 0 ? '（$skipped件は対象外のため変更しません）' : ''}'
          '${!AppSession.isSuperAdmin ? '\n\n登録後は自分で取り消せません' : ''}',
    );
    if (!ok) return;
    try {
      for (var i = 0; i < targets.length; i += 400) {
        final batch = FirebaseFirestore.instance.batch();
        for (final o in targets.skip(i).take(400)) {
          batch.update(
            _customerOrdersRef.doc(o.id),
            kind == 'lot'
                ? {'lottery': value, ..._stamp('lottery')}
                : {value: kind == 'on', ..._stamp(value)},
          );
        }
        await batch.commit();
      }
      if (!mounted) return;
      setState(_selected.clear);
      _showInfo('${targets.length}件を更新しました');
    } catch (e) {
      _showError('更新失敗', e);
    }
  }

  Future<void> _delete(CustomerOrder order) async {
    final ok = await _confirm('この希望を削除しますか？', _summary(order), ok: '削除する');
    if (!ok) return;
    try {
      await _customerOrdersRef.doc(order.id).delete();
    } catch (e) {
      _showError('削除失敗', e);
    }
  }

  Future<void> _edit(CustomerOrder order) async {
    final result = await showCustomerOrderDialog(
      context,
      data: widget.data,
      stores: widget.stores,
      initial: order,
    );
    if (result == null) return;
    try {
      await _customerOrdersRef.doc(order.id).update({
        ...result,
        'updatedBy': AppSession.uid,
        'updatedByName': AppSession.nickname,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      _showError('修正失敗', e);
    }
  }

  Widget _filter(
    String label,
    String? value,
    Map<String, String> options,
    void Function(String?) onChanged,
  ) {
    return SizedBox(
      width: 170,
      child: DropdownButtonFormField<String?>(
        key: ValueKey('$label:$value'),
        initialValue: options.containsKey(value) ? value : null,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          border: const OutlineInputBorder(),
        ),
        items: [
          const DropdownMenuItem(value: null, child: Text('すべて')),
          for (final e in options.entries)
            DropdownMenuItem(
              value: e.key,
              child: Text(e.value, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (v) => setState(() => onChanged(v)),
      ),
    );
  }

  Widget _row(CustomerOrder order) => CustomerOrderRow(
    key: ValueKey(order.id),
    order: order,
    isSuperAdmin: AppSession.isSuperAdmin,
    selected: _selected.contains(order.id),
    onSelected: (v) => setState(
      () => v ? _selected.add(order.id) : _selected.remove(order.id),
    ),
    onFlag: (flag, value) => _setFlag(order, flag, value),
    onLottery: (lottery) => _setLottery(order, lottery),
    onEdit: () => _edit(order),
    onDelete: () => _delete(order),
  );

  /// 1つの受付期間（発注期間）の見出しと、その分の希望。
  Widget _cool(SpecialOrderItem? period, List<CustomerOrder> orders) {
    final ids = orders.map((o) => o.id).toSet();
    final chosen = ids.where(_selected.contains).length;
    final title = period == null
        ? '受付期間が未登録の分'
        : '${_fmtMd(period.salesStart)}〜${_fmtMd(period.salesEnd)} に受け付けた分'
              '（届く予定 ${_fmtMd(period.arrival)}）';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Checkbox(
              tristate: true,
              value: chosen == 0 ? false : (chosen == ids.length ? true : null),
              visualDensity: VisualDensity.compact,
              onChanged: (_) => setState(
                () => chosen == ids.length
                    ? _selected.removeAll(ids)
                    : _selected.addAll(ids),
              ),
            ),
            Expanded(
              child: Text(
                '$title　${orders.length}件',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: Colors.grey.shade700,
                ),
              ),
            ),
          ],
        ),
        for (final o in orders) _row(o),
      ],
    );
  }

  Widget _productTile(String key, List<CustomerOrder> orders, bool open) {
    final items = widget.data.products[key];
    final first = orders.first;
    final code = items?.last.code ?? first.itemCode;
    final name = items?.last.name ?? first.itemName;
    final group = _kGroupLabels[widget.data.groupOfOrder(first)] ?? '';
    final qty = orders.fold(0, (a, o) => a + o.qty);
    final reserved = orders
        .where((o) => o.reserved)
        .fold(0, (a, o) => a + o.qty);
    final delivered = orders
        .where((o) => o.delivered)
        .fold(0, (a, o) => a + o.qty);
    // 受付期間ごと。期間の開始日順で、期間が見つからない分は最後。
    final byPeriod = <String, List<CustomerOrder>>{};
    for (final o in orders) {
      byPeriod.putIfAbsent(widget.data.periodIdOf(o), () => []).add(o);
    }
    SpecialOrderItem? periodOf(String id) =>
        items?.where((i) => i.id == id).firstOrNull;
    final ids = byPeriod.keys.toList()
      ..sort((a, b) {
        final pa = periodOf(a), pb = periodOf(b);
        if (pa == null || pb == null) {
          return pa == null && pb == null ? 0 : (pa == null ? 1 : -1);
        }
        return pa.salesStart.compareTo(pb.salesStart);
      });
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: ExpansionTile(
        key: PageStorageKey('customers_$key'),
        initiallyExpanded: open,
        tilePadding: const EdgeInsets.symmetric(horizontal: 12),
        childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        title: Text(
          '$code　$name',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$group　希望 ${orders.length}件（合わせて $qty個）'
              '${ids.length > 1 ? '（${ids.length}回に分けて受付）' : ''}'
              '　取っておいた $reserved個・渡した $delivered個',
              style: const TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 4),
            LinearProgressIndicator(value: qty == 0 ? 0 : delivered / qty),
          ],
        ),
        children: [for (final id in ids) _cool(periodOf(id), byPeriod[id]!)],
      ),
    );
  }

  Widget _bulkBar() {
    final superAdmin = AppSession.isSuperAdmin;
    Widget button(String label, String action) =>
        OutlinedButton(onPressed: () => _bulk(action), child: Text(label));
    return Material(
      elevation: 8,
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '${_selected.length}件を選択中',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              if (superAdmin) ...[
                button('当たり', 'lot:won'),
                button('はずれ', 'lot:lost'),
                button('決まっていないに戻す', 'lot:undecided'),
              ],
              for (final e in _kOrderFlagLabels.entries)
                button('「${e.value}」にする', 'on:${e.key}'),
              if (superAdmin)
                for (final e in _kOrderFlagLabels.entries)
                  button('「${e.value}」をもどす', 'off:${e.key}'),
              TextButton(
                onPressed: () => setState(_selected.clear),
                child: const Text('選択をやめる'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final orders = widget.data.orders;
    final products = {
      for (final o in orders) o.productKey: '${o.itemCode} ${o.itemName}',
    };
    final staff = {
      for (final o in orders)
        if (o.staffName.isNotEmpty) o.staffName: o.staffName,
    };
    final q = _query.trim().toLowerCase();
    final visible = orders.where((o) {
      if (_group != null && widget.data.groupOfOrder(o) != _group) return false;
      if (_product != null && o.productKey != _product) return false;
      if (_storeId != null && o.storeId != _storeId) return false;
      if (_staff != null && o.staffName != _staff) return false;
      if (_status != null && !_matchesStatus(o, _status!)) return false;
      if (q.isEmpty) return true;
      return o.customerCode.toLowerCase().contains(q) ||
          o.customerName.toLowerCase().contains(q) ||
          o.itemName.toLowerCase().contains(q) ||
          o.itemCode.toLowerCase().contains(q);
    }).toList();
    final total = visible.fold(0, (acc, o) => acc + o.qty);
    final byProduct = <String, List<CustomerOrder>>{};
    for (final o in visible) {
      byProduct.putIfAbsent(o.productKey, () => []).add(o);
    }
    // 種類の順（ホームケアセット・新商品・特別発注・その他）、その中は商品コード順。
    final groupOrder = _kGroupLabels.keys.toList();
    final keys = byProduct.keys.toList()
      ..sort((a, b) {
        final ga = groupOrder.indexOf(
          widget.data.groupOfOrder(byProduct[a]!.first),
        );
        final gb = groupOrder.indexOf(
          widget.data.groupOfOrder(byProduct[b]!.first),
        );
        if (ga != gb) return ga.compareTo(gb);
        return _naturalCompare(
          byProduct[a]!.first.itemCode,
          byProduct[b]!.first.itemCode,
        );
      });
    final filtering =
        _group != null ||
        _product != null ||
        _storeId != null ||
        _staff != null ||
        _status != null ||
        q.isNotEmpty;

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 88),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        hintText: '顧客コード・顧客名・商品で検索',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _filter('種類', _group, _kGroupLabels, (v) => _group = v),
                        _filter('商品', _product, products, (v) => _product = v),
                        _filter('店舗', _storeId, {
                          for (final s in widget.stores) s.id: s.name,
                        }, (v) => _storeId = v),
                        _filter('担当', _staff, staff, (v) => _staff = v),
                        _filter(
                          '状態',
                          _status,
                          _kStatusFilters,
                          (v) => _status = v,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text('${keys.length}商品 / ${visible.length}件 / $total 個'),
                    const AdInlineCardWidget(compact: true),
                  ],
                ),
              ),
              for (var i = 0; i < keys.length; i++)
                _productTile(keys[i], byProduct[keys[i]]!, filtering || i == 0),
            ],
          ),
        ),
        if (_selected.isNotEmpty) _bulkBar(),
      ],
    );
  }
}

/// 顧客の希望の登録・編集。保存する内容を返す（[initial] があれば編集）。
Future<Map<String, Object?>?> showCustomerOrderDialog(
  BuildContext context, {
  required SpecialOrderData data,
  required List<LegacyStore> stores,
  CustomerOrder? initial,
}) {
  return showDialog<Map<String, Object?>>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) =>
        _CustomerOrderDialog(data: data, stores: stores, initial: initial),
  );
}

class _CustomerOrderDialog extends StatefulWidget {
  const _CustomerOrderDialog({
    required this.data,
    required this.stores,
    this.initial,
  });

  final SpecialOrderData data;
  final List<LegacyStore> stores;
  final CustomerOrder? initial;

  @override
  State<_CustomerOrderDialog> createState() => _CustomerOrderDialogState();
}

class _CustomerOrderDialogState extends State<_CustomerOrderDialog> {
  late final _code = TextEditingController(text: widget.initial?.customerCode);
  late final _name = TextEditingController(text: widget.initial?.customerName);
  late final _staff = TextEditingController(
    text: widget.initial?.staffName ?? AppSession.nickname,
  );
  late final _qty = TextEditingController(text: '${widget.initial?.qty ?? 1}');
  late String? _product = widget.initial?.productKey;
  late String? _storeId =
      widget.initial?.storeId ??
      (widget.stores.length == 1 ? widget.stores.first.id : null);
  late DateTime _receivedAt = widget.initial?.receivedAt ?? DateTime.now();
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    _name.dispose();
    _staff.dispose();
    _qty.dispose();
    super.dispose();
  }

  void _fillName(String code) {
    for (final o in widget.data.orders) {
      if (o.customerCode == code.trim() && o.customerName.isNotEmpty) {
        _name.text = o.customerName;
        return;
      }
    }
  }

  void _submit() {
    final qty = int.tryParse(_qty.text.trim()) ?? 0;
    final product = _product;
    final storeId = _storeId;
    final knownProduct = widget.data.products.containsKey(product);
    if (product == null ||
        storeId == null ||
        _code.text.trim().isEmpty ||
        qty <= 0 ||
        (!knownProduct && widget.initial == null)) {
      setState(() => _error = '商品・店舗・顧客コード・個数（1以上）を入力してください');
      return;
    }
    final result = <String, Object?>{
      'customerCode': _code.text.trim(),
      'customerName': _name.text.trim(),
      'storeId': storeId,
      'storeName':
          widget.stores.where((s) => s.id == storeId).firstOrNull?.name ??
          widget.initial?.storeName ??
          '',
      'staffName': _staff.text.trim(),
      'qty': qty,
    };
    // 商品か受付日が変わった場合だけ、期間を割り当て直す。
    final initial = widget.initial;
    final productChanged = initial == null || initial.productKey != product;
    final dateChanged =
        initial != null && jstDate(initial.receivedAt) != jstDate(_receivedAt);
    if (knownProduct && (productChanged || dateChanged)) {
      final items = widget.data.products[product]!;
      final periodId =
          periodForDay(
            widget.data.periodsOf(product),
            jstDate(_receivedAt),
          )?.id ??
          '';
      final item =
          items.where((i) => i.id == periodId).firstOrNull ?? items.last;
      result.addAll({
        'kind': _isHomeCareItem(item) ? _kHomeCareKind : _kNewProductKind,
        'lotKey': product,
        'itemId': periodId,
        'itemCode': item.code,
        'itemName': item.name,
      });
    }
    if (initial != null && _receivedAt != initial.receivedAt) {
      result['orderedAt'] = Timestamp.fromDate(_receivedAt);
    }
    Navigator.of(context).pop(result);
  }

  /// 受付日から自動で決まる受付期間の案内と、同じ受付期間での重複の確認。
  List<Widget> _periodNotes() {
    final key = _product;
    if (key == null || !widget.data.products.containsKey(key)) return const [];
    final periods = widget.data.periodsOf(key);
    final day = jstDate(_receivedAt);
    final active = activePeriod(periods, day);
    final next = active == null ? nextPeriod(periods, day) : null;
    final target = active ?? next;
    final items = widget.data.products[key]!;
    String range(OrderPeriod p) =>
        '${p.start.month}/${p.start.day}〜${p.end.month}/${p.end.day}';
    final message = active != null
        ? 'この受付日は、受付期間 ${range(active)}（届く予定 ${active.arrival.month}/${active.arrival.day}）に入ります。'
        : (next != null
              ? 'いまは受付期間外です。次の受付期間 ${range(next)} の分として受け付けます。'
              : 'いまは受付期間外で、次の受付期間が未登録です。統括管理者が発注期間を登録するまで、期間なしで受け付けます。');
    final code = _code.text.trim();
    final same = code.isEmpty
        ? const <CustomerOrder>[]
        : widget.data.orders
              .where(
                (o) =>
                    o.id != widget.initial?.id &&
                    o.productKey == key &&
                    o.customerCode == code &&
                    widget.data.periodIdOf(o) == (target?.id ?? ''),
              )
              .toList();
    Widget note(String text, MaterialColor color) => Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: color.shade50,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(text, style: TextStyle(fontSize: 13, color: color.shade900)),
    );
    return [
      if (items.isNotEmpty)
        note(message, active != null ? Colors.green : Colors.orange),
      if (same.isNotEmpty)
        note(
          'この顧客は、同じ受付期間で登録済みです（${same.fold(0, (a, o) => a + o.qty)}個・'
          '${_fmtDateTime(same.first.receivedAt)}）。続けると同じ受付期間に${same.length + 1}件になります。',
          Colors.deepOrange,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final products = {
      for (final e in widget.data.products.entries)
        e.key: '${e.value.last.code} ${e.value.last.name}',
    };
    final initial = widget.initial;
    if (initial != null) {
      products.putIfAbsent(
        initial.productKey,
        () => '${initial.itemCode} ${initial.itemName}',
      );
    }
    final stores = {for (final s in widget.stores) s.id: s.name};
    if (initial != null) {
      stores.putIfAbsent(initial.storeId, () => initial.storeName);
    }
    const border = OutlineInputBorder();
    Widget field(
      TextEditingController c,
      String label, {
      bool number = false,
    }) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: TextField(
        controller: c,
        keyboardType: number ? TextInputType.number : null,
        onChanged: c == _code
            ? (v) {
                _fillName(v);
                setState(() {});
              }
            : null,
        decoration: InputDecoration(
          labelText: label,
          border: border,
          isDense: true,
        ),
      ),
    );
    Widget dropdown(
      String label,
      String? value,
      Map<String, String> options,
      void Function(String?) onChanged,
    ) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: DropdownButtonFormField<String>(
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: label,
          border: border,
          isDense: true,
        ),
        items: [
          for (final e in options.entries)
            DropdownMenuItem(
              value: e.key,
              child: Text(e.value, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (v) => setState(() => onChanged(v)),
      ),
    );

    return AlertDialog(
      title: Text(initial == null ? '発注希望の登録' : '発注希望の編集'),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              dropdown('商品', _product, products, (v) => _product = v),
              ..._periodNotes(),
              dropdown('店舗', _storeId, stores, (v) => _storeId = v),
              field(_code, '顧客コード'),
              field(_name, '顧客名'),
              field(_staff, '担当名'),
              field(_qty, '個数', number: true),
              if (initial != null)
                TextButton.icon(
                  icon: const Icon(Icons.calendar_today, size: 16),
                  label: Text('受付日: ${_fmtDateTime(_receivedAt)}'),
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _receivedAt,
                      firstDate: DateTime(2020),
                      lastDate: DateTime(2100),
                      locale: const Locale('ja'),
                    );
                    if (picked == null) return;
                    setState(
                      () => _receivedAt = DateTime(
                        picked.year,
                        picked.month,
                        picked.day,
                        _receivedAt.hour,
                        _receivedAt.minute,
                      ),
                    );
                  },
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: Colors.red),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('キャンセル'),
        ),
        ElevatedButton(
          onPressed: _submit,
          child: Text(initial == null ? '登録内容を確認' : '保存'),
        ),
      ],
    );
  }
}
