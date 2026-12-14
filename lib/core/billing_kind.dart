// ─────────────────────────────────────────────
// 請求データの billingMode / completionDocumentKind の判定
// ─────────────────────────────────────────────
// ブラウザ専用ライブラリに依存させないこと（単体テストをVMで実行するため）。

/// 発行した完了書類が領収書か（false なら受領書、または未発行）。
bool isShuryoshuuBilling({
  required String billingMode,
  required String completionDocumentKind,
}) =>
    billingMode == 'manual_shuryoshuu_only' ||
    billingMode == 'monthly_shuryoshuu' ||
    completionDocumentKind == 'shuryoshuu';

/// 請求書を介さず直接発行し、請求書PDFがないデータか。
bool isDirectIssueBilling(String billingMode) =>
    billingMode == 'manual_receipt_only' ||
    billingMode == 'manual_shuryoshuu_only' ||
    billingMode == 'monthly_shuryoshuu';

/// 発注明細に紐づかない任意作成のデータか（取り消しても明細は戻らない）。
bool isManualBilling(String billingMode) =>
    billingMode == 'manual' ||
    billingMode == 'manual_receipt_only' ||
    billingMode == 'manual_shuryoshuu_only';
