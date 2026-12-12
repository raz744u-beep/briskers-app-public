import 'package:shared_preferences/shared_preferences.dart';
import '../services/missing_invoice_expense_items.dart';
import '../services/local_document_identity.dart';
import '../services/verified_local_conversion_repair.dart';
import '../services/local_estimate_number.dart';
import '../widgets/list_interaction_hint.dart';
import '../services/offline_invoice_payment_ledger.dart';
import '../services/local_invoice_closure.dart';
import 'jobs/owner_local_invoice_delete_action.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide showDialog, showModalBottomSheet;

import '../core/module_modal_theme.dart';

import 'package:intl/intl.dart';

import '../core/briskers_colors.dart';
import '../core/connection_mode.dart';
import '../core/supabase_config.dart';
import '../services/device_owner_authorization.dart';
import '../core/invoice_status_style.dart';
import '../core/briskers_i18n.dart';
import '../core/document_search.dart';
import '../core/document_list_refresh.dart';
import '../core/navigation_content_timing.dart';
import '../core/document_future_date.dart';
import '../core/document_presentation.dart';
import '../core/estimate_list_description.dart';
import '../services/briskers_api.dart';
import '../services/invoice_payment_feed.dart';
import '../services/financial_history_recovery.dart';
import '../services/job_task_summary.dart';
import '../services/local_job_retirement.dart';
import '../services/local_job_work_date.dart';
import '../local/local_database_provider.dart';
import '../services/invoice_expense_reader.dart';
import '../services/local_document_repository.dart';
import '../services/local_document_detail_cache.dart';
import '../services/local_financial_cache.dart';
import '../services/verified_invoice_close_events.dart';
import '../services/verified_invoice_payment_events.dart';
import '../services/local_invoice_payment_coverage_events.dart';
import '../services/offline_document_draft_service.dart';
import '../services/local_invoice_status_styles_cache.dart';
import '../widgets/briskers_page_header.dart';
import '../widgets/briskers_dialog.dart';
import '../widgets/job_list_approved_card.dart';
import '../widgets/connection_header_toggle.dart';
import '../widgets/stale_keyboard_inset_guard.dart';
import 'jobs/blank_invoice_setup_screen.dart';
import 'shell_screen.dart';
import 'jobs/job_document_screen.dart';
import 'jobs/job_detail_screen.dart';
import 'expenses/expense_detail_screen.dart';

bool _hasEstimateConversion(Map<String, dynamic> row) =>
    row['converted'] == true ||
    (row['converted_invoice_id']?.toString().trim().isNotEmpty ?? false);

/// Stable, language-independent values shared by filters, counts and cards.
/// Estimate statuses retain their independent workflow and display names.
String documentListStage(Map<String, dynamic> row, {required bool estimate}) {
  if (estimate) {
    final raw = row['status']?.toString().trim().toLowerCase();
    final display = row['display_status']?.toString() ?? '';
    if (raw == 'void' || display == 'Void') return 'Void';
    if (_hasEstimateConversion(row)) return 'Converted';
    return switch (raw) {
      'draft' => 'Draft',
      'issued' => 'Issued',
      'accepted' => 'Accepted',
      'declined' => 'Declined',
      'expired' => 'Expired',
      _ => display,
    };
  }
  final presentation = DocumentPresentation({...row, 'kind': 'invoice'});
  switch (presentation.statusCode) {
    case 'closed':
      return 'Closed';
    case 'paid':
      return 'Paid';
    case 'reopened':
      return 'Reopened';
    case 'void':
      return 'Void';
    default:
      return 'Open';
  }
}

/// The confirmed document lifecycle state outranks a stale receipt index.
/// For an unclosed invoice, retain the existing receipt-based Open/Pending
/// Close distinction without ever inventing Closed.
String invoiceListStageWithReceipts(
  Map<String, dynamic> row, {
  required num receipts,
}) {
  final existing = documentListStage(row, estimate: false);
  if (const {'Closed', 'Void', 'Reopened'}.contains(existing)) {
    return existing;
  }
  if (invoiceNeedsPayment(row, receipts: receipts)) {
    return 'Open';
  }
  return existing == 'Open' ? 'Paid' : existing;
}

const invoiceListStatusFilters = [
  'Open',
  'Paid',
  'Closed',
 ];
const estimateListStatusFilters = ['Open', 'Accepted', 'Converted'];
const _otherEstimateStatusFilters = [
  'Draft',
  'Issued',
  'Declined',
  'Expired',
  'Void',
];
const _otherEstimateStatuses = '__other_estimate_statuses__';

/// The local index supplies placeholder zeroes, not payment aggregates. Keep
/// unavailable financial details unknown so they cannot contradict a server
/// display hint or be mistaken for a verified outstanding balance.
Map<String, dynamic> documentListIndexPresentation(Map<String, dynamic> row) {
  final result = Map<String, dynamic>.from(row);
  if (row['_local_snapshot'] == true) {
    result.remove('paid_amount');
    result.remove('pending_payment');
  }
  return result;
}

typedef _SavedDocumentIndex = ({
  List<Map<String, dynamic>> rows,
  List<Map<String, dynamic>> sorted,
});

_SavedDocumentIndex _prepareSavedDocumentIndex(
  ({List<Map<String, dynamic>> rows, bool estimate}) input,
) {
  final rows = input.rows.map(documentListIndexPresentation).toList();
  return (rows: rows, sorted: orderDocumentListRows(rows, estimate: input.estimate));
}

class DocumentsScreen extends StatefulWidget {
  const DocumentsScreen({
    super.key,
    required this.businessId,
    required this.kind,
    required this.isOwner,
    this.canManageExpenses = false,
    this.showAppBar = true,
    this.businessName = 'Briskers',
    required this.roleCode,
    this.onPrimaryDestinationSelected,
    this.sharedBottomNavigationBar,
    this.detailBottomNavigationBar,
    this.customerId,
    this.customerName,
    this.customerVehicles = const [],
    this.dockDefaultsToOpen = false,
    this.dockResetToken = 0,
    this.localDocuments,
    this.paymentFeed,
    this.api,
    this.blockedDocumentIds,
    this.withoutExpenses = false,
  });

  final LocalDocumentRepository? localDocuments;
  final InvoicePaymentFeed? paymentFeed;
  final BriskersApi? api;
  final Future<Set<String>> Function(String businessId)? blockedDocumentIds;
  final bool dockDefaultsToOpen;
  final int dockResetToken;
  final String? customerId;
  final String? customerName;
  final List<dynamic> customerVehicles;
  final bool showAppBar;
  final String businessName;
  final String roleCode;
  final ValueChanged<int>? onPrimaryDestinationSelected;
  final Widget? sharedBottomNavigationBar;
  /// Navigation dock for pushed invoice/estimate detail routes only.
  /// Avoids duplicating the parent Shell dock on the document list.
  final Widget? detailBottomNavigationBar;
  final String businessId;
  final String kind;
  final bool isOwner;
  final bool canManageExpenses;
  final bool withoutExpenses;

  @override
  State<DocumentsScreen> createState() => _DocumentsScreenState();
}

class _DocumentsScreenState extends State<DocumentsScreen>
    with ModuleModalState<DocumentsScreen> {
  @override
  Color get modalAccent =>
      _estimate ? BriskersColors.estimates : BriskersColors.invoices;
  late final BriskersApi _api = widget.api ?? const BriskersApi();
  late final LocalDocumentRepository _localDocuments =
      widget.localDocuments ?? LocalDocumentRepository();
  late final LocalDocumentDetailCache _localDetailCache = LocalDocumentDetailCache(database:_localDocuments.database);
  late final OfflineDocumentDraftService _offlineDrafts =
      OfflineDocumentDraftService(api: _api, database: _localDocuments.database);
  final LocalInvoiceStatusStylesCache _localInvoiceStyles =
      LocalInvoiceStatusStylesCache();
  static final Map<String, List<Map<String, dynamic>>> _styleCache = {};

  List<Map<String, dynamic>>? _rows;
  // Keep authoritative snapshots separate from local description enrichment.
  // A warm refresh need not rewrite the complete SQLite index.
  List<Map<String, dynamic>>? _serverRows;
  List<Map<String, dynamic>>? _indexRows;
  List<Map<String, dynamic>>? _savedRows;
  List<Map<String, dynamic>>? _orderedSource;
  List<Map<String, dynamic>> _orderedRows = const [];
  bool? _orderedEstimate;
  final DocumentListRefresh _refresh = DocumentListRefresh();
  int _loadEpoch = 0;
  int _descriptionEpoch = 0;
  int _receiptEpoch = 0;
  StreamSubscription<({String businessId, Set<String> jobIds})>? _retirement;
  StreamSubscription<VerifiedInvoiceClosed>? _invoiceCloseEvents;
  StreamSubscription<VerifiedInvoiceFullyPaid>? _invoicePaidEvents;
  StreamSubscription<LocalInvoicePaymentCoverageChanged>? _localPaymentEvents;
  final Set<String> _verifiedFullyPaidInvoiceIds = <String>{};
  // Exact local receipt coverage is enough for Pending Close presentation,
  // but not for finalized/Closed. Don't wait for an unrelated list RPC to
  // remove the fully covered invoice from the Open filter.
  final Set<String> _locallyCoveredInvoiceIds = <String>{};
  List<Map<String, dynamic>> _invoiceStyles = const [];
  String? _selectedStatus;
  int? _invoiceYear;
  String _expenseReviewDate = SavedMissingExpenseReview.defaultRange;
  DateTime? _invoiceHistoryChecked;
  bool _downloadingInvoices = false;
  Map<String, num> _receiptTotals = const {};
  Map<String, Map<String, int>> _mechanicHours = const {};
  late final InvoicePaymentFeed _paymentFeed =
      widget.paymentFeed ?? InvoicePaymentFeed();
  bool _futureDatedOnly = false;
  Map<String, List<String>>? _expenseReviewItems;
  Set<String> _expenseReviewDismissed = {};
  bool _dismissingExpenseReview = false;
  SavedInvoiceExpenseIndex? _expenseIndex;
  bool _expenseIndexUnavailable = false;
  String? _error;
  final TextEditingController _search = TextEditingController();
  final FocusNode _searchFocus = FocusNode(debugLabel: 'document-search');

  bool get _estimate => widget.kind == 'estimate';
  bool get _withoutExpenses => widget.withoutExpenses && !_estimate &&
      widget.isOwner && widget.roleCode == 'owner';

  bool _matchesExpenseScope(Map<String, dynamic> row) {
    if (!_withoutExpenses) return true;
    final index = _expenseIndex;
    return index != null && SavedMissingExpenseReview.needsExpense(row, index);
  }

  String _invoiceStage(Map<String, dynamic> row) {
    if (_estimate) {
      return documentListStage(row, estimate: true);
    }
    final status = documentListStage(row, estimate: false);
    // A fully finalized receipt confirmed by the backend must not return to
    // Open because its retained row/receipt feed was cached before payment.
    // This is Pending Close, never an invented authoritative Closed state.
    if ((_verifiedFullyPaidInvoiceIds.contains(row['id']?.toString()) ||
          _locallyCoveredInvoiceIds.contains(row['id']?.toString())) &&
        status != 'Closed' && status != 'Void' && status != 'Reopened') {
      return 'Paid';
    }
    return invoiceListStageWithReceipts(
      row, receipts: _receiptTotals[row['id']?.toString()] ?? 0,
    );
  }

  bool _matchesStatus(Map<String, dynamic> row, String status) {
    final stage = _invoiceStage(row);
    if (_estimate && status == 'Open') {
      return !const {
        'Accepted',
        'Converted',
        'Declined',
        'Expired',
        'Void',
      }.contains(stage);
    }
    return stage == status;
  }

  Future<void> _refreshReceiptTotals(
    int epoch,
    String businessId, {
    required bool estimate,
  }) async {
    if (estimate) return;
    final receiptEpoch = ++_receiptEpoch;
    try {
      final receipts = await _paymentFeed.load(businessId);
      if (!mounted || epoch != _loadEpoch || receiptEpoch != _receiptEpoch) {
        return;
      }
      final totals = invoiceRecordedReceiptTotals(receipts);
      if (!documentListDataEquals(_receiptTotals, totals)) {
        setState(() => _receiptTotals = totals);
      }
    } catch (_) {
      // Unknown payment data never fabricates a fully paid state.
    }
  }


  List<String> get _statuses =>
      _estimate ? estimateListStatusFilters : invoiceListStatusFilters;

  String get _title => _estimate ? tr('estimates') : tr('invoices');

  String _localizedStatusLabel(String status) {
    switch (status) {
      case 'Open':
        return tr('invoiceOpen');
      case 'Paid':
        return tr('invoicePaid');
      case 'Closed':
        return tr('invoiceClosed');
      case 'Reopened':
        return 'Reopened';
      case 'Partial':
        return tr('invoicePartial');
      case 'Draft':
        return tr('documentDraft');
      case 'Issued':
        return tr('documentIssued');
      case 'Accepted':
        return tr('documentAccepted');
      case 'Converted':
        return tr('documentConverted');
      case 'Declined':
        return tr('documentDeclined');
      case 'Expired':
        return tr('documentExpired');
      case 'Void':
        return tr('documentVoid');
      default:
        return status;
    }
  }

  Map<String, dynamic>? _invoiceStyleByName(String status) {
    for (final item in _invoiceStyles) {
      if (item['name']?.toString() == status) return item;
    }
    return null;
  }

  Color _statusColor(String status) {
    if (!_estimate && const {'Open', 'Paid', 'Closed', 'Reopened'}.contains(status)) {
      return invoiceStatusDefaultColor(status);
    }
    if (!_estimate) {
      final style = _invoiceStyleByName(status);
      if (style != null) {
        return invoiceStatusColorFromHex(
          style['color_hex']?.toString(),
          fallback: invoiceStatusDefaultColor(status),
        );
      }
      return invoiceStatusDefaultColor(status);
    }

    switch (status) {
      case 'Accepted':
        return const Color(0xFF169B62);
      case 'Issued':
        return const Color(0xFF1976D2);
      case 'Declined':
      case 'Expired':
      case 'Void':
        return const Color(0xFFC62828);
      case 'Draft':
        return const Color(0xFF667085);
      default:
        return _estimate ? BriskersColors.estimates : BriskersColors.invoices;
    }
  }

  IconData _statusIcon(String status) {
    if (!_estimate) {
      final style = _invoiceStyleByName(status);
      if (style != null) {
        return invoiceStatusIcon(style['icon_key']?.toString());
      }
      return invoiceStatusDefaultIcon(status);
    }
    return status == 'Converted' ? Icons.receipt_long_outlined : Icons.circle;
  }

  @override
  void initState() {
    super.initState();
    _selectedStatus = widget.dockDefaultsToOpen ? 'Open' : null;
    final cachedStyles = _styleCache[widget.businessId];
    if (!_estimate && cachedStyles != null) {
      _invoiceStyles = List<Map<String, dynamic>>.from(cachedStyles);
    }
    if (!_estimate) {
      _localPaymentEvents = LocalInvoicePaymentCoverageEvents.changes.listen(
        (event) {
          if (!mounted || event.businessId != widget.businessId) return;
          final changed = event.coversRemainingBalance
              ? _locallyCoveredInvoiceIds.add(event.invoiceId)
              : _locallyCoveredInvoiceIds.remove(event.invoiceId);
          if (changed) {
            setState(() {
              _orderedSource = null;
              _descriptionEpoch++;
            });
          }
          // Entry/edit/delete may change the amount. Keep actual receipts
          // authoritative on subsequent reads; never declare Closed here.
          unawaited(_load());
        },
      );
      _invoicePaidEvents = VerifiedInvoicePaymentEvents.fullyPaid.listen((event) {
        if (!mounted || _estimate || event.businessId != widget.businessId) {
          return;
        }
        final existing = _rows;
        // Keep exactly the paid invoice ID, even if the retained list is
        // still being hydrated. No unrelated customer/shop cards are made.
        _verifiedFullyPaidInvoiceIds.add(event.invoiceId);
        if (existing != null &&
            existing.any((row) => row['id']?.toString() == event.invoiceId)) {
          ++_loadEpoch;
          setState(() {
            _rows = existing.map((row) =>
              row['id']?.toString() == event.invoiceId ? <String, dynamic>{
                ...row,
                'paid_amount': event.finalizedPaid,
                'pending_payment': 0.0,
                'display_status_code': 'pending_close',
              } : row).toList();
            _orderedSource = null;
            _descriptionEpoch++;
          });
          unawaited(_load());
        }
      });
      _invoiceCloseEvents = VerifiedInvoiceCloseEvents.changes.listen((event) {
        if (!mounted || _estimate ||
            event.businessId != widget.businessId) {
          return;
        }
        // Do not create a card for a different customer or a hidden invoice:
        // patch only the matching existing row. Preserve all amount/receipt
        // fields, and invalidate any remote read begun before this closure.
        Map<String, dynamic> markClosed(Map<String, dynamic> row) =>
            row['id']?.toString() == event.invoiceId
                ? <String, dynamic>{
                    ...row,
                    'status': 'closed',
                    'display_status_code': 'closed',
                  }
                : row;
        if (_rows == null ||
            !_rows!.any((row) => row['id']?.toString() == event.invoiceId)) {
          return;
        }
        _verifiedFullyPaidInvoiceIds.remove(event.invoiceId);
        _locallyCoveredInvoiceIds.remove(event.invoiceId);
        ++_loadEpoch;
        setState(() {
          _rows = _rows!.map(markClosed).toList();
          if (_serverRows != null) {
            _serverRows = _serverRows!.map(markClosed).toList();
          }
          if (_indexRows != null) {
            _indexRows = _indexRows!.map(markClosed).toList();
          }
          _orderedSource = null;
          _descriptionEpoch++;
        });
        // Refresh in the background, without gating the Closed pill. A
        // pre-closure HTTP response is already invalidated by the epoch.
        unawaited(_load());
      });
    }
    _retirement = LocalJobRetirement.events.listen((event) {
      if (event.businessId == widget.businessId && mounted) {
        // Retirement is a strict visibility fence, including before the first
        // local list frame. Never let a pre-retirement snapshot publish.
        ++_loadEpoch;
        // Hide known retired jobs immediately, even when a pre-retirement
        // network request is still pending or its replacement will fail.
        if (!_estimate && _rows != null) {
          setState(() {
            _rows = _rows!.where((row) =>
                !event.jobIds.contains(row['job_id']?.toString())).toList();
            _serverRows = null;
            _indexRows = null;
            _descriptionEpoch++;
          });
        }
        unawaited(_load());
        // The repository also enforces exact invoice tombstones (including
        // stale reassignment rows). Do not wait for the serialized network
        // request before applying that durable visibility fence.
        unawaited(_loadLocalRows(
          _loadEpoch, widget.businessId, widget.kind, estimate: _estimate,
        ));
      }
    });
    BriskersConnectionModeController.instance.addListener(_connectionChanged);
    unawaited(_load(freshAfterCurrent: false));
  }

  void _connectionChanged() {
    if (!mounted) return;
    // Connection-mode changes are authorization/behavior boundaries, unlike
    // a harmless dock revisit; invalidate the prior HTTP/local epoch even
    // while the first list is still loading.
    ++_loadEpoch;
    unawaited(_load());
    if (BriskersConnectionModeController.instance.forceOffline) {
      // A stalled remote read must not delay switching to usable offline
      // content. Its epoch has already been invalidated by _load above.
      final epoch = _loadEpoch;
      unawaited(_loadLocalRows(
        epoch, widget.businessId, widget.kind, estimate: _estimate,
      ));
      unawaited(_refreshReceiptTotals(
        epoch, widget.businessId, estimate: _estimate,
      ));
    }
  }

  @override
  void didUpdateWidget(covariant DocumentsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.businessId != widget.businessId ||
        oldWidget.kind != widget.kind ||
        oldWidget.withoutExpenses != widget.withoutExpenses ||
        (widget.withoutExpenses && (oldWidget.isOwner != widget.isOwner || oldWidget.roleCode != widget.roleCode))) {
      // Prevent a prior shop/kind's in-flight local row from painting here.
      ++_loadEpoch;
      _rows = null;
      _descriptionEpoch++;
      _serverRows = null;
      _indexRows = null;
      _savedRows = null;
      _receiptTotals = const {};
      _mechanicHours = const {};
      _verifiedFullyPaidInvoiceIds.clear();
      _locallyCoveredInvoiceIds.clear();
      _selectedStatus = widget.dockDefaultsToOpen ? 'Open' : null;
      _futureDatedOnly = false;
      _invoiceYear = null;
      _expenseReviewDate = SavedMissingExpenseReview.defaultRange;
      _invoiceHistoryChecked = null;
      _expenseIndex = null;
      _expenseReviewItems = null;
      _expenseReviewDismissed = {};
      _expenseIndexUnavailable = false;
      _search.clear();
      _invoiceStyles = const [];
      _error = null;
      unawaited(_load());
    } else if (oldWidget.dockResetToken != widget.dockResetToken) {
      // The Shell retains this page. Returning to it checks freshness without
      // discarding the user's status, search, or scroll position. Edits may
      // have happened in another module after an existing read started.
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    BriskersConnectionModeController.instance.removeListener(_connectionChanged);
    _retirement?.cancel();
    _invoiceCloseEvents?.cancel();
    _invoicePaidEvents?.cancel();
    _localPaymentEvents?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  // Populate visible estimates from their existing local details, not a full
  // historical scan. This is read-only and runs after the list first paints.
  Future<void> _enrichEstimateDescriptions(
    int epoch, List<Map<String, dynamic>> snapshot,
  ) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || epoch != _descriptionEpoch) return;
    final shown = _selectedStatus == null ? snapshot
        : snapshot.where((row) => _matchesStatus(row, _selectedStatus!));
    final previewRows = shown.take(75).toList();
    if (!_estimate) {
      final projected = await _projectSavedInvoices(previewRows);
      if (!mounted || epoch != _descriptionEpoch ||
          documentListDataEquals(previewRows, projected)) {
        return;
      }
      final byId = {for (final row in projected) row['id']: row};
      setState(() {
        _rows = [
          for (final row in _rows ?? const <Map<String, dynamic>>[])
            byId[row['id']] ?? row,
        ];
        _orderedSource = null;
      });
      return;
    }
    final summaries = <String, String>{};
    final previews = await _localDetailCache.estimatePreviews(widget.businessId,
      previewRows.map((row) => row['id']?.toString() ?? ''))
      .catchError((Object _) => <String, Map<String, dynamic>>{});
    if (!mounted || epoch != _descriptionEpoch) return;
    for (final row in previewRows) {
      if (!mounted || epoch != _descriptionEpoch) return;
      final id = row['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final indexed = estimateListDescription(row);
      if (indexed.isNotEmpty) {
        summaries[id] = indexed;
        continue;
      }
      try {
        final detail = previews[id];
        if (detail == null) continue;
        final summary = estimateListDescription(row, detail: detail);
        if (summary.isNotEmpty) summaries[id] = summary;
      } catch (_) {
        // Missing detail must not block opening Estimates.
      }
    }
    if (!mounted || epoch != _descriptionEpoch || summaries.isEmpty) return;
    setState(() {
      _rows = [
        for (final row in _rows ?? <Map<String, dynamic>>[])
          if (summaries.containsKey(row['id']?.toString()))
            {...row, '_estimate_list_description': summaries[row['id']?.toString()]}
          else
            row,
      ];
    });
  }

  Future<void> _load({bool freshAfterCurrent = true}) {
    if (freshAfterCurrent && _rows != null) {
      // Mutations to a populated list supersede older reads. When the screen
      // is still on its VERY FIRST local read, harmless repeated navigation
      // must not invalidate that read and strand the empty UI behind a slow
      // in-flight network response. The coalescer still schedules a new pass
      // after the first pass, preserving the requested freshness boundary.
      _loadEpoch++;
    }
    return _refresh.run(_loadOnce, afterCurrent: freshAfterCurrent);
  }

  Future<void> _loadOnce() async {
    if (!mounted) return;
    final epoch = ++_loadEpoch;
    final businessId = widget.businessId;
    final kind = widget.kind;
    final estimate = _estimate;

    if (_withoutExpenses) {
      final localShown = await _loadLocalRows(epoch, businessId, kind, estimate: false);
      if (!mounted || epoch != _loadEpoch) return;
      if (!localShown) {
        setState(() {
          _rows ??= const [];
          _error = 'Saved invoices could not be read. Pull to refresh.';
        });
      }
      await _refreshSavedExpenseIndex(epoch, businessId);
      await _refreshExpenseReviewItems(epoch, businessId);
      return;
    }

    // On a cold visit, the first protected local document read MUST be
    // ahead of the optional receipt-index hydration on the shared SQLite
    // executor. A large receipt snapshot must never starve the first invoice
    // card frame. Repeated visits retain their existing fast refresh path.
    var firstLocalShown = false;
    if (!BriskersConnectionModeController.instance.forceOnline &&
        _rows == null) {
      firstLocalShown = await _loadLocalRows(
        epoch, businessId, kind, estimate: estimate,
      );
      if (mounted && epoch == _loadEpoch && firstLocalShown) {
        await WidgetsBinding.instance.endOfFrame;
      }
    }
    if (!mounted || epoch != _loadEpoch) return;
    final receipts = _refreshReceiptTotals(
      epoch,
      businessId,
      estimate: estimate,
    );
    try {
      await _loadRows(
        epoch, businessId, kind,
        estimate: estimate, firstLocalShown: firstLocalShown,
      );
    } finally {
      // Receipt work participates in coalescing and cannot outlive the pass
      // that promises fresh status/payment state to the caller.
      await receipts;
      if (!estimate) unawaited(_refreshMechanicHours(epoch, businessId));
    }
  }

  Future<void> _refreshSavedExpenseIndex(int epoch, String businessId) async {
    try {
      final index = await LocalFinancialCache(database: _localDocuments.database)
          .savedInvoiceExpenseIndex(businessId);
      if (!mounted || epoch != _loadEpoch || !_withoutExpenses) return;
      setState(() {
        _expenseIndex = index;
        _expenseIndexUnavailable = false;
      });
    } catch (_) {
      if (!mounted || epoch != _loadEpoch || !_withoutExpenses) return;
      setState(() {
        _expenseIndex = null;
        _expenseIndexUnavailable = true;
      });
    }
  }

  Future<void> _refreshExpenseReviewItems(int epoch, String businessId) async {
    final index = _expenseIndex;
    if (!mounted || epoch != _loadEpoch || index == null) return;
    try {
      final review = await SavedMissingExpenseReview(_localDetailCache).load(
        businessId, _rows ?? const [], index, _expenseReviewDate,
      );
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _expenseReviewItems = review.items;
        _expenseReviewDismissed = review.dismissed;
      });
    } catch (_) {
      if (mounted && epoch == _loadEpoch) {
        setState(() {
          _expenseReviewItems = const {};
          _error = 'Saved invoice items could not be read. Pull to refresh.';
        });
      }
    }
  }

  Future<void> _dismissExpenseReview(String invoiceId) async {
    if (_dismissingExpenseReview) return;
    final businessId = widget.businessId;
    _dismissingExpenseReview = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = SavedMissingExpenseReview.dismissKey(businessId);
      final ids = {...?prefs.getStringList(key), invoiceId};
      if (!await prefs.setStringList(key, ids.toList())) {
        throw StateError('Could not dismiss this suggestion.');
      }
      if (mounted && widget.businessId == businessId) {
        setState(() => _expenseReviewDismissed = ids);
      }
    } catch (_) {
      if (mounted && widget.businessId == businessId) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not dismiss this suggestion.')),
        );
      }
    } finally {
      _dismissingExpenseReview = false;
    }
  }

  Future<void> _refreshMechanicHours(int epoch, String businessId) async {
    final jobs = (_rows ?? const <Map<String,dynamic>>[]).where(_matchesExpenseScope).map((r)=>r['job_id']?.toString()??'').where((id)=>id.isNotEmpty).toSet().toList();
    try {
      final result = <String,Map<String,int>>{};
      for(var start=0; start<jobs.length; start+=300) {
        result.addAll(await JobTaskSummary(_localDocuments.database).hours(businessId,jobs.skip(start).take(300).toList()));
      }
      if(mounted && epoch==_loadEpoch) setState(()=>_mechanicHours=result);
    } catch (_) { /* Optional labels cannot block saved invoice cards. */ }
  }

  Future<void> _loadRows(
    int epoch,
    String businessId,
    String kind, {
    required bool estimate,
    bool firstLocalShown = false,
  }) async {
    var localShown = firstLocalShown;
    final forceOnline = BriskersConnectionModeController.instance.forceOnline;
    final forceOffline = BriskersConnectionModeController.instance.forceOffline;

    // Warm online refreshes never replace richer API rows with index-only
    // placeholders. Offline entries must read the index to pick up edits made
    // in another module, since there is no server refresh in that mode.
    if (!forceOnline && !firstLocalShown && (_rows == null || forceOffline)) {
      localShown = await _loadLocalRows(
        epoch, businessId, kind, estimate: estimate,
      );
    }

    // Status colors are cosmetic and must not block the first offline-first
    // document list frame, including in Auto mode after a cold start.
    if (!estimate && !forceOnline && _invoiceStyles.isEmpty) {
      unawaited(_localInvoiceStyles.load(businessId).then((styles) {
        if (mounted && epoch == _loadEpoch && styles.isNotEmpty) {
          setState(() => _invoiceStyles = styles);
        }
      }).catchError((Object _) {}));
    }

    if (!mounted || epoch != _loadEpoch) return;
    if (forceOffline) {
      if (mounted && epoch == _loadEpoch && !localShown) {
        setState(() {
          _rows ??= const [];
          _error = null;
        });
      }
      return;
    }

    try {
      // The document payload is authoritative. Optional invoice colors must
      // not delay or fail the list when that independent endpoint is slow.
      final fetched = await _api.documents(businessId, kind: kind);

      if (!mounted || epoch != _loadEpoch) return;
      final blocked = await (widget.blockedDocumentIds?.call(businessId) ??
          LocalJobRetirement.blockedDocumentIds(localDatabase, businessId));
      final deletedEstimates = estimate
          ? await _localDocuments.deletedEstimateIds(businessId) : const <String>{};
      var identityRows = List<Map<String,dynamic>>.from(fetched);
      if (businessId == LocalDocumentIdentity.gloriaBusiness &&
          identityRows.any((row) => row['id'] == LocalDocumentIdentity.gloriaServer)) {
        final localIdentityRows = await _localDocuments.listByKind(businessId, kind: kind);
        identityRows = await LocalDocumentIdentity(_localDocuments.database).projectRows(
            businessId, identityRows, localIdentityRows);
      }
      final rows = await LocalInvoiceClosureStore(_localDocuments.database).projectRows(businessId,identityRows
          .where((row) => !blocked.contains('${row['id'] ?? ''}') &&
              !deletedEstimates.contains('${row['id'] ?? ''}'))
          .toList());
      if (!mounted || epoch != _loadEpoch) return;
      final styles = _invoiceStyles;

      // Preserve first paint and scroll position when the remote response
      // contains no changes, including financial fields absent in the index.
      final sameRows = documentListDataEquals(_serverRows, rows);
      final sameStyles = documentListDataEquals(_invoiceStyles, styles);
      if (!sameRows || !sameStyles || _error != null) {
        setState(() {
          if (!sameRows) {
            _rows = rows;
            _descriptionEpoch++;
          }
          _serverRows = rows;
          _invoiceStyles = styles;
          _error = null;
        });
      }
      if (!sameRows) {
        unawaited(_enrichEstimateDescriptions(_descriptionEpoch, rows));
      }

      // Paint the authoritative result before doing potentially expensive
      // persistence. Only changed snapshots replace the complete index; local
      // pending documents remain protected by the repository.
      if (!documentListDataEquals(_savedRows, rows)) {
        try {
          await _localDocuments.replaceFromServer(businessId, rows.where((row) => row['_local_snapshot'] != true).toList(), kind: kind);
          // Track what actually reached disk even if a later refresh has
          // invalidated this read. Otherwise A -> B (saving) -> A could skip
          // the final write while the index incorrectly still contains B.
          if (mounted && widget.businessId == businessId && widget.kind == kind) {
            _savedRows = rows;
          }
        } catch (_) {
          // Keep the server result; a later refresh retries the failed cache.
        }
      }
      if (!mounted || epoch != _loadEpoch) return;
      if (!estimate) {
        unawaited(_api.invoiceStatusStyles(businessId).then((fetchedStyles) async {
          if (!mounted || epoch != _loadEpoch) return;
          if (!documentListDataEquals(_invoiceStyles, fetchedStyles)) {
            setState(() => _invoiceStyles = fetchedStyles);
          }
          if (!mounted || widget.businessId != businessId || widget.kind != kind || epoch != _loadEpoch) return;
          _styleCache[businessId] = fetchedStyles;
          try {
            await _localInvoiceStyles.save(businessId, fetchedStyles);
          } catch (_) {
            // Status styles are nonessential to document availability.
          }
        }).catchError((Object _) {}));
      }
    } catch (_) {
      if (!mounted || epoch != _loadEpoch) return;
      if (!forceOnline) {
        // Auto may have lost connectivity while another module changed local
        // work. Re-read protected local state only after online refresh fails.
        localShown = await _loadLocalRows(
          epoch, businessId, kind, estimate: estimate,
        ) || localShown;
      }
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _rows ??= const [];
        _error = (_rows!.isEmpty && !localShown)
            ? 'Could not refresh documents. Pull down to try again.'
            : null;
      });
    }
  }

  Future<List<Map<String,dynamic>>> _projectSavedInvoices(List<Map<String,dynamic>> rows) async {
    if(_estimate) return rows;
    final result=<Map<String,dynamic>>[];
    for(final row in rows) {
      final id=row['id']?.toString() ?? '';
      final cached=await _localDetailCache.loadReadOnly(widget.businessId,id);
      var projected=Map<String,dynamic>.from(row);
      if(cached!=null) {
        final payment = await LocalInvoiceClosureStore(_localDocuments.database)
            .projectFinalized(widget.businessId,
              OfflineInvoicePaymentLedger.projectPendingPayments(cached,
                await OfflineInvoicePaymentLedger(database: _localDocuments.database)
                    .pendingForInvoice(widget.businessId, id)));
        // Index placeholders and stale payment feeds must not hide saved
        // receipt coverage. Preserve every amount; this is presentation only.
        if(row['_local_snapshot']==true ||
            (num.tryParse(cached['row_version']?.toString() ?? '') ?? 0) >=
            (num.tryParse(row['row_version']?.toString() ?? '') ?? 0)) {
          for(final key in ['paid_amount','pending_payment','_payment_reconciliation_required']) {
            if(payment.containsKey(key)) projected[key]=payment[key];
          }
        }
        projected.remove('_local_snapshot');
        projected['_estimate_list_description']=estimateListDescription(row,detail:cached);
      }
      result.add(await LocalInvoiceClosureStore(_localDocuments.database).project(widget.businessId,projected));
    }
    return result;
  }

  Future<bool> _loadLocalRows(
    int epoch,
    String businessId,
    String kind, {
    required bool estimate,
  }) async {
    final authoritativeAtStart = _serverRows;
    try {
      final local = await _localDocuments.listByKind(businessId, kind: kind);
      bool current() => mounted && epoch == _loadEpoch &&
          identical(_serverRows, authoritativeAtStart);
      if (!current()) return false;
      final input = (rows: local, estimate: estimate);
      // Large histories need a full, correctly ordered index for search and
      // totals. Prepare it away from the frame that paints the dock transition.
      final index = local.length > 250
          ? await compute(_prepareSavedDocumentIndex, input)
          : _prepareSavedDocumentIndex(input);
      if (!current()) return false;
      final rows = index.rows;
      final sameRows = _serverRows == null &&
          documentListDataEquals(_indexRows, rows);
      if (!sameRows || _error != null) {
        setState(() {
          if (!sameRows) {
            _rows = rows;
            _orderedSource = rows;
            _orderedEstimate = estimate;
            _orderedRows = index.sorted;
            _descriptionEpoch++;
          }
          _indexRows = rows;
          _serverRows = null;
          _error = null;
        });
      }
      if (!estimate && !_withoutExpenses) {
        unawaited(_refreshInvoiceHistoryDate(epoch, businessId));
      }
      if (!sameRows && !_withoutExpenses) {
        unawaited(_enrichEstimateDescriptions(_descriptionEpoch, _rows!));
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _refreshInvoiceHistoryDate(int epoch, String businessId) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || epoch != _loadEpoch) return;
    try {
      final checked = await _localDocuments.invoiceHistoryCheckedAt(businessId);
      if (mounted && epoch == _loadEpoch && checked != _invoiceHistoryChecked) {
        setState(() => _invoiceHistoryChecked = checked);
      }
    } catch (_) {
      // The download stamp is informational and never gates saved invoices.
    }
  }

  int? _documentYear(Map<String, dynamic> row) =>
      DateTime.tryParse(row['document_date']?.toString() ?? '')?.year;

  bool _inInvoiceYear(Map<String, dynamic> row) =>
      _estimate || _invoiceYear == null || _documentYear(row) == _invoiceYear;

  List<Map<String, dynamic>> _scopeExpenseReviewDates(
    List<Map<String, dynamic>> rows,
  ) {
    if (!_withoutExpenses) return rows;
    final today = LocalJobWorkDate.today();
    return rows.where((row) => SavedMissingExpenseReview.inRange(
      row, _expenseReviewDate, today,
    )).toList();
  }

  Future<void> _downloadInvoices() async {
    if (_downloadingInvoices || !widget.isOwner) return;
    final business = widget.businessId;
    final allowed = await showDialog<bool>(
      context: context,
      builder: (dialog) => BriskersDialog(
        title: 'Download invoice history?',
        icon: Icons.download_for_offline_outlined,
        content: const Text('Save the complete invoice list to this device '
          'for offline totals. Queued changes stay on the device.'),
        actions: [
          OutlinedButton(style: BriskersDialog.cancelStyle,
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel')),
          FilledButton(style: BriskersDialog.confirmStyle(),
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Download')),
        ],
      ),
    );
    if (allowed != true || !mounted || widget.businessId != business) return;
    setState(() => _downloadingInvoices = true);
    try {
      final count = await FinancialHistoryRecovery(documents: _localDocuments)
          .downloadInvoices(business);
      if (!mounted || widget.businessId != business) return;
      final epoch = ++_loadEpoch;
      await _loadLocalRows(epoch, business, 'invoice', estimate: false);
      if (mounted && widget.businessId == business) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Saved $count invoice records.')),
        );
      }
    } catch (error) {
      if (mounted && widget.businessId == business) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Invoice download incomplete. '
            '${FinancialHistoryRecovery.failureMessage(error)}')),
        );
      }
    } finally {
      if (mounted) setState(() => _downloadingInvoices = false);
    }
  }

  Widget _closeInvoicesButton() => FilledButton.icon(
    style: FilledButton.styleFrom(
      backgroundColor: BriskersColors.invoices,
      foregroundColor: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 10),
    ),
    onPressed: _showCloseInvoices,
    icon: const Icon(Icons.lock_outline, size: 18),
    label: const Text('Close invoices'),
  );

  Widget _invoiceHistorySummary(List<Map<String, dynamic>> rows) {
    final reviewYear = _withoutExpenses
        ? int.tryParse(_expenseReviewDate)
        : null;
    final years = {
      ...rows.map(_documentYear).whereType<int>(),
      ?reviewYear,
    }.toList()..sort((a, b) => b.compareTo(a));
    if (_withoutExpenses) {
      final snapshotAt = _expenseIndex?.snapshotAt;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.date_range_outlined,
                size: 18,
                color: BriskersColors.invoices,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: DropdownButton<String>(
                  value: _expenseReviewDate,
                  items: [
                    for (final (value, label) in const [
                      ('30d', 'Last 30 days'),
                      ('60d', 'Last 60 days'),
                      ('90d', 'Last 90 days'),
                      ('all', 'All Time'),
                    ])
                      DropdownMenuItem(value: value, child: Text(label)),
                    for (final year in years)
                      DropdownMenuItem(value: '$year', child: Text('$year')),
                  ],
                  onChanged: (range) {
                    if (range != null) {
                      setState(() {
                        _expenseReviewDate = range;
                        _expenseReviewItems = null;
                      });
                      unawaited(_load());
                    }
                  },
                ),
              ),
            ],
          ),
          if (_expenseIndex != null)
            Text(
              snapshotAt == null
                  ? 'Showing invoices with no expense saved here. Linked expense history may be incomplete.'
                  : 'Linked expense history saved ${DateFormat.yMMMd().format(snapshotAt)}.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      );
    }
    final yearPicker = DropdownButton<int>(
      value: years.contains(_invoiceYear) ? _invoiceYear : null,
      hint: const Text('All Time'),
      items: [
        const DropdownMenuItem(child: Text('All Time')),
        for (final year in years)
          DropdownMenuItem(value: year, child: Text('$year')),
      ],
      onChanged: (year) => setState(() => _invoiceYear = year),
    );
    final matching = rows.where(_inInvoiceYear);
    final cents = matching
        .where((row) => !DocumentPresentation(row).isVoid)
        .fold<int>(0, (sum, row) {
          final amount = num.tryParse(row['total_amount']?.toString() ?? '');
          return sum + (amount != null && amount.isFinite ? (amount * 100).round() : 0);
        });
    final checked = _invoiceHistoryChecked;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            yearPicker,
            const SizedBox(width: 12),
            Expanded(child: Text('Billed · ${_money(cents / 100)}',
              textAlign: TextAlign.end,
              style: const TextStyle(fontWeight: FontWeight.w800))),
          ]),
          Text(checked == null
              ? 'Saved invoices · history has not been checked on this device'
              : 'Invoice history downloaded ${DateFormat.yMMMd().format(checked)}',
            style: Theme.of(context).textTheme.bodySmall),
          OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            spacing: 8,
            overflowSpacing: 4,
            overflowAlignment: OverflowBarAlignment.end,
            children: [
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: _downloadingInvoices ? null : _downloadInvoices,
                icon: const Icon(Icons.download_for_offline_outlined, size: 18),
                label: Text(_downloadingInvoices
                    ? 'Saving invoices…'
                    : 'Download invoice history'),
              ),
              _closeInvoicesButton(),
            ],
          ),
        ],
      ),
    );
  }

  bool _hasFutureDateTag(Map<String, dynamic> row) =>
      isFutureDatedDocument(row);

  List<Map<String, dynamic>> get _sortedRows {
    final source = _rows ?? const <Map<String, dynamic>>[];
    if (!identical(_orderedSource, source) || _orderedEstimate != _estimate) {
      _orderedSource = source;
      _orderedEstimate = _estimate;
      _orderedRows = orderDocumentListRows(source, estimate: _estimate);
    }
    return _orderedRows;
  }

  List<Map<String, dynamic>> _visibleRows(List<Map<String, dynamic>> source) {
    final rows = source.where(_inInvoiceYear).toList();
    var filtered = _selectedStatus == null
        ? rows
        : rows.where((row) => _matchesStatus(row, _selectedStatus!)).toList();

    if (_futureDatedOnly) {
      filtered = filtered.where(_hasFutureDateTag).toList();
    }

    final query = _search.text.trim().toLowerCase();
    if (query.isNotEmpty) {
      filtered = filtered
          .where((row) => matchesDocumentSearch(row, query, includeDate: _estimate))
          .toList();
    }

    return filtered;
  }

  int _statusCount(List<Map<String, dynamic>> rows, String status) {
    return rows
        .where(_inInvoiceYear)
        .where((row) => _matchesStatus(row, status)).length;
  }

  Future<void> _selectStatus(
    String value,
    List<Map<String, dynamic>> rows,
  ) async {
    String? selected = value;
    if (value == _otherEstimateStatuses) {
      selected = await showDialog<String>(
        context: context,
        builder: (dialog) => BriskersDialog(
          title: tr('otherEstimateStatuses'),
          icon: Icons.filter_list,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final status in _otherEstimateStatusFilters)
                ListTile(
                  leading: Icon(_statusIcon(status), color: _statusColor(status)),
                  title: Text(_localizedStatusLabel(status)),
                  trailing: _menuCount(
                    _statusCount(rows, status),
                    alwaysShow: true,
                  ),
                  selected: _selectedStatus == status,
                  onTap: () => Navigator.pop(dialog, status),
                ),
            ],
          ),
          actions: [
            OutlinedButton(
              style: BriskersDialog.cancelStyle,
              onPressed: () => Navigator.pop(dialog),
              child: Text(tr('cancel')),
            ),
          ],
        ),
      );
    }
    if (!mounted || selected == null) return;
    setState(() {
      _futureDatedOnly = selected == '__future__';
      _selectedStatus = selected == '__all__' || _futureDatedOnly
          ? null
          : selected;
    });
  }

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

  Future<void> _open(
    Map<String, dynamic> row, {
    String? initialAction,
    String? initialTab,
    bool waitForRefresh = false,
  }
  ) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => JobDocumentScreen(
          sharedBottomNavigationBar: widget.detailBottomNavigationBar ??
              widget.sharedBottomNavigationBar,
          roleCode: widget.roleCode,
          businessId: widget.businessId,
          documentId: row['id'].toString(),
          initialDocumentSummary: Map<String, dynamic>.from(row),
          isOwner: widget.isOwner,
          canManageExpenses: widget.canManageExpenses,
          initialAction: initialAction == 'payment' ? null : initialAction,
          initialTab: initialTab ?? (initialAction == 'payment' ? 'payment' : 'items'),
        ),
      ),
    );

    if (mounted) {
      final refresh = _load();
      if (waitForRefresh) {
        await refresh;
      } else {
        unawaited(refresh);
      }
    }
  }

  Future<void> _openLinkedJob(String jobId) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => JobDetailScreen(
          businessId: widget.businessId,
          jobId: jobId,
          roleCode: widget.roleCode,
          bottomNavigationBar: widget.detailBottomNavigationBar ??
              widget.sharedBottomNavigationBar,
        ),
      ),
    );
    if (mounted) unawaited(_load());
  }

  Future<void> _deleteDocument(Map<String, dynamic> row) async {
    if (!widget.isOwner) return;

    final isEstimate = row['kind']?.toString() == 'estimate';
    if (!isEstimate) {
      try {
        final deleted = await deleteOwnerLocalInvoice(context,
          businessId: widget.businessId, invoiceId: '${row['id'] ?? ''}',
          number: '${row['document_number'] ?? ''}');
        if (deleted && mounted) await _load();
      } catch (error) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
      }
      return;
    }

    try {
      final businessId = widget.businessId;
      final grant = await DeviceOwnerAuthorization.instance.authority.authorizeLocal(businessId);
      if (!mounted || widget.businessId != businessId) return;
      await _offlineDrafts.deleteEstimate(
        businessId, row['id'].toString(),
        assertAuthorized: () => grant.assertValid(
          businessId, supabase.auth.currentUser?.id ?? '',
        ),
      );
      unawaited(_offlineDrafts.syncEstimateDeletions(businessId).catchError((Object _) {}));
      if (mounted) await _load();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  String _money(Object? raw) {
    final value = num.tryParse(raw?.toString() ?? '') ?? 0;
    return NumberFormat.currency(symbol: '\$').format(value);
  }

  String _shortDate(Object? raw) {
    final date = DateTime.tryParse(raw?.toString() ?? '');
    if (date == null) return '';
    return DateFormat('MMM d, yyyy').format(date.toLocal());
  }

  Future<void> _showDocumentActions(Map<String, dynamic> row) async {
    final canExpenses =
        !_estimate && (widget.isOwner || widget.canManageExpenses);
    final estimateConverted = _estimate && _hasEstimateConversion(row);
    final canUndoConversion = !_estimate && widget.isOwner &&
        BriskersConnectionModeController.instance.forceOffline &&
        VerifiedLocalConversionRepair.appliesTo(
          widget.businessId, row['id']?.toString() ?? '',
        );
    final canDelete = widget.isOwner && !canUndoConversion;
    final status = _invoiceStage(row);
    final total = num.tryParse(row['total_amount']?.toString() ?? '') ?? 0;
    final paid = num.tryParse(row['paid_amount']?.toString() ?? '') ?? 0;
    final pending = num.tryParse(row['pending_payment']?.toString() ?? '') ?? 0;
    final canPayment =
        !_estimate && !canUndoConversion &&
        status == 'Open' &&
        !DocumentPresentation(row).requiresReconciliation &&
        total - paid - pending > 0.005;

    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: ListTileTheme(
            dense: true,
            minVerticalPadding: 3,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const _ActionSectionLabel('Edit and copy'),
              if (!estimateConverted)
                ListTile(
                  leading: Icon(
                    Icons.edit_outlined,
                    color: _estimate
                        ? BriskersColors.estimates
                        : BriskersColors.invoices,
                  ),
                  title: Text(
                    _estimate ? tr('editEstimate') : tr('editInvoice'),
                  ),
                  onTap: () => Navigator.pop(sheetContext, 'edit'),
                ),
              if (_estimate && !estimateConverted) ...[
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
              ListTile(
                leading: Icon(
                  Icons.copy_outlined,
                  color: _estimate
                      ? BriskersColors.estimates : BriskersColors.invoices,
                ),
                title: Text(_estimate ? 'Copy Estimate' : tr('copyInvoice')),
                onTap: () => Navigator.pop(sheetContext, 'copy'),
              ),
              if (canPayment) ...[
                const Divider(height: 1),
                const _ActionSectionLabel('Payment'),
                ListTile(
                  leading: const Icon(
                    Icons.credit_card_outlined,
                    color: Colors.green,
                  ),
                  title: Text(tr('addPayment')),
                  onTap: () => Navigator.pop(sheetContext, 'payment'),
                ),
              ],
              if (canExpenses) ...[
                const Divider(height: 1),
                const _ActionSectionLabel('Expenses'),
              ],
              if (canExpenses)
                ListTile(
                  leading: const Icon(
                    Icons.add_card_outlined,
                    color: BriskersColors.expenses,
                  ),
                  title: Text(tr('addExpense')),
                  onTap: () => Navigator.pop(sheetContext, 'add_expense'),
                ),
              if (canExpenses)
                ListTile(
                  leading: const Icon(
                    Icons.payments_outlined,
                    color: BriskersColors.expenses,
                  ),
                  title: Text(tr('viewExpenses')),
                  onTap: () => Navigator.pop(sheetContext, 'expenses'),
                ),
              if (!_estimate) ...[
                const Divider(height: 1),
                const _ActionSectionLabel('Repair'),
                ListTile(
                  leading: const Icon(
                    Icons.warning_amber_rounded,
                    color: Color(0xFFC62828),
                  ),
                  title: Text(tr('vehicleFindings')),
                  onTap: () => Navigator.pop(sheetContext, 'findings'),
                ),
              ],
              const Divider(height: 1),
              const _ActionSectionLabel('Output'),
              ListTile(
                leading: Icon(
                  Icons.visibility_outlined,
                  color: _estimate
                      ? BriskersColors.estimates
                      : BriskersColors.invoices,
                ),
                title: Text(tr('preview')),
                onTap: () => Navigator.pop(sheetContext, 'preview'),
              ),
              ListTile(
                leading: Icon(
                  Icons.outbox_outlined,
                  color: _estimate
                      ? BriskersColors.estimates
                      : BriskersColors.invoices,
                ),
                title: Text(tr('send')),
                onTap: () => Navigator.pop(sheetContext, 'send'),
              ),
              if (canUndoConversion)
                ListTile(
                  leading: const Icon(Icons.undo),
                  title: const Text('Undo offline conversion'),
                  onTap: () => Navigator.pop(sheetContext, 'undo_audited_conversion'),
                ),
              if (canDelete) ...[
                const Divider(height: 1),
                const _ActionSectionLabel('Delete'),
                ListTile(
                  leading: const Icon(Icons.delete_outline, color: Colors.red),
                  title: Text(
                    _estimate ? tr('deleteEstimate') : tr('deleteInvoice'),
                    style: const TextStyle(color: Colors.red),
                  ),
                  onTap: () => Navigator.pop(sheetContext, 'delete'),
                ),
              ],
                const SizedBox(height: 6),
              ],
            ),
          ),
        ),
      ),
    );

    if (!mounted || action == null) return;
    if (action == 'expenses') {
      await _showExpensesFromList(row);
    } else if (action == 'delete') {
      await _deleteDocument(row);
    } else {
      await _open(row, initialAction: action);
    }
  }

  Future<void> _showCloseInvoices() async {
    if (_estimate || !widget.isOwner) return;

    final eligible = (_rows ?? const <Map<String, dynamic>>[])
        .where((row) => _invoiceStage(row) == 'Paid')
        .toList();

    if (eligible.isEmpty) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Close invoices'),
          content: const Text(
            'There are no fully paid invoices ready to close right now.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }

    final selected = <String>{
      for (final row in eligible) row['id']?.toString() ?? '',
    }..remove('');

    var closing = false;
    String? feedback;
    Future<void> inspectInvoice(
      Map<String, dynamic> row, BuildContext sheetContext, StateSetter update,
    ) async {
      final business = widget.businessId;
      final id = row['id']?.toString();
      if (closing || id == null || id.isEmpty) return;
      await _open(row, initialTab: 'payment', waitForRefresh: true);
      if (!mounted || !sheetContext.mounted || widget.businessId != business) return;
      final current = _rows?.where((item) => item['id']?.toString() == id).firstOrNull;
      update(() {
        final index = eligible.indexWhere((item) => item['id']?.toString() == id);
        if (index < 0) return;
        if (current == null || _invoiceStage(current) != 'Paid') {
          eligible.removeAt(index);
          selected.remove(id);
        } else {
          eligible[index] = current;
        }
      });
    }
    Future<void> closeSelection(BuildContext sheetContext, StateSetter setSheetState) async {
      if (closing || selected.isEmpty) return;
      setSheetState(() { closing = true; feedback = null; });
      final ids = Set<String>.from(selected);
      final closure = LocalInvoiceClosure(database: _localDocuments.database, api: _api);
      late Map<String, Map<String, dynamic>> plan;
      try {
        plan = await closure.preview(widget.businessId, ids, isOwner: widget.isOwner);
      } catch (error) {
        if (sheetContext.mounted) setSheetState(() { closing = false; feedback = '$error'; });
        return;
      }
      if (!sheetContext.mounted) return;
      final finalizing = plan.values.fold<int>(0, (sum, invoice) => sum +
        (invoice['receipts'] as List).fold<int>(0, (n, receipt) => n + (receipt['amount_cents'] as int)));
      final ok = await showDialog<bool>(context: sheetContext,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Close selected invoices?'),
          content: Text('This will close ${ids.length} selected invoice${ids.length == 1 ? '' : 's'}.\nPayments to finalize: \$${(finalizing / 100).toStringAsFixed(2)}\nOriginal receipt dates are kept.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Close invoices')),
          ],
        )) ?? false;
      if (!sheetContext.mounted) return;
      if (!ok) { setSheetState(() => closing = false); return; }
      try {
        await closure.close(widget.businessId, ids, isOwner:widget.isOwner, confirmed: plan);
        if (mounted) unawaited(_load());
        if (!sheetContext.mounted) return;
        setSheetState(() {
          eligible.removeWhere((row) => ids.contains(row['id']?.toString()));
          selected.removeAll(ids);
          selected.retainAll(eligible.map((row) => row['id'].toString()));
          closing = false;
          feedback = '${ids.length} invoice${ids.length == 1 ? '' : 's'} closed.';
        });
      } catch (error) {
        if (!sheetContext.mounted) return;
        setSheetState(() {
          closing = false;
          feedback = error is StateError ? error.message.toString() : 'The invoices could not be closed. Saved payments are preserved.';
        });
      }
    }

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          final selectedRows = eligible
              .where((row) => selected.contains(row['id']?.toString() ?? ''))
              .toList();
          final selectedTotal = selectedRows.fold<num>(
            0,
            (sum, row) =>
                sum +
                (num.tryParse(row['total_amount']?.toString() ?? '') ?? 0),
          );
          final allSelected = eligible.isNotEmpty && selected.length == eligible.length;

          return SafeArea(
            child: SizedBox(
              height: MediaQuery.sizeOf(sheetContext).height * 0.78,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
                    child: Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Close invoices',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w900,
                            ),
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
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 10),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Fully covered invoices are shown here. Closing saves Closed on this device immediately. Payment records stay unchanged; synchronization runs in the background.',
                      ),
                    ),
                  ),
                  CheckboxListTile(
                    activeColor: BriskersColors.invoices,
                    checkColor: Colors.white,
                    value: allSelected,
                    onChanged: closing ? null : (value) {
                      setSheetState(() {
                        selected.clear();
                        if (value == true) {
                          selected.addAll(
                            eligible
                                .map((row) => row['id']?.toString() ?? '')
                                .where((id) => id.isNotEmpty),
                          );
                        }
                      });
                    },
                    title: Text(
                      'Select all (${eligible.length})',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                    secondary: Text(
                      _money(selectedTotal),
                      style: const TextStyle(
                        color: BriskersColors.invoices,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  if (feedback != null) Padding(
                    padding: const EdgeInsets.symmetric(horizontal:16, vertical:6),
                    child: Text(feedback!, key: const Key('close-invoices-feedback'))),
                  const Divider(height: 1),
                  Expanded(
                    child: ListView.separated(
                      itemCount: eligible.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final row = eligible[index];
                        final id = row['id']?.toString() ?? '';
                        final number = row['document_number']?.toString() ?? '';
                        final customer = row['customer_name']?.toString() ?? '';
                        final vehicle = row['vehicle']?.toString() ?? '';
                        final reference = number.isEmpty ? 'Invoice'
                            : number.toUpperCase().startsWith('I-') ? number : 'I-$number';
                        return ListTile(
                          key: ValueKey('close-invoice-$id'),
                          onTap: closing || id.isEmpty
                              ? null : () => inspectInvoice(row, sheetContext, setSheetState),
                          title: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(text: reference, style: const TextStyle(
                                  color: BriskersColors.invoices,
                                  decoration: TextDecoration.underline,
                                )),
                                if (customer.isNotEmpty) TextSpan(text: '  $customer'),
                              ],
                            ),
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                          subtitle: vehicle.isEmpty ? null : Text(vehicle),
                          leading: Text(
                            _money(row['total_amount']),
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                          trailing: Checkbox(
                            key: ValueKey('select-close-invoice-$id'),
                            semanticLabel: 'Select $reference for closing',
                            activeColor: BriskersColors.invoices,
                            checkColor: Colors.white,
                            value: selected.contains(id),
                            onChanged: closing || id.isEmpty
                              ? null
                              : (value) {
                                  setSheetState(() {
                                    if (value == true) {
                                      selected.add(id);
                                    } else {
                                      selected.remove(id);
                                    }
                                  });
                                },
                          ),
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${selected.length} selected • ${_money(selectedTotal)}',
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                        ),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: BriskersColors.invoices,
                          ),
                          onPressed: closing || selected.isEmpty
                              ? null
                              : () => closeSelection(sheetContext, setSheetState),
                          icon: const Icon(Icons.lock_outline),
                          label: Text(closing ? 'Closing…' : 'Close selected'),
                        ),
                      ],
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

  Future<void> _showExpensesFromList(Map<String, dynamic> row) async {
    try {
      final offline = BriskersConnectionModeController.instance.forceOffline;
      final cached = await InvoiceExpenseReader().load(
        businessId: widget.businessId,
        documentId: row['id'].toString(),
        jobId: row['job_id']?.toString(),
        offline: offline,
        fetchRemote: () => _api.documentExpenses(widget.businessId, row['id'].toString()),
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
            title: Text(tr('noRelatedExpenses')),
            content: Text(
              (row['job_number']?.toString() ?? '').isEmpty
                  ? 'There are no expenses linked to this invoice.'
                  : 'There are no expenses linked to this invoice or its job.',
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('OK'),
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
            height: MediaQuery.sizeOf(sheetContext).height * 0.68,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      tr('viewExpenses'),
                      style: const TextStyle(
                        color: BriskersColors.expenses,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: ListView.separated(
                    itemCount: expenses.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final expense = expenses[index];
                      final id = expense['id']?.toString() ?? '';
                      final vendor = expense['vendor']?.toString() ?? 'Expense';
                      final category = expense['category']?.toString() ?? '';
                      final date =
                          expense['transaction_date']?.toString() ?? '';
                      final scope = expense['scope']?.toString() ?? 'invoice';
                      final jobNumber = expense['job_number']?.toString() ?? '';
                      final scopeLabel = scope == 'invoice'
                          ? tr('invoiceLinked')
                          : (jobNumber.isEmpty
                                ? tr('jobExpense')
                                : '${tr('jobLabel')} $jobNumber');
                      final income =
                          expense['direction']?.toString() == 'income';

                      final expenseColor = income
                          ? const Color(0xFF169B62)
                          : BriskersColors.expenses;

                      return ListTile(
                        leading: CircleAvatar(
                          backgroundColor: expenseColor.withValues(alpha: 0.14),
                          child: Icon(
                            income ? Icons.south_west : Icons.north_east,
                            color: expenseColor,
                          ),
                        ),
                        title: Text(
                          vendor,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (category.isNotEmpty)
                              Text(
                                category,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15.5,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                              ),
                            Text(
                              <String>[
                                if (scopeLabel.isNotEmpty) scopeLabel,
                                if (date.isNotEmpty) date,
                              ].join(' • '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14.5,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                        trailing: Text(
                          '${income ? '+' : '-'}${_money(expense['amount'])}',
                          style: TextStyle(
                            color: expenseColor,
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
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
                                      roleCode: widget.roleCode,
                                      canDeleteTransaction: widget.isOwner && widget.roleCode == 'owner',
                                      cachedDetail: offline
                                          ? Map<String, dynamic>.from(expense)
                                          : null,
                                    ),
                                  ),
                                );
                                await _load();
                              },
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

  Future<void> _createBlankInvoice() async {
    if (_estimate || !(widget.isOwner || widget.canManageExpenses)) return;

    final invoiceId = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => BlankInvoiceSetupScreen(
          businessId: widget.businessId,
          initialCustomerId: widget.customerId,
          initialCustomerName: widget.customerName,
          initialVehicles: widget.customerVehicles,
        ),
      ),
    );
    if (!mounted || invoiceId == null || invoiceId.isEmpty) return;

    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => JobDocumentScreen(
          sharedBottomNavigationBar: widget.detailBottomNavigationBar ??
              widget.sharedBottomNavigationBar,
          roleCode: widget.roleCode,
          businessId: widget.businessId,
          documentId: invoiceId,
          isOwner: widget.isOwner,
          canManageExpenses: widget.canManageExpenses,
          freshlyCreated: true,
          initialAction: 'edit',
        ),
      ),
    );
    if (mounted) unawaited(_load());
  }

  Future<void> _createStandaloneEstimate() async {
    if (!widget.isOwner && !widget.canManageExpenses) return;
    final documentId = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => BlankInvoiceSetupScreen(
          businessId: widget.businessId,
          kind: 'estimate',
          initialCustomerId: widget.customerId,
          initialCustomerName: widget.customerName,
          initialVehicles: widget.customerVehicles,
        ),
      ),
    );
    if (!mounted) return;
    if (documentId != null && documentId.isNotEmpty) {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => JobDocumentScreen(
          sharedBottomNavigationBar: widget.detailBottomNavigationBar ??
              widget.sharedBottomNavigationBar,
            roleCode: widget.roleCode,
            businessId: widget.businessId,
            documentId: documentId,
            isOwner: widget.isOwner,
            canManageExpenses: widget.canManageExpenses,
          ),
        ),
      );
    }
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_rows != null) {
      NavigationContentTiming.contentVisible(
        _estimate ? 'estimates' : 'invoices',
        context: context,
        source: _serverRows == null ? 'local-or-retained' : 'server-or-retained',
      );
    }
    final selectedLabel = _futureDatedOnly
        ? 'Future-dated'
        : (_selectedStatus == null
              ? tr('all')
              : _localizedStatusLabel(_selectedStatus!));
    final accent = BriskersPageAccent.of(context) ??
        (_estimate ? BriskersColors.estimates : BriskersColors.invoices);
    final scopedRows = _sortedRows
        .where((row) => widget.customerId == null ||
            row['customer_id']?.toString() == widget.customerId)
        .where(_matchesExpenseScope).toList();
    final dateRows = _scopeExpenseReviewDates(scopedRows).where((row) {
      if (!_withoutExpenses) return true;
      final id = row['id']?.toString();
      return !_expenseReviewDismissed.contains(id) &&
          (_expenseReviewItems?[id]?.isNotEmpty ?? false);
    }).toList();
    final visible = _visibleRows(dateRows);

    return StaleKeyboardInsetGuard(
      child: Scaffold(
      backgroundColor: Colors.white,
      appBar: _withoutExpenses
          ? AppBar(title: const Text('Review Missing Expenses'),
              backgroundColor: accent.withValues(alpha: 0.08))
          : widget.customerId != null
          ? AppBar(
              title: Text(widget.customerName?.trim().isNotEmpty == true
                  ? widget.customerName! : _title,
                  style: TextStyle(color: accent, fontWeight: FontWeight.w800)),
              backgroundColor: accent.withValues(alpha: 0.08),
            )
          : widget.showAppBar
          ? AppBar(
              automaticallyImplyLeading: false,
              toolbarHeight: 78,
              titleSpacing: 10,
              backgroundColor: accent.withValues(alpha: 0.08),
              title: Row(
                children: [
                  const BriskersLogo(height: 44, maxWidth: 148),
                  const Spacer(),
                  ConnectionHeaderToggle(businessId: widget.businessId),
                ],
              ),
              actions: [
                if (widget.isOwner)
                  const Padding(
                    padding: EdgeInsets.only(right: 12),
                    child: Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Color(0xFFF6EAD5),
                          borderRadius: BorderRadius.all(Radius.circular(999)),
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 5,
                          ),
                          child: Text(
                            'OWNER',
                            style: TextStyle(
                              color: Color(0xFFC47A12),
                              fontWeight: FontWeight.w700,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            )
          : null,
      // The module dock belongs to Shell. Nested customer views may supply
      // their own dock; never reserve bottom space for New Estimate/Invoice.
      // Creation lives beside Search for every view, just like Customers.
      bottomNavigationBar: widget.customerId != null &&
              widget.sharedBottomNavigationBar != null
          ? widget.sharedBottomNavigationBar!
          : _withoutExpenses
          ? widget.sharedBottomNavigationBar
          : widget.showAppBar && _estimate
          ? (widget.sharedBottomNavigationBar ??
                NavigationBar(
                  selectedIndex: 5,
                  labelBehavior:
                      NavigationDestinationLabelBehavior.onlyShowSelected,
                  onDestinationSelected: (index) {
                    final selectDestination =
                        widget.onPrimaryDestinationSelected;
                    if (selectDestination != null) {
                      selectDestination(index);
                      return;
                    }
                    Navigator.of(context).pushReplacement(
                      MaterialPageRoute(
                        builder: (_) => ShellScreen(
                          businessId: widget.businessId,
                          businessName: widget.businessName,
                          roleCode: widget.roleCode,
                          initialIndex: index,
                        ),
                      ),
                    );
                  },
                  destinations: const [
                    NavigationDestination(
                      icon: Icon(Icons.dashboard_outlined),
                      label: 'Home',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.people_outline),
                      label: 'Customers',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.calendar_month_outlined),
                      label: 'Schedule',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.build_outlined),
                      label: 'Jobs',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.receipt_long_outlined),
                      label: 'Invoices',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.more_horiz),
                      label: 'More',
                    ),
                  ],
                ))
          : null,

      // Float above the list, matching Customers. No opaque toolbar or
      // inline New control beside Search. Keep the Shell dock untouched.
      floatingActionButton: !_withoutExpenses && (widget.isOwner || widget.canManageExpenses) &&
              MediaQuery.viewInsetsOf(context).bottom == 0
          ? FloatingActionButton.extended(
              heroTag: _estimate ? 'estimates-quick-create' : 'invoices-quick-create',
              tooltip: _estimate ? 'New Estimate' : 'New Invoice',
              onPressed: _estimate ? _createStandaloneEstimate : _createBlankInvoice,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              backgroundColor: accent,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add),
              label: const Text('New',
                  style: TextStyle(fontWeight: FontWeight.w800)),
            )
          : null,
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,

      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 100),
          itemCount: visible.length + 1,
          itemBuilder: (context, index) {
            if (index > 0) {
              final row = visible[index - 1];
              return _withoutExpenses ? _expenseReviewCard(row) : _documentCard(row);
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
            Row(
              children: [
                if (!_withoutExpenses) ...[
                  Flexible(
                    flex: 3,
                    child: Text(
                      _title,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                      style: Theme.of(context).textTheme.headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w800, color: accent),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                PopupMenuButton<String>(
                  tooltip: 'Filter $_title',
                  onSelected: (value) => _selectStatus(value, dateRows),
                  itemBuilder: (_) => [
                    PopupMenuItem<String>(
                      value: '__all__',
                      child: Row(
                        children: [
                          const Icon(Icons.all_inclusive),
                          const SizedBox(width: 10),
                          Expanded(child: Text(tr('all'))),
                          _menuCount(dateRows.length, alwaysShow: true),
                        ],
                      ),
                    ),
                    if (!_estimate)
                      PopupMenuItem<String>(
                        value: '__future__',
                        child: Row(
                          children: [
                            const Icon(
                              Icons.flag_outlined,
                              color: Color(0xFFB26A00),
                            ),
                            const SizedBox(width: 10),
                            const Expanded(child: Text('Future-dated')),
                            _menuCount(
                              dateRows.where(_hasFutureDateTag).length,
                              alwaysShow: true,
                            ),
                          ],
                        ),
                      ),
                    ..._statuses.map((status) {
                      final count = _statusCount(dateRows, status);
                      return PopupMenuItem<String>(
                        value: status,
                        child: Row(
                          children: [
                            Icon(
                              _statusIcon(status),
                              size: 16,
                              color: _statusColor(status),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(_localizedStatusLabel(status)),
                            ),
                            _menuCount(count),
                          ],
                        ),
                      );
                    }),
                    if (_estimate)
                      PopupMenuItem<String>(
                        value: _otherEstimateStatuses,
                        child: Row(
                          children: [
                            const Icon(Icons.more_horiz),
                            const SizedBox(width: 10),
                            Expanded(child: Text(tr('otherEstimateStatuses'))),
                            const Icon(Icons.chevron_right),
                          ],
                        ),
                      ),
                  ],
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color:
                            (_futureDatedOnly
                                    ? const Color(0xFFB26A00)
                                    : (_selectedStatus == null
                                          ? accent
                                          : _statusColor(_selectedStatus!)))
                                .withValues(alpha: 0.50),
                      ),
                      color:
                          (_futureDatedOnly
                                  ? const Color(0xFFB26A00)
                                  : (_selectedStatus == null
                                        ? accent
                                        : _statusColor(_selectedStatus!)))
                              .withValues(alpha: 0.08),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          selectedLabel,
                          style: TextStyle(
                            color: _futureDatedOnly
                                ? const Color(0xFFB26A00)
                                : (_selectedStatus == null
                                      ? accent
                                      : _statusColor(_selectedStatus!)),
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(width: 3),
                        Icon(
                          Icons.chevron_right,
                          size: 18,
                          color: _futureDatedOnly
                              ? const Color(0xFFB26A00)
                              : (_selectedStatus == null
                                    ? accent
                                    : _statusColor(_selectedStatus!)),
                        ),
                      ],
                    ),
                  ),
                ),
                const Spacer(),
                if (_rows != null)
                  Text(
                    '${tr('total')} ${dateRows.where(_inInvoiceYear).length}',
                    style: TextStyle(
                      color: accent,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
              ],
            ),
            if (!_estimate && widget.isOwner)
              if (widget.customerId == null)
                _invoiceHistorySummary(scopedRows)
              else
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: _closeInvoicesButton(),
                  ),
                ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: SearchBar(
                    key: const ValueKey('persistent-document-search'),
                    controller: _search,
                    focusNode: _searchFocus,
                    hintText: _estimate
                        ? 'Search estimate #, customer, vehicle or date'
                        : 'Search invoice #, customer, job or vehicle',
                    leading: const Icon(Icons.search),
                    trailing: [
                      if (_search.text.isNotEmpty)
                        IconButton(
                          tooltip: 'Clear',
                          onPressed: () {
                            _search.clear();
                            setState(() {});
                          },
                          icon: const Icon(Icons.close),
                        ),
                    ],
                    onChanged: (_) => setState(() {}),
                  ),
                ),

              ],
            ),
            if (!_withoutExpenses) const ListInteractionHint(),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            const SizedBox(height: 10),
            if (_withoutExpenses && _expenseIndexUnavailable)
              const Padding(
                padding: EdgeInsets.all(18),
                child: Text('Saved expense links could not be read. Pull to refresh.'),
              )
            else if (_rows == null || (_withoutExpenses && (_expenseIndex == null || _expenseReviewItems == null)))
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
                    _withoutExpenses
                        ? 'No missing expense suggestions match these filters.'
                        : _futureDatedOnly
                        ? 'No future-dated invoices found. Refresh to check for updates.'
                        : 'No ${_title.toLowerCase()} in this status.',
                  ),
                ),
              )
              ],
            );
          },
        ),
      ),
      ),
    );
  }

  Widget _expenseReviewCard(Map<String, dynamic> row) {
    final id = row['id'].toString();
    final number = row['document_number']?.toString().trim() ?? '';
    final customer = row['customer_name']?.toString().trim() ?? '';
    final items = _expenseReviewItems?[id]?.join(', ') ?? '';
    final invoiceLabel = number.isEmpty ? 'Invoice' : '#$number';
    return Card(
      key: ValueKey('expense-review-$id'),
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: const BoxDecoration(
          border: Border(left: BorderSide(color: BriskersColors.expenses, width: 3)),
        ),
        padding: const EdgeInsets.fromLTRB(10, 4, 10, 5),
        child: Column(children: [
          Semantics(
            button: true,
            child: InkWell(
              key: ValueKey('expense-review-open-$id'),
              borderRadius: BorderRadius.circular(8),
              onTap: () => _open(row, initialTab: 'items'),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(children: [
                  Text(invoiceLabel, style: const TextStyle(
                    color: BriskersColors.invoices, fontSize: 16,
                    fontWeight: FontWeight.w800, decoration: TextDecoration.underline,
                  )),
                  const SizedBox(width: 8),
                  Flexible(
                    flex: 3,
                    child: Text(
                      customer.isEmpty ? 'Customer' : customer,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 4,
                    child: Text(
                      items,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, color: BriskersColors.secondaryText),
                    ),
                  ),
                ]),
              ),
            ),
          ),
          const Divider(height: 1),
          const SizedBox(height: 10),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: () => _dismissExpenseReview(id),
                  child: const Text('Dismiss'),
                ),
                if (widget.canManageExpenses)
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: BriskersColors.destructive),
                    onPressed: () => _open(row, initialTab: 'expenses'),
                    child: const Text('Add expense'),
                  ),
              ],
            ),
          ),
        ]),
      ),
    );
  }

  Widget _documentCard(Map<String, dynamic> row) {
    final status = _invoiceStage(row);
    final statusLabel = _localizedStatusLabel(status);
    final color = _statusColor(status);
    final number = row['document_number']?.toString() ?? '';
    final customer = row['customer_name']?.toString() ?? '';

    final documentTitle = (row['title'] ?? row['job_title'])?.toString().trim() ?? '';
    final estimateDescription = _estimate
        ? (row['_estimate_list_description']?.toString().trim() ??
            estimateListDescription(row))
        : '';
    final vehicle = row['vehicle']?.toString() ?? '';
    final jobNumber = row['job_number']?.toString() ?? '';
    final documentDate = _shortDate(row['document_date']);
    final displayNumber = _estimate
        ? LocalEstimateNumber.existing(number) ?? ''
        : number.isEmpty || number.toUpperCase().startsWith('I-') ? number : 'I-$number';

    if (!_estimate) {
      final total=num.tryParse(row['total_amount']?.toString()??'');
      final jobId = row['job_id']?.toString().trim() ?? '';
      return JobListApprovedCard(
        invoiceFirst: true,
        job:{'status_color':'#${color.toARGB32().toRadixString(16).substring(2)}'},
        number:jobNumber,customer:customer,invoiceNumber:number,vehicle:vehicle,
        description:row['_estimate_list_description']?.toString() ?? estimateListDescription(row),mechanic:'',employee:'',mechanicMinutes:null,progress:null,
        statusControl:ApprovedListStatusBadge(label:statusLabel,color:color,icon:status=='Closed'||status=='Paid'?Icons.check_circle_outline:status=='Void'?Icons.block:Icons.receipt_long_outlined),
        financialSummary:const SizedBox.shrink(),
        footer:Wrap(alignment:WrapAlignment.spaceBetween,spacing:8,runSpacing:2,children:[
          Text(total==null?'Total: unavailable':'Total: ${_money(total)}',style:const TextStyle(fontWeight:FontWeight.w800,fontSize:14)),
          Text([for(final person in (_mechanicHours[row['job_id']]??const <String,int>{}).entries) '${person.key} · ${(person.value/60).toStringAsFixed(1)} hrs',documentDate,if(_hasFutureDateTag(row))'Future-dated'].where((s)=>s.isNotEmpty).join('  |  '),style:const TextStyle(color:Color(0xFF526171),fontSize:13,fontWeight:FontWeight.w700)),
          if(row['customer_problem_flag']==true)const Icon(Icons.flag,color:Colors.red,size:18),
        ]),
        onOpen:()=>_open(row),onLongPress:()=>_showDocumentActions(row),
        onOpenJob: jobId.isEmpty ? null : () => _openLinkedJob(jobId),
      );
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 9),
      color: Color.alphaBlend(
        color.withValues(alpha: 0.08),
        Colors.white,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _open(row),
        onLongPress: () => _showDocumentActions(row),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
              // Restore the circular document/status picture used by the
              // approved Invoice/Estimate card design. This visual indicator
              // is not a substitute for separately saved attachment photos.
              CircleAvatar(
                radius: 21,
                backgroundColor: color.withValues(alpha: 0.13),
                child: Icon(
                  _estimate
                      ? Icons.request_quote_outlined
                      : Icons.receipt_long_outlined,
                  color: color,
                  size: 22,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (displayNumber.isNotEmpty) ...[
                          Text(
                            displayNumber,
                            style: const TextStyle(
                              fontSize: 17.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(width: 10),
                        ],
                        Expanded(
                          child: Text(
                            customer,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 17.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (row['customer_problem_flag'] ==
                            true) ...[
                          const SizedBox(width: 5),
                          const Icon(
                            Icons.flag,
                            color: Colors.red,
                            size: 18,
                          ),
                        ],
                      ],
                    ),
                    if (documentTitle.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        documentTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    if (estimateDescription.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        estimateDescription,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w400,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 3),
                    if (_estimate && displayNumber.isEmpty)
                      const Text('Number correction required',
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12)),
                    if (vehicle.isNotEmpty)
                      Text(
                        vehicle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Theme.of(context)
                              .colorScheme
                              .onSurfaceVariant,
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    if (_hasFutureDateTag(row)) ...[
                      const SizedBox(height: 4),
                      const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.flag_outlined,
                            size: 14,
                            color: Color(0xFFB26A00),
                          ),
                          SizedBox(width: 4),
                          Text(
                            'Future-dated',
                            style: TextStyle(
                              color: Color(0xFFB26A00),
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (jobNumber.isNotEmpty ||
                        documentDate.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        <String>[
                          if (jobNumber.isNotEmpty)
                            '${tr('jobLabel')} $jobNumber',
                          if (documentDate.isNotEmpty) documentDate,
                        ].join(' • '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Theme.of(context)
                              .colorScheme
                              .onSurfaceVariant,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 98,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Text(
                        _money(row['total_amount']),
                        style: const TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(height: 5),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.11),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          statusLabel,
                          style: TextStyle(
                            color: color,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
                ],
              ),
              const SizedBox(height: 3),
              Align(
                alignment: Alignment.centerRight,
                child: Text(
                  tr('longPressForOptions'),
                  style: const TextStyle(fontSize: 10.5, color: Color(0xFF64748B)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionSectionLabel extends StatelessWidget {
  const _ActionSectionLabel(this.label);
  final String label;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 10, 16, 5),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Text(
        label.toUpperCase(),
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
          fontSize: 14,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          letterSpacing: 0.45,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}
