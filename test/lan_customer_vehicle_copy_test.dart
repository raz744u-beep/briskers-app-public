import 'package:briskers_app/services/local_financial_cache.dart' as financial;

import 'dart:convert';
import 'dart:io';

import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/services/repair_group_schema.dart';
import 'package:briskers_app/services/lan_customer_vehicle_copy.dart';
import 'package:briskers_app/services/lan_job_photo_copy.dart';
import 'package:briskers_app/services/lan_record_inventory.dart';
import 'package:briskers_app/services/local_number_allocator.dart';
import 'package:briskers_app/services/local_job_work_date.dart';
import 'package:briskers_app/services/local_document_detail_cache.dart';
import 'package:briskers_app/services/local_document_sql_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  const shop = 'shop';

  Future<void> seedCursor(
    BriskersLocalDatabase db,
    int cursor,
  ) => db.customStatement(
    "INSERT INTO local_sync_states (business_id, scope, last_server_cursor, bootstrapped) VALUES (?, 'customers_vehicles', ?, 1)",
    [shop, cursor],
  );

  String identity(String kind, String id) =>
      LanRecordInventory.recordIdentity(shop, kind, id);

  test(
    'copies approved customer and vehicle together without overwriting or queuing a cloud write',
    () async {
      final sender = BriskersLocalDatabase(NativeDatabase.memory());
      final receiver = BriskersLocalDatabase(NativeDatabase.memory());
      addTearDown(sender.close);
      addTearDown(receiver.close);
      await seedCursor(sender, 40);
      await seedCursor(receiver, 35);
      await sender.customStatement(
        "INSERT INTO local_customers (id, business_id, display_name, phone) VALUES "
        "('missing','shop','Alex Example','504-555-0100'),"
        "('same-id','shop','From Source',NULL),"
        "('dupe','shop','Another Customer','504-555-0123'),"
        "('protected','shop','Vehicle Key Customer',NULL)",
      );
      await sender.customStatement(
        "INSERT INTO local_vehicles (id, business_id, vin, key_password) VALUES "
        "('car','shop','1FAFP404X1F100001',NULL),"
        "('protected-car','shop','1FAFP404X1F100002','protected-key')",
      );
      await sender.customStatement(
        "INSERT INTO local_customer_vehicles (business_id,customer_id,vehicle_id) VALUES "
        "('shop','missing','car'),('shop','protected','protected-car')",
      );
      await receiver.customStatement(
        "INSERT INTO local_customers (id, business_id, display_name, phone) VALUES "
        "('same-id','shop','Receiver Has Edits',NULL),"
        "('duplicate-on-receiver','shop','Existing Customer','(504) 555-0123')",
      );
      final out = await LanCustomerVehicleCopy(sender).share(shop);
      final bundle = jsonDecode(jsonEncode(out)) as Map<String, dynamic>;
      expect(jsonEncode(bundle), isNot(contains('protected-key')));
      final approval = {
        identity('customer', 'missing'),
        identity('customer', 'same-id'),
        identity('customer', 'dupe'),
        identity('customer', 'protected'),
        identity('vehicle', 'car'),
        identity('vehicle', 'protected-car'),
      };
      final copy = LanCustomerVehicleCopy(receiver);
      final result = await copy.copyMissing(
        business: shop,
        bundle: bundle,
        approvedIdentities: approval,
      );
      expect(result, (
        customers: 1,
        vehicles: 1,
        jobs: 0,
        estimates: 0,
        invoices: 0,
      ));
      final customers = {
        for (final row in await receiver.select(receiver.localCustomers).get())
          row.id: row.displayName,
      };
      expect(customers, {
        'same-id': 'Receiver Has Edits',
        'duplicate-on-receiver': 'Existing Customer',
        'missing': 'Alex Example',
      });
      final link = await receiver
          .select(receiver.localCustomerVehicles)
          .getSingle();
      expect((link.customerId, link.vehicleId), ('missing', 'car'));
      expect(await receiver.select(receiver.syncOutbox).get(), isEmpty);
      expect(
        (await receiver.select(receiver.localSyncStates).getSingle())
            .lastServerCursor,
        35,
      );
      expect(
        await copy.copyMissing(
          business: shop,
          bundle: bundle,
          approvedIdentities: approval,
        ),
        (customers: 0, vehicles: 0, jobs: 0, estimates: 0, invoices: 0),
      );
    },
  );

  test('customer history copies related records as one unit and can resume', () async {
    final sender = BriskersLocalDatabase(NativeDatabase.memory());
    final receiver = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(sender.close);
    addTearDown(receiver.close);
    for (final db in [sender, receiver]) {
      await seedCursor(db, 40);
      await db.customStatement(
        "INSERT INTO local_sync_states (business_id, scope, last_server_cursor, bootstrapped) "
        "VALUES ('shop','jobs',40,1),('shop','documents',40,1)",
      );
    }
    await sender.customStatement(
      "INSERT INTO local_customers(id,business_id,display_name) VALUES ('client','shop','Grouped Customer')",
    );
    await sender.customStatement(
      "INSERT INTO local_vehicles(id,business_id,vin) VALUES ('car','shop','1FAFP404X1F100001')",
    );
    await sender.customStatement(
      "INSERT INTO local_customer_vehicles(business_id,customer_id,vehicle_id) VALUES ('shop','client','car')",
    );
    await sender.customStatement(
      "INSERT INTO local_jobs(id,business_id,access_scope,job_number,title,status,customer_id,vehicle_id,is_unassigned) "
      "VALUES ('job','shop','full','J-91','Repair','open','client','car',1)",
    );
    await sender.customStatement(
      "INSERT INTO local_documents(id,business_id,customer_id,job_id,kind,document_number,status) "
      "VALUES ('estimate','shop','client','job','estimate','E-91','draft')",
    );

    final sourceMedia = await Directory.systemTemp.createTemp('lan-history-source-');
    final receiverMedia = await Directory.systemTemp.createTemp('lan-history-destination-');
    addTearDown(() => sourceMedia.delete(recursive: true));
    addTearDown(() => receiverMedia.delete(recursive: true));

    Future<LanCustomerHistoryResult> copy({Future<List<int>> Function(String key)? fetchPhoto, BriskersLocalDatabase? destination}) async {
      final bundle = jsonDecode(jsonEncode(await LanCustomerVehicleCopy(sender).share(shop))) as Map<String, dynamic>;
      final source = await LanRecordInventory(sender).read(shop);
      return (await LanCustomerVehicleCopy(destination ?? receiver, photoDirectory: () async => receiverMedia).copyHistories(
        business: shop, bundle: bundle, sourceInventory: source,
        customers: {identity('customer', 'client')}, fetchPhoto: fetchPhoto,
      )).single;
    }

    expect((await copy()).review, isNotNull);
    expect(await receiver.select(receiver.localCustomers).get(), isEmpty);
    expect(await receiver.select(receiver.localVehicles).get(), isEmpty);
    expect(await receiver.select(receiver.localJobs).get(), isEmpty);

    await LocalDocumentSqlStore.write(sender, LocalDocumentDetailCache.key(shop, 'estimate'), jsonEncode({
      'id': 'estimate', 'kind': 'estimate', 'customer_id': 'client', 'job_id': 'job',
      'vehicle_id': 'car', 'document_number': 'E-91', 'status': 'draft',
      'lines': [{'id': 'item', 'name': 'Repair'}],
    }));
    await receiver.customStatement(
      "INSERT INTO local_documents(id,business_id,kind,document_number,status) "
      "VALUES ('conflict','shop','estimate','E-91','draft')",
    );
    expect((await copy()).review, contains('linked estimate'));
    expect(await receiver.select(receiver.localCustomers).get(), isEmpty);
    expect(await receiver.select(receiver.localVehicles).get(), isEmpty);
    expect(await receiver.select(receiver.localJobs).get(), isEmpty);
    expect((await receiver.select(receiver.localDocuments).getSingle()).id, 'conflict');
    await receiver.customStatement("DELETE FROM local_documents WHERE id='conflict'");

    final newReceiver = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(newReceiver.close);
    await seedCursor(newReceiver, 40);
    await newReceiver.customStatement(
      "INSERT INTO local_sync_states (business_id, scope, last_server_cursor, bootstrapped) "
      "VALUES ('shop','jobs',40,1),('shop','documents',40,1)",
    );
    expect(await copy(destination: newReceiver),
      (name: 'Grouped Customer', copied: 4, review: null));
    expect((await newReceiver.select(newReceiver.localCustomers).getSingle()).id, 'client');
    expect(await copy(destination: newReceiver),
      (name: 'Grouped Customer', copied: 0, review: null));

    // Different customer ID and matching name requires review.
    await receiver.customStatement(
      "INSERT INTO local_customers(id,business_id,display_name) VALUES ('other-id','shop','Grouped Customer')",
    );
    expect((await copy()).review, contains('Possible duplicate'));
    expect((await receiver.select(receiver.localCustomers).getSingle()).id, 'other-id');
    await receiver.customStatement("DELETE FROM local_customers WHERE id='other-id'");

    // Match by durable ID and keep the receiving profile's newer information.
    await receiver.customStatement(
      "INSERT INTO local_customers(id,business_id,display_name,phone) "
      "VALUES ('client','shop','Updated Customer','504-555-0110')",
    );
    expect(await copy(), (name: 'Grouped Customer', copied: 3, review: null));
    expect((await receiver.select(receiver.localCustomers).getSingle()).displayName, 'Updated Customer');
    expect((await receiver.select(receiver.localDocuments).getSingle()).jobId, 'job');
    expect((await receiver.select(receiver.localCustomerVehicles).getSingle()).vehicleId, 'car');
    expect(await copy(), (name: 'Grouped Customer', copied: 0, review: null));

    for (final db in [sender, receiver]) {
      await db.customStatement(
        'CREATE TABLE regular_payroll_tasks (business_id TEXT, job_id TEXT, id TEXT, description TEXT)',
      );
      await db.customStatement(
        "INSERT INTO regular_payroll_tasks VALUES ('shop','job','labor',?)",
        [db == sender ? 'Repair' : 'Old description'],
      );
    }
    expect((await copy()).review, contains('job J-91 has unmatched task or payroll history'));
    await receiver.customStatement("UPDATE regular_payroll_tasks SET description='Repair'");
    expect(await copy(), (name: 'Grouped Customer', copied: 0, review: null));
    await sender.customStatement(
      "INSERT INTO local_documents(id,business_id,customer_id,job_id,kind,document_number,status,total) "
      "VALUES ('invoice','shop','client','job','invoice','91','paid',145)",
    );
    await LocalDocumentSqlStore.write(
      sender,
      LocalDocumentDetailCache.key(shop, 'invoice'),
      jsonEncode({
        'id': 'invoice', 'kind': 'invoice', 'customer_id': 'client', 'job_id': 'job', 'vehicle_id': 'car',
        'document_number': '91', 'status': 'paid', 'paid_amount': 145, 'pending_payment': 0,
        'total_amount': 145, 'payments': [{'id': 'payment', 'amount': 145}],
        'lines': [{'id': 'part', 'line_kind': 'part'}],
      }),
    );
    const receipt = {
      'invoice_id': 'invoice', 'server_payment_id': 'payment', 'receipt_id': 'receipt',
      'transaction_id': 'income', 'receipt_state': 'posted', 'amount': 145,
      'transaction_date': '2026-11-28',
    };
    const income = {
      'id': 'income', 'direction': 'income', 'document_id': 'invoice',
      'invoice_payment_id': 'payment', 'amount': 145, 'transaction_date': '2026-11-28',
    };
    final from = financial.LocalFinancialCache(database: sender);
    final to = financial.LocalFinancialCache(database: receiver);
    await from.saveInvoiceReceipts(shop, [receipt]);
    await from.saveTransactions(shop, [income]);
    await from.saveServerConfirmedTransactions(shop, [income]);
    await to.saveInvoiceReceipts(shop, []);
    await to.saveTransactions(shop, [income]);
    expect((await copy()).review, contains('linked invoice'));
    expect(await to.loadInvoiceReceipts(shop), isEmpty);
    await to.saveServerConfirmedTransactions(shop, [income]);
    await receiver.customStatement(
      "INSERT INTO local_documents(id,business_id,kind,document_number,status) "
      "VALUES ('invoice-conflict','shop','invoice','91','open')",
    );
    expect((await copy()).review, contains('linked invoice'));
    expect(await to.loadInvoiceReceipts(shop), isEmpty);
    await receiver.customStatement("DELETE FROM local_documents WHERE id='invoice-conflict'");
    expect(await copy(), (name: 'Grouped Customer', copied: 2, review: null));
    expect(await copy(), (name: 'Grouped Customer', copied: 0, review: null));
    expect(await to.loadInvoiceReceipts(shop), [receipt]);
    await receiver.customStatement(
      "UPDATE local_sync_states SET last_server_cursor=41 WHERE scope='customers_vehicles'",
    );
    final invoiceKey = LocalDocumentDetailCache.key(shop, 'invoice');
    await receiver.customStatement(
      'DELETE FROM local_document_details WHERE cache_key=?', [invoiceKey],
    );
    expect(await copy(), (name: 'Grouped Customer', copied: 1, review: null));
    expect(await to.loadInvoiceReceipts(shop), [receipt]);
    expect(await copy(), (name: 'Grouped Customer', copied: 0, review: null));
    await receiver.customStatement(
      "UPDATE local_sync_states SET last_server_cursor=40 WHERE scope='customers_vehicles'",
    );

    expect(await to.loadTransactions(shop, direction: 'income'), hasLength(1));
    await sender.customStatement(
      "INSERT INTO local_vehicles(id,business_id,vin) VALUES ('second-car','shop','1FAFP404X1F100002')",
    );
    await sender.customStatement(
      "INSERT INTO local_customer_vehicles(business_id,customer_id,vehicle_id) VALUES ('shop','client','second-car')",
    );
    await sender.customStatement(
      "INSERT INTO local_findings(id,business_id,vehicle_id,body,status) "
      "VALUES ('finding','shop','second-car','Saved inspection note','open')",
    );
    expect((await copy()).review, contains('finding has an incomplete'));
    expect((await receiver.select(receiver.localVehicles).getSingle()).id, 'car');

    await sender.customStatement(
      "INSERT INTO local_jobs(id,business_id,access_scope,job_number,title,status,customer_id,vehicle_id,is_unassigned) "
      "VALUES ('second-job','shop','full','J-92','Inspection','open','client','second-car',1)",
    );
    await sender.customStatement("UPDATE local_findings SET found_job_id='second-job' WHERE id='finding'");
    await sender.customStatement(
      "INSERT INTO local_pre_inspections(id,business_id,job_id,vehicle_id) VALUES ('inspection','shop','second-job','second-car')",
    );
    final inspectionImage = await File('${sourceMedia.path}/inspection').writeAsBytes([1, 2, 3]);
    final findingImage = await File('${sourceMedia.path}/finding').writeAsBytes([4, 5, 6]);
    await sender.customStatement(
      "INSERT INTO local_pre_inspection_photos(id,business_id,inspection_id,attachment_id,storage_bucket,storage_key,byte_size,local_file_path) "
      "VALUES ('inspection-photo','shop','inspection','inspection-attachment','photos','inspection-key',3,?)",
      [inspectionImage.path],
    );
    await sender.customStatement(
      "INSERT INTO local_finding_photos(id,business_id,finding_id,attachment_id,storage_bucket,storage_key,byte_size,local_file_path) "
      "VALUES ('finding-photo','shop','finding','finding-attachment','photos','finding-key',3,?)",
      [findingImage.path],
    );
    final offered = await LanJobPhotoCopy(sender, directory: () async => sourceMedia).offer(shop);
    expect(offered.length, 2);
    final historyCopy = LanCustomerVehicleCopy(receiver);
    final histories = LanCustomerVehicleCopy.historiesIn(
      await LanCustomerVehicleCopy(sender).share(shop),
    );
    expect(
      await historyCopy.customersWithMissingMedia(shop, histories),
      {identity('customer', 'client')},
    );
    var attempts = 0;
    final failedPhoto = await copy(fetchPhoto: (key) async {
      if (++attempts == 2) return [0];
      return offered[key]!.readAsBytes();
    });
    expect(failedPhoto.review, contains('photo is incomplete'));
    expect((await receiver.select(receiver.localVehicles).getSingle()).id, 'car');
    expect(await receiver.select(receiver.localFindings).get(), isEmpty);
    expect(await receiver.select(receiver.localPreInspectionPhotos).get(), isEmpty);
    expect(await Directory('${receiverMedia.path}/briskers_media').list().toList(), isEmpty);

    expect(await copy(fetchPhoto: (key) => offered[key]!.readAsBytes()),
      (name: 'Grouped Customer', copied: 8, review: null));
    expect(
      await historyCopy.customersWithMissingMedia(shop, histories),
      isEmpty,
    );
    final savedFinding = await receiver.select(receiver.localFindingPhotos).getSingle();
    expect(await File(savedFinding.localFilePath!).readAsBytes(), [4, 5, 6]);
    expect(await copy(fetchPhoto: (_) => throw StateError('Unexpected extra download')),
      (name: 'Grouped Customer', copied: 0, review: null));
    expect(await receiver.select(receiver.syncOutbox).get(), isEmpty);
  });

  test('copies only approved standalone jobs with matching dependencies', () async {
    final sender = BriskersLocalDatabase(NativeDatabase.memory());
    final receiver = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(sender.close);
    addTearDown(receiver.close);
    for (final db in [sender, receiver]) {
      await seedCursor(db, 40);
      await db.customStatement(
        "INSERT INTO local_sync_states (business_id, scope, last_server_cursor, bootstrapped) VALUES ('shop', 'jobs', 40, 1)",
      );
      await db.customStatement(
        "INSERT INTO local_customers (id, business_id, display_name) VALUES ('customer','shop','Alex Example')",
      );
      await db.customStatement(
        "INSERT INTO local_vehicles (id, business_id, vin) VALUES ('car','shop','1FAFP404X1F100001')",
      );
      await db.customStatement(
        "INSERT INTO local_customer_vehicles (business_id,customer_id,vehicle_id) VALUES ('shop','customer','car')",
      );
    }

    await receiver.customStatement(
      "UPDATE local_sync_states SET last_server_cursor=41 WHERE scope='customers_vehicles'",
    );
    await receiver.customStatement(
      "UPDATE local_customers SET display_name='Updated on receiver' WHERE id='customer'",
    );

    Future<void> job(
      BriskersLocalDatabase db,
      String id,
      String number,
    ) => db.customStatement(
      "INSERT INTO local_jobs (id,business_id,access_scope,job_number,title,status,customer_id,vehicle_id) "
      "VALUES (?,'shop','full',?,'Check brakes','open','customer','car')",
      [id, number],
    );

    await job(sender, 'eligible', 'J-81');
    await job(sender, 'attached', 'J-82');
    await job(sender, 'dated', 'J-89');
    await job(sender, 'dated-local-conflict', 'J-90');
    await LocalJobWorkDate(sender).save(shop, 'dated', DateTime(2026, 11, 19));
    await LocalJobWorkDate(receiver).prepare();
    await receiver.customStatement(
      "INSERT INTO local_job_work_dates VALUES ('shop','dated-local-conflict','2026-11-20')",
    );
    await job(sender, 'pending-visit', 'J-87');
    await job(sender, 'visit-conflict', 'J-88');
    await job(sender, 'with-finding', 'J-86');
    await job(sender, 'number-conflict', 'J-83');
    await job(sender, 'unapproved', 'J-84');
    await job(receiver, 'already-here', '0083');
    await job(sender, 'reserved-number', 'J-85');
    await LocalNumberAllocator(
      receiver,
    ).allocate(shop, 'job', 'pending-job', requested: 85);
    await sender.customStatement(
      "INSERT INTO local_job_visits (id,business_id,job_id,visit_number,work_summary,sync_state) VALUES "
      "('visit','shop','attached',1,'Brake check','synced'),"
      "('dated-visit','shop','dated',1,'Inspection','synced'),"
      "('local-visit-pending','shop','pending-visit',1,NULL,'pending'),"
      "('occupied-visit','shop','visit-conflict',1,NULL,'synced')",
    );
    await receiver.customStatement(
      "INSERT INTO local_job_visits (id,business_id,job_id,visit_number) "
      "VALUES ('occupied-visit','shop','already-here',1)",
    );
    await sender.customStatement(
      "INSERT INTO local_findings (id,business_id,found_job_id,body,status) "
      "VALUES ('finding','shop','with-finding','Brake wear','unresolved')",
    );
    final bundle =
        jsonDecode(jsonEncode(await LanCustomerVehicleCopy(sender).share(shop)))
            as Map<String, dynamic>;
    final copy = LanCustomerVehicleCopy(receiver);
    Future<
      ({int customers, int vehicles, int jobs, int estimates, int invoices})
    >
    apply() => copy.copyMissing(
      business: shop,
      bundle: bundle,
      individualRecords: true,
      approvedIdentities: {
        identity('job', 'eligible'),
        identity('job', 'attached'),
        identity('job', 'dated'),
        identity('job', 'dated-local-conflict'),
        identity('job', 'pending-visit'),
        identity('job', 'visit-conflict'),
        identity('job', 'with-finding'),
        identity('job', 'number-conflict'),
        identity('job', 'reserved-number'),
      },
    );

    await receiver.customStatement(
      "UPDATE local_sync_states SET last_server_cursor=41 WHERE business_id='shop' AND scope='jobs'",
    );
    expect(await apply(), (
      customers: 0,
      vehicles: 0,
      jobs: 0,
      estimates: 0,
      invoices: 0,
    ));
    await receiver.customStatement(
      "UPDATE local_sync_states SET last_server_cursor=40 WHERE business_id='shop' AND scope='jobs'",
    );
    final jobBundle = bundle['jobs'] as Map<String, dynamic>;
    expect(
      (jobBundle['records'] as List).map((row) => row['id']),
      isNot(contains('attached')),
    );
    expect(
      (jobBundle['records'] as List).map((row) => row['id']),
      isNot(contains('dated')),
    );
    expect(
      (jobBundle['recordsWithVisits'] as List).map((row) => row['job']['id']),
      isNot(contains('dated')),
    );
    final malformed = jsonDecode(jsonEncode(bundle)) as Map<String, dynamic>;
    malformed['jobs']['recordsWithVisits'][0]['visits'][0]['jobId'] =
        'wrong-parent';
    await expectLater(
      copy.copyMissing(
        business: shop,
        bundle: malformed,
        approvedIdentities: {identity('job', 'attached')},
      ),
      throwsFormatException,
    );
    final invalidDate = jsonDecode(jsonEncode(bundle)) as Map<String, dynamic>;
    invalidDate['jobs']['recordsWithWorkDates'][0]['workDate'] = '2026-02-30';
    await expectLater(
      copy.copyMissing(
        business: shop,
        bundle: invalidDate,
        approvedIdentities: {identity('job', 'dated')},
      ),
      throwsFormatException,
    );
    expect(await apply(), (
      customers: 0,
      vehicles: 0,
      jobs: 3,
      estimates: 0,
      invoices: 0,
    ));
    expect(await apply(), (
      customers: 0,
      vehicles: 0,
      jobs: 0,
      estimates: 0,
      invoices: 0,
    ));
    final saved = await receiver.select(receiver.localJobs).get();
    expect(
      saved.map((job) => job.id),
      unorderedEquals(['eligible', 'attached', 'dated', 'already-here']),
    );
    final history = await receiver
        .customSelect(
          "SELECT job_id,work_summary FROM local_job_visits WHERE id='visit'",
        )
        .getSingle();
    expect(history.data, {'job_id': 'attached', 'work_summary': 'Brake check'});
    expect(
      await LocalJobWorkDate(receiver).read(shop, 'dated'),
      DateTime(2026, 11, 19),
    );
    expect(
      (await receiver
              .customSelect(
                "SELECT job_id FROM local_job_visits WHERE id='dated-visit'",
              )
              .getSingle())
          .read<String>('job_id'),
      'dated',
    );
    expect(
      await LocalJobWorkDate(receiver).read(shop, 'dated-local-conflict'),
      DateTime(2026, 11, 20),
    );
    final sourceInventory = await LanRecordInventory(sender).read(shop);
    await LocalJobWorkDate(
      receiver,
    ).save(shop, 'dated', DateTime(2026, 11, 24));
    await receiver.customStatement(
      "UPDATE local_job_visits SET work_summary='Receiver edit' WHERE id='visit'",
    );
    final differences = LanRecordInventory.compare(
      sourceInventory,
      await LanRecordInventory(receiver).read(shop),
    );
    expect(
      differences.different.map((entry) => entry.identity),
      containsAll([identity('job', 'attached'), identity('job', 'dated')]),
    );
    expect(await receiver.select(receiver.syncOutbox).get(), isEmpty);
  });

  test('copies estimate index, lines, and valid repair groups together', () async {
    final sender = BriskersLocalDatabase(NativeDatabase.memory());
    final receiver = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(sender.close);
    addTearDown(receiver.close);
    for (final db in [sender, receiver]) {
      await seedCursor(db, 40);
      await db.customStatement(
        "INSERT INTO local_sync_states (business_id, scope, last_server_cursor, bootstrapped) "
        "VALUES ('shop','documents',40,1)",
      );
      await db.customStatement(
        "INSERT INTO local_customers (id,business_id,display_name) "
        "VALUES ('customer','shop','Alex Example')",
      );
    }

    for (final db in [sender, receiver]) {
      await db.customStatement(
        "INSERT INTO local_jobs (id,business_id,access_scope,job_number,title,status,customer_id) "
        "VALUES ('linked-job','shop','full','J-92','Inspection','open','customer')",
      );
    }

    Future<void> seedEstimate(
      BriskersLocalDatabase db,
      String id,
      String number, {
      bool withDetail = true,
      String? jobId,
    }) async {
      await db.customStatement(
        "INSERT INTO local_documents (id,business_id,customer_id,kind,document_number,status,total,row_version,job_id) "
        "VALUES (?,'shop','customer','estimate',?,'draft',145,2,?)",
        [id, number, jobId],
      );
      if (withDetail) {
        await LocalDocumentSqlStore.write(
          db,
          LocalDocumentDetailCache.key(shop, id),
          jsonEncode({
            'id': id,
            'kind': 'estimate',
            'job_id': jobId,
            'customer_id': 'customer',
            'document_number': number,
            'status': 'draft',
            'row_version': 2,
            'lines': [
              {'id': 'line-1', 'name': 'Transmission service'},
            ],
          }),
        );
      }
    }

    Future<void> seedInvoice(
      String id,
      String number,
      String lineKind, {
      bool paid = false,
    }) async {
      await sender.customStatement(
        "INSERT INTO local_documents (id,business_id,customer_id,kind,document_number,status,total,row_version,job_id) "
        "VALUES (?,'shop','customer','invoice',?,?,145,2,'linked-job')",
        [id, number, paid ? 'paid' : 'open'],
      );
      await LocalDocumentSqlStore.write(
        sender,
        LocalDocumentDetailCache.key(shop, id),
        jsonEncode({
          'id': id,
          'kind': 'invoice',
          'customer_id': 'customer',
          'job_id': 'linked-job',
          'document_number': number,
          'status': paid ? 'paid' : 'open',
          'row_version': 2,
          'paid_amount': paid ? 145 : 0,
          'pending_payment': 0,
          'payments': [
            if (paid) {'id': 'pay-1', 'amount': 145},
          ],
          'total_amount': 145,
          'lines': [
            {'id': 'line', 'line_kind': lineKind, 'name': 'Part'},
          ],
        }),
      );
    }

    await seedInvoice('unpaid', '101', 'part');
    await seedInvoice('with-labor', '102', 'labor');
    await seedInvoice('with-receipt', '103', 'part');
    await receiver.customStatement(
      "INSERT INTO local_financial_cache (business_id,cache_key,payload_json) "
      "VALUES ('shop','invoice_receipts_v1',?)",
      [
        jsonEncode([
          {'invoice_id': 'with-receipt'},
        ]),
      ],
    );
    await seedInvoice('closed-invoice', '105', 'part', paid: true);
    final closedAt = DateTime.utc(2026, 11, 28, 12);
    await sender.customStatement(
      "UPDATE local_documents SET status='closed',closed_at=? WHERE id='closed-invoice'",
      [closedAt.millisecondsSinceEpoch ~/ 1000],
    );
    final closedKey = LocalDocumentDetailCache.key(shop, 'closed-invoice');
    final closedDetail =
        jsonDecode((await LocalDocumentSqlStore.read(sender, closedKey))!)
            as Map<String, dynamic>;
    await LocalDocumentSqlStore.write(
      sender,
      closedKey,
      jsonEncode({
        ...closedDetail,
        'status': 'closed',
        'closed_at': closedAt.toIso8601String(),
        'payments': [
          {'id': 'pay-2', 'amount': 145},
        ],
      }),
    );
    await seedInvoice('paid-invoice', '104', 'part', paid: true);
    final posted = <String, dynamic>{
      'invoice_id': 'paid-invoice',
      'server_payment_id': 'pay-1',
      'receipt_id': 'receipt-1',
      'transaction_id': 'income-1',
      'receipt_state': 'posted',
      'amount': 145,
    };
    final income = <String, dynamic>{
      'id': 'income-1',
      'direction': 'income',
      'document_id': 'paid-invoice',
      'invoice_payment_id': 'pay-1',
      'amount': 145,
      'transaction_date': '2026-11-28',
    };
    final closedPosted = {
      ...posted,
      'invoice_id': 'closed-invoice',
      'server_payment_id': 'pay-2',
      'receipt_id': 'receipt-2',
      'transaction_id': 'income-2',
    };
    final closedIncome = {
      ...income,
      'id': 'income-2',
      'document_id': 'closed-invoice',
      'invoice_payment_id': 'pay-2',
    };
    for (final db in [sender, receiver]) {
      final cache = financial.LocalFinancialCache(database: db);
      await cache.saveInvoiceReceipts(shop, [
        if (db == receiver) {'invoice_id': 'with-receipt'},
        posted,
        closedPosted,
      ]);
      await cache.saveTransactions(shop, [income, closedIncome]);
      if (db == sender) {
        await cache.saveServerConfirmedTransactions(shop, [
          income,
          closedIncome,
        ]);
      }
    }
    await seedEstimate(sender, 'eligible', 'E-81');
    await seedEstimate(sender, 'number-conflict', 'E-82');
    await seedEstimate(sender, 'list-only', 'E-83', withDetail: false);
    await seedEstimate(sender, 'grouped', 'E-84');
    await seedEstimate(sender, 'linked', 'E-91', jobId: 'linked-job');
    await seedEstimate(sender, 'orphaned-member', 'E-85');
    await seedEstimate(sender, 'receiver-has-groups', 'E-86');
    await RepairGroupSchema.ensure(sender);
    await sender.customStatement(
      "INSERT INTO repair_groups_v1 VALUES "
      "('shop','grouped','group','Repair','Transmission',2,'[]'),"
      "('shop','grouped','empty','Later','',1,'[]')",
    );
    await sender.customStatement(
      "INSERT INTO repair_group_members_v1 VALUES "
      "('shop','grouped','line-1','group'),"
      "('shop','orphaned-member','line-1','missing')",
    );
    await RepairGroupSchema.ensure(receiver);
    await receiver.customStatement(
      "INSERT INTO repair_groups_v1 VALUES "
      "('shop','receiver-has-groups','local','Receiver work','',1,'[]')",
    );
    await seedEstimate(receiver, 'existing', '00082');
    final bundle =
        jsonDecode(jsonEncode(await LanCustomerVehicleCopy(sender).share(shop)))
            as Map<String, dynamic>;
    final copy = LanCustomerVehicleCopy(receiver);
    Future<
      ({int customers, int vehicles, int jobs, int estimates, int invoices})
    >
    apply() => copy.copyMissing(
      business: shop,
      bundle: bundle,
      approvedIdentities: {
        for (final id in [
          'eligible',
          'number-conflict',
          'list-only',
          'grouped',
          'orphaned-member',
          'receiver-has-groups',
          'linked',
        ])
          identity('estimate', id),
        for (final id in [
          'unpaid',
          'with-labor',
          'with-receipt',
          'paid-invoice',
          'closed-invoice',
        ])
          identity('invoice', id),
      },
    );

    final estimates = bundle['estimates'] as Map<String, dynamic>;
    expect(
      (estimates['records'] as List).map((row) => row['index']['id']),
      isNot(contains('grouped')),
    );
    final invalidBundle =
        jsonDecode(jsonEncode(bundle)) as Map<String, dynamic>;
    final grouped =
        (invalidBundle['estimates']['groupedRecords'] as List).single;
    grouped['repairGroups']['members'][0][1] = 'missing-group';
    await expectLater(
      copy.copyMissing(
        business: shop,
        bundle: invalidBundle,
        approvedIdentities: {
          identity('estimate', 'eligible'),
          identity('estimate', 'grouped'),
        },
      ),
      throwsFormatException,
    );
    expect(
      (await receiver.select(receiver.localDocuments).get()).map(
        (row) => row.id,
      ),
      ['existing'],
    );
    await receiver.customStatement(
      "UPDATE local_jobs SET title='Receiver edit' WHERE id='linked-job'",
    );
    expect(await apply(), (
      customers: 0,
      vehicles: 0,
      jobs: 0,
      estimates: 2,
      invoices: 0,
    ));
    await receiver.customStatement(
      "UPDATE local_jobs SET title='Inspection' WHERE id='linked-job'",
    );
    expect(await apply(), (
      customers: 0,
      vehicles: 0,
      jobs: 0,
      estimates: 1,
      invoices: 2,
    ));
    await financial.LocalFinancialCache(
      database: receiver,
    ).saveServerConfirmedTransactions(shop, [income, closedIncome]);
    expect(await apply(), (
      customers: 0,
      vehicles: 0,
      jobs: 0,
      estimates: 0,
      invoices: 2,
    ));
    final closed = await (receiver.select(
      receiver.localDocuments,
    )..where((row) => row.id.equals('closed-invoice'))).getSingle();
    expect(closed.closedAt?.toUtc(), closedAt);
    final linked = await (receiver.select(
      receiver.localDocuments,
    )..where((row) => row.id.equals('linked'))).getSingle();
    expect(linked.jobId, 'linked-job');
    expect(await apply(), (
      customers: 0,
      vehicles: 0,
      jobs: 0,
      estimates: 0,
      invoices: 0,
    ));
    expect(
      (await receiver.select(receiver.localDocuments).get()).map(
        (row) => row.id,
      ),
      unorderedEquals([
        'eligible',
        'existing',
        'grouped',
        'linked',
        'unpaid',
        'with-labor',
        'paid-invoice',
        'closed-invoice',
      ]),
    );
    final raw = await LocalDocumentSqlStore.read(
      receiver,
      LocalDocumentDetailCache.key(shop, 'eligible'),
    );
    expect(jsonDecode(raw!)['lines'].single['name'], 'Transmission service');
    final detailKey = LocalDocumentDetailCache.key(shop, 'eligible');
    await receiver.customStatement(
      'DELETE FROM local_document_details WHERE cache_key=?', [detailKey],
    );
    // Newer customer inventory does not prevent restoring an exact document
    // already on this device or copying one whose dependencies match.
    await receiver.customStatement(
      "UPDATE local_sync_states SET last_server_cursor=41 WHERE scope='customers_vehicles'",
    );
    final approvedDetails = {identity('estimate', 'eligible')};
    Future<int> fillDetails() async => (await copy.copyMissing(
      business: shop, bundle: bundle, approvedIdentities: approvedDetails,
      individualRecords: true,
    )).estimates;
    await receiver.customStatement(
      "UPDATE local_documents SET total=146 WHERE id='eligible'",
    );
    expect(await fillDetails(), 0);
    expect(await LocalDocumentSqlStore.read(receiver, detailKey), isNull);
    await receiver.customStatement(
      "UPDATE local_documents SET total=145 WHERE id='eligible'",
    );
    expect(await fillDetails(), 1);
    expect(await LocalDocumentSqlStore.read(receiver, detailKey), raw);
    expect(await fillDetails(), 0);
    await receiver.customStatement("DELETE FROM local_documents WHERE id='linked'");
    final linkedKey = LocalDocumentDetailCache.key(shop, 'linked');
    await receiver.customStatement(
      'DELETE FROM local_document_details WHERE cache_key=?', [linkedKey],
    );
    expect((await copy.copyMissing(
      business: shop, bundle: bundle,
      approvedIdentities: {identity('estimate', 'linked')},
      individualRecords: true,
    )).estimates, 1);
    await receiver.customStatement(
      "UPDATE local_sync_states SET bootstrapped=0 WHERE scope='customers_vehicles'",
    );
    final paidKey = LocalDocumentDetailCache.key(shop, 'paid-invoice');
    final paidDetail = await LocalDocumentSqlStore.read(receiver, paidKey);
    await receiver.customStatement(
      'DELETE FROM local_document_details WHERE cache_key=?', [paidKey],
    );
    expect((await copy.copyMissing(
      business: shop, bundle: bundle,
      approvedIdentities: {identity('invoice', 'paid-invoice')},
      individualRecords: true,
    )).invoices, 1);
    expect(await LocalDocumentSqlStore.read(receiver, paidKey), paidDetail);
    expect(await financial.LocalFinancialCache(database: receiver).loadTransactions(
      shop, direction: 'income',
    ), hasLength(2));
    final groups = await receiver
        .customSelect(
          "SELECT id,name,description,position FROM repair_groups_v1 "
          "WHERE business='shop' AND estimate='grouped' ORDER BY position",
        )
        .get();
    expect(groups.map((row) => row.data), [
      {'id': 'empty', 'name': 'Later', 'description': '', 'position': 1},
      {
        'id': 'group',
        'name': 'Repair',
        'description': 'Transmission',
        'position': 2,
      },
    ]);
    final member = await receiver
        .customSelect(
          "SELECT line,group_id FROM repair_group_members_v1 "
          "WHERE business='shop' AND estimate='grouped'",
        )
        .getSingle();
    expect(member.data, {'line': 'line-1', 'group_id': 'group'});
    final sourceInventory = await LanRecordInventory(sender).read(shop);
    await receiver.customStatement(
      "UPDATE repair_groups_v1 SET name='Changed on receiver' "
      "WHERE business='shop' AND estimate='grouped' AND id='group'",
    );
    final differences = LanRecordInventory.compare(
      sourceInventory,
      await LanRecordInventory(receiver).read(shop),
    );
    expect(
      differences.different.map((entry) => entry.identity),
      contains(identity('estimate', 'grouped')),
    );
    expect(await receiver.select(receiver.syncOutbox).get(), isEmpty);
  });

  test(
    'does not recreate missing customers from an older directory',
    () async {
      final sender = BriskersLocalDatabase(NativeDatabase.memory());
      final receiver = BriskersLocalDatabase(NativeDatabase.memory());
      addTearDown(sender.close);
      addTearDown(receiver.close);
      await seedCursor(sender, 40);
      await seedCursor(receiver, 41);
      await sender.customStatement(
        "INSERT INTO local_customers (id,business_id,display_name) "
        "VALUES ('missing','shop','Missing Customer')",
      );
      final bundle = await LanCustomerVehicleCopy(sender).share(shop);
      final copied = await LanCustomerVehicleCopy(receiver).copyMissing(
        business: shop,
        bundle: bundle,
        approvedIdentities: {identity('customer', 'missing')},
        individualRecords: true,
      );
      expect(copied.customers, 0);
      expect(await receiver.select(receiver.localCustomers).get(), isEmpty);
    },
  );
}
