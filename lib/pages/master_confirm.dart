part of '../main.dart';

/// 保存を実行し、同じ品名で別の品番があれば本人に確認してから、もう一度最新データで実行する。
/// やめた場合は needsConfirm の結果を返す(何も保存していない)。
Future<MasterSaveResult> saveWithMasterConfirmation(
  BuildContext context,
  Future<MasterSaveResult> Function(Set<String> approved) save, {
  String cancelLabel = '戻る',
}) async {
  final approved = <String>{};
  while (true) {
    final result = await save(approved);
    if (result.status != MasterSaveStatus.needsConfirm || !context.mounted) {
      return result;
    }
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('品番を確認してください'),
        content: SingleChildScrollView(
          child: Text(
            '${result.conflicts.map((c) => c.message).toSet().join('\n')}\n\n'
            '品番の誤りなら直してください。別の商品として正しい場合だけ登録します。',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(cancelLabel),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('この品番で登録'),
          ),
        ],
      ),
    );
    if (ok != true) return result;
    approved.addAll(result.conflicts.map((c) => c.key));
  }
}

/// マスタ・特別発注の文書に [plan] を適用する。
Future<MasterSaveResult> runAppMasterPlan(
  List<String> suffixes,
  MasterPlan plan,
) async {
  final result = await guardMasterWrite(
    () => runMasterPlan(
      FirebaseFirestore.instance,
      AppSession.doc,
      suffixes,
      plan,
    ),
  );
  if (result.saved) _clearMasterDataCache();
  return result;
}
