import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'year_end_1099_pdf.dart';
import 'year_end_report.dart';

class YearEndReportPdf {
  static final _date = DateFormat('MMM d, yyyy', 'en_US');
  static final _moneyFormat = NumberFormat.simpleCurrency(locale: 'en_US');
  static String _money(int? cents) =>
      cents == null ? 'Unavailable' : _moneyFormat.format(cents / 100);

  static const worksheetNote =
      'Reconcile with W-9 records and confirm reportable compensation with '
      'your accountant, including payment methods and repayments. These are '
      'preparation worksheets. Taxpayer IDs are omitted.';

  static Future<Uint8List> build(
    YearEndReport report,
    Map<String, bool> selections, {
    NecTaxParty? payer,
    List<NecRecipientForm> forms = const [],
  }) async {
    final people = report.selectedPeople(selections).toList();
    final pdf = pw.Document(title: 'Briskers ${report.year} Year-End Report');
    final end = _date.format(report.period.end);
    final start = _date.format(report.period.start);
    final period =
        '$start to $end${report.isYearToDate ? ' (year to date)' : ''}';

    void addPages(List<pw.Widget> content) {
      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.letter,
          maxPages: 1500,
          margin: const pw.EdgeInsets.all(36),
          header: (_) => pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 14),
            child: pw.Text('Briskers Foreign Auto Repair  |  $period'),
          ),
          footer: (context) => pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Text('Page ${context.pageNumber}'),
          ),
          build: (_) => content,
        ),
      );
    }

    addPages([
      _heading('Year-End Report'),
      pw.Text('Based on transactions saved on this device.'),
      if (forms.isNotEmpty)
        pw.Text(
          'Confidential accountant package. Includes taxpayer IDs in the attached recipient forms.',
        ),
      if (report.issues.isNotEmpty) ...[
        _heading('Records to review'),
        for (final issue in report.issues)
          pw.Paragraph(text: issue.replaceAll('→', '>')),
      ],
      if (report.labor case final labor?) ...[
        _heading('2026 labor profit'),
        _table(
          ['Labor summary', 'Amount'],
          [
            [
              'Invoiced labor sales before tax, including unpaid invoices',
              _money(labor.salesCents),
            ],
            ['Recorded mechanic payroll', _money(labor.payrollCents)],
            [
              labor.issues.isEmpty
                  ? 'Labor profit before overhead'
                  : 'Provisional labor profit',
              _money(labor.profitCents),
            ],
          ],
          numeric: {1},
        ),
        for (final issue in labor.issues)
          pw.Paragraph(text: issue.replaceAll('→', '>')),
      ],
      _heading('Yearly payments'),
      _table(
        ['Person', 'Payments', 'Total paid', '1099-NEC worksheet'],
        [
          for (final row in people)
            [
              row.pay.name,
              '${row.pay.payments.length}',
              _money(row.pay.paidCents),
              row.worksheet ? 'For review' : 'Omitted',
            ],
        ],
        numeric: {1, 2},
      ),
      for (final row in people)
        for (final issue in row.pay.issues(worksheet: row.worksheet))
          pw.Paragraph(text: '${row.pay.name}: $issue'),
      _heading('Expense category totals'),
      _table(
        ['Category', 'Transactions', 'Recorded total'],
        [
          for (final group in report.expenseCategories)
            [group.name, '${group.rows.length}', _money(group.recordedCents)],
          [
            'Total recorded expenses',
            '${report.expenseCategories.fold(0, (count, group) => count + group.rows.length)}',
            _money(report.recordedExpenseCents),
          ],
        ],
        numeric: {1, 2},
      ),
    ]);

    for (final row in people.where((row) => row.worksheet)) {
      final pay = row.pay;
      addPages([
        _heading('1099-NEC worksheet'),
        pw.Text(
          pay.name,
          style: const pw.TextStyle(
            fontSize: 15,
            fontWeight: pw.FontWeight.bold,
          ),
        ),
        pw.Paragraph(text: worksheetNote),
        for (final issue in pay.issues(worksheet: true))
          pw.Paragraph(text: issue),
        _table(
          ['Posted payroll gross', 'Expense-only payments', 'Total paid'],
          [
            [
              _money(pay.postedGrossCents),
              _money(pay.expenseOnlyCents),
              _money(pay.paidCents),
            ],
          ],
          numeric: {0, 1, 2},
        ),
        _heading('Payment detail'),
        if (pay.payments.isEmpty)
          pw.Text('No payments recorded for this period.')
        else
          _table(
            ['Date', 'Payment method', 'Source', 'Gross', 'Paid'],
            [
              for (final row in pay.payments.reversed)
                [
                  if (row.date case final date?)
                    _date.format(date)
                  else
                    'Unavailable',
                  row.method.isEmpty ? 'Unavailable' : row.method,
                  row.grossCents == null ? 'Expense' : 'Posted payroll',
                  _money(row.grossCents),
                  _money(row.cents),
                ],
            ],
            numeric: {3, 4},
          ),
      ]);
    }

    addPages([
      _heading('Expense transaction detail'),
      if (report.expenseCategories.isEmpty)
        pw.Text('No expenses recorded for this period.')
      else
        _table(
          ['Category', 'Date', 'Payee', 'Payment method', 'Amount'],
          [
            for (final group in report.expenseCategories)
              for (final row in group.rows)
                [
                  group.name,
                  _date.format(row.date),
                  row.payee,
                  row.method,
                  _money(row.cents),
                ],
          ],
          numeric: {4},
        ),
    ]);
    if (forms.isNotEmpty) {
      if (report.year != YearEnd1099Pdf.year || payer == null) {
        throw ArgumentError('A supported form year and payer are required.');
      }
      await YearEnd1099Pdf.addForms(pdf, payer, forms, recipientCopies: false);
    }
    return pdf.save();
  }

  static pw.Widget _heading(String text) => pw.Padding(
    padding: const pw.EdgeInsets.only(top: 12, bottom: 8),
    child: pw.Text(
      text,
      style: const pw.TextStyle(fontSize: 17, fontWeight: pw.FontWeight.bold),
    ),
  );

  static pw.Table _table(
    List<String> headers,
    List<List<String>> rows, {
    required Set<int> numeric,
  }) => pw.TableHelper.fromTextArray(
    headers: headers,
    data: rows,
    headerStyle: const pw.TextStyle(
      fontWeight: pw.FontWeight.bold,
      fontSize: 9,
    ),
    cellStyle: const pw.TextStyle(fontSize: 9),
    cellAlignments: {
      for (final column in numeric) column: pw.Alignment.centerRight,
    },
    headerDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey100),
    oddRowDecoration: const pw.BoxDecoration(color: PdfColors.grey100),
    border: const pw.TableBorder(
      horizontalInside: pw.BorderSide(color: PdfColors.grey300),
    ),
  );
}
