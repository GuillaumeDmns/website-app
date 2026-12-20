import 'dart:async';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/location/position_feed.dart';
import 'package:website_app/core/platform/live_journey.dart';
import 'package:website_app/core/tracking/vehicle_profile.dart';
import 'package:website_app/features/on_board/line_way.dart';
import 'package:website_app/features/on_board/on_board_search.dart';

import 'fake_backend.dart';
import 'fake_live_journey.dart';
import 'on_board_replay.dart';
import 'samples.dart';
import 'standard_backend.dart';

const _vincennes = StopAreaSummary(id: 'IDFM:70009', name: 'Vincennes', lat: 48.8474, lon: 2.4334, lines: [rerA]);

/// A phone riding the RER A from Châtelet to Vincennes by Gare de Lyon and Nation, on a simulated clock: what the device
/// and the real time say of it, for the page "Je suis à bord"
class OnBoardRide {
  OnBoardRide({this.accuracy = 10, Map<String, int> trains = const {'QAHA': 0}}) {
    backend = standardBackend();
    StopRef ref(StopAreaSummary stop) => StopRef(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon);
    final stops = [for (final stop in [chatelet, gareDeLyon, nation, _vincennes]) ref(stop)];
    LineBranch branch(List<StopRef> stops) =>
        LineBranch(headsign: stops.last.name, tripCount: 10, stops: stops, shape: [for (final stop in stops) [stop.lon, stop.lat]]);
    final detail = LineDetail(line: rerA, directions: [
      LineDirection(directionId: 0, branches: [branch(stops)]),
      LineDirection(directionId: 1, branches: [branch(stops.reversed.toList())]),
    ]);
    backend.get('/api/v2/lines/C01742', detail.toJson());
    backend.get('/api/v2/lines/C01742/disruptions', []);
    way = LineWay.of(detail).first;
    final usual = way.usualRide.stops;
    backend.on('GET', '/api/v2/lines/C01742/vehicles', (_) => FakeResponse([
          for (final MapEntry(key: name, value: leaves) in trains.entries)
            ?_running(name, [
              for (final (index, stop) in usual.indexed) (index, start.add(Duration(seconds: leaves)).add(stop.time!.difference(usual.first.time!))),
            ])?.toJson(),
        ]));
  }

  late final FakeBackend backend;
  late final LineWay way;
  final double accuracy;

  /// The train leaves Châtelet then
  final start = DateTime.now().toUtc();
  late DateTime now = start;

  final _fixes = StreamController<Position>.broadcast();

  /// The train [name] now, its leaving its last stop measured as SNCF's are
  Vehicle? _running(String name, List<(int, DateTime)> times) {
    final vehicle = vehicleOn(way, times, now, id: name);
    final from = vehicle?.fromStopId == null ? -1 : way.path.stopIds.indexOf(vehicle!.fromStopId!);
    return from < 0 ? vehicle : vehicle!.copyWith(leftAt: times[from].$2);
  }

  /// What the app last asked the device
  late final feed = PositionFeed(open: (_) => _fixes.stream, serviceEnabled: () => const Stream.empty());

  final live = FakeLiveJourney();

  List<Override> get overrides => [onBoardClockProvider.overrideWithValue(() => now), liveJourneyProvider.overrideWithValue(live)];

  /// What the phone gives, [from] to [to] seconds after the train left, every 3 s: in the train, or [at] a place, still or
  /// on foot
  Future<void> through(WidgetTester tester, int from, int to, {LatLng Function(int second)? at, double speed = 0}) async {
    final profile = VehicleProfile.of(way.usualRide, line: way.path.line, boarding: 0, alighting: way.path.line.length, mode: TransportMode.rer, planned: Duration.zero);
    for (var second = from; second <= to; second += 3) {
      now = start.add(Duration(seconds: second));
      final along = profile.alongAt(second.toDouble());
      final place = at?.call(second) ?? way.path.line.pointAt(along);
      _fixes.add(Position(
        latitude: place.latitude,
        longitude: place.longitude,
        timestamp: now,
        accuracy: accuracy,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: at != null ? speed : profile.alongAt(second + 1.0) - along,
        speedAccuracy: 0.3,
      ));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 4)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }
}
