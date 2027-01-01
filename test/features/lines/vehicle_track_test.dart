import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/core/utils/geo.dart';
import 'package:website_app/features/lines/line_vehicles.dart';
import 'package:website_app/features/lines/vehicle_track.dart';

void main() {
  group('speeding up and braking', () {
    test('a metro running 600 m in a minute speeds up for 13 s, a too short time makes a triangle', () {
      final share = speedUpShare(600, 60, 1);
      expect(share * 60, closeTo(12.7, 0.1));
      // Its steady speed covers the stretch in time: 46 km/h
      expect(600 / 60 * speedFactor(0.5, share) * 3.6, closeTo(45.6, 0.2));
      expect(speedUpShare(600, 20, 1), 0.5);
      expect(speedUpShare(0, 60, 1), 0);
    });

    test('slow to leave and to arrive, faster between, on time at both ends', () {
      for (final speedUp in [0.0, 0.05, 0.21, 0.5]) {
        expect(distanceShare(0, speedUp), 0);
        expect(distanceShare(1, speedUp), 1);
        var before = 0.0;
        for (var t = 0.0; t <= 1.0001; t += 0.01) {
          final share = distanceShare(t, speedUp);
          expect(share, greaterThanOrEqualTo(before - 1e-12));
          // The same braking as speeding up
          expect(distanceShare(1 - t, speedUp), closeTo(1 - share, 1e-9));
          // Its inverse
          expect(timeShareAt(share, speedUp), closeTo(t.clamp(0, 1), 1e-9));
          before = share;
        }
      }
      expect(distanceShare(0.1, 0.21), lessThan(0.1));
      expect(distanceShare(0.5, 0.21), closeTo(0.5, 1e-9));
    });

    test('its speeds cover the stretch, still at both ends', () {
      const speedUp = 0.21;
      var covered = 0.0;
      const steps = 10000;
      for (var i = 0; i < steps; i++) {
        covered += speedFactor((i + 0.5) / steps, speedUp) / steps;
      }
      expect(covered, closeTo(1, 1e-4));
      expect(speedFactor(0, speedUp), 0);
      expect(speedFactor(1, speedUp), 0);
      expect(speedFactor(0.5, speedUp), closeTo(1 / (1 - speedUp), 1e-9));
    });
  });

  group('VehicleTrack', () {
    final fetchedAt = DateTime.utc(2026, 12, 15, 8, 0);
    // Four stops 733 m apart, eastwards
    const branch = LineBranch(headsign: 'Est', tripCount: 10, stops: [
      StopRef(id: 'IDFM:1', name: 'Un', lat: 48.85, lon: 2.30),
      StopRef(id: 'IDFM:2', name: 'Deux', lat: 48.85, lon: 2.31),
      StopRef(id: 'IDFM:3', name: 'Trois', lat: 48.85, lon: 2.32),
      StopRef(id: 'IDFM:4', name: 'Quatre', lat: 48.85, lon: 2.33),
    ]);
    final path = BranchPath(branch);
    final stretch = path.stopAlongs[1];

    VehicleCall call(String stopId, Duration fromFetch, {Duration? departure}) => VehicleCall(
          stopId: stopId,
          stopName: stopId,
          expectedAt: fetchedAt.add(fromFetch),
          departureAt: departure == null ? null : fetchedAt.add(departure),
        );
    // Halfway through its time to Deux (in a minute), then Trois at 3:00, Quatre at 5:00
    final vehicle = Vehicle(
      id: 'v1',
      destination: 'Quatre',
      direction: 0,
      branch: 0,
      fromStopId: 'IDFM:1',
      toStopId: 'IDFM:2',
      toStopName: 'Deux',
      progress: 0.5,
      expectedAt: fetchedAt.add(const Duration(minutes: 1)),
      calls: [
        call('IDFM:2', const Duration(minutes: 1)),
        call('IDFM:3', const Duration(minutes: 3)),
        call('IDFM:4', const Duration(minutes: 5)),
      ],
    );
    DateTime at(Duration fromFetch) => fetchedAt.add(fromFetch);
    final track = VehicleTrack.of(vehicle, fetchedAt, TransportMode.metro, path)!;

    test('halfway through its time is halfway along, faster than its mean speed, slowing down to the stop', () {
      expect(track.alongAt(fetchedAt), closeTo(stretch / 2, 0.5));
      // Its stretch takes 2 min: steady at 6.4 m/s past 30 s, more than its mean 6.1 m/s
      expect(track.alongAt(at(const Duration(seconds: 30))), greaterThan(stretch * 0.75));
      expect(track.speedAt(at(const Duration(seconds: 30))), greaterThan(stretch / 120));
      expect(track.speedAt(at(const Duration(seconds: 58))), lessThan(stretch / 120 / 2));
      expect(track.alongAt(at(const Duration(minutes: 1))), closeTo(stretch, 0.01));
    });

    test('stands at its stop, then runs on to the next ones on their times, and stays at the last one', () {
      final standing = track.stateAt(at(const Duration(minutes: 1, seconds: 10)));
      expect(standing.vehicle.toStopId, 'IDFM:2');
      expect(isAtStop(standing.vehicle, standing.progress), isTrue);
      expect(track.speedAt(at(const Duration(minutes: 1, seconds: 10))), 0);
      // A metro stands 20 s: it leaves at 1:20, the time it may move next
      expect(track.movesAfter(at(const Duration(minutes: 1, seconds: 10))), at(const Duration(minutes: 1, seconds: 20)));

      final running = track.stateAt(at(const Duration(minutes: 2, seconds: 10)));
      expect(running.vehicle.fromStopId, 'IDFM:2');
      expect(running.vehicle.toStopId, 'IDFM:3');
      expect(running.progress, closeTo(0.5, 0.01));
      expect(track.alongAt(at(const Duration(minutes: 3))), closeTo(path.stopAlongs[2], 0.01));

      final last = track.stateAt(at(const Duration(minutes: 9)));
      expect(last.vehicle.toStopId, 'IDFM:4');
      expect(last.progress, 1);
      expect(track.movesAfter(at(const Duration(minutes: 9))), isNull);
    });

    test('the time it was measured leaving is of the stop left before only', () {
      final measured = VehicleTrack.of(vehicle.copyWith(leftAt: fetchedAt), fetchedAt, TransportMode.metro, path)!;
      expect(measured.stateAt(at(const Duration(seconds: 30))).vehicle.leftAt, fetchedAt);
      expect(measured.stateAt(at(const Duration(minutes: 2, seconds: 10))).vehicle.leftAt, isNull);
    });

    test('says what vehicleAt says of where it goes, and never goes back', () {
      var before = 0.0;
      for (var second = 0; second <= 400; second += 2) {
        final time = at(Duration(seconds: second));
        final state = track.stateAt(time);
        final logic = vehicleAt(vehicle, fetchedAt, time, TransportMode.metro, serves: path.served.contains);
        expect((state.vehicle.fromStopId, state.vehicle.toStopId), (logic.vehicle.fromStopId, logic.vehicle.toStopId),
            reason: 'at $second s');
        expect(isAtStop(state.vehicle, state.progress), isAtStop(logic.vehicle, logic.progress), reason: 'at $second s');
        final along = track.alongAt(time);
        expect(along, greaterThanOrEqualTo(before - 1e-9));
        before = along;
      }
    });

    test('waits where its trip starts until its time, and has no track off its branch', () {
      final waiting = vehicle.copyWith(fromStopId: null, progress: 1, expectedAt: at(const Duration(seconds: 30)), calls: [
        call('IDFM:2', const Duration(seconds: 30)),
        call('IDFM:3', const Duration(minutes: 3)),
      ]);
      final start = VehicleTrack.of(waiting, fetchedAt, TransportMode.metro, path)!;
      expect(start.alongAt(fetchedAt), closeTo(stretch, 0.01));
      expect(start.movesAfter(fetchedAt), at(const Duration(seconds: 30)));
      expect(start.alongAt(at(const Duration(seconds: 40))), greaterThan(stretch));

      expect(VehicleTrack.of(vehicle.copyWith(toStopId: 'IDFM:9'), fetchedAt, TransportMode.metro, path), isNull);
    });

    test('a new fetch putting it behind where it was shown: it slows down to it, never back', () {
      // Fetched again 10 s later: still where it was 10 s ago, 10 s late on everything
      final later = at(const Duration(seconds: 10));
      final late = vehicle.copyWith(
        expectedAt: at(const Duration(minutes: 1, seconds: 10)),
        calls: [for (final c in vehicle.calls) c.copyWith(expectedAt: c.expectedAt.add(const Duration(seconds: 10)))],
      );
      final next = VehicleTrack.of(late, later, TransportMode.metro, path)!;
      final shown = next.continuing(track, later);

      expect(shown.alongAt(later), closeTo(track.alongAt(later), 0.01));
      var before = shown.alongAt(later);
      for (var ms = 0; ms <= 30000; ms += 100) {
        final along = shown.alongAt(later.add(Duration(milliseconds: ms)));
        expect(along, greaterThanOrEqualTo(before - 1e-9), reason: 'at $ms ms');
        before = along;
      }
      // Back on its new track over twice the time it was ahead
      final after = later.add(const Duration(seconds: 21));
      expect(shown.alongAt(after), closeTo(next.alongAt(after), 0.01));
      expect(shown.stateAt(after), next.stateAt(after));
    });

    test('a new fetch putting it ahead: it hurries there, and stands until it leaves', () {
      final later = at(const Duration(seconds: 10));
      final early = vehicle.copyWith(
        progress: 0.75,
        expectedAt: at(const Duration(seconds: 40)),
        calls: [for (final c in vehicle.calls) c.copyWith(expectedAt: c.expectedAt.subtract(const Duration(seconds: 20)))],
      );
      final next = VehicleTrack.of(early, later, TransportMode.metro, path)!;
      final shown = next.continuing(track, later);

      expect(shown.alongAt(later), closeTo(track.alongAt(later), 0.01));
      expect(shown.speedAt(later.add(const Duration(seconds: 5))), greaterThan(next.speedAt(later.add(const Duration(seconds: 5)))));
      final after = later.add(const Duration(seconds: 31));
      expect(shown.alongAt(after), closeTo(next.alongAt(after), 0.01));
    });

    test('far off where a new fetch puts it, or on another path: it glides there, or is there', () {
      final later = at(const Duration(seconds: 10));
      // At Trois already
      final far = vehicle.copyWith(
        fromStopId: 'IDFM:2',
        toStopId: 'IDFM:3',
        progress: 1,
        expectedAt: later,
        calls: [call('IDFM:3', const Duration(seconds: 10)), call('IDFM:4', const Duration(minutes: 3))],
      );
      final next = VehicleTrack.of(far, later, TransportMode.metro, path)!;
      final shown = next.continuing(track, later);
      expect(shown.alongAt(later), closeTo(track.alongAt(later), 0.01));
      expect(shown.speedAt(later.add(const Duration(milliseconds: 750))), greaterThan(100));
      final glided = later.add(VehicleTrack.glideTime);
      expect(shown.alongAt(glided), closeTo(next.alongAt(glided), 0.01));
      // Standing at Trois meanwhile: it may move at once
      expect(shown.movesAfter(later), later);

      final otherPath = VehicleTrack.of(far, later, TransportMode.metro, BranchPath(branch))!;
      expect(otherPath.continuing(track, later).alongAt(later), otherPath.alongAt(later));
    });

    test('the camera of a vehicle followed halfway to its next stop, half as fast', () {
      final next = LatLng(48.85, 2.31);
      final halfway = HalfwayTo(track, next);
      final time = at(const Duration(seconds: 20));
      final point = halfway.at(time)!.point;
      final vehiclePoint = track.placeAt(time).point;
      expect(point.longitude, closeTo((vehiclePoint.longitude + next.longitude) / 2, 1e-9));
      expect(halfway.speedAt(time), track.speedAt(time) / 2);
      expect(metersBetween(point, next), closeTo(metersBetween(vehiclePoint, next) / 2, 0.5));
    });
  });

  group('VehicleTracks', () {
    final fetchedAt = DateTime.utc(2026, 12, 15, 8, 0);
    const branch = LineBranch(headsign: 'Est', tripCount: 10, stops: [
      StopRef(id: 'IDFM:1', name: 'Un', lat: 48.85, lon: 2.30),
      StopRef(id: 'IDFM:2', name: 'Deux', lat: 48.85, lon: 2.31),
    ]);
    final path = BranchPath(branch);
    Vehicle vehicle(DateTime expectedAt) => Vehicle(
          id: 'v1',
          destination: 'Deux',
          direction: 0,
          branch: 0,
          fromStopId: 'IDFM:1',
          toStopId: 'IDFM:2',
          progress: 0.5,
          expectedAt: expectedAt,
        );

    test('the same while the fetch is the same, each one going on from the one before', () {
      final tracks = VehicleTracks();
      final first = [vehicle(fetchedAt.add(const Duration(minutes: 1)))];
      final made = tracks.of(first, fetchedAt, TransportMode.metro, (_) => path, now: fetchedAt);
      expect(tracks.of(first, fetchedAt, TransportMode.metro, (_) => path, now: fetchedAt.add(const Duration(seconds: 1))),
          same(made));

      final later = fetchedAt.add(const Duration(seconds: 30));
      final second = [vehicle(later.add(const Duration(minutes: 1)))];
      final next = tracks.of(second, later, TransportMode.metro, (_) => path, now: later);
      expect(next, isNot(same(made)));
      expect(next['v1']!.correction, isNotNull);
      expect(next['v1']!.alongAt(later), closeTo(made['v1']!.alongAt(later), 0.01));
      expect(tracks.of(second, later, TransportMode.metro, (_) => null, from: [1], now: later), isEmpty);
    });
  });

  test('the map moves what moves each half pixel, 25 times a second at most, once a second at least', () {
    // A metro at 12.7 m/s seen at zoom 14 in Paris: 4 px a second
    expect(MapMotion.delay(12.7, 48.85, 14)!.inMilliseconds, closeTo(124, 2));
    expect(MapMotion.delay(25, 48.85, 19), MapMotion.fastest);
    expect(MapMotion.delay(1, 48.85, 10), MapMotion.slowest);
    expect(MapMotion.delay(0, 48.85, 14), isNull);
  });
}
