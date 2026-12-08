import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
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
  Future<({ProviderContainer container, GoController controller, void Function(List<Ride>) list, void Function(int, int, {double accuracy, double along}) fix, DateTime Function() now, void Function(DateTime) setNow})>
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
      list: (List<Ride> next) {
        rides = next;
        container.invalidate(rideOptionsProvider);
      },
      fix: (int minutes, int seconds, {double accuracy = 8, double along = 0}) {
        time = at(minutes, seconds);
        final point = step.line.pointAt(along);
        fixes.add(Position(latitude: point.latitude, longitude: point.longitude, timestamp: time, accuracy: accuracy,
            altitude: 0, altitudeAccuracy: 0, heading: 0, headingAccuracy: 0, speed: 0, speedAccuracy: 0.5));
      },
      now: () => time,
      setNow: (DateTime value) => time = value,
    );
  }

  test('taken back off a late train by the fixes: said, and that train kept aimed at while the list drops it a minute',
      () async {
    final a = train('A', at(6), at(6), platform: '2');
    final b = train('B', at(12), at(12), platform: '4');
    final go = await harness([a, b]);
    GoState state() => go.container.read(goControllerProvider)!;
    // On the platform, then only rough positions under the roof (Saint-Lazare, Nov 30)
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

    // Still about the stop, 30 s apart: back to waiting, and said
    go.fix(8, 0, accuracy: 80, along: 15);
    await pumpEventQueue();
    go.fix(8, 30, accuracy: 80, along: 5);
    await pumpEventQueue();
    expect(state().progress.phase, GoPhase.waiting);
    expect(goGlance(state(), go.now()).action, currentL10n.goStillAt('Châtelet'));
    expect(goGlance(state(), go.now()).tone, GoTone.warn);

    // The list drops the late train a minute, then lists it again: never another train on another platform meanwhile
    go.list([b]);
    for (var second = 0; second <= 90; second += 15) {
      go.fix(9, second, accuracy: 80, along: 10);
      await pumpEventQueue();
      expect(state().vehicle?.trainNumber, 'A', reason: 'at 9:$second');
    }
    go.list([train('A', at(6), at(11), platform: '2'), b]);
    go.fix(11, 0, accuracy: 80, along: 10);
    await pumpEventQueue();
    expect(state().vehicle?.trainNumber, 'A');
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
}
