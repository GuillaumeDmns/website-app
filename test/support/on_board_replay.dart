import 'dart:convert';
import 'dart:io';

import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/tracking/departure_identity.dart';
import 'package:website_app/core/utils/geo.dart';
import 'package:website_app/features/on_board/line_finder.dart';
import 'package:website_app/features/on_board/line_way.dart';
import 'package:website_app/features/on_board/on_board_belief.dart';
import 'package:website_app/features/on_board/on_board_seeker.dart';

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
        departure: Departure(time: first, aimedTime: first, realtime: false, trainNumber: '$lineId ${trip['n']} ${first.toIso8601String()}'),
        destination: trip['h'] as String,
        arrivalAt: last,
        stops: stops,
      ));
    }
    return rides;
  }
}

/// A vehicle as the backend gives it at [at] (`/lines/{id}/vehicles`), running [way] on [times] (a stop of the way, when
/// there), the first one its trip's start when it is the way's: null when it isn't running then (the backend shows one
/// waiting to start 3 min before)
Vehicle? vehicleOn(LineWay way, List<(int, DateTime)> times, DateTime at, {required String id, DateTime? leftAt}) {
  if (times.length < 2 || !at.isBefore(times.last.$2)) {
    return null;
  }
  // Not at its first stop given yet: coming from the ones before at the usual pace
  final usual = [for (final stop in way.usualRide.stops) stop.time!];
  final (first, start) = times.first;
  final all = [for (var index = 0; index < first; index++) (index, start.subtract(usual[first].difference(usual[index]))), ...times];
  final left = all.lastIndexWhere((stop) => !stop.$2.isAfter(at));
  if (left < 0 && all.first.$2.difference(at) > const Duration(minutes: 3)) {
    return null;
  }
  final next = all[left + 1];
  final stops = way.branch.stops;
  final between = left < 0 ? null : next.$2.difference(all[left].$2).inMilliseconds;
  return Vehicle(
    id: id,
    name: id,
    destination: way.branch.headsign,
    direction: way.direction,
    branch: way.branchIndex,
    fromStopId: left < 0 ? null : stops[all[left].$1].id,
    toStopId: stops[next.$1].id,
    toStopName: stops[next.$1].name,
    progress: between == null || between <= 0 ? 1 : at.difference(all[left].$2).inMilliseconds / between,
    expectedAt: next.$2,
    leftAt: left >= 0 && all[left].$1 == first ? leftAt : null,
    calls: [for (final (index, time) in all.skip(left + 1)) VehicleCall(stopId: stops[index].id, stopName: stops[index].name, expectedAt: time)],
  );
}

/// What a departure is known by in a trace: its train number, else its scheduled time
String vehicleIdOf(Departure departure) => departure.trainNumber ?? (departure.aimedTime ?? departure.time).toIso8601String();

/// The way of [ways] [ride] runs and when it is at its stops there, every stop between the two it was asked for when its
/// own aren't known ([from], [to]); null when it is on none
(LineWay, List<(int, DateTime)>)? _onWay(Ride ride, List<LineWay> ways, LatLng from, LatLng to) {
  final known = ride.stops.length >= 2 && ride.stops.every((stop) => stop.time != null);
  final places = known ? [for (final stop in ride.stops) LatLng(stop.lat, stop.lon)] : [from, to];
  // The branch to its destination first
  bool goes(LineWay way) => way.branch.stops.any((stop) => stop.name.startsWith(ride.destination) || ride.destination.startsWith(stop.name));
  for (final way in [...ways.where(goes), ...ways.where((way) => !goes(way))]) {
    final indices = <int>[];
    for (final place in places) {
      final index = way.branch.stops.indexWhere((stop) => metersBetween(LatLng(stop.lat, stop.lon), place) < 350, (indices.lastOrNull ?? -1) + 1);
      if (index < 0) {
        break;
      }
      indices.add(index);
    }
    if (indices.length < places.length) {
      continue;
    }
    final usual = [for (final stop in way.usualRide.stops) stop.time!];
    if (known) {
      final last = ride.stops.last.time!;
      final end = way.branch.stops.lastIndexWhere((stop) => stop.name.startsWith(ride.destination) || ride.destination.startsWith(stop.name));
      return (way, [
        for (final (position, index) in indices.indexed) (index, ride.stops[position].time!),
        // On to its destination at the usual pace
        for (var index = indices.last + 1; index <= (end < 0 ? usual.length - 1 : end); index++) (index, last.add(usual[index].difference(usual[indices.last]))),
      ]);
    }
    final leaves = ride.departure.time;
    final whole = usual[indices.last].difference(usual[indices.first]);
    final arrives = ride.arrivalAt ?? leaves.add(whole);
    return (way, [
      for (var index = indices.first; index <= indices.last; index++)
        (index, leaves.add(arrives.difference(leaves) * (usual[index].difference(usual[indices.first]).inMilliseconds / whole.inMilliseconds))),
    ]);
  }
  return null;
}

/// The real time of a GO trace, as the app would be told it: the vehicles of the lines around, made from what the trace
/// knows of them by then. For the journey's [rides] (their line and stops, by step) the departures GO had, on the time they
/// were measured leaving; the other lines only have their timetable. The real time would also have moved them since they
/// left: here they keep to it.
class TraceRealTime {
  TraceRealTime(this.events, this.network, this.rides);

  final List<Map<String, dynamic>> events;
  final TraceNetwork network;
  final Map<int, JourneySection> rides;
  final _seen = <int, List<Ride>>{};
  final _measured = <int, List<DepartedRide>>{};
  final _scheduled = <String, List<Ride>>{};
  var _next = 0;

  /// The vehicles of [lines] at [at], never before the last call's
  List<GivenVehicles> vehicles(Iterable<String> lines, DateTime at) {
    for (; _next < events.length && !DateTime.parse(events[_next]['t'] as String).isAfter(at); _next++) {
      final event = events[_next];
      final step = event['step'];
      if (event['kind'] == 'rides' && rides.containsKey(step)) {
        final kept = _seen.putIfAbsent(step as int, () => []);
        for (final json in event['rides'] as List) {
          final ride = Ride.fromJson((json as Map).cast<String, dynamic>());
          final known = kept.indexWhere((other) => sameDeparture(other, ride));
          known >= 0 ? kept[known] = ride : kept.add(ride);
        }
      } else if (event['kind'] == 'departed' && rides.containsKey(step)) {
        _measured[step as int] = [for (final json in event['departed'] as List) DepartedRide.fromJson((json as Map).cast<String, dynamic>())];
      }
    }
    return [
      for (final line in lines)
        GivenVehicles(lineId: line, fetchedAt: at, vehicles: [
          for (final MapEntry(key: step, value: ride) in rides.entries)
            if (ride.line!.id == line)
              for (final departure in _seen[step] ?? const <Ride>[])
                if (!departure.departure.cancelled)
                  ?() {
                    final leftAt = measuredLeaving(departure.departure, _measured[step] ?? const []);
                    final late = leftAt?.difference(departure.departure.time) ?? Duration.zero;
                    final on = _onWay(departure, network.waysOf(line), LatLng(ride.from!.lat, ride.from!.lon), LatLng(ride.to!.lat, ride.to!.lon));
                    return on == null
                        ? null
                        : vehicleOn(on.$1, [for (final (index, time) in on.$2) (index, time.add(late))], at, id: vehicleIdOf(departure.departure), leftAt: leftAt);
                  }(),
          if (rides.values.every((ride) => ride.line!.id != line))
            for (final trip in _scheduled[line] ??= network.scheduled(line, DateTime.parse(events.first['t'] as String), DateTime.parse(events.last['t'] as String)))
              if (_onWay(trip, network.waysOf(line), _nowhere, _nowhere) case (final way, final times))
                ?vehicleOn(way, times, at, id: vehicleIdOf(trip.departure)),
        ]),
    ];
  }
}

/// How long the server takes to answer, and how often the vehicles are asked again
const _answersIn = Duration(seconds: 1);
const _askedEvery = Duration(seconds: 31);

typedef OnBoardSought = ({DateTime at, OnBoardSearch search, OnBoardBelief belief});

/// The search as the app does it ([OnBoardSeeker]), the page opened at [from] until [to] during a GO trace: its positions as
/// the device gave them, the stops and vehicles wanted answered a second later, each second gone through
List<OnBoardSought> seekOnBoard(
  List<Map<String, dynamic>> events,
  TraceNetwork network, {
  required DateTime from,
  required DateTime to,
  Map<int, JourneySection> rides = const {},
}) {
  final seeker = OnBoardSeeker()..finder = network.finder;
  final realTime = TraceRealTime(events, network, rides);
  final fixes = [for (final event in events) if (event['kind'] == 'fix') event];
  var next = fixes.indexWhere((fix) => !DateTime.parse(fix['t'] as String).isBefore(from));
  final states = <OnBoardSought>[];
  final detailsAt = <String, DateTime>{};
  final askedAt = <String, DateTime>{};
  final given = <String, GivenVehicles>{};
  for (var at = from; next >= 0 && !at.isAfter(to); at = at.add(const Duration(seconds: 1))) {
    for (; next < fixes.length && !DateTime.parse(fixes[next]['t'] as String).isAfter(at); next++) {
      seeker.fix(positionOf(fixes[next]), at);
    }
    for (final line in seeker.linesWanted) {
      detailsAt[line] ??= at.add(_answersIn);
    }
    final wanted = seeker.vehiclesWanted(at);
    given.removeWhere((_, line) => at.difference(line.fetchedAt) > const Duration(minutes: 3));
    askedAt.removeWhere((line, _) => !wanted.contains(line));
    for (final line in wanted) {
      final asked = askedAt[line] ??= at;
      if (!at.isBefore(asked.add(_answersIn)) && (given[line] == null || given[line]!.fetchedAt.isBefore(asked))) {
        given[line] = realTime.vehicles([line], at).single;
      }
      if (at.difference(asked) >= _askedEvery) {
        askedAt[line] = at;
      }
    }
    seeker
      ..know(at,
          ways: [for (final line in seeker.linesWanted) if (!at.isBefore(detailsAt[line]!)) ...network.waysOf(line)], vehicles: given.values.toList())
      ..tick(at);
    states.add((at: at, search: seeker.search, belief: seeker.belief));
  }
  return states;
}

/// A position of a trace as the device gave it
Position positionOf(Map<String, dynamic> event) => Position(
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

/// Scheduled trips have all their stops: where they were asked from says nothing
const _nowhere = LatLng(0, 0);
