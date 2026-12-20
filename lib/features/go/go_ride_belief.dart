import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import '../../core/api/models.dart';
import '../../core/tracking/departure_hypothesis.dart';
import '../../core/tracking/departure_identity.dart';
import '../../core/tracking/fix_likelihood.dart';
import '../../core/tracking/position_fix.dart';
import '../../core/tracking/probability.dart';
import '../../core/tracking/vehicle_profile.dart';
import 'go_tracker.dart';

/// Waiting for a ride, the user may be this far (m) before its stop's point along its line (the point is often
/// mid-platform); after it, a vehicle's length ([GoStep.platformLength]: seated in a train 420 m down a terminus'
/// platform)
const _behind = 150.0;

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
/// before GO first weighed the ride (GO started on the platform) ([DepartureHypothesis.unlisted])
const _unlistedWeight = 0.1;
const _unlistedBefore = Duration(minutes: 5);

/// Departures leaving this long before now or after it are no candidates
const _pastWindow = Duration(minutes: 30);
const _futureWindow = Duration(minutes: 40);

/// At most this many departures are weighed (the likeliest kept)
const _maxHypotheses = 16;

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

  /// Where the vehicle of [departure] is along the ride by its times
  VehicleProfile profileOf(Ride departure) => VehicleProfile.of(
        departure,
        line: ride.line,
        boarding: boarding,
        alighting: alighting,
        mode: ride.section.line?.mode,
        planned: ride.section.arrival.difference(ride.section.departure),
      );
}

/// What GO believes of a ride of the journey: on which of the departures seen at its stop the user left, if any, and
/// where along it they are (`docs/go-tracking.md` §3). A Bayes filter over hypotheses, never a rule on a single fix: one
/// per departure seen (and the journey's own one when the real time doesn't give it), one for a vehicle of the line no
/// departure received ([DepartureHypothesis.unlisted]), and "on none of them yet":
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

  final List<DepartureHypothesis> _hypotheses;

  /// Where each departure's vehicle is by its times, along the ride's line as last given
  final List<VehicleProfile> _profiles;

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
  bool freshFix(DateTime now) => evidenceAt != null && now.difference(evidenceAt!) <= freshFixFor;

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
          add(profile.alongAt((i + 0.5) * runCell), mass);
        }
        add(profile.alighting, hypothesis.end);
      });

  /// When the vehicle the user is on left its stop, the median of what the departures left say, before [now]
  DateTime? leftAt(DateTime now) {
    final tau = _median((index, hypothesis, add) {
      for (final (i, mass) in hypothesis.run.indexed) {
        add((i + 0.5) * runCell, mass);
      }
      add(_profiles[index].end, hypothesis.end);
    });
    return tau == null ? null : now.subtract(Duration(milliseconds: (tau * 1000).round()));
  }

  /// On board: how long until the alighting stop (s), the median of what the departures left say
  double? get untilArrival => _median((index, hypothesis, add) {
        final end = _profiles[index].end;
        for (final (i, mass) in hypothesis.run.indexed) {
          add(math.max(0, end - (i + 0.5) * runCell), mass);
        }
        add(0, hypothesis.end);
      });

  /// The weighted median of what [each] gives of the departures left on, by how likely
  double? _median(void Function(int index, DepartureHypothesis hypothesis, void Function(double value, double mass) add) each) {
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
  RideBelief next(RideContext context, DateTime now, {PositionFix? fix}) {
    final aimed = context.aimed ?? this.aimed;
    final fresh = context.rides != null && context.ridesAt != null && (ridesAt == null || context.ridesAt!.isAfter(ridesAt!));
    var hypotheses = _merged(context, now, aimed, fresh);
    final profiles = [for (final hypothesis in hypotheses) context.profileOf(hypothesis.ride)];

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
    if (fix != null && age != null && age <= freshFixFor && fix.accuracy <= uselessAccuracy && (fixAt == null || fix.at.isAfter(fixAt))) {
      final weight = fixWeight(fix.at, fixAt);
      final seen = _Seen(context, fix);
      final waiting = seen.waiting(context);
      final alighted = seen.alighted(context);
      final before = _sharesOf(hypotheses, none, aimed, context.ride.section.departure);
      var leftLikelihood = 0.0;
      var leftMass = 0.0;
      final weighed = <DepartureHypothesis>[];
      for (final (index, hypothesis) in hypotheses.indexed) {
        final profile = profiles[index];
        final likelihoods = Float64List(hypothesis.run.length);
        var riding = 0.0;
        var rode = 0.0;
        for (var i = 0; i < likelihoods.length; i++) {
          final tau = (i + 0.5) * runCell;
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
      if (fix.accuracy <= preciseAccuracy) {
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
  List<DepartureHypothesis> _merged(RideContext context, DateTime now, Departure? aimed, bool fresh) {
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
      list.add(DepartureHypothesis.leaving(ride, now, none, unlisted: true));
    }
    if (rides == null || rides.isEmpty) {
      final planned = list.indexWhere((hypothesis) => hypothesis.planned);
      final ride = _plannedRide(context, aimed);
      // The departure aimed at comes with what the real time says of it now (at the stop, gone, still to leave)
      final seenAt = aimed != null && context.realtime ? now : null;
      if (list.every((hypothesis) => hypothesis.unlisted)) {
        list.add(DepartureHypothesis.leaving(ride, now, none, planned: true, missingAt: context.gone ? now : null, seenAt: seenAt));
      } else if (planned >= 0) {
        // Another departure aimed at (one chosen): the one planned is now that one
        final same = sameVehicleDeparture(list[planned].ride.departure, ride.departure);
        list[planned] = (same ? list[planned] : list[planned].copyWith(ride: ride)).seen(ride, seenAt);
      }
      return list;
    }
    final plannedIndex = list.indexWhere((hypothesis) => hypothesis.planned);
    final planned = plannedIndex < 0 ? null : list.removeAt(plannedIndex);
    final added = <DepartureHypothesis>[];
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
      final hypothesis = DepartureHypothesis.leaving(ride, now, none, seenAt: listedAt);
      added.add(hypothesis);
      list.add(hypothesis);
    }
    // What was seen of the journey's own departure, the departures unknown, is now its own once listed (the same
    // vehicle, else the one leaving closest to it, within two minutes); none of them, it stays, as the real time no
    // longer gives it (it may have left: GO started after it did)
    if (planned != null) {
      var target = added.where((hypothesis) => sameVehicleDeparture(hypothesis.ride.departure, planned.ride.departure)).firstOrNull;
      target ??= added.fold<DepartureHypothesis?>(null, (best, hypothesis) {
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
        list.add(DepartureHypothesis.leaving(own, now, none, planned: true));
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
  static int _aimedIndex(List<DepartureHypothesis> hypotheses, Departure? aimed) {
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
  /// the fixes said ([DepartureHypothesis.log], [none])
  static List<double> _sharesOf(List<DepartureHypothesis> hypotheses, double none, Departure? aimed, DateTime? planned) {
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

/// A fix, as the hypotheses of a ride see it: where along the ride's line and how far off it, how sure
class _Seen extends FixLikelihood {
  _Seen(RideContext context, PositionFix fix) : super(fix) {
    final projection = context.ride.line.project(fix.position);
    along = projection?.along ?? 0;
    off = projection?.distance ?? 1e6;
    before = _walk(context.before, fix.position);
    after = _walk(context.after, fix.position);
  }

  late final double along;
  late final double off;

  /// How far from the move before the ride, and from the one after it, and how long it is
  late final (double, double)? before;
  late final (double, double)? after;

  static (double, double)? _walk(GoStep? step, LatLng position) {
    if (step == null || step.line.points.isEmpty) {
      return null;
    }
    return (step.line.project(position)?.distance ?? 1e6, math.max(100.0, step.line.length));
  }

  /// How likely on [walk] (from [_walk])
  double? _onWalk((double, double)? walk, bool wide) =>
      walk == null ? null : normalDensity(walk.$1, sigma(_walkError, wide)) / walk.$2;

  /// Not left yet: on the way to the stop, or about it (its station, its platform: a vehicle's length after its point),
  /// or elsewhere about it on foot
  double waiting(RideContext context) {
    final stop = context.boarding;
    final share = context.walking ? 0.7 : 0.2;
    double place(bool wide) {
      final station = boxDensity(along, stop - _behind, stop + context.ride.platformLength, sigma(alongError, wide)) *
          (_platformShare * normalDensity(off, sigma(trackError, wide)) +
              (1 - _platformShare) * normalDensity(off, sigma(_stationError, wide)));
      final walk = _onWalk(before, wide);
      final near = walk == null ? station : (1 - share) * station + share * walk;
      // Anywhere about the stop: a disc of [_aroundError] m (the fix's accuracy added)
      final around = sigma(_aroundError, wide);
      final distance = math.sqrt(math.pow(along - stop, 2) + off * off);
      final about = math.exp(-distance * distance / (2 * around * around)) / (2 * math.pi * around * around);
      return (1 - _aroundShare) * near + _aroundShare * about;
    }

    return robust(place, null) + floor;
  }

  /// On board a vehicle whose stop's point is [vehicle] meters along the line, in [motion]: the user anywhere in it, as
  /// long as its platform's zone (`GoStep.platformZone`) about its point. Where the stops' points are along their
  /// platforms isn't known (a terminus' at its head, another's about its middle): about the middle fits the stops
  /// along the way, where the user gets off, best; at a terminus, a user seated at its head is in it only once it moved
  /// a little
  double riding(RideContext context, double vehicle, VehicleMotion motion) =>
      inVehicle(motion, along: along, off: off, vehicle: vehicle, length: context.ride.platformLength + _behind);

  /// Off at the alighting stop: about it (wherever along the platform the vehicle stopped), or on the way after it
  double alighted(RideContext context) {
    final stop = context.alighting;
    final length = context.ride.platformLength;
    double place(bool wide) {
      final station =
          boxDensity(along, stop - length, stop + length, sigma(alongError, wide)) * normalDensity(off, sigma(_stationError, wide));
      final walk = _onWalk(after, wide);
      return walk == null ? station : 0.5 * station + 0.5 * walk;
    }

    return robust(place, null) + floor;
  }
}
