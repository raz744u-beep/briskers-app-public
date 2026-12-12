import '../../services/local_invoice_write_off.dart';
import '../../core/document_line_placement.dart';
import '../../core/formatters.dart';
import '../../widgets/owner_confirmation_dialog.dart';
import '../../widgets/customer_identity_marker.dart';
import '../../services/local_document_party_identity.dart';
import '../../services/local_document_identity.dart';
import '../../services/local_recent_records.dart';
import '../../widgets/recent_record_view.dart';
import '../../services/local_estimate_number.dart';
import '../../services/local_invoice_payment_coverage_events.dart';
import '../../services/local_invoice_closure.dart';
import '../../services/invoice_closing_preferences.dart';
import '../payroll/owner_payroll_screen.dart';
import '../payroll/job_tasks_access.dart';
import '../payroll/job_completion_dialog.dart';
import 'owner_local_invoice_delete_action.dart';
import '../../core/supabase_config.dart';
import '../../services/device_owner_authorization.dart';
import '../../services/local_invoice_number_service.dart';
import '../../services/local_job_number_service.dart';
import '../../services/local_numbered_document_overlay.dart';
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'job_quarantine_view_guard.dart';
import '../../services/local_job_retirement.dart';
import '../../local/local_database_provider.dart';

import 'package:flutter/material.dart' hide showDialog, showModalBottomSheet;
import '../../core/module_modal_theme.dart';
import '../../widgets/estimate_merge_confirmation_dialog.dart';
import '../../widgets/document_identity_app_bar.dart';
import '../../widgets/financial_summary_row.dart';
import '../../widgets/stale_keyboard_inset_guard.dart';
import '../../services/vehicle_finding_actions_service.dart';
import '../../services/offline_work_findings_service.dart';
import '../../services/job_summary_visibility.dart';
import 'package:flutter/services.dart' show MethodChannel, MissingPluginException, PlatformException;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';

import '../../core/briskers_colors.dart';
import '../../core/warranty_payment_amounts.dart';
import '../../widgets/warranty_received_payment_dialog.dart';
import '../../core/connection_mode.dart';
import '../../core/invoice_pdf_preparation_policy.dart';
import '../../core/briskers_i18n.dart';
import '../../core/invoice_status_style.dart';
import '../../core/mileage_workflow.dart';
import '../../core/invoice_pdf_mileage_projection.dart';
import '../../core/invoice_party_vehicle_projection.dart';
import '../../core/document_presentation.dart';
import '../../core/document_navigation_role.dart';
import '../../core/standard_note_rules.dart';
import '../../services/briskers_api.dart';
import '../../services/invoice_tax_proposal.dart';
import '../../widgets/briskers_dialog.dart';
import '../../services/invoice_expense_reader.dart';
import '../../services/document_pdf_service.dart';
import '../../core/invoice_warranty_pdf_projection.dart';
import '../../services/local_invoice_signature_store.dart';
import '../../core/repair_group.dart';
import '../../services/local_repair_groups.dart';
import '../../widgets/repair_group_panel.dart';
import '../../services/invoice_performance_metrics.dart';
import '../../services/invoice_labor_work_summary.dart';
import '../../services/gmail_compose_service.dart';
import '../../services/email_draft_templates.dart';
import '../../services/catalog_sync_service.dart';
import '../settings/catalog_settings_screen.dart';
import '../../services/local_catalog_repository.dart';
import '../../services/local_invoice_task_store.dart';
import '../../widgets/invoice_item_picker.dart';
import '../../services/local_item_categories_cache.dart';
import '../../services/local_document_detail_cache.dart';
import '../../services/local_document_repository.dart';
import '../../services/local_customer_repository.dart';
import '../../services/local_job_repository.dart';
import '../../services/local_invoice_status_styles_cache.dart';
import '../../services/offline_estimate_invoice_service.dart';
import '../../services/offline_document_draft_service.dart';
import '../../services/verified_local_conversion_repair.dart';
import '../../services/offline_job_admin_service.dart';
import '../../services/local_standard_notes_service.dart';
import '../../services/offline_document_edit_service.dart';
import '../../services/offline_invoice_mileage_service.dart';
import '../../services/offline_invoice_tax_service.dart';
import '../../services/local_tax_settings_cache.dart';
import '../../services/offline_invoice_payment_ledger.dart';
import '../../services/offline_invoice_finalization.dart';
import '../../services/document_copy_plan.dart';
import '../../services/pending_document_memo_projection.dart';
import '../../services/local_payment_methods_cache.dart';
import '../expenses/expense_detail_screen.dart';
import '../expenses/expense_entry_screen.dart';
import '../customers/customer_detail_screen.dart';
import '../customers/customer_vehicle_findings_section.dart';
import '../customers/customer_quick_actions.dart';
import 'customer_invoice_signature_screen.dart';
import 'invoice_warranty_panel.dart';
import '../../widgets/invoice_labor_summary.dart';
import 'invoice_header_warranty_fields.dart';
import 'invoice_note_draft_rules.dart';
import '../../widgets/document_tab_label.dart';
import 'standard_note_editor_sheet.dart';
import 'standard_note_picker_sheet.dart';
import 'job_detail_screen.dart';

Widget _historicalInvoiceReopenDialog(
  BuildContext context,
  TextEditingController reason,
) => AlertDialog(
  backgroundColor: Theme.of(context).colorScheme.surface,
  insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
  actionsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
  scrollable: true,
  title: Text(tr('forceReopenInvoiceTitle')),
  content: SizedBox(
    width: MediaQuery.sizeOf(context).width * 0.92,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr('forceReopenInvoiceHelp')),
        const SizedBox(height: 14),
        TextField(
          textCapitalization: TextCapitalization.sentences,
          inputFormatters: const [FirstLetterCapitalizationFormatter()],
          controller: reason,
          minLines: 4,
          maxLines: 6,
          autofocus: true,
          decoration: InputDecoration(
            labelText: tr('forceReopenReason'),
            hintText: tr('forceReopenReasonHint'),
          ),
        ),
      ],
    ),
  ),
  actions: [
    TextButton(
      onPressed: () => Navigator.pop(context),
      child: Text(tr('forceReopenCancel')),
    ),
    FilledButton(
      style: FilledButton.styleFrom(
        backgroundColor: Theme.of(context).colorScheme.primary,
      ),
      onPressed: () {
        final value = reason.text.trim();
        if (value.length < 10) return;
        Navigator.pop(context, value);
      },
      child: Text(tr('forceReopenConfirm')),
    ),
  ],
);

Widget _finalizeReceivedPaymentDialog(BuildContext context, String amount) =>
    AlertDialog(
      backgroundColor: Theme.of(context).colorScheme.surface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      scrollable: true,
      title: const Text('Finalize received payment?'),
      content: SizedBox(
        width: MediaQuery.sizeOf(context).width * 0.92,
        child: Text(
          'Confirm that $amount was actually received. '
          'Finalizing posts the existing payment to Income on this device. '
          'Do not finalize an authorization or unpaid promise.',
          style: Theme.of(context).textTheme.bodyLarge,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: Colors.green.shade700),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Finalize Payment'),
        ),
      ],
    );

class JobDocumentScreen extends StatefulWidget {
  const JobDocumentScreen({
    super.key,
    required this.businessId,
    required this.documentId,
    required this.isOwner,
    this.initialDocumentSummary,
    this.freshlyCreated = false,
    this.roleCode,
    this.canManageExpenses = false,
    this.initialAction,
    this.initialTab = 'items',
    this.sharedBottomNavigationBar,
  });

  final String businessId;
  final String documentId;
  final bool isOwner;
  // Only the already authorized selected list row; no financial actions
  // are enabled until locally saved detail and pending edits are projected.
  final Map<String, dynamic>? initialDocumentSummary;
  // Only for the immediately returned server ID of a newly created invoice.
  // No other invoice's pending payment replay needs to block this first frame.
  final bool freshlyCreated;
  final String? roleCode;
  final bool canManageExpenses;
  final String? initialAction;
  final String initialTab;
  final Widget? sharedBottomNavigationBar;

  @visibleForTesting
  static Widget historicalReopenDialogForTesting(
    BuildContext context,
    TextEditingController reason,
  ) => _historicalInvoiceReopenDialog(context, reason);

  @visibleForTesting
  static Widget finalizePaymentDialogForTesting(
    BuildContext context,
    String formattedAmount,
  ) => _finalizeReceivedPaymentDialog(context, formattedAmount);

  @visibleForTesting
  static Widget paymentEntryDialogForTesting({
    required List<Map<String, dynamic>> methods,
    required num initialAmount,
  }) => _PaymentEntryDialog(
    methods: methods,
    initialAmount: initialAmount,
    title: tr('addPayment'),
    saveLabel: tr('addPayment'),
  );

  @visibleForTesting
  static Widget lineEditorForTesting({
    required Map<String, dynamic> line,
    bool clearNumericOnFirstTap = false,
    bool addingCatalogItem = false,
    Future<Map<String, dynamic>?> Function()? selectCatalogItem,
  }) => _EditLineDialog(
    line: line,
    accent: Colors.blue,
    clearNumericOnFirstTap: clearNumericOnFirstTap,
    addingCatalogItem: addingCatalogItem,
    lockCatalogFields: addingCatalogItem,
    selectCatalogItem: selectCatalogItem,
  );

  @override
  State<JobDocumentScreen> createState() => _JobDocumentScreenState();
}

class _JobDocumentScreenState extends State<JobDocumentScreen>
    with ModuleModalState<JobDocumentScreen>, RecentRecordView<JobDocumentScreen> {
  @override
  Color get modalAccent => _accent;
  static const _api = BriskersApi();

  // Unknown legacy callers get a read-only role rather than Office privileges.
  String get _navigationRoleCode => documentNavigationRole(
      roleCode: widget.roleCode, isOwner: widget.isOwner);
  final _localCatalog = LocalCatalogRepository();
  Map<String, int> _catalogLaborDefaults = const {};
  Set<String> _savedPayrollLines = const {};
  final LocalDocumentDetailCache _detailCache =
      const LocalDocumentDetailCache();
  final LocalDocumentRepository _localDocuments =
      LocalDocumentRepository();
  final LocalInvoiceStatusStylesCache _localInvoiceStyles =
      LocalInvoiceStatusStylesCache();
  final OfflineEstimateInvoiceService _offlineEstimateInvoice =
      OfflineEstimateInvoiceService();
  final OfflineInvoiceMileageService _invoiceMileage =
      OfflineInvoiceMileageService();
  final LocalStandardNotesService _standardNotes = LocalStandardNotesService();
  final OfflineJobAdminService _offlineJobAdmin = OfflineJobAdminService();
  final OfflineDocumentDraftService _offlineDocumentDraft =
      OfflineDocumentDraftService();
  final OfflineDocumentEditService _offlineDocumentEdit =
      OfflineDocumentEditService();
  final OfflineInvoiceTaxService _offlineInvoiceTax =
      OfflineInvoiceTaxService();
  final LocalTaxSettingsCache _taxSettingsCache =
      LocalTaxSettingsCache();
  final _catalogSync = CatalogSyncService();
  final OfflineInvoicePaymentLedger _offlinePayments = OfflineInvoicePaymentLedger();
  int _loadGeneration = 0;
  final _pendingMemo = PendingDocumentMemoProjection();
  final LocalPaymentMethodsCache _paymentMethodsCache = const LocalPaymentMethodsCache();
  final ScrollController _workspaceHeaderController = ScrollController();
  final GlobalKey _workspaceHeaderKey = GlobalKey();
  final TextEditingController _notesController = TextEditingController();
  final FocusNode _notesFocusNode = FocusNode();
  final _repairGroups = LocalRepairGroups();

  Map<String, dynamic>? _detail;
  Map<String, dynamic> _identifixMeta = const {};
  Map<String, dynamic> _warrantyDetail = const {};
  Map<String, dynamic> _signatureStatus = const {};
  Map<String, dynamic> _submissionReadiness = const {};
  List<Map<String, dynamic>> _invoiceStyles = const [];
  List<Map<String, dynamic>> _openFindings = const [];
  final OfflineWorkFindingsService _localFindingRecords =
      OfflineWorkFindingsService();
  num _defaultTaxRate = 0;
  bool _taxSettingsCached = false;
  bool _loading = true;
  bool _busy = false;
  bool _startingPaymentDialog = false;
  bool _initialActionHandled = false;
  Timer? _pendingInvoiceResolution;
  late final _invoiceClosingPreferences =
      InvoiceClosingPreferences(widget.businessId);
  StreamSubscription<String>? _invoiceClosingPreferenceSubscription;
  bool _separateInvoiceFinalization = false;
  bool _notesDirty = false;
  String? _error;

  bool get _estimate => _detail?['kind']?.toString() == 'estimate';
  bool get _converted => _detail?['converted'] == true ||
      (_detail?['converted_invoice_id']?.toString().trim().isNotEmpty ?? false);
  bool get _canReviseIssuedEstimate => widget.isOwner &&
      _estimate && !_converted &&
      _detail?['legacy_read_only'] == true &&
      _detail?['status'] == 'issued' &&
      _detail?['closed_at'] == null;
  bool get _editLockUnverified => _detail != null &&
      !_offlineDocumentDraft.isLocalDraftId(widget.documentId) &&
      !_detail!.containsKey('legacy_read_only');
  bool get _readOnly => (_estimate && _converted) ||
      _detail?['legacy_read_only'] == true ||
      (!_estimate && _detail?['closed_at'] != null) ||
      _editLockUnverified;
  bool get _canForceReopen => widget.isOwner &&
      !_estimate &&
      _detail?['status']?.toString() != 'void' &&
      (_detail?['legacy_read_only'] == true ||
       _detail?['closed_at'] != null);
  bool get _canManageInvoiceExpenses =>
      widget.isOwner || widget.canManageExpenses;

  Color get _accent =>
      _estimate ? BriskersColors.estimates : BriskersColors.jobs;

  Color get _documentActionColor =>
      _estimate ? BriskersColors.estimates : BriskersColors.invoices;

  @override
  void initState() {
    super.initState();
    BriskersConnectionModeController.instance.addListener(_onModeChanged);
    _load();
    if (widget.isOwner) {
      _invoiceClosingPreferenceSubscription =
          _invoiceClosingPreferences.changes.listen((_) {
        unawaited(_loadInvoiceClosingPreference());
      });
      unawaited(_loadInvoiceClosingPreference());
    }
    if (widget.documentId.startsWith('local-invoice-')) {
      // When sync finishes in the background, switch to the real numbered
      // invoice. Do not interrupt an item editor or confirmation sheet.
      _pendingInvoiceResolution = Timer.periodic(
        const Duration(seconds: 4),
        (timer) async {
          if (!mounted || _busy ||
              BriskersConnectionModeController.instance.forceOffline ||
              ModalRoute.of(context)?.isCurrent != true) {
            return;
          }
          final detail = await _detailCache.load(
            widget.businessId, widget.documentId,
          );
          if (!mounted) {
            return;
          }
          final realId = detail?['_server_document_id']?.toString() ?? '';
          if (realId.isNotEmpty && realId != widget.documentId) {
            timer.cancel();
            await _load();
          }
        },
      );
    }
  }

  void _onModeChanged() {
    if (mounted && !_busy) {
      if (!BriskersConnectionModeController.instance.forceOffline) {
        unawaited(_invoiceMileage.flush(widget.businessId));
      }
      _load();
    }
  }

  void _scheduleInitialActionIfNeeded() {
    if (_initialActionHandled ||
        !(widget.initialAction?.trim().isNotEmpty ?? false)) {
      return;
    }
    _initialActionHandled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _runInitialAction(widget.initialAction!);
    });
  }

  Future<void> _loadInvoiceClosingPreference() async {
    try {
      final separate = await _invoiceClosingPreferences.load();
      if (mounted && separate != _separateInvoiceFinalization) {
        setState(() => _separateInvoiceFinalization = separate);
      }
    } catch (_) {
      // The one-step workflow is available even without a saved preference.
    }
  }

  @override
  void dispose() {
    _invoiceClosingPreferenceSubscription?.cancel();
    _pendingInvoiceResolution?.cancel();
    BriskersConnectionModeController.instance.removeListener(_onModeChanged);
    _workspaceHeaderController.dispose();
    _notesController.dispose();
    _notesFocusNode.dispose();
    super.dispose();
  }

  Future<void> _collapseWorkspaceHeader() async {
    if (!_workspaceHeaderController.hasClients) return;

    final headerContext = _workspaceHeaderKey.currentContext;
    final headerBox = headerContext?.findRenderObject() as RenderBox?;
    final headerHeight = headerBox?.size.height ?? 0;
    if (headerHeight <= 0) return;

    final position = _workspaceHeaderController.position;
    final target = headerHeight.clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );

    // Only collapse the shared header. Never use maxScrollExtent here:
    // NestedScrollView's max extent also includes the active tab's content.
    if (position.pixels >= target - 0.5) return;

    await _workspaceHeaderController.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  bool _findingNeedsInvoiceAttention(
    Map<String, dynamic> finding, {
    Map<String, dynamic>? detail,
  }) {
    final status = finding['status']?.toString() ?? 'open';
    if (status == 'resolved') return false;

    final document = detail ?? _detail;
    final invoiceJobId = document?['job_id']?.toString() ?? '';
    final repairJobId = finding['repair_job_id']?.toString() ?? '';

    // A finding assigned to this same job is already being addressed here.
    // It remains technically "in_job" until the job is completed, but it
    // should not be shown as a red unresolved warning on this invoice.
    if (status == 'in_job' &&
        invoiceJobId.isNotEmpty &&
        repairJobId == invoiceJobId) {
      return false;
    }

    return true;
  }

  Future<Map<String, dynamic>> _withRecoveredDocumentDate(
    Map<String, dynamic> detail,
  ) async {
    final rawDate = detail['document_date']?.toString().trim() ?? '';
    if (DateTime.tryParse(rawDate) != null) return detail;

    var rawCreated = detail['created_at']?.toString().trim() ?? '';
    if (DateTime.tryParse(rawCreated) == null) {
      rawCreated = await _localDocuments.createdAtForDocument(
            widget.businessId,
            widget.documentId,
          ) ??
          '';
    }
    final created = DateTime.tryParse(rawCreated);
    if (created == null) return detail;

    final localDate = DateTime(
      created.toLocal().year,
      created.toLocal().month,
      created.toLocal().day,
    );
    final recovered = <String, dynamic>{
      ...detail,
      'document_date':
          DateFormat('yyyy-MM-dd').format(localDate),
      if ((detail['created_at']?.toString().trim() ?? '').isEmpty)
        'created_at': created.toUtc().toIso8601String(),
    };
    await _detailCache.save(
      widget.businessId,
      widget.documentId,
      recovered,
    );
    return recovered;
  }

  Map<String, dynamic> _cachedWarrantyDetail(Map<String, dynamic> detail) =>
      Map<String, dynamic>.from(detail['offline_warranty_detail'] is Map
          ? detail['offline_warranty_detail'] as Map
          : const <String, dynamic>{});

  Future<Map<String, dynamic>> _numberedEstimate(Map<String, dynamic> detail) async {
    if (detail['kind'] != 'estimate') return detail;
    final id = detail['id']?.toString() ?? widget.documentId;
    final saved = await LocalEstimateNumber.stored(localDatabase, widget.businessId, id);
    final number = saved ?? LocalEstimateNumber.existing(detail['document_number']);
    return _detailCache.projectEstimate(widget.businessId, {...detail, 'document_number': number});
  }

  Future<void> _confirmEstimateNumberCorrection() async {
    if (!widget.isOwner || !_estimate || _detail == null) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Correct estimate number?'),
        content: const Text('Assign the next estimate number to this record. '
          'Briskers will keep the original identifier in its correction history. '
          'Use the new number on any updated copy you send.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Correct number')),
        ],
      ),
    );
    if (!mounted || accepted != true) return;
    await _run(() async {
      final id = _detail?['id']?.toString() ?? widget.documentId;
      final number = await LocalEstimateNumber.repair(localDatabase, widget.businessId, id, confirmed: true);
      if (number == null) throw StateError('The estimate is not saved on this device.');
      if (mounted) setState(() => _detail = {..._detail!, 'document_number': number});
    });
  }

  Future<Map<String, dynamic>> _withLocalPayments(
    Map<String, dynamic> detail,
  ) async {
    if (detail['kind'] == 'estimate') {
      return _projectSavedInvoiceIdentity(
        await _pendingMemo.project(widget.businessId, widget.documentId, detail));
    }
    // Independent local projections/read queries can run together, reducing
    // SQLite round trips during first-open. Apply the results in the original
    // memo → findings → receipts → payment-edits order for exact accounting.
    final parallel = await Future.wait<dynamic>([
      _pendingMemo.project(widget.businessId, widget.documentId, detail),
      _offlinePayments.pendingForInvoice(widget.businessId, widget.documentId),
      _offlinePayments.pendingEditsForInvoice(
          widget.businessId, widget.documentId),
      _offlinePayments.pendingDeletionIds(widget.businessId),
    ]);
    final memoProjected = Map<String, dynamic>.from(parallel[0] as Map);
    final queuedReceipts = parallel[1] as List<Map<String, dynamic>>;
    final queuedEdits = parallel[2] as List<Map<String, dynamic>>;
    final findingsProjected = await VehicleFindingActionsService()
        .projectInvoiceNotes(widget.businessId, memoProjected);
    final deletionIds = parallel[3] as Map<String, Set<String>>;
    final withLocalReceipts = OfflineInvoicePaymentLedger.projectPendingPayments(
        OfflineInvoicePaymentLedger.projectPendingDeletions(
          findingsProjected, deletionIds[widget.documentId] ?? const {},
        ),
        queuedReceipts);
    final projected = await LocalInvoiceClosureStore(localDatabase).project(widget.businessId, OfflineInvoicePaymentLedger.projectPendingEdits(
        withLocalReceipts, queuedEdits));
    final jobId = projected['job_id']?.toString().trim() ?? '';
    final jobNumber = projected['job_number']?.toString().trim() ?? '';
    if (jobId.isNotEmpty &&
        (jobNumber.isEmpty || jobNumber == 'Pending sync' ||
            jobNumber.startsWith('TEMP-'))) {
      final cachedNumber = await LocalJobRepository().jobNumberForJob(
        widget.businessId, jobId,
      );
      if (cachedNumber != null && cachedNumber.trim().isNotEmpty) {
        projected['job_number'] = cachedNumber;
      }
    }
    // Apply a queued offline departure reading over a cached server detail.
    final withMileage = await _invoiceMileage.project(
      widget.businessId,widget.documentId,projected,
    );
    // Schema-v2 invoices can display Mileage In from this exact linked Job.
    // Never project a vehicle's generic Current Mileage onto an old invoice.
    if (withMileage['mileage_schema_version'] == 2 &&
        withMileage['mileage_in'] == null &&
        jobId.isNotEmpty) {
      try {
        final snapshot = await LocalJobRepository()
            .jobDetail(widget.businessId, jobId);
        final mileageIn = snapshot?.preInspection?['odometer'] ??
            snapshot?.job['odometer_in'];
        if (mileageIn != null) withMileage['mileage_in'] = mileageIn;
      } catch (_) {
        // Unavailable offline history stays blank; never invent mileage.
      }
    }
    final store = LocalInvoiceClosureStore(localDatabase);
    var finalized = await store.projectFinalized(widget.businessId, withMileage);
    final invoiceId = finalized['id']?.toString() ?? '';
    if (widget.isOwner && finalized['kind'] == 'invoice' &&
        invoiceId.isNotEmpty && _number(finalized['pending_payment']) > 0.005) {
      await OfflineInvoiceFinalization().finalizeLocally(
        widget.businessId, invoiceId, isOwner: true, resumeSavedRequest: true,
      );
      finalized = await store.projectFinalized(widget.businessId, withMileage);
    }
    if (widget.isOwner && finalized['kind'] == 'invoice') {
      await LocalInvoiceWriteOff(localDatabase).project(widget.businessId, [finalized]);
    }
    return _projectSavedInvoiceIdentity(finalized);
  }

  /// Restore missing invoice contact/VIN/plate presentation from the exact
  /// locally linked customer and vehicle. No mutation or network request.
  Future<Map<String,dynamic>> _projectSavedInvoiceIdentity(
    Map<String,dynamic> detail,
  ) async {
    detail = await LocalDocumentPartyIdentity(localDatabase).project(widget.businessId, detail);
    if (detail['_customer_identity_conflict'] == true) return detail;
    final customerId=detail['customer_id']?.toString().trim() ?? '';
    if(customerId.isEmpty)return detail;
    try {
      final saved=await LocalCustomerRepository()
        .customerDetail(widget.businessId,customerId);
      return InvoicePartyVehicleProjection.apply(
        invoice:detail,savedCustomerDetail:saved);
    } catch (_) {
      // A missing local customer cache must not prevent opening an invoice.
      return detail;
    }
  }

  Set<String> get _queuedPaymentOperationIds =>
      List<dynamic>.from(
        _detail?['_local_queued_payment_operation_ids'] ?? const [],
      ).map((id) => id.toString()).toSet();

  Future<void> _load({bool fastAfterMutation = false, bool localOnly = false}) async {
    final generation = ++_loadGeneration;
    final identities = LocalDocumentIdentity(localDatabase);
    final canonicalId = await identities.canonicalId(widget.businessId, widget.documentId);
    if (canonicalId != widget.documentId) {
      if (!mounted || generation != _loadGeneration) return;
      await Navigator.pushReplacement<void, void>(context, MaterialPageRoute(
        builder: (_) => JobDocumentScreen(
          roleCode: _navigationRoleCode, businessId: widget.businessId,
          documentId: canonicalId, isOwner: widget.isOwner,
          canManageExpenses: widget.canManageExpenses,
          sharedBottomNavigationBar: widget.sharedBottomNavigationBar,
          initialAction: widget.initialAction, initialTab: widget.initialTab,
        ),
      ));
      return;
    }

    if (await LocalJobRetirement.isDocumentBlocked(
        localDatabase, widget.businessId, widget.documentId)) {
      if (mounted && generation == _loadGeneration) _blockRetiredDocument();
      return;
    }
    if (OwnerPayrollScreen.enabled && widget.isOwner) {
      try {
        final defaults = await _localCatalog.laborDefaults(widget.businessId);
        final savedLines = await LocalInvoiceTaskStore(localDatabase)
            .activeLines(widget.businessId, widget.documentId);
        if (!mounted || generation != _loadGeneration) return;
        _catalogLaborDefaults = defaults;
        _savedPayrollLines = savedLines;
      } catch (error) {
        debugPrint('Could not read catalog mechanic hours: $error');
      }
    }
    final loadWatch = Stopwatch()..start();
    final forceOffline = localOnly ||
        BriskersConnectionModeController.instance.forceOffline;
    var unsyncedDraft = false;
    if (!forceOffline) {
      // Retry offline-created reusable notes after returning online.
      unawaited(_standardNotes.flushPending(widget.businessId)
          .catchError((Object _) {}));
    }


    if (_offlineDocumentDraft.isLocalDraftId(widget.documentId)) {
      final cached = await _detailCache.load(
        widget.businessId,
        widget.documentId,
      );
      final serverId = cached?['_server_document_id']?.toString() ?? '';
      final serverCanonical = serverId.isEmpty ? '' :
          await identities.canonicalId(widget.businessId, serverId);
      if (serverId.isNotEmpty && serverId != widget.documentId &&
          serverCanonical != widget.documentId) {
        if (!mounted || generation != _loadGeneration) return;
        await Navigator.pushReplacement<void, void>(
          context,
          MaterialPageRoute(
            builder: (_) => JobDocumentScreen(
            roleCode: _navigationRoleCode,
          businessId: widget.businessId,
              documentId: serverId,
              sharedBottomNavigationBar: widget.sharedBottomNavigationBar,
              isOwner: widget.isOwner,
              canManageExpenses: widget.canManageExpenses,
              initialAction: widget.initialAction,
              initialTab: widget.initialTab,
            ),
          ),
        );
        return;
      }
      // A never-synced invoice must stay editable locally even in Auto mode,
      // rather than querying the server with a temporary local ID.
      unsyncedDraft = serverId.isEmpty || serverCanonical == widget.documentId;
    }

    if (forceOffline || unsyncedDraft) {
      final cached = await _detailCache.load(
        widget.businessId,
        widget.documentId,
      );
      if (!mounted || generation != _loadGeneration) return;
      if (cached == null) {
        setState(() {
          _loading = false;
          _error =
              'This document is not saved locally yet. Open it online once to cache it.';
        });
        return;
      }
      final cachedTax = await _taxSettingsCache.load(widget.businessId);
      final cachedInvoiceStyles =
          await _localInvoiceStyles.load(widget.businessId);
      final cachedRate = num.tryParse(
            cachedTax?['sales_tax_rate']?.toString() ?? '',
          ) ??
          0;
      var repairedTaxes = 0;
      if (cachedRate > 0) {
        try {
          repairedTaxes = await _offlineDocumentEdit.repairPendingCatalogTaxes(
            widget.businessId,
            cachedRate,
            documentId: widget.documentId,
          );
        } catch (_) {}
      }
      final repairedCached = repairedTaxes == 0 ? cached :
          await _detailCache.load(widget.businessId, widget.documentId) ?? cached;
      final paymentProjected = await _withLocalPayments(
        await _withRecoveredDocumentDate(
          await _offlineInvoiceTax.projectPending(
              widget.businessId, widget.documentId, repairedCached)));
      final datedCached = await LocalNumberedDocumentOverlay()
          .apply(widget.businessId, widget.documentId, paymentProjected);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _detail = datedCached;
        _primeInvoiceExpenses();
        if (!_notesDirty && !_notesFocusNode.hasFocus) {
          _notesController.text = datedCached['memo']?.toString() ?? '';
        }
        _identifixMeta = const {};
        _warrantyDetail = Map<String, dynamic>.from(
          datedCached['offline_warranty_detail'] is Map
            ? datedCached['offline_warranty_detail'] as Map
            : const <String, dynamic>{});
        _signatureStatus = const {};
        _submissionReadiness = const {};
        _invoiceStyles = cachedInvoiceStyles;
        _openFindings = const [];
        _defaultTaxRate = cachedRate;
        _taxSettingsCached = cachedTax != null;
        _loading = false;
        _error = null;
      });
      // The invoice's warning is a vehicle-level read-only alert; unlike
      // invoice notes it must be available even before Add to Job and offline.
      unawaited(_refreshInvoiceFindingsBanner(localOnly: true));
      _scheduleInitialActionIfNeeded();
      return;
    }

    // Auto mode renders the saved invoice immediately while the authoritative
    // remote detail refresh continues. Printing still revalidates server totals.
    if (!BriskersConnectionModeController.instance.forceOnline) {
      try {
        final cached = await _detailCache.load(
          widget.businessId,
          widget.documentId,
        );
        if (cached != null && mounted) {
          // These local reads are independent. Start both together so a
          // slow settings lookup cannot serialize cached invoice first paint.
          final local = await Future.wait<dynamic>([
            _offlineInvoiceTax.projectPending(
                widget.businessId, widget.documentId, cached)
              .then(_withRecoveredDocumentDate),
            _taxSettingsCache.load(widget.businessId),
          ]);
          final recovered = await _withLocalPayments(
            Map<String, dynamic>.from(local[0] as Map));
          final cachedTax = local[1] as Map<String, dynamic>?;
          if (!mounted || generation != _loadGeneration) return;
          setState(() {
            _detail = recovered;
            _primeInvoiceExpenses();
            if (!_notesDirty && !_notesFocusNode.hasFocus) {
              _notesController.text = recovered['memo']?.toString() ?? '';
            }
            _warrantyDetail = _cachedWarrantyDetail(recovered);
            _defaultTaxRate = num.tryParse(
              cachedTax?['sales_tax_rate']?.toString() ?? '',
            ) ?? 0;
            _taxSettingsCached = cachedTax != null;
            _loading = false;
            _error = null;
          });
          unawaited(_refreshInvoiceFindingsBanner(localOnly: true));
          unawaited(const InvoicePerformanceMetrics().record(
            widget.businessId,
            documentId: widget.documentId,
            stage: 'cached_first_paint',
            milliseconds: loadWatch.elapsedMilliseconds,
          ));
        }
      } catch (_) {
        // A missing or corrupt cache should not prevent the network refresh.
      }
    }

    final openWatch = Stopwatch()..start();
    try {
      // Existing documents must replay pending payments before the authoritative
      // snapshot. A freshly created server invoice cannot already have a
      // payment on this device, so avoid waiting for unrelated invoice replay
      // before its first frame. All subsequent loads preserve normal replay.
      if (!(widget.freshlyCreated && generation == 1)) {
        await _offlinePayments.flush(widget.businessId);
      }
      if (!mounted || generation != _loadGeneration) return;
      final detail = await _api.documentDetail(
        widget.businessId,
        widget.documentId,
      );
      if (!mounted || generation != _loadGeneration) return;
      final projected = await _withLocalPayments(
        await _offlineInvoiceTax.projectPending(
            widget.businessId, widget.documentId, await _numberedEstimate(detail)));
      debugPrint('PERF-001 document detail RPC: ${openWatch.elapsedMilliseconds}ms');
      unawaited(const InvoicePerformanceMetrics().record(
        widget.businessId,
        documentId: widget.documentId,
        stage: 'detail_rpc',
        milliseconds: openWatch.elapsedMilliseconds,
      ));
      // Separate warranty RPCs must not erase the last offline snapshot when
      // connectivity drops part-way through this refresh.
      final cachedWarranty = _cachedWarrantyDetail(
        await _detailCache.load(widget.businessId, widget.documentId) ??
            <String, dynamic>{},
      );
      await _detailCache.save(
        widget.businessId,
        widget.documentId,
        await _pendingMemo.project(widget.businessId, widget.documentId, <String, dynamic>{
          ...detail,
          if (cachedWarranty.isNotEmpty)
            'offline_warranty_detail': cachedWarranty,
        }),
      );
      // Persist the authorized snapshot before enabling editing so a fast
      // item/header change cannot race the initial disk cache write.
      // Optional tax, warranty, signature and findings RPCs remain secondary:
      // the saved invoice and projected payments can now paint immediately.
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _detail = projected;
        _primeInvoiceExpenses();
        if (!_notesDirty && !_notesFocusNode.hasFocus) {
          _notesController.text = projected['memo']?.toString() ?? '';
        }
        _loading = false;
        _error = null;
      });
      // After a successful item/notes mutation, avoid re-fetching seven
      // unrelated metadata endpoints. The authoritative document detail
      // already includes updated lines, totals, and payment aggregates.
      // Preserve the previously loaded settings, warranty and signature UI.
      if (fastAfterMutation) {
        if (!mounted || generation != _loadGeneration) return;
        setState(() {
          _detail = projected;
          _primeInvoiceExpenses();
          if (!_notesDirty && !_notesFocusNode.hasFocus) {
            _notesController.text = projected['memo']?.toString() ?? '';
          }
          _loading = false;
          _error = null;
        });
        return;
      }
      // Independent option/metadata RPCs must not serialize screen opening.
      Future<T> safe<T>(Future<T> future, T fallback) async {
        try {
          return await future;
        } catch (_) {
          return fallback;
        }
      }

      final invoice = detail['kind']?.toString() == 'invoice';
      final estimate = detail['kind']?.toString() == 'estimate';
      final vehicleId = detail['vehicle_id']?.toString() ?? '';
      final results = await Future.wait<dynamic>([
        safe(_api.taxSettings(widget.businessId), <String, dynamic>{}),
        if (invoice)
          safe(_api.invoiceStatusStyles(widget.businessId),
              <Map<String, dynamic>>[])
        else
          Future.value(<Map<String, dynamic>>[]),
        if (invoice)
          safe(_api.documentWarrantyDetail(widget.businessId,
              widget.documentId), cachedWarranty)
        else
          Future.value(<String, dynamic>{}),
        if (invoice)
          safe(_api.documentSignatureStatus(widget.businessId,
              widget.documentId), <String, dynamic>{})
        else
          Future.value(<String, dynamic>{}),
        if (invoice)
          safe(_api.warrantySubmissionReadiness(widget.businessId,
              widget.documentId), <String, dynamic>{})
        else
          Future.value(<String, dynamic>{}),
        if (invoice && vehicleId.isNotEmpty)
          safe<List<Map<String, dynamic>>?>(
              _api.vehicleFindings(widget.businessId, vehicleId,
                  includeResolved: false), null)
        else
          Future.value(<Map<String, dynamic>>[]),
        if (estimate)
          safe(_api.identifixPricingStatus(widget.businessId,
              widget.documentId), <String, dynamic>{})
        else
          Future.value(<String, dynamic>{}),
      ]);
      final taxSettings = Map<String, dynamic>.from(results[0] as Map);
      final invoiceStyles = (results[1] as List)
          .map((value) => Map<String, dynamic>.from(value as Map)).toList();
      if (!mounted || generation != _loadGeneration) return;
      final loadedWarranty = Map<String, dynamic>.from(results[2] as Map);
      final warrantyDetail = loadedWarranty.isNotEmpty
          ? loadedWarranty : cachedWarranty;
      // Warranty metadata is fetched separately from document detail. Persist
      // it with the document so Force Offline reopens the same saved values.
      if (invoice && warrantyDetail.isNotEmpty) {
        await _detailCache.save(
          widget.businessId,
          widget.documentId,
          await _pendingMemo.project(widget.businessId, widget.documentId, <String, dynamic>{
            ...detail,
            'offline_warranty_detail': warrantyDetail,
          }),
        );
      }
      final signatureStatus = Map<String, dynamic>.from(results[3] as Map);
      final submissionReadiness = Map<String, dynamic>.from(results[4] as Map);
      // A failed optional findings request is unknown, NOT verified empty.
      // Retain the vehicle's local-first warning when the RPC fails.
      final findings = (results[5] as List?)
          ?.map((value) => Map<String, dynamic>.from(value as Map)).toList();
      final openFindings = findings
          ?.where((finding) => _findingNeedsInvoiceAttention(
              finding, detail: detail)).toList();
      final identifixMeta = Map<String, dynamic>.from(results[6] as Map);
      if (taxSettings.isNotEmpty) {
        await _taxSettingsCache.save(widget.businessId, taxSettings);
      }
      if (invoice && invoiceStyles.isNotEmpty) {
        await _localInvoiceStyles.save(widget.businessId, invoiceStyles);
      }
      debugPrint('PERF-001 detail + parallel metadata: ${openWatch.elapsedMilliseconds}ms');
      unawaited(const InvoicePerformanceMetrics().record(
        widget.businessId,
        documentId: widget.documentId,
        stage: 'detail_with_metadata',
        milliseconds: openWatch.elapsedMilliseconds,
      ));
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _detail = projected;
        _primeInvoiceExpenses();
        if (!_notesDirty && !_notesFocusNode.hasFocus) {
          _notesController.text = projected['memo']?.toString() ?? '';
        }
        _identifixMeta = identifixMeta;
        _warrantyDetail = warrantyDetail;
        _signatureStatus = signatureStatus;
        _submissionReadiness = submissionReadiness;
        _invoiceStyles = invoiceStyles;
        if (openFindings != null) _openFindings = openFindings;
        if (taxSettings.isNotEmpty) {
          _defaultTaxRate =
              num.tryParse(taxSettings['sales_tax_rate']?.toString() ?? '') ??
                  _defaultTaxRate;
        }
        _taxSettingsCached = _taxSettingsCached || taxSettings.isNotEmpty;
        _loading = false;
        _error = null;
      });
      _scheduleInitialActionIfNeeded();
    } catch (error) {
      final cached = await _detailCache.load(
        widget.businessId,
        widget.documentId,
      );
      if (!mounted || generation != _loadGeneration) return;
      if (cached != null) {
        final datedCached = await _withLocalPayments(
          await _withRecoveredDocumentDate(
            await _offlineInvoiceTax.projectPending(
                widget.businessId, widget.documentId, cached)));
        if (!mounted || generation != _loadGeneration) return;
        setState(() {
          _detail = datedCached;
          _primeInvoiceExpenses();
          _warrantyDetail = _cachedWarrantyDetail(datedCached);
          if (!_notesDirty && !_notesFocusNode.hasFocus) {
            _notesController.text = datedCached['memo']?.toString() ?? '';
          }
          _loading = false;
          _error = null;
        });
        _scheduleInitialActionIfNeeded();
      } else {
        setState(() {
          _loading = false;
          _error = error.toString();
        });
      }
    }
  }

  int get _version =>
      int.tryParse(_detail?['row_version']?.toString() ?? '') ?? 1;

  num _number(Object? raw) => num.tryParse(raw?.toString() ?? '') ?? 0;

  num _lineNetAmount(Map<String, dynamic> line) {
    if (line.containsKey('net_amount') && line['net_amount'] != null) {
      return _number(line['net_amount']);
    }
    return _number(line['quantity']) * _number(line['unit_price']);
  }

  String _money(Object? raw) =>
      NumberFormat.currency(symbol: '\$').format(_number(raw));

  bool _warrantyPaymentProcessed({bool pendingOnly = false, bool localOnly = false}) {
    final receipt = WarrantyPaymentAmounts.receipt(_warrantyDetail,
      List<dynamic>.from(_detail?['payments'] ?? const []).whereType<Map>()
        .map((raw) => Map<String, dynamic>.from(raw)));
    return receipt != null &&
      (!pendingOnly || receipt['state']?.toString() == 'pending') &&
      (!localOnly || receipt['pending_sync'] == true);
  }

  bool get _hasWarrantyReceipt => WarrantyPaymentAmounts.hasCandidateReceipt(
    _warrantyDetail, List<dynamic>.from(_detail?['payments'] ?? const [])
      .whereType<Map>().map((raw) => Map<String, dynamic>.from(raw)));

  String _paymentDate(Object? raw) {
    final value = raw?.toString().trim() ?? '';
    if (value.isEmpty) return '';
    final parsed = DateTime.tryParse(value);
    if (parsed == null) return '';
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
      return DateFormat('MMM d, yyyy').format(parsed);
    }
    return DateFormat('MMM d, yyyy  h:mm a').format(parsed.toLocal());
  }

  Future<bool> _ownerForceReopen() async {
    if (!_canForceReopen || _busy) return false;
    final reason = TextEditingController();
    ModalRoute<dynamic>? reopenDialogRoute;
    final confirmed = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        reopenDialogRoute ??= ModalRoute.of(dialogContext);
        return _historicalInvoiceReopenDialog(dialogContext, reason);
      },
    );
    await reopenDialogRoute?.completed;
    reason.dispose();
    if (!mounted || confirmed == null || !_canForceReopen || _busy) return false;
    if (!BriskersConnectionModeController.instance.forceOnline) {
      return _run(() async {
        final grant = await DeviceOwnerAuthorization.instance.authority
            .authorizeLocal(widget.businessId);
        if (!mounted) return;
        grant.assertValid(widget.businessId, supabase.auth.currentUser?.id ?? '');
        await LocalInvoiceClosure().reopen(
          widget.businessId, widget.documentId, isOwner: widget.isOwner,
          reason: confirmed,
        );
      });
    }
    return _run(() async { await _api.ownerForceReopenInvoice(
      widget.businessId,
      widget.documentId,
      expectedVersion: _version,
      reason: confirmed,
    ); await LocalInvoiceClosureStore(localDatabase).serverReopened(widget.businessId,widget.documentId); });
  }

  Future<void> _reviseIssuedEstimate() async {
    if (!_canReviseIssuedEstimate || _busy) return;
    if (BriskersConnectionModeController.instance.forceOffline) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Connect to verify this older estimate before revising it.'),
      ));
      return;
    }
    final version = _version;
    final documentId =
        _detail?['_server_document_id']?.toString() ?? widget.documentId;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Revise issued estimate?'),
        content: const Text(
          'Keep the same estimate number and save the original in its revision history.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Enable editing'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || !_canReviseIssuedEstimate || _busy) {
      return;
    }
    await _run(() => _api.enableIssuedEstimateRevision(
      widget.businessId,
      documentId,
      expectedVersion: version,
    ));
  }

  Future<void> _enableImportedInvoiceEditing() async {
    if (_busy || _detail?['legacy_editable'] != true) return;
    await _run(() => _api.enableImportedInvoiceEditing(
      widget.businessId,
      widget.documentId,
    ));
  }

  Future<void> _openAddItemChoices({DocumentLinePlacement? placement}) async {
    if (_readOnly || _busy) {
      return;
    }
    await _collapseWorkspaceHeader();
    if (!mounted) {
      return;
    }
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.inventory_2_outlined, color: BriskersColors.tabBlue),
              title: Text(tr('addFromItemList')),
              onTap: () => Navigator.pop(sheetContext, 'catalog'),
            ),
            ListTile(
              leading: Icon(Icons.add_box_outlined, color: _documentActionColor),
              title: Text(tr('addCustomLine')),
              onTap: () => Navigator.pop(sheetContext, 'custom'),
            ),
            if (placement == null) ListTile(
              leading: const Icon(Icons.percent_outlined, color: BriskersColors.customersPage),
              title: Text(tr('addDiscount')),
              onTap: () => Navigator.pop(sheetContext, 'discount'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || _readOnly || _busy) return;
    if (action == 'catalog') {
      await _addCatalogItem(placement: placement);
    }
    if (action == 'custom') {
      await _addCustomLine(placement: placement);
    }
    if (action == 'discount') {
      await _addDiscount();
    }
  }

  bool get _canAddTaskLabor => widget.isOwner && _detail?['kind'] == 'invoice' && !_readOnly &&
      const {'draft','issued','open','reopened'}.contains(_detail?['status']) &&
      !const {'closed','paid','void','finalized'}.contains(_detail?['display_status_code']);

  Future<void> _runInitialAction(String action) async {
    switch (action) {
      case 'add_labor':
        if (!_canAddTaskLabor) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Open an editable invoice to add labor.')));
          return;
        }
        await _addCustomLine(laborOnly: true);
        break;
      case 'add_item':
        await _openAddItemChoices();
        break;
      case 'edit':
        await _editDocumentHeader();
        break;
      case 'copy':
        await _copyDocument();
        break;
      case 'add_expense':
        await _addInvoiceExpense();
        break;
      case 'expenses':
        await _showInvoiceExpenses();
        break;
      case 'payment':
        await _enterPayment();
        break;
      case 'findings':
        await _showInvoiceFindings();
        break;
      case 'job':
        await _openLinkedJob();
        break;
      case 'preview':
        await _previewPdf();
        break;
      case 'undo_audited_conversion':
        await _undoAuditedConversion();
        break;
      case 'convert_new':
        await _convertEstimateToNewInvoice();
        break;
      case 'add_to_invoice':
        await _addEstimateToExistingInvoice();
        break;
      case 'send':
        await _showSendMenu();
        break;
    }
  }

  Future<bool> _run(Future<void> Function() action, {bool localOnly = false}) async {
    if (_busy) return false;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      await _load(fastAfterMutation: true, localOnly: localOnly);
      return true;
    } catch (error) {
      if (mounted) setState(() => _error = error is StateError ? error.message.toString() : error.toString());
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Item additions never wait for an entire Invoice detail RPC to redraw
  /// locally saved lines and totals. All other mutations keep _run's existing
  /// full authorization/reconciliation behavior.
  Future<void> _runAddLine(Future<bool> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final writtenLocally = await action();
      if (writtenLocally) {
        // An RPC started before this local commit may not replace the fresh
        // local line or totals with an older server snapshot.
        ++_loadGeneration;
        final saved = await _detailCache.load(
          widget.businessId, widget.documentId,
        );
        if (saved == null) {
          throw StateError('The locally saved invoice cannot be displayed.');
        }
        if (!mounted) return;
        setState(() {
          _detail = saved;
          _loading = false;
          _error = null;
        });
        _startLineBackgroundSync();
      } else {
        // The first-ever uncached invoice falls back to online authorization.
        await _load(fastAfterMutation: true);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _lineSyncBusy = false;
  bool _lineSyncAgain = false;
  void _startLineBackgroundSync() {
    if (BriskersConnectionModeController.instance.forceOffline) return;
    if (_lineSyncBusy) {
      _lineSyncAgain = true;
      return;
    }
    _lineSyncBusy = true;
    unawaited(() async {
      try {
        do {
          _lineSyncAgain = false;
          await _offlineDocumentEdit.flush(widget.businessId);
        } while (_lineSyncAgain &&
            !BriskersConnectionModeController.instance.forceOffline);
      } catch (_) {
        // Preserve the durable outbox for a subsequent sync attempt.
      } finally {
        _lineSyncBusy = false;
      }
    }());
  }

  Future<bool> _addLineLocalAware({
    required String name,
    String? description,
    String? itemId,
    required num quantity,
    required num unitPrice,
    required num taxRate,
    required String lineKind,
    DocumentLinePlacement? placement,
  }) async {
    if (_offlineDocumentDraft.isLocalDraftId(widget.documentId)) {
      await _offlineDocumentDraft.addLine(
        widget.businessId,
        widget.documentId,
        name: name,
        description: description,
        itemId: itemId,
        quantity: quantity,
        unitPrice: unitPrice,
        taxRate: taxRate,
        lineKind: lineKind,
        placement: placement,
      );
      return true;
    }
    // In Auto, a fully downloaded and authorized invoice can be edited
    // against its existing on-device detail; the server synchronizes later.
    // If this device has never cached the detail, retain the existing safe
    // online path instead of inventing a partial invoice.
    final locallySaved = await _detailCache.load(
      widget.businessId, widget.documentId,
    );
    if (BriskersConnectionModeController.instance.forceOffline ||
        locallySaved != null) {
      await _offlineDocumentEdit.addLine(
        widget.businessId,
        widget.documentId,
        name: name,
        description: description,
        itemId: itemId,
        quantity: quantity,
        unitPrice: unitPrice,
        taxRate: taxRate,
        lineKind: lineKind,
        placement: placement,
      );
      return true;
    }
    if (placement != null) {
      throw StateError('Reload this document before inserting an item.');
    }
    await _api.addDocumentLine(
      widget.businessId,
      widget.documentId,
      expectedVersion: _version,
      name: name,
      description: description,
      itemId: itemId,
      quantity: quantity,
      unitPrice: unitPrice,
      taxRate: taxRate,
      lineKind: lineKind,
    );
    return false;
  }

  Future<void> _updateLineLocalAware(
    Map<String, dynamic> line, {
    required String name,
    String? description,
    required num quantity,
    required num unitPrice,
    required num taxRate,
    required String lineKind,
    String? replacementItemId,
    String? replacementPricingUnit,
  }) async {
    if (_offlineDocumentDraft.isLocalDraftId(widget.documentId)) {
      await _offlineDocumentDraft.updateLine(
        widget.businessId,
        widget.documentId,
        line['id'].toString(),
        name: name,
        description: description,
        quantity: quantity,
        unitPrice: unitPrice,
        taxRate: taxRate,
        lineKind: lineKind,
        replacementItemId: replacementItemId,
        replacementPricingUnit: replacementPricingUnit,
      );
      return;
    }
    if (BriskersConnectionModeController.instance.forceOffline) {
      await _offlineDocumentEdit.updateLine(
        widget.businessId,
        widget.documentId,
        line['id'].toString(),
        name: name,
        description: description,
        quantity: quantity,
        unitPrice: unitPrice,
        taxRate: taxRate,
        lineKind: lineKind,
        replacementItemId: replacementItemId,
        replacementPricingUnit: replacementPricingUnit,
      );
      return;
    }
    await _api.updateDocumentLineV2(
      widget.businessId,
      line['id'].toString(),
      expectedVersion: _version,
      name: name,
      quantity: quantity,
      unitPrice: unitPrice,
      taxRate: taxRate,
      description: description,
      lineKind: lineKind,
      replacementItemId: replacementItemId,
    );
  }

  Future<void> _deleteLineLocalAware(Map<String, dynamic> line) async {
    if (_offlineDocumentDraft.isLocalDraftId(widget.documentId)) {
      await _offlineDocumentDraft.deleteLine(
        widget.businessId,
        widget.documentId,
        line['id'].toString(),
      );
      return;
    }
    if (BriskersConnectionModeController.instance.forceOffline) {
      await _offlineDocumentEdit.deleteLine(
        widget.businessId,
        widget.documentId,
        line['id'].toString(),
      );
      return;
    }
    await _api.deleteDocumentLine(
      widget.businessId,
      line['id'].toString(),
      expectedVersion: _version,
    );
  }

  Future<void> _copyLineLocalAware(Map<String, dynamic> line) async {
    if (_offlineDocumentDraft.isLocalDraftId(widget.documentId)) {
      await _offlineDocumentDraft.copyLine(
        widget.businessId,
        widget.documentId,
        line['id'].toString(),
      );
      return;
    }
    if (BriskersConnectionModeController.instance.forceOffline) {
      await _offlineDocumentEdit.copyLine(
        widget.businessId,
        widget.documentId,
        line['id'].toString(),
      );
      return;
    }
    await _api.copyDocumentLine(
      widget.businessId,
      line['id'].toString(),
      expectedVersion: _version,
    );
  }

  Future<void> _moveLineLocalAware(
    Map<String, dynamic> line,
    String direction,
  ) async {
    if (_offlineDocumentDraft.isLocalDraftId(widget.documentId)) {
      await _offlineDocumentDraft.moveLine(
        widget.businessId,
        widget.documentId,
        line['id'].toString(),
        direction,
      );
      return;
    }
    if (BriskersConnectionModeController.instance.forceOffline) {
      await _offlineDocumentEdit.moveLine(
        widget.businessId,
        widget.documentId,
        line['id'].toString(),
        direction,
      );
      return;
    }
    await _api.moveDocumentLine(
      widget.businessId,
      line['id'].toString(),
      expectedVersion: _version,
      direction: direction,
    );
  }

  Future<void> _saveMemoLocalAware(String? memo) async {
    if (_offlineDocumentDraft.isLocalDraftId(widget.documentId)) {
      await _offlineDocumentDraft.saveMemo(
        widget.businessId,
        widget.documentId,
        memo,
      );
      return;
    }
    if (BriskersConnectionModeController.instance.forceOffline) {
      await _offlineDocumentEdit.saveMemo(
        widget.businessId,
        widget.documentId,
        memo,
      );
      return;
    }
    await _api.updateDocumentNotes(
      widget.businessId,
      widget.documentId,
      expectedVersion: _version,
      memo: memo,
    );
  }

  Future<Map<String, dynamic>?> _translateManualEntry(
    Map<String, dynamic> input, {
    bool translateName = true,
    bool translateDescription = true,
  }) async {
    if (!BriskersLanguageController.instance.isSpanish) {
      return input;
    }

    final keys = <String>[];
    final texts = <String>[];

    void addField(String key, bool enabled) {
      if (!enabled) return;
      final value = input[key]?.toString() ?? '';
      keys.add(key);
      texts.add(value);
    }

    addField('name', translateName);
    addField('description', translateDescription);

    if (texts.isEmpty) return input;

    try {
      final translated = await _api.translateManualDocumentText(
        widget.businessId,
        texts,
      );
      if (translated.length != texts.length) {
        throw Exception('Translation result was incomplete.');
      }

      final result = Map<String, dynamic>.from(input);
      for (var index = 0; index < keys.length; index++) {
        final value = translated[index].trim();
        result[keys[index]] = value.isEmpty ? null : value;
      }
      return result;
    } catch (error) {
      if (!mounted) return null;
      setState(() {
        _error =
            'Could not translate the Spanish text to English. Please try again.\n$error';
      });
      return null;
    }
  }

  Future<String?> _translateManualNote(String value) async {
    if (!BriskersLanguageController.instance.isSpanish ||
        value.trim().isEmpty) {
      return value;
    }

    try {
      final translated = await _api.translateManualDocumentText(
        widget.businessId,
        [value],
      );
      if (translated.isEmpty) {
        throw Exception('Translation result was empty.');
      }
      return translated.first.trim();
    } catch (error) {
      if (!mounted) return null;
      setState(() {
        _error =
            'Could not translate the Spanish note to English. Please try again.\n$error';
      });
      return null;
    }
  }

  Future<void> _addInvoiceExpense() async {
    if (_estimate || !_canManageInvoiceExpenses || _detail == null) return;
    final number = _detail!['document_number']?.toString().trim() ?? '';
    final jobId = _detail!['job_id']?.toString();
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ExpenseEntryScreen(
          businessId: widget.businessId,
          jobId: jobId == null || jobId.isEmpty ? null : jobId,
          documentId: widget.documentId,
          contextLabel: number.isEmpty ? 'This invoice' : 'Invoice #$number',
        ),
      ),
    );
    if (changed == true) {
      _invoiceExpensesTabFuture = null; _invoiceExpensesTabRows = null;
      await _load();
    }
  }

  Future<List<Map<String, dynamic>>>? _invoiceExpensesTabFuture;
  String? _invoiceExpensesScope;
  List<Map<String, dynamic>>? _invoiceExpensesTabRows;

  // Begin the local read with the invoice, while Items is already visible.
  // Retain this same future on the first Expenses mount and subsequent visits.
  void _primeInvoiceExpenses() {
    unawaited(_refreshSavedSignatureStatus());
    if (_detail == null || _estimate || !_canManageInvoiceExpenses) { return; }
    final scope = '${widget.documentId}/${_detail?['job_id'] ?? ''}';
    if (_invoiceExpensesTabFuture != null && _invoiceExpensesScope == scope) { return; }
    _invoiceExpensesScope = scope;
    _invoiceExpensesTabRows = null;
    final future = _invoiceTabExpenses();
    _invoiceExpensesTabFuture = future;
    // The tab owns error presentation; preloading must not emit an unhandled
    // asynchronous error before a user selects that tab.
    unawaited(future.then<void>((rows) {
      if (mounted && identical(_invoiceExpensesTabFuture, future)) {
        setState(() => _invoiceExpensesTabRows = rows);
      }
    }, onError: (Object error, StackTrace stack) {}));
  }

  Future<List<Map<String, dynamic>>> _invoiceTabExpenses() async {
    final rows = await InvoiceExpenseReader().load(
      businessId: widget.businessId,
      documentId: widget.documentId,
      jobId: _detail?['job_id']?.toString(),
      offline: BriskersConnectionModeController.instance.forceOffline ||
          _offlineDocumentDraft.isLocalDraftId(widget.documentId),
      fetchRemote: () => _api.documentExpenses(widget.businessId, widget.documentId),
    );
    if (rows == null) {
      throw StateError('Linked expenses are not available offline yet.');
    }
    return rows;
  }

  Widget _invoiceExpensesTab() {
    if (!_canManageInvoiceExpenses) {
      return const Center(child: Text('Expenses access is not permitted.'));
    }
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
        child: Row(children: [
          const Expanded(child: Text('Linked expenses',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
          IconButton(
            tooltip: 'Add expense',
            icon: const Icon(Icons.add_circle_outline),
            color: BriskersColors.expenses,
            onPressed: _canManageInvoiceExpenses && !_busy
                ? _addInvoiceExpense : null,
          ),
        ]),
      ),
      // Reuse the local read started with the invoice; mounting a tab does
      // not restart the archive lookup.
      Expanded(child: Builder(builder: (_) => FutureBuilder<List<Map<String, dynamic>>>(
        future: _invoiceExpensesTabFuture ??= _invoiceTabExpenses(),
        initialData: _invoiceExpensesTabRows,
        builder: (context, snapshot) {
          if (!snapshot.hasData && !snapshot.hasError) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Linked expenses could not be loaded: ${snapshot.error}'),
            ));
          }
          final expenses = snapshot.data ?? const <Map<String, dynamic>>[];
          if (expenses.isEmpty) {
            return const Center(child: Text('No expenses linked to this invoice or job.'));
          }
          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 18),
            itemCount: expenses.length,
            itemBuilder: (context, index) {
              final item = expenses[index];
              final id = item['id']?.toString() ?? '';
              final vendor = (item['vendor'] ?? item['counterparty'] ?? 'Expense').toString();
              final income = item['direction']?.toString() == 'income';
              final color = income ? const Color(0xFF169B62) : BriskersColors.expenses;
              // The full-screen Invoice Expenses tab previously omitted
              // the receipt picture count shown by the invoice's expense
              // action sheet. Display only documented metadata; do not imply
              // any remote photograph has already been downloaded offline.
              final receiptCount = int.tryParse(
                item['receipt_count']?.toString() ?? '',
              ) ?? (item['attachments'] is List
                  ? (item['attachments'] as List).length
                  : 0);
              return Card(child: ListTile(
                leading: Icon(income ? Icons.south_west : Icons.north_east, color: color),
                title: Text(vendor, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 16.5,
                    fontWeight: FontWeight.w800)),
                subtitle: Text(item['transaction_date']?.toString() ?? ''),
                // Match the main Expenses & Income amount style, and keep
                // receipt photo metadata visible on the invoice's Expenses tab.
                trailing: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text('${income ? '+' : '-'}${_money(item['amount'])}',
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: TextStyle(fontSize: 17.5,
                        fontWeight: FontWeight.w900, color: color)),
                    if (receiptCount > 0) ...[
                      const SizedBox(height: 3),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.photo_outlined, color: color, size: 16),
                          const SizedBox(width: 3),
                          Text('$receiptCount',
                            style: TextStyle(
                              color: color,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            )),
                        ],
                      ),
                    ],
                  ],
                ),
                onTap: id.isEmpty ? null : () async {
                  await Navigator.push<void>(context, MaterialPageRoute(
                    builder: (_) => ExpenseDetailScreen(
                      businessId: widget.businessId,
                      transactionId: id,
                      roleCode: _navigationRoleCode,
                      canDeleteTransaction: widget.isOwner && _navigationRoleCode == 'owner',
                      // Existing visible transaction is safe as read-only preview.
                      cachedDetail: Map<String, dynamic>.from(item),
                    ),
                  ));
                  if (mounted) {
                    setState(() => _invoiceExpensesTabFuture = null);
                  }
                },
              ));
            },
          );
        },
      ))),
    ]);
  }

  Future<void> _showInvoiceExpenses() async {
    if (_estimate || !_canManageInvoiceExpenses) return;
    try {
      final offline = BriskersConnectionModeController.instance.forceOffline ||
          _offlineDocumentDraft.isLocalDraftId(widget.documentId);
      final cached = await InvoiceExpenseReader().load(
        businessId: widget.businessId,
        documentId: widget.documentId,
        jobId: _detail?['job_id']?.toString(),
        offline: offline,
        fetchRemote: () => _api.documentExpenses(widget.businessId, widget.documentId),
      );
      final expenses = cached ?? const <Map<String, dynamic>>[];
      if (!mounted) return;

      if (offline && cached == null) {
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Offline expenses not synchronized'),
            content: const Text(
              'Connect using Auto and run Local Database Sync to save '
              'the linked expense history before working offline.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('OK'),
              ),
            ],
          ),
        );
        return;
      }

      if (expenses.isEmpty) {
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('No related expenses'),
            content: Text(
              (_detail?['job_number']?.toString() ?? '').isEmpty
                  ? 'There are no expenses or credits linked to this invoice yet.'
                  : 'There are no expenses or credits linked to this invoice '
                      'or its job yet.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: BriskersColors.expenses,
                  foregroundColor: Colors.white,
                ),
                onPressed: () {
                  Navigator.pop(dialogContext);
                  _addInvoiceExpense();
                },
                icon: const Icon(Icons.add_card_outlined),
                label: const Text('Add expense'),
              ),
            ],
          ),
        );
        return;
      }

      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (sheetContext) => SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(sheetContext).height * 0.72,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          (_detail?['job_number']?.toString() ?? '').isEmpty
                              ? tr('invoiceExpensesCredits')
                              : tr('jobInvoiceExpenses'),
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          Navigator.pop(sheetContext);
                          await _addInvoiceExpense();
                        },
                        icon: const Icon(Icons.add_card_outlined),
                        label: Text(tr('add')),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 18),
                    itemCount: expenses.length,
                    itemBuilder: (context, index) {
                      final expense = expenses[index];
                      final id = expense['id']?.toString() ?? '';
                      final vendor =
                          expense['vendor']?.toString() ?? 'Expense';
                      final category =
                          expense['category']?.toString() ?? '';
                      final date =
                          expense['transaction_date']?.toString() ?? '';
                      final scope =
                          expense['scope']?.toString() ?? 'invoice';
                      final jobNumber =
                          expense['job_number']?.toString() ?? '';
                      final scopeLabel = scope == 'invoice'
                          ? tr('invoiceLinked')
                          : (jobNumber.isEmpty
                              ? tr('jobExpense')
                              : '${tr('jobLabel')} $jobNumber');
                      final receiptCount = int.tryParse(
                            expense['receipt_count']?.toString() ?? '',
                          ) ??
                          0;
                      final income =
                          expense['direction']?.toString() == 'income';
                      final directionColor = income
                          ? const Color(0xFF169B62)
                          : const Color(0xFFC62828);

                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: id.isEmpty
                              ? null
                              : () async {
                                  Navigator.pop(sheetContext);
                                  await Navigator.push<void>(
                                    this.context,
                                    MaterialPageRoute(
                                      builder: (_) => ExpenseDetailScreen(
                                        businessId: widget.businessId,
                                        transactionId: id,
                                        roleCode: _navigationRoleCode,
                                        canDeleteTransaction: widget.isOwner && _navigationRoleCode == 'owner',
                                        cachedDetail: Map<String, dynamic>.from(expense),
                                      ),
                                    ),
                                  );
                                  await _load();
                                },
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                CircleAvatar(
                                  radius: 20,
                                  backgroundColor:
                                      directionColor.withValues(alpha: 0.10),
                                  child: Icon(
                                    income
                                        ? Icons.south_west
                                        : Icons.north_east,
                                    color: directionColor,
                                    size: 22,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        vendor,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 16.5,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      Text(
                                        <String>[
                                          scopeLabel,
                                          if (category.isNotEmpty) category,
                                          if (date.isNotEmpty) date,
                                        ].join(' • '),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      '${income ? '+' : '-'}${_money(expense['amount'])}',
                                      style: TextStyle(
                                        fontSize: 17.5,
                                        fontWeight: FontWeight.w900,
                                        color: directionColor,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (receiptCount > 0) ...[
                                          Icon(
                                            Icons.photo_outlined,
                                            size: 17,
                                            color: directionColor,
                                          ),
                                          const SizedBox(width: 2),
                                          Text(
                                            '$receiptCount',
                                            style: TextStyle(
                                              color: directionColor,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                        ],
                                        const Icon(
                                          Icons.chevron_right,
                                          size: 21,
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _addCatalogItem({DocumentLinePlacement? placement}) async {
    if (_readOnly) return;

    List<Map<String, dynamic>> items;
    try {
      final forceOffline =
          BriskersConnectionModeController.instance.forceOffline;
      if (!forceOffline) {
        await _catalogSync.ensureBootstrap(widget.businessId);
      }
      items = await _localCatalog.items(
        widget.businessId,
        includeInactive: false,
      );
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
      return;
    }

    if (!mounted) return;

    // Start category lookup while owner searches, never after a blank picker.
    final categoriesFuture = const LocalItemCategoriesCache().forInvoiceEditor(
      widget.businessId,
      forceOffline: BriskersConnectionModeController.instance.forceOffline,
      localCatalogItems: items,
    );
    final searchController = TextEditingController();
    var filtered = List<Map<String, dynamic>>.from(items);

    final selected = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            Future<void> filter(String value) async {
              final results = await _localCatalog.items(
                widget.businessId,
                search: value.trim().isEmpty ? null : value,
                includeInactive: false,
              );
              if (!sheetContext.mounted) return;
              setSheetState(() {
                filtered = results;
              });
            }

            final keyboard = MediaQuery.viewInsetsOf(sheetContext).bottom;
            final availableHeight =
                MediaQuery.sizeOf(sheetContext).height - keyboard;

            return AnimatedPadding(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOut,
              padding: EdgeInsets.only(bottom: keyboard),
              child: SizedBox(
                height: availableHeight * 0.78,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: TextField(
                        controller: searchController,
                        autofocus: true,
                        textInputAction: TextInputAction.search,
                        onChanged: filter,
                        decoration: InputDecoration(
                          labelText: tr('searchItems'),
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: searchController.text.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: 'Clear',
                                  icon: const Icon(Icons.close),
                                  onPressed: () {
                                    searchController.clear();
                                    filter('');
                                  },
                                ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: _accent,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () => Navigator.pop(sheetContext, {
                            '_new_catalog_item': true,
                            '_initial_name': searchController.text.trim(),
                          }),
                          icon: const Icon(Icons.add),
                          label: const Text('New Catalog Item'),
                        ),
                      ),
                    ),
                    Expanded(
                      child: filtered.isEmpty
                          ? Center(child: Text(tr('noMatchingItems')))
                          : ListView.builder(
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              itemCount: filtered.length,
                              itemBuilder: (context, index) {
                                final item = filtered[index];
                                return ListTile(
                                  leading: CircleAvatar(
                                    backgroundColor:
                                        _accent.withValues(alpha: 0.12),
                                    child: Icon(
                                      Icons.inventory_2_outlined,
                                      color: _accent,
                                    ),
                                  ),
                                  title: Text(
                                    item['name']?.toString() ?? '',
                                  ),
                                  subtitle: Text(
                                    <String>[
                                      if ((item['category']?.toString() ?? '')
                                          .isNotEmpty)
                                        item['category'].toString(),
                                      _money(item['selling_price']),
                                    ].join(' • '),
                                  ),
                                  onTap: () =>
                                      Navigator.pop(sheetContext, item),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    searchController.dispose();

    if (selected == null || !mounted) return;
    Map<String, dynamic> chosenItem = selected;
    if (selected['_new_catalog_item'] == true) {
      final categories = await categoriesFuture;
      if (!mounted) return;
      final created = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (_) => CatalogItemDialog(
          categories: categories,
          initialName: selected['_initial_name']?.toString() ?? '',
        ),
      );
      if (created == null || !mounted) return;
      try {
        await _catalogSync.queueSave(
          widget.businessId,
          name: created['name'].toString(),
          description: created['description']?.toString(),
          itemType: created['item_type'].toString(),
          sellingPrice: created['selling_price'] as num,
          pricingUnit: created['pricing_unit']?.toString(),
          cost: created['cost'] as num,
          taxable: created['taxable'] == true,
          category: created['category']?.toString(),
          barcode: created['barcode']?.toString(),
          active: created['active'] == true,
          defaultMechanicMinutes: created['default_mechanic_minutes'] as int?,
          expenseReminder: created['expense_reminder'] as bool?,
        );
        // Local catalog creates have provisional non-UUID IDs. Add the item
        // as a normal invoice line without passing the provisional ID to
        // the server; catalog synchronization continues independently.
        chosenItem = {...created, 'id': null};
        unawaited(_catalogSync.flush(widget.businessId)
          .catchError((Object error) {
            debugPrint('New catalog item sync deferred: $error');
          }));
      } catch (error) {
        if (mounted) {
          setState(() => _error = 'Could not save new catalog item: $error');
        }
        return;
      }
    }

    if (chosenItem['taxable'] == true &&
        BriskersConnectionModeController.instance.forceOffline &&
        !_taxSettingsCached) {
      setState(() {
        _error =
            'The shop sales-tax settings are not saved on this device yet. '
            'Switch online and run Sync now once, then return to Force Offline.';
      });
      return;
    }

    final line = <String, dynamic>{
      'name': chosenItem['name']?.toString() ?? 'Item',
      'description': chosenItem['description']?.toString(),
      'quantity': 1,
      'unit_price': _number(chosenItem['selling_price']),
      'tax_rate': chosenItem['taxable'] == true ? _defaultTaxRate : 0,
      'line_kind': 'item',
    };

    if (!mounted) return;
    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _EditLineDialog(
        line: line,
        accent: _documentActionColor,
        title: _estimate ? 'Add item to estimate' : 'Add item to invoice',
        saveLabel: _estimate ? 'Add to Estimate' : 'Add to Invoice',
        lockCatalogFields: true,
        addingCatalogItem: true,
        selectCatalogItem: _selectReplacementCatalogItem,
        clearNumericOnFirstTap: true,
      ),
    );
    if (result == null) return;
    final translatedResult = await _translateManualEntry(
      result,
      translateName: false,
    );
    if (translatedResult == null) return;

    await _runAddLine(() async {
      return _addLineLocalAware(
        name: translatedResult['name'].toString(),
        description: translatedResult['description']?.toString(),
        itemId: (translatedResult['replacement_item_id'] ?? chosenItem['id'])
            ?.toString(),
        quantity: translatedResult['quantity'] as num,
        unitPrice: translatedResult['unit_price'] as num,
        taxRate: translatedResult['tax_rate'] as num,
        lineKind: translatedResult['line_kind'].toString(),
        placement: placement,
      );
    });
  }

  Future<void> _addCustomLine({
    bool laborOnly = false,
    DocumentLinePlacement? placement,
  }) async {
    if (_readOnly) return;

    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _EditLineDialog(
        line: <String, dynamic>{
          'name': '',
          'description': '',
          'line_kind': laborOnly ? 'labor' : 'item',
          'quantity': 1,
          'unit_price': 0,
          'tax_rate': _defaultTaxRate,
        },
        accent: _documentActionColor,
        title: laborOnly ? 'Add Labor Task' : 'Add custom line',
        lockLineKind: laborOnly,
        saveLabel: 'Add',
        clearNumericOnFirstTap: true,
      ),
    );
    if (result == null) return;
    final translatedResult = await _translateManualEntry(result);
    if (translatedResult == null) return;

    await _runAddLine(() async {
      if (laborOnly && !_canAddTaskLabor) {
        throw StateError('This invoice is no longer editable.');
      }
      return _addLineLocalAware(
        name: translatedResult['name'].toString(),
        description: translatedResult['description']?.toString(),
        quantity: translatedResult['quantity'] as num,
        unitPrice: translatedResult['unit_price'] as num,
        taxRate: translatedResult['tax_rate'] as num,
        lineKind: translatedResult['line_kind'].toString(),
        placement: placement,
      );
    });
  }

  Future<Map<String, dynamic>?> _selectReplacementCatalogItem() async {
    final items = await _localCatalog.items(widget.businessId, includeInactive: false);
    if (!mounted) return null;
    final selected = await showModalBottomSheet<Map<String, dynamic>>(
      context: context, isScrollControlled: true, useSafeArea: true,
      showDragHandle: true,
      builder: (_) => InvoiceItemPicker(
        items: items, accent: _documentActionColor, title: tr('chooseItem'),
      ),
    );
    if (selected == null) return null;
    if (selected['taxable'] == true && !_taxSettingsCached) {
      throw StateError('The shop sales-tax settings are not saved on this device yet. Run Sync now once before selecting a taxable item.');
    }
    return {...selected, 'tax_rate': selected['taxable'] == true ? _defaultTaxRate : 0};
  }

  Future<void> _editLine(Map<String, dynamic> line) async {
    if (_readOnly) return;

    if (line['line_kind']?.toString() == 'discount') {
      await _editDiscount(line);
      return;
    }

    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _EditLineDialog(
        line: line,
        accent: _documentActionColor,
        title: tr('editInvoiceItem'),
        saveLabel: tr('saveChanges'),
        lockCatalogFields: line['item_id'] != null,
        selectCatalogItem: _selectReplacementCatalogItem,
      ),
    );
    if (result == null) return;
    final translatedResult = await _translateManualEntry(result);
    if (translatedResult == null) return;

    await _run(() async {
      await _updateLineLocalAware(
        line,
        name: translatedResult['name'].toString(),
        quantity: translatedResult['quantity'] as num,
        unitPrice: translatedResult['unit_price'] as num,
        taxRate: translatedResult['tax_rate'] as num,
        description: translatedResult['description']?.toString(),
        lineKind: translatedResult['line_kind'].toString(),
        replacementItemId: translatedResult['replacement_item_id']?.toString(),
        replacementPricingUnit: translatedResult['replacement_pricing_unit']?.toString(),
      );
    });
  }

  Future<void> _addDiscount() async {
    if (_readOnly) return;

    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _DiscountDialog(
        accent: _documentActionColor,
      ),
    );
    if (result == null) return;
    final translatedResult = await _translateManualEntry(result);
    if (translatedResult == null) return;

    await _run(() async {
      await _api.addDocumentDiscount(
        widget.businessId,
        widget.documentId,
        expectedVersion: _version,
        name: translatedResult['name'].toString(),
        method: translatedResult['method'].toString(),
        value: translatedResult['value'] as num,
        timing: translatedResult['timing'].toString(),
        description: translatedResult['description']?.toString(),
      );
    });
  }

  Future<void> _editDiscount(Map<String, dynamic> line) async {
    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _DiscountDialog(
        line: line,
        accent: _documentActionColor,
      ),
    );
    if (result == null) return;
    final translatedResult = await _translateManualEntry(result);
    if (translatedResult == null) return;

    await _run(() async {
      await _api.updateDocumentDiscount(
        widget.businessId,
        line['id'].toString(),
        expectedVersion: _version,
        name: translatedResult['name'].toString(),
        method: translatedResult['method'].toString(),
        value: translatedResult['value'] as num,
        timing: translatedResult['timing'].toString(),
        description: translatedResult['description']?.toString(),
      );
    });
  }

  Future<void> _deleteLine(Map<String, dynamic> line) async {
    if (_readOnly) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove line?'),
        content: Text(
          'Remove "${line['name'] ?? 'this item'}" from the document?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(tr('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            child: Text(tr('remove')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await _run(() async {
      await _deleteLineLocalAware(line);
    });
  }

  Future<void> _copyLine(Map<String, dynamic> line) async {
    if (_readOnly || _busy) return;
    await _run(() => _copyLineLocalAware(line));
  }

  Future<void> _moveLine(
    Map<String, dynamic> line,
    String direction,
  ) async {
    if (_readOnly || _busy) return;
    await _run(() => _moveLineLocalAware(line, direction));
  }

  /// Only local estimate organization is changed: no item amount, tax, or
  /// invoice line is rewritten by this shortcut.
  Future<void> _moveEstimateLineToRepairGroup(Map<String, dynamic> line) async {
    if (!widget.isOwner || !_estimate || _readOnly || _busy) return;
    final lineId = line['id']?.toString().trim() ?? '';
    if (lineId.isEmpty || RepairGroup.isGeneralCharge(line)) return;
    final detail = _detail;
    if (detail == null) return;
    final serverId = detail['_server_document_id']?.toString().trim() ?? '';
    final estimateId = serverId.isNotEmpty ? serverId : widget.documentId;

    List<RepairGroup> groups;
    try {
      groups = await _repairGroups.groups(widget.businessId, estimateId, detail);
    } catch (error) {
      if (mounted) setState(() => _error = 'Could not load repair groups: $error');
      return;
    }
    if (!mounted || !_estimate || _readOnly || _busy) return;
    if (groups.every((group) => group.isOther)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Add a repair group first.'),
      ));
      return;
    }
    final current = groups.firstWhere(
      (group) => group.lines.any((item) => item['id']?.toString() == lineId),
      orElse: () => groups.last,
    );
    final target = await showDialog<String>(
      context: context,
      builder: (dialogContext) => BriskersDialog(
        title: 'Move to repair group',
        icon: Icons.drive_file_move_outline,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final group in groups)
              ListTile(
                leading: Icon(group.isOther
                    ? Icons.inventory_2_outlined : Icons.folder_outlined),
                title: Text(group.name),
                trailing: group.id == current.id ? const Icon(Icons.check) : null,
                enabled: group.id != current.id,
                onTap: group.id == current.id
                    ? null : () => Navigator.pop(dialogContext, group.id),
              ),
          ],
        ),
        actions: [
          OutlinedButton(
            style: BriskersDialog.cancelStyle,
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (!mounted || target == null || !_estimate || _readOnly || _busy) return;
    final saved = await _run(
      () => _repairGroups.move(widget.businessId, estimateId, {lineId}, target),
      localOnly: true,
    );
    if (saved && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Repair group updated.'),
      ));
    }
  }

  Widget _documentMenuHeading(
    BuildContext context,
    String title,
    IconData icon, {
    Color accent = BriskersColors.estimateAction,
  }) {
    final colors = Theme.of(context).colorScheme;
    final ink = colors.brightness == Brightness.dark ? colors.onSurface : accent;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        tileColor: Color.alphaBlend(accent.withValues(alpha: .13), colors.surface),
        leading: Icon(icon, color: ink),
        title: Text(title, style: TextStyle(color: ink, fontWeight: FontWeight.w800)),
        trailing: IconButton(
          tooltip: 'Close',
          icon: Icon(Icons.close, color: ink),
          onPressed: () => Navigator.pop(context),
        ),
      ),
    );
  }

  Widget _documentMenuTile(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String title,
    required VoidCallback? onTap,
    String? subtitle,
    bool chevron = false,
    bool destructive = false,
    bool styled = true,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ink = onTap == null
        ? theme.disabledColor
        : theme.brightness == Brightness.dark
            ? (destructive ? colors.error : colors.onSurface)
            : color;
    return ListTile(
      enabled: onTap != null,
      shape: styled
          ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))
          : null,
      tileColor: styled && destructive
          ? Color.alphaBlend(color.withValues(alpha: .09), colors.surface)
          : null,
      leading: styled
          ? CircleAvatar(
              radius: 16,
              backgroundColor: color.withValues(alpha: onTap == null ? .06 : .13),
              foregroundColor: ink,
              child: Icon(icon, size: 19),
            )
          : Icon(icon),
      title: Text(title, style: styled
          ? TextStyle(fontWeight: FontWeight.w700, color: destructive ? ink : null)
          : null),
      subtitle: subtitle == null ? null : Text(subtitle),
      trailing: (styled && onTap != null) || chevron
          ? Icon(Icons.chevron_right, color: destructive ? ink : null)
          : null,
      onTap: onTap,
    );
  }

  Future<void> _showLineActions(
    Map<String, dynamic> line, {
    required bool canMoveUp,
    required bool canMoveDown,
  }) async {
    if (_readOnly || _busy) return;
    final anchorId = line['id']?.toString() ?? '';
    final canInsert = anchorId.trim().isNotEmpty;
    final accent = _estimate
        ? BriskersColors.estimateAction
        : _documentActionColor;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          children: [
            _documentMenuHeading(
              sheetContext, 'Item actions', Icons.tune, accent: accent,
            ),
            _documentMenuTile(
              sheetContext,
              icon: Icons.edit_outlined,
              color: accent,
              title: 'Edit item',
              onTap: () => Navigator.pop(sheetContext, 'edit'),
            ),
            _documentMenuTile(
              sheetContext,
              icon: Icons.copy_outlined,
              color: _estimate ? BriskersColors.appointments : accent,
              title: 'Copy item',
              onTap: () => Navigator.pop(sheetContext, 'copy'),
            ),
            if (_estimate && widget.isOwner &&
                !RepairGroup.isGeneralCharge(line) &&
                (line['id']?.toString().trim().isNotEmpty ?? false))
              _documentMenuTile(
                sheetContext,
                icon: Icons.drive_file_move_outline,
                color: BriskersColors.jobs,
                title: 'Move to repair group',
                onTap: () => Navigator.pop(sheetContext, 'repair_group'),
              ),
            if (!_estimate) const Divider(height: 8),
            _documentMenuTile(
              sheetContext,
              icon: Icons.arrow_upward,
              color: _estimate ? BriskersColors.jobs : accent,
              title: 'Move up',
              onTap: canMoveUp
                  ? () => Navigator.pop(sheetContext, 'up')
                  : null,
            ),
            _documentMenuTile(
              sheetContext,
              icon: Icons.arrow_downward,
              color: _estimate ? BriskersColors.jobs : accent,
              title: 'Move down',
              onTap: canMoveDown
                  ? () => Navigator.pop(sheetContext, 'down')
                  : null,
            ),
            if (canInsert) ...[
              if (!_estimate) const Divider(height: 8),
              _documentMenuTile(
                sheetContext,
                icon: Icons.add_circle_outline,
                color: BriskersColors.invoices,
                title: 'Add before',
                onTap: () => Navigator.pop(sheetContext, 'before'),
              ),
              _documentMenuTile(
                sheetContext,
                icon: Icons.add_circle_outline,
                color: BriskersColors.invoices,
                title: 'Add after',
                onTap: () => Navigator.pop(sheetContext, 'after'),
              ),
            ],
            const Divider(height: 12),
            _documentMenuTile(
              sheetContext,
              icon: Icons.delete_outline,
              color: BriskersColors.destructive,
              title: 'Delete item',
              destructive: true,
              onTap: () => Navigator.pop(sheetContext, 'delete'),
            ),
          ],
        ),
      ),
    );

    if (!mounted || action == null) return;
    if (action == 'before' || action == 'after') {
      await _openAddItemChoices(
        placement: (anchorId: anchorId, before: action == 'before'),
      );
    }
    if (action == 'edit') await _editLine(line);
    if (action == 'copy') await _copyLine(line);
    if (action == 'repair_group') await _moveEstimateLineToRepairGroup(line);
    if (action == 'up') await _moveLine(line, 'up');
    if (action == 'down') await _moveLine(line, 'down');
    if (action == 'delete') await _deleteLine(line);
  }

  /// Enrich only the PDF snapshot from the already-synced local catalog.
  /// Never alter stored invoice items, unit prices or totals.
  Future<Map<String, dynamic>> _withPdfUnits(
    Map<String, dynamic> detail,
  ) async {
    final raw = detail['lines'];
    if (raw is! List || raw.isEmpty) return detail;
    try {
      final catalog = await _localCatalog.items(widget.businessId);
      final units = <String, String>{
        for (final item in catalog)
          if ((item['pricing_unit']?.toString().trim() ?? '').isNotEmpty)
            item['id'].toString(): item['pricing_unit'].toString().trim(),
      };
      return {
        ...detail,
        'lines': raw.map((value) {
          if (value is! Map) return value;
          final line = Map<String, dynamic>.from(value);
          final itemId = line['item_id']?.toString() ?? '';
          final existing = line['pricing_unit']?.toString().trim() ?? '';
          if (existing.isEmpty && units.containsKey(itemId)) {
            line['pricing_unit'] = units[itemId];
          }
          return line;
        }).toList(),
      };
    } catch (_) {
      // A missing local catalog must never prevent invoice PDF creation.
      return detail;
    }
  }

  Future<Map<String, dynamic>> _pendingMemoForPdf(
    Map<String, dynamic> detail,
  ) async {
    final projected = await _pendingMemo.project(
      widget.businessId, widget.documentId, detail,
    );
    if (projected['_local_pending_memo'] == true) {
      // A server signature covers the old memo, never the locally edited text.
      projected.remove('signature_bytes');
      projected.remove('signer_name');
      projected.remove('signed_at');
      projected['signature_current'] = false;
    }
    return projected;
  }

  Future<void> _refreshSavedSignatureStatus() async {
    if (_estimate || _detail==null) return;
    final snapshot=_detail!;
    try {
      if(!await LocalInvoiceSignatureStore().exists(widget.businessId,widget.documentId)) return;
      final signed=await _localPdfSnapshot(snapshot);
      if(mounted && identical(snapshot,_detail)) { setState(() => _signatureStatus={
        'is_current':signed['signature_current']==true,'signer_name':signed['signer_name'],
        'signed_at':signed['signed_at'],
      }); }
    } catch (_) {
      // A failed local read never represents a verified current signature.
    }
  }

  Future<Map<String,dynamic>> _localPdfSnapshot(Map<String,dynamic> detail) async {
    final projected=await _withPdfUnits(await _pendingMemoForPdf(
      await _projectSavedInvoiceIdentity(InvoiceWarrantyPdfProjection.apply(detail))));
    return LocalInvoiceSignatureStore().project(widget.businessId,widget.documentId,projected);
  }

  Future<Map<String, dynamic>?> _preparePdf() async {
    if (_estimate && LocalEstimateNumber.existing(_detail?['document_number']) == null) {
      setState(() => _error = 'Correct the estimate number before creating a PDF.');
      return null;
    }
    final lines = List<dynamic>.from(_detail?['lines'] ?? const []);
    if (lines.isEmpty) {
      setState(() => _error = 'Add at least one item before creating a PDF.');
      return null;
    }

    if (BriskersConnectionModeController.instance.forceOffline ||
        _offlineDocumentDraft.isLocalDraftId(widget.documentId)) {
      final localDetail = _detail;
      if (localDetail == null) return null;
      return _localPdfSnapshot(localDetail);
    }

    try {
      // A stale cached draft status must never reissue an already-numbered
      // invoice just to prepare its PDF for preview or email.
      if (InvoicePdfPreparationPolicy.needsIssue(_detail)) {
        await _api.issueDocument(
          widget.businessId,
          widget.documentId,
          expectedVersion: _version,
        );
      }
      final pdfWatch = Stopwatch()..start();
      // PDF data must be current, but independent network fetches can run
      // together; never wait for each sequentially.
      final result = await Future.wait<dynamic>([
        _api.documentDetail(widget.businessId, widget.documentId),
        if (!_estimate)
          _api.documentWarrantyDetail(widget.businessId, widget.documentId)
        else
          Future.value(<String, dynamic>{}),
        if (!_estimate)
          _api.documentSignatureStatus(widget.businessId, widget.documentId)
        else
          Future.value(<String, dynamic>{}),
      ]);
      final serverDetail = await _numberedEstimate(
        Map<String, dynamic>.from(result[0] as Map),
      );
      // The document editor already projects saved/queued Miles Out over the
      // exact invoice. PDF used to ignore that projection, so its Vehicle box
      // was blank even when the same invoice showed a recorded reading.
      // Use the identical durable queue and an identity/vehicle/Job-scoped
      // fallback to the currently displayed invoice. Never change the server
      // record, payment, status or legacy mileage interpretation.
      var queuedMileage = serverDetail;
      if (!_estimate) {
        try {
          queuedMileage = await _invoiceMileage.project(
            widget.businessId, widget.documentId, serverDetail);
        } catch (_) {
          // A busy/unavailable local cache must not prevent a current server
          // invoice PDF. The exact on-screen reading is still scope-checked
          // below; no payment or close state is inferred from missing cache.
        }
      }
      final detail = _estimate ? queuedMileage
          : InvoicePdfMileageProjection.reconcile(
              documentId: widget.documentId,
              pdfDetail: queuedMileage,
              visibleDetail: _detail,
            );
      debugPrint('PERF-001 PDF current data RPCs: ${pdfWatch.elapsedMilliseconds}ms');
      unawaited(const InvoicePerformanceMetrics().record(
        widget.businessId,
        documentId: widget.documentId,
        stage: 'pdf_data',
        milliseconds: pdfWatch.elapsedMilliseconds,
      ));
      if (!_estimate) {
        final warranty = Map<String, dynamic>.from(result[1] as Map);
        detail.addAll(warranty);
        if (warranty.containsKey('extended_warranty')) {
          detail['offline_warranty_detail']=warranty;
        }
        final signature = Map<String, dynamic>.from(result[2] as Map);
        final bucket = signature['bucket']?.toString() ?? '';
        final key = signature['key']?.toString() ?? '';
        if (signature['is_current'] == true &&
            bucket.isNotEmpty &&
            key.isNotEmpty) {
          detail['signature_bytes'] =
              await _api.downloadAttachment(bucket, key);
          detail['signer_name'] = signature['signer_name'];
          detail['signed_at'] = signature['signed_at'];
          detail['signature_current'] = true;
        }

        final projected = await _withLocalPayments(detail);
        if (mounted) {
          setState(() {
            _detail = projected;
            _primeInvoiceExpenses();
            _warrantyDetail = warranty;
            _signatureStatus = signature;
          });
        }
      } else {
        final projected = await _withLocalPayments(detail);
        if (mounted) setState(() => _detail = projected);
      }
      final memoForPdf = await _pendingMemoForPdf(detail);
      detail.clear();
      detail.addAll(memoForPdf);
      return await _localPdfSnapshot(detail);
    } catch (error) {
      // Auto's network may fail while the known invoice is still safely
      // available in the local cache. Do not silently send an unverified PDF.
      // Use only the same authenticated invoice/vehicle snapshot already
      // visible in this editor, and require the owner's explicit decision.
      final cached = _detail;
      final canOffer = !_estimate && mounted &&
          InvoicePdfPreparationPolicy.isTransportFailure(error) &&
          InvoicePdfPreparationPolicy.canOfferCachedPdf(cached);
      if (canOffer && mounted) {
        final proceed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Invoice server unavailable'),
            content: const Text(
              'Briskers cannot verify the latest invoice online. '
              'You may prepare a PDF from the copy saved on this phone. '
              'Before emailing, verify the customer, items, amount paid, '
              'balance, and mileage. The saved copy may not include recent '
              'updates from another device. Continue with local copy?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Use local copy'),
              ),
            ],
          ),
        );
        if (proceed == true && mounted && cached != null) {
          setState(() => _error = null);
          return _localPdfSnapshot(cached);
        }
      }
      if (mounted) {
        setState(() => _error =
          InvoicePdfPreparationPolicy.isTransportFailure(error)
              ? 'Could not reach Briskers to prepare the invoice PDF. '
                'Check your connection or use Force Offline and verify the PDF.'
              : error.toString());
      }
      return null;
    }
  }

  Future<Uint8List> _buildDocumentPdf(Map<String, dynamic> detail) async {
    if (detail['kind'] != 'estimate') return DocumentPdfService.build(detail);

    final estimateId = detail['_server_document_id']?.toString() ??
        _detail?['_server_document_id']?.toString() ??
        widget.documentId;
    final groups = await _repairGroups.groups(widget.businessId, estimateId, detail);
    return DocumentPdfService.build(detail, repairGroups: groups);
  }

  Future<void> _previewPdf() async {
    final detail = await _preparePdf();
    if (detail == null || !mounted) return;

    try {
      final pdfRenderWatch = Stopwatch()..start();
      final bytes = await _buildDocumentPdf(detail);
      unawaited(const InvoicePerformanceMetrics().record(
        widget.businessId,
        documentId: widget.documentId,
        stage: 'pdf_render',
        milliseconds: pdfRenderWatch.elapsedMilliseconds,
      ));
      if (!mounted) return;

      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => Scaffold(
            appBar: AppBar(
              backgroundColor: _accent.withValues(alpha: 0.10),
              title: Text(_estimate ? 'Estimate PDF' : 'Invoice PDF'),
            ),
            body: PdfPreview(
              initialPageFormat: PdfPageFormat.letter,
              build: (format) async => bytes,
              pdfFileName: DocumentPdfService.fileName(detail),
              canChangeOrientation: false,
              canChangePageFormat: false,
              canDebug: false,
            ),
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not create the PDF preview. Please try again.';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not create the PDF preview.'),
        ),
      );
    }
  }

  Future<void> _printPdf() async {
    final detail = await _preparePdf();
    if (detail == null) return;
    final bytes = await _buildDocumentPdf(detail);
    await Printing.layoutPdf(
      name: DocumentPdfService.fileName(detail),
      format: PdfPageFormat.letter,
      dynamicLayout: false,
      onLayout: (format) async => bytes,
    );
  }

  Future<void> _sharePdf() async {
    final detail = await _preparePdf();
    if (detail == null) return;
    final bytes = await _buildDocumentPdf(detail);
    await Printing.sharePdf(
      bytes: bytes,
      filename: DocumentPdfService.fileName(detail),
    );
  }

  /// On Android, offers installed PDF-handling apps (including compatible
  /// printer apps) via ACTION_VIEW. The system print dialog remains available
  /// separately because some printer plugins expose only a print service.
  Future<void> _openPdfInApp() async {
    final detail = await _preparePdf();
    if (detail == null) return;
    final bytes = await _buildDocumentPdf(detail);
    final filename = DocumentPdfService.fileName(detail);

    if (Platform.isAndroid) {
      try {
        await const MethodChannel('com.briskers/pdf').invokeMethod<void>(
          'openPdfInApp',
          <String, dynamic>{'bytes': bytes, 'filename': filename},
        );
        return;
      } on MissingPluginException {
        // Compatible with older Android shells before the native handler.
      } on PlatformException {
        // No suitable PDF app: fall through to Android's share chooser.
      }
    }
    await Printing.sharePdf(bytes: bytes, filename: filename);
  }

  Future<void> _convertEstimateToNewInvoice() async {
    if (!_estimate || _converted || _busy) return;
    if (LocalEstimateNumber.existing(_detail?['document_number']) == null) {
      setState(() => _error = 'Correct the estimate number before converting it.');
      return;
    }

    final lines = List<dynamic>.from(_detail?['lines'] ?? const []);
    if (lines.isEmpty) {
      setState(
        () => _error = 'Add at least one item before creating an invoice.',
      );
      return;
    }

    if (BriskersConnectionModeController.instance.forceOffline) {
      String? localInvoiceId;
      await _run(() async {
        localInvoiceId = await _offlineDocumentDraft.convertEstimateOffline(
          widget.businessId, widget.documentId);
      });
      if (!mounted || localInvoiceId == null || _error != null) return;
      await Navigator.pushReplacement<void, void>(
        context,
        MaterialPageRoute(
          builder: (_) => JobDocumentScreen(
            roleCode: _navigationRoleCode,
          businessId: widget.businessId,
            documentId: localInvoiceId!,
            isOwner: widget.isOwner,
            canManageExpenses: widget.canManageExpenses,
          ),
        ),
      );
      return;
    }

    String? invoiceId;
    await _run(() async {
      invoiceId = await _api.convertEstimate(
        widget.businessId,
        widget.documentId,
      );
    });

    if (!mounted || invoiceId == null) return;
    await Navigator.pushReplacement<void, void>(
      context,
      MaterialPageRoute(
        builder: (_) => JobDocumentScreen(
            roleCode: _navigationRoleCode,
          businessId: widget.businessId,
          documentId: invoiceId!,
          isOwner: widget.isOwner,
          canManageExpenses: widget.canManageExpenses,
        ),
      ),
    );
  }

  Future<void> _convertEstimate() async {
    if (!_estimate || _converted || _busy) return;

    final lines = List<dynamic>.from(_detail?['lines'] ?? const []);
    if (lines.isEmpty) {
      setState(
        () => _error = 'Add at least one item before creating an invoice.',
      );
      return;
    }

    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Convert Estimate',
                  style: TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.add_circle_outline),
              title: const Text(
                'Create new invoice',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: const Text(
                'Create a separate invoice from this estimate.',
              ),
              onTap: () => Navigator.pop(sheetContext, 'new'),
            ),
            ListTile(
              leading: const Icon(Icons.post_add_outlined),
              title: const Text(
                'Add to existing invoice',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: const Text(
                'Add these items to an open invoice for this customer.',
              ),
              onTap: () => Navigator.pop(sheetContext, 'existing'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );

    if (action == 'existing') {
      await _addEstimateToExistingInvoice();
      return;
    }
    if (action != 'new') return;
    await _convertEstimateToNewInvoice();
  }

  Future<void> _addEstimateToExistingInvoice() async {
    final estimate = _detail;
    if (estimate == null || _busy) return;

    List<Map<String, dynamic>> invoices =
        await _offlineEstimateInvoice.eligibleLocalInvoices(
      widget.businessId,
      estimate,
    );

    if (!BriskersConnectionModeController.instance.forceOffline) {
      try {
        // Online, use the server list so every eligible open invoice is shown
        // and vehicle matching can fall back through the linked Job.
        invoices = await _api.eligibleInvoicesForEstimate(
          widget.businessId,
          widget.documentId,
        );
      } catch (_) {
        // Fall back to the locally cached list if the network is unavailable.
      }
    }

    if (!mounted) return;
    if (invoices.isEmpty) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('No open invoice'),
          content: const Text(
            'There is no eligible open invoice for this customer. '
            'Create a new invoice instead.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }

    final selected = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.68,
          child: Column(
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(18, 0, 18, 10),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Add to Existing Invoice',
                    style: TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
                  itemCount: invoices.length,
                  itemBuilder: (context, index) {
                    final invoice = invoices[index];
                    final number =
                        invoice['document_number']?.toString() ?? '';
                    final customerName =
                        invoice['customer_name']?.toString().trim().isNotEmpty ==
                                true
                            ? invoice['customer_name'].toString().trim()
                            : estimate['customer_name']?.toString().trim() ?? '';
                    final vehicle =
                        invoice['vehicle']?.toString().trim() ?? '';
                    final jobNumber =
                        invoice['job_number']?.toString().trim() ?? '';
                    final jobTitle =
                        invoice['job_title']?.toString().trim() ?? '';
                    final rawStatus =
                        invoice['status']?.toString().trim() ?? '';
                    final status = rawStatus.isEmpty
                        ? ''
                        : rawStatus
                            .split('_')
                            .where((part) => part.isNotEmpty)
                            .map((part) => part.length == 1
                                ? part.toUpperCase()
                                : part[0].toUpperCase() +
                                    part.substring(1).toLowerCase())
                            .join(' ');
                    final sameJob = invoice['same_job'] == true ||
                        (estimate['job_id']?.toString().isNotEmpty == true &&
                            invoice['job_id']?.toString() ==
                                estimate['job_id']?.toString());
                    final sameVehicle =
                        sameJob || invoice['same_vehicle'] == true;
                    return Card(
                      child: ListTile(
                        leading: Icon(
                          Icons.receipt_long_outlined,
                          color: sameVehicle
                              ? BriskersColors.invoices
                              : Colors.grey.shade600,
                        ),
                        title: Text(
                          <String>[
                            number.isEmpty
                                ? 'Open invoice'
                                : 'Invoice #$number',
                            if (customerName.isNotEmpty) customerName,
                          ].join(' — '),
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (jobNumber.isNotEmpty ||
                                  jobTitle.isNotEmpty)
                                Text(
                                  <String>[
                                    if (jobNumber.isNotEmpty)
                                      'Job $jobNumber',
                                    if (jobTitle.isNotEmpty) jobTitle,
                                  ].join(' • '),
                                ),
                              if (vehicle.isNotEmpty) Text(vehicle),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      <String>[
                                        if (status.isNotEmpty) status,
                                        if (sameJob)
                                          'Same job'
                                        else if (sameVehicle)
                                          'Same vehicle',
                                      ].join(' • '),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Text(
                                    _money(invoice['total_amount']),
                                    style: const TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        onTap: () =>
                            Navigator.pop(sheetContext, invoice),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (selected == null || !mounted) return;

    final selectedSameJob = selected['same_job'] == true ||
        (estimate['job_id']?.toString().isNotEmpty == true &&
            selected['job_id']?.toString() ==
                estimate['job_id']?.toString());
    if (!selectedSameJob && selected['same_vehicle'] != true) {
      final continueDifferentVehicle = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Different vehicle'),
          content: const Text(
            'This invoice appears to be for a different vehicle. '
            'Add the estimate to it anyway?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: BriskersColors.invoices,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Add Anyway'),
            ),
          ],
        ),
      );
      if (continueDifferentVehicle != true) return;
    }

    final invoiceId = selected['id']?.toString() ?? '';
    if (invoiceId.isEmpty) return;

    var invoiceDetail =
        await _detailCache.load(widget.businessId, invoiceId);
    if (invoiceDetail == null &&
        !BriskersConnectionModeController.instance.forceOffline) {
      try {
        invoiceDetail =
            await _api.documentDetail(widget.businessId, invoiceId);
        await _detailCache.save(
          widget.businessId,
          invoiceId,
          invoiceDetail,
        );
      } catch (_) {}
    }
    if (invoiceDetail == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'This invoice is not cached yet. Open it once while online, then retry.',
          ),
        ),
      );
      return;
    }

    final estimateTotal = _number(estimate['total_amount']);
    final currentTotal = _number(invoiceDetail['total_amount']);
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => EstimateMergeConfirmationDialog(
        estimateTotal: _money(estimateTotal),
        invoiceTotal: _money(currentTotal),
        combinedTotal: _money(currentTotal + estimateTotal),
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _offlineEstimateInvoice.mergeLocal(
        widget.businessId,
        estimateId: widget.documentId,
        invoiceId: invoiceId,
      );

      if (!BriskersConnectionModeController.instance.forceOffline) {
        try {
          await _offlineEstimateInvoice.flush(widget.businessId);
        } catch (_) {
          // The local merge remains queued and will retry later.
        }
      }

      if (!mounted) return;
      await Navigator.pushReplacement<void, void>(
        context,
        MaterialPageRoute(
          builder: (_) => JobDocumentScreen(
            roleCode: _navigationRoleCode,
          businessId: widget.businessId,
            documentId: invoiceId,
            isOwner: widget.isOwner,
            canManageExpenses: widget.canManageExpenses,
          ),
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<List<Map<String, dynamic>>> _paymentMethods() async {
    final cached = await _paymentMethodsCache.load(widget.businessId);
    if (BriskersConnectionModeController.instance.forceOffline) {
      return cached;
    }
    try {
      final options = await _api.paymentOptions(widget.businessId)
          .timeout(const Duration(seconds: 8));
      final methods = List<dynamic>.from(options['methods'] ?? const [])
          .map((raw) => Map<String, dynamic>.from(raw as Map))
          .toList();
      // An empty/transient response must not erase previously synced
      // real method IDs needed for safe offline payment recording.
      if (methods.isEmpty && cached.isNotEmpty) return cached;
      if (methods.isNotEmpty) {
        await _paymentMethodsCache.save(widget.businessId, methods);
      }
      return methods;
    } catch (_) {
      if (cached.isNotEmpty) return cached;
      rethrow;
    }
  }

  bool _paymentNeedsReconciliation() {
    if (_detail?['_payment_reconciliation_required'] != true) return false;
    if (mounted) {
      setState(() => _error =
          'A saved payment is awaiting server reconciliation. Sync before '
          'recording another payment; do not enter it again.');
    }
    return true;
  }

  Future<void> _enterPayment() async {
    if (_estimate || _busy || _startingPaymentDialog) return;
    setState(() => _startingPaymentDialog = true);
    try {
      await _collapseWorkspaceHeader();
      if (!mounted || _estimate || _busy || _paymentNeedsReconciliation()) return;

    List<Map<String, dynamic>> methods;
    try {
      methods = await _paymentMethods();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not load payment methods: $error')));
      }
      return;
    }

    if (!mounted) return;
    if (methods.isEmpty) {
      final offline = BriskersConnectionModeController.instance.forceOffline ||
        _offlineDocumentDraft.isLocalDraftId(widget.documentId);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(offline
          ? 'No payment methods saved offline. Connect and sync payment methods once before recording payments.'
          : 'No payment methods are configured for this shop.')));
      return;
    }

    final finalized = _number(_detail?['paid_amount']);
    final pending = _number(_detail?['pending_payment']);
    final total = _number(_detail?['total_amount']);
    final remaining = total - finalized - pending;
    if (remaining <= 0.005) return;

    final queuedOperationIds = _queuedPaymentOperationIds;
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _PaymentEntryDialog(
        methods: methods,
        initialAmount: remaining,
        editDate: true,
        title: tr('addPayment'),
        saveLabel: tr('addPayment'),
      ),
    );
    if (result == null || !mounted || _paymentNeedsReconciliation()) return;

    final isOffline = BriskersConnectionModeController.instance.forceOffline ||
        _offlineDocumentDraft.isLocalDraftId(widget.documentId);
    final chosenDate = result['payment_date']?.toString() ?? '';
    final chosen = methods.firstWhere(
      (m) => m['id']?.toString() == result['method_id'].toString(),
    );
    // Stage a dated, idempotent UUID locally before sending, online or
    // offline. Legacy online Add Payment RPC discards the selected date.
    final saved = await _run(() async {
      await _offlinePayments.recordReceivedPayment(
        widget.businessId,
        widget.documentId,
        amount: result['amount'] as num,
        remainingBeforePaymentCents: (remaining * 100).round(),
        methodId: result['method_id'].toString(),
        methodName: chosen['name']?.toString() ?? '',
        paymentDate: chosenDate,
        expectedQueuedOperationIds: queuedOperationIds,
      );
    });
    if (!saved) return;
    if (!isOffline) {
      try {
        await _offlinePayments.flush(widget.businessId);
        if (mounted) await _load(fastAfterMutation: true);
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Payment saved locally with its selected date. '
                'Sync is pending; do not add it again.'),
          ));
        }
      }
    }
    if (mounted && _error == null &&
        (result['amount'] as num) >= remaining - 0.005) {
      await _offerCompleteJobAfterPaymentEntry();
    }
    } finally {
      if (mounted) setState(() => _startingPaymentDialog = false);
    }
  }

  Future<void> _offerCompleteJobAfterPaymentEntry() async {
    final jobId = _detail?['job_id']?.toString() ?? '';
    if (jobId.isEmpty || !mounted) return;
    final offline = BriskersConnectionModeController.instance.forceOffline ||
        jobId.startsWith('local-');
    try {
      final job = offline ? <String, dynamic>{} :
          await _api.jobDetail(widget.businessId, jobId);
      final status = (job['status']?.toString() ?? '').toLowerCase();
      if (const {'completed', 'closed', 'cancelled'}.contains(status)) return;
      if (!mounted) return;
      final complete = await reviewJobCompletion(
        context, business: widget.businessId, job: jobId,
        isOwner: widget.isOwner, alwaysConfirm: true,
      );
      if (complete == null || !mounted) return;
      final saved = await _run(() => complete(() => _offlineJobAdmin.queueStatus(
        widget.businessId, jobId, code: 'completed', name: 'Completed',
      )));
      if (saved && !offline) unawaited(_offlineJobAdmin.flush(widget.businessId));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Payment saved. Job status needs review: $error')));
      }
    }
  }

  bool _startingFinalization = false;
  String? _finalizationError;
  Future<void> _finalizeEnteredPayments() async {
    if (!widget.isOwner || _startingFinalization) return;
    setState(() {
      _startingFinalization = true;
      _finalizationError = null;
    });
    try {
      await _collapseWorkspaceHeader();
      final detail = _detail;
      final invoiceId = detail?['id']?.toString() ?? '';
      final amount = _number(detail?['pending_payment']);
      if (!mounted || _estimate || _busy || detail == null ||
          invoiceId.isEmpty || amount <= 0.005) {
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => _finalizeReceivedPaymentDialog(context, _money(amount)),
      );
      if (confirmed != true || !mounted) return;
      final saved = await _run(() => OfflineInvoiceFinalization().finalizeLocally(
        widget.businessId, invoiceId, isOwner: widget.isOwner,
        confirmedDetail: detail,
      ));
      if (!mounted) return;
      if (!saved) {
        setState(() => _finalizationError =
            _error ?? 'The saved payment could not be finalized.');
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_finalizationError!),
        ));
        return;
      }
      LocalInvoicePaymentCoverageEvents.committed(LocalInvoicePaymentCoverageChanged(
        businessId: widget.businessId, invoiceId: invoiceId,
        coversRemainingBalance: DocumentPresentation(_detail ?? {}).fullyCovered,
      ));
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('The recorded payment was posted to Income on this device.'),
      ));
    } finally {
      if (mounted) setState(() => _startingFinalization = false);
    }
  }

  Future<void> _enterWarrantyPayment() async {
    await _collapseWorkspaceHeader();
    if (_estimate || _warrantyDetail['extended_warranty'] != true || _busy ||
        _paymentNeedsReconciliation() || _hasWarrantyReceipt) {
      return;
    }

    List<Map<String, dynamic>> methods;
    try {
      methods = await _paymentMethods();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
      return;
    }

    if (!mounted || methods.isEmpty) {
      if (mounted) setState(() => _error = tr('warrantyPaymentMethodMissing'));
      return;
    }

    if (_paymentNeedsReconciliation()) return;
    final finalized = _number(_detail?['paid_amount']);
    final pending = _number(_detail?['pending_payment']);
    final total = _number(_detail?['total_amount']);
    final remaining = total - finalized - pending;
    if (remaining <= 0.005) return;

    final approvedGross = _number(_warrantyDetail['approved_amount']);
    if (approvedGross <= 0.005) return;
    final surchargeRate = _number(_warrantyDetail['surcharge_rate']);
    final wantsCheck = surchargeRate <= 0.000001;

    Map<String, dynamic>? method;
    for (final candidate in methods) {
      final name = candidate['name']?.toString().trim().toLowerCase() ?? '';
      final matches = wantsCheck
          ? name == 'check' || name.contains('check')
          : name == 'credit card' ||
              (name.contains('credit') && name.contains('card'));
      if (matches) {
        method = candidate;
        break;
      }
    }

    if (method == null) {
      setState(() => _error = tr('warrantyPaymentMethodMissing'));
      return;
    }

    final selectedMethod = method;
    final queuedOperationIds = _queuedPaymentOperationIds;
    final amount = await showDialog<num>(context: context,
      builder: (_) => WarrantyReceivedPaymentDialog(
        initialGross: wantsCheck ? (approvedGross > remaining ? remaining : approvedGross) : null,
        processorFee: _number(_warrantyDetail['processor_fee']),
        remaining: remaining, check: wantsCheck));
    if (amount == null || !mounted || _paymentNeedsReconciliation() || _hasWarrantyReceipt) return;
    // Persist first even in Auto mode: the network may have disappeared.
    // Replay uses the same durable operation UUID if its response is lost.
    final recorded = await _run(() async {
      await _offlinePayments.recordReceivedPayment(
        widget.businessId,
        widget.documentId,
        amount: amount,
        remainingBeforePaymentCents: (remaining * 100).round(),
        methodId: selectedMethod['id'].toString(),
        methodName: selectedMethod['name']?.toString() ?? '',
        expectedQueuedOperationIds: queuedOperationIds,
      );
      if (!BriskersConnectionModeController.instance.forceOffline &&
          !_offlineDocumentDraft.isLocalDraftId(widget.documentId)) {
        await _offlinePayments.flush(widget.businessId);
      }
    });

    if (!mounted || !recorded) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(_detail?['_local_pending_payment'] == true
          ? 'Warranty payment recorded locally. Pending sync.'
          : 'Warranty payment recorded. Not yet finalized.')),
    );
  }

  Future<void> _showPaymentContextMenu(
    Map<String, dynamic> payment,
  ) async {
    if (_busy || !_canManageInvoiceExpenses ||
        payment['state']?.toString() != 'pending') {
      return;
    }
    final canEdit = payment['reconciliation_required'] != true &&
        _detail?['_payment_reconciliation_required'] != true;
    final canRemove = widget.isOwner;
    if (!canEdit && !canRemove) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canEdit)
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: Text(tr('editPayment')),
                subtitle: const Text('Amount, payment date, and method'),
                onTap: () => Navigator.pop(sheetContext, 'edit'),
              ),
            if (canRemove)
              ListTile(
                leading: Icon(Icons.delete_outline,
                    color: Theme.of(context).colorScheme.error),
                title: Text(tr('removePayment')),
                subtitle: const Text('Unfinalized payment only'),
                onTap: () => Navigator.pop(sheetContext, 'remove'),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (action == 'edit') {
      await _editPayment(payment);
    } else if (action == 'remove') {
      await _deletePayment(payment);
    }
  }

  Future<void> _editPayment(Map<String, dynamic> payment) async {
    if (_estimate || !_canManageInvoiceExpenses ||
        payment['state']?.toString() != 'pending' ||
        payment['reconciliation_required'] == true ||
        _detail?['_payment_reconciliation_required'] == true) {
      return;
    }

    List<Map<String, dynamic>> methods;
    try {
      methods = await _paymentMethods();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
      return;
    }
    if (!mounted || methods.isEmpty) return;
    final localReceipt = payment['_local_pending_payment'] == true;
    final queuedServerEdit = payment['_local_pending_edit'] == true;
    final rawDate = (payment['payment_date'] ??
        payment['entered_at'])?.toString() ?? '';
    final parsedDate = DateTime.tryParse(rawDate);
    final initialDate = parsedDate == null
        ? DateFormat('yyyy-MM-dd').format(DateTime.now())
        : DateFormat('yyyy-MM-dd').format(
            rawDate.length == 10 ? parsedDate : parsedDate.toLocal(),
          );
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _PaymentEntryDialog(
        methods: methods,
        initialAmount: _number(payment['amount']),
        initialMethodId: payment['payment_method_id']?.toString(),
        initialPaymentDate: initialDate,
        editDate: true,
        title: tr('editPayment'),
        saveLabel: tr('saveChanges'),
      ),
    );
    if (result == null) return;
    final methodId = result['method_id'].toString();
    final chosenMethod = methods.firstWhere(
      (m) => m['id']?.toString() == methodId,
    );
    final chosenDate = result['payment_date'].toString();
    final total = _number(_detail?['total_amount']);
    final recorded = _number(_detail?['paid_amount']) +
        _number(_detail?['pending_payment']);
    final allowableCents =
        ((total - recorded + _number(payment['amount'])) * 100).round();

    if (localReceipt) {
      await _run(() => _offlinePayments.editNeverSubmittedPayment(
        widget.businessId, widget.documentId, payment['id'].toString(),
        amount: result['amount'] as num,
        maximumAllowedCents: allowableCents,
        methodId: methodId,
        methodName: chosenMethod['name']?.toString() ?? '',
        paymentDate: chosenDate,
      ));
      return;
    }

    // An already-synced payment needs its authoritative row_version to
    // queue offline edits, or to perform a guarded direct online change.
    final version = int.tryParse(payment['row_version']?.toString() ?? '');
    final offline = BriskersConnectionModeController.instance.forceOffline;
    if (offline || queuedServerEdit) {
      final saved = await _run(() => _offlinePayments.queueServerPendingEdit(
        widget.businessId, widget.documentId, payment['id'].toString(),
        expectedRowVersion: version,
        amount: result['amount'] as num,
        maximumAllowedCents: allowableCents,
        methodId: methodId,
        methodName: chosenMethod['name']?.toString() ?? '',
        paymentDate: chosenDate,
        originalAmountCents: (_number(payment['amount']) * 100).round(),
        originalMethodId: payment['payment_method_id']?.toString(),
        originalEnteredAt: payment['entered_at']?.toString(),
        originalPaymentDate: payment['payment_date']?.toString(),
      ));
      if (saved && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Payment edit saved locally. Pending safe sync; '
              'do not finalize this invoice yet.'),
        ));
      }
      return;
    }

    if (version == null || version < 1) {
      setState(() => _error =
          'Refresh this payment online to verify its server version '
          'before changing it.');
      return;
    }

    // This v2 server RPC refuses stale versions and finalized payments.
    // If not deployed, the edit fails closed without changing the receipt.
    await _run(() => _api.updatePendingInvoicePaymentV2(
      widget.businessId, payment['id'].toString(),
      amount: result['amount'] as num,
      methodId: methodId,
      paymentDate: chosenDate,
      expectedRowVersion: version,
    ));
  }

  Future<void> _deletePayment(Map<String, dynamic> payment) async {
    if (!widget.isOwner || _estimate || payment['state'] != 'pending') return;
    final businessId = widget.businessId;
    final invoiceId = widget.documentId;
    final removed = await _run(() async {
      final grant = await DeviceOwnerAuthorization.instance.authority.authorizeLocal(businessId);
      if (!mounted || businessId != widget.businessId || invoiceId != widget.documentId) {
        return;
      }
      await _offlinePayments.queuePendingDeletion(
        businessId, invoiceId, payment['id'].toString(),
        localReceipt: payment['_local_pending_payment'] == true,
        assertAuthorized: () => grant.assertValid(
          businessId, supabase.auth.currentUser?.id ?? '',
        ),
      );
    }, localOnly: true);
    if (removed) {
      unawaited(_offlinePayments.flushPendingDeletions(businessId).catchError((Object _) {}));
    }
  }

  Future<Map<String, dynamic>?> _pickInvoiceCustomer() async {
    final cached = await LocalCustomerRepository().customers(widget.businessId);
    final List<Map<String, dynamic>> customers;
    if (BriskersConnectionModeController.instance.forceOffline) {
      customers = cached;
    } else {
      // Verify online access first; then supplement the first server page
      // with all of this shop's already-synced local customer records.
      final online = await _api.customers(widget.businessId, limit: 200);
      final byId = <String, Map<String, dynamic>>{
        for (final customer in cached)
          if ((customer['id']?.toString() ?? '').isNotEmpty)
            customer['id'].toString(): customer,
        for (final customer in online)
          if ((customer['id']?.toString() ?? '').isNotEmpty)
            customer['id'].toString(): customer,
      };
      customers = byId.values.toList()
        ..sort((a, b) => (a['display_name']?.toString() ?? '')
            .toLowerCase().compareTo(
              (b['display_name']?.toString() ?? '').toLowerCase()));
    }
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
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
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
                      onChanged: (value) =>
                          setSheetState(() => query = value.trim()),
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (context, index) {
                        final customer = visible[index];
                        return ListTile(
                          leading: const CircleAvatar(
                            child: Icon(Icons.person_outline),
                          ),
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
                          onTap: () =>
                              Navigator.pop(sheetContext, customer),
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

  Future<Map<String, dynamic>?> _pickInvoiceVehicle(
    String customerId,
  ) async {
    final detail = BriskersConnectionModeController.instance.forceOffline
        ? await LocalCustomerRepository().customerDetail(
            widget.businessId, customerId)
        : await _api.customerDetail(widget.businessId, customerId);
    final vehicles = List<dynamic>.from(detail?['vehicles'] ?? const [])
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
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.remove_circle_outline),
              title: const Text('No vehicle'),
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

  String _vehicleLabel(Map<String, dynamic>? vehicle) {
    if (vehicle == null || vehicle['id'] == null) return '';
    return <String>[
      if (vehicle['year'] != null) vehicle['year'].toString(),
      if ((vehicle['make']?.toString() ?? '').isNotEmpty)
        vehicle['make'].toString(),
      if ((vehicle['model']?.toString() ?? '').isNotEmpty)
        vehicle['model'].toString(),
    ].join(' ');
  }

  Future<void> _editDocumentHeader() async {
    if (_readOnly || _detail == null || _busy) return;

    var customerId = _detail!['customer_id']?.toString() ?? '';
    var customerName = _detail!['customer_name']?.toString() ?? '';
    String? vehicleId = _detail!['vehicle_id']?.toString();
    var vehicleName = _detail!['vehicle']?.toString() ?? '';
    // Schema-v2 invoices have an independent departure reading. Legacy
    // documents must keep the old neutral mileage field unchanged.
    final explicitMileageOut = !_estimate &&
        (_offlineDocumentDraft.isLocalDraftId(widget.documentId) ||
            _detail!['mileage_schema_version']?.toString() == '2' ||
            _detail!.containsKey('mileage_out'));
    var mileageText = (explicitMileageOut
        ? _detail!['mileage_out']
        : _detail!['odometer_in'])?.toString().trim() ?? '';
    // A header Save is not an explicit Miles In edit. Only pass mileage to
    // pending-estimate replay when the Owner edited it or selected a different
    // vehicle with a different mileage. Preserve an intentional blank clear.
    var mileageTouched = false;
    final claimController = TextEditingController(
      text: _detail!['claim_number']?.toString() ?? '',
    );
    final authorizationController = TextEditingController(
      text: _detail!['authorization_number']?.toString() ?? '',
    );
    var date = DateTime.tryParse(
          _detail!['document_date']?.toString() ?? '',
        ) ??
        DateTime.now();

    final save = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      _estimate
                          ? 'Edit estimate details'
                          : 'Edit invoice details',
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                ListTile(
                  leading: const Icon(
                    Icons.person_outline, color: BriskersColors.customersPage,
                  ),
                  title: const Text('Customer'),
                  subtitle: Text(customerName),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    final customer = await _pickInvoiceCustomer();
                    if (customer == null) return;
                    final newId = customer['id']?.toString() ?? '';
                    if (newId.isEmpty) return;

                    final vehicle = await _pickInvoiceVehicle(newId);
                    setSheetState(() {
                      customerId = newId;
                      customerName =
                          customer['display_name']?.toString() ?? '';
                      vehicleId = vehicle?['id']?.toString();
                      vehicleName = _vehicleLabel(vehicle);
                      final nextMileage = explicitMileageOut ? '' :
                          (vehicle?['mileage']?.toString().trim() ?? '');
                      if (nextMileage != mileageText) mileageTouched = true;
                      mileageText = nextMileage;
                    });
                  },
                ),
                ListTile(
                  leading: Icon(
                    Icons.directions_car_outlined,
                    color: customerId.isEmpty ? null : BriskersColors.vehicles,
                  ),
                  title: const Text('Vehicle'),
                  subtitle: Text(
                    vehicleName.isEmpty ? 'No vehicle' : vehicleName,
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: customerId.isEmpty
                      ? null
                      : () async {
                          final vehicle =
                              await _pickInvoiceVehicle(customerId);
                          if (vehicle == null) return;
                          setSheetState(() {
                            vehicleId = vehicle['id']?.toString();
                            vehicleName = _vehicleLabel(vehicle);
                            final nextMileage = explicitMileageOut ? '' :
                                (vehicle['mileage']?.toString().trim() ?? '');
                            if (nextMileage != mileageText) mileageTouched = true;
                            mileageText = nextMileage;
                          });
                        },
                ),
                ListTile(
                  leading: Icon(
                    Icons.speed_outlined,
                    color: vehicleId?.isNotEmpty == true ? BriskersColors.jobs : null,
                  ),
                  title: Text(explicitMileageOut ? 'Miles Out' : 'Miles'),
                  subtitle: Text(
                    mileageText.isEmpty
                        ? 'Not entered'
                        : '${_quantity(mileageText)} mi',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: vehicleId == null || vehicleId!.isEmpty
                      ? null
                      : () async {
                          final controller = TextEditingController(
                            text: mileageText,
                          );
                          final saveMileage = await showDialog<bool>(
                            context: sheetContext,
                            builder: (dialogContext) => AlertDialog(
                              title: Text(explicitMileageOut ? 'Miles Out' : 'Miles'),
                              content: TextField(
                                controller: controller,
                                autofocus: true,
                                keyboardType: const TextInputType.numberWithOptions(
                                  decimal: true,
                                ),
                                decoration: InputDecoration(
                                  labelText: explicitMileageOut
                                      ? 'Miles Out at repair completion'
                                      : 'Current miles',
                                  suffixText: 'mi',
                                ),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () =>
                                      Navigator.pop(dialogContext, false),
                                  child: Text(tr('cancel')),
                                ),
                                FilledButton(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: _documentActionColor,
                                    foregroundColor: Colors.white,
                                  ),
                                  onPressed: () =>
                                      Navigator.pop(dialogContext, true),
                                  child: const Text('Save'),
                                ),
                              ],
                            ),
                          );
                          if (saveMileage == true) {
                            final raw = controller.text
                                .replaceAll(',', '')
                                .trim();
                            final valid = explicitMileageOut
                                ? (raw.isEmpty ||
                                    MileageWorkflow.parse(raw) != null)
                                : (raw.isEmpty || num.tryParse(raw) != null);
                            if (valid) {
                              setSheetState(() {
                                mileageText = raw;
                                mileageTouched = true;
                              });
                            } else if (sheetContext.mounted) {
                              ScaffoldMessenger.of(sheetContext).showSnackBar(
                                const SnackBar(
                                  content: Text('Enter valid miles.'),
                                ),
                              );
                            }
                          }
                          controller.dispose();
                        },
                ),
                ListTile(
                  leading: const Icon(
                    Icons.calendar_month_outlined, color: BriskersColors.appointments,
                  ),
                  title: const Text('Date'),
                  subtitle: Text(
                    DateFormat('MMM d, yyyy').format(date),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    final selected = await showDatePicker(
                      context: sheetContext,
                      initialDate: date,
                      firstDate: DateTime(2000),
                      lastDate: DateTime(2100),
                    );
                    if (selected != null) {
                      setSheetState(() => date = selected);
                    }
                  },
                ),
                const SizedBox(height: 6),
                InvoiceHeaderWarrantyFields(
                  claimController: claimController,
                  authorizationController: authorizationController,
                  // Existing warranty paperwork stays visible on edit.
                  // The toggle changes only this sheet's layout, not the
                  // persisted Warranty Job status or any payment setting.
                  initiallyExpanded: _warrantyDetail['extended_warranty'] == true,
                ),
                if ((_detail!['job_number']?.toString() ?? '').isNotEmpty)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Changing the customer or vehicle will detach this document from its current Job.',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                const SizedBox(height: 4),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: _documentActionColor,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: customerId.isEmpty
                        ? null
                        : () => Navigator.pop(sheetContext, true),
                    child: const Text('Save'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final newClaimNumber = claimController.text.trim();
    final newAuthorizationNumber = authorizationController.text.trim();
    claimController.dispose();
    authorizationController.dispose();

    if (save != true) return;

    final originalCustomerId = _detail!['customer_id']?.toString() ?? '';
    final originalVehicleId = _detail!['vehicle_id']?.toString();
    final originalDate = DateTime.tryParse(
      _detail!['document_date']?.toString() ?? '',
    );
    final originalMileage = (explicitMileageOut
        ? _detail!['mileage_out']
        : _detail!['odometer_in'])?.toString().replaceAll(',', '').trim() ?? '';
    final newMileage = mileageText.replaceAll(',', '').trim();
    final originalClaimNumber =
        _detail!['claim_number']?.toString().trim() ?? '';
    final originalAuthorizationNumber =
        _detail!['authorization_number']?.toString().trim() ?? '';

    final headerChanged =
        customerId != originalCustomerId ||
        vehicleId != originalVehicleId ||
        originalDate == null ||
        DateUtils.dateOnly(originalDate) != DateUtils.dateOnly(date);

    if (_estimate && _offlineDocumentDraft.isLocalDraftId(widget.documentId)) {
      final saved = await _run(() => _offlineDocumentDraft.updatePendingEstimateDetails(
        widget.businessId, widget.documentId, documentDate: date,
        customerId: customerId, customerName: customerName,
        vehicleId: vehicleId, vehicleLabel: vehicleName,
        mileage: mileageTouched ? newMileage : null,
        claimNumber: newClaimNumber.isEmpty ? null : newClaimNumber,
        authorizationNumber: newAuthorizationNumber.isEmpty ? null : newAuthorizationNumber,
        allowConflictedLocalReview: widget.isOwner,
      ), localOnly: true);
      if (saved && mounted && _detail?['sync_state'] == 'conflict') {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Changes saved on this phone for Owner review only. '
              'Estimate sync is still blocked; nothing was sent to the server.'),
        ));
      }
      return;
    }

    if (_offlineDocumentDraft.isLocalDraftId(widget.documentId)) {
      // Never send a local-invoice-* ID to a server function expecting UUID.
      // Customer/vehicle changes require an atomic remap of the local Job and
      // queued creation payload; keep them unchanged until server resolution.
      if (customerId != originalCustomerId || vehicleId != originalVehicleId) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('This invoice is pending sync. Change its customer '
                'or vehicle after it receives a permanent number.'),
          ));
        }
        return;
      }
      final saved = await _run(() => _offlineDocumentDraft.updatePendingInvoiceDetails(
        widget.businessId,
        widget.documentId,
        documentDate: date,
        mileage: explicitMileageOut ? null : newMileage,
        mileageOut: explicitMileageOut ? newMileage : null,
        claimNumber: newClaimNumber.isEmpty ? null : newClaimNumber,
        authorizationNumber: newAuthorizationNumber.isEmpty
            ? null : newAuthorizationNumber,
        updateWarrantyIdentifiers: true,
      ));
      if (saved && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Invoice details saved locally. Pending sync.'),
        ));
      }
      return;
    }

    if (headerChanged) {
      await _run(() async {
        await _api.updateDocumentHeader(
          widget.businessId,
          widget.documentId,
          expectedVersion: _version,
          customerId: customerId,
          vehicleId: vehicleId,
          documentDate: date,
        );
      });

      if (_detail == null ||
          _detail!['customer_id']?.toString() != customerId ||
          _detail!['vehicle_id']?.toString() != vehicleId) {
        if (mounted) {
          setState(() {
            _error =
                'The invoice customer/vehicle change did not persist. Please try again.';
          });
        }
        return;
      }
    }

    if (newMileage != originalMileage) {
      await _run(() async {
        if (explicitMileageOut) {
          // Fail closed if the server has not deployed schema-v2. Never
          // mis-store Mileage Out into legacy odometer_in.
          // Commit the v2 departure reading to a dedicated offline queue.
          // The legacy Job arrival odometer must never be modified.
          await _invoiceMileage.queue(
            widget.businessId,
            widget.documentId,
            expectedVersion: _version,
            mileageOut: newMileage.isEmpty ? null : num.tryParse(newMileage),
          );
          if (!BriskersConnectionModeController.instance.forceOffline) {
            await _invoiceMileage.flush(widget.businessId);
          }
        } else {
          await _api.updateDocumentMileage(
            widget.businessId,
            widget.documentId,
            odometer: newMileage.isEmpty ? null : num.tryParse(newMileage),
          );
        }
      });
    }

    if (newClaimNumber != originalClaimNumber ||
        newAuthorizationNumber != originalAuthorizationNumber) {
      await _run(() async {
        await _api.updateDocumentClaimInfo(
          widget.businessId,
          widget.documentId,
          expectedVersion: _version,
          claimNumber: newClaimNumber.isEmpty ? null : newClaimNumber,
          authorizationNumber:
              newAuthorizationNumber.isEmpty ? null : newAuthorizationNumber,
        );
      });
    }

    if (mounted && _error == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Invoice details updated.')),
      );
    }
  }

  /// Copy into a NEW local-first document. Source job, document identities,
  /// payments and signed authorizations never become part of the draft.
  Future<void> _copyDocument() async {
    if (_detail == null || _busy) return;
    final original = _detail!;
    var selectedCustomerId = original['customer_id']?.toString() ?? '';
    var selectedCustomerName = original['customer_name']?.toString() ?? '';
    String? selectedVehicleId = original['vehicle_id']?.toString();
    var selectedVehicleName = original['vehicle']?.toString() ?? '';
    var includeOriginalNotes = false;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, refresh) => AlertDialog(
          title: Text(_estimate ? 'Copy Estimate' : 'Copy Invoice'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.person_outline),
                title: Text(selectedCustomerName.isEmpty
                    ? 'Select customer' : selectedCustomerName),
                subtitle: const Text('Customer · tap to change'),
                onTap: () async {
                  final customer = await _pickInvoiceCustomer();
                  if (customer == null || !dialogContext.mounted) return;
                  final next = customer['id']?.toString() ?? '';
                  if (next.isEmpty) return;
                  final vehicle = await _pickInvoiceVehicle(next);
                  if (!dialogContext.mounted) return;
                  refresh(() {
                    selectedCustomerId = next;
                    selectedCustomerName =
                        customer['display_name']?.toString() ?? '';
                    selectedVehicleId = vehicle?['id']?.toString();
                    selectedVehicleName = _vehicleLabel(vehicle);
                  });
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.directions_car_outlined),
                title: Text(selectedVehicleName.isEmpty
                    ? 'Select vehicle' : selectedVehicleName),
                subtitle: const Text('Vehicle · tap to change'),
                onTap: selectedCustomerId.isEmpty ? null : () async {
                  final vehicle = await _pickInvoiceVehicle(selectedCustomerId);
                  if (vehicle == null || !dialogContext.mounted) return;
                  refresh(() {
                    selectedVehicleId = vehicle['id']?.toString();
                    selectedVehicleName = _vehicleLabel(vehicle);
                  });
                },
              ),
              Text(_estimate
                  ? 'A new standalone estimate will be created.'
                  : 'A new invoice and a new Job will be created.'),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Include original notes'),
                subtitle: const Text(
                  'Off by default. Notes may appear on the customer PDF.',
                ),
                value: includeOriginalNotes,
                onChanged: (value) => refresh(
                  () => includeOriginalNotes = value ?? false,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(tr('cancel')),
            ),
            FilledButton(
              onPressed: selectedCustomerId.isEmpty
                  ? null : () => Navigator.pop(dialogContext, true),
              child: const Text('Create editable copy'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    String? newId;
    final done = await _run(() async {
      final plan = DocumentCopyPlan.prepare(
        original,
        customerId: selectedCustomerId,
        vehicleId: selectedVehicleId,
        includeOriginalNotes: includeOriginalNotes,
        currentTaxRate: _defaultTaxRate,
      );
      // One creation queue entry and a fully populated first snapshot.
      // No partially copied invoice can upload between line mutations.
      final lines = (plan['lines'] as List)
          .whereType<Map<String, dynamic>>().toList();
      newId = _estimate
          ? await _offlineDocumentDraft.createStandaloneEstimate(
              widget.businessId,
              customerId: selectedCustomerId,
              customerName: selectedCustomerName,
              vehicleId: selectedVehicleId,
              vehicleLabel: selectedVehicleName,
              initialLines: lines,
              initialMemo: plan['memo']?.toString(),
            )
          : await _offlineDocumentDraft.createQuickInvoice(
              widget.businessId,
              customerId: selectedCustomerId,
              customerName: selectedCustomerName,
              vehicleId: selectedVehicleId,
              vehicleLabel: selectedVehicleName,
              initialLines: lines,
              initialMemo: plan['memo']?.toString(),
            );
    });
    if (!mounted || !done || newId == null) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => JobDocumentScreen(
          roleCode: _navigationRoleCode,
          businessId: widget.businessId,
          documentId: newId!,
          sharedBottomNavigationBar: widget.sharedBottomNavigationBar,
          isOwner: widget.isOwner,
          canManageExpenses: widget.canManageExpenses,
          initialAction: 'edit',
        ),
      ),
    );
  }

  bool get _canUndoAuditedConversion => widget.isOwner &&
      !_estimate &&
      BriskersConnectionModeController.instance.forceOffline &&
      VerifiedLocalConversionRepair.appliesTo(widget.businessId, widget.documentId);

  Future<void> _undoAuditedConversion() async {
    if (!_canUndoAuditedConversion || _busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Undo offline conversion?'),
        content: const Text(
          'Restore Estimate #1997 to Issued and remove Invoice #6387 and Job J-67 '
          'from the active lists. A local audit copy will be kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Undo conversion'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || !_canUndoAuditedConversion || _busy) return;
    setState(() => _busy = true);
    try {
      final grant = await DeviceOwnerAuthorization.instance.authority
          .authorizeSession(widget.businessId);
      if (!mounted) return;
      await VerifiedLocalConversionRepair(localDatabase)
          .undo(widget.businessId, widget.documentId, grant);
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteOrVoidInvoice() async {
    if (!widget.isOwner || _estimate || _detail == null) return;
    if (_busy) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Another invoice action is still running. Try Delete again when it finishes.'),
      ));
      return;
    }

    setState(() => _busy = true);
    try {
      final deleted = await deleteOwnerLocalInvoice(context,
        businessId: widget.businessId, invoiceId: widget.documentId,
        number: '${_detail!['document_number'] ?? ''}');
      if (deleted && mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteEstimate() async {
    if (!widget.isOwner || !_estimate || _detail == null || _busy) return;

    if (_converted) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Converted estimate'),
          content: const Text(
            'This estimate was converted to an invoice and is kept as part '
            'of that invoice history, so it cannot be deleted.',
          ),
          actions: [
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: _documentActionColor,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }

    try {
      setState(() {
        _busy = true;
        _error = null;
      });
      final businessId = widget.businessId;
      final grant = await DeviceOwnerAuthorization.instance.authority.authorizeLocal(businessId);
      if (!mounted || widget.businessId != businessId) return;
      await _offlineDocumentDraft.deleteEstimate(
        businessId, widget.documentId,
        assertAuthorized: () => grant.assertValid(
          businessId, supabase.auth.currentUser?.id ?? '',
        ),
      );
      unawaited(_offlineDocumentDraft.syncEstimateDeletions(businessId).catchError((Object _) {}));
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Estimate could not be deleted'),
            content: Text(error.toString()),
            actions: [
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: _documentActionColor,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // Shared with Customer and Job Findings: all attachment/photos/status/action
  // paths operate on one canonical local-first finding projection.
  int _findingsRefreshToken = 0;

  Future<void> _refreshInvoiceFindingsBanner({bool localOnly = false}) async {
    final detail = _detail;
    final vehicleId = detail?['vehicle_id']?.toString() ?? '';
    if (!mounted || _estimate || vehicleId.isEmpty) return;
    final token = ++_findingsRefreshToken;
    // Use the same vehicle-scoped local projection as Job/Customer Findings.
    // Permission and quarantine checks must occur before any warning is shown.
    final visibility = JobSummaryVisibility(
      businessId: widget.businessId,
      onQuarantine: (_) {},
    );
    try {
      final local = await _localFindingRecords.loadLocalFindings(
          widget.businessId, vehicleId);
      final allowed = await visibility.filterFindings(local);
      if (!mounted || token != _findingsRefreshToken) return;
      setState(() {
        _openFindings = allowed
            .where((item) => _findingNeedsInvoiceAttention(item))
            .toList();
      });
    } catch (_) {
      // Never claim that an unavailable local check means zero open issues.
    } finally {
      visibility.dispose();
    }
    if (localOnly ||
        BriskersConnectionModeController.instance.forceOffline ||
        !mounted || token != _findingsRefreshToken) {
      return;
    }
    try {
      final active = await _api.vehicleFindings(
          widget.businessId, vehicleId, includeResolved: false);
      if (!mounted || token != _findingsRefreshToken) return;
      setState(() {
        _openFindings = active
            .where((item) => _findingNeedsInvoiceAttention(item))
            .toList();
      });
    } catch (_) {
      // Failed transport cannot silently remove a previously visible alert.
    }
  }
  Future<void> _showInvoiceFindings() async {
    if (_estimate || _detail == null || _busy) return;
    final vehicleId = _detail!['vehicle_id']?.toString() ?? '';
    final customerId = _detail!['customer_id']?.toString() ?? '';
    if (vehicleId.isEmpty || customerId.isEmpty) {
      if (mounted) {
        setState(() => _error =
            'A linked customer and vehicle are required to view findings.');
      }
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.80,
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: Text('Vehicle findings',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              ),
              CustomerVehicleFindingsSection(
                businessId: widget.businessId,
                customerId: customerId,
                cacheScopeKey: 'finding-vehicle-$vehicleId',
                currentJobId: _detail?['job_id']?.toString(),
                vehicles: <Map<String, dynamic>>[
                  {'id': vehicleId},
                ],
                canManage: canManageCustomerActions(_navigationRoleCode),
                canDelete: widget.isOwner,
                initiallyExpanded: true,
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted) {
      // Read the local finding status even when network sync is disabled.
      unawaited(_refreshInvoiceFindingsBanner(localOnly: true));
    }
  }

  Future<void> _emailPdf() async {
    final detail = await _preparePdf();
    if (detail == null) return;
    final bytes = await _buildDocumentPdf(detail);
    final customerId = detail['customer_id']?.toString() ??
        _detail?['customer_id']?.toString() ?? '';
    var email = detail['customer_email']?.toString().trim() ?? '';
    // Each lookup must fail independently. A local-cache exception must not
    // suppress the server fallback while Auto/Online is selected.
    if (email.isEmpty && customerId.isNotEmpty) {
      try {
        final local = await LocalCustomerRepository().customerDetail(
          widget.businessId, customerId);
        final customer = local?['customer'];
        if (customer is Map) {
          email = customer['email']?.toString().trim() ?? '';
        }
      } catch (error) {
        debugPrint('Invoice customer email local lookup failed: $error');
      }
      if (email.isEmpty &&
          !BriskersConnectionModeController.instance.forceOffline) {
        try {
          final remote = await _api.customerDetail(
            widget.businessId, customerId);
          final customer = remote['customer'];
          if (customer is Map) {
            email = customer['email']?.toString().trim() ?? '';
          }
        } catch (error) {
          debugPrint('Invoice customer email server lookup failed: $error');
        }
      }
    }
    if (!mounted) return;
    // Never silently compose with an empty or obviously invalid address.
    // Let the owner supply an address for this send without overwriting
    // the customer's saved contact record.
    final recipientMissing = !email.contains('@') ||
        email.startsWith('@') || email.endsWith('@') ||
        email.contains(' ');
    {
      final controller = TextEditingController(text: email);
      final supplied = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(recipientMissing
              ? 'Customer email required' : 'Confirm invoice recipient'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(recipientMissing
                ? 'Briskers could not find a valid email address for this '
                    'customer. Enter a recipient before opening Gmail.'
                : 'Confirm the saved customer email before opening Gmail. '
                    'You can correct it here without changing the customer record.'),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                keyboardType: TextInputType.emailAddress,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Recipient email',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final value = controller.text.trim();
                if (value.contains('@') && !value.startsWith('@') &&
                    !value.endsWith('@') && !value.contains(' ')) {
                  Navigator.pop(dialogContext, value);
                }
              },
              child: const Text('Continue to Gmail'),
            ),
          ],
        ),
      );
      controller.dispose();
      if (!mounted || supplied == null) return;
      email = supplied;
    }
    final number = detail['document_number']?.toString().trim() ?? '';
    final templates = await EmailDraftTemplates.load(widget.businessId);
    final subject = templates.render(templates.subject,
        estimate: _estimate, number: number);
    final messageBody = templates.render(templates.body,
        estimate: _estimate, number: number);
    try {
      await GmailComposeService.composePdf(
        bytes: bytes,
        filename: DocumentPdfService.fileName(detail),
        to: email,
        subject: subject,
        body: messageBody,
      );
    } catch (error) {
      // A generic PDF share loses Gmail's To/Subject intent extras. Do not
      // silently replace a pre-addressed email with an unaddressed share.
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Could not open the addressed Gmail draft: $error. '
            'The email has not been sent. You can use Share PDF manually.'),
        duration: const Duration(seconds: 8),
      ));
    }
  }

  Future<void> _closeInvoice() async {
    if (_busy || !widget.isOwner) return;
    try {
      final closure = LocalInvoiceClosure();
      final plan = await closure.preview(widget.businessId, [widget.documentId], isOwner: true);
      final amount = plan.values.fold<int>(0, (sum, invoice) => sum +
        (invoice['receipts'] as List).fold<int>(0, (n, receipt) => n + (receipt['amount_cents'] as int)));
      if (!mounted) return;
      final ok = await showDialog<bool>(context: context, builder: (_) => OwnerConfirmationDialog(
        title: 'Close invoice?', confirm: 'Close invoice', sections: [
          if (amount > 0)
            Text('Closing posts ${_money(amount / 100)} to Income using the original receipt dates.'),
          if (amount == 0)
            const Text('Close this paid invoice.'),
        ],
      ));
      if (ok != true || !mounted) return;
      await _run(() => closure.close(widget.businessId, [widget.documentId], isOwner: true, confirmed: plan));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _showSendMenu() async {
    if (_busy) return;
    final number = _detail?['document_number']?.toString().trim() ?? '';
    final label = _estimate ? 'Estimate' : 'Invoice';
    final title = number.isEmpty ? 'Send $label' : 'Send $label #$number';

    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_estimate)
                _documentMenuHeading(sheetContext, title, Icons.send_outlined)
              else
                Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              if (!_estimate && _canManageInvoiceExpenses)
                ListTile(
                  leading: const Icon(Icons.draw_outlined,color:BriskersColors.invoices),
                  title: const Text('Customer signature'),
                  subtitle: const Text('Review and sign on this device, including offline'),
                  onTap: () => Navigator.pop(sheetContext,'signature'),
                ),
              if (!_estimate &&
                  _warrantyDetail['extended_warranty'] == true)
                ListTile(
                  leading: const Icon(
                    Icons.shield_outlined,
                    color: BriskersColors.invoices,
                  ),
                  title: const Text(
                    'Submit to warranty company',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                  subtitle: Text(
                    _submissionReadiness['ready'] == true
                        ? 'All required information is complete'
                        : 'Checks VIN, mileage, authorization and signature',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () =>
                      Navigator.pop(sheetContext, 'warranty_submit'),
                ),
              if (!_estimate &&
                  _warrantyDetail['extended_warranty'] == true)
                const Divider(height: 1),
              _documentMenuTile(
                sheetContext,
                styled: _estimate,
                icon: Icons.email_outlined,
                color: BriskersColors.appointments,
                title: 'Email',
                subtitle: 'Send the PDF through an email app',
                chevron: true,
                onTap: () => Navigator.pop(sheetContext, 'email'),
              ),
              const Divider(height: 1),
              _documentMenuTile(
                sheetContext,
                styled: _estimate,
                icon: Icons.print_outlined,
                color: BriskersColors.estimateAction,
                title: 'Print PDF',
                subtitle: 'Android print service • US Letter',
                chevron: true,
                onTap: () => Navigator.pop(sheetContext, 'print'),
              ),
              const Divider(height: 1),
              _documentMenuTile(
                sheetContext,
                styled: _estimate,
                icon: Icons.picture_as_pdf_outlined,
                color: const Color(0xFFA75408),
                title: 'Open in printer / PDF app',
                subtitle: 'Choose an installed app that opens PDFs',
                chevron: true,
                onTap: () => Navigator.pop(sheetContext, 'open_app'),
              ),
              const Divider(height: 1),
              _documentMenuTile(
                sheetContext,
                styled: _estimate,
                icon: Icons.share_outlined,
                color: BriskersColors.jobs,
                title: 'Share PDF',
                chevron: true,
                onTap: () => Navigator.pop(sheetContext, 'share'),
              ),
            ],
          )),
        ),
      ),
    );

    if (!mounted || action == null) return;
    if (action == 'signature') await _captureCustomerSignature();
    if (action == 'warranty_submit') {
      await _prepareWarrantySubmission();
    }
    if (action == 'email') await _emailPdf();
    if (action == 'print') await _printPdf();
    if (action == 'open_app') await _openPdfInApp();
    if (action == 'share') await _sharePdf();
  }

  String _dateLabel(Object? raw) {
    final parsed = DateTime.tryParse(raw?.toString() ?? '');
    if (parsed == null) return '';
    return DateFormat('MMM d, yyyy').format(parsed.toLocal());
  }

  String _quantity(Object? raw) {
    final value = _number(raw);
    if (value == value.roundToDouble()) return value.toInt().toString();
    var text = value.toStringAsFixed(2);
    while (text.endsWith('0')) {
      text = text.substring(0, text.length - 1);
    }
    if (text.endsWith('.')) text = text.substring(0, text.length - 1);
    return text;
  }

  /// Preview and save invoice-wide Tax as one audited transaction.
  /// No sequence of individually committed line edits is ever attempted.
  Map<String, dynamic> _invoiceTaxPreview(
      List<Map<String, dynamic>> lines, num oldRate, num newRate) {
    if (lines.isEmpty || lines.any((l) => l['line_kind'] == 'discount')) {
      throw StateError('Tax editing for discounted invoices requires review.');
    }
    final taxable = lines.where((l) => _number(l['tax_rate']) > 0).toList();
    if (taxable.isEmpty ||
        taxable.any((l) => (_number(l['tax_rate']) - oldRate).abs() > 0.0000001)) {
      throw StateError('Mixed or unknown taxable rates require individual review.');
    }
    final classified = lines.map((line) => <String, dynamic>{
      ...line,
      'tax_mode': _number(line['tax_rate']) == 0 ? 'exempt' : 'default',
    }).toList();
    final result = InvoiceTaxProposal.preview(
      lines: classified, rate: newRate);
    if (!InvoiceTaxProposal.matchesStoredTax(
        lines, _number(_detail?['tax_amount']))) {
      throw StateError('Invoice tax does not match its lines. Reload and review.');
    }
    return result;
  }

  Future<void> _editInvoiceTax(List<Map<String, dynamic>> lines) async {
    if (_estimate || !widget.isOwner || _readOnly || _busy || _detail == null) {
      return;
    }
    final existingRates = lines.map((line) => _number(line['tax_rate']))
        .where((rate) => rate > 0).toSet();
    if (existingRates.length != 1) {
      await showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Tax needs review'),
          content: const Text(
            'This invoice has multiple or unknown taxable rates. '
            'Tax cannot safely be changed for every line at once.'),
          actions: [TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('ok')),
          )],
        ),
      );
      return;
    }
    final oldRate = existingRates.single;
    final currentVersion = _version;
    final controller = TextEditingController(
      text: (oldRate * 100).toStringAsFixed(2));
    try {
      final selectedRate = await showDialog<num>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, updateDialog) {
            final percent = num.tryParse(controller.text.trim());
            final rate = percent == null ? null : percent / 100;
            Map<String, dynamic>? proposed;
            String? problem;
            try {
              if (rate == null || rate <= 0 || rate > 1) {
                problem = 'Enter a valid percentage above 0 and up to 100.';
              } else {
                proposed = _invoiceTaxPreview(lines, oldRate, rate);
              }
            } catch (error) {
              problem = error.toString().replaceFirst('Bad state: ', '');
            }
            final offline = BriskersConnectionModeController.instance.forceOffline;
            return BriskersDialog(
              title: 'Edit invoice tax',
              icon: Icons.percent,
              content: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Current rate: ${(oldRate * 100).toStringAsFixed(2)}%'),
                    const SizedBox(height: 12),
                    TextField(
                      controller: controller,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'New sales tax (%)',
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (_) => updateDialog(() {}),
                    ),
                    const SizedBox(height: 12),
                    if (proposed != null) ...[
                      Text('Current tax: ${_money(_detail?['tax_amount'])}'),
                      Text('New tax: ${_money(proposed['new_tax'])}'),
                      Text('New total: ${_money(proposed['new_total'])}',
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                      const SizedBox(height: 8),
                      const Text('Exempt (0%) lines are left unchanged. '
                        'Existing payments will not be edited or finalized.'),
                    ],
                    if (problem != null)
                      Text(problem, style: const TextStyle(color: Colors.red)),
                    if (offline) ...[
                      const SizedBox(height: 8),
                      const Text(
                        'Force Offline: Save Changes records the corrected '
                        'tax and total on this phone. It stays pending sync '
                        'until a version-checked server update succeeds. '
                        'Existing payments will not change.',
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    // Release numeric keyboard focus before leaving the tax
                    // modal, so the previous route does not retain its inset.
                    FocusScope.of(dialogContext).unfocus();
                    Navigator.pop(dialogContext);
                  },
                  style: BriskersDialog.cancelStyle,
                  child: Text(tr('cancel')),
                ),
                FilledButton(
                  onPressed: proposed == null ||
                          rate == null || (rate-oldRate).abs() < 0.0000001
                      ? null : () {
                          FocusScope.of(dialogContext).unfocus();
                          Navigator.pop(dialogContext, rate);
                        },
                  style: BriskersDialog.confirmStyle(),
                  child: Text(tr('saveChanges')),
                ),
              ],
            );
          },
        ),
      );
      if (selectedRate == null || !mounted) return;
      final savedOffline = BriskersConnectionModeController.instance.forceOffline;
      final pendingItems = lines.any((line) => line['_local_pending'] == true);
      final savedLocally = savedOffline || pendingItems ||
          _offlineDocumentDraft.isLocalDraftId(widget.documentId);
      final applied = await _run(() async {
        if (_offlineDocumentDraft.isLocalDraftId(widget.documentId)) {
          await _offlineDocumentDraft.updateTaxRate(
            widget.businessId, widget.documentId,
            oldRate: oldRate, newRate: selectedRate,
          );
        } else if (pendingItems) {
          await _offlineDocumentEdit.updateTaxRate(
            widget.businessId, widget.documentId,
            oldRate: oldRate, newRate: selectedRate,
          );
        } else if (savedOffline) {
          await _offlineInvoiceTax.saveOffline(
            widget.businessId, widget.documentId,
            expectedVersion: currentVersion,
            oldRate: oldRate,
            newRate: selectedRate,
          );
        } else {
          await _api.updateInvoiceTaxRate(
            widget.businessId, widget.documentId,
            expectedVersion: currentVersion,
            oldRate: oldRate,
            newRate: selectedRate,
          );
        }
      }, localOnly: savedLocally);
      if (applied && pendingItems) _startLineBackgroundSync();
      if (applied && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(savedLocally
              ? 'Tax correction saved locally, pending sync. '
                'Existing payment unchanged; review it separately.'
              : 'Invoice tax updated. Review any pending payment '
                'amount separately.')),
        );
      }
    } finally {
      controller.dispose();
    }
  }

  String _taxLabel(List<Map<String, dynamic>> lines) {
    final rates = lines
        .map((line) => _number(line['tax_rate']))
        .where((rate) => rate > 0)
        .toSet();
    if (rates.length != 1) return tr('tax');
    final percent = rates.single * 100;
    var value = percent.toStringAsFixed(2);
    while (value.endsWith('0')) {
      value = value.substring(0, value.length - 1);
    }
    if (value.endsWith('.')) value = value.substring(0, value.length - 1);
    return '${tr('tax')} ($value%)';
  }

  Map<String, dynamic>? _invoiceStyle(String code) {
    for (final item in _invoiceStyles) {
      if (item['code']?.toString() == code) return item;
    }
    return null;
  }

  String _invoiceStatusCode({
    required num total,
    required num finalizedPaid,
    required num pendingPaid,
  }) {
    return DocumentPresentation({
      ...?_detail, 'kind': 'invoice', 'total_amount': total,
      'paid_amount': finalizedPaid, 'pending_payment': pendingPaid,
    }).statusCode;
  }

  String _statusLabel({
    required num total,
    required num finalizedPaid,
    required num pendingPaid,
  }) => DocumentPresentation({
    ...?_detail,
    'kind': _estimate ? 'estimate' : 'invoice',
    'total_amount': total,
    'paid_amount': finalizedPaid,
    'pending_payment': pendingPaid,
    if (_estimate) 'converted': _converted,
  }).statusLabel;

  Color _statusColor(String label, {String? code}) {
    if (!_estimate && code != null &&
        const {'open','pending_close','paid','closed','reopened'}.contains(code)) {
      return invoiceStatusDefaultColor(code);
    }
    if (!_estimate && code != null) {
      final style = _invoiceStyle(code);
      if (style != null) {
        return invoiceStatusColorFromHex(
          style['color_hex']?.toString(),
          fallback: invoiceStatusDefaultColor(code),
        );
      }
      return invoiceStatusDefaultColor(code);
    }

    switch (label) {
      case 'Accepted':
        return const Color(0xFF169B62);
      case 'Issued':
        return const Color(0xFF1976D2);
      case 'Void':
      case 'Declined':
      case 'Expired':
        return const Color(0xFFC62828);
      case 'Converted':
        return BriskersColors.estimates;
      default:
        return _accent;
    }
  }

  IconData _statusIcon(String label, {String? code}) {
    if (!_estimate && code != null) {
      final style = _invoiceStyle(code);
      if (style != null) {
        return invoiceStatusIcon(style['icon_key']?.toString());
      }
      return invoiceStatusDefaultIcon(code);
    }

    switch (label) {
      case 'Accepted':
        return Icons.check_circle;
      case 'Void':
      case 'Declined':
      case 'Expired':
        return Icons.cancel;
      case 'Converted':
        return Icons.transform;
      default:
        return Icons.circle_outlined;
    }
  }

  Widget _statusPill(String label, {String? code}) {
    final color = _statusColor(label, code: code);
    return Container(
      margin: const EdgeInsets.only(right: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.90),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_statusIcon(label, code: code), size: 16, color: color),
          const SizedBox(width: 5),
          Flexible(child: Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
            ),
          )),
        ],
      ),
    );
  }

  Future<void> _openLinkedJob() async {
    final jobId = _detail?['job_id']?.toString() ?? '';
    if (jobId.isEmpty || !mounted) return;

    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => JobDetailScreen(
          businessId: widget.businessId,
          jobId: jobId,
          roleCode: _navigationRoleCode,
          bottomNavigationBar: widget.sharedBottomNavigationBar,
        ),
      ),
    );
    await _load();
  }

  Future<void> _openConvertedInvoice() async {
    final invoiceId = _detail?['converted_invoice_id']?.toString() ?? '';
    if (invoiceId.isEmpty || !mounted) return;

    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => JobDocumentScreen(
            roleCode: _navigationRoleCode,
          businessId: widget.businessId,
          documentId: invoiceId,
          isOwner: widget.isOwner,
          canManageExpenses: widget.canManageExpenses,
        ),
      ),
    );
    await _load();
  }

  Widget _convertedInvoiceBanner() {
    final invoiceNumber =
        _detail?['converted_invoice_number']?.toString().trim() ?? '';
    final convertedDate = _dateLabel(_detail?['converted_invoice_date']);
    final title = invoiceNumber.isEmpty
        ? 'Converted to Invoice'
        : 'Converted to Invoice #$invoiceNumber';

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      padding: const EdgeInsets.fromLTRB(12, 11, 10, 11),
      decoration: BoxDecoration(
        color: const Color(0xFFEAF8EE),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFCBEBD3)),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: const Color(0xFF159447),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(
              Icons.receipt_long_outlined,
              color: Colors.white,
              size: 23,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: double.infinity,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      title,
                      maxLines: 1,
                      softWrap: false,
                      style: const TextStyle(
                        color: Color(0xFF08752F),
                        fontWeight: FontWeight.w800,
                        fontSize: 15.5,
                      ),
                    ),
                  ),
                ),
                if (convertedDate.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  SizedBox(
                    width: double.infinity,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Converted $convertedDate',
                        maxLines: 1,
                        softWrap: false,
                        style: const TextStyle(
                          color: Color(0xFF405064),
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: _openConvertedInvoice,
            style: OutlinedButton.styleFrom(
              foregroundColor: const Color(0xFF08752F),
              side: const BorderSide(color: Color(0xFF59B875)),
              padding: const EdgeInsets.symmetric(
                horizontal: 9,
                vertical: 9,
              ),
              visualDensity: VisualDensity.compact,
            ),
            icon: const Icon(Icons.open_in_new, size: 17),
            label: const Text(
              'View',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  Widget _openFindingsBanner() {
    if (_estimate || _openFindings.isEmpty) {
      return const SizedBox.shrink();
    }

    final count = _openFindings.length;
    final firstBody = _openFindings.first['body']?.toString().trim() ?? '';
    final more = count > 1 ? count - 1 : 0;

    return Material(
      color: Colors.white,
      child: InkWell(
        onTap: _busy ? null : _showInvoiceFindings,
        child: Container(
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 7),
          padding: const EdgeInsets.fromLTRB(10, 7, 8, 7),
          decoration: BoxDecoration(
            color: const Color(0xFFFFF1F0),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFF4B7B2)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.warning_amber_rounded,
                color: Color(0xFFC62828),
                size: 23,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$count OPEN FINDING${count == 1 ? '' : 'S'}',
                      style: const TextStyle(
                        color: Color(0xFFC62828),
                        fontSize: 13.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    if (firstBody.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        firstBody,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF26354D),
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    if (more > 0) ...[
                      const SizedBox(height: 2),
                      Text(
                        '+$more more open finding${more == 1 ? '' : 's'}',
                        style: const TextStyle(
                          color: Color(0xFF667085),
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: Icon(
                  Icons.chevron_right,
                  color: Color(0xFFC62828),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
  Future<void> _openInvoiceCustomer() async {
    final party = await LocalDocumentPartyIdentity(localDatabase).project(
      widget.businessId, {...?_detail, 'id': widget.documentId},
    );
    if (!mounted) return;
    if (party['_customer_identity_conflict'] == true) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text(
        'Saved customer links need review. Inspect this invoice in Diagnostics.')));
      return;
    }
    final customerId = party['customer_id']?.toString() ?? '';
    if (customerId.isEmpty) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => CustomerDetailScreen(
          businessId: widget.businessId,
          customerId: customerId,
          roleCode: _navigationRoleCode,
          sharedBottomNavigationBar: widget.sharedBottomNavigationBar,
        ),
      ),
    );
    if (mounted) await _load();
  }

  bool get _usesInvoiceMileageOut =>
      !_estimate && _detail != null &&
      (_offlineDocumentDraft.isLocalDraftId(widget.documentId) ||
       _detail!['mileage_schema_version']?.toString() == '2' ||
       _detail!.containsKey('mileage_out'));

  bool get _canReopenForMileageOut =>
      _canForceReopen && _detail?['closed_at'] != null &&
      _usesInvoiceMileageOut &&
      (_detail?['vehicle_id']?.toString().trim().isNotEmpty ?? false);

  Future<void> _reopenForMileageOut() async {
    if (!_canReopenForMileageOut || _busy) return;
    final reopened = await _ownerForceReopen();
    if (!mounted || !reopened || _readOnly || !_usesInvoiceMileageOut) return;
    await _editInvoiceMileage();
  }

  String get _visibleInvoiceMileage {
    final detail = _detail;
    if (detail == null) return '';
    final raw = _usesInvoiceMileageOut
        ? detail['mileage_out'] : detail['odometer_in'];
    return raw?.toString().trim() ?? '';
  }

  Future<void> _editInvoiceMileage() async {
    final vehicleId = _detail?['vehicle_id']?.toString() ?? '';
    if (_estimate || _readOnly || _busy || _detail == null) return;
    if (vehicleId.isEmpty) {
      // Imported invoices can show a vehicle label before their original
      // vehicle identity has been reconciled. Explain why no write is safe.
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Link this invoice to its vehicle before editing Miles Out.'),
      ));
      return;
    }
    final usesMileageOut = _usesInvoiceMileageOut;
    final existing = _visibleInvoiceMileage.replaceAll(',', '').trim();
    final controller = TextEditingController(text: existing);
    ModalRoute<dynamic>? mileageDialogRoute;
    final changed = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        mileageDialogRoute ??= ModalRoute.of(dialogContext);
        return AlertDialog(
        title: Text(usesMileageOut ? 'Miles Out' : 'Miles'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: usesMileageOut
                ? 'Miles Out at repair completion' : 'Invoice miles',
            suffixText: 'mi',
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(tr('cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: _documentActionColor,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(dialogContext,
                controller.text.replaceAll(',', '').trim()),
            child: const Text('Save'),
          ),
        ],
      );
      },
    );
    // Let the closing route finish before disposing its TextField controller.
    await mileageDialogRoute?.completed;
    controller.dispose();
    if (changed == null || !mounted || _detail == null || _readOnly ||
        _detail?['vehicle_id']?.toString() != vehicleId ||
        changed == existing) {
      return;
    }
    final reading = changed.isEmpty ? null
        : (usesMileageOut ? MileageWorkflow.parse(changed)
                          : num.tryParse(changed));
    if (changed.isNotEmpty &&
        (reading == null || !reading.isFinite || reading < 0)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter valid miles.')),
      );
      return;
    }

    final saved = await _run(() async {
      if (_offlineDocumentDraft.isLocalDraftId(widget.documentId)) {
        await _offlineDocumentDraft.updatePendingInvoiceDetails(
          widget.businessId, widget.documentId,
          documentDate: DateTime.tryParse(
            _detail?['document_date']?.toString() ?? '') ?? DateTime.now(),
          mileage: usesMileageOut ? null : changed,
          mileageOut: usesMileageOut ? changed : null,
          // Only the dedicated mileage editor leaves unrelated identifiers unchanged.
          updateWarrantyIdentifiers: false,
        );
      } else if (usesMileageOut) {
        // Only the v2 departure field may change: never overwrite arrival
        // mileage on the Job or issue an unsafe legacy update.
        await _invoiceMileage.queue(
          widget.businessId, widget.documentId,
          expectedVersion: _version, mileageOut: reading,
        );
        if (!BriskersConnectionModeController.instance.forceOffline) {
          await _invoiceMileage.flush(widget.businessId);
        }
      } else {
        if (BriskersConnectionModeController.instance.forceOffline) {
          throw StateError('Legacy invoice mileage requires a connection.');
        }
        await _api.updateDocumentMileage(
          widget.businessId, widget.documentId, odometer: reading,
        );
      }
    });
    if (!saved && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Miles Out could not be saved. The invoice was not updated.'),
      ));
      return;
    }
    if (saved && mounted) {
      // Confirm the exact invoice reading survived the post-save load.
      // Never report successful mileage when the screen still shows blank.
      final visible = MileageWorkflow.parse(_visibleInvoiceMileage);
      if (visible != reading) {
        setState(() => _error =
            'Miles Out did not persist on this invoice. Do not finalize until it is visible.');
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Miles Out did not save. Please check this invoice.'),
        ));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(BriskersConnectionModeController.instance.forceOffline
              ? 'Miles saved locally. Sync pending.'
              : 'Miles saved on this invoice.'),
        ));
      }
    }
  }

  Widget _customerHeader() {
    final customer = _detail?['customer_name']?.toString().trim() ?? '';
    final vehicle = _detail?['vehicle']?.toString().trim() ?? '';
    final mileage = _visibleInvoiceMileage;
    final mileageName = _usesInvoiceMileageOut ? 'Miles Out' : 'Miles';
    final documentDateRaw =
        _detail?['document_date']?.toString().trim() ?? '';
    final createdAtRaw =
        _detail?['created_at']?.toString().trim() ?? '';
    final date = _dateLabel(
      documentDateRaw.isNotEmpty ? documentDateRaw : createdAtRaw,
    );
    final jobId = _detail?['job_id']?.toString().trim() ?? '';
    final rawJob = _detail?['job_number']?.toString().trim() ?? '';
    final job = rawJob.isNotEmpty ? rawJob :
        (jobId.startsWith('local-') ? 'Pending sync' : '');

    Widget infoLine(
      IconData icon,
      String value, {
      bool bold = false,
      int maxLines = 2,
      VoidCallback? onTap,
      Color? valueColor,
      bool underline = false,
      bool problemFlag = false,
    }) {
      final line = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CustomerIdentityMarker(
            icon: Icon(icon, size: 20, color: const Color(0xFF26354D)),
            flagged: problemFlag,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              value,
              maxLines: maxLines,
              overflow: TextOverflow.visible,
              softWrap: true,
              style: TextStyle(
                fontSize: bold ? 18 : 15,
                height: 1.2,
                fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
                color: valueColor ?? const Color(0xFF101827),
                decoration:
                    underline ? TextDecoration.underline : TextDecoration.none,
              ),
            ),
          ),
          if (onTap != null) ...[
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right,
              size: 22,
              color: valueColor ?? _accent,
            ),
          ],
        ],
      );

      return onTap == null
          ? line
          : InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: line,
              ),
            );
    }

    // Always show invoice mileage independently of the vehicle name.
    // New schema uses departure mileage; older invoices use the legacy field.
    final vehicleMileage = vehicle;
    Widget mileageLine() => Padding(
      padding: const EdgeInsets.only(left: 30, top: 3),
      child: InkWell(
        key: const ValueKey('invoice-header-mileage'),
        onTap: _busy ? null : _canReopenForMileageOut
            ? _reopenForMileageOut : _readOnly ? null : _editInvoiceMileage,
        borderRadius: BorderRadius.circular(6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '$mileageName: ${mileage.isEmpty ? 'Not entered' : '${_quantity(mileage)} mi'}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5,
                    color: Color(0xFF405064), fontWeight: FontWeight.w600),
              ),
            ),
            if (_canReopenForMileageOut)
              const Tooltip(
                message: 'Reopen invoice to edit Miles Out',
                child: Icon(Icons.lock_open_outlined, size: 16,
                    color: Color(0xFF667085)),
              )
            else if (!_readOnly)
              const Icon(Icons.edit_outlined, size: 16,
                  color: Color(0xFF667085)),
          ],
        ),
      ),
    );

    final customerInfo = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        infoLine(
          Icons.person_outline,
          customer.isEmpty ? 'Customer' : customer,
          bold: true,
          maxLines: 2,
          onTap: (_detail?['customer_id']?.toString().isNotEmpty ?? false)
              ? _openInvoiceCustomer : null,
          valueColor: BriskersColors.invoices,
          underline: true,
          problemFlag: _detail?['customer_problem_flag'] == true,
        ),
        const SizedBox(height: 8),
        infoLine(
          Icons.directions_car_outlined,
          vehicleMileage.isEmpty ? 'No vehicle' : vehicleMileage,
          maxLines: 2,
        ),
        if (!_estimate) mileageLine(),
      ],
    );

    final documentInfo = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        infoLine(
          Icons.calendar_month_outlined,
          date.isEmpty
              ? '${tr('date')}: —'
              : '${tr('date')}: $date',
          maxLines: 2,
        ),
        const SizedBox(height: 7),
        infoLine(
          Icons.receipt_long_outlined,
          job.isEmpty ? '—' : '${tr('jobLabel')} $job',
          maxLines: 1,
          onTap: jobId.isEmpty ? null : _openLinkedJob,
          valueColor: jobId.isEmpty ? null : _accent,
          underline: jobId.isNotEmpty,
        ),
      ],
    );

    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 430) {
            final compactCustomer = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                infoLine(
                  Icons.person_outline,
                  customer.isEmpty ? 'Customer' : customer,
                  bold: true,
                  maxLines: 2,
                  onTap: (_detail?['customer_id']?.toString().isNotEmpty ?? false)
                      ? _openInvoiceCustomer : null,
                  valueColor: BriskersColors.invoices,
                  underline: true,
                  problemFlag: _detail?['customer_problem_flag'] == true,
                ),
              ],
            );

            final compactVehicle = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                infoLine(
                  Icons.directions_car_outlined,
                  vehicleMileage.isEmpty ? 'No vehicle' : vehicleMileage,
                  maxLines: 2,
                ),
                if (!_estimate) mileageLine(),
              ],
            );

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: compactCustomer),
                    const SizedBox(width: 14),
                    Expanded(child: compactVehicle),
                  ],
                ),
                const SizedBox(height: 8),
                const Divider(height: 1, color: Color(0xFFD7E0E4)),
                const SizedBox(height: 7),
                Row(
                  children: [
                    Expanded(
                      child: infoLine(
                        Icons.calendar_month_outlined,
                        date.isEmpty ? '${tr('date')}: —' : date,
                        maxLines: 1,
                      ),
                    ),
                    if (job.isNotEmpty) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: infoLine(
                          Icons.receipt_long_outlined,
                          '${tr('jobLabel')} $job',
                          maxLines: 1,
                          onTap: _openLinkedJob,
                          valueColor: _accent,
                          underline: true,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            );
          }

          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 6, child: customerInfo),
              Container(
                width: 1,
                constraints: const BoxConstraints(minHeight: 92),
                margin: const EdgeInsets.symmetric(horizontal: 14),
                color: const Color(0xFFD7E0E4),
              ),
              Expanded(flex: 4, child: documentInfo),
            ],
          );
        },
      ),
    );
  }

  Widget _itemsTab(
    List<Map<String, dynamic>> lines, {
    required num shownPaid,
    required num balance,
  }) {
    final importLines = List<dynamic>.from(
      _identifixMeta['lines'] ?? const [],
    ).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();
    final importByLine = <String, Map<String, dynamic>>{
      for (final item in importLines)
        if ((item['line_id']?.toString() ?? '').isNotEmpty)
          item['line_id'].toString(): item,
    };
    final identifixImported =
        _identifixMeta['source_system']?.toString() == 'identifix';
    final verifiedCount = importLines
        .where((item) => item['verification_status'] == 'verified')
        .length;
    final updatedCount = importLines
        .where((item) => item['verification_status'] == 'updated')
        .length;
    final reviewCount = importLines
        .where(
          (item) =>
              item['verification_status'] == 'needs_review' ||
              item['verification_status'] == 'not_found',
        )
        .length;

    final collectibleBalance = (balance -
        (_detail?['_uncollectible_cents'] as int? ?? 0) / 100).clamp(0, double.infinity);
    Widget buildLine(Map<String, dynamic> line) {
        final invoiceLabor = isInvoiceLaborLine(line);
        final defaultMechanicMinutes = invoiceLabor
            ? null : _catalogLaborDefaults[line['item_id']?.toString()];
        final showAssignments = OwnerPayrollScreen.enabled && widget.isOwner &&
            !_estimate && (invoiceLabor || _savedPayrollLines.contains(line['id']) ||
                defaultMechanicMinutes != null) &&
            line['id'] is String && _detail?['job_id'] is String;
        final description =
            line['description']?.toString().trim() ?? '';
        final amount = _lineNetAmount(line);
        final importMeta =
            importByLine[line['id']?.toString()] ?? const {};
        final partNumber =
            importMeta['part_number']?.toString().trim() ?? '';
        final verification =
            importMeta['verification_status']?.toString() ?? '';
        final dealerList = importMeta['dealer_list_price'];
        final importedPrice = importMeta['imported_unit_price'];
        return InkWell(
          onTap: _readOnly || _busy ? null : () => _editLine(line),
          onLongPress: _readOnly || _busy
              ? null
              : () => _showLineActions(
                    line,
                    canMoveUp:
                        line['position'] != lines.first['position'],
                    canMoveDown:
                        line['position'] != lines.last['position'],
                  ),
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 11, 16, 11),
            decoration: const BoxDecoration(
              border: Border(
                bottom: BorderSide(color: Color(0xFFE1E6E9)),
              ),
            ),
            // TEST parity: title and mechanic badges share a full
            // invoice-width header. Qty and Amount occupy their own
            // columns below, so phone widths do not push mechanics
            // beneath the labor name.
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (showAssignments)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Text(
                          line['name']?.toString() ?? '',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF0D1528),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(child: Align(
                        alignment: Alignment.centerRight,
                        child: JobTasksAccess(
                          business: widget.businessId,
                          job: _detail!['job_id'] as String,
                          invoice: widget.documentId,
                          line: line['id'] as String,
                          sharedBottomNavigationBar: widget.sharedBottomNavigationBar,
                          defaultMechanicMinutes: defaultMechanicMinutes,
                          revision: _loadGeneration,
                          onChanged: () => unawaited(_load()),
                        ),
                      )),
                    ],
                  ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (!showAssignments)
                            Text(
                              line['name']?.toString() ?? '',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF0D1528),
                              ),
                            ),
                      if (description.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          description,
                          style: const TextStyle(
                            fontSize: 13.5,
                            height: 1.25,
                            color: Color(0xFF405064),
                          ),
                        ),
                      ],
                      if (partNumber.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          'Part # $partNumber',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF405064),
                          ),
                        ),
                      ],
                      if (verification.isNotEmpty &&
                          verification != 'not_applicable') ...[
                        const SizedBox(height: 5),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _PriceVerificationChip(status: verification),
                            if (dealerList != null)
                              Text(
                                verification == 'updated' &&
                                        importedPrice != null
                                    ? 'Identifix ${_money(importedPrice)} → Dealer list ${_money(dealerList)}'
                                    : 'Dealer list ${_money(dealerList)}',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: Color(0xFF405064),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                SizedBox(
                  width: 58,
                  child: Text(
                    _quantity(line['quantity']),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 15.5,
                      color: Color(0xFF182239),
                    ),
                  ),
                ),
                SizedBox(
                  width: 92,
                  child: Text(
                    _money(amount),
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontSize: 15.5,
                      color: Color(0xFF182239),
                    ),
                  ),
                ),
                  ],
                ),
              ],
            ),
          ),
        );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          if (identifixImported)
            Container(
              margin: const EdgeInsets.fromLTRB(12, 12, 12, 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: BriskersColors.estimates.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: BriskersColors.estimates.withValues(alpha: 0.20),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.auto_awesome_outlined,
                    color: BriskersColors.estimates,
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      <String>[
                        'Imported from Identifix',
                        if ((_identifixMeta['source_reference']?.toString() ?? '')
                            .isNotEmpty)
                          'Source #${_identifixMeta['source_reference']}',
                        '$verifiedCount verified',
                        if (updatedCount > 0) '$updatedCount updated',
                        if (reviewCount > 0) '$reviewCount needs review',
                      ].join(' • '),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          Container(
            color: const Color(0xFFF2F6F7),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    tr('itemColumn'),
                    style: const TextStyle(
                      color: Color(0xFF405064),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                SizedBox(
                  width: 58,
                  child: Text(
                    tr('qtyColumn'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Color(0xFF405064),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                SizedBox(
                  width: 92,
                  child: Text(
                    tr('amountColumn'),
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      color: Color(0xFF405064),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_estimate)
            RepairGroupPanel(
              key: ValueKey(_detail?['_server_document_id'] ?? widget.documentId),
              store: _repairGroups,
              business: widget.businessId,
              estimate: _detail?['_server_document_id']?.toString() ?? widget.documentId,
              lines: lines,
              lineRevision: _detail?['lines'],
              editable: widget.isOwner && !_readOnly && !_busy,
              buildLine: buildLine,
            )
          else if (lines.isEmpty)
            const Padding(
              padding: EdgeInsets.all(22),
              child: Center(child: Text('No items added yet.')),
            )
          else
            ...lines.map(buildLine),

          Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 22),
            child: Column(
              children: [
                FinancialSummaryRow(
                  label: 'Subtotal',
                  tone: FinancialSummaryTone.subtotal,
                  value: _money(
                    lines
                        .where((line) => line['line_kind'] != 'discount')
                        .fold<num>(
                          0,
                          (sum, line) => sum + _lineNetAmount(line),
                        ),
                  ),
                ),
                if (lines.any((line) => line['line_kind'] == 'discount'))
                  _AmountRow(
                    label: 'Discount',
                    value: _money(
                      lines
                          .where((line) => line['line_kind'] == 'discount')
                          .fold<num>(
                            0,
                            (sum, line) =>
                                sum + _number(line['net_amount']),
                          ),
                    ),
                  ),
                _AmountRow(
                  label: _taxLabel(lines),
                  value: _money(_detail!['tax_amount']),
                  labelAction: !_estimate && widget.isOwner && !_readOnly && !_busy
                      && _detail?['_local_tax_sync_state'] == null
                      ? IconButton(
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          tooltip: 'Edit invoice tax percentage',
                          onPressed: () => _editInvoiceTax(lines),
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(
                            minWidth: 36,
                            minHeight: 36,
                          ),
                        )
                      : null,
                ),
                const Divider(height: 18),
                FinancialSummaryRow(
                  label: 'Total',
                  value: _money(_detail!['total_amount']),
                  tone: FinancialSummaryTone.total,
                ),
                if (_detail?['_local_tax_sync_state'] != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 8),
                    child: Text(
                      const {'inflight', 'conflict'}.contains(
                              _detail?['_local_tax_sync_state'])
                          ? 'Tax correction requires sync verification. '
                            'Do not add or finalize another payment.'
                          : 'Tax correction saved on this phone — pending sync. '
                            'Existing payments were not changed.',
                      style: const TextStyle(
                        color: Color(0xFF9B6400),
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                    ),
                  ),
                if (!_estimate) ...[
                  _AmountRow(
                    label: 'Amount Paid',
                    value: _money(shownPaid),
                    bold: shownPaid > 0,
                    valueColor: shownPaid > 0
                        ? const Color(0xFF0C9A43)
                        : null,
                  ),
                  FinancialSummaryRow(
                    label: 'Balance Due',
                    value: _money(collectibleBalance),
                    tone: collectibleBalance > 0
                        ? FinancialSummaryTone.balanceDue
                        : FinancialSummaryTone.balanceSettled,
                  ),
                ],
              ],
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }

  Future<void> _changeInvoiceWriteOff({required bool restore}) async {
    final detail = _detail;
    if (!widget.isOwner || detail == null || _busy) return;
    final balance = LocalInvoiceWriteOff.eligibleBalance(detail);
    if (!restore && balance == null) return;
    final label = restore ? 'Restore to collections' : 'Mark Uncollectible';
    final confirmed = await showDialog<bool>(context: context, builder: (dialog) =>
      BriskersDialog(
        title: label,
        content: Text(restore
          ? 'Return the remaining balance to active collections on this device?'
          : 'Mark the remaining ${_money((balance ?? 0) / 100)} uncollectible on this device? The recorded payments and job costs stay on file.'),
        actions: [
          OutlinedButton(onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true),
            child: Text(label)),
        ],
      ),
    );
    if (confirmed != true || !mounted || !identical(_detail, detail)) return;
    await _run(() => LocalInvoiceWriteOff(localDatabase).set(
      widget.businessId, detail, isOwner: widget.isOwner, restore: restore,
    ), localOnly: true);
  }

  Widget _paymentTab({
    required num total,
    required num finalizedPaid,
    required num pendingPaid,
    required num balance,
  }) {
    final invoice = DocumentPresentation(_detail!);
    final showSeparateFinalization = widget.isOwner &&
        (_separateInvoiceFinalization || !invoice.fullyCovered);
    final readyToClose = invoice.fullyCovered && !invoice.isClosed &&
        _detail?['_payment_reconciliation_required'] != true;
    final waitingToSync = _detail?['_local_pending_payment'] == true;
    final payments = List<dynamic>.from(_detail?['payments'] ?? const [])
        .map((raw) => Map<String, dynamic>.from(raw as Map))
        .toList();
    final shownPaid = finalizedPaid + pendingPaid;
    final safeBalance = balance < 0 ? 0 : balance;
    final writeOff = _detail?['_uncollectible_cents'] as int?;
    final uncollectible = ((writeOff ?? 0) / 100).clamp(0, safeBalance);
    final warrantyNet = _number(_warrantyDetail['approved_amount']);
    final warrantyPaymentAlreadyPresent = _hasWarrantyReceipt;
    final attributedWarrantyReceipt = WarrantyPaymentAmounts.receipt(_warrantyDetail, payments);

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 28),
        children: [
          Text(
            tr('paymentSection'),
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
          ),
          const SizedBox(height: 12),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  _AmountRow(
                    label: tr('invoiceTotal'),
                    value: _money(total),
                  ),
                  _AmountRow(
                    label: tr('paid'),
                    value: _money(shownPaid),
                    valueColor:
                        shownPaid > 0 ? const Color(0xFF0C9A43) : null,
                  ),
                  if (writeOff != null)
                    _AmountRow(label: 'Uncollectible', value: _money(uncollectible)),
                  const Divider(height: 18),
                  _AmountRow(
                    label: 'Balance due',
                    value: _money(safeBalance - uncollectible),
                    bold: true,
                  ),
                ],
              ),
            ),
          ),
          if (widget.isOwner && (writeOff != null ||
              LocalInvoiceWriteOff.eligibleBalance(_detail!) != null))
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                onPressed: _busy ? null : () => _changeInvoiceWriteOff(restore: writeOff != null),
                child: Text(writeOff == null ? 'Mark Uncollectible' : 'Restore to collections'),
              ),
            ),
          if (readyToClose || waitingToSync)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                [
                  if (readyToClose) 'Ready to close',
                  if (waitingToSync) 'Waiting to sync',
                ].join(' · '),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (widget.isOwner && invoice.fullyCovered && !invoice.isClosed)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: FilledButton.icon(
                onPressed: _busy || _startingFinalization ? null : _closeInvoice,
                icon: const Icon(Icons.lock_outline),
                label: const Text('Close invoice'),
              ),
            ),
          if (showSeparateFinalization && pendingPaid > 0.005 && !invoice.isClosed) ...[
            if (_finalizationError != null)
              Text(
                _finalizationError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            OutlinedButton.icon(
              onPressed: _busy || _startingFinalization
                  ? null
                  : _finalizeEnteredPayments,
              icon: const Icon(Icons.check_circle_outline),
              label: const Text('Finalize Received Payment'),
            ),
          ],
          if (pendingPaid > 0.005)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Payment details'),
              children: [
                _AmountRow(label: 'Finalized payment', value: _money(finalizedPaid)),
                _AmountRow(label: 'Awaiting finalization', value: _money(pendingPaid)),
              ],
            ),
          if (_detail?['_payment_reconciliation_required'] == true)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text(
                'A saved payment needs review. The payment list and totals '
                'show what Briskers can verify. Review the saved payment '
                'before posting it to Income or closing the invoice.',
                style: TextStyle(color: Color(0xFF946200)),
              ),
            ),
          if (_warrantyDetail['extended_warranty'] == true &&
              warrantyNet > 0.005 &&
              safeBalance > 0.005 &&
              !warrantyPaymentAlreadyPresent) ...[
            const SizedBox(height: 14),
            Card(
              margin: EdgeInsets.zero,
              color: BriskersColors.invoices.withValues(alpha: 0.07),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.shield_outlined,
                          color: BriskersColors.invoices,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            tr('warrantyPayment'),
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        Text(
                          _money(
                            warrantyNet >
                                    safeBalance
                                ? safeBalance
                                : warrantyNet,
                          ),
                          style: const TextStyle(
                            color: BriskersColors.invoices,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      tr('warrantyPaymentHelp'),
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: Color(0xFF667085),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: BriskersColors.invoices,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: _busy ? null : _enterWarrantyPayment,
                      icon: const Icon(Icons.add_card_outlined),
                      label: Text(tr('applyWarrantyPayment')),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: Text(
                  tr('payments'),
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
              ),
              if (payments.isNotEmpty)
                Text(
                  '${payments.length}',
                  style: const TextStyle(
                    color: Color(0xFF405064),
                    fontWeight: FontWeight.w700,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (payments.isEmpty)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0xFFF5F8F7),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(tr('noPaymentsYet')),
            )
          else
            Card(
              margin: EdgeInsets.zero,
              child: Column(
                children: [
                  for (var index = 0; index < payments.length; index++) ...[
                    Builder(
                      builder: (context) {
                        final payment = payments[index];
                        final pending = payment['state'] == 'pending';
                        final canOpenActions = pending &&
                            (widget.isOwner ||
                                payment['reconciliation_required'] != true);
                        final methodName =
                            payment['payment_method_name']?.toString() ??
                                tr('paymentSection');
                        final paymentAmount = _number(payment['amount']);
                        final isWarrantyPayment = attributedWarrantyReceipt != null &&
                          attributedWarrantyReceipt['id']?.toString() == payment['id']?.toString();
                        final warrantyCompany = _warrantyDetail[
                                    'warranty_company_name']
                                ?.toString()
                                .trim() ??
                            '';
                        final companyFirstWord = warrantyCompany.isEmpty
                            ? tr('warrantyPayment')
                            : warrantyCompany.split(RegExp(r'\\s+')).first;
                        final source =
                            isWarrantyPayment ? companyFirstWord : 'customer';

                        return ListTile(
                          contentPadding:
                              const EdgeInsets.fromLTRB(16, 0, 8, 0),
                          onTap: canOpenActions && !_busy && _canManageInvoiceExpenses
                              ? () => _showPaymentContextMenu(payment)
                              : null,
                          onLongPress: canOpenActions && !_busy && _canManageInvoiceExpenses
                              ? () => _showPaymentContextMenu(payment)
                              : null,
                          leading: CircleAvatar(
                            backgroundColor:
                                const Color(0xFF0C9A43).withValues(alpha: 0.10),
                            child: const Icon(
                              Icons.payments_outlined,
                              color: Color(0xFF0C9A43),
                            ),
                          ),
                          title: Text(
                            '$methodName - $source',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w400,
                            ),
                          ),
                          subtitle: (() {
                            final label =
                                _paymentDate(payment['payment_date'] ?? payment['entered_at']);
                            if (label.isEmpty) return null;
                            return Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.5,
                                color: Color(0xFF667085),
                                fontWeight: FontWeight.w400,
                              ),
                            );
                          })(),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _money(paymentAmount),
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w400,
                                ),
                              ),
                              if (canOpenActions && !_busy && _canManageInvoiceExpenses)
                                IconButton(
                                  icon: const Icon(Icons.edit_outlined, size: 20),
                                  tooltip: widget.isOwner
                                      ? 'Edit or remove payment'
                                      : 'Edit payment',
                                  onPressed: () => _showPaymentContextMenu(payment),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                    if (index != payments.length - 1)
                      const Divider(height: 1, indent: 72),
                  ],
                ],
              ),
            ),
          const SizedBox(height: 16),
          if (safeBalance > 0.005)
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: BriskersColors.invoices,
                  foregroundColor: Colors.white,
                ),
                onPressed: _busy || _startingPaymentDialog ? null : _enterPayment,
                icon: _startingPaymentDialog
                    ? const SizedBox(
                        width: 18, height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.add_card_outlined),
                label: Text(_startingPaymentDialog
                    ? 'Opening payment...' : tr('addPayment')),
              ),
            )
        ],
      ),
    );
  }

  Future<void> _captureCustomerSignature() async {
    if (_estimate || _busy || _detail == null || !_canManageInvoiceExpenses) return;

    final detail = await _preparePdf();
    if (detail == null || !mounted) return;

    final disclaimers = List<dynamic>.from(
      detail['disclaimers'] ?? const [],
    ).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();

    final allocation=WarrantyPaymentAllocation.fromWarranty(invoiceTotal:detail['total_amount'],warranty:detail);
    final result = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder: (_) => CustomerInvoiceSignatureScreen(
          customerName: detail['customer_name']?.toString() ?? '',
          invoiceNumber: detail['document_number']?.toString() ?? '',
          invoiceTotal: _money(detail['total_amount']),
          disclaimers: disclaimers,
          extendedWarranty:
              detail['extended_warranty'] == true,
          warrantyAllocation: detail['extended_warranty']==true && !allocation.requiresReview ? {
            'Warranty card amount':_money(detail['terminal_amount']),
            'Customer portion':_money(allocation.customerBase),
            'Card processing fee':_money(allocation.processorFee),
            'Total customer out of pocket':_money(allocation.customerTotal),
          } : const {},
        ),
      ),
    );

    if (result == null || !mounted) return;

    final bytes = result['bytes'];
    final signerName = result['signer_name']?.toString().trim() ?? '';
    if (bytes is! Uint8List || signerName.isEmpty) return;

    setState(() => _busy = true);
    try {
      await LocalInvoiceSignatureStore().save(widget.businessId,widget.documentId,detail,
        signerName:signerName,bytes:bytes);
      final signed=await LocalInvoiceSignatureStore().project(widget.businessId,widget.documentId,detail);
      if (!mounted) return;
      setState(() => _signatureStatus={
        'is_current':signed['signature_current']==true,'signer_name':signed['signer_name'],
        'signed_at':signed['signed_at'],
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Customer signature saved.'),
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Map<String,dynamic> _localWarrantyReadiness(Map<String,dynamic> detail) {
    final allocation=WarrantyPaymentAllocation.fromWarranty(invoiceTotal:detail['total_amount'],warranty:detail);
    final email=detail['submission_email']?.toString().trim() ?? '';
    final missing=<String>[
      if(detail['extended_warranty']!=true) 'Warranty job information',
      if(!email.contains('@')) 'Warranty company submission email',
      if((detail['claim_number']?.toString().trim() ?? '').isEmpty) 'Claim number',
      if((detail['authorization_number']?.toString().trim() ?? '').isEmpty) 'Authorization number',
      if((detail['vehicle_vin']?.toString().trim() ?? '').isEmpty) 'VIN',
      if(num.tryParse((detail['mileage_out'] ?? detail['odometer_out'] ?? detail['odometer_in'])?.toString() ?? '')==null) 'Mileage',
      if(allocation.requiresReview) 'Reviewed warranty payment allocation',
      if(detail['signature_current']!=true || detail['signature_bytes'] is! Uint8List) 'Customer signature (Send → Customer signature)',
    ];
    return {'ready':missing.isEmpty,'missing':missing,'submission_email':email};
  }

  Future<void> _showSubmissionRequirements() async {
    if (_estimate || _busy) return;

    final detail=await _preparePdf();
    if(detail==null || !mounted) return;
    final readiness=_localWarrantyReadiness(detail);

    if (!mounted) return;

    final ready = readiness['ready'] == true;
    final missing = List<dynamic>.from(
      readiness['missing'] ?? const [],
    ).map((item) => item.toString()).toList();

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          ready ? 'Ready for warranty submission' : 'Warranty submission blocked',
        ),
        content: ready
            ? Text(
                'All required warranty information is complete.\n\n'
                'Submission email: '
                '${readiness['submission_email'] ?? ''}',
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Complete the following before submitting:',
                  ),
                  const SizedBox(height: 10),
                  ...missing.map(
                    (item) => Padding(
                      padding: const EdgeInsets.only(bottom: 5),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.error_outline,
                            color: Color(0xFFC62828),
                            size: 18,
                          ),
                          const SizedBox(width: 7),
                          Expanded(child: Text(item)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
        actions: [
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: BriskersColors.invoices,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('OK'),
          ),
        ],
      ),
    );

    if (mounted) {
      setState(() => _submissionReadiness = readiness);
    }
  }

  Future<void> _prepareWarrantySubmission() async {
    if (_estimate || _busy) return;

    final detail = await _preparePdf();
    if (detail == null || !mounted) return;
    final readiness=_localWarrantyReadiness(detail);
    if(readiness['ready']!=true) {
      await _showSubmissionRequirements();
      return;
    }
    final email=readiness['submission_email'] as String;
    final bytes = await _buildDocumentPdf(detail);

    if (!mounted) return;
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Warranty submission ready'),
            content: Text(
              'The signed warranty PDF is complete.\n\n'
              'Submit to: $email\n\n'
              'An addressed email draft will open with the signed PDF attached.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: BriskersColors.invoices,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Continue'),
              ),
            ],
          ),
        ) ??
        false;

    if (!confirmed) return;

    final filename = DocumentPdfService.fileName(detail);
    final customerName =
        detail['customer_name']?.toString().trim() ?? '';
    final vehicle =
        detail['vehicle']?.toString().trim() ?? '';
    final claim =
        detail['claim_number']?.toString().trim() ?? '';
    final authorization =
        detail['authorization_number']?.toString().trim() ?? '';

    final subject = [
      customerName,
      if (claim.isNotEmpty) 'Claim #: $claim',
      if (authorization.isNotEmpty) 'Authorization #: $authorization',
    ].where((value) => value.isNotEmpty).join(' - ');

    final body = <String>[
      'Please find the attached signed invoice for warranty processing.',
      '',
      if (customerName.isNotEmpty) 'Customer: $customerName',
      if (vehicle.isNotEmpty) 'Vehicle: $vehicle',
      if (claim.isNotEmpty) 'Claim #: $claim',
      if (authorization.isNotEmpty)
        'Authorization #: $authorization',
      '',
      'Briskers Foreign Auto Repair',
    ].join('\n');

    try {
      await GmailComposeService.composePdf(
        bytes: bytes,
        filename: filename,
        to: email,
        subject: subject,
        body: body,
      );
    } catch (_) {
      await Printing.sharePdf(
        bytes: bytes,
        filename: filename,
      );
    }
  }

  /// Creates a reusable template. A caller from Add Standard Note may
  /// also insert it into the invoice, while Save as Standard Note only saves
  /// the template (keeping the in-progress invoice note untouched).
  Future<Map<String, dynamic>?> _createStandardNote({
    String? initialBody,
    bool addToInvoice = false,
    Map<String, dynamic>? template,
  }) async {
    if (!mounted || _busy || _readOnly || !widget.isOwner) return null;
    _notesFocusNode.unfocus();
    final result = await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => StandardNoteEditorSheet(
        accent: _documentActionColor,
        initialName: template?['name']?.toString() ?? '',
        initialBody: template?['body']?.toString() ?? initialBody ?? '',
        initialColor: standardNoteColorHex(template?['color_hex']),
        initialCategory: template == null ? 'service' : standardNoteCategory(template),
        editing: template != null,
        addToInvoice: addToInvoice,
      ),
    );
    if (!mounted || result == null) return null;
    if (!canSaveStandardNoteText(result['name'] ?? '', result['body'] ?? '')) {
      return null;
    }
    try {
      final offline = BriskersConnectionModeController.instance.forceOffline ||
          _offlineDocumentDraft.isLocalDraftId(widget.documentId);
      // Always save locally first, including Auto mode with an unavailable
      // connection. A failed network request must not discard the editor text.
      final saved = await _standardNotes.saveOffline(widget.businessId,
        templateId: template?['id']?.toString(), original: template,
        name: result['name']!, body: result['body']!,
        colorHex: result['color_hex'] ?? standardNoteDefaultColor,
        categoryKey: result['category_key'] ?? 'service');
      final notes = await _standardNotes.available(widget.businessId, offline: offline);
      final matching = notes.where((note) => note['id'] == saved['id'] ||
          note['_local_id'] == saved['id']);
      final stored = matching.isEmpty ? saved : matching.first;
      if (!mounted) return null;
      if (!addToInvoice || stored['pending_sync'] == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr(stored['pending_sync'] == true
              ? (stored['sync_error'] == null
                  ? 'standardNotePending' : 'standardNoteSyncProblem')
              : 'standardNoteSaved'))),
        );
      }
      return stored;
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${tr('standardNoteSaveError')}: $error')),
        );
      }
      return null;
    }
  }

  Future<void> _applyStandardNoteBody(String body) async {
    if (!mounted || _busy || _readOnly) return;
    final original = _notesController.text;
    final merged = mergeStandardNoteIntoDraft(original, body);
    if (merged.isEmpty) return;

    if (merged == original.trim() && !_notesDirty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('standardNoteAlreadyThere'))),
      );
      return;
    }
    _notesFocusNode.unfocus();
    setState(() {
      _notesController.text = merged;
      _notesDirty = invoiceNoteDraftAction(
        merged,
        _detail?['memo']?.toString(),
      ) != InvoiceNoteDraftAction.none;
    });

    if (_notesDirty) {
      await _saveInlineNotes(preserveText: true);
    }
    if (mounted && _error == null && !_notesDirty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('standardNoteAdded'))),
      );
    }
  }

  Future<void> _addStandardNote() async {
    if (_readOnly || _busy) return;
    await _collapseWorkspaceHeader();
    if (!mounted || _readOnly || _busy) return;

    // Open the picker from the on-device snapshot. Auto-mode server refreshes
    // can take seconds or abort, but must never block the tap itself.
    final localOnly = BriskersConnectionModeController.instance.forceOffline ||
        _offlineDocumentDraft.isLocalDraftId(widget.documentId);
    List<Map<String, dynamic>> templates;
    List<String>? categoryOrder;
    try {
      templates = await _standardNotes.cached(widget.businessId);
      categoryOrder = await _standardNotes.categoryOrder(widget.businessId);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${tr('standardNoteLoadError')}: $error')));
      }
      return;
    }

    if (!mounted) return;

    final selected = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => StandardNotePickerSheet(
        templates: templates,
        categoryOrder: categoryOrder,
        canManage: widget.isOwner,
        onRefresh: localOnly
            ? null
            : () => _standardNotes.available(widget.businessId, offline: false),
        onEdit: (template) async {
          await _createStandardNote(template: template);
          return _standardNotes.cached(widget.businessId);
        },
        onReorder: (ids, categories) async {
          if (!widget.isOwner) return _standardNotes.cached(widget.businessId);
          await _standardNotes.reorderOffline(widget.businessId, ids, categoryOrder: categories);
          return _standardNotes.available(widget.businessId,
            offline: BriskersConnectionModeController.instance.forceOffline ||
                _offlineDocumentDraft.isLocalDraftId(widget.documentId));
        },
      ),
    );

    if (!mounted || selected == null) return;
    if (selected['_create_template'] == true) {
      final created = await _createStandardNote(addToInvoice: true);
      if (created == null) return;
      await _applyStandardNoteBody(created['body']?.toString() ?? '');
      return;
    }
    await _applyStandardNoteBody(selected['body']?.toString() ?? '');
  }

  Future<Map<String, dynamic>?> _editDisclaimerSheet({
    Map<String, dynamic>? initial,
    Map<String, dynamic>? template,
  }) async {
    final title = TextEditingController(
      text: initial?['title']?.toString() ??
          template?['name']?.toString() ??
          '',
    );
    final body = TextEditingController(
      text: initial?['body']?.toString() ??
          template?['body']?.toString() ??
          '',
    );
    var signatureRequired =
        initial?['signature_required'] == true ||
            (initial == null && template?['signature_required'] != false);

    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              16,
              0,
              16,
              MediaQuery.viewInsetsOf(sheetContext).bottom + 18,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  tr('customerDisclaimer'),
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  textCapitalization: TextCapitalization.sentences,
                  inputFormatters: const [FirstLetterCapitalizationFormatter()],
                  controller: title,
                  decoration: InputDecoration(
                    labelText: tr('title'),
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  textCapitalization: TextCapitalization.sentences,
                  inputFormatters: const [FirstLetterCapitalizationFormatter()],
                  controller: body,
                  minLines: 5,
                  maxLines: 10,
                  decoration: InputDecoration(
                    labelText: tr('disclaimerText'),
                    border: const OutlineInputBorder(),
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 4),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  activeColor: BriskersColors.invoices,
                  value: signatureRequired,
                  onChanged: (value) => setSheetState(
                    () => signatureRequired = value == true,
                  ),
                  title: Text(
                    tr('requireCustomerSignature'),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    tr('disclaimerSignedInvoiceHelp'),
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: BriskersColors.invoices,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  onPressed: () {
                    final t = title.text.trim();
                    final b = body.text.trim();
                    if (t.isEmpty || b.isEmpty) return;
                    Navigator.pop(
                      sheetContext,
                      {
                        'title': t,
                        'body': b,
                        'signature_required': signatureRequired,
                      },
                    );
                  },
                  child: Text(tr('saveDisclaimer')),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    title.dispose();
    body.dispose();
    return result;
  }

  Future<void> _addDisclaimer() async {
    await _collapseWorkspaceHeader();
    if (_estimate || _readOnly || _busy) return;

    List<Map<String, dynamic>> templates = const [];
    try {
      templates = await _api.disclaimerTemplates(widget.businessId);
    } catch (_) {
      templates = const [];
    }

    if (!mounted) return;

    final choice = await showModalBottomSheet<Map<String, dynamic>?>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 12),
          children: [
            ListTile(
              title: Text(
                tr('addDisclaimer'),
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                ),
              ),
              subtitle: Text(tr('chooseDisclaimerTemplate')),
            ),
            ListTile(
              leading: const Icon(
                Icons.edit_note_outlined,
                color: BriskersColors.invoices,
              ),
              title: Text(tr('customDisclaimer')),
              onTap: () => Navigator.pop(sheetContext, <String, dynamic>{}),
            ),
            if (templates.isNotEmpty) const Divider(height: 1),
            ...templates.map(
              (template) => ListTile(
                leading: Icon(
                  template['signature_required'] == true
                      ? Icons.draw_outlined
                      : Icons.info_outline,
                  color: BriskersColors.invoices,
                ),
                title: Text(
                  template['name']?.toString() ?? '',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  template['body']?.toString() ?? '',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => Navigator.pop(sheetContext, template),
              ),
            ),
          ],
        ),
      ),
    );

    if (choice == null) return;

    final edited = await _editDisclaimerSheet(
      template: choice.isEmpty ? null : choice,
    );
    if (edited == null) return;

    await _api.saveDocumentDisclaimer(
      widget.businessId,
      widget.documentId,
      templateId: choice['id']?.toString(),
      title: edited['title'].toString(),
      body: edited['body'].toString(),
      signatureRequired: edited['signature_required'] == true,
    );
    await _load();
  }

  Future<void> _editDisclaimer(Map<String, dynamic> disclaimer) async {
    if (_estimate || _readOnly || _busy) return;

    final edited = await _editDisclaimerSheet(initial: disclaimer);
    if (edited == null) return;

    await _api.saveDocumentDisclaimer(
      widget.businessId,
      widget.documentId,
      disclaimerId: disclaimer['id']?.toString(),
      templateId: disclaimer['template_id']?.toString(),
      title: edited['title'].toString(),
      body: edited['body'].toString(),
      signatureRequired: edited['signature_required'] == true,
    );
    await _load();
  }

  Future<void> _deleteDisclaimer(Map<String, dynamic> disclaimer) async {
    if (_estimate || _readOnly || _busy) return;

    final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Remove disclaimer?'),
            content: Text(
              disclaimer['title']?.toString() ??
                  'Remove this disclaimer from the invoice?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Remove'),
              ),
            ],
          ),
        ) ??
        false;

    if (!confirmed) return;

    await _api.deleteDocumentDisclaimer(
      widget.businessId,
      widget.documentId,
      disclaimer['id'].toString(),
    );
    await _load();
  }

  Future<void> _showDisclaimers() async {
    if (_estimate) return;

    final disclaimers = List<dynamic>.from(
      _warrantyDetail['disclaimers'] ?? const [],
    ).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.72,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 8, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr('invoiceDisclaimers'),
                        style: const TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    if (!_readOnly)
                      IconButton(
                        tooltip: tr('addDisclaimer'),
                        onPressed: () {
                          Navigator.pop(sheetContext);
                          _addDisclaimer();
                        },
                        icon: const Icon(
                          Icons.add_circle_outline,
                          color: BriskersColors.invoices,
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: disclaimers.isEmpty
                    ? Center(
                        child: Text(tr('noDisclaimerOnInvoice')),
                      )
                    : ListView.separated(
                        itemCount: disclaimers.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final disclaimer = disclaimers[index];
                          return ListTile(
                            leading: Icon(
                              disclaimer['signature_required'] == true
                                  ? Icons.draw_outlined
                                  : Icons.info_outline,
                              color: disclaimer['signature_required'] == true
                                  ? const Color(0xFFC66A00)
                                  : BriskersColors.invoices,
                            ),
                            title: Text(
                              disclaimer['title']?.toString() ?? '',
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            subtitle: Text(
                              disclaimer['body']?.toString() ?? '',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: _readOnly
                                ? null
                                : () {
                                    Navigator.pop(sheetContext);
                                    _editDisclaimer(disclaimer);
                                  },
                            trailing: _readOnly
                                ? null
                                : IconButton(
                                    tooltip: 'Remove disclaimer',
                                    onPressed: () {
                                      Navigator.pop(sheetContext);
                                      _deleteDisclaimer(disclaimer);
                                    },
                                    icon: const Icon(
                                      Icons.delete_outline,
                                      color: Colors.red,
                                    ),
                                  ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _saveInlineNotes({bool preserveText = false}) async {
    if (_readOnly || _busy || !_notesDirty) return;
    final value = _notesController.text.trim();
    final action = invoiceNoteDraftAction(
      value,
      _detail?['memo']?.toString(),
    );
    if (action == InvoiceNoteDraftAction.none) {
      if (mounted) setState(() => _notesDirty = false);
      return;
    }

    if (action == InvoiceNoteDraftAction.clear) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(tr('clearInvoiceNoteTitle')),
          content: Text(tr('clearInvoiceNoteWarning')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(tr('cancel')),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(tr('clearInvoiceNote')),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }

    final translatedValue = action == InvoiceNoteDraftAction.clear
        ? ''
        : preserveText ? value : await _translateManualNote(value);
    if (translatedValue == null || !mounted) return;

    await _run(
      () => _saveMemoLocalAware(
        translatedValue.isEmpty ? null : translatedValue,
      ),
    );

    if (mounted && _error == null) {
      setState(() {
        _notesDirty = false;
        _notesController.text = translatedValue;
      });
    }
  }

  Widget _notesTab() {
    final disclaimers = List<dynamic>.from(
      _warrantyDetail['disclaimers'] ?? const [],
    ).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();
    final signatureNeeded =
        _warrantyDetail['signature_required'] == true ||
            disclaimers.any((item) => item['signature_required'] == true);
    final signatureCurrent = _signatureStatus['is_current'] == true;
    final signerName = _signatureStatus['signer_name']?.toString() ?? '';
    final signedAt = DateTime.tryParse(
      _signatureStatus['signed_at']?.toString() ?? '',
    );
    final draftAction = invoiceNoteDraftAction(
      _notesController.text,
      _detail?['memo']?.toString(),
    );
    // Invoice mileage is one saved header value, not duplicated in the
    // editable memo. Its PDF value already comes from this same field.
    final savedMileage = _detail?['odometer_in']?.toString().trim() ?? '';
    // Derived from current invoice lines, never written into manual notes.
    final derivedLabor = !_estimate && _detail != null
        ? invoiceLaborWorkSummary(_detail!) : '';

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        key: const PageStorageKey('document-notes'),
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 28),
        children: [
          Text(
            _estimate ? tr('estimateNotes') : tr('invoiceNotes'),
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
          ),
          if (!_estimate && savedMileage.isNotEmpty)
            Card(
              key: const ValueKey('invoice-notes-automatic-mileage'),
              margin: const EdgeInsets.only(top: 10),
              color: const Color(0xFFF7FAFC),
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.speed_outlined),
                title: Text('Miles: ${_quantity(savedMileage)} mi',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: const Text('Automatic from Invoice Details'),
                trailing: _readOnly ? null
                    : const Icon(Icons.chevron_right),
                onTap: _readOnly ? null : _editDocumentHeader,
              ),
            ),
          if (derivedLabor.isNotEmpty) ...[
            const SizedBox(height: 8),
            Card(
              color: const Color(0xFFF2F8FC),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Customer-billed labor reference',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 6),
                    Text(derivedLabor),
                    const SizedBox(height: 5),
                    const Text(
                      'Billing reference only; task completion is separate. '
                      'Manual notes remain separate.',
                      style: TextStyle(fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          TextField(
            inputFormatters: const [FirstLetterCapitalizationFormatter()],
            controller: _notesController,
            focusNode: _notesFocusNode,
            readOnly: _readOnly,
            minLines: 3,
            maxLines: null,
            keyboardType: TextInputType.multiline,
            textCapitalization: TextCapitalization.sentences,
            onChanged: (_) => setState(() {
              _notesDirty = invoiceNoteDraftAction(
                _notesController.text,
                _detail?['memo']?.toString(),
              ) != InvoiceNoteDraftAction.none;
            }),
            decoration: InputDecoration(
              hintText: _estimate
                  ? tr('noEstimateNotes')
                  : tr('noInvoiceNotes'),
              alignLabelWithHint: true,
              filled: true,
              fillColor: const Color(0xFFF8FAFA),
              contentPadding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: Color(0xFFD8E0DE)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: Color(0xFFD8E0DE)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(
                  color: _estimate
                      ? BriskersColors.estimates
                      : BriskersColors.invoices,
                  width: 2,
                ),
              ),
            ),
          ),
          if (!_readOnly &&
              draftAction != InvoiceNoteDraftAction.none) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                key: const ValueKey('invoice-note-save-or-clear'),
                style: FilledButton.styleFrom(
                  backgroundColor: draftAction == InvoiceNoteDraftAction.clear
                      ? Theme.of(context).colorScheme.error
                      : _documentActionColor,
                  foregroundColor: Colors.white,
                ),
                onPressed: _busy ? null : _saveInlineNotes,
                icon: Icon(draftAction == InvoiceNoteDraftAction.clear
                    ? Icons.delete_outline
                    : Icons.check),
                label: Text(draftAction == InvoiceNoteDraftAction.clear
                    ? tr('clearInvoiceNote')
                    : tr('saveNotes')),
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (!_readOnly && widget.isOwner &&
              _notesController.text.trim().isNotEmpty)
            OutlinedButton.icon(
              key: const ValueKey('invoice-save-as-standard-note'),
              style: OutlinedButton.styleFrom(
                foregroundColor: _documentActionColor,
                side: BorderSide(color: _documentActionColor),
                alignment: Alignment.centerLeft,
              ),
              onPressed: _busy ? null : () => _createStandardNote(
                initialBody: _notesController.text,
              ),
              icon: const Icon(Icons.bookmark_add_outlined),
              label: Text(tr('standardNoteSaveAs')),
            ),
          if (!_readOnly)
            OutlinedButton.icon(
              onPressed: _busy ? null : _addStandardNote,
              icon: const Icon(Icons.playlist_add_outlined),
              label: Text(tr('addStandardNote')),
              style: OutlinedButton.styleFrom(
                foregroundColor: _estimate
                    ? BriskersColors.estimates
                    : BriskersColors.invoices,
                alignment: Alignment.centerLeft,
              ),
            ),
          if (!_estimate) ...[
            const SizedBox(height: 10),
            Card(
              margin: EdgeInsets.zero,
              color: const Color(0xFFF7F8FA),
              child: ListTile(
                leading: Icon(
                  disclaimers.isEmpty
                      ? Icons.info_outline
                      : signatureNeeded
                          ? Icons.draw_outlined
                          : Icons.description_outlined,
                  color: signatureNeeded
                      ? const Color(0xFFC66A00)
                      : BriskersColors.invoices,
                ),
                title: Text(
                  tr('disclaimer'),
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                subtitle: Text(
                  disclaimers.isEmpty
                      ? tr('none')
                      : disclaimers.length == 1
                          ? disclaimers.first['title']?.toString() ?? '1 disclaimer'
                          : '${disclaimers.length} disclaimers',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: _showDisclaimers,
              ),
            ),
            if (_canManageInvoiceExpenses) ...[
              const SizedBox(height: 8),
              Card(
                margin: EdgeInsets.zero,
                color: signatureCurrent
                    ? const Color(0xFFEAF8EE)
                    : const Color(0xFFFFF7E8),
                child: ListTile(
                  leading: Icon(
                    signatureCurrent
                        ? Icons.check_circle_outline
                        : Icons.draw_outlined,
                    color: signatureCurrent
                        ? BriskersColors.invoices
                        : const Color(0xFFC66A00),
                  ),
                  title: Text(
                    signatureCurrent
                        ? tr('customerSignatureComplete')
                        : signatureNeeded ? tr('customerSignatureRequired') : 'Customer signature',
                    style: TextStyle(
                      color: signatureCurrent
                          ? BriskersColors.invoices
                          : const Color(0xFF8A4B00),
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  subtitle: Text(
                    signatureCurrent
                        ? <String>[
                            if (signerName.isNotEmpty) signerName,
                            if (signedAt != null)
                              DateFormat('MMM d, yyyy h:mm a')
                                  .format(signedAt.toLocal()),
                          ].join(' • ')
                        : 'Have the customer review and sign this invoice on the screen.',
                  ),
                  trailing: TextButton(
                    onPressed: _busy ? null : _captureCustomerSignature,
                    child: Text(signatureCurrent ? tr('resign') : tr('sign')),
                  ),
                ),
              ),
            ],
          ],
          const SizedBox(height: 10),
          Text(
            tr('notesPdfHelp'),
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottomAction({
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
  }) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                color: onTap == null
                    ? Theme.of(context).disabledColor
                    : _accent,
                size: 29,
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: TextStyle(
                  color: onTap == null
                      ? Theme.of(context).disabledColor
                      : _accent,
                  fontWeight: FontWeight.w700,
                  fontSize: 12.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _assignJobNumber() async {
    if (!widget.isOwner || _estimate || _busy || _detail == null) return;
    final jobId = _detail!['job_id']?.toString() ?? '';
    if (jobId.isEmpty) return;
    final controller = TextEditingController(
        text: _detail!['job_number']?.toString() ?? '');
    final entered = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit job number'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Job number',
            hintText: 'J-34',
            helperText: 'Changes only this job’s number. Keep Force Offline enabled.',
            helperMaxLines: 3,
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: const Text('Save')),
        ],
      ),
    );
    // Wait for the closing dialog to stop using its controller.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    controller.dispose();
    if (entered == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final number = LocalJobNumberService.parse(entered);
      final grant = await DeviceOwnerAuthorization.instance.authority
          .authorizeLocal(widget.businessId);
      if (!mounted) return;
      await LocalJobNumberService(localDatabase).assign(
          widget.businessId, widget.documentId, jobId, number, grant);
      if (!mounted) return;
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Job number saved as J-$number.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _assignInvoiceNumber() async {
    if(!widget.isOwner || _estimate || _busy) return;
    final controller=TextEditingController(text:_detail?['document_number']?.toString() ?? '');
    final entered=await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Invoice number'),
      content:TextField(controller:controller,keyboardType:TextInputType.number,
        decoration:const InputDecoration(labelText:'Number',helperText:'A number already in use cannot be assigned.')),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Cancel')),
        FilledButton(onPressed:()=>Navigator.pop(ctx,controller.text.trim()),child:const Text('Save'))]));
    controller.dispose();
    if(entered==null || !mounted) return;
    try {
      final number=int.tryParse(entered);
      if(number==null) throw StateError('Enter a whole invoice number.');
      final grant=await DeviceOwnerAuthorization.instance.authority.authorizeLocal(widget.businessId);
      await LocalInvoiceNumberService(localDatabase).assign(widget.businessId,widget.documentId,number,grant);
      if(mounted) await _load();
    } catch(error) {
      if(mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(error.toString())));
    }
  }

  Future<void> _showDocumentHeaderActions() async {
    final presentation = DocumentPresentation(_detail ?? const {});
    final canAddPayment = !_estimate && !_canUndoAuditedConversion &&
        presentation.statusCode == 'open' &&
        (presentation.balanceDueCents ?? 0) > 0;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: ListTileTheme(
          data: ListTileThemeData(
            minTileHeight: 48,
            minVerticalPadding: 4,
            minLeadingWidth: 22,
            horizontalTitleGap: 10,
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
            iconColor: _documentActionColor,
            titleTextStyle: Theme.of(sheetContext).textTheme.bodyMedium?.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.isOwner && !_estimate)
                  ListTile(
                    leading: const Icon(Icons.numbers),
                    title: const Text('Assign invoice number'),
                    onTap: () => Navigator.pop(sheetContext, 'number'),
                  ),
                if (widget.isOwner && !_estimate &&
                    (_detail?['job_id']?.toString().isNotEmpty ?? false))
                  ListTile(
                    leading: const Icon(Icons.numbers, color: BriskersColors.jobs),
                    title: const Text('Edit job number'),
                    onTap: () => Navigator.pop(sheetContext, 'job_number'),
                  ),
                _DocumentActionSectionLabel('Edit and copy', _documentActionColor),
                if (_canReviseIssuedEstimate)
                  ListTile(
                    leading: const Icon(Icons.edit_outlined),
                    title: const Text('Revise issued estimate'),
                    subtitle: const Text('Keep the existing estimate number'),
                    onTap: () => Navigator.pop(sheetContext, 'revise_estimate'),
                  )
                else if (_estimate && _readOnly)
                  ListTile(
                    leading: const Icon(Icons.lock_outline),
                    title: const Text('Estimate editing is locked'),
                    subtitle: Text(_converted
                        ? 'This estimate was converted to an invoice.'
                        : _editLockUnverified
                            ? tr('documentLockNeedsRefresh')
                            : 'This estimate is saved as read-only.'),
                  ),
                if (!_readOnly)
                  ListTile(
                    leading: const Icon(Icons.edit_outlined),
                    title: Text(
                      _estimate ? tr('editEstimate') : tr('editInvoice'),
                    ),
                    onTap: () => Navigator.pop(sheetContext, 'edit'),
                  ),
                if (_canForceReopen)
                  ListTile(
                    leading: const Icon(Icons.lock_open_outlined),
                    title: Text(tr('forceReopenInvoice')),
                    onTap: () => Navigator.pop(sheetContext, 'force_reopen'),
                  ),
                ListTile(
                  leading: const Icon(Icons.copy_outlined),
                  title: Text(_estimate ? 'Copy Estimate' : tr('copyInvoice')),
                  onTap: () => Navigator.pop(sheetContext, 'copy'),
                ),
                if (canAddPayment) ...[
                  const Divider(height: 1),
                  const _DocumentActionSectionLabel('Payment', BriskersColors.invoices),
                  ListTile(
                    leading: const Icon(Icons.credit_card_outlined),
                    title: Text(tr('addPayment')),
                    onTap: () => Navigator.pop(sheetContext, 'payment'),
                  ),
                ],
                if (!_estimate) ...[
                  const Divider(height: 1),
                  const _DocumentActionSectionLabel('Repair', BriskersColors.jobs),
                  if (OwnerPayrollScreen.enabled && widget.isOwner &&
                      _detail?['job_id'] is String)
                    ListTile(
                      leading: const Icon(Icons.assignment_outlined, color: BriskersColors.jobs),
                      title: const Text('Job labor tasks'),
                      onTap: () => Navigator.pop(sheetContext, 'labor_tasks'),
                    ),
                  ListTile(
                    leading: const Icon(Icons.car_repair_outlined, color: BriskersColors.vehicles),
                    title: Text(tr('vehicleFindings')),
                    onTap: () => Navigator.pop(sheetContext, 'findings'),
                  ),
                ],
                if (!_estimate && _canManageInvoiceExpenses) ...[
                  const Divider(height: 1),
                  const _DocumentActionSectionLabel('Expenses', BriskersColors.expenses),
                ],
                if (!_estimate && _canManageInvoiceExpenses)
                  ListTile(
                    leading: const Icon(Icons.payments_outlined, color: BriskersColors.expenses),
                    title: Text(tr('viewExpenses')),
                    onTap: () => Navigator.pop(sheetContext, 'expenses'),
                  ),
                if (!_estimate && _canManageInvoiceExpenses)
                  ListTile(
                    leading: const Icon(Icons.add_card_outlined, color: BriskersColors.expenses),
                    title: Text(tr('addExpense')),
                    onTap: () => Navigator.pop(sheetContext, 'add_expense'),
                  ),
                if (_estimate && !_converted) ...[
                  ListTile(
                    leading: const Icon(
                      Icons.receipt_long_outlined,
                      color: BriskersColors.invoices,
                    ),
                    title: const Text('Convert to New Invoice'),
                    onTap: () => Navigator.pop(sheetContext, 'convert_new'),
                  ),
                  ListTile(
                    leading: const Icon(
                      Icons.post_add_outlined,
                      color: BriskersColors.invoices,
                    ),
                    title: const Text('Add to Existing Invoice'),
                    onTap: () => Navigator.pop(sheetContext, 'add_to_invoice'),
                  ),
                ],
                if (!_estimate) ...[
                  const Divider(height: 1),
                  _DocumentActionSectionLabel('Output', _documentActionColor),
                  ListTile(
                    leading: const Icon(Icons.visibility_outlined),
                    title: Text(tr('preview')),
                    onTap: () => Navigator.pop(sheetContext, 'preview'),
                  ),
                  ListTile(
                    leading: const Icon(Icons.outbox_outlined),
                    title: Text(tr('send')),
                    onTap: () => Navigator.pop(sheetContext, 'send'),
                  ),
                ],
                if (_canUndoAuditedConversion)
                  ListTile(
                    leading: const Icon(Icons.undo),
                    title: const Text('Undo offline conversion'),
                    onTap: () => Navigator.pop(sheetContext, 'undo_audited_conversion'),
                  )
                else if (widget.isOwner && (!_estimate || !_converted)) ...[
                  const Divider(height: 1),
                  const _DocumentActionSectionLabel('Delete', BriskersColors.destructive),
                  ListTile(
                    leading: const Icon(
                      Icons.delete_outline,
                      color: BriskersColors.destructive,
                    ),
                    title: Text(
                      _estimate ? tr('deleteEstimate') : tr('deleteInvoice'),
                      style: const TextStyle(
                        color: BriskersColors.destructive,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    onTap: () => Navigator.pop(sheetContext, 'delete'),
                  ),
                ],
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );

    if (!mounted || action == null) return;
    switch (action) {
      case 'job_number':
        await _assignJobNumber();
        break;
      case 'number':
        await _assignInvoiceNumber();
        break;
      case 'convert':
        await _convertEstimate();
      case 'convert_new':
        await _convertEstimateToNewInvoice();
      case 'add_to_invoice':
        await _addEstimateToExistingInvoice();
      case 'edit':
        await _editDocumentHeader();
      case 'revise_estimate':
        await _reviseIssuedEstimate();
      case 'copy':
        await _copyDocument();
      case 'labor_tasks':
        final detail = _detail;
        final job = detail?['job_id'];
        if (!OwnerPayrollScreen.enabled || !widget.isOwner || _estimate ||
            job is! String || job.isEmpty) {
          return;
        }
        await Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => OwnerPayrollScreen(
              sharedBottomNavigationBar: widget.sharedBottomNavigationBar,
              businessId: widget.businessId,
              jobId: job,
            ),
          ),
        );
      case 'findings':
        await _showInvoiceFindings();
      case 'expenses':
        await _showInvoiceExpenses();
      case 'add_expense':
        await _addInvoiceExpense();
      case 'force_reopen':
        await _ownerForceReopen();
        break;
      case 'payment':
        await _enterPayment();
        break;
      case 'preview':
        await _previewPdf();
        break;
      case 'send':
        await _showSendMenu();
        break;
      case 'undo_audited_conversion':
        await _undoAuditedConversion();
        break;
      case 'delete':
        if (_estimate) {
          await _deleteEstimate();
        } else {
          await _deleteOrVoidInvoice();
        }
    }
  }

  void _blockRetiredDocument() {
    _loadGeneration++;
    if (!mounted) return;
    setState(() {
      _detail = null;
      _identifixMeta = const {};
      _warrantyDetail = const {};
      _signatureStatus = const {};
      _submissionReadiness = const {};
      _openFindings = const [];
      _loading = false;
      _busy = true;
      _initialActionHandled = true;
      _error =
          'Document deletion is pending or accepted. Saved work is preserved.';
    });
  }

  @override
  Widget build(BuildContext context) => StaleKeyboardInsetGuard(
    child: JobQuarantineViewGuard(
    businessId: widget.businessId,
    jobId: '',
    documentId: widget.documentId,
    onBlocked: _blockRetiredDocument,
    onRestored: () {
      if (mounted) setState(() => _busy = false);
      unawaited(_load());
    },
    child: _buildDocumentContent(context),
    ),
  );

  Widget _buildDocumentContent(BuildContext context) {
    final saved = _detail;
    if (saved != null) {
      final number = _estimate
          ? LocalEstimateNumber.existing(saved['document_number'])
          : saved['document_number']?.toString();
      final label = [
        if (number != null && number.isNotEmpty) '#$number',
        saved['customer_name']?.toString() ?? '',
      ].where((value) => value.isNotEmpty).join(' · ');
      recordRecentView(widget.businessId, (
        kind: _estimate ? RecentRecordKind.estimate : RecentRecordKind.invoice,
        id: widget.documentId, label: label,
      ));
    }
    if (_loading) {
      return Scaffold(
        appBar: AppBar(
          backgroundColor: _accent,
          foregroundColor: Colors.white,
          title: const Text('Document'),
        ),
        body: widget.initialDocumentSummary == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(child: ListTile(
                  leading: Icon(_estimate
                      ? Icons.description_outlined : Icons.receipt_long_outlined),
                  title: Text([
                    _estimate ? 'Estimate' : 'Invoice',
                    (widget.initialDocumentSummary!['document_number'] ??
                        widget.initialDocumentSummary!['number'])
                        ?.toString() ?? '',
                  ].where((s) => s.isNotEmpty).join(' #'),
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text([
                    widget.initialDocumentSummary!['customer_name']
                        ?.toString() ?? '',
                    widget.initialDocumentSummary!['vehicle']
                        ?.toString() ?? '',
                  ].where((s) => s.isNotEmpty).join(' • ')),
                )),
                const ListTile(
                  leading: SizedBox(width: 18, height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2)),
                  title: Text('Opening saved document details…'),
                ),
              ],
            ),
      );
    }

    if (_detail == null) {
      return Scaffold(
        appBar: AppBar(
          backgroundColor: _accent,
          foregroundColor: Colors.white,
          title: const Text('Document'),
        ),
        body: Center(child: Text(_error ?? 'Document not found.')),
      );
    }

    final lines = List<dynamic>.from(_detail!['lines'] ?? const [])
        .map((raw) => Map<String, dynamic>.from(raw as Map))
        .toList();
    final number = _detail!['document_number']?.toString().trim() ?? '';
    final finalizedPaid = _number(_detail!['paid_amount']);
    final pendingPaid = _number(_detail!['pending_payment']);
    final total = _number(_detail!['total_amount']);
    final shownPaid = finalizedPaid + pendingPaid;
    final balance = total - shownPaid;
    final statusCode = _estimate
        ? null
        : _invoiceStatusCode(
            total: total,
            finalizedPaid: finalizedPaid,
            pendingPaid: pendingPaid,
          );
    final statusLabel = _statusLabel(
            total: total,
            finalizedPaid: finalizedPaid,
            pendingPaid: pendingPaid,
          );
    final tabCount = _estimate ? 2 : 4;

    return DefaultTabController(
      length: tabCount,
      initialIndex: _estimate ? 0 : switch (widget.initialTab) {
        'payment' => 1,
        'expenses' => 3,
        _ => 0,
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        appBar: DocumentIdentityAppBar(
          label: _estimate ? tr('estimate') : tr('invoice'),
          number: number,
          accent: _accent,
          onLongPress: _showDocumentHeaderActions,
          statusRowHeight: MediaQuery.textScalerOf(context).scale(30) + 28,
          status: _statusPill(statusLabel,
              code: statusCode),
          actions: [
            if (!_estimate && _canManageInvoiceExpenses)
              IconButton(
                tooltip: 'Add linked expense',
                onPressed: _busy ? null : _addInvoiceExpense,
                icon: const Icon(Icons.add_card_outlined),
              ),
            if (_canForceReopen)
              IconButton(
                tooltip: tr('forceReopenInvoice'),
                onPressed: _busy ? null : _ownerForceReopen,
                icon: const Icon(Icons.lock_open_outlined),
              ),
            if (!_readOnly || widget.isOwner)
              IconButton(
                tooltip: _estimate ? 'Estimate actions' : tr('invoiceActions'),
                onPressed: _busy ? null : _showDocumentHeaderActions,
                icon: Icon(
                  !_estimate || _readOnly ? Icons.more_vert : Icons.edit_outlined,
                ),
              ),
          ],
        ),
        body: NestedScrollView(
          controller: _workspaceHeaderController,
          headerSliverBuilder: (context, innerBoxIsScrolled) => [
            SliverToBoxAdapter(
              child: Container(
                key: _workspaceHeaderKey,
                child: Column(
                  children: [
                  _customerHeader(),
                  if (_canUndoAuditedConversion)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: FilledButton.icon(
                        onPressed: _busy ? null : _undoAuditedConversion,
                        icon: const Icon(Icons.undo),
                        label: const Text('Undo offline conversion'),
                      ),
                    ),
                  if (_estimate && _detail?['sync_state'] == 'conflict')
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surface,
                          border: const Border(
                            left: BorderSide(
                              color: BriskersColors.estimates,
                              width: 4,
                            ),
                          ),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(Icons.warning_amber_outlined,
                                color: BriskersColors.estimates),
                            const SizedBox(width: 8),
                            Expanded(child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('Estimate sync needs Owner review',
                                    style: TextStyle(fontWeight: FontWeight.w700)),
                                const SizedBox(height: 4),
                                const Text(
                                  'Saved on this phone. Automatic sync is blocked; '
                                  'a numbered copy may already exist on the server. '
                                  'Review before retrying or deleting.'),
                                if ((_detail?['_offline_estimate_sync_error']
                                        ?.toString().isNotEmpty ?? false))
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text(
                                      _detail!['_offline_estimate_sync_error'].toString(),
                                      maxLines: 3,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context).textTheme.bodySmall,
                                    ),
                                  ),
                              ],
                            )),
                          ],
                        ),
                      ),
                    ),
                  if (_estimate && number.isEmpty)
                    ListTile(
                      title: const Text('Estimate number needs correction'),
                      trailing: widget.isOwner
                          ? TextButton(onPressed: _busy ? null : _confirmEstimateNumberCorrection,
                              child: const Text('Correct number')) : null,
                    ),
                  if (_editLockUnverified)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Text(
                        tr('documentLockNeedsRefresh'),
                        style: const TextStyle(
                          color: Color(0xFF8A5200),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  if (!_estimate && _detail?['legacy_editable'] == true)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(tr('importedInvoiceOpenHelp')),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: _busy ? null : _enableImportedInvoiceEditing,
                            icon: const Icon(Icons.edit_outlined),
                            label: Text(tr('enableImportedInvoiceEdit')),
                          ),
                        ],
                      ),
                    )
                  else if (_detail?['legacy_read_only'] == true)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Text(
                        _estimate
                            ? _canReviseIssuedEstimate
                                ? 'Use Revise issued estimate to edit this estimate under its existing number.'
                                : 'This estimate is saved as read-only.'
                            : tr('importedInvoiceLockedHelp'),
                        style: const TextStyle(
                          color: Color(0xFF8A5200),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  if (!_estimate)
                    InvoiceWarrantyPanel(
                      mainMechanic: widget.isOwner && OwnerPayrollScreen.enabled &&
                          (_detail?['job_id']?.toString().isNotEmpty ?? false)
                        ? JobTasksAccess(
                            business:widget.businessId,job: _detail!['job_id'].toString(),
                            invoice:widget.documentId,selectorOnly: true,revision:_loadGeneration,
                            onChanged:()=>unawaited(_load())) : null,
                      laborSummary: OwnerPayrollScreen.enabled
                        ? InvoiceLaborSummary(business:widget.businessId,invoice:widget.documentId,revision:_loadGeneration) : null,
                      businessId: widget.businessId,
                      documentId: widget.documentId,
                      expectedVersion: _version,
                      invoiceTotal: total,
                      detail: _warrantyDetail,
                      payments: List<dynamic>.from(_detail?['payments'] ?? const [])
                        .whereType<Map>().map((raw) => Map<String, dynamic>.from(raw)).toList(),
                      readOnly: _readOnly,
                      paymentProcessed: _warrantyPaymentProcessed(),
                      paymentPendingLabel: _warrantyPaymentProcessed(pendingOnly: true)
                          ? (_warrantyPaymentProcessed(localOnly: true)
                              ? 'Pending sync' : 'Not finalized')
                          : null,
                      onChanged: _load,
                      onLocalWarrantyChanged:
                          _offlineDocumentDraft.isLocalDraftId(widget.documentId)
                            ? (warranty) => _offlineDocumentDraft
                                .savePendingInvoiceWarranty(
                                  widget.businessId, widget.documentId, warranty)
                                .then((_) => _load())
                            : BriskersConnectionModeController.instance.forceOffline
                                ? (warranty) => _offlineDocumentEdit
                                    .saveWarranty(widget.businessId,
                                        widget.documentId, warranty)
                                    .then((_) => _load())
                                : null,
                    ),
                  _openFindingsBanner(),
                  if (_estimate && _converted) _convertedInvoiceBanner(),
                  ],
                ),
              ),
            ),
            SliverPersistentHeader(
              pinned: true,
              delegate: _DocumentTabsHeaderDelegate(
                accent: _accent,
                isEstimate: _estimate,
                onTap: (_) {
                  if (_error != null) setState(() => _error = null);
                  _collapseWorkspaceHeader();
                },
              ),
            ),
          ],
          body: TabBarView(
            children: [
              _itemsTab(
                lines,
                shownPaid: shownPaid,
                balance: balance,
              ),
              if (!_estimate)
                _paymentTab(
                  total: total,
                  finalizedPaid: finalizedPaid,
                  pendingPaid: pendingPaid,
                  balance: balance,
                ),
              _notesTab(),
              if (!_estimate) _invoiceExpensesTab(),
            ],
          ),
        ),
        // Reserve the system inset even when the shared dock is hidden or
        // absent. SafeArea passes the consumed inset to the nested dock.
        bottomNavigationBar: SafeArea(
          top: false,
          maintainBottomViewPadding: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                decoration: const BoxDecoration(
                  color: Colors.white,
                  border: Border(
                    top: BorderSide(color: Color(0xFFDDE4E6)),
                  ),
                ),
                child: Row(
                  children: [
                    _bottomAction(
                      icon: Icons.add_circle,
                      label: tr('addItem'),
                      onTap: _readOnly || _busy
                          ? null
                          : _openAddItemChoices,
                    ),
                    Container(
                      width: 1,
                      height: 48,
                      color: const Color(0xFFDDE4E6),
                    ),
                    _bottomAction(
                      icon: Icons.visibility_outlined,
                      label: tr('preview'),
                      onTap: _busy ? null : _previewPdf,
                    ),
                    Container(
                      width: 1,
                      height: 48,
                      color: const Color(0xFFDDE4E6),
                    ),
                    _bottomAction(
                      icon: Icons.outbox_outlined,
                      label: tr('send'),
                      onTap: _busy ? null : _showSendMenu,
                    ),
                  ],
                ),
              ),
              if (widget.sharedBottomNavigationBar != null)
                widget.sharedBottomNavigationBar!,
            ],
          ),
        ),
      ),
    );
  }
}

class _DocumentTabsHeaderDelegate
    extends SliverPersistentHeaderDelegate {
  _DocumentTabsHeaderDelegate({
    required this.accent,
    required this.isEstimate,
    required this.onTap,
  });

  final Color accent;
  final bool isEstimate;
  final ValueChanged<int> onTap;

  @override
  double get minExtent => 52;

  @override
  double get maxExtent => 52;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return Material(
      elevation: overlapsContent ? 1 : 0,
      color: Colors.white,
      child: Container(
        height: maxExtent,
        decoration: const BoxDecoration(
          border: Border(
            top: BorderSide(color: Color(0xFFE4E9EB)),
            bottom: BorderSide(color: Color(0xFFE4E9EB)),
          ),
        ),
        child: TabBar(
          onTap: onTap,
          isScrollable: false,
          labelPadding: EdgeInsets.zero,
          indicatorColor: accent,
          indicatorWeight: 3,
          labelColor: accent,
          unselectedLabelColor: const Color(0xFF26354D),
          labelStyle: const TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w800,
          ),
          tabs: [
            DocumentTabLabel(
              label: tr('itemsTab'),
              alignment: isEstimate ? Alignment.center : Alignment.centerLeft),
            if (!isEstimate)
              DocumentTabLabel(label: tr('paymentTab')),
            DocumentTabLabel(
              label: tr('notesTab'),
              alignment: Alignment.center),
            if (!isEstimate)
              const DocumentTabLabel(
                label: 'Expenses', alignment: Alignment.centerRight),
          ],
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _DocumentTabsHeaderDelegate oldDelegate) {
    return oldDelegate.accent != accent ||
        oldDelegate.isEstimate != isEstimate;
  }
}

class _PriceVerificationChip extends StatelessWidget {
  const _PriceVerificationChip({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    late final String label;
    late final IconData icon;
    late final Color color;

    switch (status) {
      case 'verified':
        label = 'Verified';
        icon = Icons.check_circle_outline;
        color = const Color(0xFF169B62);
        break;
      case 'updated':
        label = 'Updated';
        icon = Icons.sync_alt;
        color = const Color(0xFFE58A00);
        break;
      case 'needs_review':
        label = 'Needs review';
        icon = Icons.warning_amber_outlined;
        color = const Color(0xFFC62828);
        break;
      case 'not_found':
        label = 'Price not found';
        icon = Icons.search_off_outlined;
        color = const Color(0xFFC62828);
        break;
      case 'manual':
        label = 'Manual price';
        icon = Icons.edit_outlined;
        color = const Color(0xFF607D8B);
        break;
      case 'pending':
        label = 'Checking';
        icon = Icons.hourglass_top_outlined;
        color = BriskersColors.estimates;
        break;
      default:
        label = status;
        icon = Icons.info_outline;
        color = const Color(0xFF607D8B);
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 3),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

class _AmountRow extends StatelessWidget {
  const _AmountRow({
    required this.label,
    required this.value,
    this.bold = false,
    this.valueColor,
    this.labelAction,
  });

  final String label;
  final String value;
  final bool bold;
  final Color? valueColor;
  /// Optional control beside the label, never beside the monetary column.
  final Widget? labelAction;

  @override
  Widget build(BuildContext context) {
    final labelStyle = TextStyle(
      fontWeight: bold ? FontWeight.w800 : FontWeight.w400,
      fontSize: bold ? 18 : 15,
      color: const Color(0xFF182239),
    );
    final valueStyle = TextStyle(
      fontWeight: bold ? FontWeight.w800 : FontWeight.w400,
      fontSize: bold ? 19 : 15,
      color: valueColor ?? const Color(0xFF182239),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
      child: Row(
        children: [
          Expanded(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: Text(label, style: labelStyle, maxLines: 1,
                    overflow: TextOverflow.ellipsis)),
                ?labelAction,
              ],
            ),
          ),
          Text(value, style: valueStyle),
        ],
      ),
    );
  }
}

class _CustomLineDialog extends StatefulWidget {
  const _CustomLineDialog({
    required this.defaultTaxRate,
    required this.accent,
  });

  final num defaultTaxRate;
  final Color accent;

  @override
  State<_CustomLineDialog> createState() => _CustomLineDialogState();
}

class _CustomLineDialogState extends State<_CustomLineDialog> {
  final _name = TextEditingController();
  final _description = TextEditingController();
  final _quantity = TextEditingController(text: '1');
  final _price = TextEditingController(text: '0');
  late final TextEditingController _taxPercent;
  String _lineKind = 'item';
  String? _error;
  bool _quantityCleared = false;
  bool _priceCleared = false;

  @override
  void initState() {
    super.initState();
    var percent = (widget.defaultTaxRate * 100).toStringAsFixed(3);
    while (percent.contains('.') && percent.endsWith('0')) {
      percent = percent.substring(0, percent.length - 1);
    }
    if (percent.endsWith('.')) {
      percent = percent.substring(0, percent.length - 1);
    }
    _taxPercent = TextEditingController(text: percent);
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _quantity.dispose();
    _price.dispose();
    _taxPercent.dispose();
    super.dispose();
  }

  void _save() {
    final quantity = num.tryParse(_quantity.text.trim());
    final price = num.tryParse(_price.text.trim());
    final taxPercent = num.tryParse(_taxPercent.text.trim());
    if (_name.text.trim().isEmpty ||
        quantity == null ||
        price == null ||
        taxPercent == null ||
        quantity <= 0 ||
        price < 0 ||
        taxPercent < 0 ||
        taxPercent > 100) {
      setState(() => _error = 'Enter a valid name, quantity, price and tax.');
      return;
    }
    Navigator.pop(
      context,
      <String, dynamic>{
        'name': _name.text.trim(),
        'description': _description.text.trim().isEmpty
            ? null
            : _description.text.trim(),
        'quantity': _lineKind == 'discount' ? -quantity.abs() : quantity,
        'unit_price': price,
        'tax_rate': taxPercent / 100,
        'line_kind': _lineKind,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr('addCustomLine')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              textCapitalization: TextCapitalization.sentences,
              inputFormatters: const [FirstLetterCapitalizationFormatter()],
              controller: _name,
              autofocus: true,
              decoration: InputDecoration(
                labelText: tr('item'),
                helperText: BriskersLanguageController.instance.isSpanish
                    ? tr('translateEnglishNotice')
                    : null,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              textCapitalization: TextCapitalization.sentences,
              inputFormatters: const [FirstLetterCapitalizationFormatter()],
              controller: _description,
              decoration: InputDecoration(
                labelText: tr('description'),
              ),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _lineKind,
              decoration: InputDecoration(labelText: tr('type')),
              items: [
                DropdownMenuItem(
                  value: 'item',
                  child: Text(tr('partItem')),
                ),
                DropdownMenuItem(
                  value: 'labor',
                  child: Text(tr('labor')),
                ),
                DropdownMenuItem(
                  value: 'supply',
                  child: Text(tr('shopSupply')),
                ),
                DropdownMenuItem(
                  value: 'other',
                  child: Text(tr('other')),
                ),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _lineKind = value);
              },
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _quantity,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              onTap: () {
                if (_quantityCleared) return;
                _quantity.clear();
                _quantityCleared = true;
              },
              decoration: InputDecoration(labelText: tr('quantity')),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _price,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              onTap: () {
                if (_priceCleared) return;
                _price.clear();
                _priceCleared = true;
              },
              decoration: InputDecoration(
                labelText: tr('price'),
                prefixText: '\$ ',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _taxPercent,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: tr('tax'),
                suffixText: '%',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('cancel')),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: widget.accent,
            foregroundColor: Colors.white,
          ),
          onPressed: _save,
          child: Text(tr('add')),
        ),
      ],
    );
  }
}

class _EditLineDialog extends StatefulWidget {
  const _EditLineDialog({
    required this.line,
    required this.accent,
    this.title = 'Edit item',
    this.saveLabel = 'Save',
    this.lockCatalogFields = false,
    this.selectCatalogItem,
    this.addingCatalogItem = false,
    this.lockLineKind = false,
    this.clearNumericOnFirstTap = false,
  });

  final Map<String, dynamic> line;
  final Color accent;
  final String title;
  final String saveLabel;
  final bool lockCatalogFields;
  final Future<Map<String, dynamic>?> Function()? selectCatalogItem;
  final bool addingCatalogItem;
  final bool lockLineKind;
  final bool clearNumericOnFirstTap;

  @override
  State<_EditLineDialog> createState() => _EditLineDialogState();
}

class _EditLineDialogState extends State<_EditLineDialog> {
  late final TextEditingController _name;
  late final TextEditingController _description;
  late final TextEditingController _quantity;
  late final TextEditingController _price;
  late final TextEditingController _taxPercent;
  late String _catalogDescription;
  late String _lineKind;
  String? _replacementItemId;
  String? _replacementPricingUnit;
  String? _error;
  bool _choosingCatalogItem = false;

  bool get _catalogLocked => widget.lockCatalogFields || _replacementItemId != null;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(
      text: widget.line['name']?.toString() ?? '',
    );
    _lineKind = widget.line['line_kind']?.toString() ?? 'item';
    _catalogDescription = widget.line['description']?.toString() ?? '';
    _description = TextEditingController(text: _catalogDescription);
    final initialQuantity =
        num.tryParse(widget.line['quantity']?.toString() ?? '') ?? 1;
    _quantity = TextEditingController(
      text: initialQuantity.abs().toString(),
    );
    _price = TextEditingController(
      text: widget.line['unit_price']?.toString() ?? '0',
    );
    final rate = num.tryParse(widget.line['tax_rate']?.toString() ?? '') ?? 0;
    _taxPercent = TextEditingController(text: (rate * 100).toString());
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _quantity.dispose();
    _price.dispose();
    _taxPercent.dispose();
    super.dispose();
  }

  Future<void> _replaceCatalogItem() async {
    if (_choosingCatalogItem) return;
    FocusScope.of(context).unfocus();
    setState(() => _choosingCatalogItem = true);
    try {
      final item = await widget.selectCatalogItem?.call();
      if (!mounted || item == null) return;
      if ((item['id']?.toString() ?? '').isEmpty) {
        throw StateError('This catalog item does not have a saved identity.');
      }
      // A billed-item change must never retire a labor task or its paid wages.
      final wasLabor = !widget.addingCatalogItem && isInvoiceLaborLine(widget.line);
      final name = item['name']?.toString() ?? '';
      final nextLabor = isInvoiceLaborLine({'name': name, 'line_kind': 'item'});
      if (wasLabor && !nextLabor) {
        setState(() => _error = 'Choose a labor item for this labor line. Manage mechanic assignments separately.');
        return;
      }
      setState(() {
        _replacementItemId = item['id']?.toString();
        _replacementPricingUnit = item['pricing_unit']?.toString();
        _name.text = name;
        // Keep the job's work description when replacing a labor catalog entry.
        final description = item['description']?.toString() ?? '';
        if (!wasLabor &&
            (!widget.addingCatalogItem || _description.text == _catalogDescription)) {
          _description.text = description;
        }
        _catalogDescription = description;
        _price.text = item['selling_price']?.toString() ?? '0';
        _taxPercent.text = ((num.tryParse(item['tax_rate']?.toString() ?? '') ?? 0) * 100).toString();
        _lineKind = nextLabor || wasLabor ? 'labor' : 'item';
        _error = null;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _choosingCatalogItem = false);
    }
  }

  void _save() {
    final quantity = num.tryParse(_quantity.text.trim());
    final price = num.tryParse(_price.text.trim());
    final taxPercent = num.tryParse(_taxPercent.text.trim());
    if (_name.text.trim().isEmpty ||
        quantity == null ||
        price == null ||
        taxPercent == null ||
        quantity <= 0 ||
        price < 0 ||
        taxPercent < 0 ||
        taxPercent > 100) {
      setState(() => _error = 'Enter a valid quantity, price and tax.');
      return;
    }

    Navigator.pop(
      context,
      <String, dynamic>{
        if (_replacementItemId != null) ...{
          'replacement_item_id': _replacementItemId,
          'replacement_pricing_unit': _replacementPricingUnit,
        },
        'name': _name.text.trim(),
        'line_kind': _lineKind,
        'description': _description.text.trim().isEmpty
            ? null
            : _description.text.trim(),
        'quantity': _lineKind == 'discount'
            ? -quantity.abs()
            : quantity,
        'unit_price': price,
        'tax_rate': taxPercent / 100,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final keyboardOpen = viewInsets.bottom > 0;

    return SafeArea(
      top: false,
      child: AnimatedPadding(
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
      padding: EdgeInsets.only(bottom: viewInsets.bottom),
      child: FractionallySizedBox(
        heightFactor: keyboardOpen ? 0.94 : 0.80,
        child: Material(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(22),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 4, 12, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.title,
                        style: Theme.of(context)
                            .textTheme
                            .titleLarge
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: SingleChildScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.fromLTRB(
                    18,
                    16,
                    18,
                    keyboardOpen ? 110 : 22,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        inputFormatters: const [FirstLetterCapitalizationFormatter()],
                        scrollPadding: const EdgeInsets.only(bottom: 180),
                        controller: _name,
                        readOnly: _catalogLocked,
                        onTap: !_catalogLocked || widget.selectCatalogItem == null
                            ? null : _replaceCatalogItem,
                        textCapitalization: TextCapitalization.words,
                        decoration: InputDecoration(
                          labelText: tr('item'),
                          suffixIcon: widget.selectCatalogItem == null
                              ? null
                              : widget.addingCatalogItem
                              ? TextButton(
                                  style: TextButton.styleFrom(
                                    foregroundColor: widget.accent,
                                  ),
                                  onPressed: _choosingCatalogItem ? null : _replaceCatalogItem,
                                  child: Text(tr('changeCatalogItem')),
                                )
                              : IconButton(
                                  tooltip: 'Search catalog',
                                  onPressed: _choosingCatalogItem ? null : _replaceCatalogItem,
                                  icon: const Icon(Icons.search),
                                ),
                          border: const OutlineInputBorder(),
                          filled: _catalogLocked,
                          fillColor: _catalogLocked
                              ? Theme.of(context)
                                  .colorScheme
                                  .surfaceContainerHighest
                                  .withValues(alpha: 0.45)
                              : null,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        inputFormatters: const [FirstLetterCapitalizationFormatter()],
                        scrollPadding: const EdgeInsets.only(bottom: 180),
                        controller: _description,
                        minLines: 2,
                        maxLines: 5,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: InputDecoration(
                          labelText: tr('description'),
                          helperText:
                              BriskersLanguageController.instance.isSpanish
                                  ? tr('translateEnglishNotice')
                                  : null,
                          border: const OutlineInputBorder(),
                          alignLabelWithHint: true,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: TextField(
                              scrollPadding:
                                  const EdgeInsets.only(bottom: 180),
                              controller: _quantity,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              onTap: () {
                                // Always select the existing value, including historical invoice and estimate lines.
                                _quantity.selection = TextSelection(baseOffset: 0,
                                  extentOffset: _quantity.text.length);
                              },
                              decoration: InputDecoration(
                                labelText: tr('qtyColumn'),
                                border: const OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            flex: 3,
                            child: TextField(
                              scrollPadding:
                                  const EdgeInsets.only(bottom: 180),
                              controller: _price,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              onTap: () {
                                // Always select the existing value, including historical invoice and estimate lines.
                                _price.selection = TextSelection(baseOffset: 0,
                                  extentOffset: _price.text.length);
                              },
                              decoration: InputDecoration(
                                labelText: tr('price'),
                                prefixText: '\$ ',
                                border: const OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (!widget.lockCatalogFields) ...[
                        const SizedBox(height: 12),
                        TextField(
                        scrollPadding: const EdgeInsets.only(bottom: 180),
                          controller: _taxPercent,
                          onTap: () {
                            // Always select the existing value, including historical invoice and estimate lines.
                            _taxPercent.selection = TextSelection(baseOffset: 0,
                              extentOffset: _taxPercent.text.length);
                          },
                          keyboardType:
                              const TextInputType.numberWithOptions(decimal: true),
                          decoration: InputDecoration(
                            labelText: tr('tax'),
                            suffixText: '%',
                            border: const OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          initialValue: _lineKind,
                          decoration: InputDecoration(
                            labelText: tr('type'),
                            border: const OutlineInputBorder(),
                          ),
                          items: [
                            DropdownMenuItem(
                              value: 'item',
                              child: Text(tr('partItem')),
                            ),
                            DropdownMenuItem(
                              value: 'labor',
                              child: Text(tr('labor')),
                            ),
                            DropdownMenuItem(
                              value: 'supply',
                              child: Text(tr('shopSupply')),
                            ),
                            DropdownMenuItem(
                              value: 'other',
                              child: Text(tr('other')),
                            ),
                            DropdownMenuItem(
                              value: 'shipping',
                              child: Text(tr('shipping')),
                            ),
                          ],
                          onChanged: widget.lockLineKind ? null : (value) {
                            if (value != null) {
                              setState(() => _lineKind = value);
                            }
                          },
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          _error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(context),
                        child: Text(tr('cancel')),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: widget.accent,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: _choosingCatalogItem ? null : _save,
                        icon: const Icon(Icons.check),
                        label: Text(widget.saveLabel),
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
}

class _DiscountDialog extends StatefulWidget {
  const _DiscountDialog({
    required this.accent,
    this.line,
  });

  final Color accent;
  final Map<String, dynamic>? line;

  @override
  State<_DiscountDialog> createState() => _DiscountDialogState();
}

class _DiscountDialogState extends State<_DiscountDialog> {
  late final TextEditingController _name;
  late final TextEditingController _description;
  late final TextEditingController _value;
  late String _method;
  late String _timing;
  String? _error;

  @override
  void initState() {
    super.initState();
    final line = widget.line;
    _name = TextEditingController(
      text: line?['name']?.toString() ?? 'Discount',
    );
    _description = TextEditingController(
      text: line?['description']?.toString() ?? '',
    );
    _method = line?['discount_method']?.toString() ?? 'amount';
    _timing = line?['discount_timing']?.toString() ?? 'before_tax';

    final rawValue = line?['discount_value'];
    final fallback = (num.tryParse(line?['net_amount']?.toString() ?? '') ?? 0)
        .abs();
    _value = TextEditingController(
      text: rawValue?.toString() ?? fallback.toString(),
    );
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _value.dispose();
    super.dispose();
  }

  void _save() {
    final value = num.tryParse(_value.text.trim());
    if (value == null ||
        value < 0 ||
        (_method == 'percent' && value > 100)) {
      setState(() => _error = _method == 'percent'
          ? 'Enter a percentage from 0 to 100.'
          : 'Enter a valid discount amount.');
      return;
    }

    Navigator.pop(
      context,
      <String, dynamic>{
        'name': _name.text.trim().isEmpty ? 'Discount' : _name.text.trim(),
        'description': _description.text.trim().isEmpty
            ? null
            : _description.text.trim(),
        'method': _method,
        'value': value,
        'timing': _timing,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final keyboardOpen = viewInsets.bottom > 0;

    return AnimatedPadding(
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
      padding: EdgeInsets.only(bottom: viewInsets.bottom),
      child: FractionallySizedBox(
        heightFactor: keyboardOpen ? 0.96 : 0.68,
        child: Material(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(22),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 4, 12, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.line == null ? 'Add Discount' : 'Edit Discount',
                        style: Theme.of(context)
                            .textTheme
                            .titleLarge
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: SingleChildScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 22),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        textCapitalization: TextCapitalization.sentences,
                        inputFormatters: const [FirstLetterCapitalizationFormatter()],
                        controller: _name,
                        decoration: const InputDecoration(
                          labelText: 'Name',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(
                            value: 'amount',
                            label: Text('Amount'),
                            icon: Icon(Icons.attach_money),
                          ),
                          ButtonSegment(
                            value: 'percent',
                            label: Text('Percentage'),
                            icon: Icon(Icons.percent),
                          ),
                        ],
                        selected: {_method},
                        onSelectionChanged: (value) {
                          setState(() => _method = value.first);
                        },
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _value,
                        keyboardType:
                            const TextInputType.numberWithOptions(decimal: true),
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => FocusScope.of(context).unfocus(),
                        onTapOutside: (_) => FocusScope.of(context).unfocus(),
                        scrollPadding: const EdgeInsets.only(bottom: 180),
                        decoration: InputDecoration(
                          labelText: _method == 'percent'
                              ? 'Discount percentage'
                              : 'Discount amount',
                          prefixText: _method == 'amount' ? '\$ ' : null,
                          suffixText: _method == 'percent' ? '%' : null,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(
                            value: 'before_tax',
                            label: Text('Before Tax'),
                          ),
                          ButtonSegment(
                            value: 'after_tax',
                            label: Text('After Tax'),
                          ),
                        ],
                        selected: {_timing},
                        onSelectionChanged: (value) {
                          setState(() => _timing = value.first);
                        },
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _timing == 'before_tax'
                            ? 'Tax is recalculated after this discount is applied.'
                            : 'Tax is calculated first, then this discount is subtracted.',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 12.5,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        textCapitalization: TextCapitalization.sentences,
                        inputFormatters: const [FirstLetterCapitalizationFormatter()],
                        controller: _description,
                        minLines: 2,
                        maxLines: 4,
                        decoration: const InputDecoration(
                          labelText: 'Description',
                          hintText: 'Optional note',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          _error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(context),
                        child: Text(tr('cancel')),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: widget.accent,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: _save,
                        icon: const Icon(Icons.check),
                        label: Text(
                          widget.line == null
                              ? 'Add Discount'
                              : 'Save Discount',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PaymentEntryDialog extends StatefulWidget {
  const _PaymentEntryDialog({
    required this.methods,
    required this.initialAmount,
    this.initialMethodId,
    this.initialPaymentDate,
    this.editDate = false,
    this.title = 'Add payment',
    this.saveLabel = 'Save payment',
  });

  final List<Map<String, dynamic>> methods;
  final num initialAmount;
  final String? initialMethodId;
  final String? initialPaymentDate;
  final bool editDate;
  final String title;
  final String saveLabel;

  @override
  State<_PaymentEntryDialog> createState() => _PaymentEntryDialogState();
}

class _PaymentEntryDialogState extends State<_PaymentEntryDialog> {
  late final TextEditingController _amount;
  late String _methodId;
  late DateTime _paymentDate;
  String? _error;

  @override
  void initState() {
    super.initState();
    _amount = TextEditingController(
      text: widget.initialAmount.toStringAsFixed(2),
    );
    _paymentDate = DateTime.tryParse(widget.initialPaymentDate ?? '') ?? DateTime.now();
    final existing = widget.initialMethodId;
    _methodId = existing != null &&
            widget.methods.any((item) => item['id']?.toString() == existing)
        ? existing
        : widget.methods.first['id'].toString();
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  Future<void> _pickPaymentDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _paymentDate,
      firstDate: DateTime(1990),
      lastDate: DateTime.now(),
    );
    if (date != null && mounted) setState(() => _paymentDate = date);
  }

  void _save() {
    final amount = num.tryParse(_amount.text.trim());
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Enter a valid payment amount.');
      return;
    }
    Navigator.pop(
      context,
      <String, dynamic>{
        'amount': amount,
        'method_id': _methodId,
        if (widget.editDate)
          'payment_date': DateFormat('yyyy-MM-dd').format(_paymentDate),
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
      contentPadding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      actionsPadding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
      title: Text(widget.title),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _amount,
            selectAllOnFocus: true,
            onTapAlwaysCalled: true,
            onTap: () => _amount.selection = TextSelection(
              baseOffset: 0,
              extentOffset: _amount.text.length,
            ),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: tr('paymentAmount'),
              labelStyle: const TextStyle(color: Color(0xFF26354D)),
              floatingLabelStyle: const TextStyle(color: Color(0xFF26354D)),
              prefixText: '\$ ',
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
              focusedBorder: const OutlineInputBorder(
                borderSide: BorderSide(
                  color: BriskersColors.invoices,
                  width: 2,
                ),
              ),
            ),
          ),
          const SizedBox(height: 22),
          DropdownButtonFormField<String>(
            initialValue: _methodId,
            decoration: InputDecoration(
              labelText: tr('paymentMethod'),
              labelStyle: const TextStyle(color: Color(0xFF26354D)),
              floatingLabelStyle: const TextStyle(color: Color(0xFF26354D)),
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
              focusedBorder: const OutlineInputBorder(
                borderSide: BorderSide(
                  color: BriskersColors.invoices,
                  width: 2,
                ),
              ),
            ),
            items: widget.methods
                .map(
                  (method) => DropdownMenuItem<String>(
                    value: method['id'].toString(),
                    child: Text(method['name']?.toString() ?? ''),
                  ),
                )
                .toList(),
            onChanged: (value) {
              if (value != null) setState(() => _methodId = value);
            },
          ),
          if (widget.editDate) ...[
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _pickPaymentDate,
                icon: const Icon(Icons.calendar_month_outlined),
                label: Text('Payment date: ${DateFormat('MMM d, yyyy').format(_paymentDate)}'),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      )),
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: BriskersColors.invoices,
          ),
          onPressed: () => Navigator.pop(context),
          child: Text(tr('cancel')),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: BriskersColors.invoices,
            foregroundColor: Colors.white,
          ),
          onPressed: _save,
          child: Text(widget.saveLabel),
        ),
      ],
    );
  }
}


class _DocumentActionSectionLabel extends StatelessWidget {
  const _DocumentActionSectionLabel(this.label, this.accent);

  final String label;
  final Color accent;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: accent.withValues(alpha: 0.08),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Text(
          label.toUpperCase(),
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
            letterSpacing: 0.55,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    ),
  );
}
