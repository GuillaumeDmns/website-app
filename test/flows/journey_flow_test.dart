import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/app/theme.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/traffic/disruption_widgets.dart';
import 'package:website_app/core/utils/disruption_title.dart';
import 'package:website_app/core/utils/mode_kind.dart';
import 'package:website_app/core/utils/paris_time.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/core/platform/live_journey.dart';
import 'package:website_app/features/daily_trips/daily_trips.dart';
import 'package:website_app/features/go/go_controller.dart';
import 'package:website_app/features/go/go_screen.dart';
import 'package:website_app/features/go/go_state.dart';
import 'package:website_app/features/go/go_tracker.dart';
import 'package:website_app/features/home/nearby_departures.dart';
import 'package:website_app/features/journey/journey_detail_screen.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/features/journey/journey_labels.dart';
import 'package:website_app/features/journey/widgets/journey_card.dart';
import 'package:website_app/features/journey/widgets/ride_alerts.dart';
import 'package:website_app/features/journey/widgets/ride_departures.dart';
import 'package:website_app/features/stops/widgets/stop_departures_card.dart';
import 'package:website_app/features/traffic/traffic_screen.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/fake_backend.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// Journeys: from a stop's "go there" to the detail, and the guest limit
void main() {
  testWidgets('plans a journey to a stop and opens an option', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);

    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    final request = backend.requestsTo('/api/v2/journeys').single;
    expect(request.queryParameters['from'], '48.8584,2.347');
    expect(request.queryParameters['to'], 'IDFM:70001');
    expect(find.byType(JourneyCard), findsNWidgets(2));
    // Each option in two lines: when to leave and the arrival, not the times twice nor its first ride's departures
    // (the detail's), which the results ask to say what the detail will: the options retimed on them
    expect(find.textContaining(RegExp(r'·.arrivée.\d\d:\d\d$'), findRichText: true), findsNWidgets(2));
    expect(find.textContaining(' → '), findsNothing);
    expect(backend.requestsTo('/api/v2/lines/C01371/rides'), isNotEmpty);
    // No category titles: what the planner says of an option is on its card
    expect(find.descendant(of: find.byType(JourneyCard).first, matching: find.text(currentL10n.journeyBest)), findsOneWidget);
    expect(find.text(currentL10n.journeyRapid), findsNothing);

    await tapOn(tester, find.byType(JourneyCard));
    // The ride with its next departures from the boarding stop, in a list: the next one, should it be missed, is
    // the row under the one taken, nothing says it again
    expect(find.text('Gare de Lyon'), findsWidgets);
    expect(backend.requestsTo('/api/v2/lines/C01371/rides'), isNotEmpty);
    expect(find.byType(RideDepartureList), findsWidgets);
    expect(find.textContaining(currentL10n.goIfMissed('', 0).split(':').first), findsNothing);
    // The essentials once, in the header: the arrival, when to leave
    expect(find.textContaining(RegExp(r'· arrivée \d\d:\d\d$'), findRichText: true), findsWidgets);
    // GO at hand at the bottom
    expect(find.widgetWithText(FilledButton, currentL10n.go), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('GO going on, back to the detail: "Reprendre GO", on the departure GO follows, never started over', (tester) async {
    final go = _FollowingGo();
    await pumpApp(tester, standardBackend(), overrides: [
      goControllerProvider.overrideWith(() => go),
      liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
    ]);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    await tapOn(tester, find.byType(JourneyCard).first);
    await tapOn(tester, find.widgetWithText(FilledButton, currentL10n.go));
    expect(go.starts, 1);
    expect(find.byType(GoScreen), findsOneWidget);

    // GO moved to the metro 5 min later (the one of +12 min, arriving at +20), then back to the detail under GO
    go.later(const Duration(minutes: 5));
    await tapOn(tester, find.byTooltip(currentL10n.back).first);
    expect(find.byType(GoScreen), findsNothing);
    // The header's arrival is GO's (to the minute the real time gives it), not the 5 min earlier one planned here
    final arrivals = {
      for (final minutes in [-1, 0, 1]) formatClock(go.state!.journey.arrival.add(Duration(minutes: minutes))),
    };
    expect(find.textContaining(RegExp('${RegExp.escape(currentL10n.arrivalAt(''))}(${arrivals.join('|')})'), findRichText: true),
        findsWidgets);

    // Another departure chosen here is chosen in GO (its metro ride, step 1), not in the detail alone
    final rows = find.descendant(of: find.byType(RideDepartureList), matching: find.byType(InkWell));
    await tapOn(tester, rows.last);
    expect(go.chosen, [1]);

    // Its button takes GO up again as it is
    await tapOn(tester, find.widgetWithText(FilledButton, currentL10n.goResume));
    expect(find.byType(GoScreen), findsOneWidget);
    expect(go.starts, 1);

    await closeApp(tester);
  });

  testWidgets('GO following another trip: the detail\'s GO replaces it only once confirmed', (tester) async {
    final go = _FollowingGo();
    await pumpApp(tester, standardBackend(), overrides: [
      goControllerProvider.overrideWith(() => go),
      liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
    ]);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    // GO on the second option (the RER A), then back to the results and the first one (the metro)
    await tapOn(tester, find.byType(JourneyCard).last);
    await tapOn(tester, find.widgetWithText(FilledButton, currentL10n.go));
    final followed = go.state!.journey;
    await tapOn(tester, find.byTooltip(currentL10n.back).first);
    await tapOn(tester, find.byTooltip(currentL10n.back).first);
    await tapOn(tester, find.byType(JourneyCard).first);

    // Not the same trip: "GO", asking first; given up, GO goes on with its own
    await tapOn(tester, find.widgetWithText(FilledButton, currentL10n.go));
    expect(find.text(currentL10n.goReplaceQuestion), findsOneWidget);
    await tapOn(tester, find.widgetWithText(TextButton, 'Annuler'));
    expect(go.starts, 1);
    expect(go.state!.journey, followed);
    expect(find.byType(GoScreen), findsNothing);

    // Replaced
    await tapOn(tester, find.widgetWithText(FilledButton, currentL10n.go));
    await tapOn(tester, find.text(currentL10n.goReplace));
    expect(go.starts, 2);
    expect(go.state!.journey.rides.single.line?.id, isNot(followed.rides.single.line?.id));
    expect(find.byType(GoScreen), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('the results tell the options apart on their cards, a disrupted line in clear', (tester) async {
    final backend = standardBackend();
    backend.on('GET', '/api/v2/journeys', (_) {
      final start = DateTime.now().toUtc().add(const Duration(minutes: 2));
      DateTime at(int minutes) => start.add(Duration(minutes: minutes));
      return FakeResponse(JourneyPlan(journeys: [
        // The metro (interrupted in the standard traffic) then the RER; the RER alone, slower
        journey([transit(start, 300, to: gareDeLyon), wait(at(5), 120), transit(at(7), 360, line: rerA, from: gareDeLyon)])
            .copyWith(type: 'best', tags: ['walking', 'ecologic', 'asap'], fare: 250),
        journey([walk(start, 300), transit(at(5), 1200, line: rerA)]).copyWith(type: 'comfort', tags: ['walking', 'ecologic', 'less_transfers'], fare: 250),
        // Another way (the same one would share the card before it)
        journey([walk(start, 300), transit(at(9), 1200, line: rerA, to: gareDeLyon)]).copyWith(type: 'rapid', tags: ['walking', 'ecologic'], fare: 250),
      ]).toJson());
    });
    // No real time: the options as planned
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse(const []));
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    final cards = find.byType(JourneyCard);
    // What the planner says of each option (its tags), on its card; nothing for the one it says nothing of
    expect(find.descendant(of: cards.at(0), matching: find.text(currentL10n.journeyAsap)), findsOneWidget);
    expect(find.descendant(of: cards.at(1), matching: find.text(currentL10n.journeyComfort)), findsOneWidget);
    for (final label in [currentL10n.journeyRapid, currentL10n.journeyBest, currentL10n.journeyAsap, currentL10n.journeyComfort]) {
      expect(find.descendant(of: cards.at(2), matching: find.text(label)), findsNothing);
    }
    // A third line only where something goes wrong, said in words
    // IDFM's level, in the one word the whole app gives it
    expect(find.descendant(of: cards.at(0), matching: find.text('1\u00a0: perturbation majeure')), findsOneWidget);
    expect(find.descendant(of: cards.at(1), matching: find.textContaining('perturbation')), findsNothing);
    // The same fare on every card is not worth a place
    expect(find.textContaining('2,50'), findsNothing);

    await closeApp(tester);
  });

  testWidgets('the same way at other times: one card, its later departures on it, like Citymapper', (tester) async {
    final backend = standardBackend();
    final start = DateTime.now().toUtc().add(const Duration(minutes: 2));
    DateTime at(int minutes) => start.add(Duration(minutes: minutes));
    backend.on('GET', '/api/v2/journeys', (_) => FakeResponse(JourneyPlan(journeys: [
          // The RER A three times (Navitia's next departures of one way), the metro once
          for (final minutes in [0, 11, 41]) journey([transit(at(minutes), 600, line: rerA)]),
          journey([transit(at(3), 900)]),
        ]).toJson()));
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse(const []));
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    final cards = find.byType(JourneyCard);
    expect(cards, findsNWidgets(2));
    expect(
      find.descendant(of: cards.at(0), matching: find.text(currentL10n.journeyThenAt('${formatClock(at(11))}, ${formatClock(at(41))}'))),
      findsOneWidget,
    );
    expect(find.descendant(of: cards.at(1), matching: find.textContaining(currentL10n.journeyThenAt(''))), findsNothing);
    // The card opens the first departure, whose detail lists the others
    await tapOn(tester, cards.at(0));
    expect(find.byType(JourneyDetailScreen), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('the detail says each thing once: the wait with the transfer, the stops without their town', (tester) async {
    final backend = standardBackend();
    backend.on('GET', '/api/v2/journeys', (_) {
      final start = DateTime.now().toUtc().add(const Duration(minutes: 2));
      DateTime at(int minutes) => start.add(Duration(minutes: minutes));
      const from = JourneyPoint(name: '3 Avenue Léon de Bertalot (Courbevoie)', lat: 48.86, lon: 2.34);
      final lyon = gareDeLyon.copyWith(name: 'Gare de Lyon (Paris)');
      return FakeResponse(JourneyPlan(journeys: [
        journey([
          walk(start, 300, from: from),
          transit(at(5), 300, to: lyon),
          JourneySection(kind: SectionKind.transfer, departure: at(10), arrival: at(14), duration: 240, length: 279),
          wait(at(14), 180),
          transit(at(17), 360, line: rerA, from: lyon),
        ]).copyWith(transfers: 1, fare: 250),
      ]).toJson());
    });
    // The metro a minute after the walk, 8 min long; then 4 min on foot and the RER 6 min later
    DateTime inMinutes(int minutes) => DateTime.now().toUtc().add(Duration(minutes: minutes));
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([for (final minutes in [8, 26]) ride(inMinutes(minutes)).toJson()]));
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    await tapOn(tester, find.byType(JourneyCard));

    // The header: the duration and the arrival, when to leave, the transfers and the fare
    expect(find.textContaining(RegExp(r'·.1.corresp\..·.2,50'), findRichText: true), findsOneWidget);
    // Its start as the user chose it, "Ma position", not the address the planner gives its point; a stop by its name
    // alone
    expect(find.textContaining(currentL10n.myLocation, findRichText: true), findsWidgets);
    expect(find.textContaining('Bertalot', findRichText: true), findsNothing);
    expect(find.text(currentL10n.getOffAt('Gare de Lyon')), findsOneWidget);
    expect(find.textContaining('(Paris)'), findsNothing);
    // On foot, then the transfer and its wait on one line: no row of its own for the wait
    expect(find.textContaining(RegExp(r'^5.min à pied · 360\u00a0m')), findsOneWidget);
    expect(find.textContaining(RegExp(r"^Correspondance · 4.min à pied, 6.min.d'attente$")), findsOneWidget);
    expect(find.textContaining('Attendre'), findsNothing);
    // The departures stay a list, one under the other
    expect(find.byType(RideDepartureList), findsWidgets);

    await closeApp(tester);
  });

  testWidgets('a ride other lines do too: "1 / A" on the card, their departures merged in the detail, one to choose', (tester) async {
    final backend = standardBackend();
    DateTime inMinutes(int minutes) => DateTime.now().toUtc().add(Duration(minutes: minutes));
    backend.on('GET', '/api/v2/journeys', (_) {
      final start = inMinutes(2);
      // The metro 1 from Châtelet to Gare de Lyon, which the RER A does too
      return FakeResponse(JourneyPlan(journeys: [
        journey([
          walk(start, 300),
          transit(start.add(const Duration(minutes: 7)), 480, to: gareDeLyon).copyWith(alternatives: [rerA]),
        ]),
      ]).toJson());
    });
    // The metro planned at 9 min, then at 21; the RER A at 13 min, 3 min to Gare de Lyon
    backend.on('GET', '/api/v2/lines/*/rides', (request) {
      final segments = request.uri.pathSegments;
      final line = segments[segments.indexOf('lines') + 1];
      final departures = line == rerA.id
          ? [ride(inMinutes(13), ride: const Duration(minutes: 3))]
          : [ride(inMinutes(9)), ride(inMinutes(21))];
      return FakeResponse([for (final ride in departures) ride.toJson()]);
    });
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    // The card joins the lines: the planned one first
    List<LineSummary> badges(Finder within) =>
        [for (final badge in tester.widgetList<LineBadge>(find.descendant(of: within, matching: find.byType(LineBadge)))) badge.line];
    expect(badges(find.byType(JourneyCard)), [metro1, rerA]);
    expect(find.descendant(of: find.byType(JourneyCard), matching: find.text('/')), findsOneWidget);
    // Each line's departures asked
    expect(backend.requestsTo('/api/v2/lines/C01371/rides'), isNotEmpty);
    expect(backend.requestsTo('/api/v2/lines/C01742/rides'), isNotEmpty);

    await tapOn(tester, find.byType(JourneyCard));
    // The ride's header joins them too; its departures are both lines', in the order they leave, each with its badge
    expect(badges(find.byType(LineBadges)), [metro1, rerA]);
    final list = find.byType(RideDepartureList);
    expect(badges(list), [metro1, rerA, metro1]);
    // The planned metro is taken; choosing the RER A puts the ride on it, arriving sooner
    await tapOn(tester, find.descendant(of: list, matching: find.text(formatClock(inMinutes(13)))));
    expect(badges(find.byType(LineBadges)), [rerA, metro1]);
    expect(find.text(currentL10n.direction('Nation')), findsOneWidget);
    expect(find.text(formatClock(inMinutes(16))), findsWidgets);

    await closeApp(tester);
  });

  testWidgets('one way whose first option has fewer lines: every line on its card, their departures in its detail', (tester) async {
    final backend = standardBackend();
    DateTime inMinutes(int minutes) => DateTime.now().toUtc().add(Duration(minutes: minutes));
    backend.on('GET', '/api/v2/journeys', (_) => FakeResponse(JourneyPlan(journeys: [
          // The metro 1 alone, then the RER A which the metro does too
          journey([transit(inMinutes(9), 480, to: gareDeLyon)]),
          journey([transit(inMinutes(23), 180, line: rerA, to: gareDeLyon).copyWith(alternatives: [metro1])]),
        ]).toJson()));
    backend.on('GET', '/api/v2/lines/*/rides', (request) {
      final segments = request.uri.pathSegments;
      final departures = segments[segments.indexOf('lines') + 1] == rerA.id
          ? [ride(inMinutes(23), ride: const Duration(minutes: 3))]
          : [ride(inMinutes(9))];
      return FakeResponse([for (final ride in departures) ride.toJson()]);
    });
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    List<LineSummary> badges(Finder within) =>
        [for (final badge in tester.widgetList<LineBadge>(find.descendant(of: within, matching: find.byType(LineBadge)))) badge.line];
    expect(find.byType(JourneyCard), findsOneWidget);
    expect(badges(find.byType(JourneyCard)), [metro1, rerA]);

    await tapOn(tester, find.byType(JourneyCard));
    expect(badges(find.byType(RideDepartureList)), [metro1, rerA]);

    await closeApp(tester);
  });

  testWidgets('a transfer is always said, without a walk too; the platform a ride gets in at where it gets off', (tester) async {
    final backend = standardBackend();
    DateTime inMinutes(int minutes) => DateTime.now().toUtc().add(Duration(minutes: minutes));
    backend.on('GET', '/api/v2/journeys', (_) {
      final start = inMinutes(2);
      DateTime at(int minutes) => start.add(Duration(minutes: minutes));
      // As Navitia gives the L then the RER A at La Défense: the ride, a wait, the next ride, no walk between
      return FakeResponse(JourneyPlan(journeys: [
        journey([
          walk(start, 300),
          transit(at(5), 420, to: gareDeLyon),
          wait(at(12), 420),
          transit(at(19), 360, line: rerA, from: gareDeLyon),
        ]).copyWith(transfers: 1),
      ]).toJson());
    });
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
          for (final minutes in [7, 21])
            Ride(
              departure: departure(inMinutes(minutes), platform: '1'),
              destination: 'Nation',
              arrivalAt: inMinutes(minutes + 7),
              arrivalSource: ArrivalSource.realtime,
              arrivalPlatform: '2',
            ).toJson(),
        ]));
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    await tapOn(tester, find.byType(JourneyCard));

    expect(find.textContaining(RegExp(r"^Correspondance · \d+.min.d'attente$")), findsOneWidget);
    expect(find.textContaining('Attendre'), findsNothing);
    // Gets in at platform 2 there, said once, where it gets off
    expect(find.textContaining('${currentL10n.getOffAt('Gare de Lyon')} · ${currentL10n.goQuay('2')}', findRichText: true), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('large text (×1.8): the home page, the results and the detail hold', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final backend = standardBackend();
    backend.on('GET', '/api/v2/journeys', (_) {
      final start = DateTime.now().toUtc().add(const Duration(minutes: 2));
      DateTime at(int minutes) => start.add(Duration(minutes: minutes));
      return FakeResponse(JourneyPlan(journeys: [
        journey([
          walk(start, 300),
          transit(at(5), 300, to: gareDeLyon),
          JourneySection(kind: SectionKind.transfer, departure: at(10), arrival: at(14), duration: 240, length: 279),
          wait(at(14), 180),
          transit(at(17), 360, line: rerA, from: gareDeLyon),
        ]).copyWith(transfers: 1, fare: 250),
        journey([walk(start, 300), transit(at(5), 1800, line: bus38)]).copyWith(fare: 205),
      ]).toJson());
    });
    await pumpApp(tester, backend);

    // A new user's home page: the departures around and their kinds, then the traffic on its line
    await scrollTo(tester, find.byType(StopDeparturesCard));
    expect(find.byType(NearbyDeparturesList), findsOneWidget);
    await scrollTo(tester, find.byType(TrafficSummaryCard));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 3000));
    await settle(tester);

    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    // Tags, fares that differ, a disrupted line
    expect(find.byType(JourneyCard), findsNWidgets(2));
    await tapOn(tester, find.byType(JourneyCard));
    expect(find.byType(RideDepartureList), findsWidgets);
    await tester.drag(find.byType(ListView).first, const Offset(0, -800));
    await settle(tester);

    await closeApp(tester);
  });

  testWidgets('like Citymapper, the options fill the screen and a tap opens one', (tester) async {
    await pumpApp(tester, standardBackend());
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    double sheetTop() => tester
        .getTopLeft(find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Material)).first)
        .dy;
    expect(sheetTop(), closeTo(915 * (1 - 0.85), 2));

    // The second option, at once: its detail, the map showing it
    await tapOn(tester, find.byType(JourneyCard).at(1));
    expect(find.byType(JourneyCard), findsNothing);
    expect(find.widgetWithText(FilledButton, currentL10n.go), findsOneWidget);
    expect(sheetTop(), closeTo(915 * 0.5, 2));

    await closeApp(tester);
  });

  testWidgets('a ride of the detail shows its stops between in the timeline, not on the map', (tester) async {
    final backend = standardBackend();
    backend.on('GET', '/api/v2/journeys', (_) {
      final start = DateTime.now().toUtc().add(const Duration(minutes: 2));
      return FakeResponse(JourneyPlan(journeys: [
        journey([walk(start, 300), transit(start.add(const Duration(minutes: 5)), 480, via: [gareDeLyon])]),
      ]).toJson());
    });
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    await tapOn(tester, find.byType(JourneyCard));

    // Folded: only the count
    expect(find.text('Gare de Lyon'), findsNothing);
    await tapOn(tester, find.textContaining(currentL10n.stopsCount(1)));
    // One under the other with its time, like the rest of the timeline; nothing written on the map
    expect(find.text('Gare de Lyon'), findsOneWidget);
    expect(find.textContaining('Gare de Lyon ·'), findsNothing);

    await tapOn(tester, find.textContaining(currentL10n.stopsCount(1)));
    expect(find.text('Gare de Lyon'), findsNothing);

    await closeApp(tester);
  });

  testWidgets("a ride's alerts behind one small icon of its line's row, read in a sheet; no real-time, boarding nor platform tag",
      (tester) async {
    final backend = standardBackend();
    DateTime inMinutes(int minutes) => DateTime.now().toUtc().add(Duration(minutes: minutes));
    backend.on('GET', '/api/v2/journeys', (_) => FakeResponse(JourneyPlan(journeys: [
          journey([
            walk(inMinutes(2), 300),
            transit(inMinutes(7), 480, to: gareDeLyon).copyWith(boardingPositions: ['front'], realtime: true),
          ]),
        ]).toJson()));
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
          for (final minutes in [7, 12, 17])
            ride(inMinutes(minutes)).copyWith(departure: departure(inMinutes(minutes)).copyWith(platform: '2')).toJson(),
        ]));
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    await tapOn(tester, find.byType(JourneyCard));

    // The real time is in the departures (their minutes in green), where to board is GO's, the platform the departures
    // list's
    expect(find.text(currentL10n.realtime), findsNothing);
    expect(find.text(boardingLabel(['front'])), findsNothing);
    expect(find.text(platformLabel(metro1, '2')!), findsNothing);
    expect(find.text(currentL10n.platform('2')), findsWidgets);
    // The line interrupted and Châtelet's elevator, written in clear under the line's row, in red: not a lone icon
    final alerts = find.byType(RideAlertsLine);
    expect(find.descendant(of: alerts, matching: find.text('${titleBeside(metro1, metroStopped.title!)} · ${currentL10n.brokenElevators(1)}')), findsOneWidget);
    expect(find.descendant(of: alerts, matching: find.byIcon(severityIcon(DisruptionSeverity.blocking))), findsOneWidget);

    // A tap: their messages at once, the elevators under their stop
    await tapOn(tester, alerts);
    expect(find.text(currentL10n.rideAlerts), findsOneWidget);
    expect(find.text(metroStopped.title!), findsOneWidget);
    expect(find.text(metroStopped.message!), findsOneWidget);
    expect(find.text(currentL10n.atStop('Châtelet')), findsOneWidget);
    expect(find.text(currentL10n.brokenElevators(1)), findsOneWidget);
    expect(find.textContaining(elevatorOutage.title!), findsOneWidget);
    expect(find.text(elevatorOutage.message!), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets("the timeline strikes a ride's planned time through only from 2 min off", (tester) async {
    final backend = standardBackend();
    final soon = DateTime.now().toUtc().add(const Duration(minutes: 10));
    final minute = DateTime.utc(soon.year, soon.month, soon.day, soon.hour, soon.minute);
    // The metro 45 s late across the minute (the RER A's steady offset at Gare de Lyon): on time; the RER 2 min 30 late
    final metro = minute.add(const Duration(seconds: 70));
    final metroPlanned = metro.subtract(const Duration(seconds: 45));
    final rer = minute.add(const Duration(minutes: 12, seconds: 10));
    final rerPlanned = rer.subtract(const Duration(seconds: 150));
    backend.on('GET', '/api/v2/journeys', (_) => FakeResponse(JourneyPlan(journeys: [
          journey([
            walk(minute.subtract(const Duration(minutes: 5)), 300),
            transit(metro, 480, to: gareDeLyon).copyWith(realtime: true, delay: 45),
            transit(rer, 600, line: rerA, from: gareDeLyon, to: nation).copyWith(realtime: true, delay: 150),
          ]),
        ]).toJson()));
    // No departures to retime the rides with: the timeline shows the journey's own real time
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([]));
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    await tapOn(tester, find.byType(JourneyCard));

    bool struck(DateTime time) =>
        tester.widgetList<Text>(find.text(formatClock(time))).any((text) => text.style?.decoration == TextDecoration.lineThrough);
    // The metro on time: its planned minute alone, as on a station board, not "21:11" struck through before "21:12"
    expect(find.text(formatClock(metroPlanned)), findsWidgets);
    expect(struck(metroPlanned), isFalse);
    // The RER: the planned minute struck through under the new one, in the delay's color
    expect(struck(rerPlanned), isTrue);
    expect(tester.widgetList<Text>(find.text(formatClock(rer))).any((text) => text.style?.color == AppColors.light.delayed), isTrue);

    await closeApp(tester);
  });

  testWidgets('the modes, Vélib and leaving later in one tap', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    List<String>? modes() => (backend.requestsTo('/api/v2/journeys').last.queryParameters['modes'] as String?)?.split(',');
    FilterChip chip(ModeKind kind) => tester.widget(find.widgetWithText(FilterChip, kind.label));
    Future<void> tapKind(ModeKind kind) => tapOn(tester, find.widgetWithText(FilterChip, kind.label));
    // "Éviter": the kinds of the map (RER and Transilien one "RER · Train"), a tap leaving one out, whatever the others
    expect(find.text(currentL10n.avoidModes), findsOneWidget);
    expect([for (final kind in ModeKind.transit) find.widgetWithText(FilterChip, kind.label).evaluate().length], [1, 1, 1, 1]);
    await tapKind(ModeKind.bus);
    expect(modes(), unorderedEquals(['METRO', 'RER', 'TRANSILIEN', 'TER', 'TRAM']));
    expect(chip(ModeKind.bus).selected, isTrue);
    await tapKind(ModeKind.tram);
    expect(modes(), unorderedEquals(['METRO', 'RER', 'TRANSILIEN', 'TER']));
    // Another tap brings it back, down to no choice at all
    await tapKind(ModeKind.bus);
    expect(modes(), unorderedEquals(['METRO', 'RER', 'TRANSILIEN', 'TER', 'BUS', 'NOCTILIEN']));
    await tapKind(ModeKind.tram);
    expect(modes(), isNull);
    expect(chip(ModeKind.tram).selected, isFalse);
    // The trains are one: RER, Transilien and TER avoided together
    await tapKind(ModeKind.train);
    expect(modes(), unorderedEquals(['METRO', 'TRAM', 'BUS', 'NOCTILIEN']));
    // Everything can't be avoided: the last kind left has no tap
    for (final kind in [ModeKind.tram, ModeKind.bus]) {
      await tapKind(kind);
    }
    expect(modes(), ['METRO']);
    expect(chip(ModeKind.metro).onSelected, isNull);
    await tapKind(ModeKind.bus);

    await tapKind(ModeKind.train);
    expect(modes(), unorderedEquals(['METRO', 'RER', 'TRANSILIEN', 'TER', 'BUS', 'NOCTILIEN']));

    await tapOn(tester, find.widgetWithText(FilterChip, currentL10n.journeyBikeShare));
    expect(backend.requestsTo('/api/v2/journeys').last.queryParameters['bikeShare'], isTrue);

    // One way to choose the time, the chip at the top: no other times after the options
    expect(find.text(currentL10n.leaveInMinutes(15)), findsNothing);

    await closeApp(tester);
  });

  testWidgets('each option once and in one form: the walking speed alone in its sheet, kept for the next searches', (tester) async {
    final backend = standardBackend();
    final store = await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    await tapOn(tester, find.byTooltip(currentL10n.walkingSpeed));
    final sheet = find.byType(BottomSheet);
    // Not the modes, step-free journeys nor Vélib once more: they are on the row under the search
    expect(find.descendant(of: sheet, matching: find.byType(FilterChip)), findsNothing);
    expect(find.descendant(of: sheet, matching: find.byType(SwitchListTile)), findsNothing);
    await tapOn(tester, find.descendant(of: sheet, matching: find.text(WalkingSpeed.slow.label)));
    await tapOn(tester, find.text(currentL10n.apply));
    expect(backend.requestsTo('/api/v2/journeys').last.queryParameters['walkingSpeed'], 'SLOW');
    expect((await store.readJson('journey_preferences') as Map)['walk'], 'SLOW');

    // The next search walks slowly too
    await tapOn(tester, find.byTooltip(currentL10n.back));
    await tapOn(tester, find.text(currentL10n.goThere));
    expect(backend.requestsTo('/api/v2/journeys').last.queryParameters['walkingSpeed'], 'SLOW');

    await closeApp(tester);
  });

  testWidgets('the results say what the detail will: options retimed on their departures, in the order they arrive',
      (tester) async {
    final backend = standardBackend();
    DateTime inMinutes(int minutes) => DateTime.now().toUtc().add(Duration(minutes: minutes));
    backend.on('GET', '/api/v2/journeys', (_) {
      final start = inMinutes(1);
      return FakeResponse(JourneyPlan(journeys: [
        // Planned on a metro in 3 min, arriving in 15 min; the RER arriving in 16 min
        journey([walk(start, 120), transit(inMinutes(3), 720, to: gareDeLyon)]).copyWith(tags: ['asap']),
        journey([walk(start, 120), transit(inMinutes(3), 780, line: rerA, to: gareDeLyon)]),
      ]).toJson());
    });
    // The metro's next departure is in 9 min after all: it arrives in 21 min, the RER first
    backend.on('GET', '/api/v2/lines/*/rides', (request) => FakeResponse([
          if (request.uri.path.contains(metro1.id))
            ride(inMinutes(9), ride: const Duration(minutes: 12)).toJson()
          else
            ride(inMinutes(3), ride: const Duration(minutes: 13)).toJson(),
        ]));
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    expect(find.text(currentL10n.journeysByArrival), findsOneWidget);
    final cards = find.byType(JourneyCard);
    expect(tester.widget<JourneyCard>(cards.at(0)).journey.rides.single.line, rerA);
    final metro = tester.widget<JourneyCard>(cards.at(1)).journey;
    expect(metro.arrival.difference(inMinutes(21)).inMinutes.abs(), lessThanOrEqualTo(1));
    final arrival = formatClock(metro.arrival);
    expect(find.descendant(of: cards.at(1), matching: find.textContaining(arrival, findRichText: true)), findsOneWidget);

    // The detail says the same arrival
    await tapOn(tester, cards.at(1));
    expect(find.textContaining(currentL10n.arrivalAt(arrival), findRichText: true), findsWidgets);

    await closeApp(tester);
  });

  testWidgets('in a wheelchair: the choice kept, the broken elevators on the cards, "pas accessible" and another option',
      (tester) async {
    final backend = standardBackend();
    backend.on('GET', '/api/v2/journeys', (_) {
      final start = DateTime.now().toUtc().add(const Duration(minutes: 2));
      DateTime at(int minutes) => start.add(Duration(minutes: minutes));
      return FakeResponse(JourneyPlan(journeys: [
        // From Châtelet, whose elevator is out of order (the standard traffic); from Gare de Lyon, arriving later
        journey([walk(start, 300), transit(at(5), 480, to: nation)]).copyWith(tags: ['asap']),
        journey([walk(start, 900, to: point(gareDeLyon)), transit(at(15), 300, from: gareDeLyon, to: nation)]),
      ]).toJson());
    });
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse(const []));
    final store = await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    await tapOn(tester, find.byTooltip(currentL10n.wheelchairJourneys));
    expect(backend.requestsTo('/api/v2/journeys').last.queryParameters['wheelchair'], isTrue);
    expect((await store.readJson('journey_preferences') as Map)['wheelchair'], isTrue);
    final cards = find.byType(JourneyCard);
    expect(find.descendant(of: cards.at(0), matching: find.text(currentL10n.elevatorsOutAt('Châtelet'))), findsOneWidget);
    expect(find.descendant(of: cards.at(1), matching: find.textContaining(currentL10n.elevatorsOutAt(''))), findsNothing);

    await tapOn(tester, cards.at(0));
    expect(find.text(currentL10n.journeyNotAccessible), findsOneWidget);
    final other = find.textContaining(currentL10n.otherAccessibleOption('').split('(').first);
    expect(other, findsOneWidget);
    await tapOn(tester, other);
    // The option from Gare de Lyon, accessible
    expect(find.text(currentL10n.journeyNotAccessible), findsNothing);
    expect(find.text('Gare de Lyon'), findsWidgets);

    // Kept for the next search, until turned off
    await tapOn(tester, find.byTooltip(currentL10n.back));
    await tapOn(tester, find.byTooltip(currentL10n.back));
    await tapOn(tester, find.text(currentL10n.goThere));
    expect(backend.requestsTo('/api/v2/journeys').last.queryParameters['wheelchair'], isTrue);
    await tapOn(tester, find.byTooltip(currentL10n.wheelchairJourneysOn));
    expect((await store.readJson('journey_preferences') as Map)['wheelchair'], isFalse);

    await closeApp(tester);
  });

  testWidgets('the Vélib option among the first when it arrives as soon, and saved as a daily trip', (tester) async {
    final backend = standardBackend();
    backend.on('GET', '/api/v2/journeys', (_) {
      final start = DateTime.now().toUtc().add(const Duration(minutes: 2));
      DateTime at(int minutes) => start.add(Duration(minutes: minutes));
      final bike = JourneySection(
        kind: SectionKind.bike,
        departure: at(3),
        arrival: at(24),
        duration: 1260,
        from: const JourneyPoint(name: 'Station Vélib Châtelet - Rivoli', lat: 48.859, lon: 2.348),
        to: const JourneyPoint(name: 'Station Vélib Gare de Lyon', lat: 48.844, lon: 2.373),
        length: 5900,
      );
      // As Navitia lists them: the Vélib option last, after a long walk, arriving as soon as the first
      return FakeResponse(JourneyPlan(journeys: [
        journey([walk(start, 300), transit(at(5), 1200, to: gareDeLyon)]).copyWith(tags: ['asap']),
        journey([walk(start, 240), transit(at(4), 1500, line: rerA, to: gareDeLyon)]),
        journey([walk(start, 5640)]).copyWith(type: 'non_pt_walk'),
        journey([walk(start, 180), bike, walk(at(24), 120)]).copyWith(type: 'bike_share'),
      ]).toJson());
    });
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse(const []));
    final store = await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    await tapOn(tester, find.widgetWithText(FilterChip, currentL10n.journeyBikeShare));

    final cards = find.byType(JourneyCard);
    expect(tester.widget<JourneyCard>(cards.at(1)).journey.type, 'bike_share');
    expect(tester.widget<JourneyCard>(cards.last).journey.type, 'non_pt_walk');

    await tapOn(tester, cards.at(1));
    await tapOn(tester, find.byTooltip(currentL10n.favoriteAdd));
    expect(store.values[DailyTrips.key], contains('Station Vélib'));

    await closeApp(tester);
  });

  testWidgets('a single option has no tag: nothing to tell it apart from', (tester) async {
    final backend = standardBackend();
    backend.on('GET', '/api/v2/journeys', (_) {
      final start = DateTime.now().toUtc().add(const Duration(minutes: 1));
      return FakeResponse(JourneyPlan(journeys: [journey([walk(start, 600)]).copyWith(type: 'best', tags: ['proposal'])]).toJson());
    });
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    expect(find.byType(JourneyCard), findsOneWidget);
    expect(find.text(currentL10n.journeyBest), findsNothing);

    await closeApp(tester);
  });

  testWidgets('a guest past the journey limit is offered to sign in', (tester) async {
    final backend = standardBackend();
    backend.on('GET', '/api/v2/journeys', (_) => FakeResponse.problem(429, detail: 'used up', code: 'guest_journey_limit'));
    await pumpApp(tester, backend);

    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    expect(find.text(currentL10n.errorGuestJourneyLimit), findsOneWidget);

    await tapOn(tester, find.text(currentL10n.signInAction));
    expect(find.text(currentL10n.continueWithGoogle), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('when to leave: to the minute, not by steps of five', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    final opened = DateTime.now();
    await tapOn(tester, find.text(currentL10n.nowShort));
    await tapOn(tester, find.text(currentL10n.timeLeaveAt));
    // Tomorrow: at :59 the minute wheel goes round to :00 of the same hour, a time passed that the search drops for now
    await tapOn(tester, find.text(currentL10n.timeTomorrowCapital));
    // The wheel starts on this minute; one row down is the next minute
    await tester.drag(find.bySemanticsLabel(currentL10n.timeMinutes), const Offset(0, -40));
    await settle(tester);
    await tapOn(tester, find.text(currentL10n.apply));

    final datetime = parisTime(DateTime.parse(backend.requestsTo('/api/v2/journeys').last.queryParameters['datetime'] as String));
    // The test may run across a minute
    expect(datetime.minute, anyOf((opened.minute + 1) % 60, (opened.minute + 2) % 60));

    await closeApp(tester);
  });

  testWidgets('when to leave: the wheels turn with a mouse too (desktop, web): drag, wheel, click', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    await tapOn(tester, find.text(currentL10n.nowShort));
    await tapOn(tester, find.text(currentL10n.timeLeaveAt));
    // Tomorrow: from :58 the minute wheel goes round to :00 of the same hour, a time passed that the search drops for now
    await tapOn(tester, find.text(currentL10n.timeTomorrowCapital));
    final minutes = find.bySemanticsLabel(currentL10n.timeMinutes);
    // The minute the sheet says, "Partir à 08:07 aujourd'hui"
    int shown() {
      final summary = find.textContaining(RegExp('^${currentL10n.timeLeaveAt} \\d\\d:\\d\\d')).evaluate().map((e) => (e.widget as Text).data!).single;
      return int.parse(RegExp(r'\d\d:(\d\d)').firstMatch(summary)!.group(1)!);
    }
    final start = shown();

    // Dragged with the mouse: one row up is the next minute
    await tester.drag(minutes, const Offset(0, -40), kind: PointerDeviceKind.mouse);
    await settle(tester);
    expect(shown(), (start + 1) % 60);
    // One notch of the wheel down: one minute more, whatever the notch's size (100 px in Chrome)
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(tester.getCenter(minutes)));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
    await settle(tester);
    expect(shown(), (start + 2) % 60);
    // And back up
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -100)));
    await settle(tester);
    expect(shown(), (start + 1) % 60);
    // A click on a row: that one, here the one under the band
    await tester.tapAt(tester.getCenter(minutes) + const Offset(0, 40), kind: PointerDeviceKind.mouse);
    await settle(tester);
    expect(shown(), (start + 2) % 60);
    await tapOn(tester, find.text(currentL10n.apply));

    final datetime = parisTime(DateTime.parse(backend.requestsTo('/api/v2/journeys').last.queryParameters['datetime'] as String));
    expect(datetime.minute, (start + 2) % 60);

    await closeApp(tester);
  });

  testWidgets('when to leave: arrive by tomorrow at a time, in one sheet and one button', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    await tapOn(tester, find.text(currentL10n.nowShort));
    expect(find.text(currentL10n.timeSheetTitle), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.timeArriveBy));
    await tapOn(tester, find.text(currentL10n.timeTomorrowCapital));
    // The time the sheet says, a clock's in Paris
    final said = tester.widget<Text>(find.textContaining(' ${currentL10n.tomorrow}')).data!;
    await tapOn(tester, find.text(currentL10n.apply));

    final request = backend.requestsTo('/api/v2/journeys').last.queryParameters;
    expect(request['arriveBy'], isTrue);
    final datetime = parisTime(DateTime.parse(request['datetime'] as String));
    final tomorrow = parisTime(DateTime.now()).add(const Duration(days: 1));
    expect(said, contains(' ${'${datetime.hour}'.padLeft(2, '0')}:${'${datetime.minute}'.padLeft(2, '0')} '));
    expect((datetime.year, datetime.month, datetime.day), (tomorrow.year, tomorrow.month, tomorrow.day));

    await closeApp(tester);
  });

  testWidgets('when to leave: the hour turned by a screen reader, and by the keyboard', (tester) async {
    final semantics = tester.ensureSemantics();
    final backend = standardBackend();
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    await tapOn(tester, find.text(currentL10n.nowShort));
    // "Partir à" with the keyboard alone: the first choice, then the next one
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);

    SemanticsNode hours() => tester.getSemantics(find.bySemanticsLabel(currentL10n.timeHours));
    final before = int.parse(hours().value);
    // One control with its value, not a list of 24 numbers
    expect(hours().childrenCount, 0);
    tester.semantics.increase(find.semantics.byLabel(currentL10n.timeHours));
    await settle(tester);
    expect(int.parse(hours().value), (before + 1) % 24);

    // The day's chips, then the hours: the arrows turn the wheel focused
    final wheel = find.ancestor(of: find.byType(ListWheelScrollView).first, matching: find.byType(FocusableActionDetector)).first;
    for (var i = 0; i < 12 && !Focus.of(tester.element(find.descendant(of: wheel, matching: find.byType(DecoratedBox)).first)).hasPrimaryFocus; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(tester);
    expect(int.parse(hours().value), (before - 1) % 24);

    // Typed: 1847, going on from the hours to the minutes by itself
    SemanticsNode minutes() => tester.getSemantics(find.bySemanticsLabel(currentL10n.timeMinutes));
    Future<void> type(String digits) async {
      for (final digit in digits.split('')) {
        await tester.sendKeyEvent(LogicalKeyboardKey(digit.codeUnitAt(0)), character: digit);
        await tester.pump();
      }
    }

    await type('1847');
    expect((hours().value, minutes().value), ('18', '47'));
    // On the minutes still: 7 alone is 07 at once, a digit then waits a second for the next one
    await type('705');
    expect(minutes().value, '05');
    await type('3');
    await tester.pump(const Duration(milliseconds: 1100));
    await type('2');
    expect(minutes().value, '02');

    await closeApp(tester);
    semantics.dispose();
  });

  testWidgets('when to leave: "Arriver à" from now proposes half an hour later', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    await tapOn(tester, find.text(currentL10n.nowShort));
    await tapOn(tester, find.text(currentL10n.timeArriveBy));
    final proposed = DateTime.now().add(const Duration(minutes: 30));
    // To the minute it was opened at (a minute may turn meanwhile); tomorrow from 23:30
    expect(
      find.byWidgetPredicate((widget) =>
          widget is Text &&
          [proposed, proposed.subtract(const Duration(minutes: 1))].any((time) =>
              widget.data ==
              currentL10n.timeSummaryArrive(
                  formatClock(time.toUtc()), parisTime(time).day == parisTime(DateTime.now()).day ? currentL10n.today : currentL10n.tomorrow))),
      findsOneWidget,
    );
    await tapOn(tester, find.text(currentL10n.apply));
    final request = backend.requestsTo('/api/v2/journeys').last.queryParameters;
    expect(request['arriveBy'], isTrue);
    expect(DateTime.parse(request['datetime'] as String).difference(DateTime.now()).inMinutes, inInclusiveRange(28, 30));

    await closeApp(tester);
  });

  testWidgets('a time already passed goes back to now: no options that left already, never "Partez maintenant" for them',
      (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    // Arriving by a quarter of an hour ago, as a time chosen a while ago and kept: the search leaves now
    final router = GoRouter.of(tester.element(find.byType(JourneyCard).first));
    router.replace(Routes.journey(JourneyRequest(
      from: const JourneyPlace.currentLocation(),
      to: JourneyPlace.stopArea(name: gareDeLyon.name, id: gareDeLyon.id),
      datetime: DateTime.now().subtract(const Duration(minutes: 15)),
      arriveBy: true,
    )));
    await settle(tester);
    final request = backend.requestsTo('/api/v2/journeys').last.queryParameters;
    expect(request['datetime'], isNull);
    expect(request['arriveBy'], isNot(isTrue));
    expect(find.text(currentL10n.nowShort), findsOneWidget);

    // Chosen in the sheet: the same. Yesterday at this time, passed at any hour: just after midnight no earlier time
    // is left today (the hour wheel loops, 00 back to 23 is late tonight)
    await tapOn(tester, find.text(currentL10n.nowShort));
    await tapOn(tester, find.text(currentL10n.timeLeaveAt));
    await tapOn(tester, find.text(currentL10n.otherDate));
    final now = parisTime(DateTime.now());
    final yesterday = DateTime.utc(now.year, now.month, now.day - 1);
    final calendar = find.byType(CalendarDatePicker);
    final localizations = MaterialLocalizations.of(tester.element(calendar));
    if (yesterday.month != now.month) {
      await tapOn(tester, find.byTooltip(localizations.previousMonthTooltip));
    }
    await tapOn(tester, find.descendant(of: calendar, matching: find.text(localizations.formatDecimal(yesterday.day))));
    await tapOn(tester, find.text(localizations.okButtonLabel));
    // On the day chip and in the summary
    expect(find.textContaining(DateFormat.MMMEd(currentL10n.localeName).format(yesterday)), findsNWidgets(2));
    await tapOn(tester, find.text(currentL10n.apply));
    expect(backend.requestsTo('/api/v2/journeys').last.queryParameters['datetime'], isNull);

    await closeApp(tester);
  });

  testWidgets('no journey at this time: an hour later in one tap', (tester) async {
    final backend = standardBackend();
    backend.on('GET', '/api/v2/journeys', (_) => FakeResponse(const JourneyPlan(journeys: []).toJson()));
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));

    expect(find.text(currentL10n.noJourneyFound), findsOneWidget);
    // An hour before now is passed: not offered, it would search the same again
    expect(find.text(currentL10n.journeyEarlier), findsNothing);
    await tapOn(tester, find.text(currentL10n.journeyLater));
    final datetime = DateTime.parse(backend.requestsTo('/api/v2/journeys').last.queryParameters['datetime'] as String);
    expect(datetime.difference(DateTime.now()).inMinutes, inInclusiveRange(55, 61));
    // Nothing avoided: not offered
    expect(find.text(currentL10n.searchEveryMode), findsNothing);
    // An hour later still: back to it with "Plus tôt"
    await tapOn(tester, find.text(currentL10n.journeyLater));
    await tapOn(tester, find.text(currentL10n.journeyEarlier));
    expect(DateTime.parse(backend.requestsTo('/api/v2/journeys').last.queryParameters['datetime'] as String), datetime);

    await closeApp(tester);
  });

  testWidgets('no journey, a large text on a small phone: an hour earlier or later both within reach', (tester) async {
    final backend = standardBackend();
    backend.on('GET', '/api/v2/journeys', (_) => FakeResponse(const JourneyPlan(journeys: []).toJson()));
    await pumpApp(tester, backend, size: const Size(320, 640), textScaler: const TextScaler.linear(1.8));
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerProvider).push(Routes.journey(JourneyRequest(
          from: JourneyPlace.stopArea(name: chatelet.name, id: chatelet.id, lat: chatelet.lat, lon: chatelet.lon),
          to: JourneyPlace.stopArea(name: nation.name, id: nation.id, lat: nation.lat, lon: nation.lon),
          datetime: DateTime.now().add(const Duration(hours: 5)),
        )));
    await settle(tester);
    // An overflow would fail the test
    expect(tester.getRect(find.text(currentL10n.journeyEarlier)).left, greaterThan(0));
    expect(tester.getRect(find.text(currentL10n.journeyLater)).right, lessThan(320));
    await closeApp(tester);
  });

  testWidgets('no journey with modes avoided: searched again with every mode in one tap', (tester) async {
    final backend = standardBackend();
    backend.on('GET', '/api/v2/journeys', (_) => FakeResponse(const JourneyPlan(journeys: []).toJson()));
    await pumpApp(tester, backend);
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerProvider).push(Routes.journey(JourneyRequest(
          from: JourneyPlace.stopArea(name: chatelet.name, id: chatelet.id, lat: chatelet.lat, lon: chatelet.lon),
          to: JourneyPlace.stopArea(name: nation.name, id: nation.id, lat: nation.lat, lon: nation.lon),
        ).withKind(ModeKind.metro, false)));
    await settle(tester);
    expect(backend.requestsTo('/api/v2/journeys').last.queryParameters['modes'], isNotNull);

    await tapOn(tester, find.text(currentL10n.searchEveryMode));

    expect(backend.requestsTo('/api/v2/journeys').last.queryParameters['modes'], isNull);
    expect(find.text(currentL10n.searchEveryMode), findsNothing);
    await closeApp(tester);
  });
}

/// GO started from the detail: its state as the controller makes it, without GPS; [later] moves it to a later departure
class _FollowingGo extends GoController {
  var starts = 0;

  /// The steps a departure was chosen for by the user
  final chosen = <int>[];

  @override
  Future<void> choose(int step, Ride ride, {bool retained = false, bool cancelled = false, bool byUser = false}) async {
    if (byUser) {
      chosen.add(step);
    }
  }

  @override
  GoState? build() => null;

  @override
  void start(JourneyOption journey, JourneyRequest? request) {
    starts++;
    state = GoState(
      tracker: GoTracker(journey),
      request: request ?? const JourneyRequest(),
      progress: GoProgress(step: 0, phase: GoPhase.moving, lastFixAt: DateTime.now()),
      startedAt: DateTime.now(),
      plannedArrival: journey.arrival,
    );
  }

  void later(Duration by) {
    final current = state!;
    final journey = current.journey;
    final moved = journey.copyWith(departure: journey.departure.add(by), arrival: journey.arrival.add(by), sections: [
      for (final section in journey.sections) section.copyWith(departure: section.departure.add(by), arrival: section.arrival.add(by)),
    ]);
    state = current.copyWith(tracker: GoTracker(moved));
  }
}

/// No notification nor screen kept on in the tests
class _NoLiveJourney implements LiveJourney {
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}
