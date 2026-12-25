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
};

bool _matchesStatus(CustomerOrder order, String filter) {
  final parts = filter.split(':');
  return switch (parts[0]) {
    'lottery' => order.lottery == parts[1],
    'on' => order.flag(parts[1]),
    'off' => !order.flag(parts[1]) && !order.isLost,
    _ => true,
  };
}

String _fmtMd(DateTime d) => '${d.month}/${d.day}';

/// 検索用に、空白（全角も）をすべて除いて小文字にする。姓名の間の空白の有無を無視するため。
String _compactForSearch(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[\s\u3000]+'), '');

/// 検索文字に合う希望か。顧客名・顧客コード・商品名（と商品コード）が対象。
bool _matchesQuery(CustomerOrder o, String compactQuery) =>
    compactQuery.isEmpty ||
    _compactForSearch(o.customerCode).contains(compactQuery) ||
    _compactForSearch(o.customerName).contains(compactQuery) ||
    _compactForSearch(o.itemName).contains(compactQuery) ||
    _compactForSearch(o.itemCode).contains(compactQuery);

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

  Widget _bigNumber(String label, int value, {bool active = true}) {
    return Expanded(
      child: Column(
        children: [
          Text(
            '$value',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.bold,
              color: active ? Colors.black87 : Colors.grey.shade400,
            ),
          ),
          Text(
            label,
            style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final name = order.customerName.isEmpty ? '-' : order.customerName;
    final historyLines = [
      for (final e in {'lottery': 'くじの結果', ..._kOrderFlagLabels}.entries)
        if (order.history(e.key).isNotEmpty)
          '${e.value}の操作: ${order.history(e.key)}',
    ];
    final flagKeys = _kOrderFlagLabels.keys.toList();
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      elevation: 0,
      color: selected ? Colors.blue.withValues(alpha: 0.08) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: order.isLost ? Colors.grey.shade300 : Colors.grey.shade400,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 8, 6),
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
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      if (isSuperAdmin)
                        PopupMenuButton<String>(
                          tooltip: 'その他の操作',
                          icon: const Icon(Icons.more_vert, size: 20),
                          padding: EdgeInsets.zero,
                          onSelected: (v) =>
                              v == 'edit' ? onEdit() : onDelete(),
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'edit', child: Text('編集')),
                            PopupMenuItem(
                              value: 'delete',
                              child: Text(
                                '削除',
                                style: TextStyle(color: Colors.red),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                  Text(
                    'お店: ${order.storeName.isEmpty ? '-' : order.storeName}　'
                    '受けた人: ${order.staffName.isEmpty ? '-' : order.staffName}　'
                    '受けた日: ${_fmtDateTime(order.receivedAt)}',
                    style: const TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      _bigNumber('希望(個)', order.qty),
                      _bigNumber(
                        '取っておいた(個)',
                        order.reserved ? order.qty : 0,
                        active: order.reserved,
                      ),
                      _bigNumber(
                        '渡した(個)',
                        order.delivered ? order.qty : 0,
                        active: order.delivered,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 4,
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
                      for (final (i, key) in flagKeys.indexed) ...[
                        if (i > 0)
                          Icon(
                            Icons.arrow_forward,
                            size: 14,
                            color: Colors.grey.shade500,
                          ),
                        FilterChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(_kOrderFlagLabels[key]!),
                          selected: order.flag(key),
                          showCheckmark: true,
                          selectedColor: Colors.green.shade200,
                          side: BorderSide(
                            color: order.flag(key)
                                ? Colors.green.shade700
                                : Colors.grey.shade400,
                          ),
                          // スタッフはONにするだけ。はずれは取っておく・渡すができない。
                          onSelected:
                              (!isSuperAdmin && order.flag(key)) ||
                                  (order.isLost && !order.flag(key))
                              ? null
                              : (value) => onFlag(key, value),
                        ),
                      ],
                    ],
                  ),
                  if (historyLines.isNotEmpty)
                    PageStorage(
                      bucket: PageStorageBucket(),
                      child: Theme(
                        data: Theme.of(
                          context,
                        ).copyWith(dividerColor: Colors.transparent),
                        child: ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          title: Text(
                            '操作の記録（${historyLines.length}件）',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey.shade700,
                            ),
                          ),
                          children: [
                            for (final line in historyLines)
                              Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  line,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Colors.grey.shade700,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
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
    this.focus,
    this.refreshSeq = 0,
  });

  /// 手動更新のたびに増える数。変わったら、残していたカードを整理する。
  final int refreshSeq;

  final SpecialOrderData data;
  final List<LegacyStore> stores;

  /// 他の画面から、お客様のカードへ移る依頼。
  final CustomerFocus? focus;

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
  String? _tab; // round state name | 'none' | null=自動
  // 自動で選んだ受付状態。最初に決めたら、データが変わっても動かさない。
  String? _autoTab;
  // 種類の切替: all | homecare | other
  String _kind = 'all';
  // 操作で条件から外れたカードを、タブ切替・絞り込み変更・手動更新まで残す。
  final Set<String> _pinned = {};
  Map<String, RoundState> _frozenStates = {};
  String? _anchor;
  // お客様へ移った回を、4秒後に目立ちが消えても開いたままにする。
  final Map<String, int> _focusRoundNonce = {};
  bool _byRound = true;
  bool _showFilters = false;
  final Map<String, GlobalKey> _rowKeys = {};
  Set<String> _highlightIds = {};
  int _focusNonce = 0;
  Timer? _highlightTimer;

  @override
  void initState() {
    super.initState();
    _scheduleFocus();
  }

  @override
  void didUpdateWidget(covariant CustomerOrderList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshSeq != widget.refreshSeq) {
      // 手動更新: 残していたカードと自動選択のタブを作り直す。
      _autoTab = null;
      _anchor = null;
    }
    _scheduleFocus();
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    super.dispose();
  }

  void _scheduleFocus() {
    final f = widget.focus;
    if (f == null || f.handled) return;
    f.handled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _applyFocus(f);
    });
  }

  /// その人のカードのある回を開き、カードまで動いて、数秒目立たせる。
  void _applyFocus(CustomerFocus f) {
    final targets = [
      for (final o in widget.data.orders)
        if (f.ids.contains(o.id)) o,
    ];
    if (targets.isEmpty) return;
    final today = jstDate(DateTime.now());
    final periodId = widget.data.periodIdOf(targets.first);
    final round = buildRounds(
      widget.data,
      today,
    ).where((r) => r.itemIds.contains(periodId)).firstOrNull;
    setState(() {
      _query = '';
      _group = null;
      _product = null;
      _storeId = null;
      _staff = null;
      _status = null;
      _kind = 'all';
      _anchor = null;
      _byRound = true;
      _tab = round?.state.name ?? 'none';
      _highlightIds = {for (final o in targets) o.id};
      _focusNonce = f.nonce;
    });
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _highlightIds = {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _rowKeys[targets.first.id]?.currentContext;
      if (ctx != null && ctx.mounted) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 400),
          alignment: 0.15,
        );
      }
    });
    final reopen = f.reopen;
    if (reopen != null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 10),
            // 操作ボタンつきの通知は、指定しないと消えない。10秒で消す。
            persist: false,
            content: const Text('選んだお客様のカードに移りました'),
            action: SnackBarAction(
              label: '一覧に戻る',
              onPressed: () => reopen(context),
            ),
          ),
        );
    }
  }

  void _focusFromHere(
    List<CustomerOrder> orders,
    void Function(BuildContext context)? reopen,
  ) {
    _applyFocus(
      CustomerFocus(
        ids: [for (final o in orders) o.id],
        nonce: _focusNonce + 1,
        reopen: reopen,
      ),
    );
  }

  void _openPending(List<CustomerOrder> orders) => openPendingOrders(
    context,
    orders: orders,
    stores: widget.stores,
    onFocus: _focusFromHere,
  );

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

  /// 選んだ分をまとめて変更する。[action] は 'lot:won' / 'on:reserved' / 'off:delivered' など。
  Future<void> _bulk(String action) async {
    final parts = action.split(':');
    final kind = parts[0], value = parts[1];
    final all = widget.data.orders.where((o) => _selected.contains(o.id));
    bool eligible(CustomerOrder o) => switch (kind) {
      'lot' =>
        o.lottery != value && !(value == 'lost' && (o.reserved || o.delivered)),
      'on' => !o.flag(value) && !o.isLost,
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

  Widget _row(CustomerOrder order) {
    final hl = _highlightIds.contains(order.id);
    return AnimatedContainer(
      key: _rowKeys.putIfAbsent(order.id, GlobalKey.new),
      duration: const Duration(milliseconds: 300),
      decoration: BoxDecoration(
        color: hl ? Colors.amber.shade100 : null,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: hl ? Colors.amber.shade800 : Colors.transparent,
          width: 2,
        ),
      ),
      child: _rowCard(order),
    );
  }

  Widget _rowCard(CustomerOrder order) => CustomerOrderRow(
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
    final title = period == null
        ? '受付期間が未登録の分'
        : '${_fmtMd(period.salesStart)}〜${_fmtMd(period.salesEnd)} に受け付けた分'
              '（届く予定 ${_fmtMd(period.arrival)}）';
    return _selectableList(title, orders);
  }

  /// 見出しの印で、その分を全部選べるお客様の一覧。
  Widget _selectableList(String title, List<CustomerOrder> orders) {
    final ids = orders.map((o) => o.id).toSet();
    final chosen = ids.where(_selected.contains).length;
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

  /// 回の中の1商品分。商品名と数、その下にお客様のカード。
  Widget _productBlock(
    String key,
    List<CustomerOrder> orders, {
    OrderRound? round,
  }) {
    final first = orders.first;
    final items = widget.data.products[key];
    final code = items?.last.code ?? first.itemCode;
    final name = items?.last.name ?? first.itemName;
    final qty = orders.fold(0, (a, o) => a + o.qty);
    final reserved = orders
        .where((o) => o.reserved)
        .fold(0, (a, o) => a + o.qty);
    final delivered = orders
        .where((o) => o.delivered)
        .fold(0, (a, o) => a + o.qty);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$code　$name',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
          ),
          Text(
            '希望 ${orders.length}件（合わせて $qty個）'
            '　取っておいた $reserved個・渡した $delivered個',
            style: const TextStyle(fontSize: 12),
          ),
          LinearProgressIndicator(value: qty == 0 ? 0 : delivered / qty),
          if (round != null && roundHasPendingLink(round.state))
            Builder(
              builder: (context) {
                final pending = pendingOrders(
                  widget.data,
                  widget.stores,
                  itemIds: round.itemIds,
                  productKey: key,
                );
                if (pending.isEmpty) return const SizedBox.shrink();
                return Align(
                  alignment: Alignment.centerLeft,
                  child: PendingLink(
                    label: '未渡しのお客様 ${pendingCustomerCount(pending)}名',
                    color: round.state.color,
                    onTap: () => _openPending(pending),
                  ),
                );
              },
            ),
          _selectableList('お客様', orders),
        ],
      ),
    );
  }

  List<String> _productKeysSorted(Map<String, List<CustomerOrder>> byProduct) {
    final groupOrder = _kGroupLabels.keys.toList();
    return byProduct.keys.toList()..sort((a, b) {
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
  }

  Map<String, List<CustomerOrder>> _byProduct(Iterable<CustomerOrder> orders) {
    final map = <String, List<CustomerOrder>>{};
    for (final o in orders) {
      map.putIfAbsent(o.productKey, () => []).add(o);
    }
    return map;
  }

  /// 適用中の絞り込みを、はずせる札で見せる。
  List<Widget> _appliedFilters(Map<String, String> products) {
    Widget chip(String text, VoidCallback clear) => InputChip(
      label: Text(text, style: const TextStyle(fontSize: 12)),
      visualDensity: VisualDensity.compact,
      onDeleted: () => setState(clear),
    );
    return [
      if (_group != null)
        chip('種類: ${_kGroupLabels[_group]}', () => _group = null),
      if (_product != null)
        chip('商品: ${products[_product] ?? _product}', () => _product = null),
      if (_storeId != null)
        chip(
          'お店: ${widget.stores.where((s) => s.id == _storeId).firstOrNull?.name ?? _storeId}',
          () => _storeId = null,
        ),
      if (_staff != null) chip('受けた人: $_staff', () => _staff = null),
      if (_status != null)
        chip('状態: ${_kStatusFilters[_status]}', () => _status = null),
    ];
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
    final q = _compactForSearch(_query);
    final searching = q.isNotEmpty;
    final homeCareView = _kind == 'homecare';
    // 検索中・ホームケアセット表示中は、受付状態のタブに関係なく全ての回を対象にする。
    final crossRounds = searching || homeCareView;

    final today = jstDate(DateTime.now());
    final liveRounds0 = buildRounds(widget.data, today);
    if (_tab == null && _autoTab == null) {
      _autoTab = defaultRoundState(liveRounds0).name;
    }
    var tab = _tab ?? _autoTab!;
    // 見ている条件が変わったら、残していたカードと回の状態を取り直す。
    final anchor =
        '$tab|$_kind|$_group|$_product|$_storeId|$_staff|$_status|$q|$_byRound';
    if (_anchor != anchor) {
      _anchor = anchor;
      _pinned.clear();
      _frozenStates = {for (final r in liveRounds0) r.key: r.state};
    }
    // 操作で回の状態が変わっても、見ている間は表示上の状態を動かさない。
    final rounds = [
      for (final r in liveRounds0)
        if (_frozenStates.putIfAbsent(r.key, () => r.state) == r.state)
          r
        else
          OrderRound(
            start: r.start,
            end: r.end,
            arrival: r.arrival,
            state: _frozenStates[r.key]!,
            items: r.items,
          ),
    ];

    // 「未渡しあり」タブは、未渡しのお客様だけ（検索中は対象外）。
    final unhandedOnly = tab == RoundState.unhanded.name && !crossRounds;
    bool inScope(CustomerOrder o) {
      if (_group != null && widget.data.groupOfOrder(o) != _group) return false;
      if (_product != null && o.productKey != _product) return false;
      if (_storeId != null && o.storeId != _storeId) return false;
      if (_staff != null && o.staffName != _staff) return false;
      if (_status != null && !_matchesStatus(o, _status!)) return false;
      if (_kind != 'all') {
        final isHomeCare = widget.data.groupOfOrder(o) == 'homecare';
        if (isHomeCare != homeCareView) return false;
      }
      if (!_matchesQuery(o, q)) return false;
      if (unhandedOnly && (o.isLost || o.delivered || o.qty <= 0)) {
        return false;
      }
      return true;
    }

    final visible = orders
        .where((o) => inScope(o) || _pinned.contains(o.id))
        .toList();

    // 絞り込み後の希望が入っている回だけを数える。
    final roundOrders = {
      for (final r in rounds) r.key: ordersInRound(widget.data, r, visible),
    };
    final noRound = ordersWithoutRound(widget.data, visible);
    final counts = {
      for (final s in RoundState.values)
        s: rounds.where((r) => r.state == s).length,
    };
    if (tab == 'none' && noRound.isEmpty) {
      tab = defaultRoundState(rounds).name;
    }

    // 回をまたいで見せる回（新しい順）。ホームケアセット表示では、その種類のある回。
    final crossList =
        <OrderRound>[
          if (crossRounds)
            for (final r in rounds)
              if (roundOrders[r.key]!.isNotEmpty ||
                  (homeCareView && !searching && r.items.any(_isHomeCareItem)))
                r,
        ]..sort((a, b) {
          final c = b.arrival.compareTo(a.arrival);
          return c != 0 ? c : b.start.compareTo(a.start);
        });

    // 選んだ状態に入る希望だけを見せる（回をまたぐ表示では全部）。
    final inTab = <CustomerOrder>[
      if (crossRounds)
        ...visible
      else if (tab == 'none')
        ...noRound
      else
        for (final r in rounds)
          if (r.state.name == tab) ...roundOrders[r.key]!,
    ];
    _pinned.addAll(inTab.map((o) => o.id));
    final total = inTab.fold(0, (acc, o) => acc + o.qty);
    final filtering =
        _group != null ||
        _product != null ||
        _storeId != null ||
        _staff != null ||
        _status != null ||
        _kind != 'all' ||
        searching;
    final applied = _appliedFilters(products);

    Widget band(OrderRound r) {
      final inRound = roundOrders[r.key]!;
      final byProduct = _byProduct(inRound);
      final pending = (roundHasPendingLink(r.state) || crossRounds)
          ? pendingOrders(widget.data, widget.stores, itemIds: r.itemIds)
          : const <CustomerOrder>[];
      // 届く日以降で未渡しのお客様がいる回は目立たせる。
      final emphasize =
          crossRounds &&
          pending.isNotEmpty &&
          r.state != RoundState.open &&
          r.state != RoundState.upcoming;
      final focused = inRound.any((o) => _highlightIds.contains(o.id));
      if (focused) _focusRoundNonce[r.key] = _focusNonce;
      return RoundBand(
        round: r,
        today: today,
        pendingCount: pendingCustomerCount(pending),
        onPending: () => _openPending(pending),
        emphasize: emphasize,
        expandNonce: focused ? _focusNonce : (_focusRoundNonce[r.key] ?? 0),
        metrics: roundMetrics(
          widget.data,
          r,
          today,
          withRequired: AppSession.isSuperAdmin,
        ),
        children: [
          if (inRound.isEmpty)
            Padding(
              key: ValueKey('round-empty-${r.key}'),
              padding: const EdgeInsets.all(16),
              child: Text(
                filtering ? '条件に合う希望はありません' : '希望はまだありません',
                style: TextStyle(color: Colors.grey.shade700),
              ),
            ),
          for (final key in _productKeysSorted(byProduct))
            _productBlock(key, byProduct[key]!, round: r),
        ],
      );
    }

    Widget noRoundCards() {
      final byProduct = _byProduct(noRound);
      return Column(
        children: [
          for (final key in _productKeysSorted(byProduct))
            Card(
              margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _productBlock(key, byProduct[key]!),
              ),
            ),
        ],
      );
    }

    final content = <Widget>[];
    if (crossRounds) {
      for (final r in crossList) {
        content.add(band(r));
      }
      if (noRound.isNotEmpty) {
        content.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              '回の指定なし',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: Colors.grey.shade700,
              ),
            ),
          ),
        );
        content.add(noRoundCards());
      }
    } else if (_byRound && tab != 'none') {
      for (final r in roundsInState(rounds, RoundState.values.byName(tab))) {
        content.add(band(r));
      }
    } else if (tab == 'none') {
      content.add(noRoundCards());
    } else {
      final byProduct = _byProduct(inTab);
      final keys = _productKeysSorted(byProduct);
      for (var i = 0; i < keys.length; i++) {
        content.add(
          _productTile(keys[i], byProduct[keys[i]]!, filtering || i == 0),
        );
      }
    }

    return Column(
      children: [
        Expanded(
          child: ListView(
            // 移動先のカードが画面の外でも作っておく（件数は多くない）。
            scrollCacheExtent: const ScrollCacheExtent.pixels(100000),
            padding: const EdgeInsets.only(bottom: 140),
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
                    SegmentedButton<String>(
                      key: const ValueKey('kind-switch'),
                      showSelectedIcon: false,
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                      ),
                      segments: const [
                        ButtonSegment(value: 'all', label: Text('すべて')),
                        ButtonSegment(
                          value: 'homecare',
                          label: Text('ホームケアセット'),
                        ),
                        ButtonSegment(value: 'other', label: Text('その他')),
                      ],
                      selected: {_kind},
                      onSelectionChanged: (v) =>
                          setState(() => _kind = v.first),
                    ),
                    const SizedBox(height: 8),
                    if (crossRounds)
                      Text(
                        searching
                            ? '検索中は、全ての回・全ての状態から探しています'
                            : 'ホームケアセットの全ての回を、新しい順に表示しています',
                        key: const ValueKey('cross-note'),
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade700,
                        ),
                      )
                    else
                      RoundStateTabs(
                        selected: tab,
                        counts: counts,
                        extra: noRound.length,
                        onSelected: (v) => setState(() => _tab = v),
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
                        OutlinedButton.icon(
                          onPressed: () =>
                              setState(() => _showFilters = !_showFilters),
                          icon: Icon(
                            _showFilters
                                ? Icons.expand_less
                                : Icons.filter_list,
                            size: 18,
                          ),
                          label: Text(
                            applied.isEmpty
                                ? '絞り込み'
                                : '絞り込み（${applied.length}）',
                          ),
                        ),
                        ...applied,
                      ],
                    ),
                    if (_showFilters) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _filter(
                            '種類',
                            _group,
                            _kGroupLabels,
                            (v) => _group = v,
                          ),
                          _filter(
                            '商品',
                            _product,
                            products,
                            (v) => _product = v,
                          ),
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
                    ],
                    const SizedBox(height: 6),
                    Text(
                      '${_byProduct(inTab).length}商品 / ${inTab.length}件 / $total 個',
                    ),
                    const AdInlineCardWidget(oneLine: true),
                  ],
                ),
              ),
              if (content.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: Text('この状態の希望はありません')),
                ),
              ...content,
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
