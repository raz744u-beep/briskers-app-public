import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

final appointmentShopZone = (() {
  tzdata.initializeTimeZones();
  return tz.getLocation('America/Chicago');
})();

DateTime appointmentShopTime(DateTime instant) =>
    tz.TZDateTime.from(instant, appointmentShopZone);

DateTime appointmentShopDayStart(DateTime day) =>
    tz.TZDateTime(appointmentShopZone, day.year, day.month, day.day);

/// UTC bounds of the shop's calendar date. Construct each midnight
/// separately because Central Time days can be 23 or 25 hours long.
(DateTime, DateTime) appointmentShopDayRange(DateTime day) {
  final nextDay = DateTime.utc(day.year, day.month, day.day + 1);
  return (
    appointmentShopDayStart(day).toUtc(),
    appointmentShopDayStart(nextDay).toUtc(),
  );
}
