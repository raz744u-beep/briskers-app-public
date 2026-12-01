import 'package:briskers_app/screens/settings/invoice_closing_setting.dart';
import 'package:briskers_app/services/invoice_closing_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('defaults to combined closing and saves the owner’s selection', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const preferences = InvoiceClosingPreferences('shop-a');
    const otherShop = InvoiceClosingPreferences('shop-b');
    const setting = MaterialApp(
      home: Scaffold(body: InvoiceClosingSetting(businessId: 'shop-a')),
    );

    await tester.pumpWidget(setting);
    await tester.pumpAndSettle();
    final toggle = find.byType(SwitchListTile);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(await preferences.load(), isTrue);
    expect(await otherShop.load(), isFalse);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(setting);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(await preferences.load(), isFalse);
  });
}
