import 'dart:convert';

import 'package:briskers_app/services/website_appointment_inbox.dart';
import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/services/appointment_sync_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/appointments/website_appointment_inbox_screen.dart';
import 'package:briskers_app/screens/payroll/approved_tasks_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _UnusedSupabaseClient extends Fake implements SupabaseClient {}

class _TestInbox extends WebsiteAppointmentInbox {
  _TestInbox(this.requests)
    : super(businessId: 'shop', userId: 'owner', client: _UnusedSupabaseClient());

  final List<WebsiteAppointmentRequest> requests;

  @override
  Future<bool> isEnabled() async => true;

  @override
  Future<List<WebsiteAppointmentRequest>> cachedRequests() async =>
      List.of(requests);

  @override
  Future<List<WebsiteAppointmentRequest>> refresh() => cachedRequests();

  @override
  Future<void> removeRequest(String id) async {
    requests.removeWhere((request) => request.id == id);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'removing a request opened from the banner leaves the others visible',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      final navigationInset = FakeViewPadding(
        bottom: 48 * tester.view.devicePixelRatio,
      );
      tester.view.viewPadding = navigationInset;
      tester.view.padding = navigationInset;
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      final db = BriskersLocalDatabase(NativeDatabase.memory());
      debugUseLocalDatabase(db);
      try {
        await tester.runAsync(() async {
          await AppointmentSyncService(database: db).websiteBookings('shop');
        });

        WebsiteAppointmentRequest request(String id, String name) =>
            WebsiteAppointmentRequest.fromRow({
              'gmail_message_id': id,
              'booking_operation_id': id,
              'received_at': '2026-12-01T15:00:00Z',
              'request': {
                'name': name,
                'vehicleYear': '2021',
                'vehicleMake': 'BMW',
                'vehicleModel': 'X5',
                'phone': '5045550100',
                'email': 'customer@example.com',
                'requestedDate': '2026-12-07',
                'requestedTime': '08:30',
                'serviceNeeded': List.filled(
                  6,
                  'Check the coolant leak and inspect the cooling system.',
                ).join(' '),
              },
            });
        final inbox = _TestInbox([
          request('other', 'Remaining customer'),
          request('focused', 'Banner customer'),
        ]);
        var removals = 0;
        await tester.runAsync(() async {
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: WebsiteAppointmentInboxScreen(
                inbox: inbox,
                requestId: 'focused',
                onBooked: () async {},
                onRemoved: () => removals++,
              ),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 150));
        });
        await tester.pumpAndSettle();
        expect(find.byType(ApprovedTasksHeader), findsOneWidget);
        expect(find.text('Banner customer'), findsOneWidget);
        final book = find.widgetWithText(FilledButton, 'Book appointment').first;
        await tester.ensureVisible(book);
        await tester.pumpAndSettle();
        expect(tester.getBottomLeft(book).dy, lessThanOrEqualTo(740));
        expect(book.hitTestable(), findsOneWidget);
        expect(find.text('Remaining customer'), findsOneWidget);
        await tester.ensureVisible(find.text('Remove request').first);
        await tester.tap(find.text('Remove request').first);
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Remove request'),
          ),
        );
        await tester.pumpAndSettle();
        expect(removals, 1);
        expect(find.text('Banner customer'), findsNothing);
        expect(find.text('Remaining customer'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        debugUseLocalDatabase(null);
        await tester.runAsync(() => db.close().timeout(const Duration(seconds: 5)));
        await tester.binding.setSurfaceSize(null);
      }
    },
  );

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
