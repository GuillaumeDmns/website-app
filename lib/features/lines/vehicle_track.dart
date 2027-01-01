import 'dart:math' as math;

import 'package:latlong2/latlong.dart' show LatLng;

import '../../core/api/models.dart';
import '../../core/map/map_overlay.dart';
import '../../core/utils/kept.dart';
import 'line_vehicles.dart';

/// How hard a vehicle of [mode] speeds up leaving a stop, and brakes coming to the next one (m/s²): a usual service
/// value, gentler than what it can do (its timetable has room)
double acceleration(TransportMode mode) => switch (mode) {
      TransportMode.metro || TransportMode.tram || TransportMode.bus || TransportMode.noctilien => 1.0,
      TransportMode.rer || TransportMode.transilien => 0.8,
      TransportMode.ter => 0.5,
    };

/// The share of its time a vehicle running [meters] in [seconds] spends speeding up at [acceleration], as much braking
/// at the end, steady between them: its speeds a trapeze; a triangle (0.5) when the time is too short to run steady at
/// that pace (it then speeds up harder); 0 when it doesn't move. A metro running 600 m in a minute at 1 m/s²: 0.21, 13 s
/// up to 46 km/h, 35 s steady, 13 s braking.
double speedUpShare(double meters, double seconds, double acceleration) {
  if (meters <= 0 || seconds <= 0) {
    return 0;
  }
  // Its steady speed v covers the stretch in time: v² - aTv + aD = 0, and it speeds up for v / a
  final k = 4 * meters / (acceleration * seconds * seconds);
  return k >= 1 ? 0.5 : (1 - math.sqrt(1 - k)) / 2;
}

/// How far along its stretch (a share of its length) a vehicle is at [time] (a share of its time), speeding up for the
/// first [speedUp] of it and braking for as long at the end ([speedUpShare]; 0 at a steady speed)
double distanceShare(double time, double speedUp) {
  final t = time.clamp(0.0, 1.0);
  if (speedUp <= 0) {
    return t;
  }
  final c = 2 * speedUp * (1 - speedUp);
  if (t < speedUp) {
    return t * t / c;
  }
  if (t > 1 - speedUp) {
    return 1 - (1 - t) * (1 - t) / c;
  }
  return (t - speedUp / 2) / (1 - speedUp);
}

/// The time share at which it is [distance] share along its stretch: [distanceShare]'s inverse
double timeShareAt(double distance, double speedUp) {
  final d = distance.clamp(0.0, 1.0);
  if (speedUp <= 0) {
    return d;
  }
  final c = 2 * speedUp * (1 - speedUp);
  final up = speedUp * speedUp / c;
  if (d < up) {
    return math.sqrt(d * c);
  }
  if (d > 1 - up) {
    return 1 - math.sqrt((1 - d) * c);
  }
  return d * (1 - speedUp) + speedUp / 2;
}

/// Its speed at [time] (a share of its time) as a multiple of its mean speed over the stretch: 0 at both ends but
/// steady, at most 1 / (1 - [speedUp])
double speedFactor(double time, double speedUp) {
  if (speedUp <= 0) {
    return time < 0 || time > 1 ? 0 : 1;
  }
  if (time <= 0 || time >= 1) {
    return 0;
  }
  final c = speedUp * (1 - speedUp);
  if (time < speedUp) {
    return time / c;
  }
  if (time > 1 - speedUp) {
    return (1 - time) / c;
  }
  return 1 / (1 - speedUp);
}

/// A part of a vehicle's way: from [start] to [end] it runs from [from] to [to] meters along its branch's path,
/// speeding up and braking ([speedUp]), or [stands] at [to]; [state] is the vehicle as it then is (the stop it left,
/// its next one and when it gets there)
class TrackLeg {
  const TrackLeg({
    required this.start,
    required this.end,
    required this.from,
    required this.to,
    required this.state,
    this.speedUp = 0,
    this.stands = false,
  });

  final DateTime start;

  /// Null for the last one: it stands there until the next fetch
  final DateTime? end;
  final double from;
  final double to;
  final Vehicle state;
  final double speedUp;
  final bool stands;

  double get seconds => end == null ? 0 : end!.difference(start).inMicroseconds / 1e6;

  /// The share of its time at [time]
  double timeAt(DateTime time) =>
      seconds <= 0 ? 1 : (time.difference(start).inMicroseconds / 1e6 / seconds).clamp(0.0, 1.0);

  double alongAt(DateTime time) => stands ? to : from + (to - from) * distanceShare(timeAt(time), speedUp);

  double speedAt(DateTime time) {
    if (stands || seconds <= 0) {
      return 0;
    }
    return (to - from).abs() / seconds * speedFactor(timeAt(time), speedUp);
  }
}

/// How a track shown in place of another one goes on from where that one showed its vehicle ([VehicleTrack.continuing]):
/// its time [shift] at [at] (behind, ahead when negative), back to none at [at] + [over]; or [offset] meters along the
/// path, glided away over [over]
typedef TrackCorrection = ({DateTime at, Duration over, Duration shift, double offset});

/// Where a vehicle runs from a fetch on, along its branch's path ([BranchPath]): on its stretch at the pace the fetch
/// gives, speeding up from its stop and braking to the next one ([speedUpShare]), standing there until it leaves
/// ([leavesAt]), then on to its following calls on their times (those [BranchPath.served] knows), standing at the last
/// one known until the next fetch. What the map shows of it between two overlays ([PinMotion]), and what the pages say
/// of it ([stateAt]): one way for both.
class VehicleTrack implements PinMotion {
  const VehicleTrack._(this.path, this.legs, {this.correction});

  /// [vehicle] fetched at [fetchedAt] on [path]; null when the stops it runs between are not on it. The backend's
  /// progress is a share of its stretch's time (from the time left to its next stop): as far along as that time makes
  /// it.
  static VehicleTrack? of(Vehicle vehicle, DateTime fetchedAt, TransportMode mode, BranchPath path) {
    final first = path.alongOf(vehicle, 0);
    if (first == null) {
      return null;
    }
    final pace = acceleration(mode);
    TrackLeg run(DateTime start, DateTime end, double from, double to, Vehicle state) => TrackLeg(
          start: start,
          end: end,
          from: from,
          to: to,
          state: state,
          speedUp: speedUpShare((to - from).abs(), end.difference(start).inMicroseconds / 1e6, pace),
        );

    final legs = <TrackLeg>[];
    var standsFrom = fetchedAt;
    final left = vehicle.expectedAt.difference(fetchedAt);
    if (vehicle.fromStopId != null && vehicle.progress < 1 && left > Duration.zero) {
      // On its stretch: as far through its time as the fetch says, the stretch then taking the time left over what is
      // left of it
      final whole = Duration(microseconds: (left.inMicroseconds / (1 - vehicle.progress)).round());
      legs.add(run(vehicle.expectedAt.subtract(whole), vehicle.expectedAt, first.from, first.to, vehicle));
      standsFrom = vehicle.expectedAt;
    }
    // Its calls on this branch, the next one always
    final calls = [
      for (final (index, call) in vehicle.calls.indexed)
        if (index == 0 || path.served.contains(call.stopId)) call,
    ];
    var current = vehicle;
    var at = first.to;
    if (calls.length >= 2 && calls.first.stopId == vehicle.toStopId) {
      var ahead = calls;
      while (ahead.length >= 2) {
        final next = ahead[1];
        final following = current.copyWith(
          fromStopId: ahead.first.stopId,
          // Measured for the stop left before only
          leftAt: null,
          toStopId: next.stopId,
          toStopName: next.stopName,
          expectedAt: next.expectedAt,
          delaySeconds: next.delaySeconds ?? current.delaySeconds,
          progress: 0,
          calls: ahead.sublist(1),
        );
        final stretch = path.alongOf(following, 0);
        if (stretch == null) {
          break;
        }
        final leaves = leavesAt(current.copyWith(calls: ahead), 0, mode);
        final leaving = leaves.isAfter(standsFrom) ? leaves : standsFrom;
        legs.add(TrackLeg(start: standsFrom, end: leaving, from: at, to: at, state: current, stands: true));
        final arrives = next.expectedAt.isAfter(leaving) ? next.expectedAt : leaving;
        legs.add(run(leaving, arrives, stretch.from, stretch.to, following));
        standsFrom = arrives;
        current = following;
        at = stretch.to;
        ahead = ahead.sublist(1);
      }
    }
    legs.add(TrackLeg(start: standsFrom, end: null, from: at, to: at, state: current, stands: true));
    return VehicleTrack._(path, legs);
  }

  final BranchPath path;
  final List<TrackLeg> legs;

  /// How it goes on from the track shown before it, null from where its own fetch puts it
  final TrackCorrection? correction;

  /// A vehicle shown at most this far ahead of or behind where a new fetch puts it (in the time of its new track) runs
  /// slower or faster to it; further, it glides there in [glideTime]
  static const warpUpTo = Duration(seconds: 45);
  static const glideTime = Duration(milliseconds: 1500);

  /// A slower or faster run back onto the new track takes at least this long
  static const shortestWarp = Duration(seconds: 3);

  /// This track shown from [now] in place of [previous] (the same vehicle's, made from the fetch before, on the same
  /// path): instead of jumping to where the new fetch puts it, the vehicle goes on from where [previous] shows it, and
  /// runs slower along this track (over twice the time it is ahead) or faster (over the time it is behind, 3 s at
  /// least) until it is where this one says: never back. Further off than [warpUpTo], or nowhere on this track, it
  /// glides there in [glideTime].
  VehicleTrack continuing(VehicleTrack? previous, DateTime now) {
    if (previous == null || !identical(previous.path, path)) {
      return this;
    }
    final shown = previous.alongAt(now);
    final here = _alongAt(now);
    if ((shown - here).abs() < 0.5) {
      return this;
    }
    final then = _timeOf(shown, near: now);
    final shift = then == null ? null : now.difference(then);
    if (shift != null && shift.abs() <= warpUpTo) {
      if (shift.abs() < const Duration(milliseconds: 100)) {
        return this;
      }
      final over = shift.isNegative ? shift.abs() * 2 : shift;
      return VehicleTrack._(path, legs,
          correction: (at: now, over: over < shortestWarp ? shortestWarp : over, shift: shift, offset: 0));
    }
    return VehicleTrack._(path, legs, correction: (at: now, over: glideTime, shift: Duration.zero, offset: shown - here));
  }

  /// How far through its [correction] it is at [time], 0 to 1, eased in and out
  double _eased(TrackCorrection correction, DateTime time) {
    final over = correction.over.inMicroseconds;
    final u = over <= 0 ? 1.0 : (time.difference(correction.at).inMicroseconds / over).clamp(0.0, 1.0);
    return u * u * (3 - 2 * u);
  }

  /// The time of the track shown at [time]: as shifted by [correction] then
  DateTime _shownTime(DateTime time) {
    final c = correction;
    if (c == null || c.offset != 0) {
      return time;
    }
    final shift = c.shift.inMicroseconds * (1 - _eased(c, time));
    return time.subtract(Duration(microseconds: shift.round()));
  }

  /// When the track's own time [shown] is shown: [_shownTime]'s inverse (it runs on, slower or faster, never back)
  DateTime _realTime(DateTime shown) {
    final c = correction;
    if (c == null || c.offset != 0 || c.shift == Duration.zero) {
      return shown;
    }
    final reach = c.shift.abs();
    var low = shown.subtract(reach);
    var high = shown.add(reach);
    for (var i = 0; i < 30 && high.difference(low) > const Duration(milliseconds: 1); i++) {
      final middle = low.add(high.difference(low) ~/ 2);
      if (_shownTime(middle).isBefore(shown)) {
        low = middle;
      } else {
        high = middle;
      }
    }
    return high;
  }

  /// The leg at [time] of the track's own time, the first or last beyond them: at a stop from the time it gets there
  /// to the time it leaves, both included (as [vehicleAt] says)
  TrackLeg _legAt(DateTime time) {
    for (final leg in legs) {
      final end = leg.end;
      if (end == null || time.isBefore(end) || (leg.stands && time == end)) {
        return leg;
      }
    }
    return legs.last;
  }

  double _alongAt(DateTime time) => _legAt(time).alongAt(time);

  /// When the track's own time has it [along] meters along: the time closest to [near] it is there (it stands, or
  /// passes there once); null when it never is
  DateTime? _timeOf(double along, {required DateTime near}) {
    const within = 0.5;
    DateTime? first;
    DateTime? last;
    var forever = false;
    for (final leg in legs) {
      if (leg.stands || leg.to == leg.from) {
        if ((along - leg.to).abs() <= within) {
          first ??= leg.start;
          last = leg.end ?? leg.start;
          forever = leg.end == null;
        }
        continue;
      }
      final low = math.min(leg.from, leg.to);
      final high = math.max(leg.from, leg.to);
      if (along >= low - within && along <= high + within) {
        final time = leg.start.add(Duration(
            microseconds: (leg.seconds * 1e6 * timeShareAt((along - leg.from) / (leg.to - leg.from), leg.speedUp)).round()));
        first ??= time;
        last = time;
        forever = false;
      }
    }
    if (first == null || last == null) {
      return null;
    }
    if (near.isBefore(first)) {
      return first;
    }
    return !forever && near.isAfter(last) ? last : near;
  }

  /// Meters along the path it is shown at [time]
  double alongAt(DateTime time) {
    final c = correction;
    if (c != null && c.offset != 0) {
      final along = _alongAt(time) + c.offset * (1 - _eased(c, time));
      return along.clamp(0.0, path.line.length);
    }
    return _alongAt(_shownTime(time));
  }

  /// The vehicle as it is at [time] (the stop it left, its next one) and how far between them it is shown: a share of
  /// the way, 1 standing at its next stop ([isAtStop])
  ({Vehicle vehicle, double progress}) stateAt(DateTime time) {
    final leg = _legAt(_shownTime(time));
    if (leg.stands) {
      return (vehicle: leg.state, progress: 1);
    }
    final along = alongAt(time);
    final share = leg.to == leg.from ? leg.timeAt(_shownTime(time)) : (along - leg.from) / (leg.to - leg.from);
    // Running: not at its stop yet
    return (vehicle: leg.state, progress: share.clamp(0.0, 0.999));
  }

  /// Where it is shown at [time] on the map, and which way it goes
  VehiclePlacement placeAt(DateTime time) => path.placeAlong(alongAt(time));

  @override
  ({LatLng point, double heading})? at(DateTime time) => placeAt(time);

  @override
  double speedAt(DateTime time) {
    final c = correction;
    if (c == null || !time.isBefore(c.at.add(c.over)) || time.isBefore(c.at)) {
      return _legAt(time).speedAt(time);
    }
    final over = c.over.inMicroseconds / 1e6;
    final u = time.difference(c.at).inMicroseconds / 1e6 / over;
    final easing = 6 * u * (1 - u) / over;
    if (c.offset != 0) {
      return (_legAt(time).speedAt(time) - c.offset * easing).abs();
    }
    final shown = _shownTime(time);
    return _legAt(shown).speedAt(shown) * (1 + c.shift.inMicroseconds / 1e6 * easing);
  }

  @override
  DateTime? movesAfter(DateTime time) {
    final c = correction;
    final correcting = c != null && c.offset != 0 && time.isBefore(c.at.add(c.over));
    final leg = _legAt(_shownTime(time));
    if (!leg.stands || correcting) {
      return time;
    }
    final end = leg.end;
    if (end == null) {
      return null;
    }
    final leaves = _realTime(end);
    return leaves.isAfter(time) ? leaves : time;
  }
}

/// Halfway between [motion] and [anchor] (a vehicle followed and its next stop: what the camera keeps in view), the
/// way north
class HalfwayTo implements PinMotion {
  const HalfwayTo(this.motion, this.anchor);

  final PinMotion motion;
  final LatLng anchor;

  @override
  ({LatLng point, double heading})? at(DateTime time) {
    final point = motion.at(time)?.point;
    return point == null
        ? null
        : (point: LatLng((point.latitude + anchor.latitude) / 2, (point.longitude + anchor.longitude) / 2), heading: 0);
  }

  @override
  double speedAt(DateTime time) => motion.speedAt(time) / 2;

  @override
  DateTime? movesAfter(DateTime time) => motion.movesAfter(time);
}

/// The tracks of a line's vehicles as fetched, by their id, made again for a new fetch (or new paths), each going on
/// from where its vehicle was shown before ([VehicleTrack.continuing])
class VehicleTracks {
  final _kept = Kept<Map<String, VehicleTrack>>();
  var _tracks = const <String, VehicleTrack>{};

  /// The tracks of [vehicles] fetched at [fetchedAt], on the paths [pathOf] gives (those without one have none); the
  /// same while [vehicles] is the same list and [from] (what [pathOf] depends on) the same objects
  Map<String, VehicleTrack> of(
    List<Vehicle> vehicles,
    DateTime fetchedAt,
    TransportMode mode,
    BranchPath? Function(Vehicle vehicle) pathOf, {
    List<Object?> from = const [],
    required DateTime now,
  }) =>
      _tracks = _kept.of([vehicles, fetchedAt, mode, ...from], () {
        final previous = _tracks;
        return {
          for (final vehicle in vehicles)
            if (pathOf(vehicle) case final path?)
              if (VehicleTrack.of(vehicle, fetchedAt, mode, path) case final track?)
                vehicle.id: track.continuing(previous[vehicle.id], now),
        };
      });
}
