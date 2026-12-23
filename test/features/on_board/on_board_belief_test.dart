import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/tracking/position_fix.dart';
import 'package:website_app/core/tracking/vehicle_profile.dart';
import 'package:website_app/features/on_board/line_finder.dart';
import 'package:website_app/features/on_board/line_way.dart';
import 'package:website_app/features/on_board/on_board_belief.dart';

/// Which vehicle the user is in, from the fixes alone, on a small network: two train lines on the same tracks for 4 km,
/// a metro and a bus
void main() {
  final start = DateTime.utc(2026, 12, 14, 8);
  DateTime at(num seconds) => start.add(Duration(milliseconds: (seconds * 1000).round()));

  /// [east] and [north] meters from a point of Paris
  LatLng place(double east, [double north = 0]) =>
      LatLng(48.9 + north / 111195, 2.3 + east / (111195 * math.cos(48.9 * math.pi / 180)));

  LineDetail line(String id, TransportMode mode, List<(double, double)> stops) {
    final places = [for (final (index, (east, north)) in stops.indexed) StopRef(id: '$id-$index', name: 'Stop $east $north', lat: place(east, north).latitude, lon: place(east, north).longitude)];
    LineBranch branch(List<StopRef> stops) =>
        LineBranch(headsign: stops.last.name, tripCount: 10, stops: stops, shape: [for (final stop in stops) [stop.lon, stop.lat]]);
    return LineDetail(line: LineSummary(id: id, name: id, mode: mode), directions: [
      LineDirection(directionId: 0, branches: [branch(places)]),
      LineDirection(directionId: 1, branches: [branch(places.reversed.toList())]),
    ]);
  }

  // Both run east on the same tracks to 4 km, then part
  final trainX = line('X', TransportMode.transilien, [(0, 0), (2000, 0), (4000, 0), (7000, 0), (10000, 0)]);
  final trainY = line('Y', TransportMode.transilien, [(0, 0), (2000, 0), (4000, 0), (6000, 2000), (8000, 4000)]);
  final metro = line('M', TransportMode.metro, [for (var i = 0; i < 9; i++) (i * 600.0, 3000.0)]);
  final bus = line('B', TransportMode.bus, [for (var i = 0; i < 12; i++) (i * 350.0, -2000.0)]);
  LineWay way(LineDetail detail, [int direction = 0]) => LineWay.of(detail).firstWhere((way) => way.direction == direction);
  List<LineWay> ways(List<LineDetail> lines) => [for (final detail in lines) ...LineWay.of(detail)];

  /// A vehicle of [on] leaving its first stop at [departs], at its usual pace
  Ride ride(LineWay on, num departs, {String? number, bool stops = true, bool realtime = true}) {
    final usual = on.usualRide;
    final shift = at(departs).difference(usual.departure.time);
    return Ride(
      departure: Departure(time: at(departs), aimedTime: at(departs), realtime: realtime, trainNumber: number),
      destination: on.branch.headsign,
      arrivalAt: usual.arrivalAt!.add(shift),
      stops: stops ? [for (final stop in usual.stops) stop.copyWith(time: stop.time!.add(shift))] : const [],
    );
  }

  LineRides rides(LineWay on, List<Ride> rides) => LineRides(
        lineId: on.line.id,
        from: LatLng(on.branch.stops.first.lat, on.branch.stops.first.lon),
        to: LatLng(on.branch.stops.last.lat, on.branch.stops.last.lon),
        rides: rides,
        receivedAt: start,
      );

  /// What a phone in the vehicle of [on] left at [departs] gives every [every] s from [from] to [to]
  List<PositionFix> seated(LineWay on, num departs, int from, int to, {int every = 5, double accuracy = 12, double north = 4}) {
    final run = ride(on, departs);
    final profile = VehicleProfile.of(run, line: on.path.line, boarding: 0, alighting: on.path.line.length, mode: on.line.mode, planned: Duration.zero);
    return [
      for (var second = from; second <= to; second += every)
        () {
          final along = profile.alongAt((second - departs).toDouble());
          final point = on.path.line.pointAt(along);
          final speed = (profile.alongAt(second - departs + 1.0) - profile.alongAt(second - departs - 1.0)) / 2;
          return PositionFix(position: LatLng(point.latitude + north / 111195, point.longitude), accuracy: accuracy, at: at(second), speed: speed);
        }(),
    ];
  }

  OnBoardBelief seen(List<PositionFix> fixes, List<LineWay> ways, {List<LineRides> rides = const [], double prior = 0.9}) {
    var belief = OnBoardBelief.start(prior: prior);
    for (final fix in fixes) {
      belief = belief.next(fix.at, fix: fix, ways: ways, rides: rides);
    }
    return belief;
  }

  group('the line', () {
    LinePaths paths(LineDetail detail) => LinePaths(line: detail.line, paths: [detail.directions.first.branches.first.shape]);
    final finder = LineFinder([paths(trainX), paths(trainY), paths(metro), paths(bus)]);
    List<String> near(List<PositionFix> fixes) => [for (final line in finder.near(fixes)) line.id]..sort();

    test('every line running where the fixes are, whatever its mode', () {
      expect(near(seated(way(trainX), 0, 30, 90)), ['X', 'Y']);
      expect(near(seated(way(metro), 0, 30, 90)), ['M']);
      expect(near(seated(way(bus), 0, 30, 90)), ['B']);
    });

    test('once the tracks part, the line left behind is no longer near', () {
      // Past 4 km from 250 s on: the last fixes only are looked at
      expect(near(seated(way(trainX), 0, 30, 420)), ['X']);
    });

    test('none where no line runs', () {
      expect(near([for (var i = 0; i < 6; i++) PositionFix(position: place(i * 60, 1400), accuracy: 10, at: at(i * 5), speed: 12)]), isEmpty);
      expect(near(const []), isEmpty);
    });
  });

  group('a way', () {
    test('a ride with its stops runs the way they follow, not the other direction', () {
      final east = ride(way(trainX), 0);
      expect(way(trainX).rideOn(east, from: place(0), to: place(10000)), east);
      expect(way(trainX, 1).rideOn(east, from: place(0), to: place(10000)), isNull);
    });

    test('a ride without stops (metro, bus) makes every stop between the two, on its own times', () {
      final listed = Ride(departure: Departure(time: at(0), realtime: true), destination: 'M', arrivalAt: at(300));
      final run = way(metro).rideOn(listed, from: place(600, 3000), to: place(3000, 3000))!;
      expect([for (final stop in run.stops) stop.name], ['Stop 600.0 3000.0', 'Stop 1200.0 3000.0', 'Stop 1800.0 3000.0', 'Stop 2400.0 3000.0', 'Stop 3000.0 3000.0']);
      expect(run.stops.first.time, at(0));
      expect(run.stops.last.time, at(300));
      expect(run.stops[2].time!.difference(at(150)).inSeconds.abs(), lessThan(5));
      expect(way(metro, 1).rideOn(listed, from: place(600, 3000), to: place(3000, 3000)), isNull);
    });
  });

  test('the line and its direction, before any departure is known', () {
    final belief = seen(seated(way(trainX), 0, 260, 420), ways([trainX, trainY]));
    final first = belief.lines.first;
    expect((first.way.line.id, first.way.direction), ('X', 0));
    expect(first.probability, greaterThan(0.9));
    expect(first.along, closeTo(way(trainX).path.line.project(seated(way(trainX), 0, 420, 420).single.position)!.along, 400));
    expect(belief.guesses.first.ride, isNull);
    expect(belief.sure, isNull);
  });

  test('two lines on the same tracks: both possible by the fixes alone, told apart by their departures', () {
    final fixes = seated(way(trainX), 0, 20, 200);
    final alone = seen(fixes, ways([trainX, trainY]));
    expect({for (final line in alone.lines.take(2)) line.way.line.id}, {'X', 'Y'});
    expect(alone.lines.first.probability, lessThan(0.7));

    // The Y's trains leave 4 min before and after
    final belief = seen(fixes, ways([trainX, trainY]), rides: [
      rides(way(trainX), [ride(way(trainX), 0, number: 'x1'), ride(way(trainX), 600, number: 'x2')]),
      rides(way(trainY), [ride(way(trainY), -240, number: 'y1'), ride(way(trainY), 240, number: 'y2')]),
    ]);
    expect(belief.sure!.ride!.departure.trainNumber, 'x1');
    expect(belief.sure!.way.line.id, 'X');
  });

  test('two trains a minute apart, rough fixes: not sure, both first in the list', () {
    final belief = seen(seated(way(trainX), 25, 60, 200, every: 10, accuracy: 100), ways([trainX, trainY]), rides: [
      rides(way(trainX), [ride(way(trainX), 0, number: 'x1')]),
      rides(way(trainY), [ride(way(trainY), 50, number: 'y1')]),
    ]);
    expect(belief.sure, isNull);
    expect({for (final guess in belief.guesses.take(2)) guess.ride?.departure.trainNumber}, {'x1', 'y1'});
  });

  test('departures received late are weighed by every fix since the start, as if known all along', () {
    final fixes = seated(way(trainX), 0, 20, 200);
    final known = [
      rides(way(trainX), [ride(way(trainX), 0, number: 'x1')]),
      rides(way(trainY), [ride(way(trainY), -240, number: 'y1')]),
    ];
    final lines = ways([trainX, trainY]);
    final late = seen(fixes, lines).next(fixes.last.at, rides: known);
    final early = seen(fixes, lines, rides: known);
    expect(late.guesses.first.ride!.departure.trainNumber, 'x1');
    expect(late.guesses.first.probability, closeTo(early.guesses.first.probability, 0.02));
  });

  test('a train measured leaving late is the one, not the one listed then', () {
    // x1, due at 0, left at 170; x2 due at 180 is still there
    final x1 = ride(way(trainX), 0, number: 'x1');
    final x2 = ride(way(trainX), 180, number: 'x2');
    LineRides listed({required bool measured}) => LineRides(
          lineId: 'X',
          from: place(0),
          to: place(10000),
          rides: [x1, x2],
          measured: [if (measured) DepartedRide(trainNumber: 'x1', aimedTime: at(0), leftAt: at(165))],
        );
    final fixes = seated(way(trainX), 175, 200, 420);
    expect(seen(fixes, ways([trainX]), rides: [listed(measured: false)]).guesses.first.ride!.departure.trainNumber, 'x2');
    final belief = seen(fixes, ways([trainX]), rides: [listed(measured: true)]);
    final shares = {for (final guess in belief.guesses) guess.ride?.departure.trainNumber: guess.probability};
    expect(shares['x1'], greaterThan(0.3));
  });

  test('the same train in the departures of two stops is one, a cancelled one none', () {
    final run = ride(way(trainX), 0);
    final further = run.copyWith(departure: run.departure.copyWith(time: run.stops[1].time!, aimedTime: run.stops[1].time), stops: run.stops.sublist(1));
    final cancelled = ride(way(trainX), 30).copyWith(departure: Departure(time: at(30), realtime: true, status: DepartureStatus.cancelled));
    final belief = seen(seated(way(trainX), 0, 20, 100), ways([trainX]), rides: [rides(way(trainX), [run, cancelled]), rides(way(trainX), [further])]);
    expect(belief.guesses.where((guess) => guess.ride != null), hasLength(1));
  });

  test('a metro and a bus, with nothing said of their modes: the same way', () {
    for (final detail in [metro, bus]) {
      final on = way(detail);
      // Their real time gives no stops between
      final belief = seen(seated(on, 0, 30, 240), ways([metro, bus, trainX]), rides: [
        rides(on, [ride(on, -300, stops: false), ride(on, 0, stops: false), ride(on, 300, stops: false)]),
      ]);
      expect(belief.sure?.ride?.departure.time, at(0), reason: detail.line.id);
      expect(belief.sure?.way.line.id, detail.line.id);
    }
  });

  test('on foot beside the tracks, or in a car elsewhere: in none of them', () {
    final walk = [for (var i = 0; i < 30; i++) PositionFix(position: place(1000 + i * 6.5, 25), accuracy: 8, at: at(i * 5), speed: 1.2)];
    expect(seen(walk, ways([trainX, trainY]), prior: 0.1).elsewhere, greaterThan(0.95));
    final car = [for (var i = 0; i < 30; i++) PositionFix(position: place(1000 + i * 20, 30 + i * 55), accuracy: 8, at: at(i * 5), speed: 12)];
    expect(seen(car, ways([trainX, trainY])).elsewhere, greaterThan(0.95));
  });

  test('seated at the platform: the next departures to choose from, the first one first, none said left', () {
    final still = [for (var i = 0; i < 12; i++) PositionFix(position: place(60 + (i % 3) * 2, 5), accuracy: 15, at: at(i * 5), speed: 0)];
    final belief = seen(still, ways([trainX, trainY]), rides: [
      rides(way(trainX), [ride(way(trainX), 150, number: 'x1'), ride(way(trainX), 900, number: 'x2')]),
      rides(way(trainY), [ride(way(trainY), 420, number: 'y1')]),
    ]);
    final listed = [for (final guess in belief.guesses) if (guess.ride != null) guess];
    expect([for (final guess in listed) guess.ride!.departure.trainNumber], ['x1', 'y1', 'x2']);
    expect(listed.every((guess) => guess.waiting), isTrue);
    expect(belief.sure, isNull);
  });

  test('a position given again, a useless one, one too old: nothing more', () {
    final fixes = seated(way(trainX), 0, 20, 60);
    final belief = seen(fixes, ways([trainX]));
    final last = fixes.last;
    expect(belief.next(at(70), fix: last).fixes, hasLength(fixes.length));
    expect(belief.next(at(70), fix: PositionFix(position: last.position, accuracy: 900, at: at(70))).fixes, hasLength(fixes.length));
    expect(belief.next(at(200), fix: PositionFix(position: last.position, accuracy: 10, at: at(120))).fixes, hasLength(fixes.length));
    expect(const OnBoardBelief.start(prior: 0.9).elsewhere, 1);
    expect(const OnBoardBelief.start(prior: 0.9).guesses, isEmpty);
  });
}
