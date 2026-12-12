import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/api/models.dart';
import '../../core/utils/time_format.dart';
import '../../l10n/l10n.dart';
import '../journey/journey_labels.dart';
import 'go_state.dart';
import 'go_guidance.dart';
import 'go_tracker.dart';

/// A turn this close becomes the instruction (m)
const maneuverAhead = 250.0;

/// What to do now, in a few words
class GoInstruction {
  const GoInstruction({
    required this.title,
    this.subtitle,
    this.detail,
    this.towards,
    this.icon,
    this.line,
    this.urgent = false,
  });

  final String title;
  final String? subtitle;
  final String? detail;

  /// Under a turn: where the move goes and how far (`Marchez jusqu'à Châtelet · 350 m · 4 min`)
  final String? towards;
  final IconData? icon;

  /// Shown as a badge instead of [icon]
  final LineSummary? line;

  /// Act now (get off, vehicle leaving)
  final bool urgent;
}

/// Platform of the vehicle of the ride being waited for, or of the next ride (walking there, or on board the previous
/// one): `voie 2`, or `RER A voie 2` when it is not the current step
String? goPlatformText(GoState state) {
  final index = state.vehicleStep;
  final steps = state.tracker.steps;
  if (index == null || index >= steps.length || index < state.progress.step) {
    return null;
  }
  final line = steps[index].section.line;
  final label = platformLabel(line, state.vehicle?.platform);
  if (label == null) {
    return null;
  }
  final waitingForIt = index == state.progress.step && state.progress.phase == GoPhase.waiting;
  return waitingForIt ? label : '${line?.label ?? ''} $label';
}

/// Like the departure lists: whole minutes left (rounded down), "now" within 30 s
String _minutes(Duration duration) => switch (minutesLeft(duration)) {
      0 => currentL10n.now,
      final minutes => currentL10n.inMinutes(minutes),
    };

GoInstruction goInstruction(GoState state, DateTime now) {
  final tracker = state.tracker;
  final progress = state.progress;
  final step = tracker.stepOf(progress);

  if (progress.phase == GoPhase.arrived || step == null) {
    final arrivedAt = progress.arrivedAt ?? now;
    final late = arrivedAt.difference(state.journey.arrival).inMinutes;
    return GoInstruction(
      icon: Icons.flag,
      title: currentL10n.goArrived,
      subtitle: stopName(state.journey.sections.lastOrNull?.to?.name ?? ''),
      detail: currentL10n.goArrivedAt(formatClock(arrivedAt)) +
          (late.abs() >= 1 ? currentL10n.goPlannedSuffix(formatClock(state.journey.arrival)) : currentL10n.goAsPlannedSuffix),
    );
  }

  final section = step.section;
  switch (progress.phase) {
    case GoPhase.waiting:
      final vehicle = state.currentVehicle;
      final departure = tracker.expectedDeparture(step, progress, vehicle);
      final platform = platformLabel(section.line, vehicle?.platform);
      final boarding = section.boardingPositions;
      return GoInstruction(
        line: section.line,
        icon: Icons.directions_transit,
        title: currentL10n.goTake(section.line?.label ?? ''),
        subtitle: currentL10n.direction(section.headsign ?? ''),
        detail: [
          departure.isBefore(now.subtract(const Duration(seconds: 30)))
              ? currentL10n.goLeftAt(formatClock(shownDeparture(departure, vehicle)))
              : currentL10n.goDeparture(_minutes(departure.difference(now)), formatClock(shownDeparture(departure, vehicle))),
          if (vehicle == null) currentL10n.goScheduled,
          ?platform,
          // Stopping along part of the platform only
          if (vehicle != null && vehicle.shortTrain) currentL10n.shortTrain,
          if (boarding.isNotEmpty && boarding.length < 3) currentL10n.goBoard(boardingPositionNames(boarding)),
        ].join(' · '),
        urgent: departure.difference(now) <= const Duration(minutes: 1),
      );

    case GoPhase.onBoard:
      final left = tracker.stopsLeft(progress);
      final stops = section.stops;
      final nextStop = progress.stopIndex + 1 < stops.length ? stopName(stops[progress.stopIndex + 1].name) : null;
      final arrival = section.arrival;
      return GoInstruction(
        line: section.line,
        icon: Icons.directions_transit,
        title: left <= 1 ? currentL10n.goGetOffNext : currentL10n.goStayOnBoard,
        subtitle: left <= 1
            ? stopName(section.to?.name ?? '')
            : currentL10n.goGetOffInAt(left, stopName(section.to?.name ?? '')),
        detail: [
          if (nextStop != null && left > 1) currentL10n.goNextStop(nextStop),
          currentL10n.goArrivalAround(formatClock(arrival)),
        ].join(' · '),
        urgent: left <= 1,
      );

    case GoPhase.moving:
      final meters = metersToGo(state);
      final nextStep = progress.step + 1 < tracker.steps.length ? tracker.steps[progress.step + 1] : null;
      final walkMinutes = math.max(1, (meters / movePace(state, step) / 60).ceil());
      String? detail;
      if (nextStep != null && nextStep.isRide) {
        final vehicle = state.vehicleStep == progress.step + 1 ? state.vehicle : null;
        final departure = tracker.expectedDeparture(nextStep, progress, vehicle);
        final platform = platformLabel(nextStep.section.line, vehicle?.platform);
        detail = [
          '${nextStep.section.line?.label ?? ''} ${_minutes(departure.difference(now))} (${formatClock(shownDeparture(departure, vehicle))})',
          ?platform,
        ].join(' · ');
      }
      final goTo = currentL10n.goVerbTo(moveVerb(section.kind), stopName(section.to?.name ?? ''));
      final toGo = meters >= 1 ? '${formatDistance(meters.round())} · ${currentL10n.minutesShort(walkMinutes)}' : null;
      // A turn coming: what to do there first, like a navigation app
      final maneuver = nextManeuver(step, progress.along);
      if (maneuver != null && maneuver.meters <= maneuverAhead) {
        return GoInstruction(
          icon: maneuver.icon,
          title: maneuver.label,
          subtitle: [currentL10n.goInDistance(formatDistance(maneuver.meters.round())), ?maneuver.walk.name].join(' · '),
          detail: [goTo, ?toGo, ?detail].join(' · '),
          towards: [goTo, ?toGo].join(' · '),
        );
      }
      return GoInstruction(
        icon: moveIcon(section.kind),
        title: goTo,
        subtitle: toGo,
        detail: detail,
      );

    case GoPhase.arrived:
      throw StateError('handled above');
  }
}
