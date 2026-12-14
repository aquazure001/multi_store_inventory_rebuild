// ─────────────────────────────────────────────
// PDFファイル名の共通ルール
// 形式: {書類種別}_{店舗名}_{西暦}年{月}月.pdf
// ─────────────────────────────────────────────
// ブラウザ専用ライブラリに依存させないこと（単体テストをVMで実行するため）。

const String pdfAllStoresLabel = '全店舗';

/// PDFの保存ファイル名を作る。
///
/// [periodEnd] は対象期間の終了月（暦の日付としてそのまま使う）。
/// 対象期間がない書類は [issuedAt]（発行日時）を渡し、日本時間の年月を使う。
String buildPdfFileName({
  required String documentType,
  required String storeName,
  DateTime? periodEnd,
  DateTime? issuedAt,
}) {
  final date =
      periodEnd ??
      (issuedAt ?? DateTime.now()).toUtc().add(const Duration(hours: 9));
  final store = _sanitizePdfNamePart(storeName);
  return '${_sanitizePdfNamePart(documentType)}_'
      '${store.isEmpty ? '店舗名未設定' : store}_'
      '${date.year}年${date.month}月.pdf';
}

String _sanitizePdfNamePart(String value) =>
    value.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '').trim();

/// 書類に含まれる店舗が1つならその店舗名、複数なら「全店舗」。
String pdfStoreLabel(Iterable<String> storeNames) {
  final names = storeNames
      .map((name) => name.trim())
      .where((name) => name.isNotEmpty)
      .toSet();
  return names.length == 1 ? names.first : pdfAllStoresLabel;
}

/// 保存されている対象月（yyyyMM）。対象月なし・不正な値は null。
DateTime? pdfBillingMonth(String value) {
  if (!RegExp(r'^\d{6}$').hasMatch(value)) return null;
  final month = int.parse(value.substring(4));
  if (month < 1 || month > 12) return null;
  return DateTime(int.parse(value.substring(0, 4)), month);
}

/// 保存済みの受領書・領収書PDFが、どちらの書類かを判定する。
///
/// 保存時のファイル名はPDFの中身と一致しているので最優先にする
/// （月次領収書は一覧側の情報だけでは受領書と区別できないため）。
String pdfCompletionDocumentType({
  required String savedFileName,
  required String documentKind,
  required String billingMode,
  required bool isShuryoshuu,
}) {
  final name = savedFileName.replaceFirst(RegExp(r'^任意'), '');
  if (name.startsWith('領収書_')) return '領収書';
  if (name.startsWith('受領書_')) return '受領書';
  if (documentKind == 'shuryoshuu' || billingMode.contains('shuryoshuu')) {
    return '領収書';
  }
  if (documentKind == 'receipt') return '受領書';
  return isShuryoshuu ? '領収書' : '受領書';
}

/// PDF表示ページ（web/pdf_viewer.html）のURL。
///
/// blob URLを直接開くと保存時のファイル名を指定できないため、このページを経由する。
String pdfViewerPageUrl(String blobUrl, String fileName) =>
    'pdf_viewer.html#${Uri(queryParameters: {'url': blobUrl, 'name': fileName}).query}';
