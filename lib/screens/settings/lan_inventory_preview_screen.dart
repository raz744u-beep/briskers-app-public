import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr/qr.dart';

import '../../core/briskers_colors.dart';
import '../../local/local_database_provider.dart';
import '../../services/lan_customer_vehicle_copy.dart';
import '../../services/lan_inventory_session.dart';
import '../../services/lan_job_photo_copy.dart';
import '../../services/lan_general_task_copy.dart';
import '../../services/lan_financial_inventory.dart';
import '../../services/lan_expense_copy.dart';
import '../../services/lan_record_inventory.dart';
import '../payroll/owner_payroll_connection.dart';
import 'lan_pairing_scanner_screen.dart';

class LanInventoryPreviewScreen extends StatelessWidget {
  const LanInventoryPreviewScreen({super.key, required this.businessId});

  final String businessId;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const accent = BriskersColors.settings;
    return Theme(
      data: theme.copyWith(
        colorScheme: theme.colorScheme.copyWith(
          primary: accent,
          onPrimary: Colors.white,
          error: BriskersColors.destructive,
        ),
        appBarTheme: theme.appBarTheme.copyWith(
          backgroundColor: accent,
          foregroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: BriskersColors.customerSave,
            foregroundColor: Colors.white,
            minimumSize: const Size(64, 48),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(minimumSize: const Size(64, 48)),
        ),
        cardTheme: theme.cardTheme.copyWith(
          color: BriskersColors.surface,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: BriskersColors.divider),
          ),
        ),
      ),
      child: _LanInventoryPage(businessId: businessId),
    );
  }
}

class _LanInventoryPage extends StatefulWidget {
  const _LanInventoryPage({required this.businessId});

  final String businessId;

  @override
  State<_LanInventoryPage> createState() => _LanInventoryPageState();
}

class _LanInventoryPageState extends State<_LanInventoryPage> {
  final _code = TextEditingController();
  LanInventorySession? _offer;
  Timer? _expiry;
  LanInventoryDifference? _difference;
  List<LanInventoryEntry>? _sourceInventory;
  bool _busy = false;
  String? _error;
  bool _allowCopy = false;
  String? _comparedCode;
  String? _copyResult;

  @override
  void dispose() {
    _code.dispose();
    _expiry?.cancel();
    final offer = _offer;
    if (offer != null) unawaited(offer.close());
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        final message = '$error';
        setState(() => _error = message);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _start() => _run(() async {
    final addresses = await LanInventorySession.addresses();
    if (!mounted) return;
    if (addresses.isEmpty) {
      throw StateError(
        'Connect this phone to the same private Wi-Fi as the other phone.',
      );
    }
    final address = addresses.length == 1
        ? addresses.single
        : await showDialog<InternetAddress>(
            context: context,
            builder: (dialog) => SimpleDialog(
              title: const Text('Choose this phone’s Wi-Fi address'),
              children: [
                for (final option in addresses)
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(dialog, option),
                    child: Text(option.address),
                  ),
              ],
            ),
          );
    if (address == null || !mounted) return;
    final db = localDatabase;
    final (inventory, recordCopy) = await db.transaction(
      () async => (
        await LanRecordInventory(db).read(widget.businessId),
        _allowCopy
            ? await LanCustomerVehicleCopy(db).share(widget.businessId)
            : null,
      ),
    );
    if (!mounted) return;
    final photoFiles = _allowCopy
        ? await LanJobPhotoCopy(db).offer(widget.businessId)
        : null;
    final financialInventory = _allowCopy
        ? await LanFinancialInventory(db).read(widget.businessId)
        : null;
    if (!mounted) return;
    final offer = await LanInventorySession.offer(
      address: address,
      business: widget.businessId,
      inventory: inventory,
      recordCopy: recordCopy,
      photoFiles: photoFiles,
      financialInventory: financialInventory,
    );
    if (!mounted) {
      await offer.close();
      return;
    }
    setState(() => _offer = offer);
    _expiry = Timer(const Duration(minutes: 5), () {
      if (mounted) setState(() => _offer = null);
    });
  });

  Future<void> _stop() async {
    final offer = _offer;
    _expiry?.cancel();
    setState(() => _offer = null);
    await offer?.close();
  }

  Future<void> _scanCode() async {
    FocusScope.of(context).unfocus();
    final code = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            InheritedTheme.captureAll(context, const LanPairingScannerScreen()),
      ),
    );
    if (!mounted || code == null) return;
    _code.text = code;
    _clearComparison();
  }

  void _clearComparison() => setState(() {
    _difference = null;
    _sourceInventory = null;
    _comparedCode = null;
    _copyResult = null;
    _error = null;
  });

  Future<void> _compare() => _run(() async {
    final code = _code.text;
    _clearComparison();
    final source = await LanInventorySession.fetch(code, widget.businessId);
    if (!mounted) return;
    final here = await LanRecordInventory(
      localDatabase,
    ).read(widget.businessId);
    if (mounted) {
      setState(() {
        _difference = LanRecordInventory.compare(source, here);
        _sourceInventory = source;
        _comparedCode = code;
      });
    }
  });

  Future<void> _copyMissingRecords() => _run(() async {
    final code = _comparedCode;
    final difference = _difference;
    final source = _sourceInventory;
    if (code == null || difference == null || source == null) return;
    final bundle = await LanInventorySession.fetchRecordCopy(
      code,
      widget.businessId,
    );
    if (!mounted) return;
    final sourceById = {for (final entry in source) entry.identity: entry};
    final histories = LanCustomerVehicleCopy.historiesIn(bundle);
    final local = await LanRecordInventory(
      localDatabase,
    ).read(widget.businessId);
    final comparison = LanRecordInventory.compare(source, local);
    final localIds = {for (final row in local) row.identity};
    final missing = {
      for (final entry in comparison.onlyOnSource) entry.identity,
      for (final entry in comparison.unverified)
        if (sourceById.containsKey(entry.identity) &&
            (!localIds.contains(entry.identity) ||
                ((entry.kind == 'invoice' || entry.kind == 'estimate') &&
                    entry.hasDocumentDetail &&
                    comparison.destinationVersions[entry.identity]
                            ?.hasDocumentDetail ==
                        false)))
          entry.identity,
    };
    final savedCustomers = {
      for (final row in local)
        if (row.kind == 'customer') row.identity,
    };
    final copy = LanCustomerVehicleCopy(localDatabase);
    final mediaGaps = await copy.customersWithMissingMedia(
      widget.businessId,
      histories,
    );
    final visible = {
      for (final entry in histories.entries)
        if (entry.value.members.any(missing.contains) ||
            mediaGaps.contains(entry.key))
          entry.key,
    };
    if (!mounted) return;
    final reviewByCustomer = await copy.reviewHistories(
      business: widget.businessId,
      bundle: bundle,
      sourceInventory: source,
      localInventory: local,
      customers: visible,
    );
    if (!mounted) return;
    final candidates = <MapEntry<String, String>>[];
    final heldCustomers = <String>{};
    for (final entry in histories.entries) {
      final group = entry.value;
      if (!visible.contains(entry.key)) continue;
      final counts = <String, int>{};
      for (final id in group.members) {
        final kind = sourceById[id]?.kind;
        if (kind == null || kind == 'customer') continue;
        counts.update(kind, (count) => count + 1, ifAbsent: () => 1);
      }
      if (group.findings.isNotEmpty) counts['finding'] = group.findings.length;
      if (group.inspections.isNotEmpty) {
        counts['inspection'] = group.inspections.length;
      }
      final photos = [...group.findings, ...group.inspections].fold<int>(
        0,
        (count, row) => count + ((row['photos'] as List?)?.length ?? 0),
      );
      if (photos > 0) counts['photo'] = photos;
      final review = reviewByCustomer[entry.key] ?? const [];
      final evidence = [
        if (counts.isNotEmpty)
          counts.entries
              .map(
                (item) =>
                    '${item.value} ${item.key}${item.value == 1 ? '' : 's'}',
              )
              .join(' · '),
        if (savedCustomers.contains(entry.key))
          'Add to existing customer'
        else
          'New customer',
        ...review,
      ];
      if (review.isNotEmpty) heldCustomers.add(entry.key);
      candidates.add(MapEntry(entry.key, [group.name, ...evidence].join('\n')));
    }
    if (candidates.isEmpty) {
      setState(
        () => _copyResult =
            'There are no missing records linked to a customer in this comparison.',
      );
      return;
    }
    candidates.sort(
      (a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()),
    );
    final approved = await _chooseCopy(
      title: 'Choose customer histories',
      instructions: 'Select a customer to copy their linked records together.',
      candidates: candidates,
      unavailable: heldCustomers,
    );
    if (approved == null || !mounted) return;
    final results = await LanCustomerVehicleCopy(localDatabase).copyHistories(
      business: widget.businessId,
      bundle: bundle,
      sourceInventory: source,
      customers: approved,
      fetchPhoto: (key) =>
          LanInventorySession.fetchPhoto(code, widget.businessId, key),
    );
    if (!mounted) return;
    final copied = results.where((result) => result.copied > 0).length;
    final current = results
        .where((result) => result.review == null && result.copied == 0)
        .length;
    final reviewed = results.where((result) => result.review != null).toList();
    final headline =
        'Copied $copied customer histories. ${reviewed.length} need review.';
    final summary = [
      headline,
      if (current > 0) '$current already on this phone.',
      for (final item in reviewed) '${item.name} — ${item.review}',
    ].join('\n');
    setState(() => _copyResult = summary);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(headline)));
    final here = await LanRecordInventory(
      localDatabase,
    ).read(widget.businessId);
    if (mounted) {
      setState(() => _difference = LanRecordInventory.compare(source, here));
    }
  });

  Future<void> _copyIndividualRecords() => _run(() async {
    final source = _sourceInventory;
    final code = _comparedCode;
    if (source == null || code == null) return;
    final business = widget.businessId;
    final bundle = await LanInventorySession.fetchRecordCopy(code, business);
    if (!mounted) return;
    final inventory = LanRecordInventory(localDatabase);
    final local = await inventory.read(business);
    final comparison = LanRecordInventory.compare(source, local);
    final offered = LanCustomerVehicleCopy.individualOffers(business, bundle);
    final copy = LanCustomerVehicleCopy(localDatabase);
    final allowsNew = await copy.allowsNewCustomersAndVehicles(
      business,
      bundle,
    );
    const customerVehicleHold =
        'This phone has newer or unverified customer and vehicle sync history. Missing jobs and documents can still be copied when their linked customers and vehicles are verified here.';
    final candidates = [
      for (final row in comparison.onlyOnSource)
        if (offered.contains(row.identity) &&
            (allowsNew || (row.kind != 'customer' && row.kind != 'vehicle')))
          MapEntry(row.identity, _recordLabel(row)),
      for (final row in comparison.unverified)
        if (comparison.destinationVersions[row.identity] case final saved?
            when offered.contains(row.identity) &&
                !row.pending &&
                row.hasDocumentDetail &&
                {'estimate', 'invoice'}.contains(row.kind) &&
                !saved.pending &&
                !saved.hasDocumentDetail)
          MapEntry(row.identity, '${_recordLabel(row)} · Fill missing details'),
    ];
    if (!mounted) return;
    if (candidates.isEmpty) {
      setState(
        () => _copyResult = allowsNew
            ? 'No missing records or saved details are available to select.'
            : '$customerVehicleHold No eligible records were offered.',
      );
      return;
    }
    final approved = await _chooseCopy(
      title: 'Choose individual records',
      instructions: allowsNew
          ? 'Select the records you need. Include any missing customer or vehicle they depend on. Existing records and pending edits are protected.'
          : customerVehicleHold,
      candidates: candidates,
    );
    if (approved == null || !mounted) return;
    final copied = await copy.copyMissing(
      business: business,
      bundle: bundle,
      approvedIdentities: approved,
      individualRecords: true,
    );
    if (!mounted) return;
    final count =
        copied.customers +
        copied.vehicles +
        copied.jobs +
        copied.estimates +
        copied.invoices;
    final here = await inventory.read(business);
    if (!mounted) return;
    final after = LanRecordInventory.compare(source, here);
    final held = [
      for (final row in [
        ...after.onlyOnSource,
        ...after.different,
        ...after.unverified,
      ])
        if (approved.contains(row.identity)) _recordLabel(row),
    ];
    final headline =
        'Copied $count records or saved details. ${held.length} need review.';
    final summary = [headline, ...held].join('\n');
    setState(() {
      _copyResult = summary;
      _difference = after;
    });
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(headline)));
  });

  Future<Set<String>?> _chooseCopy({
    required String title,
    required String instructions,
    required List<MapEntry<String, String>> candidates,
    Set<String> unavailable = const {},
  }) {
    return Navigator.push<Set<String>>(
      context,
      MaterialPageRoute(
        builder: (_) => InheritedTheme.captureAll(
          context,
          _LanCopyPicker(
            title: title,
            instructions: instructions,
            candidates: candidates,
            unavailable: unavailable,
          ),
        ),
      ),
    );
  }

  Future<void> _compareFinances() => _run(() async {
    final code = _comparedCode;
    if (code == null) return;
    final business = widget.businessId;
    final source = await LanInventorySession.fetch(
      code,
      business,
      financial: true,
    );
    final local = await LanFinancialInventory(localDatabase).read(business);
    final difference = LanRecordInventory.compare(source, local);
    if (!mounted) return;
    final missingExpenses = difference.onlyOnSource
        .where((entry) => entry.kind == 'expense' || entry.kind == 'payment')
        .toList();
    final chooseExpenses = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => InheritedTheme.captureAll(
          context,
          Scaffold(
            appBar: AppBar(title: const Text('Compare saved transactions')),
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (missingExpenses.isNotEmpty)
                  OutlinedButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Choose missing expenses or receipts'),
                  ),

                _result(
                  'Only on source phone',
                  difference.onlyOnSource,
                  showRecords: true,
                ),
                _result(
                  'Only on this phone',
                  difference.onlyOnDestination,
                  showRecords: true,
                ),
                _result(
                  'Different on both phones',
                  difference.different,
                  showRecords: true,
                  destination: difference.destinationVersions,
                ),
                _result(
                  'Needs verification',
                  difference.unverified,
                  showRecords: true,
                  destination: difference.destinationVersions,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (chooseExpenses != true || !mounted) return;
    final bundle = await LanInventorySession.fetchRecordCopy(code, business);
    if (!mounted) return;
    final raw = bundle['expenses'] ?? const [];
    if (raw is! List) throw const FormatException('Invalid expense copy.');
    final offered = <String, String>{};
    for (final row in raw.whereType<Map<String, dynamic>>()) {
      final id = row['id'];
      if (id is String && row['direction'] == 'expense') {
        final entry = LanFinancialInventory.entryFor(business, id, row, false);
        offered[entry.identity] = entry.fingerprint;
      }
    }
    final previews = {
      for (final entry in missingExpenses)
        if (entry.kind == 'payment') entry.identity: entry.fingerprint,
    };
    final receipts = (bundle['postedReceipts'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .where((receipt) {
          final entry = LanFinancialInventory.receiptEntry(
            business,
            receipt,
            false,
          );
          return entry != null && previews[entry.identity] == entry.fingerprint;
        })
        .toList();
    final receiptIds = {
      for (final receipt in receipts)
        LanFinancialInventory.receiptIdentity(business, receipt),
    };
    final candidates = [
      for (final entry in missingExpenses)
        if (offered[entry.identity] == entry.fingerprint ||
            receiptIds.contains(entry.identity))
          MapEntry(
            entry.identity,
            "${_recordLabel(entry)} · ${entry.review['Date']} · ${entry.review['Amount']}",
          ),
    ];
    if (candidates.isEmpty) {
      setState(
        () => _copyResult =
            'No missing expenses or receipts have a verified copy available.',
      );
      return;
    }
    final approved = await _chooseCopy(
      title: 'Choose expenses or receipts',
      instructions:
          'Expenses need matching accounts. Receipts need matching posted income on this phone.',
      candidates: candidates,
    );
    if (approved == null || !mounted) return;
    final db = localDatabase;
    final (copied, copiedReceipts) = await db.transaction(() async {
      final expenses = await LanExpenseCopy(
        db,
      ).copyMissing(business, raw, approved);
      final payments = await LanFinancialInventory(
        db,
      ).copyPostedReceipts(business, receipts, approved);
      return (expenses, payments);
    });
    if (mounted) {
      setState(
        () => _copyResult =
            'Copied $copied expenses and $copiedReceipts receipts. ${approved.length - copied - copiedReceipts} still need review.',
      );
    }
  });

  Future<void> _copyGeneralTasks() => _run(() async {
    final code = _comparedCode;
    if (code == null) return;
    final business = widget.businessId;
    final bundle = await LanInventorySession.fetchRecordCopy(code, business);
    if (!mounted) return;
    final standalone = bundle['generalTasks'] ?? const [];
    final linked = bundle['linkedGeneralTasks'] ?? const [];
    if (standalone is! List || linked is! List) {
      throw const FormatException('Invalid general task copy.');
    }
    final raw = [...standalone, ...linked];
    if (raw.any((item) => !LanGeneralTaskCopy.valid(item))) {
      throw const FormatException('Invalid general task copy.');
    }
    final records = raw.cast<Map<String, dynamic>>();
    if (records.isEmpty) {
      setState(() => _copyResult = 'The source has no eligible general tasks.');
      return;
    }
    final approved = await _chooseCopy(
      title: 'Choose general tasks to copy',
      instructions:
          'Open general tasks can copy to matching employees and jobs. Tasks with reminders are held for review.',
      candidates: [
        for (final row in records)
          MapEntry(row['operation_id'] as String, row['description'] as String),
      ],
    );
    if (approved == null || !mounted) return;
    final copied = await LanGeneralTaskCopy(
      localDatabase,
    ).copyMissing(business, records, approved);
    if (mounted) {
      setState(() => _copyResult = 'Copied $copied general tasks.');
    }
  });

  Future<void> _copyJobPhotos() => _run(() async {
    final code = _comparedCode;
    if (code == null) return;
    final business = widget.businessId;
    final offered = await LanInventorySession.fetchPhotoManifest(
      code,
      business,
    );
    final copied = await LanJobPhotoCopy(localDatabase).copyMissing(
      business,
      offered,
      (key) => LanInventorySession.fetchPhoto(code, business, key),
    );
    if (mounted) {
      setState(() => _copyResult = 'Copied $copied photo and receipt files.');
    }
  });

  String _recordLabel(LanInventoryEntry entry) {
    final fields = entry.review;
    final label =
        fields['Number'] ??
        fields['Name'] ??
        [
          fields['Year'],
          fields['Make'],
          fields['Model'],
        ].whereType<String>().where((value) => value.isNotEmpty).join(' ');
    return label.isEmpty ? entry.kind : '${entry.kind} · $label';
  }

  Widget _result(
    String title,
    List<LanInventoryEntry> entries, {
    bool showRecords = false,
    Map<String, LanInventoryEntry> destination = const {},
  }) {
    final totals = <String, int>{};
    for (final entry in entries) {
      totals.update(entry.kind, (n) => n + 1, ifAbsent: () => 1);
    }
    final heading = Text('$title · ${entries.length}');
    final summary = Text(
      totals.entries.map((entry) => '${entry.key} ${entry.value}').join(' · '),
    );
    if (!showRecords || entries.isEmpty) {
      return Card(
        child: ListTile(title: heading, subtitle: summary),
      );
    }
    return Card(
      child: ListTile(
        title: heading,
        subtitle: summary,
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => InheritedTheme.captureAll(
              context,
              Scaffold(
                appBar: AppBar(title: Text(title)),
                body: ListView.builder(
                  itemCount: entries.length,
                  itemBuilder: (context, index) {
                    final entry = entries[index];
                    final local = destination[entry.identity];
                    final sourceFields = entry.review;
                    final changed =
                        {...sourceFields.keys, ...?local?.review.keys}
                            .where(
                              (key) => sourceFields[key] != local?.review[key],
                            )
                            .toList();
                    return ExpansionTile(
                      title: Text(_recordLabel(entry)),
                      subtitle: local == null
                          ? null
                          : const Text('Source phone and this phone'),
                      children: [
                        if (sourceFields.isEmpty)
                          const ListTile(
                            title: Text(
                              'Record details unavailable. Update the source phone.',
                            ),
                          )
                        else if (local == null)
                          for (final field in sourceFields.entries)
                            ListTile(
                              title: Text(field.key),
                              subtitle: Text(field.value),
                            )
                        else if (changed.isEmpty)
                          const ListTile(
                            title: Text(
                              'A saved field differs outside the displayed fields.',
                            ),
                          )
                        else
                          for (final field in changed)
                            ListTile(
                              title: Text(field),
                              subtitle: Text(
                                'Source phone  ${sourceFields[field] ?? 'Unavailable'}\n'
                                'This phone  ${local.review[field] ?? 'Unavailable'}',
                              ),
                            ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _section(BuildContext context, String title, List<Widget> children) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            Text(
              title,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: BriskersColors.settings,
                fontWeight: FontWeight.w700,
              ),
            ),
            ...children,
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final offer = _offer;
    final difference = _difference;
    return Scaffold(
      appBar: AppBar(title: const Text('LAN compare and copy')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_busy) const LinearProgressIndicator(),
            if (_error case final error?)
              ListTile(
                leading: const Icon(
                  Icons.error_outline,
                  color: BriskersColors.destructive,
                ),
                title: Text(error),
              ),
            if (_copyResult case final result?)
              Semantics(
                liveRegion: true,
                child: Card(
                  child: ListTile(
                    leading: const Icon(
                      Icons.info_outline,
                      color: BriskersColors.settings,
                    ),
                    title: Text(result),
                  ),
                ),
              ),
            _section(context, 'Share from the source phone', [
              if (offer == null) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Allow copying records, photos, and receipts',
                  ),
                  subtitle: const Text(
                    'The pairing code gives access to saved records for five minutes.',
                  ),
                  value: _allowCopy,
                  onChanged: _busy
                      ? null
                      : (enabled) => setState(() => _allowCopy = enabled),
                ),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _start,
                  icon: const Icon(Icons.wifi),
                  label: Text(
                    _allowCopy
                        ? 'Share inventory and record copy'
                        : 'Share my inventory',
                  ),
                ),
              ] else ...[
                const Text('Comparison code · expires after five minutes'),
                Center(
                  child: Semantics(
                    image: true,
                    label: 'Briskers pairing QR code',
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 224),
                      child: AspectRatio(
                        aspectRatio: 1,
                        child: CustomPaint(
                          painter: _PairingQrPainter(offer.code),
                        ),
                      ),
                    ),
                  ),
                ),
                SelectableText(offer.code),
                OutlinedButton(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: offer.code));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Comparison code copied.'),
                        ),
                      );
                    }
                  },
                  child: const Text('Copy code'),
                ),
                TextButton(onPressed: _stop, child: const Text('Stop sharing')),
              ],
            ]),
            const SizedBox(height: 12),
            _section(context, 'Compare on the receiving phone', [
              const Text('Connect both phones to the same private Wi-Fi.'),
              OutlinedButton.icon(
                onPressed: _busy ? null : _scanCode,
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Scan pairing code'),
              ),
              TextField(
                controller: _code,
                enabled: !_busy,
                onChanged: (_) => _clearComparison(),
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'Code from the source phone',
                  border: OutlineInputBorder(),
                ),
              ),
              FilledButton(
                onPressed: _busy ? null : _compare,
                child: const Text('Compare records'),
              ),
            ]),
            if (difference != null) ...[
              const SizedBox(height: 12),
              _section(context, 'Comparison results', [
                FilledButton(
                  onPressed: _busy ? null : _copyMissingRecords,
                  child: const Text('Choose customer histories'),
                ),
                OutlinedButton(
                  onPressed: _busy ? null : _copyIndividualRecords,
                  child: const Text('Choose individual records'),
                ),
                _result(
                  'Only on source phone',
                  difference.onlyOnSource,
                  showRecords: true,
                ),
                _result(
                  'Only on this phone',
                  difference.onlyOnDestination,
                  showRecords: true,
                ),
                _result(
                  'Different on both phones',
                  difference.different,
                  showRecords: true,
                  destination: difference.destinationVersions,
                ),
                _result(
                  'Needs verification',
                  difference.unverified,
                  showRecords: true,
                  destination: difference.destinationVersions,
                ),
                const Text(
                  'Pending changes, local-only IDs, and documents without saved details need verification.',
                ),
              ]),
            ],
            const SizedBox(height: 12),
            _section(context, 'Other Wi-Fi transfers', [
              if (difference != null) ...[
                OutlinedButton(
                  onPressed: _busy ? null : _compareFinances,
                  child: const Text('Compare saved transactions'),
                ),
                OutlinedButton(
                  onPressed: _busy ? null : _copyGeneralTasks,
                  child: const Text('Copy general tasks'),
                ),
                OutlinedButton(
                  onPressed: _busy ? null : _copyJobPhotos,
                  child: const Text('Copy missing job photos and receipts'),
                ),
              ],
              OutlinedButton(
                onPressed: _busy
                    ? null
                    : () => showOwnerPayrollConnection(
                        context,
                        widget.businessId,
                      ),
                child: const Text('Sync service tasks and payroll'),
              ),
            ]),
          ],
        ),
      ),
    );
  }
}

class _LanCopyPicker extends StatefulWidget {
  const _LanCopyPicker({
    required this.title,
    required this.instructions,
    required this.candidates,
    required this.unavailable,
  });

  final String title;
  final String instructions;
  final List<MapEntry<String, String>> candidates;
  final Set<String> unavailable;

  @override
  State<_LanCopyPicker> createState() => _LanCopyPickerState();
}

class _LanCopyPickerState extends State<_LanCopyPicker> {
  final _selected = <String>{};
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final available = [
      for (final entry in widget.candidates)
        if (!widget.unavailable.contains(entry.key)) entry.key,
    ];
    final allSelected = _selected.length == available.length;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: Scrollbar(
        controller: _scroll,
        thumbVisibility: true,
        child: ListView.builder(
          controller: _scroll,
          padding: const EdgeInsets.all(16),
          itemCount: widget.candidates.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(widget.instructions),
                  if (available.isNotEmpty)
                    TextButton(
                      onPressed: () => setState(() {
                        if (allSelected) {
                          _selected.clear();
                        } else {
                          _selected.addAll(available);
                        }
                      }),
                      child: Text(
                        allSelected ? 'Clear selection' : 'Select all',
                      ),
                    ),
                ],
              );
            }
            final entry = widget.candidates[index - 1];
            if (widget.unavailable.contains(entry.key)) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Card(
                  child: ListTile(
                    leading: const Icon(
                      Icons.info_outline,
                      color: BriskersColors.settings,
                    ),
                    title: Text(entry.value),
                  ),
                ),
              );
            }
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                child: CheckboxListTile(
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _selected.contains(entry.key),
                  title: Text(entry.value),
                  onChanged: (checked) => setState(() {
                    if (checked == true) {
                      _selected.add(entry.key);
                    } else {
                      _selected.remove(entry.key);
                    }
                  }),
                ),
              ),
            );
          },
        ),
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.all(16),
        child: FilledButton(
          onPressed: _selected.isEmpty
              ? null
              : () => Navigator.pop(context, Set<String>.of(_selected)),
          child: Text('Copy selected (${_selected.length})'),
        ),
      ),
    );
  }
}

class _PairingQrPainter extends CustomPainter {
  _PairingQrPainter(this.code)
    : _image = QrImage(
        QrCode.fromData(data: code, errorCorrectLevel: QrErrorCorrectLevel.M),
      );

  final String code;
  final QrImage _image;

  @override
  void paint(Canvas canvas, Size size) {
    const quietZone = 4;
    final side = size.shortestSide;
    final moduleSize = side / (_image.moduleCount + 2 * quietZone);
    final padding = quietZone * moduleSize;
    final paint = Paint()..isAntiAlias = false;
    canvas.drawRect(Offset.zero & size, paint..color = Colors.white);
    paint.color = Colors.black;
    for (var row = 0; row < _image.moduleCount; row++) {
      for (var column = 0; column < _image.moduleCount; column++) {
        if (_image.isDark(row, column)) {
          canvas.drawRect(
            Rect.fromLTRB(
              padding + column * moduleSize,
              padding + row * moduleSize,
              padding + (column + 1) * moduleSize,
              padding + (row + 1) * moduleSize,
            ),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_PairingQrPainter oldDelegate) => code != oldDelegate.code;
}
