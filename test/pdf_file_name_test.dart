import 'package:flutter_test/flutter_test.dart';
import 'package:multi_store_inventory_rebuild/core/pdf_file_name.dart';

void main() {
  test('対象期間の終了月を使い、月はゼロ埋めしない', () {
    expect(
      buildPdfFileName(
        documentType: '受領書',
        storeName: '大形店',
        periodEnd: DateTime(2026, 12),
        issuedAt: DateTime(2027, 1, 5),
      ),
      '受領書_大形店_2026年12月.pdf',
    );
    expect(
      buildPdfFileName(
        documentType: '請求書',
        storeName: '大形店',
        periodEnd: DateTime(2026, 3, 31),
      ),
      '請求書_大形店_2026年3月.pdf',
    );
  });

  test('対象期間がない書類は発行日時の日本時間の年月を使う', () {
    String name(DateTime issuedAt) => buildPdfFileName(
      documentType: '発注表',
      storeName: '大形店',
      issuedAt: issuedAt,
    );
    // UTC 2026-12-31 15:00 は日本時間 2027-01-01 00:00。
    expect(name(DateTime.utc(2026, 12, 31, 15)), '発注表_大形店_2027年1月.pdf');
    expect(name(DateTime.utc(2026, 12, 31, 14, 59)), '発注表_大形店_2026年12月.pdf');
  });

  test('ファイル名に使えない文字を除く', () {
    expect(
      buildPdfFileName(
        documentType: '請求書',
        storeName: r' A\B/C:D*E?F"G<H>I|J ',
        periodEnd: DateTime(2026, 12),
      ),
      '請求書_ABCDEFGHIJ_2026年12月.pdf',
    );
    expect(
      buildPdfFileName(
        documentType: '請求書',
        storeName: '//',
        periodEnd: DateTime(2026, 12),
      ),
      '請求書_店舗名未設定_2026年12月.pdf',
    );
  });

  test('複数店舗をまとめた書類は全店舗', () {
    expect(pdfStoreLabel(['大形店', '大形店']), '大形店');
    expect(pdfStoreLabel(['大形店', '本店']), '全店舗');
    expect(pdfStoreLabel([]), '全店舗');
  });

  test('保存されている対象月を読み取る', () {
    expect(pdfBillingMonth('202612'), DateTime(2026, 12));
    expect(pdfBillingMonth(''), isNull);
    expect(pdfBillingMonth('202613'), isNull);
    expect(pdfBillingMonth('2026-1'), isNull);
  });

  test('保存済みの完了書類は受領書と領収書を区別する', () {
    String type(
      String savedFileName, {
      String documentKind = '',
      String billingMode = '',
      bool isShuryoshuu = false,
    }) => pdfCompletionDocumentType(
      savedFileName: savedFileName,
      documentKind: documentKind,
      billingMode: billingMode,
      isShuryoshuu: isShuryoshuu,
    );
    expect(type('領収書_202612_大形店_R-1.pdf'), '領収書');
    expect(type('任意受領書_大形店_R-1.pdf'), '受領書');
    expect(type('受領書_大形店_2026年12月.pdf', isShuryoshuu: true), '受領書');
    expect(type('', billingMode: 'monthly_shuryoshuu'), '領収書');
    expect(type('', documentKind: 'receipt'), '受領書');
    expect(type('', isShuryoshuu: true), '領収書');
  });

  test('表示ページへファイル名を欠けずに渡す', () {
    const blob = 'blob:https://example.com/1234';
    const name = '請求書_A&B店 #1+2_2026年12月.pdf';
    final fragment = Uri.parse(pdfViewerPageUrl(blob, name)).fragment;
    expect(Uri.splitQueryString(fragment), {'url': blob, 'name': name});
  });
}
