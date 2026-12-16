part of '../main.dart';

// ─────────────────────────────────────────────
// 店舗一覧ページ
// ─────────────────────────────────────────────

class StoreListPage extends StatefulWidget {
  const StoreListPage({super.key});

  @override
  State<StoreListPage> createState() => _StoreListPageState();
}

class _StoreListPageState extends State<StoreListPage> {
  List<LegacyStore> _stores = [];
  bool _loading = true;
  String? _error;
  bool _isRestricted = false;
  bool _noViewableStores = false;
  List<String> _visibleStoreNames = [];
  Timer? _adReloadTimer;
  Timer? _adRetryTimer;
  bool _adRetryScheduled = false;

  @override
  void initState() {
    super.initState();
    _loadStores();
    // 広告は画面表示を待たせず、背景で読み込む。
    unawaited(
      _reloadAds().then((ok) {
        if (!mounted) return;
        setState(() {});
        // 初回取得に失敗したときだけ、30秒後に1回だけ自動リトライする。
        if (!ok) _scheduleAdRetry();
      }),
    );
    // 10分ごとに広告を再読み込み（削除済み組織の広告を除外するため）
    _adReloadTimer = Timer.periodic(const Duration(minutes: 10), (_) async {
      final ok = await _reloadAds();
      if (mounted && ok) setState(() {});
    });
  }

  @override
  void dispose() {
    _adReloadTimer?.cancel();
    _adRetryTimer?.cancel();
    super.dispose();
  }

  // 初回の広告取得が失敗した場合の一度きりの自動リトライ。
  // 無限リトライを避けるため _adRetryScheduled で1回に制限する。
  void _scheduleAdRetry() {
    if (_adRetryScheduled) return;
    _adRetryScheduled = true;
    _adRetryTimer?.cancel();
    _adRetryTimer = Timer(const Duration(seconds: 30), () async {
      final ok = await _reloadAds();
      if (mounted && ok) setState(() {});
    });
  }

  // 広告の取得に成功したら true、例外・タイムアウトで失敗したら false を返す。
  Future<bool> _reloadAds() async {
    if (!AppSession.adViewEnabled || AppSession.orgId.isEmpty) return true;
    try {
      final fs = FirebaseFirestore.instance;
      final orgDoc = await fs
          .collection('orgs')
          .doc(AppSession.orgId)
          .get()
          .timeout(const Duration(seconds: 10));
      if (orgDoc.exists) {
        await _loadAllAdsImpl(fs, ownOrgData: orgDoc.data());
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _loadStores() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final masterDataFuture = _loadMasterData();
      final billingVisibilityFuture = _loadBillingVisibility();
      final masterData = await masterDataFuture;
      final billingVisibility = await billingVisibilityFuture;
      final allStores = masterData.stores.map((s) {
        final v = billingVisibility[s.id];
        return s.copyWithBillingVisibility(
          hidden: v?['hidden'] == true,
          superAdminAcknowledged: v?['superAdminAcknowledged'] == true,
        );
      }).toList();
      final allStoreIds = allStores.map((s) => s.id).toList();
      final viewableIds = AppSession.operationalStoreIds(allStoreIds).toSet();
      final visibleStores = allStores
          .where((s) => viewableIds.contains(s.id))
          .toList();
      setState(() {
        _stores = visibleStores;
        _isRestricted = visibleStores.length < allStores.length;
        _noViewableStores = visibleStores.isEmpty;
        _visibleStoreNames = visibleStores.map((s) => s.name).toList();
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  // org_{orgId}__stores/billing_visibility/{storeId} を全件読み込み、
  // storeId => {hidden, superAdminAcknowledged} のマップを返す。
  // ドキュメントが存在しない店舗は非開示ではない(デフォルト)として扱う。
  Future<Map<String, Map<String, dynamic>>> _loadBillingVisibility() async {
    final snap = await AppSession.doc(
      'stores',
    ).collection('billing_visibility').get();
    return {for (final doc in snap.docs) doc.id: doc.data()};
  }

  Future<void> _showBillingHiddenInfo() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('請求情報の非開示について'),
        content: const Text(
          'オンにすると、この店舗の請求・受領・領収書情報が統括管理者からも'
          '見えなくなります。解除は、その店舗に所属するスタッフが行う必要が'
          'あります。\n\n'
          'スタッフが解除(開示)した後も、統括管理者が請求・受領管理画面で'
          '「確認して見る」操作を行うまでは、情報は表示されません。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('閉じる'),
          ),
        ],
      ),
    );
  }

  // 非開示ON→OFFはここでは行わない(店舗側スタッフの開示操作のみが解除できる、
  // 誤操作防止のための一方向設計)。呼び出し元のSwitchもbillingHiddenが
  // trueの間はonChangedをnullにして無効化している。
  Future<void> _confirmAndHideBilling(LegacyStore store) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('請求情報を非開示にしますか？'),
        content: Text(
          '${store.name} の請求・受領・領収書情報が、統括管理者からも'
          '見えなくなります。\n\n'
          'この操作は統括管理者側からは元に戻せません。解除には、'
          'その店舗に所属するスタッフによる開示操作が必要です。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('非開示にする', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _setBillingHidden(store);
  }

  Future<void> _setBillingHidden(LegacyStore store) async {
    try {
      // 再度非開示にする際は superAdminAcknowledged も false にリセットする。
      // 次回の開示時に、統括管理者側の確認操作を改めて必要にするため。
      await AppSession.doc('stores')
          .collection('billing_visibility')
          .doc(store.id)
          .set({'hidden': true, 'superAdminAcknowledged': false});
      await _loadStores();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${store.name} の請求情報を非開示にしました'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('エラー: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  // 開示(hidden: true→false)は、その店舗に所属するメンバー(storeIds)のみが
  // 行える(Firestoreルールでも同様に制限)。統括管理者側からは解除できない。
  // 開示してもsuperAdminAcknowledgedはfalseのままなので、統括管理者が
  // 「確認して見る」操作を行うまではデータは自動的には見えない。
  Future<void> _confirmAndDiscloseBilling(LegacyStore store) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('請求情報を開示しますか？'),
        content: Text(
          '${store.name} の請求・受領・領収書情報について、統括管理者に'
          '開示通知が届きます。統括管理者が内容を確認する操作を行うまでは、'
          '実際には表示されません。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('開示する'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await AppSession.doc('stores')
          .collection('billing_visibility')
          .doc(store.id)
          .update({'hidden': false, 'superAdminAcknowledged': false});
      await _loadStores();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${store.name} の請求情報を開示しました'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('エラー: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  static Future<void> _showFullScreenAd(BuildContext context) async {
    // 現場の在庫操作を止めないため、店舗移動・発注リスト表示前の
    // 強制全画面広告は表示しない。広告は画面内カードと下部バナーで表示する。
    return;
  }

  Future<void> _addStore() async {
    final orgDoc = await FirebaseFirestore.instance
        .collection('orgs')
        .doc(AppSession.orgId)
        .get();
    final maxStores = (orgDoc.data()?['maxStores'] as int?) ?? 5;
    if (_stores.length >= maxStores) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('店舗数の上限（$maxStores店舗）に達しています'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }

    final nameCtrl = TextEditingController();
    final codeCtrl = TextEditingController();
    final idCtrl = TextEditingController();
    String? dialogError;
    final storeIdPattern = RegExp(r'^[A-Za-z0-9_-]+$');

    if (!mounted) return;

    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('店舗を追加'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: '店舗名'),
                autofocus: true,
              ),
              const SizedBox(height: 8),
              TextField(
                controller: codeCtrl,
                decoration: const InputDecoration(labelText: 'コード（表示用）'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: idCtrl,
                decoration: const InputDecoration(
                  labelText: '店舗ID（半角英数字・ハイフン・アンダースコアのみ）',
                ),
                autocorrect: false,
              ),
              if (dialogError != null) ...[
                const SizedBox(height: 8),
                Text(
                  dialogError!,
                  style: const TextStyle(color: Colors.red, fontSize: 13),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('キャンセル'),
            ),
            TextButton(
              onPressed: () {
                final id = idCtrl.text.trim();
                if (id.isEmpty) {
                  setS(() => dialogError = '店舗IDを入力してください');
                  return;
                }
                if (!storeIdPattern.hasMatch(id)) {
                  setS(() => dialogError = '店舗IDは半角英数字・ハイフン・アンダースコアのみ使用できます');
                  return;
                }
                if (_stores.any((s) => s.id == id)) {
                  setS(() => dialogError = 'この店舗IDは既に使用されています');
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('追加'),
            ),
          ],
        ),
      ),
    );
    if (result != true) return;

    final name = nameCtrl.text.trim();
    final code = codeCtrl.text.trim();
    final id = idCtrl.text.trim();
    if (name.isEmpty || id.isEmpty) return;

    try {
      await AppSession.doc('stores').update({
        'items': FieldValue.arrayUnion([
          {'id': id, 'code': code, 'name': name},
        ]),
      });
      await AppSession.storeQuantityLimitsDoc.set({
        'stores': {
          id: {
            'storeId': id,
            'storeName': name,
            'products': 2000,
            'testers': 2000,
            'equipments': 2000,
          },
        },
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedAtLocal': DateTime.now().toIso8601String(),
        'updatedBy': AppSession.nickname,
        'updatedByEmail': AppSession.email,
      }, SetOptions(merge: true));
      _loadStores();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('エラー: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _changeNickname() async {
    final ctrl = TextEditingController(text: AppSession.nickname);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('ニックネームを変更'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: 'ニックネーム',
            border: OutlineInputBorder(),
          ),
          autofocus: true,
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: const Text('キャンセル'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (result == null || result.isEmpty) return;
    try {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(AppSession.uid)
          .update({'nickname': result});
      AppSession.nickname = result;
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('ニックネームを変更しました')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('エラー: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _changePassword() async {
    final currentCtrl = TextEditingController();
    final newCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? dialogError;

    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('パスワードを変更'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: currentCtrl,
                decoration: const InputDecoration(
                  labelText: '現在のパスワード',
                  border: OutlineInputBorder(),
                ),
                obscureText: true,
                autofocus: true,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: newCtrl,
                decoration: const InputDecoration(
                  labelText: '新しいパスワード（6文字以上）',
                  border: OutlineInputBorder(),
                ),
                obscureText: true,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: confirmCtrl,
                decoration: const InputDecoration(
                  labelText: '新しいパスワード（確認）',
                  border: OutlineInputBorder(),
                ),
                obscureText: true,
                onSubmitted: (_) => Navigator.pop(ctx, true),
              ),
              if (dialogError != null) ...[
                const SizedBox(height: 8),
                Text(
                  dialogError!,
                  style: const TextStyle(color: Colors.red, fontSize: 13),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('キャンセル'),
            ),
            TextButton(
              onPressed: () {
                if (newCtrl.text != confirmCtrl.text) {
                  setS(() => dialogError = '新しいパスワードが一致しません');
                  return;
                }
                if (newCtrl.text.length < 6) {
                  setS(() => dialogError = 'パスワードは6文字以上で入力してください');
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('変更'),
            ),
          ],
        ),
      ),
    );
    if (result != true) return;
    final current = currentCtrl.text;
    final newPass = newCtrl.text;
    try {
      final user = FirebaseAuth.instance.currentUser!;
      final cred = EmailAuthProvider.credential(
        email: user.email!,
        password: current,
      );
      await user.reauthenticateWithCredential(cred);
      await user.updatePassword(newPass);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('パスワードを変更しました')));
      }
    } on FirebaseAuthException catch (e) {
      if (mounted) {
        final msg =
            (e.code == 'wrong-password' || e.code == 'invalid-credential')
            ? '現在のパスワードが正しくありません'
            : 'エラー: ${e.code}';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _leaveOrg() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('組織を脱退'),
        content: const Text('この組織から脱退しますか？\n脱退後は新しい組織を作成または別の組織に参加できます。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('キャンセル'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('脱退', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(AppSession.uid)
          .update({'orgId': '', 'role': 'admin'});
      AppSession.orgId = '';
      AppSession.role = 'admin';
      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const OrgSetupPage()),
          (_) => false,
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('エラー: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  void _goToReorder() {
    Navigator.of(context)
        .push<List<LegacyStore>>(
          MaterialPageRoute(builder: (_) => const StoreReorderPage()),
        )
        .then((result) {
          if (!mounted) return;
          if (result != null && result.isNotEmpty) {
            setState(() => _stores = result);
          } else {
            _loadStores();
          }
        });
  }

  Future<void> _openFeedback(String type) async {
    final labels = {
      'feature': ('機能追加依頼', Colors.blue, Icons.add_circle_outline),
      'fix': ('修正依頼', Colors.orange, Icons.build_outlined),
      'bug': ('バグ報告', Colors.red, Icons.bug_report_outlined),
    };
    final (label, color, icon) = labels[type]!;
    final contentCtrl = TextEditingController();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 8),
            Text(label),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (type == 'feature')
                Container(
                  padding: const EdgeInsets.all(10),
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: Colors.blue.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.blue.shade200),
                  ),
                  child: const Text(
                    '機能追加は無料で受け付けておりますが、確実に対応することをお約束するものではありません。',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              Text(
                '送信者: ${AppSession.nickname.isNotEmpty ? AppSession.nickname : "（未設定）"}',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
              Text(
                'メール: ${FirebaseAuth.instance.currentUser?.email ?? ""}',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: contentCtrl,
                maxLines: 5,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: '内容',
                  hintText: type == 'bug'
                      ? 'どのような操作をしたときに、何が起きましたか？'
                      : '詳細を入力してください',
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton.icon(
            icon: const Icon(Icons.send, size: 16),
            label: const Text('メールで送信'),
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );

    contentCtrl.dispose();
    if (confirmed != true || !mounted) return;

    final nick = AppSession.nickname.isNotEmpty ? AppSession.nickname : '未設定';
    final email = FirebaseAuth.instance.currentUser?.email ?? '';
    final body = Uri.encodeComponent(
      'ニックネーム: $nick\nメールアドレス: $email\n\n--- 内容 ---\n${contentCtrl.text.trim()}',
    );
    final subject = Uri.encodeComponent('【$label】多店舗在庫管理システム');
    final uri = Uri.parse(
      'mailto:info@happy-bluebird.co.jp?subject=$subject&body=$body',
    );
    try {
      await launchUrl(uri);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'メールアプリが見つかりませんでした。info@happy-bluebird.co.jp までご連絡ください。',
            ),
          ),
        );
      }
    }
  }

  Future<void> _deleteAccount() async {
    final passCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('アカウントを削除'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'この操作は元に戻せません。\nアカウントを完全に削除します。',
              style: TextStyle(color: Colors.red, fontSize: 13),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: passCtrl,
              decoration: const InputDecoration(
                labelText: 'パスワードを入力して確認',
                border: OutlineInputBorder(),
              ),
              obscureText: true,
              autofocus: true,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('キャンセル'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('削除する', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true || passCtrl.text.isEmpty) return;

    try {
      final user = FirebaseAuth.instance.currentUser!;
      final credential = EmailAuthProvider.credential(
        email: AppSession.email,
        password: passCtrl.text,
      );
      await user.reauthenticateWithCredential(credential);

      final fs = FirebaseFirestore.instance;
      await fs.collection('users').doc(AppSession.uid).delete();
      AppSession.clear();

      try {
        await user.delete();
      } catch (_) {
        await FirebaseAuth.instance.signOut();
      }

      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const AuthGate()),
          (_) => false,
        );
      }
    } on FirebaseAuthException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              (e.code == 'wrong-password' || e.code == 'invalid-credential')
                  ? 'パスワードが正しくありません'
                  : '認証エラー: ${e.code}',
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _manualUpdateApp() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('アプリを最新の状態にしますか？'),
        content: const Text('最新のアプリを読み直します。\n入力途中の内容がある場合は、先に保存してください。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('更新する'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      js.context.callMethod('eval', [
        r"""
(function() {
  var stamp = Date.now();
  var target = '/force_update.html?t=' + stamp;
  try {
    if (window.location && window.location.origin) {
      target = window.location.origin + target;
    }
  } catch (e) {}
  window.location.href = target;
})();
""",
      ]);
    } catch (_) {
      html.window.location.href =
          '/force_update.html?t=${DateTime.now().millisecondsSinceEpoch}';
    }
  }

  PopupMenuItem<String> _menuSectionHeader(String label) =>
      PopupMenuItem<String>(
        enabled: false,
        height: 28,
        child: Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
            color: Colors.deepPurple,
            letterSpacing: 0.5,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFFFF7FF),
      appBar: AppBar(
        leading: AppSession.logoUrl.isNotEmpty
            ? Padding(
                padding: const EdgeInsets.all(8),
                child: ClipOval(
                  child: Image.memory(
                    base64Decode(AppSession.logoUrl),
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stackTrace) =>
                        const Icon(Icons.business),
                  ),
                ),
              )
            : null,
        title: Text(
          AppSession.orgName.isNotEmpty ? AppSession.orgName : '店舗一覧',
        ),
        actions: [
          if (AppSession.isSuperAdmin)
            StreamBuilder<QuerySnapshot>(
              stream: FirebaseFirestore.instance
                  .collection('orgs')
                  .where('approved', isEqualTo: false)
                  .snapshots(),
              builder: (context, snap) {
                final count = snap.data?.docs.length ?? 0;
                return Stack(
                  alignment: Alignment.center,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.notifications_outlined),
                      tooltip: '承認待ち管理者',
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const SuperAdminPage(),
                        ),
                      ),
                    ),
                    if (count > 0)
                      Positioned(
                        top: 8,
                        right: 8,
                        child: Container(
                          padding: const EdgeInsets.all(3),
                          decoration: const BoxDecoration(
                            color: Colors.red,
                            shape: BoxShape.circle,
                          ),
                          constraints: const BoxConstraints(
                            minWidth: 16,
                            minHeight: 16,
                          ),
                          child: Text(
                            '$count',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          if (AppSession.isSuperAdmin)
            StreamBuilder<QuerySnapshot>(
              stream: FirebaseFirestore.instance
                  .collection('deletionRequests')
                  .where('status', isEqualTo: 'pending')
                  .orderBy('requestedAt', descending: true)
                  .limit(201)
                  .snapshots(),
              builder: (context, snap) {
                final rawCount = snap.data?.docs.length ?? 0;
                final hasMore = rawCount > 200;
                final count = min(rawCount, 200);
                return Stack(
                  alignment: Alignment.center,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.person_off_outlined),
                      tooltip: 'アカウント無効化依頼',
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const DeletionRequestsPage(),
                        ),
                      ),
                    ),
                    if (count > 0)
                      Positioned(
                        top: 8,
                        right: 8,
                        child: Container(
                          padding: const EdgeInsets.all(3),
                          decoration: const BoxDecoration(
                            color: Colors.red,
                            shape: BoxShape.circle,
                          ),
                          constraints: const BoxConstraints(
                            minWidth: 16,
                            minHeight: 16,
                          ),
                          child: Text(
                            hasMore ? '200+' : '$count',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            onSelected: (value) async {
              if (value == 'manual_update') {
                await _manualUpdateApp();
              } else if (value == 'settings') {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => SettingsPage(
                      onManualUpdate: _manualUpdateApp,
                      onChangeNickname: _changeNickname,
                      onChangePassword: _changePassword,
                      onLeaveOrg: _leaveOrg,
                      onDeleteAccount: _deleteAccount,
                      onFeedbackFeature: () => _openFeedback('feature'),
                      onFeedbackFix: () => _openFeedback('fix'),
                      onFeedbackBug: () => _openFeedback('bug'),
                    ),
                  ),
                );
              } else if (value == 'all_stores') {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const AllStoresInventoryPage(),
                  ),
                );
              } else if (value == 'history') {
                Navigator.of(
                  context,
                ).push(MaterialPageRoute(builder: (_) => const HistoryPage()));
              } else if (value == 'inventory_snapshot') {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const InventorySnapshotPage(),
                  ),
                );
              } else if (value == 'items') {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const ItemMasterPage()),
                );
              } else if (value == 'discontinued_testers') {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const DiscontinuedTestersPage(),
                  ),
                );
              } else if (value == 'discontinued_products') {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const DiscontinuedProductsPage(),
                  ),
                );
              } else if (value == 'special_order') {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const SpecialOrderPage()),
                );
              } else if (value == 'order') {
                final navigator = Navigator.of(context);
                await _showFullScreenAd(context);
                if (!mounted) return;
                navigator.push(
                  MaterialPageRoute(builder: (_) => const OrderListPage()),
                );
              } else if (value == 'pos') {
                Navigator.of(
                  context,
                ).push(MaterialPageRoute(builder: (_) => const PosPage()));
              } else if (value == 'pos_summary') {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const PosSummaryPage()),
                );
              } else if (value == 'pos_register_history') {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const PosRegisterSessionHistoryPage(),
                  ),
                );
              } else if (value == 'stripe_settings') {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const StripeSettingsPage()),
                );
              } else if (value == 'store_quantity_limits') {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const StoreQuantityLimitsPage(),
                  ),
                );
              } else if (value == 'delivery') {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const DeliveryProcessingPage(),
                  ),
                );
              } else if (value == 'past_orders') {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const PastOrderPdfPage()),
                );
              } else if (value == 'billing') {
                Navigator.of(
                  context,
                ).push(MaterialPageRoute(builder: (_) => const BillingPage()));
              } else if (value == 'order_request_history') {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const OrderRequestHistoryPage(),
                  ),
                );
              } else if (value == 'reorder') {
                _goToReorder();
              } else if (value == 'org') {
                await Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const OrgManagementPage()),
                );
                if (mounted) {
                  await _reloadAds();
                  setState(() {});
                }
              } else if (value == 'ad') {
                await Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const AdManagementPage()),
                );
                if (mounted) {
                  await _reloadAds();
                  setState(() {});
                }
              } else if (value == 'superadmin') {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const SuperAdminPage()),
                );
              }
            },
            itemBuilder: (context) => [
              _menuSectionHeader('在庫・棚卸し'),
              const PopupMenuItem(
                value: 'all_stores',
                child: Row(
                  children: [
                    Icon(Icons.table_chart),
                    SizedBox(width: 12),
                    Text('全店舗在庫確認'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'history',
                child: Row(
                  children: [
                    Icon(Icons.history),
                    SizedBox(width: 12),
                    Text('修正・追加履歴'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'inventory_snapshot',
                child: Row(
                  children: [
                    Icon(Icons.event_note),
                    SizedBox(width: 12),
                    Text('棚卸し一覧出力'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'items',
                child: Row(
                  children: [
                    Icon(Icons.inventory_2),
                    SizedBox(width: 12),
                    Text('商品マスタ管理'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'discontinued_testers',
                child: Row(
                  children: [
                    Icon(Icons.block),
                    SizedBox(width: 12),
                    Text('販売終了テスター一覧'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'discontinued_products',
                child: Row(
                  children: [
                    Icon(Icons.block),
                    SizedBox(width: 12),
                    Text('販売終了商品一覧'),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              _menuSectionHeader('発注・納品'),
              // 発注リスト（発注ボタン）は管理者・統括管理者のみに表示。
              if (AppSession.isAdmin || AppSession.isSuperAdmin)
                const PopupMenuItem(
                  value: 'order',
                  child: Row(
                    children: [
                      Icon(Icons.shopping_cart),
                      SizedBox(width: 12),
                      Text('発注リスト'),
                    ],
                  ),
                ),
              const PopupMenuItem(
                value: 'special_order',
                child: Row(
                  children: [
                    Icon(Icons.star_border),
                    SizedBox(width: 12),
                    Text('特別発注・新商品発注'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'delivery',
                child: Row(
                  children: [
                    Icon(Icons.local_shipping_outlined),
                    SizedBox(width: 12),
                    Text('納品処理'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'past_orders',
                child: Row(
                  children: [
                    Icon(Icons.receipt_long),
                    SizedBox(width: 12),
                    Text('過去の発注表'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'order_request_history',
                child: Row(
                  children: [
                    Icon(Icons.history_edu),
                    SizedBox(width: 12),
                    Text('発注ボタン履歴'),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              _menuSectionHeader('レジ・請求'),
              const PopupMenuItem(
                value: 'pos',
                child: Row(
                  children: [
                    Icon(Icons.point_of_sale),
                    SizedBox(width: 12),
                    Text('レジ'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'pos_summary',
                child: Row(
                  children: [
                    Icon(Icons.query_stats),
                    SizedBox(width: 12),
                    Text('レジ実績集計'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'pos_register_history',
                child: Row(
                  children: [
                    Icon(Icons.history_toggle_off),
                    SizedBox(width: 12),
                    Text('レジ開店・閉店履歴'),
                  ],
                ),
              ),
              if (AppSession.hasOrg)
                const PopupMenuItem(
                  value: 'billing',
                  child: Row(
                    children: [
                      Icon(Icons.request_quote, color: Colors.deepPurple),
                      SizedBox(width: 12),
                      Text('請求・受領管理'),
                    ],
                  ),
                ),
              if (AppSession.isAdmin || AppSession.isSuperAdmin) ...[
                const PopupMenuDivider(),
                _menuSectionHeader('組織管理'),
                if (AppSession.isAdmin)
                  const PopupMenuItem(
                    value: 'org',
                    child: Row(
                      children: [
                        Icon(Icons.manage_accounts),
                        SizedBox(width: 12),
                        Text('組織管理'),
                      ],
                    ),
                  ),
                if (AppSession.isAdmin)
                  const PopupMenuItem(
                    value: 'ad',
                    child: Row(
                      children: [
                        Icon(Icons.campaign),
                        SizedBox(width: 12),
                        Text('広告スペース管理'),
                      ],
                    ),
                  ),
                if (AppSession.isSuperAdmin)
                  const PopupMenuItem(
                    value: 'superadmin',
                    child: Row(
                      children: [
                        Icon(
                          Icons.admin_panel_settings,
                          color: Colors.deepPurple,
                        ),
                        SizedBox(width: 12),
                        Text(
                          '統括管理',
                          style: TextStyle(color: Colors.deepPurple),
                        ),
                      ],
                    ),
                  ),
                const PopupMenuItem(
                  value: 'stripe_settings',
                  child: Row(
                    children: [
                      Icon(Icons.credit_card),
                      SizedBox(width: 12),
                      Text('店舗Stripe設定'),
                    ],
                  ),
                ),
                const PopupMenuItem(
                  value: 'store_quantity_limits',
                  child: Row(
                    children: [
                      Icon(Icons.speed),
                      SizedBox(width: 12),
                      Text('店舗別数量上限'),
                    ],
                  ),
                ),
              ],
              const PopupMenuDivider(),
              _menuSectionHeader('その他'),
              const PopupMenuItem(
                value: 'reorder',
                child: Row(
                  children: [
                    Icon(Icons.reorder),
                    SizedBox(width: 12),
                    Text('店舗の並び替え'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'manual_update',
                child: Row(
                  children: [
                    Icon(Icons.system_update_alt),
                    SizedBox(width: 12),
                    Text('最新の更新を反映'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'settings',
                child: Row(
                  children: [
                    Icon(Icons.settings),
                    SizedBox(width: 12),
                    Text('設定'),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              PopupMenuItem(
                enabled: false,
                child: Text(
                  'v$_appVersion',
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            const SpecialOrderAlertHost(),
            if (!_loading && _error == null && _isRestricted)
              Container(
                width: double.infinity,
                color: Colors.orange.shade50,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 18,
                      color: Colors.orange.shade800,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '閲覧が許可されている店舗のみ表示しています：'
                        '${_visibleStoreNames.join('、')}',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.orange.shade900,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: SelectableText('読み取りエラー\n\n$_error'),
                    )
                  : _noViewableStores
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.error_outline,
                              size: 40,
                              color: Colors.red.shade400,
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              '閲覧できる店舗がありません。\n管理者にお問い合わせください。',
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.all(16),
                      itemCount: 6 + _stores.length,
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return const Text(
                            '多店舗在庫管理システム',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.bold,
                            ),
                          );
                        }
                        if (index == 1) return const SizedBox(height: 4);
                        if (index == 2) {
                          return Text(
                            '組織: ${AppSession.orgId.isEmpty ? "（未設定）" : AppSession.orgId}',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: AppSession.orgId == 'legacy'
                                  ? Colors.green.shade700
                                  : Colors.orange.shade700,
                              fontSize: 13,
                            ),
                          );
                        }
                        if (index == 3) return const SizedBox(height: 24);
                        if (index == 4) {
                          return Card(
                            child: ListTile(
                              title: const Text('店舗数'),
                              trailing: Text(
                                '${_stores.length} 件',
                                style: const TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          );
                        }
                        if (index == 5) {
                          return const Column(
                            children: [
                              SizedBox(height: 8),
                              AdInlineCardWidget(),
                              SizedBox(height: 8),
                            ],
                          );
                        }

                        final store = _stores[index - 6];
                        return Card(
                          child: ListTile(
                            leading: CircleAvatar(
                              child: Text(
                                store.code.isEmpty ? '-' : store.code,
                              ),
                            ),
                            title: Text(
                              store.name,
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            subtitle: AppSession.isSuperAdmin
                                ? Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            '請求情報を非開示にする',
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: Colors.grey.shade700,
                                            ),
                                          ),
                                        ),
                                        IconButton(
                                          icon: const Icon(
                                            Icons.info_outline,
                                            size: 16,
                                          ),
                                          padding: EdgeInsets.zero,
                                          constraints: const BoxConstraints(),
                                          visualDensity: VisualDensity.compact,
                                          onPressed: () =>
                                              _showBillingHiddenInfo(),
                                        ),
                                        const SizedBox(width: 8),
                                        Switch(
                                          value: store.billingHidden,
                                          onChanged: store.billingHidden
                                              ? null
                                              : (_) => _confirmAndHideBilling(
                                                  store,
                                                ),
                                        ),
                                      ],
                                    ),
                                  )
                                : (store.billingHidden &&
                                          AppSession.storeIds.contains(store.id)
                                      ? Padding(
                                          padding: const EdgeInsets.only(
                                            top: 6,
                                          ),
                                          child: Row(
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  '請求情報が非開示になっています',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    color:
                                                        Colors.orange.shade800,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ),
                                              TextButton(
                                                style: TextButton.styleFrom(
                                                  padding: EdgeInsets.zero,
                                                  minimumSize: const Size(0, 0),
                                                  tapTargetSize:
                                                      MaterialTapTargetSize
                                                          .shrinkWrap,
                                                ),
                                                onPressed: () =>
                                                    _confirmAndDiscloseBilling(
                                                      store,
                                                    ),
                                                child: const Text('開示する'),
                                              ),
                                            ],
                                          ),
                                        )
                                      : null),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () async {
                              final navigator = Navigator.of(context);
                              await _showFullScreenAd(context);
                              if (!mounted) return;
                              navigator.push(
                                MaterialPageRoute(
                                  builder: (_) =>
                                      StoreInventoryPage(store: store),
                                ),
                              );
                            },
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      floatingActionButton: AppSession.isAdmin
          ? Padding(
              padding: const EdgeInsets.only(bottom: 88),
              child: FloatingActionButton(
                onPressed: _addStore,
                tooltip: '店舗を追加',
                child: const Icon(Icons.add),
              ),
            )
          : null,
    );
  }
}
