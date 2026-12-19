// アプリ本体が dart:html を使うため、ブラウザでのみ実行できる。
@TestOn('browser')
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multi_store_inventory_rebuild/core/special_order_logic.dart';
import 'package:multi_store_inventory_rebuild/main.dart';

String day(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

final key = specialOrderNewProductLotKey('100', '美容液');

/// 今日が受付中の期間で、希望5個・在庫なし・1ロット4個。
SpecialOrderData data({bool lost = false}) {
  final today = jstDate(DateTime.now());
  return SpecialOrderData(
    {
      'items': [
        {
          'id': 'i1',
          'type': '新規発注',
          'name': '美容液',
          'code': '100',
          'salesStart': day(today),
          'salesEnd': day(today.add(const Duration(days: 10))),
          'arrival': day(today.add(const Duration(days: 20))),
        },
      ],
      'newProductLots': {
        key: {'lotSize': 4},
      },
    },
    [
      CustomerOrder('c1', {
        'lotKey': key,
        'itemId': 'i1',
        'qty': 5,
        'lottery': lost ? 'lost' : 'undecided',
      }),
    ],
  );
}

Widget app(Widget child) => MaterialApp(home: Scaffold(body: child));

CustomerOrderCard card({
  required bool isSuperAdmin,
  Map<String, dynamic> extra = const {},
}) => CustomerOrderCard(
  order: CustomerOrder('c1', {'customerCode': '1', 'qty': 1, ...extra}),
  isSuperAdmin: isSuperAdmin,
  onFlag: (_, _) {},
  onLottery: (_) {},
  onEdit: () {},
  onDelete: () {},
);

bool enabled(WidgetTester tester, String label) =>
    tester
        .widget<FilterChip>(find.widgetWithText(FilterChip, label))
        .onSelected !=
    null;

void main() {
  tearDown(AppSession.clear);

  test('種類は登録時に選び、昔の登録は商品名から分ける', () {
    SpecialOrderData of(String type, String name, String code) =>
        SpecialOrderData({
          'items': [
            {
              'id': 'i',
              'type': type,
              'name': name,
              'code': code,
              'salesStart': '2026-01-01',
              'salesEnd': '2026-12-31',
              'arrival': '2026-12-31',
            },
          ],
        }, const []);
    String group(String type, String name) {
      final d = of(type, name, '1');
      return d.groupOfProduct(d.products.keys.single);
    }

    expect(group('ホームケアセット', 'セットA'), 'homecare');
    expect(group('特別発注', 'ホームケアセット2026 D'), 'homecare');
    expect(group('特別発注', 'ミニ付きセラム'), 'special');
    expect(group('新規発注', 'ケース'), 'new');
    expect(group('その他', 'なにか'), 'other');
    // ホームケアセットは入荷済み累計で数える従来の在庫に入る（np_ なし）。
    expect(
      of('ホームケアセット', 'セットA', '1').products.keys.single.startsWith('np_'),
      isFalse,
    );
    expect(
      of('新規発注', 'ケース', '2').products.keys.single.startsWith('np_'),
      isTrue,
    );
  });

  test('不当選は必要数に数えない', () {
    expect(data().demandOf(key).required, 5);
    expect(data().demandOf(key).requiredLots, 2);
    expect(data(lost: true).demandOf(key).required, 0);
    expect(data(lost: true).alerts(DateTime.now()), isEmpty);
  });

  testWidgets('スタッフでは通知を取得も表示もしない', (tester) async {
    AppSession.email = 'staff@example.com';
    AppSession.orgId = 'o1';
    AppSession.role = 'admin';
    // Firebase を初期化していないので、取得しようとすれば失敗する。
    await tester.pumpWidget(app(const SpecialOrderAlertHost()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(SpecialOrderAlertBanner), findsNothing);
    expect(find.text('重要：発注してください'), findsNothing);
  });

  testWidgets('スタッフはONにするだけ。取り消し・編集・削除はできない', (tester) async {
    await tester.pumpWidget(
      app(card(isSuperAdmin: false, extra: {'reserved': true})),
    );
    expect(enabled(tester, '取り分け済み'), isFalse);
    expect(enabled(tester, 'お渡し済み'), isTrue);
    expect(enabled(tester, '入金済み'), isTrue);
    expect(find.byIcon(Icons.edit), findsNothing);
    expect(find.byIcon(Icons.delete), findsNothing);
    expect(find.byType(DropdownButton<String>), findsNothing);
  });

  testWidgets('不当選は取り分け・お渡しを選べない', (tester) async {
    await tester.pumpWidget(
      app(card(isSuperAdmin: true, extra: {'lottery': 'lost'})),
    );
    expect(enabled(tester, '取り分け済み'), isFalse);
    expect(enabled(tester, 'お渡し済み'), isFalse);
    expect(enabled(tester, '入金済み'), isTrue);
  });

  testWidgets('全画面通知は外側や戻る操作で閉じず、必要数がなくなると閉じる', (tester) async {
    final alerts = ValueNotifier(data().alerts(DateTime.now()));
    await tester.pumpWidget(app(const SizedBox()));
    showDialog<void>(
      context: tester.element(find.byType(Scaffold)),
      barrierDismissible: false,
      builder: (_) => SpecialOrderAlertDialog(alerts: alerts),
    );
    await tester.pumpAndSettle();
    expect(find.text('重要：発注してください'), findsOneWidget);
    expect(find.textContaining('不足 5 個　必要 2 ロット'), findsOneWidget);
    expect(find.text('1時間後'), findsOneWidget);
    expect(find.text('明日の朝8時'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('重要：発注してください'), findsOneWidget);

    alerts.value = const [];
    await tester.pumpAndSettle();
    expect(find.text('重要：発注してください'), findsNothing);
  });

  testWidgets('「発注した」の保存に失敗したらエラーを表示し、必要数は残る', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      app(
        SingleChildScrollView(
          child: ProductPeriodCard(
            data: data(),
            productKey: key,
            stores: const [],
            highlighted: false,
            onEditPeriod: (_) {},
            onDuplicatePeriod: (_) {},
            onDeletePeriod: (_) {},
            onEditLegacy: (_, _, _, _) {},
            saveLotOrder:
                ({required data, required productKey, required lotCount}) {
                  calls++;
                  expect(lotCount, 2);
                  return Future.error('offline');
                },
          ),
        ),
      ),
    );
    await tester.tap(find.text('発注した'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('実行する'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.textContaining('保存できませんでした'), findsOneWidget);
    expect(find.textContaining('必要数 5 個'), findsOneWidget);
    expect(data().alerts(DateTime.now()).single.isFullScreen, isTrue);
  });
}
