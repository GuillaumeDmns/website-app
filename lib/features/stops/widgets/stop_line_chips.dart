import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/api/models.dart';
import '../../../core/utils/mode_kind.dart';
import '../../../core/widgets/line_badge.dart';
import '../../../core/widgets/sideways.dart';
import '../../../l10n/l10n.dart';

/// A filter of a stop's departures: one of its lines, or its buses together
class StopFilter {
  const StopFilter.line(LineSummary this.line)
      : key = 'line:',
        lineIds = const {};

  StopFilter._buses(this.lineIds)
      : key = busesKey,
        line = null;

  /// The buses' chip's key
  static const busesKey = 'buses';

  final String key;

  /// Its line; null for the buses together
  final LineSummary? line;

  /// The buses' lines (its line's alone otherwise, [ids])
  final Set<String> lineIds;

  String get id => line == null ? key : '$key${line!.id}';

  /// The lines it keeps
  Set<String> get ids => line == null ? lineIds : {line!.id};

  /// A stop's filters (the audit's design B): its lines by kind as on the map (metro, RER · Train, tram, bus), each its
  /// own chip; its buses together beyond [maxBuses] when it has other kinds (La Défense's twenty), each its own
  /// otherwise (a bus stop's); the buses replacing a train each its own, last: there for a while only, worth seeing.
  /// None for a stop of a single line: nothing to choose.
  static List<StopFilter> of(List<LineSummary> lines, {int maxBuses = 4}) {
    final regular = lines.where((line) => !line.replacement).toList();
    int rank(LineSummary line) => ModeKind.transit.indexOf(ModeKind.of(line.mode));
    final guided = regular.where((line) => ModeKind.of(line.mode) != ModeKind.bus).toList()
      ..sort((a, b) => rank(a).compareTo(rank(b)));
    final buses = regular.where((line) => ModeKind.of(line.mode) == ModeKind.bus).toList();
    final filters = [
      for (final line in guided) StopFilter.line(line),
      if (guided.isNotEmpty && buses.length > maxBuses)
        StopFilter._buses({for (final line in buses) line.id})
      else
        for (final line in buses) StopFilter.line(line),
      for (final line in lines.where((line) => line.replacement)) StopFilter.line(line),
    ];
    return filters.length < 2 ? const [] : filters;
  }
}

/// The filters of a stop's departures in a row scrolled sideways, "Tout" first: a tap keeps only that line (or the
/// buses), another tap on it or on "Tout" shows them all again. A line not stopping there now faded and crossed.
class StopLineChips extends StatelessWidget {
  const StopLineChips({super.key, required this.filters, required this.selected, required this.closed, required this.onSelected});

  final List<StopFilter> filters;

  /// [StopFilter.id] of the filter chosen; null for all of them
  final String? selected;

  /// Ids of the lines not stopping there now
  final Set<String> closed;

  final ValueChanged<String?> onSelected;

  @override
  Widget build(BuildContext context) {
    // As high as its text asks, not grown like it: the badges keep their size, and a chip twice as high as its badge
    // is a big empty circle
    final height = math.max(36.0, MediaQuery.textScalerOf(context).scale(14) * 1.2 + 14);
    return SizedBox(
      height: height + 12,
      child: SidewaysList(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
        children: [
          _Chip(
            selected: selected == null,
            height: height,
            label: context.l10n.stopFilterAll,
            onTap: () => onSelected(null),
            child: Text(context.l10n.stopFilterAll, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
          ),
          for (final filter in filters)
            _Chip(
              selected: selected == filter.id,
              height: height,
              label: filter.line == null
                  ? ModeKind.bus.label
                  : closed.contains(filter.line!.id)
                      ? '${filter.line!.label} · ${context.l10n.notServed}'
                      : filter.line!.label,
              onTap: () => onSelected(selected == filter.id ? null : filter.id),
              child: switch (filter.line) {
                null => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(ModeKind.bus.icon, size: 18),
                      const SizedBox(width: 4),
                      Text('${ModeKind.bus.label} · ${filter.lineIds.length}', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                    ],
                  ),
                final line when closed.contains(line.id) => Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Opacity(opacity: 0.35, child: LineBadge(line, size: 22)),
                      Positioned(
                        right: -6,
                        top: -6,
                        child: Icon(Icons.block, size: 14, color: Theme.of(context).colorScheme.error),
                      ),
                    ],
                  ),
                final line => LineBadge(line, size: 22),
              },
            ),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.selected, required this.height, required this.label, required this.onTap, required this.child});

  final bool selected;
  final double height;
  final String label;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        excludeSemantics: true,
        child: Material(
          color: selected ? scheme.primary.withValues(alpha: Theme.of(context).brightness == Brightness.light ? 0.12 : 0.24) : scheme.surface,
          shape: StadiumBorder(side: BorderSide(color: selected ? scheme.primary : context.colors.controlOutline, width: selected ? 2 : 1)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Container(
              height: height,
              constraints: BoxConstraints(minWidth: height + 8),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
