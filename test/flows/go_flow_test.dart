import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/features/stops/stop_screen.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/app/theme.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/core/utils/geo.dart';
import 'package:website_app/core/platform/live_journey.dart';
import 'package:website_app/features/journey/journey_labels.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/features/go/go_controller.dart';
import 'package:website_app/features/go/go_instruction.dart';
import 'package:website_app/features/go/go_screen.dart';
import 'package:website_app/features/go/go_state.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/features/go/go_tracker.dart';
import 'package:website_app/features/go/widgets/go_card_parts.dart';
import 'package:website_app/features/go/widgets/go_departures_card.dart';
import 'package:website_app/features/go/widgets/go_exit_card.dart';
import 'package:website_app/features/go/widgets/go_ride_card.dart';
import 'package:website_app/features/go/widgets/go_walk_card.dart';
import 'package:website_app/features/go/widgets/go_top_bar.dart';
import 'package:website_app/features/journey/widgets/ride_departures.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/features/journey/journey_screen.dart';
import 'package:website_app/core/platform/go_system.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/fake_backend.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// A journey followed in GO mode at its different moments: the controller is replaced by one holding the state (no
/// GPS in tests), the screens are the app's
class _FollowedJourney extends GoController {
  _FollowedJourney(this.initial);

  final GoState initial;

  @override
  GoState? build() => initial;

  void show(GoState next) => state = next;
}

void main() {
  late DateTime now;
  DateTime inMinutes(int minutes) => now.add(Duration(minutes: minutes));

  // Walk 4 min to Châtelet (two turns), metro 1 in 6 min to Nation through Gare de Lyon, walk 3 min: its cards are the
  // walk, the metro's departures, the metro, getting out at Nation, the walk, the arrival
  JourneyOption newPlan() => journey([
    walk(inMinutes(0), 240).copyWith(length: 500, steps: const [
      WalkStep(instruction: "Marchez vers l'est sur Rue de Rivoli", length: 300, offset: 0),
      WalkStep(instruction: 'Tournez à gauche sur Rue des Halles', length: 200, offset: 300, direction: -90, name: 'Rue des Halles'),
    ]),
    transit(inMinutes(6), 480, via: [gareDeLyon]).copyWith(boardingPositions: ['front']),
    walk(inMinutes(14), 180, from: point(nation), to: const JourneyPoint(name: 'Cours de Vincennes', lat: 48.8475, lon: 2.4000)),
  ]);
  late JourneyOption plan;
  late GoTracker tracker;
  // From now for each test: the file takes minutes on a busy machine, and the ride would have left meanwhile
  setUp(() {
    now = DateTime.now().toUtc();
    plan = newPlan();
    tracker = GoTracker(plan);
  });

  GoState followed(GoProgress progress, {LatLng? position, JourneyRequest request = const JourneyRequest()}) => GoState(
        tracker: tracker,
        request: request,
        progress: progress.copyWith(lastFixAt: DateTime.now()),
        startedAt: now,
        plannedArrival: plan.arrival,
        position: position,
      );

  Future<ProviderContainer> openGo(WidgetTester tester, GoState state, {FakeBackend? backend, Size size = const Size(412, 915)}) async {
    await pumpApp(tester, backend ?? standardBackend(), size: size, overrides: [
      goControllerProvider.overrideWith(() => _FollowedJourney(state)),
      liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
    ]);
    // The bar over the map opens GO
    await tapOn(tester, find.text(currentL10n.go).first);
    expect(find.byType(GoScreen), findsOneWidget);
    return ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
  }

  Future<void> swipe(WidgetTester tester, {int cards = 1, bool back = false}) async {
    for (var card = 0; card < cards; card++) {
      await tester.drag(find.byType(PageView), Offset(back ? 300 : -300, 0));
      await settle(tester);
    }
  }

  testWidgets("on board from the start (\"Je suis à bord\"): the ride's first stop isn't said the user's", (tester) async {
    for (final (type, said) in [(null, findsOneWidget), (aboardJourneyType, findsNothing)]) {
      final state = followed(const GoProgress(step: 1, phase: GoPhase.onBoard, stopIndex: 0));
      await openGo(tester, state.copyWith(tracker: GoTracker(plan.copyWith(type: type))));
      expect(find.descendant(of: find.byType(GoRideCard), matching: find.textContaining(currentL10n.rideYourStop)), said);
      await closeApp(tester);
    }
  });

  testWidgets('walking: where to and how long, the time to spare, the next turn first and named on the map', (tester) async {
    final along = tracker.steps.first.line.length * 260 / 500;
    final container =
        await openGo(tester, followed(GoProgress(step: 0, phase: GoPhase.moving, along: along), position: LatLng(chatelet.lat, chatelet.lon)));

    // Like Citymapper: the controls over the map, no banner; the card says where to
    expect(find.byTooltip(currentL10n.goStop), findsOneWidget);
    expect(find.byTooltip(currentL10n.goMute), findsOneWidget);
    expect(find.byTooltip(currentL10n.goKeepScreenOn), findsOneWidget);
    expect(find.text(currentL10n.goCorrect), findsNothing);
    expect(find.text(currentL10n.goVerbTo(currentL10n.goVerbWalk, 'Châtelet')), findsOneWidget);
    expect(find.textContaining("d'avance sur le Métro 1 de"), findsOneWidget);
    // The turns from the next one: the start of the walk is behind
    expect(find.text('Tournez à gauche sur Rue des Halles'), findsOneWidget);
    expect(find.text("Marchez vers l'est sur Rue de Rivoli"), findsNothing);
    expect(find.text(currentL10n.goNoGps), findsNothing);
    // The next turn named on the map, where it is
    final overlay = container.read(mapOverlaysProvider)[Routes.go]!;
    expect(overlay.pins.map((pin) => pin.label), contains('${currentL10n.goTurnLeft} · Rue des Halles'));
    expect(overlay.follow, isNotNull);

    await closeApp(tester);
  });

  testWidgets('lowered as far as it goes, the sheet comes up again from what is left of it (the dots, its header)',
      (tester) async {
    await openGo(tester, followed(const GoProgress(step: 0, phase: GoPhase.moving), position: LatLng(chatelet.lat, chatelet.lon)));
    double sheetTop() => tester
        .getTopLeft(find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Material)).first)
        .dy;

    // Lowered by its handle: GO's lowest, the map nearly whole
    await tester.dragFrom(Offset(206, sheetTop() + 11), const Offset(0, 900));
    await settle(tester);
    final lowest = sheetTop();
    expect(lowest, closeTo(915 - 84, 2));

    // Swiped up under the handle (the dots, not the card's scrolled content): the sheet comes up
    await tester.dragFrom(Offset(206, lowest + 40), const Offset(0, -300));
    await settle(tester);
    expect(sheetTop(), lessThan(lowest - 200));

    await closeApp(tester);
  });

  testWidgets('what the system holds back from GO is said on its page, one tap from its settings', (tester) async {
    final checks = _SystemChecks(GoSystemIssue.approximateLocation);
    await pumpApp(tester, standardBackend(), overrides: [
      goControllerProvider.overrideWith(() => _FollowedJourney(followed(const GoProgress(step: 0, phase: GoPhase.moving)))),
      liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
      goSystemChecksProvider.overrideWithValue(checks),
    ]);
    await tapOn(tester, find.text(currentL10n.go).first);
    expect(find.text(currentL10n.goApproximateLocation), findsOneWidget);

    // Granted in the system's prompt: nothing more to say
    await tapOn(tester, find.text(currentL10n.goApproximateLocation));
    expect(checks.fixed, [GoSystemIssue.approximateLocation]);
    expect(find.text(currentL10n.goApproximateLocation), findsNothing);
    await closeApp(tester);
  });

  testWidgets('the position refused to the app: said before anything else, one tap from allowing it', (tester) async {
    final checks = _SystemChecks(GoSystemIssue.notificationsOff, denied: true);
    await pumpApp(tester, standardBackend(), overrides: [
      goControllerProvider.overrideWith(() => _FollowedJourney(followed(const GoProgress(step: 0, phase: GoPhase.moving)))),
      liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
      goSystemChecksProvider.overrideWithValue(checks),
    ]);
    await tapOn(tester, find.text(currentL10n.go).first);
    expect(find.text(currentL10n.goNotificationsOff), findsNothing);
    await tapOn(tester, find.text(currentL10n.goLocationDenied));
    expect(checks.fixed, [GoSystemIssue.locationDenied]);
    expect(find.text(currentL10n.goLocationDenied), findsNothing);
    // Then the next thing missing
    expect(find.text(currentL10n.goNotificationsOff), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets("notifications allowed in the system's prompt over GO: the notice goes at once", (tester) async {
    final checks = _SystemChecks(GoSystemIssue.notificationsOff);
    await pumpApp(tester, standardBackend(), overrides: [
      goControllerProvider.overrideWith(() => _FollowedJourney(followed(const GoProgress(step: 0, phase: GoPhase.moving)))),
      liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
      goSystemChecksProvider.overrideWithValue(checks),
    ]);
    await tapOn(tester, find.text(currentL10n.go).first);
    expect(find.text(currentL10n.goNotificationsOff), findsOneWidget);

    // The prompt GO's start asks over the app: the app is inactive under it, never hidden, then back
    checks.allow();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await settle(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(find.text(currentL10n.goNotificationsOff), findsNothing);

    await closeApp(tester);
  });

  testWidgets('walking too slowly for the metro: the card says to hurry, not the turn (listed under it, named on the map)',
      (tester) async {
    // The metro in 4 min, a little more than 3 min of walk left, the turn 20 m ahead
    final along = tracker.steps.first.line.length * 280 / 500;
    await openGo(tester,
        followed(GoProgress(step: 0, phase: GoPhase.moving, along: along, shift: const Duration(minutes: -2)), position: LatLng(chatelet.lat, chatelet.lon)));

    expect(find.text(currentL10n.goMarginHurry), findsOneWidget);
    expect(find.text(currentL10n.goTurnLeft), findsNothing);
    expect(find.text('Tournez à gauche sur Rue des Halles'), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('large text (×1.8): the controls and each card hold', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openGo(tester, followed(const GoProgress(step: 0, phase: GoPhase.moving, along: 40), position: LatLng(chatelet.lat, chatelet.lon)));

    // Every card, swiped to, without any overflow (reported as errors)
    await swipe(tester, cards: 5);
    expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, 5);
    expect(find.byTooltip(currentL10n.goStop), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('walking to a stop named with its town: the title without it, the town under it', (tester) async {
    final toStation = GoTracker(journey([
      walk(inMinutes(0), 240, to: JourneyPoint(name: 'Bécon les Bruyères (Courbevoie)', lat: chatelet.lat, lon: chatelet.lon)).copyWith(length: 500),
      transit(inMinutes(20), 480, via: [gareDeLyon]),
    ]));
    await openGo(tester, followed(const GoProgress(step: 0, phase: GoPhase.moving, along: 40)).copyWith(tracker: toStation));

    expect(find.text(currentL10n.goVerbTo(currentL10n.goVerbWalk, 'Bécon les Bruyères')), findsOneWidget);
    expect(find.textContaining('Courbevoie'), findsWidgets);
    expect(find.textContaining('(Courbevoie)'), findsNothing);

    await closeApp(tester);
  });

  testWidgets('the controls: keeping the screen on is a phone, ending GO is the red action of its dialog', (tester) async {
    await openGo(tester, followed(const GoProgress(step: 0, phase: GoPhase.moving, along: 40), position: LatLng(chatelet.lat, chatelet.lon)));

    expect(find.descendant(of: find.byTooltip(currentL10n.goKeepScreenOn), matching: find.byIcon(Icons.stay_current_portrait_outlined)), findsOneWidget);

    await tapOn(tester, find.byTooltip(currentL10n.goStop));
    final finish = tester.widget<TextButton>(find.widgetWithText(TextButton, currentL10n.finish));
    final context = tester.element(find.text(currentL10n.finish));
    expect(finish.style?.foregroundColor?.resolve({}), Theme.of(context).colorScheme.error);
    await tapOn(tester, find.text(currentL10n.continueAction));

    await closeApp(tester);
  });

  testWidgets('"Terminer" goes back to the page GO was launched from', (tester) async {
    await pumpApp(tester, standardBackend(), overrides: [
      goControllerProvider.overrideWith(
          () => _FollowedJourney(followed(const GoProgress(step: 0, phase: GoPhase.moving, along: 40), position: LatLng(chatelet.lat, chatelet.lon)))),
      liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
    ]);
    // A stop's page, GO opened over it by its bar
    await tapOn(tester, find.text('Châtelet'));
    expect(find.byType(StopScreen), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.go).first);
    expect(find.byType(GoScreen), findsOneWidget);

    await tapOn(tester, find.byTooltip(currentL10n.goStop));
    await tapOn(tester, find.text(currentL10n.finish));
    expect(find.byType(GoScreen), findsNothing);
    expect(find.byType(StopScreen), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('the dots over the cards: the one going on said to screen readers, the others visible (3:1)', (tester) async {
    await openGo(tester, followed(const GoProgress(step: 0, phase: GoPhase.moving, along: 40), position: LatLng(chatelet.lat, chatelet.lon)));

    expect(find.bySemanticsLabel(RegExp('${currentL10n.goCardOf(1, 6)}, ${currentL10n.goCardNow}')), findsOneWidget);
    expect(find.bySemanticsLabel(currentL10n.goCardOf(2, 6)), findsOneWidget);
    final other = tester.widget<AnimatedContainer>(find.descendant(of: find.bySemanticsLabel(currentL10n.goCardOf(3, 6)), matching: find.byType(AnimatedContainer)));
    expect((other.decoration as BoxDecoration?)?.color, AppColors.light.controlOutline);

    await closeApp(tester);
  });

  testWidgets('no fix for minutes: the card says GO follows the schedule, in the warning color, under its header', (tester) async {
    final walking = followed(const GoProgress(step: 0, phase: GoPhase.moving, along: 40), position: LatLng(chatelet.lat, chatelet.lon));
    await openGo(tester, walking.copyWith(progress: walking.progress.copyWith(lastFixAt: DateTime.now().subtract(const Duration(minutes: 3)))));

    final line = tester.widget<Text>(find.text(currentL10n.goNoGps));
    expect(line.style?.color, AppColors.light.warning);
    expect(line.maxLines, isNull);
    // Under the header, above the turns: what the sheet shows at rest
    expect(tester.getTopLeft(find.text(currentL10n.goNoGps)).dy, lessThan(tester.getTopLeft(find.text('Tournez à gauche sur Rue des Halles')).dy));

    await closeApp(tester);
  });

  testWidgets('large text (×1.3): the alert header puts its figure under the title, not in a column beside it', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final along = tracker.steps.first.line.length * 280 / 500;
    await openGo(tester,
        followed(GoProgress(step: 0, phase: GoPhase.moving, along: along, shift: const Duration(minutes: -2)), position: LatLng(chatelet.lat, chatelet.lon)));

    final title = tester.getRect(find.text(currentL10n.goMarginHurry));
    // The meters left, the header's only figure
    final figure = tester.getRect(find
        .descendant(of: find.byType(GoCardHeader), matching: find.byWidgetPredicate((widget) => widget is Text && RegExp(r'^\d+$').hasMatch(widget.data ?? '')))
        .first);
    expect(figure.top, greaterThan(title.top));
    expect(figure.left, lessThan(title.right));

    await closeApp(tester);
  });

  testWidgets("the header's figure with its unit on one line, as every time of the app", (tester) async {
    await openGo(tester, followed(const GoProgress(step: 1, phase: GoPhase.onBoard, stopIndex: 0)));

    final label = tester.getRect(find.text(currentL10n.goFigureArrives));
    final unit = find.text(currentL10n.minutesUnit).evaluate().map((e) => tester.getRect(find.byElementPredicate((other) => other == e)));
    // The one of the header, against the same edge as its label, right under it
    final own = unit.where((rect) => (rect.right - label.right).abs() < 1 && rect.top > label.top).first;
    expect(own.top - label.bottom, lessThan(20));

    await closeApp(tester);
  });

  testWidgets('a small phone (360 dp): the figure under the title too, which keeps its line', (tester) async {
    await openGo(tester, followed(const GoProgress(step: 1, phase: GoPhase.onBoard, stopIndex: 0)), size: const Size(360, 740));

    final title = tester.getRect(find.text(currentL10n.goStopsTo(2, 'Nation')));
    final label = tester.getRect(find.text(currentL10n.goFigureArrives));
    expect(label.top, greaterThanOrEqualTo(title.bottom));
    expect(label.left, closeTo(title.left, 1));

    await closeApp(tester);
  });

  testWidgets('large text: on board, the next stop said whole, its tag under it', (tester) async {
    for (final scale in [1.3, 1.8]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await openGo(tester, followed(const GoProgress(step: 1, phase: GoPhase.onBoard, stopIndex: 0)));

      final name = tester.renderObject<RenderParagraph>(
          find.descendant(of: find.descendant(of: find.byType(GoRideCard), matching: find.text('Gare de Lyon')).last, matching: find.byType(RichText)));
      expect(name.didExceedMaxLines, isFalse);
      expect(tester.getRect(find.text(currentL10n.goNextStopLabel)).top,
          greaterThan(tester.getRect(find.descendant(of: find.byType(GoRideCard), matching: find.text('Gare de Lyon')).last).top));
      await closeApp(tester);
    }
  });

  testWidgets("wide screen (web, desktop): the controls in the side panel's header, nothing over the map", (tester) async {
    final container = await openGo(tester, followed(const GoProgress(step: 0, phase: GoPhase.moving, along: 40), position: LatLng(chatelet.lat, chatelet.lon)),
        size: const Size(1280, 800));

    expect(find.byType(GoTopBar), findsNothing);
    expect(find.byType(GoPanelHeader), findsOneWidget);
    // In the panel, over the dots and the cards
    final panel = tester.getRect(find.byType(GoScreen));
    expect(panel.right, lessThan(500));
    for (final tooltip in [currentL10n.back, currentL10n.goMute, currentL10n.goKeepScreenOn, currentL10n.goStop]) {
      expect(find.byTooltip(tooltip), findsOneWidget, reason: tooltip);
      expect(panel.contains(tester.getCenter(find.byTooltip(tooltip))), isTrue, reason: tooltip);
    }
    expect(tester.getRect(find.byType(GoPanelHeader)).bottom, lessThanOrEqualTo(tester.getRect(find.byType(PageView)).top));

    // They do what they do over the map
    await tapOn(tester, find.byTooltip(currentL10n.goMute));
    expect(container.read(goControllerProvider)!.muted, isTrue);
    expect(find.byTooltip(currentL10n.goUnmute), findsOneWidget);

    // Back: the bar over the map says what to do now, and opens GO again
    await tapOn(tester, find.byTooltip(currentL10n.back));
    expect(find.byType(GoScreen), findsNothing);
    await tapOn(tester, find.text(currentL10n.go).first);
    expect(find.byType(GoPanelHeader), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets("wide screen, large text (×1.8): the panel's header holds", (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openGo(tester, followed(const GoProgress(step: 0, phase: GoPhase.moving, along: 40), position: LatLng(chatelet.lat, chatelet.lon)),
        size: const Size(1280, 800));

    // No overflow (reported as errors), every control there
    expect(find.byType(GoPanelHeader), findsOneWidget);
    expect(find.byTooltip(currentL10n.goStop), findsOneWidget);
    expect(find.byTooltip(currentL10n.goKeepScreenOn), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('"Je suis ici" on another card: GO goes on from there', (tester) async {
    final container =
        await openGo(tester, followed(const GoProgress(step: 0, phase: GoPhase.moving), position: LatLng(chatelet.lat, chatelet.lon)));
    expect(find.text(currentL10n.goImHere), findsNothing);

    // The metro's departures: already on the platform
    await swipe(tester);
    await tapOn(tester, find.text(currentL10n.goImHere));
    expect(container.read(goControllerProvider)!.progress.phase, GoPhase.waiting);
    expect(container.read(goControllerProvider)!.progress.step, 1);

    // The metro's card: already on board
    await swipe(tester);
    await tapOn(tester, find.text(currentL10n.goImHere));
    expect(container.read(goControllerProvider)!.progress.phase, GoPhase.onBoard);

    // Up to the arrival, which offers "Je suis arrivé"
    await swipe(tester, cards: 3);
    expect(find.text(currentL10n.goImArrived), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets("waiting for a departure the real time doesn't follow: \"horaire prévu\", never \"À l'heure\"", (tester) async {
    final backend = standardBackend();
    backend.on('GET', '/api/v2/lines/*/rides', (_) {
      final now = DateTime.now();
      return FakeResponse([
        for (final minutes in [7, 12, 17])
          ride(now.add(Duration(minutes: minutes))).copyWith.departure(realtime: false).toJson(),
      ]);
    });
    await openGo(tester, followed(const GoProgress(step: 1, phase: GoPhase.waiting), position: LatLng(chatelet.lat, chatelet.lon)),
        backend: backend);

    final card = find.byType(GoDeparturesCard);
    expect(find.descendant(of: card, matching: find.textContaining(currentL10n.goOnTime, findRichText: true)), findsNothing);
    expect(find.descendant(of: card, matching: find.textContaining(currentL10n.goScheduled, findRichText: true)), findsWidgets);

    await closeApp(tester);
  });

  testWidgets('waiting: the departure followed in the header, the departures to choose, where to board', (tester) async {
    final container =
        await openGo(tester, followed(const GoProgress(step: 1, phase: GoPhase.waiting), position: LatLng(chatelet.lat, chatelet.lon)));

    // Its time and punctuality from the line's departures in the card (real time), the minutes left
    final card = find.byType(GoDeparturesCard);
    expect(find.descendant(of: card, matching: find.textContaining(currentL10n.goOnTime, findRichText: true)), findsOneWidget);
    expect(find.text(currentL10n.minutesUnit), findsWidgets);
    expect(find.text(currentL10n.direction('Nation')), findsOneWidget);
    // Where to board along the train and the departures; the row after the one taken says what comes if it is missed
    expect(find.byType(TrainPositions), findsOneWidget);
    expect(find.byType(RideDepartureList), findsOneWidget);
    expect(find.textContaining(currentL10n.goIfMissed('', 0).split(':').first), findsNothing);
    // The map frames the stop where to board, the user there, not the whole ride
    expect(container.read(mapOverlaysProvider)[Routes.go]!.fit, [LatLng(chatelet.lat, chatelet.lon), LatLng(chatelet.lat, chatelet.lon)]);

    await closeApp(tester);
  });

  testWidgets('waiting for a ride other lines do too: their departures merged in the card, each with its line', (tester) async {
    // The metro 1 to Nation, which the RER A does too
    final shared = journey([
      for (final section in plan.sections)
        section.kind == SectionKind.transit ? section.copyWith(alternatives: [rerA]) : section,
    ]);
    final backend = standardBackend();
    backend.on('GET', '/api/v2/lines/*/rides', (request) {
      final segments = request.uri.pathSegments;
      final line = segments[segments.indexOf('lines') + 1];
      final departures = line == rerA.id ? [ride(inMinutes(9), ride: const Duration(minutes: 4))] : [ride(inMinutes(6)), ride(inMinutes(12))];
      return FakeResponse([for (final ride in departures) ride.toJson()]);
    });
    await openGo(
      tester,
      GoState(
        tracker: GoTracker(shared),
        request: const JourneyRequest(),
        progress: GoProgress(step: 1, phase: GoPhase.waiting, lastFixAt: DateTime.now()),
        startedAt: now,
        plannedArrival: shared.arrival,
        position: LatLng(chatelet.lat, chatelet.lon),
      ),
      backend: backend,
    );

    // Both lines' departures asked, listed in the order they leave with their badges; the planned metro followed
    expect(backend.requestsTo('/api/v2/lines/${rerA.id}/rides'), isNotEmpty);
    final list = find.descendant(of: find.byType(GoDeparturesCard), matching: find.byType(RideDepartureList));
    final badges = [
      for (final badge in tester.widgetList<LineBadge>(find.descendant(of: list, matching: find.byType(LineBadge)))) badge.line,
    ];
    expect(badges, [metro1, rerA, metro1]);
    expect(tester.widget<RideDepartureList>(list).selected?.departure.time, inMinutes(6));

    await closeApp(tester);
  });

  testWidgets("waiting for a late vehicle: its planned time struck through, the new one beside it, no minutes to add",
      (tester) async {
    final backend = standardBackend();
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
          ride(inMinutes(9), aimed: inMinutes(6)).toJson(),
          ride(inMinutes(12)).toJson(),
        ]));
    await openGo(tester, followed(const GoProgress(step: 1, phase: GoPhase.waiting), position: LatLng(chatelet.lat, chatelet.lon)),
        backend: backend);

    final header = find.descendant(
      of: find.byType(GoDeparturesCard),
      matching: find.byWidgetPredicate((widget) => widget is RichText && widget.text.toPlainText().contains(formatClock(inMinutes(6)))),
    );
    final spans = <TextSpan>[];
    tester.widget<RichText>(header.first).text.visitChildren((span) {
      if (span is TextSpan && (span.text?.trim().isNotEmpty ?? false)) {
        spans.add(span);
      }
      return true;
    });
    expect([for (final span in spans) span.text!.trim()], [formatClock(inMinutes(6)), formatClock(inMinutes(9))]);
    expect(spans.first.style?.decoration, TextDecoration.lineThrough);
    expect(find.textContaining(currentL10n.goMinutesLate(3), findRichText: true), findsNothing);

    await closeApp(tester);
  });

  testWidgets('waiting: a departure listed before the one taken, arriving after it, says why it is not the one', (tester) async {
    final backend = standardBackend();
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
          // Leaving first, arriving last: a stopping train
          ride(inMinutes(4), trainNumber: '1').copyWith(arrivalAt: inMinutes(20)).toJson(),
          // The one the journey takes
          ride(inMinutes(6), trainNumber: '2').copyWith(arrivalAt: inMinutes(14)).toJson(),
          ride(inMinutes(12), trainNumber: '3').copyWith(arrivalAt: inMinutes(20)).toJson(),
        ]));
    await openGo(tester, followed(const GoProgress(step: 1, phase: GoPhase.waiting), position: LatLng(chatelet.lat, chatelet.lon)),
        backend: backend);

    final list = find.byType(RideDepartureList);
    expect(find.descendant(of: list, matching: find.textContaining(currentL10n.goArrivesLater)), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('waiting: a train the real time gives twice at the stop is listed once', (tester) async {
    // The same train (its number), its expected times a minute apart, the same arrival (the line L at Bécon, 30/11)
    final backend = standardBackend();
    final arrival = inMinutes(18);
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
          ride(inMinutes(10), trainNumber: '135930').copyWith(arrivalAt: arrival).toJson(),
          ride(inMinutes(10).add(const Duration(seconds: 65)), aimed: inMinutes(10), trainNumber: '135930').copyWith(arrivalAt: arrival).toJson(),
          ride(inMinutes(15), trainNumber: '135932').toJson(),
        ]));
    await openGo(tester, followed(const GoProgress(step: 1, phase: GoPhase.waiting), position: LatLng(chatelet.lat, chatelet.lon)),
        backend: backend);

    final list = find.byType(RideDepartureList);
    expect(find.descendant(of: list, matching: find.textContaining(formatClock(arrival), findRichText: true)), findsOneWidget);
    expect(find.descendant(of: list, matching: find.textContaining(formatClock(inMinutes(23)), findRichText: true)), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('on board: the stops left on a rail, the next one, where to get off, its alerts switched off', (tester) async {
    final container = await openGo(tester, followed(const GoProgress(step: 1, phase: GoPhase.onBoard, stopIndex: 0)));

    expect(find.text(currentL10n.goStopsTo(2, 'Nation')), findsOneWidget);
    expect(find.text(currentL10n.goNextStop('Gare de Lyon')), findsOneWidget);
    expect(find.text(currentL10n.goNextStopLabel), findsOneWidget);
    expect(find.text(currentL10n.goGetOffHere), findsOneWidget);

    // "Alerter quand descendre", on until switched off
    expect(container.read(goControllerProvider)!.alightAlertsOff, isEmpty);
    await tapOn(tester, find.text(currentL10n.goAlightAlert));
    expect(container.read(goControllerProvider)!.alightAlertsOff, {1});

    await closeApp(tester);
  });

  /// The metro to Nation getting there at [arrival] (in minutes from now), Gare de Lyon left
  GoState nearNation(int arrival) => followed(const GoProgress(step: 1, phase: GoPhase.onBoard, stopIndex: 1)).copyWith(
        tracker: GoTracker(journey([
          walk(inMinutes(arrival - 12), 240),
          transit(inMinutes(arrival - 8), 480, via: [gareDeLyon]),
          walk(inMinutes(arrival), 180, from: point(nation), to: const JourneyPoint(name: 'Cours de Vincennes', lat: 48.8475, lon: 2.4000)),
        ])),
      );

  testWidgets('getting off in a minute: the ride card says it in red', (tester) async {
    // Gare de Lyon left, Nation in a minute by the API's times
    await openGo(tester, nearNation(1));

    expect(find.text(currentL10n.goGetOffNext), findsOneWidget);
    final header = tester.widget<AnimatedContainer>(find.ancestor(of: find.text(currentL10n.goGetOffNext), matching: find.byType(AnimatedContainer)).first);
    expect((header.decoration as BoxDecoration?)?.color, isNotNull);

    await closeApp(tester);
  });

  testWidgets("getting off in a minute, dark mode: the light theme's red, where white text reads", (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await openGo(tester, nearNation(1));

    final header = tester.widget<AnimatedContainer>(find.ancestor(of: find.text(currentL10n.goGetOffNext), matching: find.byType(AnimatedContainer)).first);
    expect((header.decoration as BoxDecoration?)?.color, AppColors.light.cancelled);

    await closeApp(tester);
  });

  testWidgets('on board and at the arrival, the stops and the destination without their towns', (tester) async {
    // As the planner names them: "Gare Saint-Lazare (Paris)", "42 Rue de Maubeuge (Paris)"
    final towns = journey([
      transit(inMinutes(0), 480, from: chatelet.copyWith(name: 'Châtelet (Paris)'), to: nation.copyWith(name: 'Nation (Paris)'),
          via: [gareDeLyon.copyWith(name: 'Gare de Lyon (Paris)')]),
      walk(inMinutes(8), 180, from: point(nation), to: const JourneyPoint(name: '42 Rue de Maubeuge (Paris)', lat: 48.8475, lon: 2.4)),
    ]);
    GoState state(GoProgress progress) => GoState(
          tracker: GoTracker(towns),
          request: const JourneyRequest(),
          progress: progress.copyWith(lastFixAt: DateTime.now()),
          startedAt: now,
          plannedArrival: towns.arrival,
        );
    await openGo(tester, state(const GoProgress(step: 0, phase: GoPhase.onBoard, stopIndex: 0)));
    expect(find.text(currentL10n.goStopsTo(2, 'Nation')), findsOneWidget);
    expect(find.text(currentL10n.goNextStop('Gare de Lyon')), findsOneWidget);
    expect(find.textContaining('(Paris)', findRichText: true), findsNothing);
    await closeApp(tester);

    await openGo(tester, state(const GoProgress(step: 3, phase: GoPhase.arrived)));
    expect(find.textContaining('42 Rue de Maubeuge', findRichText: true), findsWidgets);
    expect(find.textContaining('(Paris)', findRichText: true), findsNothing);
    await closeApp(tester);
  });

  testWidgets('on board, the API\'s times only: a delay GO measures itself moves none of them', (tester) async {
    // GO measures the metro 5 min late: the card still says the API's arrival
    final measured = followed(const GoProgress(step: 1, phase: GoPhase.onBoard, stopIndex: 0, shift: Duration(minutes: 5)));
    await openGo(tester, measured);
    expect(find.textContaining(formatClock(plan.sections[1].arrival)), findsWidgets);
    expect(find.textContaining(formatClock(plan.sections[1].arrival.add(const Duration(minutes: 5)))), findsNothing);
    await closeApp(tester);

    // Its time past, not there yet: approaching, no minutes made up
    await openGo(tester, nearNation(-1));
    expect(find.text(currentL10n.goApproaching), findsWidgets);
    await closeApp(tester);
  });

  testWidgets('getting out at Nation: the best way out, every way out on the map', (tester) async {
    final backend = standardBackend();
    backend.get('/api/v2/stops/IDFM:70003', const StopAreaDetail(
      id: 'IDFM:70003',
      name: 'Nation',
      lat: 48.8484,
      lon: 2.3959,
      entrances: [
        StationEntrance(id: 'E2', code: '2', name: 'av. du Trône', lat: 48.84777, lon: 2.39683),
        StationEntrance(id: 'E6', code: '6', name: 'av. du Bel Air', lat: 48.84750, lon: 2.39589),
      ],
    ).toJson());
    final container = await openGo(tester, followed(const GoProgress(step: 2, phase: GoPhase.moving)), backend: backend);

    final card = find.byType(GoExitCard);
    expect(find.descendant(of: card, matching: find.text(currentL10n.goExitStation)), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text(currentL10n.goBestExit)), findsOneWidget);
    // The one on the walk's way, not the one behind
    expect(find.descendant(of: card, matching: find.text(currentL10n.goExitNamed('2', 'av. du Trône'))), findsOneWidget);
    final pins = container.read(mapOverlaysProvider)[Routes.go]!.pins.map((pin) => pin.label);
    expect(pins, containsAll([currentL10n.goExitNamed('2', 'av. du Trône'), currentL10n.goExitNamed('6', 'av. du Bel Air')]));

    // Then the walk, counted from the way out (G7): its path from there, not from the train (nor Navitia's length,
    // which sometimes leaves out the way through the station)
    await swipe(tester);
    final walk = tracker.steps[2];
    final shown = tester
        .widgetList<Text>(find.descendant(of: find.byType(GoWalkCard), matching: find.byType(Text)))
        .map((text) => RegExp(r'^(\d+)\u00a0m').firstMatch(text.data ?? '')?.group(1))
        .nonNulls
        .map(int.parse)
        .first;
    expect(shown, lessThan(walk.line.length.round()));
    expect(shown, greaterThan(0));

    await closeApp(tester);
  });

  testWidgets('missed: the departures card says it and what GO does, no choice offered (Q5)', (tester) async {
    await openGo(tester,
        followed(const GoProgress(step: 1, phase: GoPhase.waiting, issue: GoIssue.missed), position: LatLng(chatelet.lat, chatelet.lon)));

    expect(find.text(currentL10n.goMissedShort('Métro 1')), findsOneWidget);
    expect(find.text(currentL10n.alertMissedBody), findsWidgets);
    // Recalculating stays the user's own action
    expect(find.text(currentL10n.goRecalculateJourney), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('the latest alert: in the cards on the GO page (no strip over the map), in the bar on the other pages', (tester) async {
    const alert = GoAlert(id: 'soon-1', title: 'Métro 1 dans 2 min', body: 'Direction Nation');
    final state = followed(const GoProgress(step: 1, phase: GoPhase.waiting), position: LatLng(chatelet.lat, chatelet.lon))
        .copyWith(alert: alert, alertAt: DateTime.now());

    await openGo(tester, state);
    expect(find.text('Métro 1 dans 2 min · Direction Nation'), findsNothing);
    expect(find.text('Métro 1 dans 2 min'), findsNothing);

    await tapOn(tester, find.byTooltip(currentL10n.back));
    expect(find.byType(GoScreen), findsNothing);
    expect(find.text('Métro 1 dans 2 min'), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('a screen reader says an alert as it comes, on every page; not one the user turned off', (tester) async {
    const alert = GoAlert(id: 'alight-1', title: 'Descendez à Nation', body: 'Puis 3 min à pied', urgent: true);
    final state = followed(const GoProgress(step: 1, phase: GoPhase.onBoard), position: LatLng(chatelet.lat, chatelet.lon))
        .copyWith(alert: alert, alertAt: DateTime.now());
    final spoken = find.bySemanticsLabel('Descendez à Nation. Puis 3 min à pied');

    final semantics = tester.ensureSemantics();
    await openGo(tester, state);
    expect(spoken, findsOneWidget);
    expect(tester.getSemantics(spoken), isSemantics(isLiveRegion: true));
    await tapOn(tester, find.byTooltip(currentL10n.back));
    expect(spoken, findsOneWidget);

    final controller = ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(goControllerProvider.notifier) as _FollowedJourney;
    controller.show(state.copyWith(muted: true));
    await tester.pump();
    expect(spoken, findsNothing);
    controller.show(state.copyWith(alightAlertsOff: {1}));
    await tester.pump();
    expect(spoken, findsNothing);
    // Said a while ago
    controller.show(state.copyWith(alertAt: DateTime.now().subtract(const Duration(seconds: 30))));
    await tester.pump();
    expect(spoken, findsNothing);

    semantics.dispose();
    await closeApp(tester);
  });

  testWidgets('looking at the other cards leaves the sheet where it is: it fits the card going on', (tester) async {
    await openGo(tester, followed(const GoProgress(step: 0, phase: GoPhase.moving, along: 40), position: LatLng(chatelet.lat, chatelet.lon)));
    double sheetTop() => tester
        .getTopLeft(find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Material)).first)
        .dy;
    final top = sheetTop();
    // The map keeps at least half of the screen
    expect(top, greaterThanOrEqualTo(915 * 0.5 - 1));

    // Each card up to the arrival's: swiped to, the sheet stays
    for (var card = 0; card < 5; card++) {
      await swipe(tester);
      expect(sheetTop(), closeTo(top, 1));
    }
    expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, 5);
    // Back to the card going on
    await swipe(tester, cards: 5, back: true);
    expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, 0);
    expect(sheetTop(), closeTo(top, 1));

    await closeApp(tester);
  });

  testWidgets('waiting: GO and its departures card ask the departures once, for both', (tester) async {
    // A device whose GPS gives nothing yet: GO starts from the app's position
    final messenger = tester.binding.defaultBinaryMessenger;
    const updates = EventChannel('flutter.baseflow.com/geolocator_updates');
    const geolocator = MethodChannel('flutter.baseflow.com/geolocator');
    messenger.setMockStreamHandler(updates, MockStreamHandler.inline(onListen: (_, _) {}));
    messenger.setMockMethodCallHandler(geolocator, (_) async => null);
    addTearDown(() {
      messenger.setMockStreamHandler(updates, null);
      messenger.setMockMethodCallHandler(geolocator, null);
    });
    final backend = standardBackend();
    await pumpApp(tester, backend, overrides: [liveJourneyProvider.overrideWithValue(_NoLiveJourney())]);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    container.read(goControllerProvider.notifier)
      ..start(plan, const JourneyRequest())
      ..jumpTo(1);
    await settle(tester);
    await tapOn(tester, find.text(currentL10n.go).first);
    expect(find.byType(GoScreen), findsOneWidget);

    // The card lists them, the controller follows the planned vehicle in them
    expect(find.byType(RideDepartureList), findsOneWidget);
    expect(backend.requests.where((request) => request.uri.path.endsWith('/rides')), hasLength(1));
    // With real time: a vehicle gone from them has left (the tracker gives it up sooner than one only scheduled)
    expect(container.read(goControllerProvider)?.realtimeDepartures, isTrue);

    await closeApp(tester);
  });

  testWidgets('"GO se trompe" given up, then back: the page before, no broken tree', (tester) async {
    await openGo(tester, followed(const GoProgress(step: 0, phase: GoPhase.moving)));

    await tapOn(tester, find.byTooltip(currentL10n.goFlagWrong));
    expect(find.text(currentL10n.goFlagNoteHint), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'note');
    await tapOn(tester, find.widgetWithText(TextButton, 'Annuler'));
    expect(find.text(currentL10n.goFlagNoteHint), findsNothing);
    expect(tester.takeException(), isNull);

    // Marked, with its note
    await tapOn(tester, find.byTooltip(currentL10n.goFlagWrong));
    await tester.enterText(find.byType(TextField), 'wrong train');
    await tapOn(tester, find.text(currentL10n.goFlagMark));
    expect(find.text(currentL10n.goFlagNoteHint), findsNothing);
    expect(find.textContaining(currentL10n.goFlagged('').split('(').first.trim()), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tapOn(tester, find.byTooltip(currentL10n.back).first);
    expect(tester.takeException(), isNull);
    expect(find.byType(GoScreen), findsNothing);

    await closeApp(tester);
  });

  testWidgets('arrived: the summary, the way back', (tester) async {
    await openGo(tester, followed(GoProgress(step: 3, phase: GoPhase.arrived, arrivedAt: inMinutes(17))));

    expect(find.text(currentL10n.goArrived), findsWidgets);
    expect(find.text(currentL10n.goWayBack), findsOneWidget);
    expect(find.text(currentL10n.goFinished), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('arrived: the time early or late counted on the minutes shown; said arrived far off, no summary (G10)', (tester) async {
    DateTime minute(DateTime time) {
      final local = time.toLocal();
      return DateTime(local.year, local.month, local.day, local.hour, local.minute);
    }
    // 3 min 40 s before the plan
    final arrivedAt = plan.arrival.subtract(const Duration(minutes: 3, seconds: 40));
    final early = minute(plan.arrival).difference(minute(arrivedAt)).inMinutes;
    const destination = LatLng(48.8475, 2.4000);
    await openGo(tester, followed(GoProgress(step: 3, phase: GoPhase.arrived, arrivedAt: arrivedAt), position: destination));
    expect(find.text(currentL10n.goArrivedVsPlanned(formatClock(arrivedAt), formatClock(plan.arrival))), findsOneWidget);
    expect(find.text(currentL10n.goMinutesEarly(early)), findsOneWidget);
    await closeApp(tester);

    // "Je suis arrivé" tapped 1 km before
    await openGo(tester, followed(GoProgress(step: 3, phase: GoPhase.arrived, arrivedAt: arrivedAt), position: const LatLng(48.8565, 2.4000)));
    expect(find.text(currentL10n.goArrivedVsPlanned(formatClock(arrivedAt), formatClock(plan.arrival))), findsNothing);
    expect(find.textContaining(currentL10n.goMinutesEarly(early)), findsNothing);
    await closeApp(tester);
  });

  testWidgets('arrived, "Itinéraire retour": the journeys back from here, not the home page', (tester) async {
    const start = JourneyPlace.point(name: '10 Rue de Rivoli', lat: 48.86, lon: 2.34);
    final arrived = followed(GoProgress(step: 3, phase: GoPhase.arrived, arrivedAt: inMinutes(17)), request: const JourneyRequest(from: start));
    final container = await openGo(tester, arrived);

    await scrollTo(tester, find.text(currentL10n.goWayBack));
    await tapOn(tester, find.text(currentL10n.goWayBack));
    await settle(tester);

    // GO is over, the search of the way back is shown: from here to where the journey started
    expect(container.read(goControllerProvider), isNull);
    expect(find.byType(GoScreen), findsNothing);
    expect(find.byType(JourneyScreen), findsOneWidget);
    expect(container.read(routerLocationProvider), startsWith('/journey'));
    final back = Uri.parse(container.read(routerLocationProvider)).queryParameters;
    expect(back['from'], 'here');
    expect(back['to'], start.param);

    await closeApp(tester);
  });

  testWidgets('one train, one departure time: its departures card, its ride card and the instruction say the same', (tester) async {
    // The RER A of 12 December at Nation: planned 21:58:14, expected 21:59:44, 21:58 on a card and 21:59 on the next one
    final aimed = inMinutes(4);
    Future<void> check(Duration late, {required bool moved}) async {
      final time = aimed.add(late);
      final ride = transit(time, 480, line: rerA, via: [gareDeLyon]).copyWith(delay: late.inSeconds);
      final vehicle = departure(time, aimed: aimed);
      final state = GoState(
        tracker: GoTracker(journey([ride])),
        request: const JourneyRequest(),
        progress: GoProgress(step: 0, phase: GoPhase.waiting, lastFixAt: DateTime.now()),
        startedAt: now,
        plannedArrival: ride.arrival,
        vehicle: vehicle,
        vehicleStep: 0,
      );
      final backend = standardBackend()
        ..on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
              Ride(departure: vehicle, destination: 'Nation', arrivalAt: ride.arrival, stops: ride.stops).toJson(),
            ]));
      await openGo(tester, state, backend: backend);
      final said = formatClock(moved ? time : aimed);
      expect(find.descendant(of: find.byType(GoDeparturesCard), matching: find.textContaining(said)), findsWidgets);
      expect(goInstruction(state, DateTime.now()).detail, contains(said));

      await swipe(tester);
      Finder onRide(String text) => find.descendant(of: find.byType(GoRideCard), matching: find.text(text));
      expect(onRide(said), findsOneWidget);
      // Late for good: the planned time struck through beside it, as on the departures card; else the other one nowhere
      expect(onRide(formatClock(moved ? aimed : time)), moved ? findsOneWidget : findsNothing);
      await closeApp(tester);
    }

    await check(const Duration(seconds: 90), moved: false);
    await check(const Duration(minutes: 5), moved: true);
  });

  testWidgets('missed at the stop: the next departure is kept on its own and said in the departures card', (tester) async {
    // The RER left 2 min ago; the user is still on the platform
    final missedPlan = journey([
      walk(inMinutes(-6), 240),
      transit(inMinutes(-2), 480, line: rerA, via: [gareDeLyon]),
    ]);
    final messenger = tester.binding.defaultBinaryMessenger;
    const updates = EventChannel('flutter.baseflow.com/geolocator_updates');
    const geolocator = MethodChannel('flutter.baseflow.com/geolocator');
    final fix = {
      'latitude': chatelet.lat,
      'longitude': chatelet.lon,
      'timestamp': DateTime.now().millisecondsSinceEpoch.toDouble(),
      'accuracy': 5.0,
      'altitude': 0.0,
      'altitude_accuracy': 0.0,
      'heading': 0.0,
      'heading_accuracy': 0.0,
      'speed': 0.0,
      'speed_accuracy': 0.0,
      'is_mocked': false,
    };
    messenger.setMockStreamHandler(updates, MockStreamHandler.inline(onListen: (_, sink) => sink.success(fix)));
    messenger.setMockMethodCallHandler(geolocator, (_) async => null);
    addTearDown(() {
      messenger.setMockStreamHandler(updates, null);
      messenger.setMockMethodCallHandler(geolocator, null);
    });
    final backend = standardBackend();
    // The next train, in 7 min, is an express straight to Nation
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
          ride(inMinutes(7)).copyWith(stops: [
            JourneyStop(name: 'Châtelet', lat: chatelet.lat, lon: chatelet.lon, time: inMinutes(7)),
            JourneyStop(name: 'Nation', lat: nation.lat, lon: nation.lon, time: inMinutes(15)),
          ]).toJson(),
          for (final minutes in [12, 17]) ride(inMinutes(minutes)).toJson(),
        ]));
    await pumpApp(tester, backend, overrides: [liveJourneyProvider.overrideWithValue(_NoLiveJourney())]);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    container.read(goControllerProvider.notifier).start(missedPlan, const JourneyRequest());
    // The first fix, GO open, then the user says they are at the stop
    await settle(tester, const Duration(seconds: 1));
    await tapOn(tester, find.text(currentL10n.go).first);
    container.read(goControllerProvider.notifier).jumpTo(1);
    await settle(tester, const Duration(seconds: 8));

    final state = container.read(goControllerProvider)!;
    // The next train (in 7 min) is now the plan, without a tap, where it stops too
    expect(state.retained, isNotNull);
    expect(state.progress.issue, isNull);
    expect(state.journey.rides.single.departure.isAfter(DateTime.now().toUtc()), isTrue);
    expect(state.journey.rides.single.stops.map((stop) => stop.name), ['Châtelet', 'Nation']);
    expect(backend.requestsTo('/api/v2/journeys'), isEmpty);
    expect(find.text(currentL10n.goMissedShort('RER A')), findsOneWidget);
    expect(find.text(currentL10n.goRecalculateJourney), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('on board, the map fades the ride up to where the GPS saw the user, not where the clock puts them', (tester) async {
    // The metro 1 left Châtelet 3 min ago for Gare de Lyon (4 min) and Nation: three quarters of the way by the clock
    final start = DateTime.now().toUtc();
    final onBoard = journey([transit(start.subtract(const Duration(minutes: 3)), 480, via: [gareDeLyon])]);
    Future<List<MapPath>> ridePaths(double along) async {
      final container = await openGo(
        tester,
        GoState(
          tracker: GoTracker(onBoard),
          request: const JourneyRequest(),
          progress: GoProgress(step: 0, phase: GoPhase.onBoard, along: along, lastFixAt: start),
          startedAt: start,
          plannedArrival: onBoard.arrival,
        ),
      );
      final paths = container.read(mapOverlaysProvider)[Routes.go]!.paths;
      await closeApp(tester);
      return paths;
    }

    // Underground since Châtelet, the user's dot still there: nothing faded ahead of it
    final unseen = await ridePaths(0);
    expect(unseen, hasLength(1));
    expect(unseen.single.color.a, 1);

    // Seen 300 m along the ride: faded up to there
    final seen = await ridePaths(300);
    expect(seen, hasLength(2));
    expect(seen.first.color.a, lessThan(1));
    expect(MeasuredPolyline(seen.first.points).length, closeTo(300, 1));
    expect(seen.last.color.a, 1);
  });

  testWidgets("on board, the user is on the ride's rail where the clock puts them between two stops, not halfway", (tester) async {
    /// Where the user's dot is on the rail, as a share of the way from the stop left to the next one, the metro 1
    /// having left Châtelet [minutes] ago for Gare de Lyon (4 min) and Nation (4 min more), underground
    Future<double> shown(int minutes) async {
      final start = DateTime.now().toUtc();
      final onBoard = journey([transit(start.subtract(Duration(minutes: minutes)), 480, via: [gareDeLyon])]);
      await openGo(
        tester,
        GoState(
          tracker: GoTracker(onBoard),
          request: const JourneyRequest(),
          progress: const GoProgress(step: 0, phase: GoPhase.onBoard),
          startedAt: start,
          plannedArrival: onBoard.arrival,
        ),
      );
      final card = find.byType(GoRideCard);
      final me = tester.getCenter(find.descendant(of: card, matching: find.byKey(goUserDotKey))).dy;
      // A stop's dot is in the middle of its row (its name is not, with a line under it)
      double row(String name) =>
          tester.getCenter(find.ancestor(of: find.descendant(of: card, matching: find.text(name)), matching: find.byType(Row)).first).dy;
      final left = row('Châtelet');
      final next = row('Gare de Lyon');
      await closeApp(tester);
      return (me - left) / (next - left);
    }

    expect(await shown(1), closeTo(0.25, 0.03));
    expect(await shown(3), closeTo(0.75, 0.03));
  });
}

/// The system's answers: [issue] until it is fixed
class _SystemChecks extends GoSystemChecks {
  _SystemChecks(this._issue, {this._denied = false});

  GoSystemIssue? _issue;
  bool _denied;
  final fixed = <GoSystemIssue>[];

  @override
  Future<GoSystemIssue?> issue() async => _issue;

  @override
  Future<bool> locationDenied() async => _denied;

  /// Granted outside the app's own fix (the prompt GO's start asks)
  void allow() => _issue = null;

  @override
  Future<void> fix(GoSystemIssue issue) async {
    fixed.add(issue);
    if (issue == GoSystemIssue.locationDenied) {
      _denied = false;
    } else {
      _issue = null;
    }
  }
}

/// No notification nor screen kept on in the tests
class _NoLiveJourney implements LiveJourney {
  @override
  Future<void> followDeparture(LiveDeparture departure) async {}

  @override
  Future<void> alert(String title, String? body) async {}

  @override
  Future<void> prepare() async {}

  @override
  Future<void> update(LiveJourneyUpdate update) async {}

  @override
  Future<void> stop({bool keepAlert = false}) async {}

  @override
  Future<void> keepScreenOn(bool on) async {}

  @override
  void onStop(VoidCallback stop) {}

  @override
  Future<bool> stopRequested() async => false;
}
