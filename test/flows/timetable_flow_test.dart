import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/location/location_providers.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/paris_time.dart';
import 'package:website_app/core/widgets/day_chips.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/core/widgets/ui.dart';
import 'package:website_app/features/home/map_stops.dart';
import 'package:website_app/features/stops/timetable_screen.dart';
import 'package:website_app/features/stops/widgets/stop_line_chips.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/fake_backend.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// A stop's timetable (the audit's S4): "Fiche horaire" on the stop's page, its line, day and direction kept in sight over
/// the hours, the journey's day chooser, the stop's own marker on the map
void main() {
  String location(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerLocationProvider);

  FakeBackend backend() {
    final backend = standardBackend();
    backend.on('GET', '/api/v2/stops/IDFM:70001/timetable', (request) {
      final day = todayAt(0);
      return FakeResponse(Timetable(stop: chatelet, line: rerA, date: day, directions: [
        TimetableDirection(name: 'Fontenay-sous-Bois', departures: [
          for (var minutes = 5 * 60 + 30; minutes < 25 * 60; minutes += 10)
            TimetableEntry(time: day.add(Duration(minutes: minutes)).toUtc(), destination: 'Fontenay-sous-Bois'),
        ]),
        TimetableDirection(name: 'Saint-Germain-en-Laye', departures: [
          for (var minutes = 5 * 60 + 35; minutes < 25 * 60; minutes += 10)
            TimetableEntry(time: day.add(Duration(minutes: minutes)).toUtc(), destination: 'Saint-Germain-en-Laye'),
        ]),
      ]).toJson());
    });
    return backend;
  }

  testWidgets("the stop's chosen line's timetable, its line, day and direction in sight over its hours", (tester) async {
    final fake = backend();
    await pumpApp(tester, fake);
    await tapOn(tester, find.text('Châtelet'));
    // "Fiche horaire" (not "Horaires", next to "Service aujourd'hui"), of the line its chip keeps
    await tapOn(
      tester,
      find.descendant(
        of: find.byType(StopLineChips),
        matching: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line.id == rerA.id),
      ),
    );
    expect(find.text(currentL10n.serviceHoursTitle), findsOneWidget);
    await tapOn(tester, find.widgetWithText(RoundAction, currentL10n.timetableShort));
    expect(find.byType(TimetableScreen), findsOneWidget);
    expect(location(tester), Routes.timetable(chatelet.id, lineId: rerA.id));

    // Its stop's marker with its lines on the map, as on the stop's page
    expect(find.byType(StopMarker), findsWidgets);
    expect(find.byIcon(Icons.directions_transit), findsNothing);

    // Down the hours, the header still there: its lines, the journey's day chooser, its directions
    await tester.drag(find.descendant(of: find.byType(TimetableScreen), matching: find.byType(Scrollable)).first, const Offset(0, -400));
    await settle(tester);
    expect(find.descendant(of: find.byType(DayChips), matching: find.text(currentL10n.timeTomorrowCapital)).hitTestable(), findsOneWidget);
    expect(find.text(currentL10n.towards('Saint-Germain-en-Laye')).hitTestable(), findsOneWidget);
    expect(
      find.descendant(of: find.byType(TimetableScreen), matching: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line.id == rerA.id))
          .hitTestable(),
      findsOneWidget,
    );

    // Tomorrow's
    await tapOn(tester, find.text(currentL10n.timeTomorrowCapital));
    final tomorrow = serviceDayAt(DateTime.now()).add(const Duration(days: 1));
    expect(fake.requestsTo('/api/v2/stops/IDFM:70001/timetable').last.queryParameters['date'],
        '${tomorrow.year}-${tomorrow.month.toString().padLeft(2, '0')}-${tomorrow.day.toString().padLeft(2, '0')}');

    await closeApp(tester);
  });

  testWidgets('another day keeps the direction looked at, wherever it is that day; another line its first one', (tester) async {
    final fake = standardBackend()
      ..on('GET', '/api/v2/stops/IDFM:70001/timetable', (request) {
        final day = todayAt(0);
        TimetableDirection towards(String name) => TimetableDirection(name: name, departures: [
              TimetableEntry(time: day.add(const Duration(hours: 12)), destination: name),
            ]);
        final today = serviceDayAt(DateTime.now());
        final asked = DateTime.parse('${request.queryParameters['date'] ?? today.toIso8601String().substring(0, 10)}T00:00:00Z');
        return FakeResponse(Timetable(stop: chatelet, line: rerA, date: day, directions: [
          if (request.queryParameters['lineId'] == metro1.id) ...[towards('La Défense'), towards('Nation')]
          // Tomorrow the directions come the other way round
          else if (asked == today) ...[towards('Fontenay-sous-Bois'), towards('Saint-Germain-en-Laye')]
          else ...[towards('Saint-Germain-en-Laye'), towards('Fontenay-sous-Bois')],
        ]).toJson());
      });
    await pumpApp(tester, fake, overrides: [
      initialLocationProvider.overrideWithValue(Routes.timetable(chatelet.id, lineId: rerA.id)),
    ]);
    String chosen() => (tester.widgetList<ChoiceChip>(find.byType(ChoiceChip))
            .where((chip) => chip.selected && (chip.label as Text).data!.startsWith(currentL10n.towards('')))
            .single
            .label as Text)
        .data!;
    expect(chosen(), currentL10n.towards('Fontenay-sous-Bois'));

    // The one shown, chosen or not
    await tapOn(tester, find.text(currentL10n.timeTomorrowCapital));
    expect(chosen(), currentL10n.towards('Fontenay-sous-Bois'));
    await tapOn(tester, find.text(currentL10n.timeTodayCapital));
    await tapOn(tester, find.text(currentL10n.towards('Saint-Germain-en-Laye')));
    await tapOn(tester, find.text(currentL10n.timeTomorrowCapital));
    expect(chosen(), currentL10n.towards('Saint-Germain-en-Laye'));

    await tapOn(
      tester,
      find.descendant(
        of: find.byType(TimetableScreen),
        matching: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line.id == metro1.id),
      ),
    );
    expect(chosen(), currentL10n.towards('La Défense'));

    await closeApp(tester);
  });

  testWidgets('after midnight the timetable is still the night\'s, up to its last trains, until 3:00', (tester) async {
    // 0:05 in Paris on the 26th: the last trains of the 25th are to come
    final midnight = parisInstant(2026, 12, 26, 0, 5);
    final clock = StreamController<DateTime>();
    addTearDown(clock.close);
    final fake = standardBackend()
      ..on('GET', '/api/v2/stops/IDFM:70001/timetable', (request) {
        final day = DateTime.parse('${request.queryParameters['date']}T00:00:00Z');
        return FakeResponse(Timetable(stop: chatelet, line: rerA, date: day, directions: [
          TimetableDirection(name: 'Fontenay-sous-Bois', departures: [
            for (final (after, hour, minute) in [(0, 6, 10), (0, 23, 50), (1, 0, 3), (1, 0, 20), (1, 0, 49)])
              TimetableEntry(time: parisInstant(day.year, day.month, day.day + after, hour, minute), destination: 'Fontenay-sous-Bois'),
          ]),
        ]).toJson());
      });
    await pumpApp(tester, fake, overrides: [
      initialLocationProvider.overrideWithValue(Routes.timetable(chatelet.id, lineId: rerA.id)),
      nowProvider.overrideWith((ref) => clock.stream),
    ]);
    clock.add(midnight);
    await settle(tester);

    Map<String, dynamic> asked() => fake.requestsTo('/api/v2/stops/IDFM:70001/timetable').last.queryParameters;
    Color? colorOf(String minute) => tester
        .widget<Text>(find.descendant(of: find.byType(TimetableScreen), matching: find.textContaining(RegExp('^$minute\$'))).first)
        .style
        ?.color;
    // The whole service day of the 25th, "Aujourd'hui" by its chip and over its hours
    expect(asked(), containsPair('date', '2026-12-25'));
    expect(asked(), containsPair('serviceDay', true));
    expect(tester.widget<DayChips>(find.byType(DayChips)).day, DateTime.utc(2026, 12, 25));
    expect(tester.widget<DayChips>(find.byType(DayChips)).today, DateTime.utc(2026, 12, 25));
    expect(find.text(currentL10n.timetableCount(5, currentL10n.today)), findsOneWidget);
    // The 0:03 is gone, the 0:20 is the next one, the 0:49 to come
    final scheme = Theme.of(tester.element(find.byType(TimetableScreen))).colorScheme;
    expect(colorOf('03')?.withValues(alpha: 1), scheme.onSurfaceVariant);
    expect(colorOf('20'), scheme.onPrimary);
    expect(colorOf('49'), isNull);
    expect(find.text(currentL10n.timetableHour('00')).hitTestable(), findsOneWidget);

    // "Demain" is the day already begun for the calendar
    await tapOn(tester, find.text(currentL10n.timeTomorrowCapital));
    expect(asked(), containsPair('date', '2026-12-26'));
    expect(find.text(currentL10n.timetableCount(5, currentL10n.tomorrow)), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.timeTodayCapital));
    expect(asked(), containsPair('date', '2026-12-26'), reason: 'the 25th is kept');
    expect(tester.widget<DayChips>(find.byType(DayChips)).day, DateTime.utc(2026, 12, 25));

    await closeApp(tester);
  });

  testWidgets('left open through the night, the timetable goes on to the next day at 3:00', (tester) async {
    final clock = StreamController<DateTime>();
    addTearDown(clock.close);
    final fake = backend();
    await pumpApp(tester, fake, overrides: [
      initialLocationProvider.overrideWithValue(Routes.timetable(chatelet.id, lineId: rerA.id)),
      nowProvider.overrideWith((ref) => clock.stream),
    ]);
    for (final (hour, minute, date) in [(2, 59, '2026-12-25'), (3, 0, '2026-12-26')]) {
      clock.add(parisInstant(2026, 12, 26, hour, minute));
      await settle(tester);
      expect(fake.requestsTo('/api/v2/stops/IDFM:70001/timetable').last.queryParameters['date'], date);
    }

    await closeApp(tester);
  });

  // Days of 23 and of 25 h: a train at 8:12 read 7:12 or 9:12, and "Demain" kept today
  for (final today in [parisInstant(2027, 3, 28, 12), parisInstant(2027, 10, 31, 12)]) {
    testWidgets('the day the clocks change, the hours a clock shows and the next day ($today)', (tester) async {
      final fake = standardBackend()
        ..on('GET', '/api/v2/stops/IDFM:70001/timetable', (request) => FakeResponse(Timetable(
              stop: chatelet,
              line: rerA,
              date: DateTime(today.year, today.month, today.day),
              directions: [
                TimetableDirection(name: 'Fontenay-sous-Bois', departures: [
                  // The night before the change, the morning after it, then after midnight
                  for (final (day, hour, minute) in [(0, 0, 41), (0, 8, 12), (1, 0, 34)])
                    TimetableEntry(
                      time: parisInstant(today.year, today.month, today.day + day, hour, minute),
                      destination: 'Fontenay-sous-Bois',
                    ),
                ]),
              ],
            ).toJson()));
      await pumpApp(tester, fake, overrides: [
        initialLocationProvider.overrideWithValue(Routes.timetable(chatelet.id, lineId: rerA.id)),
        nowProvider.overrideWith((ref) => Stream.value(today)),
      ]);
      // The minutes of each row, by its hour
      String row(int hour) => [
            for (final text in tester.widgetList<Text>(find.descendant(
              of: find.ancestor(of: find.text(currentL10n.timetableHour('$hour'.padLeft(2, '0'))), matching: find.byType(Row)).first,
              matching: find.byType(Text),
            )))
              text.data ?? text.textSpan!.toPlainText(),
          ].join(' ');
      expect(row(8), '${currentL10n.timetableHour('08')} 12');
      expect(find.text(currentL10n.timetableHour('00')), findsNWidgets(2));

      await tapOn(tester, find.text(currentL10n.timeTomorrowCapital));
      expect(fake.requestsTo('/api/v2/stops/IDFM:70001/timetable').last.queryParameters['date'],
          today.month == 3 ? '2027-03-29' : '2027-11-01');

      await closeApp(tester);
    });
  }
}
