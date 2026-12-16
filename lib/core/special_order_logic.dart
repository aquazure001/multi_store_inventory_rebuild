// 特別発注・新商品発注の計算ロジック。
// 画面にも Firestore にも依存しないので、そのままテストできる。
// 日付はすべて日本時間（JST）の暦日で判定する。
import 'dart:math';

const _jstOffset = Duration(hours: 9);

/// [instant] の日本時間での暦日（時刻なしの UTC DateTime で表す）。
DateTime jstDate(DateTime instant) {
  final j = instant.toUtc().add(_jstOffset);
  return DateTime.utc(j.year, j.month, j.day);
}

/// 'yyyy-MM-dd' などで持っている暦日を、比較用の形にそろえる。
DateTime calendarDate(DateTime d) => DateTime.utc(d.year, d.month, d.day);

/// 発注期間（商品ごとの開始日・終了日・到着予定日）。
class OrderPeriod {
  OrderPeriod({
    required this.id,
    required this.productKey,
    required DateTime start,
    required DateTime end,
    required DateTime arrival,
  }) : start = calendarDate(start),
       end = calendarDate(end),
       arrival = calendarDate(arrival);

  final String id;
  final String productKey;
  final DateTime start;
  final DateTime end;
  final DateTime arrival;

  bool contains(DateTime day) => !day.isBefore(start) && !day.isAfter(end);
}

/// [today] に受付中の期間。重なる場合は締切が近いもの。
OrderPeriod? activePeriod(Iterable<OrderPeriod> periods, DateTime today) {
  OrderPeriod? found;
  for (final p in periods) {
    if (!p.contains(today)) continue;
    if (found == null || p.end.isBefore(found.end)) found = p;
  }
  return found;
}

/// [today] より後に始まる、いちばん近い期間。
OrderPeriod? nextPeriod(Iterable<OrderPeriod> periods, DateTime today) {
  OrderPeriod? found;
  for (final p in periods) {
    if (!p.start.isAfter(today)) continue;
    if (found == null || p.start.isBefore(found.start)) found = p;
  }
  return found;
}

/// 受付日の注文が入る期間。期間外に受けた注文は次の期間に入れる。
OrderPeriod? periodForDay(Iterable<OrderPeriod> periods, DateTime day) =>
    activePeriod(periods, day) ?? nextPeriod(periods, day);

/// 1商品分の需要と供給。
class ProductDemand {
  const ProductDemand({
    required this.undelivered,
    required this.delivered,
    required this.arrivedTotal,
    required this.incoming,
    required this.lotSize,
  });

  /// 未お渡しで、不当選以外の希望数。
  final int undelivered;

  /// お渡し済みの数。
  final int delivered;

  /// 入荷済み累計。
  final int arrivedTotal;

  /// 届き待ち（発注したがまだ届いていない数）。
  final int incoming;
  final int lotSize;

  /// 手元の在庫。取り分け済みの分も含む。
  ///
  /// 取り分け済みの注文は「未お渡し」として希望数にも入っているので、
  /// ここで引かないことで二重計上を避ける。
  int get stock => max(0, arrivedTotal - delivered);

  int get required => max(0, undelivered - (stock + incoming));

  /// 画面の「在庫」。入荷分と届き待ちのうち、お客様の希望がない分。
  /// 例: 1ロット6個を発注して希望が3人なら、3個。
  int get spare => max(0, stock + incoming - undelivered);

  /// [spare] のうち、まだ届いていない分。
  int get spareIncoming => spare - max(0, stock - undelivered);

  int get requiredLots => lotsFor(required, lotSize);
}

/// 発注ロット数（切り上げ。0未満は0）。
int lotsFor(int required, int lotSize) {
  if (required <= 0) return 0;
  final size = lotSize <= 0 ? 1 : lotSize;
  return (required + size - 1) ~/ size;
}

/// 通知の段階。後ろほど締切が近い（[order] < [urgent] < [lastDay]）。
enum OrderAlertKind {
  /// 期間外の注文あり。全画面は出さず、ホーム上部に表示する。
  waiting,

  /// 次の期間が未登録。ホーム上部に表示する。
  needPeriod,

  /// 期間中で必要数あり。
  order,

  /// 締切3日前〜前日。
  urgent,

  /// 締切当日。
  lastDay,
}

class OrderAlert {
  const OrderAlert({
    required this.kind,
    required this.productKey,
    required this.code,
    required this.name,
    required this.required,
    required this.lots,
    this.period,
  });

  final OrderAlertKind kind;
  final String productKey;
  final String code;
  final String name;
  final int required;
  final int lots;

  /// 受付中の期間。[OrderAlertKind.waiting] では次の期間。
  final OrderPeriod? period;

  bool get isFullScreen => kind.index >= OrderAlertKind.order.index;

  String get snoozeKey => '${productKey}_${period?.id ?? ''}';
}

/// 必要数がなければ null。
OrderAlert? evaluateOrderAlert({
  required String productKey,
  required String code,
  required String name,
  required ProductDemand demand,
  required Iterable<OrderPeriod> periods,
  required DateTime now,
}) {
  if (demand.required <= 0) return null;
  final today = jstDate(now);
  OrderAlert alert(OrderAlertKind kind, OrderPeriod? period) => OrderAlert(
    kind: kind,
    productKey: productKey,
    code: code,
    name: name,
    required: demand.required,
    lots: demand.requiredLots,
    period: period,
  );

  final current = activePeriod(periods, today);
  if (current != null) {
    final daysLeft = current.end.difference(today).inDays;
    return alert(
      daysLeft <= 0
          ? OrderAlertKind.lastDay
          : daysLeft <= 3
          ? OrderAlertKind.urgent
          : OrderAlertKind.order,
      current,
    );
  }
  final next = nextPeriod(periods, today);
  return next == null
      ? alert(OrderAlertKind.needPeriod, null)
      : alert(OrderAlertKind.waiting, next);
}

/// 全画面に出す通知を、締切が近い順に並べる。
List<OrderAlert> fullScreenAlerts(Iterable<OrderAlert> alerts) =>
    alerts.where((a) => a.isFullScreen).toList()..sort((a, b) {
      final c = a.period!.end.compareTo(b.period!.end);
      return c != 0 ? c : a.code.compareTo(b.code);
    });

enum SnoozeKind { oneHour, tomorrowMorning }

/// 選べる延期。締切当日が1件でもあれば延期なし、3日以内があれば1時間後のみ。
List<SnoozeKind> allowedSnoozes(Iterable<OrderAlert> alerts) {
  if (alerts.any((a) => a.kind == OrderAlertKind.lastDay)) return const [];
  if (alerts.any((a) => a.kind == OrderAlertKind.urgent)) {
    return const [SnoozeKind.oneHour];
  }
  return const [SnoozeKind.oneHour, SnoozeKind.tomorrowMorning];
}

/// 再び出す時刻。1時間後、または日本時間の明日の朝8時。
DateTime snoozeUntil(SnoozeKind kind, DateTime now) {
  switch (kind) {
    case SnoozeKind.oneHour:
      return now.toUtc().add(const Duration(hours: 1));
    case SnoozeKind.tomorrowMorning:
      final today = jstDate(now);
      return DateTime.utc(
        today.year,
        today.month,
        today.day + 1,
        8,
      ).subtract(_jstOffset);
  }
}

/// 端末に保存する延期の内容。
class AlertSnooze {
  const AlertSnooze({
    required this.until,
    required this.required,
    required this.kind,
  });

  final DateTime until;
  final int required;
  final OrderAlertKind kind;

  String encode() => '${until.millisecondsSinceEpoch}|$required|${kind.name}';

  static AlertSnooze? decode(String? value) {
    final parts = (value ?? '').split('|');
    if (parts.length != 3) return null;
    final until = int.tryParse(parts[0]);
    final required = int.tryParse(parts[1]);
    final kind = OrderAlertKind.values.asNameMap()[parts[2]];
    if (until == null || required == null || kind == null) return null;
    return AlertSnooze(
      until: DateTime.fromMillisecondsSinceEpoch(until, isUtc: true),
      required: required,
      kind: kind,
    );
  }
}

/// 延期中でも、必要数が増えた場合や締切に近い段階へ進んだ場合は出す。
bool shouldShowAlert(OrderAlert alert, AlertSnooze? snooze, DateTime now) {
  if (alert.kind == OrderAlertKind.lastDay || snooze == null) return true;
  if (alert.required > snooze.required) return true;
  if (alert.kind.index > snooze.kind.index) return true;
  // 端末の時計がずれて遠い未来になっている場合は出す。
  final wait = snooze.until.difference(now.toUtc());
  return wait <= Duration.zero || wait > const Duration(days: 3);
}
