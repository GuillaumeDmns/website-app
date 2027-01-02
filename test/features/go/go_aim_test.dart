import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/core/location/location_providers.dart';
import 'package:website_app/core/location/position_feed.dart';
import 'package:website_app/core/platform/live_journey.dart';
import 'package:website_app/features/go/go_controller.dart';
import 'package:website_app/features/go/go_glance.dart';
import 'package:website_app/features/go/go_state.dart';
import 'package:website_app/features/go/go_trace.dart';
import 'package:website_app/features/go/go_tracker.dart';
import 'package:website_app/features/journey/journey_providers.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/fake_backend.dart';
import '../../support/fake_live_journey.dart';
import '../../support/samples.dart';
import '../../support/standard_backend.dart';
import '../../support/test_container.dart';

/// GO's controller on a simulated clock, a train from Châtelet: which departure it aims at and what it says of it
/// The line L, above ground (a rough position staying put there is the user staying put)
const lineL = LineSummary(id: 'C01740', name: 'L', longName: 'Transilien L', mode: TransportMode.transilien, color: 'D3A0D3', textColor: '000000');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => useLocale(const Locale('fr')));

  final base = DateTime.now().toUtc();
  DateTime at(int minutes, [int seconds = 0]) => base.add(Duration(minutes: minutes, seconds: seconds));
  Ride train(String? number, DateTime aimed, DateTime departs, {String? platform, String? mission, int perStop = 4}) =>
      ride(departs, aimed: aimed, trainNumber: number, ride: Duration(minutes: 2 * perStop)).copyWith(
        departure: departure(departs, aimed: aimed, trainNumber: number).copyWith(platform: platform, mission: mission),
        stops: [
          for (final (index, stop) in [chatelet, gareDeLyon, nation].indexed)
            JourneyStop(name: stop.name, lat: stop.lat, lon: stop.lon, time: departs.add(Duration(minutes: perStop * index))),
        ],
      );

  /// GO started on the RER A of [planned] (minutes from now), the departures listed being [listed]'s
  Future<({ProviderContainer container, GoController controller, FakeBackend backend, void Function(List<Ride>) list, void Function(int, int, {double accuracy, double along, double north, double speed}) fix, DateTime Function() now, void Function(DateTime) setNow})>
      harness(List<Ride> listed, {int planned = 6, LineSummary line = lineL}) async {
    var time = at(0);
    var rides = listed;
    final backend = standardBackend();
    backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([for (final ride in rides) ride.toJson()]));
    final fixes = StreamController<Position>.broadcast();
    addTearDown(fixes.close);
    final container = testContainer(backend, overrides: [
      positionFeedProvider.overrideWithValue(PositionFeed(open: (_) => fixes.stream, serviceEnabled: () => const Stream.empty())),
      liveJourneyProvider.overrideWithValue(FakeLiveJourney()),
      userLocationProvider.overrideWith((ref) => Stream.value(LatLng(chatelet.lat, chatelet.lon))),
      goClockProvider.overrideWithValue(() => time),
      goTraceProvider.overrideWithValue(null),
    ]);
    container.listen(goControllerProvider, (_, _) {});
    final controller = container.read(goControllerProvider.notifier);
    controller.start(journey([transit(at(planned), 480, line: line, via: [gareDeLyon])]), const JourneyRequest());
    await pumpEventQueue();
    final step = container.read(goControllerProvider)!.tracker.steps.single;
    return (
      container: container,
      controller: controller,
      backend: backend,
      list: (List<Ride> next) {
        rides = next;
        container.invalidate(rideOptionsProvider);
      },
      // [north]: that many meters north of the line, at [speed] (m/s)
      fix: (int minutes, int seconds, {double accuracy = 8, double along = 0, double north = 0, double speed = 0}) {
        time = at(minutes, seconds);
        final point = step.line.pointAt(along);
        fixes.add(Position(latitude: point.latitude + north / 111320, longitude: point.longitude, timestamp: time, accuracy: accuracy,
            altitude: 0, altitudeAccuracy: 0, heading: 0, headingAccuracy: 0, speed: speed, speedAccuracy: 0.5));
      },
      now: () => time,
      setNow: (DateTime value) => time = value,
    );
  }

  test('taken back off a late train by the fixes: said; let go once its time is long past, the next one aimed at',
      () async {
    final a = train('A', at(6), at(6), platform: '2');
    final b = train('B', at(12), at(12), platform: '4');
    final go = await harness([a, b]);
    GoState state() => go.container.read(goControllerProvider)!;
    // On the platform, then only rough positions under the roof (Saint-Lazare, Nov 30): as far as they tell, the user
    // may be in the train leaving
    go.fix(4, 0, accuracy: 8);
    await pumpEventQueue();
    for (var second = 0; second <= 75; second += 15) {
      go.fix(6, second, accuracy: 80, along: 10);
      await pumpEventQueue();
    }
    go.setNow(at(7, 5));
    go.controller.tick();
    await pumpEventQueue();
    expect(state().progress.phase, GoPhase.onBoard);
    expect(state().progress.byClock, isTrue);

    // Still about the stop, where the train surely is no longer: back to waiting, and said
    go.fix(8, 0, accuracy: 80, along: 15);
    await pumpEventQueue();
    expect(state().progress.phase, GoPhase.waiting);
    expect(goGlance(state(), go.now()).action, currentL10n.goStillAt('Châtelet'));
    expect(goGlance(state(), go.now()).tone, GoTone.warn);

    // The train two minutes and a half gone by its time, nothing saying it is still there: let go (the user was on the
    // platform before it left: not missed), the next one aimed at
    go.fix(8, 30, accuracy: 80, along: 5);
    await pumpEventQueue();
    await pumpEventQueue();
    expect(state().progress.phase, GoPhase.waiting);
    expect(state().progress.issue, isNull);
    expect(state().vehicle?.trainNumber, 'B');
    expect(goGlance(state(), go.now()).action, currentL10n.goTake('Transilien L'));
    go.controller.stop();
  });

  test('on the platform between the time announced and when the train really left: neither late for it nor still waiting for '
      'it, the next one aimed at', () async {
    final a = train('A', at(6), at(6), platform: '2');
    final b = train('B', at(12), at(12), platform: '4');
    final go = await harness([a, b]);
    GoState state() => go.container.read(goControllerProvider)!;
    // Measured leaving 20 s after its time, as a train's feed says a minute later
    go.backend.on('GET', '/api/v2/lines/*/departed',
        (_) => FakeResponse([if (!go.now().isBefore(at(7, 20))) DepartedRide(trainNumber: 'A', aimedTime: at(6), leftAt: at(6, 20)).toJson()]));
    // Rough positions of someone standing in the station, the first precise one on the platform at 6:20
    for (var second = 0; second <= 15; second += 5) {
      go.fix(6, second, accuracy: 80, along: second.toDouble());
      await pumpEventQueue();
    }
    for (var second = 20; second <= 150; second += 5) {
      go.fix(6, second, along: second % 10);
      if (second % 30 == 20) {
        go.list([if (second < 50) a, b]);
      }
      go.controller.tick();
      await pumpEventQueue();
    }
    final onPlatform = state().tracker.onPlatformAt(state().progress)!;
    expect(onPlatform.isAfter(at(6)), isTrue);
    expect(onPlatform.isBefore(at(6, 35)), isTrue);
    expect(state().progress.phase, GoPhase.waiting);
    expect(state().progress.issue, isNull);
    expect(state().vehicle?.trainNumber, 'B');
    go.controller.stop();
  });

  test('a direct train arriving first aimed at instead of the planned stopping one: said as such, a metro is not', () async {
    final stopping = train('135000', at(6), at(6), platform: 'A', mission: 'POPE');
    final direct = train('134000', at(8), at(8), platform: 'C', mission: 'PEBU', perStop: 1);
    // GO started: the direct aimed at at once, said
    final go = await harness([stopping, direct]);
    final state = go.container.read(goControllerProvider)!;
    expect(state.vehicle?.trainNumber, '134000');
    final glance = goGlance(state, go.now());
    expect(glance.action, currentL10n.goTakeInstead('PEBU'));
    expect(glance.place, 'Voie C');
    // Never "Changement de voie" for another train
    expect(glance.kicker, isNot(currentL10n.goPlatformChangedKicker));
    go.controller.stop();

    // The metro: the next one is just the next one
    final metro = await harness([train(null, at(6), at(6)), train(null, at(8), at(8), perStop: 1)], line: metro1);
    final aimed = metro.container.read(goControllerProvider)!;
    expect(aimed.vehicle?.time, at(8));
    expect(goGlance(aimed, metro.now()).action, currentL10n.goTake(metro1.label));
    metro.controller.stop();
  });

  test('a metro dropped from the list before its time, the next one aimed at: the one the user is seen leaving on', () async {
    // 6 December at La Défense, metro 1: the 16:22 dropped from the list half a minute before its time, the 16:25 aimed
    // at; the user on board the 16:22, seen at 13 m/s down the line at 16:24
    final first = train(null, at(6), at(6));
    final next = train(null, at(9), at(9));
    final go = await harness([first, next], line: metro1);
    GoState state() => go.container.read(goControllerProvider)!;
    go.fix(4, 0);
    await pumpEventQueue();
    go.fix(5, 0, along: 20, speed: 0.5);
    await pumpEventQueue();
    expect(state().vehicle?.time, at(6));
    go.list([next]);
    go.fix(5, 30, along: 40, speed: 1);
    await pumpEventQueue();
    expect(state().vehicle?.time, at(9));
    go.fix(6, 50, along: 600, speed: 13);
    await pumpEventQueue();
    expect(state().progress.phase, GoPhase.onBoard);
    // Left at its time, not on the next one's
    expect(state().progress.shift.inSeconds.abs(), lessThan(60));
    go.controller.stop();
  });

  group('missed again and again (G4)', () {
    test('no boarding 30 min past the departure first aimed at: GO ends, and says so', () async {
      final go = await harness([train('A', at(6), at(6))]);
      go.fix(4, 0);
      await pumpEventQueue();
      // Standing there (a new position each time: the same one given again would be no fix)
      for (var minute = 10; minute <= 35; minute += 5) {
        go.fix(minute, 0, along: minute % 2 * 4);
        await pumpEventQueue();
        expect(go.container.read(goControllerProvider), isNotNull, reason: 'at $minute min');
      }
      go.fix(36, 5, along: 2);
      await pumpEventQueue();
      expect(go.container.read(goControllerProvider), isNull);
      expect(go.container.read(goEndedProvider), currentL10n.goGaveUp(lineL.label, 30));
    });

    test('walking away from the stop after it left, by precise fixes: made again from where the user is, said', () async {
      final go = await harness([train('A', at(6), at(6))]);
      go.fix(4, 0);
      await pumpEventQueue();
      final asked = go.backend.requestsTo('/api/v2/journeys').length;
      // 350 m north, then further, on foot
      for (final (second, north) in [(0, 380.0), (20, 410.0), (40, 440.0), (65, 475.0)]) {
        go.fix(9, second, north: north, speed: 1.4);
        await pumpEventQueue();
      }
      expect(go.backend.requestsTo('/api/v2/journeys').length, asked + 1);
      final state = go.container.read(goControllerProvider)!;
      expect(goGlance(state, go.now()).kicker, currentL10n.goRecalculatedHere);
      go.controller.stop();
    });

    test('rough positions far away, or riding something: never made again', () async {
      final go = await harness([train('A', at(6), at(6))]);
      go.fix(4, 0);
      await pumpEventQueue();
      final asked = go.backend.requestsTo('/api/v2/journeys').length;
      // The network's positions, 2 km off and drifting
      for (final (second, north) in [(0, 2000.0), (30, 2100.0), (60, 2200.0), (90, 2300.0)]) {
        go.fix(9, second, north: north, accuracy: 150);
        await pumpEventQueue();
      }
      // Precise, but 12 m/s
      for (final (second, north) in [(0, 400.0), (30, 760.0), (60, 1120.0), (90, 1480.0)]) {
        go.fix(11, second, north: north, speed: 12);
        await pumpEventQueue();
      }
      expect(go.backend.requestsTo('/api/v2/journeys').length, asked);
      go.controller.stop();
    });

    test('missed a second time at the same stop: the next one aimed at without a word', () async {
      final go = await harness([train('A', at(6), at(6)), train('B', at(12), at(12)), train('C', at(18), at(18))]);
      // Got onto the platform late, as A left
      go.fix(6, 30);
      await pumpEventQueue();
      go.list([train('B', at(12), at(12)), train('C', at(18), at(18))]);
      go.fix(7, 30, along: 3);
      await pumpEventQueue();
      go.fix(8, 0, along: 6);
      await pumpEventQueue();
      var state = go.container.read(goControllerProvider)!;
      expect(state.vehicle?.trainNumber, 'B');
      expect(state.retained, isNotNull);
      expect(goGlance(state, go.now()).action, currentL10n.goMissedShort(lineL.label));
      // B leaves while the user still stands there, got there after... (still the same stop: missed again)
      go.list([train('C', at(18), at(18))]);
      for (var second = 0; second <= 120; second += 30) {
        go.fix(14, second, along: second / 10);
        await pumpEventQueue();
      }
      state = go.container.read(goControllerProvider)!;
      expect(state.vehicle?.trainNumber, 'C');
      expect(state.retained, isNull);
      expect(goGlance(state, go.now()).action, isNot(currentL10n.goMissedShort(lineL.label)));
      go.controller.stop();
    });
  });

  test('started away from the journey (G8): said, nothing missed, the departure aimed at counts the walk there', () async {
    final go = await harness([train('A', at(6), at(6)), train('B', at(12), at(12)), train('C', at(40), at(40))]);
    // 1.5 km north of the stop: 23 min on foot at the speed set in the app
    go.fix(1, 0, north: 1500);
    await pumpEventQueue();
    final state = go.container.read(goControllerProvider)!;
    expect(state.progress.away, isTrue);
    final glance = goGlance(state, go.now());
    expect(glance.action, currentL10n.goNotAtStart);
    expect(glance.heroUnit, 'km');
    // Neither A nor B can be caught from there
    expect(state.vehicle?.trainNumber, 'C');
    expect(glance.place, contains('L de ${formatClock(at(40))}'));
    // Long after A and B left, still there: nothing missed
    go.fix(15, 0, north: 1510);
    await pumpEventQueue();
    expect(go.container.read(goControllerProvider)!.progress.issue, isNull);
    // At the stop: no longer away
    go.fix(30, 0);
    await pumpEventQueue();
    expect(go.container.read(goControllerProvider)!.progress.away, isFalse);
    go.controller.stop();
  });

  test('started near the stop, in a train\'s platform zone 350 m down the line: away, not on the platform', () async {
    final go = await harness([train('A', at(1), at(1)), train('B', at(15), at(15))]);
    go.fix(0, 5, along: 350);
    await pumpEventQueue();
    final state = go.container.read(goControllerProvider)!;
    expect(state.progress.away, isTrue);
    // Not the one leaving in a minute, though along its platform's zone
    expect(state.vehicle?.trainNumber, 'B');
    go.controller.stop();
  });
}
