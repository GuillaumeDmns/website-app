import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/api/models.dart';
import '../../core/utils/time_format.dart';
import '../../l10n/l10n.dart';
import 'traffic_providers.dart';

Color severityColor(DisruptionSeverity? severity, ColorScheme scheme) {
  final colors = scheme.brightness == Brightness.light ? AppColors.light : AppColors.dark;
  return switch (severity) {
    DisruptionSeverity.blocking => colors.cancelled,
    DisruptionSeverity.disrupted => colors.warning,
    DisruptionSeverity.info => scheme.secondary,
    null => colors.live,
  };
}

/// A level's icon, the same in a sentence (traffic page, cards) and on a badge's corner ([SeverityDot]): a disc with its
/// glyph
IconData severityIcon(DisruptionSeverity? severity) => switch (severity) {
      DisruptionSeverity.blocking => Icons.cancel,
      DisruptionSeverity.disrupted => Icons.error,
      DisruptionSeverity.info => Icons.info,
      null => Icons.check_circle,
    };

/// Works going on a line (nothing worse): its sign's glyph, in a sentence as on a badge's corner ([WorksSign])
const worksIcon = Icons.construction;

String severityLabel(DisruptionSeverity? severity) => switch (severity) {
      DisruptionSeverity.blocking => currentL10n.severityBlocking,
      DisruptionSeverity.disrupted => currentL10n.severityDisrupted,
      DisruptionSeverity.info => currentL10n.severityInfo,
      null => currentL10n.severityNormal,
    };

/// Small round severity marker, drawn on a corner of a line badge: the level's icon ([severityIcon]) on a ring of the
/// page's color, as next to its word ([TrafficMark])
class SeverityDot extends StatelessWidget {
  const SeverityDot({super.key, required this.severity, this.size = 14});

  final DisruptionSeverity? severity;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: scheme.surface, shape: BoxShape.circle),
      // The glyph's disc fills five sixths of its box: a ring of the page's color around it
      child: OverflowBox(
        maxWidth: size * 1.15,
        maxHeight: size * 1.15,
        child: Icon(severityIcon(severity), size: size * 1.15, color: severityColor(severity, scheme)),
      ),
    );
  }
}

/// Works sign drawn on a corner of a line badge: the works glyph ([worksIcon]) in white on orange
class WorksSign extends StatelessWidget {
  const WorksSign({super.key, this.size = 14});

  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: context.colors.warning,
        shape: BoxShape.circle,
        border: Border.all(color: scheme.surface, width: 1.5),
      ),
      child: Icon(worksIcon, size: size * 0.6, color: Colors.white),
    );
  }
}

/// A line's traffic as one mark, the same on its badge's corner and next to its word: works when that is all there is
/// ([LineTraffic.works]), else its level
class TrafficMark extends StatelessWidget {
  const TrafficMark({super.key, required this.severity, this.works = false, this.size = 16});

  final DisruptionSeverity? severity;
  final bool works;
  final double size;

  @override
  Widget build(BuildContext context) => works ? WorksSign(size: size) : SeverityDot(severity: severity, size: size);
}

/// What a line's traffic is called: "Travaux" for works alone, else its level's word
String trafficLabel(DisruptionSeverity? severity, {bool works = false}) =>
    works ? currentL10n.severityWorks : severityLabel(severity);

/// The color of a line's traffic: works alone in the works' orange, else its level's
Color trafficColor(BuildContext context, DisruptionSeverity? severity, {bool works = false}) =>
    works ? context.colors.warning : severityColor(severity, Theme.of(context).colorScheme);

/// What the marks on the badges mean, under a grid of lines
class TrafficLegend extends StatelessWidget {
  const TrafficLegend({super.key});

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(color: context.colors.muted);
    Widget entry(Widget mark, String label) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [mark, const SizedBox(width: 6), Flexible(child: Text(label, style: style))],
        );
    return Wrap(
      spacing: 16,
      runSpacing: 8,
      children: [
        for (final severity in DisruptionSeverity.values.reversed)
          entry(SeverityDot(severity: severity), severityLabel(severity)),
        entry(const WorksSign(), context.l10n.severityWorks),
      ],
    );
  }
}

/// Line badge (or any child) with a severity dot on its top right corner when disrupted, or the works sign when its
/// trouble is [works]
class WithSeverity extends StatelessWidget {
  const WithSeverity({super.key, required this.severity, required this.child, this.dotSize = 14, this.works = false});

  final DisruptionSeverity? severity;
  final Widget child;
  final double dotSize;
  final bool works;

  @override
  Widget build(BuildContext context) {
    if (severity == null && !works) {
      return child;
    }
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        Positioned(
          top: -dotSize / 3,
          right: -dotSize / 3,
          child: TrafficMark(severity: severity, works: works, size: dotSize),
        ),
      ],
    );
  }
}

/// Disruptions of a line or a stop: active ones as cards (tap to read the message), elevator outages grouped,
/// upcoming ones at the end.
class DisruptionList extends StatelessWidget {
  const DisruptionList({super.key, required this.disruptions, this.leading, this.expanded = false});

  final List<Disruption> disruptions;

  /// Widget shown before each disruption's title (e.g. the line badges), from its line ids
  final Widget? Function(Disruption disruption)? leading;

  /// The active ones' messages shown at once (a ride's alerts), not a tap away
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final elevators = disruptions.where((d) => d.category == DisruptionCategory.elevator && d.active).toList();
    final active = disruptions.where((d) => d.active && d.category != DisruptionCategory.elevator).toList();
    final upcoming = disruptions.where((d) => !d.active).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final disruption in active) DisruptionCard(disruption: disruption, leading: leading?.call(disruption), expanded: expanded),
        if (elevators.isNotEmpty) _ElevatorCard(disruptions: elevators, expanded: expanded),
        if (upcoming.isNotEmpty)
          FoldedDisruptions(
            disruptions: upcoming,
            title: context.l10n.upcomingDisruptions(upcoming.length),
            icon: Icons.event_outlined,
            leading: leading,
          ),
      ],
    );
  }
}

class DisruptionCard extends StatelessWidget {
  const DisruptionCard({super.key, required this.disruption, this.leading, this.expanded = false});

  final Disruption disruption;
  final Widget? leading;

  /// Its message shown at first
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = disruption.active ? severityColor(disruption.severity, theme.colorScheme) : theme.colorScheme.onSurfaceVariant;
    final period = DisruptionCard.period(disruption, DateTime.now());
    final subtitle = [...sections(disruption), ?period].join('\n');

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: color.withValues(alpha: 0.08),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radius),
        side: BorderSide(color: color.withValues(alpha: 0.4)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: expanded,
          tilePadding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          expandedAlignment: Alignment.topLeft,
          leading: leading ?? Icon(disruption.category == DisruptionCategory.works ? worksIcon : severityIcon(disruption.severity), color: color),
          title: Text(disruption.title ?? severityLabel(disruption.severity),
              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
          subtitle: subtitle.isEmpty ? null : Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          children: [
            if (disruption.message != null) SelectableText(disruption.message!, style: theme.textTheme.bodyMedium),
          ],
        ),
      ),
    );
  }

  /// "Between Châtelet and Nation", for each impacted section
  static List<String> sections(Disruption disruption) => [
        for (final section in disruption.sections)
          if (section.fromName != null && section.toName != null) currentL10n.betweenStops(section.fromName!, section.toName!),
      ];

  static String? period(Disruption disruption, DateTime now) {
    final start = disruption.start;
    final end = disruption.end;
    if (!disruption.active && start != null) {
      return currentL10n.fromDate('${formatDay(start, now)} ${formatClock(start)}');
    }
    // Far away ends (works planned for months, placeholder years) say nothing useful
    if (end != null && end.difference(now).inDays < 60) {
      return currentL10n.untilDate('${formatDay(end, now)} ${formatClock(end)}');
    }
    return null;
  }
}

/// One line per disruption (icon and title), the message in a dialog: compact, and sized correctly inside
/// `IntrinsicHeight` (the journey timeline), unlike the expandable cards.
class DisruptionLine extends StatelessWidget {
  const DisruptionLine({super.key, required this.disruption});

  final Disruption disruption;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = severityColor(disruption.severity, theme.colorScheme);
    final title = disruption.title ?? severityLabel(disruption.severity);

    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          icon: Icon(severityIcon(disruption.severity), color: color),
          title: Text(title, style: theme.textTheme.titleMedium),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(child: SelectableText(disruption.message ?? '')),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(context.l10n.close))],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(disruption.category == DisruptionCategory.works ? worksIcon : severityIcon(disruption.severity),
                size: 16, color: color),
            const SizedBox(width: 6),
            Expanded(
              child: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: color, fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Active disruptions of a ride's line, information messages left out: the first [max] of them, one line each
class RideDisruptions extends ConsumerWidget {
  const RideDisruptions({super.key, required this.lineId, this.max = 3, this.top = 8});

  /// None for a line the GTFS doesn't know (empty id)
  final String? lineId;
  final int max;

  /// Space above them, when there are some
  final double top;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lineId = this.lineId;
    if (lineId == null || lineId.isEmpty) {
      return const SizedBox.shrink();
    }
    final disruptions = (ref.watch(lineDisruptionsProvider(lineId)).value ?? const <Disruption>[])
        .where((disruption) => disruption.active && disruption.severity != DisruptionSeverity.info)
        .take(max)
        .toList();
    if (disruptions.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: EdgeInsets.only(top: top),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (final disruption in disruptions) DisruptionLine(disruption: disruption)],
      ),
    );
  }
}

class _ElevatorCard extends StatelessWidget {
  const _ElevatorCard({required this.disruptions, required this.expanded});

  final List<Disruption> disruptions;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: context.colors.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.radius)),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: expanded,
          tilePadding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          expandedAlignment: Alignment.topLeft,
          leading: Icon(Icons.elevator_outlined, color: color),
          title: Text(
            context.l10n.brokenElevators(disruptions.length),
            style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
          children: [
            for (final disruption in disruptions)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('• ${disruption.title ?? ''}', style: theme.textTheme.bodyMedium),
                    // Where it is
                    if (disruption.message != null)
                      Padding(
                        padding: const EdgeInsets.only(left: 10),
                        child: Text(disruption.message!, style: theme.textTheme.bodySmall?.copyWith(color: color)),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Disruptions as one folded card, like the elevators out of order: the upcoming ones (the same shape as the ones going
/// on, faded: no level's color yet), a stop's lines' elsewhere; unfolded, each with when it starts or ends and where,
/// its message
class FoldedDisruptions extends StatelessWidget {
  const FoldedDisruptions({super.key, required this.disruptions, required this.title, required this.icon, this.leading});

  final List<Disruption> disruptions;

  /// `3 perturbations à venir`, `Ailleurs sur ces lignes (3)`
  final String title;
  final IconData icon;

  /// Shown before each one's title instead of its icon (the line badges of a stop's page)
  final Widget? Function(Disruption disruption)? leading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final now = DateTime.now();
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: context.colors.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.radius)),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          expandedAlignment: Alignment.topLeft,
          leading: Icon(icon, color: muted),
          title: Text(
            title,
            style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
          children: [
            for (final (index, disruption) in disruptions.indexed)
              Padding(
                padding: EdgeInsets.only(top: index == 0 ? 0 : 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2, right: 6),
                          child: leading?.call(disruption) ??
                              Icon(
                                disruption.category == DisruptionCategory.works ? worksIcon : severityIcon(disruption.severity),
                                size: 16,
                                color: muted,
                              ),
                        ),
                        Expanded(
                          child: Text(disruption.title ?? severityLabel(disruption.severity),
                              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500)),
                        ),
                      ],
                    ),
                    for (final line in [...DisruptionCard.sections(disruption), ?DisruptionCard.period(disruption, now)])
                      Padding(
                        padding: const EdgeInsets.only(left: 22),
                        child: Text(line, style: theme.textTheme.bodySmall?.copyWith(color: muted)),
                      ),
                    if (disruption.message != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(22, 4, 0, 0),
                        child: SelectableText(disruption.message!, style: theme.textTheme.bodySmall),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
