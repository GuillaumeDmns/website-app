import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../app/theme.dart';
import '../../core/api/models.dart';
import '../../core/map/map_overlay.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../daily_trips/daily_trip_widgets.dart';
import '../daily_trips/daily_trips.dart';
import '../journey/journey_preferences.dart';
import '../journey/widgets/journey_card.dart';
import 'favorite_star.dart';
import 'favorite_widgets.dart';
import 'favorites_controller.dart';

/// "Mes favoris" (Q4): everything the star saved, by kind (places, stops, lines, trips), each opening what it is, its
/// "⋮" the menu of every favorite ([showFavoriteMenu]: take it out with "Annuler", rename a place, change its address);
/// home and work always listed, to be chosen; a place added from here. The map shows the places and stops.
class FavoritesScreen extends ConsumerWidget {
  const FavoritesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final favorites = ref.watch(favoritesProvider).value ?? const <Favorite>[];
    final trips = ref.watch(dailyTripsProvider).value ?? const <DailyTrip>[];
    Favorite? find(FavoriteKind kind) => favorites.where((favorite) => favorite.kind == kind).firstOrNull;
    final places = favorites.where((favorite) => favorite.kind == FavoriteKind.place).toList();
    final stops = favorites.where((favorite) => favorite.kind == FavoriteKind.stop && favorite.stopAreaId != null).toList();
    final lines = favorites.where((favorite) => favorite.kind == FavoriteKind.line).toList();
    final located = [
      for (final favorite in favorites)
        if (favorite.kind != FavoriteKind.line && favorite.lat != null && favorite.lon != null) favorite,
    ];

    return MapOverlayScope(
      overlay: MapOverlay(
        pins: [
          for (final favorite in located)
            MapPin(
              point: LatLng(favorite.lat!, favorite.lon!),
              color: favorite.kind == FavoriteKind.stop ? theme.colorScheme.onSurface : context.colors.warning,
              icon: _icon(favorite.kind),
              size: 24,
              label: savedPlaceName(favorite),
            ),
        ],
        fit: [for (final favorite in located) LatLng(favorite.lat!, favorite.lon!)],
      ),
      child: ListView(
        controller: PanelScrollScope.of(context),
        padding: const EdgeInsets.fromLTRB(4, 8, 16, 32),
        children: [
          Row(
            children: [
              IconButton(tooltip: context.l10n.back, icon: const Icon(Icons.arrow_back), onPressed: () => context.pop()),
              Expanded(
                child: Text(context.l10n.favoritesTitle, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
              ),
            ],
          ),
          if (stops.isEmpty && lines.isEmpty && trips.isEmpty && places.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 0, 4),
              child: Text(context.l10n.favoritesEmpty, style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted)),
            ),
          _Section(
            title: context.l10n.favoritesPlaces,
            children: [
              for (final kind in [FavoriteKind.home, FavoriteKind.work])
                if (find(kind) case final favorite?)
                  _PlaceRow(favorite: favorite)
                else
                  _Row(
                    leading: IconBubble(_icon(kind), color: kind == FavoriteKind.home ? theme.colorScheme.primary : theme.colorScheme.secondary, size: 32),
                    title: kind == FavoriteKind.home ? context.l10n.home : context.l10n.work,
                    subtitle: context.l10n.favoriteSetPlace,
                    onTap: () => chooseFavoritePlace(context, ref, kind),
                  ),
              for (final place in places) _PlaceRow(favorite: place),
              _Row(
                leading: IconBubble(Icons.add, size: 32),
                title: context.l10n.favoritesAddPlace,
                onTap: () => chooseFavoritePlace(context, ref, FavoriteKind.place),
              ),
            ],
          ),
          if (stops.isNotEmpty)
            _Section(
              title: context.l10n.favoritesStops,
              children: [
                for (final favorite in stops)
                  _Row(
                    leading: IconBubble(Icons.signpost_outlined, size: 32),
                    title: favorite.stop?.name ?? favorite.label ?? '',
                    subtitle: favorite.stop == null ? context.l10n.favoriteGone : null,
                    below: favorite.stop == null || favorite.stop!.lines.isEmpty
                        ? null
                        : Wrap(
                            spacing: 4,
                            runSpacing: 4,
                            children: [for (final line in favorite.stop!.lines.take(8)) LineBadge(line, size: 20)],
                          ),
                    onTap: favorite.stop == null ? null : () => context.push(Routes.stop(favorite.stopAreaId!)),
                    target: favorite.stop == null ? GoneTarget(favorite) : StopTarget(favorite.stop!),
                  ),
              ],
            ),
          if (lines.isNotEmpty)
            _Section(
              title: context.l10n.favoritesLines,
              children: [
                for (final favorite in lines)
                  if (favorite.line case final line?)
                    _Row(
                      leading: SizedBox(width: 32, child: Center(child: LineBadge(line, size: 28))),
                      title: line.label,
                      onTap: () => context.push(Routes.line(line.id)),
                      target: LineTarget(line),
                    )
                  else
                    _Row(
                      leading: IconBubble(Icons.timeline, size: 32),
                      title: context.l10n.favoriteGoneLine,
                      subtitle: context.l10n.favoriteGone,
                      target: GoneTarget(favorite),
                    ),
              ],
            ),
          if (trips.isNotEmpty)
            _Section(
              title: context.l10n.favoritesTrips,
              children: [
                for (final trip in trips)
                  _Row(
                    leading: IconBubble(Icons.route, color: theme.colorScheme.primary, size: 32),
                    title: context.l10n.dailyTripName(tripPlaceName(trip.start, favorites), tripPlaceName(trip.end, favorites)),
                    below: SectionsStrip(journey: trip.journey),
                    // Its search: the options of now, the saved one among them
                    onTap: () => context.push(Routes.journey(ref.read(journeyPreferencesProvider).apply(trip.request))),
                    target: TripTarget(trip.journey, trip.request),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  static IconData _icon(FavoriteKind kind) => switch (kind) {
        FavoriteKind.home => Icons.home_rounded,
        FavoriteKind.work => Icons.work_rounded,
        FavoriteKind.stop => Icons.signpost_outlined,
        _ => Icons.star_rounded,
      };
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionTitle(title),
            AppCard(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                children: [
                  for (final (index, child) in children.indexed) ...[
                    if (index > 0) const Divider(indent: 60, height: 1),
                    child,
                  ],
                ],
              ),
            ),
          ],
        ),
      );
}

/// Home, work or a place: tap to go there, "⋮" its menu
class _PlaceRow extends ConsumerWidget {
  const _PlaceRow({required this.favorite});

  final Favorite favorite;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return _Row(
      leading: IconBubble(
        FavoritesScreen._icon(favorite.kind),
        color: switch (favorite.kind) {
          FavoriteKind.home => scheme.primary,
          FavoriteKind.work => scheme.secondary,
          _ => context.colors.warning,
        },
        size: 32,
      ),
      title: savedPlaceName(favorite),
      // Home and work are named after their address
      subtitle: favorite.kind == FavoriteKind.place ? null : favorite.label,
      onTap: () => goToPlace(context, ref, favorite),
      target: SavedPlaceTarget(favorite),
    );
  }
}

/// A row of a section: what it is, a tap opening it (its menu when there is nothing left to open), its "⋮" the menu of
/// every favorite
class _Row extends ConsumerWidget {
  const _Row({required this.leading, required this.title, this.subtitle, this.below, this.onTap, this.target});

  final Widget leading;
  final String title;
  final String? subtitle;
  final Widget? below;
  final VoidCallback? onTap;
  final FavoriteTarget? target;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final target = this.target;
    final menu = target == null ? null : () => showFavoriteMenu(context, ref, target);
    return InkWell(
      onTap: onTap ?? menu,
      onLongPress: menu,
      child: Padding(
        padding: EdgeInsets.fromLTRB(14, 8, target == null ? 14 : 0, 8),
        child: Row(
          children: [
            leading,
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w500)),
                  if (subtitle case final subtitle?)
                    Text(subtitle, maxLines: target is GoneTarget ? 3 : 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted)),
                  if (below case final below?) Padding(padding: const EdgeInsets.only(top: 4), child: below),
                ],
              ),
            ),
            if (target != null)
              IconButton(
                tooltip: context.l10n.favoriteOptions(title),
                icon: Icon(Icons.more_vert, color: context.colors.muted),
                onPressed: menu,
              ),
          ],
        ),
      ),
    );
  }
}
