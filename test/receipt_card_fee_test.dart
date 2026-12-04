import 'package:briskers_app/services/receipt_card_fee.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('enabled payee fee adds rounded cents only to a base expense total', () {
    const payee = {'default_surcharge_percent': 3};
    num fee(
      Map<String, dynamic> receipt,
      Map<String, dynamic>? vendor, {
      bool expense = true,
    }) => ReceiptCardFee.percentFor(
      isExpense: expense,
      receipt: receipt,
      payee: vendor,
    );

    expect(ReceiptCardFee.total(19.99, fee({}, payee)), 20.59);
    expect(
      ReceiptCardFee.total(100, fee({}, {'default_surcharge_percent': 2.5})),
      102.50,
    );
    expect(fee({}, null), 0);
    expect(fee({}, {'default_surcharge_percent': 0}), 0);
    expect(fee({'credit_card_fee_included': true}, payee), 0);
    expect(fee({'credit_card_fee_amount': 3}, payee), 0);
    expect(fee({}, payee, expense: false), 0);
  });

  test(
    'shop default starts at 3 percent and stays scoped to its business',
    () async {
      SharedPreferences.setMockInitialValues({});
      expect(await ReceiptCardFee.defaultFor('shop-a'), 3);
      await ReceiptCardFee.saveDefault('shop-a', 2.75);
      expect(await ReceiptCardFee.defaultFor('shop-a'), 2.75);
      expect(await ReceiptCardFee.defaultFor('shop-b'), 3);
    },
  );
}
