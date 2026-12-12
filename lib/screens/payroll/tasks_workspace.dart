import 'approved_tasks_ui.dart';
// ignore_for_file: curly_braces_in_flow_control_structures, prefer_interpolation_to_compose_strings
import 'package:flutter/material.dart';

import '../../core/briskers_colors.dart';
import '../../services/service_task_order.dart';

/// Tasks workspace. Only customer/job-linked records appear
/// under Service Tasks. General Tasks can reference a job without billing it.
class TasksWorkspace extends StatefulWidget {
  const TasksWorkspace({
    super.key,
    required this.serviceTasks,
    required this.generalTasks,
    required this.allocationsByLine,
    required this.employeeName,
    required this.employeeIds,
    required this.serviceTaskCard,
    required this.onAddGeneral,
    required this.onGeneralStatus,
    required this.onOpenJob,
    required this.onEmployeeTap,
    this.initialGeneral = false,
    this.initialStatus = 'Active',
    this.scopedJob,
    this.onAddService,
    this.onAddRecheck,
    this.onRecoverHistory,
    this.onOpenInvoice,
    this.onEditService,
    this.onEditGeneral,
    this.onMarkDone,
    this.onOpenTask,
    this.onPriority,
  });

  final void Function(Map<String, dynamic>, bool)? onOpenTask;
  final void Function(Map<String, dynamic>, bool, String)? onPriority;
  final List<Map<String, dynamic>> serviceTasks;
  final List<Map<String, dynamic>> generalTasks;
  final Map<String, List<Map<String, dynamic>>> allocationsByLine;
  final String Function(String?) employeeName;
  final List<String> employeeIds;
  final Widget Function(Map<String, dynamic>) serviceTaskCard;
  final VoidCallback onAddGeneral;
  final ValueChanged<Map<String, dynamic>>? onEditService,
      onEditGeneral,
      onMarkDone;
  final VoidCallback? onAddService;
  final ValueChanged<String>? onAddRecheck;
  final VoidCallback? onRecoverHistory;
  final Future<void> Function(int taskId, String status) onGeneralStatus;
  final ValueChanged<String> onOpenJob;
  final ValueChanged<String>? onOpenInvoice;
  final ValueChanged<String> onEmployeeTap;
  final bool initialGeneral;
  final String initialStatus;
  final String? scopedJob;

  @override
  State<TasksWorkspace> createState() => _TasksWorkspaceState();
}

class _TaskFilters {
  final search = TextEditingController();
  String employee = '';
  String status = 'Active';
  String kind = 'All Types';
  String category = 'All Categories';
  String job = 'All Jobs';
  String date = 'Any';
  String servicePeriod = 'Any time';
  String sort = 'Newest First';
}

class _TasksWorkspaceState extends State<TasksWorkspace> {
  late bool _general;
  final _serviceFilters = _TaskFilters();
  final _generalFilters = _TaskFilters();
  _TaskFilters get _currentFilters =>
      _general ? _generalFilters : _serviceFilters;
  TextEditingController get _search => _currentFilters.search;

  @override
  void initState() {
    super.initState();
    _general = widget.initialGeneral;
    _currentFilters.status = widget.initialStatus;
    _serviceFilters.search.addListener(_onSearch);
    _generalFilters.search.addListener(_onSearch);
  }

  @override
  void dispose() {
    _serviceFilters.search.dispose();
    _generalFilters.search.dispose();
    super.dispose();
  }

  void _onSearch() {
    if (mounted) setState(() {});
  }

  String _statusName(Object? v) {
    switch (v?.toString()) {
      case 'in_progress':
        return 'In Progress';
      case 'done':
        return 'Done';
      default:
        return 'Not Started';
    }
  }

  bool _matchesStatus(Map<String, dynamic> row, String statusFilter) {
    final status = _statusName(row['status']);
    // Historical invoice labor is visible under All / Paid / Done,
    // but never masquerades as a new active or payable task.
    final historical = row['archived_labor'] == 1;
    if (historical && (statusFilter == 'Active' || statusFilter == 'Unpaid'))
      return false;
    if (statusFilter == 'Unpaid') {
      return status == 'Done' && (row['remaining_minutes'] as int? ?? 0) > 0;
    }
    if (statusFilter == 'Paid') {
      return status == 'Done' && row['paid'] == 1;
    }
    return statusFilter == 'All' ||
        (statusFilter == 'Active' && status != 'Done') ||
        (statusFilter == 'Completed' && status == 'Done') ||
        status == statusFilter;
  }

  bool _matchesEmployee(
    Map<String, dynamic> row,
    String employee, {
    required bool general,
  }) {
    if (employee.isEmpty) return true;
    if (general) return row['employee_id']?.toString() == employee;
    final line = row['line_id']?.toString() ?? '';
    final allocations = widget.allocationsByLine[line] ?? const [];
    if (allocations.isNotEmpty) {
      return allocations.any((a) => a['employee_id']?.toString() == employee);
    }
    return row['employee_id']?.toString() == employee;
  }

  bool _matchesDate(Map<String, dynamic> row, String dateFilter) {
    if (dateFilter == 'Any') return true;
    final raw = row['due_at'];
    if (raw is! int) return false;
    final due = DateTime.fromMillisecondsSinceEpoch(raw);
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day);
    final date = DateTime(due.year, due.month, due.day);
    if (dateFilter == 'Today') return date == day;
    if (dateFilter == 'This Week') {
      final monday = day.subtract(Duration(days: day.weekday - 1));
      return !date.isBefore(monday) &&
          date.isBefore(monday.add(const Duration(days: 7)));
    }
    if (dateFilter == 'Overdue') return date.isBefore(day);
    return true;
  }

  // Service periods use actual saved Job/invoice/completion dates—not
  // list position or invoice number. Unknown dates stay visible only when
  // the Owner chooses All time; this prevents fabricated recent activity.
  bool _matchesServicePeriod(Map<String, dynamic> row, String period) {
    if (period == 'Any time') return true;
    final isDone = _statusName(row['status']) == 'Done';
    final completed = isDone
        ? ServiceTaskOrder.timestamp(row['completed_date'])
        : 0;
    final timestamp = completed > 0
        ? completed
        : ServiceTaskOrder.timestamp(
            row['invoice_date'] ??
                row['invoice_created_at'] ??
                row['job_created_at'] ??
                row['job_document_date'],
          );
    if (timestamp <= 0) return false;
    final event = DateTime.fromMillisecondsSinceEpoch(timestamp);
    final date = DateTime(event.year, event.month, event.day);
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day);
    final weekStart = day.subtract(Duration(days: day.weekday - 1));
    switch (period) {
      case 'This week':
        return !date.isBefore(weekStart) &&
            date.isBefore(weekStart.add(const Duration(days: 7)));
      case 'Last week':
        return !date.isBefore(weekStart.subtract(const Duration(days: 7))) &&
            date.isBefore(weekStart);
      case 'Last 7 days':
        return !date.isBefore(day.subtract(const Duration(days: 6))) &&
            !date.isAfter(day);
      case 'Last 30 days':
        return !date.isBefore(day.subtract(const Duration(days: 29))) &&
            !date.isAfter(day);
      case 'Last 90 days':
        return !date.isBefore(day.subtract(const Duration(days: 89))) &&
            !date.isAfter(day);
      default:
        return true;
    }
  }

  List<Map<String, dynamic>> _serviceRows({required bool sort}) {
    final filters = _serviceFilters;
    final q = filters.search.text.toLowerCase().trim();
    final rows = widget.serviceTasks.where((task) {
      if (widget.scopedJob != null && task['job_id'] != widget.scopedJob)
        return false;
      final desc =
          (task['custom_description'] ?? task['source_description'] ?? '')
              .toString()
              .toLowerCase();
      // Task-first Job work and rechecks both lack an invoice line. The
      // saved source kind distinguishes them; absence of an invoice alone
      // must not relabel ordinary Job work as a recheck.
      final sourceKind = task['source_kind']?.toString();
      final isInvoice =
          sourceKind == 'invoice' ||
          (sourceKind == null && task['document_id'] != null);
      if (filters.kind == 'Invoice Labor' && !isInvoice) return false;
      if (filters.kind == 'Rechecks' && sourceKind != 'recheck') return false;
      if (filters.job != 'All Jobs' && task['job_id']?.toString() != filters.job)
        return false;
      return task['source_missing'] != 1 &&
          _matchesStatus(task, filters.status) &&
          _matchesEmployee(task, filters.employee, general: false) &&
          _matchesServicePeriod(task, filters.servicePeriod) &&
          (q.isEmpty ||
              desc.contains(q) ||
              ['customer_name', 'vehicle_label', 'description'].any(
                (k) => task[k]?.toString().toLowerCase().contains(q) ?? false,
              ) ||
              (widget.allocationsByLine[task['line_id']] ?? []).any(
                (r) => widget
                    .employeeName(r['employee_id']?.toString())
                    .toLowerCase()
                    .contains(q),
              ) ||
              (task['job_number']?.toString().toLowerCase().contains(q) ??
                  false) ||
              widget
                  .employeeName(task['employee_id']?.toString())
                  .toLowerCase()
                  .contains(q));
    }).toList();
    if (!sort) return rows;
    final newest = filters.sort != 'Oldest First';
    rows.sort((a, b) {
      final jobOrder = ServiceTaskOrder.compareJobs(a, b, newest: newest);
      return jobOrder != 0
          ? jobOrder
          : ServiceTaskOrder.compareLines(a, b, newest: newest);
    });
    return rows;
  }

  List<Map<String, dynamic>> _generalRows({required bool sort}) {
    final filters = _generalFilters;
    final q = filters.search.text.toLowerCase().trim();
    final rows = widget.generalTasks.where((task) {
      if (widget.scopedJob != null && task['job_id'] != widget.scopedJob)
        return false;
      final description = task['description']?.toString().toLowerCase() ?? '';
      return (filters.job == 'All Jobs' || task['job_id'] == filters.job) &&
          _matchesStatus(task, filters.status) &&
          _matchesEmployee(task, filters.employee, general: true) &&
          (filters.category == 'All Categories' ||
              task['category']?.toString() == filters.category) &&
          _matchesDate(task, filters.date) &&
          (q.isEmpty ||
              description.contains(q) ||
              ['job_number', 'customer_name', 'vehicle_label'].any(
                (k) => task[k]?.toString().toLowerCase().contains(q) ?? false,
              ) ||
              widget
                  .employeeName(task['employee_id']?.toString())
                  .toLowerCase()
                  .contains(q));
    }).toList();
    if (!sort) return rows;
    rows.sort((a, b) {
      if (filters.sort == 'Due Date') {
        final left = a['due_at'] as int? ?? 9223372036854775807;
        final right = b['due_at'] as int? ?? 9223372036854775807;
        return left.compareTo(right);
      }
      final d = ((b['id'] as int?) ?? 0).compareTo((a['id'] as int?) ?? 0);
      return filters.sort == 'Oldest First' ? -d : d;
    });
    return rows;
  }

  List<String> get _employeeChoices => [
    'All Employees',
    for (final id in widget.employeeIds) _employeeLabel(id),
  ];

  String _employeeLabel(String id) {
    final name = widget.employeeName(id);
    final matching = widget.employeeIds.where(
      (candidate) => widget.employeeName(candidate) == name,
    );
    return matching.length == 1 ? name : '$name · $id';
  }

  String _employeeIdForName(String name) {
    if (name == 'All Employees') return '';
    for (final id in widget.employeeIds) {
      if (_employeeLabel(id) == name) return id;
    }
    return '';
  }

  Future<void> _filters() async {
    var employee = _currentFilters.employee;
    var status = _currentFilters.status, type = _currentFilters.kind, category = _currentFilters.category;
    var job = _currentFilters.job, date = _currentFilters.date, sort = _currentFilters.sort, period = _currentFilters.servicePeriod;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      builder: (sheet) => StatefulBuilder(
        builder: (context, refresh) {
          Widget dropdown(
            String name,
            String value,
            List<String> values,
            void Function(String) update,
          ) => Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: DropdownButtonFormField<String>(
              key: ValueKey('$name:$value'),
              initialValue: value,
              isExpanded: true,
              isDense: true,
              decoration: InputDecoration(
                labelText: name,
                isDense: true,
                filled: true,
                fillColor: const Color(0xFFF1F5F4),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide.none,
                ),
              ),
              items: [
                for (final choice in values)
                  DropdownMenuItem(
                    value: choice,
                    child: Text(
                      name == 'Job' && choice != 'All Jobs'
                          ? _jobLabel(choice)
                          : choice,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (v) {
                if (v != null) refresh(() => update(v));
              },
            ),
          );
          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                0,
                16,
                MediaQuery.viewInsetsOf(context).bottom + 8,
              ),
              child: DraggableScrollableSheet(
                expand: false,
                initialChildSize: .82,
                maxChildSize: .82,
                minChildSize: .50,
                snap: true,
                builder: (context, scrollController) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Task Filters',
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => refresh(() {
                            employee = '';
                            status = 'Active';
                            type = 'All Types';
                            category = 'All Categories';
                            job = 'All Jobs';
                            date = 'Any';
                            sort = 'Newest First';
                            period = 'Any time';
                          }),
                          child: const Text('Reset'),
                        ),
                        IconButton(
                          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.pop(sheet),
                        ),
                      ],
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        controller: scrollController,
                        physics: const ClampingScrollPhysics(),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            dropdown(
                              'Employee',
                              employee.isEmpty
                                  ? 'All Employees'
                                  : _employeeLabel(employee),
                              _employeeChoices,
                              (v) => employee = _employeeIdForName(v),
                            ),
                            if (!_general) ...[
                              if (widget.scopedJob == null)
                                dropdown('Job', job, [
                                  'All Jobs',
                                  for (final id
                                      in widget.serviceTasks
                                          .map(
                                            (t) =>
                                                t['job_id']?.toString() ?? '',
                                          )
                                          .where((e) => e.isNotEmpty)
                                          .toSet())
                                    id,
                                ], (v) => job = v),
                              dropdown('Task Type', type, [
                                'All Types',
                                'Invoice Labor',
                                'Rechecks',
                              ], (v) => type = v),
                              dropdown('Period', period, [
                                'Any time',
                                'This week',
                                'Last week',
                                'Last 7 days',
                                'Last 30 days',
                                'Last 90 days',
                              ], (v) => period = v),
                            ] else ...[
                              dropdown('Category', category, [
                                'All Categories',
                                'General',
                                'Cleaning',
                                'Inventory',
                                'Office',
                                'Maintenance',
                                'Yard',
                                'Errands',
                              ], (v) => category = v),
                              dropdown('Due Date', date, [
                                'Any',
                                'Today',
                                'This Week',
                                'Overdue',
                              ], (v) => date = v),
                            ],
                            dropdown('Status', status, [
                              'Active',
                              'Unpaid',
                              'Paid',
                              'All',
                              'Not Started',
                              'In Progress',
                              'Completed',
                            ], (v) => status = v),
                            dropdown(
                              'Sort By',
                              sort,
                              ['Newest First', 'Oldest First', 'Due Date']
                                  .where((s) => _general || s != 'Due Date')
                                  .toList(),
                              (v) => sort = v,
                            ),
                            if (widget.onRecoverHistory != null) ...[
                              const SizedBox(height: 8),
                              OutlinedButton.icon(
                                onPressed: () {
                                  Navigator.pop(context);
                                  widget.onRecoverHistory!();
                                },
                                icon: const Icon(Icons.history),
                                label: const Text(
                                  'Recover missing historical invoice tasks',
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: BriskersColors.jobs,
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(48),
                      ),
                      onPressed: () {
                        setState(() {
                          _currentFilters.employee = employee;
                          _currentFilters.status = status;
                          _currentFilters.kind = type;
                          _currentFilters.category = category;
                          _currentFilters.job = job;
                          _currentFilters.date = date;
                          _currentFilters.sort = sort;
                          _currentFilters.servicePeriod = period;
                        });
                        Navigator.pop(context);
                      },
                      child: const Text('Apply Filters'),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _flatList(List<Map<String, dynamic>> rows, bool general) => ListView(
    key: Key(general ? 'general-tasks-list' : 'service-tasks-list'),
    padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              'Tasks · ${rows.length} (${_currentFilters.status})',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
          ),
          if (widget.scopedJob == null)
            TextButton.icon(
              onPressed: general ? widget.onAddGeneral : widget.onAddService,
              icon: const Icon(Icons.add, size: 26),
              label: const Text(
                'New Task',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
              ),
              style: TextButton.styleFrom(
                foregroundColor: BriskersPageAccent.of(context) ?? const Color(0xFF00277F),
              ),
            ),
        ],
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          key: const Key('toggle-completed-tasks'),
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 28),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: () => setState(() {
            _currentFilters.status = _currentFilters.status == 'Completed' ? 'Active' : 'Completed';
          }),
          child: Text(_currentFilters.status == 'Completed'
              ? 'Show active tasks'
              : 'Show completed tasks'),
        ),
      ),
      const SizedBox(height: 4),
      if (rows.isEmpty)
        Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                general
                    ? 'No general tasks match these filters.'
                    : 'No service tasks match these filters. Your saved work may be completed, paid, or historical.',
              ),
              if ((general ? widget.generalTasks : widget.serviceTasks).isNotEmpty &&
                  _currentFilters.status != 'All')
                TextButton(
                  key: const Key('show-all-service-task-statuses'),
                  onPressed: () => setState(() => _currentFilters.status = 'All'),
                  child: const Text('Show all task statuses'),
                ),
            ],
          ),
        ),
      for (final task in rows)
        ApprovedTaskListCard(
          key: ValueKey(
            general ? 'general-task-${task['id']}' : task['line_id'],
          ),
          task: task,
          general: general,
          assignment: general
              ? widget.employeeName(task['employee_id']?.toString())
              : (widget.allocationsByLine[task['line_id']] ?? [])
                    .map(
                      (r) =>
                          '${widget.employeeName(r['employee_id']?.toString())} · ${((r['estimated_minutes'] as int? ?? 0) / 60).toStringAsFixed(1)} h',
                    )
                    .join(' · '),
          onTap: () => widget.onOpenTask?.call(task, general),
          onLongPress: () => _taskActions(task, general),
          onPriority: widget.onPriority == null
              ? null
              : (p) => widget.onPriority!(task, general, p),
        ),
    ],
  );

  String _jobLabel(String id) {
    final row = widget.serviceTasks.where((t) => t['job_id'] == id).firstOrNull;
    return row == null
        ? id
        : '${row['job_number'] ?? id} · ${row['customer_name'] ?? ''}';
  }

  Future<void> _taskActions(Map<String, dynamic> task, bool general) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.open_in_new),
              title: const Text('View task details'),
              onTap: () {
                Navigator.pop(sheet);
                widget.onOpenTask?.call(task, general);
              },
            ),
            if (task['job_id'] is String)
              ListTile(
                title: const Text('View Job'),
                onTap: () {
                  Navigator.pop(sheet);
                  widget.onOpenJob(task['job_id'] as String);
                },
              ),
            if (!general &&
                task['job_id'] is String &&
                widget.onAddRecheck != null)
              ListTile(
                title: const Text('Add Recheck'),
                onTap: () {
                  Navigator.pop(sheet);
                  widget.onAddRecheck!(task['job_id'] as String);
                },
              ),
            if ((general ? widget.onEditGeneral : widget.onEditService) != null)
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Edit Task'),
                onTap: () {
                  Navigator.pop(sheet);
                  (general ? widget.onEditGeneral : widget.onEditService)!(
                    task,
                  );
                },
              ),
            if (!general && widget.onEditService != null)
              ListTile(
                leading: const Icon(Icons.people_outline),
                title: const Text('Edit Assignment'),
                onTap: () {
                  Navigator.pop(sheet);
                  widget.onEditService!(task);
                },
              ),
            if (task['status'] != 'done' &&
                (general ||
                    (widget.onMarkDone != null &&
                        (widget.allocationsByLine[task['line_id']] ?? []).any(
                          (r) =>
                              r['state'] != 'Done' &&
                              r['archived_labor'] != 1 &&
                              r['source_active'] != 0 &&
                              r['assignment_conflict'] != 1 &&
                              (r['paid_minutes'] as int? ?? 0) == 0 &&
                              (r['estimated_minutes'] as int? ?? 0) > 0,
                        ))))
              ListTile(
                leading: const Icon(Icons.check_circle_outline),
                title: const Text('Mark Done'),
                onTap: () {
                  Navigator.pop(sheet);
                  if (general) {
                    widget.onGeneralStatus(task['id'] as int, 'done');
                  } else {
                    widget.onMarkDone!(task);
                  }
                },
              ),
          ],
        ),
      ),
    );
  }

  String? _highestPriority(List<Map<String, dynamic>> rows) {
    String? highest;
    for (final row in rows) {
      switch (row['priority']?.toString().trim().toLowerCase()) {
        case 'high':
          return 'High';
        case 'low':
          highest ??= 'Low';
        default:
          highest = 'Normal';
      }
    }
    return highest;
  }

  Widget _taskTab({
    required bool general,
    required List<Map<String, dynamic>> rows,
  }) {
    final selected = _general == general;
    final tab = general ? 'general' : 'service';
    final priority = _highestPriority(rows);
    final badgeColor = switch (priority) {
      'High' => BriskersColors.destructive,
      'Normal' => BriskersColors.invoices,
      _ => BriskersColors.secondaryText,
    };
    final radius = BorderRadius.circular(22);
    return Semantics(
      button: true,
      selected: selected,
      child: Ink(
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFD7F1EE) : null,
          border: selected ? Border.all(color: BriskersColors.jobs) : null,
          borderRadius: radius,
        ),
        child: InkWell(
          key: ValueKey('$tab-tasks-tab'),
          borderRadius: radius,
          onTap: () {
            FocusManager.instance.primaryFocus?.unfocus();
            if (!selected) setState(() => _general = general);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 28),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      general ? 'General Tasks' : 'Service Tasks',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: selected
                            ? const Color(0xFF00575A)
                            : BriskersColors.ownerDashboardLink,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Tooltip(
                    message: priority == null
                        ? 'No matching tasks'
                        : 'Highest priority: $priority',
                    triggerMode: TooltipTriggerMode.manual,
                    child: Container(
                      constraints: const BoxConstraints(
                        minWidth: 24,
                        minHeight: 24,
                      ),
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      decoration: ShapeDecoration(
                        color: badgeColor,
                        shape: const StadiumBorder(),
                      ),
                      child: Text(
                        '${rows.length}',
                        key: ValueKey('$tab-tasks-count'),
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final serviceRows = _serviceRows(sort: !_general);
    final generalRows = _generalRows(sort: _general);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: Column(
            children: [
              if (widget.scopedJob != null)
                Row(
                  children: [
                    Expanded(
                      child: TextButton.icon(
                        onPressed: widget.onAddService,
                        icon: const Icon(Icons.add),
                        label: const Text('Labor Task'),
                      ),
                    ),
                    Expanded(
                      child: TextButton.icon(
                        onPressed: widget.onAddGeneral,
                        icon: const Icon(Icons.add),
                        label: const Text('General Task'),
                      ),
                    ),
                  ],
                ),
              Material(
                color: const Color(0xFFE7EAF1),
                borderRadius: BorderRadius.circular(22),
                child: Row(
                  children: [
                    Expanded(child: _taskTab(general: false, rows: serviceRows)),
                    Expanded(child: _taskTab(general: true, rows: generalRows)),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _search,
                      onTapOutside: (_) =>
                          FocusManager.instance.primaryFocus?.unfocus(),
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: Colors.white,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        hintText: _general
                            ? 'Search general tasks, jobs, customers...'
                            : 'Search service tasks, jobs, customers...',
                        prefixIcon: const Icon(Icons.search, size: 21),
                        suffixIcon: _search.text.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.close, size: 19),
                                onPressed: _search.clear,
                              ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Material(
                      color: Colors.white,
                      elevation: 2,
                      shadowColor: const Color(0x33051D35),
                      borderRadius: BorderRadius.circular(12),
                      child: IconButton(
                        key: const Key('toggle-task-filters'),
                        onPressed: _filters,
                        tooltip: 'Task filters · ${_currentFilters.status}',
                        icon: Badge(
                          isLabelVisible:
                              _currentFilters.status != 'All' ||
                              _currentFilters.employee.isNotEmpty ||
                              _currentFilters.job != 'All Jobs',
                          backgroundColor: taskBlue,
                          child: const Icon(Icons.tune),
                        ),
                        color: taskNavy,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: ClipRect(child: _flatList(_general ? generalRows : serviceRows, _general)),
        ),
      ],
    );
  }
}
