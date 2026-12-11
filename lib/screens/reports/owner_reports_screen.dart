import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/briskers_colors.dart';
import '../../core/module_modal_theme.dart';
import '../../core/owner_report_models.dart';
import 'employee_reports_pane.dart';
import 'owner_report_panel.dart';
import 'owner_report_transactions_screen.dart';
import 'projected_net_income_dialog.dart';
import 'shop_closeout_screen.dart';
import 'year_end_report_screen.dart';
import '../../services/local_owner_reports.dart';
import '../../services/owner_report_preferences.dart';
import '../../widgets/briskers_curved_tabs.dart';
import '../../widgets/briskers_dialog.dart';
import '../../widgets/owner_report_trend.dart';
import '../customers/customer_detail_screen.dart';
import '../jobs/job_detail_screen.dart';
import '../jobs/job_document_screen.dart';
import '../payroll/approved_tasks_ui.dart';
import '../payroll/owner_payroll_screen.dart';

typedef OwnerQuickViewSnapshot = ({
  ReportPeriod period,
  OwnerReportData data,
  List<({OwnerReportMetric metric, String title, String value})> tiles,
});

class OwnerReportsScreen extends StatefulWidget {
  const OwnerReportsScreen({super.key, required this.businessId, required this.isOwner,
    this.sharedBottomNavigationBar, this.repository});
  final String businessId;
  final bool isOwner;
  final Widget? sharedBottomNavigationBar;
  final LocalOwnerReports? repository;
  static Future<void> showQuickView(
    BuildContext context, {
    required Future<OwnerQuickViewSnapshot?> snapshot,
    required OwnerQuickViewSnapshot? cached,
    required Future<OwnerReportData> Function() reload,
    Widget? sharedBottomNavigationBar,
  }) {
    final theme = moduleModalTheme(
      Theme.of(context),
      BriskersColors.tabGreen,
    );
    return showDialog<void>(
      context: context,
      builder: (context) => Theme(
        data: theme,
        child: Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: FutureBuilder(
                future: snapshot,
                initialData: cached,
                builder: (context, state) {
                  final report = state.data ?? cached;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              report == null ? 'Quick View' : _quickViewDates(report.period),
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.of(context).pop(),
                            tooltip: 'Close Quick View',
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                      _quickViewTiles(context, report, sharedBottomNavigationBar, reload),
                      if (report == null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(state.connectionState == ConnectionState.done
                              ? 'Saved reports could not be read.'
                              : 'Preparing saved figures…'),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _quickViewDates(ReportPeriod period) {
    final date = DateFormat.yMMMd();
    return '${date.format(period.start)} – ${date.format(period.end)}';
  }

  static OwnerQuickViewSnapshot prepareQuickView(
    OwnerReportData data,
    List<OwnerReportMetric> tiles,
    ReportPeriod period,
  ) {
    final summary = data.summary(period);
    final payments = OwnerReportPeriod(
      data,
      period,
      ReportTransactionBasis.payments,
      includeBalances: false,
    );
    final visibleTiles = tiles.take(OwnerReportMetric.defaults.length);
    final jobFigures = visibleTiles.any((metric) => metric.isJobProfitability)
        ? data.jobProfitability(period)
        : null;
    return (
      period: period,
      data: data,
      tiles: visibleTiles.map((metric) {
        final (title, value) = _OwnerReportsScreenState._overviewFigure(
          metric,
          summary,
          payments,
          data.openJobForecast.subtotal,
          jobFigures: jobFigures,
        );
        return (metric: metric, title: title, value: value);
      }).toList(growable: false),
    );
  }

  static Widget _quickViewTiles(
    BuildContext context,
    OwnerQuickViewSnapshot? report,
    Widget? sharedBottomNavigationBar,
    Future<OwnerReportData> Function() reload,
  ) {
    final tiles = report?.tiles ?? [
      for (final metric in OwnerReportMetric.defaults)
        (metric: metric, title: metric.label, value: '—'),
    ];
    return GridView.count(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      crossAxisCount: 2,
      crossAxisSpacing: 8,
      mainAxisSpacing: 8,
      mainAxisExtent: 64 + MediaQuery.textScalerOf(context).scale(52),
      children: [
        for (final tile in tiles)
          _quickViewTile(context, tile.metric, tile.title, tile.value,
            onTap: report == null ? null : () => _openQuickViewMetric(
              context, report, tile.metric, sharedBottomNavigationBar, reload,
            ),
          ),
      ],
    );
  }

  static Widget _quickViewTile(
    BuildContext context,
    OwnerReportMetric metric,
    String title,
    String value, {
    VoidCallback? onTap,
  }) {
    final style = _OwnerReportsScreenState._style(metric);
    return _OwnerReportsScreenState._tile(
      context, title, value, style.icon, style.color, onTap: onTap,
    );
  }

  static Future<void> _openQuickViewMetric(
    BuildContext context,
    OwnerQuickViewSnapshot report,
    OwnerReportMetric metric,
    Widget? dock,
    Future<OwnerReportData> Function() reload,
  ) async {
    final data = report.data;
    Future<void> open(Widget screen) =>
        Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => screen));
    final basis = switch (metric) {
      OwnerReportMetric.income => ReportTransactionBasis.payments,
      OwnerReportMetric.balanceDue => ReportTransactionBasis.balanceDue,
      OwnerReportMetric.billedGross || OwnerReportMetric.billedSales ||
      OwnerReportMetric.billedTax || OwnerReportMetric.sales ||
      OwnerReportMetric.salesTax || OwnerReportMetric.grossSales ||
      OwnerReportMetric.averageSale => ReportTransactionBasis.invoices,
      _ => null,
    };
    if (basis != null) {
      await open(OwnerReportTransactionsScreen(
        businessId: data.business, isOwner: true, data: data, period: report.period,
        initialBasis: basis, sharedBottomNavigationBar: dock, reload: reload,
      ));
      return;
    }
    final money = _OwnerReportsScreenState._money;
    Future<void> openJob(ReportRow job) => open(JobDetailScreen(
      businessId: data.business, jobId: job['id'].toString(), roleCode: 'owner',
      bottomNavigationBar: dock,
    ));
    Future<void> openInvoice(ReportRow invoice) => open(JobDocumentScreen(
      businessId: data.business, documentId: invoice['id'].toString(),
      isOwner: true, roleCode: 'owner', canManageExpenses: true,
      initialDocumentSummary: invoice, sharedBottomNavigationBar: dock,
    ));
    if (metric == OwnerReportMetric.projected) {
      await showDialog<void>(
        context: context,
        builder: (_) => ProjectedNetIncomeDialog(
          data: data,
          money: money,
          onJob: (job) => unawaited(openJob(job)),
          onInvoice: (invoice) => unawaited(openInvoice(invoice)),
        ),
      );
      return;
    }
    final jobFigures = metric.isJobProfitability ? data.jobProfitability(report.period) : null;
    await showDialog<void>(context: context, builder: (dialogContext) => BriskersDialog(
      title: metric.label,
      icon: _OwnerReportsScreenState._style(metric).icon,
      content: SizedBox(width: 520, child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(metric.description),
          const SizedBox(height: 12),
          if (metric == OwnerReportMetric.openJobs)
            ..._forecastDetails(data, money, onJob: openJob, onInvoice: openInvoice)
          else if (jobFigures != null) ...[
            Text('${jobFigures.includedJobs} of ${jobFigures.invoicedJobs} invoiced jobs included'),
            ListTile(title: const Text('Sales'), trailing: Text(money(jobFigures.sales))),
            ListTile(title: const Text('Profit'), trailing: Text(money(jobFigures.profit))),
          ] else if (metric == OwnerReportMetric.expenses) ...[
            Text(_quickViewDates(report.period), style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            ..._stripedExpenseRows(
              data, report.period, money, (row) => reportCents(row['amount']),
            ),
          ] else ...[
            Text(_quickViewDates(report.period)),
            for (final row in data.transactions.where((row) =>
                data.inPeriod(report.period, row['transaction_date']) &&
                (row['direction'] == 'expense' ||
                    (metric == OwnerReportMetric.net && row['direction'] == 'income'))))
              Builder(builder: (_) {
                final expense = row['direction'] == 'expense';
                final cents = expense
                    ? reportCents(row['amount'])
                    : reportIncomeCents(row);
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(row['counterparty']?.toString() ??
                    (expense ? 'Expense' : 'Income')),
                  subtitle: Text('${expense ? 'Expense' : 'Income'} · ${row['transaction_date'] ?? ''}'),
                  trailing: Text(money(expense && metric == OwnerReportMetric.net && cents != null
                    ? -cents : cents)),
                );
              }),
          ],
        ],
      )),
      actions: [OutlinedButton(
        style: BriskersDialog.cancelStyle,
        onPressed: () => Navigator.pop(dialogContext),
        child: const Text('Close'),
      )],
    ));
  }

  @override
  State<OwnerReportsScreen> createState() => _OwnerReportsScreenState();
}

Iterable<Widget> _stripedExpenseRows(
  OwnerReportData data,
  ReportPeriod period,
  String Function(int?) money,
  int? Function(ReportRow) amount,
) {
  final expenses = data.transactions.where(
    (row) =>
        row['direction'] == 'expense' &&
        data.inPeriod(period, row['transaction_date']),
  );
  final dateFormat = DateFormat.yMMMd();
  return expenses.indexed.map((entry) {
    final (index, row) = entry;
    final date = data.dateOf(row['transaction_date']);
    return Material(
      color: Colors.transparent,
      child: ListTile(
        key: ValueKey(('striped-expense', index)),
        dense: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
        tileColor: index.isEven ? BriskersColors.ownerAttentionSurface : null,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10),
        title: Text(
          row['counterparty']?.toString() ?? 'Expense',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: date == null ? null : Text(dateFormat.format(date)),
        trailing: Text(
          money(amount(row)),
          style: const TextStyle(
            color: BriskersColors.destructive,
            fontWeight: FontWeight.w800,
            fontSize: 15,
          ),
        ),
      ),
    );
  });
}

List<Widget> _forecastDetails(
  OwnerReportData data,
  String Function(int?) money, {
  required Future<void> Function(ReportRow) onJob,
  required Future<void> Function(ReportRow) onInvoice,
}) {
  return [
    const Text('Current open jobs · independent of the date range', style: TextStyle(fontWeight: FontWeight.w700)),
    const SizedBox(height: 8),
    for (final job in data.openJobs) Builder(builder: (context) {
      final figure = data.jobFigure(job, projected: true);
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ListTile(contentPadding: EdgeInsets.zero,
          title: Text('${job['job_number'] ?? 'Job'} · ${job['customer_name'] ?? job['title'] ?? ''}'),
          subtitle: Text('Sales ${money(figure.sales)} · Expenses ${money(figure.expenses)}\nAssigned labor ${money(figure.labor)}'),
          trailing: Text(money(figure.profit), style: const TextStyle(fontWeight: FontWeight.w700)),
          onTap: () => onJob(job)),
        for (final issue in figure.issues) Text(issue, style: const TextStyle(fontSize: 12, color: BriskersColors.secondaryText)),
        if (figure.invoices.isEmpty)
          const Text('No saved invoice for this job.',
            style: TextStyle(fontSize: 12, color: BriskersColors.secondaryText)),
        for (final doc in figure.invoices)
          ListTile(
            dense: true,
            contentPadding: const EdgeInsetsDirectional.only(start: 8),
            leading: const Icon(Icons.receipt_long_outlined, color: BriskersColors.invoices),
            title: Text(
              (doc['document_number']?.toString().trim().isNotEmpty ?? false)
                  ? 'Invoice #${doc['document_number']}' : 'Open invoice',
              style: const TextStyle(
                color: BriskersColors.invoices, decoration: TextDecoration.underline,
              ),
            ),
            subtitle: figure.invoiceIssues.containsKey(doc['id'])
                ? Text(figure.invoiceIssues[doc['id']]!.join('\n')) : null,
            trailing: const Icon(Icons.chevron_right),
            onTap: () => onInvoice(doc),
          ),
        const Divider(),
      ]);
    }),
    if (data.openJobs.isEmpty) const Text('No open jobs.'),
    const Text('This is a known-cost estimate, not money received. Costs not yet recorded and unallocated shop overhead are not included.',
      style: TextStyle(fontSize: 12, color: BriskersColors.secondaryText)),
  ];
}

class _OwnerReportsScreenState extends State<OwnerReportsScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final TabController _tabs;
  late LocalOwnerReports _repository;
  late OwnerReportPreferences _preferences;
  OwnerReportData? _data;
  late ReportPeriod _period;
  List<OwnerReportMetric> _tiles = [...OwnerReportMetric.overviewDefaults];
  StreamSubscription<void>? _reportChanges;
  final _scrolling = <BuildContext>{};
  bool _visible = false;
  bool _foreground = true;
  bool _loading = false;
  bool _refreshScheduled = false;
  bool _loadPreferences = false;
  Completer<void>? _pendingRefresh;
  VoidCallback? _pendingUpdate;
  int _generation = 0, _periodEdits = 0;
  int _tabIndex = 0;
  int _visibleCashMonths = 6;
  String? _error;
  String _customerQuery = '', _itemQuery = '', _customerRank = 'Sales', _itemRank = 'Revenue', _itemFilter = 'All Items';
  bool _allCustomers = false, _allItems = false;
  final _customerSearch = TextEditingController();
  final _itemSearch = TextEditingController();
  final _employeeReports = GlobalKey<EmployeeReportsPaneState>();
  static final _currency = NumberFormat.simpleCurrency(locale: 'en_US');
  static final _itemQuantity = NumberFormat('#,##0.##');
  static String _money(int? cents) => cents == null ? 'Not recorded' : _currency.format(cents / 100);
  static String _percent(double? value) => value == null ? 'Not recorded' : '${value.toStringAsFixed(1)}%';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tabs = TabController(length: 6, vsync: this)..addListener(_tabChanged);
    _period = ReportPeriod.preset('thisMonth', DateTime.now());
    _scope();
  }
  void _scope() {
    final generation = ++_generation;
    _customerQuery = _itemQuery = '';
    _customerSearch.clear();
    _itemSearch.clear();
    _repository = widget.repository ?? LocalOwnerReports();
    _preferences = OwnerReportPreferences(widget.businessId);
    unawaited(_reportChanges?.cancel());
    _reportChanges = null;
    _pendingRefresh?.complete();
    _pendingRefresh = null;
    _pendingUpdate = null;
    _loadPreferences = false;
    if (!widget.isOwner) return;
    _reportChanges = _repository.changes().listen((_) {
      if (mounted && generation == _generation) unawaited(_load());
    });
    unawaited(_load(preferences: true));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = ModalRoute.isCurrentOf(context) != false;
    if (_visible) {
      _scheduleRefresh();
    } else {
      _scrolling.clear();
    }
  }

  @override
  void didUpdateWidget(covariant OwnerReportsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.businessId != widget.businessId ||
        oldWidget.isOwner != widget.isOwner ||
        oldWidget.repository != widget.repository) {
      _data = null;
      _error = null;
      _scope();
    }
  }

  void _tabChanged() {
    if (!mounted || _tabIndex == _tabs.index) return;
    _tabIndex = _tabs.index;
    _scrolling.clear();
    setState(() {});
    _scheduleRefresh();
  }

  bool _onScroll(ScrollNotification notification) {
    final source = notification.context;
    if (source == null) return false;
    if (notification is ScrollStartNotification) {
      _scrolling.add(source);
    } else if (notification is ScrollEndNotification) {
      _scrolling.remove(source);
      _scheduleRefresh();
    }
    return false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      _scheduleRefresh();
    } else {
      _scrolling.clear();
    }
  }

  @override
  void dispose() {
    _generation++;
    unawaited(_reportChanges?.cancel());
    _pendingRefresh?.complete();
    _tabs.dispose();
    _customerSearch.dispose();
    _itemSearch.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _load({bool preferences = false}) {
    if (!widget.isOwner || !mounted) return Future<void>.value();
    _loadPreferences |= preferences;
    final pending = _pendingRefresh ??= Completer<void>();
    _scheduleRefresh();
    return pending.future;
  }

  bool get _canRefresh => mounted && widget.isOwner && _visible &&
      _foreground && _scrolling.isEmpty;

  void _scheduleRefresh() {
    if (!_canRefresh || _refreshScheduled ||
        (_pendingUpdate == null && (_pendingRefresh == null || _loading))) {
      return;
    }
    _refreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshScheduled = false;
      if (!_canRefresh) return;
      final update = _pendingUpdate;
      _pendingUpdate = null;
      update?.call();
      final pending = _pendingRefresh;
      if (pending != null && !_loading) {
        _pendingRefresh = null;
        final preferences = _loadPreferences;
        _loadPreferences = false;
        unawaited(_readReport(pending, preferences: preferences));
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _readReport(
    Completer<void> pending, {
    required bool preferences,
  }) async {
    _loading = true;
    final generation = _generation;
    final business = widget.businessId;
    final periodEdits = _periodEdits;
    final settings = _preferences;
    bool current() => mounted && generation == _generation && widget.isOwner;
    try {
      final data = await _repository.load(business, isOwner: true);
      final tiles = preferences ? await settings.tiles() : null;
      final period = preferences ? await settings.period(DateTime.now()) : null;
      if (current()) {
        // A read already in progress can finish during a drag. Keep the
        // displayed figures in place until that scroll has settled.
        _pendingUpdate = () => setState(() {
          _data = data;
          if (tiles != null) _tiles = tiles;
          if (period != null && periodEdits == _periodEdits) _period = period;
          _error = null;
        });
      }
    } catch (_) {
      if (current()) {
        _pendingUpdate = () => setState(() {
          _error = 'Saved reports could not be read. Please refresh.';
        });
      }
    } finally {
      _loading = false;
      pending.complete();
      _scheduleRefresh();
    }
  }

  Future<void> _open(Widget page) =>
      Navigator.push<void>(context, MaterialPageRoute(builder: (_) => page));

  Future<void> _setPeriod(ReportPeriod period) async {
    if (!mounted) return;
    _periodEdits++;
    setState(() {
      _period = period;
      _visibleCashMonths = 6;
    });
    try {
      await _preferences.savePeriod(period);
    } catch (_) { if (mounted) _notice('The period changed, but could not be saved for next time.'); }
  }
  void _notice(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  Future<void> _choosePeriod() async {
    final choice = await showDialog<String>(context: context, builder: (context) => BriskersDialog(
      title: 'Report period', content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        for (final entry in const {'thisMonth':'This Month','lastMonth':'Last Month','30days':'Last 30 Days',
          '60days':'Last 60 Days','90days':'Last 90 Days','last3Months':'Last 3 Months',
          'last6Months':'Last 6 Months','thisYear':'This Year','custom':'Custom Dates'}.entries)
          ListTile(key: ValueKey('report-period-${entry.key}'), selected: _period.preset == entry.key,
            selectedTileColor: const Color(0xFFDCEBFE), title: Text(entry.value),
            trailing: _period.preset == entry.key ? const Icon(Icons.check, color: BriskersColors.tabBlue) : null,
            onTap: () => Navigator.pop(context, entry.key)),
      ])), actions: [OutlinedButton(style: BriskersDialog.cancelStyle,
        onPressed: () => Navigator.pop(context), child: const Text('Cancel'))]));
    if (choice == null || !mounted) return;
    if (choice != 'custom') { await _setPeriod(ReportPeriod.preset(choice, DateTime.now())); return; }
    final dates = await showDateRangePicker(context: context, firstDate: DateTime(2000), lastDate: DateTime(2100),
      initialDateRange: DateTimeRange(start: _period.start, end: _period.end),
      builder: (context, child) => Theme(data: Theme.of(context).copyWith(
        colorScheme: Theme.of(context).colorScheme.copyWith(primary: BriskersColors.tabBlue)), child: child!));
    if (dates != null && mounted) await _setPeriod(ReportPeriod(dates.start, dates.end));
  }

  static ({IconData icon, Color color}) _style(OwnerReportMetric metric) => switch (metric) {
    OwnerReportMetric.income => (icon: Icons.account_balance_wallet_outlined, color: const Color(0xFF159D2A)),
    OwnerReportMetric.expenses => (icon: Icons.receipt_long_outlined, color: BriskersColors.expenses),
    OwnerReportMetric.net => (icon: Icons.bar_chart, color: const Color(0xFF1674E9)),
    OwnerReportMetric.sales => (icon: Icons.sell_outlined, color: const Color(0xFF8435C8)),
    OwnerReportMetric.projected => (icon: Icons.auto_graph, color: BriskersColors.confirm),
    OwnerReportMetric.openJobs => (icon: Icons.build_outlined, color: BriskersColors.jobs),
    OwnerReportMetric.averageSale => (icon: Icons.trending_up, color: BriskersColors.tabPurple),
    OwnerReportMetric.salesTax => (icon: Icons.calculate_outlined, color: BriskersColors.tabGray),
    OwnerReportMetric.grossSales => (icon: Icons.receipt_long_outlined, color: BriskersColors.invoices),
    OwnerReportMetric.billedSales => (icon:Icons.sell_outlined,color:BriskersColors.tabPurple),
    OwnerReportMetric.billedTax => (icon:Icons.calculate_outlined,color:BriskersColors.tabGray),
    OwnerReportMetric.billedGross => (icon:Icons.receipt_long_outlined,color:BriskersColors.invoices),
    OwnerReportMetric.balanceDue => (icon: Icons.pending_actions_outlined, color: const Color(0xFF8B4A12)),
    OwnerReportMetric.averageJobProfit => (icon: Icons.payments_outlined, color: BriskersColors.tabGreen),
    OwnerReportMetric.jobProfitMargin => (icon: Icons.percent, color: BriskersColors.tabGreen),
  };

  Future<void> _chooseTile(int slot) async {
    final choice = await showDialog<OwnerReportMetric>(context: context, builder: (context) => BriskersDialog(
      title: 'Choose report for tile ${slot + 1}', icon: Icons.dashboard_customize_outlined,
      content: Column(mainAxisSize: MainAxisSize.min, children: [for (final metric in OwnerReportMetric.values)
        ListTile(key: ValueKey('choose-report-${metric.name}'),
          leading: Icon(_style(metric).icon, color: _style(metric).color),
          title: Text(metric.label), subtitle: Text(metric.description),
          trailing: _tiles[slot] == metric ? const Icon(Icons.check, color: BriskersColors.confirm) : null,
          onTap: () => Navigator.pop(context, metric)),
      ]), actions: [OutlinedButton(style: BriskersDialog.cancelStyle,
        onPressed: () => Navigator.pop(context), child: const Text('Cancel'))]));
    if (choice == null || !mounted) return;
    final next = [..._tiles]..[slot] = choice;
    try { await _preferences.saveTiles(next); if (mounted) setState(() => _tiles = next); }
    catch (_) { if (mounted) _notice('The tile selection could not be saved.'); }
  }

  static Widget _tile(BuildContext context, String title, String value, IconData icon, Color color, {String? subtitle, VoidCallback? onTap,
    VoidCallback? onEdit, Key? key, bool compact = false}) => Material(key: key, color: Colors.white,
      borderRadius: BorderRadius.circular(18), elevation: 1,
      child: InkWell(borderRadius: BorderRadius.circular(18), onTap: onTap, onLongPress: onEdit,
        child: Container(
          padding: compact
              ? const EdgeInsets.symmetric(horizontal: 10, vertical: 3)
              : const EdgeInsets.all(10),
          decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18), border: Border.all(color: const Color(0xFFE1E8F4), width: 2),
          gradient: LinearGradient(colors: [Colors.white, color.withValues(alpha: .18)])),
          child: onEdit == null && !compact ? Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
            CircleAvatar(radius: 15, backgroundColor: color.withValues(alpha: .12),
              child: Icon(icon, color: color, size: 22)),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(title, textAlign: TextAlign.center,
                softWrap: false, semanticsLabel: title.replaceAll('\n', ' '),
                style: const TextStyle(fontSize: 12, height: 1.1, fontWeight: FontWeight.w800)),
            ),
            const SizedBox(height: 6),
            FittedBox(fit: BoxFit.scaleDown, child: Text(value,
              style: const TextStyle(fontSize: 25, height: 1.1, fontWeight: FontWeight.w800, color: Color(0xFF111A31)))),
          ]) : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Stack(alignment: Alignment.center, children: [
              if (compact) const SizedBox(height: 32),
              CircleAvatar(radius: 14, backgroundColor: color.withValues(alpha: .12),
                child: Icon(icon, color: color, size: 20)),
              if (onEdit != null) Align(
                alignment: AlignmentDirectional.centerEnd,
                child: IconButton(
                  key: ValueKey('edit-${key is ValueKey ? key.value : title}'),
                  tooltip: 'Change report', iconSize: 16, onPressed: onEdit,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  style: compact ? IconButton.styleFrom(
                    minimumSize: const Size(48, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ) : null,
                  padding: EdgeInsets.zero, icon: const Icon(Icons.edit_outlined)),
              ),
            ]),
            if (compact) const SizedBox(height: 2) else const Spacer(),
            SizedBox(
              height: MediaQuery.textScalerOf(context).scale(17),
              child: FittedBox(fit: BoxFit.scaleDown,
                child: Text(title, maxLines: 1, softWrap: false, textAlign: TextAlign.center,
                  style: TextStyle(fontSize: compact ? 13 : 14, height: 1.1, fontWeight: FontWeight.w800))),
            ),
            if (!compact) const SizedBox(height: 4),
            SizedBox(
              height: MediaQuery.textScalerOf(context).scale(compact ? 28 : 30),
              child: FittedBox(fit: BoxFit.scaleDown, child: Text(value, textAlign: TextAlign.center,
                style: TextStyle(fontSize: compact ? 23 : 25, height: 1.1, fontWeight: FontWeight.w800, color: const Color(0xFF111A31)))),
            ),
            if (subtitle != null) FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(subtitle, maxLines: 1, softWrap: false, textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 10, height: 1.1, color: BriskersColors.secondaryText)),
            ),
          ]))));

  Widget _tableRow({String? index, required String title, required String quantity, required String value,
    VoidCallback? onTap, bool header = false, bool itemRow = false}) {
    final style = TextStyle(fontSize: header ? 11 : 13, fontWeight: header ? FontWeight.w800 : FontWeight.w600);
    return Material(color: header ? const Color(0xFFE8EDF6) : Colors.transparent,
      child: InkWell(onTap: onTap, child: Container(padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0xFFE1E8F4)))),
        child: Row(children: [
          SizedBox(width: 24, child: header ? Text('#', style: style) : CircleAvatar(radius: 12,
            backgroundColor: const Color(0xFFDCEBFE), child: Text(index ?? '', style: style))),
          const SizedBox(width: 6),
          Expanded(child: Text(
            title,
            maxLines: itemRow ? null : 2,
            overflow: itemRow ? TextOverflow.visible : TextOverflow.ellipsis,
            style: style,
          )),
          if (itemRow) const SizedBox(width: 8),
          SizedBox(
            width: itemRow ? 52 : 46,
            child: itemRow
                ? FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(quantity, textAlign: TextAlign.center, style: style),
                  )
                : Text(quantity, textAlign: TextAlign.center, style: style),
          ),
          if (itemRow) const SizedBox(width: 8),
          SizedBox(width: 82, child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight,
            child: Text(value, style: style))),
        ]))));
  }

  Widget _card(Widget child) => OwnerReportPanel(child: child);

  static (String, String) _overviewFigure(
    OwnerReportMetric metric,
    OwnerReportSummary summary,
    OwnerReportPeriod payments,
    int? projectedSubtotal, {
    required ReportJobProfitability? jobFigures,
  }) {
    if (metric == OwnerReportMetric.averageJobProfit) {
      return (metric.label, _money(jobFigures?.averageProfit));
    }
    if (metric == OwnerReportMetric.jobProfitMargin) {
      return (metric.label, _percent(jobFigures?.margin));
    }
    final partialIncome = metric == OwnerReportMetric.income &&
        summary.values[metric] == null && payments.verifiedIncome != null;
    final value = switch (metric) {
      OwnerReportMetric.income when partialIncome => payments.verifiedIncome,
      OwnerReportMetric.projected => projectedSubtotal,
      _ => summary.values[metric],
    };
    final title = switch (metric) {
      OwnerReportMetric.income when partialIncome => 'Verified Income',
      OwnerReportMetric.salesTax => 'Paid Invoice Tax',
      _ => metric.label,
    };
    return (title, metric.isCount ? '${value ?? '—'}' : _money(value));
  }

  ({OwnerReportData data, ReportPeriod period, ReportJobProfitability figures})?
      _jobFigures;

  ReportJobProfitability _jobFiguresFor(OwnerReportData data) {
    final cached = _jobFigures;
    if (cached != null && identical(cached.data, data) &&
        identical(cached.period, _period)) {
      return cached.figures;
    }
    final figures = data.jobProfitability(_period);
    _jobFigures = (data: data, period: _period, figures: figures);
    return figures;
  }

  Widget _overview(OwnerReportData data) {
    final summary = data.summary(_period);
    final payments = OwnerReportPeriod(data, _period, ReportTransactionBasis.payments,
      includeBalances: false);
    final reviewCount = payments.paymentsNeedingReview.length;
    final forecast = data.openJobForecast;
    final textScale = MediaQuery.textScalerOf(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      GridView.builder(shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), itemCount: _tiles.length,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2,
          mainAxisExtent: 44 + textScale.scale(17) + textScale.scale(28) + textScale.scale(11),
          crossAxisSpacing: 10, mainAxisSpacing: 8),
        itemBuilder: (context, index) {
          final metric = _tiles[index];
          final jobFigures = metric.isJobProfitability ? _jobFiguresFor(data) : null;
          final (title, value) = _overviewFigure(
            metric, summary, payments, forecast.subtotal, jobFigures: jobFigures,
          );
          final style = _style(metric);
          return _tile(context, title, value, style.icon, style.color,
            key: ValueKey('overview-report-tile-$index'),
            compact: true,
            subtitle: jobFigures != null
              ? (jobFigures.estimatedJobs > 0
                ? 'Estimated · Before shop overhead'
                : 'Before shop overhead')
              : metric == OwnerReportMetric.projected
              ? (forecast.included == forecast.total
                ? 'Open jobs · known costs'
                : forecast.included == 0
                  ? '0 of ${forecast.total} open jobs ready'
                  : 'Partial · ${forecast.included} of ${forecast.total} open jobs')
              : metric == OwnerReportMetric.balanceDue ? 'By invoice date' : metric == OwnerReportMetric.net ? 'Received less expenses' :
              metric == OwnerReportMetric.income ? 'By payment date' :
              const {OwnerReportMetric.sales,OwnerReportMetric.salesTax,OwnerReportMetric.grossSales,OwnerReportMetric.averageSale}.contains(metric) ? 'Paid invoices · invoice date' :
              const {OwnerReportMetric.billedSales,OwnerReportMetric.billedTax,OwnerReportMetric.billedGross}.contains(metric)?'By invoice date':' ',
            onEdit: () => _chooseTile(index), onTap: () => _metricDetails(metric));
        }),
      if (reviewCount > 0) Padding(
        padding: const EdgeInsets.only(top: 10),
        child: PaymentReviewNotice(count: reviewCount,
          onPressed: () => _periodTransactions(ReportTransactionBasis.payments, reviewOnly: true)),
      ),
      const SizedBox(height: 9),
      const Text('Tap a tile for details · pencil to choose its report', textAlign: TextAlign.center,
        style: TextStyle(fontSize: 11, color: BriskersColors.secondaryText)),
      const SizedBox(height: 12),
      Center(
        child: FilledButton.icon(
          key: const ValueKey('view-period-transactions'),
          style: FilledButton.styleFrom(
            backgroundColor: BriskersColors.tabBlue,
            foregroundColor: Colors.white,
            minimumSize: const Size(0, 52),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          onPressed: () => _periodTransactions(
            ReportTransactionBasis.invoices, restoreSavedView: true,
          ),
          icon: const Icon(Icons.receipt_long_outlined),
          label: const Text('View sales register'),
        ),
      ),
      const SizedBox(height: 18),
      _card(OwnerReportTrend(data: data, period: _period)),
      for (final issue in summary.issues) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(issue,
        style: const TextStyle(fontSize: 12, color: BriskersColors.secondaryText))),
    ]);
  }

  Future<void> _periodTransactions(
    ReportTransactionBasis basis, {
    bool reviewOnly = false,
    bool restoreSavedView = false,
  }) async {
    final data=_data;if(data==null)return;
    await _open(OwnerReportTransactionsScreen(businessId:widget.businessId,isOwner:widget.isOwner,data:data,period:_period,
      initialBasis:basis,initialReviewOnly:reviewOnly,onPeriodChanged:_setPeriod,sharedBottomNavigationBar:widget.sharedBottomNavigationBar,
      restoreSavedView: restoreSavedView,
      reload:()=>_repository.load(widget.businessId,isOwner:widget.isOwner),
      onSetPaymentMatch: _setPaymentMatch));
  }

  Future<void> _setPaymentMatch(ReportPaymentMatch match, bool confirm) async {
    final business = widget.businessId;
    await _repository.authorizePaymentMatch(
      business,
      match,
      confirm: confirm,
      isCurrentOwner: () => mounted && widget.isOwner && widget.businessId == business,
    );
  }

  Future<void> _metricDetails(OwnerReportMetric metric) async {
    if (metric.isJobProfitability) {
      final data = _data;
      if (data == null) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => BriskersDialog(
          title: 'Job Profitability',
          icon: _style(metric).icon,
          content: StatefulBuilder(
            builder: (context, refresh) => _jobProfitability(
              _data ?? data,
              onAction: (action) async {
                await action();
                if (context.mounted) refresh(() {});
              },
            ),
          ),
          actions: [
            OutlinedButton(
              style: BriskersDialog.cancelStyle,
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        ),
      );
      return;
    }
    if(metric==OwnerReportMetric.income) {await _periodTransactions(ReportTransactionBasis.payments);return;}
    if (metric == OwnerReportMetric.balanceDue) {
      await _periodTransactions(ReportTransactionBasis.balanceDue);
      return;
    }
    if(const {OwnerReportMetric.sales,OwnerReportMetric.salesTax,OwnerReportMetric.grossSales,OwnerReportMetric.averageSale}.contains(metric)) {
      await _periodTransactions(ReportTransactionBasis.invoices);return;
    }
    if(const {OwnerReportMetric.billedSales,OwnerReportMetric.billedTax,OwnerReportMetric.billedGross}.contains(metric)){
      await _periodTransactions(ReportTransactionBasis.invoices);return;
    }
    final snapshot = _data; if (snapshot == null) return;
    await showDialog<void>(context: context, useRootNavigator: false,
      builder: (_) => StatefulBuilder(builder: (context, updateDialog) {
      final data = _data ?? snapshot;
      Future<void> inspect(Future<void> Function() open) async {
        await open();
        if (context.mounted) updateDialog(() {});
      }
      Future<void> openJob(ReportRow job) => inspect(() => _open(JobDetailScreen(
        businessId: widget.businessId, jobId: job['id'].toString(),
        roleCode: 'owner', bottomNavigationBar: widget.sharedBottomNavigationBar,
      )));
      Future<void> openInvoice(ReportRow invoice) => inspect(() => _invoice(invoice));
      if (metric == OwnerReportMetric.projected) {
        return ProjectedNetIncomeDialog(
          data: data,
          money: _money,
          onJob: (job) => unawaited(openJob(job)),
          onInvoice: (invoice) => unawaited(openInvoice(invoice)),
        );
      }
      return BriskersDialog(title: metric.label,
      icon: _style(metric).icon, content: SizedBox(width: 520, child: Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(metric.description), const SizedBox(height: 12),
          if (metric == OwnerReportMetric.openJobs) ...[
            ..._forecastDetails(data, _money, onJob: openJob, onInvoice: openInvoice),
          ] else if (const {OwnerReportMetric.sales, OwnerReportMetric.salesTax, OwnerReportMetric.averageSale}.contains(metric)) ...[
            for (final doc in data.invoicesIn(_period)) ListTile(contentPadding: EdgeInsets.zero,
              title: Text('Invoice #${doc['document_number'] ?? ''} · ${doc['customer_name'] ?? 'Customer'}'),
              trailing: Text(_money(metric == OwnerReportMetric.salesTax ? reportCents(doc['tax_amount']) : OwnerReportData.salesOf(doc))),
              onTap: () { Navigator.pop(context); unawaited(_invoice(doc)); }),
          ] else if (metric == OwnerReportMetric.expenses) ...[
            Text(OwnerReportsScreen._quickViewDates(_period), style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            ..._stripedExpenseRows(data, _period, _money, (row) => reportCents(
              row['reporting_status'] == 'verified' ? row['reporting_amount'] ?? row['amount'] : row['amount'],
            )),
          ] else ...[
            for (final row in data.transactions.where((r) => _period.contains(r['transaction_date']) &&
              (metric == OwnerReportMetric.net || r['direction'] == (metric == OwnerReportMetric.income ? 'income' : 'expense'))))
              ListTile(contentPadding: EdgeInsets.zero,
                title: Text(row['counterparty']?.toString() ?? row['direction']?.toString() ?? 'Transaction'),
                subtitle: Text(row['transaction_date']?.toString() ?? ''),
                trailing: Text(_money(reportCents(row['reporting_status'] == 'verified' ? row['reporting_amount'] ?? row['amount'] : row['amount'])))),
          ],
        ])), actions: [OutlinedButton(style: BriskersDialog.cancelStyle,
          onPressed: () => Navigator.pop(context), child: const Text('Close'))]);
      }),
    );
  }

  Future<void> _invoice(ReportRow doc) => _open(JobDocumentScreen(businessId: widget.businessId,
    documentId: doc['id'].toString(), isOwner: true, roleCode: 'owner', canManageExpenses: true,
    initialDocumentSummary: doc, sharedBottomNavigationBar: widget.sharedBottomNavigationBar));

  Widget _summaries(List<({String title, String value, IconData icon, Color color})> entries) {
    final scaler = MediaQuery.textScalerOf(context);
    return SizedBox(
      height: 65 + 2.2 * scaler.scale(12) + 1.1 * scaler.scale(25),
      child: Row(children: [for (final (index, entry) in entries.indexed) ...[
        if (index != 0) const SizedBox(width: 7),
        Expanded(child: _tile(context, entry.title, entry.value, entry.icon, entry.color)),
      ]]),
    );
  }
  Widget _selector(String value, List<String> values, ValueChanged<String> changed, {String? label, bool expanded = false}) => DropdownButton<String>(
    value: value, isDense: true, isExpanded: expanded, underline: const SizedBox.shrink(),
    items: [for (final v in values) DropdownMenuItem(value: v, child: Text(v))],
    onChanged: (v) { if (v != null) changed(v); }, hint: label == null ? null : Text(label));

  Widget _customers(OwnerReportData data) {
    final customers = data.customers(_period);
    final rows = customers.where((r) => r.name.toLowerCase().contains(_customerQuery.toLowerCase())).toList();
    rows.sort((a, b) => switch (_customerRank) {
      'Profitability' => (b.profit ?? -0x7FFFFFFFFFFFFFFF).compareTo(a.profit ?? -0x7FFFFFFFFFFFFFFF),
      'Visits' => b.jobs.length.compareTo(a.jobs.length),
      _ => b.sales.compareTo(a.sales),
    });
    final newCount = customers.where((r) => r.newCustomer).length;
    final salesKnown = customers.every((r) => r.salesKnown), balanceKnown = customers.every((r) => r.balanceKnown);
    final sales = customers.fold<int>(0, (sum, r) => sum + r.sales), balance = customers.fold<int>(0, (sum, r) => sum + r.balance);
    final count = customers.fold<int>(0, (sum, r) => sum + r.invoices);
    final shown = _allCustomers ? rows : rows.take(5).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _summaries([
        (title: 'Total\nCustomers', value: '${customers.length}', icon: Icons.people_outline, color: BriskersColors.tabBlue),
        (title: 'New\nCustomers', value: '$newCount', icon: Icons.person_add_alt, color: BriskersColors.confirm),
        (title: 'Repeat\nCustomers', value: '${customers.length - newCount}', icon: Icons.refresh, color: BriskersColors.tabPurple),
      ]),
      const SizedBox(height: 14),
      _card(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [const Expanded(child: Text('Top Customers', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800))),
          TextButton(onPressed: () => setState(() => _allCustomers = !_allCustomers), child: Text(_allCustomers ? 'Top 5' : 'View All'))]),
        TextField(key: const ValueKey('report-customer-search'), controller: _customerSearch, decoration: const InputDecoration(
          hintText: 'Search customers', prefixIcon: Icon(Icons.search), border: OutlineInputBorder()),
          onChanged: (v) => setState(() => _customerQuery = v)),
        const SizedBox(height: 10),
        Row(children: [const Text('Rank by '), const SizedBox(width: 8),
          Expanded(child: _selector(_customerRank, const ['Sales','Profitability','Visits'],
            (v) => setState(() => _customerRank = v), expanded: true))]),
        const Divider(),
        _tableRow(title: 'Customer', quantity: 'Jobs', value: _customerRank == 'Visits' ? 'Visits' : _customerRank == 'Profitability' ? 'Profit' : 'Revenue', header: true),
        for (final (index, r) in shown.indexed) _tableRow(index: '${index + 1}', title: r.name,
          quantity: '${r.jobs.length}', value: _customerRank == 'Visits' ? '${r.jobs.length}' : _money(
            _customerRank == 'Profitability' ? r.profit : r.salesKnown ? r.sales : null),
          onTap: () => _customerDetails(r)),
        if (rows.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No customers in this period.')),
        const Divider(),
        Text('Customer sales: ${_money(salesKnown ? sales : null)}\nAverage sale: ${_money(!salesKnown ? null : count == 0 ? 0 : (sales / count).round())}\nOutstanding balances: ${_money(balanceKnown ? balance : null)}',
          style: const TextStyle(fontSize: 12, height: 1.6)),
        const SizedBox(height: 8),
        const Text('New and repeat customers are based on their first saved invoice. Profit uses recorded job costs; incomplete job history is marked Not recorded.',
          style: TextStyle(fontSize: 11, color: BriskersColors.secondaryText)),
      ])),
      _trendLink('Customer Activity Trend', () => _activity(data, customers: true)),
    ]);
  }

  Future<void> _customerDetails(CustomerReportRow row) async {
    final invoiceTextStyle = Theme.of(context).textTheme.bodyLarge;
    await showDialog<void>(context: context, builder: (context) => BriskersDialog(title: row.name,
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Sales excluding tax: ${_money(row.salesKnown ? row.sales : null)}\nRecorded job profit: ${_money(row.profit)}\nProfit margin: ${_percent(row.margin)}\nOutstanding balance: ${_money(row.balanceKnown ? row.balance : null)}'),
        const SizedBox(height: 12),
        for (final doc in row.documents) ListTile(
          contentPadding: EdgeInsets.zero,
          titleTextStyle: invoiceTextStyle,
          leadingAndTrailingTextStyle: invoiceTextStyle,
          title: Text('Invoice #${doc['document_number'] ?? ''}'),
          trailing: Text(_money(OwnerReportData.salesOf(doc))),
          onTap: () { Navigator.pop(context); unawaited(_invoice(doc)); }),
      ]), actions: [OutlinedButton(style: BriskersDialog.cancelStyle, onPressed: () => Navigator.pop(context), child: const Text('Close')),
        FilledButton(style: BriskersDialog.confirmStyle(), onPressed: () {
          Navigator.pop(context); unawaited(_open(CustomerDetailScreen(businessId: widget.businessId, customerId: row.id,
            roleCode: 'owner', sharedBottomNavigationBar: widget.sharedBottomNavigationBar)));
        }, child: const Text('Customer details'))]));
  }

  Widget _items(OwnerReportData data) {
    final all = data.items(_period);
    final rows = all.where((r) => (_itemFilter != 'Parts Only' || !r.labor) &&
      (_itemFilter != 'Labor Only' || r.labor) && r.name.toLowerCase().contains(_itemQuery.toLowerCase())).toList();
    final ranksByCosts = _itemRank == 'Cost' || _itemRank == 'Profit';
    num? rankValue(ItemReportRow row) => switch (_itemRank) {
      'Quantity' => row.quantity,
      'Cost' => row.hasPartialCosts ? row.recordedCost : row.cost,
      'Profit' => row.hasPartialCosts ? row.profitWithRecordedCost : row.profit,
      _ => row.revenue,
    };
    rows.sort((a, b) {
      final first = rankValue(a), second = rankValue(b);
      if (first == null) return second == null ? 0 : 1;
      if (second == null) return -1;
      return second.compareTo(first);
    });
    String displayValue(ItemReportRow row) {
      if (_itemRank == 'Quantity') return _itemQuantity.format(row.quantity);
      final amount = _money(rankValue(row)?.toInt());
      return ranksByCosts && row.hasPartialCosts ? '$amount\nPartial' : amount;
    }
    final shown = _allItems ? rows : rows.take(5).toList();
    final parts = rows.where((r) => !r.labor && !r.discount).toList();
    final quantity = parts.fold<double>(0, (sum, r) => sum + r.quantity);
    final partsRevenue = parts.fold<int>(0, (sum, r) => sum + r.revenue);
    final revenue = rows.fold<int>(0, (sum, r) => sum + r.revenue);
    final costKnown = rows.every((r) => r.cost != null);
    final cost = rows.fold<int>(0, (sum, r) => sum + (r.cost ?? 0));
    final profit = costKnown ? revenue - cost : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _summaries([
        (title: 'Items Sold\nParts / Materials', value: NumberFormat('#,##0.##').format(quantity), icon: Icons.inventory_2_outlined, color: BriskersColors.tabBlue),
        (title: 'Item Revenue\nSales Excl. Tax', value: _money(revenue), icon: Icons.payments_outlined, color: BriskersColors.confirm),
        (title: 'Avg. Sale\nper Item', value: _money(quantity == 0 ? 0 : (partsRevenue / quantity).round()), icon: Icons.trending_up, color: BriskersColors.tabPurple),
      ]),
      const SizedBox(height: 14),
      _card(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [const Expanded(child: Text('Top-Selling Items', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800))),
          TextButton(onPressed: () => setState(() => _allItems = !_allItems), child: Text(_allItems ? 'Top 5' : 'View All'))]),
        TextField(key: const ValueKey('report-item-search'), controller: _itemSearch, decoration: const InputDecoration(
          hintText: 'Search items', prefixIcon: Icon(Icons.search), border: OutlineInputBorder()),
          onChanged: (v) => setState(() => _itemQuery = v)),
        const SizedBox(height: 12),
        Wrap(spacing: 14, runSpacing: 10, children: [
          _selector(_itemFilter, const ['All Items','Parts Only','Labor Only'], (v) => setState(() => _itemFilter = v)),
          _selector(_itemRank, const ['Revenue','Quantity','Cost','Profit'], (v) => setState(() => _itemRank = v)),
        ]),
        const Divider(),
        _tableRow(title: 'Item / Part', quantity: 'Qty Sold', value: _itemRank, header: true, itemRow: true),
        for (final (index, r) in shown.indexed) _tableRow(index: '${index + 1}', title: r.name, itemRow: true,
          quantity: '${_itemQuantity.format(r.quantity)}${r.labor ? '\nhrs' : ''}',
          value: displayValue(r),
          onTap: () => _itemDetails(r)),
        if (rows.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No items in this period.')),
        const Divider(),
        Text('Cost: ${_money(costKnown ? cost : null)}\nProfit: ${_money(profit)}\nProfit margin: ${profit == null || revenue <= 0 ? 'Not recorded' : '${(profit * 100 / revenue).toStringAsFixed(1)}%'}',
          style: const TextStyle(fontSize: 12, height: 1.6)),
        const SizedBox(height: 8),
        const Text('Item costs use saved line costs, linked expenses, matched vendor receipts, or mechanic labor records. Partial figures cover only lines with recorded costs.',
          style: TextStyle(fontSize: 11, color: BriskersColors.secondaryText)),
      ])),
      _trendLink('Item Sales Trend', () => _activity(data, customers: false)),
    ]);
  }

  Future<void> _itemDetails(ItemReportRow row) async {
    await showDialog<void>(context: context, builder: (context) => BriskersDialog(title: row.name,
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (row.labor) Text('Billed hours: ${NumberFormat('#,##0.##').format(row.quantity)}'),
        Text('Revenue excluding tax: ${_money(row.revenue)}\nCost: ${_money(row.cost)}\n'
          'Profit: ${_money(row.profit)}\nMargin: ${_percent(row.margin)}'),
        if (row.hasPartialCosts) ...[
          const SizedBox(height: 12),
          Text('Recorded costs on ${row.linesWithRecordedCost} of ${row.lineCount} ${row.labor ? 'labor' : 'item'} lines',
            style: const TextStyle(fontWeight: FontWeight.bold)),
          Text('Revenue excluding tax: ${_money(row.revenueWithRecordedCost)}\n'
            'Cost: ${_money(row.recordedCost)}\nProfit: ${_money(row.profitWithRecordedCost)}\n'
            'Margin: ${_percent(row.marginWithRecordedCost)}'),
        ],
        if (row.linesMatchedToReceipts > 0) ...[
          const SizedBox(height: 8),
          Text('Vendor receipt matches included on ${row.linesMatchedToReceipts} of ${row.lineCount} item lines.'),
        ],
        if (row.linesWithRecordedCost == 0 && row.lineCount > 0) ...[
          const SizedBox(height: 8),
          const Text('No verified costs are saved for these invoice lines.'),
        ],
      ]), actions: [OutlinedButton(style: BriskersDialog.cancelStyle, onPressed: () => Navigator.pop(context), child: const Text('Close'))]));
  }
  Widget _trendLink(String title, VoidCallback onTap) => _card(ListTile(contentPadding: EdgeInsets.zero,
    leading: const Icon(Icons.bar_chart, color: BriskersColors.tabBlue), title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
    trailing: const Icon(Icons.chevron_right), onTap: onTap));
  Future<void> _activity(OwnerReportData data, {required bool customers}) async {
    final start = _period.start, end = _period.end;
    final count = (end.year - start.year) * 12 + end.month - start.month + 1;
    await showDialog<void>(context: context, builder: (context) => BriskersDialog(
      title: customers ? 'Customer Activity Trend' : 'Item Sales Trend',
      content: Column(mainAxisSize: MainAxisSize.min, children: [for (var i = 0; i < count; i++) Builder(builder: (context) {
        final first = DateTime(start.year, start.month + i);
        final last = DateTime(first.year, first.month + 1, 0);
        final p = ReportPeriod(first.isBefore(start) ? start : first, last.isAfter(end) ? end : last);
        final rows = data.customers(p);
        final items = data.items(p);
        return ListTile(contentPadding: EdgeInsets.zero,
          title: Text(DateFormat('MMM yyyy').format(first)),
          subtitle: Text(customers ? '${rows.length} customers · ${rows.fold<int>(0, (sum, r) => sum + r.jobs.length)} jobs' :
            '${items.fold<double>(0, (sum, r) => sum + (r.labor || r.discount ? 0 : r.quantity)).toStringAsFixed(2)} parts / materials'),
          trailing: Text(_money(customers ? rows.fold<int>(0, (sum, r) => sum + r.sales) : items.fold<int>(0, (sum, r) => sum + r.revenue))));
      })]), actions: [OutlinedButton(style: BriskersDialog.cancelStyle, onPressed: () => Navigator.pop(context), child: const Text('Close'))]));
  }

  String _ownerLaborInvoiceLabel(ReportRow invoice) {
    final number = invoice['document_number'];
    return number == null ? 'Invoice' : 'Invoice #$number';
  }

  Future<void> _chooseOwnerLaborInvoice(OwnerReportData data) async {
    final invoices = data.invoicesIn(_period)
        .where((invoice) => data.ownerLaborOptions(invoice).isNotEmpty)
        .toList()
      ..sort((a, b) => b['document_date'].toString()
          .compareTo(a['document_date'].toString()));
    var query = '';
    final invoice = await showDialog<ReportRow>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setFilter) {
          final matches = invoices.where((invoice) =>
            '${_ownerLaborInvoiceLabel(invoice)} ${invoice['customer_name'] ?? ''}'
                .toLowerCase().contains(query)).toList();
          return BriskersDialog(
            title: 'Owner Labor Estimates',
            content: SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.48,
              child: Column(
                children: [
                  TextField(
                    decoration: const InputDecoration(
                      labelText: 'Find invoice or customer',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (value) => setFilter(() => query = value.trim().toLowerCase()),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: matches.isEmpty
                      ? const Center(child: Text('No eligible labor lines found.'))
                      : ListView.builder(
                          itemCount: matches.length,
                          itemBuilder: (_, index) {
                            final invoice = matches[index];
                            return ListTile(
                              title: Text(_ownerLaborInvoiceLabel(invoice)),
                              subtitle: Text(invoice['customer_name']?.toString() ?? ''),
                              onTap: () => Navigator.pop(dialogContext, invoice),
                            );
                          },
                        ),
                  ),
                ],
              ),
            ),
            actions: [
              OutlinedButton(
                style: BriskersDialog.cancelStyle,
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
    if (mounted && invoice != null) await _chooseOwnerLaborLine(invoice);
  }

  Future<void> _chooseOwnerLaborLine(ReportRow invoice) async {
    final data = _data;
    if (data == null || !widget.isOwner) return;
    final business = widget.businessId;
    final invoiceId = invoice['id'].toString();
    final options = data.ownerLaborOptions(invoice);
    final selected = await showDialog<OwnerLaborOption>(
      context: context,
      builder: (context) => BriskersDialog(
        title: _ownerLaborInvoiceLabel(invoice),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Choose the work you personally performed.'),
            if (options.isEmpty)
              const Text('No eligible labor lines found.'),
            for (final option in options)
              ListTile(
                title: Text(option.description),
                subtitle: Text(option.assignee == null
                    ? 'Unassigned labor · all work on this line was mine'
                    : 'Use the assignment for ${option.assignee}'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(context, option),
              ),
          ],
        ),
        actions: [
          OutlinedButton(
            style: BriskersDialog.cancelStyle,
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    bool isCurrentOwner() =>
        mounted && widget.isOwner && widget.businessId == business;
    if (!mounted || selected == null || !isCurrentOwner()) return;
    final existing = data.ownerLaborEstimates[(invoiceId, selected.lineId)];
    final saved = existing?.allocationId == selected.allocationId ? existing : null;
    final suggestedMinutes = selected.suggestedHours * 60;
    var minutes = saved?.minutes ??
        (suggestedMinutes.isFinite && suggestedMinutes <= 0x7fffffff
            ? suggestedMinutes.round() : 0);
    final hoursFormat = NumberFormat('0.##', 'en_US');
    final initialHours = minutes > 0 ? hoursFormat.format(minutes / 60) : '';
    final result = await showDialog<int>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setHours) => BriskersDialog(
          title: 'Owner Labor Estimate',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(selected.description),
              const SizedBox(height: 8),
              TextFormField(
                initialValue: initialHours,
                decoration: const InputDecoration(labelText: 'Your hours'),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onChanged: (value) => setHours(() {
                  final parsed = double.tryParse(value.trim()) ?? 0;
                  final enteredMinutes = parsed * 60;
                  minutes = enteredMinutes.isFinite &&
                      enteredMinutes > 0 && enteredMinutes <= 0x7fffffff
                      ? enteredMinutes.round() : 0;
                }),
              ),
              const SizedBox(height: 8),
              Text('Job profitability only · ${_money(data.ownerLaborRateCents)}/hr'),
              if (minutes > 0)
                Text('Estimated cost ${_money((minutes * data.ownerLaborRateCents / 60).round())}'),
            ],
          ),
          actions: [
            if (existing != null)
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, 0),
                child: const Text('Remove estimate'),
              ),
            OutlinedButton(
              style: BriskersDialog.cancelStyle,
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: BriskersDialog.confirmStyle(),
              onPressed: minutes <= 0 || minutes > 0x7fffffff ? null :
                  () => Navigator.pop(dialogContext, minutes),
              child: const Text('Save estimate'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !isCurrentOwner()) return;
    try {
      await _repository.saveOwnerLaborEstimate(
        business,
        invoiceId,
        selected.lineId,
        result == 0 ? null : (allocationId: selected.allocationId, minutes: result),
        isCurrentOwner: isCurrentOwner,
      );
      if (isCurrentOwner()) {
        await _load();
        if (isCurrentOwner()) {
          _notice(result == 0
              ? 'Owner labor estimate removed.' : 'Owner labor estimate saved.');
        }
      }
    } catch (_) {
      if (isCurrentOwner()) _notice('Could not save the owner labor estimate.');
    }
  }

  Future<void> _findMyLabor(OwnerReportData data) async {
    final profile = data.ownerLaborProfile;
    final business = widget.businessId;
    final (ready: matches, review: review) = data.historicalOwnerLabor;
    final selection = await showDialog<({bool add, ReportRow? invoice})>(
      context: context,
      builder: (dialogContext) => BriskersDialog(
        title: 'Find My Labor',
        icon: Icons.manage_search,
        content: SizedBox(
          height: MediaQuery.sizeOf(dialogContext).height * 0.46,
          child: profile == null
              ? const Text('Open your Employee Details and set your Job Profitability Rate to link your profile.')
              : ListView.builder(
                  itemCount: 1 + matches.length + review.length,
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text('${matches.length} ready to add · ${review.length} invoices to review'),
                      );
                    }
                    if (index <= matches.length) {
                      final match = matches[index - 1];
                      final hours = NumberFormat('0.##', 'en_US').format(match.estimate.minutes / 60);
                      final cost = (match.estimate.minutes * profile.rateCents / 60).round();
                      return ListTile(
                        dense: true,
                        title: Text(_ownerLaborInvoiceLabel(match.invoice)),
                        subtitle: Text(match.invoice['customer_name']?.toString() ?? ''),
                        trailing: Text('$hours hr · ${_money(cost)}'),
                      );
                    }
                    final invoice = review[index - matches.length - 1];
                    return ListTile(
                      dense: true,
                      title: Text(_ownerLaborInvoiceLabel(invoice)),
                      subtitle: const Text('Review assignment or hours'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.pop(dialogContext, (add: false, invoice: invoice)),
                    );
                  },
                ),
        ),
        actions: [
          OutlinedButton(
            style: BriskersDialog.cancelStyle,
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
          if (profile != null && matches.isNotEmpty)
            FilledButton(
              style: BriskersDialog.confirmStyle(),
              onPressed: () => Navigator.pop(dialogContext, (add: true, invoice: null)),
              child: const Text('Add clear matches'),
            ),
        ],
      ),
    );
    if (!mounted || selection == null || profile == null) return;
    if (selection.invoice case final invoice?) {
      if (data.ownerLaborOptions(invoice).isEmpty) {
        await _invoice(invoice);
      } else {
        await _chooseOwnerLaborLine(invoice);
      }
      return;
    }
    bool isCurrentOwner() =>
        mounted && widget.isOwner && widget.businessId == business;
    if (!selection.add || !isCurrentOwner()) return;
    try {
      final saved = await _repository.saveHistoricalOwnerLabor(
        business, profile, matches, isCurrentOwner: isCurrentOwner,
      );
      if (!isCurrentOwner()) return;
      await _load();
      if (isCurrentOwner()) {
        _notice('$saved owner labor estimates added.');
      }
    } catch (_) {
      if (isCurrentOwner()) {
        _notice('Could not add the matches. Review your saved labor again.');
      }
    }
  }

  Future<void> _showExcludedProfitJobs(ReportJobProfitability figures) async {
    final selection = await showDialog<(ReportRow, bool)>(
      context: context,
      builder: (dialogContext) => BriskersDialog(
        title: 'Jobs excluded from profit',
        icon: Icons.receipt_long_outlined,
        content: SizedBox(
          height: MediaQuery.sizeOf(dialogContext).height * 0.52,
          child: ListView.separated(
            itemCount: figures.excludedJobs.length,
            separatorBuilder: (_, _) => const Divider(),
            itemBuilder: (context, index) {
              final excluded = figures.excludedJobs[index];
              final number = excluded.job?['job_number'];
              final name = excluded.job?['customer_name'] ??
                  excluded.invoices.first['customer_name'];
              final title = [
                ?number,
                if (name != null && name.toString().trim().isNotEmpty) name,
              ].join(' · ');
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (title.isNotEmpty)
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
                  for (final reason in excluded.reasons) Text(reason),
                  for (final invoice in excluded.invoices)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        invoice['document_number'] == null
                            ? 'Open invoice' : 'Invoice #${invoice['document_number']}',
                        style: const TextStyle(color: BriskersColors.invoices),
                      ),
                      subtitle: excluded.invoiceIssues.containsKey(invoice['id'])
                          ? Text(excluded.invoiceIssues[invoice['id']]!.join('\n'))
                          : null,
                      trailing: _data?.ownerLaborOptions(invoice).isNotEmpty == true
                          ? IconButton(
                              tooltip: 'Estimate my labor',
                              onPressed: () => Navigator.pop(dialogContext, (invoice, true)),
                              icon: const Icon(Icons.calculate_outlined),
                            )
                          : const Icon(Icons.chevron_right),
                      onTap: () => Navigator.pop(dialogContext, (invoice, false)),
                    ),
                ],
              );
            },
          ),
        ),
        actions: [
          OutlinedButton(
            style: BriskersDialog.cancelStyle,
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
    if (!mounted || selection == null) return;
    final (invoice, estimate) = selection;
    if (estimate) {
      await _chooseOwnerLaborLine(invoice);
    } else {
      await _invoice(invoice);
    }
  }

  Widget _monthlyFinancials(OwnerReportData data) {
    final report = data.cashBreakdown(_period);
    final totals = report.totals;
    final monthCount = report.months.length;
    int? average(int? cents, int count) =>
        cents == null || count <= 0 ? null : (cents / count).round();
    final monthly = (
      income: average(totals.income, monthCount),
      expenses: average(totals.expenses, monthCount),
      net: average(totals.net, monthCount),
    );
    Widget cell(String label, {bool amount = false, bool bold = false, Color? color}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 3),
          child: amount
              ? FittedBox(
                  alignment: Alignment.centerRight,
                  fit: BoxFit.scaleDown,
                  child: Text(label, semanticsLabel: label == '—' ? 'Unavailable' : null,
                    style: TextStyle(fontSize: 12, color: color, fontWeight: bold ? FontWeight.w800 : FontWeight.w500)),
                )
              : Text(label, style: TextStyle(fontSize: 12, color: color,
                  fontWeight: bold ? FontWeight.w800 : FontWeight.w500)),
        );
    TableRow cashRow(String label, ReportCashTotals amounts, {bool bold = false}) =>
        TableRow(
          decoration: bold ? const BoxDecoration(color: BriskersColors.ownerFinanceSurface) : null,
          children: [
            cell(label, bold: bold),
            cell(amounts.income == null ? '—' : _money(amounts.income), amount: true, bold: bold),
            cell(amounts.expenses == null ? '—' : _money(amounts.expenses), amount: true, bold: bold),
            cell(amounts.net == null ? '—' : _money(amounts.net), amount: true, bold: true,
              color: (amounts.net ?? 0) < 0 ? BriskersColors.destructive : BriskersColors.tabGreen),
          ],
        );
    return _card(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          gradient: BriskersColors.ownerFinanceHeader,
          borderRadius: BorderRadius.circular(12),
        ),
        child: const Row(children: [
          Icon(Icons.payments_outlined, color: BriskersColors.tabGreen, size: 20),
          SizedBox(width: 8),
          Expanded(child: Text('Cash Flow',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
        ]),
      ),
      const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Text('Cash basis · Income received less recorded expenses',
          style: TextStyle(fontSize: 12, color: BriskersColors.secondaryText)),
      ),
      Table(
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        border: const TableBorder(horizontalInside: BorderSide(color: BriskersColors.divider)),
        children: [
          TableRow(children: [
            cell('Month', bold: true),
            cell('Gross income', bold: true, amount: true),
            cell('Expenses', bold: true, amount: true, color: BriskersColors.destructive),
            cell('Net profit', bold: true, amount: true, color: BriskersColors.tabGreen),
          ]),
          for (final month in report.months.take(_visibleCashMonths))
            cashRow(DateFormat('MMM yyyy').format(month.month), month.totals),
          cashRow('Total', totals, bold: true),
          cashRow('Avg. per month', monthly, bold: true),
        ],
      ),
      if (monthCount > _visibleCashMonths)
        TextButton.icon(
          style: TextButton.styleFrom(foregroundColor: BriskersColors.tabGreen),
          onPressed: () => setState(() => _visibleCashMonths += 6),
          icon: const Icon(Icons.expand_more),
          label: const Text('Show earlier months'),
        ),
      const SizedBox(height: 12),
      Row(children: [
        const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Average daily net profit', style: TextStyle(fontWeight: FontWeight.w800)),
          Text('Per calendar day in this period',
            style: TextStyle(fontSize: 12, color: BriskersColors.secondaryText)),
        ])),
        const SizedBox(width: 8),
        Flexible(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight,
          child: Text(_money(average(totals.net, report.days)),
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800,
              color: (totals.net ?? 0) < 0 ? BriskersColors.destructive : BriskersColors.tabGreen)))),
      ]),
      if (totals.income == null || totals.expenses == null)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text('A dash marks a total that needs review. Check the saved payments or expenses for this period.',
            style: TextStyle(fontSize: 12, color: BriskersColors.secondaryText)),
        ),
    ]));
  }

  Widget _jobProfitability(
    OwnerReportData data, {
    required Future<void> Function(Future<void> Function()) onAction,
  }) {
    final figures = _jobFiguresFor(data);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '${figures.includedJobs} of ${figures.invoicedJobs} linked jobs included. '
          'Profit uses the included jobs only. Margin is before shop overhead and excludes sales tax.',
          style: const TextStyle(fontSize: 12, color: BriskersColors.secondaryText),
        ),
        if (figures.estimatedJobs > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '${figures.estimatedJobs} of the included jobs use estimated labor costs.',
              style: const TextStyle(fontSize: 12, color: BriskersColors.secondaryText),
            ),
          ),
        TextButton.icon(
          style: TextButton.styleFrom(foregroundColor: BriskersColors.tabGreen),
          onPressed: () => onAction(() => _findMyLabor(data)),
          icon: const Icon(Icons.manage_search),
          label: const Text('Find My Labor'),
        ),
        TextButton.icon(
          style: TextButton.styleFrom(foregroundColor: BriskersColors.tabGreen),
          onPressed: () => onAction(() => _chooseOwnerLaborInvoice(data)),
          icon: const Icon(Icons.calculate_outlined),
          label: const Text('Estimate my labor'),
        ),
        if (figures.excludedJobs.isNotEmpty)
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: BriskersColors.tabGreen),
            onPressed: () => onAction(() => _showExcludedProfitJobs(figures)),
            icon: const Icon(Icons.receipt_long_outlined),
            label: Text('Review ${figures.excludedJobs.length} excluded '
                '${figures.excludedJobs.length == 1 ? 'job' : 'jobs'}'),
          ),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _taxReports() => _card(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    const Text('Tax reports', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
    const SizedBox(height: 8),
    const Text('Choose Tax Billed in the Overview report selector to see invoice tax totals.'),
    TextButton.icon(
      style: TextButton.styleFrom(foregroundColor: BriskersColors.tabGray),
      onPressed: () => _open(YearEndReportScreen(
        businessId: widget.businessId, isOwner: widget.isOwner, repository: _repository,
        sharedBottomNavigationBar: widget.sharedBottomNavigationBar,
      )),
      icon: const Icon(Icons.summarize_outlined),
      label: const Text('Year-End Reports'),
    ),
    TextButton.icon(onPressed: () => _tabs.animateTo(0), icon: const Icon(Icons.bar_chart),
      label: const Text('View Overview')),
    if (OwnerPayrollScreen.enabled) TextButton.icon(onPressed: () => _open(OwnerPayrollScreen(businessId: widget.businessId,
      reportsOnly: true, sharedBottomNavigationBar: widget.sharedBottomNavigationBar)),
      icon: const Icon(Icons.receipt_long_outlined), label: const Text('Payroll payment reports')),
  ]));

  @override
  Widget build(BuildContext context) {
    if (!widget.isOwner) return const Scaffold(body: Center(child: Text('Owner access is required.')));
    final label = ReportPeriod.registerPresets[_period.preset] ?? switch (_period.preset) {'thisMonth' => 'This Month', 'lastMonth' => 'Last Month', '30days' => 'Last 30 Days',
      '60days' => 'Last 60 Days', '90days' => 'Last 90 Days', 'thisYear' => 'This Year', _ => 'Custom'};
    return Scaffold(backgroundColor: taskCanvas,
      appBar: ApprovedTasksHeader(title: 'Owner Reports', titleFontSize: 20, titleMaxLines: 2, actions: [IconButton(tooltip: 'Refresh local reports',
        onPressed: () => _tabs.index == 3 ? _employeeReports.currentState?.refresh() : _load(),
        icon: const Icon(Icons.refresh, color: Colors.white))]),
      bottomNavigationBar: widget.sharedBottomNavigationBar,
      body: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: Column(children: [
        if (_tabs.index != 1) ...[
          TextButton.icon(
            onPressed: () => _open(ShopCloseoutScreen(
              businessId: widget.businessId, isOwner: widget.isOwner,
              reports: _repository, bottomNavigationBar: widget.sharedBottomNavigationBar,
            )),
            icon: const Icon(Icons.fact_check_outlined),
            label: const Text('Friday Closeout'),
          ),
          const SizedBox(height: 12),
        ],
        SingleChildScrollView(scrollDirection: Axis.horizontal, child: SizedBox(width: MediaQuery.sizeOf(context).width < 665 ? 665 : MediaQuery.sizeOf(context).width,
          child: BriskersCurvedTabs(controller: _tabs, entries: const [
            (label:'Overview', color:BriskersColors.tabBlue, icon:Icons.bar_chart),
            (label:'Financial', color:BriskersColors.tabGreen, icon:Icons.payments_outlined),
            (label:'Taxes', color:BriskersColors.tabGray, icon:Icons.description_outlined),
            (label:'Employees', color:BriskersColors.tabBlue, icon:Icons.badge_outlined),
            (label:'Customers', color:BriskersColors.tabPurple, icon:Icons.people_outline),
            (label:'Items', color:BriskersColors.tabBlue, icon:Icons.inventory_2_outlined),
          ]))),
        if (_tabs.index == 3)
          Expanded(child: EmployeeReportsPane(
            key: _employeeReports, businessId: widget.businessId, isOwner: widget.isOwner,
            database: _repository.db, sharedBottomNavigationBar: widget.sharedBottomNavigationBar,
          ))
        else Expanded(child: RefreshIndicator(onRefresh: _load, child: ListView(key: ValueKey('owner-report-body-${_tabs.index}'), padding: const EdgeInsets.all(12), children: [
          Container(key: const ValueKey('report-date-range'), margin: const EdgeInsets.only(bottom: 14), decoration: BoxDecoration(
            color: const Color(0xFFDCEBFE), borderRadius: BorderRadius.circular(16)),
            child: Row(children: [
              IconButton(tooltip:'Previous period', onPressed: () => _setPeriod(_period.shift(-1)), icon: const Icon(Icons.chevron_left)),
              Expanded(child: InkWell(onTap: _choosePeriod, child: Padding(padding: const EdgeInsets.symmetric(vertical: 14),
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [const Icon(Icons.calendar_month_outlined, size: 21),
                  const SizedBox(width: 7), Flexible(child: Semantics(liveRegion: true, child: Text('$label: ${DateFormat('MMM d').format(_period.start)} – ${DateFormat('MMM d, yyyy').format(_period.end)}',
                    maxLines: 2, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w800)))),
                  const Icon(Icons.arrow_drop_down),
                ])))),
              IconButton(tooltip:'Next period', onPressed: () => _setPeriod(_period.shift(1)), icon: const Icon(Icons.chevron_right)),
            ])),
          if (_error != null) _card(Column(children: [Text(_error!), TextButton(onPressed: () => _load(), child: const Text('Retry'))])),
          if (_data == null && _error == null) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('Reading local reports…')))
          else if (_data != null) ...[
            if (_tabs.index == 0) _overview(_data!)
            else if (_tabs.index == 4) _customers(_data!)
            else if (_tabs.index == 5) _items(_data!)
            else if (_tabs.index == 1) _monthlyFinancials(_data!)
            else _taxReports(),
            const Text('Calculated from records saved on this device.', textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: BriskersColors.secondaryText)),
          ],
        ]))),
        ]),
      ),
    );
  }
}
