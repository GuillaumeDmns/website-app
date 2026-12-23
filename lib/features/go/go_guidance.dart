import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import '../../core/api/models.dart';
import '../../core/utils/geo.dart';
import '../../core/utils/punctuality.dart';
import '../../l10n/l10n.dart';
import '../../core/map/map_overlay.dart';
import 'go_state.dart';
import 'go_tracker.dart';
import '../../core/tracking/departure_identity.dart';

/// A turn ahead on a walk, for turn-by-turn guidance: Navitia's instruction placed along the walking path
@immutable
class Maneuver {
  const Maneuver({required this.walk, required this.meters});

  final WalkStep walk;

  /// From the user to the turn, along the path
  final double meters;

  IconData get icon => turnIcon(walk.direction);

  /// `Tournez à gauche`
  String get label => turnLabel(walk.direction);
}

/// The next turn of the walk [step] after [along] meters on its path, null when none is left (or without
/// instructions). Only real turns count: Navitia also lists going straight on, arriving and entering the station,
/// which tell nothing to do. Where [walkStepAlongs] puts it on the path drawn.
Maneuver? nextManeuver(GoStep step, double along) {
  final walks = step.section.steps;
  if (step.isRide || walks.isEmpty) {
    return null;
  }
  final alongs = walkStepAlongs(step);
  for (final (index, walk) in walks.indexed) {
    if (!_isTurn(walk)) {
      continue;
    }
    final at = alongs[index];
    if (at > along + 3) {
      return Maneuver(walk: walk, meters: at - along);
    }
  }
  return null;
}

/// Turns of at most this many degrees are going straight on
const straightOn = 20;

/// Whether Navitia's instruction [walk] is a turn to make (the first one says where to head from the start: the map
/// shows it)
bool _isTurn(WalkStep walk) => walk.offset > 0 && walk.direction.abs() > straightOn;

/// Where each of Navitia's instructions of the walk [step] starts on its path drawn, in meters along it, in the order
/// of `section.steps`. Navitia's lengths between its turns are the path's, and a turn's `direction` the angle of the
/// path's corner there, but its offsets don't count the way from the start to the street, nor a station's corridors,
/// as drawn (14 m more from 3 Avenue Léon de Bertalot, 150 m less out of Charles de Gaulle - Étoile): scaled to the
/// path, a turn stood tens of meters before its corner. So the offsets are moved by the shift most turns agree with
/// (a corner turning the same way there), one turn alone only near its scaled offset, and each turn is put onto such
/// a corner close by, the instructions after it following it; without any, the offsets scaled to the path.
List<double> walkStepAlongs(GoStep step) => _walkStepAlongs[step] ??= _placeWalkSteps(step);

final _walkStepAlongs = Expando<List<double>>();

/// A corner of the path within this many degrees of an instruction's turn is where it is
const _turnMatch = 30;

/// Turns agree on a shift of the offsets when their corners are within this many meters of it
const _agreeMeters = 10.0;

/// A turn is put onto a corner at most this many meters from where the shifted offsets say
const _snapMeters = 25.0;

List<double> _placeWalkSteps(GoStep step) {
  final walks = step.section.steps;
  final line = step.line;
  if (walks.isEmpty) {
    return const [];
  }
  final total = (step.section.length ?? 0) > 0 ? step.section.length! : walks.last.offset + walks.last.length;
  final scale = total > 0 && line.length > 0 ? line.length / total : 1.0;
  final corners = _corners(line);
  final turns = walks.where(_isTurn).toList();
  bool fits(WalkStep walk, _Corner corner) => _degreesBetween(corner.angle, walk.direction).abs() <= _turnMatch;
  bool agrees(WalkStep walk, double shift) =>
      corners.any((corner) => fits(walk, corner) && (corner.along - walk.offset - shift).abs() <= _agreeMeters);

  // The shift most turns agree with, the closest to the scaled offsets among equals; one turn alone within what the
  // path and Navitia's length differ by
  double? shift;
  var agreeing = 0;
  var fromScaled = double.infinity;
  final reach = _snapMeters + (line.length - total).abs();
  for (final turn in turns) {
    for (final corner in corners) {
      if (!fits(turn, corner)) {
        continue;
      }
      final candidate = corner.along - turn.offset;
      final away = (candidate - turn.offset * (scale - 1)).abs();
      final count = turns.where((other) => agrees(other, candidate)).length;
      if ((count > 1 || away <= reach) && (count > agreeing || count == agreeing && away < fromScaled)) {
        shift = candidate;
        agreeing = count;
        fromScaled = away;
      }
    }
  }

  final alongs = <double>[];
  var previous = 0.0;
  for (final walk in walks) {
    var at = shift == null ? walk.offset * scale : walk.offset + shift;
    if (shift != null && _isTurn(walk)) {
      _Corner? closest;
      for (final corner in corners) {
        final distance = (corner.along - at).abs();
        if (fits(walk, corner) &&
            corner.along > previous &&
            distance <= _snapMeters &&
            (closest == null || distance < (closest.along - at).abs())) {
          closest = corner;
        }
      }
      if (closest != null) {
        at = closest.along;
        shift = at - walk.offset;
      }
    }
    // The first one starts where the path does
    at = walk.offset == 0 ? 0.0 : at.clamp(previous, line.length);
    alongs.add(at);
    previous = at;
  }
  return alongs;
}

/// A corner of a path: [angle] degrees turned there (negative to the left), [along] meters from its start
typedef _Corner = ({double along, double angle});

/// The corners of [line] turning more than going straight on
List<_Corner> _corners(MeasuredPolyline line) {
  final points = line.points;
  final along = line.cumulative;
  final corners = <_Corner>[];
  for (var i = 1; i < points.length - 1; i++) {
    // From and to points a meter away at least: a point given twice turns nowhere
    var before = i - 1;
    while (before > 0 && along[i] - along[before] < 1) {
      before--;
    }
    var after = i + 1;
    while (after < points.length - 1 && along[after] - along[i] < 1) {
      after++;
    }
    if (along[i] - along[before] < 1 || along[after] - along[i] < 1) {
      continue;
    }
    final angle = _degreesBetween(bearingBetween(points[i], points[after]), bearingBetween(points[before], points[i]));
    if (angle.abs() > straightOn) {
      corners.add((along: along[i], angle: angle));
    }
  }
  return corners;
}

/// [a] less [b], from -180 to 180 degrees
double _degreesBetween(num a, num b) => (a - b + 540) % 360 - 180;

/// The arrow of a turn of [direction] degrees (negative to the left)
IconData turnIcon(int direction) => switch (direction) {
      < -135 => Icons.u_turn_left,
      < -60 => Icons.turn_left,
      < -20 => Icons.turn_slight_left,
      <= 20 => Icons.straight,
      <= 60 => Icons.turn_slight_right,
      <= 135 => Icons.turn_right,
      _ => Icons.u_turn_right,
    };

String turnLabel(int direction) => switch (direction) {
      < -135 || > 135 => currentL10n.goTurnBack,
      < -60 => currentL10n.goTurnLeft,
      < -20 => currentL10n.goTurnSlightLeft,
      <= 20 => currentL10n.goStraightOn,
      <= 60 => currentL10n.goTurnSlightRight,
      _ => currentL10n.goTurnRight,
    };

/// The time GO prints for a ride leaving at [departure] ([vehicle] its real time, when known), the same on every card,
/// in the notification and in its sentences: the app's one rule ([shownTime]), the planned time while the real one is
/// less than 2 min off it (12 December, one RER A at 21:58 on its departures card and 21:59 on the next one). What is
/// counted (the minutes left, the time to spare) stays the real time's
DateTime shownDeparture(DateTime departure, Departure? vehicle) =>
    shownTime(departure, vehicle?.aimedTime, delayed: vehicle?.delayed ?? false);

enum MarginLevel {
  /// A minute or more to spare
  ahead,

  /// Less than a minute: walk faster
  hurry,

  /// At this pace, the vehicle leaves before the user gets there
  late,
}

/// Time to spare walking to the next ride: its departure, less now and the walk left at the user's pace
/// ([shown]: that departure as GO prints it, [shownDeparture])
typedef WalkMargin = ({Duration margin, MarginLevel level, DateTime departure, DateTime shown});

/// Usual walking pace when the user's own isn't known yet (m/s)
const defaultWalkSpeed = 1.2;

/// While walking to a ride, how much time the user has to spare; null otherwise
WalkMargin? walkMargin(GoState state, DateTime now) {
  final tracker = state.tracker;
  final progress = state.progress;
  final step = tracker.stepOf(progress);
  if (step == null || step.isRide || progress.phase != GoPhase.moving || progress.step + 1 >= tracker.steps.length) {
    return null;
  }
  final ride = tracker.steps[progress.step + 1];
  if (!ride.isRide) {
    return null;
  }
  final vehicle = state.vehicleStep == progress.step + 1 ? state.vehicle : null;
  final departure = tracker.expectedDeparture(ride, progress, vehicle);
  final speed = movePace(state, step);
  final walk = Duration(seconds: (metersToGo(state) / speed).round());
  final margin = departure.difference(now) - walk;
  final level = margin >= const Duration(minutes: 1)
      ? MarginLevel.ahead
      : margin >= Duration.zero
          ? MarginLevel.hurry
          : MarginLevel.late;
  return (margin: margin, level: level, departure: departure, shown: shownDeparture(departure, vehicle));
}

/// The user's pace on [step] (m/s): measured when known, within what is usual on foot or by bike
double movePace(GoState state, GoStep step) => step.section.kind == SectionKind.bike
    ? (state.walkSpeed ?? 4.2).clamp(2.5, 8.0)
    : (state.walkSpeed ?? defaultWalkSpeed).clamp(0.8, 2.0);

/// Meters left on the move in progress: along the path, at least the straight distance to its end (away from it); out
/// of a ride, before the path is joined (still in the station, its rough positions jumping), along the path only: no
/// "684 m" then "1,1 km" 22 s later (G7)
double metersToGo(GoState state) {
  final step = state.tracker.stepOf(state.progress);
  final end = step?.end;
  final position = state.position;
  final left = state.tracker.metersLeft(state.progress);
  if (goInStation(state)) {
    return left;
  }
  return math.max(left, end == null || position == null ? 0.0 : metersBetween(position, end));
}

/// Off a ride, the move after it not joined yet: still in the station (on the platform, its corridors); its turns are
/// not what to do yet (the way out is)
bool goInStation(GoState state) {
  final progress = state.progress;
  return progress.phase == GoPhase.moving && !progress.joined && progress.step > 0 && progress.step < state.tracker.steps.length &&
      state.tracker.steps[progress.step - 1].isRide;
}

/// When the user arrives, as GO's header and notification say it: on the last moves (no ride left to take) at their
/// pace, as the walk's card counts its minutes; else as the rides say ([GoTracker.eta])
DateTime goEta(GoState state, DateTime now) {
  final step = state.tracker.stepOf(state.progress);
  return state.tracker.eta(
    state.progress,
    state.currentVehicle,
    now: now,
    secondsToGo: step == null || step.isRide ? null : metersToGo(state) / movePace(state, step),
  );
}

/// Seconds of the journey done, by the planned durations of its steps: the steps before the current one, and the
/// share of the current one done: along its path on foot; on board, the time of its stops up to where the vehicle is
/// at [now], between the stop left and the next one too ([GoTracker.betweenStops]: a direct train has no stop for
/// half an hour), at the stop left without [now]
double journeySecondsDone(GoTracker tracker, GoProgress progress, {DateTime? now}) {
  var done = 0.0;
  for (final (index, step) in tracker.steps.indexed) {
    final duration = step.section.duration;
    if (index < progress.step) {
      done += duration;
    } else if (index == progress.step) {
      final fraction = switch (progress.phase) {
        GoPhase.moving => step.line.length == 0 ? 0.0 : progress.along / step.line.length,
        GoPhase.onBoard => _rideShare(tracker, step, progress, now),
        _ => 0.0,
      };
      done += duration * fraction.clamp(0.0, 1.0);
    }
  }
  return done;
}

/// Share of the ride [step] in progress done, by its stops' times
double _rideShare(GoTracker tracker, GoStep step, GoProgress progress, DateTime? now) {
  final last = step.section.stops.length - 1;
  if (last < 1) {
    // Without its stops, the clock alone
    final total = step.section.duration;
    return now == null || total <= 0 ? 0.5 : now.difference(step.section.departure.add(progress.shift)).inSeconds / total;
  }
  if (progress.stopIndex >= last) {
    return 1;
  }
  final total = step.stopTime(last).difference(step.stopTime(0)).inSeconds;
  if (total <= 0) {
    return progress.stopIndex / last;
  }
  final left = step.stopTime(progress.stopIndex);
  final between = now == null ? 0.0 : tracker.betweenStops(progress, now) ?? 0.0;
  final at = left.add(step.stopTime(progress.stopIndex + 1).difference(left) * between);
  return at.difference(step.stopTime(0)).inSeconds / total;
}

/// Share of the journey done (0 to 1), by the planned durations of its steps
double journeyFraction(GoState state) {
  final tracker = state.tracker;
  if (state.progress.phase == GoPhase.arrived) {
    return 1;
  }
  final total = tracker.steps.fold(0, (total, step) => total + step.section.duration);
  return total == 0 ? 0 : (journeySecondsDone(tracker, state.progress) / total).clamp(0.0, 1.0);
}

/// On foot or by bike, the map follows the user with the way ahead up, like Citymapper: a view from above makes
/// little sense when walking. Where the device has a compass, the map turns with it instead (the phone in the hand
/// turns, the map turns). Only for the move in progress, when it is the step shown. After a ride, only once the user
/// is where the move starts: its path joined and [startAlong] meters along it (out of the station): followed close up
/// as the ride ends, on the platform or in the station's corridors, the way out of the building can't be seen.
MapFollow? goFollow(GoState state, int shownStep, {double startAlong = 0}) {
  final progress = state.progress;
  final position = state.position;
  final step = state.tracker.stepOf(progress);
  if (position == null || step == null || step.isRide || progress.phase != GoPhase.moving || shownStep != progress.step) {
    return null;
  }
  final afterRide = progress.step > 0 && state.tracker.steps[progress.step - 1].isRide;
  if (afterRide && (!progress.joined || progress.along < startAlong)) {
    return null;
  }
  // The walk's first meters, the user not on its path yet (at their door): from above, its way seen at once (tilted,
  // the buildings around hid it, G7)
  if (!afterRide && (!progress.joined || progress.along < _overheadFirst)) {
    return MapFollow.overhead(position, user: true);
  }
  // First person on foot and by bike, tilted to see the way ahead; overhead in a car, or in whatever goes faster than
  // the move (followed close up, a vehicle is a blur)
  final firstPerson = !state.inVehicle &&
      switch (step.section.kind) {
        SectionKind.walk || SectionKind.transfer || SectionKind.bike => true,
        _ => false,
      };
  if (!firstPerson) {
    return MapFollow.overhead(position, user: true);
  }
  return MapFollow(
    position: position,
    bearing: step.headingFrom(position, progress.along),
    compass: true,
    pitch: MapFollow.firstPersonPitch,
    user: true,
  );
}

/// A walk's first meters are seen from above (see [goFollow])
const _overheadFirst = 30.0;

/// The user's pace on a move (m/s), from the fixes' speeds while really moving (G9): the device's speed only counts
/// when the position went farther, over [_span] to [_kept], than the two fixes' accuracies together (10 m at least),
/// at a pace not far below that speed. A phone lying on a desk reports a few m/s of GPS noise and stays put: 14 min of walk
/// no longer become 9.
class GoWalkPace {
  /// Over this long at least, the position must have moved
  static const _span = Duration(seconds: 8);

  /// Fixes kept to look back that far
  static const _kept = Duration(seconds: 30);

  final _fixes = <({DateTime at, LatLng position, double accuracy})>[];
  double? _pace;

  /// The pace measured, null until known
  double? get pace => _pace;

  void reset() {
    _fixes.clear();
    _pace = null;
  }

  /// A fix at [position] of [accuracy] (m), [at], the device saying [speed] (m/s, its sure part)
  void add(LatLng position, DateTime at, double accuracy, double? speed) {
    if (accuracy > 30) {
      return;
    }
    _fixes
      ..removeWhere((fix) => at.difference(fix.at) > _kept)
      ..add((at: at, position: position, accuracy: accuracy));
    if (speed == null || speed < 0.5 || speed > 9) {
      return;
    }
    // From the oldest fix kept: over up to 30 s, the accuracies matter less than the way walked
    final earlier = _fixes.first;
    final seconds = at.difference(earlier.at).inMilliseconds / 1000;
    if (seconds < _span.inSeconds) {
      return;
    }
    final moved = metersBetween(earlier.position, position);
    if (moved < math.max(10, earlier.accuracy + accuracy) || moved / seconds < speed / 2) {
      return;
    }
    final pace = _pace;
    _pace = pace == null ? speed : pace + (speed - pace) * 0.2;
  }
}

/// Whether a move is ridden in a vehicle the journey doesn't know of: faster than on foot (4.5 m/s) or by bike (9 m/s)
/// two fixes in a row; back on foot after fifteen slower than 60 % of that (a red light doesn't make a car a walk)
class GoVehicleSpeed {
  int _fast = 0;
  int _slow = 0;
  bool _inVehicle = false;

  bool get inVehicle => _inVehicle;

  /// Faster than this on a move of [kind] (m/s): a vehicle
  static double limitOn(SectionKind kind) => kind == SectionKind.bike ? 9 : 4.5;

  /// A fix's [speed] (the one it is sure of, `sureSpeed`) on a move of [kind]
  bool add(SectionKind kind, double? speed) {
    if (speed == null) {
      return _inVehicle;
    }
    final limit = limitOn(kind);
    if (speed > limit) {
      _fast++;
      _slow = 0;
    } else if (speed < limit * 0.6) {
      _slow++;
      _fast = 0;
    }
    if (_fast >= 2) {
      _inVehicle = true;
    } else if (_slow >= 15) {
      _inVehicle = false;
    }
    return _inVehicle;
  }

  void reset() {
    _fast = 0;
    _slow = 0;
    _inVehicle = false;
  }
}

/// Waiting for [ride]: the map frames where to board, with the user at [position] when they are close to it (on their
/// way in, at the other end of a platform), not the whole ride
List<LatLng> goWaitingFit(GoStep ride, LatLng? position) {
  final start = ride.start;
  if (start == null) {
    return const [];
  }
  return [start, if (position != null && metersBetween(position, start) <= 400) position];
}

/// The departure to take instead of a missed or cancelled one: the next one still to come, not cancelled (for a
/// cancellation, one leaving after the planned time, the cancelled one aside); null when the departures don't say
Ride? replacementRide(List<Ride> rides, GoIssue issue, DateTime planned, DateTime now) => rides
    .where((ride) => ride.departure.time.isAfter(now) && ride.departure.cancelled != true)
    .where((ride) => issue != GoIssue.cancelled || ride.departure.time.isAfter(planned.add(const Duration(seconds: 30))))
    .firstOrNull;

/// How early the user must be on the platform for a departure to count as one they can catch (principle 7): better the
/// next one than one missed by a few seconds
const catchMargin = Duration(seconds: 45);

/// The departure aimed at is kept while the user gets onto the platform at least that long before it leaves: aimed at
/// with [catchMargin] to spare, it is not swapped for the next one as soon as the estimate moves by a few seconds (the
/// GPS along the walk wobbles by ±20 s: Saint-Lazare, 8 December, the 18:59 aimed at, then the 19:05 a second later,
/// then the 18:59 again)
const keepMargin = Duration(seconds: 15);

/// Where a ride's vehicle gets to the alighting stop: its arrival as the API gives it, else its last stop's time
DateTime? rideArrival(Ride ride) => ride.arrivalAt ?? ride.stops.lastOrNull?.time;

/// The departure GO aims at for a ride the user isn't on yet, given when they get onto its platform ([platformAt],
/// see [readyAtRide]): principle 7 of `docs/go-tracking.md`. Of the departures they can catch, those leaving
/// [catchMargin] after it ([current], already aimed at, [keepMargin]; none once on the platform, [onPlatform]: the one
/// there is tried), the one arriving first
/// (the earlier of two arriving together): the user at their next connection as early as can be, a direct train never
/// swapped for a stopping one leaving first; on the platform, one the real time says is there counts, its time past or
/// not. [current] when [held] (the user's own choice) until it leaves ([now]: the
/// "hurry" alert says when it is tight); on the platform, when it just left (the user may be on it); without any to
/// catch, the one aimed at stays.
Ride? targetRide(List<Ride> rides, DateTime platformAt, DateTime now, {Ride? current, bool held = false, bool onPlatform = false}) {
  final kept = current == null ? null : rides.where((ride) => sameDeparture(ride, current)).firstOrNull;
  if (held && kept != null && kept.departure.cancelled != true && !kept.departure.time.isBefore(now)) {
    return kept;
  }
  // On the platform, the one aimed at that just left may be the one the user is on: kept until they are seen on board
  // or it is missed (`GoTracker._wait`, `GoController._replaceMissed`)
  if (onPlatform && kept != null && kept.departure.time.isBefore(platformAt)) {
    return kept;
  }
  final from = onPlatform ? platformAt : platformAt.add(catchMargin);
  // The one aimed at: kept while possibly caught, another one aimed at only when surely caught (nothing flickers at the
  // limit)
  final keptFrom = onPlatform ? platformAt : platformAt.add(keepMargin);
  Ride? best;
  DateTime? bestArrival;
  for (final ride in rides) {
    final arrival = rideArrival(ride);
    // On the platform, a train the real time says is there is caught, whatever its time says (a late one's stale time:
    // the one at the platform is tried, G5)
    final there = onPlatform && ride.departure.atStop == true && !ride.departure.departed;
    final limit = kept != null && sameDeparture(ride, kept) ? keptFrom : from;
    if (arrival == null || ride.departure.cancelled == true || ride.departure.time.isBefore(limit) && !there) {
      continue;
    }
    if (best == null || arrival.isBefore(bestArrival!) || arrival == bestArrival && ride.departure.time.isBefore(best.departure.time)) {
      best = ride;
      bestArrival = arrival;
    }
  }
  return best ?? kept;
}

/// The departures of the ride [step] GO can't have the user catch (principle 7): those leaving before [readyAtRide]
/// plus [catchMargin] (on its platform, before now), but one the real time says is at the platform; the departures card
/// fades them (G5). The one aimed at, kept while possibly caught ([keepMargin]), is not faded.
DateTime catchableFrom(GoState state, int step, DateTime now) {
  final ready = readyAtRide(state, step, now);
  if (!ready.isAfter(now)) {
    return now;
  }
  final from = ready.add(catchMargin);
  final aimed = state.vehicleStep == step ? state.vehicle : null;
  return aimed != null && aimed.time.isBefore(from) && !aimed.time.isBefore(ready.add(keepMargin)) ? aimed.time : from;
}

/// When the user gets onto the platform of the ride [step], from where they are at [now] (principle 7): the walk left
/// to the end of its path (a station's entrance) at the walking speed set in the app ([WalkingSpeed.metersPerSecond],
/// the one Navitia planned it at, never one measured: a user standing at their door walks at no pace), plus Navitia's
/// access from there to the platform ([accessSeconds]); the moves after it at their planned durations (access
/// included), a ride on or waited for at its arrival as the API gives it. The user off the walk's path (another street,
/// another entrance): the shorter of rejoining the path ([GoTracker.walkLeft]) and their own way toward the stop
/// ([GoTracker.ownWaySeconds]). Waiting at its stop: the access left since the walk ended there ([GoProgress.stepSince]), else
/// now.
DateTime readyAtRide(GoState state, int step, DateTime now) {
  final tracker = state.tracker;
  final progress = state.progress;
  var at = now;
  // Started away from where the journey starts (G8): the walk there first, the straight way a third longer, at the
  // walking speed set in the app
  final position = state.position;
  final toStart = progress.away && position != null ? tracker.toStart(position, progress) : null;
  if (toStart != null) {
    at = at.add(Duration(seconds: (toStart * 1.3 / state.request.walkingSpeed.metersPerSecond).round()));
  }
  if (progress.step == step && progress.phase == GoPhase.waiting) {
    final onPlatform = tracker.onPlatformAt(progress);
    return onPlatform != null && onPlatform.isAfter(at) ? onPlatform : at;
  }
  for (var i = progress.step; i < step && i < tracker.steps.length; i++) {
    final move = tracker.steps[i];
    if (move.isRide) {
      // On board, or still to board: it gets there when the API says, never before now
      final arrival = move.section.arrival;
      at = arrival.isAfter(at) ? arrival : at;
    } else if (i == progress.step && progress.phase == GoPhase.moving) {
      final pace = move.section.kind == SectionKind.bike ? movePace(state, move) : state.request.walkingSpeed.metersPerSecond;
      // Off its path, the user's own way there: back to the path ([GoTracker.walkLeft]), or toward the stop
      // ([GoTracker.ownWaySeconds]), whichever is shorter; started away from the journey, the walk there is counted
      // above
      final meters = progress.away ? state.tracker.metersLeft(progress) : state.tracker.walkLeft(progress, position);
      var seconds = meters / pace + accessSeconds(move.section);
      final next = i + 1 < tracker.steps.length ? tracker.steps[i + 1] : null;
      final own = progress.away || next == null || !next.isRide ? null : tracker.ownWaySeconds(progress, position, pace);
      if (own != null) {
        seconds = math.min(seconds, own);
      }
      at = at.add(Duration(milliseconds: (seconds * 1000).round()));
    } else {
      at = at.add(Duration(seconds: move.section.duration));
    }
  }
  return at;
}

