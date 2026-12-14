import 'package:flutter_test/flutter_test.dart';
import 'package:multi_store_inventory_rebuild/core/billing_kind.dart';

void main() {
  test('月次領収書は領収書として扱う', () {
    bool shuryoshuu(String mode, [String kind = '']) =>
        isShuryoshuuBilling(billingMode: mode, completionDocumentKind: kind);
    expect(shuryoshuu('monthly_shuryoshuu'), isTrue);
    expect(shuryoshuu('manual_shuryoshuu_only'), isTrue);
    expect(shuryoshuu('monthly_store_type_filter', 'shuryoshuu'), isTrue);
    expect(shuryoshuu('monthly_store_type_filter', 'receipt'), isFalse);
    expect(shuryoshuu('manual_receipt_only'), isFalse);
  });

  test('直接発行した書類には請求書がない', () {
    expect(isDirectIssueBilling('monthly_shuryoshuu'), isTrue);
    expect(isDirectIssueBilling('manual_receipt_only'), isTrue);
    expect(isDirectIssueBilling('manual'), isFalse);
    expect(isDirectIssueBilling('monthly_repayment_only'), isFalse);
  });

  test('月次の書類は任意作成ではないので取消で明細が戻る', () {
    expect(isManualBilling('monthly_shuryoshuu'), isFalse);
    expect(isManualBilling('monthly_store_type_filter'), isFalse);
    expect(isManualBilling('manual'), isTrue);
    expect(isManualBilling('manual_shuryoshuu_only'), isTrue);
  });
}
