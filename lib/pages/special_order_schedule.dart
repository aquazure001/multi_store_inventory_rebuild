part of '../main.dart';

// ─────────────────────────────────────────────
// 特別発注・新商品発注: 発注スケジュール表
//   商品ごとの「受付期間」と「届く予定日」を一覧で見る。表とカレンダーの2通り。
//   PDF（A4横）で印刷もできる。スタッフも見られる。
// ─────────────────────────────────────────────

/// 0=受付中 / 1=これから / 2=終わった
const Map<int, String> _kScheduleStates = {0: '受付中', 1: 'これから', 2: '終わった'};

Color _scheduleStateColor(int state) => switch (state) {
  0 => Colors.green.shade700,
  1 => Colors.blue.shade700,
  _ => Colors.grey.shade600,
};

const List<String> _kWeekdays = ['月', '火', '水', '木', '金', '土', '日'];

String _fmtMdW(DateTime d) =>
    '${d.month}/${d.day}(${_kWeekdays[d.weekday - 1]})';

/// スケジュール表の1行（商品の1回分の受付期間）。
class ScheduleRow {
  const ScheduleRow({
    required this.group,
    required this.code,
    required this.name,
    required this.start,
    required this.end,
    required this.arrival,
    required this.state,
  });

  final String group;
  final String code;
  final String name;
  final DateTime start;
  final DateTime end;
  final DateTime arrival;
  final int state;
}

/// 全商品の受付期間を、種類・商品コード・開始日の順に並べた行にする。
List<ScheduleRow> buildScheduleRows(SpecialOrderData data, DateTime today) {
  final groupOrder = _kGroupLabels.keys.toList();
  final rows = <ScheduleRow>[];
  for (final items in data.products.values) {
    for (final item in items) {
      final start = calendarDate(item.salesStart);
      final end = calendarDate(item.salesEnd);
      final state = today.isBefore(start) ? 1 : (today.isAfter(end) ? 2 : 0);
      rows.add(
        ScheduleRow(
          group: _specialOrderGroupOf(item),
          code: item.code,
          name: item.name,
          start: start,
          end: end,
          arrival: calendarDate(item.arrival),
          state: state,
        ),
      );
    }
  }
  rows.sort((a, b) {
    final g = groupOrder
        .indexOf(a.group)
        .compareTo(groupOrder.indexOf(b.group));
    if (g != 0) return g;
    final c = _naturalCompare(a.code, b.code);
    return c != 0 ? c : a.start.compareTo(b.start);
  });
  return rows;
}

class SpecialOrderSchedulePage extends StatefulWidget {
  const SpecialOrderSchedulePage({super.key, required this.data});

  final SpecialOrderData data;

  @override
  State<SpecialOrderSchedulePage> createState() =>
      _SpecialOrderSchedulePageState();
}

class _SpecialOrderSchedulePageState extends State<SpecialOrderSchedulePage> {
  late final DateTime _today = jstDate(DateTime.now());
  late final List<ScheduleRow> _all = buildScheduleRows(widget.data, _today);
  String? _group;
  final Set<int> _states = {0, 1};
  bool _calendar = false;
  bool _busy = false;

  List<ScheduleRow> get _rows => [
    for (final r in _all)
      if ((_group == null || r.group == _group) && _states.contains(r.state)) r,
  ];

  String get _conditionText {
    final group = _group == null ? 'すべての種類' : _kGroupLabels[_group]!;
    final states = [
      for (final e in _kScheduleStates.entries)
        if (_states.contains(e.key)) e.value,
    ].join('・');
    return '$group／$states';
  }

  Future<void> _printPdf() async {
    final rows = _rows;
    if (rows.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      final regular = await PdfGoogleFonts.notoSansJPRegular();
      final bold = await PdfGoogleFonts.notoSansJPBold();
      final now = DateTime.now();
      final stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}'
          '${now.day.toString().padLeft(2, '0')}';
      final bytes = await buildSchedulePdf(
        rows,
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

  Widget _filters() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              ChoiceChip(
                label: const Text('すべて'),
                selected: _group == null,
                onSelected: (_) => setState(() => _group = null),
              ),
              for (final e in _kGroupLabels.entries)
                if (_all.any((r) => r.group == e.key))
                  ChoiceChip(
                    label: Text(e.value),
                    selected: _group == e.key,
                    onSelected: (_) => setState(() => _group = e.key),
                  ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final e in _kScheduleStates.entries)
                FilterChip(
                  label: Text(e.value),
                  selected: _states.contains(e.key),
                  selectedColor: _scheduleStateColor(
                    e.key,
                  ).withValues(alpha: 0.18),
                  onSelected: (v) => setState(() {
                    if (v) {
                      _states.add(e.key);
                    } else if (_states.length > 1) {
                      _states.remove(e.key);
                    }
                  }),
                ),
              SegmentedButton<bool>(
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
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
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
            onPressed: rows.isEmpty || _busy ? null : _printPdf,
          ),
        ],
      ),
      body: Column(
        children: [
          _filters(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '${rows.length}件　'
                '「受付期間」は希望を受け付ける期間、「届く予定」は商品が届く日です。',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
          Expanded(
            child: rows.isEmpty
                ? const Center(child: Text('表示できる期間がありません'))
                : (_calendar
                      ? _ScheduleCalendar(rows: rows, today: _today)
                      : _ScheduleTable(rows: rows)),
          ),
        ],
      ),
    );
  }
}

/// 表。種類ごとに見出しを付け、状態は色の札で見分ける。
class _ScheduleTable extends StatelessWidget {
  const _ScheduleTable({required this.rows});

  final List<ScheduleRow> rows;

  @override
  Widget build(BuildContext context) {
    final groups = <String>[];
    for (final r in rows) {
      if (!groups.contains(r.group)) groups.add(r.group);
    }
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth < 560 ? 560.0 : box.maxWidth;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: width,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: [
                for (final g in groups) ...[
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(top: 12),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    color: Colors.purple.shade50,
                    child: Text(
                      _kGroupLabels[g] ?? g,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  _header(),
                  for (final r in rows.where((r) => r.group == g)) _row(r),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  static const _widths = <int, TableColumnWidth>{
    0: FlexColumnWidth(4),
    1: FlexColumnWidth(3),
    2: FlexColumnWidth(2.2),
    3: FixedColumnWidth(88),
  };

  Widget _header() {
    const style = TextStyle(fontSize: 12, color: Colors.black54);
    return Table(
      columnWidths: _widths,
      children: const [
        TableRow(
          children: [
            Padding(
              padding: EdgeInsets.all(6),
              child: Text('商品', style: style),
            ),
            Padding(
              padding: EdgeInsets.all(6),
              child: Text('受付期間（希望を受ける期間）', style: style),
            ),
            Padding(
              padding: EdgeInsets.all(6),
              child: Text('届く予定', style: style),
            ),
            Padding(
              padding: EdgeInsets.all(6),
              child: Text('いま', style: style),
            ),
          ],
        ),
      ],
    );
  }

  Widget _row(ScheduleRow r) {
    final color = _scheduleStateColor(r.state);
    return Container(
      decoration: BoxDecoration(
        color: r.state == 0 ? Colors.green.withValues(alpha: 0.06) : null,
        border: Border(top: BorderSide(color: Colors.grey.shade300)),
      ),
      child: Table(
        columnWidths: _widths,
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        children: [
          TableRow(
            children: [
              Padding(
                padding: const EdgeInsets.all(6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      r.name,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    Text(
                      r.code,
                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(6),
                child: Text('${_fmtMdW(r.start)} 〜 ${_fmtMdW(r.end)}'),
              ),
              Padding(
                padding: const EdgeInsets.all(6),
                child: Text(
                  _fmtMdW(r.arrival),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(6),
                child: Container(
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _kScheduleStates[r.state]!,
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// カレンダー。横が日付、帯が受付期間、▼が届く予定、赤い線が今日。
class _ScheduleCalendar extends StatelessWidget {
  const _ScheduleCalendar({required this.rows, required this.today});

  final List<ScheduleRow> rows;
  final DateTime today;

  static const double _dayW = 16;
  static const double _rowH = 40;
  static const double _labelW = 150;
  static const double _headH = 28;

  @override
  Widget build(BuildContext context) {
    var first = rows.first.start;
    var last = rows.first.arrival;
    for (final r in rows) {
      if (r.start.isBefore(first)) first = r.start;
      if (r.end.isAfter(last)) last = r.end;
      if (r.arrival.isAfter(last)) last = r.arrival;
    }
    if (today.isBefore(first)) first = today;
    first = DateTime.utc(first.year, first.month, 1);
    last = last.add(const Duration(days: 3));
    final days = last.difference(first).inDays + 1;
    final width = days * _dayW;
    double x(DateTime d) => d.difference(first).inDays * _dayW;

    // 月の区切り
    final months = <DateTime>[];
    for (
      var m = first;
      !m.isAfter(last);
      m = DateTime.utc(m.year, m.month + 1, 1)
    ) {
      months.add(m);
    }

    final groups = <String>[];
    for (final r in rows) {
      if (!groups.contains(r.group)) groups.add(r.group);
    }

    final labelCells = <Widget>[const SizedBox(height: _headH)];
    final barCells = <Widget>[
      SizedBox(
        height: _headH,
        child: Stack(
          children: [
            for (final m in months)
              Positioned(
                left: x(m) + 4,
                top: 6,
                child: Text(
                  '${m.year}年${m.month}月',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
          ],
        ),
      ),
    ];
    Widget gridLines() => Stack(
      children: [
        for (final m in months)
          Positioned(
            left: x(m),
            top: 0,
            bottom: 0,
            child: Container(width: 1, color: Colors.grey.shade300),
          ),
      ],
    );

    for (final g in groups) {
      labelCells.add(
        Container(
          height: 26,
          width: double.infinity,
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          color: Colors.purple.shade50,
          child: Text(
            _kGroupLabels[g] ?? g,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
          ),
        ),
      );
      barCells.add(Container(height: 26, color: Colors.purple.shade50));
      for (final r in rows.where((r) => r.group == g)) {
        final color = _scheduleStateColor(r.state);
        labelCells.add(
          Container(
            height: _rowH,
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: Colors.grey.shade300)),
            ),
            child: Tooltip(
              message: '${r.code}　${r.name}',
              child: Text(
                r.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
        );
        final barW = (r.end.difference(r.start).inDays + 1) * _dayW;
        barCells.add(
          Container(
            height: _rowH,
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: Colors.grey.shade300)),
            ),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(child: gridLines()),
                Positioned(
                  left: x(r.start),
                  top: 8,
                  width: barW,
                  height: 18,
                  child: Tooltip(
                    message:
                        '${r.name}\n受付 ${_fmtMdW(r.start)}〜${_fmtMdW(r.end)}\n'
                        '届く予定 ${_fmtMdW(r.arrival)}',
                    child: Container(
                      alignment: Alignment.centerLeft,
                      padding: const EdgeInsets.only(left: 4),
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        '${r.start.month}/${r.start.day}〜${r.end.month}/${r.end.day}',
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: x(r.arrival) - 7,
                  top: 4,
                  child: Column(
                    children: [
                      Icon(Icons.arrow_drop_down, size: 18, color: color),
                      Text(
                        '${r.arrival.month}/${r.arrival.day}',
                        style: TextStyle(fontSize: 9, color: color),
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

    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 24),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: _labelW,
            child: Column(children: labelCells),
          ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              controller: ScrollController(
                initialScrollOffset: (x(today) - 40).clamp(0, width),
              ),
              child: SizedBox(
                width: width,
                child: Stack(
                  children: [
                    Column(children: barCells),
                    Positioned(
                      left: x(today) + _dayW / 2,
                      top: 0,
                      bottom: 0,
                      child: Container(width: 2, color: Colors.red),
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
}

/// A4横のPDF。1ページに入らない分は、見出しをつけて次のページへ続ける。
Future<Uint8List> buildSchedulePdf(
  List<ScheduleRow> rows, {
  required pw.Font regular,
  required pw.Font bold,
  required String madeOn,
  required String condition,
}) async {
  final doc = pw.Document();
  final head = pw.TextStyle(font: bold, fontSize: 10, color: PdfColors.white);
  pw.Widget cell(String text, {pw.TextStyle? style, pw.Alignment? align}) =>
      pw.Container(
        alignment: align ?? pw.Alignment.centerLeft,
        padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5),
        child: pw.Text(text, style: style),
      );
  final body = pw.TextStyle(font: regular, fontSize: 11);
  final strong = pw.TextStyle(font: bold, fontSize: 11);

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
        pw.Table(
          border: const pw.TableBorder(
            horizontalInside: pw.BorderSide(
              color: PdfColors.grey400,
              width: 0.5,
            ),
            bottom: pw.BorderSide(color: PdfColors.grey400, width: 0.5),
          ),
          columnWidths: const {
            0: pw.FixedColumnWidth(80),
            1: pw.FixedColumnWidth(70),
            2: pw.FlexColumnWidth(),
            3: pw.FixedColumnWidth(150),
            4: pw.FixedColumnWidth(80),
            5: pw.FixedColumnWidth(60),
          },
          children: [
            pw.TableRow(
              repeat: true,
              decoration: const pw.BoxDecoration(color: PdfColors.purple700),
              children: [
                cell('種類', style: head),
                cell('商品コード', style: head),
                cell('商品名', style: head),
                cell('受付期間（希望を受ける期間）', style: head),
                cell('届く予定', style: head),
                cell('いま', style: head),
              ],
            ),
            for (final (i, r) in rows.indexed)
              pw.TableRow(
                decoration: pw.BoxDecoration(
                  color: i.isOdd ? PdfColors.grey100 : PdfColors.white,
                ),
                children: [
                  cell(_kGroupLabels[r.group] ?? r.group, style: body),
                  cell(r.code, style: body),
                  cell(r.name, style: strong),
                  cell('${_fmtMdW(r.start)} 〜 ${_fmtMdW(r.end)}', style: body),
                  cell(_fmtMdW(r.arrival), style: strong),
                  cell(
                    _kScheduleStates[r.state]!,
                    style: pw.TextStyle(
                      font: bold,
                      fontSize: 11,
                      color: switch (r.state) {
                        0 => PdfColors.green800,
                        1 => PdfColors.blue800,
                        _ => PdfColors.grey700,
                      },
                    ),
                  ),
                ],
              ),
          ],
        ),
      ],
    ),
  );
  return doc.save();
}
