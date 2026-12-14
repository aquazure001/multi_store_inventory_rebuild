// アプリ本体が dart:html を使うため、ブラウザでのみ実行できる。
@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:multi_store_inventory_rebuild/main.dart';

void main() {
  test('貼り付け行は新規・登録済み・要修正に分かれ、価格や日付が読み取られる', () {
    var n = 0;
    final existing = [
      SpecialOrderItem(
        id: 'a',
        type: '新規発注',
        name: '既存',
        code: '6792',
        salesStart: DateTime(2026, 12, 23),
        salesEnd: DateTime(2027, 1, 5),
        arrival: DateTime(2027, 1, 15),
        createdAt: DateTime(2026, 12, 1),
      ),
    ];
    final rows = parseSpecialOrderPaste(
      [
        '新規発注\t6733\tピュア グロスセラム CR-1\t3,000\t2026-12-23\t2027-01-05\t2027-01-15',
        '新規発注\t6792\tラメリクイド アイライナー BE\t3000\t2026-12-23\t2027-01-05\t2027-01-15',
        '新規発注\t6733\t同じ行\t3000\t2026-12-23\t2027-01-05\t2027-01-15',
        '特別発注\t6171\tパウダー\t6000\t2027-12-23\t2027-01-08\t2027-01-15',
        'その他\t1\tx\t1\t2026-12-23\t2027-01-05\t2027-01-15',
        '',
        '新規発注\t6733',
      ].join('\n'),
      existing,
      newId: () => 'id${n++}',
      now: DateTime(2026, 12, 6),
    );
    expect(rows.map((r) => r.status).toList(),
        ['new', 'duplicate', 'duplicate', 'error', 'error', 'error']);
    expect(rows.first.item!.taxExcludedPrice, 3000);
    expect(rows.first.item!.arrival, DateTime(2027, 1, 15));
    expect(rows.first.item!.id, 'id0');
  });
}
