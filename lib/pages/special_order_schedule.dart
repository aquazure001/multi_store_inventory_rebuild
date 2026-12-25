part of '../main.dart';

// ─────────────────────────────────────────────
// 特別発注・新商品発注: 発注スケジュール表
//   商品ごとの「受付期間」と「届く予定日」を一覧で見る。表とカレンダーの2通り。
//   1商品1行。回（受付期間と届く日の組）が同じ商品は、見出しにまとめる。
//   PDF（A4横）で印刷もできる。スタッフも見られる。
// ─────────────────────────────────────────────

/// 商品の1回分（受付期間と届く日）。
class ScheduleRound {
  const ScheduleRound({
    required this.start,
    required this.end,
    required this.arrival,
    required this.state,
    this.itemIds = const {},
  });

  final DateTime start;
  final DateTime end;
  final DateTime arrival;
  final RoundState state;

  /// この商品で、この回に入る期間の id（お客様を探すのに使う）。
  final Set<String> itemIds;

  String get key => roundKeyOf(start, end, arrival);
  String get name => roundNameOf(arrival);

  String daysText(DateTime today) => OrderRound(
    start: start,
    end: end,
    arrival: arrival,
    state: state,
    items: const [],
  ).daysText(today);
}

/// スケジュール表の1行（1商品）。
class ScheduleProduct {
  const ScheduleProduct({
    required this.group,
    required this.code,
    required this.name,
    required this.rounds,
    this.productKey = '',
  });

  final String productKey;
  final String group;
  final String code;
  final String name;
  final List<ScheduleRound> rounds;

  /// 同じ回を持つ商品どうしをまとめるための印。
  String get signature => rounds.map((r) => r.key).join(',');
}

/// 全商品を、種類・商品コードの順に並べた行にする。回は開始日の順。
List<ScheduleProduct> buildScheduleProducts(
  SpecialOrderData data,
  DateTime today,
) {
  final groupOrder = _kGroupLabels.keys.toList();
  final result = <ScheduleProduct>[];
  final pending = itemIdsWithUndelivered(data);
  for (final entry in data.products.entries) {
    final items = entry.value;
    final rounds = <ScheduleRound>[];
    final seen = <String>{};
    for (final item in items) {
      final start = calendarDate(item.salesStart);
      final end = calendarDate(item.salesEnd);
      final arrival = calendarDate(item.arrival);
      if (!seen.add(roundKeyOf(start, end, arrival))) continue;
      rounds.add(
        ScheduleRound(
          start: start,
          end: end,
          arrival: arrival,
          itemIds: {
            for (final i in items)
              if (roundKeyOf(
                    calendarDate(i.salesStart),
                    calendarDate(i.salesEnd),
                    calendarDate(i.arrival),
                  ) ==
                  roundKeyOf(start, end, arrival))
                i.id,
          },
          state: roundStateOf(
            start: start,
            end: end,
            arrival: arrival,
            today: today,
            hasUndelivered: items.any(
              (i) =>
                  pending.contains(i.id) &&
                  roundKeyOf(
                        calendarDate(i.salesStart),
                        calendarDate(i.salesEnd),
                        calendarDate(i.arrival),
                      ) ==
                      roundKeyOf(start, end, arrival),
            ),
          ),
        ),
      );
    }
    rounds.sort((a, b) => a.start.compareTo(b.start));
    final latest = items.last;
    result.add(
      ScheduleProduct(
        group: _specialOrderGroupOf(latest),
        code: latest.code,
        name: latest.name,
        productKey: entry.key,
        rounds: rounds,
      ),
    );
  }
  result.sort((a, b) {
    final g = groupOrder
        .indexOf(a.group)
        .compareTo(groupOrder.indexOf(b.group));
    return g != 0 ? g : _naturalCompare(a.code, b.code);
  });
  return result;
}

/// 絞り込み。選んだ状態の回だけを残し、残らない商品は外す。
List<ScheduleProduct> filterScheduleProducts(
  List<ScheduleProduct> all, {
  String? group,
  required Set<RoundState> states,
}) {
  final result = <ScheduleProduct>[];
  for (final p in all) {
    if (group != null && p.group != group) continue;
    final rounds = [
      for (final r in p.rounds)
        if (states.contains(r.state)) r,
    ];
    if (rounds.isEmpty) continue;
    result.add(
      ScheduleProduct(
        group: p.group,
        code: p.code,
        name: p.name,
        productKey: p.productKey,
        rounds: rounds,
      ),
    );
  }
  return result;
}

/// 同じ種類の中で、同じ回を持つ商品どうしをまとめる。
List<List<ScheduleProduct>> groupBySignature(List<ScheduleProduct> products) {
  final map = <String, List<ScheduleProduct>>{};
  for (final p in products) {
    map.putIfAbsent('${p.group}#${p.signature}', () => []).add(p);
  }
  return map.values.toList();
}

class SpecialOrderSchedulePage extends StatefulWidget {
  const SpecialOrderSchedulePage({
    super.key,
    required this.data,
    this.stores = const [],
    this.onFocusOrders,
  });

  final SpecialOrderData data;
  final List<LegacyStore> stores;

  /// 届き待ち・未渡しありから、顧客リストのお客様へ移る。null なら移動の案内を出さない。
  final FocusOrdersCallback? onFocusOrders;

  @override
  State<SpecialOrderSchedulePage> createState() =>
      _SpecialOrderSchedulePageState();
}

class _SpecialOrderSchedulePageState extends State<SpecialOrderSchedulePage> {
  late final DateTime _today = jstDate(DateTime.now());
  late final List<ScheduleProduct> _all = buildScheduleProducts(
    widget.data,
    _today,
  );
  String? _group;
  final Set<RoundState> _states = {
    RoundState.open,
    RoundState.upcoming,
    RoundState.waiting,
    RoundState.unhanded,
  };
  bool _calendar = false;
  bool _busy = false;

  late final _PendingApi? _api = widget.onFocusOrders == null
      ? null
      : _PendingApi(
          pendingOf: (itemIds, productKey) => pendingOrders(
            widget.data,
            widget.stores,
            itemIds: itemIds,
            productKey: productKey,
          ),
          open: (orders) => openPendingOrders(
            context,
            orders: orders,
            stores: widget.stores,
            onFocus: (picked, reopen) {
              // この画面を閉じて、顧客リストのカードへ移る。
              if (mounted) Navigator.of(context).pop();
              widget.onFocusOrders!(picked, reopen);
            },
          ),
        );

  List<ScheduleProduct> get _products =>
      filterScheduleProducts(_all, group: _group, states: _states);

  String get _statesText => [
    for (final s in RoundState.values)
      if (_states.contains(s)) s.label,
  ].join('・');

  String get _conditionText {
    final group = _group == null ? 'すべての種類' : _kGroupLabels[_group]!;
    return '$group／$_statesText';
  }

  Future<void> _printPdf() async {
    final products = _products;
    if (products.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      final regular = await PdfGoogleFonts.notoSansJPRegular();
      final bold = await PdfGoogleFonts.notoSansJPBold();
      final now = DateTime.now();
      final stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}'
          '${now.day.toString().padLeft(2, '0')}';
      final bytes = await buildSchedulePdf(
        products,
        today: _today,
        regular: regular,
        bold: bold,
        madeOn: '${now.year}/${now.month}/${now.day}',
        condition: _conditionText,
      );
      await Printing.layoutPdf(
        name: '特別発注_発注スケジュール_$stamp.pdf',
        onLayout: (_) async => bytes,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('PDF出力失敗: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 「表／カレンダー」を上に、絞り込みは1行にまとめる。
  Widget _controls(int count) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      child: Column(
        children: [
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: false,
                  icon: Icon(Icons.table_rows),
                  label: Text('表'),
                ),
                ButtonSegment(
                  value: true,
                  icon: Icon(Icons.calendar_month),
                  label: Text('カレンダー'),
                ),
              ],
              selected: {_calendar},
              onSelectionChanged: (s) => setState(() => _calendar = s.first),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              PopupMenuButton<String>(
                tooltip: '種類で絞り込む',
                onSelected: (v) =>
                    setState(() => _group = v.isEmpty ? null : v),
                itemBuilder: (_) => [
                  const PopupMenuItem(value: '', child: Text('すべての種類')),
                  for (final e in _kGroupLabels.entries)
                    if (_all.any((p) => p.group == e.key))
                      PopupMenuItem(value: e.key, child: Text(e.value)),
                ],
                child: Chip(
                  avatar: const Icon(Icons.category, size: 16),
                  label: Text(
                    _group == null ? 'すべての種類' : _kGroupLabels[_group]!,
                  ),
                  visualDensity: VisualDensity.compact,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: PopupMenuButton<RoundState>(
                  tooltip: '状態で絞り込む',
                  onSelected: (s) => setState(() {
                    if (_states.contains(s)) {
                      if (_states.length > 1) _states.remove(s);
                    } else {
                      _states.add(s);
                    }
                  }),
                  itemBuilder: (_) => [
                    for (final s in RoundState.values)
                      CheckedPopupMenuItem(
                        value: s,
                        checked: _states.contains(s),
                        child: Text(s.label),
                      ),
                  ],
                  child: Chip(
                    avatar: const Icon(Icons.filter_list, size: 16),
                    label: Text(_statesText, overflow: TextOverflow.ellipsis),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text('$count商品', style: const TextStyle(fontSize: 12)),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final products = _products;
    return Scaffold(
      backgroundColor: const Color(0xFFFFF7FF),
      appBar: AppBar(
        title: const Text('発注スケジュール'),
        actions: [
          IconButton(
            icon: _busy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.picture_as_pdf),
            tooltip: 'PDFで印刷（いま表示している分）',
            onPressed: products.isEmpty || _busy ? null : _printPdf,
          ),
        ],
      ),
      body: Column(
        children: [
          _controls(products.length),
          Expanded(
            child: products.isEmpty
                ? const Center(child: Text('表示できる期間がありません'))
                : (_calendar
                      ? _ScheduleCalendar(
                          products: products,
                          today: _today,
                          api: _api,
                        )
                      : _ScheduleTable(
                          products: products,
                          today: _today,
                          api: _api,
                        )),
          ),
        ],
      ),
    );
  }
}

/// 届き待ち・未渡しありの回や商品から、対象のお客様を探す窓口。
class _PendingApi {
  const _PendingApi({required this.pendingOf, required this.open});

  final List<CustomerOrder> Function(Set<String> itemIds, String? productKey)
  pendingOf;
  final void Function(List<CustomerOrder> orders) open;
}

/// 1つの回を1行で。状態の札、呼び名、受付期間、あと○日。
class _ScheduleRoundLine extends StatelessWidget {
  const _ScheduleRoundLine({
    required this.round,
    required this.today,
    this.itemIds = const {},
    this.api,
  });

  final ScheduleRound round;
  final Set<String> itemIds;
  final _PendingApi? api;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final days = round.daysText(today);
    final grey = round.state == RoundState.done;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Wrap(
        spacing: 8,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          RoundStateBadge(round.state),
          Text(
            round.name,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: grey ? Colors.grey.shade600 : null,
            ),
          ),
          Text(
            '受付 ${_fmtMdW(round.start)}〜${_fmtMdW(round.end)}',
            style: const TextStyle(fontSize: 12),
          ),
          if (days.isNotEmpty)
            Text(
              days,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: round.state.color,
              ),
            ),
          if (api != null &&
              roundHasPendingLink(round.state) &&
              pendingCustomerCount(api!.pendingOf(itemIds, null)) > 0)
            PendingLink(
              label:
                  '未渡しのお客様 ${pendingCustomerCount(api!.pendingOf(itemIds, null))}名',
              color: round.state.color,
              onTap: () => api!.open(api!.pendingOf(itemIds, null)),
            ),
        ],
      ),
    );
  }
}

/// 表。種類ごとに見出し。同じ回の商品は1つの見出しにまとめ、1商品は1行。
class _ScheduleTable extends StatelessWidget {
  const _ScheduleTable({required this.products, required this.today, this.api});

  final List<ScheduleProduct> products;
  final DateTime today;
  final _PendingApi? api;

  @override
  Widget build(BuildContext context) {
    final kinds = <String>[];
    for (final p in products) {
      if (!kinds.contains(p.group)) kinds.add(p.group);
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
      children: [
        for (final g in kinds) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
            child: Text(
              _kGroupLabels[g] ?? g,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
          ),
          for (final group in groupBySignature(
            products.where((p) => p.group == g).toList(),
          ))
            _groupCard(group),
        ],
      ],
    );
  }

  /// 商品に、届き待ち・未渡しありの回があれば、タップでお客様へ移れる。
  Set<String> _pendingItemIds(ScheduleProduct p) => {
    for (final r in p.rounds)
      if (roundHasPendingLink(r.state)) ...r.itemIds,
  };

  Widget _productLabel(ScheduleProduct p) {
    final label = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(p.name, style: const TextStyle(fontWeight: FontWeight.bold)),
        Text(p.code, style: const TextStyle(fontSize: 11, color: Colors.grey)),
      ],
    );
    final ids = _pendingItemIds(p);
    if (api == null || ids.isEmpty) return label;
    return InkWell(
      key: ValueKey('schedule-product-${p.productKey}'),
      borderRadius: BorderRadius.circular(6),
      onTap: () => api!.open(api!.pendingOf(ids, p.productKey)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: label),
          const Icon(Icons.chevron_right, size: 18),
        ],
      ),
    );
  }

  Widget _groupCard(List<ScheduleProduct> group) {
    final roundLines = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final r in group.first.rounds)
          _ScheduleRoundLine(
            round: r,
            today: today,
            api: api,
            itemIds: {
              for (final p in group)
                for (final pr in p.rounds)
                  if (pr.key == r.key) ...pr.itemIds,
            },
          ),
      ],
    );
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: group.length == 1
            // 1商品: 商品名と回を同じ行に。
            ? LayoutBuilder(
                builder: (context, box) => box.maxWidth > 520
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 190,
                            child: _productLabel(group.first),
                          ),
                          Expanded(child: roundLines),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [_productLabel(group.first), roundLines],
                      ),
              )
            // 複数の商品: 回を見出しにして、商品を並べる。
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  roundLines,
                  const Divider(height: 14),
                  Text(
                    '${group.length}商品が同じ回',
                    style: const TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 16,
                    runSpacing: 6,
                    children: [
                      for (final p in group)
                        SizedBox(width: 200, child: _productLabel(p)),
                    ],
                  ),
                ],
              ),
      ),
    );
  }
}

/// カレンダー。1商品1行。帯＝受付期間、箱＝届く日、赤線＝今日、色＝状態。
/// 1画面に約60日が入る幅にして、横にスクロールすると前後が見える。
class _ScheduleCalendar extends StatefulWidget {
  const _ScheduleCalendar({
    required this.products,
    required this.today,
    this.api,
  });

  final List<ScheduleProduct> products;
  final DateTime today;
  final _PendingApi? api;

  @override
  State<_ScheduleCalendar> createState() => _ScheduleCalendarState();
}

class _ScheduleCalendarState extends State<_ScheduleCalendar> {
  static const double _laneH = 44;
  static const TextStyle _rangeStyle = TextStyle(
    fontSize: 10,
    fontWeight: FontWeight.bold,
  );
  static const double _labelW = 112;
  static const double _headH = 54;
  static const int _visibleDays = 60;

  ScrollController? _hc;

  @override
  void dispose() {
    _hc?.dispose();
    super.dispose();
  }

  /// 凡例（1行。はみ出すときは横にスクロール）。
  Widget _legend() {
    Widget item(Widget mark, String text) => Padding(
      padding: const EdgeInsets.only(right: 14),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [mark, const SizedBox(width: 4), Text(text)],
      ),
    );
    return SingleChildScrollView(
      key: const ValueKey('calendar-legend'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
      child: DefaultTextStyle.merge(
        style: const TextStyle(fontSize: 12),
        child: Row(
          children: [
            item(
              Container(
                width: 22,
                height: 8,
                decoration: BoxDecoration(
                  color: Colors.grey.shade700,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              '帯＝受付期間',
            ),
            item(const Icon(Icons.inventory_2_outlined, size: 16), '箱＝届く日'),
            item(Container(width: 2, height: 14, color: Colors.red), '赤線＝今日'),
            const Text('色＝状態 '),
            for (final s in RoundState.values)
              item(
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: s.color,
                    shape: BoxShape.circle,
                  ),
                ),
                s.label,
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _legend(),
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              final dayW = ((box.maxWidth - _labelW) / _visibleDays).clamp(
                4.0,
                40.0,
              );
              return _build(context, dayW, box.maxWidth - _labelW);
            },
          ),
        ),
      ],
    );
  }

  static double _textWidth(String text, TextStyle style) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    return tp.width;
  }

  Set<String> _pendingItemIds(ScheduleProduct p) => {
    for (final r in p.rounds)
      if (roundHasPendingLink(r.state)) ...r.itemIds,
  };

  Widget _build(BuildContext context, double dayW, double viewW) {
    final products = widget.products;
    final today = widget.today;
    final api = widget.api;
    var first = products.first.rounds.first.start;
    var last = products.first.rounds.first.arrival;
    for (final p in products) {
      for (final r in p.rounds) {
        if (r.start.isBefore(first)) first = r.start;
        if (r.end.isAfter(last)) last = r.end;
        if (r.arrival.isAfter(last)) last = r.arrival;
      }
    }
    // 初めの表示位置（今日の14日前）より前にも、1週間の余白を取る。
    final startView = today.subtract(const Duration(days: 14));
    if (startView.isBefore(first)) first = startView;
    first = first.subtract(const Duration(days: 7));
    // 右端も、帯の下の文字や「M/D着」が切れない余白を取る。
    last = last.add(const Duration(days: 16));
    final days = last.difference(first).inDays + 1;
    final width = days * dayW;
    double x(DateTime d) => d.difference(first).inDays * dayW;
    double cx(DateTime d) => x(d) + dayW / 2;
    // 初めの表示位置は「今日の14日前」に固定する。
    final initialOffset = x(startView).clamp(0.0, width);
    final hc = _hc ??= ScrollController(initialScrollOffset: initialOffset);
    // 実際に見えている位置。スクロール幅の端で止まった位置も、そのまま使う。
    final maxOffset = max(0.0, width - viewW);
    double scrollNow() =>
        (hc.hasClients ? hc.offset : initialOffset).clamp(0.0, maxOffset);

    final months = <DateTime>[];
    for (
      var m = DateTime.utc(first.year, first.month, 1);
      !m.isAfter(last);
      m = DateTime.utc(m.year, m.month + 1, 1)
    ) {
      months.add(m);
    }
    // 週のはじめ（月曜）。
    final mondays = <DateTime>[];
    for (
      var d = first.add(Duration(days: (8 - first.weekday) % 7));
      !d.isAfter(last);
      d = d.add(const Duration(days: 7))
    ) {
      mondays.add(d);
    }
    final fullWeekLabel = dayW * 7 >= 46;

    final kinds = <String>[];
    for (final p in products) {
      if (!kinds.contains(p.group)) kinds.add(p.group);
    }

    Widget gridLines() => Stack(
      children: [
        for (final d in mondays)
          Positioned(
            left: x(d),
            top: 0,
            bottom: 0,
            child: Container(width: 1, color: Colors.grey.shade200),
          ),
        for (final m in months)
          if (!m.isBefore(first))
            Positioned(
              left: x(m),
              top: 0,
              bottom: 0,
              child: Container(width: 1, color: Colors.grey.shade400),
            ),
      ],
    );

    Widget content(double off) {
      final labelCells = <Widget>[const SizedBox(height: _headH)];
      final barCells = <Widget>[
        SizedBox(
          height: _headH,
          child: Stack(
            children: [
              for (final m in months)
                Positioned(
                  left: (x(m) < 0 ? 0 : x(m)) + 4,
                  top: 2,
                  child: Text(
                    '${m.year}年${m.month}月',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              for (final d in mondays)
                Positioned(
                  left: x(d) + 3,
                  top: 20,
                  child: Text(
                    fullWeekLabel ? '${d.month}/${d.day}' : '${d.day}',
                    style: TextStyle(fontSize: 10, color: Colors.grey.shade700),
                  ),
                ),
            ],
          ),
        ),
      ];

      for (final g in kinds) {
        labelCells.add(
          Container(
            height: 24,
            width: double.infinity,
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            color: Colors.purple.shade50,
            child: Text(
              _kGroupLabels[g] ?? g,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11),
            ),
          ),
        );
        barCells.add(Container(height: 24, color: Colors.purple.shade50));
        for (final p in products.where((p) => p.group == g)) {
          final pendingIds = _pendingItemIds(p);
          final linkable = api != null && pendingIds.isNotEmpty;
          final name = Text(
            p.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11),
          );
          // 画面に見えている期間にかかる回だけで、段と行の高さを決める。
          double tw(String t) => _textWidth(t, _rangeStyle);
          final plans = [
            for (final r in p.rounds)
              calendarRoundPlan(
                r,
                x: x,
                cx: cx,
                dayW: dayW,
                textWidth: tw,
                offset: off,
                viewW: viewW,
              ),
          ];
          final lanes = calendarLanes(
            p.rounds,
            x: x,
            cx: cx,
            dayW: dayW,
            textWidth: tw,
            offset: off,
            viewW: viewW,
          );
          var laneCount = 1;
          for (var i = 0; i < lanes.length; i++) {
            if (plans[i].visible) laneCount = max(laneCount, lanes[i] + 1);
          }
          // 画面の左に外れた、過去の未渡し。商品名の下にまとめる。
          final pastIds = <String>{
            for (var i = 0; i < p.rounds.length; i++)
              if (!plans[i].visible &&
                  plans[i].boxRight < off &&
                  roundHasPendingLink(p.rounds[i].state))
                ...p.rounds[i].itemIds,
          };
          final pastOrders = api == null || pastIds.isEmpty
              ? const <CustomerOrder>[]
              : api.pendingOf(pastIds, p.productKey);
          final showPast = pastOrders.isNotEmpty;
          final rowH = max(laneCount * _laneH + 6, showPast ? 66.0 : 0.0);
          labelCells.add(
            Container(
              height: rowH,
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: Colors.grey.shade300)),
              ),
              child: Tooltip(
                message: '${p.code}　${p.name}',
                child: Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (linkable)
                        InkWell(
                          key: ValueKey('calendar-product-${p.productKey}'),
                          onTap: () =>
                              api.open(api.pendingOf(pendingIds, p.productKey)),
                          child: Row(
                            children: [
                              Expanded(child: name),
                              const Icon(Icons.chevron_right, size: 16),
                            ],
                          ),
                        )
                      else
                        name,
                      if (showPast)
                        InkWell(
                          key: ValueKey('calendar-past-${p.productKey}'),
                          onTap: () => api!.open(pastOrders),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    '未渡し ${pendingCustomerCount(pastOrders)}名',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.red.shade700,
                                    ),
                                  ),
                                ),
                                Icon(
                                  Icons.chevron_right,
                                  size: 14,
                                  color: Colors.red.shade700,
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
          final cells = <Widget>[Positioned.fill(child: gridLines())];
          for (var i = 0; i < p.rounds.length; i++) {
            final plan = plans[i];
            if (!plan.visible) continue; // 画面の外の回は、何も出さない。
            final r = p.rounds[i];
            final top = lanes[i] * _laneH;
            final range =
                '受付 ${r.start.month}/${r.start.day}〜${r.end.month}/${r.end.day}';
            final tip =
                '${p.name}\n${r.name}\n'
                '受付 ${_fmtMdW(r.start)}〜${_fmtMdW(r.end)}\n'
                '届く ${_fmtMdW(r.arrival)}　${r.state.label}';
            final tag = '${p.productKey}-$i';
            if (plan.barVisible) {
              cells.add(
                Positioned(
                  left: plan.barLeft,
                  top: top + 6,
                  width: plan.barRight - plan.barLeft,
                  height: 18,
                  child: Tooltip(
                    message: tip,
                    child: Container(
                      key: ValueKey('cal-bar-$tag'),
                      decoration: BoxDecoration(
                        color: r.state.color,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                ),
              );
            }
            // 受付期間の文字。帯が見えていれば見えている部分の中（入らなければ帯の下）、
            // 帯が画面の外で箱だけ見える回は、箱の下に出す。
            if (plan.showText) {
              cells.add(
                Positioned(
                  left: plan.textLeft,
                  top: plan.textInside ? top + 6 : top + 26,
                  height: plan.textInside ? 18 : null,
                  child: Container(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      range,
                      key: ValueKey('cal-range-$tag'),
                      maxLines: 1,
                      softWrap: false,
                      style: _rangeStyle.copyWith(
                        color: plan.textInside ? Colors.white : r.state.color,
                      ),
                    ),
                  ),
                ),
              );
            }
            // 帯の終わりから届く日の箱まで、点線でつなぐ。両端が見えているときだけ。
            final lineFrom = plan.barRight;
            final lineTo = cx(r.arrival) - 10;
            if (plan.barVisible &&
                lineTo > lineFrom &&
                lineFrom >= off &&
                lineTo <= off + viewW) {
              cells.add(
                Positioned(
                  left: lineFrom,
                  top: top + 14,
                  width: lineTo - lineFrom,
                  height: 2,
                  child: CustomPaint(
                    key: ValueKey('cal-dash-$tag'),
                    painter: _DashPainter(r.state.color),
                  ),
                ),
              );
            }
            final canTap = api != null && roundHasPendingLink(r.state);
            // 「＞」は、箱が全部見えているときだけ。
            final boxWhole =
                plan.boxLeft >= off && plan.boxRight <= off + viewW;
            final box = Row(
              key: ValueKey('cal-box-$tag'),
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.inventory_2_outlined,
                  size: 18,
                  color: r.state.color,
                ),
                const SizedBox(width: 2),
                Text(
                  '${r.arrival.month}/${r.arrival.day}着',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: r.state.color,
                  ),
                ),
                if (canTap && boxWhole)
                  Icon(Icons.chevron_right, size: 14, color: r.state.color),
              ],
            );
            cells.add(
              Positioned(
                left: plan.boxLeft,
                top: top + 5,
                child: Tooltip(
                  message: tip,
                  child: canTap
                      ? InkWell(
                          key: ValueKey(
                            'calendar-box-${p.productKey}-${r.key}',
                          ),
                          borderRadius: BorderRadius.circular(4),
                          onTap: () =>
                              api.open(api.pendingOf(r.itemIds, p.productKey)),
                          child: box,
                        )
                      : box,
                ),
              ),
            );
          }
          barCells.add(
            Container(
              height: rowH,
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: Colors.grey.shade300)),
              ),
              child: Stack(clipBehavior: Clip.none, children: cells),
            ),
          );
        }
      }

      return SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 商品名の列は、横にスクロールしても動かない。
            SizedBox(
              width: _labelW,
              child: Column(children: labelCells),
            ),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                controller: hc,
                child: SizedBox(
                  width: width,
                  child: Stack(
                    children: [
                      Column(children: barCells),
                      Positioned(
                        left: cx(today) - 1,
                        top: 32,
                        bottom: 0,
                        child: Container(
                          key: const ValueKey('calendar-today-line'),
                          width: 2,
                          color: Colors.red,
                        ),
                      ),
                      // 赤線より手前に出す。画面の端で切れないよう、見えている範囲に収める。
                      Positioned(
                        left: (cx(today) - 32)
                            .clamp(off + 2, max(off + 2, off + viewW - 66))
                            .toDouble(),
                        top: 34,
                        child: Container(
                          key: const ValueKey('calendar-today'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.red,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '今日 ${today.month}/${today.day}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    // 横にスクロールするたびに、見えている期間で段と行の高さを計算し直す。
    return ListenableBuilder(
      listenable: hc,
      builder: (context, _) {
        final off = scrollNow();
        // 初めの配置で位置が端に寄ったときなど、描いた位置と実際がずれたら描き直す。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && hc.hasClients && (hc.offset - off).abs() > 0.5) {
            setState(() {});
          }
        });
        return content(off);
      },
    );
  }
}

/// カレンダーの1つの回の配置。画面に見えている範囲（[offset]〜[offset]+[viewW]）で決まる。
class CalendarRoundPlan {
  const CalendarRoundPlan({
    required this.visible,
    required this.barVisible,
    required this.boxWhole,
    required this.barLeft,
    required this.barRight,
    required this.boxLeft,
    required this.boxRight,
    required this.textLeft,
    required this.textWidth,
    required this.textInside,
  });

  /// 帯・点線・箱のどれかが画面にかかる。
  final bool visible;

  /// 帯が画面にかかる。false で箱だけ見える回は、受付期間の文字を箱の下に出す。
  final bool barVisible;

  /// 箱が全部、画面に収まっている。
  final bool boxWhole;
  final double barLeft;
  final double barRight;
  final double boxLeft;
  final double boxRight;
  final double textLeft;
  final double textWidth;

  /// 受付期間の文字が帯の中に入る。
  final bool textInside;

  /// 受付期間の文字を出す。帯が見えているか、箱が全部見えている回だけ。
  /// 箱が画面の端で欠けているだけの回は、文字だけが残って紛らわしいので出さない。
  bool get showText => barVisible || boxWhole;

  /// この回が横に使う範囲（段分けに使う）。
  (double, double) get span {
    final l = [if (barVisible) barLeft, boxLeft, textLeft].reduce(min);
    final r = [
      if (barVisible) barRight,
      boxRight,
      textLeft + textWidth,
    ].reduce(max);
    return (l, r);
  }
}

/// 「M/D着」の箱（アイコン・日付・＞）の幅。
const double kCalendarBoxWidth = 66;

CalendarRoundPlan calendarRoundPlan(
  ScheduleRound r, {
  required double Function(DateTime) x,
  required double Function(DateTime) cx,
  required double dayW,
  required double Function(String text) textWidth,
  double offset = 0,
  double viewW = double.infinity,
}) {
  final barLeft = x(r.start);
  final barRight = barLeft + (r.end.difference(r.start).inDays + 1) * dayW;
  final boxLeft = cx(r.arrival) - 9;
  final boxRight = boxLeft + kCalendarBoxWidth;
  final winL = offset;
  final winR = offset + viewW;
  final barVisible = barRight >= winL && barLeft <= winR;
  final boxVisible = boxRight >= winL && boxLeft <= winR;
  // 帯も箱も見えない回は、点線だけがかかっていても出さない（文字だけ残るため）。
  final visible = barVisible || boxVisible;
  final tw = textWidth(
    '受付 ${r.start.month}/${r.start.day}〜${r.end.month}/${r.end.day}',
  );
  double textLeft;
  var inside = false;
  if (barVisible) {
    final visL = max(barLeft, winL);
    final visR = min(barRight, winR);
    inside = visR - visL >= tw + 8;
    textLeft = inside
        ? visL + 4
        : visL.clamp(winL + 2, max(winL + 2, winR - tw - 2)).toDouble();
  } else {
    // 帯が画面の外で箱だけ見える回。箱の下に出す。
    textLeft = boxLeft.clamp(winL + 2, max(winL + 2, winR - tw - 2)).toDouble();
  }
  return CalendarRoundPlan(
    visible: visible,
    barVisible: barVisible,
    boxWhole: boxLeft >= winL && boxRight <= winR,
    barLeft: barLeft,
    barRight: barRight,
    boxLeft: boxLeft,
    boxRight: boxRight,
    textLeft: textLeft,
    textWidth: tw,
    textInside: inside,
  );
}

/// カレンダーの1商品の中で、回ごとの段（0から）を決める。画面の外の回は数えない。
/// 帯・受付期間の文字・点線・「M/D着」が横に重なる回は、別の段にする。
List<int> calendarLanes(
  List<ScheduleRound> rounds, {
  required double Function(DateTime) x,
  required double Function(DateTime) cx,
  required double dayW,
  required double Function(String text) textWidth,
  double offset = 0,
  double viewW = double.infinity,
}) {
  final plans = [
    for (final r in rounds)
      calendarRoundPlan(
        r,
        x: x,
        cx: cx,
        dayW: dayW,
        textWidth: textWidth,
        offset: offset,
        viewW: viewW,
      ),
  ];
  final order = [
    for (var i = 0; i < rounds.length; i++)
      if (plans[i].visible) i,
  ]..sort((a, b) => plans[a].span.$1.compareTo(plans[b].span.$1));
  final laneEnds = <double>[];
  final result = List<int>.filled(rounds.length, 0);
  for (final i in order) {
    final (l, r) = plans[i].span;
    var lane = laneEnds.indexWhere((e) => e + 4 <= l);
    if (lane < 0) {
      laneEnds.add(0);
      lane = laneEnds.length - 1;
    }
    laneEnds[lane] = r;
    result[i] = lane;
  }
  return result;
}

/// 点線（帯の終わり → 届く日）。
class _DashPainter extends CustomPainter {
  const _DashPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2;
    for (var x = 0.0; x < size.width; x += 7) {
      canvas.drawLine(
        Offset(x, size.height / 2),
        Offset((x + 4).clamp(0, size.width), size.height / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _DashPainter old) => old.color != color;
}

/// A4横のPDF。種類ごとに、同じ回の商品を1つの見出しにまとめる。
Future<Uint8List> buildSchedulePdf(
  List<ScheduleProduct> products, {
  required DateTime today,
  required pw.Font regular,
  required pw.Font bold,
  required String madeOn,
  required String condition,
}) async {
  final doc = pw.Document();
  final body = pw.TextStyle(font: regular, fontSize: 10.5);
  final strong = pw.TextStyle(font: bold, fontSize: 11);

  PdfColor colorOf(RoundState s) => switch (s) {
    RoundState.open => PdfColors.green800,
    RoundState.upcoming => PdfColors.blue800,
    RoundState.waiting => PdfColors.orange800,
    RoundState.unhanded => PdfColors.red800,
    RoundState.done => PdfColors.grey700,
  };

  pw.Widget roundLine(ScheduleRound r) {
    final days = r.daysText(today);
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
      child: pw.Row(
        mainAxisSize: pw.MainAxisSize.min,
        children: [
          pw.Container(
            width: 44,
            padding: const pw.EdgeInsets.symmetric(vertical: 2),
            alignment: pw.Alignment.center,
            decoration: pw.BoxDecoration(
              color: colorOf(r.state),
              borderRadius: pw.BorderRadius.circular(8),
            ),
            child: pw.Text(
              r.state.label,
              style: pw.TextStyle(
                font: bold,
                fontSize: 8,
                color: PdfColors.white,
              ),
            ),
          ),
          pw.SizedBox(width: 8),
          pw.SizedBox(width: 92, child: pw.Text(r.name, style: strong)),
          pw.SizedBox(
            width: 190,
            child: pw.Text(
              '受付 ${_fmtMdW(r.start)}〜${_fmtMdW(r.end)}',
              style: body,
            ),
          ),
          pw.Text(
            days,
            style: pw.TextStyle(
              font: bold,
              fontSize: 10.5,
              color: colorOf(r.state),
            ),
          ),
        ],
      ),
    );
  }

  pw.Widget productLabel(ScheduleProduct p) => pw.SizedBox(
    width: 230,
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(p.name, style: strong),
        pw.Text(
          p.code,
          style: pw.TextStyle(
            font: regular,
            fontSize: 8,
            color: PdfColors.grey700,
          ),
        ),
      ],
    ),
  );

  pw.Widget groupBox(List<ScheduleProduct> group) {
    final rounds = pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [for (final r in group.first.rounds) roundLine(r)],
    );
    // 表の1行にする。改ページは行の境目で行われ、行の途中で切れない。
    return pw.Padding(
      padding: const pw.EdgeInsets.all(8),
      child: group.length == 1
          ? pw.Row(
              mainAxisSize: pw.MainAxisSize.min,
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                productLabel(group.first),
                pw.SizedBox(width: 500, child: rounds),
              ],
            )
          : pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                rounds,
                pw.Divider(color: PdfColors.grey400, thickness: 0.5),
                // 折り返しの部品（Wrap）は改ページで中身が欠けるので、3列の行にする。
                for (var i = 0; i < group.length; i += 3)
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(bottom: 4),
                    child: pw.Row(
                      mainAxisSize: pw.MainAxisSize.min,
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        for (final p in group.skip(i).take(3)) ...[
                          productLabel(p),
                          pw.SizedBox(width: 12),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
    );
  }

  final kinds = <String>[];
  for (final p in products) {
    if (!kinds.contains(p.group)) kinds.add(p.group);
  }

  doc.addPage(
    pw.MultiPage(
      pageTheme: pw.PageTheme(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.fromLTRB(28, 28, 28, 32),
        theme: pw.ThemeData.withFont(base: regular, bold: bold),
      ),
      header: (_) => pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 8),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            pw.Text(
              '特別発注　発注スケジュール',
              style: pw.TextStyle(font: bold, fontSize: 18),
            ),
            pw.Text(
              '作成日 $madeOn　／　$condition',
              style: pw.TextStyle(font: regular, fontSize: 9),
            ),
          ],
        ),
      ),
      footer: (c) => pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.Text(
          '${c.pageNumber} / ${c.pagesCount}',
          style: pw.TextStyle(font: regular, fontSize: 9),
        ),
      ),
      build: (_) => [
        for (final g in kinds) ...[
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 8, bottom: 4),
            child: pw.Text(
              _kGroupLabels[g] ?? g,
              style: pw.TextStyle(font: bold, fontSize: 13),
            ),
          ),
          pw.Table(
            border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.6),
            children: [
              for (final group in groupBySignature(
                products.where((p) => p.group == g).toList(),
              ))
                pw.TableRow(children: [groupBox(group)]),
            ],
          ),
        ],
      ],
    ),
  );
  return doc.save();
}
