import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/models.dart';
import '../../../core/utils/time_format.dart';
import '../../../core/widgets/line_badge.dart';
import '../../../core/widgets/ui.dart';
import '../../../l10n/l10n.dart';
import '../../traffic/disruption_widgets.dart';
import '../journey_labels.dart';
import '../../traffic/traffic_providers.dart';
import '../../../app/theme.dart';

/// What the journey planner says of [journey] among the options it gives, for its card; null when it says nothing
/// that sets it apart. Navitia's own words, never worked out here: its tags first (`asap`, `less_transfers`,
/// `less_fallbacks`, `proposal`: IDFM's), then its type for a way without public transport or an older planner. Tags
/// most options carry (`walking`, `ecologic`, `reliable`) and the types `rapid` and `comfort`, given to several
/// options at once, say nothing.
String? journeyTag(JourneyOption journey) {
  final l10n = currentL10n;
  for (final (tag, label) in [
    ('asap', l10n.journeyAsap),
    ('less_transfers', l10n.journeyComfort),
    ('less_fallbacks', l10n.journeyLessWalk),
    ('proposal', l10n.journeyBest),
  ]) {
    if (journey.tags.contains(tag)) {
      return label;
    }
  }
  return switch (journey.type) {
    'best' => l10n.journeyBest,
    'fastest' => l10n.journeyRapid,
    'less_fallback_walk' => l10n.journeyLessWalk,
    'non_pt_walk' => l10n.journeyWalk,
    'non_pt_bike' || 'non_pt_bss' => l10n.journeyBike,
    'bike_share' => l10n.journeyBikeShare,
    'car' => l10n.journeyCar,
    _ => null,
  };
}

/// Whether the fare is worth a place on the cards of [journeys]: only when they don't all cost the same
bool faresDiffer(List<JourneyOption> journeys) => {for (final journey in journeys) journey.fare ?? 0}.length > 1;

/// Result row in two lines: the chain of lines and walks with the duration in large figures (the fare by it when the
/// options don't cost the same); when to leave (green), the arrival and what sets the option apart ([tag]); when the
/// same way leaves again among the options, when to leave for those ([later]). A third line only when one of its lines
/// is disrupted, written in clear. The first ride's next departures and where it leaves from are in the detail.
class JourneyCard extends ConsumerWidget {
  const JourneyCard({
    super.key,
    required this.journey,
    required this.now,
    required this.onTap,
    this.selected = false,
    this.tag,
    this.showFare = false,
    this.elevatorsOut = const [],
    this.later = const [],
    this.onHover,
  });

  final JourneyOption journey;
  final DateTime now;
  final VoidCallback onTap;

  /// Shown on the map
  final bool selected;

  /// What sets it apart among the results ([journeyTag])
  final String? tag;

  /// See [faresDiffer]
  final bool showFare;

  /// Step-free journeys asked: the stops where it gets on or off a ride with an elevator out of order
  /// ([elevatorOutages]), said on the card
  final List<String> elevatorsOut;

  /// When to leave for the options going the same way later ([byWay]), shown on this card instead of their own:
  /// `Puis à 23:50, 00:20`
  final List<DateTime> later;

  /// Mouse over the card, or the keyboard on it (desktop / web)
  final VoidCallback? onHover;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = context.colors;
    final minutes = (journey.duration / 60).round();
    final fare = journey.fare;
    final severities = ref.watch(lineSeveritiesProvider);
    final works = ref.watch(lineWorksProvider);
    // Its lines that go wrong, the interrupted ones first
    final troubles = <({LineSummary line, DisruptionSeverity severity})>[
      for (final severity in [DisruptionSeverity.blocking, DisruptionSeverity.disrupted])
        for (final line in {for (final ride in journey.rides) ?ride.line})
          if (severities[line.id] == severity) (line: line, severity: severity),
    ];

    final card = AppCard(
      onTap: onTap,
      border: selected ? scheme.primary : null,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: SectionsStrip(journey: journey)),
              const SizedBox(width: 8),
              // Only when the options don't cost the same: by the duration, what is weighed against it
              if (showFare && fare != null && fare > 0) ...[
                Text(formatFare(fare), style: theme.textTheme.bodySmall?.copyWith(color: colors.muted, letterSpacing: 0)),
                const SizedBox(width: 10),
              ],
              // Like Citymapper: the duration in large figures
              if (minutes < 60) ...[
                Text('$minutes', style: theme.textTheme.headlineSmall?.copyWith(fontSize: 28, height: 1.05)),
                Padding(
                  padding: const EdgeInsets.only(left: 2, top: 10),
                  child: Text('min', style: theme.textTheme.labelMedium),
                ),
              ] else
                Text(formatDuration(journey.duration), style: theme.textTheme.titleLarge),
            ],
          ),
          const SizedBox(height: 6),
          // The departure is said by when to leave, the arrival alone after it; the planner's tag beside them when it
          // fits, under them otherwise (`Moins de correspondances`): never cutting the times in two
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                Text.rich(
                  TextSpan(children: [
                    // Green while it can be taken; a departure gone said as a plain time
                    TextSpan(
                      text: leaveLabel(journey.departure, now, timed: journey.rides.isNotEmpty),
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: departureGone(journey.departure, now, timed: journey.rides.isNotEmpty) ? colors.muted : colors.live,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    // The order of the list, read here
                    TextSpan(
                      text: '\u00a0· ${context.l10n.arrivalAt(formatClock(journey.arrival))}',
                      style: TextStyle(color: scheme.onSurface),
                    ),
                  ]),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.muted,
                    letterSpacing: 0,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (tag case final tag?)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(color: colors.subtle, borderRadius: BorderRadius.circular(6)),
                    child: Text(tag, style: theme.textTheme.labelMedium?.copyWith(fontSize: 12, fontWeight: FontWeight.w600)),
                  ),
              ],
            ),
          ),
          // The same way again, as Citymapper's next departures: the times alone, the first one said when to leave
          if (later.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              context.l10n.journeyThenAt(later.take(3).map(formatClock).join(', ')),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.muted,
                letterSpacing: 0,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
          if (troubles.isNotEmpty || elevatorsOut.isNotEmpty) ...[
            const SizedBox(height: 9),
            Divider(height: 1, color: scheme.outline),
            const SizedBox(height: 3),
            // In a wheelchair, what may stop the way first
            if (elevatorsOut.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: NoticeLine(icon: Icons.elevator_outlined, text: context.l10n.elevatorsOutAt(elevatorsOut.join(', '))),
              ),
            for (final trouble in troubles.take(2))
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: NoticeLine(
                  icon: works.contains(trouble.line.id) ? worksIcon : severityIcon(trouble.severity),
                  // `N16 : perturbation majeure`, `L : travaux`
                  text: context.l10n.lineSeverity(
                    trouble.line.name ?? trouble.line.label,
                    trafficLabel(trouble.severity, works: works.contains(trouble.line.id)).toLowerCase(),
                  ),
                  color: trafficColor(context, trouble.severity, works: works.contains(trouble.line.id)),
                ),
              ),
          ],
        ],
      ),
    );
    return onHover == null
        ? card
        : MouseRegion(
            onEnter: (_) => onHover!(),
            // The card's own focus (Tab): this node takes none
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onFocusChange: (focused) => focused ? onHover!() : null,
              child: card,
            ),
          );
  }
}

/// Walk / line badges chain: 🚶 3 › (14) › (A)/(J) › 🚶 17, a ride's other lines joined to its own, disrupted lines marked
class SectionsStrip extends ConsumerWidget {
  const SectionsStrip({super.key, required this.journey});

  final JourneyOption journey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final severities = ref.watch(lineSeveritiesProvider);
    final works = ref.watch(lineWorksProvider);
    final items = <Widget>[];

    for (final section in journey.sections) {
      final Widget? item = switch (section.kind) {
        // With the other lines doing the same ride: `A / J`
        SectionKind.transit when section.line != null => LineBadges(
            [section.line!, ...section.alternatives],
            size: 24,
            first: (badge) => WithSeverity(
              severity: switch (severities[section.line!.id]) {
                DisruptionSeverity.info => null,
                final severity => severity,
              },
              works: works.contains(section.line!.id) && (severities[section.line!.id] ?? DisruptionSeverity.info) != DisruptionSeverity.info,
              dotSize: 12,
              child: badge,
            ),
          ),
        // The way itself, walked or ridden from end to end: its minutes are the journey's, said in large by it
        SectionKind.walk || SectionKind.bike when journey.sections.length == 1 =>
          Icon(moveIcon(section.kind), size: 20, color: context.colors.muted),
        SectionKind.walk || SectionKind.bike when section.duration >= 60 => MoveMinutes(section: section),
        _ => null,
      };
      if (item != null) {
        if (items.isNotEmpty) {
          items.add(Icon(Icons.chevron_right, size: 16, color: context.colors.controlOutline));
        }
        items.add(item);
      }
    }

    return Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 2, runSpacing: 6, children: items);
  }
}

/// A move in a chain of steps: its icon and its minutes (at least 1)
class MoveMinutes extends StatelessWidget {
  const MoveMinutes({super.key, required this.section});

  final JourneySection section;

  @override
  Widget build(BuildContext context) {
    final muted = context.colors.muted;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(moveIcon(section.kind), size: 20, color: muted),
        Text('${math.max(1, (section.duration / 60).round())}', style: TextStyle(fontSize: 12, color: muted)),
      ],
    );
  }
}
