// マスタと特別発注の書き込み。読み取り・判定・保存を1つのトランザクションで行い、
// 最新のデータに変更分だけを適用する(古い画面が他の端末の変更を上書きしない)。
import 'package:cloud_firestore/cloud_firestore.dart';

import 'master_guard.dart';

enum MasterSaveStatus { saved, needsConfirm, duplicate, missing, limit }

class MasterSaveResult {
  const MasterSaveResult(
    this.status, {
    this.message = '',
    this.conflicts = const [],
    this.docs = const {},
    this.productsAdded = 0,
    this.testersAdded = 0,
    this.masterAddedItems = 0,
    this.registered = 0,
  });

  final MasterSaveStatus status;
  final String message;
  final List<MasterNameConflict> conflicts;

  /// 保存後の items(読んだ文書すべて)。画面の更新に使う。
  final Map<String, List<dynamic>> docs;
  final int productsAdded;
  final int testersAdded;

  /// 商品かテスターのどちらかにマスタ追加があった発注の件数。
  final int masterAddedItems;

  /// 特別発注に追加した件数。
  final int registered;

  bool get saved => status == MasterSaveStatus.saved;
}

/// [docs] を読んだ結果から、保存する文書(changed)と結果を決める。副作用を持たせない。
typedef MasterPlan =
    ({Map<String, List<dynamic>> changed, MasterSaveResult result}) Function(
      Map<String, List<dynamic>> docs,
    );

({Map<String, List<dynamic>> changed, MasterSaveResult result}) _reject(
  MasterSaveStatus status, {
  String message = '',
  List<MasterNameConflict> conflicts = const [],
}) => (
  changed: const {},
  result: MasterSaveResult(status, message: message, conflicts: conflicts),
);

({Map<String, List<dynamic>> changed, MasterSaveResult result}) _saved(
  Map<String, List<dynamic>> docs,
  Map<String, List<dynamic>> changed, {
  int productsAdded = 0,
  int testersAdded = 0,
  int masterAddedItems = 0,
  int registered = 0,
}) => (
  changed: changed,
  result: MasterSaveResult(
    MasterSaveStatus.saved,
    docs: {...docs, ...changed},
    productsAdded: productsAdded,
    testersAdded: testersAdded,
    masterAddedItems: masterAddedItems,
    registered: registered,
  ),
);

/// 品番・品名の確認が必要な文書の組(商品とテスターは同じ商品を指すので品名は両方を見る)。
const masterPair = ['products', 'testers'];

String _duplicateMessage(Map row) =>
    '品番 ${row['code']} は「${row['name']}」で登録済みです'
    '${row['discontinued'] == true ? '(販売終了。解除して使ってください)' : ''}。';

int _indexOfId(List<dynamic> rows, String id) =>
    rows.indexWhere((r) => r is Map && (r['id'] ?? '').toString() == id);

int _price(Object? value) =>
    value is num ? value.round() : int.tryParse('${value ?? ''}') ?? 0;

/// 商品⇄テスターの価格同期。自分が未入力なら反対側の価格を取り込み、
/// 反対側が未入力なら反対側へ入れる。両方に価格があれば何もしない。
void _syncPrice(
  String suffix,
  Map<String, List<dynamic>> docs,
  Map<String, List<dynamic>> changed,
  Map<String, dynamic> item,
) {
  if (!masterPair.contains(suffix)) return;
  final opposite = suffix == 'products' ? 'testers' : 'products';
  final rows = [...docs[opposite]!];
  final found = findSameCode(rows, '${item['code'] ?? ''}');
  if (found == null) return;
  final own = _price(item['taxExcludedPrice']);
  final other = _price(found['taxExcludedPrice']);
  if (own == 0 && other != 0) {
    item['taxExcludedPrice'] = other;
    item['reducedTax'] = found['reducedTax'] == true;
    if (item.containsKey('taxRate')) {
      item['taxRate'] = found['reducedTax'] == true ? 8 : 10;
    }
  } else if (own != 0 && other == 0) {
    final reduced = item['reducedTax'] == true;
    rows[rows.indexOf(found)] = <String, dynamic>{
      ...Map<String, dynamic>.from(found),
      'taxExcludedPrice': own,
      'reducedTax': reduced,
      'taxRate': reduced ? 8 : 10,
    };
    changed[opposite] = rows;
  }
}

/// マスタへ1件追加する。[docs] は商品・テスターなら両方、備品なら備品だけ。
MasterPlan planAddMaster(
  String suffix,
  Map<String, dynamic> item, {
  required int maxItems,
  Set<String> approved = const {},
}) => (docs) {
  final rows = docs[suffix]!;
  if (rows.length >= maxItems) {
    return _reject(MasterSaveStatus.limit, message: '上限（$maxItems件）に達しています');
  }
  final next = Map<String, dynamic>.from(item);
  final changed = <String, List<dynamic>>{};
  if (masterPair.contains(suffix)) {
    final code = '${next['code'] ?? ''}';
    final same = findSameCode(rows, code);
    if (same != null) {
      return _reject(
        MasterSaveStatus.duplicate,
        message: _duplicateMessage(same),
      );
    }
    final conflict = findNameConflict(
      [for (final s in masterPair) ...docs[s]!],
      name: '${next['name']}',
      code: code,
    );
    if (conflict != null && !approved.contains(conflict.key)) {
      return _reject(MasterSaveStatus.needsConfirm, conflicts: [conflict]);
    }
    _syncPrice(suffix, docs, changed, next);
  }
  changed[suffix] = [...rows, next];
  return _saved(docs, changed);
};

/// マスタの1件を編集する。[fields] は変える項目だけ。
MasterPlan planEditMaster(
  String suffix,
  String id,
  Map<String, dynamic> fields, {
  Set<String> approved = const {},
}) => (docs) {
  final rows = [...docs[suffix]!];
  final index = _indexOfId(rows, id);
  if (index < 0) {
    return _reject(MasterSaveStatus.missing, message: '他の端末で削除されています。');
  }
  final old = Map<String, dynamic>.from(rows[index] as Map);
  final next = <String, dynamic>{...old, ...fields};
  final changed = <String, List<dynamic>>{};
  if (masterPair.contains(suffix)) {
    final code = '${next['code'] ?? ''}';
    final name = '${next['name'] ?? ''}';
    final codeChanged =
        normalizeMasterCode(code) !=
        normalizeMasterCode('${old['code'] ?? ''}');
    final nameChanged =
        normalizeMasterName(name) !=
        normalizeMasterName('${old['name'] ?? ''}');
    if (codeChanged) {
      final same = findSameCode(rows, code, selfId: id);
      if (same != null) {
        return _reject(
          MasterSaveStatus.duplicate,
          message: _duplicateMessage(same),
        );
      }
    }
    if (codeChanged || nameChanged) {
      // 反対側マスタの同じID(同じ商品)は、比較の相手にしない。
      final conflict = findNameConflict(
        [for (final s in masterPair) ...docs[s]!],
        name: name,
        code: code,
        selfId: id,
      );
      if (conflict != null && !approved.contains(conflict.key)) {
        return _reject(MasterSaveStatus.needsConfirm, conflicts: [conflict]);
      }
    }
    _syncPrice(suffix, docs, changed, next);
  }
  rows[index] = next;
  changed[suffix] = rows;
  return _saved(docs, changed);
};

/// マスタの1件を削除する。ほかの行は最新のまま残す。
MasterPlan planDeleteMaster(String suffix, String id) => (docs) {
  final rows = [...docs[suffix]!];
  final index = _indexOfId(rows, id);
  if (index >= 0) rows.removeAt(index);
  return _saved(docs, {suffix: rows});
};

const specialDocs = ['special_orders', 'products', 'testers'];
const _otherType = 'その他';

String _day(Object? value) {
  final date = value is Timestamp
      ? value.toDate()
      : value is DateTime
      ? value
      : DateTime.tryParse('${value ?? ''}');
  if (date == null) return '${value ?? ''}';
  return '${date.year}-${date.month}-${date.day}';
}

String _orderKey(Map row) =>
    '${normalizeMasterCode('${row['code'] ?? ''}')}|${_day(row['salesStart'])}';

/// 特別発注の行のうち、どちらのマスタにも品番がないのに同じ品名があるもの。
/// 同じ登録内で同じ品名が別の品番に割れた場合も含む。
List<({int index, MasterNameConflict conflict})> _specialConflicts(
  List<Map<String, dynamic>> items,
  Map<String, List<dynamic>> docs,
) {
  final masters = [...docs['products']!, ...docs['testers']!];
  final batch = [
    for (final item in items)
      if (item['type'] != _otherType) item,
  ];
  return [
    for (final (index, item) in items.indexed)
      if (item['type'] != _otherType &&
          findSameCode(masters, '${item['code']}') == null)
        if (findNameConflict(
              [...masters, ...batch.where((b) => !identical(b, item))],
              name: '${item['name']}',
              code: '${item['code']}',
            )
            case final conflict?)
          (index: index, conflict: conflict),
  ];
}

/// 未登録の品番を商品・テスターマスタへ足す。
({int products, int testers, int items}) _addMasters(
  List<Map<String, dynamic>> items,
  Map<String, List<dynamic>> docs,
  Map<String, List<dynamic>> changed,
) {
  final added = {for (final s in masterPair) s: <dynamic>[]};
  var addedItems = 0;
  for (final item in items) {
    final code = '${item['code'] ?? ''}';
    if (item['type'] == _otherType || normalizeMasterCode(code).isEmpty) {
      continue;
    }
    final existing = {
      for (final s in masterPair)
        s: findSameCode([...docs[s]!, ...added[s]!], code),
    };
    final master = <String, dynamic>{
      'id':
          existing['products']?['id'] ??
          existing['testers']?['id'] ??
          item['id'],
      'code': code,
      'name': item['name'],
      'taxExcludedPrice': item['taxExcludedPrice'],
      'reducedTax': item['reducedTax'],
    };
    var any = false;
    for (final s in masterPair) {
      if (existing[s] != null) continue;
      added[s]!.add(master);
      any = true;
    }
    if (any) addedItems += 1;
  }
  for (final s in masterPair) {
    if (added[s]!.isNotEmpty) changed[s] = [...docs[s]!, ...added[s]!];
  }
  return (
    products: added['products']!.length,
    testers: added['testers']!.length,
    items: addedItems,
  );
}

/// 特別発注へ登録し、未登録の品番はマスタへも足す。
/// [skipExisting] は同じ品番+発注開始日の行を追加しない(貼り付け用)。
MasterPlan planRegisterSpecial(
  List<Map<String, dynamic>> items, {
  Set<String> approved = const {},
  bool skipExisting = false,
}) => (docs) {
  final seen = {
    for (final row in docs['special_orders']!.whereType<Map>()) _orderKey(row),
  };
  final targets = [
    for (final item in items)
      if (!skipExisting || seen.add(_orderKey(item))) item,
  ];
  final pending = [
    for (final c in _specialConflicts(targets, docs))
      if (!approved.contains(c.conflict.key)) c.conflict,
  ];
  if (pending.isNotEmpty) {
    return _reject(MasterSaveStatus.needsConfirm, conflicts: pending);
  }
  final changed = <String, List<dynamic>>{};
  if (targets.isNotEmpty) {
    changed['special_orders'] = [...docs['special_orders']!, ...targets];
  }
  final added = _addMasters(targets, docs, changed);
  return _saved(
    docs,
    changed,
    productsAdded: added.products,
    testersAdded: added.testers,
    masterAddedItems: added.items,
    registered: targets.length,
  );
};

/// 既存の特別発注の品番をマスタへ反映する。[skipUnapproved] なら未確認の行だけ除く。
MasterPlan planReflectMasters(
  List<Map<String, dynamic>> items, {
  Set<String> approved = const {},
  bool skipUnapproved = false,
}) => (docs) {
  final pending = [
    for (final c in _specialConflicts(items, docs))
      if (!approved.contains(c.conflict.key)) c,
  ];
  if (pending.isNotEmpty && !skipUnapproved) {
    return _reject(
      MasterSaveStatus.needsConfirm,
      conflicts: [for (final c in pending) c.conflict],
    );
  }
  final skipped = {for (final c in pending) c.index};
  final changed = <String, List<dynamic>>{};
  final added = _addMasters(
    [
      for (final (i, item) in items.indexed)
        if (!skipped.contains(i)) item,
    ],
    docs,
    changed,
  );
  return _saved(
    docs,
    changed,
    productsAdded: added.products,
    testersAdded: added.testers,
    masterAddedItems: added.items,
  );
};

/// 特別発注の1件を編集する(マスタは変えない)。品番・品名を変えたときだけ確認する。
MasterPlan planEditSpecial(
  Map<String, dynamic> updated, {
  Set<String> approved = const {},
}) => (docs) {
  final id = '${updated['id']}';
  final rows = [...docs['special_orders']!];
  final index = _indexOfId(rows, id);
  if (index < 0) {
    return _reject(MasterSaveStatus.missing, message: '他の端末で削除されています。');
  }
  final old = rows[index] as Map;
  final changedIdentity =
      normalizeMasterCode('${updated['code']}') !=
          normalizeMasterCode('${old['code'] ?? ''}') ||
      normalizeMasterName('${updated['name']}') !=
          normalizeMasterName('${old['name'] ?? ''}');
  if (changedIdentity) {
    final pending = [
      for (final c in _specialConflicts([updated], docs))
        if (!approved.contains(c.conflict.key)) c.conflict,
    ];
    if (pending.isNotEmpty) {
      return _reject(MasterSaveStatus.needsConfirm, conflicts: pending);
    }
  }
  rows[index] = updated;
  return _saved(docs, {'special_orders': rows});
};

/// items を書き換えるときは必ず一緒に保存する。firestore.rules は、この番号が1つ進まない
/// 書き込み(旧版のアプリ)を拒否する。
Map<String, Object> masterRevBump() => {'masterRev': FieldValue.increment(1)};

/// 保存がルールで拒否されたときの案内。
class MasterWriteRejected implements Exception {
  const MasterWriteRejected();

  @override
  String toString() =>
      '保存できませんでした。アプリが古い可能性があります。'
      'ページを再読み込みして、もう一度保存してください。直らない場合は管理者に権限を確認してください。';
}

/// [write] が権限で拒否されたら、更新の案内に置き換える。
Future<T> guardMasterWrite<T>(Future<T> Function() write) async {
  try {
    return await write();
  } on FirebaseException catch (e) {
    if (e.code == 'permission-denied') throw const MasterWriteRejected();
    rethrow;
  }
}

/// [refOf] の文書を読み、[plan] の結果を同じトランザクションで保存する。
/// 他の保存と重なった場合は Firestore が最新を読み直して [plan] をやり直す。
Future<MasterSaveResult> runMasterPlan(
  FirebaseFirestore db,
  DocumentReference<Map<String, dynamic>> Function(String suffix) refOf,
  List<String> suffixes,
  MasterPlan plan,
) => db.runTransaction<MasterSaveResult>((transaction) async {
  final docs = <String, List<dynamic>>{};
  for (final suffix in suffixes) {
    final snapshot = await transaction.get(refOf(suffix));
    final raw = snapshot.data()?['items'];
    docs[suffix] = raw is List ? List<dynamic>.from(raw) : <dynamic>[];
  }
  final out = plan(docs);
  for (final entry in out.changed.entries) {
    transaction.set(refOf(entry.key), {
      'items': entry.value,
      ...masterRevBump(),
    }, SetOptions(merge: true));
  }
  return out.result;
}, maxAttempts: 10);
