import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/utils/paris_time.dart';

/// The same whatever the machine's time zone (run with TZ=America/New_York too)
void main() {
  test('an hour ahead of UTC in winter, two in summer, to the second the clocks change', () {
    expect(parisTime(DateTime.utc(2026, 12, 25, 7, 12)), DateTime.utc(2026, 12, 25, 8, 12));
    expect(parisTime(DateTime.utc(2026, 7, 14, 22, 30)), DateTime.utc(2026, 7, 15, 0, 30));

    // 28 March 2027: 1:59:59 then 3:00
    expect(parisTime(DateTime.utc(2027, 3, 28, 0, 59, 59)), DateTime.utc(2027, 3, 28, 1, 59, 59));
    expect(parisTime(DateTime.utc(2027, 3, 28, 1)), DateTime.utc(2027, 3, 28, 3));
    // 31 October 2027: 2:59:59 then 2:00 again
    expect(parisTime(DateTime.utc(2027, 10, 31, 0, 59, 59)), DateTime.utc(2027, 10, 31, 2, 59, 59));
    expect(parisTime(DateTime.utc(2027, 10, 31, 1)), DateTime.utc(2027, 10, 31, 2));
    // The rest of those two months
    expect(parisTime(DateTime.utc(2027, 3, 1)).hour, 1);
    expect(parisTime(DateTime.utc(2027, 3, 31, 12)).hour, 14);
    expect(parisTime(DateTime.utc(2027, 10, 1)).hour, 2);
    expect(parisTime(DateTime.utc(2027, 10, 31, 12)).hour, 13);
  });

  test('the last Sunday of March and October, years ahead', () {
    // The day of March, then of October
    const changes = {
      2025: (30, 26), 2026: (29, 25), 2028: (26, 29), 2030: (31, 27), 2032: (28, 31), 2035: (25, 28), 2040: (25, 28), 2041: (31, 27), //
    };
    for (final MapEntry(key: year, value: (march, october)) in changes.entries) {
      for (final (month, day, before, after) in [(3, march, 1, 3), (10, october, 2, 2)]) {
        final change = DateTime.utc(year, month, day, 1);
        expect(change.weekday, DateTime.sunday);
        expect(parisTime(change.subtract(const Duration(minutes: 1))), DateTime.utc(year, month, day, before, 59));
        expect(parisTime(change), DateTime.utc(year, month, day, after));
      }
    }
  });

  test("the instant whatever the device's zone it is given in", () {
    final instant = DateTime.utc(2027, 3, 28, 6, 12);
    expect(parisTime(instant.toLocal()), DateTime.utc(2027, 3, 28, 8, 12));
  });

  test('the service day: the day before until 3:00 in Paris, the nights the clocks change too', () {
    expect(serviceDayAt(DateTime.utc(2026, 12, 25, 1, 59)), DateTime.utc(2026, 12, 24));
    expect(serviceDayAt(DateTime.utc(2026, 12, 25, 2)), DateTime.utc(2026, 12, 25));
    expect(nextServiceDayAfter(DateTime.utc(2026, 12, 25, 1, 59)), DateTime.utc(2026, 12, 25, 2));
    expect(nextServiceDayAfter(DateTime.utc(2026, 12, 25, 2)), DateTime.utc(2026, 12, 26, 2));

    // 3:00 is the minute after 1:59 in March, an hour more in October
    expect(serviceDayAt(DateTime.utc(2027, 3, 28, 0, 59)), DateTime.utc(2027, 3, 27));
    expect(nextServiceDayAfter(DateTime.utc(2027, 3, 28, 0, 59)), DateTime.utc(2027, 3, 28, 1));
    expect(serviceDayAt(DateTime.utc(2027, 3, 28, 1)), DateTime.utc(2027, 3, 28));
    expect(serviceDayAt(DateTime.utc(2027, 10, 31, 1, 59)), DateTime.utc(2027, 10, 30));
    expect(nextServiceDayAfter(DateTime.utc(2027, 10, 31, 0, 30)), DateTime.utc(2027, 10, 31, 2));
  });

  test('back from a time chosen to its instant, through a whole year', () {
    expect(parisInstant(2026, 12, 25, 8), DateTime.utc(2026, 12, 25, 7));
    expect(parisInstant(2027, 7, 14, 0, 30), DateTime.utc(2027, 7, 13, 22, 30));
    // The hour shown twice: the first one; the one skipped: an hour later
    expect(parisInstant(2027, 10, 31, 2, 30), DateTime.utc(2027, 10, 31, 0, 30));
    expect(parisInstant(2027, 10, 31, 3), DateTime.utc(2027, 10, 31, 2));
    expect(parisInstant(2027, 3, 28, 1, 59), DateTime.utc(2027, 3, 28, 0, 59));
    expect(parisInstant(2027, 3, 28, 2, 30), DateTime.utc(2027, 3, 28, 1, 30));
    expect(parisInstant(2027, 3, 28, 3), DateTime.utc(2027, 3, 28, 1));

    for (var instant = DateTime.utc(2027); instant.year == 2027; instant = instant.add(const Duration(hours: 1))) {
      final clock = parisTime(instant);
      final again = instant == DateTime.utc(2027, 10, 31, 1);
      expect(parisInstant(clock.year, clock.month, clock.day, clock.hour), again ? instant.subtract(const Duration(hours: 1)) : instant);
    }
  });
}
