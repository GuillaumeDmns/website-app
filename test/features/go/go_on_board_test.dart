import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/location/location_providers.dart';
import 'package:website_app/core/location/position_feed.dart';
import 'package:website_app/core/platform/live_journey.dart';
import 'package:website_app/features/go/go_controller.dart';
import 'package:website_app/features/go/go_tracker.dart';
import 'package:website_app/features/journey/journey_providers.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/features/journey/journey_retime.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/fake_backend.dart';
import '../../support/samples.dart';
import '../../support/standard_backend.dart';
import '../../support/test_container.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useLocale(const Locale('fr'));

  test('on board, GO follows the train the user is on, guessed without a word: a direct one runs through the stations', () async {
    final now = DateTime.now().toUtc();
    Ride train(String number, DateTime departs, List<StopAreaSummary> stops) => ride(departs, trainNumber: number).copyWith(stops: [
          for (final (index, stop) in stops.indexed)
            JourneyStop(name: stop.name, lat: stop.lat, lon: stop.lon, time: departs.add(Duration(minutes: 3 * index))),
        ]);
    // The RER A planned through Gare de Lyon to Nation, leaving now; an express straight to Nation leaves 30 s later
    final plan = journey([transit(now, 480, line: rerA, via: [gareDeLyon])]);
    final backend = standardBackend();
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
          train('1', now, [chatelet, gareDeLyon, nation]).toJson(),
          train('2', now.add(const Duration(seconds: 30)), [chatelet, nation]).toJson(),
        ]));
    final fixes = StreamController<Position>.broadcast();
    addTearDown(fixes.close);
    final container = testContainer(backend, overrides: [
      positionFeedProvider.overrideWithValue(PositionFeed(open: (_) => fixes.stream)),
      liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
      userLocationProvider.overrideWith((ref) => Stream.value(LatLng(chatelet.lat, chatelet.lon))),
    ]);
    container.listen(goControllerProvider, (_, _) {});
    final controller = container.read(goControllerProvider.notifier);

    // Waiting at Châtelet: the departures seen
    controller.start(plan, const JourneyRequest());
    await pumpEventQueue();
    final step = container.read(goControllerProvider)!.tracker.steps.single;
    final lyon = step.stopAlongs[1];
    Position fix(double along, DateTime time) {
      final point = step.line.pointAt(along);
      return Position(
        latitude: point.latitude,
        longitude: point.longitude,
        timestamp: time,
        accuracy: 8,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: 15,
        speedAccuracy: 0.5,
      );
    }

    // Seen leaving about when both did: the one followed for now
    var time = DateTime.now();
    fixes.add(fix(150, time));
    await pumpEventQueue();
    expect(container.read(goControllerProvider)!.progress.phase, GoPhase.onBoard);
    expect(container.read(goControllerProvider)!.journey.rides.single.stops, hasLength(3));

    // Through Gare de Lyon at 15 m/s: the express, not the train stopping there
    for (var along = lyon - 600; along < lyon + 600; along += 45) {
      time = time.add(const Duration(seconds: 3));
      fixes.add(fix(along, time));
      await pumpEventQueue();
    }
    await pumpEventQueue();

    final state = container.read(goControllerProvider)!;
    expect(state.journey.rides.single.stops.map((stop) => stop.name), ['Châtelet', 'Nation']);
    expect(state.progress.phase, GoPhase.onBoard);
    expect(state.tracker.stopsLeft(state.progress), 1);
    // Nothing said about it
    expect(state.progress.issue, isNull);
    expect(state.retained, isNull);

    controller.stop();
  });

  test('walking to the stop, GO aims at the departure the user can catch arriving first, without a word', () async {
    final now = DateTime.now().toUtc();
    DateTime at(int minutes) => now.add(Duration(minutes: minutes));
    Ride train(String number, int leaves, int arrives) =>
        ride(at(leaves), trainNumber: number, ride: Duration(minutes: arrives - leaves));
    // 8 min of walk to Châtelet as Navitia plans it, the train of +4 min planned (the user starts late): about 7.5 min
    // away at a usual pace, give or take 2: the train of +9 arriving at +17 possibly caught, the direct of +11 arriving
    // at +16 surely
    final plan = journey([walk(now, 480), transit(at(4), 480, line: rerA, via: [gareDeLyon])]);
    final backend = standardBackend();
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
          train('1', 4, 12).toJson(),
          train('2', 9, 17).toJson(),
          train('3', 11, 16).toJson(),
        ]));
    final fixes = StreamController<Position>.broadcast();
    addTearDown(fixes.close);
    var time = now;
    final container = testContainer(backend, overrides: [
      positionFeedProvider.overrideWithValue(PositionFeed(open: (_) => fixes.stream)),
      liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
      userLocationProvider.overrideWith((ref) => Stream.value(LatLng(address.lat, address.lon))),
      goClockProvider.overrideWithValue(() => time),
    ]);
    container.listen(goControllerProvider, (_, _) {});
    final controller = container.read(goControllerProvider.notifier);

    controller.start(plan, const JourneyRequest());
    await pumpEventQueue();
    // At the door for half a minute
    for (var second = 0; second <= 30; second += 5) {
      time = now.add(Duration(seconds: second));
      fixes.add(Position(
        latitude: address.lat + second * 1e-6,
        longitude: address.lon,
        timestamp: time,
        accuracy: 8,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: 0,
        speedAccuracy: 0.5,
      ));
      await pumpEventQueue();
    }
    for (var k = 0; k < 5; k++) {
      await pumpEventQueue();
    }

    final state = container.read(goControllerProvider)!;
    expect(state.progress.step, 0);
    expect(state.journey.rides.single.departure, at(11));
    expect(state.vehicle?.trainNumber, '3');
    // Nothing said about it
    expect(state.retained, isNull);
    expect(state.progress.issue, isNull);

    // The user chooses the train of +9 arriving later: theirs while they can catch it, whatever arrives first
    await controller.choose(1, train('2', 9, 17), byUser: true);
    for (var second = 35; second <= 120; second += 5) {
      time = now.add(Duration(seconds: second));
      fixes.add(Position(
        latitude: address.lat + second * 1e-6,
        longitude: address.lon,
        timestamp: time,
        accuracy: 8,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: 0,
        speedAccuracy: 0.5,
      ));
      await pumpEventQueue();
    }
    expect(container.read(goControllerProvider)!.vehicle?.trainNumber, '2');

    controller.stop();
  });

  test('the train waited for leaves without the user on the platform: gone from the departures, it is no longer "at the '
      'stop", and the next one is aimed at without a word', () async {
    final now = DateTime.now().toUtc();
    DateTime at(int minutes, [int seconds = 0]) => now.add(Duration(minutes: minutes, seconds: seconds));
    Ride train(String number, int leaves, {bool atStop = false}) {
      final leaving = ride(at(leaves), trainNumber: number);
      return leaving.copyWith(departure: leaving.departure.copyWith(atStop: atStop ? true : null));
    }

    final plan = journey([transit(at(2), 480, line: rerA, via: [gareDeLyon])]);
    var rides = [train('1', 2, atStop: true), train('2', 9)];
    final backend = standardBackend();
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([for (final ride in rides) ride.toJson()]));
    final fixes = StreamController<Position>.broadcast();
    addTearDown(fixes.close);
    var time = now;
    final container = testContainer(backend, overrides: [
      positionFeedProvider.overrideWithValue(PositionFeed(open: (_) => fixes.stream)),
      liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
      userLocationProvider.overrideWith((ref) => Stream.value(LatLng(chatelet.lat, chatelet.lon))),
      goClockProvider.overrideWithValue(() => time),
    ]);
    container.listen(goControllerProvider, (_, _) {});
    final controller = container.read(goControllerProvider.notifier);
    controller.start(plan, const JourneyRequest());
    await pumpEventQueue();

    // On the platform from +1 to +5, the train of +2 at the stop until it leaves, then gone from the list
    for (var second = 60; second <= 300; second += 10) {
      time = now.add(Duration(seconds: second));
      if (second == 150) {
        rides = [train('2', 9)];
        container.invalidate(rideOptionsProvider);
      }
      fixes.add(Position(
        latitude: chatelet.lat + second % 7 * 1e-6,
        longitude: chatelet.lon,
        timestamp: time,
        accuracy: 8,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: 0,
        speedAccuracy: 0.5,
      ));
      await pumpEventQueue();
    }

    // On the platform before it left: let go, the next one aimed at without a word
    final state = container.read(goControllerProvider)!;
    expect(state.progress.phase, GoPhase.waiting);
    expect(state.journey.rides.single.departure, at(9));
    expect(state.progress.issue, isNull);
    expect(state.retained, isNull);

    controller.stop();
  });

  test('seated early in a late train at a terminus, far down the platform: GO waits with it, never follows the one '
      'leaving on time meanwhile, nor gets the user off at that one\'s arrival', () async {
    final base = DateTime.now().toUtc();
    DateTime at(int minutes, [int seconds = 0]) => base.add(Duration(minutes: minutes, seconds: seconds));
    var time = at(4);
    Ride train(String number, DateTime aimed, DateTime departs, {bool atStop = false}) =>
        ride(departs, aimed: aimed, trainNumber: number).copyWith(
          departure: departure(departs, aimed: aimed, trainNumber: number).copyWith(atStop: atStop ? true : null),
          stops: [
            for (final (index, stop) in [chatelet, gareDeLyon, nation].indexed)
              JourneyStop(name: stop.name, lat: stop.lat, lon: stop.lon, time: aimed.add(Duration(minutes: 4 * index))),
          ],
        );
    // The train planned at 8:06 leaves at 8:12, standing at the platform meanwhile; another one leaves on time at 8:07
    final plan = journey([transit(at(6), 480, line: rerA, via: [gareDeLyon])]);
    final backend = standardBackend();
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
          train('A', at(6), at(12), atStop: true).toJson(),
          train('B', at(7), at(7)).toJson(),
        ]));
    final fixes = StreamController<Position>.broadcast();
    addTearDown(fixes.close);
    final container = testContainer(backend, overrides: [
      positionFeedProvider.overrideWithValue(PositionFeed(open: (_) => fixes.stream)),
      liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
      userLocationProvider.overrideWith((ref) => Stream.value(LatLng(chatelet.lat, chatelet.lon))),
      goClockProvider.overrideWithValue(() => time),
    ]);
    container.listen(goControllerProvider, (_, _) {});
    final controller = container.read(goControllerProvider.notifier);
    controller.start(plan, const JourneyRequest());
    await pumpEventQueue();
    final step = container.read(goControllerProvider)!.tracker.steps.single;
    Position fix(double along, {double speed = 0}) {
      final point = step.line.pointAt(along);
      // A GPS standing still wanders by a few centimeters: each fix a new one (see positionSince)
      return Position(latitude: point.latitude + time.second % 7 * 1e-6, longitude: point.longitude, timestamp: time,
          accuracy: 8, altitude: 0, altitudeAccuracy: 0, heading: 0, headingAccuracy: 0, speed: speed, speedAccuracy: 0.5);
    }

    // Seated 420 m from the stop's point from 8:04 to 8:12; the train at the next platform leaving on time at 8:07
    // arrives first, and is aimed at: the user staying, it is let go without a word
    while (time.isBefore(at(12))) {
      fixes.add(fix(420));
      await pumpEventQueue();
      final state = container.read(goControllerProvider)!;
      expect(state.progress.phase, GoPhase.waiting, reason: '$time');
      expect(state.progress.issue, isNull, reason: '$time');
      time = time.add(const Duration(seconds: 20));
    }

    // It leaves at 8:12
    for (var along = 430.0; along < 1100; along += 36) {
      fixes.add(fix(along, speed: 12));
      await pumpEventQueue();
      time = time.add(const Duration(seconds: 3));
    }
    var state = container.read(goControllerProvider)!;
    expect(state.progress.phase, GoPhase.onBoard);
    // On the times the API gives that train, six minutes late: the delay GO measures is little more than that
    expect(state.journey.rides.single.departure, at(12));
    expect(state.progress.shift.inSeconds, inInclusiveRange(-90, 60));

    // Into a tunnel: the GPS gives its last position again. Past the arrival of the one that left at 8:07 (8:15), still
    // on board; off about 8:19
    final last = fix(1100, speed: 12);
    while (time.isBefore(at(18, 30))) {
      time = time.add(const Duration(seconds: 30));
      fixes.add(Position(latitude: last.latitude, longitude: last.longitude, timestamp: time, accuracy: 8, altitude: 0,
          altitudeAccuracy: 0, heading: 0, headingAccuracy: 0, speed: 12, speedAccuracy: 0.5));
      await pumpEventQueue();
      state = container.read(goControllerProvider)!;
      expect(state.progress.phase, GoPhase.onBoard, reason: '$time');
    }
    time = at(20, 30);
    fixes.add(Position(latitude: last.latitude, longitude: last.longitude, timestamp: time, accuracy: 8, altitude: 0,
        altitudeAccuracy: 0, heading: 0, headingAccuracy: 0, speed: 12, speedAccuracy: 0.5));
    await pumpEventQueue();
    expect(container.read(goControllerProvider)!.progress.phase, GoPhase.arrived);

    controller.stop();
  });

  _sameMinuteTests();
  _earlierVehicleTests();
}

/// The user, quicker than planned, boards a vehicle leaving before the one aimed at (T6 at Mail de la Plaine, 4 December
/// 2026: the tram of 18:26 taken, the ride card left on the one of 18:30)
void _earlierVehicleTests() {
  for (final platformSeconds in [55, 5]) {
    test('walking quicker than planned, the user boards the vehicle before the one aimed at: the ride follows that one '
        '(${platformSeconds}s on the platform)', () async {
      final now = DateTime.now().toUtc();
      DateTime at(int seconds) => now.add(Duration(seconds: seconds));
      // A metro without train numbers nor missions, every 4 min; 8 min of walk planned, the one of +9 min aimed at
      Ride metro(int leaves) => ride(at(leaves), ride: const Duration(minutes: 8));
      final plan = journey([walk(now, 480), transit(at(540), 480)]);
      final backend = standardBackend();
      backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
            metro(300).toJson(),
            metro(540).toJson(),
            metro(780).toJson(),
          ]));
      final fixes = StreamController<Position>.broadcast();
      addTearDown(fixes.close);
      var time = now;
      final container = testContainer(backend, overrides: [
        positionFeedProvider.overrideWithValue(PositionFeed(open: (_) => fixes.stream)),
        liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
        userLocationProvider.overrideWith((ref) => Stream.value(LatLng(address.lat, address.lon))),
        goClockProvider.overrideWithValue(() => time),
      ]);
      container.listen(goControllerProvider, (_, _) {});
      final controller = container.read(goControllerProvider.notifier);
      controller.start(plan, const JourneyRequest());
      await pumpEventQueue();
      final steps = container.read(goControllerProvider)!.tracker.steps;
      Position fix(GoStep step, double along, double speed) {
        final point = step.line.pointAt(along);
        return Position(
          latitude: point.latitude,
          longitude: point.longitude,
          timestamp: time,
          accuracy: 6,
          altitude: 0,
          altitudeAccuracy: 0,
          heading: 0,
          headingAccuracy: 0,
          speed: speed,
          speedAccuracy: 0.5,
        );
      }

      Future<void> send(int second, GoStep step, double along, double speed) async {
        time = at(second);
        fixes.add(fix(step, along, speed));
        await pumpEventQueue();
      }

      // The walk in 4 min, then on the platform until the metro of +5 min leaves with the user
      final walkLength = steps[0].line.length;
      final walked = 300 - platformSeconds;
      for (var second = 0; second <= walked; second += 5) {
        await send(second, steps[0], walkLength * second / walked, walkLength / walked);
      }
      for (var second = walked + 5; second < 300; second += 5) {
        await send(second, steps[1], 10, 0);
      }
      for (var second = 300; second <= 420; second += 5) {
        await send(second, steps[1], 10 + (second - 300) * 10.0, 10);
      }
      for (var k = 0; k < 5; k++) {
        await pumpEventQueue();
      }

      final state = container.read(goControllerProvider)!;
      expect(state.progress.phase, GoPhase.onBoard);
      // About then (where the user stands in the metro isn't known)
      expect(state.progress.departedAt!.difference(at(300)).inSeconds.abs(), lessThanOrEqualTo(20));
      // The ride's times are that metro's: arriving at +13 min, not +17
      expect(state.journey.rides.single.departure, at(300));
      expect(state.tracker.steps[1].section.arrival, at(780));

      controller.stop();
    });
  }
}

/// No notification nor screen kept on in the tests
void _sameMinuteTests() {
  test('two trains leaving the same minute: the one arriving first aimed at, the one the user chooses followed, its '
      'mission the header\'s', () async {
    final now = DateTime.now().toUtc();
    final leaves = now.add(const Duration(minutes: 5));
    Ride train(String mission, int minutes) => ride(leaves, ride: Duration(minutes: minutes))
        .copyWith(departure: departure(leaves, mission: mission));
    // Planned on the stopping one (10 min); a direct one leaves the same minute and arrives 4 min sooner
    final plan = journey([transit(leaves, 600, line: rerA)]);
    final backend = standardBackend();
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([train('NOPE', 10).toJson(), train('SEBU', 6).toJson()]));
    final container = testContainer(backend, overrides: [
      positionFeedProvider.overrideWithValue(PositionFeed(open: (_) => const Stream.empty())),
      liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
      userLocationProvider.overrideWith((ref) => Stream.value(LatLng(chatelet.lat, chatelet.lon))),
    ]);
    container.listen(goControllerProvider, (_, _) {});
    final controller = container.read(goControllerProvider.notifier);

    controller.start(plan, const JourneyRequest());
    await pumpEventQueue();
    // The direct, arriving first, is aimed at on its own
    expect(container.read(goControllerProvider)!.vehicle?.mission, 'SEBU');

    // The user chooses the stopping one: theirs, whatever arrives first
    await controller.choose(0, train('NOPE', 10), byUser: true);
    await pumpEventQueue();
    expect(container.read(goControllerProvider)!.vehicle?.mission, 'NOPE');

    controller.stop();
  });

  test('a ride other lines do too: their departures waited for as well, one of theirs taken puts the ride on its line',
      () async {
    final now = DateTime.now().toUtc();
    DateTime at(int minutes) => now.add(Duration(minutes: minutes));
    // The metro 1 planned at +8 to Gare de Lyon, which the RER A does too: at +5, 3 min
    final plan = journey([transit(at(8), 480, to: gareDeLyon).copyWith(alternatives: [rerA])]);
    final backend = standardBackend();
    backend.on('GET', '/api/v2/lines/*/rides', (request) {
      final segments = request.uri.pathSegments;
      final line = segments[segments.indexOf('lines') + 1];
      final departures = line == rerA.id
          ? [ride(at(5), ride: const Duration(minutes: 3), trainNumber: 'ZEBU')]
          : [ride(at(8)), ride(at(14))];
      return FakeResponse([for (final ride in departures) ride.toJson()]);
    });
    final container = testContainer(backend, overrides: [
      positionFeedProvider.overrideWithValue(PositionFeed(open: (_) => const Stream.empty())),
      liveJourneyProvider.overrideWithValue(_NoLiveJourney()),
      userLocationProvider.overrideWith((ref) => Stream.value(LatLng(chatelet.lat, chatelet.lon))),
    ]);
    container.listen(goControllerProvider, (_, _) {});
    final controller = container.read(goControllerProvider.notifier);

    controller.start(plan, const JourneyRequest());
    for (var k = 0; k < 5; k++) {
      await pumpEventQueue();
    }
    // Both lines' departures asked; the RER A, surely caught and arriving 8 min sooner, aimed at on its own as GO does
    // for any departure: the ride goes on its line, the metro one of its others, still the trip planned
    expect(backend.requestsTo('/api/v2/lines/${rerA.id}/rides'), isNotEmpty);
    var state = container.read(goControllerProvider)!;
    var section = state.journey.rides.single;
    expect(section.line, rerA);
    expect(section.alternatives, [metro1]);
    expect(section.arrival, at(8));
    expect(state.vehicle?.trainNumber, 'ZEBU');
    expect(sameTrip(state.journey, plan), isTrue);

    // The user takes the planned metro after all: back on its line, kept while it can be caught
    await controller.choose(0, ride(at(8)).copyWith(lineId: metro1.id), byUser: true);
    for (var k = 0; k < 5; k++) {
      await pumpEventQueue();
    }
    state = container.read(goControllerProvider)!;
    section = state.journey.rides.single;
    expect(section.line, metro1);
    expect(section.alternatives, [rerA]);
    expect(state.vehicle?.time, at(8));

    controller.stop();
  });
}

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
