import 'package:flutter_test/flutter_test.dart';
import 'package:multi_store_inventory_rebuild/core/special_order_logic.dart';

/// 日本時間の日時。
DateTime jst(int month, int day, [int hour = 0, int minute = 0]) =>
    DateTime.utc(2027, month, day, hour - 9, minute);

OrderPeriod period(String id, DateTime start, DateTime end) => OrderPeriod(
  id: id,
  productKey: 'k',
  start: start,
  end: end,
  arrival: end.add(const Duration(days: 14)),
);

// 1月10日〜20日と、2月1日〜10日の2期間。
final periods = [
  period('p1', DateTime(2027, 1, 10), DateTime(2027, 1, 20)),
  period('p2', DateTime(2027, 2, 1), DateTime(2027, 2, 10)),
];

ProductDemand demand({
  int undelivered = 5,
  int delivered = 0,
  int arrived = 0,
  int incoming = 0,
  int lot = 4,
}) => ProductDemand(
  undelivered: undelivered,
  delivered: delivered,
  arrivedTotal: arrived,
  incoming: incoming,
  lotSize: lot,
);

OrderAlert? evaluate(DateTime now, {ProductDemand? d}) => evaluateOrderAlert(
  productKey: 'k',
  code: '1641',
  name: 'セット',
  demand: d ?? demand(),
  periods: periods,
  now: now,
);

void main() {
  test('期間の初日は日本時間の0:00から受付中', () {
    expect(evaluate(jst(1, 9, 23, 59))!.kind, OrderAlertKind.waiting);
    final alert = evaluate(jst(1, 10))!;
    expect(alert.kind, OrderAlertKind.order);
    expect(alert.period!.id, 'p1');
  });

  test('締切3日前から前日は urgent、当日は lastDay', () {
    expect(evaluate(jst(1, 16, 23, 59))!.kind, OrderAlertKind.order);
    expect(evaluate(jst(1, 17))!.kind, OrderAlertKind.urgent);
    expect(evaluate(jst(1, 19, 23, 59))!.kind, OrderAlertKind.urgent);
    expect(evaluate(jst(1, 20))!.kind, OrderAlertKind.lastDay);
    expect(evaluate(jst(1, 20, 23, 59))!.kind, OrderAlertKind.lastDay);
  });

  test('期間の間の注文は次の期間の必要数になる', () {
    final alert = evaluate(jst(1, 25))!;
    expect(alert.kind, OrderAlertKind.waiting);
    expect(alert.isFullScreen, isFalse);
    expect(alert.period!.id, 'p2');
    expect(alert.required, 5);
    expect(periodForDay(periods, jstDate(jst(1, 25)))!.id, 'p2');
    expect(periodForDay(periods, jstDate(jst(1, 15)))!.id, 'p1');
  });

  test('次の期間がなければ登録を促し、全画面は出さない', () {
    final alert = evaluate(jst(3, 1))!;
    expect(alert.kind, OrderAlertKind.needPeriod);
    expect(alert.isFullScreen, isFalse);
  });

  test('必要数は 希望 −（在庫 + 届き待ち）で、0未満は0', () {
    expect(demand(undelivered: 10, arrived: 3, incoming: 4).required, 3);
    expect(demand(undelivered: 2, arrived: 8).required, 0);
    expect(demand(undelivered: 2, arrived: 8).requiredLots, 0);
    expect(
      evaluate(jst(1, 15), d: demand(undelivered: 2, incoming: 2)),
      isNull,
    );
  });

  test('お渡し済みは在庫から引き、取り分け済みは二重に数えない', () {
    // 入荷10のうち4はお渡し済み。残り6の中に取り分け済みがあっても、
    // その希望は未お渡しの5に含まれるので、不足はない。
    expect(demand(undelivered: 5, delivered: 4, arrived: 10).stock, 6);
    expect(demand(undelivered: 5, delivered: 4, arrived: 10).required, 0);
    // 記録上お渡しが入荷を超えていても、在庫はマイナスにしない。
    expect(demand(undelivered: 5, delivered: 4, arrived: 1).required, 5);
  });

  test('在庫はお客様の希望がない分（6個発注して3人なら3個）', () {
    final ordered = demand(undelivered: 3, incoming: 6, lot: 6);
    expect(ordered.spare, 3);
    expect(ordered.spareIncoming, 3);
    final arrived = demand(undelivered: 3, arrived: 6, lot: 6);
    expect(arrived.spare, 3);
    expect(arrived.spareIncoming, 0);
    expect(demand(undelivered: 8, arrived: 6).spare, 0);
  });

  test('ロット数は切り上げ', () {
    expect(lotsFor(1, 4), 1);
    expect(lotsFor(4, 4), 1);
    expect(lotsFor(5, 4), 2);
    expect(lotsFor(0, 4), 0);
    expect(lotsFor(-3, 4), 0);
  });

  test('延期の選択肢は段階で変わる', () {
    expect(allowedSnoozes([evaluate(jst(1, 15))!]), SnoozeKind.values);
    expect(allowedSnoozes([evaluate(jst(1, 18))!]), [SnoozeKind.oneHour]);
    expect(allowedSnoozes([evaluate(jst(1, 20))!]), isEmpty);
    expect(
      allowedSnoozes([evaluate(jst(1, 15))!, evaluate(jst(1, 20))!]),
      isEmpty,
    );
  });

  test('明日の朝は日本時間の翌日8時', () {
    expect(
      snoozeUntil(SnoozeKind.tomorrowMorning, jst(1, 15, 1)),
      jst(1, 16, 8),
    );
    expect(snoozeUntil(SnoozeKind.oneHour, jst(1, 15, 1)), jst(1, 15, 2));
  });

  group('延期中の再表示', () {
    final now = jst(1, 15, 10);
    final snooze = AlertSnooze(
      until: jst(1, 16, 8),
      required: 5,
      kind: OrderAlertKind.order,
    );

    test('そのままなら出さない。時刻が来たら出す', () {
      expect(shouldShowAlert(evaluate(now)!, snooze, now), isFalse);
      expect(shouldShowAlert(evaluate(now)!, snooze, jst(1, 16, 8)), isTrue);
    });

    test('必要数が増えたら出す（減っただけなら出さない）', () {
      final more = evaluate(now, d: demand(undelivered: 6))!;
      final less = evaluate(now, d: demand(undelivered: 4))!;
      expect(shouldShowAlert(more, snooze, now), isTrue);
      expect(shouldShowAlert(less, snooze, now), isFalse);
    });

    test('締切3日前や当日に進んだら出す', () {
      final long = AlertSnooze(
        until: jst(1, 21),
        required: 5,
        kind: OrderAlertKind.order,
      );
      expect(shouldShowAlert(evaluate(jst(1, 17))!, long, jst(1, 17)), isTrue);
      expect(shouldShowAlert(evaluate(jst(1, 20))!, long, jst(1, 20)), isTrue);
    });

    test('端末への保存を読み戻せる', () {
      final decoded = AlertSnooze.decode(snooze.encode())!;
      expect(decoded.until, snooze.until);
      expect(decoded.required, 5);
      expect(decoded.kind, OrderAlertKind.order);
      expect(AlertSnooze.decode('こわれた値'), isNull);
    });
  });
}
