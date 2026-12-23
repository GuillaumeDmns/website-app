import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/routes.dart';
import '../../core/api/api_exception.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/widgets/async_view.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/skeleton.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../favorites/favorite_star.dart';
import '../favorites/favorite_widgets.dart';
import '../favorites/favorites_controller.dart';
import '../service_hours/service_hours.dart';
import '../stops/stop_screen.dart';
import '../stops/widgets/stop_departures_card.dart';
import '../traffic/traffic_screen.dart';
import 'home_blocks.dart';

/// [blocks] as the page lays them out: a stop's block with the stop blocks right after it, under one title; each
/// other block alone
List<List<HomeBlock>> groupBlocks(List<HomeBlock> blocks) {
  final groups = <List<HomeBlock>>[];
  for (final block in blocks) {
    if (block is StopBlock && groups.isNotEmpty && groups.last.first is StopBlock) {
      groups.last.add(block);
    } else {
      groups.add([block]);
    }
  }
  return groups;
}

/// [departures] with only what [block] shows (all of it without a choice)
StopDepartures blockDepartures(StopDepartures departures, StopBlock block) => block.lineIds == null && block.destinations == null
    ? departures
    : departures.copyWith(lines: [
        for (final line in departures.lines)
          if (block.shows(line.line.id, line.destination)) line,
      ]);

/// Stop blocks one after the other, under "Mes arrêts" with how fresh they are (the oldest of them, as every block
/// of real time, audit F1 and H4); each the stop's next departures of the lines and directions chosen. A long press:
/// the menu of every favorite, with the block's own lines.
class StopBlocksView extends ConsumerWidget {
  const StopBlocksView({super.key, required this.blocks});

  final List<StopBlock> blocks;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final favorites = ref.read(favoritesProvider.notifier);
    ref.watch(favoritesProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(
          context.l10n.myStops,
          trailing: UpdatedAgo<StopDepartures>.all(
            values: [for (final block in blocks) ref.watch(stopDeparturesProvider(block.stopId))],
          ),
        ),
        for (final block in blocks)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: switch (ref.watch(stopDeparturesProvider(block.stopId))) {
              AsyncValue(:final value?) => StopDeparturesCard(
                  key: ValueKey(block.id),
                  departures: blockDepartures(value, block),
                  now: now,
                  maxRows: 4,
                  hours: ref.watch(stopServiceHoursProvider(block.stopId)).value,
                  onLongPress: () => showStopBlockMenu(context, ref, block, value.stop),
                ),
              // Not "Introuvable" on a card that leads nowhere: the stop is no longer in IDFM's data, it can be taken out
              AsyncValue(error: ApiException(isNotFound: true)) when favorites.stopFavorite(block.stopId) != null =>
                _GoneStopCard(block: block, favorite: favorites.stopFavorite(block.stopId)!),
              AsyncValue(:final error?) => Card(
                  child: ListTile(
                    title: Text(favorites.stopFavorite(block.stopId)?.label ?? ''),
                    subtitle: Text(error.toString()),
                    onTap: () => context.push(Routes.stop(block.stopId)),
                  ),
                ),
              _ => Card(
                  child: ListTile(
                    title: Text(favorites.stopFavorite(block.stopId)?.label ?? ''),
                    trailing: const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  ),
                ),
            },
          ),
      ],
    );
  }
}

class _GoneStopCard extends ConsumerWidget {
  const _GoneStopCard({required this.block, required this.favorite});

  final StopBlock block;
  final Favorite favorite;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final target = GoneTarget(favorite);
    final name = favoriteName(ref, target);
    void menu() => showFavoriteMenu(context, ref, target, more: [
          (icon: Icons.remove_circle_outline, label: currentL10n.blockRemove, onTap: () => removeHomeBlock(context, ref, block, name)),
        ]);
    return Card(
      child: ListTile(title: Text(name), subtitle: Text(context.l10n.favoriteGone), onTap: menu, onLongPress: menu),
    );
  }
}

/// The menu of a stop's block: the favorite's (take the stop out), then its lines and directions, and taking the
/// block off the page (the stop staying starred)
Future<void> showStopBlockMenu(BuildContext context, WidgetRef ref, StopBlock block, StopAreaSummary stop) =>
    showFavoriteMenu(context, ref, StopTarget(stop), more: [
      (icon: Icons.tune, label: currentL10n.blockStopLines, onTap: () => chooseStopBlockLines(context, ref, block)),
      (icon: Icons.remove_circle_outline, label: currentL10n.blockRemove, onTap: () => removeHomeBlock(context, ref, block, stop.name)),
    ]);

/// Takes [block] (named [title]) off the home page, "Annuler" putting the page back as it was
Future<void> removeHomeBlock(BuildContext context, WidgetRef ref, HomeBlock block, String title) async {
  final messenger = ScaffoldMessenger.of(context);
  final layout = ref.read(homeLayoutProvider.notifier);
  final before = layout.current;
  await layout.remove(block);
  showUndoSnackBar(messenger, currentL10n.blockRemoved(title), () => layout.restore(before));
}

/// The traffic block, under its own title "Trafic" (audit H5): the user's lines first, each with its state, then the
/// network ("N lignes perturbées", the traffic page): never the network's count under "Mes lignes", as if it were theirs
class TrafficBlockView extends StatelessWidget {
  const TrafficBlockView({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(context.l10n.blockTraffic),
        const FavoriteLinesSection(title: false),
        const SizedBox(height: 8),
        const TrafficSummaryCard(),
      ],
    );
  }
}

/// The lines and directions a stop's block shows, in a sheet (an action, Q1): its lines as badges, all of them at
/// first; one line chosen, its destinations from here
Future<void> chooseStopBlockLines(BuildContext context, WidgetRef ref, StopBlock block) async {
  final layout = ref.read(homeLayoutProvider.notifier);
  final chosen = await showModalBottomSheet<StopBlock>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => _StopBlockLines(block: block),
  );
  if (chosen != null) {
    await layout.replace(chosen);
  }
}

class _StopBlockLines extends ConsumerStatefulWidget {
  const _StopBlockLines({required this.block});

  final StopBlock block;

  @override
  ConsumerState<_StopBlockLines> createState() => _StopBlockLinesState();
}

class _StopBlockLinesState extends ConsumerState<_StopBlockLines> {
  late Set<String>? _lines = widget.block.lineIds;
  late Set<String>? _destinations = widget.block.destinations;

  void _toggleLine(String id) => setState(() {
        final kept = {...?_lines};
        if (!kept.remove(id)) {
          kept.add(id);
        }
        _lines = kept.isEmpty ? null : kept;
        // Directions are those of one line
        _destinations = null;
      });

  void _toggleDestination(String destination) => setState(() {
        final kept = {...?_destinations};
        if (!kept.remove(destination)) {
          kept.add(destination);
        }
        _destinations = kept.isEmpty ? null : kept;
      });

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(stopDeparturesProvider(widget.block.stopId));
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: AsyncView<StopDepartures>(
          value: value,
          onRetry: () => ref.invalidate(stopDeparturesProvider(widget.block.stopId)),
          data: (departures) {
            final lines = <String, LineSummary>{for (final line in departures.lines) line.line.id: line.line};
            final single = _lines?.length == 1 ? _lines!.single : null;
            final destinations = {
              for (final line in departures.lines)
                if (line.line.id == single) line.destination,
              ...?_destinations,
            }.toList()
              ..sort();
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Scrolled when it doesn't fit (a big stop, landscape, large text): its button always within reach
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(departures.stop.name, style: theme.textTheme.titleMedium),
                        SectionTitle(context.l10n.blockLinesTitle, padding: const EdgeInsets.fromLTRB(0, 12, 0, 8)),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilterChip(
                              label: Text(context.l10n.blockAllLines),
                              selected: _lines == null,
                              onSelected: (_) => setState(() {
                                _lines = null;
                                _destinations = null;
                              }),
                            ),
                            for (final line in lines.values)
                              FilterChip(
                                tooltip: line.label,
                                label: LineBadge(line, size: 24),
                                selected: _lines?.contains(line.id) ?? false,
                                onSelected: (_) => _toggleLine(line.id),
                              ),
                          ],
                        ),
                        if (single != null && destinations.isNotEmpty) ...[
                          SectionTitle(context.l10n.blockDirectionsTitle, padding: const EdgeInsets.fromLTRB(0, 16, 0, 8)),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilterChip(
                                label: Text(context.l10n.blockAllDirections),
                                selected: _destinations == null,
                                onSelected: (_) => setState(() => _destinations = null),
                              ),
                              for (final destination in destinations)
                                FilterChip(
                                  label: Text(context.l10n.towards(destination)),
                                  selected: _destinations?.contains(destination) ?? false,
                                  onSelected: (_) => _toggleDestination(destination),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => Navigator.pop(context, widget.block.filtered(lineIds: _lines, destinations: _destinations)),
                  child: Text(context.l10n.apply),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
