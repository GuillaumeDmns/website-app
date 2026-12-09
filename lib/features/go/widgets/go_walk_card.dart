import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme.dart';
import '../../../core/api/models.dart';
import '../../../core/utils/time_format.dart';
import '../../../core/widgets/size_reporter.dart';
import '../../../l10n/l10n.dart';
import '../../journey/journey_labels.dart';
import '../go_cards.dart';
import '../go_glance.dart';
import '../go_guidance.dart';
import '../go_state.dart';
import '../go_tracker.dart';
import 'go_card_parts.dart';

/// A move on foot (or by bike, by car), like Citymapper's: where to and how long, then its turns (from the next one on
/// the move in progress, which the map labels too), the time to spare on the ride after it, the best way into the
/// station it ends at. Its header says what needs attention: walking too slowly for the ride, off the way.
class GoWalkCard extends ConsumerWidget {
  const GoWalkCard({
    super.key,
    required this.state,
    required this.card,
    required this.live,
    required this.done,
    this.onHeadSize,
    this.outAlong = 0,
    this.entrance,
  });

  final GoState state;
  final GoCard card;

  /// The card of what is going on
  final bool live;
  final bool done;

  /// The size of what the sheet shows of it at rest
  final ValueChanged<Size>? onHeadSize;

  /// Meters along the move once out of the station before it, for "Je suis ici"
  final double outAlong;

  /// The best way into the station it ends at
  final StationEntrance? entrance;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = DateTime.now();
    final tracker = state.tracker;
    final progress = state.progress;
    final step = tracker.steps[card.step];
    final section = step.section;
    final moving = progress.phase == GoPhase.moving && progress.step == card.step;
    final pace = movePace(state, step);
    // Navitia's length sometimes leaves out the way through a station that its path draws: the longer of the two. Out of
    // a station ([outAlong]), counted from its way out, the exit card's (G7)
    final fromExit = outAlong > 0 && (!moving || progress.along < outAlong);
    final meters = fromExit
        ? math.max(0.0, step.line.length - outAlong)
        : moving
            ? metersToGo(state)
            : math.max((section.length ?? 0).toDouble(), step.line.length);
    final minutes = moving ? math.max(1, (meters / pace / 60).ceil()) : math.max(1, (section.duration / 60).round());
    // Where to, without its town: the title stays a line or two at a glance, the town goes under it
    final (name: to, :town) = placeParts(section.to?.name ?? '');

    final glance = live && moving ? goGlance(state, now, turns: false) : null;
    final header = glance != null && glance.tone != GoTone.ok
        ? GoCardHeader.alert(glance, live: true)
        : GoCardHeader(
            leading: GoMoveIcon(icon: moveIcon(section.kind), live: live),
            title: section.kind == SectionKind.transfer ? context.l10n.goTransferTo(to) : context.l10n.goVerbTo(moveVerb(section.kind), to),
            subtitle: [if (meters >= 1) formatDistance(meters.round()), ?town].join(' · '),
            figure: '$minutes',
            unit: context.l10n.minutesUnit,
            figureLabel: context.l10n.goFigureArrives,
            live: live,
            done: done,
          );

    final turns = goWalkTurns(context, state, step, moving: moving, pace: pace, from: outAlong);
    final head = [
      header,
      if (!live && !done) GoHereButton(card: card, along: outAlong),
      if (live && progress.issue == GoIssue.offRoute) GoOffRouteActions(state: state),
      // Right under the header, in what the sheet shows at rest: at the end of the card it sat below every turn
      if (live && (state.locationOff || tracker.followsSchedule(progress, now))) GoNoGpsLine(locationOff: state.locationOff),
      if (live && moving) ?_marginLine(context, ref, now),
      ?turns.firstOrNull,
    ];
    return GoCardFrame(
      children: [
        SizeReporter(
          onSize: (size) => onHeadSize?.call(size),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (index, part) in head.indexed) ...[if (index > 0) const SizedBox(height: 12), part],
            ],
          ),
        ),
        ...turns.skip(1),
        if (entrance case final entrance?) GoStationAccess(entrance: entrance, exit: false),
      ],
    );
  }

  /// The time to spare on the ride after the move, green; walking too slowly, the departure after it
  Widget? _marginLine(BuildContext context, WidgetRef ref, DateTime now) {
    final margin = walkMargin(state, now);
    if (margin == null) {
      return null;
    }
    final colors = context.colors;
    final ride = state.tracker.steps[state.progress.step + 1];
    final vehicle = state.vehicleStep == state.progress.step + 1 ? state.vehicle : null;
    return switch (margin.level) {
      MarginLevel.ahead => GoContextLine(
          icon: Icons.check_circle,
          text: [
            context.l10n.goMarginAheadOf((margin.margin.inSeconds / 60).floor(), ride.section.line?.label ?? '', formatClock(margin.departure)),
            ?platformLabel(ride.section.line, vehicle?.platform),
          ].join(' · '),
          color: colors.live,
        ),
      // The header says to hurry, or that it will be missed: here, the plan B
      MarginLevel.hurry || MarginLevel.late => switch (goNextCatchable(ref, state, margin, now)) {
          (:final time, :final later) => GoContextLine(icon: Icons.update, text: context.l10n.goIfMissed(formatClock(time), later)),
          null => null,
        },
    };
  }
}

/// Navitia's instructions of the move [step] as Citymapper lists them: how far after the one before, what to do, how
/// long. On the move in progress ([moving]), from the next turn (the ones gone by are left out), its distance from the
/// user; out of a station, from its way out [from] meters along (the exit card says how to get out: not twice, G7).
List<Widget> goWalkTurns(BuildContext context, GoState state, GoStep step, {required bool moving, required double pace, double from = 0}) {
  final walks = step.section.steps;
  if (walks.isEmpty) {
    return const [];
  }
  // The places of the map's callout
  final alongs = walkStepAlongs(step);
  final along = moving ? state.progress.along : 0.0;
  final next = moving ? nextManeuver(step, along) : null;
  final rows = <Widget>[];
  var first = true;
  for (final (index, walk) in walks.indexed) {
    final at = alongs[index];
    if (moving && at < along - 3 && walk != next?.walk) {
      continue;
    }
    // Inside the station, before its way out ("Sortez de Auber via r. Auber": the exit card says it)
    if (from > 0 && at < from - 3) {
      continue;
    }
    final start = first && moving ? math.max(along, from) : (index == 0 ? 0.0 : alongs[index - 1]);
    first = false;
    rows.add(_TurnRow(walk: walk, meters: walk.offset == 0 ? null : math.max(0.0, at - start), pace: pace, next: walk == next?.walk));
  }
  return rows;
}

/// One instruction of a move, like Citymapper's: its arrow in a square, `Dans 35 m` over what to do, the time it takes
class _TurnRow extends StatelessWidget {
  const _TurnRow({required this.walk, required this.meters, required this.pace, required this.next});

  final WalkStep walk;

  /// From the instruction before (from the user for the first one of the move in progress); null for the first one
  final double? meters;
  final double pace;

  /// The next turn of the move in progress
  final bool next;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = next ? theme.colorScheme.primary : theme.colorScheme.onSurface;
    final meters = this.meters;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(color: context.colors.subtle, borderRadius: BorderRadius.circular(9)),
          child: Icon(walk.offset == 0 ? Icons.navigation_outlined : turnIcon(walk.direction), size: 22, color: color),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (meters != null)
                Text(context.l10n.goInDistance(formatDistance(meters.round())),
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600, color: next ? color : null)),
              Text(walk.instruction, style: theme.textTheme.bodyMedium?.copyWith(height: 1.3)),
            ],
          ),
        ),
        if (meters != null) ...[
          const SizedBox(width: 8),
          Text(goWalkMinutes(Duration(seconds: (meters / pace).round())),
              style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted)),
        ],
      ],
    );
  }
}
