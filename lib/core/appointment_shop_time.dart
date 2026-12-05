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
