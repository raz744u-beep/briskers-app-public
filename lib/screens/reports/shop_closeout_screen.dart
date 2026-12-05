import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/briskers_colors.dart';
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

class ShopCloseoutScreen extends StatefulWidget {
  const ShopCloseoutScreen({
    super.key,
    required this.businessId,
    required this.isOwner,
    required this.reports,
    this.bottomNavigationBar,
    this.onBackToDashboard,
    this.refreshToken = 0,
  });

  final String businessId;
  final bool isOwner;
  final LocalOwnerReports reports;
  final Widget? bottomNavigationBar;
  final VoidCallback? onBackToDashboard;
  final int refreshToken;

  @override
  State<ShopCloseoutScreen> createState() => _ShopCloseoutScreenState();
}

class _ShopCloseoutScreenState extends State<ShopCloseoutScreen> {
  Future<ShopCloseout>? _agenda;
  final _reminders = LocalTaskReminders();
  bool? _reminder;
  bool? _routeCurrent;

  @override
  void initState() {
    super.initState();
    if (widget.isOwner) _agenda = _load();
    if (widget.isOwner && widget.onBackToDashboard == null) _readReminder();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = ModalRoute.isCurrentOf(context);
    if (widget.isOwner && current == true && _routeCurrent == false) {
      _agenda = _load();
    }
    _routeCurrent = current;
  }

  @override
  void didUpdateWidget(covariant ShopCloseoutScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshToken != widget.refreshToken ||
        oldWidget.businessId != widget.businessId ||
        oldWidget.isOwner != widget.isOwner ||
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

  Future<ShopCloseout> _load() => LocalShopCloseout(
    widget.reports,
  ).load(widget.businessId, isOwner: widget.isOwner);

  void _refresh() => setState(() {
    _agenda = _load();
  });

  Future<void> _open(CloseoutLink link) async {
    final page = switch (link.destination) {
      CloseoutDestination.task => OwnerPayrollScreen(
        businessId: widget.businessId,
        jobId: link.jobId,
        initialTaskId: link.id,
        database: widget.reports.db,
        sharedBottomNavigationBar: widget.bottomNavigationBar,
      ),
      CloseoutDestination.invoice => JobDocumentScreen(
        businessId: widget.businessId,
        documentId: link.id,
        isOwner: true,
        roleCode: 'owner',
        canManageExpenses: true,
        initialTab: 'payment',
        sharedBottomNavigationBar: widget.bottomNavigationBar,
      ),
      CloseoutDestination.job => JobDetailScreen(
        businessId: widget.businessId,
        jobId: link.id,
        roleCode: 'owner',
        bottomNavigationBar: widget.bottomNavigationBar,
      ),
    };
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => page));
  }

  Widget _section(
    String title,
    IconData icon,
    Color accent,
    List<CloseoutItem> items, {
    String? emptyLabel,
  }) => BriskersSectionCard(
    title: title,
    icon: icon,
    titleMaxLines: 2,
    margin: const EdgeInsets.only(bottom: 8),
    action: DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white24,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 8),
        child: Text(
          '${items.length}',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    ),
    child: items.isEmpty
        ? Padding(
            padding: const EdgeInsets.all(14),
            child: Text(emptyLabel ?? ''),
          )
        : Padding(
            padding: const EdgeInsets.all(5),
            child: Column(
              children: [
                for (final item in items)
                  _CloseoutRow(item: item, accent: accent, onOpen: _open),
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
      title: 'Friday Closeout',
      titleFontSize: 20,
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
          if (back != null || data != null)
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
            _section(
              'Completed labor awaiting payroll',
              Icons.payments_outlined,
              BriskersColors.tabGreen,
              data.labor,
              emptyLabel: data.payrollAvailable
                  ? 'No completed unpaid labor found on this device.'
                  : 'Payroll records unavailable.',
            ),
            _section(
              'Invoices ready to close',
              Icons.receipt_long_outlined,
              BriskersColors.invoices,
              data.invoices,
              emptyLabel: 'No invoices verified ready on this device.',
            ),
            _section(
              'Open jobs to review',
              Icons.build_outlined,
              BriskersColors.jobs,
              data.jobs,
              emptyLabel: 'No open jobs found on this device.',
            ),
            if (data.verify.isNotEmpty)
              _section(
                'Needs verification',
                Icons.warning_amber_rounded,
                WorkStatusColors.open,
                data.verify,
              ),
            if (back == null)
              SwitchListTile(
                title: const Text('Friday device reminder'),
                subtitle: const Text('Around 3 PM Gretna time'),
                value: _reminder ?? false,
                onChanged: _reminder == null ? null : _setReminder,
              ),
          ],
        ];
        const padding = EdgeInsets.fromLTRB(12, 7, 12, 12);
        return back == null
            ? ListView(padding: padding, children: sections)
            : Padding(
                padding: padding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: sections,
                ),
              );
      },
    );
    if (back != null) {
      return ColoredBox(
        color: taskCanvas,
        child: Column(
          children: [
            SizedBox(height: header.preferredSize.height, child: header),
            body,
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
    required this.item,
    required this.accent,
    required this.onOpen,
  });

  final CloseoutItem item;
  final Color accent;
  final ValueChanged<CloseoutLink> onOpen;

  @override
  Widget build(BuildContext context) {
    final link = item.link;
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
          link: link == null ? null : true,
          child: InkWell(
            onTap: link == null ? null : () => onOpen(link),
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
                      if (link != null) ...[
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
