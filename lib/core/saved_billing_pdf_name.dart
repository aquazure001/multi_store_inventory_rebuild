part of '../main.dart';

// ─────────────────────────────────────────────
// 保存済みの請求書・受領書・領収書PDFを開き直すときのファイル名
// ─────────────────────────────────────────────

// 旧い名前で保存されたPDFも、現在の命名ルールで保存できるようにする。
// [saved] は保存済みPDFのドキュメント。
Future<String> _savedBillingPdfName({
  required _BillingInvoiceSummary invoice,
  required Map<String, dynamic> saved,
  required bool isCompletion,
}) async {
  final documentType = isCompletion
      ? pdfCompletionDocumentType(
          savedFileName: (saved['pdfFileName'] ?? '').toString(),
          documentKind: (saved['documentKind'] ?? '').toString(),
          billingMode: (saved['billingMode'] ?? '').toString(),
          isShuryoshuu: invoice.isShuryoshuu,
        )
      : '請求書';
  final savedStoreName = (saved['storeName'] ?? '').toString();
  final storeName = savedStoreName.isEmpty ? invoice.storeName : savedStoreName;
  final periodEnd = pdfBillingMonth(
    (saved['billingMonth'] ?? invoice.billingMonth).toString(),
  );

  // 対象月がない書類は発行日が必要。編集で変更された発行日は元データ側にある。
  DateTime? issuedAt;
  if (periodEnd == null) {
    var source = <String, dynamic>{};
    try {
      final ref = isCompletion
          ? AppSession.billingReceipts.doc(invoice.receiptId)
          : AppSession.billingInvoices.doc(invoice.id);
      final doc = await ref.get().timeout(const Duration(seconds: 15));
      source = doc.data() ?? source;
    } catch (_) {
      // 読めない場合は保存済みPDF側の日時を使う。
    }
    issuedAt =
        DateTime.tryParse((source['pdfDateLocal'] ?? '').toString()) ??
        DateTime.tryParse((source['createdAtLocal'] ?? '').toString()) ??
        DateTime.tryParse((saved['createdAtLocal'] ?? '').toString()) ??
        invoice.createdAt;
  }
  return buildPdfFileName(
    documentType: documentType,
    storeName: storeName,
    periodEnd: periodEnd,
    issuedAt: issuedAt,
  );
}
