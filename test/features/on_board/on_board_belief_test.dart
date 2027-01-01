import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/tracking/position_fix.dart';
import 'package:website_app/core/tracking/vehicle_profile.dart';
import 'package:website_app/features/on_board/line_finder.dart';
import 'package:website_app/features/on_board/line_way.dart';
import 'package:website_app/features/on_board/on_board_belief.dart';

import '../../support/on_board_replay.dart';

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

  /// When a vehicle of [on] leaving its first stop at [departs] is at each, at its usual pace
  List<(int, DateTime)> run(LineWay on, num departs) => [
        for (final (index, stop) in on.usualRide.stops.indexed)
          (index, at(departs).add(stop.time!.difference(on.usualRide.departure.time))),
      ];

  /// The vehicles of the line of [on] as the real time gives them at [second], by when each left its first stop
  GivenVehicles running(LineWay on, int second, Map<String, num> departures) => GivenVehicles(
        lineId: on.line.id,
        fetchedAt: at(second),
        vehicles: [for (final MapEntry(:key, :value) in departures.entries) ?vehicleOn(on, run(on, value), at(second), id: key)],
      );

  /// What a phone in the vehicle of [on] left at [departs] gives every [every] s from [from] to [to]
  List<PositionFix> seated(LineWay on, num departs, int from, int to, {int every = 5, double accuracy = 12, double north = 4}) {
    final profile = VehicleProfile.of(on.usualRide, line: on.path.line, boarding: 0, alighting: on.path.line.length, mode: on.line.mode, planned: Duration.zero);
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

  OnBoardBelief seen(List<PositionFix> fixes, List<LineWay> ways, {List<GivenVehicles> vehicles = const [], double prior = 0.9}) {
    var belief = OnBoardBelief.start(prior: prior);
    for (final fix in fixes) {
      belief = belief.next(fix.at, fix: fix, ways: ways, vehicles: vehicles);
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
    final on = way(trainX);

    test('a vehicle runs the way the real time says, from the stop it left', () {
      final vehicle = vehicleOn(on, run(on, 0), at(200), id: 'x')!;
      final ride = on.runOf(vehicle, at(200))!;
      // It left 2 km at about 124 s and is due at 4 km at about 249 s
      expect([for (final stop in ride.stops) stop.name], ['Stop 0.0 0.0', 'Stop 2000.0 0.0', 'Stop 4000.0 0.0', 'Stop 7000.0 0.0', 'Stop 10000.0 0.0']);
      expect(ride.stops[1].time!.difference(run(on, 0)[1].$2).inSeconds.abs(), lessThanOrEqualTo(2));
      expect(way(trainX, 1).runOf(vehicle, at(200)), isNull);
    });

    test('measured leaving: from then, whatever its progress says', () {
      final vehicle = vehicleOn(on, run(on, 0), at(200), id: 'x')!.copyWith(leftAt: at(150));
      expect(on.runOf(vehicle, at(200))!.stops[1].time, at(150));
    });

    test('a direct one runs through the stops it does not serve', () {
      final times = run(on, 0);
      final vehicle = vehicleOn(on, [times.first, times.last], at(100), id: 'direct')!;
      expect([for (final stop in on.runOf(vehicle, at(100))!.stops) stop.name], ['Stop 0.0 0.0', 'Stop 10000.0 0.0']);
    });

    test('waiting where its trip starts: from its departure; none without a next stop', () {
      final vehicle = vehicleOn(on, run(on, 120), at(0), id: 'x')!;
      expect(vehicle.fromStopId, isNull);
      expect(on.runOf(vehicle, at(0))!.departure.time, at(120));
      expect(on.runOf(vehicle.copyWith(calls: const []), at(0)), isNull);
    });
  });

  test('the line and its direction, before any vehicle is known', () {
    final belief = seen(seated(way(trainX), 0, 260, 420), ways([trainX, trainY]));
    final first = belief.lines.first;
    expect((first.way.line.id, first.way.direction), ('X', 0));
    expect(first.probability, greaterThan(0.9));
    expect(first.along, closeTo(way(trainX).path.line.project(seated(way(trainX), 0, 420, 420).single.position)!.along, 400));
    expect(belief.guesses.first.vehicle, isNull);
    expect(belief.sure, isNull);
  });

  test('two lines on the same tracks: both possible by the fixes alone, told apart by their vehicles', () {
    final fixes = seated(way(trainX), 0, 20, 200);
    final alone = seen(fixes, ways([trainX, trainY]));
    expect({for (final line in alone.lines.take(2)) line.way.line.id}, {'X', 'Y'});
    expect(alone.lines.first.probability, lessThan(0.7));

    // The Y's trains leave 4 min before and after
    final belief = seen(fixes, ways([trainX, trainY]), vehicles: [
      running(way(trainX), 60, {'x1': 0, 'x2': 200}),
      running(way(trainY), 60, {'y1': -240, 'y2': 240}),
    ]);
    expect(belief.sure!.vehicle!.id, 'x1');
    expect(belief.sure!.way.line.id, 'X');
  });

  test('two trains a minute apart, rough fixes: not sure, both first in the list', () {
    final belief = seen(seated(way(trainX), 25, 60, 200, every: 10, accuracy: 100), ways([trainX, trainY]), vehicles: [
      running(way(trainX), 60, {'x1': 0}),
      running(way(trainY), 60, {'y1': 50}),
    ]);
    expect(belief.sure, isNull);
    expect({for (final guess in belief.guesses.take(2)) guess.vehicle?.id}, {'x1', 'y1'});
  });

  test('vehicles received late are weighed by every fix since the start, as if known all along', () {
    final fixes = seated(way(trainX), 0, 20, 200);
    final known = [running(way(trainX), 200, {'x1': 0}), running(way(trainY), 200, {'y1': -240})];
    final lines = ways([trainX, trainY]);
    final late = seen(fixes, lines).next(fixes.last.at, vehicles: known);
    final early = seen(fixes, lines, vehicles: known);
    expect(late.guesses.first.vehicle!.id, 'x1');
    expect(late.guesses.first.probability, closeTo(early.guesses.first.probability, 0.02));
  });

  test('given again a little further, the same vehicle still', () {
    final fixes = seated(way(trainX), 0, 20, 200);
    var belief = seen(fixes.take(20).toList(), ways([trainX, trainY]), vehicles: [running(way(trainX), 100, {'x1': 0}), running(way(trainY), 100, {'y1': -240})]);
    for (final fix in fixes.skip(20)) {
      belief = belief.next(fix.at, fix: fix, vehicles: [running(way(trainX), 130, {'x1': 0}), running(way(trainY), 130, {'y1': -240})]);
    }
    expect(belief.sure!.vehicle!.id, 'x1');
    expect(belief.guesses.where((guess) => guess.vehicle?.id == 'x1'), hasLength(1));
  });

  test('given again, its times barely moved: what was believed of it kept; moved by a minute: weighed again by every fix', () {
    final fixes = seated(way(trainX), 0, 20, 200);
    final lines = ways([trainX, trainY]);
    final rival = running(way(trainY), 100, {'y1': -240});
    final before = seen(fixes, lines, vehicles: [running(way(trainX), 100, {'x1': 0}), rival]);
    double x1(OnBoardBelief belief) => belief.guesses.firstWhere((guess) => guess.vehicle?.id == 'x1').probability;

    final barely = before.next(fixes.last.at, vehicles: [running(way(trainX), 130, {'x1': 5}), rival]);
    expect(x1(barely), x1(before));
    expect(barely.guesses.firstWhere((guess) => guess.vehicle?.id == 'x1').fetchedAt, at(130), reason: 'as the real time last gave it');

    final later = [running(way(trainX), 130, {'x1': 60}), rival];
    final moved = before.next(fixes.last.at, vehicles: later);
    expect(x1(moved), isNot(x1(before)));
    expect(x1(moved), closeTo(x1(seen(fixes, lines, vehicles: later)), 0.02));
  });

  test('a metro and a bus, with nothing said of their modes: the same way', () {
    for (final detail in [metro, bus]) {
      final on = way(detail);
      final belief = seen(seated(on, 0, 30, 240), ways([metro, bus, trainX]), vehicles: [running(on, 120, {'before': -300, 'it': 0, 'after': 250})]);
      expect(belief.sure?.vehicle?.id, 'it', reason: detail.line.id);
      expect(belief.sure?.way.line.id, detail.line.id);
    }
  });

  test('on foot beside the tracks, or in a car elsewhere: in none of them', () {
    final walk = [for (var i = 0; i < 30; i++) PositionFix(position: place(1000 + i * 6.5, 25), accuracy: 8, at: at(i * 5), speed: 1.2)];
    expect(seen(walk, ways([trainX, trainY]), prior: 0.1).onFoot, greaterThan(0.95));
    final car = [for (var i = 0; i < 30; i++) PositionFix(position: place(1000 + i * 20, 30 + i * 55), accuracy: 8, at: at(i * 5), speed: 12)];
    final driving = seen(car, ways([trainX, trainY]));
    expect(driving.elsewhere, greaterThan(0.95));
    expect(driving.onFoot, lessThan(0.05));
  });

  test('seated in a train waiting at its terminus: said waiting, the first one to leave first', () {
    final still = [for (var i = 0; i < 12; i++) PositionFix(position: place(60 + (i % 3) * 2, 5), accuracy: 15, at: at(i * 5), speed: 0)];
    final belief = seen(still, ways([trainX, trainY]), vehicles: [running(way(trainX), 0, {'x1': 90}), running(way(trainY), 0, {'y1': 170})]);
    final listed = [for (final guess in belief.guesses) if (guess.vehicle != null) guess];
    expect([for (final guess in listed) guess.vehicle!.id], ['x1', 'y1']);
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
    expect(OnBoardBelief.start(prior: 0.9).elsewhere, 1);
    expect(OnBoardBelief.start(prior: 0.9).guesses, isEmpty);
  });
}
