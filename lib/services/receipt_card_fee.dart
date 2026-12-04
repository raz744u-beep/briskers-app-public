import 'package:shared_preferences/shared_preferences.dart';

class ReceiptCardFee {
  static const defaultPercent = 3.0;

  static double? parsePercent(Object? value) {
    final rate = double.tryParse(value?.toString() ?? '');
    return rate != null && rate.isFinite && rate >= 0 && rate <= 100
        ? rate
        : null;
  }

  static String _key(String businessId) =>
      'receipt_card_fee_default_$businessId';

  static Future<double> defaultFor(String businessId) async {
    final preferences = await SharedPreferences.getInstance();
    return parsePercent(preferences.getDouble(_key(businessId))) ??
        defaultPercent;
  }

  static Future<void> saveDefault(String businessId, double percent) async {
    if (parsePercent(percent) == null || percent == 0) {
      throw ArgumentError.value(percent, 'percent');
    }
    final preferences = await SharedPreferences.getInstance();
    if (!await preferences.setDouble(_key(businessId), percent)) {
      throw StateError('Could not save the default credit card fee.');
    }
  }

  static bool totalIncludesFee(Map<String, dynamic> receipt) =>
      receipt['credit_card_fee_included'] == true ||
      (receipt['credit_card_fee_included'] != false &&
          (num.tryParse(receipt['credit_card_fee_amount']?.toString() ?? '') ??
                  0) >
              0);

  static num percentFor({
    required bool isExpense,
    required Map<String, dynamic> receipt,
    required Map<String, dynamic>? payee,
  }) => isExpense && !totalIncludesFee(receipt)
      ? parsePercent(payee?['default_surcharge_percent']) ?? 0
      : 0;

  static double total(num printedAmount, num percent) {
    final cents = (printedAmount * 100).round();
    return (cents + (cents * (parsePercent(percent) ?? 0) / 100).round()) / 100;
  }
}
