import 'dart:io';

import 'package:drift/drift.dart';

import '../local/briskers_local_database.dart';
import 'lan_record_inventory.dart';
import 'lan_customer_history.dart';
import 'lan_customer_task_evidence.dart';
import 'lan_customer_inspection_copy.dart';
import 'lan_expense_copy.dart';
import 'lan_financial_inventory.dart';
import 'lan_general_task_copy.dart';
import 'lan_standalone_job_copy.dart';
import 'lan_standalone_estimate_copy.dart';
import 'local_customer_repository.dart';

typedef LanCustomerHistoryResult = ({String name, int copied, String? review});

typedef LanCustomerHistoryOffer = ({
  String name,
  Set<String> members,
  List<String> review,
  List<Map<String, dynamic>> findings,
  List<Map<String, dynamic>> inspections,
});

class _HistoryNeedsReview implements Exception {
  const _HistoryNeedsReview(this.message);

  final String message;
}

class LanCustomerVehicleCopy {
  const LanCustomerVehicleCopy(this.db, {this.photoDirectory});

  final BriskersLocalDatabase db;
  final Future<Directory> Function()? photoDirectory;

  Future<int?> _cursor(String business) async {
    final state =
        await (db.select(db.localSyncStates)..where(
              (row) =>
                  row.businessId.equals(business) &
                  row.scope.equals('customers_vehicles'),
            ))
            .getSingleOrNull();
    return state?.bootstrapped == true ? state?.lastServerCursor : null;
  }

  Future<Set<String>> _queuedIds(String business) async {
    final rows = await db
        .customSelect(
          "SELECT entity_id FROM sync_outbox WHERE business_id=? AND state<>'done' "
          "AND entity_type IN ('customer_create','customer_profile','customer_flag','vehicle_create','vehicle_update')",
          variables: [Variable(business)],
        )
        .get();
    return {for (final row in rows) row.read<String>('entity_id')};
  }

  Future<Map<String, dynamic>> share(String business) =>
      db.transaction(() async {
        final cursor = await _cursor(business);
        if (cursor == null) {
          throw StateError(
            'This phone has no verified customer and vehicle sync history.',
          );
        }
        final queued = await _queuedIds(business);
        final customers =
            await (db.select(db.localCustomers)..where(
                  (row) =>
                      row.businessId.equals(business) &
                      row.syncState.equals('synced'),
                ))
                .get();
        final vehicles =
            await (db.select(db.localVehicles)..where(
                  (row) =>
                      row.businessId.equals(business) &
                      row.syncState.equals('synced'),
                ))
                .get();
        final links = await (db.select(
          db.localCustomerVehicles,
        )..where((row) => row.businessId.equals(business))).get();
        return {
          'version': 1,
          'jobs': await LanStandaloneJobCopy(db).share(business),
          'historyJobs': await LanStandaloneJobCopy(
            db,
          ).share(business, withCustomerHistory: true),
          'customerTaskEvidence': await LanCustomerTaskEvidence(
            db,
          ).read(business),
          'customerHistories': await LanCustomerHistory(db).share(business),
          'estimates': await LanStandaloneEstimateCopy(db).share(business),
          'invoices': await LanStandaloneEstimateCopy(
            db,
          ).share(business, kind: 'invoice'),
          'postedReceipts': await LanFinancialInventory(
            db,
          ).sharePostedReceipts(business),
          'expenses': await LanExpenseCopy(db).share(business),
          'generalTasks': await LanGeneralTaskCopy(db).share(business),
          'linkedGeneralTasks': await LanGeneralTaskCopy(
            db,
          ).share(business, linked: true),
          'cursor': cursor,
          'customers': [
            for (final row in customers)
              if (_savedId(row.id) && !queued.contains(row.id)) row.toJson(),
          ],
          'vehicles': [
            for (final row in vehicles)
              if (_savedId(row.id) &&
                  !queued.contains(row.id) &&
                  (row.keyPassword?.isEmpty ?? true))
                row.toJson(),
          ],
          'links': [for (final row in links) row.toJson()],
        };
      });

  Future<bool> allowsNewCustomersAndVehicles(
    String business,
    Map<String, dynamic> bundle,
  ) async {
    final sourceCursor = bundle['cursor'];
    final here = await _cursor(business);
    return bundle['version'] == 1 &&
        sourceCursor is int &&
        here != null &&
        here >= 0 &&
        sourceCursor >= here;
  }

  Future<({int customers, int vehicles, int jobs, int estimates, int invoices})>
  copyMissing({
    required String business,
    required Map<String, dynamic> bundle,
    required Set<String> approvedIdentities,
    String? matchedCustomerIdentity,
    bool individualRecords = false,
    Set<String> detailRepairs = const {},
  }) => db.transaction(() async {
    final sourceCursor = bundle['cursor'];
    if (bundle['version'] != 1 || sourceCursor is! int || sourceCursor < 0) {
      throw const FormatException(
        'The source phone has no verified customer and vehicle sync history.',
      );
    }
    final allowNewCustomersAndVehicles = await allowsNewCustomersAndVehicles(
      business,
      bundle,
    );

    final sourceCustomers = _index(
      bundle['customers'],
      LocalCustomer.fromJson,
      (row) => row.id,
    );
    final sourceVehicles = _index(
      bundle['vehicles'],
      LocalVehicle.fromJson,
      (row) => row.id,
    );
    final sourceLinks = _rows(bundle['links'], LocalCustomerVehicle.fromJson);
    if (sourceCustomers.values.any(
          (row) =>
              row.businessId != business ||
              row.syncState != 'synced' ||
              !_savedId(row.id),
        ) ||
        sourceVehicles.values.any(
          (row) =>
              row.businessId != business ||
              row.syncState != 'synced' ||
              !_savedId(row.id) ||
              (row.keyPassword?.isNotEmpty ?? false),
        ) ||
        sourceLinks.any((row) => row.businessId != business)) {
      throw const FormatException(
        'Customer and vehicle copy data is invalid for this shop.',
      );
    }

    final queued = await _queuedIds(business);
    // IDs are primary keys across all locally stored businesses.
    final customerRows = await db.select(db.localCustomers).get();
    final vehicleRows = await db.select(db.localVehicles).get();
    final customerById = {for (final row in customerRows) row.id: row};
    // In a customer group the same durable ID can keep a newer local profile.
    // Other records still pass their normal dependency and overwrite checks.
    for (final row in customerRows) {
      if (row.businessId == business &&
          row.syncState == 'synced' &&
          !queued.contains(row.id) &&
          sourceCustomers.containsKey(row.id) &&
          (individualRecords ||
              LanRecordInventory.recordIdentity(business, 'customer', row.id) ==
                  matchedCustomerIdentity)) {
        sourceCustomers[row.id] = row;
      }
    }
    final vehicleById = {for (final row in vehicleRows) row.id: row};
    final localCustomerKeys = {
      for (final row in customerRows)
        if (row.businessId == business) ..._customerKeys(row),
    };
    final localVins = {
      for (final row in vehicleRows)
        if (row.businessId == business && _normalized(row.vin).isNotEmpty)
          _normalized(row.vin),
    };
    final sourceCustomerKeyCounts = <String, int>{};
    for (final row in sourceCustomers.values) {
      for (final key in _customerKeys(row)) {
        sourceCustomerKeyCounts.update(
          key,
          (count) => count + 1,
          ifAbsent: () => 1,
        );
      }
    }
    final sourceVinCounts = <String, int>{};
    for (final row in sourceVehicles.values) {
      sourceVinCounts.update(
        _normalized(row.vin),
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }

    bool approved(String kind, String id) =>
        allowNewCustomersAndVehicles &&
        !queued.contains(id) &&
        approvedIdentities.contains(
          LanRecordInventory.recordIdentity(business, kind, id),
        );

    final archived = await LocalCustomerRepository(database: db).archivedIds(business);
    final customerCandidates = {
      for (final row in sourceCustomers.values)
        if (!archived.contains(row.id) && approved('customer', row.id) &&
            !customerById.containsKey(row.id) &&
            row.displayName.trim().isNotEmpty &&
            _customerKeys(row).every(
              (key) =>
                  !localCustomerKeys.contains(key) &&
                  sourceCustomerKeyCounts[key] == 1,
            ))
          row.id,
    };

    final linksByVehicle = <String, List<LocalCustomerVehicle>>{};
    final linksByCustomer = <String, List<LocalCustomerVehicle>>{};
    for (final link in sourceLinks) {
      (linksByVehicle[link.vehicleId] ??= []).add(link);
      (linksByCustomer[link.customerId] ??= []).add(link);
    }

    final vehicleCandidates = {
      for (final row in sourceVehicles.values)
        if (approved('vehicle', row.id) &&
            !vehicleById.containsKey(row.id) &&
            _normalized(row.vin).length == 17 &&
            !localVins.contains(_normalized(row.vin)) &&
            sourceVinCounts[_normalized(row.vin)] == 1 &&
            linksByVehicle[row.id]?.length == 1)
          row.id,
    };

    // A new customer is copied only when every saved vehicle and ownership
    // link can go with it. Shared vehicles and ambiguous owners stay for review.
    customerCandidates.removeWhere(
      (id) => (linksByCustomer[id] ?? const []).any(
        (link) => !vehicleCandidates.contains(link.vehicleId),
      ),
    );
    vehicleCandidates.removeWhere((id) {
      final owner = linksByVehicle[id]!.single.customerId;
      final original = sourceCustomers[owner];
      return !customerCandidates.contains(owner) &&
          (original == null ||
              queued.contains(owner) ||
              customerById[owner] != original);
    });

    for (final id in customerCandidates) {
      await db.into(db.localCustomers).insert(sourceCustomers[id]!);
    }
    for (final id in vehicleCandidates) {
      await db.into(db.localVehicles).insert(sourceVehicles[id]!);
      await db
          .into(db.localCustomerVehicles)
          .insert(linksByVehicle[id]!.single);
    }
    final copiedJobs = await LanStandaloneJobCopy(db).copyMissing(
      business: business,
      bundle: bundle['jobs'],
      sourceCustomers: sourceCustomers,
      sourceVehicles: sourceVehicles,
      sourceLinks: linksByVehicle,
      queuedIds: queued,
      approvedIdentities: approvedIdentities,
    );
    final copiedEstimates = await LanStandaloneEstimateCopy(db).copyMissing(
      business: business,
      bundle: bundle['estimates'],
      sourceCustomers: sourceCustomers,
      sourceVehicles: sourceVehicles,
      sourceLinks: linksByVehicle,
      queuedIds: queued,
      approvedIdentities: {...approvedIdentities, ...detailRepairs},
      fillMissingDetails: individualRecords || detailRepairs.isNotEmpty,
    );
    final copiedInvoices = await LanStandaloneEstimateCopy(db).copyMissing(
      business: business,
      bundle: bundle['invoices'],
      sourceCustomers: sourceCustomers,
      sourceVehicles: sourceVehicles,
      sourceLinks: linksByVehicle,
      queuedIds: queued,
      approvedIdentities: {...approvedIdentities, ...detailRepairs},
      fillMissingDetails: individualRecords || detailRepairs.isNotEmpty,
      kind: 'invoice',
    );
    return (
      jobs: copiedJobs,
      estimates: copiedEstimates,
      invoices: copiedInvoices,
      customers: customerCandidates.length,
      vehicles: vehicleCandidates.length,
    );
  });

  static Set<String> individualOffers(
    String business,
    Map<String, dynamic> bundle,
  ) {
    String identity(String kind, Map row) =>
        LanRecordInventory.recordIdentity(business, kind, row['id'] as String);
    Iterable<Map> rows(Object? value) =>
        (value as List? ?? const []).whereType<Map>();
    final jobs = bundle['jobs'] as Map?;
    return {
      for (final row in rows(bundle['customers'])) identity('customer', row),
      for (final row in rows(bundle['vehicles'])) identity('vehicle', row),
      for (final row in rows(jobs?['records'])) identity('job', row),
      for (final key in ['recordsWithVisits', 'recordsWithWorkDates'])
        for (final row in rows(jobs?[key])) identity('job', row['job'] as Map),
      for (final kind in ['estimate', 'invoice'])
        for (final key in ['records', 'groupedRecords', 'linkedRecords'])
          for (final row in rows((bundle['${kind}s'] as Map?)?[key]))
            identity(kind, row['index'] as Map),
    };
  }

  Future<Map<String, List<String>>> _possibleDuplicates(
    String business,
    Map<String, dynamic> bundle,
  ) async {
    final saved = await (db.select(
      db.localCustomers,
    )..where((row) => row.businessId.equals(business))).get();
    final savedIds = {for (final row in saved) row.id};
    final byKey = <String, Set<String>>{};
    for (final row in saved) {
      for (final key in _customerKeys(row)) {
        (byKey[key] ??= {}).add(row.displayName);
      }
    }
    return {
      for (final row in _rows(bundle['customers'], LocalCustomer.fromJson))
        if (row.businessId == business && !savedIds.contains(row.id))
          LanRecordInventory.recordIdentity(business, 'customer', row.id): {
            for (final key in _customerKeys(row)) ...?byKey[key],
          }.toList(),
    };
  }

  Future<Set<String>> customersWithMissingMedia(
    String business,
    Map<String, LanCustomerHistoryOffer> histories,
  ) async {
    final findings = await (db.select(
      db.localFindings,
    )..where((row) => row.businessId.equals(business))).get();
    final inspections = await (db.select(
      db.localPreInspections,
    )..where((row) => row.businessId.equals(business))).get();
    final findingPhotos = await (db.select(
      db.localFindingPhotos,
    )..where((row) => row.businessId.equals(business))).get();
    final inspectionPhotos = await (db.select(
      db.localPreInspectionPhotos,
    )..where((row) => row.businessId.equals(business))).get();

    bool hasGap(
      List<Map<String, dynamic>> records,
      Set<String> recordIds,
      Set<String> photoIds,
    ) => records.any(
      (entry) =>
          !recordIds.contains((entry['record'] as Map)['id']) ||
          (entry['photos'] as List).any(
            (photo) => !photoIds.contains((photo as Map)['id']),
          ),
    );

    final findingIds = {for (final row in findings) row.id};
    final inspectionIds = {for (final row in inspections) row.id};
    final findingPhotoIds = {for (final row in findingPhotos) row.id};
    final inspectionPhotoIds = {for (final row in inspectionPhotos) row.id};
    return {
      for (final entry in histories.entries)
        if (hasGap(entry.value.findings, findingIds, findingPhotoIds) ||
            hasGap(
              entry.value.inspections,
              inspectionIds,
              inspectionPhotoIds,
            ))
          entry.key,
    };
  }

  Future<Map<String, List<String>>> reviewHistories({
    required String business,
    required Map<String, dynamic> bundle,
    required Iterable<LanInventoryEntry> sourceInventory,
    required Iterable<LanInventoryEntry> localInventory,
    Set<String>? customers,
  }) async {
    final source = {for (final item in sourceInventory) item.identity: item};
    final local = {for (final item in localInventory) item.identity: item};
    final taskEvidence = await LanCustomerTaskEvidence(db).read(business);
    final duplicates = await _possibleDuplicates(business, bundle);
    final allowsNewDirectoryRecords = await allowsNewCustomersAndVehicles(
      business,
      bundle,
    );
    return {
      for (final entry in historiesIn(bundle).entries)
        if (customers == null || customers.contains(entry.key))
          entry.key: _reviewGroup(
          entry.key,
          entry.value,
          source,
          local,
          bundle,
          taskEvidence,
          duplicates[entry.key],
          allowsNewDirectoryRecords,
        ),
    };
  }

  static String _recordLabel(LanInventoryEntry record) {
    final label = record.review['Number'] ?? record.review['Name'];
    return '${record.kind}${label == null || label.isEmpty ? '' : ' $label'}';
  }

  static List<String> _reviewGroup(
    String customer,
    LanCustomerHistoryOffer group,
    Map<String, LanInventoryEntry> source,
    Map<String, LanInventoryEntry> local,
    Map<String, dynamic> bundle,
    Map<String, String> localTaskEvidence,
    List<String>? duplicates,
    bool allowsNewDirectoryRecords,
  ) {
    final issues = [
      ...group.review,
      if (duplicates != null && duplicates.isNotEmpty)
        'Possible duplicate on this phone: ${duplicates.join(', ')}. The saved customer IDs differ.',
    ];
    final sourceTaskEvidence = bundle['customerTaskEvidence'];
    for (final id in group.members) {
      final record = source[id];
      final saved = local[id];
      if (record == null) {
        issues.add('A linked record is unavailable on the source phone.');
        continue;
      }
      final label = _recordLabel(record);
      final document = record.kind == 'invoice' || record.kind == 'estimate';
      if (!allowsNewDirectoryRecords &&
          saved == null &&
          (record.kind == 'customer' || record.kind == 'vehicle')) {
        issues.add(
          '$label is missing here and the source directory is older or unverified.',
        );
      }
      if (record.pending || saved?.pending == true) {
        if (record.pending) {
          final reason = record.review['Sync checks'] ?? 'sync status needs review';
          issues.add('$label on the source phone: $reason.');
        }
        if (saved?.pending == true) {
          final reason = saved!.review['Sync checks'] ?? 'sync status needs review';
          issues.add('$label on this phone: $reason.');
        }
      } else if (document && !record.hasDocumentDetail) {
        issues.add('$label is missing saved details on the source phone.');
      } else if (id != customer &&
          saved != null &&
          (!document || saved.hasDocumentDetail) &&
          saved.fingerprint != record.fingerprint) {
        issues.add('$label differs between the phones.');
      }
      if (record.kind == 'job' &&
          (sourceTaskEvidence is! Map ||
              sourceTaskEvidence[id] != localTaskEvidence[id])) {
        issues.add('$label has unmatched task or payroll history.');
      }
    }
    return issues.toSet().toList();
  }

  /// Confirm the full saved group or roll back every write for that customer.
  /// Existing records stay in place and can satisfy dependencies on retry.
  Future<List<LanCustomerHistoryResult>> copyHistories({
    required String business,
    required Map<String, dynamic> bundle,
    required Iterable<LanInventoryEntry> sourceInventory,
    required Set<String> customers,
    Future<List<int>> Function(String key)? fetchPhoto,
  }) async {
    final groups = historiesIn(bundle);
    final source = {for (final row in sourceInventory) row.identity: row};
    final receipts = _rows(
      bundle['postedReceipts'] ?? const [],
      (Map<String, dynamic> row) => row,
    );
    final results = <LanCustomerHistoryResult>[];
    for (final customer in customers) {
      final group = groups[customer];
      if (group == null) {
        throw const FormatException('Unknown customer history selection.');
      }
      final staged = <Directory>[];
      var committed = false;
      try {
        final copied = await db.transaction(() async {
          final local = await LanRecordInventory(db).read(business);
          final byId = {for (final item in local) item.identity: item};
          final issues = _reviewGroup(
            customer,
            group,
            source,
            byId,
            bundle,
            await LanCustomerTaskEvidence(db).read(business),
            (await _possibleDuplicates(business, bundle))[customer],
            await allowsNewCustomersAndVehicles(business, bundle),
          );
          if (issues.isNotEmpty) {
            throw _HistoryNeedsReview(issues.join(' '));
          }
          final offered = [
            for (final member in group.members)
              if (member == customer && byId[member] != null)
                byId[member]!
              else
                source[member]!,
          ];
          final comparison = LanRecordInventory.compare(offered, local);

          final invoiceIds = _documentIds(
            bundle['invoices'],
            business,
            group.members,
          );
          if (invoiceIds.length !=
              offered.where((row) => row.kind == 'invoice').length) {
            throw const _HistoryNeedsReview(
              'Linked invoice or payment history is unavailable for copy.',
            );
          }
          final financial = LanFinancialInventory(db);
          final invoiceReceipts = [
            for (final row in receipts)
              if (invoiceIds.contains(row['invoice_id'])) row,
          ];
          final copiedReceipts = await financial
              .copyPostedReceipts(business, invoiceReceipts, {
                for (final receipt in invoiceReceipts)
                  ?LanFinancialInventory.receiptIdentity(business, receipt),
              });

          final missing = {
            for (final row in comparison.onlyOnSource) row.identity,
          };
          final detailRepairs = {
            for (final row in offered)
              if ((row.kind == 'invoice' || row.kind == 'estimate') &&
                  byId[row.identity]?.hasDocumentDetail == false)
                row.identity,
          };
          if (missing.isNotEmpty || detailRepairs.isNotEmpty) {
            await copyMissing(
              business: business,
              bundle: {...bundle, 'jobs': _historyJobs(bundle)},
              approvedIdentities: missing,
              detailRepairs: detailRepairs,
              matchedCustomerIdentity: byId.containsKey(customer)
                  ? customer
                  : null,
            );
          }
          final after = await LanRecordInventory(db).read(business);
          final finalComparison = LanRecordInventory.compare(offered, after);
          final incomplete = [
            ...finalComparison.onlyOnSource,
            ...finalComparison.different,
            ...finalComparison.unverified.where(
              (row) => group.members.contains(row.identity),
            ),
          ];
          if (incomplete.isNotEmpty) {
            final record = incomplete.first;
            final label = record.review['Number'] ?? record.review['Name'];
            throw _HistoryNeedsReview(
              'The linked ${record.kind}${label == null ? '' : ' $label'} could not be copied safely.',
            );
          }

          final localGroup = historiesIn({
            'customerHistories': await LanCustomerHistory(
              db,
            ).share(business, includeMedia: false),
          })[customer];
          if (localGroup == null ||
              !localGroup.members.containsAll(group.members)) {
            throw const _HistoryNeedsReview(
              'The customer links on the receiving phone could not be verified.',
            );
          }
          if (!await LanStandaloneEstimateCopy(
            db,
          ).verifyInvoiceHistory(business, invoiceIds, invoiceReceipts)) {
            throw const _HistoryNeedsReview(
              'The linked invoice payments need review.',
            );
          }
          final copiedInspections =
              await LanCustomerInspectionCopy(
                db,
                photoDirectory: photoDirectory,
              ).copy(
                business,
                group.members,
                group.findings,
                group.inspections,
                fetchPhoto,
                staged,
              );
          return missing.length +
              detailRepairs.length +
              copiedReceipts +
              copiedInspections;
        });
        committed = true;
        results.add((name: group.name, copied: copied, review: null));
      } on _HistoryNeedsReview catch (error) {
        results.add((name: group.name, copied: 0, review: error.message));
      } on StateError catch (error) {
        results.add((name: group.name, copied: 0, review: error.message));
      } on FormatException catch (error) {
        results.add((name: group.name, copied: 0, review: error.message));
      } on IOException {
        results.add((
          name: group.name,
          copied: 0,
          review: 'A linked photo could not be copied.',
        ));
      } finally {
        if (!committed) {
          for (final folder in staged) {
            await folder.delete(recursive: true);
          }
        }
      }
    }
    return results;
  }

  static Map<String, LanCustomerHistoryOffer> historiesIn(
    Map<String, dynamic> bundle,
  ) {
    final raw = bundle['customerHistories'];
    if (raw is! Map<String, dynamic>) {
      throw const FormatException(
        'Both phones need the customer history copy update.',
      );
    }
    return {
      for (final entry in raw.entries)
        entry.key: _historyGroup(entry.key, entry.value),
    };
  }

  static LanCustomerHistoryOffer _historyGroup(String customer, Object? raw) {
    if (raw is! Map ||
        raw['name'] is! String ||
        raw['members'] is! List ||
        raw['review'] is! List ||
        (raw['members'] as List).any((id) => id is! String) ||
        (raw['review'] as List).any((message) => message is! String) ||
        !(raw['members'] as List).contains(customer)) {
      throw const FormatException('Invalid customer history.');
    }
    return (
      name: raw['name'] as String,
      members: (raw['members'] as List).cast<String>().toSet(),
      review: (raw['review'] as List).cast<String>(),
      findings: _rows(raw['findings'] ?? const [], (row) => row),
      inspections: _rows(raw['inspections'] ?? const [], (row) => row),
    );
  }

  static Object? _historyJobs(Map<String, dynamic> bundle) {
    final standalone = bundle['jobs'];
    final linked = bundle['historyJobs'];
    if (standalone == null && linked == null) return null;
    if (standalone is! Map ||
        linked is! Map ||
        standalone['cursor'] != linked['cursor']) {
      throw const FormatException('Invalid customer job history.');
    }
    return {
      'cursor': linked['cursor'],
      for (final key in [
        'records',
        'recordsWithVisits',
        'recordsWithWorkDates',
      ])
        key: [
          ...(standalone[key] as List? ?? const []),
          ...(linked[key] as List? ?? const []),
        ],
    };
  }

  static Set<String> _documentIds(
    Object? bundle,
    String business,
    Set<String> members,
  ) {
    if (bundle is! Map) return {};
    return {
      for (final key in ['records', 'groupedRecords', 'linkedRecords'])
        for (final row in (bundle[key] as List? ?? const []).whereType<Map>())
          if (row['index'] case final Map index)
            if (index['id'] case final String id)
              if (members.contains(
                LanRecordInventory.recordIdentity(business, 'invoice', id),
              ))
                id,
    };
  }

  static bool _savedId(String id) => id.isNotEmpty && !id.startsWith('local-');
  static String _normalized(String? value) =>
      (value ?? '').trim().toLowerCase();

  static Set<String> _customerKeys(LocalCustomer row) {
    final name = _normalized(row.displayName).replaceAll(RegExp(r'\s+'), ' ');
    final email = _normalized(row.email ?? row.listEmail);
    final phone = (row.phone ?? row.listPhone ?? '').replaceAll(
      RegExp(r'[^0-9]'),
      '',
    );
    return {
      if (name.isNotEmpty) 'name:$name',
      if (email.isNotEmpty) 'email:$email',
      if (phone.length >= 7)
        'phone:${phone.length > 10 ? phone.substring(phone.length - 10) : phone}',
    };
  }

  static List<T> _rows<T>(
    Object? raw,
    T Function(Map<String, dynamic>) decode,
  ) {
    if (raw is! List) throw const FormatException('Invalid LAN copy records.');
    return [
      for (final row in raw)
        if (row is Map<String, dynamic>)
          decode(row)
        else
          throw const FormatException('Invalid LAN copy record.'),
    ];
  }

  static Map<String, T> _index<T>(
    Object? raw,
    T Function(Map<String, dynamic>) decode,
    String Function(T) id,
  ) {
    final rows = _rows(raw, decode);
    final indexed = {for (final row in rows) id(row): row};
    if (indexed.length != rows.length) {
      throw const FormatException('Duplicate LAN copy record.');
    }
    return indexed;
  }
}
