import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/features/journey/widgets/ride_departures.dart';

import '../../../support/samples.dart';

/// The departures listed: each vehicle once, unless it really is listed twice
void main() {
  final at = DateTime.utc(2026, 11, 30, 7, 45, 40);

  test('a train the real time gives twice at the stop, a minute apart, the same arrival: once', () {
    final arrival = DateTime.utc(2026, 11, 30, 7, 56);
    final first = ride(at, trainNumber: '135930').copyWith(arrivalAt: arrival);
    final again = ride(at.add(const Duration(seconds: 65)), aimed: at, trainNumber: '135930').copyWith(arrivalAt: arrival);
    final next = ride(at.add(const Duration(minutes: 4)), trainNumber: '135932');

    expect(distinctRides([first, again, next]), [first, next]);
  });

  test('a vehicle listed twice for two stops of the stop area, arriving at other times: both', () {
    final one = ride(at, trainNumber: '135930');
    final other = ride(at, trainNumber: '135930', ride: const Duration(minutes: 11));

    expect(distinctRides([one, other]), [one, other]);
  });

  test('two vehicles without a number, minutes apart: both', () {
    final one = ride(at);
    final other = ride(at.add(const Duration(minutes: 3)));

    expect(distinctRides([one, other]), [one, other]);
  });
}
