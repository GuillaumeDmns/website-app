import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../api/models.dart';
import '../utils/geo.dart';

/// Schedule time since a departure left its stop is followed in cells this long (s)
const runCell = 5.0;

/// A vehicle gets going, or brakes, this long (s) after leaving and before reaching a stop: slower then
const _pulling = 15.0;

/// A vehicle within this (m) of the alighting stop is pulling in: the user gets off
const _arrivingMeters = 40.0;

/// Meters a vehicle of [mode] is long: how far its passengers may be from its stop's point along the platform
double vehicleLengthOf(TransportMode? mode) => switch (mode) {
      TransportMode.rer || TransportMode.transilien || TransportMode.ter => 450,
      TransportMode.metro => 150,
      TransportMode.tram => 80,
      _ => 40,
    };

/// The speed (m/s) a vehicle of [mode] usually runs at between two stops, once going
double cruisingSpeedOf(TransportMode? mode) => switch (mode) {
      TransportMode.rer || TransportMode.transilien || TransportMode.ter => 24,
      TransportMode.metro => 14,
      TransportMode.tram => 10,
      _ => 9,
    };

/// About how long (s) a vehicle of [mode] takes over [meters] from a stop to the next one: speeding up, running, braking
double usualRunTime(double meters, TransportMode? mode) {
  const acceleration = 0.8;
  final speed = cruisingSpeedOf(mode);
  final m = math.max(0.0, meters);
  return m >= speed * speed / acceleration ? m / speed + speed / acceleration : 2 * math.sqrt(m / acceleration);
}

/// What a vehicle does where it is
enum VehicleMotion { running, pulling, standing }

/// Where a departure's vehicle is along the ride's line by its times: schedule seconds since it left the boarding stop
/// to meters along, standing at each stop it serves on the way. Its stops unknown (a metro's real time), from its stop
/// to the alighting one at the same pace.
class VehicleProfile {
  VehicleProfile._(this._taus, this._alongs, this.alighting, this.arriving);

  /// [ride]'s vehicle along [line], from [boarding] to [alighting] m along it; [planned], how long that takes when the
  /// ride doesn't tell (neither its stops' times nor its arrival)
  factory VehicleProfile.of(
    Ride ride, {
    required MeasuredPolyline line,
    required double boarding,
    required double alighting,
    required TransportMode? mode,
    required Duration planned,
  }) {
    final stops = ride.stops;
    final first = stops.firstOrNull?.time;
    final taus = <double>[];
    final alongs = <double>[];
    if (stops.length >= 2 && first != null && stops.every((stop) => stop.time != null)) {
      final dwell = dwellOf(mode);
      final stopTaus = <double>[];
      final stopAlongs = <double>[];
      var minAlong = 0.0;
      var last = 0.0;
      for (final stop in stops) {
        final along = line.project(LatLng(stop.lat, stop.lon), minAlong: minAlong)?.along ?? minAlong;
        minAlong = along;
        last = math.max(last, stop.time!.difference(first).inMilliseconds / 1000);
        stopAlongs.add(along);
        stopTaus.add(last);
      }
      taus.add(0);
      alongs.add(stopAlongs.first);
      for (var k = 1; k < stops.length - 1; k++) {
        final half = [dwell / 2, (stopTaus[k] - stopTaus[k - 1]) / 3, (stopTaus[k + 1] - stopTaus[k]) / 3].reduce(math.min);
        taus
          ..add(stopTaus[k] - half)
          ..add(stopTaus[k] + half);
        alongs
          ..add(stopAlongs[k])
          ..add(stopAlongs[k]);
      }
      taus.add(math.max(stopTaus.last, taus.last + 1));
      alongs.add(stopAlongs.last);
    } else {
      final arrival = ride.arrivalAt;
      final listed = arrival == null ? 0.0 : arrival.difference(ride.departure.time).inMilliseconds / 1000;
      final usual = planned.inMilliseconds / 1000;
      final total = listed >= 60 ? listed : math.max(60.0, usual);
      taus
        ..add(0)
        ..add(total);
      alongs
        ..add(boarding)
        ..add(alighting);
    }
    // Pulling in to the alighting stop: within [_arrivingMeters] of it
    final n = taus.length;
    final from = alongs[n - 2];
    final to = alongs[n - 1];
    final target = to - _arrivingMeters;
    final arriving = to - from <= 0 || target <= from
        ? taus[n - 2]
        : taus[n - 2] + (taus[n - 1] - taus[n - 2]) * (target - from) / (to - from);
    return VehicleProfile._(taus, alongs, to, arriving);
  }

  final List<double> _taus;
  final List<double> _alongs;

  /// Where the alighting stop is along the line
  final double alighting;

  /// Schedule seconds since leaving when it pulls in to the alighting stop
  final double arriving;

  /// Schedule seconds since leaving when it reaches the alighting stop
  double get end => _taus.last;

  /// The cells its run takes
  int get cells => math.max(1, (end / runCell).ceil());

  /// The first cell pulling in to the alighting stop
  int get arrivingCell => math.max(0, (arriving / runCell).floor());

  double alongAt(double tau) {
    if (tau <= _taus.first) {
      return _alongs.first;
    }
    for (var k = 1; k < _taus.length; k++) {
      if (tau < _taus[k]) {
        final span = _taus[k] - _taus[k - 1];
        return span <= 0 ? _alongs[k] : _alongs[k - 1] + (_alongs[k] - _alongs[k - 1]) * (tau - _taus[k - 1]) / span;
      }
    }
    return _alongs.last;
  }

  VehicleMotion motionAt(double tau) {
    if (tau <= 0 || tau >= _taus.last) {
      return VehicleMotion.standing;
    }
    for (var k = 1; k < _taus.length; k++) {
      if (tau < _taus[k]) {
        if (_alongs[k] == _alongs[k - 1]) {
          return VehicleMotion.standing;
        }
        return tau - _taus[k - 1] < _pulling || _taus[k] - tau < _pulling ? VehicleMotion.pulling : VehicleMotion.running;
      }
    }
    return VehicleMotion.standing;
  }

  /// How long a vehicle stands at each stop on the way (s)
  static double dwellOf(TransportMode? mode) => switch (mode) {
        TransportMode.rer || TransportMode.transilien || TransportMode.ter => 40,
        TransportMode.bus || TransportMode.noctilien => 15,
        _ => 20,
      };
}
