import 'dart:math' as math;

import 'position_fix.dart';
import 'probability.dart';
import 'vehicle_profile.dart';

/// A fix's place along a line is off by its accuracy and by this (m): the shapes are a little off the tracks
const alongError = 20.0;

/// On board, the user is within this (m, the fix's accuracy added) of the line's shape
const trackError = 25.0;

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

/// A user going at least this (m/s, sure of it: [sureSpeed]) is in a vehicle running
const _fastSpeed = 4.0;

/// How likely a fix is where a hypothesis puts the user, as far as its accuracy tells, and at its speed: the same for
/// every mode and for everything that follows a vehicle (GO's belief of a ride, `RideBelief`; finding which vehicle the
/// user is in, `OnBoardBelief`). `docs/go-tracking.md` §3, principle 8
class FixLikelihood {
  FixLikelihood(PositionFix fix)
      : precise = fix.precise,
        outliers = fix.precise ? _preciseOutliers : _roughOutliers,
        floor = fix.precise ? _floor : _roughFloor,
        fast = fix.speed == null ? null : fix.speed! >= _fastSpeed,
        accuracy = fix.accuracy;

  final bool precise;
  final double outliers;
  final double floor;
  final bool? fast;
  final double accuracy;

  /// How far off a fix may be, its accuracy and the [error] of what it is compared with added: as its accuracy says,
  /// or as a wrong one ([wide])
  double sigma(double error, bool wide) {
    final sigma = accuracy * accuracy + error * error;
    return math.sqrt(wide ? sigma + _outlierError * _outlierError : sigma);
  }

  /// How likely the fix is where it is and at its speed, [place] saying how likely where it is by its accuracy (false)
  /// and as a wrong one (true), the user in [motion] (null: on foot): a wrong one's speed says nothing
  double robust(double Function(bool wide) place, VehicleMotion? motion) {
    final fast = this.fast;
    final wrongSpeed = fast == null ? 1.0 : (fast ? _outlierFast : 1 - _outlierFast);
    return (1 - outliers) * place(false) * speed(motion) + outliers * place(true) * wrongSpeed;
  }

  /// How likely a fix this fast is in a vehicle in [motion], or on foot (null)
  double speed(VehicleMotion? motion) {
    final fast = this.fast;
    if (fast == null) {
      return 1;
    }
    final p = switch (motion) {
      VehicleMotion.running => precise ? 0.8 : 0.55,
      VehicleMotion.pulling => precise ? 0.4 : 0.35,
      VehicleMotion.standing => precise ? 0.04 : 0.15,
      null => precise ? 0.01 : 0.12,
    };
    return fast ? p : 1 - p;
  }

  /// How likely [off] m from the line the user is on, wherever along it
  double offLine(double off) =>
      (1 - outliers) * normalDensity(off, sigma(trackError, false)) + outliers * normalDensity(off, sigma(trackError, true));

  /// In a vehicle in [motion], anywhere within [length] m about [vehicle] m along its line, the fix being [along] it and
  /// [off] it
  double inVehicle(VehicleMotion motion, {required double along, required double off, required double vehicle, required double length}) {
    final half = length / 2;
    double place(bool wide) =>
        boxDensity(along, vehicle - half, vehicle + half, sigma(alongError, wide)) * normalDensity(off, sigma(trackError, wide));
    return robust(place, motion) + floor;
  }
}
