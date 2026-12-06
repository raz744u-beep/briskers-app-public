import '../../core/formatters.dart';
import '../../widgets/amount_calculator_dialog.dart';
import '../../services/offline_financial_write_service.dart';
import '../../core/supabase_config.dart';
import '../../services/local_recurring_expense_edit.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart' hide showDialog, showModalBottomSheet;
import 'package:flutter/services.dart' show MethodChannel;

import '../../core/module_modal_theme.dart';

import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:saf/saf.dart';

import '../../core/briskers_colors.dart';
import '../../core/connection_mode.dart';
import '../../core/navigation_content_timing.dart';
import '../../services/briskers_api.dart';
import '../../services/warranty_receipt_reporting.dart';
import '../../services/local_attachment_cache.dart';
import '../../services/local_financial_cache.dart';
import '../../services/device_owner_authorization.dart';
import '../../services/expenseiq_local_photo_sync.dart';
import '../../services/offline_invoice_finalization.dart';
import '../../services/offline_recurring_repository.dart';
import '../../services/recurring_financial_projection.dart';
import '../../local/local_database_provider.dart';
import '../../services/local_payroll_repository.dart';
import '../payroll/owner_payroll_connection.dart';
import '../payroll/payroll_payment_correction.dart';
import 'expense_entry_screen.dart';
import 'transaction_recurring_dialog.dart';
import '../settings/offline_recurring_screen.dart';
import '../jobs/job_document_screen.dart';
import '../../core/recurring_schedule_status.dart';

/// True for Android SAF folder grants that can be restored by user selection.
@visibleForTesting
bool expensePhotoNeedsFolderPermission(Object error) {
  final message = error.toString().toLowerCase();
  return message.contains('safpermissionexception') ||
      message.contains('permission denial') ||
      message.contains('securityexception');
}

/// Bottom-sheet useSafeArea does not protect Android system navigation.
@visibleForTesting
double expenseEditSheetBottomInset({
  required double keyboardInset,
  required double systemNavigationInset,
}) =>
    (keyboardInset > 0 ? keyboardInset : systemNavigationInset) + 16;

@visibleForTesting
double expenseEditSheetHeight({
  required double screenHeight,
  required double bottomInset,
}) {
  final available = (screenHeight - bottomInset - 32)
      .clamp(0.0, screenHeight);
  return (screenHeight * 0.82).clamp(0.0, available).toDouble();
}

class ExpenseDetailScreen extends StatefulWidget {
  const ExpenseDetailScreen({
    super.key,
    required this.businessId,
    required this.transactionId,
    this.roleCode,
    this.allowRecurring = true,
    this.canDeleteTransaction = false,
    this.cachedDetail,
    this.payrollDisplayName,
    this.api = const BriskersApi(),
    this.financialCache,
    this.localPhotoSync,
    this.receiptReporting,
    this.localPhotoReader,
    this.onChanged,
    this.recurringRepository,
  });

  final VoidCallback? onChanged;
  final String businessId;
  final String transactionId;
  final String? roleCode;
  final bool allowRecurring;
  final bool canDeleteTransaction;
  final Map<String, dynamic>? cachedDetail;
  final String? payrollDisplayName;
  final BriskersApi api;
  final LocalFinancialCache? financialCache;
  final ExpenseIqLocalPhotoSync? localPhotoSync;
  final WarrantyReceiptReporting? receiptReporting;
  final Future<Uint8List> Function(String uri)? localPhotoReader;
  final OfflineRecurringRepository? recurringRepository;

  @override
  State<ExpenseDetailScreen> createState() => _ExpenseDetailScreenState();
}

class _ExpenseDetailScreenState extends State<ExpenseDetailScreen>
    with ModuleModalState<ExpenseDetailScreen> {
  @override
  Color get modalAccent => BriskersColors.expenses;
  BriskersApi get _api => widget.api;

  void _openLinkedInvoice(String documentId) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => JobDocumentScreen(
          businessId: widget.businessId,
          documentId: documentId,
          isOwner: widget.roleCode == 'owner',
          roleCode: widget.roleCode,
          canManageExpenses: const {'owner', 'manager', 'office'}
              .contains(widget.roleCode),
        ),
      ),
    );
  }
  final _picker = ImagePicker();
  static const _expenseIqChannel = MethodChannel('com.briskers/expenseiq');
  late LocalAttachmentCache _attachmentCache;
  late LocalFinancialCache _localFinancial;
  late ExpenseIqLocalPhotoSync _localExpenseIq;
  Map<String, dynamic>? _localExpenseIqPhoto;

  Map<String, dynamic>? _detail;
  RecurringRow? _sourceSchedule;
  bool _loading = true;
  bool _canDeleteRecords = false;
  bool _canDeleteSavedReceipts = false;
  Set<String> _removedReceiptIds = const {};
  bool _canEditPayrollAccount = false;
  Map<String, dynamic>? _linkedPayrollPayment;
  bool _uploading = false;
  bool _reconnectingPhoto = false;
  String? _deletingAttachmentId;
  bool _busy = false;
  String? _error;
  final Map<String, Future<String>> _attachmentUrls = {};
  final Map<String, Future<File?>> _attachmentFiles = {};
  final Map<String, Future<Uint8List>> _localPhotoBytes = {};
  int _loadGeneration = 0;
  int _recordGeneration = 0;
  bool _hasAuthoritativeDetail = false;
  String _detailSource = 'preview';
  final Set<Timer> _readDeadlines = {};

  Future<T> _boundedRead<T>(Future<T> operation) {
    final result = Completer<T>();
    late Timer deadline;
    void finish() {
      deadline.cancel();
      _readDeadlines.remove(deadline);
    }
    deadline = Timer(const Duration(seconds: 15), () {
      finish();
      if (!result.isCompleted) {
        result.completeError(TimeoutException('Expense read timed out. Saved local records remain available.'));
      }
    });
    _readDeadlines.add(deadline);
    unawaited(operation.then<void>((value) {
      finish();
      if (!result.isCompleted) result.complete(value);
    }, onError: (Object error, StackTrace stack) {
      finish();
      if (!result.isCompleted) result.completeError(error, stack);
    }));
    return result.future;
  }

  void _cancelReadDeadlines() {
    for (final timer in _readDeadlines) {
      timer.cancel();
    }
    _readDeadlines.clear();
  }

  @override
  void dispose() {
    _cancelReadDeadlines();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _initializeRecord();
  }

  @override
  void didUpdateWidget(covariant ExpenseDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.businessId != widget.businessId ||
        oldWidget.transactionId != widget.transactionId ||
        oldWidget.api != widget.api ||
        oldWidget.allowRecurring != widget.allowRecurring ||
        oldWidget.canDeleteTransaction != widget.canDeleteTransaction ||
        oldWidget.recurringRepository != widget.recurringRepository ||
        oldWidget.financialCache != widget.financialCache ||
        oldWidget.localPhotoSync != widget.localPhotoSync ||
        oldWidget.receiptReporting != widget.receiptReporting ||
        oldWidget.localPhotoReader != widget.localPhotoReader) {
      _initializeRecord();
    }
  }

  void _initializeRecord() {
    _cancelReadDeadlines();
    // Also invalidates every old response when Flutter reuses this State for
    // another transaction or business, including an A -> B -> A navigation.
    _loadGeneration++;
    _recordGeneration++;
    _attachmentCache = LocalAttachmentCache(api: _api);
    _localFinancial = widget.financialCache ?? LocalFinancialCache();
    _localExpenseIq = widget.localPhotoSync ?? ExpenseIqLocalPhotoSync();
    _detail = null;
    _sourceSchedule = null;
    _localExpenseIqPhoto = null;
    _attachmentUrls.clear();
    _attachmentFiles.clear();
    _localPhotoBytes.clear();
    _loading = true;
    _hasAuthoritativeDetail = false;
    _canDeleteRecords = false;
    _canDeleteSavedReceipts = false;
    _removedReceiptIds = const {};
    _canEditPayrollAccount = false;
    _linkedPayrollPayment = null;
    _uploading = false;
    _reconnectingPhoto = false;
    _deletingAttachmentId = null;
    _busy = false;
    _error = null;
    final cached = widget.cachedDetail;
    final offline = BriskersConnectionModeController.instance.forceOffline;
    if (cached != null && LocalFinancialCache.matchesTransaction(
        cached, widget.businessId, widget.transactionId)) {
      _loadCached(cached, offline: offline);
    } else if (offline) {
      unawaited(_loadOffline());
    } else {
      unawaited(_load());
    }
    if (widget.allowRecurring && widget.canDeleteTransaction) {
      unawaited(_loadSourceSchedule());
    }
  }

  bool _isCurrent(int generation) => mounted && generation == _loadGeneration;

  Map<String, dynamic> _normalizedDetail(Map<String, dynamic> raw) {
    if (!LocalFinancialCache.matchesTransaction(
        raw, widget.businessId, widget.transactionId)) {
      throw StateError('Expense identity differs from the selected record. No changes were made.');
    }
    return {
      ...raw,
      'date': raw['date'] ?? raw['transaction_date'],
      'attachments': raw['attachments'] ?? const <dynamic>[],
    };
  }

  Future<Map<String, dynamic>> _withReceiptReporting(
    Map<String, dynamic> raw, {
    required String businessId,
    required String transactionId,
  }) async {
    try {
      final reporting =
          widget.receiptReporting ?? WarrantyReceiptReporting(api: _api);
      return (await reporting.enrich(businessId, [
        {...raw, 'id': transactionId},
      ], refresh: false)).single;
    } catch (_) {
      return WarrantyReceiptReporting.unverified(raw);
    }
  }

  Future<void> _loadOffline() async {
    final generation = ++_loadGeneration;
    final businessId = widget.businessId;
    final transactionId = widget.transactionId;
    final summary = widget.cachedDetail;
    _canDeleteRecords = false;
    _canDeleteSavedReceipts = false;
    _canEditPayrollAccount = false;
    _linkedPayrollPayment = null;
    unawaited(_loadLocalExpenseIqPhoto(generation));
    try {
      final saved = await _localFinancial.loadTransactionDetail(
        businessId,
        transactionId,
      );
      if (!mounted || !_isCurrent(generation)) return;
      final rawDetail = saved ?? summary;
      if (rawDetail == null) {
        setState(() {
          _loading = false;
          _error =
              'This expense has not been cached on this device. '
              'Open it while online first to make it available offline.';
        });
        return;
      }
      final ownerSource = saved == null && widget.canDeleteTransaction
          ? LocalFinancialCache.validatedEditSource(
              (await _localFinancial.loadTransactions(businessId))
                  .where((row) => row['id'] == transactionId).firstOrNull,
              businessId, transactionId,
            )
          : null;
      if (!_isCurrent(generation)) return;
      final detail = _normalizedDetail(ownerSource ?? rawDetail)
        ..['editable'] = saved != null ||
            (ownerSource != null && !LocalFinancialCache.requiresOwnerAccountEdit(ownerSource))
        ..['deletable'] = LocalFinancialCache.canVoidSavedExpense(saved) &&
            LocalFinancialCache.validatedEditSource(saved, businessId, transactionId) != null;
      setState(() {
        _detail = detail;
        _detailSource = saved == null ? 'preview' : 'local';
        _loading = false;
        _error = null;
      });
      unawaited(_enrichVisibleExpense(detail, generation));
      unawaited(_loadPayrollAccountPermission(generation));
      if (widget.canDeleteTransaction &&
          await DeviceOwnerAuthorization.instance.isSavedOwner(businessId) &&
          _isCurrent(generation)) {
        setState(() {
          _canDeleteRecords = detail['deletable'] == true;
          _canDeleteSavedReceipts = saved != null && detail['direction'] == 'expense';
        });
      }
    } catch (error) {
      if (!mounted || !_isCurrent(generation)) return;
      setState(() {
        _loading = false;
        _error = 'Offline expense details unavailable: $error';
      });
    }
  }

  // Paint the tapped list row without waiting for disk or network. A list
  // summary or online disk fallback never grants mutation permissions.
  void _loadCached(Map<String, dynamic> summary, {bool offline = false}) {
    _detailSource = 'preview';
    _detail = _normalizedDetail(summary)
      ..['editable'] = false
      ..['deletable'] = false;
    _loading = false;
    _error = null;
    _canDeleteRecords = false;
    _canEditPayrollAccount = false;
    _linkedPayrollPayment = null;
    if (offline) {
      unawaited(_loadOffline());
    } else {
      unawaited(_load(hydrateLocal: true));
    }
  }

  Future<void> _loadLocalPreview(
    int generation, Future<Map<String, dynamic>?> savedDetail,
  ) async {
    try {
      final saved = await savedDetail;
      if (!_isCurrent(generation) || _hasAuthoritativeDetail || saved == null) {
        return;
      }
      final detail = _normalizedDetail(saved)
        ..['editable'] = saved['recurring_engine_owned'] == true
        ..['deletable'] = false;
      setState(() {
        _detail = detail;
        _detailSource = 'local';
        _loading = false;
      });
      unawaited(_enrichVisibleExpense(detail, generation));
      unawaited(_loadPayrollAccountPermission(generation));
    } catch (_) {
      // Keep the already visible list summary if local storage is unavailable.
    }
  }

  Future<void> _enrichVisibleExpense(
    Map<String, dynamic> raw,
    int generation,
  ) async {
    final enriched = await _withReceiptReporting(
      raw,
      businessId: widget.businessId,
      transactionId: widget.transactionId,
    );
    if (!_isCurrent(generation) || !identical(_detail, raw)) return;
    setState(() {
      // Reporting only owns this projection. It must never restore old
      // attachments, values, or permissions after a newer detail/action.
      _detail = {...raw}
        ..remove('reporting_amount')
        ..remove('reporting_processor_fee')
        ..remove('reporting_status');
      for (final key in const [
        'reporting_amount',
        'reporting_processor_fee',
        'reporting_status',
      ]) {
        if (enriched.containsKey(key)) _detail![key] = enriched[key];
      }
    });
  }

  bool _hasPendingPayrollChange(Map<String, dynamic>? expense) =>
      expense?['payroll_amount_pending'] == true ||
      expense?['sync_state'] == 'reversed' ||
      (expense?['payroll_operation_id'] != null && expense?['sync_state'] == 'pending');

  Future<void> _load({bool hydrateLocal = true}) async {
    if (_hasPendingPayrollChange(_detail) ||
        _hasPendingPayrollChange(widget.cachedDetail) ||
        widget.cachedDetail?['recurring_engine_owned'] == true ||
        _detail?['recurring_engine_owned'] == true ||
        widget.transactionId.startsWith('local-recurring-')) {
      await _loadOffline();
      return;
    }
    if (BriskersConnectionModeController.instance.forceOffline) {
      await _loadOffline();
      return;
    }
    final generation = ++_loadGeneration;
    final businessId = widget.businessId;
    final transactionId = widget.transactionId;
    final api = _api;
    setState(() {
      _canDeleteRecords = false;
      _canDeleteSavedReceipts = false;
    });
    unawaited(_loadRemovedReceipts(generation));
    unawaited(_loadLocalExpenseIqPhoto(generation));
    final localPreview = hydrateLocal
        ? _localFinancial.loadTransactionDetail(businessId, transactionId) : null;
    if (localPreview != null) unawaited(_loadLocalPreview(generation, localPreview));
    try {
      final rawDetail = Map<String, dynamic>.from(
        await _boundedRead(api.transactionDetail(businessId, transactionId)),
      );
      if (!_isCurrent(generation) ||
          BriskersConnectionModeController.instance.forceOffline) {
        return;
      }
      if (_detail?['recurring_engine_owned'] == true) return;
      if (LocalFinancialCache.requiresOwnerAccountEdit(rawDetail)) {
        final saved = await (localPreview ??
            _localFinancial.loadTransactionDetail(businessId, transactionId))
            .catchError((Object _) => null);
        if (!_isCurrent(generation) || BriskersConnectionModeController.instance.forceOffline) return;
        if (_hasPendingPayrollChange(saved)) {
          await _loadOffline();
          return;
        }
      }
      final detail = _normalizedDetail(rawDetail);
      setState(() {
        _detail = detail;
        _detailSource = 'server';
        // A metadata refresh must not invalidate in-flight thumbnail URLs.
        // Each URL is already keyed by storage bucket + object key; a newly
        // uploaded/replaced photo naturally uses a different key.
        _hasAuthoritativeDetail = true;
        _loading = false;
        _error = null;
      });
      unawaited(_enrichVisibleExpense(detail, generation));
      unawaited(_loadDeletePermission(generation, api, businessId));
      unawaited(
        _cacheExpenseDetail(rawDetail, generation, businessId, transactionId)
            .then((_) => _loadPayrollAccountPermission(generation)),
      );
    } catch (error) {
      if (!mounted || !_isCurrent(generation)) return;
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  Future<void> _loadDeletePermission(
    int generation,
    BriskersApi api,
    String businessId,
  ) async {
    try {
      final permissions = await api.myPermissions(businessId);
      if (!_isCurrent(generation) ||
          BriskersConnectionModeController.instance.forceOffline) {
        return;
      }
      setState(
        () => _canDeleteRecords = permissions.contains('records.delete'),
      );
    } catch (_) {
      // Permission-dependent actions remain disabled.
    }
  }

  Future<void> _cacheExpenseDetail(
    Map<String, dynamic> rawDetail,
    int generation,
    String businessId,
    String transactionId,
  ) async {
    try {
      if (!mounted || !_isCurrent(generation)) return;
      // Warm the actual receipt files immediately, in parallel with saving
      // metadata to SQLite. Previously the image download could not begin
      // until the detail save finished, adding a visible delay.
      final attachments = List<dynamic>.from(
        rawDetail['attachments'] ?? const [],
      ).whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      if (!BriskersConnectionModeController.instance.forceOffline &&
          attachments.isNotEmpty) {
        unawaited(_prefetchLocalAttachments(attachments, generation)
            .catchError((Object _) {}));
      }
      await _localFinancial.saveTransactionDetail(
        businessId,
        transactionId,
        rawDetail,
      );
      // Do not clear _attachmentFiles after warming. Active thumbnails should
      // never be forced to re-check the same cache or lose an already-painted
      // image simply because background photo work finished.
    } catch (_) {
      // Saving a local copy or warming receipt thumbnails is best-effort.
    }
  }

  Future<void> _loadLocalExpenseIqPhoto(int generation) async {
    try {
      final photo = await _localExpenseIq.localForExpense(
        widget.businessId,
        widget.transactionId,
      );
      if (_isCurrent(generation)) {
        setState(() => _localExpenseIqPhoto = photo);
      }
    } catch (_) {
      // Online receipt view remains available.
    }
  }

  Future<void> _loadRemovedReceipts(int generation) async {
    try {
      final removed = await _localFinancial.removedReceiptIds(
        widget.businessId, widget.transactionId,
      );
      if (_isCurrent(generation) && removed.isNotEmpty) {
        setState(() => _removedReceiptIds = removed);
      }
    } catch (_) {
      // A read failure does not grant receipt mutation rights.
    }
  }

  void _showOriginalPhotoError(Object error) {
    if (!mounted) return;
    final needsGrant = expensePhotoNeedsFolderPermission(error);
    final message = needsGrant
        ? 'Android no longer allows Briskers to read the original photo. '
          'The file may still be in ExpenseIQ/photos.'
        : 'This original receipt could not be opened. '
          'It may still be in your ExpenseIQ/photos folder.';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      action: Platform.isAndroid && _localExpenseIqPhoto != null
          ? SnackBarAction(
              label: 'Reconnect',
              onPressed: () => unawaited(_reconnectOriginalPhotoFolder()),
            )
          : null,
    ));
  }

  /// Ask Android to grant the original folder again. This intentionally does
  /// NOT call the cloud importer, upload queue, or financial write API.
  Future<void> _reconnectOriginalPhotoFolder() async {
    if (!Platform.isAndroid || _reconnectingPhoto) return;
    final photo = _localExpenseIqPhoto;
    final filename = photo?['filename']?.toString() ?? '';
    final previousUri = photo?['source_uri']?.toString() ?? '';
    if (filename.isEmpty) {
      _showOriginalPhotoError(StateError('Original receipt reference missing.'));
      return;
    }
    final generation = _loadGeneration;
    setState(() => _reconnectingPhoto = true);
    try {
      final picked = await _expenseIqChannel.invokeMethod<Map<dynamic, dynamic>>(
        'reconnectExpenseIqPhoto', {'filename': filename},
      );
      if (!_isCurrent(generation) || picked == null) return;
      final newFilename = picked['name']?.toString() ?? '';
      final verifiedUri = picked['uri']?.toString() ?? '';
      if (newFilename != filename || verifiedUri.isEmpty) {
        throw StateError(
          'The selected folder does not contain this exact receipt photo.',
        );
      }
      // A new URI must be readable before any saved reference changes.
      final reader = widget.localPhotoReader ?? Saf().readFileBytes;
      final bytes = await reader(verifiedUri);
      if (!_isCurrent(generation)) return;
      if (bytes.isEmpty) throw StateError('The selected photo is empty.');
      await _localExpenseIq.reconnectOriginalPhoto(
        businessId: widget.businessId,
        transactionId: widget.transactionId,
        expectedFilename: filename,
        previousUri: previousUri,
        verifiedUri: verifiedUri,
        verifiedBytes: bytes,
      );
      if (!mounted || !_isCurrent(generation)) return;
      _localPhotoBytes.remove(previousUri);
      _localPhotoBytes.remove(verifiedUri);
      setState(() => _localExpenseIqPhoto = {
            ...photo!,
            'source_uri': verifiedUri,
          });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(
          'Original receipt saved on this phone.',
        )),
      );
    } catch (error) {
      if (mounted && _isCurrent(generation)) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
            'Could not reconnect this original receipt. '
            'Select Internal storage / ExpenseIQ / photos. '
            'No records were changed. $error',
          ),
        ));
      }
    } finally {
      if (_isCurrent(generation)) {
        setState(() => _reconnectingPhoto = false);
      }
    }
  }

  Future<bool> _openLocalExpenseIqPhoto(String uri, {bool reportError = true}) async {
    final generation = _loadGeneration;
    try {
      final bytes = await _readLocalPhoto(uri);
      if (!mounted || !_isCurrent(generation)) return false;
      if (bytes.isEmpty) throw StateError('Original photo is empty.');
      await showDialog<void>(
        context: context,
        builder: (_) => Dialog(
          child: InteractiveViewer(
            minScale: 0.5,
            maxScale: 5,
            child: Image.memory(bytes, fit: BoxFit.contain),
          ),
        ),
      );
      return true;
    } catch (error) {
      if (reportError && mounted && _isCurrent(generation)) {
        _showOriginalPhotoError(error);
      }
      return false;
    }
  }

  Future<Uint8List> _readLocalPhoto(String uri) {
    return _localPhotoBytes.putIfAbsent(uri, () async {
      try {
        return await _localExpenseIq.readOriginalPhoto(
          widget.businessId, widget.transactionId, _localExpenseIqPhoto!,
          reader: widget.localPhotoReader ?? Saf().readFileBytes,
        );
      } catch (_) {
        // A failed read must be retried after folder permission is repaired.
        _localPhotoBytes.remove(uri);
        rethrow;
      }
    });
  }

  // The original is looked up by this exact business + expense. A filename
  // alone must never connect images from separate expenses or ambiguous rows.
  String? _originalPhotoUriFor(Map<String, dynamic> attachment) {
    final photo = _localExpenseIqPhoto;
    if (photo == null) return null;
    final filename = photo['filename']?.toString() ?? '';
    final uri = photo['source_uri']?.toString() ?? '';
    if (filename.isEmpty || uri.isEmpty ||
        attachment['filename']?.toString() != filename ||
        (attachment['transaction_id'] != null &&
         attachment['transaction_id']?.toString() != widget.transactionId)) {
      return null;
    }
    final rows = (_detail?['attachments'] as List? ?? const []).whereType<Map>();
    return rows.where((row) => row['filename']?.toString() == filename).length == 1
        ? uri : null;
  }

  Widget _localExpenseIqReceiptCard() {
    final photo = _localExpenseIqPhoto!;
    final uri = photo['source_uri']?.toString() ?? '';
    final state = photo['state']?.toString() ?? 'pending';
    final canDelete = _canDeleteReceipt(const {});
    return Card(
      child: ListTile(
        leading: FutureBuilder<Uint8List>(
                future: _readLocalPhoto(uri),
                builder: (context, snapshot) => snapshot.hasData
                    ? ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Image.memory(
                          snapshot.data!,
                          width: 50,
                          height: 50,
                          fit: BoxFit.cover,
                        ),
                      )
                    : Icon(
                        snapshot.hasError
                            ? Icons.image_not_supported_outlined
                            : Icons.image_outlined,
                      ),
              ),
        title: Text(photo['filename']?.toString() ?? 'ExpenseIQ photo'),
        subtitle: Text(
          state == 'uploaded'
              ? 'Uploaded previously · original file location saved'
              : state == 'missing'
              ? 'Original file not found'
              : state == 'failed'
              ? 'Upload pending retry'
              : 'Available locally · awaiting sync',
        ),
        trailing: canDelete
            ? IconButton(
                tooltip: 'Delete receipt photo',
                onPressed: _receiptActionBusy ? null : () => _deleteAttachment(const {}),
                color: BriskersColors.destructive,
                icon: const Icon(Icons.delete_outline),
              )
            : const Icon(Icons.zoom_in_outlined),
        onTap: () => _openLocalExpenseIqPhoto(uri),
        onLongPress: canDelete ? () => _showReceiptActions(const {}) : null,
      ),
    );
  }

  String _attachmentCacheKey(Map<String, dynamic> attachment) {
    final bucket = attachment['bucket']?.toString() ?? 'briskers-private';
    final key = attachment['key']?.toString() ?? '';
    return '$bucket|$key';
  }

  Future<String> _attachmentUrl(Map<String, dynamic> attachment) {
    final cacheKey = _attachmentCacheKey(attachment);
    return _attachmentUrls.putIfAbsent(
      cacheKey,
      () => _boundedRead(_api.signedAttachmentUrl(
        attachment['bucket']?.toString() ?? 'briskers-private',
        attachment['key']?.toString() ?? '',
      )),
    );
  }

  Future<void> _prefetchLocalAttachments(
    List<Map<String, dynamic>> attachments,
    int generation,
  ) async {
    final attachmentCache = _attachmentCache;
    final pending = <Future<File?>>[];
    for (final attachment in attachments) {
      if (!_isCurrent(generation) ||
          BriskersConnectionModeController.instance.forceOffline) {
        return;
      }
      final bucket = attachment['bucket']?.toString() ?? 'briskers-private';
      final key = attachment['key']?.toString() ?? '';
      if (key.isEmpty) continue;
      pending.add(attachmentCache.getOrDownload(bucket, key));
      if (pending.length >= 4) {
        await Future.wait(pending);
        pending.clear();
      }
    }
    if (pending.isNotEmpty) await Future.wait(pending);
  }

  Future<File?> _localAttachment(Map<String, dynamic> attachment) {
    final cacheKey =
        '${_attachmentCacheKey(attachment)}|'
        '${attachment['local_file_path'] ?? ''}';
    return _attachmentFiles.putIfAbsent(
      cacheKey,
      () => _findLocalAttachment(attachment),
    );
  }

  Future<File?> _findLocalAttachment(Map<String, dynamic> attachment) async {
    final localPath = attachment['local_file_path']?.toString() ?? '';
    if (localPath.isNotEmpty) {
      final file = File(localPath);
      if (await file.exists()) return file;
    }
    return _attachmentCache.existing(
      attachment['bucket']?.toString() ?? 'briskers-private',
      attachment['key']?.toString() ?? '',
    );
  }

  String _money(Object? raw) {
    final value = num.tryParse(raw?.toString() ?? '') ?? 0;
    return NumberFormat.currency(symbol: '\$').format(value);
  }

  String _mimeType(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }

  Future<void> _addReceipt() async {
    if (_detail?['editable'] != true || _uploading) return;
    final generation = _loadGeneration;
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(
                Icons.camera_alt_outlined,
                color: Color(0xFF167F43),
              ),
              title: const Text('Take photo'),
              onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(
                Icons.photo_library_outlined,
                color: Color(0xFF2468BB),
              ),
              title: const Text('Choose from gallery'),
              onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null || !_isCurrent(generation)) return;

    List<XFile> files = const [];
    if (source == ImageSource.gallery) {
      files = await _picker.pickMultiImage(imageQuality: 92);
    } else {
      final file = await _picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 92,
      );
      if (file != null) files = [file];
    }
    if (files.isEmpty || !_isCurrent(generation)) return;

    final actionGeneration = ++_loadGeneration;
    final recordGeneration = _recordGeneration;
    final businessId = widget.businessId;
    final transactionId = widget.transactionId;
    final api = _api;
    setState(() {
      _uploading = true;
      _error = null;
    });

    try {
      if (_detail?['recurring_engine_owned']==true) {
        await LocalRecurringExpenseEdit.save(businessId,transactionId,{},[
          for(final file in files) {'filename':file.name,'mime_type':_mimeType(file.name),'bytes':await file.readAsBytes()},
        ]);
      } else {
      for (final file in files) {
        if (!_isCurrent(actionGeneration)) return;
        await api.uploadExpensePhoto(
          businessId,
          transactionId,
          filename: file.name,
          mimeType: _mimeType(file.name),
          bytes: await file.readAsBytes(),
        );
      }
      }
      widget.onChanged?.call();
      if (_isCurrent(actionGeneration)) await _load();
    } catch (error) {
      if (_isCurrent(actionGeneration)) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted && recordGeneration == _recordGeneration) {
        setState(() => _uploading = false);
      }
    }
  }

  Future<void> _replaceReceipt(Map<String, dynamic> attachment) async {
    if(_detail?['recurring_engine_owned']==true) { await _addReceipt(); return; }
    final editable = _detail?['editable'] == true;
    final generation = _loadGeneration;
    if (!editable || _uploading || _deletingAttachmentId != null) {
      return;
    }

    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose replacement from gallery'),
              onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Take replacement photo'),
              onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
            ),
          ],
        ),
      ),
    );
    if (source == null || !_isCurrent(generation)) return;

    XFile? file;
    if (source == ImageSource.gallery) {
      file = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 92,
      );
    } else {
      file = await _picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 92,
      );
    }
    if (file == null || !_isCurrent(generation)) return;

    final actionGeneration = ++_loadGeneration;
    final recordGeneration = _recordGeneration;
    final businessId = widget.businessId;
    final transactionId = widget.transactionId;
    final api = _api;
    setState(() {
      _uploading = true;
      _error = null;
    });

    try {
      await api.uploadExpensePhoto(
        businessId,
        transactionId,
        filename: file.name,
        mimeType: _mimeType(file.name),
        bytes: await file.readAsBytes(),
      );

      if (!_isCurrent(actionGeneration)) return;
      final attachmentId = attachment['attachment_id']?.toString() ?? '';
      if (attachmentId.isNotEmpty) {
        await api.archiveExpensePhotoForReplace(
          businessId,
          transactionId,
          attachmentId,
          bucket: attachment['bucket']?.toString() ?? 'briskers-private',
          key: attachment['key']?.toString() ?? '',
        );
      }

      widget.onChanged?.call();
      if (_isCurrent(actionGeneration)) await _load();
    } catch (error) {
      if (_isCurrent(actionGeneration)) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted && recordGeneration == _recordGeneration) {
        setState(() => _uploading = false);
      }
    }
  }

  Future<void> _openAttachment(Map<String, dynamic> attachment) async {
    final generation = _loadGeneration;
    try {
      final originalUri = _originalPhotoUriFor(attachment);
      if (originalUri != null &&
          await _openLocalExpenseIqPhoto(originalUri, reportError: false)) {
        return;
      }
      if (!_isCurrent(generation)) return;
      final local = await _localAttachment(attachment);
      String? url;
      if (!mounted || !_isCurrent(generation)) return;
      if (local == null) {
        if (BriskersConnectionModeController.instance.forceOffline) {
          throw StateError(
            'This receipt photo has not been cached on this device.',
          );
        }
        url = await _attachmentUrl(attachment);
      }
      if (!mounted || !_isCurrent(generation)) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => Dialog(
          insetPadding: const EdgeInsets.all(12),
          child: Stack(
            children: [
              InteractiveViewer(
                minScale: 0.5,
                maxScale: 5,
                child: local != null
                    ? Image.file(local, fit: BoxFit.contain)
                    : Image.network(
                        url!,
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => const SizedBox(
                          height: 300,
                          child: Center(child: Text('Could not load receipt.')),
                        ),
                      ),
              ),
              Positioned(
                right: 4,
                top: 4,
                child: IconButton.filledTonal(
                  onPressed: () => Navigator.pop(dialogContext),
                  icon: const Icon(Icons.close),
                ),
              ),
              if (_canDeleteReceipt(attachment))
                Positioned(
                  right: 4,
                  bottom: 4,
                  child: FilledButton.icon(
                    onPressed: () async {
                      Navigator.pop(dialogContext);
                      if (_isCurrent(generation)) {
                        await _deleteAttachment(attachment);
                      }
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.error,
                    ),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Delete photo'),
                  ),
                ),
            ],
          ),
        ),
      );
    } catch (error) {
      if (_isCurrent(generation)) {
        setState(() => _error = error.toString());
      }
    }
  }

  bool get _receiptActionBusy => _deletingAttachmentId != null || _uploading || _busy;

  bool _canDeleteReceipt(Map<String, dynamic> attachment) {
    final id = LocalFinancialCache.receiptId(attachment);
    if (id.isEmpty) {
      return attachment.isEmpty && _canDeleteSavedReceipts &&
          BriskersConnectionModeController.instance.forceOffline &&
          (_localExpenseIqPhoto?['source_uri']?.toString().isNotEmpty ?? false);
    }
    if (_removedReceiptIds.contains(id)) return false;
    return BriskersConnectionModeController.instance.forceOffline
        ? _canDeleteSavedReceipts
        : _detail?['editable'] == true && _canDeleteRecords;
  }

  Future<void> _showReceiptActions(Map<String, dynamic> attachment) async {
    if (!_canDeleteReceipt(attachment) || _receiptActionBusy) return;
    final generation = _loadGeneration;
    final delete = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListTile(
          leading: const Icon(Icons.delete_outline, color: BriskersColors.destructive),
          title: const Text('Delete receipt photo',
            style: TextStyle(color: BriskersColors.destructive)),
          onTap: () => Navigator.pop(sheetContext, true),
        ),
      ),
    );
    if (delete == true && _isCurrent(generation)) await _deleteAttachment(attachment);
  }

  Future<void> _deleteAttachment(Map<String, dynamic> attachment) async {
    if (!_canDeleteReceipt(attachment) || _receiptActionBusy) return;
    final attachmentId = LocalFinancialCache.receiptId(attachment);
    final generation = _loadGeneration;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete receipt photo?'),
        content: const Text('The photo will be removed from this transaction.'),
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
    if (confirmed != true ||
        !_isCurrent(generation) ||
        !_canDeleteReceipt(attachment) || _receiptActionBusy) {
      return;
    }

    final actionGeneration = ++_loadGeneration;
    final recordGeneration = _recordGeneration;
    final businessId = widget.businessId;
    final transactionId = widget.transactionId;

    setState(() {
      _deletingAttachmentId = attachmentId;
      _error = null;
    });

    try {
      if (BriskersConnectionModeController.instance.forceOffline) {
        final originalUri = attachmentId.isEmpty
            ? (_localExpenseIqPhoto?['source_uri']?.toString())
            : _originalPhotoUriFor(attachment);
        final originalFilename = _localExpenseIqPhoto?['filename']?.toString();
        final grant = await DeviceOwnerAuthorization.instance.authority.authorizeLocal(businessId);
        if (!_isCurrent(actionGeneration)) return;
        await OfflineFinancialWriteService(cache: _localFinancial).removeSavedReceipt(
          businessId, transactionId, attachmentId: attachmentId,
          originalFilename: originalUri == null ? null : originalFilename,
          originalUri: originalUri,
          assertAuthorized: () => grant.assertValid(
            businessId, DeviceOwnerAuthorization.instance.currentIdentity()?.actorId ?? '',
          ),
        );
        if (_isCurrent(actionGeneration)) {
          setState(() {
            if (attachmentId.isNotEmpty) {
              _removedReceiptIds = {..._removedReceiptIds, attachmentId};
            }
            if (originalUri != null) _localExpenseIqPhoto = null;
          });
        }
      } else {
        await _api.deleteExpensePhoto(
          businessId, transactionId, attachmentId,
          bucket: attachment['bucket']?.toString() ?? 'briskers-private',
          key: attachment['key']?.toString() ?? '',
        );
      }
      widget.onChanged?.call();
      if (_isCurrent(actionGeneration)) await _load();
    } catch (error) {
      if (_isCurrent(actionGeneration)) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted && recordGeneration == _recordGeneration) {
        setState(() => _deletingAttachmentId = null);
      }
    }
  }

  bool get _showPayrollAccountAction => widget.canDeleteTransaction &&
      (LocalFinancialCache.requiresOwnerAccountEdit(_detail) ||
       LocalFinancialCache.requiresOwnerAccountEdit(widget.cachedDetail));

  Future<void> _loadPayrollAccountPermission(int generation) async {
    if (!_showPayrollAccountAction) return;
    final allowed = await DeviceOwnerAuthorization.instance
        .canViewSavedOwnerPayroll(widget.businessId);
    if (!_isCurrent(generation)) return;
    setState(() => _canEditPayrollAccount = allowed);
    if (!allowed) return;
    final business = widget.businessId;
    final transaction = widget.transactionId;
    try {
      final payment = await LocalPayrollRepository(localDatabase, business: business, owner: true)
          .paymentForExpense(transaction);
      if (_isCurrent(generation)) setState(() => _linkedPayrollPayment = payment);
    } catch (error) {
      if (_isCurrent(generation)) {
        setState(() => _error = 'Could not check the saved payroll link: $error');
      }
    }
  }

  Future<void> _correctPayrollPayment(PayrollPaymentAction action) async {
    final payment = _linkedPayrollPayment;
    if (payment == null || _busy || !widget.canDeleteTransaction || !_canEditPayrollAccount) return;
    final record = _recordGeneration;
    final business = widget.businessId;
    final correction = await PayrollPaymentCorrection.confirm(
      context, payment, payment['employee_name'] as String, action,
      editAmountPaid: true,
    );
    if (correction == null || !mounted || record != _recordGeneration || _busy) return;
    setState(() => _busy = true);
    try {
      final authority = DeviceOwnerAuthorization.instance.authority;
      final grant = await authority.authorizeSession(business);
      void assertOwner() {
        if (!mounted || record != _recordGeneration || !widget.canDeleteTransaction) {
          throw StateError('The selected expense changed.');
        }
        grant.assertValid(business, grant.actorId);
      }

      if (!mounted || record != _recordGeneration) return;
      assertOwner();
      final connection = await OwnerPayrollConnections.open(context, business, grant);
      await correction.apply(business, grant.actorId, (operation) async {
        assertOwner();
        final proof = await connection.acquire(grant, operation);
        return LocalPayrollRepository(
          localDatabase, business: business, owner: true,
          deviceId: connection.lease.identity.deviceId,
          assertOwnerGrant: assertOwner,
          ownerProof: proof,
        );
      });
      if (!mounted || record != _recordGeneration) return;
      widget.onChanged?.call();
      if (action == PayrollPaymentAction.delete) {
        Navigator.pop(context);
      } else {
        await _loadOffline();
      }
    } catch (error) {
      if (mounted && record == _recordGeneration) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted && record == _recordGeneration) setState(() => _busy = false);
    }
  }

  Future<void> _edit() async {
    final detail = _detail;
    if (detail == null || _busy ||
        (detail['editable'] != true && !_showPayrollAccountAction)) {
      return;
    }
    if (_showPayrollAccountAction && !_canEditPayrollAccount &&
        !await DeviceOwnerAuthorization.instance.canViewSavedOwnerPayroll(widget.businessId)) {
      if (mounted) setState(() => _error = 'Open the saved Briskers Owner account to edit this expense.');
      return;
    }
    if (!mounted) return;
    var generation = _loadGeneration;

    if (BriskersConnectionModeController.instance.forceOffline ||
        _canEditPayrollAccount ||
        LocalFinancialCache.requiresOwnerAccountEdit(detail)) {
      final changed = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => ExpenseEntryScreen(
            businessId: widget.businessId,
            editTransactionId: widget.transactionId,
            allowRecurring: widget.allowRecurring,
          ),
        ),
      );
      if (changed == true && _isCurrent(generation)) {
        widget.onChanged?.call();
        generation = ++_loadGeneration;
        final saved = await _localFinancial.loadTransactionDetail(
          widget.businessId,
          widget.transactionId,
        );
        if (saved != null && _isCurrent(generation)) {
          setState(() {
            _detail = Map<String, dynamic>.from(saved)
              ..['editable'] = detail['editable'] == true
              ..['deletable'] = false;
            _error = null;
          });
        }
      }
      return;
    }

    final options = await _api.transactionOptions(widget.businessId);
    if (!mounted || !_isCurrent(generation)) return;

    final accounts = List<dynamic>.from(
      options['accounts'] ?? const [],
    ).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();
    final categories = List<dynamic>.from(
      options['categories'] ?? const [],
    ).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();
    final counterparties = List<dynamic>.from(
      options['counterparties'] ?? const [],
    ).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();

    final amount = TextEditingController(
      text: detail['amount']?.toString() ?? '',
    );
    final remarks = TextEditingController(
      text: detail['remarks']?.toString() ?? '',
    );

    var direction = detail['direction']?.toString() == 'income'
        ? 'income'
        : 'expense';
    String? accountId = detail['account_id']?.toString();
    String? categoryId = detail['category_id']?.toString();
    String? counterpartyId = detail['counterparty_id']?.toString();
    if (counterpartyId != null && !counterparties.any((row) => row['id'] == counterpartyId)) {
      counterparties.add({'id': counterpartyId, 'name': detail['counterparty'] ?? 'Saved payee / payer'});
    }
    var date =
        DateTime.tryParse(detail['date']?.toString() ?? '') ?? DateTime.now();

    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          final bottomInset = expenseEditSheetBottomInset(
            keyboardInset: MediaQuery.viewInsetsOf(sheetContext).bottom,
            systemNavigationInset: MediaQuery.viewPaddingOf(sheetContext).bottom,
          );
          final height = expenseEditSheetHeight(
            screenHeight: MediaQuery.sizeOf(sheetContext).height,
            bottomInset: bottomInset,
          );
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, bottomInset),
            child: SizedBox(
              height: height,
              child: Column(
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Edit expense',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(sheetContext, false),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: SingleChildScrollView(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.only(top: 14),
                      child: Column(
                        children: [
                          SegmentedButton<String>(
                            segments: const [
                              ButtonSegment(
                                value: 'expense',
                                label: Text('Expense'),
                                icon: Icon(Icons.north_east),
                              ),
                              ButtonSegment(
                                value: 'income',
                                label: Text('Income'),
                                icon: Icon(Icons.south_west),
                              ),
                            ],
                            selected: {direction},
                            onSelectionChanged: (value) =>
                                setSheetState(() => direction = value.first),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: amount,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            scrollPadding: const EdgeInsets.only(bottom: 160),
                            decoration: InputDecoration(
                              suffixIcon: IconButton(tooltip: 'Amount calculator', icon: const Icon(Icons.calculate_outlined),
                                onPressed: () async {
                                  final cents = await showAmountCalculator(context, initial: amount.text);
                                  if (cents != null && context.mounted) setSheetState(() => amount.text = (cents / 100).toStringAsFixed(2));
                                }),
                              labelText: 'Amount',
                              prefixText: r'$',
                              border: const OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 12),
                          DropdownButtonFormField<String?>(
                            initialValue: counterpartyId,
                            isExpanded: true,
                            decoration: InputDecoration(
                              labelText: direction == 'income'
                                  ? 'Payer'
                                  : 'Payee',
                              border: const OutlineInputBorder(),
                            ),
                            items: [
                              const DropdownMenuItem<String?>(
                                value: null,
                                child: Text('None'),
                              ),
                              ...counterparties.map(
                                (item) => DropdownMenuItem<String?>(
                                  value: item['id']?.toString(),
                                  child: Text(
                                    item['name']?.toString() ?? '',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ],
                            onChanged: (value) =>
                                setSheetState(() => counterpartyId = value),
                          ),
                          const SizedBox(height: 12),
                          DropdownButtonFormField<String>(
                            initialValue: categoryId,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Category',
                              border: OutlineInputBorder(),
                            ),
                            items: categories
                                .map(
                                  (item) => DropdownMenuItem<String>(
                                    value: item['id']?.toString(),
                                    child: Text(
                                      item['name']?.toString() ?? '',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (value) =>
                                setSheetState(() => categoryId = value),
                          ),
                          const SizedBox(height: 12),
                          DropdownButtonFormField<String>(
                            initialValue: accountId,
                            isExpanded: true,
                            decoration: InputDecoration(
                              labelText: direction == 'income'
                                  ? 'Deposited to'
                                  : 'Paid from',
                              border: const OutlineInputBorder(),
                            ),
                            items: accounts
                                .map(
                                  (item) => DropdownMenuItem<String>(
                                    value: item['id']?.toString(),
                                    child: Text(
                                      item['name']?.toString() ?? '',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (value) =>
                                setSheetState(() => accountId = value),
                          ),
                          const SizedBox(height: 8),
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.calendar_today_outlined),
                            title: const Text('Transaction date'),
                            subtitle: Text(
                              '${date.month}/${date.day}/${date.year}',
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
                          const SizedBox(height: 8),
                          TextField(
                            textCapitalization: TextCapitalization.sentences,
                            inputFormatters: const [FirstLetterCapitalizationFormatter()],
                            controller: remarks,
                            minLines: 2,
                            maxLines: 5,
                            scrollPadding: const EdgeInsets.only(bottom: 160),
                            decoration: const InputDecoration(
                              labelText: 'Description / notes',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: BriskersColors.expenses,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () async {
                        if (!_isCurrent(generation) || _busy) return;
                        final parsed = num.tryParse(
                          amount.text.trim().replaceAll(',', ''),
                        );
                        if (parsed == null ||
                            parsed <= 0 ||
                            accountId == null ||
                            categoryId == null) {
                          ScaffoldMessenger.of(sheetContext).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Amount, category and account are required.',
                              ),
                            ),
                          );
                          return;
                        }

                        Map<String, dynamic>? selectedCounterparty;
                        for (final item in counterparties) {
                          if (item['id']?.toString() == counterpartyId) {
                            selectedCounterparty = item;
                            break;
                          }
                        }

                        generation = ++_loadGeneration;
                        await _api.updateManualTransaction(
                          widget.businessId,
                          widget.transactionId,
                          direction: direction,
                          accountId: accountId!,
                          categoryId: categoryId!,
                          amount: parsed,
                          date: date,
                          jobId: detail['job_id']?.toString(),
                          documentId: detail['document_id']?.toString(),
                          counterpartyId: counterpartyId,
                          counterpartyName: selectedCounterparty?['name']
                              ?.toString(),
                          remarks: remarks.text.trim(),
                        );

                        if (sheetContext.mounted) {
                          Navigator.pop(sheetContext, true);
                        }
                      },
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('Save changes'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    amount.dispose();
    remarks.dispose();
    if (saved == true && _isCurrent(generation)) {
      widget.onChanged?.call();
      await _load();
    }
  }

  Future<void> _copy() async {
    if (_detail?['editable'] != true || _busy) return;
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ExpenseEntryScreen(
          businessId: widget.businessId,
          copyTransactionId: widget.transactionId,
          allowRecurring: widget.allowRecurring,
        ),
      ),
    );
    if (changed == true) {
      widget.onChanged?.call();
    }
  }

  Future<void> _deleteStandaloneExpense(Map<String, dynamic> detail) async {
    final businessId = widget.businessId;
    final id = widget.transactionId;
    final generation = ++_loadGeneration;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final grant = await DeviceOwnerAuthorization.instance.authority
          .authorizeLocal(businessId);
      if (!_isCurrent(generation)) return;
      await _localFinancial.saveTransactionDetail(businessId, id, detail);
      final writes = OfflineFinancialWriteService();
      await writes.deleteStandaloneExpense(
        businessId, id,
        assertAuthorized: () => grant.assertValid(
          businessId, supabase.auth.currentUser?.id ?? '',
        ),
      );
      unawaited(writes.syncExpenseDeletions(businessId).catchError((Object _) {}));
      if (!_isCurrent(generation)) return;
      widget.onChanged?.call();
      if (mounted && _isCurrent(generation)) Navigator.pop(context);
    } catch (error) {
      if (_isCurrent(generation)) {
        setState(() {
          _busy = false;
          _error = error.toString();
        });
      }
    }
  }

  Future<void> _delete() async {
    final detail = _detail;
    if (detail == null || _detailSource == 'preview' ||
        _receiptActionBusy || !widget.canDeleteTransaction ||
        LocalFinancialCache.requiresOwnerAccountEdit(detail)) {
      return;
    }
    final standalone = LocalFinancialCache.canDeleteStandaloneExpense(detail);
    if (!standalone && (detail['deletable'] != true || !_canDeleteRecords)) return;
    final expense = detail['direction'] == 'expense';
    final generation = _loadGeneration;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(expense ? 'Delete expense?' : 'Delete transaction?'),
        content: Text(expense
            ? 'This removes the whole expense and its receipt links from normal views. '
              'The expense remains in the audit history.'
            : 'The transaction will disappear from normal views but remain in the audit history.',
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
            child: Text(expense ? 'Delete expense' : 'Delete transaction'),
          ),
        ],
      ),
    );
    if (confirmed != true ||
        !_isCurrent(generation) ||
        _receiptActionBusy ||
        (!standalone && !_canDeleteRecords) ||
        !widget.canDeleteTransaction) {
      return;
    }
    if (standalone) {
      await _deleteStandaloneExpense(detail);
      return;
    }
    final actionGeneration = ++_loadGeneration;

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (BriskersConnectionModeController.instance.forceOffline) {
        final grant = await DeviceOwnerAuthorization.instance.authority
            .authorizeLocal(widget.businessId);
        if (!_isCurrent(actionGeneration)) return;
        await OfflineFinancialWriteService().voidSavedExpense(
          widget.businessId, widget.transactionId, ownerId: grant.actorId,
          assertAuthorized: () => grant.assertValid(
            widget.businessId, supabase.auth.currentUser?.id ?? '',
          ),
        );
      } else {
        await _api.voidManualTransaction(widget.businessId, widget.transactionId);
      }
      widget.onChanged?.call();
      if (mounted && _isCurrent(actionGeneration)) Navigator.pop(context);
    } catch (error) {
      if (_isCurrent(actionGeneration)) {
        setState(() {
          _busy = false;
          _error = error.toString();
        });
      }
    }
  }

  String _repeatLabel(Map<String, dynamic>? rule) {
    if (rule == null) return 'Not recurring';
    if (rule['_state'] == 'conflict') return 'Schedule needs review';
    if (rule['is_repeating'] == false) return 'Stopped';
    if (rule['is_repeating'] != true) return 'Schedule status unavailable';
    final frequency = rule['frequency']?.toString() ?? '';
    final interval =
        int.tryParse(rule['interval_count']?.toString() ?? '') ?? 1;
    final label = switch (frequency) {
      'daily' => 'Daily',
      'weekly' when interval == 2 => 'Every 2 weeks',
      'weekly' => 'Weekly',
      'yearly' => 'Yearly',
      _ => 'Monthly',
    };
    final status = recurringScheduleStatus(
      rule,
      today: DateTime.now(),
      cached:
          rule['_state'] != null ||
          BriskersConnectionModeController.instance.forceOffline,
    );
    return '$label · $status';
  }

  bool _isRecurringOccurrence(Map<String, dynamic>? detail) {
    bool hasOccurrence(Map<String, dynamic>? row) =>
        row != null &&
        LocalFinancialCache.matchesTransaction(
          row,
          widget.businessId,
          widget.transactionId,
        ) &&
        LocalFinancialCache.isRecurringOccurrence(row);

    return widget.transactionId.startsWith('local-recurring-') ||
        hasOccurrence(detail) ||
        hasOccurrence(widget.cachedDetail);
  }

  Future<OfflineRecurringRepository?> _sourceScheduleRepository(
    String business, {
    required bool write,
  }) async {
    if (widget.recurringRepository case final repository?) return repository;
    final owner = DeviceOwnerAuthorization.instance;
    final identity = owner.currentIdentity();
    if (identity == null) {
      if (write) throw StateError('Open the saved Owner account first.');
      return null;
    }
    final grant = write ? await owner.authority.authorizeLocal(business) : null;
    if (!write && !await owner.isSavedOwner(business)) return null;
    bool authorized() {
      if (grant != null) {
        grant.assertValid(business, owner.currentIdentity()?.actorId ?? '');
      }
      return identity.matches(owner.currentIdentity());
    }

    return OfflineRecurringRepository(
      database: localDatabase,
      businessId: business,
      userId: identity.actorId,
      currentUserId: () => owner.currentIdentity()?.actorId,
      canRead: authorized,
      canWrite: () => write && authorized(),
      projectOccurrence: RecurringFinancialProjection(business).call,
    );
  }

  Future<void> _loadSourceSchedule() async {
    final generation = _recordGeneration;
    final business = widget.businessId;
    final transaction = widget.transactionId;
    try {
      final repository = await _sourceScheduleRepository(
        business,
        write: false,
      );
      final schedule = await repository?.ruleForSource(transaction);
      if (mounted && generation == _recordGeneration && !_busy) {
        setState(() => _sourceSchedule = schedule);
      }
    } catch (_) {
      // The editor rechecks the saved schedule before any change.
    }
  }

  Future<void> _manageRecurring() async {
    final detail = _detail;
    if (detail == null ||
        detail['editable'] != true ||
        _busy ||
        !widget.allowRecurring ||
        (_isRecurringOccurrence(detail) && !widget.canDeleteTransaction)) {
      return;
    }
    if (_isRecurringOccurrence(detail)) {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => OfflineRecurringScreen(
            businessId: widget.businessId,
            transactionId: widget.transactionId,
          ),
        ),
      );
      if (mounted) {
        widget.onChanged?.call();
        await _load();
      }
      return;
    }
    if (widget.canDeleteTransaction ||
        BriskersConnectionModeController.instance.forceOffline) {
      await _editSourceSchedule(detail);
      return;
    }
    final generation = _loadGeneration;
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => TransactionRecurringDialog(
        businessId: widget.businessId,
        transactionId: widget.transactionId,
        transaction: detail,
        api: _api,
      ),
    );
    if (changed == true && _isCurrent(generation)) {
      widget.onChanged?.call();
      await _load();
    }
  }

  Future<void> _editSourceSchedule(Map<String, dynamic> detail) async {
    final generation = _recordGeneration;
    final business = widget.businessId;
    final transaction = widget.transactionId;
    bool current() => mounted && generation == _recordGeneration;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = await _sourceScheduleRepository(business, write: false);
      if (!current()) return;
      if (repo == null) {
        throw StateError(
          'Open the saved Owner account to manage recurring transactions.',
        );
      }
      final embedded = detail['recurring_rule'];
      final knownId =
          (embedded is Map ? embedded['id'] : detail['recurring_rule_id'])
              ?.toString();
      final schedule = await repo.ruleForSource(transaction, ruleId: knownId);
      if (!mounted || generation != _recordGeneration) return;
      if (schedule != null) setState(() => _sourceSchedule = schedule);
      RecurringRow? committed;
      final changed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => TransactionRecurringDialog(
          businessId: business,
          transactionId: transaction,
          transaction: {
            ...detail,
            'recurring_rule': ?schedule,
          },
          saveLocally: (changes) async {
            final writable = await _sourceScheduleRepository(
              business,
              write: true,
            );
            if (!current() || writable == null) {
              throw StateError(
                'The selected transaction changed. Reopen it to save a schedule.',
              );
            }
            committed = await writable.saveRuleForSource(
              transactionId: transaction,
              newRuleId: OfflineInvoiceFinalization.operationId(),
              changes: changes,
              knownRuleId: schedule?['id']?.toString() ?? knownId,
            );
          },
        ),
      );
      if (current() && changed == true && committed != null) {
        setState(() => _sourceSchedule = committed);
        widget.onChanged?.call();
      }
    } catch (error) {
      if (current()) setState(() => _error = error.toString());
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  Future<void> _handleMenu(String value) async {
    if (value == 'edit') await _edit();
    if (value == 'payroll_edit') await _correctPayrollPayment(PayrollPaymentAction.edit);
    if (value == 'payroll_delete') await _correctPayrollPayment(PayrollPaymentAction.delete);
    if (value == 'copy') await _copy();
    if (value == 'delete' && widget.canDeleteTransaction) await _delete();
  }

  Widget _receiptThumbnail(Map<String, dynamic> attachment) {
    final uri = _originalPhotoUriFor(attachment);
    if (uri == null) return _storedReceiptThumbnail(attachment);
    return FutureBuilder<Uint8List>(
      key: ValueKey('original-receipt-${widget.businessId}-${widget.transactionId}-$uri'),
      future: _readLocalPhoto(uri),
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const SizedBox(width: 52, height: 52,
            child: Icon(Icons.image_outlined));
        }
        final bytes = snapshot.connectionState == ConnectionState.done
            ? snapshot.data : null;
        if (bytes == null || bytes.isEmpty) return _storedReceiptThumbnail(attachment);
        return ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Image.memory(bytes, width: 52, height: 52, fit: BoxFit.cover,
            errorBuilder: (_, _, _) => _storedReceiptThumbnail(attachment)),
        );
      },
    );
  }

  Widget _storedReceiptThumbnail(Map<String, dynamic> attachment) {
    const size = 52.0;
    final localPath = attachment['local_file_path']?.toString() ?? '';
    final bucket = attachment['bucket']?.toString() ?? 'briskers-private';
    final key = attachment['key']?.toString() ?? '';

    if (key.isEmpty && localPath.isEmpty) {
      return Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: BriskersColors.expenses.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Icon(Icons.broken_image_outlined),
      );
    }

    return FutureBuilder<File?>(
      key: ValueKey(
        '${widget.businessId}|${widget.transactionId}|$bucket|$key|$localPath',
      ),
      future: _localAttachment(attachment),
      builder: (context, localSnapshot) {
        final local = localSnapshot.data;
        if (local != null) {
          return ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.file(
              local,
              width: size,
              height: size,
              fit: BoxFit.cover,
            ),
          );
        }

        // In Auto, wait for the local-file check to finish before considering
        // a signed cloud URL. Starting both at once made cached thumbnails
        // flicker for about a second on every record refresh.
        if (localSnapshot.connectionState != ConnectionState.done) {
          return Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: BriskersColors.expenses.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(Icons.image_outlined),
          );
        }
        if (BriskersConnectionModeController.instance.forceOffline) {
          return Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: BriskersColors.expenses.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(Icons.image_not_supported_outlined),
          );
        }

        return FutureBuilder<String>(
          future: _attachmentUrl(attachment),
          builder: (context, snapshot) {
            if (!snapshot.hasData) {
              return Container(
                width: size,
                height: size,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: BriskersColors.expenses.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: snapshot.hasError
                    ? const Icon(Icons.broken_image_outlined)
                    : const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
              );
            }

            return ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.network(
                snapshot.data!,
                width: size,
                height: size,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Container(
                  width: size,
                  height: size,
                  alignment: Alignment.center,
                  color: BriskersColors.expenses.withValues(alpha: 0.08),
                  child: const Icon(Icons.broken_image_outlined),
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: const Text('Transaction')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final detail = _detail;
    if (detail == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Transaction')),
        body: Center(child: Text(_error ?? 'Transaction not found.')),
      );
    }

    NavigationContentTiming.contentVisible(
      'expense_detail',
        context: context,
      source: _detailSource,
    );
    final recordGeneration = _recordGeneration;
    final income = detail['direction']?.toString() == 'income';
    final editable = detail['editable'] == true &&
        (!LocalFinancialCache.requiresOwnerAccountEdit(detail) || widget.canDeleteTransaction);
    final deletable =
        widget.canDeleteTransaction && _detailSource != 'preview' &&
        (LocalFinancialCache.canDeleteStandaloneExpense(detail) ||
            (_canDeleteRecords && detail['deletable'] == true));
    final visibleReceipts =
        LocalFinancialCache.withoutRemovedReceipts(detail, _removedReceiptIds);
    final attachments = List<dynamic>.from(
      visibleReceipts['attachments'] ?? const [],
    ).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();
    // The Invoice/Expense list may know that a receipt exists even when the
    // exact image metadata has not been cached. This is a visibility warning,
    // never an instruction to add or recreate a missing financial receipt.
    final receiptReferenceCount = int.tryParse(
      (visibleReceipts['receipt_count'] ??
          widget.cachedDetail?['receipt_count'])?.toString() ?? '',
    ) ?? 0;
    final payee = widget.payrollDisplayName ?? detail['counterparty']?.toString() ?? (income ? 'Income' : 'Expense');
    final copyNumber = detail['copy_number'];
    final counterparty = copyNumber == null ? payee : '$payee (Copy $copyNumber)';
    final category = detail['category']?.toString() ?? '';
    final account = detail['account']?.toString() ?? '';
    final date = detail['date']?.toString() ?? '';
    final remarks = detail['remarks']?.toString() ?? '';
    final jobNumber = detail['job_number']?.toString().trim() ?? '';
    final jobTitle = detail['job_title']?.toString().trim() ?? '';
    final customerName = detail['job_customer_name']?.toString().trim() ?? '';
    final documentNumber = detail['document_number']?.toString().trim() ?? '';
    final documentId = detail['document_id']?.toString().trim() ?? '';
    final VoidCallback? openInvoice =
        documentId.isEmpty ? null : () => _openLinkedInvoice(documentId);
    final invoiceLabel = documentNumber.isNotEmpty
        ? 'Invoice #$documentNumber'
        : (openInvoice != null ? 'Open invoice' : '');
    final contextLine = <String>[
      if (customerName.isNotEmpty) customerName,
      if (jobNumber.isNotEmpty || jobTitle.isNotEmpty)
        <String>[
          if (jobNumber.isNotEmpty) jobNumber,
          if (jobTitle.isNotEmpty) jobTitle,
        ].join(' — '),
    ].join(' • ');
    final recurring = _sourceSchedule ?? detail['recurring_rule'];
    final recurringRule = recurring is Map
        ? Map<String, dynamic>.from(recurring)
        : null;
    final recurringOccurrence = _isRecurringOccurrence(detail);
    final mayManageRecurring =
        widget.allowRecurring &&
        editable &&
        (detail['job_id']?.toString() ?? '').isEmpty &&
        (detail['document_id']?.toString() ?? '').isEmpty;
    final color = income ? const Color(0xFF169B62) : BriskersColors.expenses;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: color.withValues(alpha: 0.10),
        title: Text(income ? 'Income' : 'Expense'),
        actions: [
          if (editable || _showPayrollAccountAction)
            PopupMenuButton<String>(
              onSelected: (value) {
                if (mounted && recordGeneration == _recordGeneration) {
                  unawaited(_handleMenu(value));
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'edit',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.edit_outlined),
                    title: Text(_showPayrollAccountAction ? 'Edit account' : 'Edit transaction'),
                  ),
                ),
                if (_canEditPayrollAccount && _linkedPayrollPayment != null) ...[
                  const PopupMenuItem(
                    value: 'payroll_edit',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.payments_outlined),
                      title: Text('Edit payment'),
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'payroll_delete',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.delete_outline),
                      title: Text('Delete payment'),
                    ),
                  ),
                ],
                if (editable && !LocalFinancialCache.requiresOwnerAccountEdit(detail))
                  const PopupMenuItem(
                    value: 'copy',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.copy_outlined),
                    title: Text('Copy transaction'),
                  ),
                ),
                if (deletable && !LocalFinancialCache.requiresOwnerAccountEdit(detail))
                  const PopupMenuItem(
                    value: 'delete',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.delete_outline),
                      title: Text('Delete transaction'),
                    ),
                  ),
              ],
            ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 44 + MediaQuery.viewPaddingOf(context).bottom),
        children: [
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: color.withValues(alpha: 0.12),
                    child: Icon(
                      income ? Icons.south_west : Icons.north_east,
                      color: color,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      counterparty,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  Text(
                    '${income ? '+' : '-'}${_money(WarrantyReceiptReporting.amount(detail))}',
                    style: TextStyle(
                      color: color,
                      fontSize: 20,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (contextLine.isNotEmpty || invoiceLabel.isNotEmpty) ...[
            Card(
              margin: EdgeInsets.zero,
              child: ListTile(
                leading: const Icon(Icons.link_outlined),
                title: const Text(
                  'Linked to',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (contextLine.isNotEmpty) Text(contextLine),
                    if (invoiceLabel.isNotEmpty)
                      Text(
                        invoiceLabel,
                        style: openInvoice == null
                            ? null
                            : const TextStyle(
                                color: BriskersColors.invoices,
                                decoration: TextDecoration.underline,
                              ),
                      ),
                  ],
                ),
                onTap: openInvoice,
                trailing: openInvoice == null
                    ? null
                    : const Icon(
                        Icons.chevron_right,
                        color: BriskersColors.invoices,
                      ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (remarks.isNotEmpty) ...[
            Text(
              'Description / notes',
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const SizedBox(height: 6),
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(remarks),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (income &&
              detail['reporting_status'] == 'verified' &&
              detail['reporting_amount'] != null) ...[
            _DetailRow(
              label: 'Gross received / invoice credit',
              value: _money(detail['amount']),
            ),
            _DetailRow(
              label: 'Processor fee (not shop income)',
              value: _money(detail['reporting_processor_fee']),
            ),
            _DetailRow(
              label: 'Retained receipts',
              value: _money(detail['reporting_amount']),
            ),
          ],
          if (income && detail['reporting_status'] != 'verified')
            const Text(
              'Gross receipt shown. Processor fee could not be verified; sync invoice details and refresh before relying on net receipts.',
            ),
          _DetailRow(label: 'Category', value: category),
          _DetailRow(label: 'Account', value: account),
          _DetailRow(label: 'Date', value: date),
          if (detail['payment_method'] case final String method when method.isNotEmpty)
            _DetailRow(label: 'Payment method', value: method),
          if (jobNumber.isNotEmpty) _DetailRow(label: 'Job', value: jobNumber),
          if (documentNumber.isNotEmpty)
            _DetailRow(
              label: 'Invoice',
              value: documentNumber,
              onTap: openInvoice,
            ),
          if (widget.allowRecurring && recurringOccurrence)
            Card(
              margin: const EdgeInsets.only(top: 12),
              child: ListTile(
                leading: const Icon(Icons.event_repeat_outlined),
                title: const Text('Recurring transaction'),
                subtitle: const Text('Created by a recurring schedule'),
                trailing: mayManageRecurring && widget.canDeleteTransaction
                    ? TextButton(
                        onPressed: _manageRecurring,
                        child: const Text('Manage schedule'),
                      )
                    : null,
              ),
            )
          else if (mayManageRecurring)
            Card(
              margin: const EdgeInsets.only(top: 12),
              child: ListTile(
                leading: const Icon(Icons.event_repeat_outlined),
                title: const Text('Recurring transaction'),
                subtitle: Text(_repeatLabel(recurringRule)),
                trailing: TextButton(
                  onPressed: _busy ? null : _manageRecurring,
                  child: Text(
                    recurringRule?['is_repeating'] == true
                        ? 'Change'
                        : recurringRule == null
                            ? 'Make recurring'
                            : 'Resume',
                  ),
                ),
                onTap: _manageRecurring,
              ),
            )
          else if (widget.allowRecurring && recurringRule != null)
            _DetailRow(label: 'Repeating', value: _repeatLabel(recurringRule)),
          const SizedBox(height: 16),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Receipts',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                ),
              ),
              if (editable)
                TextButton.icon(
                  onPressed: _uploading ? null : _addReceipt,
                  icon: const Icon(Icons.add_a_photo_outlined),
                  label: Text(_uploading ? 'Uploading...' : 'Add'),
                ),
            ],
          ),
          if (Platform.isAndroid && _localExpenseIqPhoto != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _reconnectingPhoto
                    ? null
                    : _reconnectOriginalPhotoFolder,
                icon: const Icon(Icons.folder_open_outlined),
                label: Text(_reconnectingPhoto
                    ? 'Reconnecting original folder...'
                    : 'Reconnect original photo folder'),
              ),
            ),
          // Keep the local original visible after upload. A cloud row
          // replaces this card only when it can show the same local file.
          if (_localExpenseIqPhoto != null &&
              !attachments.any((row) => _originalPhotoUriFor(row) != null))
            _localExpenseIqReceiptCard(),
          if (attachments.isEmpty && _localExpenseIqPhoto == null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: receiptReferenceCount > 0
                    ? Text(
                        '$receiptReferenceCount receipt photo reference(s) '
                        'exist, but the images are not available in this '
                        'device’s saved expense detail. This does not prove '
                        'the original pictures were deleted.',
                      )
                    : const Text('No receipt photos attached.'),
              ),
            )
          else
            ...attachments.map(
              (attachment) => Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
                  child: Row(
                    children: [
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => _openAttachment(attachment),
                        onLongPress: _canDeleteReceipt(attachment)
                            ? () => _showReceiptActions(attachment) : null,
                        child: _receiptThumbnail(attachment),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: 'View receipt',
                        onPressed: () => _openAttachment(attachment),
                        icon: const Icon(Icons.zoom_in),
                      ),
                      if (editable)
                        IconButton(
                          tooltip: 'Replace receipt photo',
                          onPressed: _uploading
                              ? null
                              : () => _replaceReceipt(attachment),
                          icon: const Icon(Icons.edit_outlined),
                        ),
                      if (_canDeleteReceipt(attachment))
                        IconButton(
                          tooltip: 'Delete receipt photo',
                          color: BriskersColors.destructive,
                          onPressed: _receiptActionBusy
                              ? null : () => _deleteAttachment(attachment),
                          icon:
                              _deletingAttachmentId ==
                                  LocalFinancialCache.receiptId(attachment)
                              ? const SizedBox.square(
                                  dimension: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.delete_outline),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          if (!income && deletable && !LocalFinancialCache.requiresOwnerAccountEdit(detail)) ...[
            const SizedBox(height: 22),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                onPressed: _receiptActionBusy ? null : _delete,
                style: OutlinedButton.styleFrom(
                  foregroundColor: BriskersColors.destructive,
                ),
                icon: const Icon(Icons.delete_outline),
                label: const Text('Delete expense'),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value, this.onTap});

  final String label;
  final String value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    if (value.isEmpty) return const SizedBox.shrink();
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: onTap == null ? null : BriskersColors.invoices,
                decoration: onTap == null ? null : TextDecoration.underline,
              ),
            ),
          ),
        ],
      ),
    );
    if (onTap == null) return row;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        child: Align(alignment: Alignment.centerLeft, child: row),
      ),
    );
  }
}

