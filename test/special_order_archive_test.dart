// アプリ本体が dart:html を使うため、ブラウザでのみ実行できる。
@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:multi_store_inventory_rebuild/main.dart';

Map<String, dynamic> _item(String id, String end) => {
  'id': id,
  'type': '特別発注',
  'name': 'ホームケアセットC',
  'code': '1642',
  'salesStart': '2020-01-01',
  'salesEnd': end,
  'arrival': '2020-02-01',
};

void main() {
  final key = specialOrderHomeCareLotKey('1642', 'ホームケアセットC');
  Map<String, dynamic> raw(String otherEnd) => {
    'items': [_item('old', '2020-01-31'), _item('other', otherEnd)],
    'homeCareLots': {
      key: {'remaining': 10},
    },
    'homeCareLotOrders': {
      'lo1': {'lotKey': key, 'qty': 4, 'status': 'ordered'},
    },
    'homeCareCustomerOrders': {
      'c1': {'itemId': 'old', 'lotKey': key, 'qty': 3, 'delivered': true},
      'c2': {'itemId': 'old', 'lotKey': key, 'qty': 2, 'customerName': '=A1'},
      'c3': {'itemId': 'other', 'lotKey': key, 'qty': 1},
    },
  };

  test('同じコードの期間が残るときは在庫を残し、引渡し済み分を累計から引く', () {
    final plan = planSpecialOrderPurge(raw('2999-12-31'), {'old'});
    expect((plan.updates['items'] as List).length, 1);
    expect(plan.updates.containsKey('homeCareCustomerOrders.c1'), isTrue);
    expect(plan.updates.containsKey('homeCareCustomerOrders.c2'), isTrue);
    expect(plan.updates.containsKey('homeCareCustomerOrders.c3'), isFalse);
    expect(plan.updates.containsKey('homeCareLots.$key'), isFalse);
    expect(plan.updates.containsKey('homeCareLotOrders.lo1'), isFalse);
    expect(plan.updates['homeCareLots.$key.remaining'], 7);
    expect(plan.warnings.length, 2); // 未引渡し・販売中の期間
  });

  test('コードの全期間を消すときは在庫と発注も消し、発注中を警告する', () {
    final plan = planSpecialOrderPurge(raw('2020-03-01'), {'old', 'other'});
    expect(plan.updates.containsKey('homeCareLots.$key'), isTrue);
    expect(plan.updates.containsKey('homeCareLotOrders.lo1'), isTrue);
    expect(plan.updates.containsKey('homeCareCustomerOrders.c3'), isTrue);
    expect(plan.warnings.join(), contains('発注中のロット: 1 件（4 個）'));
  });

  test('CSVに対象の注文と発注が入り、数式は無効化される', () {
    final csv = buildSpecialOrderArchiveCsv(raw('2999-12-31'), {'old'}, {});
    expect(csv, contains('顧客注文'));
    expect(csv, contains('ロット発注'));
    expect(csv, contains('"\'=A1"'));
    expect('顧客注文'.allMatches(csv).length, 2);
  });

  test('残す期間内の販売終了分は削除の対象にしない', () {
    final now = DateTime(2026, 8, 31, 15);
    bool ok(DateTime end, int months) =>
        isSpecialOrderArchivable(end, months, now);
    expect(ok(DateTime(2026, 2, 28), 6), isTrue);
    expect(ok(DateTime(2026, 3, 1), 6), isFalse);
    expect(ok(DateTime(2026, 8, 30), 0), isTrue);
  });
}
