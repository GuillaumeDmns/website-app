import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../utils/geo.dart';

/// The GPS's own fixes are this precise (m): their speeds are the user's; a rougher fix's speed is partly its jumps
const preciseAccuracy = 30.0;

/// Fixes rougher than this (m) say nothing
const uselessAccuracy = 400.0;

/// A position first given longer ago than this says nothing (the system's last one given again, underground)
const freshFixFor = Duration(seconds: 30);

/// Fixes closer in time than this (s) say partly the same thing (the same reflections, the same cell tower): each one
/// weighs its share of it ([fixWeight])
const _independent = 5.0;

/// A user going at least this (m/s, sure of it: [sureSpeed]) is in a vehicle running
const vehicleSpeed = 4.0;

/// What a position fix says of where the user is
@immutable
class PositionFix {
  const PositionFix({required this.position, required this.accuracy, required this.at, this.speed});

  final LatLng position;

  /// Meters
  final double accuracy;

  /// When the position was first given ([positionSince]): the same one given again is no new fix
  final DateTime at;

  /// Meters per second, sure of it ([sureSpeed]); null when unknown
  final double? speed;

  bool get precise => accuracy <= preciseAccuracy;
}

/// How much a fix given at [at] weighs after the one given at [previous], two fixes [independent] s apart saying each
/// their own thing
double fixWeight(DateTime at, DateTime? previous, {double independent = _independent}) =>
    previous == null ? 1.0 : (at.difference(previous).inMilliseconds / 1000 / independent).clamp(1 / independent, 1.0);

/// The speed [fix] is sure of (m/s): its speed less its accuracy, null when unknown. A phone lying indoors reports
/// 2.5 ± 2.1 m/s: still for GO (no smoothed walk, no boarding seen, no pace)
double? sureSpeed(Position fix) => fix.speed < 0 ? null : math.max(0, fix.speed - math.max(0, fix.speedAccuracy));

/// When the position of [fix] was first given, [previous] being the fix before it, whose position was first given at
/// [since]: the same position given again with a new time (the system's last one, underground) is no fresher, and no
/// sign that the user is still there; nor is a rough one within the accuracies of the one before, less and less sure of
/// it (the system holding its last position while the GPS is lost: 30 November, 230 m out of Saint-Lazare at 160 to
/// 280 m for a minute and a half, the train in the Batignolles tunnel). With [rough] (waiting, on board), neither is any
/// rough position within the accuracies of the one before (a cell tower, the GPS stuck at a station while the metro
/// takes the user five stations away): only a rough one that moved says something.
DateTime positionSince(Position fix, Position? previous, DateTime? since, {bool rough = false}) {
  if (previous == null || since == null) {
    return fix.timestamp;
  }
  if (previous.latitude == fix.latitude && previous.longitude == fix.longitude) {
    return since;
  }
  final within = fix.accuracy > preciseAccuracy && previous.accuracy > preciseAccuracy &&
      metersBetween(LatLng(fix.latitude, fix.longitude), LatLng(previous.latitude, previous.longitude)) <=
          math.max(fix.accuracy, previous.accuracy);
  final held = within && fix.accuracy > previous.accuracy;
  return within && (rough || held) ? since : fix.timestamp;
}

/// Reads the device's positions as fixes when nothing says which line the user may be on, underground or not: a rough
/// position is new once it is out of reach of the last one taken as new, not of the one just before it (a train seen
/// every 3 s at 100 m moves less than that each time: from one to the next, it would never have moved), or when it comes
/// with a speed: measured then, not a position held.
class FixReader {
  Position? _taken;
  DateTime? _since;

  PositionFix read(Position position) {
    final speed = _speedOf(position);
    final since = (speed ?? 0) >= vehicleSpeed ? position.timestamp : positionSince(position, _taken, _since, rough: true);
    if (since != _since) {
      _taken = position;
      _since = since;
    }
    return PositionFix(position: LatLng(position.latitude, position.longitude), accuracy: position.accuracy, at: since, speed: speed);
  }

  /// A speed of 0 sure to 0 m/s is none at all: the network's positions come so, in a train at full speed too (over all the
  /// GO traces, 410 of the 429 of them with rough positions, 293 on board)
  static double? _speedOf(Position position) => position.speed == 0 && position.speedAccuracy == 0 ? null : sureSpeed(position);
}
