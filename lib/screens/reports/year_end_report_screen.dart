import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';

import '../../core/briskers_colors.dart';
import '../../core/owner_report_models.dart';
import '../../services/device_owner_authorization.dart';
import '../../services/local_owner_reports.dart';
import '../../services/owner_report_preferences.dart';
import '../../services/secure_employee_details_cache.dart';
import '../../services/year_end_1099_drafts.dart';
import '../../services/year_end_1099_pdf.dart';
import '../../services/year_end_report.dart';
import '../../services/year_end_report_pdf.dart';
import '../../widgets/briskers_dialog.dart';
import '../payroll/approved_tasks_ui.dart';
import 'owner_report_panel.dart';
import 'year_end_1099_screen.dart';

class YearEndReportScreen extends StatefulWidget {
  const YearEndReportScreen({
    super.key,
    required this.businessId,
    required this.isOwner,
    required this.repository,
    this.sharedBottomNavigationBar,
    this.loadReport = YearEndReport.load,
  });

  final String businessId;
  final bool isOwner;
  final LocalOwnerReports repository;
  final Widget? sharedBottomNavigationBar;
  final YearEndReportLoader loadReport;

  @override
  State<YearEndReportScreen> createState() => _YearEndReportScreenState();
}

typedef YearEndReportLoader =
    Future<YearEndReport> Function(
      LocalOwnerReports repository,
      String business,
      ReportPeriod period, {
      required bool isOwner,
    });

enum _PersonReportChoice {
  omit('Omit'),
  total('Payment total'),
  worksheet('Payment total and 1099-NEC worksheet');

  const _PersonReportChoice(this.label);
  final String label;
}

typedef _SavedYearEndReport = ({
  YearEndReport report,
  Map<String, bool> selections,
});

class _YearEndReportScreenState extends State<YearEndReportScreen> {
  late int _year;
  late Future<_SavedYearEndReport> _report;
  bool _sharing = false, _saving = false;
  bool get _busy => _sharing || _saving;
  Color get _reportAccent =>
      BriskersPageAccent.of(context) ?? BriskersColors.reports;
  static final _date = DateFormat.yMMMd('en_US');
  static final _currency = NumberFormat.simpleCurrency(locale: 'en_US');

  String _money(int? cents) =>
      cents == null ? 'Unavailable' : _currency.format(cents / 100);

  @override
  void initState() {
    super.initState();
    final today = DateTime.now();
    _year = today.month == DateTime.january ? today.year - 1 : today.year;
    if (widget.isOwner) _report = _load();
  }

  Future<_SavedYearEndReport> _load() async {
    final business = widget.businessId;
    final year = _year;
    final report = await widget.loadReport(
      widget.repository,
      business,
      YearEndReport.calendarYear(year, DateTime.now()),
      isOwner: widget.isOwner,
    );
    final selections = await OwnerReportPreferences(
      business,
    ).yearEndPeople(year);
    return (report: report, selections: selections);
  }

  @override
  void didUpdateWidget(covariant YearEndReportScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isOwner &&
        (!oldWidget.isOwner ||
            widget.businessId != oldWidget.businessId ||
            widget.repository != oldWidget.repository)) {
      _report = _load();
    }
  }

  Future<void> _pickYear() async {
    final year = await showDialog<int>(
      context: context,
      builder: (context) => BriskersDialog(
        title: 'Report year',
        icon: Icons.calendar_month_outlined,
        content: SizedBox(
          width: 300,
          height: 260,
          child: Theme(
            data: Theme.of(context).copyWith(
              colorScheme: Theme.of(context).colorScheme.copyWith(
                primary: _reportAccent,
                onPrimary: Colors.white,
              ),
            ),
            child: YearPicker(
              firstDate: DateTime(1900),
              lastDate: DateTime(DateTime.now().year, 12, 31),
              selectedDate: DateTime(_year),
              onChanged: (date) => Navigator.pop(context, date.year),
            ),
          ),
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
    if (!mounted || year == null || year == _year) return;
    setState(() {
      _year = year;
      _report = _load();
    });
  }

  Future<void> _choosePeople(_SavedYearEndReport data) async {
    final source = _report;
    final business = widget.businessId;
    final choices = {
      for (final person in data.report.people)
        person.employee.id: switch (data.selections[person.employee.id]) {
          true => _PersonReportChoice.worksheet,
          false => _PersonReportChoice.total,
          null => _PersonReportChoice.omit,
        },
    };
    final selected = await showDialog<Map<String, bool>>(
      context: context,
      builder: (context) => BriskersDialog(
        title: 'Choose people',
        icon: Icons.people_outline,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final person in data.report.people)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: DropdownButtonFormField<_PersonReportChoice>(
                  initialValue: choices[person.employee.id],
                  isExpanded: true,
                  decoration: InputDecoration(labelText: person.name),
                  items: [
                    for (final choice in _PersonReportChoice.values)
                      DropdownMenuItem(
                        value: choice,
                        child: Text(
                          choice.label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (choice) {
                    if (choice != null) choices[person.employee.id] = choice;
                  },
                ),
              ),
          ],
        ),
        actions: [
          OutlinedButton(
            style: BriskersDialog.cancelStyle,
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: BriskersColors.tabGreen,
            ),
            onPressed: () => Navigator.pop(context, {
              for (final entry in choices.entries)
                if (entry.value != _PersonReportChoice.omit)
                  entry.key: entry.value == _PersonReportChoice.worksheet,
            }),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (!mounted || !widget.isOwner || source != _report || selected == null) {
      return;
    }
    setState(() => _saving = true);
    try {
      await OwnerReportPreferences(
        business,
      ).saveYearEndPeople(data.report.year, selected);
      if (mounted && widget.isOwner && source == _report) {
        setState(
          () => _report = Future.value((
            report: data.report,
            selections: selected,
          )),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not save the selected people. Try again.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _share(_SavedYearEndReport data) async {
    final report = data.report;
    setState(() => _sharing = true);
    final source = _report;
    try {
      final bytes = await YearEndReportPdf.build(report, data.selections);
      if (!mounted || !widget.isOwner || source != _report) return;
      await Printing.sharePdf(
        bytes: bytes,
        filename: 'Briskers-${report.year}-Year-End-Report.pdf',
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not share the year-end PDF. Try again.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  Future<void> _open1099(_SavedYearEndReport data) async {
    final source = _report;
    final business = widget.businessId;
    final owner = DeviceOwnerAuthorization.instance;
    setState(() => _saving = true);
    try {
      final grant = await owner.authority.authorizeSession(business);
      void assertAuthorized() {
        if (!mounted ||
            !widget.isOwner ||
            widget.businessId != business ||
            source != _report) {
          throw StateError('Open the year-end report again.');
        }
        grant.assertValid(business, owner.currentIdentity()?.actorId ?? '');
      }

      assertAuthorized();
      final draftStore = YearEnd1099Drafts(
        businessId: business,
        actorId: grant.actorId,
        year: data.report.year,
        assertAuthorized: assertAuthorized,
      );
      final initialDrafts = await draftStore.load([
        for (final row in data.report.selectedPeople(data.selections))
          if (row.worksheet) row.pay.employee.id,
      ]);
      if (!mounted) return;
      assertAuthorized();
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => YearEnd1099Screen(
            report: data.report,
            selections: data.selections,
            assertAuthorized: assertAuthorized,
            draftStore: draftStore,
            initialDrafts: initialDrafts,
            loadRecipientTin: (id) async {
              assertAuthorized();
              final ssn = await const SecureEmployeeDetailsCache().readSsn(
                business,
                id,
                grant,
              );
              assertAuthorized();
              return ssn == null
                  ? null
                  : '${ssn.substring(0, 3)}-${ssn.substring(3, 5)}-${ssn.substring(5)}';
            },
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Open the saved Owner account to prepare 1099 forms.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _section(
    String title,
    IconData icon,
    Color accent,
    List<Widget> children,
  ) => OwnerReportPanel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            CircleAvatar(
              radius: 17,
              backgroundColor: accent.withValues(alpha: .12),
              child: Icon(icon, color: accent, size: 20),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: BriskersColors.text,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        ...children,
      ],
    ),
  );

  Widget _amountRow(
    String title,
    String subtitle,
    int? cents, {
    Color? accent,
    bool alternate = false,
  }) => DecoratedBox(
    decoration: BoxDecoration(
      color:
          accent?.withValues(alpha: .09) ??
          (alternate ? taskCanvas : BriskersColors.surface),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: BriskersColors.text,
                  ),
                ),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 12,
                      color: BriskersColors.secondaryText,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            flex: 2,
            child: Align(
              alignment: Alignment.centerRight,
              child: Text(
                _money(cents),
                textAlign: TextAlign.end,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: accent == null
                      ? BriskersColors.text
                      : BriskersColors.destructive,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  String _count(int count, String noun) =>
      '$count $noun${count == 1 ? '' : 's'}';

  @override
  Widget build(BuildContext context) {
    if (!widget.isOwner) {
      return const Scaffold(
        body: Center(child: Text('Owner access is required.')),
      );
    }
    return Scaffold(
      appBar: ApprovedTasksHeader(
        title: 'Year-End Reports',
        titleFontSize: 20,
        titleMaxLines: 2,
        actions: [
          IconButton(
            tooltip: 'Refresh year-end report',
            onPressed: _busy ? null : () => setState(() => _report = _load()),
            icon: const Icon(Icons.refresh, color: Colors.white),
          ),
        ],
      ),
      backgroundColor: taskCanvas,
      bottomNavigationBar: widget.sharedBottomNavigationBar,
      body: FutureBuilder<_SavedYearEndReport>(
        future: _report,
        builder: (context, snapshot) {
          final data = snapshot.connectionState == ConnectionState.done
              ? snapshot.data
              : null;
          return ListView(
            padding: const EdgeInsets.all(12),
            children: [
              OwnerReportPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _pickYear,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _reportAccent,
                        side: BorderSide(color: _reportAccent),
                      ),
                      icon: const Icon(Icons.calendar_month_outlined),
                      label: Text('Report year · $_year'),
                    ),
                    if (data != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        '${_date.format(data.report.period.start)} – ${_date.format(data.report.period.end)}'
                        '${data.report.isYearToDate ? ' · Year to date' : ''}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: BriskersColors.secondaryText,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (data == null)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    snapshot.hasError
                        ? 'Could not read saved records. Tap Refresh to try again.'
                        : 'Reading saved records…',
                  ),
                )
              else
                ..._reportContent(data),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _reportContent(_SavedYearEndReport data) {
    final report = data.report;
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: _reportAccent,
            foregroundColor: Colors.white,
          ),
          onPressed: _busy ? null : () => _share(data),
          icon: const Icon(Icons.picture_as_pdf_outlined),
          label: Text(_sharing ? 'Preparing PDF…' : 'Share accountant PDF'),
        ),
      ),
      if (report.issues.isNotEmpty)
        _section('Records to review', Icons.fact_check_outlined, taskAmber, [
          for (final issue in report.issues)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text(issue)),
        ]),
      if (report.labor case final labor?)
        _section(
          '2026 labor profit',
          Icons.build_outlined,
          BriskersColors.tabGreen,
          [
            _amountRow(
              'Invoiced labor sales',
              'Before tax, including unpaid invoices',
              labor.salesCents,
            ),
            _amountRow(
              'Recorded mechanic payroll',
              'Paid during this period',
              labor.payrollCents,
            ),
            _amountRow(
              labor.issues.isEmpty
                  ? 'Labor profit'
                  : 'Provisional labor profit',
              'Before shop overhead',
              labor.profitCents,
            ),
            for (final issue in labor.issues)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(issue),
              ),
          ],
        ),
      _section(
        'Yearly payments',
        Icons.payments_outlined,
        BriskersColors.tabGreen,
        [
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: BriskersColors.tabGreen,
              side: const BorderSide(color: BriskersColors.tabGreen),
            ),
            onPressed: _busy || report.people.isEmpty
                ? null
                : () => _choosePeople(data),
            label: const Text('Choose people'),
            icon: const Icon(Icons.people_outline),
          ),
          if (report.year == YearEnd1099Pdf.year &&
              report
                  .selectedPeople(data.selections)
                  .any((row) => row.worksheet))
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: BriskersColors.tabGray,
              ),
              onPressed: _busy ? null : () => _open1099(data),
              icon: const Icon(Icons.print_outlined),
              label: const Text('Prepare and print 1099 forms'),
            ),
          if (report.people.isEmpty)
            const Text('No saved employees are available.')
          else if (report.selectedPeople(data.selections).isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(
                'Choose whose payment totals and 1099-NEC worksheets to include.',
                style: TextStyle(color: BriskersColors.secondaryText),
              ),
            ),
          for (final row in report.selectedPeople(data.selections)) ...[
            _amountRow(
              row.pay.name,
              row.worksheet
                  ? '${_count(row.pay.payments.length, 'payment')} · 1099-NEC worksheet'
                  : _count(row.pay.payments.length, 'payment'),
              row.pay.paidCents,
            ),
            for (final issue in row.pay.issues(worksheet: row.worksheet))
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(issue),
              ),
          ],
        ],
      ),
      _section(
        'Expense categories',
        Icons.receipt_long_outlined,
        BriskersColors.expenses,
        [
          _amountRow(
            'Total recorded expenses',
            'Transaction detail in PDF',
            report.recordedExpenseCents,
            accent: BriskersColors.expenses,
          ),
          const SizedBox(height: 8),
          for (final (index, category) in report.expenseCategories.indexed)
            _amountRow(
              category.name,
              _count(category.rows.length, 'transaction'),
              category.recordedCents,
              alternate: index.isOdd,
            ),
        ],
      ),
    ];
  }
}
