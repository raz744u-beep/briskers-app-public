import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/briskers_colors.dart';
import '../../core/owner_report_models.dart';
import '../../core/work_status_colors.dart';
import '../../services/local_owner_reports.dart';
import '../../services/local_shop_closeout.dart';
import '../../services/local_task_reminders.dart';
import '../../widgets/briskers_section_card.dart';
import '../../widgets/job_list_approved_card.dart';
import '../jobs/job_detail_screen.dart';
import '../jobs/job_document_screen.dart';
import '../payroll/approved_tasks_ui.dart';
import '../payroll/owner_payroll_screen.dart';
import 'owner_report_transactions_screen.dart';

class ShopCloseoutScreen extends StatefulWidget {
  const ShopCloseoutScreen({
    super.key,
    required this.businessId,
    required this.isOwner,
    required this.reports,
    this.bottomNavigationBar,
    this.onBackToDashboard,
    this.refreshToken = 0,
    this.invoicesOnly = false,
  });

  final String businessId;
  final bool isOwner;
  final LocalOwnerReports reports;
  final Widget? bottomNavigationBar;
  final VoidCallback? onBackToDashboard;
  final int refreshToken;
  final bool invoicesOnly;

  @override
  State<ShopCloseoutScreen> createState() => _ShopCloseoutScreenState();
}

class _ShopCloseoutScreenState extends State<ShopCloseoutScreen> {
  Future<ShopCloseout>? _agenda;
  final _reminders = LocalTaskReminders();
  bool? _reminder;

  @override
  void initState() {
    super.initState();
    if (widget.isOwner) _agenda = _load();
    if (widget.isOwner &&
        widget.onBackToDashboard == null &&
        !widget.invoicesOnly) {
      _readReminder();
    }
  }

  @override
  void didUpdateWidget(covariant ShopCloseoutScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshToken != widget.refreshToken ||
        oldWidget.businessId != widget.businessId ||
        oldWidget.isOwner != widget.isOwner ||
        oldWidget.invoicesOnly != widget.invoicesOnly ||
        oldWidget.reports != widget.reports) {
      _agenda = widget.isOwner ? _load() : null;
    }
  }

  Future<void> _readReminder() async {
    try {
      final enabled = await _reminders.fridayCloseoutEnabled(widget.businessId);
      if (mounted) setState(() => _reminder = enabled);
    } catch (_) {
      if (mounted) setState(() => _reminder = false);
    }
  }

  Future<void> _setReminder(bool enabled) async {
    final before = _reminder;
    setState(() => _reminder = null);
    try {
      await _reminders.setFridayCloseoutReminder(widget.businessId, enabled);
      if (mounted) setState(() => _reminder = enabled);
    } catch (_) {
      if (!mounted) return;
      setState(() => _reminder = before);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'The Friday reminder could not be updated. Check device notification settings.',
          ),
        ),
      );
    }
  }

  Future<ShopCloseout> _load() => LocalShopCloseout(widget.reports).load(
    widget.businessId,
    isOwner: widget.isOwner,
    invoicesOnly: widget.invoicesOnly,
  );

  void _refresh() => setState(() {
    _agenda = _load();
  });

  Future<void> _dismiss(String business, String id, {bool undo = false}) async {
    if (!mounted || !widget.isOwner || widget.businessId != business) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await LocalShopCloseout.setDismissed(
        business,
        id,
        isOwner: widget.isOwner,
        dismissed: !undo,
      );
      if (!mounted || !widget.isOwner || widget.businessId != business) return;
      _refresh();
      if (!undo) {
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            content: const Text(
              'Warning dismissed on this device. Payroll unchanged.',
            ),
            action: SnackBarAction(
              label: 'Undo',
              onPressed: () => _dismiss(business, id, undo: true),
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted && widget.businessId == business) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Could not update the warning. Try again.'),
          ),
        );
      }
    }
  }

  Future<void> _open(CloseoutLink link) async {
    if (!widget.isOwner) return;
    await switch (link.destination) {
      CloseoutDestination.task => _openPage(
        OwnerPayrollScreen(
          businessId: widget.businessId,
          jobId: link.jobId,
          initialTaskId: link.id,
          database: widget.reports.db,
          sharedBottomNavigationBar: widget.bottomNavigationBar,
        ),
      ),
      CloseoutDestination.invoice => _openPage(
        JobDocumentScreen(
          businessId: widget.businessId,
          documentId: link.id,
          isOwner: true,
          roleCode: 'owner',
          canManageExpenses: true,
          initialTab: 'payment',
          sharedBottomNavigationBar: widget.bottomNavigationBar,
        ),
      ),
      CloseoutDestination.job => _openPage(
        JobDetailScreen(
          businessId: widget.businessId,
          jobId: link.id,
          roleCode: 'owner',
          bottomNavigationBar: widget.bottomNavigationBar,
        ),
      ),
      CloseoutDestination.paymentReview => _openPaymentReview(link.id),
    };
  }

  Future<void> _openPage(Widget page) async {
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => page));
    if (mounted && widget.isOwner) _refresh();
  }

  Future<void> _openEmployee(CloseoutLaborGroup group, DateTime friday) =>
      _openPage(
        OwnerPayrollScreen(
          businessId: widget.businessId,
          employeeId: group.employeeId,
          employeeName: group.name,
          initialTab: 1,
          initialWeek: friday,
          closeoutLabor: group.tasks,
          database: widget.reports.db,
          sharedBottomNavigationBar: widget.bottomNavigationBar,
        ),
      );

  Future<void> _openPaymentReview(String invoiceId) async {
    final business = widget.businessId;
    final reports = widget.reports;
    bool sameOwner() =>
        mounted && widget.isOwner && widget.businessId == business;
    Future<OwnerReportData> load() =>
        reports.load(business, isOwner: sameOwner());
    final saved = load();
    await _openPage(
      FutureBuilder<OwnerReportData>(
        future: saved,
        builder: (context, snapshot) {
          final data = snapshot.data;
          if (data == null) {
            return Scaffold(
              appBar: const ApprovedTasksHeader(title: 'Payment Review'),
              body: Center(
                child: snapshot.hasError
                    ? const Text('Saved payments could not be read.')
                    : const CircularProgressIndicator(),
              ),
            );
          }
          return OwnerReportTransactionsScreen(
            businessId: business,
            isOwner: sameOwner(),
            data: data,
            period: ReportPeriod.preset('allSaved', DateTime.now()),
            initialBasis: ReportTransactionBasis.payments,
            initialReviewOnly: true,
            focusedInvoiceId: invoiceId,
            reload: load,
            onSetPaymentMatch: (match, confirm) =>
                reports.authorizePaymentMatch(
                  business,
                  match,
                  confirm: confirm,
                  isCurrentOwner: sameOwner,
                ),
            sharedBottomNavigationBar: widget.bottomNavigationBar,
          );
        },
      ),
    );
  }

  Widget _section(String title, IconData icon, int count, Widget content) =>
      BriskersSectionCard(
        title: title,
        icon: icon,
        titleMaxLines: 2,
        margin: const EdgeInsets.only(bottom: 8),
        action: Semantics(
          label: count == 1 ? '1 item' : '$count items',
          excludeSemantics: true,
          child: Container(
            constraints: const BoxConstraints(minWidth: 36, minHeight: 29),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                '$count',
                style: const TextStyle(
                  color: taskNavy,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
        child: content,
      );

  Widget _empty(String label) =>
      Padding(padding: const EdgeInsets.all(14), child: Text(label));

  Widget _rows(
    String title,
    IconData icon,
    Color accent,
    List<CloseoutItem> items, {
    String emptyLabel = '',
  }) => _section(
    title,
    icon,
    items.length,
    items.isEmpty
        ? _empty(emptyLabel)
        : Padding(
            padding: const EdgeInsets.all(5),
            child: Column(
              children: [
                for (final item in items)
                  _CloseoutRow(
                    item: item,
                    onDismiss: item.dismissalId == null
                        ? null
                        : () => _dismiss(widget.businessId, item.dismissalId!),
                    accent: accent,
                    onTap: item.link == null ? null : () => _open(item.link!),
                  ),
              ],
            ),
          ),
  );

  Widget _payroll(ShopCloseout data) => _section(
    'Completed labor awaiting payroll',
    Icons.payments_outlined,
    data.labor.length,
    data.laborGroups.isEmpty
        ? _empty(
            data.payrollAvailable
                ? 'No completed unpaid labor found on this device.'
                : 'Payroll records unavailable.',
          )
        : Padding(
            padding: const EdgeInsets.all(5),
            child: Column(
              children: [
                for (final group in data.laborGroups)
                  _CloseoutRow(
                    key: ValueKey('closeout-payroll-${group.employeeId}'),
                    item: (
                      title: group.name,
                      dismissalId: null,
                      invoiceInfo: null,
                      detail:
                          '${group.tasks.length} ${group.tasks.length == 1 ? 'task' : 'tasks'}'
                          ' · ${(group.remainingMinutes / 60).toStringAsFixed(2)} unpaid hrs',
                      link: null,
                      status: null,
                    ),
                    accent: BriskersColors.tabGreen,
                    onTap: () => _openEmployee(group, data.friday),
                  ),
              ],
            ),
          ),
  );

  @override
  Widget build(BuildContext context) {
    if (!widget.isOwner) {
      return const Scaffold(
        body: Center(child: Text('Owner access is required.')),
      );
    }
    final back = widget.onBackToDashboard;
    final header = ApprovedTasksHeader(
      title: widget.invoicesOnly ? 'Invoice Closeout' : 'Friday Closeout',
      titleFontSize: 20,
      titleMaxLines: 2,
      showBackButton: back == null,
      actions: [
        IconButton(
          tooltip: 'Refresh closeout',
          color: Colors.white,
          onPressed: _refresh,
          icon: const Icon(Icons.refresh),
        ),
      ],
    );
    final body = FutureBuilder<ShopCloseout>(
      key: ValueKey((widget.businessId, widget.reports)),
      future: _agenda,
      builder: (context, snapshot) {
        final data = snapshot.data;
        final sections = <Widget>[
          if (data != null &&
              snapshot.connectionState == ConnectionState.waiting)
            const LinearProgressIndicator(),
          if (!widget.invoicesOnly && (back != null || data != null))
            Row(
              children: [
                if (back != null)
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: back,
                        icon: const Icon(Icons.arrow_back, size: 17),
                        label: const Text('Back to Dashboard'),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          foregroundColor: BriskersColors.customerSave,
                        ),
                      ),
                    ),
                  ),
                if (data != null)
                  Flexible(
                    child: Text(
                      'Week ending ${DateFormat.MMMd().format(data.friday)}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: taskNavy,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
          if (data == null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: snapshot.connectionState == ConnectionState.done
                    ? const Text(
                        'Saved shop records could not be read. Refresh to retry.',
                      )
                    : const CircularProgressIndicator(),
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
              child: Text(
                'Records saved on this device · Read ${DateFormat.MMMd().add_jm().format(data.loadedAt)}',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: BriskersColors.secondaryText,
                ),
              ),
            ),
            if (!widget.invoicesOnly) _payroll(data),
            if (!data.invoiceReview.available)
              _empty(
                'Some saved payment records could not be read. Invoice coverage is incomplete.',
              ),
            _rows(
              'Invoices ready to close',
              Icons.receipt_long_outlined,
              BriskersColors.invoices,
              data.invoiceReview.ready,
              emptyLabel: data.invoiceReview.available
                  ? 'No invoices verified ready on this device.'
                  : 'Invoice readiness could not be verified.',
            ),
            _rows(
              'Invoices needing verification',
              Icons.fact_check_outlined,
              WorkStatusColors.open,
              data.invoiceReview.verify,
              emptyLabel: data.invoiceReview.available
                  ? 'No invoice issues found in saved records.'
                  : 'Invoice verification records unavailable.',
            ),
            if (!widget.invoicesOnly) ...[
              _rows(
                'Open jobs to review',
                Icons.build_outlined,
                BriskersColors.jobs,
                data.jobs,
                emptyLabel: 'No open jobs found on this device.',
              ),
              if (data.verify.isNotEmpty)
                _rows(
                  'Needs verification',
                  Icons.warning_amber_rounded,
                  WorkStatusColors.open,
                  data.verify,
                ),
            ],
            if (back == null && !widget.invoicesOnly)
              SwitchListTile(
                title: const Text('Friday device reminder'),
                subtitle: const Text('Around 3 PM Gretna time'),
                value: _reminder ?? false,
                onChanged: _reminder == null ? null : _setReminder,
              ),
          ],
        ];
        const padding = EdgeInsets.fromLTRB(12, 7, 12, 12);
        return ListView(padding: padding, children: sections);
      },
    );
    if (back != null) {
      return ColoredBox(
        color: taskCanvas,
        child: Column(
          children: [
            SizedBox(height: header.preferredSize.height, child: header),
            Expanded(child: body),
          ],
        ),
      );
    }
    return Scaffold(
      backgroundColor: taskCanvas,
      appBar: header,
      bottomNavigationBar: widget.bottomNavigationBar,
      body: body,
    );
  }
}

class _CloseoutRow extends StatelessWidget {
  const _CloseoutRow({
    super.key,
    required this.item,
    required this.accent,
    required this.onTap,
    this.onDismiss,
  });

  final CloseoutItem item;
  final Color accent;
  final VoidCallback? onTap;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final status = item.status;
    final statusColor = status?.code == 'paid'
        ? WorkStatusColors.done
        : approvedJobListStatusColor({'status': status?.code});
    final statusIcon = status?.code == 'paid'
        ? Icons.check_circle_outline
        : taskStatusIcon(status?.code);
    return Padding(
      padding: const EdgeInsets.all(2),
      child: Material(
        color: accent.withValues(alpha: 0.045),
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          button: onTap == null ? null : true,
          child: InkWell(
            onTap: onTap,
            child: Ink(
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: accent, width: 5)),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 9, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.title,
                              style: const TextStyle(
                                color: taskNavy,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if (item.invoiceInfo case final info?) ...[
                              const SizedBox(height: 2),
                              Text(
                                info.customer,
                                style: const TextStyle(
                                  color: taskNavy,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                info.work,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13),
                              ),
                            ],
                            if (item.detail.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 3),
                                child: Text(
                                  item.detail,
                                  style: const TextStyle(
                                    color: BriskersColors.secondaryText,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            if (onDismiss != null)
                              Align(
                                alignment: Alignment.centerRight,
                                child: TextButton.icon(
                                  onPressed: onDismiss,
                                  style: TextButton.styleFrom(
                                    foregroundColor:
                                        BriskersColors.customerSave,
                                  ),
                                  icon: const Icon(Icons.close, size: 18),
                                  label: const Text('Dismiss'),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (status != null) ...[
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 120),
                          child: ApprovedListStatusBadge(
                            label: status.label,
                            color: statusColor,
                            icon: statusIcon,
                          ),
                        ),
                      ],
                      if (onTap != null) ...[
                        const SizedBox(width: 5),
                        const Icon(
                          Icons.chevron_right,
                          color: BriskersColors.customerSave,
                          size: 21,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
