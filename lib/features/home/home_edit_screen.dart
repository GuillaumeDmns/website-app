import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../app/theme.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../favorites/favorites_controller.dart';
import '../journey/journey_request.dart';
import 'home_block_widgets.dart';
import 'home_blocks.dart';

/// "Modifier l'accueil": the home page's blocks in their order, moved by their handle, taken off by "−" (a stop stays
/// starred), a stop's lines and directions chosen; then the blocks to add. A page of the panel: what it changes is
/// seen on the home page under it once back.
class HomeEditScreen extends ConsumerWidget {
  const HomeEditScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final blocks = ref.watch(homeBlocksProvider);
    final layout = ref.read(homeLayoutProvider.notifier);
    final addable = [
      for (final block in const [AroundBlock(), TripsBlock(), TrafficBlock()])
        if (!blocks.any((shown) => shown.id == block.id)) block,
    ];

    return CustomScrollView(
      controller: PanelScrollScope.of(context),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(4, 8, 16, 0),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                IconButton(tooltip: context.l10n.back, icon: const Icon(Icons.arrow_back), onPressed: () => context.pop()),
                Expanded(
                  child: Text(context.l10n.homeEdit, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
                ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
          sliver: SliverToBoxAdapter(child: SectionTitle(context.l10n.homeBlocksShown)),
        ),
        if (blocks.isEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 16, 0),
            sliver: SliverToBoxAdapter(
              child: Text(context.l10n.homeBlocksNone, style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted)),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
          sliver: SliverReorderableList(
            itemCount: blocks.length,
            onReorderItem: layout.move,
            itemBuilder: (context, index) {
              final block = blocks[index];
              return _BlockRow(key: ValueKey(block.id), index: index, block: block, count: blocks.length);
            },
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SectionTitle(context.l10n.homeBlocksAdd),
                AppCard(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    children: [
                      for (final block in addable)
                        ListTile(
                          leading: Icon(blockIcon(block)),
                          title: Text(blockTitle(context, block)),
                          subtitle: Text(blockHint(context, block)),
                          trailing: Icon(Icons.add_circle_outline, color: theme.colorScheme.primary),
                          onTap: () => layout.add(block),
                        ),
                      ListTile(
                        leading: const Icon(Icons.signpost_outlined),
                        title: Text(context.l10n.blockStop),
                        subtitle: Text(context.l10n.blockStopHint),
                        trailing: Icon(Icons.add_circle_outline, color: theme.colorScheme.primary),
                        onTap: () => _addStop(context, ref),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// A stop's block: one of the starred stops, or one searched (starred then: a stop's block is a favorite's)
  Future<void> _addStop(BuildContext context, WidgetRef ref) async {
    final layout = ref.read(homeLayoutProvider.notifier);
    final favorites = ref.read(favoritesProvider.notifier);
    final messenger = ScaffoldMessenger.of(context);
    final router = GoRouter.of(context);
    final api = ref.read(mobilityApiProvider);
    final starred = [
      for (final favorite in ref.read(favoritesProvider).value ?? const <Favorite>[])
        if (favorite.kind == FavoriteKind.stop && favorite.stopAreaId != null) favorite,
    ];
    const search = '';
    final chosen = await showModalBottomSheet<String>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(title: Text(context.l10n.blockChooseStop, style: Theme.of(context).textTheme.titleSmall)),
              for (final favorite in starred)
                ListTile(
                  leading: Icon(Icons.star, color: context.colors.warning),
                  title: Text(favorite.stop?.name ?? favorite.label ?? ''),
                  onTap: () => Navigator.pop(context, favorite.stopAreaId),
                ),
              ListTile(
                leading: const Icon(Icons.search),
                title: Text(context.l10n.blockSearchStop),
                onTap: () => Navigator.pop(context, search),
              ),
            ],
          ),
        ),
      ),
    );
    if (chosen == null) {
      return;
    }
    var stopId = chosen;
    if (chosen == search) {
      final place = await router.push<JourneyPlace>(Routes.pickPlace(currentL10n.blockStop, allowCurrentLocation: false));
      if (place == null) {
        return;
      }
      if (place.stopAreaId == null) {
        messenger.showSnackBar(SnackBar(content: Text(currentL10n.blockNotAStop)));
        return;
      }
      stopId = place.stopAreaId!;
      if (favorites.stopFavorite(stopId) == null) {
        try {
          final detail = await api.stopArea(stopId);
          await favorites.toggleStop(
            StopAreaSummary(id: detail.id, name: detail.name, lat: detail.lat, lon: detail.lon, lines: detail.lines),
          );
          messenger.showSnackBar(SnackBar(content: Text(currentL10n.favoriteAddedNamed(detail.name))));
        } catch (e) {
          messenger.showSnackBar(SnackBar(content: Text(currentL10n.favoriteNotSaved('$e'))));
          return;
        }
        // Starred: its block comes by itself at the bottom (taken off before: back), never twice
        await layout.starred(StopBlock(stopId: stopId).hideKey);
        return;
      }
    }
    await layout.add(StopBlock(stopId: stopId));
  }
}

IconData blockIcon(HomeBlock block) => switch (block) {
      AroundBlock() => Icons.near_me_outlined,
      TripsBlock() => Icons.route,
      TrafficBlock() => Icons.traffic_outlined,
      StopBlock() => Icons.signpost_outlined,
    };

String blockTitle(BuildContext context, HomeBlock block) => switch (block) {
      AroundBlock() => context.l10n.homeNearby,
      TripsBlock() => context.l10n.dailyTripsTitle,
      TrafficBlock() => context.l10n.blockTraffic,
      StopBlock() => context.l10n.blockStop,
    };

String blockHint(BuildContext context, HomeBlock block) => switch (block) {
      AroundBlock() => context.l10n.blockAroundHint,
      TripsBlock() => context.l10n.blockTripsHint,
      TrafficBlock() => context.l10n.blockTrafficHint,
      StopBlock() => context.l10n.blockStopHint,
    };

/// A block in the list: its handle (a long press anywhere moves it too), what it is, its own settings, "−"
class _BlockRow extends ConsumerWidget {
  const _BlockRow({super.key, required this.index, required this.block, required this.count});

  final int index;
  final HomeBlock block;
  final int count;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final block = this.block;
    final favorite = block is StopBlock ? ref.read(favoritesProvider.notifier).stopFavorite(block.stopId) : null;
    ref.watch(favoritesProvider);
    final title = block is StopBlock ? (favorite?.stop?.name ?? favorite?.label ?? '') : blockTitle(context, block);
    final lines = block is StopBlock && block.lineIds != null
        ? [for (final line in favorite?.stop?.lines ?? const <LineSummary>[]) if (block.lineIds!.contains(line.id)) line]
        : const <LineSummary>[];

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: context.colors.card,
        borderRadius: BorderRadius.circular(AppTheme.radius),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
          child: Row(
            children: [
              ReorderableDragStartListener(
                index: index,
                child: Tooltip(
                  message: context.l10n.blockMove,
                  child: const Padding(padding: EdgeInsets.all(12), child: Icon(Icons.drag_handle)),
                ),
              ),
              Icon(blockIcon(block), size: 20, color: context.colors.muted),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w500)),
                    if (block is StopBlock)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (lines.isEmpty)
                              Text(context.l10n.blockAllLines, style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted))
                            else
                              for (final line in lines) LineBadge(line, size: 18),
                            if (block.destinations case final destinations?)
                              Text(context.l10n.towards(destinations.join(', ')), style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted)),
                          ],
                        ),
                      )
                    else
                      Text(blockHint(context, block), maxLines: 2, style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted)),
                  ],
                ),
              ),
              if (block is StopBlock)
                IconButton(
                  tooltip: context.l10n.blockStopLines,
                  icon: const Icon(Icons.tune),
                  onPressed: () => chooseStopBlockLines(context, ref, block),
                ),
              IconButton(
                tooltip: context.l10n.blockRemoveNamed(title),
                icon: Icon(Icons.remove_circle_outline, color: theme.colorScheme.error),
                onPressed: () => removeHomeBlock(context, ref, block, title),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
