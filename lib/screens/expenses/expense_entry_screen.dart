import '../../services/receipt_card_fee.dart';
import '../../services/receipt_payee_matcher.dart';
import '../../core/formatters.dart';
import '../../widgets/amount_calculator_dialog.dart';
import '../../services/local_recurring_expense_edit.dart';
import '../../services/receipt_scanning_notice.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart' hide showDialog, showModalBottomSheet;

import '../../core/module_modal_theme.dart';

import 'package:image_picker/image_picker.dart';
import '../../services/receipt_ai_gateway_access.dart';

import '../../services/independent_receipt_ai_gateway.dart';
import 'receipt_review_sheet.dart';

import '../../core/briskers_colors.dart';
import '../../core/connection_mode.dart';
import '../../core/briskers_i18n.dart';
import '../../services/briskers_api.dart';
import '../../services/local_financial_cache.dart';
import '../../services/local_attachment_cache.dart';
import '../../services/expenseiq_local_photo_sync.dart';
import '../../services/device_owner_authorization.dart';
import '../../services/offline_financial_write_service.dart';
import '../../services/offline_job_admin_service.dart';
import '../payroll/approved_tasks_ui.dart';
import 'expense_entry_style.dart';
import 'expense_receipt_attachments.dart';

// Never display raw HTTP exception bodies, access tokens or receipt data.
// Classify failures next to the scanner so the Owner can act without
// scrolling to an unrelated Save Transaction error.
@visibleForTesting
String receiptAiFailureMessage(Object error) {
  final message = error.toString().toLowerCase();
  if (message.contains('saved owner account') ||
      message.contains('owner account changed')) {
    return 'Open the saved Briskers Owner account to pair receipt AI. '
        'Your original photo remains attached and shop sync stays offline.';
  }
  if (message.contains('active briskers sign-in') ||
      message.contains('authorization is not configured') ||
      message.contains('http 401') || message.contains('http 403')) {
    return 'Receipt AI sign-in authorization was rejected. Use Scan attached '
        'receipt to reconnect the existing gateway or use manual entry. '
        'Your photo is still attached; no expense was submitted. '
        'Shop sync stays offline.';
  }
  if (message.contains('rejected business identity')) {
    return 'The receipt AI Worker did not recognize this Briskers business. '
        'Check the gateway shop authorization. The photo is still attached; '
        'no expense was submitted, and shop sync stays offline.';
  }
  if (message.contains('http 429')) {
    return 'Receipt AI reached its request limit. Your photo is safe. '
        'Use manual entry or retry the scan later.';
  }
  if (message.contains('timeout') ||
      message.contains('socketexception') ||
      message.contains('connection') ||
      message.contains('http 502') ||
      message.contains('http 503') ||
      message.contains('http 504')) {
    return 'Receipt AI service or internet connection is unavailable. '
        'The photo remains attached and manual entry still works.';
  }
  if (message.contains('no extraction') ||
      message.contains('unexpected receipt') ||
      message.contains('format') ||
      message.contains('http 200')) {
    return 'Receipt AI did not return readable receipt details. '
        'You can retry with a clearer photo or enter it manually.';
  }
  return 'Receipt AI could not complete the scan. The photo is still '
      'attached; retry or use manual entry. Shop sync stays unchanged.';
}


class ExpenseEntryScreen extends StatefulWidget {
  const ExpenseEntryScreen({
    super.key,
    required this.businessId,
    this.jobId,
    this.documentId,
    this.contextLabel,
    this.initialDirection = 'expense',
    this.editTransactionId,
    this.copyTransactionId,
    this.quickTemplate,
    this.allowRecurring = true,
    this.autoScanReceipt = false,
  });

  final String businessId;
  final String? jobId;
  final String? documentId;
  final String? contextLabel;
  final String initialDirection;
  final String? editTransactionId;
  final String? copyTransactionId;
  final Map<String, dynamic>? quickTemplate;
  final bool allowRecurring;
  final bool autoScanReceipt;

  @override
  State<ExpenseEntryScreen> createState() => _ExpenseEntryScreenState();
}

class _ExpenseEntryScreenState extends State<ExpenseEntryScreen>
    with ModuleModalState<ExpenseEntryScreen> {
  @override
  Color get modalAccent => BriskersColors.expenses;
  static const _api = BriskersApi();
  final _picker = ImagePicker();
  final _receiptGatewayAccess = ReceiptAiGatewayAccess();
  final LocalFinancialCache _localFinancial = LocalFinancialCache();
  final OfflineFinancialWriteService _offlineFinancial =
      OfflineFinancialWriteService();
  final _amountController = TextEditingController();
  final _amountFocusNode = FocusNode();
  final _counterpartyController = TextEditingController();
  final _counterpartyFocusNode = FocusNode();
  final _remarksController = TextEditingController();

  List<Map<String, dynamic>> _accounts = const [];
  List<Map<String, dynamic>> _categories = const [];
  List<Map<String, dynamic>> _counterparties = const [];
  List<Map<String, dynamic>> _quickTemplates = const [];
  List<XFile> _receipts = const [];
  Map<String, dynamic>? _receiptExtraction;

  String _direction = 'expense';
  String? _accountId;
  String? _categoryId;
  String? _counterpartyId;
  ({String id, String name})? _payrollEmployee;
  String? _jobId;
  String? _documentId;
  String? _contextLabel;
  DateTime _date = DateTime.now();

  bool _repeat = false;
  String _repeatPreset = 'monthly';
  DateTime _nextDate = DateTime.now().add(const Duration(days: 30));
  DateTime? _endDate;
  String? _recurringRuleId;

  bool _localRecurring = false;
  bool _editTargetLoaded = false;
  bool _loading = true;
  bool _optionsLoading = true;
  bool _saving = false;
  bool _readingReceipt = false;
  bool _autoScanLaunched = false;
  bool? _cardFeeOverride;
  String? _receiptReadMessage;
  String? _error;

  Map<String, dynamic>? _original;
  int? _sourceRepeatInterval;

  bool get _ownerAccountEdit =>
      _editing && LocalFinancialCache.requiresOwnerAccountEdit(_original);

  bool get _editing => widget.editTransactionId != null;
  bool get _selectPayrollEmployee => !_editing && _direction == 'expense' &&
      _selectedCategoryName().trim().toLowerCase() == 'payroll';
  bool get _copying => widget.copyTransactionId != null;
  bool get _missingOriginal => (_editing || _copying) && !_editTargetLoaded;
  bool get _linked => _jobId != null || _documentId != null;

  num get _cardFeePercent {
    final account = _accounts
        .where((row) => row['id'] == _accountId)
        .firstOrNull;
    if (account?['kind'] != 'credit_card' || _selectPayrollEmployee) return 0;
    final name = _counterpartyController.text.trim().toLowerCase();
    final matches = _counterparties.where((row) {
      if (row['active'] == false) return false;
      if (_counterpartyId != null) return row['id'] == _counterpartyId;
      return name.isNotEmpty && row['name']?.toString().trim().toLowerCase() == name;
    });
    final savedReceipt = _original?['receipt_extraction'];
    return ReceiptCardFee.percentFor(
      isExpense: _direction == 'expense',
      receipt: _receiptExtraction ??
          (savedReceipt is Map<String, dynamic> ? savedReceipt : const {}),
      payee: matches.singleOrNull,
    );
  }

  bool get _applyCardFee => _cardFeeOverride ??
      (_receiptExtraction != null || (!_editing && !_copying));

  @override
  void initState() {
    super.initState();
    _direction = widget.initialDirection == 'income' ? 'income' : 'expense';
    _jobId = widget.jobId;
    _documentId = widget.documentId;
    _contextLabel = widget.contextLabel;
    // A new expense is an immediately usable local form. Account/category
    // options hydrate in place; don't hide the entire screen behind a spinner.
    _loading = _editing || _copying;
    _load();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      FocusManager.instance.primaryFocus?.unfocus();
    });
  }

  @override
  void dispose() {
    _amountController.dispose();
    _amountFocusNode.dispose();
    _counterpartyController.dispose();
    _counterpartyFocusNode.dispose();
    _remarksController.dispose();
    super.dispose();
  }

  DateTime _parseDate(Object? raw, {DateTime? fallback}) {
    return DateTime.tryParse(raw?.toString() ?? '') ??
        fallback ??
        DateTime.now();
  }

  String _categoryName(String? categoryId) {
    if (categoryId == null) return 'Select a category';
    for (final item in _categories) {
      if (item['id']?.toString() == categoryId) {
        return item['name']?.toString() ?? 'Select a category';
      }
    }
    return 'Select a category';
  }

  List<Map<String, dynamic>> get _orderedCategories {
    final rows = List<Map<String, dynamic>>.from(_categories);
    rows.sort((a, b) {
      final ad = a['normal_direction']?.toString() == _direction ? 0 : 1;
      final bd = b['normal_direction']?.toString() == _direction ? 0 : 1;
      if (ad != bd) return ad.compareTo(bd);
      return (a['name']?.toString() ?? '').toLowerCase().compareTo(
        (b['name']?.toString() ?? '').toLowerCase(),
      );
    });
    return rows;
  }

  String _selectedAccountName() {
    for (final item in _accounts) {
      if (item['id']?.toString() == _accountId) {
        return item['name']?.toString() ?? '';
      }
    }
    return '';
  }

  String _selectedCategoryName() {
    for (final item in _categories) {
      if (item['id']?.toString() == _categoryId) {
        return item['name']?.toString() ?? '';
      }
    }
    return '';
  }

  void _applyLoadedOptions(
    Map<String, dynamic> data,
    Map<String, dynamic>? detail,
  ) {
    final accounts = List<dynamic>.from(data['accounts'] ?? const [])
        .map((raw) => Map<String, dynamic>.from(raw as Map))
        .toList();
    final categories = List<dynamic>.from(data['categories'] ?? const [])
        .map((raw) => Map<String, dynamic>.from(raw as Map))
        .toList();
    final counterparties = List<dynamic>.from(
      data['counterparties'] ?? const [],
    ).map((raw) => Map<String, dynamic>.from(raw as Map)).where((row) =>
        row['active'] != false || row['id'] == detail?['counterparty_id']).toList();
    final quickTemplates = List<dynamic>.from(
      data['quick_templates'] ?? const [],
    ).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();

    if(detail!=null) {
      for(final spec in [(accounts,'account_id','account'),(categories,'category_id','category'),(counterparties,'counterparty_id','counterparty')]) {
        final id=detail[spec.$2]?.toString();
        if(id!=null && id.isNotEmpty && !spec.$1.any((r)=>r['id']==id)) {
          if (spec.$2 == 'counterparty_id' && !_editing) continue;
          spec.$1.add({
            'id': id,
            'name': detail[spec.$3]?.toString() ?? 'Saved selection',
            if (spec.$2 == 'counterparty_id') 'active': false,
          });
        }
      }
    }
    if (_copying && LocalFinancialCache.requiresOwnerAccountEdit(detail)) {
      throw StateError('Use the saved payroll payment to manage this expense.');
    }
    setState(() {
      _original = detail;
      _editTargetLoaded = detail != null;
      _localRecurring=_editing && detail!=null && (detail['recurring_rule_id']!=null || detail['recurring_engine_owned']==true);
      _accounts = accounts;
      _categories = categories;
      _counterparties = counterparties;
      _quickTemplates = quickTemplates;

      if (detail != null) {
        _direction = detail['direction']?.toString() == 'income'
            ? 'income'
            : 'expense';
        _amountController.text = detail['amount']?.toString() ?? '';
        _remarksController.text = detail['remarks']?.toString() ?? '';
        _counterpartyController.text = detail['counterparty']?.toString() ?? '';
        final detailAccount = detail['account_id']?.toString();
        final detailCategory = detail['category_id']?.toString();
        final detailCounterparty = detail['counterparty_id']?.toString();
        _accountId = accounts.any((x) => x['id']?.toString() == detailAccount)
            ? detailAccount
            : null;
        _categoryId =
            categories.any((x) => x['id']?.toString() == detailCategory)
            ? detailCategory
            : null;
        _counterpartyId =
            counterparties.any((x) => x['id']?.toString() == detailCounterparty)
            ? detailCounterparty
            : null;
        _jobId = detail['job_id']?.toString();
        if ((_jobId ?? '').isEmpty) _jobId = null;
        _documentId = detail['document_id']?.toString();
        if ((_documentId ?? '').isEmpty) _documentId = null;
        final jobNumber = detail['job_number']?.toString() ?? '';
        final documentNumber = detail['document_number']?.toString() ?? '';
        _contextLabel = <String>[
          if (jobNumber.isNotEmpty) 'Job $jobNumber',
          if (documentNumber.isNotEmpty) 'Invoice #$documentNumber',
        ].join(' • ');
        if ((_contextLabel ?? '').isEmpty) _contextLabel = null;

        _date = _parseDate(detail['date'] ?? detail['transaction_date']);
        final recurring = detail['recurring_rule'];
        if (widget.allowRecurring && recurring is Map) {
          final rule = Map<String, dynamic>.from(recurring);
          _recurringRuleId = _copying ? null : rule['id']?.toString();
          _repeat = rule['is_repeating'] == true;
          _nextDate = _parseDate(rule['next_date'],
            fallback: DateTime.now().add(const Duration(days: 30)));
          final rawEnd = rule['end_date']?.toString() ?? '';
          _endDate = rawEnd.isEmpty ? null : DateTime.tryParse(rawEnd);
          final frequency = rule['frequency']?.toString() ?? 'monthly';
          final interval = int.tryParse(rule['interval_count']?.toString() ?? '') ?? 1;
          _repeatPreset = frequency == 'weekly' && interval == 2 ? 'biweekly' : frequency;
          if (_copying) _sourceRepeatInterval = interval;
        }
      } else if (_optionsLoading) {
        Map<String, dynamic>? defaultExpenseAccount;
        for (final account in accounts) {
          if (account['is_default_expense'] == true) {
            defaultExpenseAccount = account;
            break;
          }
        }
        _accountId = defaultExpenseAccount?['id']?.toString();

        if (_linked && _direction == 'expense') {
          Map<String, dynamic>? customerParts;
          for (final item in categories) {
            if ((item['name']?.toString().trim().toLowerCase() ?? '') ==
                'customer parts') {
              customerParts = item;
              break;
            }
          }
          _categoryId = customerParts?['id']?.toString();
        } else {
          _categoryId = null;
        }
        if (widget.quickTemplate != null) {
          _applyQuickTemplate(widget.quickTemplate!, updateState: false);
        }
      }

      _loading = false;
      _optionsLoading = false;
      _error = null;
    });
  }

  Future<void> _load() async {
    var localShown = false;
    final forceOnline = BriskersConnectionModeController.instance.forceOnline;
    final forceOffline = BriskersConnectionModeController.instance.forceOffline;
    final sourceId = widget.editTransactionId ?? widget.copyTransactionId;

    if (!forceOnline) {
      try {
        final data = await _localFinancial.loadOptions(widget.businessId);
        Map<String, dynamic>? detail;
        if (sourceId != null) {
          if (_editing) {
            detail = await _localFinancial.loadPayrollExpenseForAccountEdit(
              widget.businessId, sourceId,
            );
          }
          detail ??= await _localFinancial.loadTransactionForEdit(
            widget.businessId,
            sourceId,
          );
        }
        if ((data.isNotEmpty || detail!=null) && (sourceId==null || detail!=null)) {
          localShown = true;
          if (mounted) _applyLoadedOptions(data, detail);
        }
      } catch (_) {
        // The online path can still load the editor.
      }
    }

    if ((_localRecurring || _ownerAccountEdit || _copying) && localShown) return;
    if (forceOffline) {
      // AI Scan Receipt must open the camera from the existing expenses
      // shortcut even when all app synchronization remains Force Offline.
      if (widget.autoScanReceipt &&
          !_autoScanLaunched &&
          !_editing &&
          !_copying) {
        _autoScanLaunched = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _takeReceiptPhoto(scanWithAi: true);
        });
      }
      if (!localShown && mounted) {
        setState(() {
          _loading = false;
          _optionsLoading = false;
          _error = sourceId != null
              ? 'The original expense details are unavailable on this device.'
              : 'Expense setup has not been cached yet.';
        });
      }
      return;
    }

    try {
      final data = await _api.transactionOptions(widget.businessId);
      Map<String, dynamic>? detail;
      if (sourceId != null) {
        final onlineDetail = await _api.transactionDetail(widget.businessId, sourceId);
        detail = _editing
            ? LocalFinancialCache.validatedEditSource(
                onlineDetail, widget.businessId, sourceId)
            : onlineDetail;
        if (detail == null) {
          throw StateError('The original expense fields are incomplete.');
        }
        await _localFinancial.saveTransactionDetail(
          widget.businessId,
          sourceId,
          detail,
        );
      }
      await _localFinancial.saveOptions(widget.businessId, data);

      if (!mounted) return;
      final merged = await _localFinancial.loadOptions(widget.businessId);
      if (!mounted) return;
      _applyLoadedOptions(merged, detail);

      if (widget.autoScanReceipt &&
          !_autoScanLaunched &&
          !_editing &&
          !_copying) {
        _autoScanLaunched = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _takeReceiptPhoto(scanWithAi: true);
        });
      }
    } catch (error) {
      if (!mounted) return;
      if (!localShown) {
        setState(() {
          _loading = false;
          _optionsLoading = false;
          _error = error.toString();
        });
      }
    }
  }

  Map<String, dynamic>? _matchCounterparty(String vendorName) =>
      ReceiptPayeeMatcher.candidates(vendorName, _counterparties).singleOrNull;

  num _numValue(Object? value) => num.tryParse(value?.toString() ?? '') ?? 0;

  String _receiptNote(Map<String, dynamic> extraction) {
    final rawItems = extraction['items'];
    final descriptions = <String>[];
    if (rawItems is List) {
      for (final raw in rawItems) {
        if (raw is! Map) continue;
        final description = raw['description']?.toString().trim() ?? '';
        if (description.isNotEmpty && !descriptions.contains(description)) {
          descriptions.add(description);
        }
        if (descriptions.length >= 10) break;
      }
    }

    final vendor = extraction['vendor_name']?.toString().trim() ?? '';
    final invoice =
        extraction['vendor_invoice_number']?.toString().trim() ?? '';
    final rawDate = extraction['receipt_date']?.toString().trim() ?? '';
    String dateLabel = '';
    final parsedDate = DateTime.tryParse(rawDate);
    if (parsedDate != null) {
      dateLabel =
          '${parsedDate.month}/${parsedDate.day}/${parsedDate.year.toString().substring(2)}';
    }
    final amount = _numValue(extraction['receipt_total']);

    return <String>[
      if (descriptions.isNotEmpty)
        descriptions.join(', ')
      else if (vendor.isNotEmpty)
        vendor,
      if (invoice.isNotEmpty) 'Inv. $invoice',
      if (dateLabel.isNotEmpty) dateLabel,
      if (amount > 0) '\$${amount.toStringAsFixed(2)}',
    ].join(' — ');
  }

  void _mergeReceiptNote(String summary) {
    final clean = summary.trim();
    if (clean.isEmpty) return;
    final current = _remarksController.text.trim();
    if (current.isEmpty) {
      _remarksController.text = clean;
    } else if (!current.contains(clean)) {
      _remarksController.text = '$current\n$clean';
    }
  }

  bool _receiptAiAuthorizationRejected(Object error) {
    final message = error.toString().toLowerCase();
    return message.contains('http 401') || message.contains('http 403');
  }

  /// Pair the deployed Cloudflare Worker without placing its shared secret
  /// in the APK, local preferences, logs, or a support message.
  Future<String?> _promptReceiptGatewayToken({bool expired = false}) async {
    final controller = TextEditingController();
    ModalRoute<dynamic>? route;
    final token = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        route ??= ModalRoute.of(dialogContext);
        return AlertDialog(
          title: Text(expired
              ? 'Reconnect receipt AI'
              : 'Connect receipt AI'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(expired
                  ? 'The saved gateway authorization was rejected. '
                    'Enter the current token from your Briskers Cloudflare Worker.'
                  : 'Connect the independent Briskers receipt AI Worker once. '
                    'Enter its gateway token directly on this Owner phone.'),
              const SizedBox(height: 10),
              const Text(
                'Cloudflare hides stored secrets. Use the token you created '
                'last night, or rotate BRISKERS_GATEWAY_TOKEN on your Mac '
                'before entering the replacement here. Never paste it into '
                'ChatGPT. Shop sync stays offline.',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                textCapitalization: TextCapitalization.none,
                decoration: const InputDecoration(
                  labelText: 'Gateway token',
                  hintText: 'Paste the current Worker token',
                  helperText: 'At least 16 characters, no spaces',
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
                // Require a real random Worker secret, not a dummy or an
                // accidentally pasted business identifier.
                if (value.length < 16 || value.length > 4096 ||
                    value.contains(RegExp(r'\s'))) {
                  return;
                }
                Navigator.pop(dialogContext, value);
              },
              child: const Text('Connect and scan'),
            ),
          ],
        );
      },
    );
    await route?.completed;
    controller.dispose();
    return token;
  }

  Future<void> _readReceipt(XFile file) async {
    if (_readingReceipt) return;
    // Receipt AI is independent of the Supabase sync connection. Never
    // silently fall back to the Supabase Edge Function.
    const gateway = IndependentReceiptAiGateway();
    if (!gateway.configured) {
      setState(() {
        _receiptReadMessage = 'Online receipt AI is not configured. Photo attached; use Quick Transaction or Full Manual.';
        _error = null;
      });
      return;
    }
    final showNotice = await ReceiptScanningNotice.shown(widget.businessId);
    if (!mounted) return;
    if (showNotice) {
      var remember = false;
      final consent = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(builder: (context, update) => AlertDialog(
          title: const Text('Read receipt with online AI?'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Send this receipt photo to the Briskers receipt AI service for recognition. Review the suggestions before saving. Shop synchronization stays unchanged.'),
            CheckboxListTile(
              title: const Text("Don't show this again"),
              value: remember,
              onChanged: (value) => update(() => remember = value ?? false),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Enter manually')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Read receipt')),
          ],
        )),
      );
      if (consent != true || !mounted) return;
      if (remember) await ReceiptScanningNotice.setShown(widget.businessId, false);
      if (!mounted) return;
    }
    setState(() {
      _readingReceipt = true;
      _receiptReadMessage = 'Reading receipt using internet AI...';
      _error = null;
    });

    try {
      var token = await _receiptGatewayAccess.read(widget.businessId);
      var newlyPaired = false;
      if (token == null) {
        token = await _promptReceiptGatewayToken();
        if (!mounted || token == null) {
          if (mounted) {
            setState(() => _receiptReadMessage =
                'Connect the existing receipt AI gateway to scan. '
                'Your photo is attached; no transaction was submitted.');
          }
          return;
        }
        newlyPaired = true;
      }
      Map<String, dynamic> suggestion;
      try {
        suggestion = await gateway.enhance(
          receipt: file,
          businessId: widget.businessId,
          accessToken: token,
          mimeType: _mimeType(file.name),
        );
      } catch (error) {
        // Do not loop on 401/403. Give the Owner one explicit opportunity to
        // replace an expired token, then send exactly one more request.
        if (!newlyPaired && _receiptAiAuthorizationRejected(error) && mounted) {
          final updated = await _promptReceiptGatewayToken(expired: true);
          if (updated == null || !mounted) rethrow;
          suggestion = await gateway.enhance(
            receipt: file,
            businessId: widget.businessId,
            accessToken: updated,
            mimeType: _mimeType(file.name),
          );
          token = updated;
          newlyPaired = true;
        } else {
          rethrow;
        }
      }
      if (!mounted) return;
      if (newlyPaired) {
        // The token is written to device-protected storage only *after* a
        // successful real receipt extraction, never after an HTTP 401/403.
        await _receiptGatewayAccess.saveVerified(widget.businessId, token);
      }
      if (!mounted) return;
      final extraction = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => ReceiptReviewSheet(
          extraction: suggestion,
          savedPayeeName: (name) => _matchCounterparty(name)?['name']?.toString(),
        ),
      );
      if (extraction == null || !mounted) return;
      final vendorName = extraction['vendor_name']?.toString().trim() ?? '';
      final candidates = ReceiptPayeeMatcher.candidates(vendorName, _counterparties);
      final matched = candidates.singleOrNull;

      final visibleTotal = _numValue(extraction['receipt_total']);
      final receiptDate = DateTime.tryParse(
        extraction['receipt_date']?.toString() ?? '',
      );

      if (!mounted) return;
      setState(() {
        _receiptExtraction = extraction;
        if (visibleTotal > 0 && visibleTotal.isFinite) {
          _amountController.text = visibleTotal.toStringAsFixed(2);
          _cardFeeOverride = null;
        } else if (_editing || _copying) {
          _cardFeeOverride ??= false;
        }

        if (matched != null) {
          final id = matched['id']?.toString();
          _counterpartyId = (id ?? '').isEmpty ? null : id;
          _counterpartyController.text =
              matched['name']?.toString() ?? vendorName;
          final defaultCategoryId = matched['default_category_id']?.toString();
          if (_direction == 'expense' &&
              (defaultCategoryId ?? '').isNotEmpty &&
              _categories.any(
                (category) => category['id']?.toString() == defaultCategoryId,
              )) {
            _categoryId = defaultCategoryId;
          }
        } else if (vendorName.isNotEmpty) {
          _counterpartyId = null;
          _counterpartyController.text = vendorName;
        }

        if (receiptDate != null) {
          _date = receiptDate;
        }

        _mergeReceiptNote(_receiptNote(extraction));
        _receiptReadMessage = candidates.length > 1
            ? 'Multiple saved names match this receipt. Review the payee before saving.'
            : tr('receiptReadReview');
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _receiptReadMessage = receiptAiFailureMessage(error);
        // The cause is shown at the scanner, not as an unrelated save error.
        _error = null;
      });
    } finally {
      if (mounted) setState(() => _readingReceipt = false);
    }
  }

  void _applyQuickTemplate(
    Map<String, dynamic> item, {
    bool updateState = true,
  }) {
    void apply() {
      _direction = item['direction']?.toString() == 'income'
          ? 'income'
          : 'expense';
      final account = item['account_id']?.toString();
      final category = item['category_id']?.toString();
      final vendor = item['vendor_id']?.toString();
      if (_accounts.any((x) => x['id']?.toString() == account)) {
        _accountId = account;
      }
      if (_categories.any((x) => x['id']?.toString() == category)) {
        _categoryId = category;
      }
      if (vendor != null &&
          _counterparties.any((x) => x['id']?.toString() == vendor)) {
        _counterpartyId = vendor;
        _counterpartyController.text = item['vendor']?.toString() ?? '';
      } else {
        _counterpartyId = null;
        _counterpartyController.text = item['vendor']?.toString() ?? '';
      }
      final remarks = item['remarks']?.toString() ?? '';
      if (remarks.isNotEmpty) _remarksController.text = remarks;
    }

    if (updateState) {
      setState(apply);
    } else {
      apply();
    }
  }

  void _selectCounterparty(Map<String, dynamic> item) {
    final id = item['id']?.toString();
    final name = item['name']?.toString() ?? '';
    final defaultCategoryId = item['default_category_id']?.toString();

    setState(() {
      _counterpartyId = (id ?? '').isEmpty ? null : id;
      _counterpartyController.text = name;

      // A newly selected payee starts with its saved default category.
      // Editing the category afterward changes only this transaction.
      if (_direction == 'expense' &&
          (defaultCategoryId ?? '').isNotEmpty &&
          _categories.any(
            (category) => category['id']?.toString() == defaultCategoryId,
          )) {
        _categoryId = defaultCategoryId;
      }
    });
  }

  Future<void> _pickPayrollEmployee() async {
    final roster = await OfflineJobAdminService().cachedEmployees(widget.businessId);
    if (!mounted || !_selectPayrollEmployee) return;
    final employees = <({String id, String name, String nickname})>[
      for (final row in roster)
        if (row['id'] is String && row['name'] is String &&
            (row['name'] as String).trim().isNotEmpty)
          (id: row['id'] as String, name: (row['name'] as String).trim(),
            nickname: row['nickname']?.toString().trim() ?? ''),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (employees.isEmpty) {
      setState(() => _error = 'No employee names are saved on this device.');
      return;
    }
    final selected = await showDialog<({String id, String name})>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('Select employee'),
        children: [
          for (final employee in employees)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, (id: employee.id, name: employee.name)),
              child: Text(employee.nickname.isEmpty || employee.nickname == employee.name
                  ? employee.name : '${employee.name} (${employee.nickname})'),
            ),
        ],
      ),
    );
    if (!mounted || selected == null || !_selectPayrollEmployee) return;
    setState(() {
      _payrollEmployee = selected;
      _counterpartyId = null;
      _counterpartyController.text = selected.name;
      _error = null;
    });
  }

  Future<void> _pickCounterparty() async {
    FocusScope.of(context).unfocus();
    final initialName = _counterpartyController.text;
    var query = initialName.trim();

    final selected = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final normalized = query.toLowerCase();
            final similar = ReceiptPayeeMatcher.candidates(query, _counterparties);
            final matches = [
              ...similar,
              for (final item in _counterparties)
                if (item['active'] != false && !similar.contains(item) &&
                    (item['name']?.toString() ?? '').toLowerCase().contains(normalized))
                  item,
            ].take(100);

            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
              ),
              child: SizedBox(
                height: MediaQuery.sizeOf(sheetContext).height * 0.72,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: TextFormField(
                        initialValue: initialName,
                        autofocus: true,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          labelText: _direction == 'income'
                              ? tr('findPayer')
                              : tr('findPayee'),
                          hintText: tr('searchByName'),
                          prefixIcon: const Icon(Icons.search),
                          border: const OutlineInputBorder(),
                        ),
                        onChanged: (value) =>
                            setSheetState(() => query = value.trim()),
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        children: [
                          if (query.isNotEmpty && similar.isEmpty)
                            ListTile(
                              leading: const Icon(Icons.add_circle_outline),
                              title: Text('Use "$query"'),
                              subtitle: Text(tr('newPayee')),
                              onTap: () =>
                                  Navigator.pop(sheetContext, <String, dynamic>{
                                    'id': null,
                                    'name': query,
                                    'default_category_id': null,
                                    'default_surcharge_percent': 0,
                                  }),
                            ),
                          ...matches.map(
                            (item) => ListTile(
                              leading: const Icon(Icons.storefront_outlined),
                              title: Text(
                                item['name']?.toString() ?? '',
                                style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              onTap: () => Navigator.pop(sheetContext, item),
                            ),
                          ),
                        ],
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

    if (selected != null && mounted) _selectCounterparty(selected);
  }

  Future<void> _pickCategory() async {
    FocusScope.of(context).unfocus();
    var query = '';
    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          final matches = _orderedCategories.where((item) {
            final name = item['name']?.toString() ?? '';
            return name.toLowerCase().contains(query);
          }).toList();

          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: SafeArea(
              top: false,
              child: FractionallySizedBox(
                heightFactor: 0.85,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: TextField(
                        autofocus: true,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          labelText: tr('searchCategories'),
                          prefixIcon: const Icon(Icons.search),
                          border: const OutlineInputBorder(),
                        ),
                        onChanged: (value) => setSheetState(
                          () => query = value.trim().toLowerCase(),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListView.builder(
                        key: ValueKey(query),
                        primary: false,
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        itemCount: matches.isEmpty ? 1 : matches.length,
                        itemBuilder: (context, index) {
                          if (matches.isEmpty) {
                            return ListTile(
                              title: Text(tr('noMatchingCategories')),
                            );
                          }
                          final item = matches[index];
                          final id = item['id']?.toString();
                          final isSelected = id == _categoryId;
                          return ListTile(
                            selected: isSelected,
                            leading: Icon(
                              isSelected
                                  ? Icons.check_circle
                                  : Icons.circle_outlined,
                            ),
                            title: Text(item['name']?.toString() ?? ''),
                            onTap: () => Navigator.pop(sheetContext, id),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );

    if (selected != null && mounted) {
      setState(() => _categoryId = selected);
    }
  }

  Future<void> _chooseQuickTemplate() async {
    if (_quickTemplates.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'No quick transactions are defined yet. Add them in Settings.',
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
                'Quick transactions',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
            ..._quickTemplates.map(
              (item) => ListTile(
                leading: Icon(
                  item['direction']?.toString() == 'income'
                      ? Icons.south_west
                      : Icons.north_east,
                ),
                title: Text(item['name']?.toString() ?? ''),
                subtitle: Text(
                  <String>[
                    if ((item['vendor']?.toString() ?? '').isNotEmpty)
                      item['vendor'].toString(),
                    if ((item['category']?.toString() ?? '').isNotEmpty)
                      item['category'].toString(),
                    if ((item['account']?.toString() ?? '').isNotEmpty)
                      item['account'].toString(),
                  ].join(' • '),
                ),
                onTap: () => Navigator.pop(sheetContext, item),
              ),
            ),
          ],
        ),
      ),
    );

    if (selected != null && mounted) _applyQuickTemplate(selected);
  }

  DateTime _calculatedNextTransaction(String frequency) {
    final start = DateTime(_date.year, _date.month, _date.day);
    final today = DateTime.now();
    final cutoff = DateTime(today.year, today.month, today.day);
    DateTime occurrence(int n) {
      if (frequency == 'daily') {
        return DateTime(start.year, start.month, start.day + n);
      }
      if (frequency == 'weekly') {
        return DateTime(start.year, start.month, start.day + 7 * n);
      }
      if (frequency == 'biweekly') {
        return DateTime(start.year, start.month, start.day + 14 * n);
      }
      final months = frequency == 'yearly' ? 12 * n : n;
      final targetFirst = DateTime(start.year, start.month + months);
      final end = DateTime(targetFirst.year, targetFirst.month + 1, 0).day;
      return DateTime(
        targetFirst.year,
        targetFirst.month,
        start.day <= end ? start.day : end,
      );
    }

    for (var n = 1; n < 200000; n++) {
      final next = occurrence(n);
      if (!next.isBefore(cutoff)) return next;
    }
    throw StateError('Cannot calculate next transaction date.');
  }

  Future<void> _pickDate() async {
    _counterpartyFocusNode.unfocus();
    final value = await showDatePicker(
      context: context,
      builder: (pickerContext, child) => Theme(
        data: moduleModalTheme(
          Theme.of(pickerContext),
          _direction == 'income'
              ? BriskersColors.invoices
              : BriskersColors.expenses,
        ),
        child: child!,
      ),
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 3650)),
    );
    if (value != null && mounted) {
      setState(() {
        _date = value;
        if (_repeat) _nextDate = _calculatedNextTransaction(_repeatPreset);
      });
    }
  }

  Future<void> _pickNextDate() async {
    final value = await showDatePicker(
      context: context,
      builder: (pickerContext, child) => Theme(
        data: moduleModalTheme(
          Theme.of(pickerContext),
          _direction == 'income'
              ? BriskersColors.invoices
              : BriskersColors.expenses,
        ),
        child: child!,
      ),
      initialDate: _nextDate,
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 3650)),
    );
    if (value != null && mounted) setState(() => _nextDate = value);
  }

  Future<void> _pickEndDate() async {
    final value = await showDatePicker(
      context: context,
      builder: (pickerContext, child) => Theme(
        data: moduleModalTheme(
          Theme.of(pickerContext),
          _direction == 'income'
              ? BriskersColors.invoices
              : BriskersColors.expenses,
        ),
        child: child!,
      ),
      initialDate: _endDate ?? _nextDate.add(const Duration(days: 365)),
      firstDate: _nextDate,
      lastDate: DateTime.now().add(const Duration(days: 7300)),
    );
    if (value != null && mounted) setState(() => _endDate = value);
  }

  Future<void> _takeReceiptPhoto({bool scanWithAi = false}) async {
    _counterpartyFocusNode.unfocus();
    final file = await _picker.pickImage(
      source: ImageSource.camera,
      imageQuality: 82,
      maxWidth: 2200,
    );
    if (file != null && mounted) {
      setState(() => _receipts = [..._receipts, file]);
      if (scanWithAi) await _readReceipt(file);
    }
  }

  Future<void> _addReceipts({bool scanWithAi = false}) async {
    _counterpartyFocusNode.unfocus();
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
              title: Text(tr('takePhoto')),
              onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(
                Icons.photo_library_outlined,
                color: Color(0xFF2468BB),
              ),
              title: Text(tr('chooseFromGallery')),
              onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null) return;

    if (source == ImageSource.gallery) {
      final files = await _picker.pickMultiImage(
        imageQuality: 82,
        maxWidth: 2200,
      );
      if (files.isNotEmpty && mounted) {
        setState(() => _receipts = [..._receipts, ...files]);
        if (scanWithAi) await _readReceipt(files.first);
      }
    } else {
      await _takeReceiptPhoto(scanWithAi: scanWithAi);
    }
  }

  String _mimeType(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }

  (String, int) get _repeatParts {
    switch (_repeatPreset) {
      case 'daily':
        return ('daily', 1);
      case 'weekly':
        return ('weekly', 1);
      case 'biweekly':
        return ('weekly', 2);
      case 'yearly':
        return ('yearly', 1);
      default:
        return ('monthly', 1);
    }
  }

  Future<void> _saveOwnerAccount() async {
    if (_saving || _accountId == null) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final grant = await DeviceOwnerAuthorization.instance.authority
          .authorizeSession(widget.businessId);
      await _offlineFinancial.updatePayrollExpenseAccount(
        widget.businessId,
        widget.editTransactionId!,
        expectedAccountId: _original!['account_id'].toString(),
        accountId: _accountId!,
        grant: grant,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _ownerAccountFields() {
    final original = _original!;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(_counterpartyController.text, style: Theme.of(context).textTheme.titleLarge),
        Text('\$${_amountController.text} · ${_date.month}/${_date.day}/${_date.year}'),
        Text(original['category']?.toString() ?? 'Payroll'),
        if (_contextLabel != null) Text(_contextLabel!),
        if (_remarksController.text.isNotEmpty) Text(_remarksController.text),
        if (original['payment_method'] != null)
          Text(original['payment_method'].toString()),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          initialValue: _accountId,
          decoration: const InputDecoration(labelText: 'Account'),
          items: [
            for (final account in _accounts)
              if (account['active'] != false || account['id'] == _accountId)
                DropdownMenuItem(
                  value: account['id'].toString(),
                  child: Text(account['name'].toString()),
                ),
          ],
          onChanged: _saving ? null : (value) => setState(() => _accountId = value),
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ],
      ],
    );
  }

  Future<void> _stageOriginalCopyReceipts(
    List<Map<String, dynamic>> staged,
  ) async {
    final original = _original!;
    final id = widget.copyTransactionId!;
    final attachments = (original['attachments'] as List? ?? []).whereType<Map>();
    for (final attachment in attachments) {
      final path = attachment['local_file_path']?.toString() ?? '';
      final local = path.isEmpty ? null : File(path);
      final filename = attachment['filename']?.toString() ?? 'receipt.jpg';
      var file = local != null && await local.exists() ? local : null;
      if (file == null) {
        final cache = LocalAttachmentCache();
        final bucket = attachment['bucket']?.toString() ?? 'briskers-private';
        final key = attachment['key']?.toString() ?? '';
        file = await cache.existing(bucket, key);
        if (file == null && !BriskersConnectionModeController.instance.forceOffline) {
          file = await cache.getOrDownload(bucket, key);
        }
      }
      final bytes = await file?.readAsBytes();
      if (bytes == null || bytes.isEmpty) {
        throw StateError('The original receipt is unavailable on this device. The copy has not been saved.');
      }
      staged.add({
        'filename': filename, 'mime_type': attachment['mime_type'] ?? _mimeType(filename),
        'bytes': bytes,
      });
    }
    final originals = ExpenseIqLocalPhotoSync();
    final indexed = await originals.localForExpense(widget.businessId, id);
    final filename = indexed?['filename']?.toString();
    if (filename != null && !attachments.any((row) => row['filename'] == filename)) {
      final recovered = await originals.originalOnDevice(widget.businessId, id, indexed!);
      if (recovered == null) {
        throw StateError('Open the original expense and recover its receipt photo before copying.');
      }
      staged.add({'filename': filename, 'mime_type': _mimeType(filename), 'bytes': recovered});
    }
    final expected = int.tryParse(original['receipt_count']?.toString() ?? '') ?? 0;
    if (staged.length < expected) {
      throw StateError('Some original photos are unavailable on this device. The copy has not been saved.');
    }
  }

  Future<void> _save() async {
    if (_ownerAccountEdit) {
      await _saveOwnerAccount();
      return;
    }
    if (_saving || _missingOriginal) return;
    final enteredAmount = num.tryParse(_amountController.text.trim());
    if (enteredAmount == null || enteredAmount <= 0 || !(enteredAmount * 100).isFinite) {
      setState(() => _error = 'Enter a valid amount.');
      return;
    }
    final rounded = ReceiptCardFee.total(
      enteredAmount, _applyCardFee ? _cardFeePercent : 0,
    );
    if (_accountId == null || _categoryId == null) {
      setState(() => _error = 'Select an account and category.');
      return;
    }
    final payrollEmployee = _selectPayrollEmployee ? _payrollEmployee : null;
    if (_selectPayrollEmployee && (payrollEmployee == null ||
        _counterpartyId != null || _counterpartyController.text.trim() != payrollEmployee.name)) {
      setState(() => _error = 'Select an employee for this Payroll expense.');
      return;
    }

    if (_copying) {
      final original = _original!;
      final template = original['recurring_rule'];
      if (original['recurring_rule_id'] != null && template is! Map) {
        setState(() => _error = 'The original recurring schedule is missing on this device.');
        return;
      }
      final identical = rounded == num.tryParse(original['amount']?.toString() ?? '') &&
          _date.toIso8601String().split('T').first ==
            (original['date'] ?? original['transaction_date']).toString().split('T').first &&
          _accountId == original['account_id'] &&
          _categoryId == original['category_id'] &&
          _counterpartyController.text.trim() == (original['counterparty']?.toString().trim() ?? '') &&
          _remarksController.text.trim() == (original['remarks']?.toString().trim() ?? '');
      if (identical) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Save identical transaction?'),
            content: const Text('This copy will appear as a separate transaction in Expenses.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Save copy')),
            ],
          ),
        );
        if (confirmed != true || !mounted || _saving) return;
      }
    }
    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final counterpartyName = _counterpartyController.text.trim();

      if(_localRecurring) {
        final receipts=<Map<String,dynamic>>[];
        for(final photo in _receipts) {
          receipts.add({'filename':photo.name,'mime_type':_mimeType(photo.name),'bytes':await photo.readAsBytes()});
        }
        await LocalRecurringExpenseEdit.save(widget.businessId,widget.editTransactionId!,{
          'amount_minor':(rounded*100).round(),'account_id':_accountId,'account':_selectedAccountName(),
          'category_id':_categoryId,'category':_selectedCategoryName(),'vendor_id':_counterpartyId,
          'counterparty':counterpartyName,'date':_date.toIso8601String().substring(0,10),
          'remarks':_remarksController.text.trim(),'job_id':_jobId,'document_id':_documentId,
        },receipts,extraction:_receiptExtraction==null?null:{..._receiptExtraction!,'review_confirmed':true,'extraction_source':'independent_online_ai'});
        if(mounted)Navigator.pop(context,true);
        return;
      }

      // Ordinary income and expenses are local-first even in Auto mode.
      // Recurring rules still require online operations. Reviewed receipt
      // details and photos commit atomically with ordinary local transactions.
      final localFirst =
          BriskersConnectionModeController.instance.forceOffline ||
          (!_repeat && _recurringRuleId == null);
      if (localFirst || _copying) {
        if (_repeat && !_copying) {
          setState(() {
            _saving = false;
            _error = 'Recurring scheduling needs a connection. Turn Repeat off to save this transaction offline.';
          });
          return;
        }

        final stagedReceipts = <Map<String, dynamic>>[];
        if (_copying) await _stageOriginalCopyReceipts(stagedReceipts);
        for (final receipt in _receipts) {
          stagedReceipts.add({
            'filename': receipt.name,
            'mime_type': _mimeType(receipt.name),
            'bytes': await receipt.readAsBytes(),
          });
        }

        if (_copying && _repeat) {
          final originalRule = _original?['recurring_rule'];
          final frequency = _repeatPreset == 'biweekly' ? 'weekly' : _repeatPreset;
          final interval = _repeatPreset == 'biweekly' ? 2
              : originalRule is Map && originalRule['frequency'] == frequency
                  ? _sourceRepeatInterval ?? 1 : 1;
          await LocalRecurringExpenseEdit.copy(
            widget.businessId, widget.copyTransactionId!,
            {
              'direction': _direction, 'amount_minor': (rounded * 100).round(),
              'account_id': _accountId, 'account': _selectedAccountName(),
              'category_id': _categoryId, 'category': _selectedCategoryName(),
              'vendor_id': _counterpartyId, 'counterparty': counterpartyName,
              'remarks': _remarksController.text.trim(),
              'date': _date.toIso8601String().split('T').first,
              'job_id': _jobId, 'document_id': _documentId,
            },
            {
              'frequency': frequency, 'interval_count': interval, 'is_repeating': true,
              'next_date': _nextDate.toIso8601String().split('T').first,
              'end_date': _endDate?.toIso8601String().split('T').first,
            },
            stagedReceipts,
          );
          if (mounted) Navigator.pop(context, true);
          return;
        }

        if (_editing) {
          await _offlineFinancial.updateLocalTransaction(
            widget.businessId,
            widget.editTransactionId!,
            direction: _direction,
            accountId: _accountId!,
            accountName: _selectedAccountName(),
            categoryId: _categoryId!,
            categoryName: _selectedCategoryName(),
            amount: rounded,
            date: _date,
            jobId: _jobId,
            documentId: _documentId,
            counterpartyId: _counterpartyId,
            counterpartyName: counterpartyName.isEmpty
                ? null
                : counterpartyName,
            remarks: _remarksController.text.trim().isEmpty
                ? null
                : _remarksController.text.trim(),
            contextLabel: _contextLabel,
            receipts: stagedReceipts,
            // Save Transaction is the owner's explicit confirmation of the
            // scanned suggestion; never upload or persist an unconfirmed scan.
            receiptExtraction: _receiptExtraction == null
                ? null
                : {
                    ..._receiptExtraction!,
                    'review_confirmed': true,
                    'extraction_source': 'independent_online_ai',
                  },
          );
        } else {
          await _offlineFinancial.createLocalTransaction(
            widget.businessId,
            payrollEmployeeId: payrollEmployee?.id,
            direction: _direction,
            accountId: _accountId!,
            accountName: _selectedAccountName(),
            categoryId: _categoryId!,
            categoryName: _selectedCategoryName(),
            amount: rounded,
            date: _date,
            jobId: _jobId,
            documentId: _documentId,
            counterpartyId: _counterpartyId,
            counterpartyName: counterpartyName.isEmpty
                ? null
                : counterpartyName,
            remarks: _remarksController.text.trim().isEmpty
                ? null
                : _remarksController.text.trim(),
            contextLabel: _contextLabel,
            copySourceId: widget.copyTransactionId,
            receipts: stagedReceipts,
            // Save Transaction is the owner's explicit confirmation of the
            // scanned suggestion; never upload or persist an unconfirmed scan.
            receiptExtraction: _receiptExtraction == null
                ? null
                : {
                    ..._receiptExtraction!,
                    'review_confirmed': true,
                    'extraction_source': 'independent_online_ai',
                  },
          );
        }

        if (!BriskersConnectionModeController.instance.forceOffline) {
          // The local transaction and totals were committed already. Sync is
          // best-effort and never delays or reverses the successful local save.
          unawaited(
            _offlineFinancial
                .flush(widget.businessId)
                .catchError((Object _) {}),
          );
        }
        if (!mounted) return;
        Navigator.pop(context, true);
        return;
      }

      String transactionId;

      if (_editing) {
        transactionId = widget.editTransactionId!;
        await _api.updateManualTransaction(
          widget.businessId,
          transactionId,
          direction: _direction,
          accountId: _accountId!,
          categoryId: _categoryId!,
          amount: rounded,
          date: _date,
          jobId: _jobId,
          documentId: _documentId,
          counterpartyId: _counterpartyId,
          counterpartyName: counterpartyName.isEmpty ? null : counterpartyName,
          remarks: _remarksController.text.trim().isEmpty
              ? null
              : _remarksController.text.trim(),
        );
      } else {
        transactionId = await _api.createManualTransaction(
          widget.businessId,
          direction: _direction,
          accountId: _accountId!,
          categoryId: _categoryId!,
          amount: rounded,
          date: _date,
          jobId: _jobId,
          documentId: _documentId,
          counterpartyId: _counterpartyId,
          counterpartyName: counterpartyName.isEmpty ? null : counterpartyName,
          remarks: _remarksController.text.trim().isEmpty
              ? null
              : _remarksController.text.trim(),
        );
      }

      for (final receipt in _receipts) {
        await _api.uploadExpensePhoto(
          widget.businessId,
          transactionId,
          filename: receipt.name,
          mimeType: _mimeType(receipt.name),
          bytes: await receipt.readAsBytes(),
        );
      }

      if (_receiptExtraction != null) {
        await _api.applyExpenseReceiptExtraction(
          widget.businessId,
          transactionId,
          _receiptExtraction!,
        );
      }

      if (widget.allowRecurring && !_linked && !_copying && !_localRecurring) {
        if (_repeat) {
          var recurringVendorId = _counterpartyId;
          if (recurringVendorId == null && counterpartyName.isNotEmpty) {
            final refreshed = await _api.transactionDetail(
              widget.businessId,
              transactionId,
            );
            recurringVendorId = refreshed['counterparty_id']?.toString();
          }
          final repeatParts = _repeatParts;
          _recurringRuleId = await _api.saveRecurringTransaction(
            widget.businessId,
            ruleId: _recurringRuleId,
            sourceTransactionId: transactionId,
            direction: _direction,
            vendorId: recurringVendorId,
            accountId: _accountId!,
            categoryId: _categoryId!,
            amount: rounded,
            remarks: _remarksController.text.trim().isEmpty
                ? null
                : _remarksController.text.trim(),
            frequency: repeatParts.$1,
            intervalCount: repeatParts.$2,
            nextDate: _nextDate,
            endDate: _endDate,
          );
        } else if (_recurringRuleId != null) {
          await _api.stopRecurringTransaction(
            widget.businessId,
            _recurringRuleId!,
          );
        }
      }

      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cardFeePercent = _cardFeePercent;
    final title = _editing
        ? tr('editTransaction')
        : _copying
        ? tr('copyTransaction')
        : _direction == 'income'
        ? tr('addIncome')
        : tr('addExpense');

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isIncome = _direction == 'income';
    final accent = isIncome
        ? ExpenseEntryStyle.income
        : ExpenseEntryStyle.expense;
    final accentInk = ExpenseEntryStyle.ink(accent, colors);
    final scanInk = ExpenseEntryStyle.ink(ExpenseEntryStyle.scan, colors);
    final quickEnabled = _quickTemplates.isNotEmpty;
    final compactHeader =
        MediaQuery.sizeOf(context).width < 365 ||
        MediaQuery.textScalerOf(context).scale(14) > 18;

    return Scaffold(
      backgroundColor: theme.brightness == Brightness.dark
          ? colors.surface
          : ExpenseEntryStyle.canvas,
      appBar: ApprovedTasksHeader(
        title: title,
        titleFontSize: 19,
        titleMaxLines: 2,
        actions: [
          if (!_editing && !_missingOriginal)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: Tooltip(
                message: quickEnabled
                    ? tr('quickTransaction')
                    : 'No quick transactions are defined',
                child: Material(
                  color: quickEnabled
                      ? ExpenseEntryStyle.quickSurface
                      : colors.surface,
                  borderRadius: BorderRadius.circular(12),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: _saving
                        ? null
                        : () {
                            _counterpartyFocusNode.unfocus();
                            _chooseQuickTemplate();
                          },
                    child: SizedBox(
                      width: compactHeader ? 44 : 81,
                      height: 44,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.bolt,
                            size: 19,
                            color: quickEnabled
                                ? ExpenseEntryStyle.quick
                                : colors.onSurfaceVariant,
                          ),
                          if (!compactHeader) ...[
                            const SizedBox(width: 3),
                            Flexible(
                              child: Text(
                                tr('quickTransaction'),
                                maxLines: 2,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  color: quickEnabled
                                      ? ExpenseEntryStyle.quick
                                      : colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      bottomNavigationBar: _loading || _missingOriginal
          ? null
          : SafeArea(
              top: false,
              minimum: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(52),
                  ),
                  onPressed:
                      _saving ||
                          _optionsLoading ||
                          _accounts.isEmpty ||
                          _categories.isEmpty
                      ? null
                      : _save,
                  icon: _saving
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_outlined),
                  label: Text(_saving ? tr('saving') : tr('saveTransaction')),
                ),
              ),
            ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _missingOriginal
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  _error ?? 'The original expense details are unavailable.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : _ownerAccountEdit
          ? _ownerAccountFields()
          : Theme(
              data: theme.copyWith(
                inputDecorationTheme: ExpenseEntryStyle.fields(colors, accent),
              ),
              child: ListView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                children: [
                  if (_optionsLoading) ...[
                    const LinearProgressIndicator(),
                    const SizedBox(height: 8),
                    const Text('Loading saved accounts and categories…'),
                    const SizedBox(height: 16),
                  ],
                  if ((_contextLabel ?? '').isNotEmpty) ...[
                    Card(
                      margin: EdgeInsets.zero,
                      color: ExpenseEntryStyle.tint(
                        accent,
                        colors.surface,
                        .075,
                      ),
                      surfaceTintColor: Colors.transparent,
                      clipBehavior: Clip.antiAlias,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(color: accent.withValues(alpha: .18)),
                      ),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          border: BorderDirectional(
                            start: BorderSide(color: accent, width: 4),
                          ),
                        ),
                        child: ListTile(
                          leading: CircleAvatar(
                            radius: 15,
                            backgroundColor: ExpenseEntryStyle.tint(
                              accent,
                              colors.surface,
                              .15,
                            ),
                            foregroundColor: accentInk,
                            child: const Icon(Icons.link_outlined, size: 18),
                          ),
                          title: const Text(
                            'Linked automatically',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            _contextLabel!,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: accentInk,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],
                  SegmentedButton<String>(
                    style: ButtonStyle(
                      backgroundColor: WidgetStateProperty.resolveWith(
                        (states) => states.contains(WidgetState.selected)
                            ? ExpenseEntryStyle.tint(
                                accent,
                                colors.surface,
                                .12,
                              )
                            : colors.surface,
                      ),
                      foregroundColor: WidgetStateProperty.resolveWith(
                        (states) => states.contains(WidgetState.selected)
                            ? accentInk
                            : colors.onSurface,
                      ),
                      side: WidgetStatePropertyAll(
                        BorderSide(color: colors.outlineVariant),
                      ),
                    ),
                    segments: [
                      ButtonSegment<String>(
                        value: 'expense',
                        label: Text(
                          'Expense',
                          style: TextStyle(
                            color: ExpenseEntryStyle.ink(
                              ExpenseEntryStyle.expense,
                              colors,
                            ),
                          ),
                        ),
                        icon: Icon(
                          Icons.north_east,
                          color: ExpenseEntryStyle.ink(
                            ExpenseEntryStyle.expense,
                            colors,
                          ),
                        ),
                      ),
                      ButtonSegment<String>(
                        value: 'income',
                        label: Text(
                          'Income',
                          style: TextStyle(
                            color: ExpenseEntryStyle.ink(
                              ExpenseEntryStyle.income,
                              colors,
                            ),
                          ),
                        ),
                        icon: Icon(
                          Icons.south_west,
                          color: ExpenseEntryStyle.ink(
                            ExpenseEntryStyle.income,
                            colors,
                          ),
                        ),
                      ),
                    ],
                    selected: {_direction},
                    onSelectionChanged: _saving
                        ? null
                        : (value) => setState(() {
                            _direction = value.first;
                            _categoryId = null;
                            if (_linked && _direction == 'expense') {
                              for (final item in _categories) {
                                if ((item['name']
                                            ?.toString()
                                            .trim()
                                            .toLowerCase() ??
                                        '') ==
                                    'customer parts') {
                                  _categoryId = item['id']?.toString();
                                  break;
                                }
                              }
                            }
                          }),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            backgroundColor: colors.surface,
                            foregroundColor: scanInk,
                            side: BorderSide(
                              color: scanInk.withValues(alpha: .32),
                            ),
                            minimumSize: const Size.fromHeight(42),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          onPressed: _saving || _readingReceipt
                              ? null
                              : () => _addReceipts(),
                          icon: const Icon(Icons.add_a_photo_outlined),
                          label: Text(
                            _receipts.isEmpty
                                ? tr('attachPhoto')
                                : '${_receipts.length} ${tr('photosAttached')}',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            backgroundColor: colors.surface,
                            foregroundColor: scanInk,
                            side: BorderSide(
                              color: scanInk.withValues(alpha: .32),
                            ),
                            minimumSize: const Size.fromHeight(42),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          onPressed: _saving || _readingReceipt
                              ? null
                              : () => _addReceipts(scanWithAi: true),
                          icon: _readingReceipt
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.document_scanner_outlined),
                          label: Text(
                            _readingReceipt
                                ? tr('readingReceipt')
                                : tr('scanWithAi'),
                          ),
                        ),
                      ),
                    ],
                  ),
                  // Re-use the *already attached* photo after enrollment or
                  // a transient failure, without adding a duplicate attachment.
                  if (_receipts.isNotEmpty)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: _saving || _readingReceipt
                            ? null
                            : () => _readReceipt(_receipts.first),
                        style: TextButton.styleFrom(foregroundColor: scanInk),
                        icon: const Icon(
                          Icons.auto_fix_high_outlined,
                          size: 17,
                        ),
                        label: const Text('Scan attached receipt'),
                      ),
                    ),
                  if ((_receiptReadMessage ?? '').isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(top: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: ExpenseEntryStyle.tint(
                          ExpenseEntryStyle.scan,
                          colors.surface,
                          .08,
                        ),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: [
                          if (_receiptReadMessage ==
                              tr('receiptReadReview')) ...[
                            Icon(Icons.check, size: 17, color: scanInk),
                            const SizedBox(width: 7),
                          ],
                          Expanded(
                            child: Text(
                              _receiptReadMessage!,
                              style: TextStyle(
                                color: colors.onSurface,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if ((_receiptReadMessage ?? '').isNotEmpty &&
                      (_receiptReadMessage!.contains('could not') ||
                          _receiptReadMessage!.contains('unavailable') ||
                          _receiptReadMessage!.contains('expired') ||
                          _receiptReadMessage!.contains('limit') ||
                          _receiptReadMessage!.contains('did not return')))
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'No expense has been submitted by this failed scan. '
                        'The attached receipt can be saved with manual details.',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  if (_receipts.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: ExpenseReceiptAttachments(
                        receipts: _receipts,
                        enabled: !_saving && !_readingReceipt,
                        onChanged: (receipts) => setState(() {
                          _receipts = receipts;
                        }),
                      ),
                    ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _amountController,
                    focusNode: _amountFocusNode,
                    autofocus: false,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    textInputAction: TextInputAction.next,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                    decoration: InputDecoration(
                      labelText: cardFeePercent > 0 && _applyCardFee
                          ? 'Amount before fee'
                          : tr('amount'),
                      suffixIcon: IconButton(
                        tooltip: 'Amount calculator',
                        icon: const Icon(Icons.calculate_outlined),
                        onPressed: _saving
                            ? null
                            : () async {
                                final cents = await showAmountCalculator(
                                  context,
                                  initial: _amountController.text,
                                );
                                if (cents != null && mounted) {
                                  setState(
                                    () => _amountController.text = (cents / 100)
                                        .toStringAsFixed(2),
                                  );
                                }
                              },
                      ),
                      prefixText: '\$',
                    ),
                  ),
                  if (cardFeePercent > 0) ...[
                    const SizedBox(height: 4),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        'Add ${cardFeePercent.toStringAsFixed(cardFeePercent == cardFeePercent.roundToDouble() ? 0 : 2)}% credit card fee',
                      ),
                      subtitle: _applyCardFee
                          ? ValueListenableBuilder<TextEditingValue>(
                              valueListenable: _amountController,
                              builder: (context, value, _) {
                                final amount = num.tryParse(value.text.trim());
                                if (amount == null ||
                                    amount <= 0 ||
                                    !(amount * 100).isFinite) {
                                  return const SizedBox.shrink();
                                }
                                final total = ReceiptCardFee.total(
                                  amount,
                                  cardFeePercent,
                                );
                                final fee =
                                    total - ReceiptCardFee.total(amount, 0);
                                return Text(
                                  'Fee \$${fee.toStringAsFixed(2)} • Total \$${total.toStringAsFixed(2)}',
                                );
                              },
                            )
                          : const Text(
                              'Turn on if the amount excludes the fee.',
                            ),
                      value: _applyCardFee,
                      onChanged: _saving
                          ? null
                          : (value) => setState(() => _cardFeeOverride = value),
                    ),
                  ],
                  const SizedBox(height: 12),
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: _saving
                        ? null
                        : _selectPayrollEmployee
                        ? _pickPayrollEmployee
                        : _pickCounterparty,
                    child: InputDecorator(
                      decoration: InputDecoration(
                        labelText: _selectPayrollEmployee
                            ? 'Employee'
                            : _direction == 'income'
                            ? tr('payer')
                            : tr('payee'),
                        hintText: _selectPayrollEmployee
                            ? 'Select employee'
                            : _direction == 'income'
                            ? tr('selectPayer')
                            : tr('selectPayee'),
                        suffixIcon: const Icon(Icons.search),
                      ),
                      child: Text(
                        _counterpartyController.text.trim().isEmpty
                            ? (_selectPayrollEmployee
                                  ? 'Select employee'
                                  : _direction == 'income'
                                  ? 'Select a payer'
                                  : 'Select a payee')
                            : _counterpartyController.text.trim(),
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: _counterpartyController.text.trim().isEmpty
                              ? Theme.of(context).hintColor
                              : null,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: _saving ? null : _pickCategory,
                    child: InputDecorator(
                      decoration: InputDecoration(
                        labelText: tr('category'),
                        hintText: tr('selectCategory'),
                        suffixIcon: const Icon(Icons.search),
                      ),
                      child: Text(
                        _categoryName(_categoryId),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: _categoryId == null
                              ? Theme.of(context).hintColor
                              : null,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: _accountId,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: _direction == 'income'
                          ? tr('depositedTo')
                          : tr('paidFrom'),
                      hintText: _direction == 'income'
                          ? tr('selectDepositAccount')
                          : tr('selectPaymentAccount'),
                    ),
                    items: _accounts
                        .map(
                          (item) => DropdownMenuItem<String>(
                            value: item['id']?.toString(),
                            child: Text(
                              item['name']?.toString() ?? '',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: _saving
                        ? null
                        : (value) {
                            _counterpartyFocusNode.unfocus();
                            setState(() => _accountId = value);
                          },
                  ),
                  const SizedBox(height: 12),
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    leading: const Icon(Icons.calendar_today_outlined),
                    title: Text(
                      tr('transactionDate'),
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                    subtitle: Text(
                      '${_date.month}/${_date.day}/${_date.year}',
                      style: TextStyle(
                        fontSize: 16,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _saving ? null : _pickDate,
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    inputFormatters: const [
                      FirstLetterCapitalizationFormatter(),
                    ],
                    controller: _remarksController,
                    minLines: 2,
                    maxLines: 5,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      labelText: tr('descriptionNotes'),
                    ),
                  ),

                  if (widget.allowRecurring &&
                      !_linked &&
                      !_copying &&
                      !_localRecurring) ...[
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(tr('repeatTransaction')),
                      subtitle: const Text(
                        'Repeating transactions also appear in the Recurring Transactions list.',
                      ),
                      value: _repeat,
                      onChanged: _saving
                          ? null
                          : (value) => setState(() {
                              _repeat = value;
                              if (value) {
                                _nextDate = _calculatedNextTransaction(
                                  _repeatPreset,
                                );
                              }
                            }),
                    ),
                    if (_repeat) ...[
                      DropdownButtonFormField<String>(
                        initialValue: _repeatPreset,
                        decoration: const InputDecoration(labelText: 'Repeat'),
                        items: const [
                          DropdownMenuItem(
                            value: 'daily',
                            child: Text('Daily'),
                          ),
                          DropdownMenuItem(
                            value: 'weekly',
                            child: Text('Weekly'),
                          ),
                          DropdownMenuItem(
                            value: 'biweekly',
                            child: Text('Every 2 weeks'),
                          ),
                          DropdownMenuItem(
                            value: 'monthly',
                            child: Text('Monthly'),
                          ),
                          DropdownMenuItem(
                            value: 'yearly',
                            child: Text('Yearly'),
                          ),
                        ],
                        onChanged: _saving
                            ? null
                            : (value) {
                                if (value != null) {
                                  setState(() {
                                    _repeatPreset = value;
                                    _nextDate = _calculatedNextTransaction(
                                      value,
                                    );
                                  });
                                }
                              },
                      ),
                      const SizedBox(height: 8),
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 4,
                        ),
                        leading: const Icon(Icons.event_repeat_outlined),
                        title: const Text('Next transaction'),
                        subtitle: Text(
                          '${_nextDate.month}/${_nextDate.day}/${_nextDate.year}',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _saving ? null : _pickNextDate,
                      ),
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 4,
                        ),
                        leading: const Icon(Icons.event_busy_outlined),
                        title: const Text('End date'),
                        subtitle: Text(
                          _endDate == null
                              ? 'No end date'
                              : '${_endDate!.month}/${_endDate!.day}/${_endDate!.year}',
                        ),
                        trailing: _endDate == null
                            ? const Icon(Icons.chevron_right)
                            : IconButton(
                                tooltip: 'No end date',
                                onPressed: _saving
                                    ? null
                                    : () => setState(() => _endDate = null),
                                icon: const Icon(Icons.close),
                              ),
                        onTap: _saving ? null : _pickEndDate,
                      ),
                    ],
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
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
    );
  }
}
