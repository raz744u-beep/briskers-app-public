import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/supabase_config.dart';

class WebsiteAppointmentInbox {
  WebsiteAppointmentInbox({
    required this.businessId,
    required this.userId,
    SupabaseClient? client,
  }) : _client = client ?? supabase;

  final String businessId;
  final String userId;
  final SupabaseClient _client;

  String get _preferenceKey =>
      'website_appointment_inbox_${businessId}_$userId';
  String get _cacheKey => '${_preferenceKey}_requests';
  String get _removedKey => '${_preferenceKey}_removed';

  Future<void> removeRequest(String id) async {
    final preferences = await SharedPreferences.getInstance();
    final removed = preferences.getStringList(_removedKey)?.toSet() ?? <String>{};
    if (!await preferences.setStringList(_removedKey, [...removed, id])) {
      throw StateError('Could not remove the website request.');
    }
    _refreshes.add((_cacheKey, await cachedRequests()));
  }


  static final _refreshes = StreamController<
      (String, List<WebsiteAppointmentRequest>)>.broadcast();

  Stream<List<WebsiteAppointmentRequest>> get updates => _refreshes.stream
      .where((refresh) => refresh.$1 == _cacheKey)
      .map((refresh) => refresh.$2);

  Future<bool> isEnabled() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getBool(_preferenceKey) ?? false;
  }

  Future<void> setEnabled(bool enabled) async {
    final preferences = await SharedPreferences.getInstance();
    if (!await preferences.setBool(_preferenceKey, enabled)) {
      throw StateError('Could not save the website request setting.');
    }
    if (!enabled) await preferences.remove(_cacheKey);
  }

  Future<List<WebsiteAppointmentRequest>> cachedRequests() async {
    if (!await isEnabled()) return [];
    final preferences = await SharedPreferences.getInstance();
    final cached = preferences.getString(_cacheKey);
    if (cached == null) return [];
    try {
      return _requests(jsonDecode(cached) as List<dynamic>, preferences);
    } on FormatException {
      return [];
    } on TypeError {
      return [];
    }
  }

  Future<List<WebsiteAppointmentRequest>> refresh() async {
    if (!await isEnabled() || _client.auth.currentUser?.id != userId) {
      return [];
    }

    // Only this opt-in inbox read bypasses the regular shop sync mode.
    final rows = await websiteAppointmentRequest(
      WebsiteAppointmentRequestType.inbox,
      () => _client
          .from('briskers_website_appointment_requests')
          .select('gmail_message_id, booking_operation_id, received_at, request')
          .eq('business_id', businessId)
          .order('received_at', ascending: false)
          .order('gmail_message_id', ascending: false)
          .limit(100)
          .timeout(const Duration(seconds: 15)),
    );

    if (_client.auth.currentUser?.id != userId || !await isEnabled()) {
      return [];
    }
    final preferences = await SharedPreferences.getInstance();
    final requests = _requests(rows, preferences);
    await preferences.setString(_cacheKey, jsonEncode(rows));
    _refreshes.add((_cacheKey, requests));
    return requests;
  }

  List<WebsiteAppointmentRequest> _requests(List<dynamic> rows, SharedPreferences preferences) {
    final removed = preferences.getStringList(_removedKey)?.toSet() ?? <String>{};
    return rows
        .map(
          (row) =>
              WebsiteAppointmentRequest.fromRow(row as Map<String, dynamic>),
        )
        .where((request) => !removed.contains(request.id))
        .toList(growable: false);
  }
}

class WebsiteAppointmentRequest {
  WebsiteAppointmentRequest.fromRow(Map<String, dynamic> row)
    : id = row['gmail_message_id'] as String,
      bookingOperationId = row['booking_operation_id'] as String?,
      receivedAt = DateTime.parse(row['received_at'] as String),
      _fields = row['request'] as Map<String, dynamic>;

  final String id;
  final String? bookingOperationId;
  final DateTime receivedAt;
  final Map<String, dynamic> _fields;

  String get name => _text('name');
  String get requestedDate => _text('requestedDate');
  String get requestedTime => _text('requestedTime');
  String get phone {
    final raw = _text('phone');
    var digits = raw.replaceAll(RegExp(r'\D'), '');
    if (digits.length == 11 && digits.startsWith('1')) digits = digits.substring(1);
    if (digits.length != 10) return raw;
    return '${digits.substring(0, 3)}-${digits.substring(3, 6)}-${digits.substring(6)}';
  }
  String get email => _text('email');
  String get serviceNeeded => _text('serviceNeeded');
  String get vehicleYear => _text('vehicleYear');
  String get vehicleMake => _text('vehicleMake');
  String get vehicleModel => _text('vehicleModel');

  bool get isEstimate => _text('requestType') == 'estimate';

  String? matchingCustomerId(List<Map<String, dynamic>> customers) {
    final matches = matchingCustomers(customers);
    return matches.length == 1 ? matches.single['id']?.toString() : null;
  }

  List<Map<String, dynamic>> matchingCustomers(List<Map<String, dynamic>> customers) {
    String phoneDigits(String value) {
      final digits = value.replaceAll(RegExp(r'[^0-9]'), '');
      return digits.length == 11 && digits.startsWith('1')
          ? digits.substring(1)
          : digits;
    }

    final number = phoneDigits(phone);
    final address = email.toLowerCase();
    final matches = customers.where((customer) {
      final samePhone =
          number.length >= 10 &&
          phoneDigits(customer['phone']?.toString() ?? '') == number;
      final sameEmail =
          address.isNotEmpty &&
          customer['email']?.toString().trim().toLowerCase() == address;
      return samePhone || sameEmail;
    });
    return matches.toList(growable: false);
  }

  String get preference => [
    _text('requestedDate'),
    _text('requestedTime'),
  ].where((item) => item.isNotEmpty).join(' · ');

  String get vehicle {
    final makeAndModel = [
      _text('vehicleMake'),
      _text('vehicleModel'),
    ].where((item) => item.isNotEmpty).join(' ');
    return [
      _text('vehicleYear'),
      makeAndModel.isEmpty ? _text('vehicle') : makeAndModel,
    ].where((item) => item.isNotEmpty).join(' ');
  }

  bool get needsReview =>
      (_fields['reviewIssues'] as List<dynamic>?)?.isNotEmpty ?? false;

  String _text(String key) => (_fields[key] as String?)?.trim() ?? '';
}
