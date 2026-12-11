import 'package:briskers_app/screens/expenses/receipt_review_sheet.dart';
import 'package:briskers_app/services/receipt_payee_matcher.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const extraction = <String, dynamic>{
    'vendor_name': 'Worldpac',
    'vendor_invoice_number': '00123',
    'receipt_date': '2026-10-27',
    'receipt_total': 191.35,
    'items': <Map<String, dynamic>>[],
  };

  Future<void> open(
    WidgetTester tester,
    ValueChanged<Map<String, dynamic>?> result, {
    Map<String, dynamic> fields = extraction,
    String? Function(String)? savedPayeeName,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return Scaffold(
              body: TextButton(
                onPressed: () async {
                  result(
                    await showModalBottomSheet<Map<String, dynamic>>(
                      context: context,
                      showDragHandle: true,
                      isScrollControlled: true,
                      builder: (_) => ReceiptReviewSheet(
                        extraction: fields,
                        savedPayeeName: savedPayeeName,
                      ),
                    ),
                  );
                },
                child: const Text('Review'),
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'review returns editable fields and preserves zero-prefixed invoice',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Map<String, dynamic>? reviewed;
      await open(tester, (value) => reviewed = value);
      expect(reviewed, isNull);
      expect(find.text('Review receipt'), findsOneWidget);
      final date = find.widgetWithText(TextField, 'Receipt date');
      final total = find.widgetWithText(TextField, 'Receipt total');
      expect(tester.getTopLeft(date).dy, tester.getTopLeft(total).dy);
      expect(tester.getTopLeft(date).dx, lessThan(tester.getTopLeft(total).dx));
      final included = find.text('Total already includes credit card fee');
      await tester.ensureVisible(included);
      await tester.tap(included);
      await tester.tap(find.text('Use reviewed fields'));
      await tester.pumpAndSettle();
      expect(reviewed?['review_confirmed'], true);
      expect(reviewed?['vendor_invoice_number'], '00123');
      expect(reviewed?['receipt_total'], 191.35);
      expect(reviewed?['credit_card_fee_included'], true);
    },
  );

  testWidgets('cancel retains draft without applying suggestions', (
    tester,
  ) async {
    Map<String, dynamic>? reviewed;
    await open(tester, (value) => reviewed = value);
    await tester.tap(find.byTooltip('Keep photo only'));
    await tester.pumpAndSettle();
    expect(reviewed, isNull);
  });

  test(
    'receipt matching retains the configured payee and flags ambiguous branches',
    () {
      const mercedes = {
        'id': 'mercedes',
        'name': 'Mercedes of New Orleans',
        'default_surcharge_percent': 3,
      };
      const service = {
        'id': 'service',
        'name': 'Mercedes Service of New Orleans',
      };
      const benz = {'id': 'benz', 'name': 'Mercedes Benz of New Orleans'};
      const otherCity = {'id': 'other', 'name': 'Mercedes Benz of Baton Rouge'};
      expect(
        ReceiptPayeeMatcher.candidates('Mercedes-Benz of New Orleans, LLC', [
          mercedes,
          otherCity,
        ]),
        [mercedes],
      );
      expect(
        ReceiptPayeeMatcher.candidates('Mercedes-Benz of New Orleans', [
          mercedes,
          benz,
        ]),
        [benz],
      );
      expect(
        ReceiptPayeeMatcher.candidates('Mercedes of New Orleans', [
          service,
          benz,
        ]),
        unorderedEquals([service, benz]),
      );
      expect(
        ReceiptPayeeMatcher.candidates('Mercedes of New Orleans #27', [
          mercedes,
        ]),
        isEmpty,
      );
      expect(
        ReceiptPayeeMatcher.candidates('Mercedes-Benz of New Orleans', [
          otherCity,
          {...mercedes, 'active': false},
        ]),
        isEmpty,
      );
    },
  );

  testWidgets(
    'receipt review shows the saved payee while preserving the printed vendor',
    (tester) async {
      const saved = {'id': 'mercedes', 'name': 'Mercedes of New Orleans'};
      Map<String, dynamic>? reviewed;
      await open(
        tester,
        (value) => reviewed = value,
        fields: {...extraction, 'vendor_name': 'Mercedes-Benz of New Orleans'},
        savedPayeeName: (name) => ReceiptPayeeMatcher.candidates(name, [
          saved,
        ]).singleOrNull?['name']?.toString(),
      );
      final hint = find.text('Saved payee · Mercedes of New Orleans');
      expect(hint, findsOneWidget);
      final vendor = find.widgetWithText(TextField, 'Vendor');
      await tester.enterText(vendor, 'Different business');
      await tester.pump();
      expect(hint, findsNothing);
      await tester.enterText(vendor, 'Mercedes-Benz of New Orleans');
      await tester.pump();
      expect(hint, findsOneWidget);
      await tester.tap(find.text('Use reviewed fields'));
      await tester.pumpAndSettle();
      expect(reviewed?['vendor_name'], 'Mercedes-Benz of New Orleans');
    },
  );

  testWidgets('nonfinite totals are rejected before applying fields', (
    tester,
  ) async {
    Map<String, dynamic>? reviewed;
    await open(tester, (value) => reviewed = value);
    final total = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          widget.decoration?.labelText == 'Receipt total',
    );
    await tester.ensureVisible(total);
    await tester.enterText(total, 'NaN');
    await tester.tap(find.text('Use reviewed fields'));
    await tester.pumpAndSettle();
    expect(reviewed, isNull);
    expect(find.text('Use reviewed fields'), findsOneWidget);
  });
}
