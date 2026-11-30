import 'dart:convert';

import 'package:briskers_app/services/website_appointment_inbox.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
    await owner.setEnabled(false);
    await owner.setEnabled(true);
    expect(await owner.cachedRequests(), isEmpty);
  });
}
