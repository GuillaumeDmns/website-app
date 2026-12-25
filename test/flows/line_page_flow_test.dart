import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/core/widgets/ui.dart';
import 'package:website_app/features/lines/line_screen.dart';
import 'package:website_app/features/lines/widgets/line_stop_tile.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// A line's page headed as a stop's (L3): its title with its star, a row of labelled actions; its upcoming disruptions
/// a card as those going on, faded
void main() {
  Future<void> open(WidgetTester tester, String location) async {
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    unawaited(container.read(routerProvider).push(location));
    await settle(tester);
    expect(find.byType(LineScreen), findsOneWidget);
  }

  String location(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerLocationProvider);

  testWidgets('the title with its badge and star, then the timetable and sharing, labelled', (tester) async {
    await pumpApp(tester, standardBackend());
    await open(tester, Routes.line(metro1.id, at: gareDeLyon.id));
    // Back up the list, scrolled to that stop
    tester.state<ScrollableState>(find.ancestor(of: find.byType(LineStopTile).first, matching: find.byType(Scrollable)).first)
        .position.jumpTo(0);
    await settle(tester);

    // One row: back, the badge and the name, the star
    final title = find.ancestor(of: find.text('Métro 1'), matching: find.byType(Row)).first;
    expect(find.descendant(of: title, matching: find.byType(LineBadge)), findsOneWidget);
    expect(find.descendant(of: title, matching: find.byTooltip(currentL10n.favoriteAdd)), findsOneWidget);
    expect(find.descendant(of: title, matching: find.byTooltip(currentL10n.back)), findsOneWidget);
    // Labelled actions, as on a stop's page
    expect(find.widgetWithText(RoundAction, currentL10n.share), findsOneWidget);
    // The timetable at the stop the user comes from
    await tapOn(tester, find.widgetWithText(RoundAction, currentL10n.timetableShort));
    expect(location(tester), Routes.timetable(gareDeLyon.id, lineId: metro1.id));

    await closeApp(tester);
  });

  testWidgets("opened alone, the timetable where the direction shown starts", (tester) async {
    await pumpApp(tester, standardBackend());
    await open(tester, Routes.line(metro1.id, direction: 1));

    await tapOn(tester, find.widgetWithText(RoundAction, currentL10n.timetableShort));
    expect(location(tester), Routes.timetable(nation.id, lineId: metro1.id, towards: 'Châtelet'));

    await closeApp(tester);
  });

  testWidgets('upcoming disruptions are a card like the elevators, unfolded with when they start', (tester) async {
    final backend = standardBackend();
    backend.get('/api/v2/lines/C01371/disruptions', [
      metroStopped.toJson(),
      Disruption(
        id: 'later',
        severity: DisruptionSeverity.blocking,
        category: DisruptionCategory.works,
        title: 'Métro 1 : travaux le week-end',
        message: 'Trafic interrompu samedi et dimanche.',
        active: false,
        start: DateTime.now().toUtc().add(const Duration(days: 5)),
        lineIds: const ['C01371'],
      ).toJson(),
    ]);
    await pumpApp(tester, backend);
    await open(tester, Routes.line(metro1.id));

    final upcoming = find.ancestor(of: find.text(currentL10n.upcomingDisruptions(1)), matching: find.byType(Card));
    expect(upcoming, findsOneWidget);
    expect(find.text('Métro 1 : travaux le week-end'), findsNothing);
    await tapOn(tester, find.text(currentL10n.upcomingDisruptions(1)));
    expect(find.descendant(of: upcoming, matching: find.text('Métro 1 : travaux le week-end')), findsOneWidget);
    expect(find.descendant(of: upcoming, matching: find.textContaining(currentL10n.fromDate('').trim())), findsOneWidget);
    expect(find.descendant(of: upcoming, matching: find.text('Trafic interrompu samedi et dimanche.')), findsOneWidget);

    await closeApp(tester);
  });
}
