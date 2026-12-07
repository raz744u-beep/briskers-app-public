import 'dart:convert';

import 'package:briskers_app/core/owner_report_models.dart';
import 'package:briskers_app/screens/reports/year_end_1099_screen.dart';
import 'package:briskers_app/services/local_employee_reports.dart';
import 'package:briskers_app/services/year_end_1099_drafts.dart';
import 'package:briskers_app/services/year_end_1099_pdf.dart';
import 'package:briskers_app/services/year_end_report.dart';
import 'package:briskers_app/services/year_end_report_pdf.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

const payer = NecTaxParty(
  name: 'Example Company LLC',
  tin: '00-0000000',
  street: '100 Example Avenue',
  city: 'Exampletown',
  state: 'LA',
  postalCode: '70000',
  phone: '504-555-0100',
);
const recipient = NecRecipientForm(
  party: NecTaxParty(
    name: 'Sample Contractor',
    tin: '000-00-1111',
    street: '156 Sample Road',
    unit: 'A',
    city: 'Exampletown',
    state: 'LA',
    postalCode: '70000',
  ),
  compensationCents: 523456,
  federalWithholdingCents: 8750,
  stateWithholdingCents: 3545,
  stateIncomeCents: 523456,
  payerStateNumber: 'LA 1234',
);

const _selections = {'contractor': true, 'second': true, 'employee': false};

YearEndReport _report() => YearEndReport(
  period: ReportPeriod(DateTime(2026), DateTime(2026, 12, 31)),
  financial: OwnerReportData(
    business: 'shop',
    invoices: [],
    transactions: [],
    jobs: [],
    expenses: [],
    labor: [],
  ),
  payroll: (
    employees: [
      EmployeeReportRow('contractor', 'Sample Contractor'),
      EmployeeReportRow('second', 'Second Contractor'),
      EmployeeReportRow('employee', 'Totals Only Employee'),
    ],
    review: [],
    years: [2026],
    employeeNames: {},
    payrollNames: [],
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test(
    'validates dollar inputs and masks SSNs and EINs for recipient copies',
    () {
      expect(NecRecipientForm.parseAmount('5,234.56'), 523456);
      expect(NecRecipientForm.parseAmount('0'), 0);
      expect(NecRecipientForm.parseAmount('-1'), isNull);
      expect(NecRecipientForm.parseAmount('5.123'), isNull);
      expect(NecRecipientForm.parseAmount('5,23'), isNull);
      expect(recipient.party.maskedTin, '***-**-1111');
      expect(payer.maskedTin, '**-***0000');
    },
  );

  test(
    'renders the official recipient pages and appends forms to the accountant report',
    () async {
      final copies = await YearEnd1099Pdf.printPacket(payer, [recipient]);
      expect(latin1.decode(copies), startsWith('%PDF-'));
      expect(
        RegExp(r'/Type\s*/Page\b').allMatches(latin1.decode(copies)),
        hasLength(3),
      );
      final baseline = await YearEndReportPdf.build(_report(), _selections);
      final accountant = await YearEndReportPdf.build(
        _report(),
        _selections,
        payer: payer,
        forms: [recipient],
      );
      final page = RegExp(r'/Type\s*/Page\b');
      expect(
        page.allMatches(latin1.decode(accountant)).length,
        page.allMatches(latin1.decode(baseline)).length + 1,
      );
    },
  );

  test(
    'saved tax drafts are scoped to the owner, business, and year',
    () async {
      final drafts = YearEnd1099Drafts(
        businessId: 'shop',
        actorId: 'owner',
        year: 2026,
        assertAuthorized: () {},
      );
      await drafts.savePayer(payer);
      await drafts.saveRecipient('contractor', recipient);
      final saved = await drafts.load(['contractor', 'not-prepared']);
      expect(saved.payer?.tin, payer.tin);
      expect(saved.recipients.keys, ['contractor']);
      expect(
        saved.recipients['contractor']?.compensationCents,
        recipient.compensationCents,
      );

      for (final (businessId, actorId, year) in [
        ('different-shop', 'owner', 2026),
        ('shop', 'other-owner', 2026),
        ('shop', 'owner', 2025),
      ]) {
        final other = YearEnd1099Drafts(
          businessId: businessId,
          actorId: actorId,
          year: year,
          assertAuthorized: () {},
        );
        expect((await other.load(['contractor'])).recipients, isEmpty);
      }
    },
  );

  testWidgets(
    'owner can prepare one person and select which forms to print on a phone',
    (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: YearEnd1099Screen(
            report: _report(),
            selections: _selections,
            assertAuthorized: () {},
            draftStore: YearEnd1099Drafts(
              businessId: 'shop',
              actorId: 'owner',
              year: 2026,
              assertAuthorized: () {},
            ),
            initialDrafts: (payer: null, recipients: {}),
            loadRecipientTin: (_) async => '000-00-1111',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Totals Only Employee'), findsNothing);
      expect(find.text('Sample Contractor'), findsOneWidget);
      expect(find.text('Second Contractor'), findsOneWidget);

      Future<void> fill(Map<String, String> fields) async {
        for (final entry in fields.entries) {
          final field = find.byWidgetPredicate(
            (widget) =>
                widget is TextField &&
                widget.decoration?.labelText == entry.key,
          );
          await tester.ensureVisible(field);
          await tester.enterText(field, entry.value);
          await tester.pumpAndSettle();
        }
      }

      await tester.tap(find.text('Enter payer'));
      await tester.pumpAndSettle();
      await fill({
        'Name on tax return': payer.name,
        'Taxpayer ID with hyphens': payer.tin,
        'Street address': payer.street,
        'City': payer.city,
        'State': payer.state,
        'ZIP code': payer.postalCode,
        'Contact phone': payer.phone,
      });
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text(payer.name), findsOneWidget);

      await tester.tap(find.text('Prepare form').first);
      await tester.pumpAndSettle();
      await fill({
        'Street address': recipient.party.street,
        'City': recipient.party.city,
        'State': recipient.party.state,
        'ZIP code': recipient.party.postalCode,
        'Reportable compensation (box 1a)': '5234.56',
      });
      final confirmed = find.text(
        'I reviewed the W-9 details and final reportable amounts.',
      );
      await tester.ensureVisible(confirmed);
      await tester.tap(confirmed);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Ready to print'), findsOneWidget);
      expect(find.text('Print selected (1)'), findsOneWidget);

      final recipientCheckbox = find.widgetWithText(
        CheckboxListTile,
        'Sample Contractor',
      );
      await tester.tap(recipientCheckbox);
      await tester.pumpAndSettle();
      expect(find.text('Print selected (0)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
