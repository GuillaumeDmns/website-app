import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme.dart';
import '../../../core/utils/colors.dart';
import '../../../core/utils/punctuality.dart';
import '../../../core/utils/time_format.dart';
import '../../../core/widgets/line_badge.dart';
import '../../../core/widgets/size_reporter.dart';
import '../../../core/api/models.dart';
import '../../../core/widgets/ui.dart';
import '../../../l10n/l10n.dart';
import '../../journey/journey_labels.dart';
import '../../vehicle/vehicle_ride.dart';
import '../go_cards.dart';
import '../go_controller.dart';
import '../go_glance.dart';
import '../go_state.dart';
import '../go_tracker.dart';
import 'go_card_parts.dart';

/// A ride on board, like Citymapper's card after boarding: how many stops to where to get off and in how long, the
/// stops on a rail with their times, the user's dot between the stop left and the next one where GO puts them
/// ([GoTracker.betweenStops]: the GPS above ground, the clock underground), and "Alerter quand descendre". Its header
/// turns red when getting off is close.
class GoRideCard extends ConsumerWidget {
  const GoRideCard({super.key, required this.state, required this.card, required this.live, required this.done, this.onHeadSize});

  final GoState state;
  final GoCard card;
  final bool live;
  final bool done;
  final ValueChanged<Size>? onHeadSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final now = DateTime.now();
    final tracker = state.tracker;
    final progress = state.progress;
    final step = tracker.steps[card.step];
    final section = step.section;
    final line = section.line;
    final stops = section.stops;
    final onBoard = progress.phase == GoPhase.onBoard && progress.step == card.step;
    final left = onBoard ? tracker.stopsLeft(progress) : math.max(1, stops.length - 1);
    // The times of the vehicle followed as the API gives them, never moved by the delay GO measures itself
    final arrival = section.arrival;
    final minutes = onBoard ? minutesLeft(arrival.difference(now)) : math.max(1, (section.duration / 60).round());
    // Its time past, not there yet: the API didn't know the train late, no figure made up
    final approaching = onBoard && arrival.isBefore(now);
    // Stops without their towns, as the walk's card and the journey's detail
    final to = stopName(section.to?.name ?? '');
    final nextStop = progress.stopIndex + 1 < stops.length ? stopName(stops[progress.stopIndex + 1].name) : null;

    final glance = live && onBoard ? goGlance(state, now) : null;
    final header = glance != null && glance.tone != GoTone.ok
        ? GoCardHeader.alert(glance, live: true)
        : GoCardHeader(
            leading: line != null ? LineBadge(line, size: 30) : const Icon(Icons.directions_transit, size: 30),
            title: onBoard && left <= 1 ? context.l10n.goGetOffNext : context.l10n.goStopsTo(left, to),
            subtitle: !onBoard
                ? rideDirection(line, section.headsign)
                : left <= 1 || nextStop == null
                ? '$to · ${context.l10n.arrivalAt(formatClock(arrival))}'
                : context.l10n.goNextStop(nextStop),
            figure: approaching ? context.l10n.goApproaching : minutes <= 0 ? context.l10n.now : '$minutes',
            unit: approaching || minutes <= 0 ? null : context.l10n.minutesUnit,
            figureLabel: context.l10n.goFigureArrives,
            live: live,
            done: done,
          );
    // Late as the API says it of the departure followed, nothing otherwise; by the app's one rule of delays, as the
    // departures listed
    final vehicle = state.currentVehicle;
    final late = vehicle == null ? 0 : movedMinutes(vehicle.time, vehicle.aimedTime, delayed: vehicle.delayed);
    return GoCardFrame(
      children: [
        SizeReporter(
          onSize: (size) => onHeadSize?.call(size),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              if (!live && !done) ...[const SizedBox(height: 12), GoHereButton(card: card)],
              if (live && onBoard && progress.issue == GoIssue.offRoute) ...[const SizedBox(height: 12), GoOffRouteActions(state: state)],
              if (live && onBoard && state.locationOff) ...[const SizedBox(height: 12), GoNoGpsLine(locationOff: state.locationOff)],
              if (onBoard && late > 0) ...[
                const SizedBox(height: 12),
                GoContextLine(icon: Icons.schedule, text: context.l10n.goMinutesLate(late), color: context.colors.warning),
              ],
              if (!done) ...[
                const SizedBox(height: 12),
                _StopsRail(state: state, step: step, onBoard: onBoard, now: now, color: parseHexColor(line?.color, theme.colorScheme.primary)),
                const SizedBox(height: 4),
                _AlightAlertSwitch(step: card.step, on: !state.alightAlertsOff.contains(card.step)),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// The ride's stops on the app's one rail of a vehicle's ride ([VehicleRide], the audit's mock-up A): every stop of the
/// ride before boarding, the boarding stop in bold ("Votre gare"); on board from the stop left (faded) to where to get
/// off, the next one and where to get off tagged, the user's dot on the rail where GO puts them
/// ([GoTracker.betweenStops]: on its own row between the stop left and the next one, on a stop's dot at the stop).
class _StopsRail extends StatelessWidget {
  const _StopsRail({required this.state, required this.step, required this.onBoard, required this.now, required this.color});

  final GoState state;
  final GoStep step;
  final bool onBoard;
  final DateTime now;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final section = step.section;
    final stops = section.stops;
    if (stops.length < 2) {
      return const SizedBox.shrink();
    }
    final progress = state.progress;
    final last = stops.length - 1;
    final ride = goRideData(state.tracker, step, progress, now,
        onBoard: onBoard, vehicle: state.vehicleStep == state.tracker.steps.indexOf(step) ? state.vehicle : null);
    final left = onBoard ? math.min(progress.stopIndex, last - 1) : 0;
    final theme = Theme.of(context);
    return Semantics(
      label: context.l10n.goGetOffInAt(state.tracker.stopsLeft(progress), stopName(stops[last].name)),
      excludeSemantics: onBoard,
      child: VehicleRide(
        ride: ride,
        color: color,
        mode: section.line?.mode ?? TransportMode.bus,
        now: now,
        // The stop the user boards at, in bold as on a vehicle's page; not known when they were already in it
        origin: state.tracker.journey.type == aboardJourneyType ? null : ride.stops.first.stopId,
        marker: onBoard ? const _UserDot(key: goUserDotKey) : null,
        // Where GO puts the user between the two stops, not midway
        placeMarker: true,
        // On board, from the stop left to where to get off: what is behind is done
        window: onBoard ? stops.length - left : null,
        tags: {
          if (onBoard && left + 1 < last) left + 1: PillTag(text: context.l10n.goNextStopLabel, color: theme.colorScheme.primary),
          last: PillTag(text: context.l10n.goGetOffHere, color: theme.colorScheme.error),
        },
      ),
    );
  }
}

/// The ride [step] as GO's rail shows it ([VehicleRide]): its stops by name with the times GO keeps for them (the
/// vehicle followed's, the alighting stop's its arrival), those before where the user is served; on board the user at
/// the stop left plus the share of the way to the next one ([GoTracker.betweenStops]), else not placed. Its departure
/// is the one its departures card says: the planned time less than 2 min off it, else struck through beside the new one
/// ([vehicle]: its real time while waited for)
RideData goRideData(GoTracker tracker, GoStep step, GoProgress progress, DateTime now, {required bool onBoard, Departure? vehicle}) {
  final stops = step.section.stops;
  final last = stops.length - 1;
  final left = math.min(progress.stopIndex, math.max(0, last - 1));
  final delay = step.section.delay;
  final planned = vehicle?.aimedTime ?? (delay == null ? null : step.section.departure.subtract(Duration(seconds: delay)));
  // Said delayed by the real time, less than 2 min: its new time alone, as the rule counts it late
  final delayedALittle = vehicle != null && vehicle.delayed && planned != null && movedMinutes(step.section.departure, planned) == 0;
  final double? at = onBoard ? left + (tracker.betweenStops(progress, now) ?? 0.0) : null;
  return RideData(
    stops: [
      for (var k = 0; k <= last; k++)
        RideStop(
          stopId: stopName(stops[k].name),
          name: stopName(stops[k].name),
          // Where to get off: the ride's arrival (a stop's time is its departure)
          time: k == last ? step.section.arrival : step.stopTime(k),
          planned: k == 0 && !delayedALittle ? planned : null,
          served: at != null && k < at,
          // The times GO shows are the API's of the vehicle followed: not estimates in italics
          measured: true,
        ),
    ],
    at: at,
  );
}

/// The user's dot on the ride's rail (tests find it by it)
const goUserDotKey = ValueKey('goUserDot');

/// The user on the rail: the blue of the map's dot
class _UserDot extends StatelessWidget {
  const _UserDot({super.key});

  @override
  Widget build(BuildContext context) {
    final blue = Theme.of(context).colorScheme.secondary;
    return Container(
      width: 18,
      height: 18,
      decoration: BoxDecoration(
        color: blue,
        shape: BoxShape.circle,
        border: Border.all(color: context.colors.card, width: 3),
        boxShadow: [BoxShadow(color: blue.withValues(alpha: 0.18), spreadRadius: 4)],
      ),
    );
  }
}

/// "Alerter quand descendre" for one ride, on by default: off, getting off there is not felt
class _AlightAlertSwitch extends ConsumerWidget {
  const _AlightAlertSwitch({required this.step, required this.on});

  final int step;
  final bool on;

  @override
  Widget build(BuildContext context, WidgetRef ref) => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        secondary: Icon(on ? Icons.notifications_active_outlined : Icons.notifications_off_outlined),
        title: Text(context.l10n.goAlightAlert, style: Theme.of(context).textTheme.titleSmall),
        value: on,
        onChanged: (value) => ref.read(goControllerProvider.notifier).setAlightAlert(step, value),
      );
}
