part of '../main.dart';

// 招待コードは org_invites/{コード} に持つ。コードを知らないと中身に
// たどり着けないので、組織情報（誰でも読める orgs）には置かない。
// 作成・一覧・削除は組織の管理者だけ。

const _kInviteAlphabet = 'abcdefghjkmnpqrstuvwxyz23456789';

String _newInviteCode() {
  final random = Random.secure();
  return List.generate(
    12,
    (_) => _kInviteAlphabet[random.nextInt(_kInviteAlphabet.length)],
  ).join();
}

Future<QuerySnapshot<Map<String, dynamic>>> _invitesOf(String orgId) =>
    FirebaseFirestore.instance
        .collection('org_invites')
        .where('orgId', isEqualTo: orgId)
        .get();

/// 古いコードを消して新しいコードを作る操作を [batch] に積み、新しいコードを返す。
String _addInviteRotation(
  WriteBatch batch,
  QuerySnapshot<Map<String, dynamic>> current,
  String orgId,
) {
  for (final doc in current.docs) {
    batch.delete(doc.reference);
  }
  final code = _newInviteCode();
  batch.set(FirebaseFirestore.instance.collection('org_invites').doc(code), {
    'orgId': orgId,
    'createdAt': FieldValue.serverTimestamp(),
    'createdBy': AppSession.uid,
  });
  return code;
}

Future<String> _rotateInviteCode(String orgId) async {
  final current = await _invitesOf(orgId);
  final batch = FirebaseFirestore.instance.batch();
  final code = _addInviteRotation(batch, current, orgId);
  await batch.commit();
  return code;
}

/// 現在の招待コード。まだ無ければ作る。
Future<String> _loadInviteCode(String orgId) async {
  final current = await _invitesOf(orgId);
  if (current.docs.isNotEmpty) return current.docs.first.id;
  return _rotateInviteCode(orgId);
}
