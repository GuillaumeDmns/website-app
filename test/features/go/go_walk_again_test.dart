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
import 'package:website_app/features/go/go_state.dart';
import 'package:website_app/features/go/go_trace.dart';
import 'package:website_app/features/go/go_tracker.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/fake_backend.dart';
import '../../support/fake_live_journey.dart';
import '../../support/go_replay.dart';
import '../../support/memory_store.dart';
import '../../support/samples.dart';
import '../../support/standard_backend.dart';
import '../../support/test_container.dart';

/// "Recalculer" on foot: only the walk is made again, from where the user is; the rest of the journey is kept, on a
/// later departure when the new walk misses the planned one
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useLocale(const Locale('fr'));

  final base = DateTime.now().toUtc();
  // Where the user is once off the way: 450 m north of the planned walk, beside it (see [offTheWay])
  late LatLng away;

  /// GO following [plan], the user led 450 m off its walk for two minutes: off the way
  Future<({GoController controller, FakeBackend backend, GoState Function() state, bool Function() ended, void Function(Duration) moveOn})> offTheWay(
      JourneyOption plan, FakeBackend backend, {MemoryStore? store}) async {
    var time = base;
    final fixes = StreamController<Position>.broadcast();
    addTearDown(fixes.close);
    final container = testContainer(backend, store: store, overrides: [
      positionFeedProvider.overrideWithValue(PositionFeed(open: (_) => fixes.stream, serviceEnabled: () => const Stream.empty())),
      liveJourneyProvider.overrideWithValue(FakeLiveJourney()),
      userLocationProvider.overrideWith((ref) => Stream.value(LatLng(address.lat, address.lon))),
      goClockProvider.overrideWithValue(() => time),
      if (store != null) goTraceProvider.overrideWith((ref) => GoTrace(store)),
    ]);
    container.listen(goControllerProvider, (_, _) {});
    final controller = container.read(goControllerProvider.notifier);
    controller.start(plan, JourneyRequest(to: JourneyPlace.stopArea(name: nation.name, id: nation.id, lat: nation.lat, lon: nation.lon)));
    await pumpEventQueue();
    final step = container.read(goControllerProvider)!.tracker.steps.first;
    Future<void> at(LatLng point) async {
      fixes.add(Position(latitude: point.latitude, longitude: point.longitude, timestamp: time, accuracy: 8, altitude: 0,
          altitudeAccuracy: 0, heading: 0, headingAccuracy: 0, speed: 1.3, speedAccuracy: 0.3));
      await pumpEventQueue();
      controller.tick();
      await pumpEventQueue();
    }

    await at(step.line.pointAt(20));
    for (var i = 0; i < 24; i++) {
      time = time.add(const Duration(seconds: 5));
      final beside = step.line.pointAt(40 + 6.0 * i);
      away = LatLng(beside.latitude + 0.004, beside.longitude);
      await at(away);
    }
    expect(container.read(goControllerProvider)!.progress.issue, GoIssue.offRoute);
    addTearDown(controller.stop);
    return (
      controller: controller,
      backend: backend,
      state: () => container.read(goControllerProvider)!,
      ended: () => container.read(goControllerProvider) == null,
      moveOn: (Duration elapsed) => time = time.add(elapsed),
    );
  }

  /// Navitia's walking path from [away] to Châtelet, [seconds] long
  JourneyOption walkFromAway(int seconds) => journey([
        walk(base, seconds, from: JourneyPoint(name: '', lat: away.latitude, lon: away.longitude), to: point(chatelet)).copyWith(
          shape: [
            [away.longitude, away.latitude],
            [chatelet.lon, chatelet.lat],
          ],
          length: (seconds * 1.2).round(),
        ),
      ]);

  test('on a walk to the end: only the walk again, from where the user is', () async {
    final plan = journey([walk(base, 600)]);
    final backend = standardBackend()..on('GET', '/api/v2/journeys/walk', (_) => FakeResponse(walkFromAway(840).toJson()));
    final go = await offTheWay(plan, backend);

    await go.controller.recalculate();
    await pumpEventQueue();

    final asked = backend.requestsTo('/api/v2/journeys/walk').single.uri.queryParameters;
    expect(asked['from'], '${away.latitude},${away.longitude}');
    expect(asked['to'], chatelet.id);
    expect(asked['walkingSpeed'], 'NORMAL');
    expect(backend.requestsTo('/api/v2/journeys'), isEmpty);

    final state = go.state();
    final section = state.journey.sections.single;
    expect(section.kind, SectionKind.walk);
    expect(section.length, 1008);
    expect(section.from!.lat, away.latitude);
    // The same end: the stop, under its name
    expect(section.to, point(chatelet));
    expect(state.journey.arrival, section.arrival);
    expect(section.duration, 840);
    // On it from its start, no longer off the way
    expect(state.progress.step, 0);
    expect(state.progress.issue, isNull);
    expect(state.recalculating, isFalse);
  });

  test('the walk again longer than the planned ride allows: the next departure caught', () async {
    final planned = base.add(const Duration(minutes: 8));
    final plan = journey([walk(base, 300), transit(planned, 480)]);
    final later = base.add(const Duration(minutes: 22));
    final backend = standardBackend()
      ..on('GET', '/api/v2/journeys/walk', (_) => FakeResponse(walkFromAway(900).toJson()))
      ..on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
            for (final time in [planned, later, base.add(const Duration(minutes: 30))]) ride(time).toJson(),
          ]));
    final go = await offTheWay(plan, backend);

    await go.controller.recalculate();
    await pumpEventQueue();

    final state = go.state();
    expect(backend.requestsTo('/api/v2/journeys'), isEmpty);
    // Two minutes off the way, then a quarter of an hour on foot: the 8 min one is gone, the 22 min one caught
    final metro = state.journey.sections.last;
    expect(metro.departure, later);
    expect(state.vehicle!.time, later);
    expect(state.vehicleStep, 1);
    expect(state.journey.arrival, later.add(const Duration(minutes: 8)));
    // Kept: the ride itself, and when the journey started
    expect(metro.line, metro1);
    expect(state.journey.departure, plan.departure);
    expect(state.progress.step, 0);
  });

  test('the walk again still in time: the planned departure kept', () async {
    final planned = base.add(const Duration(minutes: 16));
    final plan = journey([walk(base, 300), transit(planned, 480)]);
    final backend = standardBackend()
      ..on('GET', '/api/v2/journeys/walk', (_) => FakeResponse(walkFromAway(600).toJson()))
      ..on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
            for (final time in [planned, base.add(const Duration(minutes: 26))]) ride(time).toJson(),
          ]));
    final go = await offTheWay(plan, backend);

    await go.controller.recalculate();
    await pumpEventQueue();

    expect(go.state().journey.sections.last.departure, planned);
    expect(go.state().journey.sections.first.duration, 600);
    expect(go.state().vehicle!.time, planned);
  });

  test('traced, and played again by the GO traces', () async {
    final planned = base.add(const Duration(minutes: 8));
    final plan = journey([walk(base, 300), transit(planned, 480)]);
    final later = base.add(const Duration(minutes: 22));
    final store = MemoryStore();
    final backend = standardBackend()
      ..on('GET', '/api/v2/journeys/walk', (_) => FakeResponse(walkFromAway(900).toJson()))
      ..on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([for (final time in [planned, later]) ride(time).toJson()]));
    final go = await offTheWay(plan, backend, store: store);
    await go.controller.recalculate();
    await pumpEventQueue();
    go.controller.stop();
    await pumpEventQueue();

    final session = (await GoTrace.read(store)).single;
    final walked = (session['events'] as List).cast<Map>().where((event) => event['kind'] == 'walk').single;
    expect(walked['step'], 0);
    expect((walked['walk'] as Map)['duration'], 900);

    final replayed = await replayGoTrace(session);
    final last = replayed.last.state;
    expect(last.journey.sections.first.duration, 900);
    expect(last.journey.sections.last.departure, later);
  });

  test('no walking path: a new journey to the destination', () async {
    final plan = journey([walk(base, 600)]);
    final backend = standardBackend();
    final go = await offTheWay(plan, backend);

    await go.controller.recalculate();
    await pumpEventQueue();

    expect(backend.requestsTo('/api/v2/journeys/walk'), hasLength(1));
    expect(backend.requestsTo('/api/v2/journeys'), hasLength(1));
    expect(go.state().journey.rides, isNotEmpty);
  });

  test('ended while the journey is made again: GO stays ended', () async {
    final go = await offTheWay(journey([walk(base, 600)]), standardBackend());
    final answer = go.backend.held = Completer<void>();
    final recalculation = go.controller.recalculate();
    await pumpEventQueue();
    expect(go.state().recalculating, isTrue);

    go.controller.stop();
    answer.complete();
    await recalculation;
    await pumpEventQueue();
    // No walking path here: a new journey would have been followed, notification included
    expect(go.ended(), isTrue);
    expect(go.backend.requestsTo('/api/v2/journeys'), isEmpty);
  });

  test('another journey followed while the first one is made again: it is not replaced', () async {
    final go = await offTheWay(journey([walk(base, 600)]), standardBackend());
    final answer = go.backend.held = Completer<void>();
    final recalculation = go.controller.recalculate();
    await pumpEventQueue();

    go.moveOn(const Duration(seconds: 1));
    final other = journey([walk(base, 900)]);
    go.controller.start(other, const JourneyRequest());
    answer.complete();
    await recalculation;
    await pumpEventQueue();
    expect(go.state().journey, other);
  });
}
