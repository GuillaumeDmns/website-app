import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/api/models.dart';
import '../../../core/utils/disruption_title.dart';
import '../../../core/widgets/line_badge.dart';
import '../../../core/widgets/ui.dart';
import '../../../l10n/l10n.dart';
import '../../traffic/disruption_widgets.dart';

/// What touches a stop now, over its departures (the audit's design B): one row per disruption, its lines' badges (else
/// its level's icon) and its title on one line, the elevators out of order as one row; a tap shows the message. At most
/// [shown] rows, the others behind "N autres ici" unfolding them in place: the first departure stays in sight (La
/// Défense at night, five works). On the worst level's tint, like a disruption's card; the elevators alone on a plain
/// card.
class StopAlerts extends StatefulWidget {
  const StopAlerts({super.key, required this.disruptions, required this.lines});

  /// Rows shown before "N autres ici"
  static const shown = 3;

  /// Active ones touching the stop
  final List<Disruption> disruptions;

  /// The stop's lines, for the badges
  final Map<String, LineSummary> lines;

  @override
  State<StopAlerts> createState() => _StopAlertsState();
}

class _StopAlertsState extends State<StopAlerts> {
  bool _all = false;

  List<Disruption> get disruptions => widget.disruptions;

  Map<String, LineSummary> get lines => widget.lines;

  @override
  Widget build(BuildContext context) {
    final elevators = disruptions.where((disruption) => disruption.category == DisruptionCategory.elevator).toList();
    final others = disruptions.where((disruption) => disruption.category != DisruptionCategory.elevator).toList();
    if (disruptions.isEmpty) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final worst = others.isEmpty
        ? null
        : others.map((disruption) => disruption.severity).reduce((a, b) => a.index >= b.index ? a : b);
    final tint = worst == null ? null : severityColor(worst, theme.colorScheme);
    final rows = [
      for (final disruption in others)
        _AlertRow(
          leading: _leading(context, disruption),
          title: _title(disruption),
          onTap: () => _show(context, disruption.title ?? severityLabel(disruption.severity), [
            ...DisruptionCard.sections(disruption),
            ?DisruptionCard.period(disruption, DateTime.now()),
            ?disruption.message,
          ]),
        ),
      if (elevators.isNotEmpty)
        _AlertRow(
          leading: Icon(Icons.elevator_outlined, size: 20, color: theme.colorScheme.onSurfaceVariant),
          title: context.l10n.brokenElevators(elevators.length),
          onTap: () => _show(context, context.l10n.brokenElevators(elevators.length), [
            for (final elevator in elevators) [elevator.title ?? '', ?elevator.message].join('\n'),
          ]),
        ),
    ];
    return Card(
      margin: const EdgeInsets.only(top: 12),
      elevation: 0,
      color: tint?.withValues(alpha: 0.08) ?? context.colors.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radius),
        side: tint == null ? BorderSide.none : BorderSide(color: tint.withValues(alpha: 0.4)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final row in _all || rows.length <= StopAlerts.shown ? rows : rows.take(StopAlerts.shown - 1)) row,
          if (!_all && rows.length > StopAlerts.shown)
            _AlertRow(
              leading: Icon(Icons.expand_more, size: 20, color: theme.colorScheme.onSurfaceVariant),
              title: context.l10n.moreAlertsHere(rows.length - StopAlerts.shown + 1),
              onTap: () => setState(() => _all = true),
              chevron: false,
            ),
        ],
      ),
    );
  }

  List<LineSummary> _badges(Disruption disruption) => disruption.lineIds.map((id) => lines[id]).nonNulls.take(2).toList();

  String _title(Disruption disruption) => switch ((disruption.title, _badges(disruption))) {
        (null, _) => severityLabel(disruption.severity),
        (final title?, [final line]) => titleBeside(line, title),
        (final title?, _) => title,
      };

  Widget _leading(BuildContext context, Disruption disruption) {
    final badges = _badges(disruption);
    if (badges.isEmpty) {
      return Icon(
        disruption.category == DisruptionCategory.works ? worksIcon : severityIcon(disruption.severity),
        size: 20,
        color: severityColor(disruption.severity, Theme.of(context).colorScheme),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (index, line) in badges.indexed) ...[
          if (index > 0) const SizedBox(width: 3),
          LineBadge(line, size: 22),
        ],
      ],
    );
  }

  void _show(BuildContext context, String title, List<String> paragraphs) => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title, style: Theme.of(context).textTheme.titleMedium),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(child: SelectableText(paragraphs.where((text) => text.isNotEmpty).join('\n\n'))),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(context.l10n.close))],
        ),
      );
}

class _AlertRow extends StatelessWidget {
  const _AlertRow({required this.leading, required this.title, required this.onTap, this.chevron = true});

  final Widget leading;
  final String title;
  final VoidCallback onTap;

  /// Opens something (its message); not on "N autres ici", which unfolds
  final bool chevron;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: minTapTarget),
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Row(
          children: [
            ConstrainedBox(constraints: const BoxConstraints(minWidth: 28), child: leading),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                // One line each: the departures stay in sight; the whole title in its message. Two with a large text,
                // which leaves "1 ascenseur en…" of it.
                maxLines: MediaQuery.textScalerOf(context).scale(1) >= 1.3 ? 2 : 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            if (chevron) Icon(Icons.chevron_right, size: 20, color: theme.colorScheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}
