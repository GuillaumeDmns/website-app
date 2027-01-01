import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../core/api/models.dart';
import '../../core/utils/disruption_title.dart';
import '../../core/widgets/async_view.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/page_back_button.dart';
import '../../core/widgets/skeleton.dart';
import '../../app/theme.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import 'disruption_widgets.dart';
import 'traffic_providers.dart';

/// Traffic state, what goes wrong first (design 2i1): the disrupted main lines with their disruption titles (interrupted
/// ones on top), the disrupted bus lines and the lines with an information folded, then the grid of every main line per
/// mode (colored dot when disrupted).
class TrafficScreen extends ConsumerWidget {
  const TrafficScreen({super.key});

  static const _mainModes = [TransportMode.metro, TransportMode.rer, TransportMode.transilien, TransportMode.tram];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final traffic = ref.watch(trafficProvider);
    final theme = Theme.of(context);

    return RefreshIndicator(
      onRefresh: () => ref.refresh(trafficProvider.future),
      child: ListView(
        controller: PanelScrollScope.of(context),
        padding: const EdgeInsets.fromLTRB(4, 8, 16, 24),
        children: [
          Row(
            children: [
              const PageBackButton(),
              Expanded(
                child: PageTitle(context.l10n.trafficTitle, large: true),
              ),
              UpdatedAgo(value: traffic),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: AsyncView(
              value: traffic,
              onRetry: () => ref.invalidate(trafficProvider),
              data: (lines) {
                final disrupted = lines
                    .where((line) => line.severity != null && line.severity != DisruptionSeverity.info)
                    .toList();
                final main = disrupted.where((line) => _mainModes.contains(line.line.mode)).toList()
                  // Interrupted before disrupted
                  ..sort((a, b) => b.severity!.index.compareTo(a.severity!.index));
                final others = disrupted.where((line) => !_mainModes.contains(line.line.mode)).toList();
                final informations = lines.where((line) => line.severity == DisruptionSeverity.info).toList();

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 8),
                    AppCard(
                      padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (main.isEmpty)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(severityIcon(null), color: severityColor(null, theme.colorScheme)),
                              title: Text(context.l10n.trafficAllNormal),
                            ),
                          for (final (index, line) in main.indexed) ...[
                            if (index > 0) const Divider(indent: 42),
                            _LineTrafficTile(traffic: line),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (others.isNotEmpty) _BusLines(lines: others),
                    if (informations.isNotEmpty)
                      Theme(
                        data: theme.copyWith(dividerColor: Colors.transparent),
                        child: ExpansionTile(
                          // In line with the sections' titles
                          tilePadding: const EdgeInsets.symmetric(horizontal: 4),
                          title: Text(
                            context.l10n.linesWithInformation(informations.length),
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                          ),
                          children: [for (final line in informations) _LineTrafficTile(traffic: line)],
                        ),
                      ),
                    const SizedBox(height: 8),
                    AppCard(
                      padding: const EdgeInsets.fromLTRB(16 - _ModeGrid.around, 4, 16 - _ModeGrid.around, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final mode in _mainModes)
                            if (lines.where((line) => line.line.mode == mode).toList() case final modeLines
                                when modeLines.isNotEmpty)
                              _ModeGrid(mode: mode, lines: modeLines),
                          const Padding(padding: EdgeInsets.fromLTRB(_ModeGrid.around, 18 - _ModeGrid.around, _ModeGrid.around, 0), child: TrafficLegend()),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _ModeGrid extends StatelessWidget {
  const _ModeGrid({required this.mode, required this.lines});

  final TransportMode mode;
  final List<LineTraffic> lines;

  /// Half the room between two badges: it is touched too, each badge being smaller than a finger
  static const around = 5.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 14 - around),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(around, 0, around, 8 - around),
            child: Text(mode.label, style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600)),
          ),
          Wrap(
            children: [
              for (final line in lines)
                Tooltip(
                  message: context.l10n.lineSeverity(
                    line.line.label,
                    trafficLabel(line.severity, works: line.works).toLowerCase(),
                  ),
                  child: InkWell(
                    onTap: () => context.push(Routes.line(line.line.id)),
                    customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    child: Padding(
                      padding: const EdgeInsets.all(around),
                      child: WithSeverity(severity: line.severity, works: line.works, child: LineBadge(line.line, size: 32)),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The disrupted bus lines, too many to read (hundreds some evenings): those around the user, theirs, or all of them
class _BusLines extends ConsumerWidget {
  const _BusLines({required this.lines});

  final List<LineTraffic> lines;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final around = ref.watch(aroundLinesProvider).value;
    final mine = ref.watch(myLinesProvider);
    final filter = busFilterOf(chosen: ref.watch(busFilterProvider), located: around != null, hasLines: mine.isNotEmpty);
    List<LineTraffic> among(Set<String> ids) => [for (final line in lines) if (ids.contains(line.line.id)) line];
    final aroundLines = around == null ? const <LineTraffic>[] : among(around);
    final myLines = among(mine);
    final shown = switch (filter) {
      BusFilter.around => aroundLines,
      BusFilter.mine => myLines,
      BusFilter.all => lines,
    };
    // Material gives a segment one height whatever the text size: with a large one, the names alone
    final largeText = MediaQuery.textScalerOf(context).scale(1) >= 1.3;
    final names = [if (around != null) context.l10n.trafficFilterAround, context.l10n.trafficFilterMine, context.l10n.trafficFilterAll];
    ButtonSegment<BusFilter> segment(BusFilter value, String label, int count) => ButtonSegment(
          value: value,
          // How many under the name: the same two lines in each, never a name cut
          label: largeText
              ? Semantics(label: '$label, ${context.l10n.linesCount(count)}', excludeSemantics: true, child: SegmentLabel(label, among: names))
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SegmentLabel(label, among: names),
                    // The segment's own color (light on the one chosen), smaller
                    Text(
                      context.l10n.linesCount(count),
                      maxLines: 1,
                      style: TextStyle(fontSize: theme.textTheme.bodySmall?.fontSize, fontWeight: FontWeight.w400),
                    ),
                  ],
                ),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(context.l10n.disruptedBusLines(lines.length)),
        // Like the line page's directions: one choice among them
        SegmentedButton<BusFilter>(
          showSelectedIcon: false,
          expandedInsets: EdgeInsets.zero,
          segments: [
            if (around != null) segment(BusFilter.around, context.l10n.trafficFilterAround, aroundLines.length),
            segment(BusFilter.mine, context.l10n.trafficFilterMine, myLines.length),
            segment(BusFilter.all, context.l10n.trafficFilterAll, lines.length),
          ],
          selected: {filter},
          onSelectionChanged: (selection) => ref.read(busFilterProvider.notifier).choose(selection.first),
        ),
        const SizedBox(height: 8),
        AppCard(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: shown.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    switch (filter) {
                      BusFilter.around => context.l10n.trafficAroundNone,
                      _ when mine.isEmpty => context.l10n.trafficMineHint,
                      _ => context.l10n.trafficMineNone,
                    },
                    style: theme.textTheme.bodyMedium?.copyWith(color: context.colors.muted),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (index, line) in shown.indexed) ...[
                      if (index > 0) const Divider(indent: 42),
                      _LineTrafficTile(traffic: line),
                    ],
                  ],
                ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

class _LineTrafficTile extends StatelessWidget {
  const _LineTrafficTile({required this.traffic});

  final LineTraffic traffic;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = trafficColor(context, traffic.severity, works: traffic.works);
    return InkWell(
      onTap: () => context.push(Routes.line(traffic.line.id)),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LineBadge(traffic.line, size: 30),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      // The same mark as on its badge in the grid
                      TrafficMark(severity: traffic.severity, works: traffic.works),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          trafficLabel(traffic.severity, works: traffic.works),
                          style: TextStyle(color: color, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                  for (final title in traffic.titles.take(3))
                    if (titleUnder(traffic.line, title, trafficLabel(traffic.severity, works: traffic.works)) case final title?)
                      Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: theme.colorScheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}

/// Home page entry, one line: how many main lines are disrupted and the worst ones, opens the traffic page
class TrafficSummaryCard extends ConsumerWidget {
  const TrafficSummaryCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final traffic = ref.watch(trafficProvider).value;
    final theme = Theme.of(context);
    final disrupted = (traffic ?? const <LineTraffic>[])
        .where(
          (line) =>
              TrafficScreen._mainModes.contains(line.line.mode) &&
              (line.severity == DisruptionSeverity.disrupted || line.severity == DisruptionSeverity.blocking),
        )
        .toList();
    final worst = disrupted.any((line) => line.severity == DisruptionSeverity.blocking)
        ? DisruptionSeverity.blocking
        : disrupted.isEmpty
        ? null
        : DisruptionSeverity.disrupted;
    final color = severityColor(worst, theme.colorScheme);
    // Large text: the badges go under the text instead of squeezing it
    final below = MediaQuery.textScalerOf(context).scale(1) >= 1.3;
    final badges = [
      for (final line in disrupted.take(3))
        WithSeverity(severity: line.severity, works: line.works, dotSize: 10, child: LineBadge(line.line, size: 22)),
      if (disrupted.length > 3) Text('+${disrupted.length - 3}', style: theme.textTheme.bodySmall),
    ];
    // One line: what the traffic is like, the worst lines, the way to the page
    final title = Text(
      traffic == null
          ? context.l10n.trafficTitle
          : disrupted.isEmpty
          ? context.l10n.trafficMainNormal
          : context.l10n.disruptedLines(disrupted.length),
      maxLines: below ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
    );

    return AppCard(
      onTap: () => context.push(Routes.traffic),
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      child: Semantics(
        button: true,
        label: context.l10n.trafficTitle,
        child: Row(
          children: [
            IconBubble(traffic == null ? Icons.traffic_outlined : severityIcon(worst), color: traffic == null ? null : color, size: 30),
            const SizedBox(width: 10),
            Expanded(
              child: below && badges.isNotEmpty
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        title,
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: badges),
                        ),
                      ],
                    )
                  : title,
            ),
            if (!below)
              for (final badge in badges) Padding(padding: const EdgeInsets.only(left: 6), child: badge),
            Icon(Icons.chevron_right, color: theme.colorScheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}
