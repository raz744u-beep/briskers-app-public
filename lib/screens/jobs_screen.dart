import '../core/work_status_colors.dart';
import '../widgets/owner_confirmation_dialog.dart';
import '../widgets/list_interaction_hint.dart';
import 'dart:async';

import 'package:flutter/material.dart' hide showDialog, showModalBottomSheet;
import 'payroll/job_completion_dialog.dart';

import '../core/briskers_colors.dart';
import '../core/briskers_i18n.dart';
import '../core/connection_mode.dart';
import '../core/job_status_style.dart';
import '../core/job_list_options.dart';
import '../core/module_modal_theme.dart';
import '../services/briskers_api.dart';
import '../services/employee_nickname_store.dart';
import '../services/job_sync_service.dart';
import '../services/job_task_summary.dart';
import '../services/owner_job_retirement_service.dart';
import '../services/job_summary_visibility.dart';
import '../services/document_index_sync_service.dart';
import '../services/local_document_repository.dart';
import '../services/local_job_repository.dart';
import '../services/local_job_access_history.dart';
import '../services/local_customer_repository.dart';
import '../services/offline_job_admin_service.dart';
import '../services/job_status_local_events.dart';
import '../widgets/job_compact_card.dart';
import 'jobs/job_detail_screen.dart';
import 'jobs/job_create_screen.dart';
import 'jobs/job_customer_picker_screen.dart';
import 'jobs/job_document_screen.dart';
import 'jobs/invoice_payment_navigation.dart';

class JobsScreen extends StatefulWidget {
  const JobsScreen({
    super.key,
    required this.businessId,
    required this.roleCode,
    this.refreshToken = 0,
    this.defaultToOpen = false,
    this.onJobsChanged,
    this.jobDetailBottomNavigationBar,
    this.repository,
    this.documentRepository,
    this.userId,
    this.visibilityFactory,
  });

  final String businessId;
  final String roleCode;
  final int refreshToken;
  final bool defaultToOpen;
  final VoidCallback? onJobsChanged;
  final Widget? jobDetailBottomNavigationBar;
  final LocalJobRepository? repository;
  final LocalDocumentRepository? documentRepository;
  final String? userId;
  final JobSummaryVisibility Function(
    String businessId,
    ValueChanged<Set<String>> onQuarantine,
  )?
  visibilityFactory;

  @override
  State<JobsScreen> createState() => _JobsScreenState();
}

class _JobsScreenState extends State<JobsScreen>
    with ModuleModalState<JobsScreen> {
  @override
  Color get modalAccent => BriskersColors.jobs;

  static const _api = BriskersApi();
  late final LocalJobRepository _localJobs =
      widget.repository ?? LocalJobRepository();
  final JobSyncService _jobSync = JobSyncService();
  final DocumentIndexSyncService _documentSync = DocumentIndexSyncService();
  late final LocalDocumentRepository _localDocuments =
      widget.documentRepository ?? LocalDocumentRepository();
  final OfflineJobAdminService _offlineJobAdmin = OfflineJobAdminService();
  Map<String,Map<String,int>> _allocationHours = {};
  Map<String,JobTaskProgress> _taskProgress = {};
  final _nicknameStore = EmployeeNicknameStore();

  List<Map<String, dynamic>>? _rows;
  final _ownerRepairsInFlight = <String>{};
  List<Map<String, dynamic>> _statuses = const [];
  String? _selectedStatus;
  static const _closedJobStatuses = {'completed', 'cancelled', 'closed'};

  JobListView get _listView =>
      _selectedStatus == '__open__' ? JobListView.active : JobListView.all;
  String? get _queryStatus =>
      _selectedStatus == closedJobsFilter ? closedJobsFilter : null;
  static const _pageSize = 30;
  int _visibleLimit = _pageSize;
  bool _restoredView = false;
  bool _loadingMore = false;
  bool _showingJobActions = false;
  String? get _userId => widget.userId ?? LocalJobAccessHistory.currentUserId;
  String get _storageId =>
      'jobs-view:${widget.businessId}:${_userId ?? "signed-out"}';
  String _text(String en, String es) =>
      BriskersLanguageController.instance.isSpanish ? es : en;

  void _rememberView() {
    PageStorage.maybeOf(context)?.writeState(
      context,
      JobListPreferences(
        status: _selectedStatus,
        search: _search.text,
        visibleLimit: _visibleLimit,
      ),
      identifier: _storageId,
    );
  }

  Future<void> _loadMore() async {
    if (_loadingMore) return;
    setState(() {
      _loadingMore = true;
      _visibleLimit += _pageSize;
    });
    _rememberView();
    // Re-read an expanded prefix instead of appending OFFSET pages: if a sync
    // changed ordering, a row cannot be duplicated or silently skipped.
    await _load(refreshRemote: false);
    if (mounted) setState(() => _loadingMore = false);
  }

  final TextEditingController _search = TextEditingController();
  Timer? _searchDebounce;
  StreamSubscription<String>? _retirementChanges;
  StreamSubscription<LocalJobStatusChanged>? _statusChanges;
  final Set<String> _pendingStatusIds = <String>{};
  late JobSummaryVisibility _jobVisibility;
  int _totalCount = 0;
  Map<String, int> _statusCounts = const {};
  List<Map<String, dynamic>> _documentMatches = const [];
  String? _error;
  String? _busyJobId;
  bool _onlineReady = false;
  bool _jobsRemoteRefreshRunning = false;
  DateTime? _lastDockLocalRefreshAt;
  bool _showingLocal = false;
  // Avoid cancelling the first authorized SQLite read on a repeated dock tap.
  ({String businessId, String? status, String query, JobListView view,
    int limit, String? userId})? _coldLocalReadScope;

  bool get _canManage =>
      widget.roleCode == 'owner' ||
      widget.roleCode == 'manager' ||
      widget.roleCode == 'office';

  // Serializes best-effort background replay so rapid consecutive local edits
  // cannot start overlapping flushes of the same pending outbox entries.
  bool _quickEditSyncRunning = false;
  bool _quickEditSyncRequested = false;

  void _scheduleQuickEditSync() {
    if (BriskersConnectionModeController.instance.forceOffline) return;
    _quickEditSyncRequested = true;
    if (_quickEditSyncRunning) return;
    _quickEditSyncRunning = true;
    final businessId = widget.businessId;
    unawaited(() async {
      try {
        while (_quickEditSyncRequested &&
            !BriskersConnectionModeController.instance.forceOffline) {
          _quickEditSyncRequested = false;
          try {
            await _offlineJobAdmin.flush(businessId);
          } catch (_) {
            // Leave the outbox entry pending for ordinary sync retry.
            return;
          }
        }
      } finally {
        _quickEditSyncRunning = false;
      }
    }());
  }


  @override
  void initState() {
    super.initState();
    _listenForQuarantine();
    _statusChanges = LocalJobStatusEvents.changes.listen((event) {
      if (!mounted || event.businessId != widget.businessId) return;
      // A status stored on this device must reflect immediately on the
      // retained Jobs screen, including changes made inside Job Detail.
      _applyLocalStatus(event);
      unawaited(_load(refreshRemote: false));
    });
    _retirementChanges = OwnerJobRetirementService.statusEvents.listen((
      businessId,
    ) {
      if (businessId == widget.businessId && mounted) {
        unawaited(_load(refreshRemote: false));
      }
    });
  }

  void _listenForQuarantine() {
    void onQuarantine(Set<String> jobIds) {
      if (!mounted) return;
      setState(() {
        if (_rows != null) {
          _rows = JobSummaryVisibility.withoutJobs(_rows!, jobIds);
        }
        _documentMatches = _withoutJobLabels(_documentMatches, jobIds);
        _totalCount = _rows?.length ?? 0;
        _statusCounts = const {};
        if (jobIds.contains(_busyJobId)) _busyJobId = null;
        _onlineReady = false;
        _showingLocal = _rows != null;
      });
      unawaited(_refreshQuarantineCounts());
    }

    _jobVisibility =
        widget.visibilityFactory?.call(widget.businessId, onQuarantine) ??
        JobSummaryVisibility(
          businessId: widget.businessId,
          onQuarantine: onQuarantine,
        );
  }

  // A document may remain independently readable after its Job is revoked.
  List<Map<String, dynamic>> _withoutJobLabels(
    List<Map<String, dynamic>> rows,
    Set<String> jobIds,
  ) => rows
      .map(
        (row) => jobIds.contains(row['job_id']?.toString())
            ? <String, dynamic>{...row, 'job_number': null, 'job_title': null}
            : row,
      )
      .toList();

  Future<void> _refreshQuarantineCounts() async {
    final visibility = _jobVisibility;
    final generation = visibility.epoch;
    try {
      final counts = await Future.wait<dynamic>([
        _localJobs.jobCount(
          widget.businessId,
          status: _queryStatus,
          search: _search.text.trim(),
          view: _listView,
        ),
        _localJobs.jobStatusCounts(widget.businessId, view: JobListView.all),
      ]);
      if (!mounted || !visibility.isCurrent(generation)) return;
      setState(() {
        _totalCount = counts[0] as int;
        _statusCounts = Map<String, int>.from(counts[1] as Map);
      });
    } catch (_) {
      // Keep already-pruned cards if the durable local counts cannot be read.
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _restoreView();
  }

  void _restoreView() {
    if (_restoredView) return;
    _restoredView = true;
    final saved = PageStorage.maybeOf(context)
        ?.readState(context, identifier: _storageId);
    if (widget.defaultToOpen) {
      _selectedStatus = '__open__';
    } else if (saved is JobListPreferences) {
      _selectedStatus = switch (saved.status) {
        '__open__' || 'paid_still_open' => '__open__',
        closedJobsFilter || 'completed' || 'cancelled' || 'closed' => closedJobsFilter,
        _ => null,
      };
      _search.text = saved.search;
      _visibleLimit = saved.visibleLimit;
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _jobVisibility.dispose();
    _retirementChanges?.cancel();
    _statusChanges?.cancel();
    _searchDebounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant JobsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.businessId != widget.businessId ||
        oldWidget.userId != widget.userId) {
      _jobVisibility.dispose();
      _searchDebounce?.cancel();
      _search.clear();
      _rows = null;
      _allocationHours = {};
      _taskProgress = {};
      _coldLocalReadScope = null;
      _documentMatches = const [];
      _statuses = const [];
      _statusCounts = const {};
      _totalCount = 0;
      _busyJobId = null;
      _onlineReady = false;
      _showingLocal = false;
      _loadingMore = false;
      _selectedStatus = null;
      _visibleLimit = _pageSize;
      _restoredView = false;
      _listenForQuarantine();
      _restoreView();
    } else if (oldWidget.refreshToken != widget.refreshToken) {
      if (widget.defaultToOpen) {
        _selectedStatus = '__open__';
        _search.clear();
        _visibleLimit = _pageSize;
        _rememberView();
      }
      // Jobs is retained between tab visits. Requery only occasionally, not
      // on every fast dock switch while background sync is using SQLite.
      final now = DateTime.now();
      final recent = _lastDockLocalRefreshAt != null &&
          now.difference(_lastDockLocalRefreshAt!) <
              const Duration(seconds: 20);
      final requestedScope = (
        businessId: widget.businessId,
        status: _queryStatus,
        query: _search.text.trim(),
        view: _listView,
        limit: _visibleLimit,
        userId: _userId,
      );
      if (_rows == null && _coldLocalReadScope == requestedScope) {
        // Preserve the existing protected read's visibility generation.
        return;
      }
      if (_rows == null || !recent) {
        _lastDockLocalRefreshAt = now;
        unawaited(_load(refreshRemote: false));
      }
    }
  }

  Future<void> _createNewJob() async {
    if (!_canManage) return;
    final selected = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder: (_) => JobCustomerPickerScreen(businessId: widget.businessId),
      ),
    );
    if (selected == null || !mounted) return;
    try {
      final id = selected['id']?.toString() ?? '';
      if (id.isEmpty) return;
      final localDetail = await LocalCustomerRepository().customerDetail(
        widget.businessId,
        id,
      );
      final detail =
          localDetail ?? await _api.customerDetail(widget.businessId, id);
      if (!mounted) return;
      final created = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => JobCreateScreen(
            businessId: widget.businessId,
            customerId: id,
            customerName: selected['display_name']?.toString() ?? 'Customer',
            roleCode: widget.roleCode,
            vehicles: List<dynamic>.from(detail['vehicles'] ?? const []),
            bottomNavigationBar: widget.jobDetailBottomNavigationBar,
          ),
        ),
      );
      if (created == true && mounted) {
        await _load();
        widget.onJobsChanged?.call();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to prepare new job: $error')),
        );
      }
    }
  }

  Future<void> _repairSavedOwnerStatuses(String businessId) async {
    if (!mounted || widget.roleCode != 'owner' ||
        businessId != widget.businessId || !_ownerRepairsInFlight.add(businessId)) {
      return;
    }
    try {
      // Committed changes also flow through the normal saved-status listener.
      await _localJobs.reconcileNov12OwnerCompletion(businessId, isOwner: true);
    } catch (_) {
      // A repair can retry on a later visit without blocking saved Jobs.
    } finally {
      _ownerRepairsInFlight.remove(businessId);
    }
  }

  Future<void> _load({bool refreshRemote = true}) async {
    final visibility = _jobVisibility;
    final generation = visibility.beginLoad();
    final businessId = widget.businessId;
    final query = _search.text.trim();
    final view = _listView;
    final status = _queryStatus;
    final limit = _visibleLimit;
    final userId = _userId;
    var localAvailable = false;
    final mode = BriskersConnectionModeController.instance;

    Future<void> readSavedJobs({required bool online}) async {
      // Job rows contain the vehicle and description together. Give their
      // SQLite read priority over counts/statuses/document search, which
      // previously queued several other queries first on the same database.
      final rows = await _localJobs.listJobs(
        businessId,
        status: status,
        search: query,
        view: view,
        sort: JobListSort.creation,
        userId: userId,
        limit: limit,
      );
      if (!mounted || !visibility.isCurrent(generation)) return;
      final visibleRows = await visibility.filter(rows);
      if (!mounted || !visibility.isCurrent(generation)) return;
      localAvailable = true;
      setState(() {
        _rows = visibleRows;
        _showingLocal = !online;
        _onlineReady = online;
        _error = null;
      });
      unawaited(() async {
        try {
          final ids = visibleRows.map((row) => row['id']).whereType<String>().toList();
          final progress = await _localJobs.taskProgress(businessId, ids);
          if (mounted && visibility.isCurrent(generation)) setState(() => _taskProgress = progress);
        } catch (_) {
          if (mounted && visibility.isCurrent(generation)) setState(() => _taskProgress = {});
        }
      }());
      if (_canManage) {
        unawaited(() async {
          Map<String,Map<String,int>> hours;
          try {
            final ids = visibleRows.map((row)=>row['id']).whereType<String>().toList();
            final saved = await _localJobs.allocationHours(businessId, ids);
            hours = {for(final id in ids) id:saved[id] ?? {}};
          } catch (_) {
            hours = {};
          }
          if(mounted && visibility.isCurrent(generation)) setState(()=>_allocationHours=hours);
        }());
      }
      // First paint remains independent of preferences and nickname lookup.
      unawaited(() async {
        final aliases = await _nicknameStore.all(businessId);
        if (aliases.isEmpty || !mounted || !visibility.isCurrent(generation)) {
          return;
        }
        setState(() {
          _rows = [
            for (final row in _rows ?? const <Map<String, dynamic>>[])
              {
                ...row,
                if (aliases[row['assigned_employee_id']?.toString()] != null)
                  'assigned_employee_nickname':
                      aliases[row['assigned_employee_id']?.toString()],
              },
          ];
        });
      }());
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !visibility.isCurrent(generation)) return;
        if (refreshRemote) unawaited(_repairSavedOwnerStatuses(businessId));
        // Defer metadata until the painted Job cards are visible. SQLite uses
        // a shared executor, so starting heavy counts first can add seconds of
        // head-of-line blocking to vehicle/description first paint.
        final metadata = Future.wait<dynamic>([
          _localJobs.jobStatuses(businessId),
          _localJobs.jobCount(
            businessId, status: status, search: query, view: view,
          ),
          _localJobs.jobStatusCounts(businessId, view: JobListView.all),
          query.isEmpty
              ? Future.value(<Map<String, dynamic>>[])
              : _localDocuments.search(businessId, query, limit: 30),
        ]).then<void>((results) async {
          if (!mounted || !visibility.isCurrent(generation)) return;
          final blocked = await visibility.blockedJobIds();
          if (!mounted || !visibility.isCurrent(generation)) return;
          setState(() {
            _statuses = List<Map<String, dynamic>>.from(results[0] as List);
            _totalCount = results[1] as int;
            _statusCounts = Map<String, int>.from(results[2] as Map);
            _documentMatches = _withoutJobLabels(
              List<Map<String, dynamic>>.from(results[3] as List), blocked,
            );
          });
        }).catchError((Object _) {
          // A stale/failed count may not hide already-rendered job cards.
        });
        unawaited(metadata);

      });
    }

    if (!mode.forceOnline || !refreshRemote) {
      final coldScope = (
        businessId: businessId, status: status, query: query,
        view: view, limit: limit, userId: userId,
      );
      if (_rows == null) _coldLocalReadScope = coldScope;
      try {
        await readSavedJobs(online: !refreshRemote && _onlineReady);
      } catch (error) {
        if (mounted && visibility.isCurrent(generation)) {
          // A failed local read must not erase job cards already painted from
          // the device. The next entry can retry SQLite without data loss.
          setState(() {
            _rows ??= const [];
            _showingLocal = _rows!.isNotEmpty;
            _error = _rows!.isEmpty ? error.toString() : null;
          });
        }
      } finally {
        if (_coldLocalReadScope == coldScope) _coldLocalReadScope = null;
      }
    }
    if (!mounted || !visibility.isCurrent(generation)) return;
    if (mode.forceOffline || !refreshRemote) return;

    // Let the just-updated local cards reach the display before starting
    // another sync pull and its SQLite writes. Remote data stays best effort.
    if (localAvailable) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !visibility.isCurrent(generation)) return;
    }

    // Do not hold the Jobs list/navigation on remote statuses or replay.
    // Retain the already-painted local rows during a failed background pull.
    if (_jobsRemoteRefreshRunning) return;
    _jobsRemoteRefreshRunning = true;
    unawaited(() async {
      try {
        final onlineStatuses = await _api.jobStatuses(businessId);
        if (!mounted || !visibility.isCurrent(generation)) return;
        await _localJobs.replaceJobStatuses(businessId, onlineStatuses);
        if (_canManage) {
          unawaited(_offlineJobAdmin.refreshEmployees(businessId)
              .then((_) {}, onError: (Object _) {}));
          try {
            await _offlineJobAdmin.flush(businessId);
          } catch (_) {
            // Durable pending work retries later.
          }
        }
        if (!mounted || !visibility.isCurrent(generation)) return;
        await _jobSync.pull(businessId);
        unawaited(_documentSync.refreshBestEffort(businessId));
        if (!mounted || !visibility.isCurrent(generation)) return;
        await readSavedJobs(online: true);
      } catch (error) {
        if (!mounted || !visibility.isCurrent(generation)) return;
        setState(() {
          _onlineReady = false;
          _showingLocal = localAvailable && !mode.forceOnline;
          if (_showingLocal || (_rows?.isNotEmpty ?? false)) {
            _showingLocal = true;
            _error = null;
          } else {
            _rows ??= const [];
            _error = error.toString();
          }
        });
      } finally {
        _jobsRemoteRefreshRunning = false;
      }
    }());
  }

  void _searchChanged() {
    _searchDebounce?.cancel();
    _visibleLimit = _pageSize;
    _rememberView();
    _jobVisibility.beginLoad();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _load(refreshRemote: false);
    });
  }

  Future<void> _openDocument(Map<String, dynamic> document) async {
    final id = document['id']?.toString() ?? '';
    if (id.isEmpty) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => JobDocumentScreen(
          businessId: widget.businessId,
          documentId: id,
          initialDocumentSummary: Map<String, dynamic>.from(document),
          roleCode: widget.roleCode,
          isOwner: widget.roleCode == 'owner',
          canManageExpenses: <String>{
            'owner',
            'manager',
            'office',
          }.contains(widget.roleCode),
        ),
      ),
    );
    if (mounted) unawaited(_load());
    widget.onJobsChanged?.call();
  }

  Future<void> _openJob(
    Map<String, dynamic> job, {
    String? initialAction,
  }) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => JobDetailScreen(
          businessId: widget.businessId,
          jobId: job['id'].toString(),
          roleCode: widget.roleCode,
          initialJobSummary: Map<String, dynamic>.from(job),
          initialAction: initialAction,
          bottomNavigationBar: widget.jobDetailBottomNavigationBar,
        ),
      ),
    );
    if (mounted) unawaited(_load());
    widget.onJobsChanged?.call();
  }

  void _applyLocalStatus(LocalJobStatusChanged event) {
    final current = _rows;
    if (!mounted || current == null ||
        event.businessId != widget.businessId) {
      return;
    }
    final index = current.indexWhere(
      (row) => row['id']?.toString() == event.jobId,
    );
    if (index < 0) {
      return; // Never resurrect hidden or retired Jobs.
    }
    final prior = current[index];
    final oldCode = prior['status']?.toString() ?? '';
    final newCode = event.code.toLowerCase();
    final finished = _closedJobStatuses.contains(newCode);
    final matchesCurrentFilter = switch (_selectedStatus) {
      '__open__' => !finished,
      closedJobsFilter => finished,
      _ => true,
    };
    setState(() {
      final updated = List<Map<String, dynamic>>.from(current);
      if (matchesCurrentFilter) {
        updated[index] = <String, dynamic>{
          ...prior,
          'status': event.code,
          'status_name': event.name,
          'status_color': event.colorHex,
          'status_icon': event.iconKey,
          if (newCode == 'completed' && oldCode != 'completed')
            'completed_at': DateTime.now().toUtc().toIso8601String(),
          if (!finished && const {'completed', 'cancelled', 'closed'}
              .contains(oldCode)) 'completed_at': null,
        };
      } else {
        updated.removeAt(index);
        if (_totalCount > 0) {
          _totalCount--;
        }
      }
      _rows = updated;
      if (oldCode != event.code) {
        final previous = (_statusCounts[oldCode] ?? 0);
        _statusCounts = {
          ..._statusCounts,
          if (previous > 0) oldCode: previous - 1,
          event.code: (_statusCounts[event.code] ?? 0) + 1,
        };
      }
    });
  }

  Future<void> _changeStatus(
    Map<String, dynamic> job,
    String statusCode,
  ) async {
    if (!_canManage || _pendingStatusIds.contains(job['id']?.toString()) ||
        statusCode == job['status']?.toString()) {
      return;
    }

    Map<String, dynamic>? selectedStatus;
    for (final status in ownerJobStatuses(_statuses)) {
      if (status['code']?.toString() == statusCode) {
        selectedStatus = status;
        break;
      }
    }
    if (selectedStatus == null) return;

    final jobId = job['id'].toString();
    final optimistic = LocalJobStatusChanged(
      businessId: widget.businessId,
      jobId: jobId,
      code: statusCode,
      name: selectedStatus['name']?.toString() ?? statusCode,
      colorHex: selectedStatus['color_hex']?.toString(),
      iconKey: selectedStatus['icon_key']?.toString(),
    );
    _pendingStatusIds.add(jobId);
    try {
      Future<void> saveStatus() => _offlineJobAdmin.queueStatus(
        widget.businessId,
        jobId,
        code: statusCode,
        name: optimistic.name,
        colorHex: optimistic.colorHex,
        iconKey: optimistic.iconKey,
      );
      if (const {'completed', 'closed'}.contains(statusCode)) {
        final complete = await reviewJobCompletion(
          context, business: widget.businessId, job: jobId,
          isOwner: widget.roleCode == 'owner',
        );
        if (complete == null || !mounted) return;
        await complete(saveStatus);
        _applyLocalStatus(optimistic);
      } else {
        _applyLocalStatus(optimistic);
        await saveStatus();
      }
      _scheduleQuickEditSync();
      widget.onJobsChanged?.call();
    } catch (error) {
      if (mounted) {
        // A failed local transaction must not masquerade as completion.
        unawaited(_load(refreshRemote: false));
        setState(() => _error = error.toString());
      }
    } finally {
      _pendingStatusIds.remove(jobId);
      // Restore the action chevron immediately after the queued write.
      if (mounted) {
        setState(() {});
      }
    }
  }

  List<Map<String, dynamic>> get _visibleRows =>
      _rows ?? const <Map<String, dynamic>>[];

  Iterable<Widget> _jobCards(List<Map<String, dynamic>> rows) =>
      rows.map(_jobCard);

  Widget _menuCount(int count, {bool alwaysShow = false}) {
    if (count <= 0 && !alwaysShow) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(left: 14),
      child: Text(
        '$count',
        style: const TextStyle(
          fontWeight: FontWeight.w800,
          color: Color(0xFF405064),
        ),
      ),
    );
  }

  List<Map<String, dynamic>> _availableStatusesFor(Map<String, dynamic> job) =>
      ownerJobStatuses(_statuses);

  Widget _statusControl(Map<String, dynamic> job) {
    final color = approvedJobListStatusColor(job);
    final label = jobStatusLabel(
      job['status']?.toString(),
      job['status_name']?.toString() ?? 'Status',
    );
    final busy = _busyJobId == job['id']?.toString() ||
        _pendingStatusIds.contains(job['id']?.toString());

    final child = ApprovedListStatusBadge(label:label,color:color,icon:switch(job['status']?.toString()) {
      'in_progress'=>Icons.sync,
      'open'=>Icons.work_outline,
      'completed' || 'closed'=>Icons.check,
      'awaiting_parts' || 'waiting_parts'=>Icons.inventory_2_outlined,
      'awaiting_payment'=>Icons.credit_card,
      _=>jobStatusIcon(job['status_icon']?.toString()),
    });

    if (!_canManage || busy) return child;

    return PopupMenuButton<String>(
      tooltip: tr('changeStatus'),
      padding: EdgeInsets.zero,
      onSelected: (value) => _changeStatus(job, value),
      itemBuilder: (context) => _availableStatusesFor(job).map((status) {
        final itemColor = colorFromHex(status['color_hex']?.toString());
        return PopupMenuItem<String>(
          value: status['code']?.toString(),
          child: Row(
            children: [
              Icon(
                jobStatusIcon(status['icon_key']?.toString()),
                color: itemColor,
              ),
              const SizedBox(width: 10),
              Text(
                jobStatusLabel(
                  status['code']?.toString(),
                  status['name']?.toString() ?? '',
                ),
              ),
            ],
          ),
        );
      }).toList(),
      child: child,
    );
  }

  Future<void> _showJobActions(Map<String, dynamic> job) async {
    if (_showingJobActions) return;
    _showingJobActions = true;
    try {
      final owner = widget.roleCode == 'owner';
      var selected = false;
      void choose(BuildContext sheetContext, String action) {
        if (selected) return;
        selected = true;
        Navigator.pop(sheetContext, action);
      }

      final action = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (sheetContext) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const _ActionSectionLabel('Job'),
              ListTile(
                leading: const Icon(Icons.folder_open_outlined),
                title: const Text('Open Job'),
                onTap: () => choose(sheetContext, 'open'),
              ),
              if (_canManage)
                ListTile(
                  leading: const Icon(Icons.edit_outlined),
                  title: const Text('Edit Job'),
                  onTap: () => choose(sheetContext, 'edit'),
                ),
              if (_canManage) ...[
                const Divider(height: 1),
                const _ActionSectionLabel('Repair and documents'),
                ListTile(
                  leading: const Icon(Icons.camera_alt_outlined),
                  title: const Text('Add Pre-inspection'),
                  onTap: () => choose(sheetContext, 'inspection'),
                ),
                ListTile(
                  leading: const Icon(Icons.notes_outlined),
                  title: const Text('Add Customer Complaint'),
                  onTap: () => choose(sheetContext, 'complaint'),
                ),
                ListTile(
                  leading: const Icon(Icons.add_circle_outline),
                  title: const Text('Add Finding'),
                  onTap: () => choose(sheetContext, 'finding'),
                ),
                ListTile(
                  leading: const Icon(Icons.request_quote_outlined, color: Colors.deepPurple),
                  title: const Text('Add Estimate'),
                  onTap: () => choose(sheetContext, 'estimate'),
                ),
                ListTile(
                  leading: const Icon(Icons.receipt_long_outlined, color: BriskersColors.invoices),
                  title: const Text('Add Invoice'),
                  onTap: () => choose(sheetContext, 'invoice'),
                ),
                const Divider(height: 1),
                const _ActionSectionLabel('Payment and expenses'),
                ListTile(
                  leading: const Icon(Icons.payments_outlined, color: Colors.green),
                  title: const Text('Add Payment'),
                  onTap: () => choose(sheetContext, 'payment'),
                ),
                ListTile(
                  leading: const Icon(Icons.add_card_outlined,
                      color: BriskersColors.expenses),
                  title: const Text('Add Expense'),
                  onTap: () => choose(sheetContext, 'expense'),
                ),
              ],
              if (owner) ...[
                const Divider(height: 1),
                const _ActionSectionLabel('Delete'),
                ListTile(
                  leading: const Icon(Icons.delete_outline, color: Colors.red),
                  title: const Text(
                    'Delete Job',
                    style: TextStyle(color: Colors.red),
                  ),
                  onTap: () => choose(sheetContext, 'delete'),
                ),
              ],
            ],
          ),
        ),
      );
      if (!mounted || action == null) return;
      if (action == 'payment') {
        final opened = await openJobInvoicePayment(
          context,
          businessId: widget.businessId,
          jobId: job['id'].toString(),
          roleCode: widget.roleCode,
        );
        if (opened && mounted) {
          unawaited(_load());
          widget.onJobsChanged?.call();
        }
        return;
      }
      await _openJob(job, initialAction: action == 'open' ? null : action);
    } finally {
      _showingJobActions = false;
    }
  }

  final Set<String> _taskActionJobs = {};

  Widget? _jobTaskAction(Map<String, dynamic> job) {
    if (widget.roleCode != 'owner') return null;
    final id = job['id'].toString();
    final progress = _taskProgress[id];
    if (progress == null || progress.total == 0) return null;
    final done = progress.done == progress.total;
    final starting = progress.started == 0;
    final label = done ? 'Done' : starting ? 'Start' : 'Finish';
    final color = done ? WorkStatusColors.done : WorkStatusColors.progress;
    final icon = done || !starting ? Icons.check : Icons.play_arrow;
    if (done) {
      return Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, color: color, size: 18),
        const SizedBox(width: 4),
        Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w700)),
      ]);
    }
    return FilledButton.icon(
      key: ValueKey('job-task-action-$id'),
      onPressed: _taskActionJobs.contains(id)
          ? null : () => _changeAllJobTasks(job, starting: starting),
      style: FilledButton.styleFrom(
        backgroundColor: color,
        foregroundColor: Colors.white,
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        visualDensity: VisualDensity.compact,
      ),
      icon: Icon(icon, size: 18),
      label: Text(label),
    );
  }

  Future<void> _changeAllJobTasks(Map<String, dynamic> job, {
    required bool starting,
  }) async {
    final id = job['id'].toString();
    if (widget.roleCode != 'owner' || !_taskActionJobs.add(id)) return;
    final user = _userId;
    final business = widget.businessId;
    void assertOwner() {
      if (!mounted || widget.roleCode != 'owner' ||
          widget.businessId != business || _userId != user) {
        throw StateError('Sign in as Owner to edit these tasks.');
      }
    }
    setState(() {});
    try {
      final service = _localJobs.taskActions(business, assertOwner: assertOwner);
      final plan = await service.plan(id, DateTime.now(), starting: starting);
      if (!mounted) return;
      assertOwner();
      if (plan.count == 0) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          starting
              ? 'No tasks are ready to start. Review this job’s tasks.'
              : 'No tasks are ready to finish. Review assignments, hours, and scheduled reminders.',
        )));
        return;
      }
      final action = starting ? 'Start' : 'Finish';
      final number = job['job_number']?.toString() ?? id;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (_) => OwnerConfirmationDialog(
          title: '$action all tasks?',
          confirm: '$action All',
          sections: [
            Text('$action all ${plan.count} eligible unfinished '
                '${plan.count == 1 ? 'task' : 'tasks'} in Job $number?'),
            const SizedBox(height: 8),
            const Text('Future reminders stay scheduled. '
                'Tasks needing assignment or hours can be reviewed in the job.'),
          ],
        ),
      );
      if (confirmed != true) return;
      assertOwner();
      final count = starting
          ? await service.start(plan, DateTime.now())
          : await service.complete(plan, DateTime.now());
      if (!mounted) return;
      final progress = await _localJobs.taskProgress(business, [id]);
      if (!mounted) return;
      setState(() => _taskProgress.addAll(progress));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
        '$count ${count == 1 ? 'task' : 'tasks'} ${starting ? 'started' : 'finished'}.',
      )));
      widget.onJobsChanged?.call();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.toString())),
        );
      }
    } finally {
      _taskActionJobs.remove(id);
      if (mounted) setState(() {});
    }
  }

  Widget _jobCard(Map<String, dynamic> job) => JobCompactCard(
    job: job,
    approvedListDesign: true,
    taskProgress: _taskProgress[job['id']],
    taskAction: _jobTaskAction(job),
    statusControl: _statusControl(job),
    onOpen: () => _openJob(job),
    onOpenInvoice: job['invoice_id'] == null ? null : () async {
      await Navigator.push<void>(context, MaterialPageRoute(
        builder: (_) => JobDocumentScreen(
          businessId: widget.businessId,
          documentId: job['invoice_id'].toString(),
          isOwner: widget.roleCode == 'owner',
          roleCode: widget.roleCode,
        ),
      ));
      if (mounted) unawaited(_load());
    },
    onLongPress: () => _showJobActions(job),
    mechanicMinutes: _canManage ? _allocationHours[job['id']] : null,
    canOpen: _busyJobId != job['id']?.toString(),
  );

  @override
  Widget build(BuildContext context) {
    final accent = BriskersPageAccent.of(context) ?? BriskersColors.jobs;
    final visible = _visibleRows;

    return Stack(
      children: [
        Column(
          children: [
        Material(
          color: Theme.of(context).scaffoldBackgroundColor,
          elevation: 1,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
            child: Column(
              children: [
                Row(
                  children: [
                    Text(
                      tr('jobs'),
                      style: Theme.of(context).textTheme.headlineSmall
                          ?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: accent,
                          ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      fit: FlexFit.loose,
                      child: PopupMenuButton<String>(
                        tooltip: tr('filterJobs'),
                        onSelected: (value) {
                          setState(() {
                            _selectedStatus = value == '__all__' ? null : value;
                            _visibleLimit = _pageSize;
                          });
                          _rememberView();
                          _load(refreshRemote: false);
                        },
                        itemBuilder: (_) {
                          final total = _statusCounts.values.fold(0, (a, b) => a + b);
                          final closed = _statusCounts.entries
                              .where((entry) => _closedJobStatuses.contains(entry.key.toLowerCase()))
                              .fold(0, (count, entry) => count + entry.value);
                          return [
                            for (final (value, label, icon, count) in [
                              ('__all__', tr('all'), Icons.all_inclusive, total),
                              ('__open__', _text('Open', 'Abiertos'), Icons.work_outline, total - closed),
                              (closedJobsFilter, _text('Closed', 'Cerrados'), Icons.lock_outline, closed),
                            ])
                              PopupMenuItem<String>(
                                value: value,
                                child: Row(children: [
                                  Icon(icon),
                                  const SizedBox(width: 10),
                                  Expanded(child: Text(label)),
                                  _menuCount(count, alwaysShow: true),
                                ]),
                              ),
                          ];
                        },
                        child: Builder(
                          builder: (context) {
                            final color = accent;
                            final label = switch (_selectedStatus) {
                              '__open__' => _text('Open', 'Abiertos'),
                              closedJobsFilter => _text('Closed', 'Cerrados'),
                              _ => tr('all'),
                            };

                            return Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: color.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: color.withValues(alpha: 0.45),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: color,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 3),
                                  Icon(
                                    Icons.chevron_right,
                                    size: 18,
                                    color: color,
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                    const Spacer(),
                    if (_rows != null)
                      Text(
                        '${tr('total')} $_totalCount',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              color: accent,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: SearchBar(
                        controller: _search,
                        hintText: _text(
                          'Search job, customer, vehicle or invoice #',
                          'Buscar trabajo, cliente, vehículo o factura',
                        ),
                        leading: const Icon(Icons.search),
                        trailing: [
                          if (_search.text.isNotEmpty)
                            IconButton(
                              tooltip: _text('Clear', 'Borrar'),
                              onPressed: () {
                                _searchDebounce?.cancel();
                                _search.clear();
                                setState(() {
                                  _visibleLimit = _pageSize;
                                });
                                _rememberView();
                                _load(refreshRemote: false);
                              },
                              icon: const Icon(Icons.close),
                            ),
                        ],
                        onChanged: (_) {
                          setState(() {});
                          _searchChanged();
                        },
                      ),
                    ),

                  ],
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _load(),
            child: ListView(
              key: PageStorageKey('jobs-list:$_storageId'),
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 100),
              children: [
                const ListInteractionHint(),
                // No redundant offline/refresh-failure banner here. Briskers'
                // global connection header shows actual mode, last sync and
                // pending/error status. Cached Jobs remain fully usable in
                // Auto or Force Offline without an extra page-width warning.
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                const SizedBox(height: 6),
                if (_search.text.trim().isNotEmpty &&
                    _documentMatches.isNotEmpty) ...[
                  Text(
                    'Invoices & estimates',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: BriskersColors.invoices,
                    ),
                  ),
                  const SizedBox(height: 6),
                  ..._documentMatches.map(
                    (document) => Card(
                      child: ListTile(
                        onTap: () => _openDocument(document),
                        leading: Icon(
                          document['kind'] == 'estimate'
                              ? Icons.request_quote_outlined
                              : Icons.receipt_long_outlined,
                          color: BriskersColors.invoices,
                        ),
                        title: Text(
                          '${document['kind'] == 'estimate' ? 'Estimate' : 'Invoice'} #${document['document_number'] ?? ''}',
                        ),
                        subtitle: Text(
                          [
                                document['customer_name'],
                                if ((document['job_number']?.toString() ?? '')
                                    .isNotEmpty)
                                  'Job #${document['job_number']}',
                                document['vehicle'],
                              ]
                              .where(
                                (value) =>
                                    value != null &&
                                    value.toString().isNotEmpty,
                              )
                              .join(' • '),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                if (_rows == null)
                  const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: CircularProgressIndicator(),
                    ),
                  )
                else if (visible.isEmpty)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Text(
                        _text(
                          'No jobs match this view and filters.',
                          'No hay trabajos para esta vista y filtros.',
                        ),
                      ),
                    ),
                  )
                else
                  ..._jobCards(visible),
                if (_rows != null && _rows!.length < _totalCount)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: OutlinedButton(
                      key: const ValueKey('load-more-jobs'),
                      onPressed: _loadingMore ? null : _loadMore,
                      child: Text(
                        _loadingMore
                            ? _text('Loading…', 'Cargando…')
                            : _text(
                                'Load more (${_rows!.length} of $_totalCount)',
                                'Cargar más (${_rows!.length} de $_totalCount)',
                              ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
        ),
        if (_canManage && MediaQuery.viewInsetsOf(context).bottom == 0)
          Positioned(
            right: 16,
            bottom: 16,
            child: FloatingActionButton.extended(
              heroTag: 'jobs_screen-quick-create',
              tooltip: 'New Job',
              onPressed: _createNewJob,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              backgroundColor: accent,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add),
              label: const Text('New',
                  style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ),
      ],
    );
  }
}

class _ActionSectionLabel extends StatelessWidget {
  const _ActionSectionLabel(this.label);
  final String label;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
    child: Align(alignment: Alignment.centerLeft,
      child: Text(label.toUpperCase(),
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          letterSpacing: 0.8, fontWeight: FontWeight.w700))),
  );
}
