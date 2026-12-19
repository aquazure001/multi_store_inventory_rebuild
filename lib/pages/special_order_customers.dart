part of '../main.dart';

// ─────────────────────────────────────────────
// 特別発注・新商品発注: 顧客リスト
// スタッフは新規登録と各フラグのONだけ。それ以外は統括管理者のみ。
// ─────────────────────────────────────────────

const Map<String, String> _kStatusFilters = {
  'lottery:undecided': '抽選: 未定',
  'lottery:won': '抽選: 当選',
  'lottery:lost': '抽選: 不当選',
  'on:reserved': '取り分け済み',
  'off:reserved': '未取り分け',
  'on:delivered': 'お渡し済み',
  'off:delivered': '未お渡し',
  'on:paid': '入金済み',
  'off:paid': '未入金',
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

/// 1件分の表示。操作できる内容は [isSuperAdmin] で変わる。
class CustomerOrderCard extends StatelessWidget {
  const CustomerOrderCard({
    super.key,
    required this.order,
    required this.isSuperAdmin,
    required this.onFlag,
    required this.onLottery,
    required this.onEdit,
    required this.onDelete,
  });

  final CustomerOrder order;
  final bool isSuperAdmin;
  final void Function(String flag, bool value) onFlag;
  final void Function(String lottery) onLottery;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final name = order.customerName.isEmpty ? '-' : order.customerName;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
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
                    onPressed: onEdit,
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete, size: 18, color: Colors.red),
                    tooltip: '削除',
                    onPressed: onDelete,
                  ),
                ],
              ],
            ),
            Text('${order.itemName}（${order.itemCode}）'),
            Text(
              '店舗: ${order.storeName.isEmpty ? '-' : order.storeName}　'
              '担当: ${order.staffName.isEmpty ? '-' : order.staffName}　'
              '受付: ${_fmtDateTime(order.receivedAt)}',
              style: const TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 6),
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
                          child: Text('抽選: ${e.value}'),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null && v != order.lottery) onLottery(v);
                    },
                  )
                else
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text('抽選: ${_kLotteryLabels[order.lottery]}'),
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
            for (final e in {'lottery': '抽選結果', ..._kOrderFlagLabels}.entries)
              if (order.history(e.key).isNotEmpty)
                Text(
                  '${e.value}の操作: ${order.history(e.key)}',
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
                ),
          ],
        ),
      ),
    );
  }
}

class _CustomerOrderList extends StatefulWidget {
  const _CustomerOrderList({required this.data, required this.stores});

  final SpecialOrderData data;
  final List<LegacyStore> stores;

  @override
  State<_CustomerOrderList> createState() => _CustomerOrderListState();
}

class _CustomerOrderListState extends State<_CustomerOrderList> {
  String _query = '';
  String? _group;
  String? _product;
  String? _storeId;
  String? _staff;
  String? _status;

  void _showError(String label, Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$label: $error'), backgroundColor: Colors.red),
    );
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
      _showError('変更できません', '先に取り分け済み・お渡し済みを取り消してください');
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

    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 88),
      itemCount: visible.length + 1,
      itemBuilder: (context, index) {
        if (index > 0) {
          final order = visible[index - 1];
          return CustomerOrderCard(
            key: ValueKey(order.id),
            order: order,
            isSuperAdmin: AppSession.isSuperAdmin,
            onFlag: (flag, value) => _setFlag(order, flag, value),
            onLottery: (lottery) => _setLottery(order, lottery),
            onEdit: () => _edit(order),
            onDelete: () => _delete(order),
          );
        }
        return Padding(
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
                  _filter('状態', _status, _kStatusFilters, (v) => _status = v),
                ],
              ),
              const SizedBox(height: 6),
              Text('${visible.length}件 / $total 個'),
              const AdInlineCardWidget(compact: true),
            ],
          ),
        );
      },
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
        onChanged: c == _code ? _fillName : null,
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
        onChanged: onChanged,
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
