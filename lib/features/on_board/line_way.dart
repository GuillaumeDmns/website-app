import 'dart:math' as math;

import '../../core/api/models.dart';
import '../../core/tracking/vehicle_profile.dart';
import '../lines/line_vehicles.dart';

/// How long before it was fetched, and after, a vehicle's run is worked out: the fixes seen so far, and the next ones
const _before = Duration(minutes: 12);
const _after = Duration(minutes: 15);

/// A way the vehicles of a line run: a branch of one of its directions, whatever its mode
class LineWay {
  LineWay(this.line, this.direction, this.branchIndex, this.branch) : path = BranchPath(branch);

  /// The ways of [detail] with a path to follow
  static List<LineWay> of(LineDetail detail) => [
        for (final (direction, ways) in detail.directions.indexed)
          for (final (index, branch) in ways.branches.indexed)
            if (branch.stops.length >= 2) LineWay(detail.line, direction, index, branch),
      ];

  final LineSummary line;

  /// Its direction among the line's, and its branch among that direction's, as [Vehicle] counts them
  final int direction;
  final int branchIndex;
  final LineBranch branch;
  final BranchPath path;

  /// A vehicle running the whole way at its mode's usual pace, stopping everywhere, from any start
  late final Ride usualRide = _ride([for (final (index, seconds) in _usualTimes.indexed) (index, DateTime.utc(2000).add(_seconds(seconds)))]);

  /// When that vehicle is at each stop (s)
  late final List<double> _usualTimes = () {
    final times = <double>[0];
    for (var i = 1; i < path.stopAlongs.length; i++) {
      times.add(times.last + usualRunTime(path.stopAlongs[i] - path.stopAlongs[i - 1], line.mode) + VehicleProfile.dwellOf(line.mode));
    }
    return times;
  }();

  /// The run of [vehicle] on this way around when it was [fetchedAt]: the stop it left and its next ones at the real
  /// time's times, the stops before that one at the usual pace (the real time gives where it is, not where it was, and
  /// the user was in it before it was asked). Null when it isn't on this way.
  Ride? runOf(Vehicle vehicle, DateTime fetchedAt) {
    if (vehicle.direction != direction || vehicle.branch != branchIndex) {
      return null;
    }
    final stops = <(int, DateTime)>[];
    var last = -1;
    void add(int index, DateTime time) {
      if (index > last && (stops.isEmpty || time.isAfter(stops.last.$2))) {
        stops.add((index, time));
        last = index;
      }
    }

    final from = vehicle.fromStopId == null ? -1 : path.stopIds.indexOf(vehicle.fromStopId!);
    if (from >= 0) {
      final left = _leftAt(vehicle, from, fetchedAt);
      for (var index = 0; index < from; index++) {
        final time = left.subtract(_seconds(_usualTimes[from] - _usualTimes[index]));
        if (!time.isBefore(fetchedAt.subtract(_before))) {
          add(index, time);
        }
      }
      add(from, left);
    }
    for (final (position, call) in vehicle.calls.indexed) {
      if (stops.length >= 2 && call.expectedAt.isAfter(fetchedAt.add(_after))) {
        break;
      }
      final index = path.stopIds.indexOf(call.stopId, last + 1);
      if (index >= 0) {
        // Standing there from its arrival to its departure: the middle of it, as a run's stops are timed; where its
        // trip starts, its departure
        final leaves = leavesAt(vehicle, position, line.mode);
        add(index, from < 0 && position == 0 ? leaves : call.expectedAt.add(leaves.difference(call.expectedAt) ~/ 2));
      }
    }
    return stops.length < 2 ? null : _ride(stops, destination: vehicle.destination);
  }

  /// Whether [run] ([runOf]) is within [reach] m of [along] at any time between [from] and [to], by its times
  bool passes(Ride run, double along, DateTime from, DateTime to, double reach) {
    double at(DateTime time) {
      var before = run.stops.first;
      for (final stop in run.stops) {
        if (stop.time!.isAfter(time)) {
          final span = stop.time!.difference(before.time!).inMilliseconds;
          final start = _alongOf(before);
          return span <= 0 ? start : start + (_alongOf(stop) - start) * (time.difference(before.time!).inMilliseconds / span).clamp(0.0, 1.0);
        }
        before = stop;
      }
      return _alongOf(run.stops.last);
    }

    return along >= at(from) - reach && along <= at(to) + reach;
  }

  double _alongOf(JourneyStop stop) {
    final index = branch.stops.indexWhere((other) => other.lat == stop.lat && other.lon == stop.lon);
    return index < 0 ? 0 : path.stopAlongs[index];
  }

  /// When [vehicle] left its stop [from]: as measured, else from how far it had got when it was fetched, else as long
  /// before its next stop as that usually takes
  DateTime _leftAt(Vehicle vehicle, int from, DateTime fetchedAt) {
    final next = path.stopIds.indexOf(vehicle.toStopId, from + 1);
    final usual = next < 0 ? 60.0 : usualRunTime(path.stopAlongs[next] - path.stopAlongs[from], line.mode);
    final left = vehicle.leftAt ??
        (vehicle.progress < 1 && vehicle.expectedAt.isAfter(fetchedAt)
            ? fetchedAt.subtract(vehicle.expectedAt.difference(fetchedAt) * (vehicle.progress / (1 - vehicle.progress)))
            : vehicle.expectedAt.subtract(_seconds(usual)));
    return left.isBefore(vehicle.expectedAt) ? left : vehicle.expectedAt.subtract(_seconds(math.max(1, usual)));
  }

  Ride _ride(List<(int, DateTime)> stops, {String? destination}) => Ride(
        departure: Departure(time: stops.first.$2, realtime: true),
        destination: destination ?? branch.headsign,
        arrivalAt: stops.last.$2,
        stops: [
          for (final (index, time) in stops)
            JourneyStop(name: branch.stops[index].name, lat: branch.stops[index].lat, lon: branch.stops[index].lon, time: time),
        ],
      );
}

Duration _seconds(double seconds) => Duration(milliseconds: (seconds * 1000).round());
