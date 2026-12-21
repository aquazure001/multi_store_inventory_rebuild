// アプリ本体が dart:html を使うため、ブラウザでのみ実行できる。
@TestOn('browser')
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;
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

CustomerOrderRow card({
  required bool isSuperAdmin,
  Map<String, dynamic> extra = const {},
}) => CustomerOrderRow(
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

  group('顧客リストは商品ごと・受付期間ごとにまとめる', () {
    SpecialOrderData grouped() {
      final today = jstDate(DateTime.now());
      Map<String, dynamic> item(
        String id,
        String name,
        String code,
        int from,
        int to,
      ) => {
        'id': id,
        'type': '新規発注',
        'name': name,
        'code': code,
        'salesStart': day(today.add(Duration(days: from))),
        'salesEnd': day(today.add(Duration(days: to))),
        'arrival': day(today.add(Duration(days: to + 10))),
      };
      final a = specialOrderNewProductLotKey('100', '美容液');
      final b = specialOrderNewProductLotKey('200', '乳液');
      CustomerOrder order(
        String id,
        String itemId,
        String lotKey,
        String code,
        String name,
        int qty,
      ) => CustomerOrder(id, {
        'lotKey': lotKey,
        'itemId': itemId,
        'itemCode': code,
        'itemName': name,
        'customerCode': 'K$id',
        'storeId': 's1',
        'qty': qty,
        'lottery': 'undecided',
      });
      return SpecialOrderData(
        {
          'items': [
            item('i1', '美容液', '100', -30, -20),
            item('i2', '美容液', '100', -5, 5),
            item('i3', '乳液', '200', -5, 5),
          ],
        },
        [
          order('1', 'i1', a, '100', '美容液', 1),
          order('2', 'i2', a, '100', '美容液', 2),
          order('3', 'i2', a, '100', '美容液', 3),
          order('4', 'i3', b, '200', '乳液', 4),
        ],
      );
    }

    Future<void> show(WidgetTester tester, {required bool superAdmin}) async {
      AppSession.email = superAdmin
          ? 're.start.niigata@gmail.com'
          : 's@example.com';
      AppSession.orgId = 'o1';
      AppSession.role = superAdmin ? 'admin' : 'member';
      await tester.binding.setSurfaceSize(const Size(900, 1600));
      await tester.pumpWidget(
        app(CustomerOrderList(data: grouped(), stores: const [])),
      );
      await tester.pump();
    }

    testWidgets('商品の見出しと、受付期間ごとの見出しが出る', (tester) async {
      await show(tester, superAdmin: true);
      expect(find.text('100　美容液'), findsOneWidget);
      expect(find.text('200　乳液'), findsOneWidget);
      expect(find.textContaining('2回に分けて受付'), findsOneWidget);
      expect(find.textContaining('に受け付けた分', findRichText: false), findsWidgets);
      expect(find.textContaining('　2件'), findsOneWidget);
      expect(find.textContaining('2商品 / 4件'), findsOneWidget);
    });

    testWidgets('選ぶとまとめて操作の帯が出る。スタッフに抽選のボタンはない', (tester) async {
      await show(tester, superAdmin: false);
      await tester.tap(find.byType(Checkbox).at(1));
      await tester.pump();
      expect(find.text('1件を選択中'), findsOneWidget);
      expect(find.text('当たり'), findsNothing);
      expect(find.text('「取っておいた」にする'), findsOneWidget);
      expect(find.text('「取っておいた」をもどす'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await show(tester, superAdmin: true);
      await tester.tap(find.byType(Checkbox).at(1));
      await tester.pump();
      expect(find.text('当たり'), findsOneWidget);
      expect(find.text('「取っておいた」をもどす'), findsOneWidget);
    });

    testWidgets('受付期間の見出しの印で、その受付期間を全部選ぶ', (tester) async {
      await show(tester, superAdmin: true);
      final headers = find.byWidgetPredicate(
        (w) => w is Checkbox && w.tristate,
      );
      await tester.tap(headers.at(1));
      await tester.pump();
      expect(find.text('2件を選択中'), findsOneWidget);
    });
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
    expect(enabled(tester, '取っておいた'), isFalse);
    expect(enabled(tester, '渡した'), isTrue);
    expect(enabled(tester, 'お金をもらった'), isTrue);
    expect(find.byIcon(Icons.edit), findsNothing);
    expect(find.byIcon(Icons.delete), findsNothing);
    expect(find.byType(DropdownButton<String>), findsNothing);
  });

  testWidgets('不当選は取り分け・お渡しを選べない', (tester) async {
    await tester.pumpWidget(
      app(card(isSuperAdmin: true, extra: {'lottery': 'lost'})),
    );
    expect(enabled(tester, '取っておいた'), isFalse);
    expect(enabled(tester, '渡した'), isFalse);
    expect(enabled(tester, 'お金をもらった'), isTrue);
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
    expect(find.textContaining('あと 5 個の発注が必要'), findsOneWidget);
    expect(data().alerts(DateTime.now()).single.isFullScreen, isTrue);
  });

  group('発注スケジュール', () {
    SpecialOrderData schedule() {
      final today = jstDate(DateTime.now());
      Map<String, dynamic> item(
        String id,
        String type,
        String code,
        String name,
        int startOffset,
        int endOffset,
        int arrivalOffset,
      ) => {
        'id': id,
        'type': type,
        'name': name,
        'code': code,
        'salesStart': day(today.add(Duration(days: startOffset))),
        'salesEnd': day(today.add(Duration(days: endOffset))),
        'arrival': day(today.add(Duration(days: arrivalOffset))),
      };
      return SpecialOrderData({
        'items': [
          item('a', '新規発注', '200', '乳液', -3, 5, 15),
          item('b', '新規発注', '100', '美容液', 10, 20, 30),
          item('c', '特別発注', '300', '化粧水', -30, -20, -10),
        ],
      }, []);
    }

    test('種類・商品コードの順に並び、状態は日付から決まる', () {
      final rows = buildScheduleRows(schedule(), jstDate(DateTime.now()));
      expect([for (final r in rows) r.code], ['100', '200', '300']);
      expect([for (final r in rows) r.state], [1, 0, 2]);
    });

    testWidgets('初めは「受付中」と「これから」だけ。終わった分は札で足せる', (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1600));
      await tester.pumpWidget(
        MaterialApp(home: SpecialOrderSchedulePage(data: schedule())),
      );
      expect(find.text('美容液'), findsOneWidget);
      expect(find.text('乳液'), findsOneWidget);
      expect(find.text('化粧水'), findsNothing);
      await tester.tap(find.widgetWithText(FilterChip, '終わった'));
      await tester.pump();
      expect(find.text('化粧水'), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, '特別発注'));
      await tester.pump();
      expect(find.text('乳液'), findsNothing);
      expect(find.text('化粧水'), findsOneWidget);
    });

    test('PDFが作れる（A4横・複数行）', () async {
      final rows = buildScheduleRows(schedule(), jstDate(DateTime.now()));
      final bytes = await buildSchedulePdf(
        rows,
        regular: pw.Font.helvetica(),
        bold: pw.Font.helveticaBold(),
        madeOn: '2026/12/21',
        condition: 'test',
      );
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    });

    testWidgets('カレンダーに切り替えても商品名が出る', (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1600));
      await tester.pumpWidget(
        MaterialApp(home: SpecialOrderSchedulePage(data: schedule())),
      );
      await tester.tap(find.text('カレンダー'));
      await tester.pump();
      expect(find.text('乳液'), findsOneWidget);
      expect(find.text('美容液'), findsOneWidget);
    });
  });
}
