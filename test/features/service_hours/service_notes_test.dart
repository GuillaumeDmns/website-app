import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/features/service_hours/service_hours.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/samples.dart';

/// What a stop's departures say of their line's service (the audit's S2)
void main() {
  setUp(() => useLocale(const Locale('fr')));
  final now = DateTime.utc(2026, 12, 8, 21, 30);
  DateTime inMinutes(int minutes) => now.add(Duration(minutes: minutes));
  ServiceDirection direction(String name, {required int first, required int last}) =>
      ServiceDirection(name: name, first: inMinutes(first), last: inMinutes(last));
  LineServiceHours hours(List<ServiceDirection> directions) => LineServiceHours(line: bus38, date: DateTime(2026, 12, 8), directions: directions);

  test("a row's direction by its destination among the direction's names, its only one otherwise", () {
    final both = hours([direction('Gare de Lyon / Bastille', first: -600, last: 60), direction('Porte d\'Orléans', first: -600, last: 90)]);
    expect(directionTowards(both, 'Bastille')?.name, 'Gare de Lyon / Bastille');
    expect(directionTowards(both, 'Nation'), isNull);
    expect(directionTowards(hours([direction('Gare de Lyon', first: -600, last: 60)]), 'Nation')?.name, 'Gare de Lyon');
  });

  test('its last departure among those listed, by its planned minute', () {
    final towards = direction('Gare de Lyon', first: -600, last: 25);
    // Planned at the last departure's minute, whatever the real time says
    final last = departure(inMinutes(27), aimed: inMinutes(25));
    expect(lastDepartureOf([departure(inMinutes(5)), last], towards), last);
    expect(lastDepartureOf([departure(inMinutes(5)), departure(inMinutes(12))], towards), isNull);
    expect(lastDepartureOf([last], null), isNull);
    expect(lastDepartureOf([last.copyWith(status: DepartureStatus.cancelled)], towards), isNull);
    expect(isLastDeparture(last, towards), isTrue);
  });

  test("a row whose destination names no direction: its last by the last of any direction (Bécon's Versailles)", () {
    final line = hours([
      direction('Gare Saint-Lazare', first: -1200, last: -60),
      direction('Saint-Nom-la-Bretèche - Forêt de Marly / Nanterre Université', first: -1200, last: 11),
    ]);
    final versailles = departure(inMinutes(11));
    expect(lastDepartureOfLine(line, [versailles], 'Versailles Rive Droite'), versailles);
    expect(lastDepartureOfLine(line, [departure(inMinutes(5))], 'Versailles Rive Droite'), isNull);
  });

  test('a line without departure soon: its first one, its service over and when it resumes, or nothing soon', () {
    // A night bus at 21:30
    expect(lineServiceNote(hours([direction('Châtelet', first: 75, last: 400)]), now), currentL10n.firstDepartureAt(formatClock(inMinutes(75))));
    // A day bus over: the next service day's first departure
    final over = hours([direction('Piscine', first: -900, last: -20)]);
    final tomorrow = hours([direction('Piscine', first: 520, last: 1400)]);
    expect(lineServiceNote(over, now, next: tomorrow), currentL10n.serviceEndedResumes(formatClock(inMinutes(520))));
    expect(lineServiceNote(over, now), currentL10n.serviceEnded);
    // Running, but nothing in the next two hours
    expect(lineServiceNote(hours([direction('Piscine', first: -900, last: 300)]), now), currentL10n.noDepartureTwoHours);
    // One direction over, the other one still running: not over
    expect(
      lineServiceNote(hours([direction('A', first: -900, last: -20), direction('B', first: -900, last: 300)]), now),
      currentL10n.noDepartureTwoHours,
    );
    expect(lineServiceNote(null, now), isNull);
  });
}
