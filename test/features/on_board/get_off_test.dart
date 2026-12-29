import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/location/location_providers.dart';
import 'package:website_app/core/location/position_feed.dart';
import 'package:website_app/core/platform/app_shown.dart';
import 'package:website_app/core/platform/live_journey.dart';
import 'package:website_app/features/journey/journey_labels.dart';
import 'package:website_app/features/go/go_controller.dart';
import 'package:website_app/features/go/go_tracker.dart';
import 'package:website_app/features/lines/line_vehicles.dart';
import 'package:website_app/features/on_board/get_off.dart';
import 'package:website_app/features/vehicle/vehicle_ride.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/fake_live_journey.dart';
import '../../support/memory_store.dart';
import '../../support/samples.dart';
import '../../support/standard_backend.dart';
import '../../support/test_container.dart';

/// Told when to get off the vehicle the user is in ("Je suis à bord"): the journey GO follows from it
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useLocale(const Locale('fr'));
  final now = DateTime.utc(2026, 12, 21, 8);
  DateTime at(int minutes) => now.add(Duration(minutes: minutes));

  const vincennes = StopAreaSummary(id: 'IDFM:70009', name: 'Vincennes', lat: 48.8474, lon: 2.4334, lines: [rerA]);
  final refs = [for (final stop in [chatelet, gareDeLyon, nation, vincennes]) StopRef(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon)];
  final branch = LineBranch(headsign: 'Vincennes', tripCount: 10, stops: refs, shape: [for (final stop in refs) [stop.lon, stop.lat]]);
  final detail = LineDetail(line: rerA, directions: [LineDirection(directionId: 0, branches: [branch])]);
  final path = BranchPath(branch);

  /// The train from Châtelet at 8:00, at Gare de Lyon at 8:03, Nation 8:06, Vincennes 8:09; the stops before [ahead]
  /// served, [at] where it is
  RideData ride(int ahead, double? where) => RideData(stops: [
        for (final (index, stop) in refs.indexed) RideStop(stopId: stop.id, name: stop.name, time: at(index * 3), served: index < ahead),
      ], at: where);

  JourneyOption? journeyTo(RideData ride, int alighting) =>
      getOffJourney(detail: detail, branch: branch, path: path, ride: ride, alighting: alighting, destination: 'Vincennes', now: now);

  test('between two stops: from the one it left, to the one chosen, at their times, on the line\'s path', () {
    final between = ride(2, 1.4);
    expect(getOffStops(between), [2, 3]);
    final section = journeyTo(between, 3)!.sections.single;
    expect(section.kind, SectionKind.transit);
    expect((section.from!.stopAreaId, section.to!.stopAreaId), (gareDeLyon.id, vincennes.id));
    expect((section.departure, section.arrival, section.duration), (at(3), at(9), 360));
    expect([for (final stop in section.stops) stop.name], ['Gare de Lyon', 'Nation', 'Vincennes']);
    expect((section.line, section.headsign, section.realtime), (rerA, 'Vincennes', true));
    expect(section.shape.first, [gareDeLyon.lon, gareDeLyon.lat]);
    expect(section.shape.last, [vincennes.lon, vincennes.lat]);
  });

  test('standing at a stop: from it, off at a later one only; still at its first stop: from there', () {
    final standing = ride(2, 2);
    expect(getOffStops(standing), [3]);
    expect(journeyTo(standing, 3)!.sections.single.from!.stopAreaId, nation.id);
    expect(journeyTo(standing, 2), isNull);

    final waiting = ride(0, -0.001);
    expect(getOffStops(waiting), [1, 2, 3]);
    expect(journeyTo(waiting, 1)!.sections.single.from!.stopAreaId, chatelet.id);
  });

  test('picked at the platform: in it once it stands there or has left, never on its way to it', () {
    // Nation's platform: the train comes from Gare de Lyon, stands there, has left it
    expect(mayBeAboard(ride(2, 1.4), nation.id), isFalse);
    expect(mayBeAboard(ride(2, 2), nation.id), isTrue);
    expect(mayBeAboard(ride(3, 2.5), nation.id), isTrue);
    // Its first stop, not left yet; its stops served not given; found on board, without a platform
    expect(mayBeAboard(ride(0, -0.001), chatelet.id), isTrue);
    expect(mayBeAboard(RideData(stops: ride(0, null).stops.sublist(2), at: -0.6), chatelet.id), isTrue);
    expect(mayBeAboard(ride(2, 1.4), null), isTrue);
  });

  test('the stops it served unknown: the stop it left put in front, from the vehicle', () {
    // Only its next stops, as without its journey: between Châtelet, left at 8:00, and Gare de Lyon
    final next = RideData(stops: [for (final stop in ride(0, null).stops.skip(1)) stop], at: -0.6);
    final vehicle = Vehicle(id: 'QAHA', direction: 0, branch: 0, fromStopId: chatelet.id, toStopId: gareDeLyon.id, progress: 0.4, expectedAt: at(3), leftAt: at(0));
    final boarded = getOffRide(next, vehicle, detail);
    expect([for (final stop in boarded.stops) stop.name], ['Châtelet', 'Gare de Lyon', 'Nation', 'Vincennes']);
    expect(getOffStops(boarded), [1, 2, 3]);
    final from = journeyTo(boarded, 2)!.sections.single;
    expect((from.from!.stopAreaId, from.departure), (chatelet.id, at(0)));
  });

  test('a stop whose time isn\'t known: no journey', () {
    final unknown = RideData(stops: [...ride(2, 1.4).stops.take(3), RideStop(stopId: vincennes.id, name: vincennes.name)], at: 1.4);
    expect(journeyTo(unknown, 3), isNull);
  });

  test('GO starts on board, to the stop chosen, without saying the user is away from where the ride starts', () async {
    final container = testContainer(standardBackend(), store: MemoryStore(), overrides: [
      positionFeedProvider.overrideWithValue(PositionFeed(open: (_) => StreamController<Position>().stream)),
      liveJourneyProvider.overrideWithValue(FakeLiveJourney()),
      userLocationProvider.overrideWith((ref) => const Stream<LatLng?>.empty()),
    ]);
    container.listen(goControllerProvider, (_, _) {});
    final real = DateTime.now().toUtc();
    final live = RideData(stops: [
      for (final (index, stop) in refs.indexed) RideStop(stopId: stop.id, name: stop.name, time: real.add(Duration(minutes: index * 3 - 4)), served: index < 2),
    ], at: 1.3);
    final journey = getOffJourney(detail: detail, branch: branch, path: path, ride: live, alighting: 3, now: real)!;

    container.read(goControllerProvider.notifier).startAboard(journey);
    await pumpEventQueue();

    final state = container.read(goControllerProvider)!;
    expect((state.progress.step, state.progress.phase), (0, GoPhase.onBoard));
    expect(state.progress.away, isFalse);
    expect(state.request.to?.name, 'Vincennes');
    expect(state.tracker.journey.type, aboardJourneyType);
    expect(state.alightAlertsOff, isEmpty, reason: 'told when to get off, as on any ride');
    container.read(goControllerProvider.notifier).stop();
  });

  test('the phone away: "Descendez" rings at the stop chosen and stays, though the journey ends there', () async {
    final fixes = StreamController<Position>.broadcast();
    addTearDown(fixes.close);
    final notice = FakeLiveJourney();
    final start = DateTime.now().toUtc();
    var time = start;
    final container = testContainer(standardBackend(), store: MemoryStore(), overrides: [
      positionFeedProvider.overrideWithValue(PositionFeed(open: (_) => fixes.stream)),
      liveJourneyProvider.overrideWithValue(notice),
      userLocationProvider.overrideWith((ref) => const Stream<LatLng?>.empty()),
      goClockProvider.overrideWithValue(() => time),
      appShownProvider.overrideWith(_OffScreen.new),
    ]);
    container.listen(goControllerProvider, (_, _) {});
    // Left Gare de Lyon a minute ago, at Nation in 2 min, at Vincennes in 5
    final live = RideData(stops: [
      for (final (index, stop) in refs.indexed) RideStop(stopId: stop.id, name: stop.name, time: start.add(Duration(minutes: index * 3 - 4)), served: index < 2),
    ], at: 1.3);
    final controller = container.read(goControllerProvider.notifier);
    controller.startAboard(getOffJourney(detail: detail, branch: branch, path: path, ride: live, alighting: 3, now: start)!);
    await pumpEventQueue();

    final step = container.read(goControllerProvider)!.tracker.steps.single;
    final alongs = step.stopAlongs;
    for (var second = 0; second <= 330 && container.read(goControllerProvider)!.progress.phase != GoPhase.arrived; second += 5) {
      time = start.add(Duration(seconds: second));
      final along = second < 120
          ? alongs[0] + (alongs[1] - alongs[0]) * (60 + second) / 180
          : alongs[1] + (alongs[2] - alongs[1]) * ((second - 120) / 180).clamp(0.0, 1.0);
      final point = step.line.pointAt(along);
      fixes.add(Position(
        latitude: point.latitude,
        longitude: point.longitude,
        timestamp: time,
        accuracy: 8,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: second < 300 ? 15 : 0,
        speedAccuracy: 0.5,
      ));
      await pumpEventQueue();
    }

    expect(container.read(goControllerProvider)!.progress.phase, GoPhase.arrived);
    expect(notice.alerts, [currentL10n.alertGetOffNow]);
    expect(notice.alertShown, currentL10n.alertGetOffNow, reason: 'the end of the journey leaves it');

    // "Terminer" takes it away
    controller.stop();
    expect(notice.alertShown, isNull);
  });
}

/// The app off screen, the phone in a pocket
class _OffScreen extends AppShown {
  @override
  bool build() => false;
}
