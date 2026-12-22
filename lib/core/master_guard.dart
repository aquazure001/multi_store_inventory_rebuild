// 商品・テスターマスタと特別発注の書き込みの判定。画面にも Firestore にも依存しない。
// - 同じマスタ内の同じ品番は登録できない(TANOMUの商品マスタ同期が止まるため)。
// - 同じ品名を別の品番で登録するときは、本人の確認を求める。
// - 既存の重複は、品番・品名を変えない編集では問題にしない。

import 'nfkc.dart';

// 品番・品名の比較用の形。Re,stArt AI の functions/src/master_key.ts と同じ手順にする。
// 変えるときは両方と、共通の例(test/fixtures/master_key_vectors.json)も直す。

final _ignorable = RegExp(r'[\s\u200B-\u200D\u2060\uFEFF]+');
final _dashes = RegExp(r'[\u2010-\u2015\u2212]');
final _nameSymbols = RegExp(r'[・\-_/()「」『』【】\[\]]');

/// 全角半角などをそろえ(NFKC)、大小文字・空白・ハイフンの種類の差をなくす。
String _fold(String value) => nfkc(nfkc(value).toLowerCase())
    // 語末のシグマは実行環境で小文字化の結果が違うので、そろえる。
    .replaceAll('ς', 'σ')
    .replaceAll(_ignorable, '')
    .replaceAll(_dashes, '-');

/// 品番の比較用。先頭の0の差もなくす(TANOMU側の商品IDでも区別されない)。
String normalizeMasterCode(String code) {
  final s = _fold(code);
  final trimmed = s.replaceFirst(RegExp(r'^0+'), '');
  return s.isNotEmpty && trimmed.isEmpty ? '0' : trimmed;
}

/// 品名の比較用。括弧・中黒・ハイフンなどの記号の差もなくす。
String normalizeMasterName(String name) =>
    _fold(name).replaceAll(_nameSymbols, '');

/// 同じ品名が別の品番で登録されている。key は本人の確認を受け付ける印。
class MasterNameConflict {
  const MasterNameConflict({
    required this.key,
    required this.name,
    required this.code,
    required this.otherCodes,
  });

  final String key;
  final String name;
  final String code;
  final List<String> otherCodes;

  String get message =>
      '「$name」は品番${otherCodes.map((c) => c.isEmpty ? '(なし)' : c).join('・')}でも'
      '登録されています(今回: ${code.isEmpty ? '(なし)' : code})。';
}

String _text(Map row, String key) => (row[key] ?? '').toString();

/// [rows] のうち [code] と同じ品番の行(自分自身 [selfId] を除く)。品番が空なら無し。
Map? findSameCode(Iterable rows, String code, {String? selfId}) {
  final target = normalizeMasterCode(code);
  if (target.isEmpty) return null;
  for (final row in rows.whereType<Map>()) {
    if (selfId != null && _text(row, 'id') == selfId) continue;
    if (normalizeMasterCode(_text(row, 'code')) == target) return row;
  }
  return null;
}

/// [rows] に同じ品名で別の品番があれば返す。同じ品番の行が1つでもあれば問題にしない。
MasterNameConflict? findNameConflict(
  Iterable rows, {
  required String name,
  required String code,
  String? selfId,
}) {
  final nameKey = normalizeMasterName(name);
  final codeKey = normalizeMasterCode(code);
  if (nameKey.isEmpty) return null;
  final others = <String, String>{};
  for (final row in rows.whereType<Map>()) {
    if (selfId != null && _text(row, 'id') == selfId) continue;
    if (normalizeMasterName(_text(row, 'name')) != nameKey) continue;
    final other = normalizeMasterCode(_text(row, 'code'));
    // 品番なし同士の同じ品名は、二重登録の可能性があるので確認する。
    if (other == codeKey && codeKey.isNotEmpty) return null;
    others[other] = _text(row, 'code').trim();
  }
  if (others.isEmpty) return null;
  final sorted = others.keys.toList()..sort();
  return MasterNameConflict(
    key: '$nameKey|$codeKey|${sorted.join(',')}',
    name: name,
    code: code,
    otherCodes: [for (final k in sorted) others[k]!],
  );
}
