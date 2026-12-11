import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:briskers_app/core/owner_report_models.dart';
import 'package:briskers_app/core/owner_report_payment_merge.dart';

final period = ReportPeriod(DateTime(2026, 11, 1), DateTime(2026, 11, 20));
ReportRow invoice(
  String id, {
  num gross = 110,
  num tax = 10,
  String date = '2026-11-19',
}) => {
  'id': id,
  'kind': 'invoice',
  'business_id': 'shop',
  'customer_name': 'Customer $id',
  'document_number': id,
  'document_date': date,
  'total_amount': gross,
  'tax_amount': tax,
  'lines': <ReportRow>[],
};
ReportRow cash(
  String id, {
  String? doc = 'a',
  num amount = 110,
  String date = '2026-11-19',
  String? payment,
}) => {
  'id': id,
  'direction': 'income',
  'document_id': doc,
  'amount': amount,
  'transaction_date': date,
  'invoice_payment_id': ?payment,
};
ReportRow receipt(
  String id, {
  String doc = 'a',
  num amount = 110,
  String state = 'posted',
  String? tx,
  String? op,
}) => {
  'receipt_id': id,
  'invoice_id': doc,
  'amount': amount,
  'transaction_date': '2026-11-19',
  'receipt_state': state,
  'transaction_id': ?tx,
  'operation_id': ?op,
};
OwnerReportData data(List<ReportRow> docs, List<ReportRow> tx) =>
    OwnerReportData(
      business: 'shop',
      invoices: docs,
      transactions: tx,
      jobs: [],
      expenses: [],
      labor: [],
    );
List<ReportRow> merge(
  List<ReportRow> financial,
  List<ReportRow> receipts, {
  List<ReportRow>? docs,
  Map<String, String> aliases = const {},
}) => OwnerReportPaymentMerge.combine(
  financial: financial,
  receipts: receipts,
  invoices: docs ?? [invoice('a')],
  aliases: aliases,
);

void main() {
  test('register month presets include this month and cross year boundaries', () {
    final now = DateTime(2026, 2, 14, 13);
    final three = ReportPeriod.preset('last3Months', now);
    final six = ReportPeriod.preset('last6Months', now);
    expect(three.start, DateTime(2025, 12, 1));
    expect(six.start, DateTime(2025, 9, 1));
    expect(three.end, DateTime(2026, 2, 14));
    expect(six.end, three.end);

    final report = OwnerReportPeriod(
      data([], [
        cash('earlier', amount: 25, date: '2025-11-30'),
        cash('included', amount: 50, date: '2025-12-01'),
        cash('future', amount: 100, date: '2026-02-15'),
      ]),
      three,
      ReportTransactionBasis.payments,
    );
    expect(report.entries.map((entry) => entry.row['id']), ['included']);
    expect(report.totals.gross, 5000);
  });

  test('verified income excludes flagged and unbucketed payments', () {
    final records = data([], [
      {...cash('confirmed', amount: 110),
        'reporting_status': 'verified', 'reporting_amount': 100},
      {...cash('conflict', amount: 400), '_report_payment_review': true},
      {...cash('undated', amount: 20), 'transaction_date': null},
      cash('out-of-period', amount: 90, date: '2026-10-15'),
    ]);
    final report = OwnerReportPeriod(records, period, ReportTransactionBasis.payments);
    expect(report.verifiedIncome, 10000);
    expect(report.totals.gross, isNull);
    expect(records.summary(period).values[OwnerReportMetric.income], isNull);
    expect(report.paymentsNeedingReview.map((entry) => entry.row['id']),
        unorderedEquals(['conflict', 'undated']));
    final allFlagged = OwnerReportPeriod(
      data([], [{...cash('conflict'), '_report_payment_review': true}]),
      period, ReportTransactionBasis.payments,
    );
    expect(allFlagged.verifiedIncome, isNull);
  });

  test(
    'displayed invoice arithmetic is exact and all three totals use the same period rows',
    () {
      final d = data([invoice('a', gross: 35913.44, tax: 3190.50)], []);
      final entries = OwnerReportPeriod(
        d,
        period,
        ReportTransactionBasis.invoices,
      );
      expect(entries.totals.gross, 3591344);
      expect(entries.totals.net, 3272294);
      expect(entries.totals.tax, 319050);
      expect(entries.totals.net! + entries.totals.tax!, entries.totals.gross);
      expect(
        d.summary(period).values[OwnerReportMetric.billedGross],
        entries.totals.gross,
      );
      expect(
        d.summary(period).values[OwnerReportMetric.billedSales],
        entries.totals.net,
      );
    },
  );
  test(
    'a legitimate payment-date versus invoice-date difference remains explicit',
    () {
      final d = data(
        [
          invoice('a', gross: 35913.44, tax: 3190.50),
          invoice('old', gross: 31869.07, tax: 0, date: '2026-10-10'),
        ],
        [
          cash('now', amount: 35913.44),
          cash('older', doc: 'old', amount: 31869.07),
        ],
      );
      expect(d.summary(period).values[OwnerReportMetric.income], 6778251);
      expect(
        OwnerReportPeriod(
          d,
          period,
          ReportTransactionBasis.invoices,
        ).totals.gross,
        3591344,
      );
      final received = OwnerReportPeriod(
        d,
        period,
        ReportTransactionBasis.payments,
      );
      expect(received.entries, hasLength(2));
      expect(received.totals.gross, 6778251);
      expect(
        received.totals.net! + received.totals.tax!,
        received.totals.gross,
      );
    },
  );
  test(
    'the same payment linked by operation ID is represented once and retains fee reporting',
    () {
      final rows = merge(
        [
          {
            ...cash('financial'),
            'operation_id': 'op',
            'reporting_status': 'verified',
            'reporting_amount': 107,
          },
        ],
        [receipt('server', op: 'op', state: 'local_finalized')],
      );
      expect(rows, hasLength(1));
      expect(
        data([
          invoice('a'),
        ], rows).summary(period).values[OwnerReportMetric.income],
        10700,
      );
      final totals = OwnerReportPeriod(
        data([invoice('a')], rows),
        period,
        ReportTransactionBasis.payments,
      ).totals;
      expect(totals.gross, 11000);
      expect(totals.tax, 1000);
      expect(totals.net, 10000);
      expect(totals.fees, 300);
    },
  );
  test(
    'saved invoice payment transaction links reconcile a stale receipt cache without matching amounts',
    () {
      final doc = invoice('a')
        ..['payments'] = [
          {'id': 'payment', 'transaction_id': 'financial'},
        ];
      final rows = merge(
        [cash('financial')],
        [receipt('payment', state: 'local_finalized')],
        docs: [doc],
      );
      expect(rows, hasLength(1));
      expect(rows.single['id'], 'financial');
    },
  );
  test(
    'split invoice allocations replace the whole transaction once and retain its complete income',
    () {
      final docs = [
        invoice('a', gross: 33, tax: 3),
        invoice('b', gross: 77, tax: 7),
      ];
      final rows = merge(
        [
          {
            ...cash('financial', doc: null),
            'reporting_status': 'verified',
            'reporting_amount': 107,
          },
        ],
        [
          receipt('p', amount: 33, tx: 'financial'),
          receipt('q', doc: 'b', amount: 77, tx: 'financial'),
        ],
        docs: docs,
      );
      expect(rows, hasLength(2));
      final totals = OwnerReportPeriod(
        data(docs, rows),
        period,
        ReportTransactionBasis.payments,
      ).totals;
      expect(totals.gross, 11000);
      expect(totals.retained, 10700);
      expect(totals.tax, 1000);
      expect(totals.net, 10000);
    },
  );
  test(
    'exact saved receipt links retire a stale journal row from the report only',
    () {
      final doc = invoice('a')
        ..['payments'] = [
          {
            'id': 'posted-receipt',
            'client_operation_id': 'original-receipt',
            'financial_transaction_id': 'ledger',
          },
        ];
      final financial = [
        cash('ledger'),
        {...cash('invoice-payment:original-receipt'), 'sync_state': 'pending'},
      ];
      final receipts = [
        receipt('original-receipt', state: 'local_finalized'),
        receipt('posted-receipt', op: 'original-receipt'),
      ];
      final before = jsonEncode([doc, financial, receipts]);
      final rows = merge(financial, receipts, docs: [doc]);
      final report = OwnerReportPeriod(
        data([doc], rows),
        period,
        ReportTransactionBasis.payments,
      );
      expect(rows.single['id'], 'ledger');
      expect(report.paymentsNeedingReview, isEmpty);
      expect(report.verifiedIncome, 11000);
      expect(jsonEncode([doc, financial, receipts]), before);
    },
  );
  test(
    'legacy entries with no exact payment link cannot silently double income or be guessed away',
    () {
      final f = [cash('financial')],
          r = [receipt('p', state: 'local_finalized')];
      final before = jsonEncode([f, r]);
      final rows = merge(f, r);
      expect(rows, hasLength(2));
      expect(rows.last['_report_payment_review'], isTrue);
      expect(rows.last['_report_payment_issue'], 'missing_ledger_link');
      expect(rows.last['_report_payment_candidates'], [
        {
          'id': 'financial',
          'amount': 110,
          'transaction_date': '2026-11-19',
          'payment_id': null,
        },
      ]);
      expect(
        data([
          invoice('a'),
        ], rows).summary(period).values[OwnerReportMetric.income],
        isNull,
      );
      expect(
        OwnerReportPeriod(
          data([invoice('a')], rows),
          period,
          ReportTransactionBasis.payments,
        ).totals.gross,
        isNull,
      );
      expect(jsonEncode([f, r]), before);
    },
  );
  test(
    'shows why payment matching is blocked for provisional or linked income',
    () {
      final offlineReceipt = receipt('saved', state: 'local_finalized');
      for (final (ledger, reason) in [
        (
          {...cash('invoice-payment:another-receipt'), 'sync_state': 'pending'},
          'Briskers could not verify that this invoice is closed.',
        ),
        (
          {...cash('financial'), 'source_receipt_id': 'another-receipt'},
          'The saved income entry already has a payment reference or receipt link.',
        ),
        (
          {...cash('financial'), 'sync_state': 'conflict'},
          'The saved income entry is reversed, voided or needs its own review.',
        ),
      ]) {
        final rows = merge([ledger], [offlineReceipt]);
        expect(rows.last['_report_payment_match_candidate'], isNull);
        expect(rows.last['_report_payment_match_blocker'], reason);
      }
      final ambiguous = merge([cash('first'), cash('second')], [offlineReceipt]);
      expect(ambiguous.last['_report_payment_match_candidate'], isNull);
      expect(ambiguous.last['_report_payment_match_blocker'],
        'More than one saved income entry on this invoice has this payment date.');

      final journal = {...cash('invoice-payment:older'), 'sync_state': 'pending'};
      final closed = {...invoice('a'), 'status': 'closed'};
      final competing = merge(
        [journal],
        [offlineReceipt, receipt('other', state: 'local_finalized')],
        docs: [closed],
      );
      expect(competing.every((row) => row['_report_payment_match_candidate'] == null), isTrue);
      expect(competing.last['_report_payment_match_blocker'],
        'More than one receipt on this invoice has this payment date.');
      for (final amount in [109.98, 110.02]) {
        final rows = merge(
          [journal], [receipt('saved', amount: amount, state: 'local_finalized')],
          docs: [closed],
        );
        expect(rows.last['_report_payment_match_candidate'], isNotNull);
        expect(rows.last['_report_payment_review'], isTrue);
      }
      for (final amount in [109.97, 110.03]) {
        final rows = merge(
          [journal], [receipt('saved', amount: amount, state: 'local_finalized')],
          docs: [closed],
        );
        expect(rows.last['_report_payment_match_candidate'], isNull);
        expect(rows.last['_report_payment_match_blocker'],
          'The receipt and older income entry differ by more than 2 cents.');
      }
    },
  );
  test(
    'distinct posted partial receipts remain separate even on the same invoice',
    () {
      final rows = merge(
        [cash('f', amount: 50, payment: 'p')],
        [receipt('q', amount: 60)],
      );
      expect(rows, hasLength(2));
      expect(
        data([
          invoice('a'),
        ], rows).summary(period).values[OwnerReportMetric.income],
        11000,
      );
      final totals = OwnerReportPeriod(
        data([invoice('a')], rows),
        period,
        ReportTransactionBasis.payments,
      ).totals;
      expect(totals.tax, 1000);
      expect(totals.net, 10000);
    },
  );
  test(
    'a proven new local capture is additional; a replay with an unknown acknowledgement needs review',
    () {
      final f = [cash('f', amount: 50, payment: 'p')];
      var rows = merge(f, [
        {
          ...receipt('local', amount: 60, state: 'local'),
          '_report_new_local_receipt': true,
        },
      ]);
      expect(
        data([
          invoice('a'),
        ], rows).summary(period).values[OwnerReportMetric.income],
        11000,
      );
      rows = merge(f, [receipt('local', amount: 60, state: 'local')]);
      expect(
        data([
          invoice('a'),
        ], rows).summary(period).values[OwnerReportMetric.income],
        isNull,
      );
    },
  );
  test('same amount and name never merge different invoice payments', () {
    final docs = [invoice('a'), invoice('b')];
    final rows = merge([cash('f')], [receipt('q', doc: 'b')], docs: docs);
    expect(rows, hasLength(2));
    expect(
      data(docs, rows).summary(period).values[OwnerReportMetric.income],
      22000,
    );
  });
  test(
    'duplicate receipt identities merge once and conflicting amounts require review',
    () {
      var rows = merge([], [
        receipt('p', op: 'op'),
        receipt('q', op: 'op', state: 'local_finalized'),
      ]);
      expect(rows, hasLength(1));
      expect(reportCents(rows.single['amount']), 11000);
      rows = merge([], [
        receipt('p', op: 'op'),
        receipt('q', op: 'op', amount: 100),
      ]);
      expect(rows.single['_report_payment_review'], isTrue);
    },
  );
  test(
    'partial payment tax rounding carries the original remaining cent between months',
    () {
      final d = data(
        [invoice('a', gross: .03, tax: .01)],
        [
          cash('p1', amount: .01, date: '2026-10-31'),
          cash('p2', amount: .01),
          cash('p3', amount: .01),
        ],
      );
      final totals = OwnerReportPeriod(
        d,
        period,
        ReportTransactionBasis.payments,
      ).totals;
      expect(totals.gross, 2);
      expect(totals.tax, 1);
      expect(totals.net, 1);
    },
  );
  test('a refund reverses the matching fraction of original invoice tax', () {
    final d = data(
      [invoice('a')],
      [cash('paid', date: '2026-10-31'), cash('refund', amount: -55)],
    );
    final totals = OwnerReportPeriod(
      d,
      period,
      ReportTransactionBasis.payments,
    ).totals;
    expect(totals.gross, -5500);
    expect(totals.tax, -500);
    expect(totals.net, -5000);
  });
  test(
    'missing historical tax is unknown, never calculated from the current shop rate',
    () {
      final d = data([invoice('a')..remove('tax_amount')], [cash('f')]);
      final totals = OwnerReportPeriod(
        d,
        period,
        ReportTransactionBasis.payments,
      ).totals;
      expect(totals.gross, 11000);
      expect(totals.tax, isNull);
      expect(totals.net, isNull);
    },
  );
  test(
    'non-invoice income keeps its recorded tax treatment and expenses are excluded',
    () {
      final d = data([], [
        {...cash('other', doc: null, amount: 25), 'tax_amount': 0},
        {...cash('expense', doc: null, amount: 30), 'direction': 'expense'},
      ]);
      final totals = OwnerReportPeriod(
        d,
        period,
        ReportTransactionBasis.payments,
      ).totals;
      expect(totals.gross, 2500);
      expect(totals.tax, 0);
      expect(totals.net, 2500);
    },
  );
  test(
    'two financial rows claiming the same payment cannot produce a confident doubled total',
    () {
      final rows = merge([
        cash('f1', payment: 'p'),
        cash('f2', payment: 'p'),
      ], []);
      expect(
        data([
          invoice('a'),
        ], rows).summary(period).values[OwnerReportMetric.income],
        isNull,
      );
    },
  );
  test(
    'partial multi-invoice coverage keeps the known transaction but leaves tax unallocated',
    () {
      final rows = merge(
        [cash('f', doc: null)],
        [
          receipt('p', amount: 20, tx: 'f'),
          receipt('q', doc: 'b', amount: 30, tx: 'f'),
        ],
        docs: [invoice('a'), invoice('b')],
      );
      expect(rows, hasLength(1));
      expect(rows.single['_report_tax_review'], isTrue);
      final totals = OwnerReportPeriod(
        data([invoice('a'), invoice('b')], rows),
        period,
        ReportTransactionBasis.payments,
      ).totals;
      expect(totals.gross, 11000);
      expect(totals.tax, isNull);
    },
  );
  test(
    'explicit invoice aliases reconcile exact receipt IDs, not invoice numbers',
    () {
      final rows = merge(
        [cash('f', payment: 'p')],
        [receipt('p', doc: 'alias')],
        aliases: {'alias': 'a'},
      );
      expect(rows, hasLength(1));
      expect(rows.single['document_id'], 'a');
    },
  );
  test('unknown dated sales cannot produce complete-looking period totals', () {
    final d = data([invoice('a'), invoice('unknown', date: '')], []);
    expect(
      OwnerReportPeriod(
        d,
        period,
        ReportTransactionBasis.invoices,
      ).totals.gross,
      isNull,
    );
    expect(d.summary(period).values[OwnerReportMetric.billedGross], isNull);
    expect(d.summary(period).values[OwnerReportMetric.grossSales], 0);
  });
  test(
    'abandoned invoices stay out of cash totals and remain in unpaid review',
    () {
      final d = data([
        for (var i = 0; i < 3; i++)
          invoice('abandoned$i', gross: 5000, tax: 400),
      ], []);
      final values = d.summary(period).values;
      expect(values[OwnerReportMetric.income], 0);
      expect(values[OwnerReportMetric.sales], 0);
      expect(values[OwnerReportMetric.salesTax], 0);
      expect(values[OwnerReportMetric.grossSales], 0);
      expect(values[OwnerReportMetric.billedGross], 1500000);
      final unpaid = OwnerReportPeriod(
        d,
        period,
        ReportTransactionBasis.unpaid,
      );
      expect(unpaid.entries, hasLength(3));
      expect(unpaid.totals.amountDue, 1500000);
      expect(unpaid.totals.paid, 0);
    },
  );
  test(
    'partial payment counts only collected cash and the next receipt belongs to its own month',
    () {
      final d = data(
        [invoice('a')],
        [
          cash('first', amount: 55),
          cash('second', amount: 55, date: '2026-12-02'),
        ],
      );
      final nov = OwnerReportPeriod(d, period, ReportTransactionBasis.payments).totals;
      final dec = OwnerReportPeriod(d, ReportPeriod(DateTime(2026, 12), DateTime(2026, 12, 31)), ReportTransactionBasis.payments).totals;
      for (final values in [nov, dec]) {
        expect(values.gross, 5500);
        expect(values.net, 5000);
        expect(values.tax, 500);
      }
      final novRows = OwnerReportPeriod(
        d,
        period,
        ReportTransactionBasis.payments,
        now: DateTime(2026, 12, 5),
      );
      expect(novRows.totals.amountDue, 5500);
      expect(novRows.totals.paid, 5500);
      expect(d.invoices.single['document_date'], '2026-11-19');
    },
  );
  test(
    'multiple receipts do not duplicate the invoice balance in the footer',
    () {
      final rows = OwnerReportPeriod(
        data(
          [invoice('a')],
          [cash('one', amount: 20), cash('two', amount: 30)],
        ),
        period,
        ReportTransactionBasis.payments,
      );
      expect(rows.totals.amountDue, 6000);
      expect(rows.totals.paid, 5000);
    },
  );
  test(
    'closed invoice paid cache supplies current balance but cannot invent dated cash',
    () {
      final d = data([
        {...invoice('a'), 'status': 'closed', 'paid_amount': 110},
      ], []);
      expect(
        OwnerReportPeriod(
          d,
          period,
          ReportTransactionBasis.unpaid,
          now: DateTime(2026, 11, 20),
        ).entries,
        isEmpty,
      );
      expect(d.summary(period).values[OwnerReportMetric.income], 0);
      expect(d.summary(period).values[OwnerReportMetric.salesTax], 1000);
      final past = OwnerReportPeriod(
        d,
        period,
        ReportTransactionBasis.invoices,
        now: DateTime(2026, 12, 5),
      );
      expect(past.entries.single.amountDue, 0);
    },
  );
  test('historical saved net or complete saved line tax recovers tax without current settings', () {
    final legacy = invoice('a')..remove('tax_amount');
    expect(reportInvoiceTax({...legacy, 'net_amount': 100}), 1000);
    expect(reportInvoiceTax({...legacy, 'lines': [{'net_amount': 100, 'tax_rate': 0.1}]}), 1000);
    expect(reportInvoiceTax({...legacy, 'lines': [{'net_amount': 100, 'tax_rate': 0.03}]}), isNull);
    final d = data([{...legacy, 'net_amount': 100}], [cash('receipt')]);
    expect(d.summary(period).values[OwnerReportMetric.salesTax], 1000);
    expect(d.summary(period).values[OwnerReportMetric.sales], 10000);
  });

  test('register includes all period invoices, with paid first and review below, without poisoning paid tax totals', () {
    final d = data([
      invoice('unpaid', date: '2026-11-01'),
      invoice('paid', date: '2026-11-20'),
      {...invoice('review', date: '2026-11-02'), 'tax_amount': null, '_balance_known': false},
      invoice('outside', date: '2026-10-31'),
    ], [cash('receipt', doc: 'paid')]);
    final register = OwnerReportPeriod(d, period, ReportTransactionBasis.invoices);
    expect(register.entries.map((entry) => entry.invoiceNumber), ['paid', 'unpaid', 'review']);
    expect(register.entries.length, d.invoicesIn(period).length);
    expect(register.paidInvoiceTotals.gross, 11000);
    expect(register.paidInvoiceTotals.net, 10000);
    expect(register.paidInvoiceTotals.tax, 1000);
    expect(register.totals.gross, 33000);
    expect(register.totals.tax, isNull);
  });

  test('unpaid review scope uses both ends of the selected invoice period', () {
    final d = data([
      {...invoice('legacy', date: '2011-09-28'), '_balance_known': false},
      invoice('before', date: '2026-10-31'),
      invoice('unpaid', date: '2026-11-01'),
      {...invoice('review', date: '2026-11-20'), '_balance_known': false},
      {...invoice('paid', date: '2026-11-19'), 'paid_amount': 110},
      invoice('after', date: '2026-11-21'),
    ], []);
    final unpaid = OwnerReportPeriod(d, period, ReportTransactionBasis.unpaid);
    expect(unpaid.entries.map((entry) => entry.invoiceNumber), ['unpaid', 'review']);
    expect(unpaid.entries.first.amountDue, 11000);
    expect(unpaid.entries.last.amountDue, isNull);
    expect(unpaid.totals.gross, 22000);
    expect(unpaid.totals.amountDue, isNull);
  });

  test('Overview tax and sales match current paid invoices for an earlier invoice month despite unlinked income', () {
    final october = ReportPeriod(DateTime(2026, 10), DateTime(2026, 10, 31));
    final d = data([
      {...invoice('g', date: '2026-10-29', gross: 7882.11, tax: 700), 'status':'closed', 'paid_amount': 7882.11},
      {...invoice('r', date: '2026-10-28', gross: 1637.63, tax: 145), 'status':'closed', 'paid_amount': 1637.63},
      invoice('unpaid', date: '2026-10-20'),
    ], [cash('unlinked', doc: null, amount: 500, date: '2026-10-10')]);
    final register = OwnerReportPeriod(d, october, ReportTransactionBasis.invoices);
    expect(register.paidInvoices.length, 2);
    expect(register.paidInvoiceTotals.gross, 951974);
    final summary = d.summary(october).values;
    expect(summary[OwnerReportMetric.sales], register.paidInvoiceTotals.net);
    expect(summary[OwnerReportMetric.salesTax], 84500);
    expect(summary[OwnerReportMetric.grossSales], 951974);
    expect(summary[OwnerReportMetric.income], 50000);
  });
  test('matching verified close proof resolves current paid balance without inventing a receipt date', () {
    final d = data([{...invoice('a'), 'status':'closed', 'paid_amount':0,
      '_balance_known':false, '_verified_closed_paid_cents':11000}], []);
    final register = OwnerReportPeriod(d, period, ReportTransactionBasis.invoices);
    expect(register.paidInvoices.length, 1);
    expect(register.totals.paid, 11000);
    expect(d.summary(period).values[OwnerReportMetric.salesTax], 1000);
    expect(d.summary(period).values[OwnerReportMetric.income], 0);
    expect(OwnerReportPeriod(d, period, ReportTransactionBasis.payments).entries, isEmpty);
  });

}
