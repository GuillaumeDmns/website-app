import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../api/models.dart';
import 'probability.dart';
import 'vehicle_profile.dart';

/// How far a vehicle drifts from its times as it runs: the variance (s²) it adds per second run (45 s after 10 min)
const _drift = 3.5;

/// A vehicle no departure received is ([DepartureHypothesis.unlisted]) leaves at any time, one every so often (s)
const _unlistedEvery = 600.0;

/// A departure gone from the real time's list may not have left yet: this likely, against one that left ([DepartureHypothesis.goneFromList])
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

/// How many of the clock's steps a departure's survival is kept for ([DepartureHypothesis.survival]): ten minutes of them
const _survivalSteps = 600;

/// A departure the user may leave on, and what is believed of it, given that they do
@immutable
class DepartureHypothesis {
  const DepartureHypothesis({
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
    this.drift = _drift,
  });

  /// [ride] as known at [now] ([seenAt]: received then), what the fixes said so far ([log]) being what they said of none
  /// of the departures: left as what is known of it says, nothing seen of it since
  factory DepartureHypothesis.leaving(Ride ride, DateTime now, double log,
      {bool planned = false, bool unlisted = false, DateTime? missingAt, DateTime? seenAt}) {
    final made = DepartureHypothesis(
        ride: ride, at: 1, run: Float64List(0), end: 0, log: log, planned: planned, unlisted: unlisted, missingAt: missingAt);
    final seen = unlisted ? made : made.seen(ride, seenAt);
    // When it was said at the stop so far is in what its time says from now on
    final hypothesis = seen.copyWith(arrivedWeighed: seen.arrivedAt);
    final leaving = hypothesis.leaving();
    // An hour of its run, made as long as it is once known ([fit])
    const cells = 720;
    final run = Float64List(cells);
    for (var i = 0; i < cells; i++) {
      run[i] = math.max(0, leaving.cdf(now.subtract(_seconds(i * runCell))) - leaving.cdf(now.subtract(_seconds((i + 1) * runCell))));
    }
    final end = leaving.cdf(now.subtract(_seconds(cells * runCell)));
    final at = 1 - leaving.cdf(now);
    return hypothesis.copyWith(at: at, run: run, end: end, survival: [(now, math.log(math.max(tinyProbability, at)))]);
  }

  /// A vehicle running [ride]'s way at any moment of it, one every [every] s: how likely it is in each cell of its run
  /// [profile], whenever it left. Its times being a usual pace only, it keeps to them loosely ([drift])
  factory DepartureHypothesis.running(Ride ride, VehicleProfile profile, {required double every, required double drift}) =>
      DepartureHypothesis(
        ride: ride,
        at: 0,
        run: Float64List(profile.cells)..fillRange(0, profile.cells, runCell / every),
        end: 0,
        log: 0,
        unlisted: true,
        drift: drift,
      );

  /// The departure, as last received
  final Ride ride;

  /// Not left its stop yet: the user is where someone waiting for it is
  final double at;

  /// Left: by schedule time since it did, in cells of [runCell] s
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

  /// How far its vehicle drifts from its times: the variance (s²) it adds per second run
  final double drift;

  /// Since then, at each step the clock brought it ([forward]), how likely it was by its time alone (as then known) not
  /// to have left yet (log): what its being said still there later is weighed against
  final List<(DateTime, double)> survival;

  /// When it leaves, as far as what is known of it tells
  LeavingTime leaving() => unlisted
      ? LeavingTime(ride.departure.time, 1, 1, _unlistedEvery)
      : LeavingTime.of(ride.departure, measured: measured, after: arrivedAt, before: departedAt);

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

  DepartureHypothesis copyWith({Ride? ride, double? at, Float64List? run, double? end, double? log, DateTime? arrivedAt,
          DateTime? departedAt, DateTime? Function()? missingAt, DateTime? measured, DateTime? arrivedWeighed,
          bool? missingWeighed, List<(DateTime, double)>? survival}) =>
      DepartureHypothesis(
        ride: ride ?? this.ride,
        at: at ?? this.at,
        run: run ?? this.run,
        end: end ?? this.end,
        log: log ?? this.log,
        planned: planned,
        unlisted: unlisted,
        drift: drift,
        arrivedAt: arrivedAt ?? this.arrivedAt,
        departedAt: departedAt ?? this.departedAt,
        missingAt: missingAt != null ? missingAt() : this.missingAt,
        measured: measured ?? this.measured,
        arrivedWeighed: arrivedWeighed ?? this.arrivedWeighed,
        missingWeighed: missingWeighed ?? this.missingWeighed,
        survival: survival ?? this.survival,
      );

  /// Received again at [at] (null: the same list as before): what the real time now says of it
  DepartureHypothesis seen(Ride ride, DateTime? at) {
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
  DepartureHypothesis missing(DateTime at) =>
      missingAt != null || ride.departure.time.isAfter(at.add(_missingLeeway)) ? this : copyWith(missingAt: () => at);

  /// Said not left before [arrivedAt] (since it was last weighed by it): what left earlier wasn't it, and what the fixes
  /// said of it is weighed again by it, against what its time alone said of that (no fix at the stop is held against
  /// a train its time had gone, once it is said still there: the 18:20 of 30 November at Saint-Lazare; the user gone,
  /// a ghost still said leaving is not theirs: the NOPE of 18:09 on 7 December)
  DepartureHypothesis notLeftBefore(VehicleProfile profile, DateTime now) {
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
      run[i] = this.run[i] * ((i + 0.5) * runCell > since + runCell ? _unlikely : 1);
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
  DepartureHypothesis goneFromList(DateTime now) {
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
  DepartureHypothesis fit(VehicleProfile profile) {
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
  DepartureHypothesis forward(VehicleProfile profile, DateTime from, DateTime to) {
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
    final shift = seconds / runCell;
    final spread = math.max(0.25, math.sqrt(drift * seconds) / runCell);
    final low = math.max(-cells, (shift - 4 * spread).floor() - 1);
    final high = math.min(cells + 1, (shift + 4 * spread).ceil() + 1);
    final weights = <double>[];
    var total = 0.0;
    for (var k = low; k <= high; k++) {
      final weight = normalCdf((k + 0.5 - shift) / spread) - normalCdf((k - 0.5 - shift) / spread);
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
      for (var j = 0; j < cells && j * runCell < span; j++) {
        final overlap = math.min(span, (j + 1) * runCell) - j * runCell;
        moved[j] += departing * overlap / span;
      }
      if (cells * runCell < span) {
        end += departing * (span - cells * runCell) / span;
      }
    }
    final survived = (survival.isEmpty ? 0.0 : survival.last.$2) + math.log(math.max(tinyProbability, 1 - hazard));
    final kept = survival.length < _survivalSteps ? survival : survival.sublist(survival.length - _survivalSteps + 1);
    return fitted.copyWith(at: fitted.at - departing, run: moved, end: end, survival: [...kept, (to, survived)]);
  }

  /// Weighed by a fix: [likelihoods] of each of its cells, [waiting] while at its stop, [alighted] once off, all to the
  /// power [weight] (fixes close together say partly the same thing)
  DepartureHypothesis weighed(Float64List likelihoods, double waiting, double alighted, double weight) {
    double power(double likelihood) => weight == 1 ? likelihood : math.pow(likelihood, weight).toDouble();
    final waitingWeighed = power(waiting);
    final alightedWeighed = power(alighted);
    final run = Float64List(this.run.length);
    var total = at * waitingWeighed + end * alightedWeighed;
    // Most cells hold nothing, or as little as the floor's likelihood: its power worked out once
    var likelihood = double.nan;
    var powered = 0.0;
    for (var i = 0; i < run.length; i++) {
      final mass = this.run[i];
      if (mass == 0) {
        continue;
      }
      if (likelihoods[i] != likelihood) {
        likelihood = likelihoods[i];
        powered = power(likelihood);
      }
      run[i] = mass * powered;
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
  DepartureHypothesis measuredLeaving(DateTime leftAt, VehicleProfile profile, DateTime now) {
    final expected = leaving().density(leftAt, _measuredSpread);
    final elapsed = now.difference(leftAt).inMilliseconds / 1000;
    final spread = math.sqrt(_measuredSpread * _measuredSpread + drift * math.max(0, elapsed));
    final run = Float64List(this.run.length);
    // Not left yet: it would leave a while after now (its late leavings), not at the time measured
    final atLikelihood = normalDensity(elapsed + _stillToLeave, _measuredSpread);
    final endLikelihood = normalDensity(math.max(0, profile.end - elapsed), spread);
    var total = at * atLikelihood + end * endLikelihood;
    for (var i = 0; i < run.length; i++) {
      run[i] = this.run[i] * normalDensity((i + 0.5) * runCell - elapsed, spread);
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
class LeavingTime {
  const LeavingTime(this.center, this.spread, this.lateShare, this.lateMean, {this.after, this.before});

  factory LeavingTime.of(Departure departure, {DateTime? measured, DateTime? after, DateTime? before}) {
    if (measured != null) {
      return LeavingTime(measured.add(_measuredLag), _measuredSpread, 0.02, 60);
    }
    final bounds = (after: after != null && before != null && !after.isBefore(before) ? null : after, before: before);
    return departure.realtime
        ? LeavingTime(departure.time, 25, 0.15, 120, after: bounds.after, before: bounds.before)
        : LeavingTime(departure.time, 40, 0.3, 150, after: bounds.after, before: bounds.before);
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
    return (1 - lateShare) * normalCdf(x / spread) + lateShare * late;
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
    return (1 - lateShare) * normalDensity(x, math.sqrt(spread * spread + blur * blur)) + lateShare * late;
  }
}

Duration _seconds(double seconds) => Duration(milliseconds: (seconds * 1000).round());
