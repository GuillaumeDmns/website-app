import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/core/platform/go_system.dart';
import 'package:website_app/core/platform/live_journey.dart';
import 'package:website_app/features/follow/follow_widgets.dart';
import 'package:website_app/features/go/go_controller.dart';
import 'package:website_app/features/go/go_state.dart';
import 'package:website_app/features/go/go_tracker.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/features/lines/line_screen.dart';
import 'package:website_app/features/lines/line_vehicles.dart';
import 'package:website_app/features/lines/widgets/line_stop_tile.dart';
import 'package:website_app/features/lines/widgets/vehicle_follow_card.dart';
import 'package:website_app/features/stops/widgets/stop_departures_card.dart';
import 'package:website_app/features/vehicle/vehicle_ride.dart';
import 'package:website_app/features/vehicle/vehicle_screen.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/fake_backend.dart';
import '../support/fake_live_journey.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// A vehicle's page: the same actions wherever it was opened from (V4)
void main() {
  /// The RER A's UPAC of Châtelet's board, between Auber and Châtelet, and its journey
  void withTheTrain(FakeBackend backend) {
    final now = DateTime.now().toUtc();
    DateTime at(int minutes) => now.add(Duration(minutes: minutes));
    final calls = [
      VehicleCall(stopId: chatelet.id, stopName: 'Châtelet', expectedAt: at(5), platform: 'A'),
      VehicleCall(stopId: gareDeLyon.id, stopName: 'Gare de Lyon', expectedAt: at(8)),
      VehicleCall(stopId: nation.id, stopName: 'Nation', expectedAt: at(11)),
    ];
    final train = Vehicle(
      id: 'SNCF:154101',
      name: 'UPAC',
      destination: 'Fontenay-sous-Bois',
      direction: 0,
      branch: 0,
      fromStopId: 'IDFM:70011',
      toStopId: chatelet.id,
      toStopName: 'Châtelet',
      progress: 0.2,
      expectedAt: at(5),
      calls: calls,
    );
    const auber = StopRef(id: 'IDFM:70011', name: 'Auber', lat: 48.8722, lon: 2.3297);
    StopRef ref(StopAreaSummary stop) => StopRef(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon);
    backend.get('/api/v2/lines/C01742', LineDetail(line: rerA, directions: [
      LineDirection(directionId: 0, branches: [
        LineBranch(headsign: 'Fontenay-sous-Bois', tripCount: 100, stops: [auber, ref(chatelet), ref(gareDeLyon), ref(nation)]),
      ]),
    ]).toJson());
    backend.get('/api/v2/lines/C01742/disruptions', []);
    backend.get('/api/v2/lines/C01742/vehicles', [train.toJson()]);
    backend.get('/api/v2/lines/C01742/run', VehicleRun(
      id: 'SNCF:154101',
      name: 'UPAC',
      trainNumber: '154101',
      destination: 'Fontenay-sous-Bois',
      vehicle: train,
      past: [PastCall(stopId: 'IDFM:70011', stopName: 'Auber', departure: at(-1), measured: true)],
      next: calls,
    ).toJson());
  }

  MapOverlay overlay(WidgetTester tester) {
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    return container.read(mapOverlaysProvider)[container.read(routerLocationProvider)]!;
  }

  testWidgets('from a departure: follow it on the map, be notified of it, its line', (tester) async {
    final live = FakeLiveJourney();
    final backend = standardBackend();
    withTheTrain(backend);
    await pumpApp(tester, backend, overrides: [liveJourneyProvider.overrideWithValue(live)]);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.byType(TrainDepartureRow));
    expect(find.byType(VehicleScreen), findsOneWidget);
    expect(find.byType(VehicleRide), findsOneWidget);

    // Its mission and where it goes; its platform here, when it left Auber (measured)
    expect(find.text('UPAC · Fontenay-sous-Bois'), findsOneWidget);
    expect(find.textContaining(currentL10n.vehicleLeftFrom('Auber', '')), findsOneWidget);

    // Every action at once
    expect(find.text(currentL10n.vehicleFollow), findsOneWidget);
    expect(find.text(currentL10n.vehicleNotify), findsOneWidget);
    expect(find.text(currentL10n.vehicleLine), findsOneWidget);

    // Notified of its departure from Châtelet, without the long press: then "Ne plus me notifier"
    await tapOn(tester, find.text(currentL10n.vehicleNotify));
    expect(live.departures.single.title, 'RER A · Fontenay-sous-Bois');
    expect(find.byType(FollowBar), findsOneWidget);
    expect(find.text(currentL10n.vehicleNotify), findsNothing);
    await tapOn(tester, find.text(currentL10n.vehicleNotifyStop));
    expect(live.stops, greaterThan(0));
    expect(find.text(currentL10n.vehicleNotify), findsOneWidget);

    // Followed on the map: its card; every stop again while still followed, "Arrêter le suivi" instead of "Suivre"
    await tapOn(tester, find.text(currentL10n.vehicleFollow));
    expect(find.byType(VehicleFollowCard), findsOneWidget);
    // Its ride on the page's rail, folded to three stops: Auber left, Châtelet next (in bold), Gare de Lyon (V5)
    final card = find.byType(VehicleFollowCard);
    expect(find.descendant(of: card, matching: find.byType(VehicleRide)), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('Auber')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('Gare de Lyon')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('Nation')), findsNothing);
    expect(find.descendant(of: card, matching: find.text(currentL10n.rideMoreStops(1, 'Nation'))), findsOneWidget);
    // The map on the train and its next station, between them, further out than for a bus; "Recentrer" with a train
    final follow = overlay(tester).follow!;
    expect(follow.overhead, isTrue);
    expect(follow.zoom, lessThanOrEqualTo(15));
    expect(follow.icon, Icons.train);
    await tapOn(tester, find.text(currentL10n.vehicleAllStops));
    expect(find.byType(VehicleRide), findsOneWidget);
    expect(find.text(currentL10n.vehicleFollow), findsNothing);
    expect(overlay(tester).follow, isNotNull);
    // Esc as the system's Back: following stops, the page stays
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byType(VehicleScreen), findsOneWidget);
    expect(find.text(currentL10n.vehicleFollow), findsOneWidget);
    expect(overlay(tester).follow, isNull);

    // Its line, in its direction, from this stop
    await tapOn(tester, find.text(currentL10n.vehicleLine));
    expect(find.byType(LineScreen), findsOneWidget);
    final location = Uri.parse(ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerLocationProvider));
    expect(location.queryParameters, {'at': chatelet.id, 'dir': '0', 'vehicle': 'SNCF:154101'});
    // Its stop and the train put forward on the line's list (V8), the train selected on the map with its next stop
    expect(tester.widget<LineVehicleMark>(find.byType(LineVehicleMark)).selected, isTrue);
    final tile = tester.widget<LineStopTile>(find.widgetWithText(LineStopTile, 'Châtelet'));
    expect(tile.origin, currentL10n.rideYourStation);
    expect(find.descendant(of: find.widgetWithText(LineStopTile, 'Châtelet'), matching: find.text(currentL10n.rideYourStation)), findsOneWidget);
    expect(tester.widget<LineStopTile>(find.widgetWithText(LineStopTile, 'Nation')).origin, isNull);
    expect([for (final pin in overlay(tester).pins) if (pin.child case final VehicleCapsule capsule when capsule.selected) capsule], hasLength(1));
    expect(find.byType(VehicleCallout), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets("from a line opened without a stop: follow and line, nothing to be notified of", (tester) async {
    final backend = standardBackend();
    withTheTrain(backend);
    await pumpApp(tester, backend);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    container.read(routerProvider).push(Routes.vehicle(rerA.id, vehicle: 'SNCF:154101'));
    await settle(tester);

    expect(find.text(currentL10n.vehicleFollow), findsOneWidget);
    expect(find.text(currentL10n.vehicleLine), findsOneWidget);
    expect(find.text(currentL10n.vehicleNotify), findsNothing);

    await closeApp(tester);
  });

  testWidgets('a short turn: drawn from its first stop to its terminus, the rest of its branch faint', (tester) async {
    final backend = standardBackend();
    final now = DateTime.now().toUtc();
    const line = [
      StopRef(id: 'IDFM:1', name: 'Saint-Rémy', lat: 48.70, lon: 2.07),
      StopRef(id: 'IDFM:2', name: 'Massy', lat: 48.72, lon: 2.26),
      StopRef(id: 'IDFM:3', name: 'Antony', lat: 48.75, lon: 2.30),
      StopRef(id: 'IDFM:4', name: 'Denfert', lat: 48.83, lon: 2.33),
      StopRef(id: 'IDFM:5', name: 'Aéroport', lat: 49.00, lon: 2.57),
    ];
    final calls = [
      VehicleCall(stopId: 'IDFM:3', stopName: 'Antony', expectedAt: now.add(const Duration(minutes: 5))),
      VehicleCall(stopId: 'IDFM:4', stopName: 'Denfert', expectedAt: now.add(const Duration(minutes: 15))),
    ];
    final train = Vehicle(
      id: 'short', name: 'JPZZ10', destination: 'Denfert', direction: 0, branch: 0, fromStopId: 'IDFM:2', toStopId: 'IDFM:3',
      toStopName: 'Antony', progress: 0.2, expectedAt: calls.first.expectedAt, calls: calls,
    );
    backend.get('/api/v2/lines/C01742', LineDetail(line: rerA, directions: const [
      LineDirection(directionId: 0, branches: [LineBranch(headsign: 'Aéroport', tripCount: 100, stops: line)]),
    ]).toJson());
    backend.get('/api/v2/lines/C01742/vehicles', [train.toJson()]);
    backend.get('/api/v2/lines/C01742/run', VehicleRun(
      id: 'short', name: 'JPZZ10', destination: 'Denfert', vehicle: train,
      past: [PastCall(stopId: 'IDFM:2', stopName: 'Massy', departure: now.subtract(const Duration(minutes: 1)), measured: true)],
      next: calls,
    ).toJson());
    await pumpApp(tester, backend);
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerProvider).push(Routes.vehicle(rerA.id, vehicle: 'short'));
    await settle(tester);

    final [faint, done, ahead] = overlay(tester).paths;
    expect(done.points.first.latitude, closeTo(48.72, 0.001));
    expect(ahead.points.last.latitude, closeTo(48.83, 0.001));
    // Before Massy and after Denfert
    expect(faint.points.last.latitude, closeTo(48.72, 0.001));
    expect(faint.parts.single.first.latitude, closeTo(48.83, 0.001));
    expect(faint.parts.single.last.latitude, closeTo(49.00, 0.001));
    double opacityOf(String name) => overlay(tester).pins.firstWhere((pin) => pin.label == name).opacity;
    expect([for (final stop in line) opacityOf(stop.name)], [0.25, 0.45, 1, 1, 0.25]);

    await closeApp(tester);
  });

  testWidgets('the vehicle moved along between two fetches: its row says where it goes now', (tester) async {
    final backend = standardBackend();
    withTheTrain(backend);
    final now = DateTime.now().toUtc();
    // Fetched before it reached Châtelet, which it has left since
    backend.get('/api/v2/lines/C01742/vehicles', [
      Vehicle(
        id: 'SNCF:154101', name: 'UPAC', destination: 'Fontenay-sous-Bois', direction: 0, branch: 0,
        fromStopId: 'IDFM:70011', toStopId: chatelet.id, toStopName: 'Châtelet', progress: 0.9,
        expectedAt: now.subtract(const Duration(minutes: 2)),
        calls: [
          VehicleCall(stopId: chatelet.id, stopName: 'Châtelet', expectedAt: now.subtract(const Duration(minutes: 2))),
          VehicleCall(stopId: gareDeLyon.id, stopName: 'Gare de Lyon', expectedAt: now.add(const Duration(minutes: 3))),
        ],
      ).toJson(),
    ]);
    await pumpApp(tester, backend);
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerProvider).push(Routes.vehicle(rerA.id, vehicle: 'SNCF:154101'));
    await settle(tester);

    expect(find.textContaining(currentL10n.rideOnTheWay('Gare de Lyon', '')), findsOneWidget);
    expect(find.textContaining(currentL10n.rideOnTheWay('Châtelet', '')), findsNothing);

    await closeApp(tester);
  });

  testWidgets("a bus's departure the backend doesn't match to a journey: the bus due at the stop then", (tester) async {
    final backend = standardBackend();
    final now = DateTime.now().toUtc();
    DateTime at(int seconds) => now.add(Duration(seconds: seconds));
    // The RATP gives a bus's departure without planned time: no journey found by it
    backend.get('/api/v2/stops/IDFM:70001/departures', StopDepartures(stop: chatelet, realtimeAvailable: true, lines: [
      LineDepartures(line: bus38, destination: 'Gare de Lyon', departures: [departure(at(360))]),
    ]).toJson());
    backend.get('/api/v2/lines/C02000/run', {'message': 'Vehicle journey not found'}, status: 404);
    backend.get('/api/v2/lines/C02000/vehicles', [
      // Another one, later
      Vehicle(id: 'later', destination: 'Gare de Lyon', direction: 0, branch: 0, fromStopId: 'IDFM:1', toStopId: 'IDFM:2',
          toStopName: 'Hôtel de Ville', progress: 0.1, expectedAt: at(600),
          calls: [VehicleCall(stopId: chatelet.id, stopName: 'Châtelet', expectedAt: at(900))]).toJson(),
      // Due at Châtelet a minute after the time the stop says
      Vehicle(id: 'bus', destination: 'Gare de Lyon', direction: 0, branch: 0, fromStopId: 'IDFM:1', toStopId: 'IDFM:2',
          toStopName: 'Hôtel de Ville', progress: 0.5, expectedAt: at(120), calls: [
        VehicleCall(stopId: 'IDFM:2', stopName: 'Hôtel de Ville', expectedAt: at(120)),
        VehicleCall(stopId: chatelet.id, stopName: 'Châtelet', expectedAt: at(420)),
      ]).toJson(),
    ]);
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.descendant(of: find.byType(LineDeparturesRow), matching: find.text('Gare de Lyon')));

    expect(find.byType(VehicleScreen), findsOneWidget);
    expect(find.text(currentL10n.vehicleRunNotFoundOf('bus')), findsNothing);
    expect(find.textContaining(currentL10n.rideOnTheWay('Hôtel de Ville', '')), findsOneWidget);
    expect(find.text(currentL10n.rideYourStop), findsOneWidget);
    expect(find.text(currentL10n.vehicleFollow), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('notified: a bell on its departure, the bar over the map still shown with the sheet raised', (tester) async {
    final live = FakeLiveJourney();
    final backend = standardBackend();
    withTheTrain(backend);
    await pumpApp(tester, backend, overrides: [liveJourneyProvider.overrideWithValue(live)]);
    await tapOn(tester, find.text('Châtelet'));
    expect(find.byType(FollowedBell), findsNothing);
    await tapOn(tester, find.byType(TrainDepartureRow));
    await tapOn(tester, find.text(currentL10n.vehicleNotify));
    await tester.binding.handlePopRoute();
    await settle(tester);

    // Its row on the stop's board
    expect(find.descendant(of: find.byType(TrainDepartureRow), matching: find.byType(FollowedBell)), findsOneWidget);
    // The sheet raised as far as it goes: under the bar, never over it
    await tester.drag(find.text(currentL10n.nextDepartures), const Offset(0, -900));
    await settle(tester);
    final sheetTop = tester.getTopLeft(find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Material)).first).dy;
    expect(tester.getBottomLeft(find.byType(FollowBar)).dy, lessThanOrEqualTo(sheetTop));
    expect(find.byType(FollowBar).hitTestable(), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('notifications off: said by Me notifier and on the bar, one tap from turning them on', (tester) async {
    final checks = _NotificationsOff();
    final backend = standardBackend();
    withTheTrain(backend);
    await pumpApp(tester, backend, overrides: [
      liveJourneyProvider.overrideWithValue(FakeLiveJourney()),
      goSystemChecksProvider.overrideWithValue(checks),
    ]);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.byType(TrainDepartureRow));

    expect(find.text(currentL10n.followNotificationsOffLong), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.vehicleNotify));
    expect(find.byTooltip(currentL10n.followNotificationsOff), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.followNotificationsOffLong));
    expect(checks.fixed, [GoSystemIssue.notificationsOff]);

    await closeApp(tester);
  });

  testWidgets('GO following a journey: not notified of a departure besides, and said why', (tester) async {
    final backend = standardBackend();
    withTheTrain(backend);
    final now = DateTime.now().toUtc();
    final plan = journey([walk(now, 240)]);
    final going = GoState(
      tracker: GoTracker(plan),
      request: const JourneyRequest(),
      progress: GoProgress(step: 0, phase: GoPhase.moving, lastFixAt: DateTime.now()),
      startedAt: now,
      plannedArrival: plan.arrival,
    );
    await pumpApp(tester, backend, overrides: [
      liveJourneyProvider.overrideWithValue(FakeLiveJourney()),
      goControllerProvider.overrideWith(() => _Going(going)),
    ]);
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerProvider).push(Routes.stop(chatelet.id));
    await settle(tester);
    await tapOn(tester, find.byType(TrainDepartureRow));

    final button = find.ancestor(of: find.text(currentL10n.vehicleNotify), matching: find.byWidgetPredicate((widget) => widget is ButtonStyleButton));
    expect(tester.widget<ButtonStyleButton>(button).onPressed, isNull);
    expect(find.text(currentL10n.followGoRunning), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets("offline, a train's page says so, not that the train isn't followed; tried again on demand", (tester) async {
    final backend = standardBackend();
    withTheTrain(backend);
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    backend.down = true;
    await tapOn(tester, find.byType(TrainDepartureRow).first);
    expect(find.byType(VehicleScreen), findsOneWidget);
    expect(find.text(currentL10n.errorServerUnreachable), findsOneWidget);
    expect(find.text(currentL10n.vehicleRunNotFoundOf('other')), findsNothing);

    backend.down = false;
    await tapOn(tester, find.text(currentL10n.retry));
    expect(find.text(currentL10n.errorServerUnreachable), findsNothing);
    expect(find.byType(VehicleRide), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('a train already followed is no longer once the server is gone, its page opened again or not', (tester) async {
    final backend = standardBackend();
    withTheTrain(backend);
    // Still the latest for a while, as the server says
    for (final path in ['/api/v2/lines/C01742/vehicles', '/api/v2/lines/C01742/run']) {
      final answer = backend.answerOf(path);
      backend.on('GET', path, (_) => FakeResponse(answer, maxAge: 31));
    }
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.byType(TrainDepartureRow).first);
    expect(find.byType(VehicleRide), findsOneWidget);

    // Left open: said at the next refresh, instead of going on along its planned times
    backend.down = true;
    await settle(tester, const Duration(seconds: 40));
    expect(find.byType(VehicleRide), findsNothing);
    expect(find.text(currentL10n.errorServerUnreachable), findsOneWidget);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    expect(container.read(mapOverlaysProvider)[container.read(routerLocationProvider)]!.pins.where((pin) => pin.rotation != null), isEmpty);

    // Opened again
    await tapOn(tester, find.byTooltip(currentL10n.back));
    await tapOn(tester, find.byType(TrainDepartureRow).first);
    expect(find.byType(VehicleRide), findsNothing);
    expect(find.text(currentL10n.errorServerUnreachable), findsOneWidget);

    backend.down = false;
    await tapOn(tester, find.text(currentL10n.retry));
    expect(find.byType(VehicleRide), findsOneWidget);
    await closeApp(tester);
  });
}

class _NotificationsOff extends GoSystemChecks {
  final fixed = <GoSystemIssue>[];

  @override
  Future<GoSystemIssue?> issue() async => GoSystemIssue.notificationsOff;

  @override
  Future<void> fix(GoSystemIssue issue) async => fixed.add(issue);
}

class _Going extends GoController {
  _Going(this.initial);

  final GoState initial;

  @override
  GoState? build() => initial;
}
