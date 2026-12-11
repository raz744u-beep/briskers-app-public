import 'dart:async';
import 'dart:math';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/supabase_config.dart';

class WebsiteAppointmentAlerts {
  WebsiteAppointmentAlerts(this.businessId, this.userId);

  final String businessId;
  final String userId;
  static Future<bool>? _initialization;
  static String? _startupFailureCode;
  static String? get startupFailureCode => _startupFailureCode;
  static const _table = 'briskers_website_appointment_alert_devices';
  static const _appId = String.fromEnvironment('BRISKERS_FIREBASE_APP_ID');
  static const _apiKey = String.fromEnvironment('BRISKERS_FIREBASE_API_KEY');
  static const _senderId = String.fromEnvironment('BRISKERS_FIREBASE_SENDER_ID');
  static const _projectId = String.fromEnvironment('BRISKERS_FIREBASE_PROJECT_ID');
  static const hasBundledConfiguration = _appId != '' &&
      _apiKey != '' && _senderId != '' && _projectId != '';
  String get _key => 'website_appointment_alert_device_${businessId}_$userId';

  static bool get supportedPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<bool> available() async {
    if (!supportedPlatform) return false;
    final initialization = _initialization ??= _initialize();
    final ready = await initialization;
    if (!ready && identical(_initialization, initialization)) {
      _initialization = null;
    }
    return ready;
  }

  static Future<bool> _initialize() async {
    _startupFailureCode = null;
    try {
      await Firebase.initializeApp(
        options: hasBundledConfiguration
            ? const FirebaseOptions(
                apiKey: _apiKey,
                appId: _appId,
                messagingSenderId: _senderId,
                projectId: _projectId,
              )
            : null,
      ).timeout(const Duration(seconds: 15));
      if (hasBundledConfiguration) {
        debugPrint('Briskers website alert client initialized');
      }
      return true;
    } on FirebaseException catch (error) {
      _startupFailureCode = switch (error.code) {
        'no-app' => 'Firebase: no-app',
        'duplicate-app' => 'Firebase: duplicate-app',
        'channel-error' => 'Firebase: channel-error',
        _ => 'Firebase: initialization-failed',
      };
    } catch (error) {
      _startupFailureCode = error is TimeoutException
          ? 'Firebase: timeout'
          : 'Firebase: initialization-failed';
    }
    debugPrint('Website appointment alert startup failed: $_startupFailureCode');
    return false;
  }

  bool matches(RemoteMessage message) =>
      message.data['route'] == 'website_appointments' &&
      message.data['business_id'] == businessId;

  Future<bool> isEnabled() async =>
      (await SharedPreferences.getInstance()).containsKey(_key);

  static const _estimateBadgeId = -2147475500;
  static const _estimateBadgeChannel = 'briskers_website_estimates';
  int? _lastEstimateBadgeCount;

  Future<void> updateEstimateBadge(int count) async {
    if (!supportedPlatform || count == _lastEstimateBadgeCount) return;
    final plugin = FlutterLocalNotificationsPlugin();
    if (count == 0) {
      await plugin.cancel(id: _estimateBadgeId);
    } else {
      final android = plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      if (android == null ||
          await android.areNotificationsEnabled() != true) {
        return;
      }
      await android.createNotificationChannel(const AndroidNotificationChannel(
        _estimateBadgeChannel,
        'Website estimate requests',
        description: 'Pending estimate requests from the Briskers website',
        importance: Importance.low,
        playSound: false,
        enableVibration: false,
        showBadge: true,
      ));
      await plugin.show(
        id: _estimateBadgeId,
        title: 'Briskers website estimates',
        body: count == 1 ? '1 pending estimate request' : '$count pending estimate requests',
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _estimateBadgeChannel,
            'Website estimate requests',
            icon: 'ic_task_reminder',
            importance: Importance.low,
            priority: Priority.low,
            playSound: false,
            enableVibration: false,
            channelShowBadge: true,
            onlyAlertOnce: true,
            number: count,
          ),
        ),
      );
    }
    _lastEstimateBadgeCount = count;
  }

  Future<void> _register(String deviceId, String token) async {
    if (supabase.auth.currentUser?.id != userId) {
      throw StateError('The signed-in account changed.');
    }
    await websiteAppointmentRequest(
      WebsiteAppointmentRequestType.registerDevice,
      () => supabase.from(_table).upsert({
        'device_id': deviceId,
        'business_id': businessId,
        'user_id': userId,
        'registration_token': token,
      }).timeout(const Duration(seconds: 10)),
    );
  }

  Future<bool> enable() async {
    if (!await available() || supabase.auth.currentUser?.id != userId) {
      return false;
    }
    final messaging = FirebaseMessaging.instance;
    final permission = await messaging.requestPermission();
    if (permission.authorizationStatus != AuthorizationStatus.authorized) {
      return false;
    }
    final token = await messaging.getToken().timeout(
      const Duration(seconds: 15),
    );
    if (token == null) return false;
    final preferences = await SharedPreferences.getInstance();
    final deviceId = preferences.getString(_key) ?? _newDeviceId();
    await _register(deviceId, token);
    await preferences.setString(_key, deviceId);
    return true;
  }

  Future<void> refreshRegistration([String? token]) async {
    final id = (await SharedPreferences.getInstance()).getString(_key);
    if (id == null || !await available()) return;
    final current =
        token ??
        await FirebaseMessaging.instance.getToken().timeout(
          const Duration(seconds: 15),
        );
    if (current != null) await _register(id, current);
  }

  Future<void> disable() async {
    final preferences = await SharedPreferences.getInstance();
    final device = preferences.getString(_key);
    if (device == null) return;
    await websiteAppointmentRequest(
      WebsiteAppointmentRequestType.removeDevice,
      () => supabase
          .from(_table)
          .delete()
          .eq('device_id', device)
          .eq('user_id', userId)
          .timeout(const Duration(seconds: 10)),
    );
    await preferences.remove(_key);
    try {
      await updateEstimateBadge(0);
    } catch (_) {
      // Disabling alerts succeeds independently of launcher support.
    }
  }

  static String _newDeviceId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
        '${hex.substring(16, 20)}-${hex.substring(20)}';
  }
}
