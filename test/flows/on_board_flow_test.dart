import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/features/go/go_controller.dart';
import 'package:website_app/features/go/go_screen.dart';
import 'package:website_app/features/go/go_tracker.dart';
import 'package:website_app/features/on_board/on_board_search.dart';
import 'package:website_app/features/on_board/on_board_seeker.dart';
import 'package:website_app/features/on_board/on_board_trace.dart';
import 'package:website_app/features/stops/widgets/stop_departures_card.dart';
import 'package:website_app/features/vehicle/vehicle_screen.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/memory_store.dart';
import '../support/on_board_ride.dart';
import '../support/samples.dart';
import '../support/test_app.dart';

/// "Je suis à bord": from the home page's pill to the page of the vehicle the user is in
void main() {
  Future<MemoryStore> open(WidgetTester tester, OnBoardRide ride) async {
    final store = await pumpApp(tester, ride.backend, overrides: ride.overrides, positionFeed: ride.feed);
    await tapOn(tester, find.text(currentL10n.onBoardTitle));
    return store;
  }

  OnBoardSearch search(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(onBoardSearchProvider);

  testWidgets('riding: the train found, its page opened in one tap, the positions no longer asked', (tester) async {
    final ride = OnBoardRide(trains: const {'QAHA': 0, 'NEGE': -420});
    final store = await open(tester, ride);
    expect(find.text(currentL10n.onBoardLocating), findsOneWidget);
    expect(ride.feed.opened?.need, isNotNull);
    // The system would turn it off after half a minute, and the search with it
    expect(ride.live.screenOn, isTrue);

    await ride.through(tester, 20, 140);
    expect(search(tester).stage, OnBoardStage.found);
    expect(find.text(currentL10n.onBoardFound), findsOneWidget);
    expect(find.text('QAHA · Vincennes'), findsOneWidget);

    await tapOn(tester, find.text(currentL10n.onBoardMine));
    final page = tester.widget<VehicleScreen>(find.byType(VehicleScreen));
    expect((page.lineId, page.vehicle), ('C01742', 'QAHA'));
    // The search is over, the GPS back to what the rest of the app asks
    expect(ride.feed.opened?.need, isNull);
    expect(ride.live.screenOn, isFalse);

    // What was seen and what the user said, kept to look for it again in a test
    final traces = await OnBoardTrace.read(store);
    final events = [for (final event in traces.single['events'] as List) event as Map];
    expect(events.where((event) => event['kind'] == 'fix').length, greaterThan(20));
    expect(events.where((event) => event['kind'] == 'vehicles'), isNotEmpty);
    expect(events.singleWhere((event) => event['kind'] == 'chosen')['vehicle'], 'QAHA');
    await closeApp(tester);
  });

  testWidgets('found, then told when to get off: the stop chosen among its next ones, GO on board to it', (tester) async {
    final ride = OnBoardRide(trains: const {'QAHA': 0, 'NEGE': -420});
    await open(tester, ride);
    await ride.through(tester, 20, 140);
    await tapOn(tester, find.text(currentL10n.onBoardMine));
    expect(tester.widget<VehicleScreen>(find.byType(VehicleScreen)).aboard, isTrue);

    await tapOn(tester, find.text(currentL10n.onBoardGetOff));
    final sheet = find.byType(BottomSheet);
    expect(find.descendant(of: sheet, matching: find.text(currentL10n.onBoardGetOffTitle)), findsOneWidget);
    // Its next stops only: it left Châtelet
    expect(find.descendant(of: sheet, matching: find.text('Châtelet')), findsNothing);
    expect(find.descendant(of: sheet, matching: find.text('Gare de Lyon')), findsOneWidget);
    await tapOn(tester, find.descendant(of: sheet, matching: find.text('Vincennes')));

    expect(find.byType(GoScreen), findsOneWidget);
    final go = ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(goControllerProvider)!;
    expect(go.progress.phase, GoPhase.onBoard);
    expect(go.tracker.journey.sections.single.from!.name, 'Châtelet');
    expect(go.tracker.journey.sections.single.to!.name, 'Vincennes');
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(goControllerProvider.notifier).stop();
    await closeApp(tester);
  });

  testWidgets('a vehicle\'s page opened otherwise: nothing said of getting off', (tester) async {
    final ride = OnBoardRide();
    await pumpApp(tester, ride.backend, overrides: ride.overrides, positionFeed: ride.feed);
    GoRouter.of(tester.element(find.byType(Scaffold).first)).push(Routes.vehicle('C01742', vehicle: 'QAHA'));
    await settle(tester);
    expect(find.byType(VehicleScreen), findsOneWidget);
    expect(find.text(currentL10n.onBoardGetOff), findsNothing);
    await closeApp(tester);
  });

  testWidgets('two trains close together and rough positions: both to choose from, neither said for sure', (tester) async {
    final ride = OnBoardRide(accuracy: 120, trains: const {'QAHA': 0, 'NEGE': 45});
    await open(tester, ride);
    await ride.through(tester, 60, 130);
    expect(find.text(currentL10n.onBoardWhich), findsOneWidget);
    expect(find.text('QAHA · Vincennes'), findsOneWidget);
    expect(find.text('NEGE · Vincennes'), findsOneWidget);
    expect(find.text(currentL10n.onBoardMine), findsNothing);
    // The same destination and next stop: told apart by when each left Châtelet, which the user was there to see
    expect(find.textContaining('A quitté Châtelet à '), findsNWidgets(2));

    await tapOn(tester, find.text('NEGE · Vincennes'));
    expect(tester.widget<VehicleScreen>(find.byType(VehicleScreen)).vehicle, 'NEGE');
    await closeApp(tester);
  });

  testWidgets('at the platform: the next departures of the station, the vehicles asked once only until the train leaves', (tester) async {
    final ride = OnBoardRide();
    await open(tester, ride);
    await ride.through(tester, -60, -12, at: (_) => LatLng(chatelet.lat, chatelet.lon));
    await settle(tester);
    expect(find.text(currentL10n.onBoardStill), findsOneWidget);
    expect(find.text(currentL10n.onBoardDepartures('Châtelet')), findsOneWidget);
    // The RER's alone: the metro and the buses aren't looked for yet
    final rows = tester.widgetList<TrainDepartureRow>(find.byType(TrainDepartureRow));
    expect([for (final row in rows) row.line.id], ['C01742']);
    expect(ride.backend.requestsTo('/api/v2/lines/C01742/vehicles'), hasLength(1));

    await tapOn(tester, find.byType(TrainDepartureRow));
    final page = tester.widget<VehicleScreen>(find.byType(VehicleScreen));
    expect((page.trainNumber, page.at, page.aboard), ('154101', chatelet.id, true));
    await closeApp(tester);
  });

  testWidgets('the page alone (its address opened, or reloaded on the web): back leads home', (tester) async {
    final ride = OnBoardRide();
    await pumpApp(tester, ride.backend, overrides: ride.overrides, positionFeed: ride.feed);
    GoRouter.of(tester.element(find.byType(Scaffold).first)).go(Routes.onBoard);
    await settle(tester);
    expect(find.text(currentL10n.onBoardTitle), findsOneWidget);
    await tapOn(tester, find.byTooltip(currentL10n.back));
    expect(find.text(currentL10n.homeSearchHint), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('minutes at the platform, then the train leaves: found within 30 s, no longer the station\'s departures', (tester) async {
    final ride = OnBoardRide(accuracy: 60, trains: const {'QAHA': 0, 'NEGE': -300});
    await open(tester, ride);
    await ride.through(tester, -240, -3, at: (_) => LatLng(chatelet.lat, chatelet.lon));
    expect(find.text(currentL10n.onBoardStill), findsOneWidget);
    await ride.through(tester, 0, 30);
    expect(search(tester).guesses.first.vehicle?.id, 'QAHA');
    expect(find.text('QAHA · Vincennes'), findsOneWidget);
    expect(find.byType(TrainDepartureRow), findsNothing);
    await closeApp(tester);
  });

  testWidgets('walking along the line: still waiting, no train shown', (tester) async {
    final ride = OnBoardRide();
    await open(tester, ride);
    await ride.through(tester, 0, 180, at: (second) => ride.way.path.line.pointAt(300 + second * 1.3), speed: 1.3);
    expect(search(tester).stage, OnBoardStage.still);
    expect(search(tester).guesses, isEmpty);
    await closeApp(tester);
  });

  testWidgets('in the metro: said not recognized yet, not taken for the RER beside it', (tester) async {
    final ride = OnBoardRide();
    ride.backend.get('/api/v2/line-paths', [
      LinePaths(line: metro1, paths: [[for (final stop in ride.way.branch.stops) [stop.lon, stop.lat]]]).toJson(),
    ]);
    await open(tester, ride);
    await ride.through(tester, 20, 100);
    expect(find.text(currentL10n.onBoardUnsupported), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('its vehicles not followed in real time: the line and its direction, opening the line', (tester) async {
    final ride = OnBoardRide(trains: const {});
    // Alone on its tracks: nothing else would tell it from the metro
    ride.backend.get('/api/v2/line-paths', [
      LinePaths(line: rerA, paths: [[for (final stop in ride.way.branch.stops) [stop.lon, stop.lat]]]).toJson(),
    ]);
    await open(tester, ride);
    await ride.through(tester, 20, 140);
    expect(find.text(currentL10n.onBoardMaybe), findsOneWidget);
    expect(find.text(currentL10n.onBoardUntracked), findsOneWidget);
    expect(find.text(currentL10n.towards('Vincennes')), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('riding where no line runs: not found after two minutes, searched again on demand', (tester) async {
    final ride = OnBoardRide();
    await open(tester, ride);
    await ride.through(tester, 0, 150, at: (second) => LatLng(48.8700 + second * 0.00015, 2.3470), speed: 16);
    expect(find.text(currentL10n.onBoardNotFound), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.onBoardAgain));
    expect(search(tester).stage, isNot(OnBoardStage.notFound));
    await closeApp(tester);
  });

  testWidgets('the location refused: said, with the way to allow it', (tester) async {
    final ride = OnBoardRide();
    await pumpApp(tester, ride.backend, overrides: ride.overrides, positionFeed: ride.feed, position: null);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    container.read(routerProvider).push('/on-board');
    await settle(tester);
    expect(find.text(currentL10n.onBoardTitle), findsWidgets);
    expect(ride.feed.opened, isNull);
    await closeApp(tester);
  });
}
