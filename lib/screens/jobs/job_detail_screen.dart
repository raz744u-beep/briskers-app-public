import '../../core/formatters.dart';
import '../../widgets/customer_identity_marker.dart';
import '../../services/local_customer_navigation_identity.dart';
import '../../services/job_status_local_events.dart';
import '../../services/local_job_identity.dart';
import '../../services/local_recent_records.dart';
import '../../widgets/recent_record_view.dart';
import '../../services/offline_invoice_finalization.dart';
import '../../services/local_invoice_closure.dart';
import '../../services/local_job_core_projection.dart';
import '../../services/job_task_summary.dart';
import '../../services/completed_task_history.dart';
import '../../widgets/customer_service_visit_card.dart';
import '../payroll/mechanic_labor_screen.dart';
import '../payroll/owner_payroll_screen.dart';
import '../payroll/job_tasks_access.dart';
import '../../services/owner_job_retirement_service.dart';
import 'owner_local_delete_action.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart' hide showDialog, showModalBottomSheet;
import '../payroll/job_completion_dialog.dart';
import 'package:intl/intl.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:image_picker/image_picker.dart';

import '../../core/briskers_colors.dart';
import '../../core/module_modal_theme.dart';
import '../../core/connection_mode.dart';
import '../../core/briskers_i18n.dart';
import '../../core/employee_role_style.dart';
import '../../core/job_status_style.dart';
import '../../services/briskers_api.dart';
import '../../services/job_sync_service.dart';
import '../../services/local_job_quarantine.dart';
import '../../services/local_job_retirement.dart';
import '../../local/local_database_provider.dart';
import 'job_quarantine_view_guard.dart';
import '../../core/supabase_config.dart';
import '../../services/local_attachment_cache.dart';
import '../../services/local_job_repository.dart';
import '../../services/local_customer_repository.dart';
import '../../core/job_mileage_summary.dart';
import '../../core/job_findings_edit_policy.dart';
import '../../services/offline_invoice_mileage_service.dart';
import '../../widgets/job_mileage_row.dart';
import '../../widgets/local_first_attachment_image.dart';
import '../../widgets/finding_video_tile.dart';
import '../../services/job_detail_first_frame.dart';
import '../../services/local_job_access_history.dart';
import '../../services/job_performance_metrics.dart';
import '../../services/local_job_profitability.dart';
import '../../services/job_expense_access.dart';
import '../../widgets/job_expense_actions.dart';
import '../../widgets/local_job_profitability_view.dart';
import '../../widgets/job_financial_status_card.dart';
import '../../widgets/work_performed_editor_sheet.dart';
import '../../services/invoice_labor_work_summary.dart';
import 'invoice_payment_navigation.dart';
import '../../services/local_document_repository.dart';
import '../../services/local_document_detail_cache.dart';
import '../../services/local_financial_cache.dart';
import '../../services/offline_preinspection_service.dart';
import '../../services/offline_document_draft_service.dart';
import '../../services/offline_job_admin_service.dart';
import '../../services/employee_nickname_store.dart';
import '../../services/offline_work_findings_service.dart';
import '../../services/work_finding_merge.dart';
import '../../services/vehicle_finding_actions_service.dart';
import '../../services/finding_job_choice_policy.dart';
import '../../widgets/vehicle_findings.dart';
import '../expenses/expense_detail_screen.dart';
import '../expenses/expense_entry_screen.dart';
import '../customers/customer_detail_screen.dart';
import 'identifix_estimate_import_screen.dart';
import 'job_document_screen.dart';
import 'job_edit_screen.dart';

class JobDetailScreen extends StatefulWidget {
  const JobDetailScreen({
    super.key,
    required this.businessId,
    required this.jobId,
    required this.roleCode,
    this.initialAction,
    this.initialJobSummary,
    this.bottomNavigationBar,
  });

  final String businessId;
  final String jobId;
  final String roleCode;
  final String? initialAction;
  // Already authorized list row, shown read-only while detail verification runs.
  final Map<String, dynamic>? initialJobSummary;
  final Widget? bottomNavigationBar;

  @override
  State<JobDetailScreen> createState() => _JobDetailScreenState();
}

class _JobDetailScreenState extends State<JobDetailScreen>
    with ModuleModalState<JobDetailScreen>, RecentRecordView<JobDetailScreen> {
  @override
  Color get modalAccent => BriskersColors.jobs;
  static const _api = BriskersApi();
  final LocalAttachmentCache _attachmentCache = LocalAttachmentCache();
  final OfflinePreInspectionService _offlineInspection =
      OfflinePreInspectionService();
  final OfflineWorkFindingsService _offlineWorkFindings =
      OfflineWorkFindingsService();
  final JobSyncService _jobSync = JobSyncService();
  final VehicleFindingActionsService _findingActions = VehicleFindingActionsService();
  final LocalJobRepository _localJobs = LocalJobRepository();
  final LocalDocumentRepository _localDocuments = LocalDocumentRepository();
  final LocalFinancialCache _linkedExpensesCache = LocalFinancialCache();
  final LocalDocumentDetailCache _documentDetailCache =
      const LocalDocumentDetailCache();
  final OfflineJobAdminService _offlineJobAdmin = OfflineJobAdminService();
  final _nicknameStore = EmployeeNicknameStore();
  final OfflineDocumentDraftService _offlineDocumentDraft =
      OfflineDocumentDraftService();
  final OfflineInvoiceMileageService _invoiceMileage =
      OfflineInvoiceMileageService();

  final OwnerJobRetirementService _jobRetirement = OwnerJobRetirementService();
  String? _resolvedJobId;
  String get _jobId => _resolvedJobId ?? widget.jobId;
  Map<String, dynamic>? _job;
  LocalJobProfitability? _localProfitability;
  bool _profitabilityLoading = false;
  int _profitabilityReadRevision = 0;
  Map<String, dynamic>? _preInspection;
  List<Map<String, dynamic>> _employees = const [];
  List<Map<String, dynamic>> _statuses = const [];
  List<Map<String, dynamic>> _documents = const [];
  List<Map<String, dynamic>> _findings = const [];
  List<Map<String, dynamic>> _jobExpenses = const [];
  num? _mileageOut;
  String? _mileageOutVehicleId;
  String? _mileageOutInvoiceId;
  bool _linkedExpensesCached = false;
  final ImagePicker _picker = ImagePicker();

  final ScrollController _scrollController = ScrollController();
  StreamSubscription<String>? _findingChanges;
  StreamSubscription<LocalJobStatusChanged>? _statusChanges;

  bool _loading = true;
  bool _busy = false;
  bool _onlineReady = false;
  bool _initialActionScheduled = false;
  bool _showingLocal = false;
  String? _error;
  VoidCallback? _modalRefresh;
  int _loadEpoch = 0;
  int? _taskEstimatedMinutes;
  JobTaskProgress? _taskProgress;

  Future<void> _readTaskProgress(int epoch) async {
    JobTaskProgress? progress;
    try {
      progress = await JobTaskSummary(localDatabase).progress(widget.businessId, _jobId);
    } catch (_) {
      // Keep a failed local read distinct from an empty job.
    }
    if (_currentLoad(epoch)) setState(() => _taskProgress = progress);
  }

  Widget _progressRow() {
    final progress = _taskProgress;
    final fraction = progress == null || progress.total == 0
        ? 0.0 : progress.done / progress.total;
    final percent = '${(fraction * 100).round()}%';
    // Owner-approved J-44 design: no extra tinted panel inside the white
    // Job summary card; dark labels and teal on a cool gray progress track.
    return InkWell(
      onTap: _openJobLaborTasks,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 12, 6, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Expanded(child: Text('Job Progress', style: TextStyle(
              fontWeight: FontWeight.w800, color: Color(0xFF161D2B)))),
            Flexible(child: Text(progress == null ? 'Progress unavailable' :
              progress.total == 0 ? 'No tasks yet' :
              '${progress.done} of ${progress.total} tasks completed',
              textAlign: TextAlign.end,
              style: const TextStyle(color: Color(0xFF161D2B),
                fontWeight: FontWeight.w800))),
          ]),
          const SizedBox(height: 9),
          if (progress != null && progress.total > 0)
            ClipRRect(borderRadius: BorderRadius.circular(20),
              child: LayoutBuilder(builder: (context, box) => Stack(children: [
                const LinearProgressIndicator(value: 0, minHeight: 22,
                  backgroundColor: Color(0xFFD0D4E0),
                  color: Color(0xFFD0D4E0)),
                LinearProgressIndicator(value: fraction, minHeight: 22,
                  color: const Color(0xFF008D79),
                  backgroundColor: Colors.transparent),
                if (fraction > 0)
                  SizedBox(width: fraction * box.maxWidth, height: 22,
                    child: Center(child: Text(percent, style: const TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w800,
                      fontSize: 14)))),
                if (fraction == 0)
                  const SizedBox(height: 22, child: Center(
                    child: Text('0%', style: TextStyle(
                      color: Color(0xFF17243B),fontWeight: FontWeight.w800)))),
              ]))),
          if (_canQuickAdmin && progress != null && progress.total > 0 &&
              progress.done == progress.total &&
              const {'open','in_progress'}.contains(_job?['status']))
            TextButton.icon(onPressed: _busy ? null : _confirmCompletedWork,
              icon: const Icon(Icons.task_alt), label: const Text('Complete job')),
          TextButton(onPressed: _openJobLaborTasks,
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFF006D58)),
            child: Row(children: [
              const Icon(Icons.checklist), const SizedBox(width: 8),
              Expanded(child: Text(progress == null
                ? 'View Tasks' : 'View Tasks (${progress.total})',
                style: const TextStyle(fontWeight: FontWeight.w800,
                  fontSize: 15.5))),
              const Icon(Icons.chevron_right),
            ])),
        ]),
      ),
    );
  }

  Future<void> _confirmCompletedWork() async {
    final confirmed=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Complete this job?'),
      content:const Text('All tasks are Done. Confirm the repair work is completed. Invoice payments and mechanic wages will not change.'),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),
        FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Complete job'))]));
    if(confirmed==true && mounted) await _changeStatus('completed');
  }

  bool _contentBlocked = false;

  bool _currentLoad(int epoch) => mounted && !_contentBlocked && epoch == _loadEpoch;

  void _blockJobContent() {
    _loadEpoch++;
    if (!mounted) return;
    setState(() {
      _contentBlocked = true;
      _job = null;
      _localProfitability = null;
      _profitabilityLoading = false;
      _profitabilityReadRevision++;
      _profitabilityError = null;
      _preInspection = null;
      _employees = const [];
      _statuses = const [];
      _documents = const [];
      _findings = const [];
      _jobExpenses = const [];
      _mileageOut = null;
      _mileageOutVehicleId = null;
      _mileageOutInvoiceId = null;
      _linkedExpensesCached = false;
      _loading = false;
      _busy = false;
      _onlineReady = false;
      _showingLocal = false;
      _modalRefresh = null;
      _initialActionScheduled = true;
      _error = 'Job access has changed. Saved local work is preserved for review.';
    });
  }

  bool _jobCapability(String key) {
    final raw = _job?['capabilities'];
    if (raw is! Map) return false;
    return raw[key] == true;
  }

  bool get _canQuickAdmin =>
      // A read-only selected row paints immediately but cannot authorize any
      // edits until the verified on-device Job Detail graph is loaded.
      _job?['_first_frame_only'] != true &&
      (widget.roleCode == 'owner' ||
       widget.roleCode == 'manager' ||
       widget.roleCode == 'office');

  // Only a verified local Job can initiate a queued vehicle change.
  // Server-only Job actions must remain disabled while offline.
  bool get _canEditVehicleLocally =>
      !_onlineReady && _canQuickAdmin && !_contentBlocked &&
      _job?['_local_snapshot'] == true;

  bool get _showVehicleChevron =>
      _canManage || _canEditVehicleLocally ||
      (_job?['_first_frame_only'] == true &&
       const {'owner', 'manager', 'office'}.contains(widget.roleCode));

  bool get _canRecordJobExpense => canRecordJobExpense(
    role: widget.roleCode, onlineManage: _canManage,
    localVerified: _job?['_local_snapshot'] == true,
    firstFrameOnly: _job?['_first_frame_only'] == true,
    contentBlocked: _contentBlocked,
  );

  bool get _canManage {
    if (!_onlineReady) return false;
    final roleCanManage = _canQuickAdmin;
    if (_job == null) return roleCanManage;
    return roleCanManage || _jobCapability('manage_job');
  }

  bool get _canSeeFinancial {
    final roleCanSee = widget.roleCode == 'owner' ||
        widget.roleCode == 'manager' ||
        widget.roleCode == 'office';
    if (!_onlineReady) return roleCanSee;
    return _job == null ? roleCanSee : roleCanSee || _jobCapability('view_financial');
  }

  bool get _canRequestJob =>
      _onlineReady &&
      widget.roleCode == 'mechanic' &&
      _jobCapability('request_job');
  bool get _canEditWork =>
      _job?['_first_frame_only'] != true && _jobCapability('edit_work');
  bool get _canEditWorkNotes =>
      !_contentBlocked &&
      (_canEditWork ||
          (!_onlineReady &&
              _owner &&
              _job?['_first_frame_only'] != true &&
              _job?['_local_snapshot'] == true));
  bool get _canEditFindings => canEditJobFindings(
    firstFrameOnly: _job?['_first_frame_only'] == true,
    contentBlocked: _contentBlocked,
    serverAllows: _jobCapability('edit_findings'),
    onlineReady: _onlineReady,
    isOwner: _owner,
    verifiedLocal: _job?['_local_snapshot'] == true,
  );
  bool get _canEditInspection =>
      _job?['_first_frame_only'] != true &&
      !_contentBlocked &&
      (_jobCapability('edit_inspection') ||
          // Cached offline Job details may omit server capability flags.
          // Permit the Owner to edit the locally stored check-in odometer.
          (!_onlineReady && _owner && _job?['_local_snapshot'] == true));
  bool get _owner => widget.roleCode == 'owner';
  String? _profitabilityError;

  @override
  void initState() {
    super.initState();
    // The selected row was already authorized by the Jobs list. Render its
    // customer, vehicle, mechanic and saved financial state in the *actual*
    // Job Detail layout before awaiting the more expensive inspection,
    // findings, visits and network hydrations. Edits still require the
    // separately verified Job Detail capabilities.
    final firstFrame = JobDetailFirstFrame.fromSelectedRow(
      widget.initialJobSummary, expectedJobId: widget.jobId,
    );
    if (firstFrame != null) {
      _job = firstFrame;
      _loading = false;
      _showingLocal = true;
    }
    _statusChanges=LocalJobStatusEvents.changes.listen((event) {
      if(!mounted || _contentBlocked || event.businessId!=widget.businessId || event.jobId!=_jobId) return;
      if(_job!=null) {
        setState(() => _job={..._job!, 'status':event.code,'status_name':event.name,
          'status_color':event.colorHex,'status_icon':event.iconKey});
      }
      // Discard any older graph already being hydrated. The replacement load
      // paints SQLite first and exits locally in Force Offline.
      ++_loadEpoch;
      unawaited(_load());
    });
    _findingChanges = VehicleFindingActionsService.changes.listen((businessId) {
      if (businessId == widget.businessId && mounted && !_contentBlocked) {
        unawaited(_refreshLocalWorkFindings());
      }
    });
    unawaited(LocalJobAccessHistory().recordCurrentUserAccess(
      widget.businessId, _jobId,
    ));
    _load();
  }

  @override
  void dispose() {
    _findingChanges?.cancel();
    _statusChanges?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _localDocumentsForJob({
    bool recoverLegacy = false,
  }) async {
    final direct = await _localDocuments.listByJob(
      widget.businessId,
      _jobId,
    );
    // A new Job commonly has zero documents. Never scan the entire
    // 5,000+ historical invoice/estimate cache on its initial open.
    // Historical orphan-link recovery is available on the Documents tile.
    if (direct.isNotEmpty || !recoverLegacy) return direct;

    final candidates = <Map<String, dynamic>>[
      ...await _localDocuments.listByKind(
        widget.businessId,
        kind: 'estimate',
      ),
      ...await _localDocuments.listByKind(
        widget.businessId,
        kind: 'invoice',
      ),
    ];

    final repaired = <Map<String, dynamic>>[];
    for (final row in candidates) {
      if (row['job_id']?.toString() == _jobId) {
        repaired.add(row);
        continue;
      }

      final id = row['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final detail = await _documentDetailCache.load(
        widget.businessId,
        id,
      );
      if (detail?['job_id']?.toString() != _jobId) continue;

      final merged = <String, dynamic>{
        ...row,
        ...detail!,
        'total_amount':
            detail['total_amount'] ?? row['total_amount'] ?? 0,
        '_local_snapshot': true,
      };
      repaired.add(merged);

      try {
        await _localDocuments.upsertFromServer(
          widget.businessId,
          [detail],
        );
      } catch (_) {
        // Showing the recovered document is more important than index repair.
      }
    }

    return repaired;
  }

  void _scheduleInitialAction() {
    final epoch = _loadEpoch;
    final action = widget.initialAction;
    if (action == null || _initialActionScheduled) return;
    _initialActionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!_currentLoad(epoch)) return;
      switch (action) {
        case 'edit':
          await _editJob();
        case 'delete':
          await _deleteUnusedJob();
        case 'inspection':
          await _editPreInspectionDetails();
        case 'complaint':
          await _editComplaint();
        case 'finding':
          await _addFinding();
        case 'estimate':
          await _createEstimate();
        case 'invoice':
          await _createInvoice();
        case 'payment':
          await _addPayment();
        case 'expense':
          await _addJobExpense();
      }
    });
  }

  // Read a v2 invoice's departure reading only from a saved, same-Job,
  // same-vehicle invoice detail. Never reinterpret an old ambiguous invoice
  // odometer as Mileage Out. The row height is reserved on first paint, so
  // a later cache lookup cannot move the tiles below the vehicle card.
  Future<void> _hydrateMileageOut(
    int epoch,
    List<Map<String, dynamic>> documents,
  ) async {
    if (!_canSeeFinancial || !_currentLoad(epoch)) return;
    final jobId = _jobId;
    final vehicleId = _job?['vehicle_id']?.toString() ?? '';
    if (vehicleId.isEmpty) return;
    num? departure;
    String? departureInvoiceId;
    try {
      for (final invoice in documents) {
        if (invoice['kind']?.toString() != 'invoice') continue;
        final invoiceId = invoice['id']?.toString() ?? '';
        if (invoiceId.isEmpty) continue;
        final cached = await _documentDetailCache.load(
          widget.businessId, invoiceId,
        );
        if (!_currentLoad(epoch)) return;
        if (cached == null || cached['id']?.toString() != invoiceId ||
            (cached['business_id'] != null &&
             cached['business_id']?.toString() != widget.businessId)) {
          continue;
        }
        final projected = await _invoiceMileage.project(
          widget.businessId, invoiceId, cached,
        );
        if (!_currentLoad(epoch)) return;
        departure = JobMileageSummary.mileageOutFromInvoice(
          projected, jobId: jobId, vehicleId: vehicleId,
        );
        if (departure != null) {
          departureInvoiceId = invoiceId;
          break;
        }
      }
    } catch (_) {
      // A missing cache or pending-outbox read must not fabricate a reading.
      return;
    }
    if (!_currentLoad(epoch) ||
        _job?['vehicle_id']?.toString() != vehicleId) {
      return;
    }
    setState(() {
      _mileageOut = departure;
      _mileageOutVehicleId = vehicleId;
      _mileageOutInvoiceId = departureInvoiceId;
    });
  }

  Future<void> _openMileageOutInvoice() async {
    if (_busy || !_canSeeFinancial) return;
    final invoices = _documents.where(
      (row) => row['kind']?.toString() == 'invoice',
    ).toList();
    if (invoices.isEmpty) {
      await _openSectionModal('documents');
      return;
    }
    // Open the invoice that supplied the displayed departure reading.
    // A Job may have multiple invoices; the first is not always the source.
    final id = _mileageOutInvoiceId ??
        (invoices.first['id']?.toString() ?? '');
    if (id.isNotEmpty) await _openDocument(id);
  }

  // Reuse last verified invoice details saved on this device when the
  // Job's payment-state index is missing. Do not classify bare index rows as
  // paid: they contain no confirmed payment receipts.
  Future<void> _hydrateCachedFinancialStatus(
    int epoch,
    List<Map<String, dynamic>> documents,
  ) async {
    if (!_currentLoad(epoch) || !_canSeeFinancial) {
      return;
    }
    final verified = <Map<String, dynamic>>[];
    for (final document in documents) {
      if (document['kind']?.toString() != 'invoice') {
        continue;
      }
      final id = document['id']?.toString() ?? '';
      if (id.isEmpty) {
        continue;
      }
      final cached = await _documentDetailCache.load(
        widget.businessId, id,
      );
      if (!_currentLoad(epoch)) {
        return;
      }
      if (cached == null || cached['kind'] != 'invoice' ||
          cached['job_id']?.toString() != _jobId) {
        return;
      }
      try {
        final detail = await OfflineInvoiceFinalization()
            .projectLocalFinancialDetail(widget.businessId, id, cached);
        if (!_currentLoad(epoch)) return;
        verified.add(await LocalInvoiceClosureStore(localDatabase)
            .projectFinalized(widget.businessId, detail));
      } on StateError {
        return;
      } on FormatException {
        return;
      }
    }
    final state = cachedVerifiedJobPaymentState(verified);
    if (state == null || !_currentLoad(epoch)) {
      return;
    }
    try {
      await _localJobs.saveVerifiedPaymentState(
        widget.businessId, _jobId, state,
      );
      if (!_currentLoad(epoch)) {
        return;
      }
      setState(() {
        _job = <String, dynamic>{..._job!, 'payment_state': state};
      });
    } catch (_) {
      // Offline documents remain usable even if this summary cache fails.
    }
  }

  Future<void> _hydrateAssignedEmployeeNickname(int epoch) async {
    final snapshot = _job;
    if (snapshot == null) return;
    final assignments = List<dynamic>.from(
      snapshot['assignments'] ?? const [],
    );
    final first = assignments.isNotEmpty && assignments.first is Map
        ? Map<String, dynamic>.from(assignments.first as Map)
        : const <String, dynamic>{};
    final employeeId = (snapshot['assigned_employee_id'] ??
            first['employee_id'])?.toString() ?? '';
    if (employeeId.isEmpty) return;
    final nickname = await _nicknameStore.get(widget.businessId, employeeId);
    if (nickname == null || !_currentLoad(epoch)) return;
    final current = _job;
    if (current == null) return;
    final currentAssignments = List<dynamic>.from(
      current['assignments'] ?? const [],
    );
    final currentFirst = currentAssignments.isNotEmpty &&
            currentAssignments.first is Map
        ? Map<String, dynamic>.from(currentAssignments.first as Map)
        : const <String, dynamic>{};
    final currentId = (current['assigned_employee_id'] ??
        currentFirst['employee_id'])?.toString() ?? '';
    if (employeeId != currentId) return;
    setState(() => _job = {
      ...current,
      'assigned_employee_nickname': nickname,
    });
  }

  Future<void> _hydrateLocalLinkedExpenses() async {
    final epoch = _loadEpoch;
    try {
      final documents = await _localDocuments.listByJob(widget.businessId, _jobId);
      final linked = await _linkedExpensesCache.loadLinkedExpenses(
        widget.businessId, jobId: _jobId,
        documentIds: documents.map((d) => d['id'].toString()).toSet(),
      );
      // An online refresh can complete while the disk read is in flight.
      // Never overwrite newer server data with an older local snapshot.
      if (!_currentLoad(epoch) || !_showingLocal || _onlineReady) return;
      setState(() {
        _jobExpenses = linked ?? const [];
        _linkedExpensesCached = linked != null;
      });
      _modalRefresh?.call();
    } catch (_) {
      // The Job remains usable even if cached expense hydration fails.
    }
  }

  // Detail navigation must show the verified local Job before querying
  // separately cached invoice/estimate links. This read can be slow on shops
  // with thousands of historical documents and should never gate the header.
  Future<void> _hydrateLocalJobDocuments(int epoch) async {
    try {
      final documents = await _localDocumentsForJob();
      if (!_currentLoad(epoch) || !_showingLocal || _onlineReady ||
          !_canSeeFinancial) {
        return;
      }
      setState(() => _documents = documents);
      unawaited(_hydrateMileageOut(epoch, documents));
      unawaited(_hydrateCachedFinancialStatus(epoch, documents));
      _modalRefresh?.call();
    } catch (_) {
      // Leave the locally rendered Job usable if links cannot be read.
    }
  }

  Future<void> _load() async {
    final epoch = ++_loadEpoch;
    try {
      final canonical = await LocalJobIdentity(localDatabase)
          .canonicalId(widget.businessId, widget.jobId);
      if (!mounted || epoch != _loadEpoch) return;
      if (canonical != _jobId) {
        _job = null;
        _localProfitability = null;
        _profitabilityReadRevision++;
        _taskProgress = null;
      }
      _resolvedJobId = canonical;
      if (await LocalJobQuarantine.isJobBlocked(localDatabase, widget.businessId, _jobId) ||
          await LocalJobRetirement.isJobBlocked(localDatabase, widget.businessId, _jobId)) {
        if (mounted && epoch == _loadEpoch) _blockJobContent();
        return;
      }
    } catch (_) {
      if (mounted && epoch == _loadEpoch) _blockJobContent();
      return;
    }
    if (!mounted || epoch != _loadEpoch) return;
    _contentBlocked = false;
    if (_owner && OwnerPayrollScreen.enabled) unawaited(_readTaskProgress(epoch));
    final loadWatch = Stopwatch()..start();
    var localShown = false;
    final forceOnline = BriskersConnectionModeController.instance.forceOnline;
    final forceOffline =
        BriskersConnectionModeController.instance.forceOffline;

    if (!forceOnline && _owner && _localProfitability != null && _modalRefresh != null) {
      // Refresh an open report after a saved expense; do not scan accounting
      // history before the Job's verified local detail and actions are ready.
      unawaited(_loadLocalProfitability(epoch));
    }

    if (!forceOnline && _job == null) {
      // Direct Job links have no authorized selected-card preview. Paint the
      // protected local core row before reading visits, findings, inspection,
      // photo metadata and statuses. Permissions/actions remain disabled
      // until the complete local detail snapshot replaces this preview.
      try {
        final core = await _localJobs.jobDetail(
          widget.businessId, _jobId, coreOnly: true,
        );
        if (core != null && _currentLoad(epoch)) {
          localShown = true;
          setState(() {
            _job = core.job;
            _statuses = const [];
            _preInspection = null;
            _findings = const [];
            _loading = false;
            _onlineReady = false;
            _showingLocal = true;
            _error = null;
          });
        }
      } catch (_) {
        // Keep existing selected-row preview or await full authorized detail.
      }
    }

    if (!forceOnline) {
      try {
      final snapshot = await _localJobs.jobDetail(
        widget.businessId,
        _jobId,
      );
      unawaited(const JobPerformanceMetrics().record(
        widget.businessId,
        jobId:_jobId,
        stage:'local_job_detail',
        milliseconds:loadWatch.elapsedMilliseconds,
      ));
      if (snapshot != null && _currentLoad(epoch)) {
        // Paint the core saved Job immediately. Linked documents are a
        // secondary section, hydrated independently after the first frame.
        localShown = true;
        unawaited(const JobPerformanceMetrics().record(
          widget.businessId,
          jobId:_jobId,
          stage:'offline_first_render',
          milliseconds:loadWatch.elapsedMilliseconds,
        ));
        setState(() {
          _job = snapshot.job;
          _preInspection = snapshot.preInspection;
          _statuses = snapshot.statuses;
          _documents = const <Map<String, dynamic>>[];
          _jobExpenses = const [];
          _linkedExpensesCached = false;
          _findings = snapshot.findings;
          _loading = false;
          _onlineReady = false;
          _showingLocal = true;
          _error = null;
        });
        unawaited(_hydrateAssignedEmployeeNickname(epoch));
        _modalRefresh?.call();
        // Linked documents and expenses hydrate independently of first paint.
        // Each is fenced by the load epoch so back/forward navigation cannot
        // replace data from a newer Job or remote refresh.
        if (_canSeeFinancial) {
          unawaited(_hydrateLocalJobDocuments(epoch));
          unawaited(_hydrateLocalLinkedExpenses());
        }
        unawaited(_prefetchFindingPhotos(snapshot.findings));
      }
    } catch (_) {
      // The online load below can still succeed without a local snapshot.
      }
    }

    if (!_currentLoad(epoch)) return;

    // Temporary jobs have no server-side ID until their offline create
    // operation is synchronized. Keep their local detail usable in Auto mode.
    if (_jobId.startsWith('local-') && !forceOnline) {
      if (localShown) {
        if (_job?['_first_frame_only'] != true) {
          _scheduleInitialAction();
        }
        return;
      }
    }

    if (forceOffline) {
      if (localShown && _job?['_first_frame_only'] != true) {
        _scheduleInitialAction();
      }
      if (!localShown && _currentLoad(epoch)) {
        setState(() {
          _loading = false;
          _onlineReady = false;
          _showingLocal = false;
          _error =
              'This job is not saved on this device yet. Open it online once to cache it.';
        });
      }
      return;
    }

    try {
      final job = await LocalJobCoreProjection.forDetail(localDatabase, widget.businessId,
        await _api.jobDetail(widget.businessId, _jobId));
      if (!_currentLoad(epoch)) return;
      final statuses = await _api.jobStatuses(widget.businessId);
      final rawCapabilities = job['capabilities'];
      final capabilities = rawCapabilities is Map
          ? Map<String, dynamic>.from(rawCapabilities)
          : const <String, dynamic>{};
      bool capability(String key) => capabilities[key] == true;
      final canManage = capability('manage_job');
      final canSeeFinancial = capability('view_financial');

      List<Map<String, dynamic>> employees = const [];
      List<Map<String, dynamic>> documents = const [];
      var documentsVerified = false;
      List<Map<String, dynamic>> findings = const [];
      List<Map<String, dynamic>> jobExpenses = const [];
      Map<String, dynamic>? preInspection;

      if (canManage) {
        try {
          employees = await _api.assignableEmployees(widget.businessId);
        } catch (_) {
          employees = const [];
        }
      }

      if (canSeeFinancial) {
        try {
          documents = await _api.jobDocuments(
            widget.businessId,
            _jobId,
          );
          documentsVerified = true;
        } catch (_) {
          documents = const [];
        }

        try {
          jobExpenses = await _api.jobLinkedExpenses(
            widget.businessId,
            _jobId,
          );
        } catch (_) {
          jobExpenses = const [];
        }
      }

      try {
        final serverCurrentVisit = await _api.currentVisitSync(
          widget.businessId,
          _jobId,
        );
        if (!_currentLoad(epoch)) return;
        if (serverCurrentVisit != null) {
          try {
            await _offlineWorkFindings.seedCurrentVisitIfClean(
              widget.businessId,
              _jobId,
              serverCurrentVisit,
            );
          } catch (_) {
            // Keep the online job detail usable if local seeding fails.
          }
        }

        final localCurrentVisit =
            await _offlineWorkFindings.loadLocalCurrentVisit(
          widget.businessId,
          _jobId,
        );

        if (localCurrentVisit != null) {
          final visits = List<dynamic>.from(
            job['visits'] ?? const <dynamic>[],
          ).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();

          final index = visits.indexWhere(
            (visit) =>
                visit['id']?.toString() ==
                localCurrentVisit['id']?.toString(),
          );

          if (index >= 0) {
            visits[index] = {
              ...visits[index],
              ...localCurrentVisit,
            };
          } else {
            visits.insert(0, localCurrentVisit);
          }
          job['visits'] = visits;
        }
      } catch (_) {
        try {
          final localCurrentVisit =
              await _offlineWorkFindings.loadLocalCurrentVisit(
            widget.businessId,
            _jobId,
          );
          if (localCurrentVisit != null) {
            final visits = List<dynamic>.from(
              job['visits'] ?? const <dynamic>[],
            ).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();
            final index = visits.indexWhere(
              (visit) =>
                  visit['id']?.toString() ==
                  localCurrentVisit['id']?.toString(),
            );
            if (index >= 0) {
              visits[index] = {
                ...visits[index],
                ...localCurrentVisit,
              };
            } else {
              visits.insert(0, localCurrentVisit);
            }
            job['visits'] = visits;
          }
        } catch (_) {
          // Work Performed continues using the online job detail.
        }
      }

      try {
        final serverPreInspection =
            await _api.jobPreInspection(widget.businessId, _jobId);
        if (!_currentLoad(epoch)) return;
        if (serverPreInspection != null) {
          try {
            await _offlineInspection.seedServerInspectionIfMissing(
              widget.businessId,
              _jobId,
              serverPreInspection,
            );
          } catch (_) {
            // The online detail remains usable even if local seeding fails.
          }
        }

        Map<String, dynamic>? localPreInspection;
        try {
          localPreInspection = await _offlineInspection.loadLocalInspection(
            widget.businessId,
            _jobId,
          );
        } catch (_) {
          localPreInspection = null;
        }

        final localState =
            localPreInspection?['sync_state']?.toString() ?? 'synced';
        final localPhotos = List<dynamic>.from(
          localPreInspection?['photos'] ?? const <dynamic>[],
        );
        final localPhotoDirty = localPhotos.any(
          (raw) =>
              raw is Map &&
              (raw['upload_state']?.toString() ?? 'synced') != 'synced',
        );
        final localDirty = localState == 'pending' ||
            localState == 'conflict' ||
            localPhotoDirty;

        preInspection = localDirty || serverPreInspection == null
            ? localPreInspection
            : serverPreInspection;
      } catch (_) {
        try {
          preInspection = await _offlineInspection.loadLocalInspection(
            widget.businessId,
            _jobId,
          );
        } catch (_) {
          preInspection = null;
        }
      }

      final vehicleId = job['vehicle_id']?.toString();
      if (vehicleId != null && vehicleId.isNotEmpty) {
        List<Map<String, dynamic>> serverFindings = const [];
        try {
          serverFindings = await _api.vehicleFindingsSync(
            widget.businessId,
            vehicleId,
          );
          if (!_currentLoad(epoch)) return;
          try {
            await _offlineWorkFindings.seedServerFindingsIfClean(
              widget.businessId,
              vehicleId,
              serverFindings,
            );
          } catch (_) {
            // Keep server findings visible if local seeding fails.
          }
        } catch (_) {
          serverFindings = const [];
        }

        try {
          final localFindings =
              await _offlineWorkFindings.loadLocalFindings(
            widget.businessId,
            vehicleId,
          );
          findings = mergeWorkFindings(
            serverFindings,
            localFindings,
          );
        } catch (_) {
          findings = serverFindings;
        }
      }

      if (await LocalJobQuarantine.isJobBlocked(localDatabase, widget.businessId, _jobId) ||
          await LocalJobRetirement.isJobBlocked(localDatabase, widget.businessId, _jobId)) {
        if (mounted && epoch == _loadEpoch) _blockJobContent();
        return;
      }
      if (!_currentLoad(epoch)) return;
      setState(() {
        _job = job;
        _preInspection = preInspection;
        _employees = employees;
        _statuses = statuses;
        _documents = documents;
        _findings = findings;
        _jobExpenses = jobExpenses;
        _linkedExpensesCached = true;
        _loading = false;
        _onlineReady = true;
        _showingLocal = false;
        _error = null;
      });
      unawaited(_hydrateAssignedEmployeeNickname(epoch));
      // Fill a missing/stale local payment summary from an actual successful
      // authorized server document response. No payment/ledger mutation.
      // Do not persist a fabricated Paid state from a zero-amount invoice or
      // a failed jobDocuments request.
      if (canSeeFinancial && documentsVerified) {
        unawaited(_hydrateCachedFinancialStatus(epoch,documents));
      }
      if (canSeeFinancial) unawaited(_hydrateMileageOut(epoch, documents));
      _modalRefresh?.call();
      _scheduleInitialAction();
      if (_owner && _localProfitability != null && _modalRefresh != null) {
        unawaited(_loadLocalProfitability(epoch));
      }
      unawaited(_prefetchFindingPhotos(findings));
      unawaited(_cacheDeletionPreview());

      unawaited(
        _persistOnlineJobSnapshot(statuses),
      );
    } catch (error) {
      if (!_currentLoad(epoch)) return;
      setState(() {
        _loading = false;
        _onlineReady = false;
        if (localShown && !forceOnline) {
          _showingLocal = true;
          _error = null;
        } else {
          _showingLocal = false;
          _error = error.toString();
        }
      });
    }
  }

  Future<void> _cacheDeletionPreview() async {
    if (!_owner || _contentBlocked || _jobId.startsWith('local-')) return;
    final actorId = supabase.auth.currentUser?.id;
    if (actorId == null) return;
    try {
      // Save a server-verified graph while online so a later offline action
      // can queue this exact graph, subject to revalidation on reconnect.
      await _jobRetirement.preview(
        widget.businessId,
        _jobId,
        actorId: actorId,
        isOwner: true,
      );
    } catch (_) {
      // A missing/unavailable backend must never break ordinary Job access.
    }
  }

  Future<void> _prefetchFindingPhotos(
    List<Map<String, dynamic>> findings,
  ) async {
    final epoch = _loadEpoch;
    final pending = <Future<File?>>[];

    for (final finding in findings) {
      final attachments = List<dynamic>.from(
        finding['attachments'] ?? const <dynamic>[],
      );

      for (final raw in attachments) {
        if (raw is! Map) continue;
        final attachment = Map<String, dynamic>.from(raw);
        final localPath =
            attachment['local_file_path']?.toString() ?? '';
        if (localPath.isNotEmpty && File(localPath).existsSync()) {
          continue;
        }

        final bucket = attachment['bucket']?.toString() ?? '';
        final key = attachment['key']?.toString() ?? '';
        if (bucket.isEmpty || key.isEmpty) continue;

        if (!_currentLoad(epoch)) return;
        pending.add(_attachmentCache.getOrDownload(bucket, key));

        if (pending.length >= 4) {
          await Future.wait(pending);
          if (!_currentLoad(epoch)) return;
          pending.clear();
        }
      }
    }

    if (pending.isNotEmpty) {
      await Future.wait(pending);
    }
  }

  Future<void> _persistOnlineJobSnapshot(
    List<Map<String, dynamic>> statuses,
  ) async {
    try {
      await _localJobs.replaceJobStatuses(
        widget.businessId,
        statuses,
      );
      await _jobSync.pull(widget.businessId);
    } catch (_) {
      // The online detail is already visible. Local persistence retries later.
    }
  }

  Future<void> _refreshLocalWorkFindings() async {
    final epoch = _loadEpoch;
    final job = _job;
    if (job == null || !_currentLoad(epoch)) return;

    try {
      final localVisit =
          await _offlineWorkFindings.loadLocalCurrentVisit(
        widget.businessId,
        _jobId,
      );
      if (localVisit != null && _currentLoad(epoch)) {
        final visits = List<dynamic>.from(
          job['visits'] ?? const <dynamic>[],
        ).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();
        final index = visits.indexWhere(
          (visit) =>
              visit['id']?.toString() ==
              localVisit['id']?.toString(),
        );
        if (index >= 0) {
          visits[index] = {
            ...visits[index],
            ...localVisit,
          };
        } else {
          visits.insert(0, localVisit);
        }

        setState(() {
          _job = {
            ...job,
            'visits': visits,
          };
        });
      }
    } catch (_) {
      // Keep the current Work Performed display if local refresh fails.
    }

    final vehicleId = job['vehicle_id']?.toString() ?? '';
    if (vehicleId.isNotEmpty) {
      try {
        final localFindings =
            await _offlineWorkFindings.loadLocalFindings(
          widget.businessId,
          vehicleId,
        );
        if (_currentLoad(epoch)) {
          setState(() {
            _findings = mergeWorkFindings(
              _findings,
              localFindings,
            );
          });
        }
      } catch (_) {
        // Keep the current Finding list if local refresh fails.
      }
    }

    if (_currentLoad(epoch)) _modalRefresh?.call();
  }

  Future<void> _flushWorkFindingsQueue() async {
    try {
      await _offlineWorkFindings.flush(widget.businessId);
      try {
        await _jobSync.pull(widget.businessId);
      } catch (_) {
        // The outbox is reconciled even if the follow-up pull must retry.
      }
    } catch (_) {
      // Offline is expected. Work stays in the outbox for retry.
    } finally {
      await _refreshLocalWorkFindings();
    }
  }

  void _applyLocalPreInspection(Map<String, dynamic> data, {int? expectedEpoch}) {
    if (!mounted || _contentBlocked || (expectedEpoch != null && expectedEpoch != _loadEpoch)) return;
    setState(() {
      _preInspection = data;
      _error = null;
    });
    _modalRefresh?.call();
  }

  Future<void> _refreshLocalPreInspection() async {
    final epoch = _loadEpoch;
    try {
      final local = await _offlineInspection.loadLocalInspection(
        widget.businessId,
        _jobId,
      );
      if (local != null) _applyLocalPreInspection(local, expectedEpoch: epoch);
    } catch (_) {
      // Local refresh is best-effort; keep the current screen state.
    }
  }

  Future<void> _flushPreInspectionQueue() async {
    try {
      await _offlineInspection.flush(widget.businessId);
      try {
        await _jobSync.pull(widget.businessId);
      } catch (_) {
        // The outbox is already reconciled. Pull will retry later.
      }
    } catch (_) {
      // Offline is expected. The outbox keeps the work for retry.
    } finally {
      await _refreshLocalPreInspection();
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      await _load();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _money(Object? raw) {
    final amount = num.tryParse(raw?.toString() ?? '') ?? 0;
    return NumberFormat.currency(symbol: '\$').format(amount);
  }

  String _dateTime(Object? raw) {
    final date = DateTime.tryParse(raw?.toString() ?? '');
    if (date == null) return '';
    return DateFormat('MMM d, yyyy • h:mm a').format(date.toLocal());
  }

  String _hours(Object? raw) {
    final value = num.tryParse(raw?.toString() ?? '') ?? 0;
    if (value == value.roundToDouble()) return value.toInt().toString();
    return value.toStringAsFixed(2);
  }

  Future<void> _updateCore({
    required String customerId,
    required String? vehicleId,
    required num plannedHours,
    required String requestedWork,
  }) async {
    if (_job == null) return;
    await _api.updateJob(
      widget.businessId,
      _jobId,
      customerId: customerId,
      vehicleId: vehicleId,
      title: _job!['title']?.toString() ?? 'Job',
      requestedWork: requestedWork,
      plannedHours: plannedHours,
    );
  }

  Future<void> _changeJobTitle() async {
    final job = _job;
    if (job == null || !_canManage || _busy) return;

    final controller = TextEditingController(
      text: job['title']?.toString() ?? '',
    );
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Edit job name'),
        content: TextField(
          inputFormatters: const [FirstLetterCapitalizationFormatter()],
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          maxLines: 2,
          decoration: const InputDecoration(
            labelText: 'Job name',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final title = controller.text.trim();
              if (title.isNotEmpty) Navigator.pop(dialogContext, title);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || value.isEmpty || !mounted) return;

    await _run(() async {
      await _api.updateJob(
        widget.businessId,
        _jobId,
        customerId: job['customer_id'].toString(),
        vehicleId: job['vehicle_id']?.toString(),
        title: value,
        requestedWork: job['requested_work']?.toString() ?? '',
        plannedHours:
            num.tryParse(job['planned_hours']?.toString() ?? '') ?? 0,
      );
    });
  }

  Future<Map<String, dynamic>?> _pickCustomer() async {
    final customers = await _api.customers(widget.businessId, limit: 200);
    if (!mounted) return null;
    var query = '';
    return showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          final visible = customers.where((customer) {
            final name = customer['display_name']?.toString() ?? '';
            return query.isEmpty ||
                name.toLowerCase().contains(query.toLowerCase());
          }).toList();
          return SafeArea(
            child: SizedBox(
              height: MediaQuery.sizeOf(sheetContext).height * 0.72,
              child: Column(
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Select customer',
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    child: TextField(
                      autofocus: true,
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        labelText: 'Search customers',
                      ),
                      onChanged: (value) => setSheetState(() => query = value.trim()),
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (context, index) {
                        final customer = visible[index];
                        return ListTile(
                          leading: const CircleAvatar(child: Icon(Icons.person_outline)),
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  customer['display_name']?.toString() ?? '',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (customer['problem_flag'] == true)
                                const Icon(
                                  Icons.flag,
                                  color: Colors.red,
                                  size: 18,
                                ),
                            ],
                          ),
                          subtitle: Text(
                            '${customer['vehicle_count'] ?? 0} vehicle(s)',
                          ),
                          onTap: () => Navigator.pop(sheetContext, customer),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<Map<String, dynamic>?> _pickVehicleForCustomer(
    String customerId,
  ) async {
    Map<String, dynamic>? detail;
    if (!BriskersConnectionModeController.instance.forceOnline) {
      detail = await LocalCustomerRepository().customerDetail(
        widget.businessId, customerId,
      );
    }
    if (detail == null &&
        !BriskersConnectionModeController.instance.forceOffline) {
      detail = await _api.customerDetail(widget.businessId, customerId);
    }
    if (detail == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Customer vehicles are not cached on this device.'),
        ));
      }
      return null;
    }
    final vehicles = List<dynamic>.from(detail['vehicles'] ?? const [])
        .map((raw) => Map<String, dynamic>.from(raw as Map))
        .toList();
    if (!mounted) return null;

    return showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Text(
                'Select vehicle',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.remove_circle_outline),
              title: const Text('No vehicle'),
              subtitle: vehicles.isEmpty
                  ? const Text('This customer has no vehicles yet.')
                  : null,
              onTap: () => Navigator.pop(
                sheetContext,
                <String, dynamic>{'id': null},
              ),
            ),
            if (vehicles.isNotEmpty) const Divider(),
            ...vehicles.map((vehicle) {
              final label = <String>[
                if (vehicle['year'] != null) vehicle['year'].toString(),
                if ((vehicle['make']?.toString() ?? '').isNotEmpty)
                  vehicle['make'].toString(),
                if ((vehicle['model']?.toString() ?? '').isNotEmpty)
                  vehicle['model'].toString(),
              ].join(' ');
              return ListTile(
                leading: const Icon(Icons.directions_car_outlined),
                title: Text(label.isEmpty ? 'Vehicle' : label),
                subtitle: (vehicle['vin']?.toString() ?? '').isEmpty
                    ? null
                    : Text('VIN: ${vehicle['vin']}'),
                onTap: () => Navigator.pop(sheetContext, vehicle),
              );
            }),
          ],
        ),
      ),
    );
  }

  Future<void> _changeCustomer() async {
    if (!_canManage || _job == null || _busy) return;
    final customer = await _pickCustomer();
    if (customer == null || !mounted) return;

    final customerId = customer['id']?.toString() ?? '';
    if (customerId.isEmpty) return;
    if (customerId == _job!['customer_id']?.toString()) return;

    final detail = await _api.customerDetail(widget.businessId, customerId);
    final vehicles = List<dynamic>.from(detail['vehicles'] ?? const [])
        .map((raw) => Map<String, dynamic>.from(raw as Map))
        .toList();

    Map<String, dynamic>? vehicle;
    if (vehicles.length == 1) {
      vehicle = vehicles.first;
    } else if (vehicles.length > 1) {
      vehicle = await _pickVehicleForCustomer(customerId);
      if (vehicle == null) return;
    }

    await _run(() => _updateCore(
          customerId: customerId,
          vehicleId: vehicle?['id']?.toString(),
          plannedHours:
              num.tryParse(_job!['planned_hours']?.toString() ?? '') ?? 0,
          requestedWork: _job!['requested_work']?.toString() ?? '',
        ));
  }

  Future<void> _changeVehicle() async {
    if ((!_canManage && !_canEditVehicleLocally) ||
        _job == null || _busy) {
      return;
    }
    final customerId = _job!['customer_id']?.toString() ?? '';
    if (customerId.isEmpty) {
      return;
    }
    final vehicle = await _pickVehicleForCustomer(customerId);
    if (vehicle == null || !mounted) {
      return;
    }
    final vehicleId = vehicle['id']?.toString();
    final label = [
      if (vehicle['year'] != null) vehicle['year'].toString(),
      if ((vehicle['make']?.toString() ?? '').isNotEmpty)
        vehicle['make'].toString(),
      if ((vehicle['model']?.toString() ?? '').isNotEmpty)
        vehicle['model'].toString(),
    ].join(' ');
    if (_canEditVehicleLocally) {
      setState(() => _busy = true);
      try {
        await _offlineJobAdmin.queueCore(
          widget.businessId, _jobId,
          customerId: customerId,
          vehicleId: vehicleId,
          replaceVehicle: true,
          vehicleLabel: label,
          vehicleVin: vehicle['vin']?.toString(),
        );
        if (!mounted) {
          return;
        }
        setState(() {
          _job = {
            ..._job!,
            'vehicle_id': vehicleId,
            'vehicle': label,
            'vehicle_vin': vehicle['vin'],
          };
          _mileageOut = null;
          _mileageOutVehicleId = null;
          _mileageOutInvoiceId = null;
          _busy = false;
        });
        if (!BriskersConnectionModeController.instance.forceOffline) {
          unawaited(_offlineJobAdmin.flush(widget.businessId)
              .catchError((Object _) {}));
        }
      } catch (error) {
        if (mounted) {
          setState(() {
            _busy = false;
            _error = error.toString();
          });
        }
      }
      return;
    }
    await _run(() => _updateCore(
      customerId: customerId,
      vehicleId: vehicleId,
      plannedHours: num.tryParse(_job!['planned_hours']?.toString() ?? '') ?? 0,
      requestedWork: _job!['requested_work']?.toString() ?? '',
    ));
  }

  // Job admin writes commit locally first. A remote refresh or outbox replay
  // is optional background work and must never hold the editor busy.
  bool _jobAdminSyncBusy = false;
  bool _jobAdminSyncAgain = false;

  void _scheduleJobAdminSync() {
    if (BriskersConnectionModeController.instance.forceOffline) return;
    _jobAdminSyncAgain = true;
    if (_jobAdminSyncBusy) return;
    _jobAdminSyncBusy = true;
    unawaited(() async {
      try {
        while (_jobAdminSyncAgain &&
            !BriskersConnectionModeController.instance.forceOffline) {
          _jobAdminSyncAgain = false;
          try {
            await _offlineJobAdmin.flush(widget.businessId);
          } catch (_) {
            // Failed replay remains in the durable outbox. Do not undo a
            // locally accepted mechanic/hours choice on network failure.
            return;
          }
        }
      } finally {
        _jobAdminSyncBusy = false;
      }
    }());
  }

  Future<void> _changePlannedHours() async {
    if (!_canQuickAdmin || _job == null || _busy) return;
    final controller = TextEditingController(
      text: _hours(_job!['planned_hours']),
    );
    controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: controller.text.length,
    );
    var clearedForEntry = false;
    final value = await showDialog<num>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Planned time'),
        content: TextField(
          controller: controller,
          autofocus: true,
          onTap: () {
            if (!clearedForEntry) {
              if (controller.text.trim() == '0') {
                controller.clear();
              } else {
                controller.selection = TextSelection(
                  baseOffset: 0,
                  extentOffset: controller.text.length,
                );
              }
              clearedForEntry = true;
            }
          },
          cursorColor: BriskersColors.jobs,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'Hours',
            suffixText: 'hr',
            focusedBorder: OutlineInputBorder(
              borderSide: const BorderSide(
                color: BriskersColors.jobs,
                width: 2,
              ),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
        actionsPadding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: BriskersColors.jobs,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: () {
              final hours = num.tryParse(controller.text.trim().isEmpty ? '0' : controller.text.trim());
              if (hours != null && hours >= 0) {
                Navigator.pop(dialogContext, hours);
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || _job == null) return;

    // Cancel stale in-flight Job Detail responses before changing local data.
    ++_loadEpoch;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _offlineJobAdmin.queuePlannedHours(
        widget.businessId,
        _jobId,
        value,
      );
      if (!mounted || _contentBlocked) return;
      setState(() {
        _job = <String, dynamic>{..._job!, 'planned_hours': value};
        _busy = false;
      });
      _modalRefresh?.call();
      _scheduleJobAdminSync();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _editTextSheet({
    required String title,
    required String initialValue,
    required String hint,
  }) async {
    final controller = TextEditingController(text: initialValue);
    final value = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          MediaQuery.viewInsetsOf(sheetContext).bottom + 16,
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  title,
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(height: 5),
              TextField(
                textCapitalization: TextCapitalization.sentences,
                inputFormatters: const [FirstLetterCapitalizationFormatter()],
                controller: controller,
                autofocus: true,
                cursorColor: BriskersColors.jobs,
                minLines: 4,
                maxLines: 9,
                decoration: InputDecoration(
                  hintText: hint,
                  focusedBorder: const OutlineInputBorder(
                    borderSide: BorderSide(
                      color: BriskersColors.jobs,
                      width: 2,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: BriskersColors.jobs,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () => Navigator.pop(sheetContext, controller.text.trim()),
                  child: const Text('Save'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    controller.dispose();
    return value;
  }

  Future<void> _changeStatus(String code) async {
    if (!_canQuickAdmin || _job == null || _busy) return;
    if (code == _job!['status']?.toString()) return;

    String? note;
    if (_job!['status']?.toString() == 'completed' &&
        code == 'needs_recheck') {
      var reason = '';
      note = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Reopen job'),
          content: TextFormField(
            textCapitalization: TextCapitalization.sentences,
            inputFormatters: const [FirstLetterCapitalizationFormatter()],
            autofocus: true,
            minLines: 2,
            maxLines: 4,
            onChanged: (value) => reason = value,
            decoration: const InputDecoration(
              labelText: 'Reason for recheck',
              hintText: 'Example: Customer returned with the same noise',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, reason.trim()),
              child: const Text('Reopen'),
            ),
          ],
        ),
      );
      if (note == null) return;
    }

    Map<String, dynamic>? selectedStatus;
    for (final status in _statuses) {
      if (status['code']?.toString() == code) {
        selectedStatus = status;
        break;
      }
    }
    if (selectedStatus == null || !mounted) return;

    ApplyJobCompletion? complete;
    if (const {'completed', 'closed'}.contains(code)) {
      try {
        complete = await reviewJobCompletion(
          context, business: widget.businessId, job: _jobId,
          isOwner: widget.roleCode == 'owner',
        );
      } catch (error) {
        if (mounted) setState(() => _error = error.toString());
        return;
      }
      if (complete == null || !mounted || _job == null || _busy) return;
    }

    final original = Map<String, dynamic>.from(_job!);
    final nextName = selectedStatus['name']?.toString() ?? code;
    final nextColor = selectedStatus['color_hex']?.toString();
    final nextIcon = selectedStatus['icon_key']?.toString();

    // Discard any older in-flight remote response that could repaint the
    // just-changed status from a stale server Job graph.
    ++_loadEpoch;
    // The Job header reflects the owner's selection immediately, while
    // SQLite/outbox durability is established before background replay.
    setState(() {
      _busy = true;
      _error = null;
      _job = <String, dynamic>{
        ..._job!,
        'status': code,
        'status_name': nextName,
        'status_color': nextColor,
        'status_icon': nextIcon,
      };
    });
    try {
      Future<void> saveStatus() => _offlineJobAdmin.queueStatus(
        widget.businessId,
        _jobId,
        code: code,
        name: nextName,
        colorHex: nextColor,
        iconKey: nextIcon,
        note: note,
      );
      if (complete == null) {
        await saveStatus();
      } else {
        await complete(saveStatus);
      }
      if (!mounted) return;
      setState(() => _busy = false);
      // Do not await HTTP or a full Job Detail graph to
      // repaint the completed badge and remove this Job from Open.
      if (!BriskersConnectionModeController.instance.forceOffline) {
        unawaited(() async {
          try {
            await _offlineJobAdmin.flush(widget.businessId);
            if (mounted && !_contentBlocked) unawaited(_load());
          } catch (_) {
            // The durable local status + outbox still own the UI.
          }
        }());
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _job = original;
          _error = error.toString();
          _busy = false;
        });
      }
    }
  }

  Future<void> _editJob() async {
    if (!_canQuickAdmin || _job == null || _busy) return;
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => JobEditScreen(
          businessId: widget.businessId,
          job: Map<String, dynamic>.from(_job!),
        ),
      ),
    );
    if (changed == true && mounted) {
      await _load();
    }
  }

  Future<void> _changeAssignment() async {
    if (!_canQuickAdmin || _busy) return;

    final assignments = List<dynamic>.from(
      _job?['assignments'] ?? const [],
    );
    final currentId = assignments.isEmpty
        ? (_job == null
            ? null
            : _job!['assigned_employee_id']?.toString())
        : Map<String, dynamic>.from(assignments.first as Map)['employee_id']
            ?.toString();

    List<Map<String, dynamic>> employees;
    if (_onlineReady && _employees.isNotEmpty) {
      employees = _employees;
      // Cached authorized employee options already exist. Refresh for next
      // visit without holding this picker on HTTP.
      if (!BriskersConnectionModeController.instance.forceOffline) {
        unawaited(_offlineJobAdmin.refreshEmployees(widget.businessId)
            .catchError((Object _) => <Map<String, dynamic>>[]));
      }
    } else {
      employees = await _offlineJobAdmin.cachedEmployees(widget.businessId);
    }

    employees = await _nicknameStore.decorate(widget.businessId, employees);
    if (!mounted) return;
    if (employees.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'No employee list is saved on this device yet. Open Jobs once while online, then mechanic changes will work offline.',
          ),
        ),
      );
      return;
    }

    final selected = await showModalBottomSheet<String?>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) {
        final maxHeight = MediaQuery.sizeOf(sheetContext).height * 0.72;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(8, 0, 8, 8),
                  child: Text(
                    'Assign mechanic / employee',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                ListTile(
                  leading: const CircleAvatar(
                    child: Icon(Icons.person_off_outlined),
                  ),
                  title: const Text('Unassigned'),
                  trailing: currentId == null || currentId.isEmpty
                      ? const Icon(Icons.check, color: BriskersColors.jobs)
                      : null,
                  onTap: () => Navigator.pop(sheetContext, ''),
                ),
                const Divider(),
                ...employees.map((employee) {
                  final position =
                      employee['position_name']?.toString() ?? 'Employee';
                  final roleStyle = employeeRoleStyle(position);
                  final id = employee['id']?.toString() ?? '';
                  return ListTile(
                    leading: CircleAvatar(
                      backgroundColor:
                          roleStyle.color.withValues(alpha: 0.14),
                      child: Icon(roleStyle.icon, color: roleStyle.color),
                    ),
                    title: Text(EmployeeNicknameStore.displayName(employee)),
                    subtitle: Text(
                      employee['nickname']?.toString().isNotEmpty == true
                          ? '${employee['name']} • $position'
                          : position,
                    ),
                    trailing: id == currentId
                        ? const Icon(Icons.check, color: BriskersColors.jobs)
                        : null,
                    onTap: () => Navigator.pop(sheetContext, id),
                  );
                }),
              ],
            ),
          ),
        );
      },
    );

    if (selected == null) return;

    Map<String, dynamic>? employee;
    if (selected.isNotEmpty) {
      for (final row in employees) {
        if (row['id']?.toString() == selected) {
          employee = row;
          break;
        }
      }
    }

    // Older remote reads cannot repaint this Job with an assignment that
    // predates the new local SQLite/outbox commit.
    ++_loadEpoch;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _offlineJobAdmin.queueAssignment(
        widget.businessId,
        _jobId,
        employeeId: selected.isEmpty ? null : selected,
        employeeName: employee?['name']?.toString(),
        position: employee?['position_name']?.toString(),
      );
      if (!mounted || _contentBlocked) return;
      final assigned = selected.isNotEmpty;
      setState(() {
        _job = <String, dynamic>{
          ..._job!,
          'assigned_employee_id': assigned ? selected : null,
          'assigned_employee_name': employee?['name'],
          'assigned_employee_nickname': employee?['nickname'],
          'assigned_position': employee?['position_name'],
          'is_unassigned': !assigned,
          'assignments': assigned
              ? <Map<String, dynamic>>[
                  {
                    'employee_id': selected,
                    'employee_name': employee?['name'],
                    'position': employee?['position_name'],
                    'source': 'offline_admin',
                    'active': true,
                  },
                ]
              : <Map<String, dynamic>>[],
        };
        _busy = false;
      });
      _modalRefresh?.call();
      _scheduleJobAdminSync();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _requestJob() async {
    if (!_canRequestJob) return;
    await _run(() async {
      await _api.requestJobAssignment(widget.businessId, _jobId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Job request sent to the office.'),
          ),
        );
      }
    });
  }

  Future<void> _decideRequest(
    Map<String, dynamic> request,
    bool approve,
  ) async {
    if (!_canManage) return;
    await _run(() async {
      await _api.decideJobAssignmentRequest(
        widget.businessId,
        request['id'].toString(),
        approve: approve,
      );
    });
  }

  Future<String> _jobTextForStorage(String original) async {
    final text = original.trim();
    if (text.isEmpty || !BriskersLanguageController.instance.isSpanish) {
      return text;
    }
    if (BriskersConnectionModeController.instance.forceOffline) {
      // Do not claim that Spanish was converted while offline. The local
      // text stays intact and needs translation on a later online sync.
      return text;
    }
    final translated = await _api.translateManualDocumentText(
      widget.businessId, [text],
    );
    if (translated.length != 1 || translated.first.trim().isEmpty) {
      throw StateError('Spanish-to-English translation did not complete.');
    }
    return translated.first.trim();
  }

  /// Mileage In is shown beside Customer Complaint but stored in the same
  /// existing pre-inspection odometer, so staff do not enter it twice.
  Future<void> _editMileageIn() async {
    if (_job == null || _busy || !_canEditInspection) return;
    final businessId = widget.businessId;
    final jobId = _jobId;
    final vehicleId = _job?['vehicle_id']?.toString();
    final initial = JobMileageSummary.mileageIn(_job, _preInspection);
    final controller = TextEditingController(
      text: initial?.toString() ?? '',
    );
    ModalRoute<dynamic>? mileageInDialogRoute;
    final save = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        mileageInDialogRoute ??= ModalRoute.of(dialogContext);
        return AlertDialog(
          title: const Text('Miles In'),
          content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Odometer when vehicle arrived',
              suffixText: 'mi',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Save'),
            ),
          ],
        );
      },
    );
    final raw = controller.text.replaceAll(',', '').trim();
    await mileageInDialogRoute?.completed;
    controller.dispose();
    if (save != true || !mounted || _contentBlocked || !_canEditInspection ||
        _job == null || widget.businessId != businessId || _jobId != jobId ||
        _job?['vehicle_id']?.toString() != vehicleId) {
      return;
    }
    final parsed = num.tryParse(raw);
    if (parsed == null || parsed < 0 || !parsed.isFinite ||
        parsed > 9999999 || parsed != parsed.roundToDouble()) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Enter a valid whole-number Miles In.'),
      ));
      return;
    }
    final existingNotes = _preInspection?['notes']?.toString();
    final epoch = _loadEpoch;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final local = await _offlineInspection.saveLocalInspection(
        businessId,
        jobId,
        vehicleId: vehicleId,
        notes: existingNotes,
        odometer: parsed,
      );
      _applyLocalPreInspection(local, expectedEpoch: epoch);
      unawaited(_flushPreInspectionQueue());
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editComplaint() async {
    if (!_canQuickAdmin || _job == null || _busy) return;
    final value = await _editTextSheet(
      title: tr('customerComplaint'),
      initialValue: _job!['requested_work']?.toString() ?? '',
      hint: tr('complaintHint'),
    );
    if (value == null || _job == null) return;

    // Keep previous server Job reads from restoring an outdated complaint.
    ++_loadEpoch;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final translated = await _jobTextForStorage(value);
      await _offlineJobAdmin.queueCore(
        widget.businessId,
        _jobId,
        requestedWork: translated.isEmpty ? null : translated,
        replaceRequestedWork: true,
      );
      if (!mounted || _contentBlocked) return;
      setState(() {
        _job = <String, dynamic>{
          ..._job!,
          'requested_work': translated,
        };
        _busy = false;
      });
      _modalRefresh?.call();
      _scheduleJobAdminSync();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editWorkSummary({bool fillFromInvoice = false}) async {
    if (!_canEditWorkNotes || _busy) return;
    final visits = _job?['visits'] as List? ?? const [];
    final current = visits.isEmpty ? null : visits.first as Map;
    final initialValue = current?['work_summary']?.toString().trim() ?? '';

    if (current?['sync_state'] == 'conflict') return;
    final business = widget.businessId;
    final job = _jobId;
    final value = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (editorContext) => WorkPerformedEditorSheet(
        initialValue: initialValue,
        loadInvoiceLabor: _canSeeFinancial
            ? () => _loadInvoiceLabor(editorContext) : null,
        fillOnOpen: fillFromInvoice,
      ),
    );
    if (!mounted ||
        value == null ||
        value == initialValue ||
        business != widget.businessId ||
        job != _jobId ||
        !_canEditWorkNotes) {
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      await _offlineWorkFindings.saveLocalWorkSummary(
        business,
        job,
        workSummary: await _jobTextForStorage(value),
      );
      await _refreshLocalWorkFindings();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tr('workSavedLocally')),
            duration: const Duration(seconds: 2),
          ),
        );
      }

      unawaited(_flushWorkFindingsQueue());
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _loadInvoiceLabor(BuildContext editorContext) async {
    bool editorActive() => mounted && editorContext.mounted &&
        ModalRoute.of(editorContext)?.isCurrent == true && !_contentBlocked;
    if (!_canSeeFinancial || _contentBlocked) return null;
    final mode = BriskersConnectionModeController.instance;
    final documents = await readInvoiceLaborSource(
      onlineRead: () => _api.jobDocuments(widget.businessId, _jobId),
      cachedRead: _localDocumentsForJob,
      forceOffline: mode.forceOffline,
      forceOnline: mode.forceOnline,
    );
    if (!mounted || !editorContext.mounted || !editorActive()) return null;
    final invoices = documents.where(_isWorkInvoice).toList();
    if (invoices.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No invoice is linked to this Job.')),
      );
      return null;
    }
    final invoice = await chooseJobInvoice(
      editorContext,
      invoices: invoices,
      title: 'Choose invoice labor',
    );
    if (invoice == null || !mounted || !editorContext.mounted || !editorActive()) return null;
    final id = invoice['id']?.toString() ?? '';
    final detail = await readInvoiceLaborSource<Map<String, dynamic>?>(
      onlineRead: () => _api.documentDetail(widget.businessId, id),
      cachedRead: () => _documentDetailCache.load(widget.businessId, id),
      forceOffline: mode.forceOffline || id.startsWith('local-invoice-'),
      forceOnline: mode.forceOnline,
    );
    if (!mounted || !editorContext.mounted || !editorActive()) return null;
    if (detail == null || detail['job_id']?.toString() != _jobId ||
        !_isWorkInvoice(detail)) {
      throw StateError(
        'Connect and open this invoice before copying its labor.',
      );
    }
    return invoiceLaborWorkSummary(detail);
  }

  bool _isWorkInvoice(Map<String, dynamic> document) =>
      document['kind'] == 'invoice' &&
      !const {'void', 'voided', 'cancelled', 'canceled'}.contains(
        document['status']?.toString().trim().toLowerCase(),
      );

  Future<List<String>> _jobInvoiceWork(String business, String job) async {
    if (!_canSeeFinancial || _contentBlocked) return const [];
    final mode = BriskersConnectionModeController.instance;
    final cachedOnly = mode.forceOffline || (!_onlineReady && !mode.forceOnline);
    final documents = cachedOnly
        ? await _localDocuments.listByJob(business, job)
        : _documents;
    final work = <String>[];
    for (final invoice in documents.where(_isWorkInvoice)) {
      if (!mounted || _contentBlocked || !_canSeeFinancial ||
          business != widget.businessId || job != _jobId) {
        return const [];
      }
      final id = invoice['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      try {
        final detail = await readInvoiceLaborSource<Map<String, dynamic>?>(
          onlineRead: () => _api.documentDetail(business, id),
          cachedRead: () => _documentDetailCache.load(business, id),
          forceOffline: cachedOnly || id.startsWith('local-invoice-'),
          forceOnline: mode.forceOnline,
        );
        if (detail == null || detail['job_id']?.toString() != job ||
            (detail['business_id'] != null &&
                detail['business_id']?.toString() != business) ||
            !_isWorkInvoice(detail)) {
          continue;
        }
        work.addAll(invoiceLaborDescriptions(detail));
      } catch (_) {
        // A missing invoice cannot hide completed tasks or other invoices.
      }
    }
    return work;
  }

  String _imageMime(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }

  Future<void> _editPreInspectionDetails() async {
    final epoch = _loadEpoch;
    if (_job == null || _busy || !_canEditInspection) return;

    final mileage = TextEditingController(
      text: _preInspection?['odometer']?.toString() ??
          _job?['odometer_in']?.toString() ??
          '',
    );
    final notes = TextEditingController(
      text: _preInspection?['notes']?.toString() ?? '',
    );

    final save = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          MediaQuery.viewInsetsOf(sheetContext).bottom + 16,
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Pre-inspection',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: mileage,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration:
                    const InputDecoration(labelText: 'Miles In at check-in'),
              ),
              const SizedBox(height: 6),
              TextField(
                textCapitalization: TextCapitalization.sentences,
                inputFormatters: const [FirstLetterCapitalizationFormatter()],
                controller: notes,
                minLines: 3,
                maxLines: 6,
                decoration: const InputDecoration(
                  labelText: 'Inspection notes',
                  hintText:
                      'Existing damage, warning lights, interior condition, etc.',
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.pop(sheetContext, true),
                  child: const Text('Save'),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final noteValue = notes.text.trim();
    final odometerValue = num.tryParse(mileage.text.trim());
    mileage.dispose();
    notes.dispose();
    if (save != true) return;

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final local = await _offlineInspection.saveLocalInspection(
        widget.businessId,
        _jobId,
        vehicleId: _job?['vehicle_id']?.toString(),
        notes: noteValue,
        odometer: odometerValue,
      );
      _applyLocalPreInspection(local, expectedEpoch: epoch);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Pre-inspection saved on this device.'),
            duration: Duration(seconds: 2),
          ),
        );
      }

      unawaited(_flushPreInspectionQueue());
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addPreInspectionPhotos() async {
    final epoch = _loadEpoch;
    if (_busy || !_canEditInspection) return;

    final source = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined, color: Color(0xFF167F43)),
              title: const Text('Take photo'),
              onTap: () => Navigator.pop(sheetContext, 'camera'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined, color: Color(0xFF2468BB)),
              title: const Text('Choose from gallery'),
              onTap: () => Navigator.pop(sheetContext, 'gallery'),
            ),
          ],
        ),
      ),
    );
    if (source == null) return;

    final photos = <XFile>[];
    if (source == 'camera') {
      final photo = await _picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 88,
        maxWidth: 1920,
        maxHeight: 1920,
      );
      if (photo != null) photos.add(photo);
    } else {
      photos.addAll(
        await _picker.pickMultiImage(
          imageQuality: 88,
          maxWidth: 1920,
          maxHeight: 1920,
        ),
      );
    }
    if (photos.isEmpty) return;

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      Map<String, dynamic>? local;
      final fallbackOdometer = num.tryParse(
        _preInspection?['odometer']?.toString() ??
            _job?['odometer_in']?.toString() ??
            '',
      );

      for (final photo in photos) {
        local = await _offlineInspection.stagePhoto(
          widget.businessId,
          _jobId,
          vehicleId: _job?['vehicle_id']?.toString(),
          fallbackOdometer: fallbackOdometer,
          filename: photo.name,
          mimeType: _imageMime(photo.name),
          bytes: await photo.readAsBytes(),
        );
      }

      if (local != null) _applyLocalPreInspection(local, expectedEpoch: epoch);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              photos.length == 1
                  ? 'Photo saved on this device.'
                  : '${photos.length} photos saved on this device.',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }

      unawaited(_flushPreInspectionQueue());
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editPreInspectionPhotoNote(
    Map<String, dynamic> photo,
  ) async {
    final epoch = _loadEpoch;
    final controller = TextEditingController(
      text: photo['note']?.toString() ?? '',
    );
    final save = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Photo note'),
        content: TextField(
          textCapitalization: TextCapitalization.sentences,
          inputFormatters: const [FirstLetterCapitalizationFormatter()],
          controller: controller,
          autofocus: true,
          minLines: 2,
          maxLines: 5,
          decoration: const InputDecoration(
            hintText: 'Example: Scratch on left rear quarter panel',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    final note = controller.text.trim();
    controller.dispose();
    if (save != true) return;

    final pending = photo['upload_state']?.toString() == 'pending';
    if (pending) {
      try {
        final local = await _offlineInspection.updatePendingPhotoNote(
          widget.businessId,
          _jobId,
          photo['id'].toString(),
          note,
        );
        _applyLocalPreInspection(local, expectedEpoch: epoch);
        unawaited(_flushPreInspectionQueue());
      } catch (error) {
        if (mounted) setState(() => _error = error.toString());
      }
      return;
    }

    await _run(
      () => _api.updateJobPreInspectionPhotoNote(
        widget.businessId,
        photo['id'].toString(),
        note,
      ),
    );
  }

  Future<void> _deletePreInspectionPhoto(Map<String, dynamic> photo) async {
    final ok = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Delete photo?'),
      content: const Text('Remove this photo from the pre-inspection?'),
      actions: [TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete'))],
    ));
    if (ok == true) await _run(() => _api.deleteJobPreInspectionPhoto(widget.businessId, photo['id'].toString()));
  }

  Future<void> _addFinding() async {
    if (!_canEditFindings || _job == null || _busy) return;
    final vehicleId = _job!['vehicle_id']?.toString() ?? '';
    if (vehicleId.isEmpty) {
      setState(() => _error = tr('selectVehicleFirst'));
      return;
    }

    final controller = TextEditingController();
    var includeOnInvoice = false;
    final photos = <XFile>[];
    String? findingInputError;

    final save = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: MediaQuery.sizeOf(sheetContext).height * 0.48,
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.84,
            ),
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(20, 12, 20,
                MediaQuery.viewInsetsOf(sheetContext).bottom + 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      tr('addVehicleFinding'),
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    textCapitalization: TextCapitalization.sentences,
                    inputFormatters: const [FirstLetterCapitalizationFormatter()],
                    controller: controller,
                    autofocus: false,
                    minLines: 3,
                    maxLines: 7,
                    onChanged: (_) {
                      if (findingInputError != null) {
                        setSheetState(() => findingInputError = null);
                      }
                    },
                    decoration: InputDecoration(
                      labelText: tr('finding'),
                      hintText: tr('findingExample'),
                      errorText: findingInputError,
                    ),
                  ),
                  if (_canSeeFinancial)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(tr('includeOnInvoiceNotes')),
                      value: includeOnInvoice,
                      onChanged: (value) => setSheetState(
                        () => includeOnInvoice = value == true,
                      ),
                    ),
                  if (photos.isNotEmpty)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        photos.length == 1
                            ? '1 photo selected'
                            : '${photos.length} photos selected',
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final picked = await _picker.pickMultiImage(
                              imageQuality: 88,
                              maxWidth: 1920,
                              maxHeight: 1920,
                            );
                            if (picked.isNotEmpty) {
                              setSheetState(
                                () => photos.addAll(picked),
                              );
                            }
                          },
                          icon:
                              const Icon(Icons.photo_library_outlined, color: Colors.teal),
                          label: const Text('Gallery'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final photo = await _picker.pickImage(
                              source: ImageSource.camera,
                              imageQuality: 88,
                              maxWidth: 1920,
                              maxHeight: 1920,
                            );
                            if (photo != null) {
                              setSheetState(() => photos.add(photo));
                            }
                          },
                          icon:
                              const Icon(Icons.photo_camera_outlined, color: Colors.teal),
                          label: const Text('Camera'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.teal.shade700,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () {
                        if (controller.text.trim().isEmpty) {
                          setSheetState(() => findingInputError =
                              'Describe the finding before saving.');
                          return;
                        }
                        Navigator.pop(sheetContext, true);
                      },
                      icon: const Icon(Icons.add),
                      label: Text(tr('addFinding')),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final body = controller.text.trim();
    controller.dispose();
    if (save != true || body.isEmpty) return;

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final localFinding =
          await _offlineWorkFindings.createLocalFinding(
        widget.businessId,
        _jobId,
        vehicleId: vehicleId,
        body: await _jobTextForStorage(body),
        includeOnInvoice: includeOnInvoice,
      );
      final localFindingId = localFinding['id'].toString();

      for (final photo in photos) {
        await _offlineWorkFindings.stageFindingPhoto(
          widget.businessId,
          _jobId,
          localFindingId,
          filename: photo.name,
          mimeType: _imageMime(photo.name),
          bytes: await photo.readAsBytes(),
        );
      }

      await _refreshLocalWorkFindings();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tr('findingSavedLocally')),
            duration: const Duration(seconds: 2),
          ),
        );
      }

      unawaited(_flushWorkFindingsQueue());
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editFinding(Map<String, dynamic> finding) async {
    if (finding['can_edit'] != true || _busy) return;
    final controller = TextEditingController(
      text: finding['body']?.toString() ?? '',
    );
    final save = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          MediaQuery.viewInsetsOf(sheetContext).bottom + 16,
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  tr('editFinding'),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                textCapitalization: TextCapitalization.sentences,
                inputFormatters: const [FirstLetterCapitalizationFormatter()],
                controller: controller,
                autofocus: true,
                minLines: 3,
                maxLines: 7,
                decoration: InputDecoration(labelText: tr('finding')),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.deepOrange,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () =>
                      Navigator.pop(sheetContext, true),
                  child: const Text('Save'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final body = controller.text.trim();
    controller.dispose();
    if (save != true || body.isEmpty) return;

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      await _offlineWorkFindings.updateLocalFinding(
        widget.businessId,
        _jobId,
        finding['id'].toString(),
        body: await _jobTextForStorage(body),
      );
      await _refreshLocalWorkFindings();
      unawaited(_flushWorkFindingsQueue());
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addPhotosToFinding(
    Map<String, dynamic> finding,
  ) async {
    if (!_canEditFindings || _busy) return;
    final source = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined, color: Color(0xFF167F43)),
              title: const Text('Take photo'),
              onTap: () =>
                  Navigator.pop(sheetContext, 'camera'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined, color: Color(0xFF2468BB)),
              title: const Text('Choose from gallery'),
              onTap: () =>
                  Navigator.pop(sheetContext, 'gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.video_library_outlined),
              title: const Text('Choose video from Gallery'),
              onTap: () => Navigator.pop(sheetContext, 'video'),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;
    if (source == 'video') {
      setState(() {
        _busy = true;
        _error = null;
      });
      try {
        final video = await _picker.pickVideo(source: ImageSource.gallery);
        if (video == null || !mounted || !_canEditFindings) return;
        await _offlineWorkFindings.saveFindingVideo(
          widget.businessId,
          finding['id'].toString(),
          filename: video.name,
          source: File(video.path),
        );
        await _refreshLocalWorkFindings();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Finding video saved on this device.')),
          );
        }
      } catch (error) {
        if (mounted) setState(() => _error = error.toString());
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }

    final photos = <XFile>[];
    if (source == 'camera') {
      final photo = await _picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 88,
        maxWidth: 1920,
        maxHeight: 1920,
      );
      if (photo != null) photos.add(photo);
    } else {
      photos.addAll(
        await _picker.pickMultiImage(
          imageQuality: 88,
          maxWidth: 1920,
          maxHeight: 1920,
        ),
      );
    }
    if (photos.isEmpty) return;

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      for (final photo in photos) {
        await _offlineWorkFindings.stageFindingPhoto(
          widget.businessId,
          _jobId,
          finding['id'].toString(),
          filename: photo.name,
          mimeType: _imageMime(photo.name),
          bytes: await photo.readAsBytes(),
        );
      }

      await _refreshLocalWorkFindings();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              photos.length == 1
                  ? 'Finding photo saved on this device.'
                  : '${photos.length} Finding photos saved on this device.',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }

      unawaited(_flushWorkFindingsQueue());
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteFindingPhoto(
    Map<String, dynamic> finding,
    Map<String, dynamic> attachment,
  ) async {
    if (!_owner || _busy) return;
    final attachmentId = attachment['attachment_id']?.toString() ?? '';
    if (attachmentId.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete photo?'),
        content: const Text('Remove this picture from the finding?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final bucket =
        attachment['bucket']?.toString() ?? 'briskers-private';
    final key = attachment['key']?.toString() ?? '';

    await _run(
      () => _api.deleteVehicleFindingPhoto(
        widget.businessId,
        finding['id'].toString(),
        attachmentId,
        bucket: bucket,
        key: key,
      ),
    );
    await _attachmentCache.remove(bucket, key);
  }

  Future<void> _replaceFindingPhoto(
    Map<String, dynamic> finding,
    Map<String, dynamic> attachment,
  ) async {
    if (!_owner || _busy) return;
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined, color: Color(0xFF167F43)),
              title: const Text('Take replacement photo'),
              onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined, color: Color(0xFF2468BB)),
              title: const Text('Choose replacement from gallery'),
              onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null) return;

    final photo = await _picker.pickImage(
      source: source,
      imageQuality: 88,
      maxWidth: 1920,
      maxHeight: 1920,
    );
    if (photo == null) return;

    final attachmentId = attachment['attachment_id']?.toString() ?? '';
    await _run(() async {
      await _api.uploadVehicleFindingPhoto(
        widget.businessId,
        finding['id'].toString(),
        filename: photo.name,
        mimeType: _imageMime(photo.name),
        bytes: await photo.readAsBytes(),
      );
      if (attachmentId.isNotEmpty) {
        final bucket =
            attachment['bucket']?.toString() ?? 'briskers-private';
        final key = attachment['key']?.toString() ?? '';
        await _api.deleteVehicleFindingPhoto(
          widget.businessId,
          finding['id'].toString(),
          attachmentId,
          bucket: bucket,
          key: key,
        );
        await _attachmentCache.remove(bucket, key);
      }
    });
  }

  Future<void> _changeFindingLocally(
    Future<Map<String, dynamic>> Function() action,
  ) async {
    if (_busy || _contentBlocked) return;
    setState(() { _busy = true; _error = null; });
    _modalRefresh?.call();
    try {
      await action();
      await _refreshLocalWorkFindings();
      unawaited(_flushWorkFindingsQueue());
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) { setState(() => _busy = false); _modalRefresh?.call(); }
    }
  }

  Future<void> _addFindingToJob(Map<String, dynamic> finding) async {
    if (!_canQuickAdmin && !_canManage) return;
    await _changeFindingLocally(() => _findingActions.addToJob(
      widget.businessId, finding, _jobId));
  }

  Future<void> _removeFindingFromJob(Map<String, dynamic> finding) async {
    if (!_canQuickAdmin && !_canManage) return;
    await _changeFindingLocally(() => _findingActions.removeFromJob(
      widget.businessId, finding, _jobId));
  }

  // Resolve is a historical repair record, not an implicit assignment to
  // whichever Job happened to be open when the button was tapped.
  Future<String?> _chooseFindingResolutionJob(
    Map<String, dynamic> finding,
  ) async {
    final job = _job;
    if (job == null || !mounted) {
      return null;
    }
    final vehicleId = job['vehicle_id']?.toString() ?? '';
    final customerId = job['customer_id']?.toString() ?? '';
    if (vehicleId.isEmpty || customerId.isEmpty) {
      return null;
    }

    final foundVehicleId =
        (finding['vehicle_id'] ?? finding['_vehicle_id'])?.toString() ?? '';
    if (foundVehicleId.isNotEmpty && foundVehicleId != vehicleId) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('This finding belongs to a different vehicle.'),
      ));
      return null;
    }

    final rows = await localDatabase.customSelect(
      'SELECT id,job_number,title,status,vehicle_id FROM local_jobs '
      'WHERE business_id=? AND customer_id=? AND vehicle_id=?',
      variables: [
        Variable<String>(widget.businessId),
        Variable<String>(customerId),
        Variable<String>(vehicleId),
      ],
    ).get();
    final eligible = <String, Map<String, dynamic>>{
      for (final row in rows)
        if ((row.data['id']?.toString() ?? '').isNotEmpty)
          row.data['id'].toString(): Map<String, dynamic>.from(row.data),
    };
    // Keep the currently viewed Job usable if the local list hasn't hydrated.
    eligible[_jobId] = {
      ...job, 'id': _jobId,
      'vehicle_id': vehicleId, 'customer_id': customerId,
    };
    if (!BriskersConnectionModeController.instance.forceOffline) {
      try {
        final remote = await _api.customerServiceHistory(
          widget.businessId, customerId);
        for (final row in remote) {
          final id = row['id']?.toString() ?? '';
          if (id.isNotEmpty && row['vehicle_id']?.toString() == vehicleId) {
            eligible[id] = row;
          }
        }
      } catch (_) {
        // Existing local Jobs remain available if the network is down.
      }
    }
    final active = <Map<String, dynamic>>[];
    final historical = <Map<String, dynamic>>[];
    for (final candidate in eligible.values) {
      final id = candidate['id']?.toString() ?? '';
      if (id.isEmpty ||
          await LocalJobQuarantine.isJobBlocked(
            localDatabase, widget.businessId, id,
          ) ||
          await LocalJobRetirement.isJobBlocked(
            localDatabase, widget.businessId, id,
          )) {
        continue;
      }
      switch (findingJobChoice(candidate['status'], resolving: true)) {
        case FindingJobChoice.active:
          active.add(candidate);
        case FindingJobChoice.completedHistory:
          historical.add(candidate);
        case FindingJobChoice.unavailable:
          break;
      }
    }
    if (!mounted) {
      return null;
    }
    if (active.isEmpty && historical.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('No eligible repair Jobs found for this vehicle.'),
      ));
      return null;
    }
    Widget jobOption(
      BuildContext sheetContext,
      Map<String, dynamic> candidate,
      bool isCompleted,
    ) {
      final id = candidate['id'].toString();
      final number = candidate['job_number']?.toString() ?? '';
      final label = number.isEmpty ? 'Job' : 'Job $number';
      return ListTile(
        leading: Icon(isCompleted ? Icons.history : Icons.work_outline),
        title: Text(label),
        subtitle: Text(isCompleted
            ? 'Completed · Historical repair'
            : 'Active repair'),
        onTap: () async {
          final confirmed = await showDialog<bool>(
            context: sheetContext,
            builder: (dialogContext) => AlertDialog(
              title: const Text('Confirm resolving repair'),
              content: Text(
                'Did the work on $label actually repair this finding? '
                'This records the repair history without reopening that '
                'Job or changing any invoice, payment, or payroll.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: const Text('Confirm repair'),
                ),
              ],
            ),
          );
          if (confirmed == true && sheetContext.mounted) {
            Navigator.pop(sheetContext, id);
          }
        },
      );
    }

    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: 0.64,
          child: ListView(children: [
            const ListTile(
              title: Text('Which Job repaired this finding?',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              subtitle: Text(
                'Choose the actual repair, including completed Jobs. '
                'This does not modify a historical invoice.',
              ),
            ),
            if (active.isNotEmpty) ...[
              const ListTile(title: Text('Active Jobs')),
              for (final candidate in active)
                jobOption(sheetContext, candidate, false),
            ],
            if (historical.isNotEmpty) ...[
              const Divider(),
              const ListTile(title: Text('Completed Jobs — repair history')),
              for (final candidate in historical)
                jobOption(sheetContext, candidate, true),
            ],
          ]),
        ),
      ),
    );
  }

  Future<void> _resolveFinding(Map<String, dynamic> finding) async {
    if (!_canQuickAdmin && !_canManage) return;
    if ((finding['_finding_action_error']?.toString() ?? '').isNotEmpty ||
        finding['sync_state'] == 'conflict') {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('A prior finding change needs sync verification. '
          'Review Settings > Local database & sync; no duplicate action was sent.'),
      ));
      return;
    }
    final repairJobId = await _chooseFindingResolutionJob(finding);
    if (repairJobId == null || !mounted) {
      return;
    }
    await _changeFindingLocally(() => _findingActions.resolve(
      widget.businessId, finding, repairJobId));
  }

  Future<void> _reopenFinding(Map<String, dynamic> finding) async {
    if (!_canQuickAdmin && !_canManage) return;
    await _changeFindingLocally(() => _findingActions.reopen(widget.businessId, finding));
  }

  Future<void> _setFindingInvoiceFlag(Map<String, dynamic> finding, bool include) async {
    if (!_canSeeFinancial) return;
    await _changeFindingLocally(() => _findingActions.setInvoiceFlag(widget.businessId, finding, include));
  }

  Future<void> _deleteFinding(Map<String, dynamic> finding) async {
    if (!_owner || !_onlineReady || _busy ||
        finding['id'].toString().startsWith('local-finding-') ||
        finding['row_version'] == null || finding['sync_state'] == 'conflict') {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete finding?'),
        content: const Text(
          'Delete this finding permanently? Normally a repaired issue should be marked Resolved instead.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(() => _api.deleteVehicleFinding(
          widget.businessId,
          finding['id'].toString(),
        ));
  }

  Future<void> _createEstimate() async {
    if (!_canSeeFinancial) return;
    String? id;
    await _run(() async {
      id = await _offlineDocumentDraft.createEstimate(
              widget.businessId,
              _jobId,
            );
    });
    if (!mounted || id == null) return;
    await _openDocument(id!);
  }

  Future<void> _importIdentifixEstimate() async {
    if (!_canSeeFinancial || _job == null) return;

    final customerName =
        _job!['customer_name']?.toString().trim() ?? 'Customer';
    final vehicle = _job!['vehicle']?.toString().trim() ?? '';

    final documentId = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => IdentifixEstimateImportScreen(
          businessId: widget.businessId,
          jobId: _jobId,
          customerName: customerName,
          vehicle: vehicle,
        ),
      ),
    );

    if (!mounted || documentId == null || documentId.isEmpty) return;
    await _load();
    if (!mounted) return;
    await _openDocument(documentId);
  }

  Future<void> _createInvoice() async {
    if (!_canSeeFinancial || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? id;
    try {
      id = BriskersConnectionModeController.instance.forceOffline
          ? await _offlineDocumentDraft.createQuickInvoice(widget.businessId,
              existingJobId:_jobId,
              customerId:_job?['customer_id']?.toString() ?? '',
              customerName:_job?['customer_name']?.toString() ?? 'Customer',
              vehicleId:_job?['vehicle_id']?.toString(),
              vehicleLabel:(_job?['vehicle_label'] ?? _job?['vehicle'])?.toString())
          : await _api.createInvoice(widget.businessId, _jobId);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    // Do not wait for a full Job refresh before showing a saved new invoice.
    await _openDocument(id, freshlyCreated: true);
  }

  Future<void> _addPayment() async {
    if (_busy || _contentBlocked || !canOpenJobInvoicePayment(widget.roleCode)) {
      return;
    }
    setState(() => _busy = true);
    try {
      final opened = await openJobInvoicePayment(
        context,
        businessId: widget.businessId,
        jobId: _jobId,
        roleCode: widget.roleCode,
        documents: _onlineReady ? _documents : null,
      );
      if (opened && mounted && !_contentBlocked) await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openDocument(String documentId, {
    bool freshlyCreated = false,
  }) async {
    Map<String, dynamic>? selected;
    for (final row in _documents) {
      if (row['id']?.toString() == documentId) {
        selected = Map<String, dynamic>.from(row);
        break;
      }
    }
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => JobDocumentScreen(
          sharedBottomNavigationBar: widget.bottomNavigationBar,
          roleCode: widget.roleCode,
          businessId: widget.businessId,
          documentId: documentId,
          initialDocumentSummary: selected,
          freshlyCreated: freshlyCreated,
          isOwner: _owner,
          canManageExpenses: <String>{
            'owner',
            'manager',
            'office',
          }.contains(widget.roleCode),
        ),
      ),
    );
    if (mounted) unawaited(_load());
  }


  List<Map<String, dynamic>> _availableStatuses() => ownerJobStatuses(_statuses);

  Widget _statusControl() {
    final color = operationalJobStatusColor(
      _job?['status']?.toString(),
      _job?['status_color']?.toString(),
    );
    final icon = jobStatusIcon(_job?['status_icon']?.toString());
    final name = jobStatusLabel(
      _job?['status']?.toString(),
      _job?['status_name']?.toString() ?? 'Status',
    );

    final child = Container(
      margin: const EdgeInsets.only(right: 10),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 17),
          const SizedBox(width: 5),
          Text(
            name,
            style: TextStyle(
              color: color,
              fontSize: 11.8,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (_canQuickAdmin) ...[
            const SizedBox(width: 2),
            Icon(Icons.keyboard_arrow_down, color: color, size: 17),
          ],
        ],
      ),
    );

    if (!_canQuickAdmin || _busy) return child;

    return PopupMenuButton<String>(
      tooltip: 'Change job status',
      padding: EdgeInsets.zero,
      onSelected: _changeStatus,
      itemBuilder: (context) => _availableStatuses().map((status) {
        final itemColor = colorFromHex(status['color_hex']?.toString());
        return PopupMenuItem<String>(
          value: status['code']?.toString(),
          child: Row(
            children: [
              Icon(
                jobStatusIcon(status['icon_key']?.toString()),
                color: itemColor,
              ),
              const SizedBox(width: 8),
              Text(status['name']?.toString() ?? ''),
            ],
          ),
        );
      }).toList(),
      child: child,
    );
  }

  String? _completedPaymentLabel() {
    if (_job?['status']?.toString() != 'completed') return null;

    final invoices = _documents
        .where((row) => row['kind']?.toString() == 'invoice')
        .toList();
    if (invoices.isEmpty) return 'Invoice needed';

    num total = 0;
    num paid = 0;
    num pending = 0;
    for (final invoice in invoices) {
      total += num.tryParse(invoice['total_amount']?.toString() ?? '') ?? 0;
      paid += num.tryParse(invoice['paid_amount']?.toString() ?? '') ?? 0;
      pending +=
          num.tryParse(invoice['pending_payment']?.toString() ?? '') ?? 0;
    }

    // No payment proof on a zero-total or malformed invoice.
    if (total <= 0) return null;
    if (paid >= total - 0.005) return 'Paid';
    if (pending > 0 && paid + pending >= total - 0.005) {
      return 'Paid';
    }
    return 'Awaiting payment';
  }

  Widget _completedPaymentBanner() {
    // Use the already synchronized Jobs-list payment state during local-first
    // paint, so "Paid" is visible immediately for a saved paid Job (J-30).
    // The online invoice graph can subsequently correct a genuinely changed
    // status, but the initial render never invents one from empty documents.
    final saved = savedJobFinancialStatus(
      _job?['payment_state'] ?? widget.initialJobSummary?['payment_state'],
    );
    final status = saved ?? (_onlineReady ? _completedPaymentLabel() : null);
    return JobFinancialStatusCard(
      status: status,
      offline: BriskersConnectionModeController.instance.forceOffline,
    );
  }

  Future<void> _openJobCustomer() async {
    final savedCustomerId = _job?['customer_id']?.toString() ?? '';
    final customerId = await LocalCustomerNavigationIdentity(localDatabase).customer(
      widget.businessId, savedCustomerId,
      localJobId: _onlineReady ? null : (_job?['id']?.toString() ?? widget.jobId),
    );
    if (customerId.isEmpty || !mounted) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => CustomerDetailScreen(
          businessId: widget.businessId,
          customerId: customerId,
          roleCode: widget.roleCode,
          sharedBottomNavigationBar: widget.bottomNavigationBar,
        ),
      ),
    );
    if (mounted) unawaited(_load());
  }

  Widget _summaryCard({
    required String customerName,
    required String vehicle,
    required String vin,
    required String jobTitle,
    required Map<String, dynamic>? assignment,
  }) {
    final preferredNickname =
        _job?['assigned_employee_nickname']?.toString().trim() ?? '';
    final employeeName = preferredNickname.isNotEmpty
        ? preferredNickname
        : (assignment == null
            ? 'Unassigned'
            : assignment['employee_name']?.toString() ?? 'Assigned');
    final employeePosition =
        assignment?['position']?.toString() ?? 'Mechanic';
    final roleStyle = employeeRoleStyle(employeePosition);
    final statusColor = operationalJobStatusColor(
      _job?['status']?.toString(),
      _job?['status_color']?.toString(),
    );
    final cardTint = _owner && OwnerPayrollScreen.enabled
        ? const Color(0xFFFAFBFE)
        : Color.alphaBlend(statusColor.withValues(alpha: 0.12),
            const Color(0xFFFCFCFB));

    Widget infoRow({
      required IconData icon,
      required Color color,
      required String label,
      required String value,
      String? subtitle,
      bool problemFlag = false,
      bool showChevron = false,
      VoidCallback? onTap,
    }) {
      final enabled = onTap != null && !_busy;
      return InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(7, 5, 5, 5),
          child: Row(
            children: [
              CustomerIdentityMarker(
                flagged: problemFlag,
                icon: CircleAvatar(
                  radius: 18,
                  backgroundColor: color.withValues(alpha: 0.13),
                  child: Icon(icon, color: color, size: 21),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontSize: 12.8,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (subtitle != null && subtitle.isNotEmpty)
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 11.5,
                        ),
                      ),
                  ],
                ),
              ),
              if (enabled || showChevron)
                const Icon(Icons.chevron_right, size: 22),
            ],
          ),
        ),
      );
    }

    Widget bottomCell({
      required IconData icon,
      required Color color,
      required String label,
      required String value,
      VoidCallback? onTap,
    }) {
      final enabled = onTap != null && !_busy;
      return InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 5),
          child: Row(
            children: [
              Icon(icon, color: color, size: 24),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontSize: 12.8,
                      ),
                    ),
                    Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              if (enabled) const Icon(Icons.chevron_right, size: 20),
            ],
          ),
        ),
      );
    }

    final linkedInvoices = _documents.where(
      (row) => row['kind'] == 'invoice' && row['id'] is String,
    ).toList();

    Widget invoiceChip(Map<String, dynamic> invoice) => ActionChip(
      backgroundColor: const Color(0xFFE6F4F1),
      labelStyle: const TextStyle(
        color: Color(0xFF07594D), fontWeight: FontWeight.w800),
      avatar: const Icon(Icons.receipt_long_outlined,
        size: 17, color: Color(0xFF07594D)),
      label: Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(child: Text(invoice['document_number'] == null
            ? 'Open invoice' : 'Invoice #${invoice['document_number']}',
          softWrap: true,
          style: const TextStyle(fontSize: 17,
            fontWeight: FontWeight.w900, color: Color(0xFF07594D)))),
      ]),
      onPressed: _busy ? null : () => _openDocument(invoice['id'] as String),
    );

    return Container(
      decoration: BoxDecoration(
        color: cardTint,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _owner && OwnerPayrollScreen.enabled
            ? const Color(0xFFC7CDDA)
            : statusColor.withValues(alpha: 0.24)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: Align(
                alignment: Alignment.centerRight,
                child: FractionallySizedBox(
                  widthFactor: 0.72,
                  heightFactor: 0.82,
                  child: Opacity(
                    opacity: 0.18,
                    child: Image.asset(
                      'assets/job_car_watermark.png',
                      fit: BoxFit.contain,
                      alignment: Alignment.centerRight,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(11, 7, 11, 7),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                infoRow(
                  icon: Icons.person_outline,
                  color: statusColor,
                  label: 'Customer',
                  value: customerName.isEmpty ? 'Customer' : customerName,
                  problemFlag: _job?['customer_problem_flag'] == true,
                  onTap: _openJobCustomer,
                ),
                Divider(
                  height: 1,
                  color: statusColor.withValues(alpha: 0.20),
                ),
                infoRow(
                  icon: Icons.directions_car_outlined,
                  color: statusColor,
                  label: 'Vehicle',
                  value: vehicle.isEmpty ? 'No vehicle' : vehicle,
                  subtitle:
                      vin.isEmpty ? 'VIN: Not entered' : 'VIN: $vin',
                  onTap: _canManage || _canEditVehicleLocally
                      ? _changeVehicle : null,
                  showChevron: _showVehicleChevron,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(52, 0, 8, 5),
                  child: JobMileageRow(
                    mileageIn: JobMileageSummary.mileageIn(_job, _preInspection),
                    mileageOut: _mileageOutVehicleId ==
                            _job?['vehicle_id']?.toString()
                        ? _mileageOut : null,
                    onEditIn: _canEditInspection && !_busy
                        ? _editMileageIn : null,
                    onOpenOut: _canSeeFinancial && !_busy &&
                            _job?['_first_frame_only'] != true
                        ? _openMileageOutInvoice : null,
                  ),
                ),
                Divider(
                  height: 1,
                  color: statusColor.withValues(alpha: 0.20),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal:6, vertical:6),
                  child: LayoutBuilder(builder:(context,constraints) {
                    final invoice=_canSeeFinancial && linkedInvoices.isNotEmpty
                      ? Align(alignment:Alignment.centerLeft,child:invoiceChip(linkedInvoices.first))
                      : InkWell(onTap:_canManage && !_busy?_changeJobTitle:null,child:Text(jobTitle.isEmpty?'No linked invoice saved':jobTitle));
                    if(!(OwnerPayrollScreen.enabled && _owner))return invoice;
                    final mechanic=JobTasksAccess(business:widget.businessId,job:_jobId,initialJob:_job,selectorOnly:true,revision:_loadEpoch,onChanged:()=>unawaited(_load()),onHours:(estimated,actual){if(mounted && _taskEstimatedMinutes!=estimated)setState(()=>_taskEstimatedMinutes=estimated);});
                    if(constraints.maxWidth*.6<180*MediaQuery.textScalerOf(context).scale(1)) {
                      return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[invoice,const SizedBox(height:6),mechanic]);
                    }
                    return Row(children:[Expanded(flex:3,child:invoice),const SizedBox(width:8),Expanded(flex:2,child:mechanic)]);
                  }),
                ),
                if (_canSeeFinancial)
                  for (final extra in linkedInvoices.skip(1))
                    Align(alignment: Alignment.centerLeft, child: invoiceChip(extra)),
                if (_owner && OwnerPayrollScreen.enabled) _progressRow(),
                // In restored Owner Tasks/Payroll, one job can have several
                // mechanics and independently assigned labor hours. Repeating
                // the single Main Mechanic in the green Job summary falsely
                // suggests it is the whole allocation. Keep the lead selector
                // and per-mechanic work below in the dedicated Tasks section.
                if (!(OwnerPayrollScreen.enabled && _owner)) ...[
                const SizedBox(height: 2),
                Row(
                  children: [
                    Expanded(
                      child: bottomCell(
                        icon: roleStyle.icon,
                        color: roleStyle.color,
                        label: 'Mechanic',
                        value: employeeName,
                        onTap: _canQuickAdmin && !OwnerPayrollScreen.enabled ? _changeAssignment : null,
                      ),
                    ),
                    Container(
                      width: 1,
                      height: 48,
                      margin: const EdgeInsets.symmetric(horizontal: 7),
                      color: statusColor.withValues(alpha: 0.24),
                    ),
                    Expanded(
                      child: bottomCell(
                        icon: Icons.timer_outlined,
                        color: statusColor,
                        label: OwnerPayrollScreen.enabled?'Estimated labor':'Planned time',
                        value: OwnerPayrollScreen.enabled?(_taskEstimatedMinutes==null?'—':'${_hours(_taskEstimatedMinutes!/60)} hr'):'${_hours(_job!['planned_hours'])} hr',
                        onTap: _canQuickAdmin && !OwnerPayrollScreen.enabled ? _changePlannedHours : null,
                      ),
                    ),
                  ],
                ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showFindingPhoto(
    Map<String, dynamic> attachment,
  ) async {
    File? file;

    final localPath =
        attachment['local_file_path']?.toString() ?? '';
    if (localPath.isNotEmpty) {
      final localFile = File(localPath);
      if (localFile.existsSync()) {
        file = localFile;
      }
    }

    if (file == null) {
      final bucket = attachment['bucket']?.toString() ?? '';
      final key = attachment['key']?.toString() ?? '';
      if (bucket.isEmpty || key.isEmpty) return;
      file = await _attachmentCache.getOrDownload(bucket, key);
    }

    if (file == null || !mounted) return;

    await showDialog<void>(
      context: context,
      barrierColor: Colors.black87,
      builder: (dialogContext) => Dialog(
        insetPadding: const EdgeInsets.all(12),
        backgroundColor: Colors.black,
        child: Stack(
          children: [
            Positioned.fill(
              child: InteractiveViewer(
                minScale: 1,
                maxScale: 5,
                child: Center(
                  child: Image.file(
                    file!,
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) => const Icon(
                      Icons.broken_image_outlined,
                      color: Colors.white70,
                      size: 56,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 6,
              right: 6,
              child: IconButton.filled(
                tooltip: 'Close photo',
                onPressed: () => Navigator.pop(dialogContext),
                icon: const Icon(Icons.close),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _findingPhotoThumbnail(
    Map<String, dynamic> finding,
    Map<String, dynamic> attachment,
  ) {
    if (FindingVideoTile.isVideo(attachment)) {
      return FindingVideoTile(attachment: attachment, size: 82);
    }
    final bucket = attachment['bucket']?.toString() ?? '';
    final key = attachment['key']?.toString() ?? '';
    final localPath =
        attachment['local_file_path']?.toString() ?? '';
    final localFile =
        localPath.isEmpty ? null : File(localPath);
    final hasLocal = localFile?.existsSync() == true;
    final uploadState =
        attachment['upload_state']?.toString() ?? 'synced';
    final waiting = uploadState != 'synced';

    Widget controls(Widget image) => SizedBox(
          width: 82,
          height: 82,
          child: Stack(
            fit: StackFit.expand,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(9),
                onTap: hasLocal ||
                        (bucket.isNotEmpty && key.isNotEmpty)
                    ? () => _showFindingPhoto(attachment)
                    : null,
                onLongPress: attachment['can_delete'] == true
                    ? () async {
                        final action = await showModalBottomSheet<String>(
                          context: context,
                          showDragHandle: true,
                          builder: (sheetContext) => SafeArea(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ListTile(
                                  leading:
                                      const Icon(Icons.sync_alt_outlined),
                                  title: const Text('Replace photo'),
                                  onTap: () =>
                                      Navigator.pop(sheetContext, 'replace'),
                                ),
                                ListTile(
                                  leading: Icon(
                                    Icons.delete_outline,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .error,
                                  ),
                                  title: Text(
                                    'Delete photo',
                                    style: TextStyle(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .error,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  onTap: () =>
                                      Navigator.pop(sheetContext, 'delete'),
                                ),
                                const SizedBox(height: 8),
                              ],
                            ),
                          ),
                        );
                        if (!mounted || action == null) return;
                        if (action == 'replace') {
                          await _replaceFindingPhoto(finding, attachment);
                        } else if (action == 'delete') {
                          await _deleteFindingPhoto(finding, attachment);
                        }
                      }
                    : null,
                child: image,
              ),
              if (waiting)
                const Positioned(
                  left: 4,
                  bottom: 4,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      shape: BoxShape.circle,
                    ),
                    child: Padding(
                      padding: EdgeInsets.all(4),
                      child: Icon(
                        Icons.cloud_upload_outlined,
                        color: Colors.white,
                        size: 15,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );

    if (hasLocal) {
      return controls(
        ClipRRect(
          borderRadius: BorderRadius.circular(9),
          child: Image.file(
            localFile!,
            width: 82,
            height: 82,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const Center(
              child: Icon(
                Icons.broken_image_outlined,
                color: Colors.deepOrange,
              ),
            ),
          ),
        ),
      );
    }

    if (bucket.isEmpty || key.isEmpty) {
      return controls(
        const Center(
          child: Icon(
            Icons.photo_outlined,
            color: Colors.deepOrange,
          ),
        ),
      );
    }

    // Keep the resolved image Future in a StatefulWidget instead of
    // recreating it each time Job status, finding counts, or a checkbox
    // rebuilds this drawer. The original file / persistent photo cache is
    // always checked first, with server fetch only when online and missing.
    // A stable identity also prevents wrong photo state if attachments reorder.
    return controls(
      ClipRRect(
        borderRadius: BorderRadius.circular(9),
        child: LocalFirstAttachmentImage(
          key: ValueKey('${widget.businessId}::$bucket::$key'),
          attachment: attachment,
          width: 82,
          height: 82,
          fit: BoxFit.cover,
        ),
      ),
    );
  }

  Widget _findingsDrawer() => _JobDrawerSurface(
    color: Colors.deepOrange,
    child: VehicleFindings(
      findings: _findings,
      jobId: _jobId,
      busy: _busy,
      canEdit: _canEditFindings,
      canManage: _canQuickAdmin || _canManage,
      canIncludeOnInvoice: _canSeeFinancial,
      onEdit: _editFinding,
      onAddPhotos: _addPhotosToFinding,
      onDelete: _owner && _onlineReady ? _deleteFinding : null,
      photoBuilder: _findingPhotoThumbnail,
      onAddToJob: _addFindingToJob,
      onRemoveFromJob: _removeFindingFromJob,
      onNotApplicable:(finding,note)=>_changeFindingLocally(()=>_findingActions.notApplicable(widget.businessId,finding,note:note)),
      onReopen: _reopenFinding,
      onResolve: _resolveFinding,
      onInvoiceChanged: _setFindingInvoiceFlag,
    ),
  );

  Future<void> _scanJobExpense() async {
    if (_busy || !_canRecordJobExpense) return;
    final job = _job;
    if (job == null) return;
    final number = job['job_number']?.toString().trim() ?? '';
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ExpenseEntryScreen(
          businessId: widget.businessId,
          jobId: _jobId,
          contextLabel: number.isEmpty ? 'This job' : 'Job $number',
          initialDirection: 'expense',
          autoScanReceipt: true,
        ),
      ),
    );
    if (changed == true) await _load();
  }

  Future<void> _addJobExpense() async {
    if (_busy || !_canRecordJobExpense) return;
    final job = _job;
    if (job == null) return;
    final number = job['job_number']?.toString().trim() ?? '';
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ExpenseEntryScreen(
          businessId: widget.businessId,
          jobId: _jobId,
          contextLabel: number.isEmpty ? 'This job' : 'Job $number',
        ),
      ),
    );
    if (changed == true) await _load();
  }

  Future<void> _addQuickJobExpense() async {
    if (_busy || !_canRecordJobExpense) return;
    final job = _job;
    if (job == null) return;

    try {
      var data = await _linkedExpensesCache.loadOptions(widget.businessId);
      if ((data['quick_templates'] as List? ?? const []).isEmpty &&
          !BriskersConnectionModeController.instance.forceOffline) {
        data = await _api.transactionOptions(widget.businessId);
      }
      final quick = List<dynamic>.from(data['quick_templates'] ?? const [])
          .map((raw) => Map<String, dynamic>.from(raw as Map))
          .where((row) => row['direction']?.toString() == 'expense')
          .toList();

      if (!mounted) return;
      if (quick.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No expense quick transactions are defined yet. Add them in Settings.',
            ),
          ),
        );
        return;
      }

      final selected = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        showDragHandle: true,
        builder: (sheetContext) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const ListTile(
                title: Text(
                  'Quick expense',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
                subtitle: Text('This expense will stay linked to this job.'),
              ),
              ...quick.map(
                (item) => ListTile(
                  leading: const Icon(
                    Icons.bolt,
                    color: BriskersColors.expenses,
                  ),
                  title: Text(item['name']?.toString() ?? ''),
                  subtitle: Text(
                    <String>[
                      if ((item['vendor']?.toString() ?? '').isNotEmpty)
                        item['vendor'].toString(),
                      item['category']?.toString() ?? '',
                      item['account']?.toString() ?? '',
                    ].where((value) => value.isNotEmpty).join(' • '),
                  ),
                  onTap: () => Navigator.pop(sheetContext, item),
                ),
              ),
            ],
          ),
        ),
      );
      if (selected == null || !mounted) return;

      final number = job['job_number']?.toString().trim() ?? '';
      final changed = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => ExpenseEntryScreen(
            businessId: widget.businessId,
            jobId: _jobId,
            contextLabel: number.isEmpty ? 'This job' : 'Job $number',
            initialDirection: 'expense',
            quickTemplate: selected,
          ),
        ),
      );
      if (changed == true) await _load();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _deleteUnusedJob() async {
    if (!_owner || _busy) return;
    setState(() { _busy=true; _error=null; });
    try {
      // Deletion keeps the originally selected identity. A stale alias route
      // must never turn an attempted duplicate deletion into original deletion.
      final deleted=await deleteOwnerLocalJob(context,businessId:widget.businessId,
        jobId:widget.jobId,label:_job?['job_number']?.toString() ?? 'Job');
      if(deleted && mounted) Navigator.pop(context,true);
    } catch(error) {
      if(mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Unable to delete Job: $error')));
    } finally { if(mounted) setState(()=>_busy=false); }
  }

  Future<void> _showNewMenu() async {
    final size = MediaQuery.sizeOf(context);
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        size.width - 260,
        size.height - 430,
        18,
        92,
      ),
      items: [
        if (_canEditFindings)
          const PopupMenuItem(
            value: 'inspection',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.camera_alt_outlined),
              title: Text('Pre-inspection'),
            ),
          ),
        if (_canEditFindings)
          const PopupMenuItem(
            value: 'finding',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.add_circle_outline),
              title: Text('New finding'),
            ),
          ),
        if (_canSeeFinancial)
          const PopupMenuItem(
            value: 'estimate',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.request_quote_outlined,
                color: BriskersColors.estimates,
              ),
              title: Text('New estimate'),
            ),
          ),
        if (_canSeeFinancial)
          const PopupMenuItem(
            value: 'identifix',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.document_scanner_outlined,
                color: Color(0xFF6B7280),
              ),
              title: Text('Import from Identifix'),
            ),
          ),
        if (_canSeeFinancial)
          const PopupMenuItem(
            value: 'invoice',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.receipt_long_outlined,
                color: BriskersColors.invoices,
              ),
              title: Text('New invoice'),
            ),
          ),
        if (canOpenJobInvoicePayment(widget.roleCode))
          const PopupMenuItem(
            value: 'payment',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.payments_outlined,
                color: BriskersColors.invoices,
              ),
              title: Text('Add Payment'),
            ),
          ),
        if (_canSeeFinancial && _canManage) const PopupMenuDivider(),
        if (_canRecordJobExpense)
          const PopupMenuItem(
            value: 'expense',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.add_card_outlined,
                color: BriskersColors.expenses,
              ),
              title: Text('New expense'),
            ),
          ),
        if (_canRecordJobExpense)
          const PopupMenuItem(
            value: 'quick_expense',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.bolt, color: BriskersColors.expenses),
              title: Text('Quick expense'),
            ),
          ),
      ],
    );

    if (choice == 'inspection') {
      if (_preInspection == null) await _editPreInspectionDetails();
      if (mounted) await _openSectionModal('inspection');
    }
    if (choice == 'finding') await _addFinding();
    if (choice == 'estimate') await _createEstimate();
    if (choice == 'identifix') await _importIdentifixEstimate();
    if (choice == 'invoice') await _createInvoice();
    if (choice == 'payment') await _addPayment();
    if (choice == 'expense') await _addJobExpense();
    if (choice == 'quick_expense') await _addQuickJobExpense();
  }

  Future<void> _openExpense(String transactionId) async {
    // Job Expenses already displays its cached row while offline.
    // Pass that row to the same expense-detail fallback as the main list.
    Map<String, dynamic>? cached;
    for (final expense in _jobExpenses) {
      if (expense['id']?.toString() == transactionId) {
        cached = Map<String, dynamic>.from(expense);
        break;
      }
    }
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => ExpenseDetailScreen(
          businessId: widget.businessId,
          transactionId: transactionId,
          roleCode: widget.roleCode,
          // Safe as read-only preview in both Auto and Force Offline.
          cachedDetail: cached,
          allowRecurring:
              widget.roleCode == 'owner' || widget.roleCode == 'manager',
          canDeleteTransaction: widget.roleCode == 'owner',
        ),
      ),
    );
    await _load();
  }

  Future<void> _editJobExpense(String transactionId) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ExpenseEntryScreen(
          businessId: widget.businessId,
          editTransactionId: transactionId,
        ),
      ),
    );
    if (changed == true && mounted) await _load();
  }

  Future<void> _deleteJobExpense(String transactionId) async {
    if (_busy || !_owner) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete expense?'),
        content: const Text(
          'This expense will be removed from normal views and from this job.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(
      () => _api.voidManualTransaction(
        widget.businessId,
        transactionId,
      ),
    );
  }

  Future<void> _showJobExpenseActions(String transactionId) async {
    if (!_canManage || transactionId.isEmpty) return;

    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Edit expense'),
              onTap: () => Navigator.pop(sheetContext, 'edit'),
            ),
            if (_owner) ...[
              const Divider(height: 1),
              ListTile(
                leading: const Icon(
                  Icons.delete_outline,
                  color: Colors.red,
                ),
                title: const Text(
                  'Delete expense',
                  style: TextStyle(color: Colors.red),
                ),
                onTap: () => Navigator.pop(sheetContext, 'delete'),
              ),
            ],
            const SizedBox(height: 8),
          ],
        ),
      ),
    );

    if (!mounted || action == null) return;
    if (action == 'edit') await _editJobExpense(transactionId);
    if (action == 'delete') await _deleteJobExpense(transactionId);
  }

  Widget _jobExpensesDrawer() {
    Widget actions() => JobExpenseActions(
      onAdd: _addJobExpense, onQuick: _addQuickJobExpense, busy: _busy,
    );
    if (_jobExpenses.isEmpty) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_canRecordJobExpense) actions(),
        Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          _showingLocal && !_linkedExpensesCached
              ? 'No expense history is saved for this job on this device yet. '
                  'You can add an expense offline.'
              : 'No expenses are linked to this job yet.',
        ),
      ),
      ]);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_canRecordJobExpense) actions(),
        ..._jobExpenses.map((expense) {
          final id = expense['id']?.toString() ?? '';
          final vendor = expense['counterparty']?.toString().trim() ?? '';
          final category = expense['category']?.toString().trim() ?? '';
          final remarks = expense['remarks']?.toString().trim() ?? '';
          final date = expense['transaction_date']?.toString().trim() ?? '';
          final receiptCount =
              int.tryParse(expense['receipt_count']?.toString() ?? '') ?? 0;

          return Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              contentPadding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              minVerticalPadding: 6,
              leading: CircleAvatar(
                radius: 20,
                backgroundColor:
                    const Color(0xFFC62828).withValues(alpha: 0.10),
                child: const Icon(
                  Icons.north_east,
                  color: Color(0xFFC62828),
                  size: 22,
                ),
              ),
              title: Text(
                vendor.isEmpty ? 'Expense' : vendor,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16,
                  height: 1.15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              subtitle: Text(
                <String>[
                  if (remarks.isNotEmpty) remarks,
                  if (category.isNotEmpty || date.isNotEmpty)
                    <String>[
                      if (category.isNotEmpty) category,
                      if (date.isNotEmpty) date,
                    ].join(' • '),
                  if (receiptCount > 0)
                    receiptCount == 1
                        ? '1 receipt photo'
                        : '$receiptCount receipt photos',
                ].join('\n'),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.25,
                ),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '-${_money(expense['amount'])}',
                    style: const TextStyle(
                      color: Color(0xFFC62828),
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(width: 6),
                  const Icon(Icons.chevron_right),
                ],
              ),
              onTap: id.isEmpty ? null : () => _openExpense(id),
              onLongPress: id.isEmpty || !_canManage
                  ? null
                  : () => _showJobExpenseActions(id),
            ),
          );
        }),
      ],
    );
  }

  Widget _profitabilityDrawer() {
    if (!_owner) {
      return const Text('Profitability is available to the owner only.');
    }
    final report = _localProfitability;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_canRecordJobExpense) JobExpenseActions(
        onAdd: _addJobExpense, onQuick: _addQuickJobExpense, busy: _busy,
      ),
      if (report != null) LocalJobProfitabilityView(
        report: report, onExpense: _openExpense,
      ) else Padding(
        padding: const EdgeInsets.all(16),
        child: Text(_profitabilityLoading ? 'Reading saved job figures…' :
          (_profitabilityError ?? 'No saved job figures are available.')),
      ),
      OutlinedButton.icon(
        onPressed: _profitabilityLoading ? null : _reloadProfitability,
        icon: const Icon(Icons.refresh), label: const Text('Refresh local figures'),
      ),
    ]);
  }

  Widget _complaintDrawer(String complaint) {
    final mileageIn = _preInspection?['odometer'] ?? _job?['odometer_in'];
    return _JobDrawerSurface(
      color: BriskersColors.customers,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              complaint.isEmpty
                  ? 'No customer complaint entered.'
                  : complaint,
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                const Icon(Icons.speed_outlined, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    mileageIn == null
                        ? 'Miles In: Not entered'
                        : 'Miles In: ${mileageIn.toString()} mi',
                  ),
                ),
                if (_canEditInspection)
                  IconButton(
                    tooltip: 'Edit Miles In',
                    onPressed: _busy ? null : _editMileageIn,
                    icon: const Icon(Icons.edit_outlined, size: 19),
                  ),
              ],
            ),
            if (_canQuickAdmin) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: _busy ? null : _editComplaint,
                  icon: Icon(
                    complaint.isEmpty
                        ? Icons.add_circle_outline
                        : Icons.edit_outlined,
                  ),
                  label: Text(complaint.isEmpty ? 'Add' : 'Edit'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _workPerformedDrawer(
    String workSummary,
    Map<String, dynamic>? currentVisit,
  ) {
    final syncState =
        currentVisit?['sync_state']?.toString() ?? 'synced';
    final waiting = syncState == 'pending' && workSummary.isNotEmpty;
    final conflict = syncState == 'conflict';

    return _JobDrawerSurface(
      color: BriskersColors.jobs,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (conflict)
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                    color:
                        Colors.orange.withValues(alpha: 0.45),
                  ),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, size: 18),
                    SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        'Sync conflict • local Work Performed is preserved',
                        style:
                            TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
              )
            else if (waiting)
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color:
                      BriskersColors.jobs.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.cloud_upload_outlined, size: 18),
                    SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        'Saved locally • waiting to sync',
                        style:
                            TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
              ),
            Text(
              workSummary.isEmpty ? tr('jobWorkNotesEmpty') : workSummary,
              style: const TextStyle(fontSize: 16, height: 1.45),
            ),
            if (_canEditWorkNotes) ...[
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                children: [
                  if (_canSeeFinancial)
                    TextButton.icon(
                      onPressed: _busy || conflict ? null : () => _editWorkSummary(fillFromInvoice: true),
                      icon: const Icon(Icons.receipt_long_outlined),
                      label: const Text('Copy billed labor to notes'),
                    ),
                  TextButton.icon(
                    onPressed: _busy || conflict ? null : _editWorkSummary,
                    icon: Icon(workSummary.isEmpty ? Icons.add_circle_outline : Icons.edit_outlined),
                    label: Text(
                      tr(workSummary.isEmpty ? 'jobWorkNotesAdd' : 'jobWorkNotesEdit'),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _workHistoryDrawer(
    Future<List<Map<String, dynamic>>> completedWork,
    Future<List<String>> invoiceWork,
    VoidCallback returnToJob,
  ) {
    final jobNumber = _job?['job_number']?.toString().trim() ?? '';
    final vehicle = _job?['vehicle']?.toString().trim() ?? '';
    final documents = _canSeeFinancial
        ? _documents.where((row) => row['kind'] == 'invoice' &&
            (row['id']?.toString().isNotEmpty ?? false)).toList()
        : const <Map<String, dynamic>>[];
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: completedWork,
      builder: (context, snapshot) {
        if (_contentBlocked || _job == null) return const SizedBox.shrink();
        final tasks = <String, List<Map<String, dynamic>>>{};
        for (final row in snapshot.data ?? const <Map<String, dynamic>>[]) {
          final taskId = row['task_id']?.toString() ?? '';
          if (taskId.isNotEmpty) {
            tasks.putIfAbsent(taskId, () => []).add(row);
          }
        }
        final work = [
          for (final group in tasks.values)
            [
              group.first['description']?.toString().trim() ?? '',
              for (final row in group) _completedWorkDetails(row),
            ].where((text) => text.isNotEmpty).join('\n'),
        ].where((text) => text.isNotEmpty).toList();
        final latest = DateTime.tryParse(
          snapshot.data?.firstOrNull?['completed_date']?.toString() ?? '',
        );
        return FutureBuilder<List<String>>(
          future: invoiceWork,
          builder: (context, invoiceSnapshot) {
            String descriptionKey(String text) => text
                .trim()
                .toLowerCase()
                .replaceAll(RegExp(r'\s+'), ' ')
                .replaceFirst(RegExp(r'[.!?]+$'), '');
            final seen = tasks.values
                .map((group) => descriptionKey(group.first['description']?.toString() ?? ''))
                .toSet();
            final pending = _canSeeFinancial
                ? (invoiceSnapshot.data ?? const <String>[])
                    .where((description) => seen.add(descriptionKey(description)))
                    .toList()
                : const <String>[];
            return CustomerServiceVisitCard(
              key: ValueKey('job-completed-work-$_jobId'),
              date: latest == null
                  ? 'Work log'
                  : DateFormat.yMMMd().format(latest.toLocal()),
              jobNumber: jobNumber.isEmpty ? 'Job' : jobNumber,
              vehicle: vehicle.isEmpty ? 'Vehicle not recorded' : vehicle,
              status: _job?['status']?.toString() ?? 'open',
              completed: work,
              pending: pending,
              onJob: returnToJob,
              invoices: [
                for (final invoice in documents)
                  (
                    number: invoice['document_number'] == null
                        ? 'Invoice' : 'Invoice #${invoice['document_number']}',
                    open: () => _openDocument(invoice['id'].toString()),
                  ),
              ],
              initiallyExpanded: true,
              emptyMessage: snapshot.connectionState != ConnectionState.done ||
                  invoiceSnapshot.connectionState != ConnectionState.done
                  ? 'Loading saved work…'
                  : snapshot.hasError || invoiceSnapshot.hasError
                      ? 'Saved work could not be read.'
                      : 'No work descriptions are saved for this job.',
            );
          },
        );
      },
    );
  }

  String _completedWorkDetails(Map<String, dynamic> row) {
    final name = row['mechanic']?.toString().trim() ?? '';
    final minutes = row['actual_minutes'];
    final date = DateTime.tryParse(row['completed_date']?.toString() ?? '');
    return [
      if (name.isNotEmpty) name,
      if (minutes is int && minutes > 0) '${(minutes / 60).toStringAsFixed(2)} hrs',
      if (date != null) DateFormat.yMMMd().format(date.toLocal()),
    ].join(' · ');
  }

  Widget _documentsDrawer() {
    return _JobDrawerSurface(
      color: BriskersColors.invoices,
      child: _documents.isEmpty
          ? const Padding(
              padding: EdgeInsets.all(16),
              child: Text('No estimate or invoice linked yet.'),
            )
          : Column(
              children: _documents.map((document) {
                final estimate = document['kind']?.toString() == 'estimate';
                final color = estimate
                    ? BriskersColors.estimates
                    : BriskersColors.invoices;
                final number = document['document_number']?.toString() ?? '';
                return ListTile(
                  leading: CircleAvatar(
                    backgroundColor: color.withValues(alpha: 0.14),
                    child: Icon(
                      estimate
                          ? Icons.request_quote_outlined
                          : Icons.receipt_long_outlined,
                      color: color,
                    ),
                  ),
                  title: Text(
                    number.isEmpty
                        ? (estimate ? 'Estimate' : 'Invoice')
                        : (estimate
                            ? 'Estimate #$number'
                            : 'Invoice #$number'),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(_money(document['total_amount'])),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openDocument(document['id'].toString()),
                );
              }).toList(),
            ),
    );
  }

  Future<void> _showPreInspectionPhoto(
    Map<String, dynamic> photo,
  ) async {
    final localPath = photo['local_file_path']?.toString() ?? '';
    if (localPath.isNotEmpty) {
      final file = File(localPath);
      if (file.existsSync()) {
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => Dialog(
            insetPadding: const EdgeInsets.all(12),
            backgroundColor: Colors.black,
            child: Stack(
              children: [
                Positioned.fill(
                  child: InteractiveViewer(
                    minScale: 1,
                    maxScale: 5,
                    child: Center(
                      child: Image.file(
                        file,
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => const Icon(
                          Icons.broken_image_outlined,
                          color: Colors.white70,
                          size: 56,
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 6,
                  right: 6,
                  child: IconButton.filled(
                    tooltip: 'Close photo',
                    onPressed: () => Navigator.pop(dialogContext),
                    icon: const Icon(Icons.close),
                  ),
                ),
              ],
            ),
          ),
        );
        return;
      }
    }

    final bucket = photo['bucket']?.toString() ?? '';
    final key = photo['key']?.toString() ?? '';
    if (bucket.isNotEmpty && key.isNotEmpty) {
      await _showFindingPhoto(photo);
    }
  }

  Widget _preInspectionPhotoTile(Map<String, dynamic> photo) {
    final bucket = photo['bucket']?.toString() ?? '';
    final key = photo['key']?.toString() ?? '';
    final localPath = photo['local_file_path']?.toString() ?? '';
    final localFile =
        localPath.isEmpty ? null : File(localPath);
    final hasLocal = localFile?.existsSync() == true;
    final note = photo['note']?.toString().trim() ?? '';
    final captured = _dateTime(photo['captured_at']);
    final uploadState = photo['upload_state']?.toString() ?? 'synced';
    final waiting = uploadState != 'synced';

    Widget thumbnail() {
      if (hasLocal) {
        return Image.file(
          localFile!,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) =>
              const Icon(Icons.broken_image_outlined),
        );
      }

      return FutureBuilder<String>(
        future: bucket.isEmpty || key.isEmpty
            ? Future<String>.value('')
            : _api.signedAttachmentUrl(bucket, key),
        builder: (context, snapshot) {
          final url = snapshot.data ?? '';
          if (url.isEmpty) {
            return const ColoredBox(
              color: Color(0x11000000),
              child: Icon(Icons.photo_outlined),
            );
          }
          return Image.network(
            url,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) =>
                const Icon(Icons.broken_image_outlined),
          );
        },
      );
    }

    final subtitleParts = <String>[
      if (captured.isNotEmpty) captured,
      if (waiting) 'Saved locally • waiting to sync',
    ];

    return Card(
      margin: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
        leading: SizedBox(
          width: 58,
          height: 48,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: thumbnail(),
          ),
        ),
        title: Text(
          note.isEmpty ? 'No photo note' : note,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: subtitleParts.isEmpty
            ? null
            : Text(subtitleParts.join('\n')),
        onTap: hasLocal || (bucket.isNotEmpty && key.isNotEmpty)
            ? () => _showPreInspectionPhoto(photo)
            : null,
        trailing:
            (photo['can_edit_note'] == true || photo['can_delete'] == true)
                ? PopupMenuButton<String>(
                    onSelected: (value) {
                      if (value == 'note') {
                        _editPreInspectionPhotoNote(photo);
                      }
                      if (value == 'delete') {
                        _deletePreInspectionPhoto(photo);
                      }
                    },
                    itemBuilder: (_) => [
                      if (photo['can_edit_note'] == true)
                        const PopupMenuItem(
                          value: 'note',
                          child: Text('Edit note'),
                        ),
                      if (photo['can_delete'] == true)
                        const PopupMenuItem(
                          value: 'delete',
                          child: Text('Delete photo'),
                        ),
                    ],
                  )
                : null,
      ),
    );
  }

  Widget _preInspectionDrawer() {
    final data = _preInspection;
    final photos = data == null
        ? <Map<String, dynamic>>[]
        : List<dynamic>.from(data['photos'] ?? const [])
            .map((value) => Map<String, dynamic>.from(value as Map))
            .toList();
    final date = data == null ? '' : _dateTime(data['inspected_at']);
    final notes = data?['notes']?.toString().trim() ?? '';
    final odometer = data?['odometer']?.toString().trim() ?? '';
    final syncState = data?['sync_state']?.toString() ?? 'synced';
    final waitingPhotos = photos
        .where(
          (photo) =>
              (photo['upload_state']?.toString() ?? 'synced') != 'synced',
        )
        .length;
    final waiting =
        syncState == 'pending' || waitingPhotos > 0;
    final conflict = syncState == 'conflict';

    Widget syncNotice() {
      if (conflict) {
        return Container(
          margin: const EdgeInsets.fromLTRB(6, 4, 6, 8),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.orange.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: Colors.orange.withValues(alpha: 0.45),
            ),
          ),
          child: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, size: 18),
              SizedBox(width: 7),
              Expanded(
                child: Text(
                  'Sync conflict • local changes are preserved',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        );
      }

      if (waiting) {
        return Container(
          margin: const EdgeInsets.fromLTRB(6, 4, 6, 8),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0xFF6B4BC3).withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(9),
          ),
          child: const Row(
            children: [
              Icon(Icons.cloud_upload_outlined, size: 18),
              SizedBox(width: 7),
              Expanded(
                child: Text(
                  'Saved locally • waiting to sync',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        );
      }

      return const SizedBox.shrink();
    }

    return _JobDrawerSurface(
      color: const Color(0xFF6B4BC3),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (data == null)
              const Padding(
                padding: EdgeInsets.all(6),
                child: Text(
                  'No pre-inspection has been recorded for this job yet.',
                ),
              ),
            if (data != null) ...[
              syncNotice(),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5),
                child: Text(
                  <String>[
                    if (date.isNotEmpty) date,
                    if (odometer.isNotEmpty) 'Miles $odometer',
                  ].join(' • '),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              if (notes.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 8, 6, 2),
                  child: Text(notes),
                ),
              if (photos.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('No inspection photos yet.'),
                ),
              ...photos.map(_preInspectionPhotoTile),
            ],
            const SizedBox(height: 6),
            if (_canEditInspection)
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed:
                          _busy ? null : _editPreInspectionDetails,
                      icon: Icon(
                        data == null
                            ? Icons.play_arrow
                            : Icons.edit_outlined,
                      ),
                      label: Text(
                        data == null
                            ? 'Start inspection'
                            : 'Edit details',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed:
                          _busy ? null : _addPreInspectionPhotos,
                      icon: const Icon(Icons.add_a_photo_outlined),
                      label: const Text('Add photos'),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _drawerForSection(
    String key, {
    required String complaint,
    required String workSummary,
    required Map<String, dynamic>? currentVisit,
    required Future<List<Map<String, dynamic>>>? completedWork,
    required Future<List<String>>? invoiceWork,
    required VoidCallback returnToJob,
  }) {
    switch (key) {
      case 'complaint':
        return _complaintDrawer(complaint);
      case 'inspection':
        return _preInspectionDrawer();
      case 'findings':
        return _findingsDrawer();
      case 'work':
        return _workPerformedDrawer(workSummary, currentVisit);
      case 'history':
        return _workHistoryDrawer(completedWork!, invoiceWork!, returnToJob);
      case 'documents':
        return _documentsDrawer();
      case 'expenses':
        return _jobExpensesDrawer();
      default:
        return _profitabilityDrawer();
    }
  }

  String _sectionTitle(String key) {
    switch (key) {
      case 'inspection':
        return tr('preInspection');
      case 'complaint':
        return tr('jobCustomerComplaint');
      case 'findings':
        return tr('vehicleFindings');
      case 'work':
        return tr('jobWorkNotes');
      case 'history':
        return tr('jobHistory');
      case 'documents':
        return tr('jobDocuments');
      case 'expenses':
        return tr('jobExpensesTile');
      default:
        return tr('jobProfitabilityTile');
    }
  }

  IconData _sectionIcon(String key) {
    switch (key) {
      case 'inspection':
        return Icons.search;
      case 'complaint':
        return Icons.description_outlined;
      case 'findings':
        return Icons.car_repair_outlined;
      case 'work':
        return Icons.build_outlined;
      case 'history':
        return Icons.history_outlined;
      case 'documents':
        return Icons.receipt_long_outlined;
      case 'expenses':
        return Icons.payments_outlined;
      default:
        return Icons.analytics_outlined;
    }
  }

  Color _sectionColor(String key) {
    switch (key) {
      case 'inspection':
        return const Color(0xFF6B4BC3);
      case 'complaint':
        return BriskersColors.customers;
      case 'findings':
        return Colors.deepOrange;
      case 'work':
        return const Color(0xFF15988F);
      case 'history':
        return const Color(0xFF2585D8);
      case 'documents':
        return BriskersColors.invoices;
      case 'expenses':
        return const Color(0xFFC62828);
      default:
        return BriskersColors.reports;
    }
  }

  Future<void> _loadLocalProfitability(int epoch) async {
    if (!_owner || _contentBlocked) return;
    final revision = ++_profitabilityReadRevision;
    if (mounted) setState(() => _profitabilityLoading = true);
    try {
      final report = await LocalJobProfitabilityRepository(localDatabase).load(
        widget.businessId, _jobId, isOwner: _owner,
      );
      if (!_currentLoad(epoch) || revision != _profitabilityReadRevision) {
        if (mounted && revision == _profitabilityReadRevision) {
          setState(() => _profitabilityLoading = false);
        }
        return;
      }
      setState(() {
        _localProfitability = report;
        _profitabilityLoading = false;
        _profitabilityError = null;
      });
    } catch (_) {
      if (!_currentLoad(epoch) || revision != _profitabilityReadRevision) {
        if (mounted && revision == _profitabilityReadRevision) {
          setState(() => _profitabilityLoading = false);
        }
        return;
      }
      setState(() {
        _localProfitability = null;
        _profitabilityLoading = false;
        _profitabilityError = 'Saved job figures could not be read. Refresh local figures to retry.';
      });
    }
    _modalRefresh?.call();
  }

  Future<void> _reloadProfitability() async {
    final epoch = _loadEpoch;
    await _loadLocalProfitability(epoch);
    // A job refresh can finish while the report is being read. Retry the
    // current local snapshot once; no remote request or retry worker exists.
    if (mounted && !_contentBlocked && epoch != _loadEpoch) {
      await _loadLocalProfitability(_loadEpoch);
    }
  }

  Future<void> _openSectionModal(String key) async {
    if (_job == null) return;
    if (key == 'work') {
      // Work completion comes from the task ledger, not customer billing.
    }

    // The online response already contains the authoritative Job document list.
    // Never overwrite it with a potentially lagging local index when the
    // documents tile is reopened. Local recovery is for offline display only.
    if (key == 'documents' && _canSeeFinancial && !_onlineReady) {
      // Never block opening the sheet on legacy local-document recovery.
      // The existing snapshot renders immediately; new results refresh in place.
      unawaited(() async {
        try {
          final localDocuments = await _localDocumentsForJob(
            recoverLegacy: true,
          );
          if (!mounted) return;
          setState(() => _documents = localDocuments);
          _modalRefresh?.call();
        } catch (_) {
          // Keep the previous local snapshot if recovery fails.
        }
      }());
    }

    if (key == 'profit' && _owner) {
      await _reloadProfitability();
      if (!mounted) return;

    }

    if (!mounted) return;

    final sheetBusiness = widget.businessId;
    final sheetJob = _jobId;
    Future<List<Map<String, dynamic>>>? completedWork;
    Future<List<String>>? invoiceWork;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            if (_contentBlocked || widget.businessId != sheetBusiness ||
                _jobId != sheetJob) {
              return const SizedBox.shrink();
            }
            if (key == 'history') {
              completedWork ??= CompletedTaskHistory(localDatabase).read(
                sheetBusiness, job: sheetJob, wholeTasksOnly: true,
              );
              invoiceWork ??= _jobInvoiceWork(sheetBusiness, sheetJob);
            }
            _modalRefresh = () {
              if (mounted) setModalState(() {});
            };

            final visits = List<dynamic>.from(
              _job?['visits'] ?? const [],
            ).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();
            final currentVisit = visits.isEmpty ? null : visits.first;
            final complaint =
                _job?['requested_work']?.toString().trim() ?? '';
            final workSummary =
                currentVisit?['work_summary']?.toString().trim() ?? '';
            final color = _sectionColor(key);

            return FractionallySizedBox(
              heightFactor: 0.94,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 12, 10, 10),
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 22,
                          backgroundColor: color.withValues(alpha: 0.13),
                          child: Icon(
                            _sectionIcon(key),
                            color: color,
                            size: 25,
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            _sectionTitle(key),
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        if (key == 'findings' && _canEditFindings)
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.deepOrange,
                            ),
                            onPressed: _busy ? null : _addFinding,
                            icon: const Icon(Icons.add),
                            label: const Text('Add Finding'),
                          ),
                        if (key == 'expenses' && _canRecordJobExpense)
                          PopupMenuButton<String>(
                            tooltip: 'Add job expense',
                            enabled: !_busy,
                            onSelected: (value) async {
                              if (value == 'scan') await _scanJobExpense();
                              if (value == 'expense') await _addJobExpense();
                              if (value == 'quick_expense') {
                                await _addQuickJobExpense();
                              }
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(
                                value: 'scan',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                    Icons.document_scanner_outlined,
                                    color: BriskersColors.expenses,
                                  ),
                                  title: Text('Scan expense'),
                                ),
                              ),
                              PopupMenuItem(
                                value: 'expense',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                    Icons.add_card_outlined,
                                    color: BriskersColors.expenses,
                                  ),
                                  title: Text('New expense'),
                                ),
                              ),
                              PopupMenuItem(
                                value: 'quick_expense',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                    Icons.bolt,
                                    color: BriskersColors.expenses,
                                  ),
                                  title: Text('New quick expense'),
                                ),
                              ),
                            ],
                            icon: const Icon(
                              Icons.add_circle_outline,
                              color: BriskersColors.expenses,
                            ),
                          ),
                        if (key == 'documents' && _canSeeFinancial)
                          PopupMenuButton<String>(
                            tooltip: 'Create document',
                            onSelected: (value) async {
                              if (value == 'estimate') await _createEstimate();
                              if (value == 'identifix') {
                                await _importIdentifixEstimate();
                              }
                              if (value == 'invoice') await _createInvoice();
                            },
                            itemBuilder: (_) => [
                              const PopupMenuItem(
                                value: 'identifix',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                    Icons.document_scanner_outlined,
                                    color: Color(0xFF6B7280),
                                  ),
                                  title: Text('Import from Identifix'),
                                  subtitle: Text('Scan or upload printed estimate'),
                                ),
                              ),
                              const PopupMenuItem(
                                value: 'estimate',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                    Icons.request_quote_outlined,
                                    color: BriskersColors.estimates,
                                  ),
                                  title: Text(
                                    'New estimate',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      color: BriskersColors.estimates,
                                    ),
                                  ),
                                ),
                              ),
                              const PopupMenuItem(
                                value: 'invoice',
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                    Icons.receipt_long_outlined,
                                    color: BriskersColors.invoices,
                                  ),
                                  title: Text(
                                    'New invoice',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      color: BriskersColors.invoices,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            icon: const Icon(
                              Icons.add_circle_outline,
                              color: BriskersColors.invoices,
                            ),
                          ),
                        IconButton(
                          tooltip: 'Close',
                          onPressed: () => Navigator.pop(sheetContext),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 96),
                      child: _drawerForSection(
                        key,
                        complaint: complaint,
                        workSummary: workSummary,
                        currentVisit: currentVisit,
                        completedWork: completedWork,
                        invoiceWork: invoiceWork,
                        returnToJob: () => Navigator.pop(sheetContext),
                      ),
                    ),
                  ),
                  if (widget.bottomNavigationBar != null &&
                      const <String>{'history', 'documents', 'expenses', 'profit'}
                          .contains(key))
                    widget.bottomNavigationBar!,
                ],
              ),
            );
          },
        );
      },
    );

    _modalRefresh = null;
    if (mounted) await _load();
  }

  Future<void> _openJobLaborTasks() async {
    if (!_owner || !OwnerPayrollScreen.enabled) return;
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => OwnerPayrollScreen(businessId: widget.businessId, jobId: _jobId,
        sharedBottomNavigationBar: widget.bottomNavigationBar),
    ));
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) => JobQuarantineViewGuard(
    businessId: widget.businessId,
    jobId: _jobId,
    onBlocked: _blockJobContent,
    onRestored: () { unawaited(_load()); },
    child: _buildContent(context),
  );

  Widget _buildContent(BuildContext context) {
    if (_loading) {
      final preview = widget.initialJobSummary;
      return Scaffold(
        appBar: AppBar(
          backgroundColor: BriskersColors.jobs.withValues(alpha: 0.10),
          title: const Text('Job'),
        ),
        body: preview == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Card(child: ListTile(
                    leading: const Icon(Icons.build_outlined,
                        color: BriskersColors.jobs),
                    title: Text(preview['customer_name']?.toString() ?? 'Job',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: Text([
                      preview['job_number']?.toString() ?? '',
                      preview['vehicle_label']?.toString() ??
                          preview['vehicle']?.toString() ?? '',
                      preview['title']?.toString() ?? '',
                    ].where((value) => value.isNotEmpty).join(' • ')),
                  )),
                  const ListTile(
                    leading: SizedBox(width: 18, height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2)),
                    title: Text('Opening saved job details…'),
                  ),
                ],
              ),
      );
    }
    if (_job == null) {
      return Scaffold(appBar: AppBar(backgroundColor: BriskersColors.jobs.withValues(alpha: 0.10), title: const Text('Job')), body: Center(child: Text(_error ?? 'Job not found.')));
    }

    if (!_contentBlocked && _job!['_first_frame_only'] != true) {
      final label = [
        _job!['job_number']?.toString() ?? '',
        _job!['customer_name']?.toString() ?? '',
      ].where((value) => value.isNotEmpty).join(' · ');
      recordRecentView(widget.businessId, (
        kind: RecentRecordKind.job, id: _jobId, label: label,
      ));
    }

    final assignments = List<dynamic>.from(_job!['assignments'] ?? const []);
    final assignment = assignments.isEmpty ? null : Map<String, dynamic>.from(assignments.first as Map);
    final requests = List<dynamic>.from(_job!['pending_requests'] ?? const []).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();
    final visits = List<dynamic>.from(_job!['visits'] ?? const []).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();
    final currentVisit = visits.isEmpty ? null : visits.first;
    final customerName = _job!['customer_name']?.toString().trim() ?? '';
    final vehicle = _job!['vehicle']?.toString().trim() ?? '';
    final vin = _job!['vehicle_vin']?.toString().trim() ?? '';
    final jobNumber = _job!['job_number']?.toString().trim() ?? '';
    final jobTitle = _job!['title']?.toString().trim() ?? '';
    final complaint = _job!['requested_work']?.toString().trim() ?? '';
    final workSummary = currentVisit?['work_summary']?.toString().trim() ?? '';
    final unassigned = _job!['is_unassigned'] == true;
    final statusColor = operationalJobStatusColor(
      _job!['status']?.toString(),
      _job!['status_color']?.toString(),
    );
    final activeFindings = _findings.where((finding) {
      final status = finding['status']?.toString() ?? 'open';
      if (status == 'resolved' || status=='not_applicable') return false;

      final repairJobId = finding['repair_job_id']?.toString() ?? '';
      if (status == 'in_job' && repairJobId == _jobId) {
        return false;
      }

      return true;
    }).length;

    int? badge(int value) => value > 0 ? value : null;
    final complaintCount = complaint.isEmpty ? 0 : 1;
    final inspectionCount = _preInspection == null ? 0 : 1;
    final workCount = workSummary.isEmpty ? 0 : 1;

    Widget categoryTile(
      String key,
      String label,
      IconData icon,
      Color color,
      int? count,
    ) {
      return SizedBox(
        height: 94,
        child: _JobCategoryTile(
          label: label,
          icon: icon,
          color: color,
          count: count,
          onTap: () => _openSectionModal(key),
        ),
      );
    }

    final showNew = (_canEditFindings || _canManage || _canRecordJobExpense) &&
        MediaQuery.viewInsetsOf(context).bottom == 0;
    final bottomInset = widget.bottomNavigationBar == null
        ? MediaQuery.paddingOf(context).bottom
        : 0.0;

    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
      child: Scaffold(
      appBar: AppBar(
        backgroundColor: statusColor.withValues(alpha: 0.08), centerTitle: false, titleSpacing: 0,
        title: Text(jobNumber.isEmpty ? 'Job' : 'Job $jobNumber', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 20)),
        actions: [
          Center(child: _statusControl()),
          PopupMenuButton<String>(
            tooltip: 'Job menu',
            onSelected: (value) async {
              if (value == 'my_labor' && OwnerPayrollScreen.enabled &&
                  widget.roleCode == 'mechanic' && _canEditWork) {
                await Navigator.push<void>(
                  context,
                  MaterialPageRoute(builder: (_) => MechanicLaborScreen(
                    sharedBottomNavigationBar: widget.bottomNavigationBar,
                    businessId: widget.businessId, jobId: _jobId,
                  )),
                );
              }
              if (value == 'edit') await _editJob();
              if (value == 'change_customer') await _changeCustomer();
              if (value == 'assignment') await _changeAssignment();
              if (value == 'refresh') await _load();
              if (value == 'delete_unused') await _deleteUnusedJob();
            },
            itemBuilder: (_) => [
              if (OwnerPayrollScreen.enabled && widget.roleCode == 'mechanic' &&
                  _canEditWork)
                const PopupMenuItem(
                  value: 'my_labor',
                  child: Text('My labor tasks'),
                ),
              if (_canQuickAdmin)
                const PopupMenuItem(
                  value: 'edit',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.edit_outlined),
                    title: Text('Edit job'),
                  ),
                ),
              if (_canManage)
                const PopupMenuItem(
                  value: 'change_customer',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.person_search_outlined),
                    title: Text('Change customer on job'),
                  ),
                ),
              if (_canQuickAdmin && !(_owner && OwnerPayrollScreen.enabled))
                const PopupMenuItem(
                  value: 'assignment',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.person_outline),
                    title: Text('Assign / unassign mechanic'),
                  ),
                ),
              if (_owner) ...[
                const PopupMenuDivider(),
                PopupMenuItem(
                  enabled: !_busy,
                  value: 'delete_unused',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.delete_outline, color: Colors.red),
                    title: Text(BriskersLanguageController.instance.isSpanish
                        ? 'Eliminar trabajo'
                        : 'Delete Job'),
                  ),
                ),
              ],
              if (_canQuickAdmin) const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'refresh',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.refresh),
                  title: Text('Refresh'),
                ),
              ),
            ],
          ),
        ],
      ),
      bottomNavigationBar: widget.bottomNavigationBar,
      floatingActionButton: showNew
          ? FloatingActionButton.extended(
              heroTag: 'job-detail-new-$_jobId',
              onPressed: _busy ? null : _showNewMenu,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              backgroundColor: BriskersColors.jobs,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add),
              label: const Text('New',
                  style: TextStyle(fontWeight: FontWeight.w800)),
            )
          : null,
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      // Keep scrolling content above the fixed action even at the bottom.
      body: Padding(
        padding: EdgeInsets.only(bottom: bottomInset + (showNew ? 76 : 0)),
        child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          controller: _scrollController,
          padding: const EdgeInsets.fromLTRB(10, 5, 10, 12),
          children: [
          _summaryCard(
            customerName: customerName,
            vehicle: vehicle,
            vin: vin,
            jobTitle: jobTitle,
            assignment: assignment,
          ),
          if (_canSeeFinancial) ...[
            const SizedBox(height: 8),
            _completedPaymentBanner(),
          ],
          if (_canRequestJob && unassigned) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _busy ? null : _requestJob,
              icon: const Icon(Icons.pan_tool_alt_outlined),
              label: const Text('Request this job'),
            ),
          ],
          if (_canManage && requests.isNotEmpty) ...[
            const SizedBox(height: 8),
            Card(
              child: ExpansionTile(
                leading: const Icon(Icons.notifications_active_outlined),
                title: Text(
                  requests.length == 1
                      ? '1 mechanic requested this job'
                      : '${requests.length} mechanics requested this job',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                children: requests.map((request) => ListTile(
                  title: Text(request['employee_name']?.toString() ?? ''),
                  subtitle: Text(
                    request['position']?.toString() ?? 'Mechanic',
                  ),
                  trailing: Wrap(
                    children: [
                      IconButton(
                        tooltip: 'Deny',
                        onPressed: _busy
                            ? null
                            : () => _decideRequest(request, false),
                        icon: const Icon(Icons.close),
                      ),
                      IconButton(
                        tooltip: 'Assign',
                        onPressed: _busy
                            ? null
                            : () => _decideRequest(request, true),
                        icon: const Icon(
                          Icons.check_circle_outline,
                          color: BriskersColors.jobs,
                        ),
                      ),
                    ],
                  ),
                )).toList(),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Column(
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: categoryTile(
                      'inspection',
                      tr('preInspection'),
                      Icons.search,
                      const Color(0xFF6B4BC3),
                      badge(inspectionCount),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: categoryTile(
                      'complaint',
                      tr('jobCustomerComplaint'),
                      Icons.description_outlined,
                      BriskersColors.customers,
                      badge(complaintCount),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: categoryTile(
                      'findings',
                      tr('vehicleFindings'),
                      Icons.car_repair_outlined,
                      Colors.deepOrange,
                      badge(activeFindings),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: categoryTile(
                      'work',
                      tr('jobWorkNotes'),
                      Icons.build_outlined,
                      const Color(0xFF15988F),
                      badge(workCount),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: categoryTile(
                      'history',
                      tr('jobHistory'),
                      Icons.history_outlined,
                      const Color(0xFF2585D8),
                      badge(visits.length),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: categoryTile(
                      'documents',
                      tr('jobDocuments'),
                      Icons.receipt_long_outlined,
                      const Color(0xFF0A8F53),
                      badge(_documents.length),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: categoryTile(
                      'expenses',
                      tr('jobExpensesTile'),
                      Icons.payments_outlined,
                      const Color(0xFFC62828),
                      badge(_jobExpenses.length),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: categoryTile(
                      'profit',
                      tr('jobProfitabilityTile'),
                      Icons.analytics_outlined,
                      BriskersColors.reports,
                      null,
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ],
        ]),
      ),
      ),
      ),
    );
  }

}


class _JobCategoryTile extends StatelessWidget {
  const _JobCategoryTile({
    required this.label,
    required this.icon,
    required this.color,
    required this.count,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final Color color;
  final int? count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(5, 7, 5, 7),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  CircleAvatar(
                    radius: 17,
                    backgroundColor: color.withValues(alpha: 0.13),
                    child: Icon(icon, color: color, size: 19),
                  ),
                  if (count != null && count! > 0)
                    Positioned(
                      right: -6,
                      top: -6,
                      child: Container(
                        constraints: const BoxConstraints(
                          minWidth: 18,
                          minHeight: 18,
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: Colors.red,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: Colors.white, width: 2),
                        ),
                        child: Text(
                          count.toString(),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.2,
                  fontWeight: FontWeight.w800,
                  height: 1.12,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _JobDrawerSurface extends StatelessWidget {
  const _JobDrawerSurface({
    required this.color,
    required this.child,
  });

  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      color: Theme.of(context).colorScheme.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: color.withValues(alpha: 0.28),
        ),
      ),
      child: child,
    );
  }
}

