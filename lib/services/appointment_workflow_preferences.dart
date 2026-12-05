import 'package:shared_preferences/shared_preferences.dart';

class AppointmentWorkflowPreferences {
  const AppointmentWorkflowPreferences(this.businessId);

  final String businessId;

  String get _key => 'briskers_open_schedule_after_booking_$businessId';

  Future<bool> openScheduleAfterBooking() async =>
      (await SharedPreferences.getInstance()).getBool(_key) ?? false;

  Future<bool> setOpenScheduleAfterBooking(bool enabled) async =>
      (await SharedPreferences.getInstance()).setBool(_key, enabled);
}
