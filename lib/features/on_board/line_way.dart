import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../../core/api/models.dart';
import '../../core/tracking/vehicle_profile.dart';
import '../lines/line_vehicles.dart';

/// A stop of a ride further than this (m) from a way's path is not on that way
const _offWay = 250.0;

/// Nor one further back than this (m) from the stop before it: the ride runs the other direction
const _back = 50.0;

/// A way the vehicles of a line run: a branch of one of its directions, whatever its mode
class LineWay {
  LineWay(this.line, this.direction, this.branch) : path = BranchPath(branch);

  /// The ways of [detail] with a path to follow
  static List<LineWay> of(LineDetail detail) => [
        for (final direction in detail.directions)
          for (final branch in direction.branches)
            if (branch.stops.length >= 2) LineWay(detail.line, direction.directionId, branch),
      ];

  final LineSummary line;
  final int direction;
  final LineBranch branch;
  final BranchPath path;

  /// A vehicle running the whole way at its mode's usual pace, stopping everywhere: its stops' times from any start
  late final Ride usualRide = _ride(0, branch.stops.length - 1, null);

  /// When that vehicle is at each stop (s)
  late final List<double> _usualTimes = () {
    final times = <double>[0];
    for (var i = 1; i < path.stopAlongs.length; i++) {
      times.add(times.last + usualRunTime(path.stopAlongs[i] - path.stopAlongs[i - 1], line.mode) + VehicleProfile.dwellOf(line.mode));
    }
    return times;
  }();

  /// [ride] with the stops it makes on this way from [from] to [to] and their times: its own when it has them, else (the
  /// metro's and the buses' real time) every stop between the two, its time shared between them as a vehicle of the line
  /// usually takes it. Null when it doesn't run this way.
  Ride? rideOn(Ride ride, {required LatLng from, required LatLng to}) {
    if (ride.stops.length >= 2 && ride.stops.every((stop) => stop.time != null)) {
      return offsetOf([for (final stop in ride.stops) LatLng(stop.lat, stop.lon)]) == null ? null : ride;
    }
    if (offsetOf([from, to]) == null) {
      return null;
    }
    final first = _closestStop(from);
    final last = _closestStop(to);
    return first >= last ? null : _ride(first, last, ride);
  }

  /// How far [points] are from this way on average (m), in its order; null when they don't follow it
  double? offsetOf(List<LatLng> points) {
    var minAlong = 0.0;
    var sum = 0.0;
    for (final point in points) {
      final projection = path.line.project(point, minAlong: minAlong);
      if (projection == null || projection.distance > _offWay || projection.along < minAlong - _back) {
        return null;
      }
      minAlong = math.max(minAlong, projection.along);
      sum += projection.distance;
    }
    return sum / points.length;
  }

  int _closestStop(LatLng point) {
    final along = path.line.project(point)?.along ?? 0;
    var best = 0;
    for (var i = 1; i < path.stopAlongs.length; i++) {
      if ((path.stopAlongs[i] - along).abs() < (path.stopAlongs[best] - along).abs()) {
        best = i;
      }
    }
    return best;
  }

  /// The stops [first] to [last] at the usual pace, on [ride]'s departure and arrival when given
  Ride _ride(int first, int last, Ride? ride) {
    final departs = ride?.departure.time ?? DateTime.utc(2000);
    final usual = math.max(1.0, _usualTimes[last] - _usualTimes[first]);
    final listed = ride?.arrivalAt?.difference(departs).inSeconds ?? 0;
    final pace = listed >= 60 ? listed / usual : 1.0;
    DateTime at(int index) => departs.add(Duration(milliseconds: ((_usualTimes[index] - _usualTimes[first]) * pace * 1000).round()));
    final stops = [
      for (final (index, stop) in branch.stops.indexed)
        if (index >= first && index <= last) JourneyStop(name: stop.name, lat: stop.lat, lon: stop.lon, time: at(index)),
    ];
    return ride?.copyWith(stops: stops) ??
        Ride(departure: Departure(time: departs, realtime: false), destination: branch.headsign, arrivalAt: at(last), stops: stops);
  }
}
