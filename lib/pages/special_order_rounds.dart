part of '../main.dart';

// ─────────────────────────────────────────────
// 特別発注・新商品発注: 「回」（受付期間と届く日の組）の共通部品
//   顧客リスト・発注期間・発注スケジュールの3画面で、同じ呼び名・同じ色を使う。
//   回の呼び名は届く日基準（例: 1月15日着の回）。表示だけで、保存や計算は変えない。
// ─────────────────────────────────────────────

/// 回の状態。受付中 → 次回 → 届き待ち → 未渡しあり → 終了 の順。
/// 届く日を過ぎても未渡しが残る回は「未渡しあり」。「終了」は未渡しが0の回だけ。
enum RoundState { open, upcoming, waiting, unhanded, done }

extension RoundStateView on RoundState {
  String get label => switch (this) {
    RoundState.open => '受付中',
    RoundState.upcoming => '次回',
    RoundState.waiting => '届き待ち',
    RoundState.unhanded => '未渡しあり',
    RoundState.done => '終了',
  };

  Color get color => switch (this) {
    RoundState.open => Colors.green.shade700,
    RoundState.upcoming => Colors.blue.shade700,
    RoundState.waiting => Colors.orange.shade800,
    RoundState.unhanded => Colors.red.shade700,
    RoundState.done => Colors.grey.shade600,
  };
}

const List<String> _kWeekdayNames = ['月', '火', '水', '木', '金', '土', '日'];

String _fmtMdW(DateTime d) =>
    '${d.month}/${d.day}(${_kWeekdayNames[d.weekday - 1]})';

/// 回の呼び名。届く日で呼ぶ。
String roundNameOf(DateTime arrival) => '${arrival.month}月${arrival.day}日着の回';

RoundState roundStateOf({
  required DateTime start,
  required DateTime end,
  required DateTime arrival,
  required DateTime today,
  bool hasUndelivered = false,
}) {
  if (today.isBefore(start)) return RoundState.upcoming;
  if (!today.isAfter(end)) return RoundState.open;
  if (!today.isAfter(arrival)) return RoundState.waiting;
  return hasUndelivered ? RoundState.unhanded : RoundState.done;
}

/// 未渡しの希望（落選・渡し済み以外）が残っている期間の id。
Set<String> itemIdsWithUndelivered(SpecialOrderData data) => {
  for (final o in data.orders)
    if (!o.isLost && !o.delivered && o.qty > 0) data.periodIdOf(o),
};

/// 受付期間と届く日が同じ商品の集まり。
class OrderRound {
  OrderRound({
    required this.start,
    required this.end,
    required this.arrival,
    required this.state,
    required this.items,
  });

  final DateTime start;
  final DateTime end;
  final DateTime arrival;
  final RoundState state;
  final List<SpecialOrderItem> items;

  String get key => roundKeyOf(start, end, arrival);
  String get name => roundNameOf(arrival);

  Set<String> get itemIds => {for (final i in items) i.id};

  /// 「あと○日」。終了した回は空。
  String daysText(DateTime today) {
    int diff(DateTime d) => d.difference(today).inDays;
    switch (state) {
      case RoundState.open:
        final d = diff(end);
        return d <= 0 ? '締切は今日' : '締切まであと$d日';
      case RoundState.upcoming:
        return '受付開始まであと${diff(start)}日';
      case RoundState.waiting:
        final d = diff(arrival);
        return d <= 0 ? '今日届く予定' : '届くまであと$d日';
      case RoundState.unhanded:
        return '届く日から${-diff(arrival)}日たちました';
      case RoundState.done:
        return '';
    }
  }
}

String roundKeyOf(DateTime start, DateTime end, DateTime arrival) =>
    '${calendarDate(start).toIso8601String()}|'
    '${calendarDate(end).toIso8601String()}|'
    '${calendarDate(arrival).toIso8601String()}';

/// 全商品の期間を、受付期間と届く日が同じものどうしでまとめる。
List<OrderRound> buildRounds(SpecialOrderData data, DateTime today) {
  final map = <String, OrderRound>{};
  final pending = itemIdsWithUndelivered(data);
  for (final item in data.items) {
    final start = calendarDate(item.salesStart);
    final end = calendarDate(item.salesEnd);
    final arrival = calendarDate(item.arrival);
    final key = roundKeyOf(start, end, arrival);
    map
        .putIfAbsent(
          key,
          () => OrderRound(
            start: start,
            end: end,
            arrival: arrival,
            state: roundStateOf(
              start: start,
              end: end,
              arrival: arrival,
              today: today,
            ),
            items: [],
          ),
        )
        .items
        .add(item);
  }
  // 届く日を過ぎても未渡しが残る回は、終了ではなく「未渡しあり」にする。
  return [
    for (final r in map.values)
      if (r.state == RoundState.done && r.itemIds.any(pending.contains))
        OrderRound(
          start: r.start,
          end: r.end,
          arrival: r.arrival,
          state: RoundState.unhanded,
          items: r.items,
        )
      else
        r,
  ];
}

/// 状態ごとの並び。受付中は締切の近い順、次回は始まりの早い順、
/// 届き待ちは届く日の早い順、終了は新しい順。
List<OrderRound> roundsInState(List<OrderRound> rounds, RoundState state) {
  final list = [
    for (final r in rounds)
      if (r.state == state) r,
  ];
  list.sort(switch (state) {
    RoundState.open => (a, b) => a.end.compareTo(b.end),
    RoundState.upcoming => (a, b) => a.start.compareTo(b.start),
    RoundState.waiting => (a, b) => a.arrival.compareTo(b.arrival),
    RoundState.unhanded => (a, b) => a.arrival.compareTo(b.arrival),
    RoundState.done => (a, b) => b.arrival.compareTo(a.arrival),
  });
  return list;
}

/// 初めに開く状態。受付中、なければ次回、なければ届き待ち、なければ終了。
RoundState defaultRoundState(Iterable<OrderRound> rounds) {
  for (final s in RoundState.values) {
    if (rounds.any((r) => r.state == s)) return s;
  }
  return RoundState.open;
}

/// 回に入る顧客の希望。回が特定できないものは含まない。
List<CustomerOrder> ordersInRound(
  SpecialOrderData data,
  OrderRound round,
  Iterable<CustomerOrder> orders,
) {
  final ids = round.itemIds;
  return [
    for (final o in orders)
      if (ids.contains(data.periodIdOf(o))) o,
  ];
}

/// 回に入らない（期間が登録されていない）希望。
List<CustomerOrder> ordersWithoutRound(
  SpecialOrderData data,
  Iterable<CustomerOrder> orders,
) => [
  for (final o in orders)
    if (!data.items.any((i) => i.id == data.periodIdOf(o))) o,
];

// ─────────────────────────────────────────────
// 「届き待ち」「未渡しあり」から、対象のお客様へ移る
// ─────────────────────────────────────────────

/// タップでお客様へ移れる状態。
bool roundHasPendingLink(RoundState s) =>
    s == RoundState.waiting || s == RoundState.unhanded;

/// 見てよいお店の希望か。管理者は全店、ほかは閲覧できるお店だけ。
bool canSeeOrderStore(List<LegacyStore> stores, CustomerOrder o) =>
    AppSession.isAdmin ||
    AppSession.isSuperAdmin ||
    stores.any((s) => s.id == o.storeId);

/// 同じお客様を見分ける印（お店＋お客様コード）。
String customerKeyOf(CustomerOrder o) =>
    '${o.storeId}|${o.customerCode.isEmpty ? o.customerName : o.customerCode}';

/// まだ渡していない希望（落選は除く）。見えないお店の分は入れない。
/// [itemIds] で期間、[productKey] で商品を絞る。
List<CustomerOrder> pendingOrders(
  SpecialOrderData data,
  List<LegacyStore> stores, {
  Set<String>? itemIds,
  String? productKey,
}) => [
  for (final o in data.orders)
    if (!o.isLost &&
        !o.delivered &&
        o.qty > 0 &&
        canSeeOrderStore(stores, o) &&
        (itemIds == null || itemIds.contains(data.periodIdOf(o))) &&
        (productKey == null || o.productKey == productKey))
      o,
];

int pendingCustomerCount(Iterable<CustomerOrder> orders) =>
    orders.map(customerKeyOf).toSet().length;

/// 顧客リストで、お客様のカードへ移る依頼。
class CustomerFocus {
  CustomerFocus({required this.ids, required this.nonce, this.reopen});

  final List<String> ids;
  final int nonce;

  /// 一覧から選んで移ったときだけ。一覧を開き直す。
  final void Function(BuildContext context)? reopen;
  bool handled = false;
}

typedef FocusOrdersCallback =
    void Function(
      List<CustomerOrder> orders,
      void Function(BuildContext context)? reopen,
    );

/// 対象のお客様へ移る。0名: 知らせる／1名: そのカードへ／2名以上: 一覧から選ぶ。
Future<void> openPendingOrders(
  BuildContext context, {
  required List<CustomerOrder> orders,
  required List<LegacyStore> stores,
  required FocusOrdersCallback onFocus,
}) async {
  if (orders.isEmpty) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('対象のお客様はいません')));
    return;
  }
  if (pendingCustomerCount(orders) == 1) {
    onFocus(orders, null);
    return;
  }
  String storeName(String id) =>
      stores.where((s) => s.id == id).firstOrNull?.name ?? id;
  final picked = await showModalBottomSheet<CustomerOrder>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(
                'まだ渡していないお客様　${pendingCustomerCount(orders)}名',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('選ぶと、そのお客様のカードへ移ります。'),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final o in orders)
                    ListTile(
                      key: ValueKey('pending-${o.id}'),
                      title: Text(
                        o.customerName.isEmpty
                            ? o.customerCode
                            : o.customerName,
                      ),
                      subtitle: Text(
                        '${storeName(o.storeId)}　${o.itemName}　残り${o.qty}個',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.of(ctx).pop(o),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
  if (picked == null) return;
  onFocus([picked], (ctx) {
    openPendingOrders(ctx, orders: orders, stores: stores, onFocus: onFocus);
  });
}

/// 「＞」の付いた、タップできる案内。
class PendingLink extends StatelessWidget {
  const PendingLink({
    super.key,
    required this.label,
    required this.onTap,
    this.color,
  });

  final String label;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Colors.red.shade700;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: c,
                decoration: TextDecoration.underline,
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: c),
          ],
        ),
      ),
    );
  }
}

class RoundMetrics {
  const RoundMetrics({
    required this.wish,
    required this.undelivered,
    this.required,
  });

  final int wish;
  final int undelivered;

  /// 要発注の数。統括管理者にだけ出すので、それ以外では null。
  final int? required;
}

/// 回ごとの数。要発注は、その商品がいま発注する先の回（受付中の回、なければ次回）に数える。
RoundMetrics roundMetrics(
  SpecialOrderData data,
  OrderRound round,
  DateTime today, {
  required bool withRequired,
}) {
  final orders = ordersInRound(data, round, data.orders);
  var wish = 0;
  var undelivered = 0;
  for (final o in orders) {
    if (o.isLost) continue;
    wish += o.qty;
    if (!o.delivered) undelivered += o.qty;
  }
  int? required;
  if (withRequired) {
    var sum = 0;
    for (final key in {for (final i in round.items) _productKeyOf(i)}) {
      final periods = data.periodsOf(key);
      final target = activePeriod(periods, today) ?? nextPeriod(periods, today);
      // 受付中も次回もない商品は、最後の回に数える（要発注をどの帯にも出さないことがないように）。
      final targetId = target?.id ?? data.products[key]!.last.id;
      if (round.itemIds.contains(targetId)) {
        sum += data.demandOf(key).required;
      }
    }
    required = sum;
  }
  return RoundMetrics(wish: wish, undelivered: undelivered, required: required);
}

/// 状態を色と文字の両方で示す札。
class RoundStateBadge extends StatelessWidget {
  const RoundStateBadge(this.state, {super.key});

  final RoundState state;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: state.color,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        state.label,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

/// 「受付中｜次回｜届き待ち｜終了」の切り替え。件数つき。
class RoundStateTabs extends StatelessWidget {
  const RoundStateTabs({
    super.key,
    required this.selected,
    required this.counts,
    required this.onSelected,
    this.extra,
    this.alerts = const {},
  });

  /// 要発注のある回がある状態に、赤い丸を付ける。
  final Map<RoundState, int> alerts;

  final String selected;
  final Map<RoundState, int> counts;
  final ValueChanged<String> onSelected;

  /// 「回の指定なし」の件数。0 なら札を出さない。
  final int? extra;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final s in RoundState.values)
          ChoiceChip(
            key: ValueKey('round-tab-${s.name}'),
            label: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${s.label} ${counts[s] ?? 0}'),
                if ((alerts[s] ?? 0) > 0) ...[
                  const SizedBox(width: 6),
                  Badge(
                    label: Text('${alerts[s]}'),
                    backgroundColor: Colors.red,
                  ),
                ],
              ],
            ),
            selected: selected == s.name,
            selectedColor: s.color.withValues(alpha: 0.2),
            onSelected: (_) => onSelected(s.name),
          ),
        if (extra != null && extra! > 0)
          ChoiceChip(
            key: const ValueKey('round-tab-none'),
            label: Text('回の指定なし $extra'),
            selected: selected == 'none',
            onSelected: (_) => onSelected('none'),
          ),
      ],
    );
  }
}

/// 回の帯の見出し。状態／受付期間／届く日／あと○日／数。
class RoundBandHeader extends StatelessWidget {
  const RoundBandHeader({
    super.key,
    required this.round,
    required this.today,
    required this.metrics,
    this.onPending,
    this.pendingCount = 0,
    this.emphasize = false,
  });

  final OrderRound round;
  final DateTime today;
  final RoundMetrics metrics;

  /// 届き待ち・未渡しありの回で、対象のお客様へ移る。
  final VoidCallback? onPending;
  final int pendingCount;

  /// 未渡しのある回として目立たせるとき。状態に関係なく移動の案内を出す。
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final grey = round.state == RoundState.done;
    final color = grey ? Colors.grey.shade600 : Colors.black87;
    final days = round.daysText(today);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            RoundStateBadge(round.state),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                round.name,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                  color: color,
                ),
              ),
            ),
            if (days.isNotEmpty)
              Text(
                days,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: round.state.color,
                ),
              ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          '受付 ${_fmtMdW(round.start)}〜${_fmtMdW(round.end)}　'
          '届く ${_fmtMdW(round.arrival)}',
          style: TextStyle(fontSize: 12, color: color),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 10,
          children: [
            _metric('希望', metrics.wish, color),
            _metric('未渡し', metrics.undelivered, color),
            if (metrics.required != null)
              _metric(
                '要発注',
                metrics.required!,
                metrics.required! > 0 ? Colors.red.shade700 : color,
                bold: metrics.required! > 0,
              ),
            if (onPending != null &&
                pendingCount > 0 &&
                (roundHasPendingLink(round.state) || emphasize))
              PendingLink(
                label: '未渡しのお客様 $pendingCount名',
                onTap: onPending!,
                color: round.state.color,
              ),
          ],
        ),
      ],
    );
  }

  Widget _metric(String label, int value, Color color, {bool bold = false}) =>
      Text(
        '$label $value個',
        style: TextStyle(
          fontSize: 13,
          color: color,
          fontWeight: bold ? FontWeight.bold : FontWeight.normal,
        ),
      );
}

/// 回の帯。終了した回はグレーで、初めは閉じておく。
class RoundBand extends StatelessWidget {
  const RoundBand({
    super.key,
    required this.round,
    required this.today,
    required this.metrics,
    required this.children,
    this.onPending,
    this.pendingCount = 0,
    this.expandNonce = 0,
    this.emphasize = false,
  });

  final OrderRound round;
  final DateTime today;
  final RoundMetrics metrics;
  final List<Widget> children;
  final VoidCallback? onPending;
  final int pendingCount;

  /// 未渡しのお客様がいる回を、赤い枠と薄い赤の背景で目立たせる。
  final bool emphasize;

  /// 0 より大きいと、閉じていても開いた状態で作り直す（お客様へ移るとき）。
  final int expandNonce;

  @override
  Widget build(BuildContext context) {
    final done = round.state == RoundState.done;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      color: emphasize
          ? Colors.red.shade50
          : (done ? Colors.grey.shade100 : Colors.white),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: emphasize
            ? BorderSide(color: Colors.red.shade600, width: 2)
            : BorderSide(color: round.state.color.withValues(alpha: 0.5)),
      ),
      child: ExpansionTile(
        // PageStorageKey にすると、中の入力欄のスクロール復元と衝突するので使わない。
        key: ValueKey('round_${round.key}_$expandNonce'),
        initiallyExpanded: !done || expandNonce > 0,
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 12),
        childrenPadding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        title: RoundBandHeader(
          round: round,
          today: today,
          metrics: metrics,
          onPending: onPending,
          pendingCount: pendingCount,
          emphasize: emphasize,
        ),
        children: children,
      ),
    );
  }
}
