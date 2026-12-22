// 品番・品名はすべて架空。
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multi_store_inventory_rebuild/core/master_guard.dart';
import 'package:multi_store_inventory_rebuild/core/master_store.dart';

Map<String, dynamic> row(
  String id,
  String code,
  String name, [
  Map<String, dynamic> extra = const {},
]) => {'id': id, 'code': code, 'name': name, ...extra};

Map<String, dynamic> special(
  String id,
  String code,
  String name, {
  int month = 5,
  String type = '新規発注',
}) => row(id, code, name, {
  'type': type,
  'salesStart': Timestamp.fromDate(DateTime(2027, month, 1)),
  'taxExcludedPrice': 1000,
  'reducedTax': false,
});

/// 架空の保存先。plan を最新データに適用する(本番のトランザクションと同じ順序)。
class Store {
  Store([Map<String, List<dynamic>>? initial])
    : docs = {
        'products': [],
        'testers': [],
        'equipments': [],
        'special_orders': [],
        ...?initial,
      };

  final Map<String, List<dynamic>> docs;

  MasterSaveResult run(MasterPlan plan) {
    final out = plan({
      for (final e in docs.entries) e.key: List<dynamic>.from(e.value),
    });
    docs.addAll(out.changed);
    return out.result;
  }

  List<String> codes(String doc) => [
    for (final r in docs[doc]!) '${(r as Map)['code']}',
  ];
}

MasterPlan add(
  Map<String, dynamic> item, {
  String suffix = 'products',
  Set<String> approved = const {},
}) => planAddMaster(suffix, item, maxItems: 100, approved: approved);

void main() {
  test('全角半角・空白・ハイフン・先頭の0の違いは同じとみなす', () {
    for (final code in ['ab-0012', 'ＡＢ－００１２', ' AB - 0012 ', 'AB−0012　']) {
      expect(normalizeMasterCode(code), 'ab-0012', reason: code);
    }
    expect(normalizeMasterCode('00123'), normalizeMasterCode('１２３'));
    expect(normalizeMasterCode('000'), '0');
    expect(normalizeMasterCode('  '), '');
    for (final name in ['架空ミルク　ベージュ', '架空ﾐﾙｸ ﾍﾞｰｼﾞｭ', '架空ミルクベージュ']) {
      expect(normalizeMasterName(name), '架空ミルクベージュ', reason: name);
    }
    expect(normalizeMasterName('ｳﾞｧﾙ ﾊﾟｰﾙ'), 'ヴァルパール');
    expect(normalizeMasterName('架空A'), isNot(normalizeMasterName('架空B')));
  });

  test('同じ品番は承認があっても追加できない', () {
    final store = Store({
      'products': [row('p1', '9001', '架空セラム')],
    });
    final result = store.run(
      add(row('p2', ' ９００１ ', '別の架空品'), approved: {'anything'}),
    );
    expect(result.status, MasterSaveStatus.duplicate);
    expect(store.docs['products'], hasLength(1));
  });

  test('同じ品名の別品番は、確認した内容に限って追加できる', () {
    final store = Store({
      'products': [row('p1', '9001', '架空セラム　BE')],
    });
    final item = row('p2', '9002', '架空セラムＢＥ');
    final first = store.run(add(item));
    expect(first.status, MasterSaveStatus.needsConfirm);
    expect(store.docs['products'], hasLength(1));
    final keys = {for (final c in first.conflicts) c.key};
    // 確認している間に別の品番が増えたら、もう一度確認する。
    store.docs['products']!.add(row('p3', '9003', '架空セラム BE'));
    expect(
      store.run(add(item, approved: keys)).status,
      MasterSaveStatus.needsConfirm,
    );
    final again = store.run(add(item));
    expect(
      store
          .run(add(item, approved: {for (final c in again.conflicts) c.key}))
          .saved,
      isTrue,
    );
    expect(store.codes('products'), ['9001', '9003', '9002']);
  });

  test('テスターマスタでも商品マスタの品名と照合し、同じ品番の組は確認しない', () {
    final store = Store({
      'products': [
        row('p1', '9001', '架空セラム', {'taxExcludedPrice': 3000}),
      ],
    });
    expect(
      store.run(add(row('t1', '9002', '架空セラム'), suffix: 'testers')).status,
      MasterSaveStatus.needsConfirm,
    );
    final ok = store.run(
      add(
        row('t1', '９００１', '架空セラム', {'taxExcludedPrice': 0}),
        suffix: 'testers',
      ),
    );
    expect(ok.saved, isTrue);
    expect((store.docs['testers']!.single as Map)['taxExcludedPrice'], 3000);
  });

  test('品番なしの同じ品名も確認し、備品は今までどおり確認しない', () {
    final store = Store({
      'products': [row('p1', '', '架空ポーチ')],
    });
    expect(
      store.run(add(row('p2', '', '架空 ポーチ'))).status,
      MasterSaveStatus.needsConfirm,
    );
    store.docs['equipments'] = [row('e1', '1', '架空はけ')];
    expect(
      store.run(add(row('e2', '1', '架空はけ'), suffix: 'equipments')).saved,
      isTrue,
    );
  });

  test('既存の重複行は、品番・品名を変えない編集ならそのまま保存できる', () {
    final rows = [
      row('a', '9001', '架空　品', {'memo': 'keep'}),
      row('b', '9001', '架空 品'),
    ];
    final store = Store({
      'products': [...rows],
    });
    expect(
      store
          .run(
            planEditMaster('products', 'a', {
              'code': '９００１',
              'name': '架空品',
              'taxExcludedPrice': 500,
            }),
          )
          .saved,
      isTrue,
    );
    expect((store.docs['products']!.first as Map)['memo'], 'keep');
    expect(store.docs['products']![1], rows[1]);
    expect(
      store.run(planEditMaster('products', 'b', {'discontinued': true})).saved,
      isTrue,
    );
  });

  test('編集で別の行の品番にはできず、同じ品名の別品番は確認する', () {
    final store = Store({
      'products': [row('a', '9001', '架空A'), row('b', '9002', '架空B')],
    });
    expect(
      store.run(planEditMaster('products', 'b', {'code': '9001'})).status,
      MasterSaveStatus.duplicate,
    );
    expect(
      store.run(planEditMaster('products', 'b', {'name': '架空 A'})).status,
      MasterSaveStatus.needsConfirm,
    );
    expect(
      store.run(planEditMaster('products', 'gone', {'name': 'x'})).status,
      MasterSaveStatus.missing,
    );
    expect(store.codes('products'), ['9001', '9002']);
  });

  test('削除は対象だけを消し、他の端末で追加された行は残す', () {
    final store = Store({
      'products': [row('a', '1', 'a')],
    });
    store.docs['products']!.add(row('b', '2', 'b'));
    store.run(planDeleteMaster('products', 'a'));
    expect(store.codes('products'), ['2']);
  });

  test('特別発注: 誤った品番は何も登録せず、承認すると発注とマスタに登録する', () {
    final store = Store({
      'products': [row('p1', '9001', '架空ライナー　BE')],
      'testers': [row('p1', '9001', '架空ライナー　BE')],
    });
    final items = [special('s1', '9091', '架空ライナー BE')];
    final first = store.run(planRegisterSpecial(items));
    expect(first.status, MasterSaveStatus.needsConfirm);
    expect(store.docs['special_orders'], isEmpty);
    expect(store.docs['products'], hasLength(1));
    final ok = store.run(
      planRegisterSpecial(
        items,
        approved: {for (final c in first.conflicts) c.key},
      ),
    );
    expect([ok.registered, ok.productsAdded, ok.testersAdded], [1, 1, 1]);
  });

  test('特別発注: 正しい品番の次の期間は確認なしで、マスタは増えない', () {
    final store = Store({
      'products': [row('p1', '9001', '架空ライナー')],
      'testers': [row('p1', '9001', '架空ライナー')],
    });
    final result = store.run(
      planRegisterSpecial([special('s2', '９００１', '架空ライナー', month: 6)]),
    );
    expect(
      [result.saved, result.productsAdded, result.testersAdded],
      [true, 0, 0],
    );
  });

  test('貼り付け: 同じ内容を2回保存しても1回分だけ。貼り付け内の食い違いは確認する', () {
    final store = Store();
    final items = [special('s1', '9001', '架空A'), special('s2', '0９００２', '架空B')];
    expect(
      store.run(planRegisterSpecial(items, skipExisting: true)).registered,
      2,
    );
    final second = store.run(
      planRegisterSpecial([
        special('s3', '９００１', '架空A'),
        special('s4', '9002', '架空B'),
      ], skipExisting: true),
    );
    expect(second.registered, 0);
    expect(store.docs['special_orders'], hasLength(2));
    expect(store.docs['products'], hasLength(2));
    expect(
      store
          .run(
            planRegisterSpecial([
              special('s5', '9101', '架空C'),
              special('s6', '9102', '架空 C'),
            ], skipExisting: true),
          )
          .conflicts,
      hasLength(2),
    );
  });

  test('その他の種別はマスタを確認も追加もしない', () {
    final store = Store({
      'products': [row('p1', '9001', '架空A')],
    });
    final result = store.run(
      planRegisterSpecial([special('s1', '9002', '架空A', type: 'その他')]),
    );
    expect([result.saved, store.docs['products']!.length], [true, 1]);
  });

  test('マスタへ反映: 未確認の行だけを除いて追加する', () {
    final store = Store({
      'products': [row('p1', '9001', '架空A')],
      'testers': [row('p1', '9001', '架空A')],
    });
    final rows = [special('s1', '9091', '架空A'), special('s2', '9002', '架空B')];
    expect(
      store.run(planReflectMasters(rows)).status,
      MasterSaveStatus.needsConfirm,
    );
    expect(
      store.run(planReflectMasters(rows, skipUnapproved: true)).productsAdded,
      1,
    );
    expect(store.codes('products'), ['9001', '9002']);
  });

  test('特別発注の編集: 品番を誤って変えると確認し、期間だけの変更は確認しない', () {
    final store = Store({
      'products': [row('p1', '9001', '架空A')],
      'special_orders': [special('s1', '9001', '架空A')],
    });
    expect(
      store.run(planEditSpecial(special('s1', '9091', '架空A'))).status,
      MasterSaveStatus.needsConfirm,
    );
    expect(
      store.run(planEditSpecial(special('s1', '9001', '架空A', month: 7))).saved,
      isTrue,
    );
  });

  test('ルールで拒否されたら更新の案内に置き換え、他の失敗はそのまま返す', () async {
    Future<void> fail(String code) =>
        Future.error(FirebaseException(plugin: 'cloud_firestore', code: code));
    await expectLater(
      guardMasterWrite(() => fail('permission-denied')),
      throwsA(isA<MasterWriteRejected>()),
    );
    await expectLater(
      guardMasterWrite(() => fail('unavailable')),
      throwsA(isA<FirebaseException>()),
    );
  });
}
