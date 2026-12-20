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

/// Said without asking the user: at least this likely. More than GO needs to follow a departure (it has the user's
/// journey to go by, and the next fixes set it right silently): here a wrong one is the answer given
const _sure = 0.9;

/// The vehicles of a line and when they were fetched, as `/lines/{id}/vehicles` gives them
@immutable
class LineVehicles {
  const LineVehicles({required this.lineId, required this.vehicles, required this.fetchedAt});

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
  const OnBoardBelief._({
    required this.prior,
    required this._ways,
    required this._given,
    required this._fixes,
    required this._vehicles,
    required this._foot,
    required this._road,
    required this._shares,
    required this.onFoot,
    this.time,
  });

  /// Nothing seen yet. [prior]: how likely the user is in a vehicle where a line passes, before they are seen moving
  /// (high when they say so, low when nobody asked)
  const OnBoardBelief.start({required double prior})
      : this._(prior: prior, ways: const [], given: const [], fixes: const [], vehicles: const [], foot: 0, road: 0, shares: const [], onFoot: 1);

  final double prior;

  /// When it was last brought up to date
  final DateTime? time;

  final List<LineWay> _ways;
  final List<LineVehicles> _given;

  /// The fixes taken in, the first one when the search started
  final List<PositionFix> _fixes;
  final List<_Vehicle> _vehicles;

  /// What the fixes said of the user on foot, and on the road (log likelihood)
  final double _foot;
  final double _road;

  /// How likely each vehicle is the user's
  final List<double> _shares;

  /// How likely the user is on foot, or staying put (the rest of [elsewhere]: on the road)
  final double onFoot;

  /// The fixes taken in so far
  List<PositionFix> get fixes => _fixes;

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
  List<OnBoardGuess> get guesses {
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
  List<OnBoardGuess> get lines {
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
  OnBoardBelief next(DateTime now, {PositionFix? fix, List<LineWay>? ways, List<LineVehicles>? vehicles}) {
    final last = _fixes.lastOrNull;
    final fresh = fix != null && now.difference(fix.at) <= freshFixFor && fix.accuracy <= uselessAccuracy && (last == null || fix.at.isAfter(last.at));
    final fixes = !fresh ? _fixes : [..._fixes.skip(_fixes.length >= _maxFixes ? 1 : 0), fix];
    final nextWays = ways ?? _ways;
    final nextGiven = vehicles ?? _given;
    if (fixes.isEmpty) {
      return OnBoardBelief._(prior: prior, time: now, ways: nextWays, given: nextGiven, fixes: fixes, vehicles: const [], foot: 0, road: 0, shares: const [], onFoot: 1);
    }

    // The vehicles as before, brought up to now; those just given (or given again) by every fix since the start
    final wanted = identical(nextWays, _ways) && identical(nextGiven, _given) ? _vehicles : _wanted(nextWays, nextGiven, fixes, now);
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
    );
  }

  /// The vehicles of [ways], those [given] by the real time and the ones it doesn't, those known kept as they are
  List<_Vehicle> _wanted(List<LineWay> ways, List<LineVehicles> given, List<PositionFix> fixes, DateTime now) {
    final since = fixes.first.at;
    final here = {for (final way in ways) way: way.path.line.project(fixes.last.position)?.along ?? 0};
    final vehicles = <_Vehicle>[];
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
            for (final seat in _seatsOf(way.line.mode)) {
              vehicles.add(_vehicles.where((other) => identical(other.way, way) && other.seat == seat && identical(other.given, vehicle)).firstOrNull ??
                  _Vehicle.of(way, run, seat: seat, given: vehicle, fetchedAt: line.fetchedAt, weight: 1, since: since));
            }
          }
        }
      }
    }
    for (final way in ways) {
      final branches = ways.where((other) => other.line.id == way.line.id && other.direction == way.direction).length;
      final weight = (known.contains(way.line.id) ? _unlistedWeight : 1) / branches;
      for (final seat in _seatsOf(way.line.mode)) {
        vehicles.add(_vehicles.where((other) => identical(other.way, way) && other.seat == seat && other.given == null).firstOrNull?.weighing(weight) ??
            _Vehicle.of(way, way.usualRide, seat: seat, weight: weight, since: since));
      }
    }
    return vehicles;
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
  final _on = <(LineWay, int), (double, double)>{};

  FixLikelihood seen(int index) => _seen[index];

  (double, double) on(LineWay way, int index) => _on[(way, index)] ??= () {
        final projection = way.path.line.project(fixes[index].position);
        return (projection?.along ?? 0, projection?.distance ?? 1e6);
      }();
}

/// A vehicle the user may be in, seated [seat] m from its stops' points, and what is believed of it
@immutable
class _Vehicle {
  const _Vehicle._({
    required this.way,
    required this.given,
    required this.fetchedAt,
    required this.departs,
    required this.seat,
    required this.weight,
    required this.state,
    required this.time,
    required this._alongs,
    required this._motions,
    required this._profile,
    this.seen = 0,
    this.first,
  });

  factory _Vehicle.of(LineWay way, Ride run, {required double seat, Vehicle? given, DateTime? fetchedAt, required double weight, required DateTime since}) {
    final alongs = [for (final stop in [run.stops.first, run.stops.last]) way.path.line.project(LatLng(stop.lat, stop.lon))?.along ?? 0];
    final profile = VehicleProfile.of(run, line: way.path.line, boarding: alongs.first, alighting: alongs.last, mode: way.line.mode,
        planned: run.arrivalAt?.difference(run.departure.time) ?? Duration.zero);
    return _Vehicle._(
      way: way,
      given: given,
      fetchedAt: fetchedAt,
      departs: given == null ? null : run.departure.time,
      seat: seat,
      weight: weight,
      state: given != null
          ? DepartureHypothesis.leaving(run, since, 0).fit(profile)
          : DepartureHypothesis.running(run, profile, every: _unlistedEvery, drift: _unlistedDrift),
      time: since,
      alongs: [for (var i = 0; i < profile.cells; i++) profile.alongAt((i + 0.5) * runCell)],
      motions: [for (var i = 0; i < profile.cells; i++) profile.motionAt((i + 0.5) * runCell)],
      profile: profile,
    );
  }

  final LineWay way;

  /// Which one, as the real time gave it; null for one it doesn't give
  final Vehicle? given;
  final DateTime? fetchedAt;

  /// When it left the first stop of its run ([LineWay.runOf])
  final DateTime? departs;
  final double seat;

  /// How much likelier than another vehicle it is the user's before anything is seen
  final double weight;
  final DepartureHypothesis state;

  /// When [state] was last brought up to date, how many fixes it was weighed by, and the first one
  final DateTime time;
  final int seen;
  final PositionFix? first;

  /// Where its stop's point is, and what it does, in each cell of its run
  final List<double> _alongs;
  final List<VehicleMotion> _motions;
  final VehicleProfile _profile;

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

  _Vehicle _with(DepartureHypothesis state, DateTime time, int seen, PositionFix? first, [double? weight]) => _Vehicle._(
        way: way,
        given: given,
        fetchedAt: fetchedAt,
        departs: departs,
        seat: seat,
        weight: weight ?? this.weight,
        state: state,
        time: time,
        alongs: _alongs,
        motions: _motions,
        profile: _profile,
        seen: seen,
        first: first,
      );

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
    final (along, off) = places.on(way, index);
    final fix = places.seen(index);
    final length = OnBoardBelief._seatLengthOf(way.line.mode);
    double there(double vehicle, VehicleMotion motion) =>
        fix.inVehicle(motion, along: along, off: off, vehicle: vehicle + seat, length: length);
    final likelihoods = Float64List(state.run.length);
    for (var i = 0; i < likelihoods.length; i++) {
      // Where it surely isn't, not worth working out
      likelihoods[i] = state.run[i] < tinyProbability ? fix.floor : there(_alongs[i], _motions[i]);
    }
    return state.weighed(likelihoods, there(_profile.alongAt(0), VehicleMotion.standing), there(_profile.alighting, VehicleMotion.standing), weight);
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
