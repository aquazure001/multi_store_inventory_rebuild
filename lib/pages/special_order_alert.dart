part of '../main.dart';

// ─────────────────────────────────────────────
// 発注通知（統括管理者のみ・アプリ内のみ）
//
// 送信はしない。発注期間・希望・在庫・届き待ちから、表示のたびに計算する。
// 判定するのは、トップページを表示したとき、アプリに戻ったとき、
// 発注データが更新されたとき。
// ─────────────────────────────────────────────

/// トップページの上部に置く。通知の判定と、全画面表示の管理もここで行う。
class SpecialOrderAlertHost extends StatefulWidget {
  const SpecialOrderAlertHost({super.key});

  @override
  State<SpecialOrderAlertHost> createState() => _SpecialOrderAlertHostState();
}

class _SpecialOrderAlertHostState extends State<SpecialOrderAlertHost>
    with WidgetsBindingObserver, RouteAware {
  StreamSubscription<SpecialOrderData>? _subscription;
  SpecialOrderData? _data;
  final _open = ValueNotifier<List<OrderAlert>>(const []);
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // 統括管理者以外は、取得も表示もしない。
    if (!AppSession.isSuperAdmin || !AppSession.hasOrg) return;
    WidgetsBinding.instance.addObserver(this);
    _subscription = _watchSpecialOrders(allStores: true).listen((data) {
      if (!mounted) return;
      setState(() => _data = data);
      _open.value = fullScreenAlerts(data.alerts(DateTime.now()));
      _scheduleCheck();
    }, onError: (Object e) => debugPrint('発注通知の読み込みに失敗: $e'));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null) appRouteObserver.subscribe(this, route);
  }

  @override
  void didPopNext() => _scheduleCheck();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    setState(() {});
    _scheduleCheck();
  }

  @override
  void dispose() {
    appRouteObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    _subscription?.cancel();
    _open.dispose();
    super.dispose();
  }

  void _scheduleCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
    WidgetsBinding.instance.scheduleFrame();
  }

  String _prefsKey(OrderAlert a) =>
      'specialOrderSnooze_${AppSession.orgId}_${a.snoozeKey}';

  Future<void> _check() async {
    // ダイアログは1つだけ。ほかの画面（発注画面を含む）にいる間は出さない。
    if (_busy || !mounted || _data == null) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _busy = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final now = DateTime.now();
      final alerts = fullScreenAlerts(_data!.alerts(now));
      final due = alerts.any(
        (a) => shouldShowAlert(
          a,
          AlertSnooze.decode(prefs.getString(_prefsKey(a))),
          now,
        ),
      );
      if (!due) return;
      _open.value = alerts;
      final choice = await showDialog<SpecialOrderAlertChoice>(
        context: context,
        barrierDismissible: false,
        builder: (_) => SpecialOrderAlertDialog(alerts: _open),
      );
      if (choice == null || !mounted) return;
      final snooze = choice.snooze;
      if (snooze != null) {
        final until = snoozeUntil(snooze, DateTime.now());
        for (final a in _open.value) {
          await prefs.setString(
            _prefsKey(a),
            AlertSnooze(
              until: until,
              required: a.required,
              kind: a.kind,
            ).encode(),
          );
        }
      } else if (choice.productKey != null) {
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) =>
                SpecialOrderPage(focusProductKey: choice.productKey),
          ),
        );
      }
    } finally {
      _busy = false;
      // 発注画面から戻った直後は didPopNext が先に呼ばれるので、ここで判定し直す。
      if (mounted &&
          _data != null &&
          ModalRoute.of(context)?.isCurrent == true) {
        final prefs = await SharedPreferences.getInstance();
        final now = DateTime.now();
        if (fullScreenAlerts(_data!.alerts(now)).any(
          (a) => shouldShowAlert(
            a,
            AlertSnooze.decode(prefs.getString(_prefsKey(a))),
            now,
          ),
        )) {
          _scheduleCheck();
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    if (data == null) return const SizedBox.shrink();
    return SpecialOrderAlertBanner(
      alerts: data.alerts(DateTime.now()),
      onTap: (productKey) => Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SpecialOrderPage(focusProductKey: productKey),
        ),
      ),
    );
  }
}

/// 全画面を出さない通知（期間外の注文・期間の未登録）。
class SpecialOrderAlertBanner extends StatelessWidget {
  const SpecialOrderAlertBanner({
    super.key,
    required this.alerts,
    required this.onTap,
  });

  final List<OrderAlert> alerts;
  final void Function(String productKey) onTap;

  @override
  Widget build(BuildContext context) {
    final shown = alerts.where((a) => !a.isFullScreen).toList();
    if (shown.isEmpty) return const SizedBox.shrink();
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 96),
      child: Material(
        color: Colors.orange.shade50,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 4),
          children: [
            for (final a in shown)
              InkWell(
                onTap: () => onTap(a.productKey),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: Text(
                    a.kind == OrderAlertKind.waiting
                        ? '${a.name}：${a.required}個あります。'
                              '${a.period!.start.month}/${a.period!.start.day}'
                              'から発注できます'
                        : '${a.name}：発注期間を登録してください（${a.required}個）',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.orange.shade900,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 全画面通知で選んだ操作。どちらか一方が入る。
class SpecialOrderAlertChoice {
  const SpecialOrderAlertChoice({this.snooze, this.productKey});

  final SnoozeKind? snooze;
  final String? productKey;
}

/// TANOMU の「重要依頼」と同じ見た目の全画面通知。
/// 必要数がなくなると自動で閉じる。
class SpecialOrderAlertDialog extends StatefulWidget {
  const SpecialOrderAlertDialog({super.key, required this.alerts});

  final ValueListenable<List<OrderAlert>> alerts;

  @override
  State<SpecialOrderAlertDialog> createState() =>
      _SpecialOrderAlertDialogState();
}

class _SpecialOrderAlertDialogState extends State<SpecialOrderAlertDialog> {
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    widget.alerts.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.alerts.removeListener(_onChanged);
    super.dispose();
  }

  void _close(SpecialOrderAlertChoice? choice) {
    if (_closed || !mounted) return;
    _closed = true;
    final route = ModalRoute.of(context)!;
    final navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop(choice);
    } else {
      navigator.removeRoute(route);
    }
  }

  void _onChanged() {
    if (widget.alerts.value.isEmpty) {
      _close(null);
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final alerts = widget.alerts.value;
    final snoozes = allowedSnoozes(alerts);
    return PopScope(
      canPop: false,
      child: Material(
        color: const Color(0xFFFFF7FF),
        child: SafeArea(
          child: Column(
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
                decoration: BoxDecoration(
                  color: Colors.red.shade700,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.18),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.priority_high_rounded,
                      color: Colors.white,
                      size: 34,
                    ),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '重要：発注してください',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                          height: 1.25,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
                  children: [
                    for (final a in alerts)
                      Card(
                        color: Colors.white,
                        margin: const EdgeInsets.only(bottom: 12),
                        clipBehavior: Clip.antiAlias,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(color: Colors.red.shade100),
                        ),
                        child: ListTile(
                          onTap: () => _close(
                            SpecialOrderAlertChoice(productKey: a.productKey),
                          ),
                          title: Text(
                            a.name,
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          subtitle: Text(
                            'コード: ${a.code}\n'
                            '不足 ${a.required} 個　必要 ${a.lots} ロット\n'
                            '締切 ${a.period!.end.month}/${a.period!.end.day}'
                            '${a.kind == OrderAlertKind.lastDay ? '（本日）' : ''}',
                          ),
                        ),
                      ),
                    Text(
                      '「発注した」を保存して不足がなくなるまで、'
                      'トップページを開くたびにこの画面が表示されます',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
                color: Colors.white,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FilledButton(
                      onPressed: alerts.isEmpty
                          ? null
                          : () => _close(
                              SpecialOrderAlertChoice(
                                productKey: alerts.first.productKey,
                              ),
                            ),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(54),
                        textStyle: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      child: const Text('発注画面へ'),
                    ),
                    if (snoozes.isNotEmpty)
                      Wrap(
                        alignment: WrapAlignment.center,
                        children: [
                          for (final kind in snoozes)
                            TextButton(
                              onPressed: () =>
                                  _close(SpecialOrderAlertChoice(snooze: kind)),
                              child: Text(
                                kind == SnoozeKind.oneHour ? '1時間後' : '明日の朝8時',
                              ),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
