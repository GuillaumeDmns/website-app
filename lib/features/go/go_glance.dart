import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';

import '../../core/api/models.dart';
import '../../core/utils/time_format.dart';
import '../../l10n/l10n.dart';
import '../journey/journey_labels.dart';
import '../lines/line_vehicles.dart' show atStopLabel;
import '../vehicle/vehicle_ride.dart' show missionOf;
import 'go_guidance.dart';
import 'go_instruction.dart';
import 'go_state.dart';
import 'go_tracker.dart';
import '../../core/tracking/departure_identity.dart' show sameVehicleDeparture;

/// How a moment of GO feels: all well, needs attention (late, missed, off the way), act now (get off, leaving)
enum GoTone { ok, warn, urgent }

/// One moment of GO read at a glance, like the banner over the map and the lock screen show it: a few words of
/// context, what to do in large, one figure (meters, minutes, stops) and where. One main piece of information, the
/// rest stays in the panel.
@immutable
class GoGlance {
  const GoGlance({
    required this.kicker,
    required this.action,
    required this.tone,
    this.hero,
    this.heroUnit,
    this.heroLabel,
    this.place,
    this.icon,
    this.line,
  });

  /// Context, small, above the action: `À pied · vers Gare d'Argenteuil`, `Direction Gallieni`
  final String kicker;

  /// What to do: `Tournez à droite`, `Prenez le J`, `Descendez à Saint-Lazare`
  final String action;
  final GoTone tone;

  /// The figure that counts down: `120` m, `4` min; always a time before the action but for a distance (a turn, away
  /// from the start), [heroLabel] saying which (G6)
  final String? hero;
  final String? heroUnit;

  /// What the figure counts, over it: `départ dans`, `arrivée dans`, `dans` (a turn)
  final String? heroLabel;

  /// Where, under the action: the street, the direction and where to board, the next stop
  final String? place;
  final IconData? icon;

  /// Shown as a badge instead of [icon]
  final LineSummary? line;

  /// The figure and its unit on one line, for the notification's chip
  String? get heroText => hero == null ? null : [hero!, ?heroUnit].join(' ');
}

/// On the last stretch of a ride, getting off is what to do now (red) from this long before the arrival
const getOffSoon = Duration(minutes: 2);

/// A turn this close is said under a warning held over it (m)
const _turnUnder = 50.0;

/// `120` `m`, `1,2` `km`: a distance as a figure and its unit, rounded as people read it while walking
(String, String) _distance(double meters) {
  if (meters < 1000) {
    final rounded = meters < 100 ? (meters / 5).round() * 5 : (meters / 10).round() * 10;
    return ('${math.max(0, rounded)}', 'm');
  }
  return (NumberFormat('0.0', currentL10n.localeName).format(meters / 1000), 'km');
}

/// [turns]: the next turn of a walk is the action when it is close (the banner, the notification); without them, what
/// needs attention on the walk (GO's walk card lists the turns and the map names the next one)
GoGlance goGlance(GoState state, DateTime now, {bool turns = true}) {
  final tracker = state.tracker;
  final progress = state.progress;
  final step = tracker.stepOf(progress);
  final instruction = goInstruction(state, now);

  if (progress.phase == GoPhase.arrived || step == null) {
    return GoGlance(
      kicker: stopName(state.journey.sections.lastOrNull?.to?.name ?? ''),
      action: instruction.title,
      place: instruction.detail,
      icon: Icons.flag,
      tone: GoTone.ok,
    );
  }

  // Started away from where the journey starts (G8): said, with how far and what GO aims at there
  if (progress.away) {
    return _away(state, now);
  }
  // Made again from where the user is, on GO's own (G4): said a while over the moment
  if (heldWarning(state, now) == GoWarning.recalculated) {
    final glance = _moment(state, now, turns: turns);
    return GoGlance(
      kicker: currentL10n.goRecalculatedHere,
      action: glance.action,
      hero: glance.hero,
      heroUnit: glance.heroUnit,
      heroLabel: glance.heroLabel,
      place: glance.place,
      icon: glance.icon,
      line: glance.line,
      tone: glance.tone == GoTone.urgent ? GoTone.urgent : GoTone.warn,
    );
  }
  return _moment(state, now, turns: turns);
}

/// [goGlance] of the moment itself
GoGlance _moment(GoState state, DateTime now, {required bool turns}) {
  final tracker = state.tracker;
  final progress = state.progress;
  final step = tracker.stepOf(progress)!;
  final instruction = goInstruction(state, now);
  final issue = progress.issue != null;
  final section = step.section;
  final line = section.line;
  switch (progress.phase) {
    case GoPhase.waiting:
      final departure = tracker.expectedDeparture(step, progress, state.currentVehicle);
      final minutes = minutesLeft(departure.difference(now));
      final platform = platformLabel(line, state.currentVehicle?.platform);
      final boarding = section.boardingPositions;
      final towards = currentL10n.direction(section.headsign ?? '');
      // The vehicle missed (or cancelled) and the next one kept: said first, with how much later the arrival is
      if (state.retained case final retained? when retained.step == progress.step) {
        final later = retained.later.roundedMinutes;
        final vehicle = state.currentVehicle;
        final figure = _departureFigure(departure, now, vehicle, line);
        return GoGlance(
          line: line,
          kicker: [stopName(section.from?.name ?? ''), ?platform?._capitalized].where((part) => part.isNotEmpty).join(' · '),
          action: retained.cancelled ? currentL10n.goCancelledShort(line?.label ?? '') : currentL10n.goMissedShort(line?.label ?? ''),
          // What GO does (Q5: never a question): the next one aimed at, its minutes, how much later the arrival is
          hero: figure,
          heroUnit: _unitOf(figure),
          heroLabel: currentL10n.goFigureLeaves,
          place: [
            currentL10n.goNextOneAt(line?.label ?? '', formatClock(shownDeparture(departure, vehicle))),
            if (later > 0) currentL10n.goArrivalLater(later),
          ].join(' · '),
          tone: GoTone.warn,
        );
      }
      // Taken back off a vehicle the clock had the user on (still at the stop): said, never a silent step back, with what
      // GO aims at now: the same vehicle when it hasn't left, else the next one
      if (heldWarning(state, now) == GoWarning.notBoarded) {
        final refused = progress.refusedVehicle;
        final vehicle = state.currentVehicle;
        final same = refused != null && vehicle != null && sameVehicleDeparture(refused, vehicle);
        return GoGlance(
          line: line,
          kicker: [stopName(section.from?.name ?? ''), ?platform?._capitalized].where((part) => part.isNotEmpty).join(' · '),
          action: currentL10n.goStillAt(stopName(section.from?.name ?? '')),
          hero: _departureFigure(departure, now, vehicle, line),
          heroUnit: _unitOf(_departureFigure(departure, now, vehicle, line)),
          heroLabel: currentL10n.goFigureLeaves,
          place: same
              ? currentL10n.goNotLeftYet(line?.label ?? '', formatClock(vehicle.aimedTime ?? vehicle.time))
              : currentL10n.goNextOneAt(line?.label ?? '', formatClock(shownDeparture(departure, vehicle))),
          tone: GoTone.warn,
        );
      }
      // Another departure aimed at on its own: said as such, the train named
      if (_switched(state, now, progress.step) case final switched?) {
        return switched;
      }
      // A train's platform changed: the new one is what to do, the old one recalled
      final previous = platform == null ? null : previousPlatform(state);
      if (platform != null && previous != null) {
        return GoGlance(
          line: line,
          kicker: currentL10n.goPlatformChangedKicker,
          action: currentL10n.goGoToPlatform(platform),
          hero: minutes == 0 ? currentL10n.now : '$minutes',
          heroUnit: minutes == 0 ? null : currentL10n.minutesUnit,
          heroLabel: currentL10n.goFigureLeaves,
          place: '${line?.label ?? ''} · $towards · ${currentL10n.goPlatformInsteadOf(platform, platformLabel(line, previous) ?? previous)}',
          tone: GoTone.warn,
        );
      }
      return GoGlance(
        line: line,
        icon: Icons.directions_transit,
        kicker: [stopName(section.from?.name ?? ''), ?platform?._capitalized].where((part) => part.isNotEmpty).join(' · '),
        action: instruction.title,
        hero: _departureFigure(departure, now, state.currentVehicle, line),
        heroUnit: _unitOf(_departureFigure(departure, now, state.currentVehicle, line)),
        heroLabel: currentL10n.goFigureLeaves,
        place: [
          towards,
          if (boarding.isNotEmpty && boarding.length < 3) currentL10n.goBoard(boardingPositionNames(boarding)),
        ].join(' · '),
        tone: issue ? GoTone.warn : (instruction.urgent ? GoTone.urgent : GoTone.ok),
      );

    case GoPhase.onBoard:
      final left = tracker.stopsLeft(progress);
      final stops = section.stops;
      final nextStop = progress.stopIndex + 1 < stops.length ? stopName(stops[progress.stopIndex + 1].name) : null;
      // The API's arrival of the vehicle followed, never moved by the delay GO measures itself
      final arrival = section.arrival;
      // The last stretch counts the minutes left, red once the stop is close: a direct train's ten minutes to its only
      // stop are no emergency
      final last = left <= 1;
      final minutes = minutesLeft(arrival.difference(now));
      // Its time past, not there yet: the API didn't know the train late, no figure made up
      final approaching = arrival.isBefore(now);
      // Far from the line: not on this vehicle (the wrong train, off too early); recalculated only if the user asks
      if (progress.issue == GoIssue.offRoute) {
        return GoGlance(
          line: line,
          icon: Icons.wrong_location,
          kicker: currentL10n.direction(section.headsign ?? ''),
          action: currentL10n.goOffRoute,
          place: state.recalculating ? currentL10n.recalculate : null,
          tone: GoTone.warn,
        );
      }
      return GoGlance(
        line: line,
        icon: Icons.directions_transit,
        kicker: currentL10n.direction(section.headsign ?? ''),
        action: last ? currentL10n.goGetOffNext : currentL10n.goGetOffAtStop(stopName(section.to?.name ?? '')),
        // The time before getting off, as every figure of GO's is a time before the action (G6); the stops left under it
        hero: approaching ? currentL10n.goApproaching : minutes == 0 ? currentL10n.now : '$minutes',
        heroUnit: approaching || minutes == 0 ? null : currentL10n.minutesUnit,
        heroLabel: currentL10n.goFigureArrives,
        place: [
          if (last) stopName(section.to?.name ?? '') else ...[
            currentL10n.stopsCount(left),
            if (nextStop != null) currentL10n.goNextStopShort(nextStop),
          ],
          currentL10n.arrivalAt(formatClock(arrival)),
        ].where((part) => part.isNotEmpty).join(' · '),
        tone: last && arrival.difference(now) <= getOffSoon ? GoTone.urgent : (issue ? GoTone.warn : GoTone.ok),
      );

    case GoPhase.moving:
      final margin = walkMargin(state, now);
      // Too slow for the ride: now, or a moment ago (a warning holds [goToneHold]: no flicker between "Pressez le pas",
      // "Vous allez le rater" and the next turn), the weightier of the two
      final raw = rawWarning(state, now);
      final held = switch (heldWarning(state, now)) {
        final warning? when warning == GoWarning.hurry || warning == GoWarning.late => warning,
        _ => null,
      };
      final warning = raw == null || held != null && held.index > raw.index ? held : raw;
      final late = margin != null && warning != null;
      final tone = issue || late ? GoTone.warn : GoTone.ok;
      final nextStep = progress.step + 1 < tracker.steps.length ? tracker.steps[progress.step + 1] : null;
      final nextLine = nextStep != null && nextStep.isRide ? nextStep.section.line : null;
      final mode = section.kind == SectionKind.bike ? currentL10n.goKickerByBike : currentL10n.goKickerOnFoot;
      final towards = stopName(section.to?.name ?? '');
      final meters = metersToGo(state);

      // Off the way: said first; recalculated only if the user asks
      if (progress.issue == GoIssue.offRoute) {
        return GoGlance(
          icon: Icons.wrong_location,
          kicker: currentL10n.goKickerTowards(mode, towards),
          action: currentL10n.goOffRoute,
          place: state.recalculating ? currentL10n.recalculate : null,
          tone: GoTone.warn,
        );
      }
      // The next ride's departure aimed at changed: said first
      if (_switched(state, now, progress.step + 1) case final switched?) {
        return switched;
      }
      // Still in the station out of a ride: its way out first, no turn of the walk yet
      final maneuver = turns && !goInStation(state) ? nextManeuver(step, progress.along) : null;
      // Too slow for the ride: walking faster is what to do, a turn right there said under it
      if (late && nextLine != null) {
        final vehicle = state.vehicleStep == progress.step + 1 ? state.vehicle : null;
        // The figure is when the ride leaves (G6: a time before the action, not the meters to walk)
        final leaves = minutesLeft(margin.departure.difference(now));
        return GoGlance(
          icon: Icons.directions_run,
          kicker: currentL10n.goKickerTowards(mode, towards),
          action: warning == GoWarning.hurry ? currentL10n.goMarginHurry : currentL10n.goMarginLate,
          hero: leaves == 0 ? currentL10n.now : '$leaves',
          heroUnit: leaves == 0 ? null : currentL10n.minutesUnit,
          heroLabel: currentL10n.goFigureLeaves,
          place: [
            if (maneuver != null && maneuver.meters <= _turnUnder)
              '${maneuver.label} ${currentL10n.goInDistance(formatDistance(maneuver.meters.round())).toLowerCase()}',
            nextLine.label,
            formatDistance(meters.round()),
            ?platformLabel(nextLine, vehicle?.platform),
          ].join(' · '),
          tone: GoTone.warn,
        );
      }
      if (maneuver != null && maneuver.meters <= maneuverAhead) {
        final (figure, unit) = _distance(maneuver.meters);
        return GoGlance(
          icon: maneuver.icon,
          kicker: currentL10n.goKickerTowards(mode, towards),
          action: maneuver.label,
          hero: figure,
          heroUnit: unit,
          heroLabel: currentL10n.goFigureIn,
          place: maneuver.walk.name ?? instruction.towards,
          tone: tone,
        );
      }
      final walkMinutes = math.max(1, (meters / movePace(state, step) / 60).ceil());
      // Through a station: the line to follow is what the signs say
      if (section.kind == SectionKind.transfer && nextLine != null) {
        return GoGlance(
          icon: Icons.transfer_within_a_station,
          kicker: currentL10n.goKickerTransfer(stopName(section.from?.name ?? '')),
          action: currentL10n.goFollowLine(nextLine.label),
          hero: '$walkMinutes',
          heroUnit: currentL10n.minutesUnit,
          heroLabel: currentL10n.goFigureArrives,
          place: [currentL10n.direction(nextStep!.section.headsign ?? ''), if (meters >= 1) formatDistance(meters.round())].join(' · '),
          tone: tone,
        );
      }
      return GoGlance(
        icon: moveIcon(section.kind),
        kicker: mode,
        // The walk card's own title without the turns (the notification, G6); the next turn as the instruction else
        action: turns && !goInStation(state) ? instruction.title : currentL10n.goVerbTo(moveVerb(section.kind), towards),
        hero: '$walkMinutes',
        heroUnit: currentL10n.minutesUnit,
        heroLabel: currentL10n.goFigureArrives,
        // The next ride's departure; not the walk said again (the instruction's detail when a turn is its title)
        place: [if (meters >= 1) formatDistance(meters.round()), if (instruction.towards == null) ?instruction.detail].join(' · '),
        tone: tone,
      );

    case GoPhase.arrived:
      throw StateError('handled above');
  }
}

/// The warning GO's glance holds at [now] ([GoState.tone]): said on the step and phase in progress, and applying
/// [goToneHold] ago at most; null otherwise
GoWarning? heldWarning(GoState state, DateTime now) {
  final memo = state.tone;
  final progress = state.progress;
  if (memo == null || memo.step != progress.step || memo.phase != progress.phase || now.difference(memo.seen) >= goToneHold) {
    return null;
  }
  return memo.warning;
}

/// The warning that applies to [state] at [now] by itself, before any hold: on a walk, too slow for the ride after it
GoWarning? rawWarning(GoState state, DateTime now) {
  if (state.progress.phase != GoPhase.moving || state.progress.issue != null) {
    return null;
  }
  return switch (walkMargin(state, now)?.level) {
    MarginLevel.hurry => GoWarning.hurry,
    MarginLevel.late => GoWarning.late,
    _ => null,
  };
}

/// Away from where the journey starts: "Vous n'êtes pas au départ", how far, where, and the departure aimed at there
GoGlance _away(GoState state, DateTime now) {
  final tracker = state.tracker;
  final progress = state.progress;
  final first = (tracker.stepOf(progress) ?? tracker.steps.first).section.from?.name ?? '';
  final position = state.position;
  final meters = position == null ? null : tracker.toStart(position, progress);
  final (figure, unit) = meters == null ? (null, null) : _distance(meters);
  final index = tracker.steps.indexWhere((step) => step.isRide, progress.step);
  final ride = index < 0 ? null : tracker.steps[index];
  final vehicle = state.vehicleStep == index ? state.vehicle : null;
  final departure = ride == null ? null : tracker.expectedDeparture(ride, progress, vehicle);
  return GoGlance(
    icon: Icons.wrong_location,
    line: ride?.section.line,
    kicker: stopName(first),
    action: currentL10n.goNotAtStart,
    hero: figure,
    heroUnit: unit,
    heroLabel: currentL10n.goFigureAway,
    place: [
      stopName(first),
      if (ride != null && departure != null) currentL10n.goLineAt(ride.section.line?.label ?? '', formatClock(shownDeparture(departure, vehicle))),
    ].join(' · '),
    tone: GoTone.warn,
  );
}

/// GO aims at another departure of the ride [ride] than before, on its own ([GoState.switched], held [goToneHold]):
/// "Prenez plutôt le PEBU", at the platform or on which one, in which direction when it is another one
GoGlance? _switched(GoState state, DateTime now, int ride) {
  final switched = state.switched;
  final vehicle = state.vehicleStep == ride ? state.vehicle : null;
  if (switched == null || switched.step != ride || vehicle == null || ride >= state.tracker.steps.length ||
      heldWarning(state, now) != GoWarning.switched) {
    return null;
  }
  final step = state.tracker.steps[ride];
  final section = step.section;
  final line = section.line;
  final departure = state.tracker.expectedDeparture(step, state.progress, vehicle);
  final name = missionOf([vehicle.mission]) ?? currentL10n.goLineAt(line?.label ?? '', formatClock(vehicle.aimedTime ?? vehicle.time));
  final headsign = section.headsign;
  return GoGlance(
    line: line,
    kicker: stopName(section.from?.name ?? ''),
    action: currentL10n.goTakeInstead(name),
    hero: _departureFigure(departure, now, vehicle, line),
    heroUnit: _unitOf(_departureFigure(departure, now, vehicle, line)),
    heroLabel: currentL10n.goFigureLeaves,
    place: [
      // At the platform: the figure says it
      if (vehicle.atStop != true) ?platformLabel(line, vehicle.platform)?._capitalized,
      if (headsign != null && headsign.isNotEmpty && !sameDestination(headsign, switched.headsign)) currentL10n.towards(headsign),
    ].join(' · '),
    tone: GoTone.warn,
  );
}

/// Two names of a vehicle's destination are the same place: `La Défense (Grande Arche)` is `La Défense`
bool sameDestination(String? a, String? b) {
  String bare(String? name) => (name ?? '').replaceAll(RegExp(r'\s*\(.*?\)'), '').trim().toLowerCase();
  final (x, y) = (bare(a), bare(b));
  return x == y || x.isNotEmpty && y.isNotEmpty && (x.startsWith(y) || y.startsWith(x));
}

/// The unit under a departure's figure: minutes for a number, none for a word ("maintenant", "à quai")
String? _unitOf(String figure) => int.tryParse(figure) == null ? null : currentL10n.minutesUnit;

/// The figure of a departure waited for, as the departure lists say it (F1): "à quai" ("à l'arrêt" for a bus) when the
/// real time says it is there, within 30 s and once its time is past (a late vehicle not gone yet), else its minutes:
/// never a red header without a figure
String _departureFigure(DateTime departure, DateTime now, Departure? vehicle, LineSummary? line) {
  final minutes = minutesLeft(departure.difference(now));
  // As the departure lists say it (F1): at the platform when the real time says so, or within 30 s and past its time
  if (line != null && (vehicle?.atStop == true || minutes == 0)) {
    return atStopLabel(line.mode);
  }
  return minutes > 0 ? '$minutes' : currentL10n.now;
}

/// The platform announced before the current one for the train waited for, when that train's platform changed (from
/// the platform alerts given: `platform-<step>-<train>-<platform>`); null otherwise
String? previousPlatform(GoState state) {
  final step = state.progress.step;
  final current = state.currentVehicle?.platform?.trim();
  if (current == null || current.isEmpty) {
    return null;
  }
  final prefix = 'platform-$step-${goVehicleKey(state.currentVehicle!)}-';
  return state.progress.fired
      .where((id) => id.startsWith(prefix) && id != '$prefix$current')
      .map((id) => id.substring(prefix.length))
      .lastOrNull;
}

extension on String {
  /// `voie 3` → `Voie 3`, at the start of a line
  String get _capitalized => isEmpty ? this : this[0].toUpperCase() + substring(1);
}
