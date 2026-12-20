import 'dart:convert';
import 'dart:io';

import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/tracking/departure_identity.dart';
import 'package:website_app/core/tracking/position_fix.dart';
import 'package:website_app/features/on_board/line_finder.dart';
import 'package:website_app/features/on_board/line_way.dart';
import 'package:website_app/features/on_board/on_board_belief.dart';

/// The network the vehicles are looked for on, as the backend gave it: `line-paths.json` (`/api/v2/line-paths`), a
/// `line-<id>.json` per line (`/api/v2/lines/{id}`) and, for rivals the traces know nothing of, `timetable-<id>.json`
/// (the trips of a week day, a Saturday and a Sunday: `d` the day, `h` the destination, `n` the train number, `s` its
/// stops, `seconds of the day,lat,lon` each)
class TraceNetwork {
  TraceNetwork(this.folder)
      : finder = LineFinder([for (final paths in _list('${folder.path}/line-paths.json')) LinePaths.fromJson(paths)]);

  final Directory folder;
  final LineFinder finder;
  final _ways = <String, List<LineWay>>{};
  final _trips = <String, List<Map<String, dynamic>>>{};

  static List<Map<String, dynamic>> _list(String path) =>
      [for (final item in jsonDecode(File(path).readAsStringSync()) as List) (item as Map).cast<String, dynamic>()];

  bool knows(String lineId) => File('${folder.path}/line-$lineId.json').existsSync();

  List<LineWay> waysOf(String lineId) => _ways[lineId] ??= !knows(lineId)
      ? const []
      : LineWay.of(LineDetail.fromJson((jsonDecode(File('${folder.path}/line-$lineId.json').readAsStringSync()) as Map).cast<String, dynamic>()));

  /// The trains [lineId]'s timetable has running at any time from [from] to [to], on a day of the same kind: none
  /// without its timetable
  List<Ride> scheduled(String lineId, DateTime from, DateTime to) {
    final file = File('${folder.path}/timetable-$lineId.json');
    final trips = _trips[lineId] ??= file.existsSync() ? _list(file.path) : const [];
    final local = from.toLocal();
    int kind(DateTime day) => day.weekday < DateTime.saturday ? 0 : day.weekday;
    final midnight = DateTime(local.year, local.month, local.day);
    final rides = <Ride>[];
    for (final trip in trips.where((trip) => kind(DateTime.parse(trip['d'] as String)) == kind(local))) {
      final stops = [
        for (final (index, stop) in (trip['s'] as String).split(';').map((stop) => stop.split(',')).indexed)
          JourneyStop(
            name: '$lineId $index',
            lat: double.parse(stop[1]),
            lon: double.parse(stop[2]),
            time: midnight.add(Duration(seconds: int.parse(stop[0]))).toUtc(),
          ),
      ];
      final (first, last) = (stops.first.time!, stops.last.time!);
      if (first.isAfter(to.add(const Duration(minutes: 10))) || last.isBefore(from)) {
        continue;
      }
      rides.add(Ride(
        departure: Departure(time: first, aimedTime: first, realtime: false, trainNumber: '$lineId-${trip['n']}-${trip['s'].hashCode}'),
        destination: trip['h'] as String,
        arrivalAt: last,
        stops: stops,
      ));
    }
    return rides;
  }
}

typedef OnBoardReplayed = ({DateTime at, OnBoardBelief belief});

/// Looks for the vehicle the user of a GO trace was in, knowing nothing at [from], until [to]: the trace's [events] give
/// the fixes as the device did and, for the journey's [rides] (their line and stops, by step), their departures as the
/// app had them, the ones measured leaving too; the other lines around only have their timetable
List<OnBoardReplayed> replayOnBoard(
  List<Map<String, dynamic>> events,
  TraceNetwork network, {
  required DateTime from,
  required DateTime to,
  required double prior,
  Map<int, JourneySection> rides = const {},
}) {
  var belief = OnBoardBelief.start(prior: prior);
  final states = <OnBoardReplayed>[];
  Position? previous;
  DateTime? since;
  var lines = const <String>{};
  var ways = <LineWay>[];
  final seen = <int, List<Ride>>{};
  final latest = <int, ({DateTime at, List<Ride> rides})>{};
  final measured = <int, List<DepartedRide>>{};
  final scheduled = <String, LineRides>{};
  final own = {for (final ride in rides.values) ride.line!.id};
  var changed = true;

  for (final event in events) {
    final at = DateTime.parse(event['t'] as String);
    if (at.isAfter(to)) {
      break;
    }
    final step = event['step'];
    if (event['kind'] == 'rides' && rides.containsKey(step)) {
      final list = [for (final ride in event['rides'] as List) Ride.fromJson((ride as Map).cast<String, dynamic>())];
      latest[step as int] = (at: at, rides: list);
      final kept = seen.putIfAbsent(step, () => []);
      for (final ride in list) {
        final known = kept.indexWhere((other) => sameDeparture(other, ride));
        known >= 0 ? kept[known] = ride : kept.add(ride);
      }
      changed = true;
    } else if (event['kind'] == 'departed' && rides.containsKey(step)) {
      measured[step as int] = [for (final ride in event['departed'] as List) DepartedRide.fromJson((ride as Map).cast<String, dynamic>())];
      changed = true;
    }
    if (event['kind'] != 'fix' || at.isBefore(from)) {
      continue;
    }
    final position = Position(
      latitude: (event['lat'] as num).toDouble(),
      longitude: (event['lon'] as num).toDouble(),
      timestamp: DateTime.parse(event['timestamp'] as String),
      accuracy: (event['accuracy'] as num).toDouble(),
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: (event['speed'] as num).toDouble(),
      speedAccuracy: (event['speedAccuracy'] as num).toDouble(),
    );
    since = positionSince(position, previous, since, rough: true);
    previous = position;
    final fix = PositionFix(
        position: LatLng(position.latitude, position.longitude), accuracy: position.accuracy, at: since, speed: sureSpeed(position));
    final near = network.finder.near([...belief.fixes, fix]);
    final ids = {for (final line in near) line.id};
    if (ids.length != lines.length || !ids.containsAll(lines)) {
      lines = ids;
      ways = [for (final line in near) ...network.waysOf(line.id)];
      changed = true;
    }
    if (changed) {
      belief = belief.next(at, fix: fix, ways: ways, rides: [
        for (final MapEntry(key: step, value: ride) in rides.entries)
          if (lines.contains(ride.line!.id)) ...[
            if (latest[step] case final answer?) _rides(ride, answer.rides, measured[step], answer.at),
            _rides(ride, List.of(seen[step] ?? const []), measured[step], null),
          ],
        for (final line in lines.difference(own))
          scheduled[line] ??= LineRides(lineId: line, from: _nowhere, to: _nowhere, rides: network.scheduled(line, from, to)),
      ]);
      changed = false;
    } else {
      belief = belief.next(at, fix: fix);
    }
    states.add((at: at, belief: belief));
  }
  return states;
}

/// Scheduled trips have all their stops: where they were asked from says nothing
const _nowhere = LatLng(0, 0);

LineRides _rides(JourneySection ride, List<Ride> rides, List<DepartedRide>? measured, DateTime? receivedAt) => LineRides(
      lineId: ride.line!.id,
      from: LatLng(ride.from!.lat, ride.from!.lon),
      to: LatLng(ride.to!.lat, ride.to!.lon),
      rides: rides,
      receivedAt: receivedAt,
      measured: measured ?? const [],
    );
