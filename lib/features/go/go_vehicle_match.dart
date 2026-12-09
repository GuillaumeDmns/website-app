import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import '../../core/api/models.dart';
import '../journey/journey_retime.dart';
import 'go_tracker.dart';

/// Which of the departures seen at the stop the user is on, worked out without ever asking them, from the moment they
/// wait for it to the alighting stop: always the most likely one, the one the journey aimed at only a little ahead of
/// the others ([_aimedBonus]). Each departure is a candidate with a score; what the GPS shows takes points off the ones
/// it doesn't fit, once per thing seen (not per fix: fixes a second apart say the same thing). Strong signs don't
/// depend on how the vehicle runs:
/// - still on the platform (or seated in the train waiting there) after a departure left: not on that one
///   ([stillAtPlatform]), unless the real time said it was still at the stop since;
/// - seen away from the stop at a time: a departure leaving after that had not left ([departed]);
/// - at a station where their stops differ, a vehicle running through it (never under 5 m/s, fixes at most 15 s apart)
///   doesn't stop there: a direct train runs through the stations a stopping one serves;
/// - a departure the real time says is still at the stop while the user is already down the line ([seen]).
/// Weak ones do (a slowdown, a stop at a signal, a rough GPS):
/// - how far a departure left from when the user did ([departed]);
/// - on board, where each departure should be by its real time and its stop times, against where a precise fix puts the
///   user ([observe], once a minute): the user ahead of where one should be is a sign against it, behind it only takes
///   points off, at most one penalty's worth in all (a slowing train is behind its times, never ahead of them; a train
///   held up falls behind minute after minute);
/// - a vehicle standing at a station 15 s that only other candidates serve (a signal, maybe).
/// Another candidate is followed once 2 points more likely and by a strong sign, or two weak ones more than the one
/// followed ([better]): a rough GPS gives few signs and leaves the departure aimed at; a slowing train never makes it
/// another one. Once one leads every other by a strong sign's worth, each of them with a strong sign against it, it is
/// the one until the alighting stop ([_locked]).
class VehicleMatch {
  /// [followed]: the real-time departure the journey aims at for that ride, when known (found among the candidates by
  /// what it is: [sameVehicleDeparture])
  VehicleMatch(this.step, this._ride, {Departure? followed}) : _followedDeparture = followed;

  /// [rides]: the departures seen for the ride [step] (index in the tracker's steps, [ride]), the user seen leaving at
  /// [departed] ([measured]: false when it was only assumed; [seenAway]: when a fix saw them away from the stop)
  factory VehicleMatch.start(int step, GoStep ride, List<Ride> rides,
          {required DateTime departed, bool measured = true, DateTime? seenAway, Departure? followed}) =>
      VehicleMatch(step, ride, followed: followed)
        ..seen(rides, departed)
        ..departed(departed, measured: measured, seenAway: seenAway);

  /// Departures leaving this close to the user are the ones they may be on
  static const window = Duration(minutes: 3);

  /// How far a departure time may be from the one seen (GPS, real time) for the same vehicle
  static const _timing = Duration(seconds: 30);
  static const _maxTimingPenalty = 4.0;

  /// What a strong sign says against a candidate: it surely is not that one
  static const _ruledOut = 8.0;

  /// The departure the journey aimed at, a little more likely than the others before anything is seen: two trains
  /// leaving 30 s apart with the same stops are told apart by nothing else
  static const _aimedBonus = 1.0;

  /// A weak sign counts from this many points (a departure a few seconds off is no sign)
  static const _weakSign = 1.0;

  /// A departure this far past is gone, whatever its time said (the real time is a little off)
  static const _leftSince = Duration(seconds: 60);

  /// One leaving this long after the user was seen away from the stop had not left
  static const _notYet = Duration(seconds: 60);

  /// The user seen leaving: a departure this far off that time is another one
  static const _measuredOff = Duration(seconds: 90);

  /// A departure not measured leaving though another one was, this long after its own time, had not left
  static const _unmeasuredAfter = Duration(seconds: 30);

  /// The real time still says a vehicle is at the stop this long after it left (`VehicleAtStop`, then the backend's
  /// cache): said so within it, the vehicle the user is on may be the one…
  static const _atStopLag = Duration(minutes: 2);

  /// …unless its real time also has it leaving this much after the user did
  static const _atStopLater = Duration(seconds: 30);

  /// Where it should be against where it is, at most once a minute: off by about [_spread] (plus 10 % of the way) is
  /// nothing much, three times that much
  static const _positionEvery = Duration(minutes: 1);
  static const _spread = 500.0;
  static const _maxPositionPenalty = 4.0;

  /// Behind where it should be, all the fixes together take at most this off a candidate: a train held up keeps
  /// falling behind its schedule minute after minute (30 November, a late direct train, the user on it, lost 15 points
  /// to a slower one)
  static const _maxBehindPenalty = 4.0;

  /// A vehicle at a station is at most this far before or after it along the way (where the user is in a 200 m train,
  /// where the stop's position is on its platform)
  static const _zone = 200.0;

  /// Stopped: slower than this (m/s) by the GPS and along the way, for this long
  static const _stillSpeed = 1.0;
  static const _stillRate = 1.5;
  static const _stillFor = Duration(seconds: 15);

  /// Running through: never slower than this (m/s), fixes never further apart than [_maxGap] (a stop can't hide
  /// between them)
  static const _throughSpeed = 5.0;
  static const _maxGap = Duration(seconds: 15);

  /// What a station tells: a vehicle that ran through it doesn't stop there, almost surely; one that stopped may
  /// still not serve it (a signal)
  static const _ranThroughPenalty = 8.0;
  static const _stoppedPenalty = 3.0;

  /// Another candidate is followed once this much more likely than the one followed (and by enough signs: [better])
  static const _margin = 2.0;

  /// A fix further from the way than this (its accuracy taken off) tells nothing about a station
  static const _nearWay = 100.0;

  /// A fix this precise places the user along the way (the next fixes searched from there); a rougher one only says
  /// what its accuracy can't explain
  static const _placeAccuracy = 100.0;


  final int step;
  GoStep _ride;
  Departure? _followedDeparture;

  /// Every departure seen, whether it may be the one or not
  final _all = <_Candidate>[];

  /// The ones that left about when the user did, once they did ([departed]); empty before
  List<_Candidate> _candidates = const [];
  List<_Station> _stations = const [];

  /// Index in [_candidates] of the one the journey follows, -1 when none (the departure aimed at is none of them)
  int _current = -1;

  /// Index in [_candidates] of the one surely taken, once it is ([_lock])
  int? _locked;

  DateTime? _departedAt;
  double _along = 0;
  ({DateTime at, double along})? _last;
  DateTime? _positionAt;

  /// The departures the user may be on, once seen leaving
  List<Ride> get candidates => [for (final candidate in _candidates) candidate.ride];

  /// Seen leaving
  bool get hasDeparted => _departedAt != null;

  /// The departure the journey follows: the candidate followed once the user left, else the one aimed at
  Departure? get followedDeparture => _current >= 0 ? _candidates[_current].ride.departure : _followedDeparture;

  /// The journey's ride now follows another vehicle, [ride] its step (same line, its stops)
  set ride(GoStep ride) => _ride = ride;

  /// The score of [ride] among the departures seen, null when it is none of them
  @visibleForTesting
  double? scoreOf(Ride ride) => _all.where((candidate) => sameDeparture(candidate.ride, ride)).firstOrNull?.score;

  /// The candidate the journey should follow now, when it is not the one followed
  Ride? get better {
    if (_candidates.isEmpty) {
      return null;
    }
    final locked = _locked ?? _lock();
    if (locked != null) {
      return locked == _current ? null : _candidates[locked].asLeft;
    }
    var best = _current < 0 ? 0 : _current;
    for (var i = 0; i < _candidates.length; i++) {
      if (_candidates[i].score > _candidates[best].score) {
        best = i;
      }
    }
    if (best == _current) {
      return null;
    }
    final candidate = _candidates[best];
    // Following none of them (the departure aimed at left at another time): only one about as likely as can be
    if (_current < 0) {
      return candidate.score >= -_margin ? candidate.asLeft : null;
    }
    // More likely by enough, and by a strong sign or two weak ones: never by a slowdown or a rough fix alone
    final followed = _candidates[_current];
    final signs = followed.strong > candidate.strong || followed.weak >= candidate.weak + 2;
    return candidate.score - followed.score >= _margin && signs ? candidate.asLeft : null;
  }

  /// The candidate surely taken: ahead of every other one by a strong sign's worth, each of them with a strong sign
  /// against it; from then on nothing seen changes it (a train slowing down, a stop at a signal)
  int? _lock() {
    if (_candidates.length < 2) {
      return null;
    }
    var leader = 0;
    for (var i = 1; i < _candidates.length; i++) {
      if (_candidates[i].score > _candidates[leader].score) {
        leader = i;
      }
    }
    for (var i = 0; i < _candidates.length; i++) {
      if (i != leader && (_candidates[leader].score - _candidates[i].score < _ruledOut || _candidates[i].strong == 0)) {
        return null;
      }
    }
    return _locked = leader;
  }

  /// Every departure seen at the stop, departed ones included
  List<Ride> get seenRides => [for (final candidate in _all) candidate.ride];

  /// The journey now follows [ride] (one of [candidates]; before the user left, the departure aimed at: one chosen
  /// in a card while waiting is the one given the aimed bonus, not the one aimed at when the waiting began)
  void follow(Ride ride) {
    _followedDeparture = ride.departure;
    _current = _candidates.indexWhere((candidate) => sameDeparture(candidate.ride, ride));
  }

  /// The departures at the stop as received at [at] (departed ones are kept, with their last times). [userGone]: the
  /// user is down the line by then, so none the real time says is still at the stop is theirs.
  void seen(List<Ride> rides, DateTime at, {bool userGone = false}) {
    for (final ride in rides) {
      var candidate = _all.where((known) => sameDeparture(known.ride, ride)).firstOrNull;
      if (candidate == null) {
        candidate = _Candidate(ride);
        _all.add(candidate);
      } else {
        candidate.ride = ride;
      }
      // Said gone, or there (IDFM's new real time): it left by then, or not before then
      if (ride.departure.departed) {
        candidate.departedAt ??= at;
      } else if (ride.departure.status == DepartureStatus.arrived) {
        candidate.arrivedAt = at;
      }
      if (ride.departure.atStop == true) {
        candidate.atStopAt = at;
        if (userGone && !candidate.leftBehind && _leftBehind(ride.departure, at)) {
          candidate.leftBehind = true;
          candidate.against(_ruledOut, strong: true);
        }
      }
    }
  }

  /// [departure], said at the stop at [at] while the user is down the line, is not theirs: said so long after they left,
  /// or leaving after them by its real time. Just after, the vehicle the user is on is still said there (T6 at Mail de
  /// la Plaine, 4 December 2026: the tram of 18:26 ruled out as it left with the user, the one of 18:30 followed).
  bool _leftBehind(Departure departure, DateTime at) {
    final left = _departedAt;
    return left == null || !at.isBefore(left.add(_atStopLag)) || departure.time.isAfter(left.add(_atStopLater));
  }

  /// A precise fix at [at] puts the user still on the platform, or in the vehicle standing there: not on any departure
  /// gone by then (unless the real time said it was still there since)
  void stillAtPlatform(DateTime at) {
    for (final candidate in _all) {
      final time = candidate.ride.departure.time;
      final stillThere = candidate.atStopAt != null && !candidate.atStopAt!.isBefore(time);
      // The real time said it had left before then, or measured it leaving before then
      final saidGone = candidate.departedAt != null && !candidate.departedAt!.isAfter(at) ||
          candidate.measuredAt != null && !candidate.measuredAt!.isAfter(at.subtract(_leftSince));
      if (!candidate.gone && (saidGone || !stillThere && time.isBefore(at.subtract(_leftSince)))) {
        candidate.gone = true;
        candidate.against(_ruledOut, strong: true);
      }
    }
  }

  /// The user left the stop at [at] ([measured]: seen leaving, by fixes moving fast near the stop; else assumed then,
  /// underground or seen on board only further), seen away from it at [seenAway] when a fix did: the candidates are
  /// the departures whose stops are known that left from about then to about that time
  void departed(DateTime at, {bool measured = false, DateTime? seenAway}) {
    if (_departedAt != null) {
      return;
    }
    _departedAt = at;
    _measuredLeaving = measured;
    _seenAway = seenAway;
    final candidates = <_Candidate>[];
    for (final candidate in _all) {
      if (!_leftWithUser(candidate) || candidates.any((other) => sameDeparture(other.ride, candidate.ride))) {
        continue;
      }
      _time(candidate);
      candidates.add(candidate);
    }
    _candidates = candidates;
    _stations = _stationsApart(_ride, candidates);
    _current = _aimedIndex(candidates);
    if (_current >= 0) {
      candidates[_current].score += _aimedBonus;
    }
    for (final candidate in candidates) {
      candidate.alongs = _alongs(_ride, candidate.ride);
    }
  }

  /// Whether the user was seen leaving ([departed]) measured, not assumed; seen away from the stop then
  bool _measuredLeaving = false;
  DateTime? _seenAway;

  /// Until when the user may have left: when seen away from the stop, else when seen leaving
  DateTime get _leftUntil {
    final at = _departedAt!;
    final away = _seenAway;
    return away != null && away.isAfter(at) ? away : at;
  }

  /// [candidate] may be the one: its stops known, else where it arrives (a metro's real time gives no stops: 6
  /// December, the metro 1 taken at Les Sablons at 19:20 was never followed, the journey kept on the 19:23 aimed at),
  /// not cancelled, leaving within [window] of when the user did
  bool _leftWithUser(_Candidate candidate) {
    final time = candidate.leftAround;
    final ride = candidate.ride;
    return (ride.stops.length >= 2 || ride.arrivalAt != null) && !ride.departure.cancelled &&
        !time.isBefore(_departedAt!.subtract(window)) && !time.isAfter(_leftUntil.add(window));
  }

  /// Weighs [candidate] by when it left against when the user did, in place of what it was weighed by before
  void _time(_Candidate candidate) {
    candidate.untime();
    final at = _departedAt!;
    final until = _leftUntil;
    final time = candidate.leftAround;
    // When the user left: the further from it a candidate left, the less likely it is the one (30 s off is little,
    // two minutes much; a station may still say otherwise)
    final gap = time.isBefore(at) ? time.difference(at) : time.isAfter(until) ? time.difference(until) : Duration.zero;
    // Seen leaving at a time, one leaving a minute and a half off it is another one; seen away from the stop before
    // it left, not that one either. An assumed time says no more than how likely.
    final seenAway = _seenAway;
    // Measured leaving after a fix already saw the user away from the stop: not theirs, the measure leaving no leeway
    final measuredAfter = candidate.measuredAt != null && seenAway != null && candidate.measuredAt!.isAfter(seenAway);
    if (_measuredLeaving && gap.abs() > _measuredOff || seenAway != null && time.isAfter(seenAway.add(_notYet)) || measuredAfter) {
      candidate.timed(_ruledOut, strong: true);
    } else {
      candidate.timed(math.min(_maxTimingPenalty, _timingPenalty(gap)));
    }
  }

  /// When each departure was measured leaving the stop ([DepartedRide], IDFM's new real time, a minute or two after
  /// it did), found by its train number, else its scheduled time: once the user left, the departures are weighed again
  /// by these times, and one now known to have left with the user becomes a candidate. One not measured though
  /// another one was, leaving [_unmeasuredAfter] after its own time, had not left by then ([_Candidate.unmeasured]):
  /// the measures come from one snapshot of the network, it would be in it (7 December, the NOPE of 18:09 "delayed"
  /// to the coming minute until 18:22 and never gone, while the NOPE of 18:22 was measured leaving at 18:22:46 with
  /// the user). Nothing changes once one is surely taken.
  void measured(List<DepartedRide> departed) {
    var changed = false;
    for (final candidate in _all) {
      final departure = candidate.ride.departure;
      final found = departed.where((measured) => departure.trainNumber != null
          ? measured.trainNumber == departure.trainNumber
          : measured.aimedTime != null && measured.aimedTime == departure.aimedTime).firstOrNull;
      if (found != null && candidate.measuredAt != found.leftAt) {
        candidate.measuredAt = found.leftAt;
        changed = true;
        // Measured after all: it left (a late train's time not updated), whatever its absence said before
        if (candidate.unmeasured) {
          candidate.unmeasured = false;
          candidate.forget(_ruledOut, strong: true);
        }
      }
    }
    final lastMeasured = _all.map((candidate) => candidate.measuredAt).nonNulls.fold<DateTime?>(
        null, (last, at) => last == null || at.isAfter(last) ? at : last);
    for (final candidate in _all) {
      final departure = candidate.ride.departure;
      final known = departure.trainNumber != null || departure.aimedTime != null;
      if (lastMeasured != null && known && candidate.measuredAt == null && !candidate.unmeasured &&
          !candidate.leftAround.add(_unmeasuredAfter).isAfter(lastMeasured)) {
        candidate.unmeasured = true;
        candidate.against(_ruledOut, strong: true);
        changed = true;
      }
    }
    if (!changed || _departedAt == null || _locked != null) {
      return;
    }
    for (final candidate in _candidates) {
      _time(candidate);
    }
    final added = <_Candidate>[];
    for (final candidate in _all) {
      if (!_candidates.contains(candidate) && _leftWithUser(candidate) &&
          ![..._candidates, ...added].any((other) => sameDeparture(other.ride, candidate.ride))) {
        _time(candidate);
        candidate.alongs = _alongs(_ride, candidate.ride);
        added.add(candidate);
      }
    }
    if (added.isNotEmpty) {
      _candidates = [..._candidates, ...added];
      _stations = _stationsApart(_ride, _candidates);
    }
  }

  /// Index in [candidates] of the departure the journey aims at: the one given, found by what it is; without one, the
  /// one leaving closest to when the ride does, within a minute; -1 when none
  int _aimedIndex(List<_Candidate> candidates) {
    final aimed = _followedDeparture;
    if (aimed != null) {
      return candidates.indexWhere((candidate) => sameVehicleDeparture(candidate.ride.departure, aimed));
    }
    final planned = _ride.section.departure;
    var best = -1;
    var bestGap = const Duration(seconds: 60);
    for (final (index, candidate) in candidates.indexed) {
      final departure = candidate.ride.departure;
      final real = departure.time.difference(planned).abs();
      final scheduled = departure.aimedTime?.difference(planned).abs() ?? real;
      final gap = real < scheduled ? real : scheduled;
      if (gap < bestGap) {
        best = index;
        bestGap = gap;
      }
    }
    return best;
  }

  static double _timingPenalty(Duration gap) {
    final x = gap.inMilliseconds / _timing.inMilliseconds;
    return x * x / 2;
  }

  /// A fix on board at [at]: [speed] in m/s when known, [accuracy] in meters
  void observe(DateTime at, LatLng position, {double? speed, double? accuracy}) {
    if (_departedAt == null) {
      return;
    }
    // Principle 8: a fix says what its accuracy can't explain. Where it is along the way: [along] give or take [sure]
    final sure = accuracy ?? 0;
    final projection = _ride.line.project(position, minAlong: math.max(0, _along - 50 - sure));
    if (projection == null || projection.distance - sure > _nearWay) {
      return;
    }
    final along = projection.along;
    // Placing the user (where the next fixes are searched from): a fix within [_placeAccuracy] only
    if (sure <= _placeAccuracy) {
      _along = math.max(_along, along);
    }
    _positionPenalty(at, along, sure);
    final previous = _last;
    _last = (at: at, along: along);
    if (previous == null || !at.isAfter(previous.at)) {
      return;
    }
    final gap = at.difference(previous.at);
    final rate = (along - previous.along) / (gap.inMilliseconds / 1000);
    final still = (speed == null || speed < _stillSpeed) && rate < _stillRate;
    // Running: the device's speed, rough fixes' too (the fused position's); else what the fixes moved by, when sure
    final through = speed != null ? speed >= _throughSpeed : rate >= _throughSpeed && sure <= _placeAccuracy;

    for (final station in _stations) {
      if (station.decided) {
        continue;
      }
      // Surely before the station's zone, surely beyond it, or about it: as far as the fix's accuracy tells
      final start = station.along - _zone;
      final end = station.along + _zone;
      if (along + sure < start) {
        // On the way to it: the crossing is timed from the last fix before it
        station.approached = true;
        station.maxGap = Duration.zero;
        continue;
      }
      if (gap > station.maxGap) {
        station.maxGap = gap;
      }
      if (along - sure <= end) {
        if (still && previous.along >= start) {
          station.still += gap;
        }
        if (!through) {
          station.slow = true;
        }
        if (station.still >= _stillFor) {
          _decide(station, stopped: true);
        }
        continue;
      }
      // Beyond it
      if (station.still >= _stillFor) {
        _decide(station, stopped: true);
      } else if (station.approached && !station.slow && station.maxGap <= _maxGap) {
        _decide(station, stopped: false);
      } else {
        // Not seen well enough
        station.decided = true;
      }
    }
  }

  /// Where each candidate should be at [at] by its real time against [along], where a fix puts the user give or take
  /// [sure] (its accuracy: principle 8, a rough fix weighs what its accuracy leaves of the gap)
  void _positionPenalty(DateTime at, double along, double sure) {
    final last = _positionAt;
    if (last != null && at.difference(last) < _positionEvery) {
      return;
    }
    _positionAt = at;
    final spread = _spread + along * 0.1 + sure;
    for (final candidate in _candidates) {
      final expected = _expectedAlong(candidate, at);
      if (expected == null) {
        continue;
      }
      final x = (expected - along) / spread;
      final penalty = math.min(_maxPositionPenalty, x * x / 2);
      if (along > expected) {
        // Ahead of where it should be: no slowdown explains that, a sign
        candidate.against(penalty);
      } else {
        // Behind it: a slowdown of the very vehicle followed may say as much, its score only, and at most
        // [_maxBehindPenalty] in all
        final taken = math.min(penalty, math.max(0.0, _maxBehindPenalty - candidate.behind));
        candidate.behind += taken;
        candidate.against(taken, sign: false);
      }
    }
  }

  /// Where [candidate] should be along the way at [at]: its stop times shifted by how late it left, as measured when
  /// the real time did ([_Candidate.leftAround])
  static double? _expectedAlong(_Candidate candidate, DateTime at) {
    final stops = candidate.ride.stops;
    final alongs = candidate.alongs;
    final first = stops.length < 2 ? null : stops.first.time;
    if (alongs == null || first == null || stops.any((stop) => stop.time == null)) {
      return null;
    }
    // Its stops' times already have its delay (the backend shifts them by it, `Ride.stops`): how much later than their
    // first one it left, not than its scheduled time, or a late train is expected twice its delay behind
    final delay = candidate.leftAround.difference(first);
    final time = at.subtract(delay);
    if (!time.isAfter(first)) {
      return alongs.first;
    }
    for (var k = 1; k < stops.length; k++) {
      final from = stops[k - 1].time!;
      final to = stops[k].time!;
      if (time.isBefore(to)) {
        final span = to.difference(from).inMilliseconds;
        final share = span <= 0 ? 1.0 : time.difference(from).inMilliseconds / span;
        return alongs[k - 1] + (alongs[k] - alongs[k - 1]) * share;
      }
    }
    return alongs.last;
  }

  void _decide(_Station station, {required bool stopped}) {
    station.decided = true;
    for (var i = 0; i < _candidates.length; i++) {
      if (_candidates[i].ride.stops.length < 2) {
        continue;
      }
      final serves = station.stopping.contains(i);
      if (stopped && !serves) {
        _candidates[i].against(_stoppedPenalty);
      } else if (!stopped && serves) {
        _candidates[i].against(_ranThroughPenalty, strong: true);
      }
    }
  }

  /// Where [ride]'s stops are along [step]'s way
  static List<double> _alongs(GoStep step, Ride ride) {
    var minAlong = 0.0;
    return [
      for (final stop in ride.stops)
        minAlong = step.line.project(LatLng(stop.lat, stop.lon), minAlong: minAlong)?.along ?? minAlong,
    ];
  }

  /// The stations between the boarding and alighting stops where the candidates differ, along the way; of those whose
  /// stops are known only (one without says nothing of a station)
  static List<_Station> _stationsApart(GoStep ride, List<_Candidate> candidates) {
    final byName = <String, _Station>{};
    var known = 0;
    for (final (index, candidate) in candidates.indexed) {
      final stops = candidate.ride.stops;
      if (stops.length < 2) {
        continue;
      }
      known++;
      var minAlong = 0.0;
      for (final stop in stops.sublist(1, stops.length - 1)) {
        final along = ride.line.project(LatLng(stop.lat, stop.lon), minAlong: minAlong)?.along ?? minAlong;
        minAlong = along;
        byName.putIfAbsent(stop.name, () => _Station(along)).stopping.add(index);
      }
    }
    return byName.values.where((station) => station.stopping.length < known).toList()
      ..sort((a, b) => a.along.compareTo(b.along));
  }
}

/// The same departure in two lists received at different times, like [sameRide], but two trains leaving 30 s apart
/// (a direct one and a stopping one) stay two: same train number, else same scheduled time
bool sameDeparture(Ride a, Ride b) => sameVehicleDeparture(a.departure, b.departure);

/// The same departure of a vehicle, whatever the real time made of its time since: its train number when both have one
/// (SNCF), else its scheduled time (and its mission when both have one: two trains of the same minute), else its time
/// within a minute
bool sameVehicleDeparture(Departure x, Departure y) {
  if (x.trainNumber != null && y.trainNumber != null) {
    return x.trainNumber == y.trainNumber;
  }
  if (x.mission != null && y.mission != null && x.mission != y.mission) {
    return false;
  }
  if (x.aimedTime != null && y.aimedTime != null) {
    return x.aimedTime == y.aimedTime;
  }
  return (x.aimedTime ?? x.time).difference(y.aimedTime ?? y.time).abs() < const Duration(seconds: 60);
}

/// A departure the user may be on, and what was seen of it
class _Candidate {
  _Candidate(this.ride);

  Ride ride;
  double score = 0;

  /// Signs seen against it: strong ones (it surely isn't that one), weak ones (it may not be)
  int strong = 0;
  int weak = 0;

  /// [points] taken off for a sign against it ([sign]: false when it may come from the vehicle running late, the score
  /// only)
  void against(double points, {bool strong = false, bool sign = true}) {
    score -= points;
    if (strong) {
      this.strong++;
    } else if (sign && points >= VehicleMatch._weakSign) {
      weak++;
    }
  }

  /// A sign [against] it taken back
  void forget(double points, {bool strong = false}) {
    score += points;
    if (strong) {
      this.strong--;
    } else if (points >= VehicleMatch._weakSign) {
      weak--;
    }
  }

  /// Not measured leaving though a departure was, after its time ([VehicleMatch.measured]): it had not left
  bool unmeasured = false;

  /// Last time the real time said it was at the stop
  DateTime? atStopAt;

  /// First time the real time said it had left (`departed`, IDFM's new real time)
  DateTime? departedAt;

  /// Last time the real time said it had arrived (`arrived`, IDFM's new real time; unlike [atStopAt], which the API
  /// keeps saying a minute and more after the train left)
  DateTime? arrivedAt;

  /// When the real time measured it leaving ([VehicleMatch.measured])
  DateTime? measuredAt;

  /// What being behind where it should be took off it so far ([VehicleMatch._maxBehindPenalty] at most)
  double behind = 0;

  /// Its ride as it really left: on its measured time, its stops' times and its arrival shifted as much, when measured
  /// (a late train whose listed time was never updated: followed on that time, the user would seem behind it, not on
  /// it; its arrival left as listed, the journey arrived before the train it is on)
  Ride get asLeft {
    final measured = measuredAt;
    if (measured == null) {
      return ride;
    }
    final shift = measured.difference(ride.departure.time);
    return ride.copyWith(
      departure: ride.departure.copyWith(time: measured),
      arrivalAt: ride.arrivalAt?.add(shift),
      stops: [for (final stop in ride.stops) stop.copyWith(time: stop.time?.add(shift))],
    );
  }

  /// What its timing against the user's leaving took off ([VehicleMatch._time]), to weigh it again
  double _timing = 0;
  bool _timingStrong = false;
  bool _timingWeak = false;

  void timed(double points, {bool strong = false}) {
    _timing = points;
    _timingStrong = strong;
    _timingWeak = !strong && points >= VehicleMatch._weakSign;
    against(points, strong: strong);
  }

  void untime() {
    score += _timing;
    if (_timingStrong) {
      strong--;
    } else if (_timingWeak) {
      weak--;
    }
    _timing = 0;
    _timingStrong = false;
    _timingWeak = false;
  }

  /// When it left as far as the real time tells: as measured; else its departure time, but not before it was last
  /// said arrived (a train late to leave whose time isn't updated), nor after it was first said gone
  DateTime get leftAround {
    if (measuredAt case final measured?) {
      return measured;
    }
    var time = ride.departure.time;
    if (arrivedAt case final standing? when time.isBefore(standing)) {
      time = standing;
    }
    if (departedAt case final gone? when time.isAfter(gone)) {
      time = gone;
    }
    return time;
  }

  /// Gone while the user was still at the platform / still at the stop while the user was down the line
  bool gone = false;
  bool leftBehind = false;

  /// Its stops along the way
  List<double>? alongs;
}

/// A station where the candidates differ, and what the fixes showed there
class _Station {
  _Station(this.along);

  /// Meters along the ride's way
  final double along;

  /// The candidates that stop there
  final stopping = <int>{};

  bool approached = false;
  bool slow = false;
  Duration still = Duration.zero;

  /// Longest time between two fixes since the last one before the station
  Duration maxGap = Duration.zero;
  bool decided = false;
}
