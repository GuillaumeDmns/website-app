import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/api/models.dart';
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
      final now = DateTime.now();
      final day = DateTime(now.year, now.month, now.day);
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
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    expect(fake.requestsTo('/api/v2/stops/IDFM:70001/timetable').last.queryParameters['date'],
        '${tomorrow.year}-${tomorrow.month.toString().padLeft(2, '0')}-${tomorrow.day.toString().padLeft(2, '0')}');

    await closeApp(tester);
  });
}
