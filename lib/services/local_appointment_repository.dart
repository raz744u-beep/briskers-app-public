import 'package:drift/drift.dart';

import '../core/appointment_shop_time.dart';
import '../local/briskers_local_database.dart';
import '../local/local_database_provider.dart';
import 'local_document_detail_cache.dart';
import 'local_document_repository.dart';
import 'local_job_repository.dart';

class LocalAppointmentRepository {
  LocalAppointmentRepository({
    BriskersLocalDatabase? database,
    DateTime Function() now = DateTime.now,
  }) : _database = database ?? localDatabase,
       _now = now;

  final BriskersLocalDatabase _database;
  final DateTime Function() _now;

  (DateTime, DateTime) get _todayRange =>
      appointmentShopDayRange(appointmentShopTime(_now()));

  Future<bool> hasBootstrap(String businessId) async {
    final rows = await _database.customSelect(
      '''
      SELECT bootstrapped
      FROM local_sync_states
      WHERE business_id = ? AND scope = 'appointments'
      LIMIT 1
      ''',
      variables: [Variable<String>(businessId)],
    ).get();

    return rows.isNotEmpty &&
        rows.first.read<int>('bootstrapped') == 1;
  }

  static const _scheduleProjection = '''
    SELECT a.*, j.status AS linked_job_status,
           c.display_name AS linked_customer_name,
           v.year AS linked_vehicle_year, v.make AS linked_vehicle_make,
           v.model AS linked_vehicle_model,
           EXISTS (
             SELECT 1 FROM sync_outbox o
             WHERE o.business_id = a.business_id AND o.entity_id = a.id
               AND o.entity_type = 'appointment_checkin' AND o.state = 'pending'
           ) AS check_in_pending,
           EXISTS (
             SELECT 1 FROM sync_outbox o
             WHERE o.business_id = a.business_id AND o.entity_id = a.id
               AND o.entity_type = 'appointment_edit' AND o.state = 'pending'
           ) AS edit_pending
    FROM local_appointments a
    LEFT JOIN local_jobs j ON j.business_id = a.business_id AND j.id = a.job_id
    LEFT JOIN local_customers c ON c.business_id = a.business_id
      AND c.id = a.customer_id
    LEFT JOIN local_vehicles v ON v.business_id = a.business_id
      AND v.id = a.vehicle_id
  ''';

  Future<List<Map<String, dynamic>>> appointments(
    String businessId, {
    String filter = 'all',
    String? search,
    int pastLimit = 30,
  }) => _appointments(businessId, filter: filter, search: search, pastLimit: pastLimit);

  Future<List<Map<String, dynamic>>> appointmentsOnShopDay(
    String businessId,
    DateTime day, {
    String? search,
  }) => _appointments(
    businessId,
    search: search,
    dayRange: appointmentShopDayRange(day),
  );

  Future<List<Map<String, dynamic>>> _appointments(
    String businessId, {
    String filter = 'all',
    String? search,
    int pastLimit = 30,
    (DateTime, DateTime)? dayRange,
  }) async {
    final (today, tomorrow) = dayRange ?? _todayRange;
    final where = <String>["a.business_id = ?", "a.sync_state <> 'pending_delete'"];
    final variables = <Variable<Object>>[Variable<String>(businessId)];

    if (dayRange != null || filter == 'today' || filter == 'confirmed_today') {
      if (filter == 'confirmed_today') where.add("a.status = 'confirmed'");
      where.add('a.starts_at >= ? AND a.starts_at < ?');
      variables.add(Variable<DateTime>(today));
      variables.add(Variable<DateTime>(tomorrow));
    } else if (filter == 'upcoming') {
      where.add('a.starts_at >= ?');
      variables.add(Variable<DateTime>(tomorrow));
    } else if (filter == 'past') {
      where.add('a.starts_at < ?');
      variables.add(Variable<DateTime>(today));
    }

    final query = search?.trim().toLowerCase() ?? '';
    if (query.isNotEmpty) {
      where.add('''
        (lower(COALESCE(NULLIF(a.customer_name, ''), c.display_name, '')) LIKE ?
         OR lower(COALESCE(a.customer_phone_norm, '')) LIKE ?
         OR lower(COALESCE(a.vehicle_label, '')) LIKE ?
         OR lower(COALESCE(NULLIF(a.vehicle_make, ''), v.make, '')) LIKE ?
         OR lower(COALESCE(NULLIF(a.vehicle_model, ''), v.model, '')) LIKE ?
         OR lower(COALESCE(a.title, '')) LIKE ?
         OR lower(COALESCE(a.description, '')) LIKE ?
         OR EXISTS (
           SELECT 1 FROM local_customers c
           WHERE c.business_id=a.business_id AND c.id=a.customer_id
             AND lower(COALESCE(c.email, '')) LIKE ?
         ))
      ''');
      final like = '%$query%';
      for (var i = 0; i < 8; i++) {
        variables.add(Variable<String>(like));
      }
    }

    final order = filter == 'past'
        ? 'a.starts_at DESC, a.id'
        : 'a.starts_at, a.id';
    final limit = filter == 'past' && query.isEmpty ? 'LIMIT $pastLimit' : '';

    final rows = await _database.customSelect(
      '''
      $_scheduleProjection
      WHERE ${where.join(' AND ')}
      ORDER BY $order
      $limit
      ''',
      variables: variables,
    ).get();
    return rows.map(_mapRow).toList();
  }

  Selectable<QueryRow> _confirmedTodayCountQuery(String businessId) {
    final (start, end) = _todayRange;
    return _database.customSelect(
      '''
      SELECT COUNT(*) AS count
      FROM local_appointments
      WHERE business_id = ?
        AND status = 'confirmed'
        AND sync_state <> 'pending_delete'
        AND starts_at >= ?
        AND starts_at < ?
      ''',
      variables: [
        Variable<String>(businessId),
        Variable<DateTime>(start),
        Variable<DateTime>(end),
      ],
      readsFrom: {_database.localAppointments},
    );
  }

  Future<int> confirmedTodayCount(String businessId) async {
    final row = await _confirmedTodayCountQuery(businessId).getSingle();
    return row.read<int>('count');
  }

  Stream<int> watchConfirmedTodayCount(String businessId) =>
      _confirmedTodayCountQuery(businessId)
          .watchSingle()
          .map((row) => row.read<int>('count'));

  Future<List<Map<String, dynamic>>> appointmentsForPhone(
    String businessId,
    String phoneDigits,
  ) async {
    final normalized = phoneDigits.replaceAll(RegExp(r'\D'), '');
    final lastTen = normalized.length > 10
        ? normalized.substring(normalized.length - 10)
        : normalized;
    if (lastTen.length != 10) return const [];

    final rows = await _database.customSelect(
      '''
      SELECT *
      FROM local_appointments
      WHERE business_id = ?
        AND customer_phone_norm = ?
        AND can_check_in = 1
        AND job_id IS NULL
        AND status NOT IN ('cancelled','no_show')
      ORDER BY starts_at, id
      ''',
      variables: [
        Variable<String>(businessId),
        Variable<String>(lastTen),
      ],
    ).get();

    return rows.map(_mapRow).toList();
  }

  Future<Map<String, dynamic>?> appointment(
    String businessId,
    String appointmentId,
  ) async {
    final rows = await _database.customSelect(
      '''
      $_scheduleProjection
      WHERE a.business_id = ? AND a.id = ?
      LIMIT 1
      ''',
      variables: [
        Variable<String>(businessId),
        Variable<String>(appointmentId),
      ],
    ).get();

    return rows.isEmpty ? null : _mapRow(rows.first);
  }

  Future<List<Map<String, dynamic>>> matchingJobs(
    String businessId,
    Map<String, dynamic> appointment,
  ) async {
    final customerId = appointment['customer_id']?.toString();
    if (customerId == null || customerId.isEmpty) return const [];
    final jobs = await LocalJobRepository(database: _database)
        .forCustomer(businessId, customerId);
    return jobs.where((job) => job['vehicle_id'] == appointment['vehicle_id'])
        .toList()
      ..sort((a, b) => (b['created_at']?.toString() ?? '')
          .compareTo(a['created_at']?.toString() ?? ''));
  }

  Future<List<Map<String, dynamic>>> matchingEstimates(
    String businessId,
    Map<String, dynamic> appointment,
    List<Map<String, dynamic>> matchingJobs,
  ) async {
    final customerId = appointment['customer_id']?.toString();
    if (customerId == null || customerId.isEmpty) return const [];
    final documents = await LocalDocumentRepository(database: _database)
        .estimatesForCustomer(businessId, customerId);
    final cache = LocalDocumentDetailCache(database: _database);
    final jobIds = matchingJobs.map((job) => job['id']).toSet();
    final estimates = <Map<String, dynamic>>[];
    for (final document in documents) {
      if (document['converted'] == true ||
          const {'void', 'voided', 'cancelled', 'canceled'}.contains(document['status'])) {
        continue;
      }
      final jobId = document['job_id'];
      if (jobId != null) {
        if (jobIds.contains(jobId)) estimates.add(document);
        continue;
      }
      final detail = await cache.load(businessId, document['id'].toString());
      if (detail != null && detail['vehicle_id'] == appointment['vehicle_id']) {
        estimates.add(document);
      }
    }
    return estimates;
  }

  Future<String?> jobForConvertedEstimate(String businessId, String estimateId) async {
    final cache = LocalDocumentDetailCache(database: _database);
    final estimate = await cache.load(businessId, estimateId);
    final invoiceId = estimate?['converted_invoice_id']?.toString();
    if (invoiceId == null || invoiceId.isEmpty) return null;
    final invoice = await cache.load(businessId, invoiceId);
    return invoice?['job_id']?.toString();
  }

  Map<String, dynamic> _mapRow(QueryRow row) {
    return <String, dynamic>{
      'id': row.read<String>('id'),
      'customer_id': row.read<String>('customer_id'),
      'vehicle_id': row.readNullable<String>('vehicle_id'),
      'employee_id': row.readNullable<String>('employee_id'),
      'job_id': row.readNullable<String>('job_id'),
      'request_id': row.readNullable<String>('request_id'),
      'starts_at': _isoFromDb(row.data['starts_at']),
      'ends_at': _isoFromDb(row.data['ends_at']),
      'status': row.read<String>('status'),
      'linked_job_status': row.data['linked_job_status'],
      'title': row.read<String>('title'),
      'description': row.readNullable<String>('description'),
      'customer': _nonblank(row.data['customer_name']) ?? row.data['linked_customer_name'],
      'vehicle_year': row.data['vehicle_year'] ?? row.data['linked_vehicle_year'],
      'vehicle_make': _nonblank(row.data['vehicle_make']) ?? row.data['linked_vehicle_make'],
      'vehicle_model': _nonblank(row.data['vehicle_model']) ?? row.data['linked_vehicle_model'],
      'vehicle': row.readNullable<String>('vehicle_label'),
      'mechanic': row.readNullable<String>('mechanic_name'),
      'can_check_in': row.read<int>('can_check_in') == 1,
      'check_in_pending': row.data['check_in_pending'] == 1,
      'edit_pending': row.data['edit_pending'] == 1,
      'updated_at':
          _isoFromDb(row.data['server_updated_at']),
      'row_version': row.readNullable<int>('row_version'),
      'sync_state': row.read<String>('sync_state'),
      '_local_snapshot': true,
    };
  }

  String? _nonblank(Object? value) =>
      value is String && value.trim().isNotEmpty ? value : null;

  String? _isoFromDb(Object? value) {
    if (value == null) return null;
    if (value is DateTime) {
      return value.toUtc().toIso8601String();
    }
    if (value is int) {
      return DateTime.fromMillisecondsSinceEpoch(
        value * 1000,
        isUtc: true,
      ).toIso8601String();
    }
    return DateTime.tryParse(value.toString())
        ?.toUtc()
        .toIso8601String();
  }
}
