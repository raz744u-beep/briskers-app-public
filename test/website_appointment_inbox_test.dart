import 'dart:convert';

import 'package:briskers_app/services/website_appointment_inbox.dart';
import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/services/appointment_sync_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('suggests a customer only when the contact match is unique', () {
    final request = WebsiteAppointmentRequest.fromRow({
      'gmail_message_id': 'test-message',
      'received_at': '2026-12-01T15:00:00Z',
      'request': {'phone': '+1 (504) 555-0100', 'email': 'test@example.com'},
    });
    final byPhone = {'id': 'phone', 'phone': '504-555-0100'};
    final byEmail = {'id': 'email', 'email': 'TEST@example.com'};
    expect(request.matchingCustomerId([byPhone]), 'phone');
    expect(request.matchingCustomerId([byEmail]), 'email');
    expect(request.matchingCustomerId([byPhone, byEmail]), isNull);
  });

  test('a website request queues only one offline appointment', () async {
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final appointments = AppointmentSyncService(database: db);
    const operationId = 'd1085d3d-1327-44ef-9e35-a54a3e43d344';
    final start = DateTime.utc(2026, 12, 1, 15);
    Future<String> book() => appointments.queueCreate(
      'shop',
      customerId: 'customer',
      title: 'Brake check',
      startsAt: start,
      endsAt: start.add(const Duration(hours: 1)),
      websiteBookingOperationId: operationId,
    );
    expect(await book(), 'local-appointment-$operationId');
    await expectLater(book(), throwsStateError);
    expect(await appointments.websiteBookings('shop'), {operationId});
    expect(await appointments.websiteBookings('other-shop'), isEmpty);
    final rows = await db.customSelect('SELECT id FROM sync_outbox').get();
    expect(rows, hasLength(1));
  });

  test('website requests are opt-in and cached per shop and user', () async {
    SharedPreferences.setMockInitialValues({
      'website_appointment_inbox_shop_owner_requests': jsonEncode([
        {
          'gmail_message_id': 'test-message',
          'received_at': '2026-12-01T15:00:00Z',
          'request': {
            'name': 'Sample Driver',
            'vehicleYear': '2020',
            'vehicleMake': 'BMW',
            'vehicleModel': 'X3',
          },
        },
      ]),
    });
    final client = SupabaseClient('https://example.test', 'test-key');
    addTearDown(client.dispose);
    WebsiteAppointmentInbox inbox(String shop, String user) =>
        WebsiteAppointmentInbox(businessId: shop, userId: user, client: client);

    final owner = inbox('shop', 'owner');
    expect(await owner.isEnabled(), isFalse);
    expect(await owner.cachedRequests(), isEmpty);
    expect(await owner.refresh(), isEmpty);
    await owner.setEnabled(true);
    final requests = await owner.cachedRequests();
    expect(requests.single.name, 'Sample Driver');
    expect(requests.single.vehicle, '2020 BMW X3');
    expect(await inbox('other-shop', 'owner').cachedRequests(), isEmpty);
    expect(await inbox('shop', 'another-user').cachedRequests(), isEmpty);
    expect(
      await owner.refresh(),
      isEmpty,
    ); // No authenticated Supabase session.
    final preferences = await SharedPreferences.getInstance();
    const cacheKey = 'website_appointment_inbox_shop_owner_requests';
    final cached = preferences.getString(cacheKey)!;
    await owner.removeRequest('test-message');
    await preferences.setString(cacheKey, cached);
    expect(await inbox('shop', 'owner').cachedRequests(), isEmpty);
    await owner.setEnabled(false);
    await owner.setEnabled(true);
    expect(await owner.cachedRequests(), isEmpty);
  });
}
