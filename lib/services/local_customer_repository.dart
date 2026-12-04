import 'dart:convert';

import 'package:drift/drift.dart';

import '../core/formatters.dart';
import '../local/briskers_local_database.dart';
import '../local/local_database_provider.dart';

class LocalCustomerRepository {
  LocalCustomerRepository({
    BriskersLocalDatabase? database,
  }) : _database = database ?? localDatabase;

  final BriskersLocalDatabase _database;

  static String _withoutSeparators(String column, String separators) {
    return separators.split('').fold(
      "lower(COALESCE($column, ''))",
      (sql, separator) => "replace($sql, '$separator', '')",
    );
  }

  Future<bool> hasBootstrap(String businessId) async {
    final rows = await _database.customSelect(
      '''
      SELECT bootstrapped
      FROM local_sync_states
      WHERE business_id = ? AND scope = 'customers_vehicles'
      LIMIT 1
      ''',
      variables: [Variable<String>(businessId)],
    ).get();

    return rows.isNotEmpty &&
        rows.first.read<int>('bootstrapped') == 1;
  }

  Future<int> customerTotal(String businessId) async {
    final row = await _database.customSelect(
      '''
      SELECT COUNT(*) AS count
      FROM local_customers
      WHERE business_id = ?
      ''',
      variables: [Variable<String>(businessId)],
    ).getSingle();

    return row.read<int>('count');
  }

  Future<int> newCustomerCount(
    String businessId, {
    required DateTime? since,
  }) async {
    if (since == null) return 0;
    final row = await _database.customSelect(
      '''
      SELECT COUNT(*) AS count
      FROM local_customers
      WHERE business_id = ?
        AND created_at IS NOT NULL
        AND created_at > ?
      ''',
      variables: [
        Variable<String>(businessId),
        Variable<DateTime>(since.toUtc()),
      ],
    ).getSingle();
    return row.read<int>('count');
  }

  Stream<int> watchCustomerTotal(String businessId) {
    return _database
        .customSelect(
          '''
          SELECT COUNT(*) AS count
          FROM local_customers
          WHERE business_id = ?
          ''',
          variables: [Variable<String>(businessId)],
          readsFrom: {_database.localCustomers},
        )
        .watchSingle()
        .map((row) => row.read<int>('count'));
  }

  Future<List<Map<String, dynamic>>> customers(
    String businessId, {
    String? search,
    int? limit,
  }) => _customers(businessId, search: search, limit: limit);

  Future<List<Map<String, dynamic>>> searchDirectory(
    String businessId, {
    String? search,
  }) => _customers(
    businessId,
    search: search,
    includeContactAndVehicleSearch: true,
  );

  Future<List<Map<String, dynamic>>> _customers(
    String businessId, {
    String? search,
    int? limit,
    bool includeContactAndVehicleSearch = false,
  }) async {
    if (limit != null && (limit < 1 || limit > 1000)) {
      throw ArgumentError.value(limit, 'limit');
    }
    final query = search?.trim() ?? '';
    final pattern = '%${query.toLowerCase()}%';
    final phoneDigits = includeContactAndVehicleSearch &&
            RegExp(r'^[0-9+(). -]+$').hasMatch(query)
        ? digitsOnly(query)
        : '';
    final phoneNumber = phoneDigits.length == 11 && phoneDigits.startsWith('1')
        ? phoneDigits.substring(1)
        : phoneDigits;
    final phonePattern = phoneNumber.isEmpty ? null : '%$phoneNumber%';
    final vehicleId = query.toLowerCase().replaceAll(RegExp(r'[ -]'), '');
    final vehiclePattern = includeContactAndVehicleSearch &&
            RegExp(r'^[a-z0-9]+$').hasMatch(vehicleId)
        ? '%$vehicleId%'
        : null;
    const phoneSeparators = ' +().-';
    final limitSql = limit == null ? '' : 'LIMIT ?';
    final rows = await _database.customSelect(
      query.isEmpty
          ? '''
            SELECT c.*,
              (
                SELECT COUNT(*)
                FROM local_customer_vehicles cv
                WHERE cv.business_id = c.business_id
                  AND cv.customer_id = c.id
              ) AS vehicle_count
            FROM local_customers c
            WHERE c.business_id = ?
            ORDER BY lower(c.display_name), c.id
            $limitSql
            '''
          : '''
            SELECT c.*,
              (
                SELECT COUNT(*)
                FROM local_customer_vehicles cv
                WHERE cv.business_id = c.business_id
                  AND cv.customer_id = c.id
              ) AS vehicle_count
            FROM local_customers c
            WHERE c.business_id = ?
              AND (lower(c.display_name) LIKE ?
                   OR lower(COALESCE(c.list_phone, c.phone, '')) LIKE ?
                   OR lower(COALESCE(c.list_email, c.email, '')) LIKE ?
                   ${phonePattern == null ? '' : '''
                   OR ${_withoutSeparators('c.list_phone', phoneSeparators)} LIKE ?
                   OR ${_withoutSeparators('c.phone', phoneSeparators)} LIKE ?
                   OR EXISTS (
                     SELECT 1
                     FROM json_each(CASE WHEN json_valid(c.contacts_json)
                                         THEN c.contacts_json ELSE '[]' END) contact
                     WHERE contact.type = 'object'
                       AND contact.value ->> 'kind' = 'phone'
                       AND ${_withoutSeparators("(contact.value ->> 'value')", phoneSeparators)} LIKE ?
                   )
                   '''}
                   ${vehiclePattern == null ? '' : '''
                   OR EXISTS (
                     SELECT 1
                     FROM local_customer_vehicles cv
                     JOIN local_vehicles v
                       ON v.business_id = cv.business_id AND v.id = cv.vehicle_id
                     WHERE cv.business_id = c.business_id AND cv.customer_id = c.id
                       AND (${_withoutSeparators('v.vin', ' -')} LIKE ?
                            OR ${_withoutSeparators('v.license_plate', ' -')} LIKE ?)
                   )
                   '''})
            ORDER BY lower(c.display_name), c.id
            $limitSql
            ''',
      variables: query.isEmpty
          ? [Variable<String>(businessId), if (limit != null) Variable<int>(limit)]
          : [
              Variable<String>(businessId),
              Variable<String>(pattern),
              Variable<String>(pattern),
              Variable<String>(pattern),
              if (phonePattern != null) ...[
                Variable<String>(phonePattern),
                Variable<String>(phonePattern),
                Variable<String>(phonePattern),
              ],
              if (vehiclePattern != null) ...[
                Variable<String>(vehiclePattern),
                Variable<String>(vehiclePattern),
              ],
              if (limit != null) Variable<int>(limit),
            ],
    ).get();

    return rows
        .map(
          (row) => <String, dynamic>{
            'id': row.read<String>('id'),
            'display_name': row.read<String>('display_name'),
            'email': row.readNullable<String>('list_email') ??
                row.readNullable<String>('email'),
            'phone': row.readNullable<String>('list_phone') ??
                row.readNullable<String>('phone'),
            'problem_flag':
                row.read<int>('problem_flag') == 1,
            'problem_flag_note':
                row.readNullable<String>('problem_flag_note') ?? '',
            'vehicle_count': row.read<int>('vehicle_count'),
            '_local_snapshot': true,
          },
        )
        .toList();
  }

  /// Notification focus bypasses ordinary list search and other view state.
  Future<List<Map<String, dynamic>>> customersByIds(
    String businessId,
    Iterable<String> customerIds,
  ) async {
    final ids = customerIds.toSet();
    if (ids.isEmpty) return const [];
    final rows = await customers(businessId);
    return rows.where((row) => ids.contains(row['id'])).toList();
  }

  Future<Map<String, dynamic>?> customerDetail(
    String businessId,
    String customerId,
  ) async {
    final rows = await _database.customSelect(
      '''
      SELECT *
      FROM local_customers
      WHERE business_id = ? AND id = ?
      LIMIT 1
      ''',
      variables: [
        Variable<String>(businessId),
        Variable<String>(customerId),
      ],
    ).get();

    if (rows.isEmpty) return null;
    final row = rows.first;

    final vehicleRows = await _database.customSelect(
      '''
      SELECT v.*, cv.is_primary
      FROM local_customer_vehicles cv
      JOIN local_vehicles v
        ON v.business_id = cv.business_id
       AND v.id = cv.vehicle_id
      WHERE cv.business_id = ?
        AND cv.customer_id = ?
      ORDER BY v.year DESC, lower(v.make), lower(v.model), v.id
      ''',
      variables: [
        Variable<String>(businessId),
        Variable<String>(customerId),
      ],
    ).get();

    final contacts = _jsonList(
      row.read<String>('contacts_json'),
    );
    final billingAddress = _jsonMap(
      row.read<String>('billing_address_json'),
    );

    return <String, dynamic>{
      'customer': <String, dynamic>{
        'id': row.read<String>('id'),
        'name': row.read<String>('display_name'),
        'is_company': row.read<int>('is_company') == 1,
        'email': row.readNullable<String>('email'),
        'phone': row.readNullable<String>('phone'),
        'billing_address': billingAddress,
        'taxable': row.read<int>('taxable') == 1,
        'problem_flag': row.read<int>('problem_flag') == 1,
        'problem_flag_note':
            row.readNullable<String>('problem_flag_note') ?? '',
        'updated_at':
            _isoFromDb(row.data['server_updated_at']),
        'row_version': row.readNullable<int>('row_version'),
      },
      'contacts': contacts,
      'vehicles': vehicleRows
          .map(
            (vehicle) => <String, dynamic>{
              'id': vehicle.read<String>('id'),
              'year': vehicle.readNullable<int>('year'),
              'make': vehicle.readNullable<String>('make'),
              'model': vehicle.readNullable<String>('model'),
              'vin': vehicle.readNullable<String>('vin'),
              'license_plate':
                  vehicle.readNullable<String>('license_plate'),
              'license_state':
                  vehicle.readNullable<String>('license_state'),
              'mileage': vehicle.data['mileage'],
              'mileage_recorded_date':
                  vehicle.readNullable<String>('mileage_recorded_date'),
              'mileage_source_invoice_id':
                  vehicle.readNullable<String>('mileage_source_invoice_id'),
              'color': vehicle.readNullable<String>('color'),
              'key_password':
                  vehicle.readNullable<String>('key_password'),
              'updated_at':
                  _isoFromDb(vehicle.data['server_updated_at']),
              'row_version':
                  vehicle.readNullable<int>('row_version'),
              'is_primary':
                  vehicle.read<int>('is_primary') == 1,
              '_local_snapshot': true,
            },
          )
          .toList(),
      '_local_snapshot': true,
    };
  }

  List<dynamic> _jsonList(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is List ? decoded : const <dynamic>[];
    } catch (_) {
      return const <dynamic>[];
    }
  }

  Map<String, dynamic> _jsonMap(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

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
