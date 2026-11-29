import 'package:drift/drift.dart';

import '../local/briskers_local_database.dart';
import 'customer_detail_cache.dart';
import 'lan_record_inventory.dart';
import 'local_document_detail_cache.dart';
import 'local_document_sql_store.dart';

/// The source's saved relationships, including records that the copy protocol
/// may have to hold for review. Identities match the encrypted LAN inventory.
class LanCustomerHistory {
  const LanCustomerHistory(this.db);

  final BriskersLocalDatabase db;

  Future<Map<String, Object>> share(String business) async {
    final customers = await (db.select(
      db.localCustomers,
    )..where((row) => row.businessId.equals(business))).get();
    final members = <String, Set<String>>{};
    final review = <String, Set<String>>{};
    final owners = <String, Set<String>>{};
    final jobOwners = <String, Set<String>>{};
    String identity(String kind, String id) =>
        LanRecordInventory.recordIdentity(business, kind, id);

    for (final customer in customers) {
      members[customer.id] = {identity('customer', customer.id)};
    }
    void addFor(Iterable<String> ids, String kind, String id) {
      for (final customer in ids) {
        members[customer]?.add(identity(kind, id));
      }
    }

    void holdFor(Iterable<String> ids, String reason) {
      for (final customer in ids) {
        if (members.containsKey(customer)) {
          (review[customer] ??= {}).add(reason);
        }
      }
    }

    final links = await (db.select(
      db.localCustomerVehicles,
    )..where((row) => row.businessId.equals(business))).get();
    for (final link in links) {
      (owners[link.vehicleId] ??= {}).add(link.customerId);
      addFor([link.customerId], 'vehicle', link.vehicleId);
    }
    for (final ownersOfVehicle in owners.values.where(
      (ids) => ids.length > 1,
    )) {
      holdFor(ownersOfVehicle, 'Shared vehicle ownership needs review.');
    }

    final jobs = await (db.select(
      db.localJobs,
    )..where((row) => row.businessId.equals(business))).get();
    for (final job in jobs) {
      final ids = {
        if (job.customerId case final String id) id,
        ...?owners[job.vehicleId],
      };
      jobOwners[job.id] = ids;
      addFor(ids, 'job', job.id);
      if (ids.length > 1) {
        holdFor(ids, 'A job and its vehicle have different customer links.');
      }
    }

    await LocalDocumentSqlStore.ensure(db);
    final detailVehicles = {
      for (final row
          in await db
              .customSelect(
                "SELECT d.id, CASE WHEN json_valid(c.payload_json) THEN "
                "json_extract(c.payload_json,'\$.vehicle_id') END AS vehicle_id "
                "FROM local_documents d JOIN local_document_details c ON c.cache_key=? || d.id "
                "WHERE d.business_id=?",
                variables: [
                  Variable(LocalDocumentDetailCache.key(business, '')),
                  Variable(business),
                ],
              )
              .get())
        if (row.data['vehicle_id'] case final String vehicle)
          row.read<String>('id'): vehicle,
    };

    final documents = await (db.select(
      db.localDocuments,
    )..where((row) => row.businessId.equals(business))).get();
    for (final document in documents) {
      final ids = {
        if (document.customerId case final String id) id,
        ...?jobOwners[document.jobId],
        ...?owners[detailVehicles[document.id]],
      };
      if (const {'estimate', 'invoice'}.contains(document.kind)) {
        addFor(ids, document.kind, document.id);
        if (ids.length > 1) {
          holdFor(ids, 'A document and its job have different customer links.');
        }
      } else {
        holdFor(ids, 'A linked document type needs review.');
      }
    }

    final appointments = await (db.select(
      db.localAppointments,
    )..where((row) => row.businessId.equals(business))).get();
    for (final row in appointments) {
      holdFor({
        row.customerId,
        ...?owners[row.vehicleId],
        ...?jobOwners[row.jobId],
      }, 'Linked appointment history needs review.');
    }
    final findings = await (db.select(
      db.localFindings,
    )..where((row) => row.businessId.equals(business))).get();
    for (final row in findings) {
      holdFor({
        ...?owners[row.vehicleId],
        ...?jobOwners[row.foundJobId],
        ...?jobOwners[row.repairJobId],
      }, 'Linked findings or photos need review.');
    }
    final inspections = await (db.select(
      db.localPreInspections,
    )..where((row) => row.businessId.equals(business))).get();
    for (final row in inspections) {
      holdFor({
        ...?owners[row.vehicleId],
        ...?jobOwners[row.jobId],
      }, 'Linked inspections or photos need review.');
    }

    // Some older phones still save notes and findings in the customer cache.
    const cache = CustomerDetailCache();
    for (final row in customers) {
      for (final (section, label) in const [
        ('notes', 'customer notes or attachments'),
        ('findings', 'customer findings or photos'),
      ]) {
        final value = await cache.load(business, row.id, section);
        if (value is List && value.isNotEmpty) {
          holdFor([row.id], 'Saved $label need review.');
        }
      }
    }

    return {
      for (final row in customers)
        identity('customer', row.id): {
          'name': row.displayName,
          'members': members[row.id]!.toList(),
          'review': (review[row.id] ?? const <String>{}).toList(),
        },
    };
  }
}
