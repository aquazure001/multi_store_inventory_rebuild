// アプリ本体が dart:html を使うため、ブラウザでのみ実行できる。
@TestOn('browser')
library;

import 'package:cloud_firestore/cloud_firestore.dart';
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

  group('顧客リストの切替・検索・操作後の表示', () {
    Map<String, dynamic> item(
      String id,
      String type,
      String name,
      int from,
      int to,
    ) {
      final today = jstDate(DateTime.now());
      return {
        'id': id,
        'type': type,
        'name': name,
        'code': id,
        'salesStart': day(today.add(Duration(days: from))),
        'salesEnd': day(today.add(Duration(days: to))),
        'arrival': day(today.add(Duration(days: to + 10))),
      };
    }

    CustomerOrder order(
      String id,
      String itemId,
      String type,
      String name,
      String customer, {
      bool delivered = false,
      String store = 's1',
    }) => CustomerOrder(id, {
      'lotKey': type == 'ホームケアセット'
          ? specialOrderHomeCareLotKey(itemId, name)
          : specialOrderNewProductLotKey(itemId, name),
      'itemId': itemId,
      'itemCode': itemId,
      'itemName': name,
      'customerCode': 'K$id',
      'customerName': customer,
      'storeId': store,
      'qty': 1,
      'delivered': delivered,
      'lottery': 'undecided',
    });

    // h1: 古いホームケア回（届く日を過ぎて未渡しあり）、h2: 今の受付中のホームケア、n1: 新商品の受付中
    SpecialOrderData build({bool h1Delivered = false}) => SpecialOrderData(
      {
        'items': [
          item('h1', 'ホームケアセット', 'セットA', -60, -50),
          item('h2', 'ホームケアセット', 'セットB', -5, 5),
          item('n1', '新規発注', '美容液', -5, 5),
        ],
      },
      [
        order('1', 'h1', 'ホームケアセット', 'セットA', '山田 太郎', delivered: h1Delivered),
        order('2', 'h2', 'ホームケアセット', 'セットB', '佐藤 花子'),
        order('3', 'n1', '新規発注', '美容液', '鈴木 次郎'),
      ],
    );

    const stores = [LegacyStore(id: 's1', code: '1', name: '新潟店')];

    Future<void> pump(
      WidgetTester tester,
      SpecialOrderData data, {
      int refreshSeq = 0,
    }) async {
      AppSession.email = 're.start.niigata@gmail.com';
      AppSession.orgId = 'o1';
      AppSession.role = 'admin';
      await tester.binding.setSurfaceSize(const Size(900, 2400));
      await tester.pumpWidget(
        app(
          CustomerOrderList(data: data, stores: stores, refreshSeq: refreshSeq),
        ),
      );
      await tester.pump();
    }

    testWidgets('「ホームケアセット」は状態のタブに関係なく全ての回を新しい順に出し、未渡しの回を目立たせる', (
      tester,
    ) async {
      await pump(tester, build());
      await tester.tap(find.text('ホームケアセット'));
      await tester.pump();
      final bands = tester
          .widgetList<RoundBand>(find.byType(RoundBand))
          .toList();
      expect(bands.length, 2);
      // 新しい順（届く日が遅い回が先）。
      expect(bands[0].round.arrival.isAfter(bands[1].round.arrival), isTrue);
      expect(bands[0].emphasize, isFalse);
      expect(bands[1].emphasize, isTrue);
      expect(find.text('鈴木 次郎'), findsNothing);
      expect(find.byType(RoundStateTabs), findsNothing);
      await tester.tap(find.text('その他'));
      await tester.pump();
      expect(find.byType(RoundBand), findsOneWidget);
      expect(find.text('すべて'), findsWidgets);
    });

    testWidgets('検索は全ての回・全ての状態が対象。姓名の空白は無視し、回と状態が出る', (tester) async {
      await pump(tester, build());
      // 受付中のタブにいない「山田 太郎」（未渡しありの回）を、空白なしで探せる。
      await tester.enterText(find.byType(TextField).first, '山田太郎');
      await tester.pump();
      expect(find.textContaining('山田 太郎'), findsOneWidget);
      expect(find.text('佐藤 花子'), findsNothing);
      expect(find.text('未渡しあり'), findsWidgets); // 状態の札
      expect(find.textContaining('着の回'), findsOneWidget); // 回の名前
      // 全角空白入りの検索文字でも同じ。
      await tester.enterText(find.byType(TextField).first, '山田　太郎');
      await tester.pump();
      expect(find.textContaining('山田 太郎'), findsOneWidget);
      // 商品名でも探せる。
      await tester.enterText(find.byType(TextField).first, 'セットB');
      await tester.pump();
      expect(find.textContaining('佐藤 花子'), findsOneWidget);
      expect(find.textContaining('山田 太郎'), findsNothing);
    });

    testWidgets('操作で状態が変わっても、見ているタブとカードは動かず、手動更新で整理される', (tester) async {
      await pump(tester, build());
      await tester.tap(find.text('未渡しあり 1'));
      await tester.pump();
      expect(find.textContaining('山田 太郎'), findsOneWidget);
      // 「渡した」にしたデータが届く（ストリームの更新に当たる）。
      await pump(tester, build(h1Delivered: true));
      expect(find.textContaining('山田 太郎'), findsOneWidget);
      expect(find.text('未渡しあり'), findsWidgets);
      // タブを切り替えると整理される。
      await tester.tap(find.text('受付中 1'));
      await tester.pump();
      await tester.tap(find.text('未渡しあり 0'));
      await tester.pump();
      expect(find.textContaining('山田 太郎'), findsNothing);
    });

    testWidgets('自動で選ばれたタブも、データが変わっても動かない', (tester) async {
      await pump(tester, build());
      expect(find.text('受付中'), findsWidgets);
      // 受付中の回が消えるデータになっても、表示中のタブは変わらない。
      await pump(
        tester,
        SpecialOrderData({
          'items': [item('h1', 'ホームケアセット', 'セットA', -60, -50)],
        }, const []),
      );
      final selected = tester
          .widgetList<ChoiceChip>(find.byType(ChoiceChip))
          .where((c) => c.selected)
          .length;
      expect(selected, 1);
      expect(find.text('受付中 0'), findsOneWidget);
      final chip = tester.widget<ChoiceChip>(
        find.byKey(const ValueKey('round-tab-open')),
      );
      expect(chip.selected, isTrue);
    });
  });

  group('顧客リストは商品ごと・受付期間ごとにまとめる', () {
    SpecialOrderData grouped({
      bool oldDelivered = false,
      bool emptyRound = false,
      bool extraOld = false,
    }) {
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
        int qty, {
        bool delivered = false,
        String store = 's1',
      }) => CustomerOrder(id, {
        'delivered': delivered,
        'lotKey': lotKey,
        'itemId': itemId,
        'itemCode': code,
        'itemName': name,
        'customerCode': 'K$id',
        'storeId': store,
        'qty': qty,
        'lottery': 'undecided',
      });
      return SpecialOrderData(
        {
          'items': [
            item('i1', '美容液', '100', -30, -20),
            item('i2', '美容液', '100', -5, 5),
            item('i3', '乳液', '200', -5, 5),
            if (emptyRound) item('i4', '乳液', '200', 20, 30),
          ],
        },
        [
          order('1', 'i1', a, '100', '美容液', 1, delivered: oldDelivered),
          order('2', 'i2', a, '100', '美容液', 2),
          order('3', 'i2', a, '100', '美容液', 3),
          order('4', 'i3', b, '200', '乳液', 4),
          if (extraOld) order('5', 'i1', a, '100', '美容液', 2, store: 's2'),
        ],
      );
    }

    Future<void> show(
      WidgetTester tester, {
      required bool superAdmin,
      bool oldDelivered = false,
      bool emptyRound = false,
      bool extraOld = false,
      List<LegacyStore> stores = const [],
    }) async {
      AppSession.email = superAdmin
          ? 're.start.niigata@gmail.com'
          : 's@example.com';
      AppSession.orgId = 'o1';
      AppSession.role = superAdmin ? 'admin' : 'member';
      await tester.binding.setSurfaceSize(const Size(900, 1600));
      await tester.pumpWidget(
        app(
          CustomerOrderList(
            data: grouped(
              oldDelivered: oldDelivered,
              emptyRound: emptyRound,
              extraOld: extraOld,
            ),
            stores: stores,
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('初めは受付中の回が開き、回の見出しの下に商品とお客様が並ぶ', (tester) async {
      await show(tester, superAdmin: true);
      // 受付中の回は1つ（美容液と乳液が同じ回）。届く日を過ぎて未渡しが残る回は「未渡しあり」。
      expect(find.textContaining('着の回'), findsOneWidget);
      expect(find.text('受付中 1'), findsOneWidget);
      expect(find.text('未渡しあり 1'), findsOneWidget);
      expect(find.text('終了 0'), findsOneWidget);
      expect(find.text('100　美容液'), findsOneWidget);
      expect(find.text('200　乳液'), findsOneWidget);
      expect(find.textContaining('締切まであと'), findsOneWidget);
      expect(find.textContaining('要発注'), findsOneWidget);
    });

    testWidgets('スタッフには回の要発注を出さない', (tester) async {
      await show(tester, superAdmin: false);
      expect(find.textContaining('着の回'), findsOneWidget);
      expect(find.textContaining('要発注'), findsNothing);
    });

    testWidgets('未渡しが残る回は終了に入れず、未渡しありの札で出す', (tester) async {
      await show(tester, superAdmin: true);
      await tester.tap(find.text('未渡しあり 1'));
      await tester.pump();
      expect(find.text('未渡しあり'), findsWidgets);
      expect(find.text('終了'), findsNothing);
      expect(find.text('受付中'), findsNothing);
    });

    testWidgets('未渡しが0の回だけ終了に入り、グレーで出る', (tester) async {
      await show(tester, superAdmin: true, oldDelivered: true);
      expect(find.text('未渡しあり 0'), findsOneWidget);
      await tester.tap(find.text('終了 1'));
      await tester.pump();
      expect(find.text('終了'), findsWidgets);
      expect(find.text('受付中'), findsNothing);
    });

    group('未渡しのお客様へ移る', () {
      const s1 = LegacyStore(id: 's1', code: '1', name: '新潟店');
      const s2 = LegacyStore(id: 's2', code: '2', name: '長岡店');

      Finder highlighted() => find.byWidgetPredicate(
        (w) =>
            w is AnimatedContainer &&
            (w.decoration as BoxDecoration?)?.color == Colors.amber.shade100,
      );

      testWidgets('1名なら、そのカードへ移って目立たせる', (tester) async {
        await show(tester, superAdmin: true, stores: [s1, s2]);
        await tester.tap(find.text('未渡しあり 1'));
        await tester.pump();
        expect(find.text('未渡しのお客様 1名'), findsWidgets);
        await tester.tap(find.text('未渡しのお客様 1名').first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(highlighted(), findsOneWidget);
        // 数秒後に元に戻る。
        await tester.pump(const Duration(seconds: 5));
        expect(highlighted(), findsNothing);
      });

      testWidgets('2名以上なら一覧が出て、選ぶと移り、一覧に戻れる', (tester) async {
        await show(tester, superAdmin: true, extraOld: true, stores: [s1, s2]);
        await tester.tap(find.text('未渡しあり 1'));
        await tester.pump();
        await tester.tap(find.text('未渡しのお客様 2名').first);
        await tester.pumpAndSettle();
        expect(find.text('まだ渡していないお客様　2名'), findsOneWidget);
        expect(find.textContaining('新潟店'), findsWidgets);
        expect(find.textContaining('長岡店'), findsWidgets);
        expect(find.textContaining('残り2個'), findsOneWidget);
        await tester.tap(find.textContaining('残り2個'));
        await tester.pumpAndSettle(const Duration(milliseconds: 100));
        expect(highlighted(), findsOneWidget);
        expect(find.text('一覧に戻る'), findsOneWidget);
        // 10秒たつと消える。
        await tester.pump(const Duration(seconds: 11));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('一覧に戻る'), findsNothing);
        // もう一度、一覧から選び直す。
        await tester.tap(find.text('未渡しのお客様 2名').first);
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('残り2個'));
        await tester.pumpAndSettle(const Duration(milliseconds: 100));
        await tester.tap(find.text('一覧に戻る'));
        await tester.pumpAndSettle();
        expect(find.text('まだ渡していないお客様　2名'), findsOneWidget);
      });

      testWidgets('見えないお店のお客様は、件数にも一覧にも出さない', (tester) async {
        AppSession.email = 's@example.com';
        AppSession.role = 'member';
        await show(tester, superAdmin: false, extraOld: true, stores: [s1]);
        await tester.tap(find.text('未渡しあり 1'));
        await tester.pump();
        expect(find.text('未渡しのお客様 1名'), findsWidgets);
        expect(find.text('未渡しのお客様 2名'), findsNothing);
      });

      testWidgets('対象が0名なら「未渡しのお客様0名」は出さない', (tester) async {
        // 閲覧できるお店がない（admin でも superAdmin でもない）場合。
        await show(tester, superAdmin: false, stores: const []);
        await tester.tap(find.text('未渡しあり 1'));
        await tester.pump();
        expect(find.textContaining('未渡しのお客様'), findsNothing);
      });
    });

    testWidgets('希望が0件の回も数え、「希望はまだありません」を出す', (tester) async {
      await show(tester, superAdmin: true, emptyRound: true);
      expect(find.text('受付中 1'), findsOneWidget);
      expect(find.text('次回 1'), findsOneWidget);
      await tester.tap(find.text('次回 1'));
      await tester.pump();
      expect(find.text('希望はまだありません'), findsOneWidget);
    });

    testWidgets('商品別に切り替えると、商品の見出しに数が出る', (tester) async {
      await show(tester, superAdmin: true);
      await tester.tap(find.text('商品別'));
      await tester.pump();
      expect(find.text('100　美容液'), findsOneWidget);
      expect(find.textContaining('希望 2件'), findsOneWidget);
    });

    testWidgets('スマホ幅（390）でも期間別・商品別が崩れない', (tester) async {
      await show(tester, superAdmin: true);
      await tester.binding.setSurfaceSize(const Size(390, 800));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('商品別'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('絞り込み'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('絞り込みは畳んであり、押すと開く。適用中は札で見える', (tester) async {
      await show(tester, superAdmin: true);
      expect(find.byType(DropdownButtonFormField<String?>), findsNothing);
      await tester.tap(find.text('絞り込み'));
      await tester.pump();
      expect(find.byType(DropdownButtonFormField<String?>), findsWidgets);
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
      // 先頭は美容液（2件）、次が乳液（1件）。
      await tester.tap(headers.at(0));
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
    expect(find.text('お金をもらった'), findsNothing);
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
    expect(find.text('お金をもらった'), findsNothing);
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

  group('発注期間の商品カードと回の帯', () {
    SpecialOrderData withHistory() {
      final base = data();
      final raw = Map<String, dynamic>.from(base.raw);
      raw['newProductLotOrders'] = {
        // 回が記録されている発注
        'lo_1': {
          'id': 'lo_1',
          'lotKey': key,
          'periodId': 'i1',
          'itemCode': '100',
          'lotCount': 1,
          'lotSize': 4,
          'qty': 4,
          'status': 'ordered',
          'orderedAt': Timestamp.fromDate(DateTime(2026, 11, 15, 10)),
        },
        // 回が分からない古い発注（推測で割り当てない）
        'lo_2': {
          'id': 'lo_2',
          'lotKey': key,
          'itemCode': '100',
          'lotCount': 1,
          'lotSize': 4,
          'qty': 4,
          'status': 'ordered',
          'orderedAt': Timestamp.fromDate(DateTime(2026, 11, 1, 10)),
        },
      };
      return SpecialOrderData(raw, base.orders);
    }

    Widget cardBody(SpecialOrderData d, {bool showPeriodList = true}) =>
        ProductPeriodCard(
          data: d,
          productKey: key,
          stores: const [],
          highlighted: false,
          showPeriodList: showPeriodList,
          onEditPeriod: (_) {},
          onDuplicatePeriod: (_) {},
          onDeletePeriod: (_) {},
          onEditLegacy: (_, _, _, _) {},
        );

    Widget card(SpecialOrderData d, {bool showPeriodList = true}) => app(
      SingleChildScrollView(child: cardBody(d, showPeriodList: showPeriodList)),
    );

    testWidgets('要発注は大きなバッジ。内訳と副操作は畳んである', (tester) async {
      await tester.pumpWidget(card(data()));
      expect(find.text('要発注 5個'), findsOneWidget);
      expect(find.text('発注した'), findsOneWidget);
      // 内訳は畳んである。
      expect(find.textContaining('まだ渡していない希望'), findsNothing);
      await tester.tap(find.text('くわしい数（内訳）'));
      await tester.pumpAndSettle();
      expect(find.textContaining('まだ渡していない希望'), findsOneWidget);
      // 副操作はメニューの中。
      expect(find.text('1ロット個数を変更'), findsNothing);
      expect(find.text('店にある数を直す'), findsNothing);
      await tester.tap(find.byTooltip('その他の操作').first);
      await tester.pumpAndSettle();
      expect(find.text('1ロット個数を変更'), findsOneWidget);
      expect(find.text('店にある数を直す'), findsOneWidget);
    });

    testWidgets('0個の商品は1行に縮め、タップで開く', (tester) async {
      await tester.pumpWidget(card(data(lost: true)));
      expect(find.text('発注は不要'), findsOneWidget);
      expect(find.text('発注した'), findsNothing);
      await tester.tap(find.textContaining('美容液'));
      await tester.pumpAndSettle();
      expect(find.text('発注した'), findsOneWidget);
    });

    testWidgets('発注履歴に回を明記し、回が分からない分は「回の指定なし」', (tester) async {
      await tester.pumpWidget(card(withHistory()));
      // 発注済みで足りているので0個扱い。1行に縮んでいるのを開く。
      await tester.tap(find.textContaining('美容液'));
      await tester.pumpAndSettle();
      expect(find.textContaining('11/15発注｜'), findsOneWidget);
      expect(find.textContaining('受付分'), findsOneWidget);
      expect(find.textContaining('11/1発注｜回の指定なし'), findsOneWidget);
      // 届いた・取消は、届いた=ボタン、取消=メニューの中。
      expect(find.text('届いた'), findsNWidgets(2));
      expect(find.text('発注取消'), findsNothing);
    });

    for (final width in [390.0, 1200.0]) {
      testWidgets('幅${width.toInt()}でも商品カードと顧客カードが崩れない', (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 900));
        await tester.pumpWidget(card(withHistory()));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(
          app(
            ListView(
              children: [
                cardBody(withHistory(), showPeriodList: false),
                CustomerOrderRow(
                  order: CustomerOrder('c9', {
                    'customerCode': '12345',
                    'customerName': 'とても長い名前のお客様ですとても長い名前',
                    'storeName': '春日山店',
                    'staffName': 'スタッフ',
                    'qty': 12,
                    'reserved': true,
                    'reservedByName': '管理者',
                  }),
                  isSuperAdmin: true,
                  onFlag: (_, _) {},
                  onLottery: (_) {},
                  onEdit: () {},
                  onDelete: () {},
                ),
              ],
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('取っておいた'), findsOneWidget);
        expect(find.text('渡した'), findsOneWidget);
        expect(find.text('お金をもらった'), findsNothing);
      });
    }

    testWidgets('顧客カードの削除は︙メニューの中にあり、操作の記録は畳んである', (tester) async {
      await tester.pumpWidget(
        app(
          CustomerOrderRow(
            order: CustomerOrder('c9', {
              'customerCode': '1',
              'qty': 3,
              'reserved': true,
              'reservedByName': '管理者',
            }),
            isSuperAdmin: true,
            onFlag: (_, _) {},
            onLottery: (_) {},
            onEdit: () {},
            onDelete: () {},
          ),
        ),
      );
      expect(find.text('削除'), findsNothing);
      expect(find.textContaining('の操作:'), findsNothing);
      await tester.tap(find.byTooltip('その他の操作'));
      await tester.pumpAndSettle();
      expect(find.text('削除'), findsOneWidget);
      expect(find.text('編集'), findsOneWidget);
    });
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
          // 乳液と化粧水液は同じ回（受付中）。美容液は2回、これから。
          item('a', '新規発注', '200', '乳液', -3, 5, 15),
          item('a2', '新規発注', '210', '美白液', -3, 5, 15),
          item('b', '新規発注', '100', '美容液', 10, 20, 30),
          item('b2', '新規発注', '100', '美容液', 40, 50, 60),
          item('c', '特別発注', '300', '化粧水', -30, -20, -10),
        ],
      }, []);
    }

    test('1商品1行。回は商品の中に並び、状態は日付から決まる', () {
      final all = buildScheduleProducts(schedule(), jstDate(DateTime.now()));
      expect([for (final p in all) p.code], ['100', '200', '210', '300']);
      expect(all.first.rounds.length, 2);
      expect(
        all.first.rounds.every((r) => r.state == RoundState.upcoming),
        isTrue,
      );
      expect(all[1].rounds.single.state, RoundState.open);
      expect(all.last.rounds.single.state, RoundState.done);
    });

    test('同じ回の商品は1つにまとまる', () {
      final all = buildScheduleProducts(schedule(), jstDate(DateTime.now()));
      final groups = groupBySignature(
        filterScheduleProducts(
          all,
          states: {RoundState.open, RoundState.upcoming},
        ),
      );
      expect(groups.length, 2);
      expect(
        [for (final g in groups) g.map((p) => p.code).toList()],
        [
          ['100'],
          ['200', '210'],
        ],
      );
    });

    testWidgets('初めは終了を除いて出し、状態の絞り込みで足せる', (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1600));
      await tester.pumpWidget(
        MaterialApp(home: SpecialOrderSchedulePage(data: schedule())),
      );
      expect(find.text('美容液'), findsOneWidget);
      expect(find.text('乳液'), findsOneWidget);
      expect(find.text('美白液'), findsOneWidget);
      expect(find.text('化粧水'), findsNothing);
      // 全行の「これから」ではなく、見出しにあと○日が出る。
      expect(find.textContaining('受付開始まであと'), findsWidgets);
      expect(find.textContaining('締切まであと'), findsOneWidget);
      expect(find.text('2商品が同じ回'), findsOneWidget);
      await tester.tap(find.byTooltip('状態で絞り込む'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('終了').last);
      await tester.pumpAndSettle();
      expect(find.text('化粧水'), findsOneWidget);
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
      // 届く日の▼の横に日付が出る（乳液は15日後）。
      final d = jstDate(DateTime.now()).add(const Duration(days: 15));
      expect(find.text('${d.month}/${d.day}着'), findsWidgets);
      expect(find.byIcon(Icons.inventory_2_outlined), findsWidgets);
      // 凡例は1行（帯・箱・赤線・色）。赤線の上に「今日 M/D」。
      expect(find.byKey(const ValueKey('calendar-legend')), findsOneWidget);
      expect(find.text('帯＝受付期間'), findsOneWidget);
      expect(find.text('箱＝届く日'), findsOneWidget);
      expect(find.text('赤線＝今日'), findsOneWidget);
      final t = jstDate(DateTime.now());
      expect(find.text('今日 ${t.month}/${t.day}'), findsOneWidget);
      // 受付期間は帯の中、入らなければ帯の下に出る（どちらも省略しない）。
      expect(find.textContaining('受付 '), findsWidgets);
    });

    group('未渡しのお客様へ移る（スケジュール）', () {
      const s1 = LegacyStore(id: 's1', code: '1', name: '新潟店');
      SpecialOrderData withPending() {
        final today = jstDate(DateTime.now());
        final lotKey = specialOrderNewProductLotKey('300', '化粧水');
        CustomerOrder order(String id, String store) => CustomerOrder(id, {
          'lotKey': lotKey,
          'itemId': 'c',
          'itemCode': '300',
          'itemName': '化粧水',
          'customerCode': 'K$id',
          'storeId': store,
          'qty': 1,
          'lottery': 'undecided',
        });
        return SpecialOrderData(
          {
            'items': [
              {
                'id': 'c',
                'type': '特別発注',
                'name': '化粧水',
                'code': '300',
                'salesStart': day(today.add(const Duration(days: -30))),
                'salesEnd': day(today.add(const Duration(days: -20))),
                'arrival': day(today.add(const Duration(days: -10))),
              },
            ],
          },
          [order('1', 's1'), order('2', 's1')],
        );
      }

      Future<List<List<String>>> pump(
        WidgetTester tester, {
        required bool calendar,
      }) async {
        AppSession.email = 're.start.niigata@gmail.com';
        await tester.binding.setSurfaceSize(const Size(900, 1600));
        final focused = <List<String>>[];
        await tester.pumpWidget(
          MaterialApp(
            home: SpecialOrderSchedulePage(
              data: withPending(),
              stores: const [s1],
              onFocusOrders: (orders, _) =>
                  focused.add([for (final o in orders) o.id]),
            ),
          ),
        );
        if (calendar) {
          await tester.tap(find.text('カレンダー'));
          await tester.pump();
        }
        return focused;
      }

      testWidgets('表: 回の「未渡しのお客様 2名 ＞」から一覧を出して選べる', (tester) async {
        final focused = await pump(tester, calendar: false);
        expect(find.text('未渡しのお客様 2名'), findsOneWidget);
        expect(find.byIcon(Icons.chevron_right), findsWidgets);
        await tester.tap(find.text('未渡しのお客様 2名'));
        await tester.pumpAndSettle();
        expect(find.text('まだ渡していないお客様　2名'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('pending-1')));
        await tester.pumpAndSettle();
        expect(focused.single, ['1']);
      });

      testWidgets('カレンダー: 箱をタップして同じ一覧を出せる', (tester) async {
        final focused = await pump(tester, calendar: true);
        final box = find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey &&
              (w.key as ValueKey).value.toString().startsWith('calendar-box-'),
        );
        expect(box, findsOneWidget);
        // 過ぎた日は左に外れているので、横にスクロールして出す。
        await tester.ensureVisible(box);
        await tester.pump();
        await tester.tap(box);
        await tester.pumpAndSettle();
        expect(find.text('まだ渡していないお客様　2名'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('pending-2')));
        await tester.pumpAndSettle();
        expect(focused.single, ['2']);
      });

      testWidgets('見えないお店だけなら「未渡しのお客様0名」は出さない', (tester) async {
        AppSession.email = 's@example.com';
        AppSession.role = 'member';
        await tester.binding.setSurfaceSize(const Size(900, 1600));
        await tester.pumpWidget(
          MaterialApp(
            home: SpecialOrderSchedulePage(
              data: withPending(),
              stores: const [LegacyStore(id: 'zz', code: '9', name: '他店')],
              onFocusOrders: (_, _) {},
            ),
          ),
        );
        expect(find.text('未渡しのお客様 0名'), findsNothing);
      });
    });

    group('カレンダーの段分けと表示位置', () {
      // 同じ商品に、受付期間・点線・「M/D着」が重なる回がある。
      SpecialOrderData crowded() {
        final today = jstDate(DateTime.now());
        Map<String, dynamic> item(String id, int from, int to, int arrive) => {
          'id': id,
          'type': '新規発注',
          'name': '美容液',
          'code': '100',
          'salesStart': day(today.add(Duration(days: from))),
          'salesEnd': day(today.add(Duration(days: to))),
          'arrival': day(today.add(Duration(days: arrive))),
        };
        return SpecialOrderData({
          'items': [
            // 左端（今日の14日前）をまたぐ帯。
            item('a', -30, -10, 2),
            // 届く日が、次の回の受付期間の中に入る。
            item('b', -3, 4, 20),
            item('c', 10, 14, 30),
            item('d', 12, 16, 25),
          ],
        }, []);
      }

      Future<void> show(WidgetTester tester, {double width = 900}) async {
        await tester.binding.setSurfaceSize(Size(width, 1200));
        await tester.pumpWidget(
          MaterialApp(home: SpecialOrderSchedulePage(data: crowded())),
        );
        await tester.tap(find.text('カレンダー'));
        await tester.pump();
      }

      Rect rect(WidgetTester tester, String key) =>
          tester.getRect(find.byKey(ValueKey(key)));

      test('重なる回は別の段になり、離れた回は同じ段', () {
        final first = DateTime.utc(2026, 1, 1);
        double x(DateTime d) => d.difference(first).inDays * 10.0;
        double cx(DateTime d) => x(d) + 5;
        ScheduleRound round(int from, int to, int arrive) => ScheduleRound(
          start: first.add(Duration(days: from)),
          end: first.add(Duration(days: to)),
          arrival: first.add(Duration(days: arrive)),
          state: RoundState.open,
        );
        List<int> lanes(List<ScheduleRound> rounds) =>
            calendarLanes(rounds, x: x, cx: cx, dayW: 10, textWidth: (t) => 80);
        expect(lanes([round(0, 5, 10), round(8, 12, 20)]), [0, 1]);
        expect(lanes([round(0, 5, 10), round(40, 45, 50)]), [0, 0]);
      });

      testWidgets('文字・帯・点線・箱が重ならず、重なる商品は行が高い', (tester) async {
        await show(tester);
        final p = buildScheduleProducts(
          crowded(),
          jstDate(DateTime.now()),
        ).single;
        final tags = [
          for (var i = 0; i < p.rounds.length; i++) '${p.productKey}-$i',
        ];
        final parts = <String, List<Rect>>{};
        for (final t in tags) {
          parts[t] = [
            rect(tester, 'cal-bar-$t'),
            rect(tester, 'cal-box-$t'),
            if (find.byKey(ValueKey('cal-dash-$t')).evaluate().isNotEmpty)
              rect(tester, 'cal-dash-$t'),
            rect(tester, 'cal-range-$t'),
          ];
        }
        bool overlap(Rect a, Rect b) => a.deflate(0.5).overlaps(b.deflate(0.5));
        for (var i = 0; i < tags.length; i++) {
          for (var j = i + 1; j < tags.length; j++) {
            for (final a in parts[tags[i]]!) {
              for (final b in parts[tags[j]]!) {
                expect(
                  overlap(a, b),
                  isFalse,
                  reason: '${tags[i]} と ${tags[j]}',
                );
              }
            }
          }
          // 同じ回の中。受付期間の文字は帯の中に出ることがあるので、帯とは比べない。
          final own = parts[tags[i]]!;
          final bar = own[0], box = own[1], range = own.last;
          expect(overlap(bar, box), isFalse);
          expect(overlap(range, box), isFalse);
          if (own.length == 4) {
            expect(overlap(own[2], box), isFalse);
            expect(overlap(own[2], range), isFalse);
          }
        }
        // 段が分かれた分、1商品の行が高くなる（1段なら50）。
        final rows = {for (final t in tags) rect(tester, 'cal-bar-$t').top};
        expect(rows.length, greaterThan(1));
      });

      testWidgets('初めは今日の14日前が左端。「今日」は画面の端で切れない', (tester) async {
        await show(tester);
        final dayW = (900 - 112) / 60;
        final line = rect(tester, 'calendar-today-line');
        // 左端（x=112）から14日分あとに赤線がある。
        expect(line.center.dx - 112, closeTo(14 * dayW + dayW / 2, 2));
        final label = rect(tester, 'calendar-today');
        expect(label.left, greaterThanOrEqualTo(112));
        expect(label.right, lessThanOrEqualTo(900));
        // 横に大きくスクロールしても、見えている範囲に収まる。
        final scroll = find.byType(SingleChildScrollView).last;
        await tester.drag(scroll, const Offset(-3000, 0));
        await tester.pump();
        final moved = rect(tester, 'calendar-today');
        expect(moved.left, greaterThanOrEqualTo(112));
        expect(moved.right, lessThanOrEqualTo(900));
        await tester.drag(scroll, const Offset(6000, 0));
        await tester.pump();
        final back = rect(tester, 'calendar-today');
        expect(back.left, greaterThanOrEqualTo(112));
        expect(back.right, lessThanOrEqualTo(900));
      });

      // 画面の外にかかる回と、過去の未渡しがある商品。
      SpecialOrderData offscreen() {
        final today = jstDate(DateTime.now());
        Map<String, dynamic> item(String id, int from, int to, int arrive) => {
          'id': id,
          'type': '新規発注',
          'name': '美容液',
          'code': '100',
          'salesStart': day(today.add(Duration(days: from))),
          'salesEnd': day(today.add(Duration(days: to))),
          'arrival': day(today.add(Duration(days: arrive))),
        };
        final key = specialOrderNewProductLotKey('100', '美容液');
        CustomerOrder order(String id, String itemId) => CustomerOrder(id, {
          'lotKey': key,
          'itemId': itemId,
          'itemCode': '100',
          'itemName': '美容液',
          'customerCode': 'K$id',
          'storeId': 's1',
          'qty': 1,
          'lottery': 'undecided',
        });
        return SpecialOrderData(
          {
            'items': [
              // 帯も箱も、はるか過去（画面の左の外）。未渡しが2名。
              item('p', -80, -70, -60),
              // 帯は画面の左の外、箱だけ見える。未渡しが1名。
              item('q', -40, -25, -10),
              item('b', -3, 4, 20),
              // 帯は見えるが、箱は画面の右の外。
              item('c', 5, 10, 80),
            ],
          },
          [order('1', 'p'), order('2', 'p'), order('3', 'q')],
        );
      }

      Future<void> showOff(WidgetTester tester) async {
        AppSession.email = 're.start.niigata@gmail.com';
        await tester.binding.setSurfaceSize(const Size(900, 1200));
        await tester.pumpWidget(
          MaterialApp(
            home: SpecialOrderSchedulePage(
              data: offscreen(),
              stores: const [LegacyStore(id: 's1', code: '1', name: '新潟店')],
              onFocusOrders: (_, _) {},
            ),
          ),
        );
        await tester.tap(find.text('カレンダー'));
        await tester.pump();
      }

      testWidgets('画面の外の回は出さない。箱だけ見える回は受付期間も出す', (tester) async {
        await showOff(tester);
        final p = buildScheduleProducts(
          offscreen(),
          jstDate(DateTime.now()),
        ).single;
        final k = p.productKey;
        // 並びは開始日順: 0=過去の回、1=箱だけ見える回、2=今の回、3=箱が右の外の回。
        expect(find.byKey(ValueKey('cal-bar-$k-0')), findsNothing);
        expect(find.byKey(ValueKey('cal-box-$k-0')), findsNothing);
        expect(find.byKey(ValueKey('cal-range-$k-0')), findsNothing);
        // 箱だけ見える回: 帯は出さず、「受付 M/D〜M/D」を出す。
        expect(find.byKey(ValueKey('cal-bar-$k-1')), findsNothing);
        expect(find.byKey(ValueKey('cal-box-$k-1')), findsOneWidget);
        expect(find.byKey(ValueKey('cal-dash-$k-1')), findsNothing);
        final range = rect(tester, 'cal-range-$k-1');
        expect(range.left, greaterThanOrEqualTo(112));
        expect(range.right, lessThanOrEqualTo(900));
        // 帯は見えるが箱が右の外の回: 点線の切れ端を出さない。
        expect(find.byKey(ValueKey('cal-bar-$k-3')), findsOneWidget);
        expect(find.byKey(ValueKey('cal-dash-$k-3')), findsNothing);
      });

      testWidgets('帯も箱も見えない回は、受付期間の文字も出さない', (tester) async {
        final today = jstDate(DateTime.now());
        Map<String, dynamic> item(String id, int from, int to, int arrive) => {
          'id': id,
          'type': '新規発注',
          'name': '美容液',
          'code': '100',
          'salesStart': day(today.add(Duration(days: from))),
          'salesEnd': day(today.add(Duration(days: to))),
          'arrival': day(today.add(Duration(days: arrive))),
        };
        final data = SpecialOrderData({
          'items': [
            // 帯は画面の左の外、箱は右の外（間の点線だけが画面を横切る）。
            item('e', -45, -35, 80),
            item('b', -3, 4, 20),
          ],
        }, []);
        await tester.binding.setSurfaceSize(const Size(900, 1200));
        await tester.pumpWidget(
          MaterialApp(home: SpecialOrderSchedulePage(data: data)),
        );
        await tester.tap(find.text('カレンダー'));
        await tester.pump();
        final k = buildScheduleProducts(data, today).single.productKey;
        // 並びは開始日順: 0=見えない回、1=今の回。
        expect(find.byKey(ValueKey('cal-bar-$k-0')), findsNothing);
        expect(find.byKey(ValueKey('cal-box-$k-0')), findsNothing);
        expect(find.byKey(ValueKey('cal-dash-$k-0')), findsNothing);
        expect(find.byKey(ValueKey('cal-range-$k-0')), findsNothing);
        // 今の回は出ている。
        expect(find.byKey(ValueKey('cal-bar-$k-1')), findsOneWidget);
        expect(find.byKey(ValueKey('cal-range-$k-1')), findsOneWidget);
        // 横にスクロールしても、見えない回の文字だけが残ることはない。
        final scroll = find.byType(SingleChildScrollView).last;
        for (final dx in [-300.0, -300.0, 900.0]) {
          await tester.drag(scroll, Offset(dx, 0));
          await tester.pump();
          for (var i = 0; i < 2; i++) {
            final hasText = find
                .byKey(ValueKey('cal-range-$k-$i'))
                .evaluate()
                .isNotEmpty;
            final hasBar = find
                .byKey(ValueKey('cal-bar-$k-$i'))
                .evaluate()
                .isNotEmpty;
            final hasBox = find
                .byKey(ValueKey('cal-box-$k-$i'))
                .evaluate()
                .isNotEmpty;
            if (hasText) expect(hasBar || hasBox, isTrue, reason: '回$i');
          }
        }
      });

      testWidgets('初期表示で右端に寄っても、見えない回の受付期間の文字だけが残らない', (tester) async {
        // 実データに近い並び: 最後の「届く日」が今日の近くで、スクロール幅の余りが小さい。
        final today = jstDate(DateTime.now());
        Map<String, dynamic> item(
          String id,
          String name,
          int from,
          int to,
          int arrive,
        ) => {
          'id': id,
          'type': '新規発注',
          'name': name,
          'code': name,
          'salesStart': day(today.add(Duration(days: from))),
          'salesEnd': day(today.add(Duration(days: to))),
          'arrival': day(today.add(Duration(days: arrive))),
        };
        // 未渡しのお客様がいる回は、終了にならず、カレンダーに出る。
        CustomerOrder order(String id, String itemId, String name) =>
            CustomerOrder(id, {
              'lotKey': specialOrderNewProductLotKey(name, name),
              'itemId': itemId,
              'itemCode': name,
              'itemName': name,
              'customerCode': 'K$id',
              'storeId': 's1',
              'qty': 1,
              'lottery': 'undecided',
            });
        final data = SpecialOrderData(
          {
            'items': [
              item('c', 'セットC', -41, -33, -25),
              item('d', 'セットD', -41, -33, -25),
              item('x', '美容液', -10, -3, 3),
            ],
          },
          [order('1', 'c', 'セットC'), order('2', 'd', 'セットD')],
        );
        await tester.binding.setSurfaceSize(const Size(700, 1200));
        await tester.pumpWidget(
          MaterialApp(home: SpecialOrderSchedulePage(data: data)),
        );
        await tester.tap(find.text('カレンダー'));
        await tester.pump();
        await tester.pump();
        await tester.pump();
        final viewport = tester.getRect(
          find.byType(SingleChildScrollView).last,
        );
        for (final f
            in find
                .byWidgetPredicate(
                  (w) =>
                      w.key is ValueKey &&
                      (w.key as ValueKey).value.toString().startsWith(
                        'cal-range-',
                      ),
                )
                .evaluate()) {
          final key = (f.widget.key as ValueKey).value.toString();
          final tag = key.substring('cal-range-'.length);
          final r = tester.getRect(find.byKey(ValueKey(key)));
          final bar = find.byKey(ValueKey('cal-bar-$tag'));
          final box = find.byKey(ValueKey('cal-box-$tag'));
          bool seen(Finder fd) =>
              fd.evaluate().isNotEmpty && tester.getRect(fd).overlaps(viewport);
          expect(
            seen(bar) || seen(box),
            isTrue,
            reason: '$key の帯も箱も画面に見えていない（文字 $r、画面 $viewport）',
          );
        }
        // 逆に、実際に見えている回は、ちゃんと描かれている（画面の位置がずれていない）。
        final scroll = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        final visibleBars = [
          for (final e in find.byType(Container).evaluate())
            if (e.widget.key is ValueKey &&
                (e.widget.key as ValueKey).value.toString().startsWith(
                  'cal-bar-',
                ) &&
                tester.getRect(find.byWidget(e.widget)).overlaps(viewport))
              e,
        ];
        expect(
          visibleBars.length,
          3,
          reason: '3商品の帯が全部見える位置（実際の位置 ${scroll.position.pixels}）',
        );
      });

      testWidgets('箱が左端で欠けていて帯も見えない回は、受付期間の文字を出さない', (tester) async {
        final today = jstDate(DateTime.now());
        Map<String, dynamic> item(
          String id,
          String name,
          int from,
          int to,
          int arrive,
        ) => {
          'id': id,
          'type': '新規発注',
          'name': name,
          'code': name,
          'salesStart': day(today.add(Duration(days: from))),
          'salesEnd': day(today.add(Duration(days: to))),
          'arrival': day(today.add(Duration(days: arrive))),
        };
        CustomerOrder order(String id, String itemId, String name) =>
            CustomerOrder(id, {
              'lotKey': specialOrderNewProductLotKey(name, name),
              'itemId': itemId,
              'itemCode': name,
              'itemName': name,
              'customerCode': 'K$id',
              'storeId': 's1',
              'qty': 1,
              'lottery': 'undecided',
            });
        final data = SpecialOrderData(
          {
            'items': [
              // 帯は左の外。届く日の箱が、見えている範囲の左端にかかって欠けている。
              item('e', 'セットC', -45, -35, -16),
              // 右の方まで使う回があって、横の幅は十分にある。
              item('f', '美容液', -3, 4, 80),
            ],
          },
          [order('1', 'e', 'セットC')],
        );
        await tester.binding.setSurfaceSize(const Size(900, 1200));
        await tester.pumpWidget(
          MaterialApp(home: SpecialOrderSchedulePage(data: data)),
        );
        await tester.tap(find.text('カレンダー'));
        await tester.pump();
        await tester.pump();
        final c = buildScheduleProducts(
          data,
          today,
        ).firstWhere((p) => p.name == 'セットC');
        final k = c.productKey;
        final viewport = tester.getRect(
          find.byType(SingleChildScrollView).last,
        );
        // 箱は欠けて見えているが、文字は出ない。
        final box = find.byKey(ValueKey('cal-box-$k-0'));
        expect(box, findsOneWidget);
        final r = tester.getRect(box);
        expect(r.left < viewport.left && r.right > viewport.left, isTrue);
        expect(find.byKey(ValueKey('cal-bar-$k-0')), findsNothing);
        expect(find.byKey(ValueKey('cal-range-$k-0')), findsNothing);
      });

      testWidgets('画面の左の外にある過去の未渡しは、商品名の下にまとめて出す', (tester) async {
        await showOff(tester);
        final p = buildScheduleProducts(
          offscreen(),
          jstDate(DateTime.now()),
        ).single;
        final link = find.byKey(ValueKey('calendar-past-${p.productKey}'));
        expect(link, findsOneWidget);
        // 過去の回（2名）だけ。箱が見えている回の1名は含めない。
        expect(
          find.descendant(of: link, matching: find.text('未渡し 2名')),
          findsOneWidget,
        );
        await tester.tap(link);
        await tester.pumpAndSettle();
        expect(find.text('まだ渡していないお客様　2名'), findsOneWidget);
      });

      testWidgets('横にスクロールすると、見えている回で作り直す', (tester) async {
        await showOff(tester);
        final p = buildScheduleProducts(
          offscreen(),
          jstDate(DateTime.now()),
        ).single;
        final k = p.productKey;
        final scroll = find.byType(SingleChildScrollView).last;
        // 左に戻すと、過去の回が出て、まとめの表示は消える。
        await tester.drag(scroll, const Offset(6000, 0));
        await tester.pump();
        expect(find.byKey(ValueKey('cal-bar-$k-0')), findsOneWidget);
        expect(find.byKey(ValueKey('calendar-past-$k')), findsNothing);
        // 右に進めると、今の回は外れ、過去の未渡しがまとまる。
        await tester.drag(scroll, const Offset(-6000, 0));
        await tester.pump();
        expect(find.byKey(ValueKey('cal-bar-$k-2')), findsNothing);
        expect(find.byKey(ValueKey('calendar-past-$k')), findsOneWidget);
      });

      testWidgets('左端をまたぐ帯の「受付 M/D〜M/D」は、見えている部分に出る', (tester) async {
        await show(tester);
        final p = buildScheduleProducts(
          crowded(),
          jstDate(DateTime.now()),
        ).single;
        final t = '${p.productKey}-0';
        final bar = rect(tester, 'cal-bar-$t');
        final range = rect(tester, 'cal-range-$t');
        // 帯は左端（x=112）より左から始まり、右は画面の中。
        expect(bar.left, lessThan(112));
        expect(bar.right, greaterThan(112));
        // 文字は切れずに、見えている範囲の中にある。
        expect(range.left, greaterThanOrEqualTo(112));
        expect(range.right, lessThanOrEqualTo(900));
      });
    });

    testWidgets('スマホ幅でカレンダーを出しても、左端が切れず崩れない', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 800));
      await tester.pumpWidget(
        MaterialApp(home: SpecialOrderSchedulePage(data: schedule())),
      );
      // 初めは「表」。
      expect(find.text('受付開始まであと1日'), findsNothing);
      await tester.tap(find.text('カレンダー'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('帯＝受付期間'), findsOneWidget);
    });

    test('届く日を過ぎても未渡しが残る商品は、終了でなく未渡しありになる', () {
      final today = jstDate(DateTime.now());
      final lotKey = specialOrderNewProductLotKey('300', '化粧水');
      CustomerOrder order(bool delivered) => CustomerOrder('o', {
        'lotKey': lotKey,
        'itemId': 'c',
        'itemCode': '300',
        'itemName': '化粧水',
        'customerCode': 'K1',
        'storeId': 's1',
        'qty': 1,
        'delivered': delivered,
        'lottery': 'undecided',
      });
      SpecialOrderData withOrder(bool delivered) => SpecialOrderData(
        {
          'items': [
            {
              'id': 'c',
              'type': '特別発注',
              'name': '化粧水',
              'code': '300',
              'salesStart': day(today.add(const Duration(days: -30))),
              'salesEnd': day(today.add(const Duration(days: -20))),
              'arrival': day(today.add(const Duration(days: -10))),
            },
          ],
        },
        [order(delivered)],
      );
      expect(
        buildScheduleProducts(
          withOrder(false),
          today,
        ).single.rounds.single.state,
        RoundState.unhanded,
      );
      expect(
        buildScheduleProducts(
          withOrder(true),
          today,
        ).single.rounds.single.state,
        RoundState.done,
      );
    });

    testWidgets('スマホ幅（390）でも表とカレンダーが崩れない', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 800));
      await tester.pumpWidget(
        MaterialApp(home: SpecialOrderSchedulePage(data: schedule())),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('カレンダー'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    test('PDFが作れる（A4横・同じ回の商品はまとめる）', () async {
      final today = jstDate(DateTime.now());
      final bytes = await buildSchedulePdf(
        buildScheduleProducts(schedule(), today),
        today: today,
        regular: pw.Font.helvetica(),
        bold: pw.Font.helveticaBold(),
        madeOn: '2026/12/22',
        condition: 'test',
      );
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    });
  });
}
