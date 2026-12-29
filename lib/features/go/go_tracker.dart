import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import '../../core/api/models.dart';
import '../../core/tracking/position_fix.dart';
import '../../core/tracking/vehicle_profile.dart';
import '../../core/utils/geo.dart';
import '../../core/utils/time_format.dart';
import '../../l10n/l10n.dart';
import '../journey/journey_labels.dart';
import 'go_ride_belief.dart';

/// Step followed in GO mode: a ride (wait at the stop, then on board) or a move (walk, transfer, bike…).
class GoStep {
  GoStep._(this.section, this.sectionIndex, this.line, this.stopAlongs);

  factory GoStep(JourneySection section, int sectionIndex) {
    final line = MeasuredPolyline(sectionPath(section));

    // Position of each served stop along the path, in order
    final stopAlongs = <double>[];
    var minAlong = 0.0;
    for (final stop in section.stops) {
      final along = line.project(LatLng(stop.lat, stop.lon), minAlong: minAlong)?.along ?? minAlong;
      stopAlongs.add(along);
      minAlong = along;
    }
    return GoStep._(section, sectionIndex, line, stopAlongs);
  }

  final JourneySection section;

  /// Index in the journey's sections
  final int sectionIndex;
  final MeasuredPolyline line;

  /// Ride: meters from the start of [line] to each stop of `section.stops`
  final List<double> stopAlongs;

  bool get isRide => section.kind == SectionKind.transit;

  LatLng? get end => section.to == null ? null : LatLng(section.to!.lat, section.to!.lon);

  LatLng? get start => section.from == null ? null : LatLng(section.from!.lat, section.from!.lon);

  /// Where to head from [position] on a move: the path [_aheadMeters] after where the user is along it (so a user
  /// beside the path still heads along it, and one away from it heads back to it), else the last stretch of the path.
  /// [along] is the progress known so far. Degrees clockwise from north.
  double headingFrom(LatLng position, double along) {
    if (line.points.length < 2) {
      final end = this.end;
      return end == null ? 0 : bearingBetween(position, end);
    }
    // GPS a little beside the path: where it is along it now, never back from the progress known
    final projection = line.project(position, minAlong: math.max(0, along - 50));
    final here = projection != null && projection.distance < 60 ? math.max(along, projection.along) : along;
    final ahead = line.pointAt(math.min(line.length, here + _aheadMeters));
    if (metersBetween(position, ahead) >= 5) {
      return bearingBetween(position, ahead);
    }
    return bearingBetween(line.pointAt(math.max(0, line.length - 15)), line.points.last);
  }

  static const _aheadMeters = 30.0;

  /// Ride: meters along it where its vehicle may stand at the boarding stop with the user in it: from a little before the
  /// stop's point to a vehicle's length after it, since the stop's point may be at the head of the platform (a terminus'
  /// always is) and the user anywhere in a 450 m double train. Someone standing still there is waiting, on the platform
  /// or already seated: never seen leaving.
  ({double from, double to}) get platformZone {
    final at = stopAlongs.isEmpty ? 0.0 : stopAlongs.first;
    return (from: at - 150, to: at + platformLength);
  }

  double get platformLength => vehicleLengthOf(section.line?.mode);

  /// Ride: the fastest its vehicle goes (m/s), to bound how far the clock may take the user from where the GPS last saw
  /// them
  double get topSpeed => switch (section.line?.mode) {
        TransportMode.rer || TransportMode.transilien || TransportMode.ter => 40,
        TransportMode.metro => 22,
        _ => 15,
      };

  /// Ride: where [fix] is on the boarding stop's platform zone (meters along), null when elsewhere
  double? alongInPlatformZone(LatLng fix, double accuracy) {
    final projection = line.project(fix);
    final zone = platformZone;
    if (projection == null || projection.distance > 100 + accuracy || projection.along < zone.from || projection.along > zone.to) {
      return null;
    }
    return projection.along;
  }

  /// Ride: index of the stop whose point is closest to [fix] within [meters], null when none is
  int? stopNear(LatLng fix, double meters) {
    int? closest;
    var best = meters;
    for (final (index, stop) in section.stops.indexed) {
      final distance = metersBetween(fix, LatLng(stop.lat, stop.lon));
      if (distance <= best) {
        best = distance;
        closest = index;
      }
    }
    return closest;
  }

  /// Ride: scheduled time at [along] meters along it
  DateTime scheduledAt(double along) => stopTime(0).add(scheduledTo(along));

  /// Ride: scheduled time from its first stop to [along] meters along it, between the times of the stops around
  Duration scheduledTo(double along) {
    if (stopAlongs.length < 2) {
      final share = line.length <= 0 ? 0.0 : (along / line.length).clamp(0.0, 1.0);
      return section.arrival.difference(section.departure) * share;
    }
    var k = 0;
    while (k < stopAlongs.length - 2 && stopAlongs[k + 1] < along) {
      k++;
    }
    final span = stopAlongs[k + 1] - stopAlongs[k];
    final share = span <= 0 ? 1.0 : ((along - stopAlongs[k]) / span).clamp(0.0, 1.0);
    final from = stopTime(k);
    return from.add(stopTime(k + 1).difference(from) * share).difference(stopTime(0));
  }

  /// Ride: how far along its vehicle is [elapsed] after leaving its first stop, by the schedule ([scheduledTo]'s inverse)
  double scheduledAlong(Duration elapsed) {
    var low = 0.0;
    var high = line.length;
    for (var k = 0; k < 30 && high - low > 1; k++) {
      final middle = (low + high) / 2;
      scheduledTo(middle) < elapsed ? low = middle : high = middle;
    }
    return low;
  }

  /// Scheduled time at each stop, interpolated where the journey has none
  DateTime stopTime(int index) {
    final stops = section.stops;
    final time = index < stops.length ? stops[index].time : null;
    if (time != null) {
      return time;
    }
    if (stops.length < 2) {
      return index == 0 ? section.departure : section.arrival;
    }
    final total = section.arrival.difference(section.departure);
    return section.departure.add(total * (index / (stops.length - 1)));
  }
}

enum GoPhase {
  /// Walking (or other move) towards the end of the step
  moving,

  /// At the stop, the vehicle is coming
  waiting,

  /// In the vehicle
  onBoard,
  arrived,
}

/// Problem that needs the user: the tracker never changes the journey on its own
enum GoIssue {
  /// Away from the walking path for a while
  offRoute,

  /// The planned vehicle left while the user was still at the stop
  missed,

  /// The planned vehicle is cancelled
  cancelled,
}

/// Progress in a journey. Only moves forward on its own; the user can move it both ways.
@immutable
class GoProgress {
  const GoProgress({
    required this.step,
    required this.phase,
    this.along = 0,
    this.stopIndex = 0,
    this.shift = Duration.zero,
    this.issue,
    this.offRouteSince,
    this.lastFixAt,
    this.fired = const {},
    this.arrivedAt,
    this.preciseAlong,
    this.preciseAt,
    this.joined = false,
    this.departedAt,
    this.byClock = false,
    this.seenStep,
    this.stepSince,
    this.accessLeft,
    this.refusedVehicle,
    this.away = false,
    this.belief,
  });

  /// Index in [GoTracker.steps]
  final int step;
  final GoPhase phase;

  /// Meters done along the current step's path (on board, as far as a precise fix saw the user: what the map fades)
  final double along;

  /// On board: meters along the ride where the last precise fix (the GPS's) put the user, never back, and when that
  /// position was first given; null without one since boarding (underground)
  final double? preciseAlong;
  final DateTime? preciseAt;

  /// Ride: index of the last stop the vehicle has left (0 = the boarding stop); the alighting stop once there
  final int stopIndex;

  /// How late the user is on the schedule from the current ride on: real departure of the vehicle taken (delay,
  /// later vehicle) minus the planned one; on board, where the vehicle is against the ride's times
  final Duration shift;
  final GoIssue? issue;
  final DateTime? offRouteSince;

  /// Last usable position fix (accurate enough)
  final DateTime? lastFixAt;

  /// Alerts already given (ids), never repeated
  final Set<String> fired;
  final DateTime? arrivedAt;

  /// Moving: the user was seen on the step's path (a move starts off it out of a train: on its platform, hundreds of
  /// meters from where the walk is drawn from)
  final bool joined;

  /// When the vehicle the user is on left the boarding stop (as [belief] says), null before boarding
  final DateTime? departedAt;

  /// The current step (or phase) was reached by the clock or an assumption, not seen by the GPS nor said by the user:
  /// a precise fix may still put the user back where they really are (still on board the ride before, say)
  final bool byClock;

  /// With [byClock], the last step the GPS (or the user) put the user on before the clock took them further: a precise
  /// fix back there takes them back to it. Null when unknown (taken up after a restart): one step back at most.
  final int? seenStep;

  /// When the current step was reached on its own (a walk ended, a ride left): waiting from then, the user still walks
  /// through the station to its platform (Navitia's access, see `readyAtRide`)
  final DateTime? stepSince;

  /// Waiting: the seconds of Navitia's access through the station still to walk when the walk there ended: all of it
  /// (null) at the end of its path, its share by how close to the stop when it ended in the station by another way
  /// ([GoTracker.onPlatformAt])
  final int? accessLeft;

  /// Waiting: the departure the user was taken back off ([belief] no longer saying they left on it), by what it is
  final Departure? refusedVehicle;

  /// GO started far from where the journey starts (G8: more than [GoTracker.awayMeters] from it, its accuracy taken
  /// off): "Vous n'êtes pas au départ" until a fix close to it ([GoTracker.backAtStartMeters]) or on the first move's
  /// path; meanwhile nothing is missed, nobody is put on a vehicle by the clock, and the departure aimed at counts the
  /// walk there
  final bool away;

  /// What GO believes of the ride waited for, ridden, or just got off ([RideBelief]): which of its departures the user
  /// left on, if any, and where they are. Never kept across a restart: taken up again from the clock and the next fix.
  final RideBelief? belief;

  GoProgress copyWith({
    int? step,
    GoPhase? phase,
    double? along,
    int? stopIndex,
    Duration? shift,
    GoIssue? Function()? issue,
    DateTime? Function()? offRouteSince,
    DateTime? lastFixAt,
    Set<String>? fired,
    DateTime? arrivedAt,
    double? Function()? preciseAlong,
    DateTime? Function()? preciseAt,
    bool? joined,
    DateTime? Function()? departedAt,
    bool? byClock,
    int? Function()? seenStep,
    DateTime? stepSince,
    int? Function()? accessLeft,
    Departure? Function()? refusedVehicle,
    bool? away,
    RideBelief? Function()? belief,
  }) =>
      GoProgress(
        step: step ?? this.step,
        phase: phase ?? this.phase,
        along: along ?? this.along,
        stopIndex: stopIndex ?? this.stopIndex,
        shift: shift ?? this.shift,
        issue: issue != null ? issue() : this.issue,
        offRouteSince: offRouteSince != null ? offRouteSince() : this.offRouteSince,
        lastFixAt: lastFixAt ?? this.lastFixAt,
        fired: fired ?? this.fired,
        arrivedAt: arrivedAt ?? this.arrivedAt,
        preciseAlong: preciseAlong != null ? preciseAlong() : this.preciseAlong,
        preciseAt: preciseAt != null ? preciseAt() : this.preciseAt,
        joined: joined ?? this.joined,
        departedAt: departedAt != null ? departedAt() : this.departedAt,
        byClock: byClock ?? this.byClock,
        seenStep: seenStep != null ? seenStep() : this.seenStep,
        stepSince: stepSince ?? this.stepSince,
        accessLeft: accessLeft != null ? accessLeft() : this.accessLeft,
        refusedVehicle: refusedVehicle != null ? refusedVehicle() : this.refusedVehicle,
        away: away ?? this.away,
        belief: belief != null ? belief() : this.belief,
      );

  Map<String, dynamic> toJson() => {
        'step': step,
        'phase': phase.name,
        'along': along,
        'stopIndex': stopIndex,
        'shift': shift.inSeconds,
        'issue': issue?.name,
        'fired': fired.toList(),
        if (arrivedAt != null) 'arrivedAt': arrivedAt!.toIso8601String(),
        if (departedAt != null) 'departedAt': departedAt!.toIso8601String(),
        'byClock': byClock,
        if (away) 'away': true,
      };

  factory GoProgress.fromJson(Map<String, dynamic> json) => GoProgress(
        step: json['step'] as int? ?? 0,
        phase: GoPhase.values.asNameMap()[json['phase']] ?? GoPhase.moving,
        along: (json['along'] as num?)?.toDouble() ?? 0,
        stopIndex: json['stopIndex'] as int? ?? 0,
        shift: Duration(seconds: json['shift'] as int? ?? 0),
        issue: GoIssue.values.asNameMap()[json['issue']],
        fired: {...?(json['fired'] as List?)?.cast<String>()},
        arrivedAt: DateTime.tryParse(json['arrivedAt'] as String? ?? ''),
        departedAt: DateTime.tryParse(json['departedAt'] as String? ?? ''),
        // Taken up after a restart: wherever the user is now, the GPS says it
        byClock: json['byClock'] as bool? ?? true,
        away: json['away'] as bool? ?? false,
      );
}

/// What the tracker knows at an update
class GoInput {
  const GoInput({
    required this.now,
    this.position,
    this.accuracy,
    this.speed,
    this.fixAt,
    this.vehicle,
    this.vehicleStep,
    this.departures = const {},
    this.measured = const {},
    this.realtimeDepartures = false,
    this.relocate = false,
  });

  final DateTime now;
  final LatLng? position;

  /// Meters
  final double? accuracy;

  /// Meters per second, sure of it (`sureSpeed`)
  final double? speed;

  /// When [position] was first given (`positionSince`): the same position given again is as old as then
  final DateTime? fixAt;

  /// Real-time departure of the planned vehicle at the boarding stop of the ride [vehicleStep], when found: the one the
  /// plan aims at
  final Departure? vehicle;
  final int? vehicleStep;

  /// For each ride (step), the departures seen at its boarding stop, departed ones included with their last times
  /// ([rides]), those of the last list received ([latest]) and when it was ([at]); a ride's missing when unknown (nothing
  /// then rules a departure out but the one planned)
  final Map<int, ({List<Ride> rides, List<Ride> latest, DateTime at})> departures;

  /// For each ride (step), the departures measured leaving its boarding stop (`/lines/{id}/departed`)
  final Map<int, List<DepartedRide>> measured;

  /// The departures of the ride [vehicleStep] come with real time (see [GoState.realtimeDepartures])
  final bool realtimeDepartures;

  /// The position may be anywhere on the journey, not only where the progress was: the first fix after the location was
  /// turned off, a restart, or minutes without a precise one (see [GoTracker.update])
  final bool relocate;

  Departure? vehicleOf(int step) => vehicleStep == step ? vehicle : null;
}

/// A departure's key in GO's alerts (`platform-<step>-<key>-<platform>`): its train number, else the minute of its
/// scheduled time
String goVehicleKey(Departure departure) =>
    departure.trainNumber ?? '${(departure.aimedTime ?? departure.time).millisecondsSinceEpoch ~/ 60000}';

/// The alert said when the clock's boarding is undone, the user still at the stop (`notboarded-<step>-<when>`)
const notBoardedAlert = 'notboarded';

class GoAlert {
  const GoAlert({required this.id, required this.title, this.body, this.urgent = false});

  /// Unique per journey (e.g. `alight-3`): each alert is given once
  final String id;
  final String title;
  final String? body;

  /// Time to act now (get off, vehicle leaving)
  final bool urgent;

  /// How it is felt (vibration): `prepare` (two short), `alight` (long, repeated), `platform` (one short), `urgent`,
  /// else `info`
  String get kind => switch (id.split('-').first) {
        'prepare' => 'prepare',
        'alight' => 'alight',
        'platform' => 'platform',
        _ => urgent ? 'urgent' : 'info',
      };
}

/// Follows a journey from positions, the clock and real time. Pure: [update] returns the new progress and the
/// alerts to give.
///
/// - Moving: position projected on the path; done near its end, or on schedule without a position (underground); the
///   journey's last move only right by the destination ([_atDestination]).
/// - Waiting: boarding detected when moving fast along the line, or seen far along it whatever the speed (back from a
///   tunnel) (the vehicle taken left when it is seen to, when that is far from the departure expected: a late one, an
///   earlier one), or assumed after the departure without a precise position; still at the stop 90 s after the
///   departure by a precise fix means the vehicle was missed (3 min after one only scheduled, often a few minutes
///   late). Underground, the network's positions, or the last one given again, stay at the station while the vehicle
///   takes the user away: they never say a vehicle was missed.
/// - On board: stop reached from the position on the line, or from the stop times (+ shift) without one or with only
///   rough ones; where the user is between two stops likewise ([betweenStops]).
class GoTracker {
  GoTracker(this.journey) : steps = _steps(journey);

  final JourneyOption journey;
  final List<GoStep> steps;

  static const _maxAccuracy = 100.0;
  static const _fixValidity = Duration(seconds: 30);

  /// A fix this precise is the GPS's, outdoors: only such a fix says the user is still at a stop, or alone where they
  /// are on board. The network's (Wi-Fi, cell towers), the only ones underground, are rougher.
  static const _preciseAccuracy = 30.0;

  /// Without a fix for this long, the schedule leads
  static const _noFixDelay = Duration(seconds: 60);

  static List<GoStep> _steps(JourneyOption journey) => [
        for (final (index, section) in journey.sections.indexed)
          if (section.kind != SectionKind.wait && section.from != null && section.to != null) GoStep(section, index),
      ];

  LatLng? get destination {
    final to = journey.sections.lastOrNull?.to;
    return to == null ? null : LatLng(to.lat, to.lon);
  }

  /// Farther than this from where the journey starts (m, the fix's accuracy taken off), GO was started away from it
  static const awayMeters = 300.0;

  /// Back this close to where the journey starts (m, the accuracy added): no longer away
  static const backAtStartMeters = 150.0;

  /// Where the journey starts: its first step's start
  LatLng? get start => steps.isEmpty ? null : steps.first.start;

  /// The meters from [fix] to where the step of [progress] starts (where the journey starts without it), null without
  /// either: away, where the user has to get to
  double? toStart(LatLng fix, [GoProgress? progress]) {
    final from = (progress == null ? null : stepOf(progress)?.start) ?? start;
    return from == null ? null : metersBetween(fix, from);
  }

  /// [progress] at GO's start, given its first usable [fix] of [accuracy]: away when it is farther from the start than
  /// [awayMeters] give or take that accuracy (G8)
  GoProgress started(GoProgress progress, LatLng fix, double accuracy) {
    final meters = toStart(fix);
    return meters != null && progress.step == 0 && meters - accuracy > awayMeters ? progress.copyWith(away: true) : progress;
  }

  GoProgress initial() => GoProgress(step: 0, phase: steps.isEmpty ? GoPhase.arrived : _phaseOf(0));

  GoPhase _phaseOf(int step) => steps[step].isRide ? GoPhase.waiting : GoPhase.moving;

  GoStep? stepOf(GoProgress progress) => progress.step < steps.length ? steps[progress.step] : null;

  /// Planned departure of a ride, shifted when the user takes a later vehicle
  DateTime plannedDeparture(GoStep ride, GoProgress progress) => ride.section.departure.add(progress.shift);

  /// Expected departure of the vehicle: real time when known
  DateTime expectedDeparture(GoStep ride, GoProgress progress, Departure? vehicle) =>
      vehicle?.time ?? plannedDeparture(ride, progress);

  /// Estimated arrival at the destination; [vehicle]: real-time departure of the current ride's vehicle. With no ride
  /// left to take, the moves alone say when: [secondsToGo] on the one in progress (at the user's pace) from [now],
  /// then the ones after it as planned.
  DateTime eta(GoProgress progress, Departure? vehicle, {DateTime? now, double? secondsToGo}) {
    if (progress.arrivedAt != null) {
      return progress.arrivedAt!;
    }
    if (now != null && secondsToGo != null && progress.phase == GoPhase.moving && progress.step < steps.length &&
        steps.skip(progress.step).every((step) => !step.isRide)) {
      final after = steps.skip(progress.step + 1).fold(0, (seconds, step) => seconds + step.section.duration);
      return now.add(Duration(seconds: secondsToGo.round() + after));
    }
    // The rides' times as the API gives them: the delay GO measures itself on board is never shown
    var delay = Duration.zero;
    final step = stepOf(progress);
    if (step != null && step.isRide && progress.phase == GoPhase.waiting) {
      // Not left yet: at least the time until the vehicle leaves (missed: the next one, at least now)
      final departure = expectedDeparture(step, progress, vehicle);
      final current = now ?? DateTime.now();
      final leaves = departure.isBefore(current) ? current : departure;
      delay += leaves.difference(plannedDeparture(step, progress));
    }
    return journey.arrival.add(delay);
  }

  /// Stops left before getting off (current ride)
  int stopsLeft(GoProgress progress) {
    final step = stepOf(progress);
    if (step == null || !step.isRide) {
      return 0;
    }
    return math.max(0, step.section.stops.length - 1 - progress.stopIndex);
  }

  /// Meters left on the current step's path
  double metersLeft(GoProgress progress) {
    final step = stepOf(progress);
    return step == null ? 0 : math.max(0, step.line.length - progress.along);
  }

  /// On a move, a fix this close to its path is on it (the progress along it, [GoProgress.joined])
  static const onWalkMeters = 80.0;

  /// On a move, the meters the user at [position] has left to its end: along its path from where they are on it; off
  /// it (more than [onWalkMeters] away: another street, the user's own way to the station), the shortest of going
  /// straight, a third longer, to a point of the path still ahead and along it from there. Following the path from
  /// where they left it, the user taking a parallel street was seen 8 minutes from a station they reached in 4
  /// (Bécon, 7 and 8 December), the train aimed at swapping as that grew.
  double walkLeft(GoProgress progress, LatLng? position) {
    final step = stepOf(progress);
    final left = metersLeft(progress);
    if (step == null || step.isRide || position == null || step.line.points.length < 2) {
      return left;
    }
    final line = step.line;
    final projection = line.project(position, minAlong: progress.along);
    if (projection == null || projection.distance <= onWalkMeters) {
      return left;
    }
    var best = double.infinity;
    for (var i = 0; i < line.points.length; i++) {
      if (line.cumulative[i] < progress.along) {
        continue;
      }
      best = math.min(best, metersBetween(position, line.points[i]) * _detour + line.length - line.cumulative[i]);
    }
    return best.isFinite ? best : left;
  }

  /// Off the path of the move in progress (as [walkLeft] says), the seconds the user at [position] still needs to get
  /// to where the move ends (a station: its stop's point, on the platform) by their own way, at [pace] m/s: straight
  /// toward it, a third longer, until as close to it as the path's end (Navitia's entrance), then the share of Navitia's
  /// access ([accessSeconds]) left from there, by how close they are. At the path's end, its access exactly, as once the
  /// walk ends there ([onPlatformAt]); null on the path. Navitia's way in may be through another entrance: at
  /// Saint-Lazare (30 November), the user in the station's hall 100 m from the platform still had the walk to the rue
  /// Intérieure, 180 m away, and its 226 s of access ahead by the path.
  double? ownWaySeconds(GoProgress progress, LatLng? position, double pace) {
    final step = stepOf(progress);
    final end = step?.end;
    if (step == null || step.isRide || position == null || end == null || step.line.points.length < 2 || pace <= 0) {
      return null;
    }
    final projection = step.line.project(position, minAlong: progress.along);
    if (projection == null || projection.distance <= onWalkMeters) {
      return null;
    }
    final entrance = metersBetween(step.line.points.last, end);
    final meters = metersBetween(position, end);
    return math.max(0.0, meters - entrance) * _detour / pace + accessSeconds(step.section) * (accessShare(step, position) ?? 1);
  }

  /// Of a move ending at a station, the share of Navitia's access through it left from [position]: 1 as far from the
  /// stop as the path's end (the entrance it leads to) or farther, less the nearer the stop; null without its end
  static double? accessShare(GoStep step, LatLng position) {
    final end = step.end;
    if (end == null || step.line.points.isEmpty) {
      return null;
    }
    final entrance = metersBetween(step.line.points.last, end);
    return entrance <= 0 ? 1.0 : math.min(1.0, metersBetween(position, end) / entrance);
  }

  /// On the move [step] to the ride [ride], [fix] says the user is in its station, come in by another way than the
  /// path's: nearer the stop than the path's end, and on the stretch of the line where its vehicle stands
  /// ([GoStep.alongInPlatformZone]). At Bécon the path ends 34 m from the stop: that is its last 40 m; at Saint-Lazare
  /// 177 m away, by the rue Intérieure, while the user walks in through the hall.
  static bool _inStation(GoStep step, GoStep ride, LatLng fix, double accuracy) {
    final end = step.end;
    if (end == null || step.line.points.isEmpty) {
      return false;
    }
    return metersBetween(fix, end) < metersBetween(step.line.points.last, end) && ride.alongInPlatformZone(fix, accuracy) != null;
  }

  /// A straight way is that much shorter than the streets walked
  static const _detour = 1.3;

  /// On board, where the user is between the last stop left ([GoProgress.stopIndex]) and the next one: 0 at the stop
  /// left, 1 at the next one. A recent precise fix on the ride's path says it (the GPS, above ground); otherwise
  /// (underground, or only the network's positions, which stay at a station) the clock does, from when the stop was
  /// left to the next one's time: the stop times of the vehicle followed (the journey moves to the real times of a
  /// departure chosen or guessed, `retimeJourney`), else the schedule's, shifted by the delay measured at boarding
  /// ([GoProgress.shift]); never behind where the GPS last saw the user. Null off board or without the served stops.
  double? betweenStops(GoProgress progress, DateTime now) {
    final ride = stepOf(progress);
    final stops = ride?.section.stops ?? const <JourneyStop>[];
    if (ride == null || progress.phase != GoPhase.onBoard || stops.length < 2) {
      return null;
    }
    final last = stops.length - 1;
    final k = math.min(progress.stopIndex, last - 1);
    final span = ride.stopAlongs[k + 1] - ride.stopAlongs[k];
    final preciseAlong = progress.preciseAlong;
    final seen = preciseAlong == null || span <= 0 ? null : ((preciseAlong - ride.stopAlongs[k]) / span).clamp(0.0, 1.0);
    final seenAt = progress.preciseAt;
    if (seen != null && seenAt != null && now.difference(seenAt) <= _preciseValidity) {
      return seen;
    }
    // Left when the vehicle was seen to leave (the boarding stop), else when the clock says so (see _ride)
    final left = ride.stopTime(k).add(progress.shift + (k == 0 ? Duration.zero : _dwell));
    final next = (k + 1 == last ? ride.section.arrival : ride.stopTime(k + 1)).add(progress.shift);
    final total = next.difference(left);
    final clock = total <= Duration.zero
        ? (now.isBefore(left) ? 0.0 : 1.0)
        : (now.difference(left).inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
    return math.max(clock, seen ?? 0);
  }

  // Manual corrections

  /// Waiting: the user says they boarded; otherwise the step is done
  GoProgress next(GoProgress progress) {
    if (progress.phase != GoPhase.waiting) {
      return _advance(progress, null);
    }
    final belief = progress.belief;
    return _board(progress.copyWith(belief: () => belief?.boarded()), null, null);
  }

  /// The user says they are at [step] (a step of the list, or `steps.length` for the arrival); on a move, [along]
  /// meters along it (out of the station they got off at)
  GoProgress jumpTo(GoProgress progress, int step, {double along = 0}) {
    if (step >= steps.length) {
      return _arrive(progress, DateTime.now());
    }
    return GoProgress(
      step: step,
      phase: _phaseOf(step),
      along: steps[step].isRide ? 0 : along,
      shift: progress.shift,
      lastFixAt: progress.lastFixAt,
      fired: progress.fired,
    );
  }

  /// The journey was moved to a departure chosen for the ride [step] (see [GoController.choose]): its times are
  /// now the plan. For the ride in progress, the user waits for the new vehicle and its alerts can be given again.
  GoProgress chosen(GoProgress progress, int step) {
    if (step != progress.step) {
      return progress;
    }
    // Its alerts given again for the new departure, but "missed" (once per stop: G4)
    final fired = {...progress.fired}..removeWhere((id) => id.endsWith('-$step') && !id.startsWith('missed-'));
    return progress.copyWith(phase: GoPhase.waiting, shift: Duration.zero, issue: () => null, fired: fired);
  }

  /// On board, the journey now follows another vehicle for the ride in progress, the likeliest one (see
  /// [GoController]): the user is where they were on the way, the stops left counted on that vehicle's
  GoProgress onAnotherVehicle(GoProgress progress) {
    final ride = stepOf(progress);
    if (ride == null || progress.phase != GoPhase.onBoard) {
      return progress;
    }
    return progress.copyWith(stopIndex: _stopLeft(ride, progress.belief?.along ?? progress.along));
  }

  GoProgress dismissIssue(GoProgress progress) => progress.copyWith(issue: () => null, offRouteSince: () => null);

  // Automatic progress

  (GoProgress, List<GoAlert>) update(GoProgress progress, GoInput input) {
    final alerts = <GoAlert>[];
    final fix = _usableFix(input);
    var current = fix != null ? progress.copyWith(lastFixAt: input.fixAt ?? input.now) : progress;

    // Where the user really is, when the progress was only guessed: anywhere on the journey once the location is back,
    // or back on a step the clock got them through since the GPS last saw them
    if (fix != null && current.phase != GoPhase.arrived) {
      final precise = (input.accuracy ?? 0) <= _preciseAccuracy;
      // Started away from the journey: nowhere on it is no news (G8)
      current = (input.relocate && !current.away ? _relocate(current, input, fix, alerts) : null) ??
          (precise ? _backToSeen(current, input, fix) : null) ??
          current;
    }

    // Started away from the journey (G8): back at its start once a fix is close to it, or on the first move's path
    if (current.away && fix != null) {
      final meters = toStart(fix, current);
      final accuracy = input.accuracy ?? 0;
      final step = stepOf(current);
      final onPath = step != null && !step.isRide && (step.line.project(fix)?.distance ?? double.infinity) < 80 && accuracy <= _preciseAccuracy;
      if (meters == null || meters <= backAtStartMeters + math.min(accuracy, _preciseAccuracy) && accuracy <= 100 || onPath) {
        current = current.copyWith(away: false);
      }
    }

    // What the fix, the clock and the real time say of the ride waited for, ridden, or just got off
    current = _believe(current, input);

    // Several steps can end at once (e.g. back from the background)
    for (var guard = 0; guard <= steps.length; guard++) {
      final before = current;
      current = switch (current.phase) {
        GoPhase.moving => _move(current, input, fix, alerts),
        GoPhase.waiting => _wait(current, input, fix, alerts),
        GoPhase.onBoard => _ride(current, input, fix, alerts),
        GoPhase.arrived => current,
      };
      if (current.step == before.step && current.phase == before.phase) {
        break;
      }
    }

    // Right by the destination on the last step
    if (current.phase != GoPhase.arrived && fix != null && current.step >= steps.length - 1 &&
        _atDestination(current, fix, input.accuracy, input.now)) {
      // A journey ending with its ride, this fix ahead of the belief: still told to get off
      if (current.phase == GoPhase.onBoard) {
        alerts.add(_getOff(current.step));
      }
      current = _arrive(current, input.now);
    }
    if (current.phase == GoPhase.arrived && !current.fired.contains('arrived')) {
      alerts.add(GoAlert(id: 'arrived', title: currentL10n.goArrived, body: switch (journey.sections.lastOrNull?.to?.name) {
        final name? => stopName(name),
        null => null,
      }));
    }

    _platformAlert(current, input, alerts);

    final fresh = alerts.where((alert) => !current.fired.contains(alert.id)).toList();
    if (fresh.isNotEmpty) {
      current = current.copyWith(fired: {...current.fired, ...fresh.map((alert) => alert.id)});
    }
    return (current, fresh);
  }

  /// "Descendez" for the ride [step], at its alighting stop
  GoAlert _getOff(int step) => GoAlert(
        id: 'alight-$step',
        title: currentL10n.alertGetOffNow,
        body: stopName(steps[step].section.to?.name ?? ''),
        urgent: true,
      );

  /// The user is on board once this likely to have left on one of the departures ([RideBelief.left])…
  static const _boardAt = 0.6;

  /// …and back off it (still about the stop: a guess undone, principle 4) once this unlikely
  static const _offBoardAt = 0.3;

  /// Off at the alighting stop once this likely there ([RideBelief.alighted])…
  static const _alightAt = 0.5;

  /// …and back on board once this likely still riding ([RideBelief.riding]), the walk after it not joined
  static const _backOnBoardAt = 0.9;

  /// Without the clock (from a walk not seen done, or started away from the journey), on board only when the last fix
  /// alone made leaving at least this much likelier than not ([RideBelief.odds])
  static const _sureOdds = 20.0;

  /// The ride just got off is still believed this long while the walk after it isn't joined
  static const _watchAfterRide = Duration(minutes: 5);

  /// [progress] with what is believed of a ride brought up to date ([RideBelief]): of the ride waited for or ridden; of
  /// the one just got off while the walk after it isn't joined (the user may still be on board); else of the next ride,
  /// walking to it (the user may be on it already)
  GoProgress _believe(GoProgress progress, GoInput input) {
    final step = _believed(progress, input.now);
    if (step == null) {
      return progress.belief == null ? progress : progress.copyWith(belief: () => null);
    }
    final previous = progress.belief?.step == step ? progress.belief : null;
    final seen = input.departures[step];
    final aimed = input.vehicleOf(step);
    final realtime = input.vehicleStep == step && input.realtimeDepartures;
    final context = RideContext(
      ride: steps[step],
      before: step > 0 && !steps[step - 1].isRide ? steps[step - 1] : null,
      after: step + 1 < steps.length && !steps[step + 1].isRide ? steps[step + 1] : null,
      rides: seen?.rides,
      latest: seen?.latest,
      ridesAt: seen?.at,
      measured: input.measured[step],
      aimed: aimed,
      realtime: realtime,
      // The line's departures known with real time, the one planned no longer among them: it left
      gone: realtime && aimed == null && seen == null,
      walking: progress.phase == GoPhase.moving && progress.step < step,
    );
    var belief = (previous ?? RideBelief.start(step, input.now)).next(context, input.now, fix: _beliefFix(input));
    // On board with nothing believed of the ride yet (said so, taken up after a restart): left on one of its departures
    if (previous == null && progress.phase == GoPhase.onBoard && progress.step == step && belief.left < _boardAt) {
      belief = belief.boarded();
    }
    return progress.copyWith(belief: () => belief);
  }

  /// The ride [_believe] brings up to date, null when none
  int? _believed(GoProgress progress, DateTime now) {
    final step = progress.step;
    if (step >= steps.length) {
      return null;
    }
    switch (progress.phase) {
      case GoPhase.waiting || GoPhase.onBoard:
        return step;
      case GoPhase.arrived:
        return null;
      case GoPhase.moving:
        final previous = step - 1;
        final since = progress.stepSince;
        if (previous >= 0 && steps[previous].isRide && !progress.joined && progress.belief?.step == previous &&
            (since == null || now.difference(since) < _watchAfterRide)) {
          return previous;
        }
        return step + 1 < steps.length && steps[step + 1].isRide ? step + 1 : null;
    }
  }

  /// [input]'s fix as [RideBelief] takes it in
  static PositionFix? _beliefFix(GoInput input) {
    final position = input.position;
    final accuracy = input.accuracy;
    return position == null || accuracy == null
        ? null
        : PositionFix(position: position, accuracy: accuracy, at: input.fixAt ?? input.now, speed: input.speed);
  }

  /// [belief] says the user surely left on one of its departures, by the last fix (not by the clock alone)
  static bool _surelyLeft(RideBelief belief, DateTime now) =>
      belief.left >= _boardAt && belief.odds >= _sureOdds && belief.freshFix(now);

  /// A train's platform, once announced or when it changes: for the ride waited for, or the next one (walking there,
  /// or on board the previous ride)
  void _platformAlert(GoProgress progress, GoInput input, List<GoAlert> alerts) {
    final index = input.vehicleStep;
    final platform = input.vehicle?.platform?.trim();
    if (index == null || platform == null || platform.isEmpty || progress.phase == GoPhase.arrived || index < progress.step ||
        index >= steps.length || !steps[index].isRide || (index == progress.step && progress.phase == GoPhase.onBoard)) {
      return;
    }
    final section = steps[index].section;
    final line = section.line;
    if (!(line?.mode.isRail ?? false)) {
      return;
    }
    final lineLabel = line?.label ?? '';
    // A change of platform is the same train's: another train aimed at on another platform is no platform change
    final prefix = 'platform-$index-${goVehicleKey(input.vehicle!)}-';
    final changed = progress.fired.any((id) => id.startsWith(prefix) && id != '$prefix$platform');
    alerts.add(GoAlert(
      id: '$prefix$platform',
      title: changed ? currentL10n.alertPlatformChanged(lineLabel, platform) : currentL10n.alertPlatform(lineLabel, platform),
      body: currentL10n.direction(section.headsign ?? ''),
      urgent: changed,
    ));
  }

  LatLng? _usableFix(GoInput input) {
    final position = input.position;
    if (position == null || (input.accuracy ?? 0) > _maxAccuracy) {
      return null;
    }
    final at = input.fixAt ?? input.now;
    return input.now.difference(at) <= _fixValidity ? position : null;
  }

  /// Waiting at a ride's stop: when the user got onto its platform, the walk there ended ([GoProgress.stepSince]) plus
  /// Navitia's access through the station ([accessSeconds]), else when a precise fix first saw them there (a session
  /// started at the stop); null when unknown
  DateTime? onPlatformAt(GoProgress progress) {
    final since = progress.stepSince;
    if (progress.phase != GoPhase.waiting || since == null) {
      return null;
    }
    final walked = progress.step > 0 && progress.step <= steps.length ? steps[progress.step - 1] : null;
    return walked == null || walked.isRide
        ? since
        : since.add(Duration(seconds: progress.accessLeft ?? accessSeconds(walked.section)));
  }

  /// No usable fix for a while (underground, indoors): the schedule leads
  bool followsSchedule(GoProgress progress, DateTime now) => _noFixFor(progress, now);

  bool _noFixFor(GoProgress progress, DateTime now) =>
      progress.lastFixAt == null || now.difference(progress.lastFixAt!) > _noFixDelay;

  GoProgress _move(GoProgress progress, GoInput input, LatLng? fix, List<GoAlert> alerts) {
    final step = steps[progress.step];
    final nextStep = progress.step + 1 < steps.length ? steps[progress.step + 1] : null;
    var current = progress;
    var done = false;

    // Got off the ride before (by the clock, a fix a minute off), the fixes since saying the user is still riding it:
    // back on board, its "get off" to come again (principle 4: a guess undone; a train slower than its times)
    final belief = current.belief;
    final previous = current.step - 1;
    if (belief != null && belief.step == previous && !current.joined && belief.riding >= _backOnBoardAt) {
      final ride = steps[previous];
      final along = belief.along ?? 0;
      return GoProgress(
        step: previous,
        phase: GoPhase.onBoard,
        along: along,
        stopIndex: _stopLeft(ride, along),
        shift: current.shift,
        lastFixAt: current.lastFixAt,
        fired: {...current.fired}..remove('alight-$previous'),
        departedAt: belief.leftAt(input.now),
        belief: belief,
      );
    }

    if (fix != null) {
      final projection = step.line.project(fix, minAlong: math.max(0, current.along - 30));
      // Faster than the move goes: still in the vehicle of the ride before (the clock got the user off it), its fixes
      // passing by the path are no progress along it (8 December: at 13 m/s into Bécon, 73 m from the walk home, it
      // was joined 267 m along and the user, out of the station, off the way)
      final pace = _topPace(step);
      final faster = pace != null && (input.speed ?? 0) >= math.max(pace, _movingSpeed);
      if (projection != null && !faster) {
        // Progress along the path only from a fix on it, give or take its accuracy: the user taking another street is
        // no progress along it (6 December: a fix 234 m off the path, its closest point the path's end, ended the walk
        // 260 m from Bécon; [walkLeft] says how far they are then)
        if (projection.distance <= onWalkMeters + (input.accuracy ?? 0)) {
          current = current.copyWith(along: math.max(current.along, projection.along));
        }

        // Away from the path for more than a minute, as far as the fix is sure of it (indoors, a fix may be 100 m off);
        // not where the move starts before the path was joined: out of a train, the platform is hundreds of meters
        // from where the walk is drawn from, and a big station takes minutes to leave
        final away = projection.distance - (input.accuracy ?? 0);
        final leaving = !current.joined && step.line.points.isNotEmpty && metersBetween(fix, step.line.points.first) <= _leavingMeters ||
            // On the line of the ride before, give or take the fix's accuracy: still on its train or its platform, a slow
            // arrival (Saint-Lazare, Nov 30: the train crawling 600 m out for three minutes; principle 8)
            !current.joined && _onRideBefore(current, fix, input.accuracy ?? 0);
        if (projection.distance < 80) {
          current = current.copyWith(joined: true);
        }
        if (away > 150 && !leaving) {
          final since = current.offRouteSince ?? input.now;
          current = current.copyWith(offRouteSince: () => since);
          if (input.now.difference(since) >= const Duration(minutes: 1) && current.issue == null &&
              !current.fired.contains('offroute-${current.step}')) {
            current = current.copyWith(issue: () => GoIssue.offRoute);
            alerts.add(GoAlert(id: 'offroute-${current.step}', title: currentL10n.goOffRoute,
                body: currentL10n.alertOffRouteBody));
          }
        } else if (projection.distance < 80 || leaving) {
          // Back on the way, or where leaving the ride explains it: no longer away
          current = current.copyWith(offRouteSince: () => null, issue: () => current.issue == GoIssue.offRoute ? null : current.issue);
        }
      }
      final end = step.end;
      final atPathEnd = step.line.length - current.along < 40;
      done = nextStep == null
          // The destination: right by it, not where the progress along the path (run ahead by GPS noise) says
          ? _atDestination(current, fix, input.accuracy, input.now)
          : atPathEnd || (end != null && metersBetween(fix, end) < 40) ||
              // In the station, come in by another way than the path's: nearer the stop than its end, on the platform's
              // stretch of the line (Saint-Lazare's hall, 30 November)
              nextStep.isRide && !current.away && _inStation(step, nextStep, fix, input.accuracy ?? 0);
      // Done elsewhere than at the path's end: only the share of Navitia's access left from there
      if (done && nextStep != null && nextStep.isRide && !atPathEnd) {
        final share = accessShare(step, fix);
        if (share != null) {
          current = current.copyWith(accessLeft: () => (accessSeconds(step.section) * share).round());
        }
      }

      // Hurry: the vehicle leaves before the user gets to the stop at a normal pace
      if (!done && nextStep != null && nextStep.isRide) {
        final departure = expectedDeparture(nextStep, current, input.vehicleOf(current.step + 1));
        final walkSeconds = metersLeft(current) / 1.2;
        final margin = departure.difference(input.now).inSeconds;
        if (margin > 0 && margin < walkSeconds + 60) {
          final line = nextStep.section.line;
          alerts.add(GoAlert(
            id: 'hurry-${current.step}',
            title: currentL10n.alertHurry,
            body: currentL10n.alertHurryBody(
                line?.label ?? '', (margin / 60).ceil(), metersLeft(current).round()),
          ));
        }
      }
    } else if (_noFixFor(current, input.now)) {
      // Underground or indoor: follow the schedule, as far as the user can have gone since the last fix
      done = !input.now.isBefore(step.section.arrival.add(current.shift)) && _couldBeAtEnd(step, current, input.now);
    }

    // Already on the next ride's vehicle, the walk never seen done (into the station another way, underground): the fixes
    // say the user surely left on one of its departures
    if (!done && nextStep != null && nextStep.isRide) {
      final next = current.belief;
      done = next != null && next.step == current.step + 1 && _surelyLeft(next, input.now);
    }

    return done ? _advance(current, input.now, byClock: fix == null) : current;
  }

  /// The fastest a move's user goes (m/s): a brisk walk, a fast ride; null for a car, which the clock alone follows
  static double? _topPace(GoStep step) => switch (step.section.kind) {
        SectionKind.walk || SectionKind.transfer => 2.0,
        SectionKind.bike => 8.0,
        _ => null,
      };

  /// Without a fix, the move [step] may have been done: from where the last one put the user along it, its end is
  /// within reach at [_topPace] since. Indoors, the GPS gives way to positions hundreds of meters off for a minute or
  /// two: the user still at home is not at the station by the clock. Only once the GPS saw the user on the move
  /// ([GoProgress.joined]): before that (a session taken up after a restart, the GPS lost from the start), nothing
  /// says where they are.
  static bool _couldBeAtEnd(GoStep step, GoProgress progress, DateTime now) {
    final pace = _topPace(step);
    final since = progress.lastFixAt;
    if (pace == null || since == null || !progress.joined) {
      return true;
    }
    final left = math.max(0.0, step.line.length - progress.along);
    return !now.isBefore(since.add(Duration(milliseconds: (left / pace * 1000).round())));
  }

  /// On a move right after a ride, [fix] may still be on that ride's line before where the user got off, give or take
  /// its [accuracy]
  bool _onRideBefore(GoProgress progress, LatLng fix, double accuracy) {
    final previous = progress.step - 1;
    if (previous < 0 || previous >= steps.length || !steps[previous].isRide) {
      return false;
    }
    final ride = steps[previous];
    final projection = ride.line.project(fix);
    return projection != null && projection.distance - accuracy <= 50 && projection.along < ride.line.length;
  }

  /// Waiting at the stop: alerts about the vehicle (cancelled, late, leaving soon); on board once the user surely left
  /// on one of the departures ([RideBelief]), by the fixes or, when they say nothing (underground), by the clock; the
  /// one aimed at missed when it left without the user, about the stop since, who got there after it left
  GoProgress _wait(GoProgress progress, GoInput input, LatLng? fix, List<GoAlert> alerts) {
    final ride = steps[progress.step];
    final line = ride.section.line;
    final lineLabel = line?.label ?? '';
    final vehicle = input.vehicleOf(progress.step);
    final departure = expectedDeparture(ride, progress, vehicle);
    final untilDeparture = departure.difference(input.now);
    var current = progress;

    // Seen on the platform by the GPS before any walk to it ended there (a session started at the stop): there since
    // then ([onPlatformAt])
    final accuracy = input.accuracy ?? double.infinity;
    if (fix != null && current.stepSince == null && !current.away && accuracy <= _preciseAccuracy &&
        ride.alongInPlatformZone(fix, accuracy) != null) {
      current = current.copyWith(stepSince: input.fixAt ?? input.now);
    }

    final cancelled = vehicle?.cancelled == true;
    if (cancelled && current.issue == null) {
      current = current.copyWith(issue: () => GoIssue.cancelled);
      alerts.add(GoAlert(id: 'cancel-${current.step}', title: currentL10n.alertCancelled(lineLabel), body: currentL10n.alertTakeNextOrRecalculate, urgent: true));
      return current;
    }

    // Delay of the planned vehicle (a cancelled one won't come: no delay nor "soon")
    if (!cancelled && vehicle != null && vehicle.time.difference(plannedDeparture(ride, current)) >= const Duration(minutes: 3)) {
      alerts.add(GoAlert(
        id: 'delay-${current.step}',
        title: currentL10n.alertLate(lineLabel),
        body: [
          currentL10n.goPlannedDeparture(formatClock(vehicle.time)),
          if (vehicle.platform != null) currentL10n.goPlatform(vehicle.platform!),
        ].join(', '),
      ));
    }

    if (!cancelled && untilDeparture > Duration.zero && untilDeparture <= const Duration(minutes: 2)) {
      alerts.add(GoAlert(
        id: 'soon-${current.step}',
        title: currentL10n.alertSoon(lineLabel, math.max(1, untilDeparture.inSeconds ~/ 60)),
        body: currentL10n.direction(ride.section.headsign ?? ''),
      ));
    }

    final belief = current.belief;
    if (belief == null || belief.step != current.step) {
      return current;
    }
    // On board once the user surely left on one of the departures: what the fixes said, or the clock while they say
    // nothing (underground); not by the clock alone while started away from the journey (G8)
    if (belief.left >= _boardAt && (!current.away || _surelyLeft(belief, input.now))) {
      return _board(current, input.now, belief.leftAt(input.now), byClock: !belief.preciseSince(input.now.subtract(_noFixDelay)));
    }
    // The departure aimed at left without the user, about the stop by the fixes since: missed when they got onto its
    // platform after it left (walking to it, too late), said once (G4); else let go, the next one simply aimed at
    // (`GoController._retarget`). Nothing is missed while started away from the journey (G8).
    final gone = current.away ? null : belief.goneWithout(input.now);
    if (gone != null && current.issue == null) {
      final onPlatform = onPlatformAt(current);
      if (onPlatform == null || onPlatform.isAfter(gone)) {
        current = current.copyWith(issue: () => GoIssue.missed);
        alerts.add(GoAlert(id: 'missed-${current.step}', title: currentL10n.alertMissed(lineLabel), body: currentL10n.alertMissedBody));
      }
    }
    return current;
  }

  /// The destination is reached by a fix this close to it, or to the end of the walk to it (an address may be a point
  /// inside a building that the walk stops in front of)…
  static const _arrivalMeters = 25.0;

  /// …and this precise: a rougher one (the network's, indoors) may be 100 m off
  static const _arrivalAccuracy = 25.0;

  /// Its time past by this, [_nearArrivalMeters] from the destination is enough: a big place whose point can't be
  /// walked to (a park), or indoors where only rough fixes come
  static const _arrivalLateness = Duration(minutes: 2);
  static const _nearArrivalMeters = 60.0;

  /// A move's path not joined yet, the user this close to where it starts is still leaving the place (a station and its
  /// platforms), not off the way
  static const _leavingMeters = 400.0;

  /// [fix], of [accuracy], is right by the destination: within a few tens of meters by a precise fix, never more than a
  /// hundred meters ahead of the user as rough fixes and the progress along the path would say
  bool _atDestination(GoProgress progress, LatLng fix, double? accuracy, DateTime now) {
    final last = steps.lastOrNull;
    final ends = [?destination, if (last != null && !last.isRide && last.line.points.isNotEmpty) last.line.points.last];
    final distance = ends.fold(double.infinity, (closest, end) => math.min(closest, metersBetween(fix, end)));
    if (distance <= _arrivalMeters && (accuracy ?? 0) <= _arrivalAccuracy) {
      return true;
    }
    return distance <= _nearArrivalMeters && !now.isBefore(journey.arrival.add(progress.shift + _arrivalLateness));
  }

  /// A vehicle moving: its passengers' GPS says at least this (m/s), sure of it ([sureSpeed])
  static const _movingSpeed = 4.0;

  /// On board, having left at [leftAt] (when known)
  GoProgress _board(GoProgress progress, DateTime? now, DateTime? leftAt, {bool byClock = false}) {
    final ride = stepOf(progress);
    if (ride == null) {
      return progress;
    }
    // Schedule shift from the real departure: later or earlier than planned (an earlier vehicle, a late one taken
    // after the next one was retained), clamped so that a wrong detection never shifts by hours
    var shift = progress.shift;
    if (leftAt != null) {
      shift = Duration(seconds: leftAt.difference(ride.section.departure).inSeconds.clamp(-1800, 3600));
    }
    return progress.copyWith(
      phase: GoPhase.onBoard,
      along: 0,
      stopIndex: 0,
      shift: shift,
      issue: () => null,
      preciseAlong: () => null,
      preciseAt: () => null,
      departedAt: () => leftAt ?? now,
      byClock: byClock,
      seenStep: () => byClock ? _seenBefore(progress) : null,
    );
  }

  /// A stop is left once the vehicle is this far beyond it
  static const _leftStopMeters = 30.0;

  /// A stop's vehicle stands there this long after its time, by the clock (see [betweenStops])
  static const _dwell = Duration(seconds: 20);

  /// "Get ready" comes once the stop before is left and the arrival is this close: a direct train's stop before is
  /// where it was boarded, ten minutes away
  static const prepareAhead = Duration(minutes: 4);

  /// A precise fix this close to the ride's path is on it (the shapes are a little off the tracks)…
  static const _onPathMeters = 100.0;

  /// …and says where the user is between the stops for this long; older (a tunnel), the clock does
  static const _preciseValidity = Duration(seconds: 12);

  /// On board. [GoProgress.stopIndex] is the last stop the vehicle has left, so that "next stop" is only said once
  /// it is really the next one: not while the vehicle pulls in to the one before.
  ///
  /// Where the vehicle is comes from [RideBelief]: every fix weighed against the departures the user may be on, the
  /// clock running them on their times in between (underground): the stops left, how late it is on the ride's times
  /// ([GoProgress.shift]), the alighting stop reached. The fixes saying the user never left (still about the stop), they
  /// are taken back off it, and said so. A precise fix far from the line for a minute is off the way.
  GoProgress _ride(GoProgress progress, GoInput input, LatLng? fix, List<GoAlert> alerts) {
    final ride = steps[progress.step];
    final stops = ride.section.stops;
    // Without the served stops, only the end and the arrival time say where the vehicle is
    final withStops = stops.length >= 2;
    final last = math.max(0, stops.length - 1);
    final now = input.now;
    final accuracy = input.accuracy ?? 0;
    final at = input.fixAt ?? now;
    final precise = fix != null && accuracy <= _preciseAccuracy;
    var current = progress;
    final belief = current.belief?.step == current.step ? current.belief : null;

    // The fixes say the user never left, still about the stop: not on board (principle 4: a guess undone), never
    // silently (the card said "get off in 5 min"): said, with what GO aims at now (`goGlance`)
    if (belief != null && belief.left <= _offBoardAt) {
      final departed = current.departedAt ?? now;
      alerts.add(GoAlert(
        id: '$notBoardedAlert-${current.step}-${departed.millisecondsSinceEpoch ~/ 1000}',
        title: currentL10n.goStillAt(stopName(ride.section.from?.name ?? '')),
      ));
      return GoProgress(
        step: current.step,
        phase: GoPhase.waiting,
        shift: current.shift,
        lastFixAt: current.lastFixAt,
        fired: current.fired,
        stepSince: current.stepSince ?? departed,
        belief: belief,
      );
    }

    // A precise fix on the ride's line: how far along the user is seen (what the map fades); far from it for a minute,
    // off the way (the wrong train, off too early)
    if (fix != null && precise) {
      final projection = ride.line.project(fix, minAlong: math.max(0, (current.preciseAlong ?? 0) - 100));
      if (projection != null && projection.distance < _onPathMeters) {
        final issue = current.issue == GoIssue.offRoute ? null : current.issue;
        current = current.copyWith(
          along: math.max(current.along, projection.along),
          preciseAlong: () => math.max(progress.preciseAlong ?? 0, projection.along),
          preciseAt: () => at,
          offRouteSince: () => null,
          issue: () => issue,
        );
      } else if (projection == null || projection.distance - accuracy > _offLineMeters) {
        current = _offLine(current, now, alerts);
      }
    }

    // Where the vehicle is, as believed: the stops it left (never back: "next stop" doesn't flicker), how late it is
    final along = belief?.along;
    final shiftedArrival = (withStops ? ride.stopTime(last) : ride.section.arrival).add(current.shift);
    if (along != null) {
      final index = withStops ? math.max(current.stopIndex, _stopLeft(ride, along)) : 0;
      final late = now.difference(ride.scheduledAt(along));
      current = current.copyWith(stopIndex: index, shift: Duration(seconds: late.inSeconds.clamp(-1800, 3600)));
    }
    final arrived = belief != null ? belief.alighted >= _alightAt : !now.isBefore(shiftedArrival);

    final alightName = stopName(ride.section.to?.name ?? '');
    final left = withStops ? last - current.stopIndex : 1;
    final seconds = belief?.untilArrival;
    final untilArrival = seconds == null ? shiftedArrival.difference(now) : Duration(milliseconds: (seconds * 1000).round());
    // Get ready once the stop before has been left and the arrival is near (without the stops: two minutes before it)
    if (!arrived && (withStops ? left == 1 && untilArrival <= prepareAhead : untilArrival <= const Duration(minutes: 2))) {
      alerts.add(GoAlert(id: 'prepare-${current.step}', title: currentL10n.alertPrepare, body: currentL10n.goNextStop(alightName)));
    }
    if (arrived) {
      alerts.add(_getOff(current.step));
      return _advance(current.copyWith(stopIndex: last), now, byClock: belief == null || !belief.preciseSince(now.subtract(_noFixDelay)));
    }
    return current;
  }

  /// Off the line this far (m), the fix's accuracy taken off, the user is not on the ride's vehicle
  static const _offLineMeters = 300.0;

  /// The last stop left at [along] meters along [ride]
  static int _stopLeft(GoStep ride, double along) {
    var index = 0;
    for (var k = 0; k < ride.stopAlongs.length - 1; k++) {
      if (ride.stopAlongs[k] + _leftStopMeters <= along) {
        index = k;
      }
    }
    return index;
  }

  /// On board, a precise fix far from the ride's line for a minute: off the way
  GoProgress _offLine(GoProgress progress, DateTime now, List<GoAlert> alerts) {
    final since = progress.offRouteSince ?? now;
    var current = progress.copyWith(offRouteSince: () => since);
    if (now.difference(since) >= const Duration(minutes: 1) && current.issue == null &&
        !current.fired.contains('offroute-${current.step}')) {
      current = current.copyWith(issue: () => GoIssue.offRoute);
      alerts.add(GoAlert(id: 'offroute-${current.step}', title: currentL10n.goOffRoute, body: currentL10n.alertOffRouteBody));
    }
    return current;
  }

  /// Where a precise fix may be on [step] in [phase]: along a move's path, at a ride's stop (or riding it, seen moving),
  /// anywhere near its line on board
  bool _onStep(GoStep step, GoPhase phase, LatLng fix, double accuracy, double speed) {
    final projection = step.line.project(fix);
    final distance = projection?.distance ?? double.infinity;
    return switch (phase) {
      GoPhase.moving => distance <= _onPathMeters + accuracy,
      GoPhase.waiting => step.alongInPlatformZone(fix, accuracy) != null || speed >= _movingSpeed && distance <= _onPathMeters + accuracy,
      GoPhase.onBoard => distance - accuracy <= _offLineMeters,
      GoPhase.arrived => true,
    };
  }

  /// Taken further by the clock, a precise fix sure to be off the step in progress and back on a step the clock got the
  /// user through since the GPS last saw them ([GoProgress.seenStep]): the user is there, never got further (indoors,
  /// a minute of rough positions ended the walk; the user is still at home). On a move, where the fix is along it; at a
  /// ride's stop, waiting for it. The latest such step; never back on board (the ride's belief says when, see [_move]).
  GoProgress? _backToSeen(GoProgress progress, GoInput input, LatLng fix) {
    if (!progress.byClock || progress.phase == GoPhase.arrived) {
      return null;
    }
    final accuracy = input.accuracy ?? 0;
    final current = stepOf(progress);
    if (current == null || _onStep(current, progress.phase, fix, accuracy, input.speed ?? 0)) {
      return null;
    }
    final seen = progress.seenStep ?? math.max(0, progress.step - 1);
    for (var s = math.min(progress.step, steps.length) - 1; s >= seen; s--) {
      final step = steps[s];
      final base = GoProgress(step: s, phase: _phaseOf(s), shift: progress.shift, lastFixAt: progress.lastFixAt, fired: progress.fired);
      if (step.isRide) {
        final moving = (input.speed ?? 0) >= _movingSpeed;
        if (!moving && step.alongInPlatformZone(fix, accuracy) != null) {
          return base;
        }
        continue;
      }
      final projection = step.line.project(fix);
      if (projection != null && projection.distance <= _onPathMeters + accuracy) {
        return base.copyWith(along: projection.along, joined: projection.distance < 80);
      }
    }
    return null;
  }

  /// The step the clock says is going on at [now]: the last one whose (shifted) departure is past
  int _clockStep(GoProgress progress, DateTime now) {
    var clock = 0;
    for (var s = 0; s < steps.length; s++) {
      if (!now.isBefore(steps[s].section.departure.add(progress.shift))) {
        clock = s;
      }
    }
    return clock;
  }

  /// The location back (turned on again, a restart, a long tunnel): [fix] is wherever the user got meanwhile, not
  /// necessarily on the step in progress. On a step further on, of all the journey's that pass by it the one closest to
  /// where the clock is; one back when the step in progress was only reached by the clock. Null when the user is still
  /// on the step in progress; off the way when nowhere near the journey. On a ride, at its stop: whether the user is on
  /// board, and where, is the ride's belief's, the fix weighed against its departures.
  GoProgress? _relocate(GoProgress progress, GoInput input, LatLng fix, List<GoAlert> alerts) {
    final accuracy = input.accuracy ?? 0;
    final reach = _onPathMeters + accuracy;
    final current = stepOf(progress);
    final here = current?.line.project(fix);
    if (here != null && here.distance <= reach) {
      return null;
    }
    final lowest = progress.byClock ? math.max(0, progress.step - 1) : progress.step;
    final clock = _clockStep(progress, input.now);
    (int, PolylineProjection)? best;
    var closest = here?.distance ?? double.infinity;
    for (var s = lowest; s < steps.length; s++) {
      final projection = steps[s].line.project(fix);
      if (projection == null) {
        continue;
      }
      closest = math.min(closest, projection.distance);
      if (s == progress.step || projection.distance > reach) {
        continue;
      }
      if (best == null || (s - clock).abs() < (best.$1 - clock).abs()) {
        best = (s, projection);
      }
    }
    if (best == null) {
      if (closest - accuracy > _offLineMeters && progress.issue == null && !progress.fired.contains('offroute-${progress.step}')) {
        alerts.add(GoAlert(id: 'offroute-${progress.step}', title: currentL10n.goOffRoute, body: currentL10n.alertOffRouteBody));
        return progress.copyWith(issue: () => GoIssue.offRoute, offRouteSince: () => input.now);
      }
      return null;
    }
    final (step, projection) = best;
    final base = GoProgress(step: step, phase: _phaseOf(step), shift: progress.shift, lastFixAt: progress.lastFixAt, fired: progress.fired);
    return steps[step].isRide ? base : base.copyWith(along: projection.along, joined: projection.distance < 80);
  }

  GoProgress _advance(GoProgress progress, DateTime? now, {bool byClock = false}) {
    final next = progress.step + 1;
    if (next >= steps.length) {
      return _arrive(progress, now ?? DateTime.now());
    }
    return GoProgress(
      step: next,
      phase: _phaseOf(next),
      shift: progress.shift,
      lastFixAt: progress.lastFixAt,
      stepSince: now,
      // A walk ended in the station by another way: what is left of the access to the platform waited at
      accessLeft: progress.phase == GoPhase.moving ? progress.accessLeft : null,
      fired: progress.fired,
      byClock: byClock,
      seenStep: byClock ? _seenBefore(progress) : null,
      // What is believed of the ride got off (the user may still be on board) or walked to (they may be on it already)
      belief: progress.belief,
    );
  }

  /// The step the GPS last saw the user on, [progress] being left by the clock
  static int _seenBefore(GoProgress progress) => progress.byClock ? progress.seenStep ?? math.max(0, progress.step - 1) : progress.step;

  GoProgress _arrive(GoProgress progress, DateTime now) => GoProgress(
        step: steps.length,
        phase: GoPhase.arrived,
        shift: progress.shift,
        lastFixAt: progress.lastFixAt,
        fired: progress.fired,
        arrivedAt: now,
      );
}

/// Navitia's walk from where its path ends (a station's entrance) to the stop point, on the platform: the steps after
/// its arrival (`Accédez à Gare Saint-Lazare via rue Intérieure`, 213 m, 226 s); none for a bus stop on the street
int accessSeconds(JourneySection section) {
  final steps = section.steps;
  final arrived = steps.indexWhere((step) => step.length == 0 && step.duration == 0);
  if (arrived < 0) {
    return 0;
  }
  return steps.skip(arrived + 1).fold(0, (sum, step) => sum + step.duration);
}
