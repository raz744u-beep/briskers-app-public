import 'dart:async';

import 'package:http/http.dart' as http;

import 'connection_mode.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const supabaseUrl = 'https://coensavcnuwuqaeszohb.supabase.co';
const supabasePublishableKey = 'sb_publishable_tY4v9OoY0nkbeFl-5cnGbA_FoWzD9aP';

SupabaseClient get supabase => Supabase.instance.client;

SupabaseClient get networkSupabase {
  BriskersConnectionModeController.instance.ensureNetworkAllowed();
  return Supabase.instance.client;
}

final _explicitRead = Object();
const _financialHistoryRpcs = {
  'briskers_list_transactions_recurring_v1',
  'briskers_list_documents_v4',
};

/// This scope permits only the read the Owner explicitly initiated.
Future<T> explicitSupabaseRead<T>(String rpc, Future<T> Function() read) {
  if (!const {
    'briskers_recurring_recovery_v1',
    'briskers_read_recurring_expense_occurrence',
    'briskers_owner_recovery_lookup_v1',
    ..._financialHistoryRpcs,
  }.contains(rpc)) {
    throw ArgumentError('This read requires an online connection.');
  }
  return runZoned(read, zoneValues: {_explicitRead: rpc});
}

enum WebsiteAppointmentRequestType {
  inbox('GET', '/rest/v1/briskers_website_appointment_requests'),
  registerDevice('POST', '/rest/v1/briskers_website_appointment_alert_devices'),
  removeDevice('DELETE', '/rest/v1/briskers_website_appointment_alert_devices');

  const WebsiteAppointmentRequestType(this.method, this.path);
  final String method;
  final String path;
}

final _websiteAppointmentRequest = Object();

/// Preserve Force Offline for shop sync while allowing the opted-in inbox
/// and the phone's own push registration to use their dedicated endpoints.
Future<T> websiteAppointmentRequest<T>(
  WebsiteAppointmentRequestType request,
  Future<T> Function() send,
) => runZoned(send, zoneValues: {_websiteAppointmentRequest: request});

class BriskersSupabaseHttpClient extends http.BaseClient {
  BriskersSupabaseHttpClient(this._client, {this.readPersistedMode = false});
  final http.Client _client;
  final bool readPersistedMode;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final mode = BriskersConnectionModeController.instance;
    if (readPersistedMode
        ? await mode.offlineForBackgroundRequest()
        : mode.forceOffline) {
      final rpc = Zone.current[_explicitRead];
      final website = Zone.current[_websiteAppointmentRequest];
      final isWebsiteRequest = website is WebsiteAppointmentRequestType &&
          request.method == website.method && request.url.path == website.path;
      // The SDK renews an expired access token before sending the RPC.
      // This one grant does not allow sign-in, other RPCs, or outbox writes.
      final sessionRefresh = (_financialHistoryRpcs.contains(rpc) ||
              website is WebsiteAppointmentRequestType) &&
          request.method == 'POST' &&
          request.url.path == '/auth/v1/token' &&
          request.url.query == 'grant_type=refresh_token';
      final requestedRead = rpc is String && request.method == 'POST' &&
          request.url.path == '/rest/v1/rpc/$rpc';
      if (readPersistedMode ||
          request.url.scheme != 'https' ||
          request.url.origin != supabaseUrl ||
          (!requestedRead && !sessionRefresh && !isWebsiteRequest)) {
        throw http.ClientException(
          'Supabase access is paused in Force Offline.',
        );
      }
    }
    return _client.send(request);
  }

  @override
  void close() => _client.close();
}
