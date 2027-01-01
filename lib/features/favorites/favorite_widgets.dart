import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/routes.dart';
import '../../core/api/models.dart';
import '../../core/utils/disruption_title.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../daily_trips/daily_trip_widgets.dart';
import '../journey/journey_request.dart';
import '../traffic/traffic_providers.dart';
import 'favorite_star.dart';
import 'favorites_controller.dart';
import '../../app/theme.dart';
import '../traffic/disruption_widgets.dart';

/// Runs a favorite change and shows the result in a snackbar. The messenger is resolved before running the action:
/// the widget that started it may be gone when it ends.
Future<void> runFavoriteAction(BuildContext context, Future<void> Function() action, {String? success}) =>
    _runFavoriteAction(ScaffoldMessenger.of(context), action, success: success);

Future<void> _runFavoriteAction(ScaffoldMessengerState messenger, Future<void> Function() action, {String? success}) async {
  try {
    await action();
    if (success != null) {
      messenger.showSnackBar(SnackBar(content: Text(success)));
    }
  } catch (e, stackTrace) {
    debugPrint('Favorite action failed: $e\n$stackTrace');
    messenger.showSnackBar(SnackBar(content: Text(currentL10n.favoriteNotSaved('$e'))));
  }
}

/// Lets the user choose an address or a stop to save as [kind] (no "Ma position": it moves).
///
/// Everything needed after the choice is resolved before opening the search: the shortcut that called this can be
/// rebuilt or disposed while the search is shown, and saving does not depend on it.
Future<void> chooseFavoritePlace(BuildContext context, WidgetRef ref, FavoriteKind kind) async {
  final title = switch (kind) {
    FavoriteKind.home => context.l10n.home,
    FavoriteKind.work => context.l10n.work,
    _ => context.l10n.favoritePlace,
  };
  final favorites = ref.read(favoritesProvider.notifier);
  final messenger = ScaffoldMessenger.of(context);
  final router = GoRouter.of(context);

  final place = await router.push<JourneyPlace>(Routes.pickPlace(title, allowCurrentLocation: false));
  if (place == null) {
    return;
  }
  await _runFavoriteAction(messenger, () => favorites.savePlace(kind, place), success: currentL10n.favoriteSaved(title));
}

/// Home, work and saved places as pills, scrolled sideways, then "Favoris" (every favorite): tap to go there, long
/// press (or right click) for the menu of every favorite ([showFavoriteMenu]). When to leave for home or work is told by the commute card above them (see `HomeScreen`).
class FavoriteShortcuts extends ConsumerWidget {
  const FavoriteShortcuts({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final favorites = ref.watch(favoritesProvider).value ?? const <Favorite>[];
    Favorite? find(FavoriteKind kind) => favorites.where((favorite) => favorite.kind == kind).firstOrNull;
    final places = favorites.where((favorite) => favorite.kind == FavoriteKind.place);

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: Row(
        children: [
          _PlaceShortcut(kind: FavoriteKind.home, icon: Icons.home_rounded, title: context.l10n.home, favorite: find(FavoriteKind.home)),
          const SizedBox(width: 8),
          _PlaceShortcut(kind: FavoriteKind.work, icon: Icons.work_rounded, title: context.l10n.work, favorite: find(FavoriteKind.work)),
          // Where a phone goes along with its user
          if (kIsWeb || defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS) ...[
            const SizedBox(width: 8),
            _ShortcutPill(
              icon: Icons.train_rounded,
              title: context.l10n.onBoardTitle,
              color: Theme.of(context).colorScheme.onSurface,
              tooltip: context.l10n.onBoardPillHint,
              onTap: () => context.push(Routes.onBoard),
            ),
          ],
          for (final place in places) ...[
            const SizedBox(width: 8),
            _PlaceShortcut(kind: FavoriteKind.place, icon: Icons.star_rounded, title: place.label ?? '', favorite: place),
          ],
          const SizedBox(width: 8),
          // Everything saved, and the way to add a place (Q4: the star saves, "Mes favoris" lists)
          _ShortcutPill(
            icon: Icons.star_rounded,
            title: context.l10n.favoritesShort,
            color: context.colors.warning,
            tooltip: context.l10n.favoritesTitle,
            onTap: () => context.push(Routes.favorites),
          ),
        ],
      ),
    );
  }
}

/// A pill of the shortcuts: the place's icon in a tinted bubble, its name
class _ShortcutPill extends StatelessWidget {
  const _ShortcutPill({required this.icon, required this.title, required this.color, required this.onTap, this.onLongPress, this.tooltip, this.muted = false});

  final IconData icon;
  final String title;
  final Color color;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final String? tooltip;

  /// Not set yet
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pill = Material(
      color: context.colors.card,
      shape: StadiumBorder(side: BorderSide(color: context.colors.controlOutline)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTap: onLongPress,
        child: SizedBox(
          height: MediaQuery.textScalerOf(context).scale(14) + 26,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 14, 0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconBubble(icon, color: color, size: 28),
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: muted ? context.colors.muted : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    // Touched on a 48 dp band, the pill keeping its size
    final target = TapTarget(onTap: onTap, onLongPress: onLongPress, child: pill);
    return tooltip == null ? target : Tooltip(message: tooltip, child: target);
  }
}

class _PlaceShortcut extends ConsumerWidget {
  const _PlaceShortcut({required this.kind, required this.icon, required this.title, required this.favorite});

  final FavoriteKind kind;
  final IconData icon;
  final String title;
  final Favorite? favorite;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final color = switch (kind) {
      FavoriteKind.home => Theme.of(context).colorScheme.primary,
      FavoriteKind.work => Theme.of(context).colorScheme.secondary,
      _ => context.colors.warning,
    };
    if (favorite == null) {
      return _ShortcutPill(
        icon: icon,
        title: title,
        color: color,
        muted: true,
        tooltip: context.l10n.addPlace(title),
        onTap: () => chooseFavoritePlace(context, ref, kind),
      );
    }
    return Semantics(
      onLongPressHint: context.l10n.edit,
      child: _ShortcutPill(
        icon: icon,
        title: title,
        color: color,
        tooltip: favorite!.label,
        onTap: () => goToPlace(context, ref, favorite!),
        onLongPress: () => showFavoriteMenu(context, ref, SavedPlaceTarget(favorite!)),
      ),
    );
  }
}

/// Favorite lines, one row each with its traffic: normal in green, disrupted in orange (or red when interrupted)
/// with the first disruption's title
class FavoriteLinesSection extends ConsumerWidget {
  const FavoriteLinesSection({super.key, this.title = true});

  /// "Mes lignes" over them; none in the traffic block, under its own title
  final bool title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lines = (ref.watch(favoritesProvider).value ?? const <Favorite>[])
        .where((favorite) => favorite.kind == FavoriteKind.line && favorite.line != null)
        .map((favorite) => favorite.line!)
        .toList();
    if (lines.isEmpty) {
      return const SizedBox.shrink();
    }
    final traffic = ref.watch(trafficProvider);
    final byLine = {for (final line in traffic.value ?? const <LineTraffic>[]) line.line.id: line};
    final theme = Theme.of(context);
    final colors = context.colors;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title) SectionTitle(context.l10n.myLines),
        AppCard(
          padding: const EdgeInsets.fromLTRB(16, 2, 8, 2),
          child: Column(
            children: [
              for (final (index, line) in lines.indexed) ...[
                if (index > 0) const Divider(indent: 40),
                InkWell(
                  onTap: () => context.push(Routes.line(line.id)),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: minTapTarget),
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    child: Row(
                      children: [
                        SizedBox(width: 40, child: Align(alignment: Alignment.centerLeft, child: LineBadge(line, size: 28))),
                        Expanded(
                          child: switch (byLine[line.id]) {
                            // Not known yet: nothing rather than a wrong "normal"
                            _ when !traffic.hasValue => Text(line.label, style: theme.textTheme.bodyMedium),
                            LineTraffic(severity: final severity?, :final works, :final titles) when severity != DisruptionSeverity.info =>
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _TrafficState(
                                    icon: works ? worksIcon : severityIcon(severity),
                                    text: trafficLabel(severity, works: works),
                                    color: trafficColor(context, severity, works: works),
                                  ),
                                  if (titles.isNotEmpty)
                                    if (titleUnder(line, titles.first, trafficLabel(severity, works: works)) case final title?)
                                      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                                ],
                              ),
                            _ => _TrafficState(icon: Icons.check_circle, text: severityLabel(null), color: colors.live),
                          },
                        ),
                        Icon(Icons.chevron_right, color: colors.muted),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _TrafficState extends StatelessWidget {
  const _TrafficState({required this.icon, required this.text, required this.color});

  final IconData icon;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 5),
          Flexible(
            child: Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontSize: 14, color: color)),
          ),
        ],
      );
}
