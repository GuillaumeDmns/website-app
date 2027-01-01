import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import '../../core/api/models.dart';
import '../../core/tracking/departure_hypothesis.dart';
import '../../core/tracking/fix_likelihood.dart';
import '../../core/tracking/position_fix.dart';
import '../../core/tracking/probability.dart';
import '../../core/tracking/vehicle_profile.dart';
import '../../core/utils/geo.dart';
import 'line_way.dart';

/// A vehicle the real time doesn't give (not asked yet, or missing from it): one every so often (s) on each way, keeping
/// loosely to the usual pace of its mode (a direct one runs through stops), its variance growing this much per second
const _unlistedEvery = 600.0;
const _unlistedDrift = 14.0;

/// Once a line's vehicles are known, one they don't give is this much less likely
const _unlistedWeight = 0.1;

/// Not left yet, a vehicle leaving this long (s) after the search started is e times less likely the user's than one
/// leaving then: seated in a train, it is seldom one for later
const _timeScale = 300.0;

/// The user sits somewhere in their vehicle and stays there, its stop's point anywhere along the platform: a little more
/// than its length, cut in stretches of this (m), each weighed on its own
const _seatMeters = 120.0;
const _seatSpan = 1.3;

/// Not in a vehicle of the lines given: on foot or staying put (m/s), or in something else on the road (a car, a bus)
const _footSpeed = 1.4;
const _roadSpeed = 10.0;

/// Rough fixes closer in time than this (s) say partly the same thing: the same cell tower, the same error. Longer than for
/// the GPS's: with no journey to go by, a few of them in a row had the train beside said for sure (on the traces, the same
/// from 10 to 25 s)
const _roughIndependent = 15.0;

/// A vehicle is weighed when its times have it within this (m) of the user, as late or early as it may be
const _reach = 2500.0;
const _lateAtMost = Duration(minutes: 5);
const _aheadAtMost = Duration(minutes: 1);

/// The fixes kept to weigh a vehicle received later by all that was seen
const _maxFixes = 120;

/// A vehicle given again keeps what was believed of it, on the run it was weighed on, while its times there moved by less
/// than this (s) at every stop it still has (a vehicle drifts as much from its times in a minute, `departure_hypothesis`),
/// and while that run goes on for at least [_keptAhead]: else every fix since the search started weighs it again
const _keptWithin = 15.0;
const _keptAhead = Duration(minutes: 3);

/// Said without asking the user: at least this likely. More than GO needs to follow a departure (it has the user's
/// journey to go by, and the next fixes set it right silently): here a wrong one is the answer given
const _sure = 0.9;

/// The vehicles of a line and when they were fetched, as `/lines/{id}/vehicles` gives them
@immutable
class GivenVehicles {
  const GivenVehicles({required this.lineId, required this.vehicles, required this.fetchedAt});

  final String lineId;
  final List<Vehicle> vehicles;
  final DateTime fetchedAt;
}

/// A vehicle the user may be in
@immutable
class OnBoardGuess {
  const OnBoardGuess({required this.way, required this.probability, this.vehicle, this.fetchedAt, this.along, this.waiting = false});

  /// The line, its direction and where it goes
  final LineWay way;

  /// Which one, as last given by the real time; null: a vehicle of the line, which one not known
  final Vehicle? vehicle;

  /// When [vehicle] was where it says
  final DateTime? fetchedAt;
  final double probability;

  /// Where the user is along [way]'s path (m), about
  final double? along;

  /// It has most likely not left the stop its trip starts at yet
  final bool waiting;
}

/// Which vehicle the user is in, found from the fixes without a journey: no line, no stop, no departure known at first.
/// The same model as GO's belief of a ride (`RideBelief`, `docs/go-tracking.md` §3; what a fix says, when a vehicle
/// leaves and where it has got to are shared, `core/tracking`), over other hypotheses:
/// - one per vehicle the real time gives on the lines around, on the way it runs;
/// - on each way of these lines, a vehicle it doesn't give, anywhere along it at the usual pace of its mode: alone, they
///   tell the line and its direction before any vehicle is known;
/// - none of them: on foot, or on the road.
/// Nothing in it knows a mode but by what `core/tracking` says of it (length, pace, time at a stop), so any line with a
/// path can be looked for: which modes are is the caller's choice. Nothing is decided on a single fix, and a vehicle
/// received late is weighed by every fix since the search started.
@immutable
class OnBoardBelief {
  OnBoardBelief._({
    required this.prior,
    required this._ways,
    required this._given,
    required this._fixes,
    required this._vehicles,
    required this._foot,
    required this._road,
    required this._shares,
    required this.onFoot,
    required this._runs,
    this.time,
  });

  /// Nothing seen yet. [prior]: how likely the user is in a vehicle where a line passes, before they are seen moving
  /// (high when they say so, low when nobody asked)
  OnBoardBelief.start({required double prior})
      : this._(prior: prior, ways: const [], given: const [], fixes: const [], vehicles: const [], foot: 0, road: 0, shares: const [], onFoot: 1, runs: const {});

  /// Nothing seen yet, as [start]: the runs of the vehicles kept to be made again (a search made anew from the last fixes)
  OnBoardBelief anew() =>
      OnBoardBelief._(prior: prior, ways: const [], given: const [], fixes: const [], vehicles: const [], foot: 0, road: 0, shares: const [], onFoot: 1, runs: _runs);

  final double prior;

  /// When it was last brought up to date
  final DateTime? time;

  final List<LineWay> _ways;
  final List<GivenVehicles> _given;

  /// The fixes taken in, the first one when the search started
  final List<PositionFix> _fixes;
  final List<_Vehicle> _vehicles;

  /// The runs of the vehicles weighed, by vehicle as the real time gave it on its way ([_Run])
  final Map<Object, _Run> _runs;

  /// What the fixes said of the user on foot, and on the road (log likelihood)
  final double _foot;
  final double _road;

  /// How likely each vehicle is the user's
  final List<double> _shares;

  /// How likely the user is on foot, or staying put (the rest of [elsewhere]: on the road)
  final double onFoot;

  /// The fixes taken in so far
  List<PositionFix> get fixes => _fixes;

  /// It was brought up to date with these [ways] and [vehicles] (the same lists)
  bool knows(List<LineWay> ways, List<GivenVehicles> vehicles) => identical(ways, _ways) && identical(vehicles, _given);

  /// How likely the user is in none of the vehicles
  double get elsewhere {
    var sum = 0.0;
    for (final share in _shares) {
      sum += share;
    }
    return _fixes.isEmpty ? 1 : (1 - sum).clamp(0.0, 1.0);
  }

  /// How likely the user is in a vehicle that left: not seated in one still at the platform, nor waiting there for it
  double get aboard {
    var sum = 0.0;
    for (final (index, vehicle) in _vehicles.indexed) {
      sum += _shares[index] * (1 - vehicle.state.at);
    }
    return sum.clamp(0.0, 1.0);
  }

  /// The vehicles the user may be in, the likeliest first, each once: which one when the real time gives it, else its
  /// line and direction
  late final List<OnBoardGuess> guesses = _guesses();

  List<OnBoardGuess> _guesses() {
    final groups = <List<int>>[];
    for (var i = 0; i < _vehicles.length; i++) {
      final group = groups.where((group) => _vehicles[group.first].sameAs(_vehicles[i])).firstOrNull;
      group == null ? groups.add([i]) : group.add(i);
    }
    return [for (final group in groups) _guess(group)]..sort((a, b) => b.probability.compareTo(a.probability));
  }

  OnBoardGuess _guess(List<int> group) {
    var probability = 0.0;
    var waiting = 0.0;
    var best = group.first;
    for (final i in group) {
      probability += _shares[i];
      waiting += _shares[i] * _vehicles[i].state.at;
      if (_shares[i] > _shares[best]) {
        best = i;
      }
    }
    final vehicle = _vehicles[best];
    return OnBoardGuess(
      way: vehicle.way,
      vehicle: vehicle.given,
      fetchedAt: vehicle.fetchedAt,
      probability: probability,
      along: vehicle.along,
      waiting: probability > 0 && waiting > probability / 2,
    );
  }

  /// The lines the user may be on, with their direction, whichever the vehicle, the likeliest first ([OnBoardGuess.way]
  /// the likeliest of their ways)
  late final List<OnBoardGuess> lines = _lines();

  List<OnBoardGuess> _lines() {
    final found = <(String, int), OnBoardGuess>{};
    for (final guess in guesses) {
      final key = (guess.way.line.id, guess.way.direction);
      final known = found[key];
      found[key] = OnBoardGuess(
        way: known?.way ?? guess.way,
        probability: (known?.probability ?? 0) + guess.probability,
        along: known?.along ?? guess.along,
      );
    }
    return found.values.toList()..sort((a, b) => b.probability.compareTo(a.probability));
  }

  /// The vehicle the user is surely in, null while another one (or none) may well be it
  OnBoardGuess? get sure {
    final first = guesses.firstOrNull;
    return first != null && first.vehicle != null && first.probability >= _sure ? first : null;
  }

  /// Brought up to [now] with [fix] when it is a new one, the [ways] of the lines around and their [vehicles] as the real
  /// time last gave them; the same lists given again are the same ways and vehicles
  OnBoardBelief next(DateTime now, {PositionFix? fix, List<LineWay>? ways, List<GivenVehicles>? vehicles}) {
    final last = _fixes.lastOrNull;
    final fresh = fix != null && now.difference(fix.at) <= freshFixFor && fix.accuracy <= uselessAccuracy && (last == null || fix.at.isAfter(last.at));
    final fixes = !fresh ? _fixes : [..._fixes.skip(_fixes.length >= _maxFixes ? 1 : 0), fix];
    final nextWays = ways ?? _ways;
    final nextGiven = vehicles ?? _given;
    if (fixes.isEmpty) {
      return OnBoardBelief._(
          prior: prior, time: now, ways: nextWays, given: nextGiven, fixes: fixes, vehicles: const [], foot: 0, road: 0, shares: const [], onFoot: 1, runs: _runs);
    }

    // The vehicles as before, brought up to now; those just given (or given again) by every fix since the start
    final (wanted, runs) = identical(nextWays, _ways) && identical(nextGiven, _given) ? (_vehicles, _runs) : _wanted(nextWays, nextGiven, fixes, now);
    final places = _Places(fixes);
    final weighed = [
      for (final vehicle in wanted)
        vehicle.upTo(now, places, vehicle.seen == 0 ? 0 : fixes.length - (fresh ? 1 : 0)),
    ];

    var foot = _foot;
    var road = _road;
    if (fresh) {
      final (onFoot, onRoad) = _elsewhere(fix, last);
      foot += onFoot;
      road += onRoad;
    }
    final (shares, onFoot) = _sharesOf(weighed, foot, road, fixes.first.at);
    return OnBoardBelief._(
      prior: prior,
      time: now,
      ways: nextWays,
      given: nextGiven,
      fixes: fixes,
      vehicles: weighed,
      foot: foot,
      road: road,
      shares: shares,
      onFoot: onFoot,
      runs: runs,
    );
  }

  /// The vehicles of [ways], those [given] by the real time and the ones it doesn't, those known kept as they are, and
  /// their runs
  (List<_Vehicle>, Map<Object, _Run>) _wanted(List<LineWay> ways, List<GivenVehicles> given, List<PositionFix> fixes, DateTime now) {
    final since = fixes.first.at;
    final here = {for (final way in ways) way: way.path.line.project(fixes.last.position)?.along ?? 0};
    final vehicles = <_Vehicle>[];
    final runs = <Object, _Run>{};
    _Run runOf(Object key, _Run Function() made) => runs[key] ??= _runs[key] ?? made();
    // A vehicle given again whose run is kept: the run its hypotheses were weighed on
    final before = <_Run, _Run>{};
    final known = <String>{};
    for (final line in given) {
      for (final vehicle in line.vehicles) {
        for (final way in ways) {
          final run = way.line.id == line.lineId ? way.runOf(vehicle, line.fetchedAt) : null;
          if (run == null) {
            continue;
          }
          known.add(line.lineId);
          // Most of a line's vehicles are nowhere near: not weighed at all
          if (way.passes(run, here[way]!, since.subtract(_lateAtMost), now.add(_aheadAtMost), _reach)) {
            final made = runOf((way, vehicle, line.fetchedAt), () {
              final kept = _runs.values.where((other) => identical(other.way, way) && other.given?.id == vehicle.id && other.keeps(run, now)).firstOrNull;
              if (kept == null) {
                return _Run(way, run, given: vehicle, fetchedAt: line.fetchedAt);
              }
              final again = kept.again(vehicle, line.fetchedAt);
              before[again] = kept;
              return again;
            });
            for (final seat in _seatsOf(way.line.mode)) {
              final known = _vehicles.where((other) => (identical(other.run, made) || identical(other.run, before[made])) && other.seat == seat).firstOrNull;
              vehicles.add(known?.on(made) ?? _Vehicle.of(made, seat: seat, weight: 1, since: since));
            }
          }
        }
      }
    }
    for (final way in ways) {
      final branches = ways.where((other) => other.line.id == way.line.id && other.direction == way.direction).length;
      final weight = (known.contains(way.line.id) ? _unlistedWeight : 1) / branches;
      final made = runOf(way, () => _Run(way, way.usualRide));
      for (final seat in _seatsOf(way.line.mode)) {
        vehicles.add(_vehicles.where((other) => identical(other.run, made) && other.seat == seat).firstOrNull?.weighing(weight) ??
            _Vehicle.of(made, seat: seat, weight: weight, since: since));
      }
    }
    return (vehicles, runs);
  }

  /// What [fix] says of the user on foot and on the road, from where the one before had them
  static (double, double) _elsewhere(PositionFix fix, PositionFix? before) {
    if (before == null) {
      return (0, 0);
    }
    final seen = FixLikelihood(fix);
    final weight = _weightOf(fix, before.at);
    final seconds = fix.at.difference(before.at).inMilliseconds / 1000;
    final moved = metersBetween(before.position, fix.position);
    double place(double speed, bool wide) {
      final error = math.sqrt(before.accuracy * before.accuracy + speed * speed * seconds * seconds);
      final sigma = seen.sigma(error, wide);
      return math.exp(-moved * moved / (2 * sigma * sigma)) / (2 * math.pi * sigma * sigma);
    }

    final foot = seen.robust((wide) => place(_footSpeed, wide), null) + seen.floor;
    final road = 0.7 * seen.robust((wide) => place(_roadSpeed, wide), VehicleMotion.running) +
        0.3 * seen.robust((wide) => place(_roadSpeed, wide), VehicleMotion.standing) +
        seen.floor;
    return (weight * math.log(foot), weight * math.log(road));
  }

  /// How likely each of [vehicles] is the user's, and that they are on foot
  (List<double>, double) _sharesOf(List<_Vehicle> vehicles, double foot, double road, DateTime since) {
    if (vehicles.isEmpty) {
      final top = math.max(foot, road);
      return (const [], math.exp(foot - top) / (math.exp(foot - top) + math.exp(road - top)));
    }
    // Where a line passes right by the first fix, one of its vehicles is as likely as [prior] says, against being there
    // by any other means
    final there = runCell / _unlistedEvery * FixLikelihood(_first(vehicles)).offLine(0) / (cruisingSpeedOf(vehicles.first.way.line.mode) * runCell);
    final none = math.log(there * (1 - prior) / prior / 2);
    final logs = [for (final vehicle in vehicles) vehicle.logWeight(since) + vehicle.state.log];
    final top = [none + foot, none + road, ...logs].reduce(math.max);
    final weights = [for (final log in logs) math.exp(log - top)];
    var total = math.exp(none + foot - top) + math.exp(none + road - top);
    for (final weight in weights) {
      total += weight;
    }
    return ([for (final weight in weights) weight / total], math.exp(none + foot - top) / total);
  }

  static PositionFix _first(List<_Vehicle> vehicles) => vehicles.first.first!;

  /// Where the user may sit in a vehicle of [mode], meters from its stop's point along the platform
  static List<double> _seatsOf(TransportMode mode) {
    final span = vehicleLengthOf(mode) * _seatSpan;
    final count = math.max(1, (span / _seatMeters).round());
    return [for (var i = 0; i < count; i++) ((i + 0.5) / count - 0.5) * span];
  }

  static double _seatLengthOf(TransportMode mode) => vehicleLengthOf(mode) * _seatSpan / _seatsOf(mode).length;

  @override
  String toString() => 'elsewhere ${(elsewhere * 100).round()}% ${[
        for (final guess in guesses)
          if (guess.probability >= 0.01)
            '${guess.way.line.name}>${guess.way.branch.headsign} ${guess.vehicle == null ? 'any' : guess.vehicle!.name ?? guess.vehicle!.id}'
                ':${(guess.probability * 100).round()}%',
      ].join(' ')}';
}

/// How much [fix] weighs after the one given at [previous]
double _weightOf(PositionFix fix, DateTime? previous) =>
    fix.precise ? fixWeight(fix.at, previous) : fixWeight(fix.at, previous, independent: _roughIndependent);

/// Where each fix falls on each way, worked out once for all its vehicles
class _Places {
  _Places(this.fixes);

  final List<PositionFix> fixes;
  late final _seen = [for (final fix in fixes) FixLikelihood(fix)];
  final _on = <(LineWay, int), (double, InVehicle)>{};

  FixLikelihood seen(int index) => _seen[index];

  /// How far along [way] the fix of [index] is, and how likely it is in one of its vehicles wherever they are
  (double, InVehicle) on(LineWay way, int index) => _on[(way, index)] ??= () {
        final projection = way.path.line.project(fixes[index].position);
        return (projection?.along ?? 0, _seen[index].inVehicles(off: projection?.distance ?? 1e6, length: OnBoardBelief._seatLengthOf(way.line.mode)));
      }();
}

/// What the hypotheses of a vehicle share, whatever the seat and whatever was seen: its way, its run and where it is at
/// each moment of it. Made once per vehicle as the real time gave it, kept from one belief to the next (a search made
/// anew included) as long as it is wanted
class _Run {
  _Run._(this.way, this.ride, this.profile, this.alongs, this.motions, {this.given, this.fetchedAt});

  factory _Run(LineWay way, Ride ride, {Vehicle? given, DateTime? fetchedAt}) {
    final ends = [for (final stop in [ride.stops.first, ride.stops.last]) way.path.line.project(LatLng(stop.lat, stop.lon))?.along ?? 0];
    final profile = VehicleProfile.of(ride, line: way.path.line, boarding: ends.first, alighting: ends.last, mode: way.line.mode,
        planned: ride.arrivalAt?.difference(ride.departure.time) ?? Duration.zero);
    return _Run._(
      way,
      ride,
      profile,
      [for (var i = 0; i < profile.cells; i++) profile.alongAt((i + 0.5) * runCell)],
      [for (var i = 0; i < profile.cells; i++) profile.motionAt((i + 0.5) * runCell)],
      given: given,
      fetchedAt: fetchedAt,
    );
  }

  final LineWay way;
  final Ride ride;

  /// Which one, as the real time gave it; null for one it doesn't give
  final Vehicle? given;
  final DateTime? fetchedAt;

  final VehicleProfile profile;

  /// Where its stop's point is, and what it does, in each cell of its run
  final List<double> alongs;
  final List<VehicleMotion> motions;

  /// The same run, its vehicle as the real time gave it again ([keeps])
  _Run again(Vehicle given, DateTime fetchedAt) => _Run._(way, ride, profile, alongs, motions, given: given, fetchedAt: fetchedAt);

  /// [other], the run of its vehicle as given again, is this one for what the fixes may tell: at every stop of [other]
  /// within this one, within [_keptWithin] of its time, and this one still going on for a while at [now]
  bool keeps(Ride other, DateTime now) {
    final end = ride.stops.last.time!;
    if (end.isBefore(now.add(_keptAhead))) {
      return false;
    }
    for (final stop in other.stops) {
      final time = stop.time!;
      if (time.isBefore(ride.stops.first.time!) || time.isAfter(end)) {
        continue;
      }
      final same = ride.stops.where((mine) => mine.lat == stop.lat && mine.lon == stop.lon).firstOrNull;
      if (same == null || (same.time!.difference(time).inMilliseconds / 1000).abs() > _keptWithin) {
        return false;
      }
    }
    return true;
  }

  /// When it left the first stop of its run ([LineWay.runOf])
  DateTime? get departs => given == null ? null : ride.departure.time;

  /// What is believed of it before any fix, the search started at [since] (every seat starts so)
  DepartureHypothesis startingAt(DateTime since) {
    if (given == null) {
      return _running ??= DepartureHypothesis.running(ride, profile, every: _unlistedEvery, drift: _unlistedDrift);
    }
    final starting = _starting;
    if (starting != null && starting.$1 == since) {
      return starting.$2;
    }
    final state = DepartureHypothesis.leaving(ride, since, 0).fit(profile);
    _starting = (since, state);
    return state;
  }

  DepartureHypothesis? _running;
  (DateTime, DepartureHypothesis)? _starting;
}

/// A vehicle the user may be in, seated [seat] m from its stops' points, and what is believed of it
@immutable
class _Vehicle {
  const _Vehicle._({
    required this.run,
    required this.seat,
    required this.weight,
    required this.state,
    required this.time,
    this.seen = 0,
    this.first,
  });

  _Vehicle.of(_Run run, {required double seat, required double weight, required DateTime since})
      : this._(run: run, seat: seat, weight: weight, state: run.startingAt(since), time: since);

  final _Run run;
  final double seat;

  LineWay get way => run.way;
  Vehicle? get given => run.given;
  DateTime? get fetchedAt => run.fetchedAt;
  DateTime? get departs => run.departs;
  List<double> get _alongs => run.alongs;
  List<VehicleMotion> get _motions => run.motions;
  VehicleProfile get _profile => run.profile;

  /// How much likelier than another vehicle it is the user's before anything is seen
  final double weight;
  final DepartureHypothesis state;

  /// When [state] was last brought up to date, how many fixes it was weighed by, and the first one
  final DateTime time;
  final int seen;
  final PositionFix? first;

  bool sameAs(_Vehicle other) =>
      way.line.id == other.way.line.id &&
      (given == null || other.given == null
          ? given == null && other.given == null && (way.direction == other.way.direction || way.branch.headsign == other.way.branch.headsign)
          : given!.id == other.given!.id);

  double logWeight(DateTime since) {
    final wait = departs == null ? 0.0 : math.max(0.0, departs!.difference(since).inSeconds.toDouble());
    return math.log(weight / OnBoardBelief._seatsOf(way.line.mode).length) - wait / _timeScale;
  }

  _Vehicle weighing(double weight) => _with(state, time, seen, first, weight);

  /// The same, its vehicle as the real time gave it again on the same run ([_Run.again])
  _Vehicle on(_Run run) => identical(run, this.run) ? this : _Vehicle._(run: run, seat: seat, weight: weight, state: state, time: time, seen: seen, first: first);

  _Vehicle _with(DepartureHypothesis state, DateTime time, int seen, PositionFix? first, [double? weight]) =>
      _Vehicle._(run: run, seat: seat, weight: weight ?? this.weight, state: state, time: time, seen: seen, first: first);

  /// Weighed by the fixes of [places] from the index [from] on, then run on to [now]
  _Vehicle upTo(DateTime now, _Places places, int from) {
    var state = this.state;
    var time = this.time;
    var seen = this.seen;
    void run(DateTime to) {
      if (to.isAfter(time)) {
        state = state.forward(_profile, time, to);
        time = to;
      }
    }

    for (var i = from; i < places.fixes.length; i++) {
      final fix = places.fixes[i];
      run(fix.at);
      state = _weighed(state, places, i, seen == 0 ? 1 : _weightOf(fix, places.fixes[i - 1].at));
      seen++;
    }
    run(now);
    return _with(state, time, seen, first ?? places.fixes.first);
  }

  DepartureHypothesis _weighed(DepartureHypothesis state, _Places places, int index, double weight) {
    final (along, inVehicle) = places.on(way, index);
    final fix = places.seen(index);
    double there(double vehicle, VehicleMotion motion) => inVehicle.at(motion, along: along, vehicle: vehicle + seat);
    final likelihoods = Float64List(state.run.length);
    for (var i = 0; i < likelihoods.length; i++) {
      // Where it surely isn't, not worth working out
      likelihoods[i] = state.run[i] < tinyProbability ? fix.floor : there(_alongs[i], _motions[i]);
    }
    final weighed = state.weighed(likelihoods, there(_profile.alongAt(0), VehicleMotion.standing), there(_profile.alighting, VehicleMotion.standing), weight);
    // ... and forgotten: the clock then only runs on the cells it may be in, a few dozen of hundreds once the fixes have
    // spoken (on a run of its own, just made: one may be shared by every seat, and by the beliefs before)
    if (!identical(weighed, state)) {
      final run = weighed.run;
      for (var i = 0; i < run.length; i++) {
        if (run[i] < tinyProbability) {
          run[i] = 0;
        }
      }
    }
    return weighed;
  }

  /// Where the user is along [way], the median of where it may be
  double? get along {
    final places = [(_profile.alongAt(0) + seat, state.at), for (final (i, mass) in state.run.indexed) (_alongs[i] + seat, mass), (_profile.alighting + seat, state.end)]
      ..sort((a, b) => a.$1.compareTo(b.$1));
    var total = 0.0;
    for (final (_, mass) in places) {
      total += mass;
    }
    var sum = 0.0;
    for (final (along, mass) in places) {
      sum += mass;
      if (sum >= total / 2 && total > 0) {
        return along.clamp(0.0, way.path.line.length);
      }
    }
    return null;
  }
}
