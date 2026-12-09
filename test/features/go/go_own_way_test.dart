import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/go/go_guidance.dart';
import 'package:website_app/features/go/go_state.dart';
import 'package:website_app/features/go/go_tracker.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/samples.dart';

/// The user walking to the station their own way, not Navitia's path: another street, another entrance (principle 7
/// of `docs/go-tracking.md`, "When the user gets onto the platform")
void main() {
  setUp(() => useLocale(const Locale('fr')));

  final start = DateTime.utc(2026, 12, 8, 8, 0);
  DateTime at(int minutes, [int seconds = 0]) => start.add(Duration(minutes: minutes, seconds: seconds));

  /// [north] and [east] meters from Châtelet's stop
  LatLng near(double north, double east) =>
      LatLng(chatelet.lat + north / 111320, chatelet.lon + east / (111320 * math.cos(chatelet.lat * math.pi / 180)));
  List<double> lonLat(LatLng point) => [point.longitude, point.latitude];
  JourneyPoint pointAt(String name, LatLng point) => JourneyPoint(name: name, lat: point.latitude, lon: point.longitude);

  // A walk of 600 m east along a street 150 m south of the platform, to an entrance there, then Navitia's access
  // through the station: 150 m, 160 s (Saint-Lazare by the rue Intérieure); the metro 1 at 8:10 from there
  final entrance = near(-150, 0);
  final walk = JourneySection(
    kind: SectionKind.walk,
    departure: at(0),
    arrival: at(8),
    duration: 480,
    from: pointAt('10 rue du Départ', near(-150, -600)),
    to: point(chatelet),
    length: 600,
    shape: [lonLat(near(-150, -600)), lonLat(near(-150, -300)), lonLat(entrance)],
    steps: const [
      WalkStep(instruction: 'Marchez vers l\'est', length: 600, duration: 536),
      WalkStep(instruction: 'Vous êtes arrivé à votre destination.', offset: 600),
      WalkStep(instruction: 'Accédez à Châtelet', length: 150, duration: 160, offset: 600),
    ],
  );
  final plan = journey([walk, transit(at(10), 480, via: [gareDeLyon])]);
  final tracker = GoTracker(plan);

  GoInput fix(DateTime now, LatLng position, {double speed = 1.4, double accuracy = 5}) =>
      GoInput(now: now, position: position, accuracy: accuracy, speed: speed, fixAt: now);

  GoState state(GoProgress progress, LatLng position, {Departure? vehicle}) => GoState(
        tracker: tracker,
        request: const JourneyRequest(),
        progress: progress,
        startedAt: at(0),
        plannedArrival: plan.arrival,
        position: position,
        vehicle: vehicle,
        vehicleStep: vehicle == null ? null : 1,
      );

  test('a fix far off the path is no progress along it: its closest point the path\'s end, the walk goes on', () {
    // 6 December: 234 m off the path, its closest point its end, the walk ended 260 m from Bécon
    final (progress, _) = tracker.update(tracker.initial(), fix(at(2), near(-400, 100)));
    expect(progress.phase, GoPhase.moving);
    expect(progress.along, 0);

    // On it, as usual
    final (onPath, _) = tracker.update(tracker.initial(), fix(at(2), near(-140, -300)));
    expect(onPath.along, closeTo(300, 5));
  });

  test('a fix at a vehicle\'s speed by the path is no progress along it: still on the train before', () {
    final (progress, _) = tracker.update(tracker.initial(), fix(at(2), near(-150, -300), speed: 12));
    expect(progress.along, 0);
    expect(progress.joined, isFalse);
  });

  test('off the path, the meters left: straight to a point of it ahead, a third longer, then along it', () {
    final progress = tracker.initial();
    // On the path: along it
    expect(tracker.walkLeft(progress, near(-150, -300)), closeTo(600, 5));
    // A street 120 m north of it, 300 m from the entrance: straight there (323 m) a third longer, not the 600 m of the
    // path from where it was left
    expect(tracker.walkLeft(progress, near(-30, -300)), closeTo(323 * 1.3, 5));
    expect(tracker.ownWaySeconds(progress, near(-150, -300), 1.12), isNull);
  });

  test('off the path, getting onto the platform: the shorter of rejoining the path and going toward the stop', () {
    final progress = tracker.initial();
    // 301 m from the stop: straight to 150 m of it (as close as the entrance), a third longer, then all the access
    final own = tracker.ownWaySeconds(progress, near(-30, -300), 1.12)!;
    expect(own, closeTo(151.5 * 1.3 / 1.12 + 160, 2));
    // Rejoining the path: 420 m and all the access, longer
    final ready = readyAtRide(state(progress, near(-30, -300)), 1, at(2));
    expect(ready.difference(at(2)).inSeconds, closeTo(own, 2));
    // In the station, 57 m from the stop: the share of the access left from there
    expect(tracker.ownWaySeconds(progress, near(40, -40), 1.12), closeTo(160 * 56.6 / 150, 2));
  });

  test('in the station by another way than the path\'s: the walk ends, with only the access left from there', () {
    // 57 m from the stop, nearer it than the entrance Navitia leads to, on the platform's stretch of the line
    final (inside, _) = tracker.update(tracker.initial(), fix(at(3), near(40, -40)));
    expect(inside.phase, GoPhase.waiting);
    expect(tracker.onPlatformAt(inside)!.difference(at(3)).inSeconds, closeTo(160 * 56.6 / 150, 2));

    // At the path's end: all the access
    final (atEntrance, _) = tracker.update(tracker.initial().copyWith(along: 590), fix(at(3), entrance));
    expect(atEntrance.phase, GoPhase.waiting);
    expect(tracker.onPlatformAt(atEntrance), at(3).add(const Duration(seconds: 160)));

    // Nearer the stop than the entrance, but not on the line's stretch where its vehicle stands: still walking
    final (outside, _) = tracker.update(tracker.initial(), fix(at(3), near(140, 0)));
    expect(outside.phase, GoPhase.moving);
  });

  test('the departure aimed at, kept while possibly caught, is not faded in the departures card', () {
    // 112 m before the entrance on the path: on the platform 100 s + 160 s from now
    final progress = tracker.initial().copyWith(along: 488);
    final now = at(4);
    final ready = now.add(const Duration(seconds: 260));
    expect(readyAtRide(state(progress, near(-150, -112)), 1, now).difference(ready).inSeconds.abs(), lessThanOrEqualTo(1));
    // Aimed at, leaving 30 s after: kept, not faded; one leaving 10 s after is
    final kept = departure(ready.add(const Duration(seconds: 30)));
    expect(catchableFrom(state(progress, near(-150, -112), vehicle: kept), 1, now), kept.time);
    final tight = departure(ready.add(const Duration(seconds: 10)));
    final from = catchableFrom(state(progress, near(-150, -112), vehicle: tight), 1, now);
    expect(from.difference(ready.add(catchMargin)).inSeconds.abs(), lessThanOrEqualTo(1));
  });
}
