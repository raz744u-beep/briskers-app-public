import 'package:briskers_app/services/local_invoice_write_off.dart';
import 'dart:convert';
import 'package:briskers_app/core/owner_report_models.dart';
import 'package:briskers_app/core/owner_report_payment_merge.dart';
import 'package:briskers_app/services/local_owner_reports.dart';
import 'package:briskers_app/services/local_payroll_repository.dart';
import 'package:briskers_app/services/local_invoice_closure.dart';
import 'package:briskers_app/services/local_financial_totals_journal.dart';
import 'package:briskers_app/services/owner_report_preferences.dart';
import 'package:briskers_app/services/local_financial_cache.dart';
import 'package:briskers_app/services/local_document_sql_store.dart';
import 'package:briskers_app/local/briskers_local_database.dart' show BriskersLocalDatabase;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

ReportRow invoice({String id = 'invoice', String job = 'job', num total = 1080, num? tax = 80,
  String date = '2026-11-19', List<ReportRow>? lines}) => {
  'id':id, 'kind':'invoice', 'business_id':'shop', 'job_id':job, 'customer_id':'customer',
  'customer_name':'Jennifer', 'document_date':date, 'status':'open', 'closed_at':0,
  'total_amount':total, 'tax_amount':?tax,
  'lines':lines ?? [{'id':'line','name':'Labor','line_kind':'labor','quantity':18,'unit_price':50,'net_amount':900}],
};
ReportRow credit({String id = 'allocation', int assigned = 1200, int actual = 0,
  int rate = 4000, int paid = 0, int paidMinutes = 0, bool done = false}) => {
  'allocation_id':id, 'business_id':'shop', 'job_id':'job', 'task_id':'task',
  'source_line_id':'line', 'invoice_id':'invoice', 'source_active':1,
  'actual_minutes':actual, 'estimated_minutes':assigned, 'rate_cents':rate,
  'paid_cents':paid, 'paid_minutes':paidMinutes, 'completed':done ? 1 : 0,
};
ReportRow expense(String id, num amount, {String? allocation}) => {
  'id':id, 'allocation_id':allocation ?? id, 'business_id':'shop', 'job_id':'job',
  'document_id':'invoice','direction':'expense','amount':amount,'transaction_date':'2026-11-19',
};
OwnerReportData data({List<ReportRow>? docs, List<ReportRow>? credits,
  List<ReportRow>? spend, List<ReportRow>? transactions, List<ReportRow>? jobs,
  List<String> issues = const [],
  Map<(String, String), OwnerLaborEstimate> ownerEstimates = const {},
  OwnerLaborProfile? ownerProfile,
}) => OwnerReportData(business:'shop', invoices:docs ?? [invoice()],
    labor:credits ?? [credit()], expenses:spend ?? [], transactions:transactions ?? [],
    jobs:jobs ?? [{'id':'job','business_id':'shop','status':'in_progress'}], readIssues:issues,
    ownerLaborEstimates: ownerEstimates, ownerLaborProfile: ownerProfile);
final period = ReportPeriod(DateTime(2026,11,1), DateTime(2026,11,30));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('uncollectible balance preserves the receipt and billed invoice', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final doc = {...invoice(total: 3096.05),
      'status': 'closed', 'paid_amount': 164.62, 'pending_payment': 0,
      'payments': [{'id': 'check', 'amount': 164.62}],
    };
    final store = LocalInvoiceWriteOff(db);
    expect(LocalInvoiceWriteOff.eligibleBalance({...doc, 'status': 'open'}), isNull);
    expect(LocalInvoiceWriteOff.eligibleBalance({...doc, 'pending_payment': 1}), isNull);
    await expectLater(store.set('shop', doc, isOwner: false, restore: false), throwsStateError);
    await store.set('shop', doc, isOwner: true, restore: false);
    await store.set('shop', doc, isOwner: true, restore: false);
    final projected = {...doc};
    await store.project('shop', [projected]);
    expect(projected['_uncollectible_cents'], 293143);
    expect(projected['payments'], doc['payments']);
    final register = OwnerReportPeriod(data(docs: [projected]), period,
        ReportTransactionBasis.invoices);
    expect(register.entries.single.amountDue, 0);
    expect(register.entries.single.paid, 16462);
    expect(register.entries.single.fullyPaid, isFalse);
    expect(register.totals.gross, 309605);
    final revised = {...doc, 'total_amount': 3200};
    await store.project('shop', [revised]);
    expect(revised['_uncollectible_cents'], isNull);
    await store.set('shop', doc, isOwner: true, restore: true);
    final restored = {...doc};
    await store.project('shop', [restored]);
    expect(restored['_uncollectible_cents'], isNull);
  });

  test('cash breakdown includes partial months and matches period totals', () {
    final selected = ReportPeriod(DateTime(2026, 9, 16), DateTime(2026, 11, 15));
    final report = data(transactions: [
      {'id': 'before', 'direction': 'income', 'amount': 90, 'transaction_date': '2026-09-15'},
      {'id': 'income', 'direction': 'income', 'amount': 150, 'transaction_date': '2026-09-16'},
      {'id': 'expense', 'direction': 'expense', 'amount': 200, 'transaction_date': 'undated'},
      {'id': 'after', 'direction': 'income', 'amount': 300, 'transaction_date': '2026-11-16'},
    ]);
    final breakdown = report.cashBreakdown(selected);
    expect(breakdown.days, 61);
    expect(breakdown.months.map((row) => row.month.month), [11, 10, 9]);
    expect(breakdown.months.map((row) => row.totals.income), [0, 0, 15000]);
    expect(breakdown.totals.income, 15000);
    expect(breakdown.totals.expenses, isNull);
    expect(breakdown.totals.net, isNull);
    final summary = report.summary(selected).values;
    expect(breakdown.totals.income, summary[OwnerReportMetric.income]);
    expect(breakdown.totals.expenses, summary[OwnerReportMetric.expenses]);
    expect(breakdown.totals.net, summary[OwnerReportMetric.net]);
  });

  test('report invalidation follows report tables and waits for transactions', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final reports = LocalOwnerReports(database: db);
    await db.customSelect('SELECT 1').get();
    final events = <int>[];
    final subscription = reports.changes().listen((_) => events.add(1));
    addTearDown(subscription.cancel);

    await db.customStatement("CREATE TABLE unrelated_report_test (value INTEGER)");
    await db.customStatement("INSERT INTO unrelated_report_test VALUES (1)");
    await Future<void>.delayed(Duration.zero);
    expect(events, isEmpty);

    await db.transaction(() async {
      await db.customStatement(
        "INSERT INTO local_customers (business_id,id,display_name) "
        "VALUES ('shop','committed','Saved customer')",
      );
      expect(events, isEmpty);
    });
    await Future<void>.delayed(Duration.zero);
    expect(events, hasLength(1));
  });

  test('Owner can reconcile an unlinked duplicate and retain the closed invoice payment', () {
    final docs = [{...invoice(total: 2173.52), 'status':'closed',
      'customer_name':'Synthetic Customer', 'document_number':'6300'}];
    final linked = {'id':'invoice-payment:operation', 'document_id':'invoice',
      'amount':2173.52, 'direction':'income', 'transaction_date':'2026-11-19', 'sync_state':'pending'};
    final unlinked = {'id':'standalone', 'kind':'customer_payment',
      'amount':2173.52, 'direction':'income', 'transaction_date':'2026-11-19',
      'counterparty':'  Synthetic  Customer  '};
    final rows = [linked, unlinked];
    OwnerReportPeriod payments(List<ReportRow> ledger, {Set<ReportPaymentMatch> confirmed = const {}}) {
      final transactions = OwnerReportPaymentMerge.combine(financial:ledger,
        receipts:[], invoices:docs, closedReceiptCents:{'invoice':{'receipt':217352}},
        confirmedMatches:confirmed);
      return OwnerReportPeriod(data(docs:docs, transactions:transactions), period,
        ReportTransactionBasis.payments);
    }
    final proposed = payments(rows);
    expect(proposed.verifiedIncome, 434704);
    final review = proposed.paymentsNeedingReview.single;
    expect(review.row['id'], 'standalone');
    expect(review.paymentReviewLabel, contains('Possible duplicate'));
    final match = review.paymentMatchCandidate!;
    final confirmed = payments(rows, confirmed:{match});
    expect(confirmed.verifiedIncome, 217352);
    expect(confirmed.paymentsNeedingReview, isEmpty);
    expect(confirmed.entries.single.invoiceNumber, '6300');
    expect(confirmed.entries.single.confirmedPaymentMatch, match);
    expect(unlinked.containsKey('document_id'), isFalse);
    expect(payments([...rows, {...unlinked, 'id':'another'}]).paymentsNeedingReview, isEmpty);
    expect(payments([linked, {...unlinked, 'transaction_date':'2026-11-20'}],
      confirmed:{match}).entries, hasLength(2));
  });

  test('balance-due register includes only positive verified balances in the period', () {
    final report = data(docs: [
      {...invoice(id: 'partial', total: 100, tax: 0), 'paid_amount': 40},
      {...invoice(id: 'paid'), 'paid_amount': 1080},
      {...invoice(id: 'unknown'), '_balance_known': false},
      {...invoice(id: 'prior', date: '2026-10-31'), 'paid_amount': 0},
    ]);
    final balances = OwnerReportPeriod(report, period, ReportTransactionBasis.balanceDue);
    expect(balances.entries.map((entry) => entry.invoice!['id']), ['partial']);
    expect(balances.totals.amountDue, 6000);
    final review = OwnerReportPeriod(report, period, ReportTransactionBasis.unpaid);
    expect(review.entries.map((entry) => entry.invoice!['id']), contains('unknown'));
  });

  test('projection uses all assigned hours, not billed hours or cash collected', () {
    final report = data(transactions:[{'id':'receipt','direction':'income','amount':50,'transaction_date':'2026-11-19'}],
      spend:[expense('part',100)]);
    final summary = report.summary(period);
    // $1,000 sales - $100 parts - 20 hours at $40 = $100.
    expect(summary.values[OwnerReportMetric.projected], 10000);
    expect(summary.values[OwnerReportMetric.income],5000);
    expect(summary.values[OwnerReportMetric.net],5000);
    expect(summary.values[OwnerReportMetric.billedSales],100000);
    expect(summary.values[OwnerReportMetric.billedTax],8000);
    expect(summary.values[OwnerReportMetric.openJobs],1);
  });
  test('projection always includes current jobs even outside the selected historical period', () {
    expect(data().summary(ReportPeriod(DateTime(2020),DateTime(2020,12,31))).values[OwnerReportMetric.projected],20000);
    expect(data().summary(ReportPeriod(DateTime(2020),DateTime(2020,12,31))).values[OwnerReportMetric.sales],0);
  });
  test('closed and completed jobs are excluded; zero closed timestamp is open', () {
    expect(data().openJobs,hasLength(1));
    for (final status in ['closed','completed','done','cancelled']) {
      expect(data(jobs:[{'id':'job','status':status}]).summary(period).values[OwnerReportMetric.projected],0);
    }
    expect(data(docs:[{...invoice(),'closed_at':'2026-11-19'}]).openJobs,isEmpty);
  });
  test('refresh recalculates changed invoice, assigned hours, job status and expenses', () {
    expect(data().summary(period).values[OwnerReportMetric.projected],20000);
    expect(data(docs:[invoice(total:1180)], credits:[credit(assigned:600)],spend:[expense('part',50)])
      .summary(period).values[OwnerReportMetric.projected],65000);
    expect(data(jobs:[{'id':'job','status':'closed'}]).summary(period).values[OwnerReportMetric.openJobs],0);
  });
  test('partially paid wages retain original paid cost and add only remaining assigned minutes', () {
    final report=data(credits:[credit(assigned:180, actual:60, rate:4000, paid:3500, paidMinutes:60)],
      spend:[{...expense('payroll',900),'payroll_operation_id':'week'}]);
    expect(report.jobFigure(report.openJobs.single,projected:true).labor,11500);
    expect(report.jobFigure(report.openJobs.single,projected:true).expenses,0);
    expect(report.jobFigure(report.openJobs.single,projected:false).labor,3500);
  });
  test('missing hours/rate or original payment coverage never creates fabricated profit', () {
    for (final credits in [<ReportRow>[], [credit(rate:0)], [{...credit(),'paid_operation_id':'paid'}],
      [credit(assigned:60, actual:60, paidMinutes:120, paid:8000)]]) {
      expect(data(credits:credits).summary(period).values[OwnerReportMetric.projected],isNull);
    }
    expect(data(docs:[invoice(tax:null)]).summary(period).values[OwnerReportMetric.billedSales],isNull);
  });
  test('duplicate credit IDs, explicit aliases and inactive unpaid allocations cannot multiply labor', () {
    final report=data(credits:[credit(), credit(), {...credit(id:'alias'),'duplicate_of_task_id':'task'},
      {...credit(id:'retired'),'source_active':0}]);
    expect(report.summary(period).values[OwnerReportMetric.projected],20000);
    final ambiguous=data(credits:[credit(), {...credit(id:'alias',paid:100,paidMinutes:60),'duplicate_of_task_id':'task'}]);
    expect(ambiguous.summary(period).values[OwnerReportMetric.projected],isNull);
  });
  test('business scope, split allocations, voids and reversed entries are respected', () {
    final report=data(docs:[invoice(),invoice(),{...invoice(id:'foreign'),'business_id':'foreign'}],
      spend:[expense('split',25,allocation:'a'),expense('split',25,allocation:'a'),expense('split',15,allocation:'b'),
        {...expense('foreign',1000),'business_id':'foreign'}, {...expense('void',1000),'status':'void'},
        {...expense('reversed',1000),'sync_state':'reversed'}]);
    expect(report.summary(period).values[OwnerReportMetric.billedSales],100000);
    expect(report.summary(period).values[OwnerReportMetric.projected],16000);
  });
  test('cash report distinguishes verified reporting amounts, refunds and expenses', () {
    final report=data(transactions:[
      {'id':'a','direction':'income','amount':100,'reporting_status':'verified','reporting_amount':97,'transaction_date':'2026-11-01'},
      {'id':'refund','direction':'income','amount':-10,'transaction_date':'2026-11-30T23:59:59'},
      {'id':'expense','direction':'expense','amount':120,'transaction_date':'2026-11-19'},
      {'id':'prior','direction':'income','amount':999,'transaction_date':'2026-10-31'},
    ]);
    expect(report.summary(period).values[OwnerReportMetric.income],8700);
    expect(report.summary(period).values[OwnerReportMetric.net],-3300);
  });
  test('unreadable saved financial data cannot become reassuring zero totals', () {
    expect(data(issues:['Saved financial records could not be read.']).summary(period).values[OwnerReportMetric.income],isNull);
    expect(data(issues:['Job expenses could not be read.']).summary(period).values[OwnerReportMetric.projected],isNull);
  });
  test('customers use stable IDs and historical visits, not equal names', () {
    final report=data(docs:[invoice(), invoice(id:'prior',date:'2026-10-01'),
      {...invoice(id:'new'),'customer_id':'other'}]);
    final rows=report.customers(period);
    expect(rows,hasLength(2));
    expect(rows.singleWhere((r)=>r.id=='customer').newCustomer,isFalse);
    expect(rows.singleWhere((r)=>r.id=='other').newCustomer,isTrue);
    // Job costs cannot all be charged to an incomplete period/customer selection.
    expect(rows.every((r)=>r.profit==null),isTrue);
  });
  test('job profitability uses complete invoiced jobs and a sales-weighted margin', () {
    final report = data(
      docs: [
        invoice(id: 'first', job: 'a', total: 1000, tax: 0, lines: []),
        invoice(id: 'second', job: 'a', total: 500, tax: 0, lines: []),
        invoice(id: 'third', job: 'b', total: 500, tax: 0, lines: []),
        invoice(id: 'split-current', job: 'split', total: 500, tax: 0, lines: []),
        invoice(id: 'split-prior', job: 'split', date: '2026-10-15', lines: []),
        invoice(id: 'missing-labor', job: 'incomplete'),
      ],
      jobs: [
        for (final id in ['a', 'b', 'split', 'incomplete']) {'id': id},
      ],
      credits: [],
      spend: [
        {...expense('parts-a', 600), 'job_id': 'a'},
        {...expense('parts-b', 400), 'job_id': 'b'},
      ],
    );
    final stats = report.jobProfitability(period);
    expect(stats.invoicedJobs, 4);
    expect(stats.includedJobs, 2);
    expect(stats.excludedJobs, hasLength(2));
    expect(stats.excludedJobs.first.reasons.single, contains('outside the date range'));
    expect(stats.excludedJobs.last.invoiceIssues['missing-labor'],
      contains('A labor line has no active mechanic assignment.'));
    expect(stats.averageProfit, 50000);
    expect(stats.margin, 50);
    expect(report.jobProfitability(period.shift(-1)).averageProfit, isNull);
  });

  test('profit uses the saved employee rate only for hours still unpaid', () {
    final allocation = {
      ...credit(assigned: 360, actual: 360, rate: 0, paid: 16000,
        paidMinutes: 240, done: true),
      'saved_employee_rate_cents': 4500,
    };
    final report = data(credits: [allocation]);
    expect(report.jobFigure(report.jobs.single, projected: false).labor, 25000);
    expect(report.jobProfitability(period).includedJobs, 1);

    final paidWhileOpen = data(credits: [{
      ...allocation, 'estimated_minutes': 240, 'actual_minutes': 0, 'completed': 0,
    }]);
    expect(paidWhileOpen.jobFigure(paidWhileOpen.jobs.single, projected: true).labor, 16000);

    final historical = data(credits: [{
      ...allocation, 'owner_prior_paid': 1, 'paid_cents': 0, 'paid_minutes': 0,
    }]);
    expect(historical.jobProfitability(period).excludedJobs.single.invoiceIssues['invoice'],
      contains('The original historical payroll cost is unavailable.'));
  });

  test('2026 pre-cutover jobs estimate only unassigned standard-rate labor', () {
    final year = ReportPeriod(DateTime(2026), DateTime(2026, 12, 31));
    final oldInvoice = invoice(date: '2026-10-19', total: 1180, lines: [
      {'id': 'line', 'name': 'Labor', 'quantity': 8, 'unit_price': 150},
    ]);
    final report = data(docs: [oldInvoice], credits: [], spend: [expense('parts', 50)]);
    final result = report.jobProfitability(year);
    expect(result.includedJobs, 1);
    expect(result.estimatedJobs, 1);
    // A discount reduced the invoice before tax to $1,100.
    expect(result.averageProfit, 73000);
    expect(report.jobFigure(report.jobs.single, projected: false).profit, isNull);
    expect(data(docs: [{...oldInvoice, 'document_date': '2026-11-09'}], credits: [])
      .jobProfitability(year).includedJobs, 0);
    expect(data(docs: [oldInvoice], credits: [
      credit(actual: 480, paidMinutes: 480, paid: 33000, done: true),
    ]).jobProfitability(year).estimatedJobs, 0);
  });

  test('owner costing uses saved or billed hours and retains actual mechanic pay', () {
    final unassigned = data(credits: [], ownerEstimates: {
      ('invoice', 'line'): (allocationId: null, minutes: 150),
    });
    expect(unassigned.ownerLaborOptions(unassigned.invoices.single).single.suggestedHours, 18);
    expect(unassigned.jobProfitability(period).profit, 90000);
    expect(unassigned.jobProfitability(period).estimatedJobs, 1);
    expect(unassigned.jobFigure(unassigned.jobs.single, projected: false).labor, isNull);
    expect(unassigned.invoicedLaborSales(period).cents,
        data(credits: []).invoicedLaborSales(period).cents);

    final owner = {...credit(id: 'owner', actual: 150, rate: 0, done: true),
      'saved_employee_name': 'Owner'};
    final mechanic = {...credit(id: 'mechanic', actual: 120, paid: 7000,
      paidMinutes: 120, done: true), 'saved_employee_name': 'Mechanic'};
    final estimates = {('invoice', 'line'): (allocationId: 'owner', minutes: 150)};
    final mixed = data(credits: [owner, mechanic], ownerEstimates: estimates);
    expect(mixed.ownerLaborOptions(mixed.invoices.single).single.suggestedHours, 2.5);
    expect(mixed.jobProfitability(period).profit, 83000);
    final laterPaid = data(credits: [
      {...owner, 'paid_minutes': 150, 'paid_cents': 15000}, mechanic,
    ], ownerEstimates: estimates);
    expect(laterPaid.jobProfitability(period).profit, 78000);
    expect(laterPaid.jobProfitability(period).estimatedJobs, 0);
    expect(data(credits: [owner, mechanic],
      ownerEstimates: {('invoice', 'line'): (allocationId: null, minutes: 150)},
    ).jobProfitability(period).includedJobs, 0);
  });

  test('profile matches completed owner labor by ID and only auto-costs newer work', () {
    final profile = (employeeId: 'raz', rateCents: 4000, linkedOn: DateTime(2026, 11, 20));
    final owner = {...credit(id: 'owner', rate: 0, actual: 150, done: true),
      'employee_id': 'raz', 'saved_employee_name': 'Raz'};
    final mechanic = {...credit(id: 'mechanic', actual: 120, paid: 7000,
      paidMinutes: 120, done: true), 'employee_id': 'mechanic',
      'saved_employee_name': 'Same display name'};
    final historical = data(credits: [owner, mechanic], ownerProfile: profile);
    expect(historical.historicalOwnerLabor.ready.single.estimate.minutes, 150);
    expect(historical.jobProfitability(period).includedJobs, 0);
    final newer = invoice(date: '2026-11-21');
    final future = data(docs: [newer], credits: [owner, mechanic], ownerProfile: profile);
    expect(future.historicalOwnerLabor.ready, isEmpty);
    expect(future.jobProfitability(period).profit, 83000);
    final ambiguous = data(credits: [{...owner, 'actual_minutes': 0}, mechanic],
      ownerProfile: profile);
    expect(ambiguous.historicalOwnerLabor.ready, isEmpty);
    expect(ambiguous.historicalOwnerLabor.review.single['id'], 'invoice');
    final billed = data(credits: [{...owner, 'actual_minutes': 0}],
      ownerProfile: profile);
    expect(billed.historicalOwnerLabor.ready.single.estimate.minutes, 18 * 60);
  });

  test('owner profile stores separate reporting rate scoped to the shop', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final reports = LocalOwnerReports(database: db);
    await reports.saveOwnerLaborProfile('shop', 'raz', 4000, assertOwnerGrant: () {});
    final first = (await reports.load('shop', isOwner: true)).ownerLaborProfile!;
    expect(first.employeeId, 'raz');
    expect(first.rateCents, 4000);
    expect(await reports.ownerLaborProfile('other'), isNull);
    await reports.saveOwnerLaborProfile('shop', 'raz', 4500, assertOwnerGrant: () {});
    final saved = (await reports.ownerLaborProfile('shop'))!;
    expect(saved.linkedOn, first.linkedOn);
    expect(saved.rateCents, 4500);
    expect((await reports.load('shop', isOwner: true)).labor, isEmpty);
  });

  test('owner labor estimates save and remove separately from financial records', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final reports = LocalOwnerReports(database: db);
    const entry = (allocationId: 'owner', minutes: 150);
    await expectLater(reports.saveOwnerLaborEstimate(
      'shop', 'invoice', 'line', entry, isCurrentOwner: () => false,
    ), throwsStateError);
    await reports.saveOwnerLaborEstimate(
      'shop', 'invoice', 'line', entry, isCurrentOwner: () => true,
    );
    final snapshot = await reports.load('shop', isOwner: true);
    expect(snapshot.ownerLaborEstimates[('invoice', 'line')], entry);
    expect(snapshot.labor, isEmpty);
    expect(snapshot.transactions, isEmpty);
    expect((await reports.load('other', isOwner: true)).ownerLaborEstimates, isEmpty);
    await reports.saveOwnerLaborEstimate(
      'shop', 'invoice', 'line', null, isCurrentOwner: () => true,
    );
    expect((await reports.load('shop', isOwner: true)).ownerLaborEstimates, isEmpty);
  });

  test('customer margin requires known profit and positive sales', () {
    final row = CustomerReportRow('customer', 'Sample Customer')
      ..sales = 10000
      ..profit = 6000;
    expect(row.margin, 60);
    row.profit = null;
    expect(row.margin, isNull);
    row.profit = 6000;
    row.sales = 0;
    expect(row.margin, isNull);
  });
  test('item quantities and labor hours remain separate; absent purchase costs remain unknown', () {
    final report=data(docs:[invoice(lines:[
      {'id':'part','item_id':'part','name':'Pump','quantity':2,'unit_price':100,'unit_cost':60},
      {'id':'other','name':'Coolant','quantity':1,'unit_price':25},
      {'id':'line','name':'Labor','quantity':18,'unit_price':50},
      {'id':'discount','name':'Discount','line_kind':'discount','quantity':1,'net_amount':-20},
    ])]);
    final rows=report.items(period);
    expect(rows.where((r)=>!r.labor&&!r.discount).fold<double>(0,(n,r)=>n+r.quantity),3);
    expect(rows.singleWhere((r)=>r.id=='part').profit,8000);
    expect(rows.singleWhere((r)=>r.name=='Coolant').cost,isNull);
    expect(rows.singleWhere((r)=>r.labor).quantity,18);
    expect(rows.singleWhere((r)=>r.discount).revenue,-2000);
  });
  test('generic labor combines catalog and manual invoice lines', () {
    final docs = [
      invoice(lines: [
        {'id': 'line', 'item_id': 'catalog-labor', 'name': 'Labor',
          'line_kind': 'labor', 'quantity': 1, 'net_amount': 150},
        {'id': 'manual', 'name': '  labour ', 'line_kind': 'item',
          'quantity': 2, 'net_amount': 300},
        {'id': 'service', 'name': 'Diagnostic labor', 'line_kind': 'labor',
          'quantity': 1, 'net_amount': 100},
      ]),
      invoice(id: 'another-invoice', lines: [
        {'id': 'another-line', 'item_id': 'another-catalog-labor', 'name': 'LABOR',
          'line_kind': 'labor', 'quantity': 0.5, 'net_amount': 75},
      ]),
    ];
    final credits = [
      credit(actual: 60, done: true),
      {...credit(id: 'manual-cost', actual: 120, done: true),
        'source_line_id': 'manual'},
      {...credit(id: 'another-cost', actual: 30, done: true),
        'source_line_id': 'another-line', 'invoice_id': 'another-invoice'},
    ];
    final rows = data(docs: docs, credits: credits).items(period);
    final labor = rows.singleWhere((row) => row.name == 'Labor');
    expect(labor.quantity, 3.5);
    expect(labor.revenue, 52500);
    expect(labor.cost, 14000);
    expect(labor.invoiceIds, {'invoice', 'another-invoice'});
    expect(rows.singleWhere((row) => row.name == 'Diagnostic labor').revenue, 10000);
    final partial = data(docs: docs, credits: credits.take(1).toList()).items(period);
    final partialLabor = partial.singleWhere((row) => row.name == 'Labor');
    expect(partialLabor.cost, isNull);
    expect(partialLabor.linesWithRecordedCost, 1);
    expect(partialLabor.lineCount, 3);
    expect(partialLabor.recordedCost, 4000);
    expect(partialLabor.profitWithRecordedCost, 11000);
    expect(partialLabor.marginWithRecordedCost, closeTo(73.33, 0.01));
  });
  test('item report reuses the date range and matches saved costs to the invoice line', () {
    final report = data(
      docs: [
        invoice(lines: [
          {'id': 'shared-line', 'name': 'Pump', 'quantity': 1, 'net_amount': 200},
        ]),
        invoice(id: 'previous', date: '2026-10-12', lines: [
          {'id': 'shared-line', 'name': 'Pump', 'quantity': 1, 'net_amount': 150},
        ]),
      ],
      spend: [
        {...expense('unassigned', 35), 'job_id': 'job'},
        {...expense('linked', 120), 'source_line_id': 'shared-line',
          'sales_document_line_id': 'shared-line'},
        {...expense('previous-cost', 80), 'document_id': 'previous',
          'sales_document_line_id': 'shared-line'},
      ],
    );
    final rows = report.items(period);
    expect(rows.single.cost, 12000);
    expect(report.items(ReportPeriod(period.start, period.end)), same(rows));
    final customers = report.customers(period);
    expect(report.customers(ReportPeriod(period.start, period.end)), same(customers));
    expect(report.items(period.shift(-1)).single.cost, 8000);
    expect(report.items(period).single.cost, 12000);
  });
  test('item costs use explicit saved job allocations and surface unassigned expenses', () {
    final report = data(
      docs: [
        invoice(lines: [
          {'id': 'pump-line', 'name': 'Pump', 'quantity': 1, 'net_amount': 150},
          {'id': 'shared-line', 'name': 'Filter', 'quantity': 1, 'net_amount': 25},
        ]),
        invoice(id: 'second', lines: [
          {'id': 'shared-line', 'name': 'Filter', 'quantity': 1, 'net_amount': 25},
        ]),
      ],
      spend: [
        {...expense('costed', 80), 'document_id': null, 'source_line_id': 'pump-line'},
        {...expense('ambiguous', 20), 'document_id': null, 'source_line_id': 'shared-line'},
        expense('invoice-expense', 35),
        {...expense('other-job', 90), 'job_id': 'other', 'document_id': null},
        {...expense('payroll', 40), 'payroll_operation_id': 'paid'},
      ],
    );
    final rows = report.items(period);
    final pump = rows.singleWhere((row) => row.name == 'Pump');
    final filter = rows.singleWhere((row) => row.name == 'Filter');
    expect(pump.cost, 8000);
    expect(filter.cost, isNull);
    expect(report.unassignedItemExpenses(pump), (count: 2, amount: 5500));
    expect(report.unassignedItemExpenses(filter), (count: 2, amount: 5500));
  });
  test('reviewed receipt descriptions match unique invoice items and reconcile saved amounts', () {
    ReportRow receipt(String id, num amount, List<ReportRow> items, {bool reviewed = true}) => {
      'id': id,
      'direction': 'expense',
      'amount': amount,
      'receipt_extraction': {'review_confirmed': reviewed, 'items': items},
    };

    final report = data(
      docs: [
        invoice(lines: [
          {'id': 'pump', 'name': 'Pump', 'description': 'Electric coolant pump', 'quantity': 1, 'net_amount': 220},
          {'id': 'seal', 'name': 'Pump seal', 'quantity': 2, 'net_amount': 50},
          {'id': 'filter-1', 'name': 'Filter', 'quantity': 1, 'net_amount': 25},
          {'id': 'filter-2', 'name': 'Filter', 'quantity': 1, 'net_amount': 25},
          {'id': 'hose', 'name': 'Hose', 'quantity': 1, 'net_amount': 90},
          {'id': 'sensor', 'name': 'Sensor', 'quantity': 1, 'net_amount': 90},
        ]),
      ],
      spend: [
        expense('matched', 125),
        expense('ambiguous', 20),
        expense('mismatch', 55),
        expense('unreviewed', 40),
      ],
      transactions: [
        receipt('matched', 125, [
          {'description': ' ELECTRIC coolant–pump ', 'quantity': 1, 'total_amount': 105},
          {'description': 'Pump seal', 'quantity': 2, 'unit_price': 10},
        ]),
        receipt('ambiguous', 20, [
          {'description': 'Filter', 'quantity': 1, 'total_amount': 20},
        ]),
        receipt('mismatch', 55, [
          {'description': 'Hose', 'quantity': 1, 'total_amount': 50},
        ]),
        receipt('unreviewed', 40, [
          {'description': 'Sensor', 'quantity': 1, 'total_amount': 40},
        ], reviewed: false),
      ],
    );
    final byName = {for (final row in report.items(period)) row.name: row};
    expect(byName['Pump']?.cost, 10500);
    expect(byName['Pump']?.linesMatchedToReceipts, 1);
    expect(byName['Pump seal']?.cost, 2000);
    expect(byName['Filter']?.cost, isNull);
    expect(byName['Hose']?.cost, isNull);
    expect(byName['Sensor']?.cost, isNull);
    expect(report.unassignedItemExpenses(byName['Pump']!), (count: 3, amount: 11500));
  });
  test('item labor aliases and duplicate IDs do not add paid or completed cost twice', () {
    final report=data(credits:[
      {...credit(actual:60,done:true), 'source_line_id': null, 'labor_line_id': 'line'},
      credit(actual:60,done:true),
      {...credit(id:'alias',actual:60,done:true),'duplicate_of_task_id':'task'},
      {...credit(id:'inactive',actual:0,done:false),'source_active':0}]);
    expect(report.items(period).single.cost,4000);
  });
  test('historical labor uses saved cost and an open allocation is not zero cost', () {
    expect(data().items(period).single.cost, isNull);
    final doc = invoice(lines: [
      {'id': 'line', 'name': 'Labor', 'line_kind': 'labor',
        'quantity': 2, 'net_amount': 300, 'unit_cost': 35},
    ]);
    expect(data(docs: [doc], credits: []).items(period).single.cost, 7000);
    expect(data(docs: [doc], credits: [credit(actual: 60, done: true)])
        .items(period).single.cost, 4000);
  });
  test('a second labor line without cost coverage cannot disappear from the forecast', () {
    final doc=invoice();
    doc['lines']=[...(doc['lines'] as List), {'id':'second','name':'Labor','quantity':2,'unit_price':150}];
    expect(data(docs:[doc]).summary(period).values[OwnerReportMetric.projected],isNull);
    final inactive=data(credits:[credit(), {...credit(id:'inactive',actual:60,done:true),'source_active':0}]);
    expect(inactive.summary(period).values[OwnerReportMetric.projected],isNull);
    expect(inactive.items(period).single.cost,isNull);
  });
  test('date presets are inclusive and preserve calendar days across leap months', () {
    final feb=ReportPeriod.preset('lastMonth',DateTime(2024,3,20));
    expect(feb.end,DateTime(2024,2,29));
    expect(feb.contains('2024-02-29T23:59:59-06:00'),isTrue);
    expect(feb.contains('2024-03-01'),isFalse);
    expect(ReportPeriod.preset('30days',DateTime(2026,11,20)).start,DateTime(2026,10,22));
    expect(feb.shift(1).end,DateTime(2024,3,31));
  });
  test('six Overview selections and custom dates survive a new preference instance', () async {
    const prefs=OwnerReportPreferences('tiles-shop');
    final custom=ReportPeriod(DateTime(2026,1,2),DateTime(2026,2,3));
    final tiles = [
      ...List.filled(4, OwnerReportMetric.projected),
      OwnerReportMetric.jobProfitMargin,
      OwnerReportMetric.averageJobProfit,
    ];
    await Future.wait([prefs.saveTiles(tiles),prefs.savePeriod(custom)]);
    const reopened=OwnerReportPreferences('tiles-shop');
    expect(await reopened.tiles(),tiles);
    expect((await reopened.period(DateTime(2027))).end,DateTime(2026,2,3));
    expect(await const OwnerReportPreferences('other-shop').tiles(),OwnerReportMetric.overviewDefaults);
    expect(data().customers(period).single.name,'Jennifer');
  });
  test('legacy tiles keep their selections and gain both default job reports', () async {
    SharedPreferences.setMockInitialValues({'owner_reports_overview_v1:bad':jsonEncode({
      'tiles':['projected','unknown','projected','income']})});
    const prefs=OwnerReportPreferences('bad');
    expect(await prefs.tiles(), [
      OwnerReportMetric.projected,
      OwnerReportMetric.expenses,
      OwnerReportMetric.projected,
      OwnerReportMetric.income,
      OwnerReportMetric.averageJobProfit,
      OwnerReportMetric.jobProfitMargin,
    ]);
    expect(()=>prefs.saveTiles([]),throwsArgumentError);
  });
  test('local repository denies unauthorized access before database reads', () async {
    final db=BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await expectLater(LocalOwnerReports(database:db).load('shop',isOwner:false),throwsStateError);
  });
  test('saved SQLite records load offline, remain scoped and do not mutate accounting rows', () async {
    final db=BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await LocalDocumentSqlStore.ensure(db);
    await db.customStatement("INSERT INTO local_jobs(id,business_id,access_scope,title,status) VALUES('job','shop','owner','Repair','in_progress')");
    await db.customStatement("INSERT INTO local_customers(id,business_id,display_name) VALUES('customer','shop','Jennifer')");
    await db.customStatement("INSERT INTO local_documents(id,business_id,kind,job_id,customer_id,total,document_date,status) VALUES('invoice','shop','invoice','job','customer',1080,'2026-11-19','open')");
    await db.customStatement('INSERT INTO local_document_details VALUES(?,?)',
      ['briskers_document_detail_shop_invoice',jsonEncode(invoice(lines:[]))]);
    final cache=LocalFinancialCache(database:db);
    await cache.saveTransactions('shop',[expense('parts',100),
      {'id':'income','direction':'income','amount':50,'transaction_date':'2026-11-19'},
      {'id':'foreign','business_id':'other','direction':'income','amount':9999,'transaction_date':'2026-11-19'}]);
    final before=(await db.customSelect('SELECT * FROM local_documents').get()).map((r)=>r.data).toList();
    final repository=LocalOwnerReports(database:db);
    final report=await repository.load('shop',isOwner:true);
    expect(report.summary(period).values[OwnerReportMetric.income],5000);
    expect(report.summary(period).values[OwnerReportMetric.expenses],10000);
    expect(report.summary(period).values[OwnerReportMetric.projected],90000);
    expect((await db.customSelect('SELECT * FROM local_documents').get()).map((r)=>r.data).toList(),before);
    expect((await repository.load('other',isOwner:true)).invoices,isEmpty);
  });
  test('upgrade-era invoice details remain available locally without migrating accounting records', () async {
    final db=BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues({'briskers_document_detail_shop_invoice':jsonEncode(invoice(lines:[]))});
    await db.customStatement("INSERT INTO local_documents(id,business_id,kind,total,document_date) VALUES('invoice','shop','invoice',1080,'2026-11-19')");
    final report=await LocalOwnerReports(database:db).load('shop',isOwner:true);
    expect(report.summary(period).values[OwnerReportMetric.billedSales],100000);
    expect(await db.customSelect('SELECT * FROM local_document_details').get(),isEmpty);
  });
  test('SQLite forecast reads assigned hours and frozen paid costs, excluding reversed coverage', () async {
    final db=BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await LocalPayrollRepository(db,business:'shop',owner:true).prepare();
    await LocalDocumentSqlStore.ensure(db);
    await db.customStatement("INSERT INTO local_jobs(id,business_id,access_scope,title,status) VALUES('job','shop','owner','Repair','in_progress')");
    await db.customStatement("INSERT INTO local_documents(id,business_id,kind,job_id,total,document_date) VALUES('invoice','shop','invoice','job',1080,'2026-11-19')");
    await db.customStatement('INSERT INTO local_document_details VALUES(?,?)',
      ['briskers_document_detail_shop_invoice',jsonEncode(invoice())]);
    await db.customStatement("INSERT INTO regular_payroll_task_sources(business_id,task_id,invoice_id,line_id,source_kind) VALUES('shop','task','invoice','line','invoice')");
    await db.customStatement("INSERT INTO regular_payroll_estimates VALUES('shop','task','chris',180)");
    await db.customStatement(
      "INSERT INTO regular_payroll_employees VALUES('shop','chris','Chris',4000,0)",
    );
    await db.customStatement("INSERT INTO local_mechanic_work_credits_v1(business_id,allocation_id,job_id,labor_line_id,task_id,employee_id,actual_minutes,rate_cents) VALUES('shop','allocation','job','line','task','chris',0,0)");
    await db.customStatement("INSERT INTO regular_payroll_work_coverage VALUES('shop','allocation','paid',60,3500,'{}')");
    await db.customStatement("INSERT INTO regular_payroll_work_coverage VALUES('shop','allocation','reversed',60,9900,'{}')");
    await db.customStatement("INSERT INTO regular_payroll_reversals_v1 VALUES('shop','reversed','owner','Correction','2026-11-19')");
    final repository=LocalOwnerReports(database:db);
    var report=await repository.load('shop',isOwner:true);
    expect(report.jobFigure(report.openJobs.single,projected:true).labor,11500);
    expect(report.summary(period).values[OwnerReportMetric.projected],88500);
    // The raw coverage fallback must also honor the reversal fence.
    await db.customStatement('DROP VIEW regular_payroll_active_coverage_v1');
    report=await repository.load('shop',isOwner:true);
    expect(report.jobFigure(report.openJobs.single,projected:true).labor,11500);
    expect((await db.customSelect('SELECT * FROM regular_payroll_work_coverage').get()),hasLength(2));
    await db.customStatement("UPDATE regular_payroll_employees SET rate=4500 WHERE id='chris'");
    report = await repository.load('shop', isOwner: true);
    expect(report.jobFigure(report.openJobs.single, projected: true).labor, 12500);
  });
  test('a locally finalized receipt represented in both journal and feed is received once', () async {
    final db=BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final receipt=<String,dynamic>{'invoice_id':'invoice','receipt_id':'receipt','operation_id':'receipt',
      'amount':100,'transaction_date':'2026-11-19','receipt_state':'local_finalized'};
    await LocalInvoiceClosureStore(db).prepareIncome();
    await db.customStatement('INSERT INTO local_finalized_invoice_income VALUES(?,?,?,?)',
      ['shop','invoice','receipt',jsonEncode(receipt)]);
    await LocalFinancialTotalsJournal(database:db).record('shop','invoice-payment:receipt',after:{
      ...receipt,'id':'invoice-payment:receipt','direction':'income','document_id':'invoice','locally_finalized_invoice_receipt':true});
    final report=await LocalOwnerReports(database:db).load('shop',isOwner:true);
    expect(report.summary(period).values[OwnerReportMetric.income],10000);
  });
  test('corrupt saved financial snapshot surfaces unknown rather than empty cash', () async {
    final db=BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.customStatement("INSERT INTO local_financial_cache(business_id,cache_key,payload_json) VALUES('shop','transactions_snapshot','broken')");
    final report=await LocalOwnerReports(database:db).load('shop',isOwner:true);
    expect(report.summary(period).values[OwnerReportMetric.net],isNull);
  });
  test('reports use corrected recovery snapshots and identities instead of stale Gloria and Reginald caches', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await LocalDocumentSqlStore.ensure(db);
    // The normal repository initializes the recovery schema before reading.
    await LocalOwnerReports(database: db).load('shop', isOwner: true);
    for (final entry in [
      (id: 'gloria', number: '6359', gross: 7882.11, tax: 700.00),
      (id: 'reginald', number: '6357', gross: 1637.63, tax: 145.00),
    ]) {
      final recovered = {...invoice(id: entry.id, total: entry.gross, tax: entry.tax, lines: []),
        'document_number': entry.id == 'gloria' ? null : entry.number,
        'status': 'closed', 'paid_amount': entry.gross};
      final stale = {...recovered, 'paid_amount': 0, 'tax_amount': null, 'document_number': null};
      for (final id in [entry.id, 'old-${entry.id}']) {
        await db.customStatement(
          "INSERT INTO local_documents(id,business_id,kind,total,document_date,status,document_number) "
          "VALUES(?,'shop','invoice',?,'2026-11-19','closed',?)",
          [id, entry.gross, id == 'gloria' ? entry.number : null],
        );
        await db.customStatement('INSERT INTO local_document_details VALUES(?,?)', ['briskers_document_detail_shop_$id', jsonEncode({...stale, 'id': id})]);
      }
      await db.customStatement('INSERT INTO recovery_document_cache VALUES(?,?,?)', ['shop', entry.id, jsonEncode(recovered)]);
      await db.customStatement('INSERT INTO recovery_commits(business_id,local_invoice_id,server_invoice_id,identities_json,original_json,proof_json) VALUES(?,?,?,?,?,?)', ['shop', 'old-${entry.id}', entry.id, '{}', '{}', '{}']);
    }
    final cache = LocalFinancialCache(database: db);
    await cache.saveTransactions('shop', [
      {'id':'g1','document_id':'old-gloria','direction':'income','amount':3000,'transaction_date':'2026-11-19'},
      {'id':'g2','document_id':'old-gloria','direction':'income','amount':4882.11,'transaction_date':'2026-11-19'},
      {'id':'r1','document_id':'old-reginald','direction':'income','amount':1637.63,'transaction_date':'2026-11-19'},
    ]);
    final report = await LocalOwnerReports(database: db).load('shop', isOwner: true);
    expect(report.invoices, hasLength(2));
    expect(report.invoices.map((r) => r['document_number']).toSet(), {'6359', '6357'});
    final register = OwnerReportPeriod(report, period, ReportTransactionBasis.invoices, now: DateTime(2026, 11, 20));
    expect(register.paidInvoices, hasLength(2));
    expect(register.totals.paid, 951974);
    expect(register.totals.amountDue, 0);
    expect(report.summary(period).values[OwnerReportMetric.salesTax], 84500);
    final stored = await db.customSelect("SELECT payload_json FROM local_document_details WHERE cache_key='briskers_document_detail_shop_gloria'").getSingle();
    expect((jsonDecode(stored.read<String>('payload_json')) as Map)['paid_amount'], 0);
  });

  test('reports read matching closed-payment proofs without treating closure dates as payment dates', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await LocalDocumentSqlStore.ensure(db);
    await LocalInvoiceClosureStore(db).prepare();
    final doc = {...invoice(), 'status':'closed', 'paid_amount':0, 'pending_payment':0};
    await db.customStatement("INSERT INTO local_documents(id,business_id,kind,total,document_date,status) VALUES('invoice','shop','invoice',1080,'2026-11-19','closed')");
    await db.customStatement('INSERT INTO local_document_details VALUES(?,?)', ['briskers_document_detail_shop_invoice', jsonEncode(doc)]);
    await db.customStatement('INSERT INTO local_invoice_closures(business_id,invoice_id,closed_at,operation_id,payload) VALUES(?,?,?,?,?)',
      ['shop','invoice','2026-11-20','close',jsonEncode({'total_cents':108000,'paid_cents':108000})]);
    final report = await LocalOwnerReports(database:db).load('shop',isOwner:true);
    final register = OwnerReportPeriod(report,period,ReportTransactionBasis.invoices);
    expect(register.totals.paid,108000);
    expect(register.paidInvoices.length,1);
    expect(report.summary(period).values[OwnerReportMetric.salesTax],8000);
    expect(report.summary(period).values[OwnerReportMetric.income],0);
    await db.customStatement("UPDATE local_invoice_closures SET reopened_at='2026-11-21' WHERE invoice_id='invoice'");
    final reopened = await LocalOwnerReports(database:db).load('shop',isOwner:true);
    expect(reopened.invoices.single.containsKey('_verified_closed_paid_cents'),isFalse);
  });

  test('Owner can reconcile locally saved income offline and undo the match', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final reports = LocalOwnerReports(database: db);
    final cache = LocalFinancialCache(database: db);
    for (final (id, amount) in [('one', 3500), ('two', 1637.63)]) {
      await db.customStatement(
        "INSERT INTO local_documents(id,business_id,kind,total,document_date,status,document_number) "
        "VALUES (?,'shop','invoice',?,'2026-11-03','closed',?)",
        [id, amount, id],
      );
    }
    final ledger = [
      for (final (id, amount) in [('one', 3500), ('two', 1637.62)])
        {
          'id': 'ledger-$id', 'document_id': id, 'direction': 'income',
          'amount': amount, 'transaction_date': '2026-11-03',
          'sync_state': 'pending',
        },
    ];
    final receipts = [
      for (final (id, amount) in [('one', 3500), ('two', 1637.63)])
        {
          'receipt_id': 'receipt-$id', 'invoice_id': id, 'amount': amount,
          'transaction_date': '2026-11-03', 'receipt_state': 'local_finalized',
        },
    ];
    await cache.saveTransactions('shop', ledger);
    await cache.saveInvoiceReceipts('shop', receipts);
    Future<OwnerReportPeriod> payments() async => OwnerReportPeriod(
      await reports.load('shop', isOwner: true), period,
      ReportTransactionBasis.payments,
    );
    final before = await payments();
    expect(before.verifiedIncome, 513762);
    final matches = before.paymentsNeedingReview
        .map((entry) => entry.paymentMatchCandidate!).toList();
    expect(matches, hasLength(2));
    Future<void> setMatch(ReportPaymentMatch match, {bool confirm = true}) =>
        reports.setPaymentMatch(
          'shop', match, confirm: confirm, ownerId: 'owner', assertAuthorized: () {},
        );
    for (final match in matches) {
      await setMatch(match);
    }
    final confirmed = await payments();
    expect(confirmed.paymentsNeedingReview, isEmpty);
    expect(confirmed.verifiedIncome, 513762);
    expect(confirmed.entries.map((entry) => entry.confirmedPaymentMatch), unorderedEquals(matches));
    expect(await cache.loadTransactions('shop'), ledger);
    expect(await cache.loadInvoiceReceipts('shop'), receipts);

    final mismatch = matches.singleWhere((match) => match.receiptCents != match.ledgerCents);
    await setMatch(mismatch, confirm: false);
    expect((await payments()).paymentsNeedingReview.single.paymentMatchCandidate, mismatch);
    await cache.saveTransactions('shop', [
      for (final row in ledger)
        if (row['id'] == 'ledger-two') {...row, 'amount': 1637.63} else row,
    ]);
    await expectLater(setMatch(mismatch), throwsStateError);
  });

  test('Owner can match legacy journal income using finalized or closed receipts', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final reports = LocalOwnerReports(database: db);
    final journal = LocalFinancialTotalsJournal(database: db);
    final cache = LocalFinancialCache(database: db);
    final closure = LocalInvoiceClosureStore(db);
    await closure.prepare();
    final receipts = <ReportRow>[];
    for (final (id, date, receiptAmount, incomeAmount, state) in [
      ('first', '2026-11-13', 3500, 3500, 'local_finalized'),
      ('second', '2026-11-03', 1637.63, 1637.62, 'local'),
    ]) {
      await db.customStatement(
        "INSERT INTO local_documents(id,business_id,kind,total,document_date,status,document_number) "
        "VALUES (?,'shop','invoice',?,?,'closed',?)",
        [id, receiptAmount, date, id],
      );
      await db.customStatement(
        "INSERT INTO local_invoice_closures(business_id,invoice_id,closed_at,operation_id,payload) "
        "VALUES ('shop',?,?,'close','{}')", [id, date],
      );
      final receiptId = 'receipt-$id';
      if (state == 'local') {
        await closure.saveFinalized('shop', id, {receiptId: reportCents(receiptAmount)!});
      }
      receipts.add({
        'receipt_id': receiptId, 'invoice_id': id, 'amount': receiptAmount,
        'transaction_date': date, 'receipt_state': state,
      });
      final transactionId = 'invoice-payment:older-$id';
      await journal.record('shop', transactionId, after: {
        'id': transactionId, 'operation_id': 'older-$id', 'document_id': id,
        'amount': incomeAmount, 'direction': 'income', 'transaction_date': date,
        'sync_state': 'pending',
      });
    }
    await cache.saveInvoiceReceipts('shop', receipts);
    final savedJournal = await journal.overlayCachedRows('shop', []);
    Future<OwnerReportPeriod> payments() async => OwnerReportPeriod(
      await reports.load('shop', isOwner: true), period,
      ReportTransactionBasis.payments,
    );
    final pending = await payments();
    expect(pending.paymentsNeedingReview, hasLength(2));
    for (final entry in pending.paymentsNeedingReview) {
      final match = entry.paymentMatchCandidate;
      expect(match, isNotNull);
      await reports.setPaymentMatch('shop', match!, confirm: true,
        ownerId: 'owner', assertAuthorized: () {});
    }
    final confirmed = await payments();
    expect(confirmed.paymentsNeedingReview, isEmpty);
    expect(confirmed.verifiedIncome, pending.verifiedIncome);
    expect(confirmed.verifiedIncome, 513762);
    expect(await cache.loadInvoiceReceipts('shop'), receipts);
    expect(await journal.overlayCachedRows('shop', []), savedJournal);
  });

}
