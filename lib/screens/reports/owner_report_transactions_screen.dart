import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../core/briskers_colors.dart';
import '../../core/module_modal_theme.dart';
import '../../core/owner_report_models.dart';
import '../../services/owner_report_preferences.dart';
import '../../widgets/briskers_dialog.dart';
import '../jobs/job_document_screen.dart';
import '../payroll/approved_tasks_ui.dart';

enum _PaymentReviewAction { invoice, confirm, undo }

enum _InvoiceDateOrder {
  oldest('Oldest first', Icons.arrow_upward),
  newest('Newest first', Icons.arrow_downward);

  const _InvoiceDateOrder(this.label, this.icon);

  final String label;
  final IconData icon;
}

class OwnerReportTransactionsScreen extends StatefulWidget {
  const OwnerReportTransactionsScreen({
    super.key,
    required this.businessId,
    required this.isOwner,
    required this.data,
    required this.period,
    this.initialBasis = ReportTransactionBasis.invoices,
    this.initialReviewOnly = false,
    this.focusedInvoiceId,
    this.restoreSavedView = false,
    this.showReconciliation = false,
    this.onPeriodChanged,
    this.reload,
    this.sharedBottomNavigationBar,
    this.onSetPaymentMatch,
  });
  final String businessId;
  final bool isOwner;
  final OwnerReportData data;
  final ReportPeriod period;
  final ReportTransactionBasis initialBasis;
  final bool initialReviewOnly;
  final String? focusedInvoiceId;
  final bool restoreSavedView;
  final bool showReconciliation;
  final Future<void> Function(ReportPeriod)? onPeriodChanged;
  final Future<OwnerReportData> Function()? reload;
  final Widget? sharedBottomNavigationBar;
  final Future<void> Function(ReportPaymentMatch match, bool confirm)?
      onSetPaymentMatch;
  @override
  State<OwnerReportTransactionsScreen> createState() =>
      _OwnerReportTransactionsScreenState();
}

class _OwnerReportTransactionsScreenState
    extends State<OwnerReportTransactionsScreen> {
  late OwnerReportData _data;
  late ReportTransactionBasis _basis;
  late ReportPeriod _period;
  late bool _reviewOnly;
  bool _viewEdited = false;
  final _sortEdited = <ReportTransactionBasis>{};
  final _invoiceDateOrders = {
    ReportTransactionBasis.invoices: _InvoiceDateOrder.oldest,
    ReportTransactionBasis.unpaid: _InvoiceDateOrder.newest,
    ReportTransactionBasis.balanceDue: _InvoiceDateOrder.newest,
  };
  _InvoiceDateOrder get _invoiceDateOrder => _invoiceDateOrders[_basis]!;
  bool _loading = false;
  int _refreshRequest = 0;
  bool _savingMatch = false;
  String? _error;
  static final _currency = NumberFormat.simpleCurrency(locale: 'en_US');
  String _money(int? n) =>
      n == null ? 'Not recorded' : _currency.format(n / 100);
  Map<String, String> get _periodOptions => {
    ...ReportPeriod.registerPresets,
    if (widget.showReconciliation || widget.initialReviewOnly)
      'allSaved': 'All saved history',
  };
  @override
  void initState() {
    super.initState();
    _data = widget.data;
    _basis = widget.initialBasis;
    _period = widget.period;
    _reviewOnly = widget.initialReviewOnly;
    if (widget.isOwner && widget.data.business == widget.businessId) {
      unawaited(_restoreRegisterOptions());
    }
  }

  Future<void> _restoreRegisterOptions() async {
    final business = widget.businessId;
    try {
      final options = await OwnerReportPreferences(business).registerOptions();
      if (!mounted || widget.businessId != business || !widget.isOwner) return;
      setState(() {
        if (widget.restoreSavedView && !_viewEdited && options.view != null) {
          _basis = options.view!;
        }
        for (final basis in _invoiceDateOrders.keys) {
          final newestFirst = options.newestFirst[basis];
          if (newestFirst != null && !_sortEdited.contains(basis)) {
            _invoiceDateOrders[basis] = newestFirst
                ? _InvoiceDateOrder.newest : _InvoiceDateOrder.oldest;
          }
        }
      });
    } catch (_) {
      // Keep the defaults if saved settings cannot be read.
    }
  }

  Future<void> _saveRegisterOption(Future<void> save) async {
    try {
      await save;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('The register setting could not be saved.'),
        ));
      }
    }
  }

  Future<void> _choosePeriod() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => BriskersDialog(
        title: 'Report period',
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final option in _periodOptions.entries)
            ListTile(
              key: ValueKey('register-period-${option.key}'),
              title: Text(option.value),
              selected: _period.preset == option.key,
              onTap: () => Navigator.pop(context, option.key),
            ),
        ])),
        actions: [OutlinedButton(
          style: BriskersDialog.cancelStyle,
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        )],
      ),
    );
    if (!mounted || choice == null) return;
    final period = ReportPeriod.preset(choice, DateTime.now());
    setState(() => _period = period);
    await widget.onPeriodChanged?.call(period);
  }

  Future<void> _refresh({bool afterDetails = false}) async {
    final load = widget.reload;
    if (!widget.isOwner || load == null || (_loading && !afterDetails)) return;
    // An earlier manual refresh may have read the invoice before it was saved.
    final request = ++_refreshRequest;
    bool current() => mounted && request == _refreshRequest;
    setState(() => _loading = true);
    try {
      final next = await load();
      if (!current()) return;
      if (next.business != widget.businessId) {
        throw StateError('Business changed');
      }
      setState(() {
        _data = next;
        _error = null;
      });
    } catch (_) {
      if (current()) {
        setState(() => _error = 'Saved transactions could not be refreshed.');
      }
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  Future<void> _invoice(ReportPeriodEntry entry, {bool showPayment = false}) async {
    final match = entry.paymentMatchCandidate;
    final doc = entry.invoice ?? (match == null ? null : _data.invoices.where(
      (invoice) => invoice['id']?.toString() == match.invoiceId,
    ).firstOrNull);
    if (doc != null) await _openInvoice(doc, showPayment: showPayment);
  }

  Future<void> _openInvoice(ReportRow doc, {required bool showPayment}) async {
    if (!widget.isOwner) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => JobDocumentScreen(
          businessId: widget.businessId,
          documentId: doc['id'].toString(),
          isOwner: true,
          roleCode: 'owner',
          canManageExpenses: true,
          initialTab: showPayment ? 'payment' : 'items',
          initialDocumentSummary: doc,
          sharedBottomNavigationBar: widget.sharedBottomNavigationBar,
        ),
      ),
    );
    if (mounted) await _refresh(afterDetails: true);
  }

  Future<void> _paymentReview(ReportPeriodEntry entry) async {
    if (_savingMatch) return;
    final row = entry.row;
    final confirmed = entry.confirmedPaymentMatch;
    final candidate = entry.paymentMatchCandidate;
    final match = confirmed ?? candidate;
    final unlinkedDuplicate = row['_report_unlinked_duplicate'] == true;
    final matchedInvoice = match == null ? null : _data.invoices.where(
      (invoice) => invoice['id']?.toString() == match.invoiceId,
    ).firstOrNull;
    final setMatch = widget.onSetPaymentMatch;
    final candidates = (row['_report_payment_candidates'] as List? ?? const [])
        .whereType<Map>().toList();
    final action = await showDialog<_PaymentReviewAction>(
      context: context,
      builder: (context) => BriskersDialog(
        title: 'Payment review',
        icon: Icons.receipt_long_outlined,
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                entry.invoiceNumber.isEmpty
                    ? entry.name
                    : 'Invoice #${entry.invoiceNumber} · ${entry.name}',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              Text([
                _money(entry.gross),
                if (entry.date case final date?) DateFormat.yMMMd().format(date),
                if (row['_report_payment_method'] case final String method) method,
              ].join(' · ')),
              const SizedBox(height: 12),
              if (confirmed == null) ...[
                Text(entry.paymentReviewLabel!),
                const SizedBox(height: 8),
                Text(unlinkedDuplicate
                    ? 'This entry matches the payer, date and amount of the receipt on invoice #${matchedInvoice?['document_number']}. Confirm if both refer to the same charge.'
                    : row['_report_payment_issue'] == 'missing_ledger_link' && candidate != null
                    ? 'This receipt is held out of the verified subtotal. The saved ledger entry is already counted.'
                    : 'This receipt is held out of the verified subtotal while it needs review.'),
              ] else
                Text(unlinkedDuplicate ? 'Matched to the invoice receipt for this report.'
                    : 'Matched to the saved ledger entry for this report.'),
              if ((match?.receiptId ?? row['_report_receipt_id']) case final String receipt) ...[
                const SizedBox(height: 8),
                SelectableText('Receipt reference $receipt'),
              ],
              if (candidates.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text('Saved ledger entries to check',
                  style: TextStyle(fontWeight: FontWeight.w700)),
                for (final candidate in candidates)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text([
                      _money(reportCents(candidate['amount'])),
                      if (reportDate(candidate['transaction_date']) case final date?)
                        DateFormat.yMMMd().format(date),
                      if (candidate['payment_id'] case final String id)
                        'Payment $id'
                      else
                        'Payment reference missing',
                    ].join(' · ')),
                  ),
              ],
              if (entry.invoice == null && matchedInvoice == null) ...[
                const SizedBox(height: 8),
                const Text('The linked invoice is unavailable in saved records.'),
              ] else if (row['_report_payment_match_blocker'] case final String reason) ...[
                const SizedBox(height: 8),
                Text(reason),
              ],
              if (match != null) ...[
                const SizedBox(height: 12),
                Text(
                  unlinkedDuplicate ? 'The report counts the invoice receipt once.'
                      : match.receiptCents == match.ledgerCents
                      ? 'The report counts the existing ledger entry once.'
                      : 'Receipt ${_money(match.receiptCents)}. Ledger ${_money(match.ledgerCents)}. '
                        'The report keeps the ledger entry as its source.',
                ),
              ],
            ],
          ),
        ),
        actions: [
          OutlinedButton(
            style: BriskersDialog.cancelStyle,
            onPressed: () => Navigator.pop(context),
            child: const Text('Back'),
          ),
          if (entry.invoice != null || matchedInvoice != null)
            FilledButton(
              style: BriskersDialog.confirmStyle(),
              onPressed: () => Navigator.pop(context, _PaymentReviewAction.invoice),
              child: const Text('View invoice payments'),
            ),
          if (match != null && setMatch != null)
            OutlinedButton(
              onPressed: () => Navigator.pop(context, confirmed == null
                  ? _PaymentReviewAction.confirm : _PaymentReviewAction.undo),
              child: Text(confirmed == null ? 'Mark as same payment' : 'Undo payment match'),
            ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == _PaymentReviewAction.invoice) {
      await _invoice(entry, showPayment: true);
      return;
    }
    if (match == null || setMatch == null) return;
    setState(() { _savingMatch = true; _error = null; });
    final confirm = action == _PaymentReviewAction.confirm;
    try {
      await setMatch(match, confirm);
      if (mounted) {
        await _refresh();
        if (mounted) {
          if (confirm && _reviewOnly && OwnerReportPeriod(
            _data, _period, ReportTransactionBasis.payments,
          ).paymentsNeedingReview.isEmpty) {
            setState(() => _reviewOnly = false);
          }
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(confirm
                ? 'Payment match saved on this device.'
                : 'Payment match removed.'),
          ));
        }
      }
    } on StateError catch (error) {
      if (mounted) setState(() => _error = error.message.toString());
    } catch (_) {
      if (mounted) setState(() => _error = 'The payment match could not be saved.');
    } finally {
      if (mounted) setState(() => _savingMatch = false);
    }
  }

  Widget _registerRow(
    List<String> values, {
    bool header = false,
    bool alternate = false,
    VoidCallback? onTap,
    Widget? dateControl,
  }) {
    const widths = [110.0, 100.0, 210.0, 130.0, 120.0, 120.0, 120.0];
    const gridLine = BorderSide(color: Color(0xFFCCD7E5), width: 0.7);
    final background = header
        ? const Color(0xFFE1EEFD)
        : alternate
        ? const Color(0xFFF1F6FC)
        : Colors.white;
    return Material(
      color: background,
      child: InkWell(
        onTap: onTap,
        child: DecoratedBox(
          decoration: const BoxDecoration(border: Border(bottom: gridLine)),
          child: Row(
            children: [
              for (var i = 0; i < values.length; i++)
                Container(
                  width: widths[i],
                  padding: i == 0 && dateControl != null
                      ? EdgeInsets.zero
                      : const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 14,
                        ),
                  decoration: BoxDecoration(
                    border: Border(
                      left: i == 0 ? gridLine : BorderSide.none,
                      right: gridLine,
                    ),
                  ),
                  child: i == 0 && dateControl != null
                      ? dateControl
                      : Text(
                          values[i],
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: i >= 4 ? TextAlign.right : TextAlign.left,
                          style: TextStyle(
                            fontWeight: header
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dateSortControl() => PopupMenuButton<_InvoiceDateOrder>(
    tooltip: 'Sort by date · ${_invoiceDateOrder.label}',
    position: PopupMenuPosition.under,
    onSelected: (order) {
      final basis = _basis;
      _sortEdited.add(basis);
      setState(() => _invoiceDateOrders[basis] = order);
      unawaited(_saveRegisterOption(OwnerReportPreferences(widget.businessId)
          .saveRegisterDateOrder(basis, order == _InvoiceDateOrder.newest)));
    },
    itemBuilder: (context) => [
      for (final order in _InvoiceDateOrder.values)
        CheckedPopupMenuItem(
          value: order,
          checked: order == _invoiceDateOrder,
          child: Text(order.label),
        ),
    ],
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
      child: Row(
        children: [
          const Text('Date', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(width: 6),
          Icon(_invoiceDateOrder.icon, size: 16, color: BriskersColors.reports),
        ],
      ),
    ),
  );

  int _compareInvoiceDates(ReportPeriodEntry a, ReportPeriodEntry b) {
    final first = a.date;
    final second = b.date;
    if (first == null && second != null) return 1;
    if (second == null && first != null) return -1;
    final dateOrder = first == null || second == null
        ? 0
        : first.compareTo(second);
    if (dateOrder != 0) {
      return _invoiceDateOrder == _InvoiceDateOrder.oldest
          ? dateOrder
          : -dateOrder;
    }
    return a.invoiceNumber.compareTo(b.invoiceNumber);
  }

  void _showBalanceDue() => _changeRegisterView(ReportTransactionBasis.balanceDue);

  Future<void> _openBalanceDueRegister() async {
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => OwnerReportTransactionsScreen(
        businessId: widget.businessId,
        isOwner: widget.isOwner,
        data: _data,
        period: _period,
        initialBasis: ReportTransactionBasis.balanceDue,
        reload: widget.reload,
        sharedBottomNavigationBar: widget.sharedBottomNavigationBar,
        onSetPaymentMatch: widget.onSetPaymentMatch,
      ),
    ));
    if (mounted) await _refresh(afterDetails: true);
  }


  static const _registerViews = {
    ReportTransactionBasis.invoices: (
      label: 'Sales register',
      icon: Icons.receipt_long_outlined,
      color: BriskersColors.reports,
    ),
    ReportTransactionBasis.payments: (
      label: 'Payments received',
      icon: Icons.payments_outlined,
      color: BriskersColors.tabGreen,
    ),
    ReportTransactionBasis.balanceDue: (
      label: 'Invoices with balance due',
      icon: Icons.account_balance_wallet_outlined,
      color: Color(0xFF935219),
    ),
    ReportTransactionBasis.unpaid: (
      label: 'Unpaid / Needs Review',
      icon: Icons.fact_check_outlined,
      color: BriskersColors.tabPurple,
    ),
  };

  Future<void> _chooseRegisterView() async {
    final theme = moduleModalTheme(Theme.of(context), BriskersColors.reports);
    final colors = theme.colorScheme;
    final selected = await showModalBottomSheet<ReportTransactionBasis>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: colors.surface,
      builder: (sheetContext) => Theme(
        data: theme,
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  tileColor: Color.alphaBlend(
                    BriskersColors.appointments.withValues(alpha: .13),
                    colors.surface,
                  ),
                  leading: const Icon(Icons.tune),
                  title: const Text(
                    'Show in Sales Register',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                  trailing: IconButton(
                    tooltip: 'Close register menu',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(sheetContext).pop(),
                  ),
                ),
                const SizedBox(height: 8),
                for (final entry in _registerViews.entries)
                  ListTile(
                    selected: entry.key == _basis,
                    selectedColor: colors.onSurface,
                    selectedTileColor: Color.alphaBlend(
                      BriskersColors.appointments.withValues(alpha: .10),
                      colors.surface,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    leading: CircleAvatar(
                      radius: 17,
                      backgroundColor: entry.value.color.withValues(alpha: .13),
                      foregroundColor: colors.brightness == Brightness.dark
                          ? colors.onSurface
                          : entry.value.color,
                      child: Icon(entry.value.icon, size: 19),
                    ),
                    title: Text(
                      entry.value.label,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    trailing: entry.key == _basis
                        ? const Icon(
                            Icons.check_circle,
                            color: BriskersColors.appointments,
                          )
                        : null,
                    onTap: () => Navigator.of(sheetContext).pop(entry.key),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || selected == null) return;
    _changeRegisterView(selected);
  }

  void _changeRegisterView(ReportTransactionBasis basis) {
    _viewEdited = true;
    setState(() {
      _basis = basis;
      _reviewOnly = false;
    });
    unawaited(_saveRegisterOption(
      OwnerReportPreferences(widget.businessId).saveRegisterView(basis),
    ));
  }

  void _showTotals(OwnerReportPeriod report) {
    final payments = report.basis == ReportTransactionBasis.payments;
    final totals = report.totals;
    final paidTotals = report.paidInvoiceTotals;
    final showVerifiedIncome =
        payments &&
        (report.paymentsNeedingReview.isNotEmpty || totals.gross == null);
    final theme = moduleModalTheme(Theme.of(context), BriskersColors.reports);
    const receivedColor = BriskersColors.tabGreen;
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: theme.colorScheme.surface,
      clipBehavior: Clip.antiAlias,
      builder: (context) => Theme(
        data: theme,
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  decoration: const BoxDecoration(
                    gradient: BriskersColors.blueHeader,
                  ),
                  padding: const EdgeInsets.fromLTRB(20, 12, 8, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          payments
                              ? 'Payments received totals'
                              : 'Register totals',
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                              ),
                        ),
                      ),
                      IconButton(
                        tooltip: MaterialLocalizations.of(
                          context,
                        ).closeButtonTooltip,
                        color: Colors.white,
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (report.basis == ReportTransactionBasis.invoices)
                        _totalsCard(
                          '${report.paidInvoices.length} paid invoices',
                          [
                            (
                              'Paid excluding tax',
                              paidTotals.net,
                              receivedColor,
                            ),
                            ('Tax on paid invoices', paidTotals.tax, null),
                            (
                              'Paid including tax',
                              paidTotals.gross,
                              receivedColor,
                            ),
                          ],
                        ),
                      _totalsCard(
                        '${report.entries.length} ${payments ? 'payments' : 'invoices'}',
                        [
                          ('Total excluding tax', totals.net, null),
                          (
                            payments ? 'Tax collected' : 'Tax billed',
                            totals.tax,
                            null,
                          ),
                          (
                            payments ? 'Total received' : 'Total including tax',
                            totals.gross,
                            payments ? receivedColor : null,
                          ),
                          if (showVerifiedIncome)
                            (
                              'Verified income subtotal',
                              report.verifiedIncome,
                              receivedColor,
                            ),
                          if (!payments)
                            ('Total paid', totals.paid, receivedColor),
                          (
                            'Outstanding balance',
                            totals.amountDue,
                            totals.amountDue == 0
                                ? receivedColor
                                : BriskersColors.destructive,
                          ),
                        ],
                        onOutstandingBalance: report.basis == ReportTransactionBasis.invoices
                            ? () {
                                Navigator.pop(context);
                                _showBalanceDue();
                              }
                            : null,
                      ),
                      if (payments && totals.tax == null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                          child: Text(
                            showVerifiedIncome
                                ? 'The tax breakdown is unavailable for this period while payments need review.'
                                : 'Some payments in this period lack a verifiable tax breakdown.',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _totalsCard(
    String title,
    List<(String, int?, Color?)> rows, {
    VoidCallback? onOutstandingBalance,
    bool gradientTitle = false,
  }) => Card(
    clipBehavior: gradientTitle ? Clip.antiAlias : null,
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    if (gradientTitle) _reconciliationHeading(title),
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!gradientTitle)
            Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
          for (final (label, amount, color) in rows)
            InkWell(
              onTap: label == 'Outstanding balance' ? onOutstandingBalance : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                children: [
                  Expanded(child: Text(label)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _money(amount),
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: amount == null
                            ? BriskersColors.secondaryText
                            : color,
                      ),
                    ),
                  ),
                  if (label == 'Outstanding balance' && onOutstandingBalance != null)
                    const Padding(
                      padding: EdgeInsetsDirectional.only(start: 4),
                      child: Icon(Icons.chevron_right, size: 18),
                    ),
                ],
                ),
              ),
            ),
        ],
      ),
    ),
    ]),
  );

  Widget _reconciliationHeading(String label) => DecoratedBox(
    decoration: const BoxDecoration(gradient: BriskersColors.blueHeader),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Text(label, style: const TextStyle(
        color: Colors.white, fontWeight: FontWeight.w800,
      )),
    ),
  );

  Widget _summaryTile(
    String label,
    String value,
    Color accent, {
    VoidCallback? onTap,
    (String, IconData)? action,
  }) {
    final theme = Theme.of(context);
    final foreground = theme.brightness == Brightness.dark
        ? Color.lerp(accent, theme.colorScheme.onSurface, .65)!
        : accent;
    return Material(
      color: Color.alphaBlend(
        accent.withValues(alpha: .07),
        theme.colorScheme.surface,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: accent.withValues(alpha: .22)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Semantics(
          button: onTap != null,
          hint: action?.$1,
          child: Container(
            decoration: BoxDecoration(
              border: BorderDirectional(
                start: BorderSide(color: accent, width: 4),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(12, 9, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(label, style: TextStyle(
                      color: foreground,
                      fontWeight: FontWeight.w700,
                    ))),
                    if (action != null)
                      Tooltip(
                        message: action.$1,
                        excludeFromSemantics: true,
                        child: Icon(action.$2, size: 17, color: foreground),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                FittedBox(
                  alignment: AlignmentDirectional.centerStart,
                  fit: BoxFit.scaleDown,
                  child: Text(value, style: theme.textTheme.titleLarge?.copyWith(
                    color: foreground,
                    fontWeight: FontWeight.w800,
                  )),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _summary(OwnerReportPeriod report, int reviewCount) {
    const warning = Color(0xFF8B4A12);
    final canToggleReview = reviewCount > 0 || _reviewOnly;
    final totals = report.basis == ReportTransactionBasis.payments
        ? null
        : report.totals;
    final balance = totals?.amountDue;
    final balanceColor = balance == 0 ? BriskersColors.tabGreen : warning;
    final tiles = switch (report.basis) {
      ReportTransactionBasis.invoices => [
        _summaryTile('Total paid', _money(totals?.paid), BriskersColors.tabGreen),
        _summaryTile('Balance due', _money(balance), balanceColor,
          onTap: _showBalanceDue,
          action: ('View invoices with a balance due', Icons.chevron_right),
        ),
      ],
      ReportTransactionBasis.payments => [
        _summaryTile('Verified income', _money(report.verifiedIncome),
            BriskersColors.tabGreen),
        _summaryTile(
          'Payments to review',
          reviewCount.toString(),
          reviewCount == 0 ? BriskersColors.reports : warning,
          onTap: canToggleReview
              ? () => setState(() => _reviewOnly = !_reviewOnly)
              : null,
          action: !canToggleReview
              ? null
              : (_reviewOnly
                  ? ('Show all payments', Icons.close)
                  : ('Review payments', Icons.filter_list)),
        ),
      ],
      ReportTransactionBasis.unpaid || ReportTransactionBasis.balanceDue => [
        _summaryTile('Balance due', _money(balance), balanceColor),
        _summaryTile('Invoices listed', report.entries.length.toString(),
            BriskersColors.reports),
      ],
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: tiles.first),
            const SizedBox(width: 8),
            Expanded(child: tiles.last),
          ],
        ),
      ),
    );
  }

  String _entryStatus(ReportPeriodEntry entry, {required bool payments}) {
    if (payments) {
      if (entry.confirmedPaymentMatch != null) return 'Matched';
      return entry.paymentReviewLabel == null ? 'Verified' : 'Needs review';
    }
    final paid = entry.paid;
    final due = entry.amountDue;
    if (paid == null || due == null) return 'Needs review';
    if (due == 0 && paid < (entry.gross ?? 0) &&
        entry.row['_uncollectible_cents'] != null) {
      return 'Uncollectible';
    }
    if (due == 0) return 'Paid';
    return paid > 0 ? 'Partly paid' : 'Open';
  }

  Widget _reconciliation(OwnerReportPeriod receipts) {
    const balanceAccent = Color(0xFF8B4A12);
    final theme = Theme.of(context);
    Color foreground(Color accent) => theme.brightness == Brightness.dark
        ? Color.lerp(accent, theme.colorScheme.onSurface, .65)!
        : accent;
    final register = OwnerReportPeriod(_data, _period, ReportTransactionBasis.invoices);
    final paid = register.totals.paid;
    final verified = receipts.verifiedIncome;
    final earlier = <ReportPeriodEntry>[];
    final later = <ReportPeriodEntry>[];
    final unassigned = <ReportPeriodEntry>[];
    final inPeriod = <String, int>{};
    final matchedCentDifferences = <String, int>{};
    for (final payment in receipts.entries) {
      if (payment.paymentReviewReason != null) continue;
      final invoice = payment.invoice;
      final date = _data.dateOf(invoice?['document_date']);
      if (invoice == null || date == null) {
        unassigned.add(payment);
      } else if (date.isBefore(_period.start)) {
        earlier.add(payment);
      } else if (date.isAfter(_period.end)) {
        later.add(payment);
      } else {
        final id = invoice['id'].toString();
        inPeriod.update(id, (amount) => amount + payment.retained!,
            ifAbsent: () => payment.retained!);
        final match = payment.confirmedPaymentMatch;
        if (match != null &&
            match.invoiceId == id &&
            payment.retained == match.ledgerCents &&
            (match.ledgerCents - match.receiptCents).abs() <=
                ownerReportPaymentMatchToleranceCents) {
          final cent = match.ledgerCents - match.receiptCents;
          matchedCentDifferences.update(id, (amount) => amount + cent,
              ifAbsent: () => cent);
        }
      }
    }
    int difference(ReportPeriodEntry entry) =>
        (inPeriod[entry.invoice!['id'].toString()] ?? 0) - (entry.paid ?? 0);
    final currentDifferences = <ReportPeriodEntry>[];
    final matchedDifferences = <ReportPeriodEntry>[];
    for (final entry in register.entries) {
      if (entry.paid == null) continue;
      final delta = difference(entry);
      if (delta == 0) continue;
      final id = entry.invoice!['id'].toString();
      if (entry.fullyPaid &&
          delta.abs() <= ownerReportPaymentMatchToleranceCents &&
          delta == matchedCentDifferences[id]) {
        matchedDifferences.add(entry);
      } else {
        currentDifferences.add(entry);
      }
    }
    int retained(ReportPeriodEntry entry) => entry.retained!;
    int total(List<ReportPeriodEntry> entries, int Function(ReportPeriodEntry) amount) =>
        entries.fold(0, (sum, entry) => sum + amount(entry));
    final matchedAdjustment = total(matchedDifferences, difference);
    final gap = paid == null || verified == null
        ? null : verified - paid - matchedAdjustment;
    final reviewCount = receipts.paymentsNeedingReview.length;
    final unexplained = gap == null ? null : gap - total(earlier, retained)
        - total(later, retained) - total(unassigned, retained)
        - total(currentDifferences, difference);
    final detailTextStyle = theme.textTheme.bodyMedium;
    Widget group(String label, List<ReportPeriodEntry> entries,
        int Function(ReportPeriodEntry) amount, {
        Color accent = BriskersColors.reports, Widget? footer,
    }) {
      final color = entries.isEmpty ? theme.colorScheme.onSurfaceVariant : foreground(accent);
      final surface = theme.cardTheme.color ?? theme.colorScheme.surfaceContainerLow;
      final heading = Row(children: [
        Expanded(child: Text(label, style: const TextStyle(
          color: Colors.white, fontSize: 14, fontWeight: FontWeight.w800,
        ))),
        const SizedBox(width: 8),
        Container(
          constraints: const BoxConstraints(maxWidth: 112),
          decoration: BoxDecoration(color: surface, borderRadius: BorderRadius.circular(8)),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: FittedBox(fit: BoxFit.scaleDown, child: Text(
            _money(total(entries, amount)),
            style: TextStyle(color: color, fontWeight: FontWeight.w800),
          )),
        ),
      ]);
      final details = [for (final entry in entries) ListTile(
          title: Text(entry.invoiceNumber.isEmpty ? entry.name
              : '#${entry.invoiceNumber} · ${entry.name}',
              style: detailTextStyle?.copyWith(fontWeight: FontWeight.w600)),
          subtitle: entry.date == null ? null : Text(DateFormat.yMMMd().format(entry.date!)),
          dense: true,
          trailing: Text(_money(amount(entry)), style: detailTextStyle?.copyWith(
            color: color, fontWeight: FontWeight.w700,
          )),
          onTap: entry.paymentReviewLabel != null || entry.confirmedPaymentMatch != null
              ? () => _paymentReview(entry)
              : entry.invoice == null ? null : () => _invoice(entry, showPayment: true),
        )];
      return Card(clipBehavior: Clip.antiAlias, child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        DecoratedBox(
          decoration: const BoxDecoration(gradient: BriskersColors.blueHeader),
          child: entries.isEmpty
              ? ListTile(title: heading, dense: true)
              : ExpansionTile(
                  title: heading,
                  iconColor: Colors.white,
                  collapsedIconColor: Colors.white,
                  shape: const Border(),
                  collapsedShape: const Border(),
                  expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [Material(color: surface, child: Column(children: details))],
                ),
        ),
        ?footer,
      ]));
    }

    final checksAccent = reviewCount == 0 ? BriskersColors.tabGreen : balanceAccent;
    final checksColor = foreground(checksAccent);
    final differenceAccent = gap == null || gap == 0
        ? BriskersColors.reports : BriskersColors.tabPurple;
    final balance = register.totals.amountDue;
    return ListView(padding: const EdgeInsets.all(12), children: [
      Align(alignment: AlignmentDirectional.centerStart, child: OutlinedButton.icon(
        onPressed: _choosePeriod,
        icon: const Icon(Icons.date_range_outlined),
        label: Text(_periodOptions[_period.preset] ?? 'Date range'),
      )),
      if (_error != null) Text(_error!),
      _totalsCard('Compare payment and invoice totals', [
        ('Verified income by payment date', verified, foreground(BriskersColors.tabGreen)),
        ('Total paid by invoice date', paid, foreground(BriskersColors.reports)),
      ], gradientTitle: true),
      const SizedBox(height: 8),
      IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(child: _summaryTile(
          matchedDifferences.isEmpty ? 'Difference' : 'Difference after matches',
          _money(gap), differenceAccent,
        )),
        const SizedBox(width: 8),
        Expanded(child: _summaryTile(
          'Balance due', _money(balance),
          balance == 0 ? BriskersColors.tabGreen : balanceAccent,
          onTap: _openBalanceDueRegister,
          action: ('View invoices with a balance due', Icons.chevron_right),
        )),
      ])),
      const SizedBox(height: 8),
      Card(
        color: Color.alphaBlend(checksAccent.withValues(alpha: .07), theme.colorScheme.surface),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () async {
            await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) =>
              OwnerReportTransactionsScreen(businessId: widget.businessId, isOwner: widget.isOwner,
                data: _data, period: _period, initialBasis: ReportTransactionBasis.payments,
                initialReviewOnly: true, reload: widget.reload,
                sharedBottomNavigationBar: widget.sharedBottomNavigationBar,
                onSetPaymentMatch: widget.onSetPaymentMatch),
            ));
            if (mounted) await _refresh();
          },
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _reconciliationHeading('Payment checks'),
            ListTile(
              title: Text(switch (reviewCount) {
                0 => 'No payments need review in this period',
                1 => '1 payment needs review',
                _ => '$reviewCount payments need review',
              }),
              leading: Icon(reviewCount == 0 ? Icons.check_circle_outline : Icons.fact_check_outlined,
                  color: checksColor),
              trailing: Icon(Icons.chevron_right, color: checksColor),
            ),
          ]),
        ),
      ),
      const SizedBox(height: 6),
      group('Differences on invoices in this period', currentDifferences, difference,
        accent: BriskersColors.tabPurple,
        footer: unexplained == null || unexplained == 0 ? null
          : ListTile(title: const Text('Unexplained difference'), trailing: Text(_money(unexplained),
            style: TextStyle(color: foreground(BriskersColors.destructive), fontWeight: FontWeight.w800)))),
      const SizedBox(height: 6),
      group('Payments on earlier invoices', earlier, retained),
      group('Payments on later invoices', later, retained),
      group('Income without a dated invoice link', unassigned, retained),
    ]);
  }

  Widget _paymentReviewTile(ReportPeriodEntry entry) {
    final date = entry.date;
    final invoice = entry.invoiceNumber.isEmpty
        ? entry.name : '#${entry.invoiceNumber} · ${entry.name}';
    return ListTile(
      title: Text(invoice),
      subtitle: Text([
        if (date != null) DateFormat('MMM d, yyyy').format(date),
        entry.paymentReviewLabel ?? 'Check the saved payment.',
      ].join('\n')),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_money(entry.gross)),
          const Icon(Icons.chevron_right, size: 18),
        ],
      ),
      onTap: () => _paymentReview(entry),
    );
  }

  Widget _focusedPaymentReview(String invoiceId) {
    final invoice = _data.invoices.where(
      (row) => row['id']?.toString() == invoiceId,
    ).firstOrNull;
    final entries = OwnerReportPeriod(
      _data, _period, ReportTransactionBasis.payments, includeBalances: false,
    ).paymentsNeedingReview.where((entry) =>
      (entry.invoice?['id'] ?? entry.row['document_id'] ?? entry.row['invoice_id'])
          ?.toString() == invoiceId,
    ).toList();
    return Scaffold(
      backgroundColor: taskCanvas,
      appBar: ApprovedTasksHeader(
        title: 'Payment Review',
        titleFontSize: 17,
        titleMaxLines: 2,
        actions: [
          IconButton(
            tooltip: 'Refresh local transactions',
            onPressed: _loading || widget.reload == null ? null : _refresh,
            icon: const Icon(Icons.refresh, color: Colors.white),
          ),
        ],
      ),
      bottomNavigationBar: widget.sharedBottomNavigationBar,
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          if (_loading) const LinearProgressIndicator(),
          if (_error case final error?) ListTile(title: Text(error)),
          if (entries.isEmpty)
            ListTile(title: Text(
              _data.readIssues.contains('Saved financial records could not be read.')
                  ? 'Saved payment coverage is incomplete.'
                  : 'No saved payment matches need review on this invoice.',
            )),
          for (final entry in entries) _paymentReviewTile(entry),
          if (invoice != null)
            OutlinedButton.icon(
              onPressed: () => _openInvoice(invoice, showPayment: true),
              icon: const Icon(Icons.receipt_long_outlined),
              label: const Text('View invoice payments'),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isOwner || widget.data.business != widget.businessId) {
      return const Scaffold(
        body: Center(child: Text('Owner access is required.')),
      );
    }
    if (widget.focusedInvoiceId case final invoiceId?) {
      return _focusedPaymentReview(invoiceId);
    }
    final report = OwnerReportPeriod(_data, _period, _basis);
    final payments = _basis == ReportTransactionBasis.payments;
    final unpaid = _basis == ReportTransactionBasis.unpaid;
    final balanceDue = _basis == ReportTransactionBasis.balanceDue;
    final sortInvoices = !payments;
    final reviewEntries = payments
        ? report.paymentsNeedingReview
        : const <ReportPeriodEntry>[];
    final entries = sortInvoices
        ? ([...report.entries]..sort(_compareInvoiceDates))
        : payments && _reviewOnly
        ? reviewEntries
        : report.entries;
    final range = _period.preset == 'allSaved'
        ? 'All saved history'
        : '${DateFormat('MMM d').format(_period.start)} – ${DateFormat('MMM d, yyyy').format(_period.end)}';
    return Scaffold(
      backgroundColor: taskCanvas,
      appBar: ApprovedTasksHeader(
        title: widget.showReconciliation ? 'Payment Reconciliation'
            : payments ? 'Payments Received' : 'Sales Register',
        titleFontSize: payments ? 15 : null,
        titleMaxLines: payments ? 2 : 1,
        subtitle: range,
        actions: [
          IconButton(
            tooltip: 'Refresh local transactions',
            onPressed: _loading || widget.reload == null ? null : _refresh,
            icon: const Icon(Icons.refresh, color: Colors.white),
          ),
        ],
      ),
      bottomNavigationBar: widget.sharedBottomNavigationBar,
      body: widget.showReconciliation ? _reconciliation(report) : Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                OutlinedButton(
                  key: const ValueKey('report-transaction-basis'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.onSurface,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  onPressed: _chooseRegisterView,
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Show', style: TextStyle(fontSize: 12)),
                            Text(
                              _registerViews[_basis]!.label,
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.expand_more),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  payments
                      ? 'Payments are selected by payment date. They may include older invoices or other income.'
                      : balanceDue
                      ? 'Invoices dated in this period with a verified balance due.'
                      : unpaid
                      ? 'Invoices dated in this period with a balance due or a payment status to verify.'
                      : 'Invoices by invoice date. Paid and balance reflect current saved payments. Swipe sideways for all columns.',
                  style: const TextStyle(
                    fontSize: 12,
                    color: BriskersColors.secondaryText,
                  ),
                ),
                if (_error != null)
                  Text(
                    _error!,
                    style: const TextStyle(color: BriskersColors.destructive),
                  ),
                if (report.undated)
                  const Text(
                    'Some entries have no date. Period totals need review.',
                    style: TextStyle(color: BriskersColors.destructive),
                  ),
                if (!payments && entries.any((r) => r.review))
                  const Text('Some payment references need review.',
                    style: TextStyle(color: BriskersColors.destructive)),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('register-period-picker'),
                  onPressed: _choosePeriod,
                  icon: const Icon(Icons.date_range_outlined),
                  label: Text(_periodOptions[_period.preset] ?? 'Date range'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _showTotals(report),
                  icon: const Icon(Icons.summarize_outlined),
                  label: const Text('View totals'),
                ),
              ],
            ),
          ),
          _summary(report, reviewEntries.length),
          if (payments && _reviewOnly)
            Expanded(child: entries.isEmpty
              ? const Center(child: Text('No payments need review.'))
              : ListView.builder(
                  itemCount: entries.length,
                  itemBuilder: (_, index) => _paymentReviewTile(entries[index]),
                ))
          else if ((unpaid || balanceDue) && entries.isEmpty)
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    balanceDue
                        ? 'No invoices have a verified balance due in this period.'
                        : 'No invoices need payment or review in this period.',
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            )
          else if (balanceDue)
            Expanded(child: Column(children: [
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: _dateSortControl(),
              ),
              Expanded(child: ListView.builder(
                key: ValueKey((_basis, _period.start, _period.end, _invoiceDateOrder)),
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                itemCount: entries.length,
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  final date = entry.date;
                  final theme = Theme.of(context);
                  final ink = theme.brightness == Brightness.dark
                      ? theme.colorScheme.error
                      : BriskersColors.destructive;
                  return Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    color: theme.colorScheme.surface,
                    surfaceTintColor: Colors.transparent,
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: BorderDirectional(
                          start: BorderSide(color: ink, width: 4),
                        ),
                      ),
                      child: ListTile(
                        title: Text(
                          entry.invoiceNumber.isEmpty
                              ? entry.name : '#${entry.invoiceNumber} · ${entry.name}',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: date == null
                            ? null : Text(DateFormat.yMMMd().format(date)),
                        trailing: Text(
                          _money(entry.amountDue),
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: ink, fontWeight: FontWeight.w800,
                          ),
                        ),
                        onTap: () => _invoice(entry, showPayment: true),
                      ),
                    ),
                  );
                },
              )),
            ]))
          else Expanded(child: SingleChildScrollView(scrollDirection: Axis.horizontal,
            child: SizedBox(width: 910, child: Column(children: [
              _registerRow(
                ['Date', 'Invoice', 'Customer', 'Status', payments ? 'Received' : 'Amount', 'Paid', 'Balance'],
                header: true,
                dateControl: sortInvoices ? _dateSortControl() : null,
              ),
              Expanded(child: ListView.builder(
                key: ValueKey((
                  _basis, _period.start, _period.end,
                  sortInvoices ? _invoiceDateOrder : null,
                )),
                itemCount: entries.length,
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  final status = _entryStatus(entry, payments: payments);
                  return _registerRow([
                    entry.date == null ? 'Date missing' : DateFormat('MMM d, yyyy').format(entry.date!),
                    entry.invoiceNumber.isEmpty ? '—' : '#${entry.invoiceNumber}', entry.name,
                    status, _money(entry.gross), _money(entry.paid),
                    entry.invoice == null ? '—' : _money(entry.amountDue),
                  ], alternate: index.isOdd,
                    onTap: payments && (entry.paymentReviewLabel != null || entry.confirmedPaymentMatch != null)
                        ? () => _paymentReview(entry)
                        : entry.invoice == null
                        ? null
                        : () => _invoice(entry, showPayment: payments));
                },
              )),
            ])),
          )),
        ],
      ),
    );
  }
}


class PaymentReviewNotice extends StatelessWidget {
  const PaymentReviewNotice({
    super.key, required this.count, required this.onPressed, this.reviewing = false,
  });

  final int count;
  final VoidCallback onPressed;
  final bool reviewing;

  @override
  Widget build(BuildContext context) => Material(
    color: BriskersColors.notes.withValues(alpha: .15),
    borderRadius: BorderRadius.circular(12),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(count == 1 ? '1 payment needs review' : '$count payments need review'),
          TextButton(
            onPressed: onPressed,
            child: Text(reviewing ? 'Show all payments' : 'Review payments',
              style: const TextStyle(color: BriskersColors.customerSave,
                decoration: TextDecoration.underline)),
          ),
        ],
      ),
    ),
  );
}
