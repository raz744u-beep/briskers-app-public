import 'package:briskers_app/core/vehicle_options.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the 30 model years advance on January 1', () {
    expect(
      vehicleModelYears(DateTime(2026, 12, 31, 23, 59)),
      List.generate(30, (index) => 2027 - index),
    );
    expect(
      vehicleModelYears(DateTime(2027, 1, 1)),
      List.generate(30, (index) => 2028 - index),
    );
  });
}
