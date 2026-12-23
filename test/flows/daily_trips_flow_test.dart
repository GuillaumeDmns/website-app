import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/platform/live_journey.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/location/location_providers.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/features/daily_trips/daily_trip_widgets.dart';
import 'package:website_app/features/daily_trips/daily_trips.dart';
import 'package:website_app/features/go/go_controller.dart';
import 'package:website_app/features/go/go_tracker.dart';
import 'package:go_router/go_router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/features/go/go_screen.dart';
import 'package:website_app/features/go/go_state.dart';
import 'package:website_app/features/journey/journey_detail_screen.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/features/journey/widgets/journey_card.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/android_text_scaler.dart';
import '../support/fake_backend.dart';
import '../support/memory_store.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// Daily trips: saved from a journey, then on the home page with their next departures and the last metro
void main() {
  final work = Favorite(id: -1, kind: FavoriteKind.work, label: 'Bureau', lat: nation.lat, lon: nation.lon);

  testWidgets('a large text on a small phone: the times at the station under its name, in the card', (tester) async {
    final saved = DateTime.utc(2026, 10, 7, 7);
    final trip = DailyTrip.of(
      journey([walk(saved, 300), transit(saved.add(const Duration(minutes: 5)), 480)]),
      const JourneyRequest(
        from: JourneyPlace.point(name: '10 Rue de Rivoli', lat: 48.86, lon: 2.34),
        to: JourneyPlace.point(name: 'Bureau', lat: 48.8484, lon: 2.3959),
      ),
      now: saved,
    );
    await pumpApp(
      tester,
      standardBackend(),
      store: MemoryStore({
        DailyTrips.key: [trip.toJson()],
      }),
      size: const Size(320, 640),
      textScaler: const AndroidTextScaler(),
    );
    await scrollTo(tester, find.byType(DailyTripCard));
    // Beside the name, they ran out of the card
    final times = find.descendant(
      of: find.byType(DailyTripCard),
      matching: find.textContaining(RegExp(r'^\d\d:\d\d\u00a0· \d\d:\d\d'), findRichText: true),
    );
    expect(times, findsWidgets);
    expect(tester.getRect(times.first).right, lessThanOrEqualTo(tester.getRect(find.byType(DailyTripCard)).right));
    await closeApp(tester);
  });

  testWidgets('a daily trip shows when to leave, its next departures and the last metro', (tester) async {
    final backend = standardBackend();
    final saved = DateTime.utc(2026, 10, 7, 7);
    final trip = DailyTrip.of(
      journey([walk(saved, 300), transit(saved.add(const Duration(minutes: 5)), 480)]),
      const JourneyRequest(
        from: JourneyPlace.point(name: '10 Rue de Rivoli', lat: 48.86, lon: 2.34),
        to: JourneyPlace.point(name: 'Bureau', lat: 48.8484, lon: 2.3959),
      ),
      now: saved,
    );
    final store = MemoryStore({
      'favorites': [work.toJson()],
      DailyTrips.key: [trip.toJson()],
    });
    // At work already: no suggestion to go there, whatever the time, so the trip stays under "Mes trajets"
    await pumpApp(tester, backend, store: store, position: LatLng(nation.lat, nation.lon));

    // At work: the trip shown the way that leaves from here (audit H1), the way back on the same line
    await scrollTo(tester, find.byType(DailyTripCard));
    expect(find.text(currentL10n.dailyTripName(currentL10n.work, '10 Rue de Rivoli')), findsOneWidget);
    expect(backend.requestsTo('/api/v2/lines/C01371/rides').last.queryParameters, containsPair('from', 'IDFM:70003'));

    // Turned to the way there: named after the saved places, timed from the métro's departures. Not where it starts:
    // its time, never "Dans 7 min" for a departure out of reach
    await tapOn(tester, find.byTooltip(currentL10n.dailyTripReverse));
    expect(find.text(currentL10n.dailyTripsTitle), findsOneWidget);
    expect(find.text(currentL10n.dailyTripName('10 Rue de Rivoli', currentL10n.work)), findsOneWidget);
    expect(find.textContaining(RegExp(r'^Dans \d+\u00a0min$')), findsNothing);
    // The times at the station: the métro's next departures from Châtelet, to know when to leave without a sum
    expect(find.bySemanticsLabel(RegExp('${RegExp.escape(currentL10n.dailyTripAtStop('Châtelet', ''))}\\d\\d:\\d\\d')), findsOneWidget);
    // Another trip can be added from the title
    expect(find.byTooltip(currentL10n.dailyTripAdd), findsOneWidget);
    // The last métro within the hour: when to leave at the latest is the main information
    expect(find.textContaining(currentL10n.leaveBefore('').trim()), findsOneWidget);
    expect(backend.requestsTo('/api/v2/lines/C01371/rides').last.queryParameters, containsPair('to', 'IDFM:70003'));
    expect(backend.requestsTo('/api/v2/journeys'), isEmpty);
    // The last métro in 40 min, 5 min from the start
    final last = backend.requestsTo('/api/v2/lines/C01371/rides/span');
    expect(last.map((request) => request.queryParameters['from']), contains('IDFM:70001'));
    expect(find.textContaining(currentL10n.lastRideOf(currentL10n.modeNounMetro, '1', '')), findsOneWidget);

    // The way back again
    await tapOn(tester, find.byTooltip(currentL10n.dailyTripReverse));
    expect(find.text(currentL10n.dailyTripName(currentL10n.work, '10 Rue de Rivoli')), findsOneWidget);

    // Opened, it is the detail of its next departure, already saved: taken out of the trips
    await tapOn(tester, find.text(currentL10n.dailyTripName(currentL10n.work, '10 Rue de Rivoli')));
    await tapOn(tester, find.byTooltip(currentL10n.favoriteRemove));
    expect(find.text(currentL10n.favoriteRemovedNamed(currentL10n.dailyTripName(currentL10n.work, '10 Rue de Rivoli'))), findsOneWidget);
    expect(store.values[DailyTrips.key], '[]');
    // A slip of the finger: one tap puts it back
    await tapOn(tester, find.text(currentL10n.undo));
    expect(store.values[DailyTrips.key], isNot('[]'));
    expect(find.byTooltip(currentL10n.favoriteRemove), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('at home, the trip saved from home leaves from home with "Dans N min"; elsewhere, only its time (§10)',
      (tester) async {
    final home = Favorite(id: -2, kind: FavoriteKind.home, label: '10 Rue de Rivoli', lat: 48.86, lon: 2.34);
    final saved = DateTime.utc(2026, 10, 7, 7);
    final trip = DailyTrip.of(
      journey([walk(saved, 300), transit(saved.add(const Duration(minutes: 5)), 480)]),
      const JourneyRequest(
        from: JourneyPlace.point(name: '10 Rue de Rivoli', lat: 48.86, lon: 2.34),
        to: JourneyPlace.point(name: 'Bureau', lat: 48.8484, lon: 2.3959),
      ),
      now: saved,
    );
    final store = MemoryStore({'favorites': [home.toJson(), work.toJson()], DailyTrips.key: [trip.toJson()]});
    final leaveIn = find.textContaining(RegExp('^(Dans \\d+\u00a0min|${currentL10n.leaveNowShort})\$'));
    // At 1 p.m. whatever the time the test runs at: no trip suggested then (the way to work in the morning, home in the
    // evening, would be that card, under its heading rather than its name), the métro leaving 7, 12 and 17 min later
    // and running all night (no last one to leave before)
    final midday = todayAt(13);
    final clock = [nowProvider.overrideWith((ref) => Stream.value(midday))];
    FakeBackend backend() => standardBackend()
      ..on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
            for (final minutes in [7, 12, 17]) ride(midday.add(Duration(minutes: minutes)).toUtc()).toJson(),
          ]))
      ..on('GET', '/api/v2/lines/*/rides/span', (_) => FakeResponse(const RideSpan().toJson()));

    await pumpApp(tester, backend(), store: store, position: const LatLng(48.8601, 2.3402), overrides: clock);
    await scrollTo(tester, find.byType(DailyTripCard));
    expect(find.text(currentL10n.dailyTripName(currentL10n.home, currentL10n.work)), findsOneWidget);
    expect(find.descendant(of: find.byType(DailyTripCard), matching: leaveIn), findsOneWidget);
    await closeApp(tester);

    // Somewhere else (the Étoile): the time of its next departure, nothing to leave for in minutes
    await pumpApp(tester, backend(), store: store, position: const LatLng(48.8738, 2.2950), overrides: clock);
    await scrollTo(tester, find.byType(DailyTripCard));
    expect(find.descendant(of: find.byType(DailyTripCard), matching: leaveIn), findsNothing);
    expect(find.descendant(of: find.byType(DailyTripCard), matching: find.textContaining(currentL10n.departureAtTime(''))), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('without a known departure, a trip gives no time: unknown, none left, still loading', (tester) async {
    final saved = DateTime.utc(2026, 10, 7, 7);
    final trip = DailyTrip.of(
      journey([walk(saved, 300), transit(saved.add(const Duration(minutes: 5)), 480)]),
      const JourneyRequest(
        from: JourneyPlace.point(name: '10 Rue de Rivoli', lat: 48.86, lon: 2.34),
        to: JourneyPlace.point(name: 'Bureau', lat: 48.8484, lon: 2.3959),
      ),
      now: saved,
    );
    final midday = DateTime.now().copyWith(hour: 13, minute: 0);
    final card = find.byType(DailyTripCard);
    Future<FakeBackend> open(FakeResponse Function() rides) async {
      final backend = standardBackend()
        ..on('GET', '/api/v2/lines/*/rides', (_) => rides())
        ..on('GET', '/api/v2/lines/*/rides/span', (_) => FakeResponse(const RideSpan().toJson()));
      await pumpApp(tester, backend, store: MemoryStore({DailyTrips.key: [trip.toJson()]}), position: const LatLng(48.8601, 2.3402), overrides: [
        nowProvider.overrideWith((ref) => Stream.value(midday)),
      ]);
      await scrollTo(tester, card);
      return backend;
    }

    void noTime() {
      final texts = find.descendant(of: card, matching: find.byType(RichText));
      for (final text in tester.widgetList<RichText>(texts)) {
        expect(text.text.toPlainText(), isNot(matches(RegExp(r'\d\d:\d\d|^Dans '))));
      }
    }

    for (final failure in [const FakeResponse.unreachable(), FakeResponse.problem(503)]) {
      await open(() => failure);
      noTime();
      expect(find.descendant(of: card, matching: find.text(currentL10n.dailyTripNoTimes)), findsOneWidget);
      // Its lines and its usual duration stay
      expect(find.descendant(of: card, matching: find.byType(LineBadge)), findsOneWidget);
      expect(find.descendant(of: card, matching: find.textContaining('13')), findsOneWidget);
      await closeApp(tester);
    }

    await open(() => const FakeResponse([]));
    noTime();
    expect(find.descendant(of: card, matching: find.text(currentL10n.widgetNoDeparture)), findsOneWidget);
    // GO on no departure: the trip's detail, where the others can be looked for
    await tapOn(tester, find.descendant(of: card, matching: find.widgetWithText(FilledButton, currentL10n.go)));
    expect(find.byType(GoScreen), findsNothing);
    expect(find.byType(JourneyDetailScreen), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('a Vélib trip: it leaves now, with the bikes at the station it starts from', (tester) async {
    final backend = standardBackend();
    final saved = DateTime.utc(2026, 10, 7, 7);
    final trip = DailyTrip.of(
      journey([
        walk(saved, 180),
        JourneySection(
          kind: SectionKind.bike,
          departure: saved.add(const Duration(minutes: 3)),
          arrival: saved.add(const Duration(minutes: 24)),
          duration: 1260,
          from: const JourneyPoint(name: 'Station Vélib Châtelet - Rivoli', lat: 48.859, lon: 2.348),
          to: const JourneyPoint(name: 'Station Vélib Nation', lat: 48.848, lon: 2.395),
        ),
        walk(saved.add(const Duration(minutes: 24)), 120),
      ]).copyWith(type: 'bike_share'),
      const JourneyRequest(
        from: JourneyPlace.point(name: '10 Rue de Rivoli', lat: 48.86, lon: 2.34),
        to: JourneyPlace.point(name: 'Bureau', lat: 48.8484, lon: 2.3959),
      ),
      now: saved,
    );
    final store = MemoryStore({
      'favorites': [work.toJson()],
      DailyTrips.key: [trip.toJson()],
    });
    await pumpApp(tester, backend, store: store, position: LatLng(nation.lat, nation.lon));

    await scrollTo(tester, find.byType(DailyTripCard));
    final card = find.byType(DailyTripCard);
    expect(find.descendant(of: card, matching: find.text(currentL10n.leaveNowShort)), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('Châtelet - Rivoli')), findsOneWidget);
    expect(backend.requestsTo('/api/v2/journeys'), isEmpty);

    await closeApp(tester);
  });

  testWidgets('GO starts on the next departure of a daily trip, without a search', (tester) async {
    final saved = DateTime.utc(2026, 10, 7, 7);
    final trip = DailyTrip.of(
      journey([walk(saved, 300), transit(saved.add(const Duration(minutes: 5)), 480)]),
      const JourneyRequest(
        from: JourneyPlace.point(name: '10 Rue de Rivoli', lat: 48.86, lon: 2.34),
        to: JourneyPlace.point(name: 'Bureau', lat: 48.8484, lon: 2.3959),
      ),
      now: saved,
    );
    final go = _StartedGo();
    final backend = standardBackend();
    await pumpApp(tester, backend, store: MemoryStore({DailyTrips.key: [trip.toJson()]}), overrides: [
      goControllerProvider.overrideWith(() => go),
    ]);

    await scrollTo(tester, find.widgetWithText(FilledButton, currentL10n.go));
    await tapOn(tester, find.widgetWithText(FilledButton, currentL10n.go));

    // The métro in 7 min, not the one saved a few days ago
    expect(go.started?.rides.single.departure.isAfter(DateTime.now().toUtc()), isTrue);
    expect(find.byType(GoScreen), findsOneWidget);
    expect(backend.requestsTo('/api/v2/journeys'), isEmpty);

    await closeApp(tester);
  });

  testWidgets('GO following a journey: a card\'s GO takes it up again as it is, or asks before replacing it by another trip',
      (tester) async {
    final saved = DateTime.utc(2026, 10, 7, 7);
    const from = JourneyPlace.point(name: '10 Rue de Rivoli', lat: 48.86, lon: 2.34);
    DailyTrip tripBy(LineSummary line, String to, StopAreaSummary stop) => DailyTrip.of(
          journey([walk(saved, 300), transit(saved.add(const Duration(minutes: 5)), 480, line: line, to: stop)]),
          JourneyRequest(from: from, to: JourneyPlace.point(name: to, lat: stop.lat, lon: stop.lon)),
          now: saved,
        );
    final go = _FollowingGo();
    await pumpApp(tester, standardBackend(), store: MemoryStore({
      DailyTrips.key: [tripBy(metro1, 'Bureau', nation).toJson(), tripBy(rerA, 'Piscine', gareDeLyon).toJson()],
    }), overrides: [
      goControllerProvider.overrideWith(() => go),
      liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
    ]);
    // GO of the card of the trip by [line]
    Future<void> tapGo(LineSummary line) async {
      final button = find.descendant(
        of: find.byWidgetPredicate((widget) => widget is DailyTripCard && widget.trip.journey.rides.single.line?.id == line.id),
        matching: find.widgetWithText(FilledButton, currentL10n.go),
      );
      await scrollTo(tester, button);
      await tapOn(tester, button);
    }

    // GO on the RER's trip, on board, then home again
    await tapGo(rerA);
    expect(go.starts, 1);
    go.onBoard();
    final followed = go.state!;
    await tapOn(tester, find.byTooltip(currentL10n.back).first);
    expect(find.byType(GoScreen), findsNothing);

    // Another trip's GO: asked first; given up, GO goes on with its own
    await tapGo(metro1);
    expect(find.text(currentL10n.goReplaceQuestion), findsOneWidget);
    await tapOn(tester, find.widgetWithText(TextButton, 'Annuler'));
    expect(go.starts, 1);
    expect(go.state, same(followed));
    expect(find.byType(GoScreen), findsNothing);

    // Its own: GO opened where it is, never started over
    await tapGo(rerA);
    expect(find.text(currentL10n.goReplaceQuestion), findsNothing);
    expect(find.byType(GoScreen), findsOneWidget);
    expect(go.starts, 1);
    expect(go.state, same(followed));
    await tapOn(tester, find.byTooltip(currentL10n.back).first);

    // Replaced once the user says so
    await tapGo(metro1);
    await tapOn(tester, find.text(currentL10n.goReplace));
    expect(go.starts, 2);
    expect(go.state!.journey.rides.single.line?.id, metro1.id);
    expect(find.byType(GoScreen), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets("without any trip, the trips' block added offers to add one: the journey search", (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);

    // A new user's home page has no trips' block: it is added from "Modifier l'accueil"
    expect(find.text(currentL10n.dailyTripAdd), findsNothing);
    await scrollTo(tester, find.text(currentL10n.homeEdit));
    await tapOn(tester, find.text(currentL10n.homeEdit));
    await tapOn(tester, find.text(currentL10n.dailyTripsTitle));
    await tapOn(tester, find.byTooltip(currentL10n.back));
    expect(find.text(currentL10n.dailyTripsTitle), findsNothing);
    await tapOn(tester, find.text(currentL10n.dailyTripAdd));
    // From here, the destination left to choose
    expect(find.text(currentL10n.chooseFromTo), findsOneWidget);
    expect(find.text(currentL10n.myLocation), findsOneWidget);
    expect(backend.requestsTo('/api/v2/journeys'), isEmpty);

    await closeApp(tester);
  });

  testWidgets('home and work saved: the commute is chosen once, then followed', (tester) async {
    final backend = standardBackend();
    final home = Favorite(id: -2, kind: FavoriteKind.home, label: '10 Rue de Rivoli', lat: 48.86, lon: 2.34);
    final store = MemoryStore({
      'favorites': [home.toJson(), work.toJson()],
    });
    await pumpApp(tester, backend, store: store);

    // One line, without a title over it
    final shortcut = find.text(currentL10n.dailyTripSaveCommute(currentL10n.home, currentL10n.work));
    await scrollTo(tester, shortcut);
    expect(find.text(currentL10n.dailyTripsTitle), findsNothing);
    await tapOn(tester, shortcut);
    expect(backend.requestsTo('/api/v2/journeys').single.queryParameters, containsPair('from', '48.86,2.34'));
    await tapOn(tester, find.byType(JourneyCard));
    await tapOn(tester, find.byTooltip(currentL10n.favoriteAdd));
    expect(find.text(currentL10n.favoriteAddedNamed(currentL10n.dailyTripName(currentL10n.home, currentL10n.work))), findsOneWidget);
    expect(store.values[DailyTrips.key], contains('C01371'));

    // Back home: the trip instead of the invitation, without searching again
    await tapOn(tester, find.byTooltip(currentL10n.back));
    await tapOn(tester, find.byTooltip(currentL10n.back));
    await scrollTo(tester, find.byType(DailyTripCard));
    expect(shortcut, findsNothing);
    expect(find.byType(DailyTripCard), findsOneWidget);
    expect(backend.requestsTo('/api/v2/journeys'), hasLength(1));

    await closeApp(tester);
  });

  testWidgets('"Enregistrer le trajet": each option offers "Choisir ce trajet", which keeps it and goes back home (H2)',
      (tester) async {
    final backend = standardBackend();
    final home = Favorite(id: -2, kind: FavoriteKind.home, label: '10 Rue de Rivoli', lat: 48.86, lon: 2.34);
    final store = MemoryStore({'favorites': [home.toJson(), work.toJson()]});
    await pumpApp(tester, backend, store: store);

    final shortcut = find.text(currentL10n.dailyTripSaveCommute(currentL10n.home, currentL10n.work));
    await scrollTo(tester, shortcut);
    await tapOn(tester, shortcut);
    // What to do here, said; one button per option
    expect(find.text(currentL10n.dailyTripChooseHint), findsOneWidget);
    expect(find.text(currentL10n.dailyTripChoose), findsNWidgets(tester.widgetList(find.byType(JourneyCard)).length));
    // The search changed (the time), still to choose a trip
    await tapOn(tester, find.byTooltip(currentL10n.swap));
    expect(find.text(currentL10n.dailyTripChooseHint), findsOneWidget);
    await tapOn(tester, find.byTooltip(currentL10n.swap));

    await tapOn(tester, find.text(currentL10n.dailyTripChoose));
    expect(store.values[DailyTrips.key], contains('C01371'));
    expect(find.text(currentL10n.favoriteAddedNamed(currentL10n.dailyTripName(currentL10n.home, currentL10n.work))), findsOneWidget);
    // Back home, the trip there
    await scrollTo(tester, find.byType(DailyTripCard));
    expect(shortcut, findsNothing);

    // An ordinary search offers nothing of the kind
    GoRouter.of(tester.element(find.byType(Scaffold).first)).push(Routes.journey(JourneyRequest(
          from: const JourneyPlace.currentLocation(),
          to: JourneyPlace.stopArea(name: 'Nation', id: nation.id, lat: nation.lat, lon: nation.lon),
        )));
    await settle(tester);
    expect(find.byType(JourneyCard), findsWidgets);
    expect(find.text(currentL10n.dailyTripChoose), findsNothing);

    await closeApp(tester);
  });

  testWidgets('a ride among the last ones of the night says so in the journey detail', (tester) async {
    final backend = standardBackend();
    DateTime inMinutes(int minutes) => DateTime.now().toUtc().add(Duration(minutes: minutes));
    backend.on('GET', '/api/v2/lines/*/rides/span', (_) => FakeResponse(RideSpan(
          last: ScheduledRide(departure: inMinutes(15), arrival: inMinutes(23)),
          next: ScheduledRide(departure: inMinutes(300), arrival: inMinutes(308)),
        ).toJson()));
    await pumpApp(tester, backend);

    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    await tapOn(tester, find.byType(JourneyCard));

    expect(find.textContaining(currentL10n.lastRideOf(currentL10n.modeNounMetro, '1', '')), findsOneWidget);

    await closeApp(tester);
  });
}

/// GO without its system side (GPS, notification): records the journey started
class _StartedGo extends GoController {
  JourneyOption? started;

  @override
  GoState? build() => null;

  @override
  void start(JourneyOption journey, JourneyRequest? request) => started = journey;
}

/// GO without its system side: counts the journeys started, and keeps the one followed
class _FollowingGo extends GoController {
  var starts = 0;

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

  /// The user on the first ride, the second step
  void onBoard() => state = state!.copyWith(progress: GoProgress(step: 1, phase: GoPhase.onBoard, lastFixAt: DateTime.now()));
}

/// No notification nor screen kept on in the tests
class _NoLiveJourney implements LiveJourney {
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}
