import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import '../../core/api/models.dart';
import 'go_departure_identity.dart';
import 'go_tracker.dart';

/// Schedule time since a departure left its stop is followed in cells this long (s)
const _cell = 5.0;

/// How far a vehicle drifts from its times as it runs: the variance (s²) it adds per second run (45 s after 10 min)
const _drift = 3.5;

/// Waiting for a ride, the user may be this far (m) before its stop's point along its line (the point is often
/// mid-platform); after it, a vehicle's length ([GoStep.platformLength]: seated in a train 420 m down a terminus'
/// platform)
const _behind = 150.0;

/// A fix's place along a line is off by its accuracy and by this (m): the shapes are a little off the tracks
const _alongError = 20.0;

/// On board, the user is within this (m, the fix's accuracy added) of the line's shape
const _trackError = 25.0;

/// About a stop: its station's halls, stairs, other platforms (m, the fix's accuracy added)
const _stationError = 60.0;

/// Waiting at the stop, the user is on its platform this share of the time, as close to the tracks as one in the
/// vehicle; elsewhere in its station the rest
const _platformShare = 0.7;

/// On a walk: the sidewalk, the other side of the street, the path drawn a little off (m, the fix's accuracy added)
const _walkError = 35.0;

/// Not left yet, the user may also be elsewhere about the stop, on foot (gone out for a coffee, walking away after
/// missing it): this share of the time, within [_aroundError] m of it, never on the line further than that
const _aroundShare = 0.1;
const _aroundError = 400.0;

/// However far a fix is from where a hypothesis puts the user, it is at least this likely there (a density per m²: a
/// precise one, one in 25 off by anything within 2 km; a rough one, ten times more): no GPS jump rules a hypothesis out
/// on its own, a rough fix far from them all says little of which is right (a network position stuck stations behind
/// the metro, principle 8)
const _floor = 1e-8;
const _roughFloor = 1e-7;

/// A fix may be wrong by far more than its accuracy says (the network's positions underground, a jump of the GPS): this
/// share of them (precise, rough) a few hundred meters off ([_outlierError] m, the fix's accuracy added). A fix a few
/// hundred meters from where a hypothesis puts the user thus weighs a bounded amount against it, a rough one far less
/// than a precise one; only one much further off rules it out (principle 8)
const _preciseOutliers = 0.03;
const _roughOutliers = 0.25;
const _outlierError = 400.0;

/// A wrong fix's speed is as wrong as its position: this likely fast, whatever the hypothesis
const _outlierFast = 0.3;

/// Fixes closer in time than this (s) say partly the same thing (the same reflections, the same cell tower): each one
/// weighs its share of it
const _independent = 5.0;

/// Fixes rougher than this (m) say nothing
const _uselessAccuracy = 400.0;

/// A position first given longer ago than this says nothing (the system's last one given again, underground)
const _freshFor = Duration(seconds: 30);

/// The GPS's own fixes are this precise (m): their speeds are the user's; a rougher fix's speed is partly its jumps
const _preciseAccuracy = 30.0;

/// A user going at least this (m/s, sure of it: `sureSpeed`) is in a vehicle running
const _fastSpeed = 4.0;

/// A vehicle gets going, or brakes, this long (s) after leaving and before reaching a stop: slower then
const _pulling = 15.0;

/// A vehicle within this (m) of the alighting stop is pulling in: the user gets off
const _arrivingMeters = 40.0;

/// Before anything is seen, the departure the plan aims at is this much likelier than another one leaving at the same
/// time, one leaving [_timeScale] s after it e times less likely than that, and none of them (a later one not listed
/// yet, or none at all) [_noneWeight]. One leaving before it is at least [_earlierWeight] as likely: the user may be
/// quicker than GO reckoned, and what was seen says whether they were there when it left (the VOLA of 23:56 on 10
/// December, left two minutes late with the user on board, the plan aiming at the 00:11)
const _aimedWeight = 4.0;
const _timeScale = 300.0;
const _noneWeight = 0.3;
const _earlierWeight = 0.5;

/// A vehicle of the line no departure received is (the departures unknown, or one left before those listed, or one the
/// real time never gave): this likely before anything is seen, leaving at any time, one every so often, from a little
/// before GO first weighed the ride (GO started on the platform) ([_Hypothesis.unlisted])
const _unlistedWeight = 0.1;
const _unlistedEvery = 600.0;
const _unlistedBefore = Duration(minutes: 5);

/// Departures leaving this long before now or after it are no candidates
const _pastWindow = Duration(minutes: 30);
const _futureWindow = Duration(minutes: 40);

/// A departure gone from the real time's list may not have left yet: this likely, against one that left ([_Hypothesis.goneFromList])
const _droppedStill = 0.1;

/// Gone from the list once its time came within this (a later one dropped says nothing of its leaving)
const _missingLeeway = Duration(seconds: 60);


/// The real time says a vehicle is at the stop a minute and more after it left (`VehicleAtStop`)
const _atStopLag = Duration(minutes: 2);

/// A departure listed leaving now or later had not left this long before (the list a little late on the vehicles)
const _listedLeeway = Duration(seconds: 60);

/// A departure measured leaving (`/lines/{id}/departed`) did a little after the time measured, within this (s): the
/// 23:56 of 10 December was measured at 23:57:32, the user's GPS moving at 23:58:10
const _measuredLag = Duration(seconds: 15);
const _measuredSpread = 25.0;

/// A vehicle not left yet leaves on average this long (s) after now, as far as a measure of its leaving is concerned
const _stillToLeave = 60.0;

/// How likely the real time says what it says against what happened (a vehicle said still at the stop that had left)
const _unlikely = 0.02;

/// Probabilities are never below this, to keep their logarithms
const _tiny = 1e-12;

/// How many of the clock's steps a departure's survival is kept for ([_Hypothesis.survival]): ten minutes of them
const _survivalSteps = 600;

/// At most this many departures are weighed (the likeliest kept)
const _maxHypotheses = 16;

/// What the fix taken in says
@immutable
class BeliefFix {
  const BeliefFix({required this.position, required this.accuracy, required this.at, this.speed});

  final LatLng position;

  /// Meters
  final double accuracy;

  /// When the position was first given (`positionSince`): the same one given again is no new fix
  final DateTime at;

  /// Meters per second, sure of it (`sureSpeed`); null when unknown
  final double? speed;
}

/// What a belief is brought up to date with: the ride and the moves around it, and what the real time says of its
/// departures
@immutable
class RideContext {
  const RideContext({
    required this.ride,
    this.before,
    this.after,
    this.rides,
    this.latest,
    this.ridesAt,
    this.measured,
    this.aimed,
    this.realtime = false,
    this.gone = false,
    this.walking = false,
  });

  final GoStep ride;

  /// The move leading to it, and the one after it, when they are moves
  final GoStep? before;
  final GoStep? after;

  /// The departures seen at its stop (departed ones kept, with their last times), when known; those of the last list
  /// received (what the real time says now), and when it was
  final List<Ride>? rides;
  final List<Ride>? latest;
  final DateTime? ridesAt;

  /// The departures measured leaving its stop
  final List<DepartedRide>? measured;

  /// The departure the plan aims at (`GoState.vehicle`), when known
  final Departure? aimed;

  /// Without the departures known: the line's departures come with real time ([gone]: and the one planned is no longer
  /// among them, it left)
  final bool realtime;
  final bool gone;

  /// The user may still be walking to its stop
  final bool walking;

  double get boarding => ride.stopAlongs.isEmpty ? 0 : ride.stopAlongs.first;

  double get alighting => ride.stopAlongs.isEmpty ? ride.line.length : ride.stopAlongs.last;
}

/// What GO believes of a ride of the journey: on which of the departures seen at its stop the user left, if any, and
/// where along it they are (`docs/go-tracking.md` §3). A Bayes filter over hypotheses, never a rule on a single fix: one
/// per departure seen (and the journey's own one when the real time doesn't give it), one for a vehicle of the line no
/// departure received ([_Hypothesis.unlisted]), and "on none of them yet":
/// - on a departure: until it leaves its stop, the user is where someone waiting for it is (on the way, about the stop,
///   elsewhere about it on foot: nothing tells them apart from waiting); once it left, where its vehicle is by its
///   times, give or take how much it drifts from them; once at the alighting stop, there or on the way after it;
/// - on none of them yet: where someone waiting is.
/// The clock moves each hypothesis on: a departure leaves when its time says (about it, or late; never before the real
/// time last said it at the stop, never after it said it gone; about when it was measured leaving, once it was), a
/// vehicle runs on its times. Each fix weighs every hypothesis by how likely it is where it puts the user, as far as
/// its accuracy tells, and at its speed (principle 8: a rough fix weighs little, a precise one much, an odd one never
/// more than a bounded amount). The plan (the departure aimed at) only says what is likeliest before anything is seen.
/// What GO does follows from the sums ([GoTracker]): on board once the user surely left on one of them, off at the
/// alighting stop once surely there, the departure followed the likeliest one.
@immutable
class RideBelief {
  const RideBelief._({
    required this.step,
    required this.time,
    required this._hypotheses,
    required this.none,
    required this._profiles,
    required this._shares,
    required this.noneShare,
    this.aimed,
    this.fixAt,
    this.evidenceAt,
    this.preciseAt,
    this.ridesAt,
    this.odds = 1,
  });

  /// Nothing seen yet of the ride [step], at [now]
  factory RideBelief.start(int step, DateTime now) =>
      RideBelief._(step: step, time: now, hypotheses: const [], none: 0, profiles: const [], shares: const [], noneShare: 1);

  /// The ride's index in `GoTracker.steps`
  final int step;

  /// When it was last brought up to date
  final DateTime time;

  final List<_Hypothesis> _hypotheses;

  /// Where each departure's vehicle is by its times, along the ride's line as last given
  final List<_Profile> _profiles;

  /// How likely each departure is the user's, all seen so far weighed
  final List<double> _shares;

  /// How likely the user is on none of them, and what the fixes said of it (log likelihood)
  final double noneShare;
  final double none;

  /// The departure the plan aimed at when last given
  final Departure? aimed;

  /// When the position of the last fix taken in was first given; when such a fix was last taken in, and a precise one
  final DateTime? fixAt;
  final DateTime? evidenceAt;
  final DateTime? preciseAt;

  /// When the departures were last taken in
  final DateTime? ridesAt;

  /// How much likelier the last fix taken in made "left on one of them" than "not yet" (a likelihood ratio)
  final double odds;

  /// The probability the user left the stop on one of the departures (on board, or off at the alighting stop)
  double get left {
    var sum = 0.0;
    for (final (index, hypothesis) in _hypotheses.indexed) {
      sum += _shares[index] * (1 - hypothesis.at);
    }
    return sum.clamp(0.0, 1.0);
  }

  /// The probability the user is at the alighting stop, or pulling in to it
  double get alighted {
    var sum = 0.0;
    for (final (index, hypothesis) in _hypotheses.indexed) {
      final arriving = _profiles[index].arrivingCell;
      var there = hypothesis.end;
      for (var i = arriving; i < hypothesis.run.length; i++) {
        there += hypothesis.run[i];
      }
      sum += _shares[index] * there;
    }
    return sum.clamp(0.0, 1.0);
  }

  /// The probability the user is on board, the alighting stop not reached yet
  double get riding => math.max(0, left - alighted);

  /// A fix was taken in less than 30 s ago
  bool freshFix(DateTime now) => evidenceAt != null && now.difference(evidenceAt!) <= _freshFor;

  /// A fix was taken in since [at]
  bool seenSince(DateTime at) => evidenceAt != null && !evidenceAt!.isBefore(at);

  /// A precise fix (the GPS's) was taken in since [at]
  bool preciseSince(DateTime at) => preciseAt != null && !preciseAt!.isBefore(at);

  /// The probability the user left on [departure]
  double onBoardOf(Departure departure) {
    var sum = 0.0;
    for (final (index, hypothesis) in _hypotheses.indexed) {
      if (!hypothesis.unlisted && sameVehicleDeparture(hypothesis.ride.departure, departure)) {
        sum += _shares[index] * (1 - hypothesis.at);
      }
    }
    return sum;
  }

  /// Of the departures the user may have left on, the likeliest, how likely ([probability]) and how much of what left
  /// it is ([share], a vehicle no departure received is included in what left); [planned]: the journey's own departure,
  /// the departures unknown
  ({Ride ride, double probability, double share, bool planned})? get likeliest {
    var best = -1;
    var bestLeft = 0.0;
    for (final (index, hypothesis) in _hypotheses.indexed) {
      final leftOn = _shares[index] * (1 - hypothesis.at);
      if (leftOn > bestLeft && !hypothesis.unlisted) {
        best = index;
        bestLeft = leftOn;
      }
    }
    final all = left;
    if (best < 0 || all <= 0) {
      return null;
    }
    final hypothesis = _hypotheses[best];
    return (ride: hypothesis.asLeft, probability: bestLeft, share: bestLeft / all, planned: hypothesis.planned);
  }

  /// On board: where the user is along the ride's line (m), the median of where every departure left puts them; null
  /// while none surely did
  double? get along => _median((index, hypothesis, add) {
        final profile = _profiles[index];
        for (final (i, mass) in hypothesis.run.indexed) {
          add(profile.alongAt((i + 0.5) * _cell), mass);
        }
        add(profile.alighting, hypothesis.end);
      });

  /// When the vehicle the user is on left its stop, the median of what the departures left say, before [now]
  DateTime? leftAt(DateTime now) {
    final tau = _median((index, hypothesis, add) {
      for (final (i, mass) in hypothesis.run.indexed) {
        add((i + 0.5) * _cell, mass);
      }
      add(_profiles[index].end, hypothesis.end);
    });
    return tau == null ? null : now.subtract(Duration(milliseconds: (tau * 1000).round()));
  }

  /// On board: how long until the alighting stop (s), the median of what the departures left say
  double? get untilArrival => _median((index, hypothesis, add) {
        final end = _profiles[index].end;
        for (final (i, mass) in hypothesis.run.indexed) {
          add(math.max(0, end - (i + 0.5) * _cell), mass);
        }
        add(0, hypothesis.end);
      });

  /// The weighted median of what [each] gives of the departures left on, by how likely
  double? _median(void Function(int index, _Hypothesis hypothesis, void Function(double value, double mass) add) each) {
    final values = <(double, double)>[];
    var total = 0.0;
    for (final (index, hypothesis) in _hypotheses.indexed) {
      final share = _shares[index];
      if (share <= 1e-9) {
        continue;
      }
      each(index, hypothesis, (value, mass) {
        final weight = share * mass;
        if (weight > 1e-12) {
          values.add((value, weight));
          total += weight;
        }
      });
    }
    if (total < 1e-6) {
      return null;
    }
    values.sort((a, b) => a.$1.compareTo(b.$1));
    var sum = 0.0;
    for (final (value, weight) in values) {
      sum += weight;
      if (sum >= total / 2) {
        return value;
      }
    }
    return values.last.$1;
  }

  /// The departure aimed at left without the user, by what the fixes said since (they are still about the stop, not on
  /// it, as far as the fixes tell): when it left; null otherwise, or when nothing was seen since
  DateTime? goneWithout(DateTime now) => _gone(_aimedIndex(_hypotheses, aimed), now);

  /// [departure] left without the user, as [goneWithout] says of the one aimed at: not to be aimed at again
  bool notTaken(Departure departure, DateTime now) =>
      _gone(_hypotheses.indexWhere((hypothesis) => !hypothesis.unlisted && sameVehicleDeparture(hypothesis.ride.departure, departure)),
          now) !=
      null;

  DateTime? _gone(int index, DateTime now) {
    if (index < 0) {
      return null;
    }
    final hypothesis = _hypotheses[index];
    final leaving = hypothesis.leaving();
    final leftAround = leaving.median;
    // Surely left by its time as known (never before the real time last said it still there, about when it was
    // measured leaving). Neither a departure still listed, its time passed, nor one dropped from the list says more: the
    // real time keeps some at the stop a minute after they left (the PEBU of 9:11 on 8 December), and drops others a
    // minute before they leave (the SEBU of 18:20 on 30 November)
    final surely = leaving.cdf(now) >= 0.9;
    final onIt = _shares[index] * (1 - hypothesis.at);
    return surely && onIt <= 0.1 && 1 - left >= 0.7 && seenSince(leftAround) ? leftAround : null;
  }

  /// For debugging: each departure (its number or time), how likely, how much of it is still at its stop and arrived
  @override
  String toString() {
    String clock(DateTime time) => time.toLocal().toIso8601String().substring(11, 19);
    final parts = [
      for (final (index, hypothesis) in _hypotheses.indexed)
        if (_shares[index] >= 0.01)
          '${hypothesis.unlisted ? 'any' : hypothesis.ride.departure.trainNumber ?? clock(hypothesis.ride.departure.time)}'
              '${hypothesis.planned ? '*' : ''}:${(_shares[index] * 100).round()}%'
              '(at ${(hypothesis.at * 100).round()} end ${(hypothesis.end * 100).round()})',
    ];
    return 'left ${(left * 100).round()}% alighted ${(alighted * 100).round()}% none ${(noneShare * 100).round()}% '
        'odds ${odds.toStringAsFixed(1)} ${parts.join(' ')}';
  }

  /// The user says they boarded: they left on one of the departures, just now (those not left yet)
  RideBelief boarded() {
    final hypotheses = [
      for (final hypothesis in _hypotheses)
        hypothesis.run.isEmpty
            ? hypothesis
            : hypothesis.copyWith(at: 0, run: Float64List.fromList(hypothesis.run)..[0] += hypothesis.at),
    ];
    return RideBelief._(
      step: step,
      time: time,
      hypotheses: hypotheses,
      none: none - 50,
      profiles: _profiles,
      shares: _sharesOf(hypotheses, none - 50, aimed, null),
      noneShare: 0,
      aimed: aimed,
      fixAt: fixAt,
      evidenceAt: evidenceAt,
      preciseAt: preciseAt,
      ridesAt: ridesAt,
      odds: odds,
    );
  }

  /// Brought up to [now]: the departures as [context] gives them, the clock, and [fix] when it is a new one
  RideBelief next(RideContext context, DateTime now, {BeliefFix? fix}) {
    final aimed = context.aimed ?? this.aimed;
    final fresh = context.rides != null && context.ridesAt != null && (ridesAt == null || context.ridesAt!.isAfter(ridesAt!));
    var hypotheses = _merged(context, now, aimed, fresh);
    final profiles = [for (final hypothesis in hypotheses) _Profile.of(context.ride, hypothesis.ride)];

    // The clock: each departure leaves as what is known of it says, each vehicle runs on
    final seconds = now.difference(time).inMilliseconds / 1000;
    hypotheses = [
      for (final (index, hypothesis) in hypotheses.indexed)
        seconds > 0 ? hypothesis.forward(profiles[index], time, now) : hypothesis.fit(profiles[index]),
    ];

    // Said still at the stop since: it hadn't left; gone from the list: maybe it left
    hypotheses = [
      for (final (index, hypothesis) in hypotheses.indexed) hypothesis.notLeftBefore(profiles[index], now).goneFromList(now),
    ];

    // Measured leaving: where its vehicle is now, and how well that fits what the fixes said of it
    final measured = context.measured;
    if (measured != null && measured.isNotEmpty) {
      hypotheses = [
        for (final (index, hypothesis) in hypotheses.indexed)
          switch (hypothesis.unlisted ? null : _measuredOf(hypothesis.ride.departure, measured)) {
            final leftAt? when hypothesis.measured != leftAt => hypothesis.measuredLeaving(leftAt, profiles[index], now),
            _ => hypothesis,
          },
      ];
    }

    // A fix: every hypothesis weighed by how likely it puts the user where the fix is
    var none = this.none;
    var odds = this.odds;
    var fixAt = this.fixAt;
    var evidenceAt = this.evidenceAt;
    var preciseAt = this.preciseAt;
    final age = fix == null ? null : now.difference(fix.at);
    if (fix != null && age != null && age <= _freshFor && fix.accuracy <= _uselessAccuracy && (fixAt == null || fix.at.isAfter(fixAt))) {
      final weight = fixAt == null ? 1.0 : (fix.at.difference(fixAt).inMilliseconds / 1000 / _independent).clamp(0.2, 1.0);
      final seen = _Seen(context, fix);
      final waiting = seen.waiting(context);
      final alighted = seen.alighted(context);
      final before = _sharesOf(hypotheses, none, aimed, context.ride.section.departure);
      var leftLikelihood = 0.0;
      var leftMass = 0.0;
      final weighed = <_Hypothesis>[];
      for (final (index, hypothesis) in hypotheses.indexed) {
        final profile = profiles[index];
        final likelihoods = Float64List(hypothesis.run.length);
        var riding = 0.0;
        var rode = 0.0;
        for (var i = 0; i < likelihoods.length; i++) {
          final tau = (i + 0.5) * _cell;
          final likelihood = seen.riding(context, profile.alongAt(tau), profile.motionAt(tau));
          likelihoods[i] = likelihood;
          riding += hypothesis.run[i] * likelihood;
          rode += hypothesis.run[i];
        }
        leftLikelihood += before[index] * (riding + hypothesis.end * alighted);
        leftMass += before[index] * (rode + hypothesis.end);
        weighed.add(hypothesis.weighed(likelihoods, waiting, alighted, weight));
      }
      hypotheses = weighed;
      none += weight * math.log(waiting);
      odds = leftMass <= 1e-9 ? 1 : leftLikelihood / leftMass / waiting;
      fixAt = fix.at;
      evidenceAt = now;
      if (fix.accuracy <= _preciseAccuracy) {
        preciseAt = now;
      }
    }

    // Never more than a few: the least likely forgotten (but the one aimed at)
    var shares = _sharesOf(hypotheses, none, aimed, context.ride.section.departure);
    var kept = profiles;
    if (hypotheses.length > _maxHypotheses) {
      final order = [for (var i = 0; i < hypotheses.length; i++) i]..sort((a, b) => shares[b].compareTo(shares[a]));
      final aimedIndex = _aimedIndex(hypotheses, aimed);
      final unlistedIndex = hypotheses.indexWhere((hypothesis) => hypothesis.unlisted);
      final keep = {...order.take(_maxHypotheses), if (aimedIndex >= 0) aimedIndex, if (unlistedIndex >= 0) unlistedIndex};
      final indices = [for (var i = 0; i < hypotheses.length; i++) if (keep.contains(i)) i];
      hypotheses = [for (final i in indices) hypotheses[i]];
      kept = [for (final i in indices) profiles[i]];
      shares = _sharesOf(hypotheses, none, aimed, context.ride.section.departure);
    }
    var total = 0.0;
    for (final share in shares) {
      total += share;
    }
    return RideBelief._(
      step: step,
      time: now.isAfter(time) ? now : time,
      hypotheses: hypotheses,
      none: none,
      profiles: kept,
      shares: shares,
      noneShare: math.max(0, 1 - total),
      aimed: aimed,
      fixAt: fixAt,
      evidenceAt: evidenceAt,
      preciseAt: preciseAt,
      ridesAt: fresh ? context.ridesAt : ridesAt,
      odds: odds,
    );
  }

  /// The departures as [context] gives them: new ones weighed from now, those received again with what the real time
  /// now says of them, cancelled ones dropped; the journey's own departure while they are unknown
  List<_Hypothesis> _merged(RideContext context, DateTime now, Departure? aimed, bool fresh) {
    final rides = context.rides;
    var list = [..._hypotheses];
    if (!list.any((hypothesis) => hypothesis.unlisted)) {
      final section = context.ride.section;
      final from = now.subtract(_unlistedBefore);
      final ride = Ride(
        departure: Departure(time: from, realtime: false),
        destination: section.to?.name ?? '',
        arrivalAt: from.add(section.arrival.difference(section.departure)),
        stops: section.stops,
      );
      list.add(_Hypothesis.leaving(ride, now, none, unlisted: true));
    }
    if (rides == null || rides.isEmpty) {
      final planned = list.indexWhere((hypothesis) => hypothesis.planned);
      final ride = _plannedRide(context, aimed);
      // The departure aimed at comes with what the real time says of it now (at the stop, gone, still to leave)
      final seenAt = aimed != null && context.realtime ? now : null;
      if (list.every((hypothesis) => hypothesis.unlisted)) {
        list.add(_Hypothesis.leaving(ride, now, none, planned: true, missingAt: context.gone ? now : null, seenAt: seenAt));
      } else if (planned >= 0) {
        // Another departure aimed at (one chosen): the one planned is now that one
        final same = sameVehicleDeparture(list[planned].ride.departure, ride.departure);
        list[planned] = (same ? list[planned] : list[planned].copyWith(ride: ride)).seen(ride, seenAt);
      }
      return list;
    }
    final plannedIndex = list.indexWhere((hypothesis) => hypothesis.planned);
    final planned = plannedIndex < 0 ? null : list.removeAt(plannedIndex);
    final added = <_Hypothesis>[];
    final seenAt = fresh ? context.ridesAt : null;
    final latest = context.latest;
    for (final ride in rides) {
      final index = list.indexWhere((hypothesis) => !hypothesis.unlisted && sameDeparture(hypothesis.ride, ride));
      if (ride.departure.cancelled) {
        if (index >= 0) {
          list.removeAt(index);
        }
        continue;
      }
      // What the real time says of it now, when it is in the last list received (not one only kept since, its last
      // times then)
      final listedAt = latest == null || latest.any((other) => sameDeparture(other, ride)) ? seenAt : null;
      if (index >= 0) {
        list[index] = list[index].seen(ride, listedAt);
        continue;
      }
      final time = ride.departure.time;
      if (time.isBefore(now.subtract(_pastWindow)) || time.isAfter(now.add(_futureWindow))) {
        continue;
      }
      final hypothesis = _Hypothesis.leaving(ride, now, none, seenAt: listedAt);
      added.add(hypothesis);
      list.add(hypothesis);
    }
    // What was seen of the journey's own departure, the departures unknown, is now its own once listed (the same
    // vehicle, else the one leaving closest to it, within two minutes); none of them, it stays, as the real time no
    // longer gives it (it may have left: GO started after it did)
    if (planned != null) {
      var target = added.where((hypothesis) => sameVehicleDeparture(hypothesis.ride.departure, planned.ride.departure)).firstOrNull;
      target ??= added.fold<_Hypothesis?>(null, (best, hypothesis) {
        final gap = hypothesis.ride.departure.time.difference(planned.ride.departure.time).abs();
        if (gap > const Duration(minutes: 2)) {
          return best;
        }
        return best == null || gap < best.ride.departure.time.difference(planned.ride.departure.time).abs() ? hypothesis : best;
      });
      if (target != null) {
        final index = list.indexOf(target);
        list[index] = target.copyWith(at: planned.at, run: planned.run, end: planned.end, log: planned.log);
      } else {
        list.add(planned);
      }
    } else {
      // The journey's own departure, never listed (gone before the departures came: the user said they were at the stop
      // after it left): weighed all the same, as gone from the list
      final own = _plannedRide(context, aimed);
      final listed = list.any((hypothesis) =>
          !hypothesis.unlisted &&
          (sameVehicleDeparture(hypothesis.ride.departure, own.departure) ||
              hypothesis.ride.departure.time.difference(own.departure.time).abs() <= const Duration(minutes: 2)));
      if (!listed && !own.departure.time.isBefore(now.subtract(_pastWindow))) {
        list.add(_Hypothesis.leaving(own, now, none, planned: true));
      }
    }
    // Gone from the list: maybe it left (an empty list says nothing: the real time out for a moment)
    if (seenAt != null && (latest == null || latest.isNotEmpty)) {
      final listed = latest ?? rides;
      list = [
        for (final hypothesis in list)
          hypothesis.unlisted || listed.any((ride) => sameDeparture(ride, hypothesis.ride)) ? hypothesis : hypothesis.missing(seenAt),
      ];
    }
    return list;
  }

  /// The journey's own departure, while the departures are unknown: the one aimed at when known
  static Ride _plannedRide(RideContext context, Departure? aimed) {
    final section = context.ride.section;
    final duration = section.arrival.difference(section.departure);
    final departure = aimed ?? Departure(time: section.departure, aimedTime: section.departure, realtime: context.realtime);
    return Ride(departure: departure, destination: section.to?.name ?? '', arrivalAt: departure.time.add(duration), stops: section.stops);
  }

  /// When [departure] was measured leaving, if it was: found by its train number, else its scheduled time
  static DateTime? _measuredOf(Departure departure, List<DepartedRide> measured) {
    for (final ride in measured) {
      final same = departure.trainNumber != null && ride.trainNumber != null
          ? ride.trainNumber == departure.trainNumber
          : ride.aimedTime != null && ride.aimedTime == departure.aimedTime;
      if (same) {
        return ride.leftAt;
      }
    }
    return null;
  }

  /// The hypothesis of the departure aimed at ([aimed], else the journey's own), -1 when none
  static int _aimedIndex(List<_Hypothesis> hypotheses, Departure? aimed) {
    final index = aimed == null
        ? -1
        : hypotheses.indexWhere((hypothesis) => !hypothesis.unlisted && sameVehicleDeparture(hypothesis.ride.departure, aimed));
    return index >= 0 ? index : hypotheses.indexWhere((hypothesis) => hypothesis.planned);
  }

  /// The log of how likely a departure leaving [gap] after the one aimed at is, before anything is seen
  static double _timeWeight(Duration gap) {
    final seconds = gap.inMilliseconds / 1000;
    final weight = -seconds.abs() / _timeScale;
    return seconds < 0 ? math.max(weight, math.log(_earlierWeight)) : weight;
  }

  /// How likely each hypothesis is (the rest is "none of them"): what the plan says before anything is seen, times what
  /// the fixes said ([_Hypothesis.log], [none])
  static List<double> _sharesOf(List<_Hypothesis> hypotheses, double none, Departure? aimed, DateTime? planned) {
    if (hypotheses.isEmpty) {
      return const [];
    }
    final aimedIndex = _aimedIndex(hypotheses, aimed);
    final reference = aimedIndex >= 0 ? hypotheses[aimedIndex].ride.departure.time : aimed?.time ?? planned ?? hypotheses.first.ride.departure.time;
    final logs = [
      for (final (index, hypothesis) in hypotheses.indexed)
        (index == aimedIndex
                ? math.log(_aimedWeight)
                : hypothesis.unlisted
                    ? math.log(_unlistedWeight)
                    : _timeWeight(hypothesis.ride.departure.time.difference(reference))) +
            hypothesis.log,
    ];
    final noneLog = math.log(_noneWeight) + none;
    final top = logs.fold(noneLog, math.max);
    var total = math.exp(noneLog - top);
    final weights = [for (final log in logs) math.exp(log - top)];
    for (final weight in weights) {
      total += weight;
    }
    return [for (final weight in weights) weight / total];
  }
}

/// A departure the user may leave on, and what is believed of it, given that they do
@immutable
class _Hypothesis {
  const _Hypothesis({
    required this.ride,
    required this.at,
    required this.run,
    required this.end,
    required this.log,
    this.planned = false,
    this.arrivedAt,
    this.departedAt,
    this.missingAt,
    this.measured,
    this.arrivedWeighed,
    this.missingWeighed = false,
    this.survival = const [],
    this.unlisted = false,
  });

  /// [ride] as known at [now] ([seenAt]: received then), what the fixes said so far ([log]) being what they said of none
  /// of the departures: left as what is known of it says, nothing seen of it since
  factory _Hypothesis.leaving(Ride ride, DateTime now, double log,
      {bool planned = false, bool unlisted = false, DateTime? missingAt, DateTime? seenAt}) {
    final made = _Hypothesis(
        ride: ride, at: 1, run: Float64List(0), end: 0, log: log, planned: planned, unlisted: unlisted, missingAt: missingAt);
    final seen = unlisted ? made : made.seen(ride, seenAt);
    // When it was said at the stop so far is in what its time says from now on
    final hypothesis = seen.copyWith(arrivedWeighed: seen.arrivedAt);
    final leaving = hypothesis.leaving();
    // An hour of its run, made as long as it is once known ([fit])
    const cells = 720;
    final run = Float64List(cells);
    for (var i = 0; i < cells; i++) {
      run[i] = math.max(0, leaving.cdf(now.subtract(_seconds(i * _cell))) - leaving.cdf(now.subtract(_seconds((i + 1) * _cell))));
    }
    final end = leaving.cdf(now.subtract(_seconds(cells * _cell)));
    final at = 1 - leaving.cdf(now);
    return hypothesis.copyWith(at: at, run: run, end: end, survival: [(now, math.log(math.max(_tiny, at)))]);
  }

  /// The departure, as last received
  final Ride ride;

  /// Not left its stop yet: the user is where someone waiting for it is
  final double at;

  /// Left: by schedule time since it did, in cells of [_cell] s
  final Float64List run;

  /// At the alighting stop
  final double end;

  /// What the fixes said of it so far (log likelihood)
  final double log;

  /// The journey's own departure, the departures unknown
  final bool planned;

  /// None of the departures received: a vehicle of the line leaving at any time from when it was made (its [ride]'s
  /// departure time), on the journey's times; never followed, never said gone
  final bool unlisted;

  /// Not left by then, as the real time said (status `arrived`, `atStop` less its lag, listed leaving still to come);
  /// first said gone (`departed`), or gone from the list; measured leaving
  final DateTime? arrivedAt;
  final DateTime? departedAt;
  final DateTime? missingAt;
  final DateTime? measured;

  /// The [arrivedAt] the hypothesis was last weighed by ([notLeftBefore]); [missingAt] weighed ([goneFromList])
  final DateTime? arrivedWeighed;
  final bool missingWeighed;

  /// Since then, at each step the clock brought it ([forward]), how likely it was by its time alone (as then known) not
  /// to have left yet (log): what its being said still there later is weighed against
  final List<(DateTime, double)> survival;

  /// When it leaves, as far as what is known of it tells
  _Leaving leaving() => unlisted
      ? _Leaving(ride.departure.time, 1, 1, _unlistedEvery)
      : _Leaving.of(ride.departure, measured: measured, after: arrivedAt, before: departedAt);

  /// Its ride as it left: on its measured time, its stops' times and its arrival shifted as much (a late train whose
  /// listed time was never updated)
  Ride get asLeft {
    final leftAt = measured;
    if (leftAt == null) {
      return ride;
    }
    final shift = leftAt.difference(ride.departure.time);
    return ride.copyWith(
      departure: ride.departure.copyWith(time: leftAt),
      arrivalAt: ride.arrivalAt?.add(shift),
      stops: [for (final stop in ride.stops) stop.copyWith(time: stop.time?.add(shift))],
    );
  }

  _Hypothesis copyWith({Ride? ride, double? at, Float64List? run, double? end, double? log, DateTime? arrivedAt,
          DateTime? departedAt, DateTime? Function()? missingAt, DateTime? measured, DateTime? arrivedWeighed,
          bool? missingWeighed, List<(DateTime, double)>? survival}) =>
      _Hypothesis(
        ride: ride ?? this.ride,
        at: at ?? this.at,
        run: run ?? this.run,
        end: end ?? this.end,
        log: log ?? this.log,
        planned: planned,
        unlisted: unlisted,
        arrivedAt: arrivedAt ?? this.arrivedAt,
        departedAt: departedAt ?? this.departedAt,
        missingAt: missingAt != null ? missingAt() : this.missingAt,
        measured: measured ?? this.measured,
        arrivedWeighed: arrivedWeighed ?? this.arrivedWeighed,
        missingWeighed: missingWeighed ?? this.missingWeighed,
        survival: survival ?? this.survival,
      );

  /// Received again at [at] (null: the same list as before): what the real time now says of it
  _Hypothesis seen(Ride ride, DateTime? at) {
    if (at == null) {
      return identical(ride, this.ride) ? this : copyWith(ride: ride);
    }
    final departure = ride.departure;
    var arrived = arrivedAt;
    void notBefore(DateTime time) => arrived = arrived == null || time.isAfter(arrived!) ? time : arrived;
    if (departure.status == DepartureStatus.arrived) {
      notBefore(at);
    } else if (departure.atStop == true) {
      notBefore(at.subtract(_atStopLag));
    }
    // Still listed, leaving now or later (a late train's time put back minute after minute: the Saint-Lazare 18:20 of
    // 30 November, said 18:21, 18:22, 18:23, left at 18:26): not gone a minute before. Not one listed as it was, its
    // time passed: the real time keeps some a while after they left (the POVA of 13:30 on 29 November, said at the stop
    // three minutes after it left)
    if (!departure.departed && !departure.cancelled && !departure.time.isBefore(at.subtract(_listedLeeway))) {
      notBefore(at.subtract(_listedLeeway));
    }
    return copyWith(
      ride: ride,
      arrivedAt: arrived,
      departedAt: departure.departed ? departedAt ?? at : null,
      // Listed again: it hadn't left
      missingAt: () => null,
      missingWeighed: false,
    );
  }

  /// Gone from the list received at [at]: it left about then, if its time had come
  _Hypothesis missing(DateTime at) =>
      missingAt != null || ride.departure.time.isAfter(at.add(_missingLeeway)) ? this : copyWith(missingAt: () => at);

  /// Said not left before [arrivedAt] (since it was last weighed by it): what left earlier wasn't it, and what the fixes
  /// said of it is weighed again by it, against what its time alone said of that (no fix at the stop is held against
  /// a train its time had gone, once it is said still there: the 18:20 of 30 November at Saint-Lazare; the user gone,
  /// a ghost still said leaving is not theirs: the NOPE of 18:09 on 7 December)
  _Hypothesis notLeftBefore(_Profile profile, DateTime now) {
    final arrived = arrivedAt;
    final weighed = arrivedWeighed;
    if (arrived == null || weighed != null && !arrived.isAfter(weighed) || arrived.isAfter(now)) {
      return this;
    }
    // How likely, by its times as known meanwhile, it was not to have left before then
    var survived = 0.0;
    for (final (time, log) in survival) {
      if (time.isAfter(arrived)) {
        break;
      }
      survived = log;
    }
    final notLeft = math.exp(survived);
    final expected = notLeft + _unlikely * (1 - notLeft);
    final rebased = [for (final (time, log) in survival) if (time.isAfter(arrived)) (time, log - survived)];
    final since = now.difference(arrived).inMilliseconds / 1000;
    final run = Float64List(this.run.length);
    var total = at;
    for (var i = 0; i < run.length; i++) {
      run[i] = this.run[i] * ((i + 0.5) * _cell > since + _cell ? _unlikely : 1);
      total += run[i];
    }
    final end = this.end * (profile.end > since ? _unlikely : 1);
    total += end;
    if (total <= 0 || !total.isFinite || expected <= 0) {
      return copyWith(arrivedWeighed: arrived, survival: rebased);
    }
    for (var i = 0; i < run.length; i++) {
      run[i] /= total;
    }
    final evidence = math.log(total / expected).clamp(-6.0, 6.0);
    return copyWith(at: at / total, run: run, end: end / total, log: log + evidence, arrivedWeighed: arrived, survival: rebased);
  }

  /// Gone from the list since [missingAt]: likely left, though the real time drops a departure still to leave now and
  /// then (the Saint-Lazare 18:20 of 30 November, dropped at 18:24, listed again at 18:25, left at 18:26; the metro 1
  /// of 16:22 at La Défense, 6 December, dropped half a minute before it left): weighed once, never a certainty
  _Hypothesis goneFromList(DateTime now) {
    if (missingAt == null || missingWeighed) {
      return this;
    }
    final notLeft = 1 - leaving().cdf(now);
    final expected = notLeft * _droppedStill + 1 - notLeft;
    final total = at * _droppedStill + 1 - at;
    if (total <= 0 || expected <= 0) {
      return copyWith(missingWeighed: true);
    }
    final run = Float64List.fromList([for (final mass in this.run) mass / total]);
    final evidence = math.log(total / expected).clamp(-6.0, 6.0);
    return copyWith(at: at * _droppedStill / total, run: run, end: end / total, log: log + evidence, missingWeighed: true);
  }

  /// Its cells as many as its vehicle's run takes ([profile]): beyond it, at the alighting stop
  _Hypothesis fit(_Profile profile) {
    final cells = profile.cells;
    if (cells == run.length) {
      return this;
    }
    final fitted = Float64List(cells);
    var end = this.end;
    for (var i = 0; i < run.length; i++) {
      if (i < cells) {
        fitted[i] = run[i];
      } else {
        end += run[i];
      }
    }
    return copyWith(run: fitted, end: end);
  }

  /// Brought from [from] to [to]: the share of it still at its stop that leaves meanwhile, the vehicle running on
  _Hypothesis forward(_Profile profile, DateTime from, DateTime to) {
    final fitted = fit(profile);
    final seconds = to.difference(from).inMilliseconds / 1000;
    final leaving = this.leaving();
    final before = leaving.cdf(from);
    final hazard = before >= 1 - 1e-9 ? 1.0 : ((leaving.cdf(to) - before) / (1 - before)).clamp(0.0, 1.0);
    final departing = fitted.at * hazard;
    final cells = fitted.run.length;
    final moved = Float64List(cells);
    var end = fitted.end;

    // The vehicles running: on by [seconds] of their times, give or take their drift
    final shift = seconds / _cell;
    final spread = math.max(0.25, math.sqrt(_drift * seconds) / _cell);
    final low = math.max(-cells, (shift - 4 * spread).floor() - 1);
    final high = math.min(cells + 1, (shift + 4 * spread).ceil() + 1);
    final weights = <double>[];
    var total = 0.0;
    for (var k = low; k <= high; k++) {
      final weight = _normalCdf((k + 0.5 - shift) / spread) - _normalCdf((k - 0.5 - shift) / spread);
      weights.add(weight);
      total += weight;
    }
    if (high < low || total <= 0) {
      end += fitted.run.fold(0.0, (sum, mass) => sum + mass);
    } else {
      for (var i = 0; i < cells; i++) {
        final mass = fitted.run[i];
        if (mass <= 0) {
          continue;
        }
        for (var k = low; k <= high; k++) {
          final share = mass * weights[k - low] / total;
          final j = i + k;
          if (j >= cells) {
            end += share;
          } else {
            moved[j < 0 ? 0 : j] += share;
          }
        }
      }
    }

    // Those leaving meanwhile: anywhere in it, so run from nothing to all of it since
    if (departing > 0) {
      final span = math.max(seconds, 1e-3);
      for (var j = 0; j < cells && j * _cell < span; j++) {
        final overlap = math.min(span, (j + 1) * _cell) - j * _cell;
        moved[j] += departing * overlap / span;
      }
      if (cells * _cell < span) {
        end += departing * (span - cells * _cell) / span;
      }
    }
    final survived = (survival.isEmpty ? 0.0 : survival.last.$2) + math.log(math.max(_tiny, 1 - hazard));
    final kept = survival.length < _survivalSteps ? survival : survival.sublist(survival.length - _survivalSteps + 1);
    return fitted.copyWith(at: fitted.at - departing, run: moved, end: end, survival: [...kept, (to, survived)]);
  }

  /// Weighed by a fix: [likelihoods] of each of its cells, [waiting] while at its stop, [alighted] once off, all to the
  /// power [weight] (fixes close together say partly the same thing)
  _Hypothesis weighed(Float64List likelihoods, double waiting, double alighted, double weight) {
    double power(double likelihood) => weight == 1 ? likelihood : math.pow(likelihood, weight).toDouble();
    final waitingWeighed = power(waiting);
    final alightedWeighed = power(alighted);
    final run = Float64List(this.run.length);
    var total = at * waitingWeighed + end * alightedWeighed;
    for (var i = 0; i < run.length; i++) {
      run[i] = this.run[i] * power(likelihoods[i]);
      total += run[i];
    }
    if (total <= 0 || !total.isFinite) {
      return this;
    }
    for (var i = 0; i < run.length; i++) {
      run[i] /= total;
    }
    return copyWith(at: at * waitingWeighed / total, run: run, end: end * alightedWeighed / total, log: log + math.log(total));
  }

  /// Measured leaving at [leftAt] (received at [now]): its vehicle now about that long on its way; likelier the better
  /// the fixes had it so, less likely the worse (against what its time alone said of that measure)
  _Hypothesis measuredLeaving(DateTime leftAt, _Profile profile, DateTime now) {
    final expected = leaving().density(leftAt, _measuredSpread);
    final elapsed = now.difference(leftAt).inMilliseconds / 1000;
    final spread = math.sqrt(_measuredSpread * _measuredSpread + _drift * math.max(0, elapsed));
    final run = Float64List(this.run.length);
    // Not left yet: it would leave a while after now (its late leavings), not at the time measured
    final atLikelihood = _normalDensity(elapsed + _stillToLeave, _measuredSpread);
    final endLikelihood = _normalDensity(math.max(0, profile.end - elapsed), spread);
    var total = at * atLikelihood + end * endLikelihood;
    for (var i = 0; i < run.length; i++) {
      run[i] = this.run[i] * _normalDensity((i + 0.5) * _cell - elapsed, spread);
      total += run[i];
    }
    final measuredSelf = copyWith(measured: leftAt);
    if (total <= 0 || expected <= 0 || !total.isFinite) {
      return measuredSelf;
    }
    for (var i = 0; i < run.length; i++) {
      run[i] /= total;
    }
    final evidence = math.log(total / expected).clamp(-6.0, 4.0);
    return measuredSelf.copyWith(at: at * atLikelihood / total, run: run, end: end * endLikelihood / total, log: log + evidence);
  }
}

/// When a departure leaves its stop, as far as the real time tells (a distribution over time): about its time (within
/// half a minute with real time, more when only scheduled), with a share of late leavings (a late train whose time isn't
/// updated: the Saint-Lazare 18:20 of 30 November left at 18:26); about when it was measured leaving, once it was; never
/// before the real time last said it at the stop, never after it first said it gone
@immutable
class _Leaving {
  const _Leaving(this.center, this.spread, this.lateShare, this.lateMean, {this.after, this.before});

  factory _Leaving.of(Departure departure, {DateTime? measured, DateTime? after, DateTime? before}) {
    if (measured != null) {
      return _Leaving(measured.add(_measuredLag), _measuredSpread, 0.02, 60);
    }
    final bounds = (after: after != null && before != null && !after.isBefore(before) ? null : after, before: before);
    return departure.realtime
        ? _Leaving(departure.time, 25, 0.15, 120, after: bounds.after, before: bounds.before)
        : _Leaving(departure.time, 40, 0.3, 150, after: bounds.after, before: bounds.before);
  }

  final DateTime center;

  /// Seconds
  final double spread;

  /// The share of late leavings, and how late on average (s)
  final double lateShare;
  final double lateMean;

  /// It had not left then; it had left then
  final DateTime? after;
  final DateTime? before;

  double _raw(DateTime t) {
    final x = t.difference(center).inMilliseconds / 1000;
    final late = x <= 0 ? 0.0 : 1 - math.exp(-x / lateMean);
    return (1 - lateShare) * _normalCdf(x / spread) + lateShare * late;
  }

  /// The probability it left by [t]
  double cdf(DateTime t) {
    final after = this.after;
    final before = this.before;
    if (before != null && !t.isBefore(before)) {
      return 1;
    }
    if (after != null && !t.isAfter(after)) {
      return 0;
    }
    final low = after == null ? 0.0 : _raw(after);
    final high = before == null ? 1.0 : _raw(before);
    if (high - low < 1e-9) {
      // Its time out of what was seen of it: between the two, evenly
      if (after != null && before != null) {
        return t.difference(after).inMilliseconds / before.difference(after).inMilliseconds;
      }
      return before != null ? 0 : 1;
    }
    return ((_raw(t) - low) / (high - low)).clamp(0.0, 1.0);
  }

  /// About when it leaves: as likely before as after
  DateTime get median {
    var low = (after ?? center.subtract(const Duration(minutes: 10))).millisecondsSinceEpoch.toDouble();
    var high = (before ?? center.add(const Duration(minutes: 30))).millisecondsSinceEpoch.toDouble();
    for (var i = 0; i < 40 && high - low > 500; i++) {
      final middle = (low + high) / 2;
      cdf(DateTime.fromMillisecondsSinceEpoch(middle.round(), isUtc: center.isUtc)) < 0.5 ? low = middle : high = middle;
    }
    return DateTime.fromMillisecondsSinceEpoch(((low + high) / 2).round(), isUtc: center.isUtc);
  }

  /// How likely it left at [t], as measured within [blur] (s): a density per second
  double density(DateTime t, double blur) {
    final x = t.difference(center).inMilliseconds / 1000;
    final late = x <= 0 ? 0.0 : math.exp(-x / lateMean) / lateMean;
    return (1 - lateShare) * _normalDensity(x, math.sqrt(spread * spread + blur * blur)) + lateShare * late;
  }
}

enum _Motion { running, pulling, standing }

/// Where a departure's vehicle is along the ride's line by its times: schedule seconds since it left the boarding stop
/// to meters along, standing at each stop it serves on the way. Its stops unknown (a metro's real time), from its stop
/// to the alighting one at the same pace.
class _Profile {
  _Profile._(this._taus, this._alongs, this.alighting, this.arriving);

  factory _Profile.of(GoStep ride, Ride candidate) {
    final line = ride.line;
    final boarding = ride.stopAlongs.isEmpty ? 0.0 : ride.stopAlongs.first;
    final alighting = ride.stopAlongs.isEmpty ? line.length : ride.stopAlongs.last;
    final stops = candidate.stops;
    final first = stops.firstOrNull?.time;
    final taus = <double>[];
    final alongs = <double>[];
    if (stops.length >= 2 && first != null && stops.every((stop) => stop.time != null)) {
      final dwell = _dwellOf(ride.section.line?.mode);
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
      final section = ride.section;
      final arrival = candidate.arrivalAt;
      final listed = arrival == null ? 0.0 : arrival.difference(candidate.departure.time).inMilliseconds / 1000;
      final planned = section.arrival.difference(section.departure).inMilliseconds / 1000;
      final total = listed >= 60 ? listed : math.max(60.0, planned);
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
    return _Profile._(taus, alongs, to, arriving);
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
  int get cells => math.max(1, (end / _cell).ceil());

  /// The first cell pulling in to the alighting stop
  int get arrivingCell => math.max(0, (arriving / _cell).floor());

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

  _Motion motionAt(double tau) {
    if (tau <= 0 || tau >= _taus.last) {
      return _Motion.standing;
    }
    for (var k = 1; k < _taus.length; k++) {
      if (tau < _taus[k]) {
        if (_alongs[k] == _alongs[k - 1]) {
          return _Motion.standing;
        }
        return tau - _taus[k - 1] < _pulling || _taus[k] - tau < _pulling ? _Motion.pulling : _Motion.running;
      }
    }
    return _Motion.standing;
  }

  /// How long a vehicle stands at each stop on the way (s)
  static double _dwellOf(TransportMode? mode) => switch (mode) {
        TransportMode.rer || TransportMode.transilien || TransportMode.ter => 40,
        TransportMode.bus || TransportMode.noctilien => 15,
        _ => 20,
      };
}

/// A fix, as the hypotheses see it: where along the ride's line and how far off it, how sure
class _Seen {
  _Seen(RideContext context, BeliefFix fix)
      : precise = fix.accuracy <= _preciseAccuracy,
        outliers = fix.accuracy <= _preciseAccuracy ? _preciseOutliers : _roughOutliers,
        floor = fix.accuracy <= _preciseAccuracy ? _floor : _roughFloor,
        fast = fix.speed == null ? null : fix.speed! >= _fastSpeed,
        accuracy = fix.accuracy {
    final projection = context.ride.line.project(fix.position);
    along = projection?.along ?? 0;
    off = projection?.distance ?? 1e6;
    before = _walk(context.before, fix.position);
    after = _walk(context.after, fix.position);
  }

  final bool precise;
  final double outliers;
  final double floor;
  final bool? fast;
  final double accuracy;
  late final double along;
  late final double off;

  /// How far from the move before the ride, and from the one after it, and how long it is
  late final (double, double)? before;
  late final (double, double)? after;

  /// How far off a fix may be, its accuracy and the [error] of what it is compared with added: as its accuracy says,
  /// or as a wrong one ([wide])
  double _sigma(double error, bool wide) {
    final sigma = accuracy * accuracy + error * error;
    return math.sqrt(wide ? sigma + _outlierError * _outlierError : sigma);
  }

  static (double, double)? _walk(GoStep? step, LatLng position) {
    if (step == null || step.line.points.isEmpty) {
      return null;
    }
    return (step.line.project(position)?.distance ?? 1e6, math.max(100.0, step.line.length));
  }

  /// How likely on [walk] (from [_walk])
  double? _onWalk((double, double)? walk, bool wide) =>
      walk == null ? null : _normalDensity(walk.$1, _sigma(_walkError, wide)) / walk.$2;

  /// How likely the fix is where it is and at its speed, [place] saying how likely where it is by its accuracy (false)
  /// and as a wrong one (true), the user in [motion] (null: on foot): a wrong one's speed says nothing
  double _robust(double Function(bool wide) place, _Motion? motion) {
    final fast = this.fast;
    final wrongSpeed = fast == null ? 1.0 : (fast ? _outlierFast : 1 - _outlierFast);
    return (1 - outliers) * place(false) * _speed(motion) + outliers * place(true) * wrongSpeed;
  }

  /// How likely a fix this fast is in a vehicle in [motion], or on foot (null)
  double _speed(_Motion? motion) {
    final fast = this.fast;
    if (fast == null) {
      return 1;
    }
    final p = switch (motion) {
      _Motion.running => precise ? 0.8 : 0.55,
      _Motion.pulling => precise ? 0.4 : 0.35,
      _Motion.standing => precise ? 0.04 : 0.15,
      null => precise ? 0.01 : 0.12,
    };
    return fast ? p : 1 - p;
  }

  /// Not left yet: on the way to the stop, or about it (its station, its platform: a vehicle's length after its point),
  /// or elsewhere about it on foot
  double waiting(RideContext context) {
    final stop = context.boarding;
    final share = context.walking ? 0.7 : 0.2;
    double place(bool wide) {
      final station = _box(along, stop - _behind, stop + context.ride.platformLength, _sigma(_alongError, wide)) *
          (_platformShare * _normalDensity(off, _sigma(_trackError, wide)) +
              (1 - _platformShare) * _normalDensity(off, _sigma(_stationError, wide)));
      final walk = _onWalk(before, wide);
      final near = walk == null ? station : (1 - share) * station + share * walk;
      // Anywhere about the stop: a disc of [_aroundError] m (the fix's accuracy added)
      final around = _sigma(_aroundError, wide);
      final distance = math.sqrt(math.pow(along - stop, 2) + off * off);
      final about = math.exp(-distance * distance / (2 * around * around)) / (2 * math.pi * around * around);
      return (1 - _aroundShare) * near + _aroundShare * about;
    }

    return _robust(place, null) + floor;
  }

  /// On board a vehicle whose stop's point is [vehicle] meters along the line, in [motion]: the user anywhere in it, as
  /// long as its platform's zone (`GoStep.platformZone`) about its point. Where the stops' points are along their
  /// platforms isn't known (a terminus' at its head, another's about its middle): about the middle fits the stops
  /// along the way, where the user gets off, best; at a terminus, a user seated at its head is in it only once it moved
  /// a little
  double riding(RideContext context, double vehicle, _Motion motion) {
    final half = (context.ride.platformLength + _behind) / 2;
    double place(bool wide) =>
        _box(along, vehicle - half, vehicle + half, _sigma(_alongError, wide)) * _normalDensity(off, _sigma(_trackError, wide));
    return _robust(place, motion) + floor;
  }

  /// Off at the alighting stop: about it (wherever along the platform the vehicle stopped), or on the way after it
  double alighted(RideContext context) {
    final stop = context.alighting;
    final length = context.ride.platformLength;
    double place(bool wide) {
      final station =
          _box(along, stop - length, stop + length, _sigma(_alongError, wide)) * _normalDensity(off, _sigma(_stationError, wide));
      final walk = _onWalk(after, wide);
      return walk == null ? station : 0.5 * station + 0.5 * walk;
    }

    return _robust(place, null) + floor;
  }
}

Duration _seconds(double seconds) => Duration(milliseconds: (seconds * 1000).round());

/// The standard normal distribution function (Abramowitz and Stegun 26.2.17, within 7.5e-8)
double _normalCdf(double z) {
  if (z < -8) {
    return 0;
  }
  if (z > 8) {
    return 1;
  }
  final t = 1 / (1 + 0.2316419 * z.abs());
  final density = 0.3989422804014327 * math.exp(-z * z / 2);
  final tail = density * t * (0.319381530 + t * (-0.356563782 + t * (1.781477937 + t * (-1.821255978 + t * 1.330274429))));
  return z > 0 ? 1 - tail : tail;
}

double _normalDensity(double x, double sigma) => math.exp(-x * x / (2 * sigma * sigma)) / (sigma * 2.5066282746310002);

/// The density of a point evenly anywhere between [from] and [to], seen at [x] within [sigma]
double _box(double x, double from, double to, double sigma) {
  if (to <= from) {
    return _normalDensity(x - from, sigma);
  }
  return (_normalCdf((to - x) / sigma) - _normalCdf((from - x) / sigma)) / (to - from);
}
