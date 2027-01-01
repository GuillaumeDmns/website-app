import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/paris_time.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/l10n/l10n.dart';

void main() {
  final now = parisInstant(2026, 10, 10, 8, 0);

  // Loaded by the Material localizations in the app
  setUpAll(() => initializeDateFormatting());

  Departure at(Duration fromNow, {bool? atStop, DepartureStatus? status}) =>
      Departure(time: now.add(fromNow), realtime: true, atStop: atStop, status: status);

  group('in French', () {
    setUp(() => useLocale(const Locale('fr')));

    test('labels departures', () {
      // At the stop: on a platform for a metro, a train, a tram, at the curb for a bus (or a line unknown)
      expect(departureLabel(at(const Duration(seconds: 20)), now, mode: TransportMode.metro), 'À quai');
      expect(departureLabel(at(const Duration(minutes: 5), atStop: true), now, mode: TransportMode.tram), 'À quai');
      expect(departureLabel(at(const Duration(seconds: 20)), now, mode: TransportMode.bus), "À l'arrêt");
      expect(departureLabel(at(const Duration(seconds: 20)), now), "À l'arrêt");
      // One scale: À quai, then En approche within the minute, then the minutes
      expect(departureLabel(at(const Duration(seconds: 45)), now), 'En approche');
      expect(departureLabel(at(const Duration(seconds: 65)), now), '1\u00a0min');
      expect(inSentence('À quai'), 'à quai');
      expect(inSentence("À l'arrêt"), "à l'arrêt");
      expect(inSentence('En approche'), 'en approche');
      expect(inSentence('3\u00a0min'), '3\u00a0min');
      expect(inSentence('09:15'), '09:15');
      expect(departureLabel(at(const Duration(minutes: 3, seconds: 50)), now), '3\u00a0min');
      expect(departureLabel(at(const Duration(minutes: 75)), now), '09:15');
      expect(departureLabel(at(const Duration(minutes: 3), status: DepartureStatus.cancelled), now), 'Supprimé');
    });

    test('says how far a place is in minutes on foot, in km beyond 2 km (audit H6)', () {
      expect(walkingDistance(99), currentL10n.minutesOnFoot(2));
      expect(walkingDistance(400), currentL10n.minutesOnFoot(5));
      expect(walkingDistance(2000), currentL10n.minutesOnFoot(25));
      expect(walkingDistance(2400), formatDistance(2400));
    });

    test('formats distances, durations and fares', () {
      expect(formatDistance(250), '250\u00a0m');
      expect(formatDistance(1234), '1,2\u00a0km');
      expect(formatDuration(12 * 60 + 20), '12 min');
      expect(formatDuration(65 * 60), '1 h 05');
      expect(formatFare(255), '2,55 €');
    });

    test('names days', () {
      expect(formatDay(parisInstant(2026, 10, 10, 23), now), "aujourd'hui");
      expect(formatDay(parisInstant(2026, 10, 11, 1), now), 'demain');
      expect(formatDay(parisInstant(2026, 10, 13, 9), now), 'mar. 13 oct.');
    });
  });

  group('in English', () {
    setUp(() => useLocale(const Locale('en')));

    test('formats numbers the English way', () {
      expect(formatDistance(1234), '1.2\u00a0km');
      expect(formatFare(255), '€2.55');
      expect(departureLabel(at(const Duration(minutes: 3)), now), '3\u00a0min');
      expect(formatDay(DateTime(2026, 10, 13, 9), now), 'Tue, Oct 13');
    });
  });

  test('the days the clocks change: days of the calendar and hours of the clock, never 24 h apart', () {
    useLocale(const Locale('fr'));
    // 23 h, then 25 h
    for (final day in [DateTime.utc(2027, 3, 28), DateTime.utc(2027, 10, 31)]) {
      final next = parisInstant(day.year, day.month, day.day + 1);
      expect(formatDay(next, parisInstant(day.year, day.month, day.day, 0, 30)), 'demain');
      expect(formatDay(day, next.subtract(const Duration(minutes: 30))), "aujourd'hui");
      for (final hour in [0, 1, 3, 8, 23]) {
        expect(serviceHour(parisInstant(day.year, day.month, day.day, hour, 12), day), hour);
      }
      // After midnight, the hours of the service day go on
      expect(serviceHour(parisInstant(day.year, day.month, day.day + 1, 0, 41), day), 24);
      expect(serviceHour(next.add(const Duration(hours: 1, minutes: 5)), day), 25);
    }
  });

  test('shows the clock times and the days of Paris, wherever the device is', () {
    useLocale(const Locale('fr'));
    expect(formatClock(DateTime.utc(2026, 10, 10, 6, 5)), '08:05');
    expect(formatClock(DateTime.utc(2026, 10, 10, 21, 59).toLocal()), '23:59');
    expect(formatClock(DateTime.utc(2026, 12, 25, 7, 12)), '08:12');
    // Half past midnight in Paris: tomorrow already, whatever the day in London or New York
    expect(formatDay(DateTime.utc(2026, 7, 14, 22, 30), DateTime.utc(2026, 7, 14, 12)), 'demain');
    expect(formatShortDate(DateTime.utc(2026, 7, 14, 22, 30)), '15 juil. 2026');
  });
}
