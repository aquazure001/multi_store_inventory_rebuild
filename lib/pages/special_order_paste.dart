part of '../main.dart';

// ─────────────────────────────────────────────
// 特別発注・新商品発注: 貼り付けて一括登録
// リスタートAIの「在庫管理へ渡す商品をコピー」の行(タブ区切り)を貼り付けて登録する。
// 形式: 種別 / 品番 / 商品名 / 税抜価格 / 発注開始 / 発注終了 / 到着日
// 登録は手入力(_addItem)と同じ項目・同じマスタ追加で行う。
// ─────────────────────────────────────────────

/// 貼り付け1行の解析結果。status: new / duplicate / error
class SpecialOrderPasteRow {
  const SpecialOrderPasteRow({
    required this.lineNo,
    required this.status,
    required this.message,
    this.item,
  });

  final int lineNo;
  final String status;
  final String message;
  final SpecialOrderItem? item;
}

String normalizeSpecialOrderCode(String s) => normalizeMasterCode(s);

DateTime? _parsePasteDate(String value) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value.trim());
  if (match == null) return null;
  final y = int.parse(match.group(1)!);
  final m = int.parse(match.group(2)!);
  final d = int.parse(match.group(3)!);
  final date = DateTime(y, m, d);
  return date.year == y && date.month == m && date.day == d ? date : null;
}

/// 貼り付けた文章を行ごとに解析する。既存項目(同じ品番・同じ発注開始日)と、
/// 貼り付け内の同じ行は「登録済み」として登録しない。
List<SpecialOrderPasteRow> parseSpecialOrderPaste(
  String text,
  List<SpecialOrderItem> existing, {
  required String Function() newId,
  required DateTime now,
}) {
  String dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  final seen = <String>{
    for (final item in existing)
      '${normalizeSpecialOrderCode(item.code)}|${dateKey(item.salesStart)}',
  };
  final rows = <SpecialOrderPasteRow>[];
  final lines = text.split(RegExp(r'\r?\n'));
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.trim().isEmpty) continue;
    final lineNo = i + 1;
    SpecialOrderPasteRow fail(String message) =>
        SpecialOrderPasteRow(lineNo: lineNo, status: 'error', message: message);
    final cells = (line.contains('\t') ? line.split('\t') : line.split(','))
        .map((c) => c.trim())
        .toList();
    if (cells.length < 7) {
      rows.add(fail('列が足りません（種別・品番・商品名・税抜価格・発注開始・発注終了・到着日の7列）。'));
      continue;
    }
    final type = cells[0];
    if (type != '特別発注' && type != '新規発注' && type != _kTypeHomeCare) {
      rows.add(fail('種別は「ホームケアセット」「新規発注」「特別発注」のどれかにしてください。'));
      continue;
    }
    final code = cells[1].normalize();
    final name = cells[2];
    if (code.isEmpty || name.isEmpty) {
      rows.add(fail('品番と商品名は必須です。'));
      continue;
    }
    final priceText = cells[3].replaceAll(RegExp(r'[,円¥￥\s]'), '');
    final price = priceText.isEmpty ? 0 : int.tryParse(priceText);
    if (price == null || price < 0) {
      rows.add(fail('税抜価格は数字にしてください。'));
      continue;
    }
    final start = _parsePasteDate(cells[4]);
    final end = _parsePasteDate(cells[5]);
    final arrival = _parsePasteDate(cells[6]);
    if (start == null || end == null || arrival == null) {
      rows.add(fail('日付は2027-01-05の形で、発注開始・発注終了・到着日の3つが必要です。'));
      continue;
    }
    if (start.isAfter(end)) {
      rows.add(fail('発注終了が発注開始より前です。年の書き間違いかもしれません。'));
      continue;
    }
    final key = '${normalizeSpecialOrderCode(code)}|${dateKey(start)}';
    if (!seen.add(key)) {
      rows.add(
        SpecialOrderPasteRow(
          lineNo: lineNo,
          status: 'duplicate',
          message: '同じ品番・発注開始日が登録済みです。',
        ),
      );
      continue;
    }
    rows.add(
      SpecialOrderPasteRow(
        lineNo: lineNo,
        status: 'new',
        message: '',
        item: SpecialOrderItem(
          id: newId(),
          type: type,
          name: name,
          code: code,
          salesStart: start,
          salesEnd: end,
          arrival: arrival,
          createdAt: now,
          taxExcludedPrice: price,
        ),
      ),
    );
  }
  return rows;
}

extension on String {
  String normalize() => String.fromCharCodes(
    runes.map((r) {
      if (r >= 0xFF01 && r <= 0xFF5E) return r - 0xFEE0;
      if (r == 0x3000) return 0x20;
      return r;
    }),
  ).trim();
}

class _SpecialOrderPasteDialog extends StatefulWidget {
  const _SpecialOrderPasteDialog({
    required this.existing,
    this.initialText = '',
  });

  final List<SpecialOrderItem> existing;
  final String initialText;

  @override
  State<_SpecialOrderPasteDialog> createState() =>
      _SpecialOrderPasteDialogState();
}

class _SpecialOrderPasteDialogState extends State<_SpecialOrderPasteDialog> {
  late final _ctrl = TextEditingController(text: widget.initialText);
  List<SpecialOrderPasteRow> _rows = [];

  @override
  void initState() {
    super.initState();
    if (widget.initialText.isNotEmpty) _check();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _check() {
    setState(() {
      _rows = parseSpecialOrderPaste(
        _ctrl.text,
        widget.existing,
        newId: () => FirebaseFirestore.instance.collection('_').doc().id,
        now: DateTime.now(),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final newItems = [
      for (final row in _rows)
        if (row.status == 'new' && row.item != null) row.item!,
    ];
    return AlertDialog(
      title: const Text('貼り付けて一括登録'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'リスタートAIの「在庫管理へ渡す商品をコピー」で取得した行を貼り付けてください。'
                '（種別・品番・商品名・税抜価格・発注開始・発注終了・到着日）',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _ctrl,
                minLines: 5,
                maxLines: 10,
                decoration: const InputDecoration(border: OutlineInputBorder()),
                onChanged: (_) => _check(),
              ),
              const SizedBox(height: 8),
              for (final row in _rows)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    row.status == 'new'
                        ? '${row.lineNo}行目: 登録 ${row.item!.type} ${row.item!.code} ${row.item!.name} '
                              '${row.item!.taxExcludedPrice}円 '
                              '${row.item!.salesStart.month}/${row.item!.salesStart.day}'
                              '〜${row.item!.salesEnd.month}/${row.item!.salesEnd.day}'
                              ' 到着${row.item!.arrival.month}/${row.item!.arrival.day}'
                        : '${row.lineNo}行目: ${row.status == 'duplicate' ? '登録済み' : '要修正'} ${row.message}',
                    style: TextStyle(
                      fontSize: 12,
                      color: row.status == 'new'
                          ? Colors.green.shade800
                          : (row.status == 'duplicate'
                                ? Colors.grey.shade700
                                : Colors.red.shade700),
                    ),
                  ),
                ),
              if (newItems.isNotEmpty)
                const Text(
                  '登録すると、商品マスタ・テスターマスタにも未登録の品番が追加されます。',
                  style: TextStyle(fontSize: 11),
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
          onPressed: newItems.isEmpty
              ? null
              : () => Navigator.of(
                  context,
                ).pop((text: _ctrl.text, items: newItems)),
          child: Text('${newItems.length}件を登録'),
        ),
      ],
    );
  }
}
