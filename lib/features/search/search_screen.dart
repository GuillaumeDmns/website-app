import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/utils/geo.dart';
import '../../core/utils/mode_kind.dart';
import '../../core/utils/time_format.dart';
import '../../core/widgets/async_view.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/page_back_button.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../favorites/favorites_controller.dart';
import '../journey/journey_preferences.dart';
import '../journey/journey_request.dart';
import '../map_place/map_place_sheet.dart';
import 'recent_searches.dart';
import '../../app/theme.dart';

/// Results of a query (keyed by the query, so that stacked search pages don't share them)
final _searchResultsProvider = FutureProvider.autoDispose.family<SearchResult, String>((ref, query) {
  // Read once: the results don't change while the map moves
  final origin = ref.read(nearbyOriginProvider).position;
  return ref.mobilityApi.search(query, lat: origin.latitude, lon: origin.longitude);
});

/// Unified search. With [pickTitle] it chooses a journey start or end and pops a [JourneyPlace].
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key, this.pickTitle, this.allowCurrentLocation = true, this.initialQuery});

  /// Searched at once (a text handed over by another app)
  final String? initialQuery;

  final String? pickTitle;

  /// Offer "Ma position" when picking (not for saving a favorite: it moves)
  final bool allowCurrentLocation;

  bool get isPicking => pickTitle != null;

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  late final _controller = TextEditingController(text: widget.initialQuery?.trim());
  Timer? _debounce;
  late String _query = widget.initialQuery?.trim() ?? '';

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) {
        setState(() => _query = value.trim());
      }
    });
    setState(() {});
  }

  /// Enter: searched at once, and on a computer its first result opened, whole typing done without the mouse. On a phone
  /// the key only puts the keyboard away, over the results.
  Future<void> _onSubmitted(String value) async {
    final query = value.trim();
    _debounce?.cancel();
    setState(() => _query = query);
    if (query.length < 2 || defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS) {
      return;
    }
    // Listened to: the page only watches it from its next frame, and a search nobody waits for is given up
    final search = ref.listenManual(_searchResultsProvider(query).future, (_, _) {});
    final SearchResult result;
    try {
      result = await search.read();
    } catch (_) {
      return; // Said by the page
    } finally {
      search.close();
    }
    // Typed further, or gone elsewhere, while it was searched
    if (!mounted || _controller.text.trim() != query || !(ModalRoute.isCurrentOf(context) ?? true)) {
      return;
    }
    if (!widget.isPicking && result.lines.isNotEmpty) {
      _openLine(result.lines.first);
    } else if (closestFirst(result.places, ref.read(userLocationProvider).value).firstOrNull case final place?) {
      _openPlace(place);
    }
  }

  /// What happens when a place is chosen, from the results, the favorites or the recent searches
  void _openPlace(PlaceResult place) {
    ref.read(recentSearchesProvider.notifier).add(RecentSearch.place(place));
    if (!widget.isPicking && place.type != PlaceType.stopArea) {
      // An address or a shop: its page, the same as a point of the map's (go there, leave from there, around, save)
      openPlace(context, place);
      return;
    }
    _openJourneyPlace(JourneyPlace.fromPlace(place), stopAreaId: place.type == PlaceType.stopArea ? place.id : null);
  }

  void _openJourneyPlace(JourneyPlace place, {String? stopAreaId}) {
    if (widget.isPicking) {
      context.pop(place);
    } else if (stopAreaId != null) {
      context.push(Routes.stop(stopAreaId));
    } else {
      // A saved place: go there, like its pill on the home page
      context.push(Routes.journey(
          ref.read(journeyPreferencesProvider).apply(JourneyRequest(from: const JourneyPlace.currentLocation(), to: place))));
    }
  }

  void _openLine(LineSummary line) {
    ref.read(recentSearchesProvider.notifier).add(RecentSearch.line(line));
    context.push(Routes.line(line.id));
  }

  @override
  Widget build(BuildContext context) {
    final searching = _query.length >= 2;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 16, 8),
          child: Row(
            children: [
              const PageBackButton(),
              Expanded(
                child: TextField(
                  controller: _controller,
                  autofocus: true,
                  onChanged: _onChanged,
                  onSubmitted: _onSubmitted,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: widget.isPicking ? context.l10n.searchPickHint(widget.pickTitle!) : context.l10n.searchHint,
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _controller.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: context.l10n.clear,
                            icon: const Icon(Icons.close),
                            onPressed: () {
                              _controller.clear();
                              _debounce?.cancel();
                              setState(() => _query = '');
                            },
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: searching
              ? AsyncView(
                  value: ref.watch(_searchResultsProvider(_query)),
                  onRetry: () => ref.invalidate(_searchResultsProvider(_query)),
                  data: (result) => result.lines.isEmpty && result.places.isEmpty
                      ? _NoResults(isPicking: widget.isPicking)
                      : _Results(result: result, isPicking: widget.isPicking, onPlace: _openPlace, onLine: _openLine),
                )
              : _Suggestions(
                  isPicking: widget.isPicking,
                  allowCurrentLocation: widget.allowCurrentLocation,
                  onCurrentLocation: () => context.pop(const JourneyPlace.currentLocation()),
                  onFavorite: (favorite) => _openJourneyPlace(favoritePlace(favorite)),
                  onStop: (favorite) => _openJourneyPlace(
                    JourneyPlace.stopArea(
                      name: favorite.stop?.name ?? favorite.label ?? '',
                      id: favorite.stopAreaId!,
                      lat: favorite.stop?.lat,
                      lon: favorite.stop?.lon,
                    ),
                    stopAreaId: favorite.stopAreaId,
                  ),
                  onPlace: _openPlace,
                  onLine: _openLine,
                ),
        ),
      ],
    );
  }
}

/// Before typing: "Ma position" (picking), saved places, recent searches
/// Nothing found: what can be searched, and the way to a point no name leads to (the map's long press, not when
/// choosing a journey's end: the map gives none there)
class _NoResults extends StatelessWidget {
  const _NoResults({required this.isPicking});

  final bool isPicking;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(color: context.colors.muted);
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(context.l10n.noResults, textAlign: TextAlign.center, style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          Text(context.l10n.noResultsHint, textAlign: TextAlign.center, style: muted),
          if (!isPicking) ...[
            const SizedBox(height: 6),
            Text(context.l10n.noResultsMapHint, textAlign: TextAlign.center, style: muted),
          ],
        ],
      ),
    );
  }
}

class _Suggestions extends ConsumerWidget {
  const _Suggestions({
    required this.isPicking,
    required this.allowCurrentLocation,
    required this.onCurrentLocation,
    required this.onFavorite,
    required this.onStop,
    required this.onPlace,
    required this.onLine,
  });

  /// A starred stop: its page, or the journey's start or end when picking
  final ValueChanged<Favorite> onStop;

  final bool isPicking;
  final bool allowCurrentLocation;
  final VoidCallback onCurrentLocation;
  final ValueChanged<Favorite> onFavorite;
  final ValueChanged<PlaceResult> onPlace;
  final ValueChanged<LineSummary> onLine;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final places = (ref.watch(favoritesProvider).value ?? const <Favorite>[])
        .where((favorite) => favorite.kind == FavoriteKind.home || favorite.kind == FavoriteKind.work || favorite.kind == FavoriteKind.place)
        .toList()
      ..sort((a, b) => a.kind.index.compareTo(b.kind.index));
    final favorites = ref.watch(favoritesProvider).value ?? const <Favorite>[];
    // The stops and lines starred: the next thing searched, often
    final stops = [for (final favorite in favorites) if (favorite.kind == FavoriteKind.stop && favorite.stopAreaId != null) favorite];
    final lines = [
      if (!isPicking)
        for (final favorite in favorites) ?(favorite.kind == FavoriteKind.line ? favorite.line : null),
    ];
    final recents = (ref.watch(recentSearchesProvider).value ?? const <RecentSearch>[])
        .where((recent) => !isPicking || recent.place != null)
        // Listed once: not what is starred, just above (kept for the day its star is taken off)
        .where((recent) => switch (recent.place) {
              final place? when place.type == PlaceType.stopArea => stops.every((favorite) => favorite.stopAreaId != place.id),
              final place? => ref.read(favoritesProvider.notifier).placeFavorite(place.lat, place.lon) == null,
              null => lines.every((line) => line.id != recent.line?.id),
            })
        .toList();

    return ListView(
      controller: PanelScrollScope.of(context),
      // The last results stay reachable above the keyboard
      padding: EdgeInsets.only(bottom: 24 + MediaQuery.viewInsetsOf(context).bottom),
      children: [
        if (isPicking && allowCurrentLocation)
          ListTile(
            leading: IconBubble(Icons.my_location, color: theme.colorScheme.primary),
            title: Text(context.l10n.myLocation),
            onTap: onCurrentLocation,
          ),
        for (final favorite in places)
          ListTile(
            leading: IconBubble(
              switch (favorite.kind) {
                FavoriteKind.home => Icons.home_rounded,
                FavoriteKind.work => Icons.work_rounded,
                _ => Icons.star_rounded,
              },
              color: switch (favorite.kind) {
                FavoriteKind.home => theme.colorScheme.primary,
                FavoriteKind.work => theme.colorScheme.secondary,
                _ => context.colors.warning,
              },
            ),
            title: Text(switch (favorite.kind) {
              FavoriteKind.home => context.l10n.home,
              FavoriteKind.work => context.l10n.work,
              _ => favorite.label ?? '',
            }),
            subtitle: favorite.kind == FavoriteKind.place ? null : Text(favorite.label ?? ''),
            onTap: () => onFavorite(favorite),
          ),
        for (final favorite in stops)
          ListTile(
            leading: IconBubble(ModeKind.heaviest(favorite.stop?.lines ?? const [])?.icon ?? Icons.directions_transit,
                color: theme.colorScheme.primary),
            title: Text(favorite.stop?.name ?? favorite.label ?? ''),
            subtitle: favorite.stop?.lines.isNotEmpty ?? false
                ? Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: stopLineBadges(context, favorite.stop!.lines),
                    ),
                  )
                : null,
            trailing: Icon(Icons.star_rounded, size: 18, color: context.colors.warning),
            onTap: () => onStop(favorite),
          ),
        for (final line in lines)
          ListTile(
            leading: SizedBox(width: 40, child: Center(child: LineBadge(line, size: 28))),
            title: Text(line.label),
            trailing: Icon(Icons.star_rounded, size: 18, color: context.colors.warning),
            onTap: () => onLine(line),
          ),
        if (recents.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
            child: Row(
              children: [
                Expanded(child: Text(context.l10n.recent, style: theme.textTheme.titleSmall)),
                TextButton(
                  onPressed: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    final searches = ref.read(recentSearchesProvider.notifier);
                    // All of them, not only the ones this page lists
                    final forgotten = ref.read(recentSearchesProvider).value ?? const <RecentSearch>[];
                    await searches.clear();
                    showUndoSnackBar(messenger, currentL10n.recentCleared, () => searches.restore(forgotten));
                  },
                  child: Text(context.l10n.clear),
                ),
              ],
            ),
          ),
          for (final recent in recents)
            if (recent.place case final place?)
              _PlaceTile(place: place, isPicking: isPicking, onTap: () => onPlace(place), icon: Icons.history)
            else if (recent.line case final line?)
              ListTile(
                leading: SizedBox(width: 40, child: Center(child: LineBadge(line, size: 28))),
                title: Text(line.label),
                onTap: () => onLine(line),
              ),
        ],
        if (!isPicking && places.isEmpty && stops.isEmpty && lines.isEmpty && recents.isEmpty) const _Hint(),
      ],
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        context.l10n.searchExamples,
        textAlign: TextAlign.center,
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    );
  }
}

/// The closest places of a kind ("pharmacie": a run of places of one category first), in the order of the distances
/// shown by each, from [user]: the backend sorts them from the position the app sends it, to 3 decimals (about 100 m),
/// and 480 m then read before 470 m. Everything else as the backend ranks it.
List<PlaceResult> closestFirst(List<PlaceResult> places, LatLng? user) {
  final category = places.firstOrNull?.category;
  if (user == null || category == null) {
    return places;
  }
  final run = places.takeWhile((place) => place.type == PlaceType.poi && place.category == category).length;
  double meters(PlaceResult place) => metersBetween(user, LatLng(place.lat, place.lon));
  return [
    ...places.take(run).toList()..sort((a, b) => meters(a).compareTo(meters(b))),
    ...places.skip(run),
  ];
}

class _Results extends ConsumerWidget {
  const _Results({required this.result, required this.isPicking, required this.onPlace, required this.onLine});

  final SearchResult result;
  final bool isPicking;
  final ValueChanged<PlaceResult> onPlace;
  final ValueChanged<LineSummary> onLine;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final places = closestFirst(result.places, ref.watch(userLocationProvider).value);
    return ListView(
      controller: PanelScrollScope.of(context),
      // The last results stay reachable above the keyboard
      padding: EdgeInsets.only(bottom: 24 + MediaQuery.viewInsetsOf(context).bottom),
      children: [
        if (result.lines.isNotEmpty && !isPicking)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final line in result.lines)
                  ActionChip(
                    avatar: LineBadge(line, size: 22),
                    label: Text(line.mode.label),
                    onPressed: () => onLine(line),
                  ),
              ],
            ),
          ),
        for (final place in places) _PlaceTile(place: place, isPicking: isPicking, onTap: () => onPlace(place)),
      ],
    );
  }
}

/// A place's icon from its OpenStreetMap kind (`PlaceResult.category`), null for a kind without one of its own
IconData? placeCategoryIcon(String? category) => switch (category) {
      'pharmacy' => Icons.local_pharmacy_outlined,
      'bakery' || 'pastry' => Icons.bakery_dining_outlined,
      'supermarket' || 'convenience' || 'greengrocer' => Icons.local_grocery_store_outlined,
      'cafe' => Icons.local_cafe_outlined,
      'restaurant' || 'fast_food' || 'food_court' => Icons.restaurant,
      'bar' || 'pub' => Icons.local_bar_outlined,
      'cinema' => Icons.local_movies_outlined,
      'theatre' || 'arts_centre' => Icons.theater_comedy_outlined,
      'museum' || 'gallery' => Icons.museum_outlined,
      'hotel' || 'hostel' || 'guest_house' => Icons.hotel_outlined,
      'bank' || 'atm' => Icons.local_atm,
      'post_office' => Icons.local_post_office_outlined,
      'toilets' => Icons.wc,
      'hospital' || 'clinic' => Icons.local_hospital_outlined,
      'doctors' || 'dentist' => Icons.medical_services_outlined,
      'veterinary' || 'pet' => Icons.pets,
      'parking' => Icons.local_parking,
      'fuel' => Icons.local_gas_station_outlined,
      'park' || 'garden' => Icons.park_outlined,
      'swimming_pool' => Icons.pool,
      'fitness_centre' || 'sports_centre' => Icons.fitness_center,
      'library' => Icons.local_library_outlined,
      'books' => Icons.menu_book_outlined,
      'florist' => Icons.local_florist_outlined,
      'clothes' || 'shoes' => Icons.checkroom,
      'electronics' || 'mobile_phone' || 'computer' => Icons.devices_outlined,
      'marketplace' || 'mall' || 'department_store' => Icons.storefront_outlined,
      'townhall' => Icons.account_balance_outlined,
      'police' => Icons.local_police_outlined,
      'school' || 'college' || 'university' => Icons.school_outlined,
      'stadium' => Icons.stadium_outlined,
      'attraction' || 'viewpoint' || 'monument' => Icons.photo_camera_outlined,
      'laundry' || 'dry_cleaning' => Icons.local_laundry_service_outlined,
      'hairdresser' => Icons.content_cut,
      _ => null,
    };

class _PlaceTile extends ConsumerWidget {
  const _PlaceTile({required this.place, required this.isPicking, required this.onTap, this.icon});

  final PlaceResult place;
  final bool isPicking;
  final VoidCallback onTap;

  /// Overrides the type icon (e.g. history for recent searches)
  final IconData? icon;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final typeIcon = switch (place.type) {
      // By its heaviest mode, as on the map: a bus stop isn't a station
      PlaceType.stopArea => ModeKind.heaviest(place.lines)?.icon ?? Icons.directions_transit,
      PlaceType.address => Icons.place_outlined,
      PlaceType.poi => placeCategoryIcon(place.category) ?? Icons.star_outline,
    };
    // From where the user is, not the map's center (about 10 m: a new fix seldom changes it); a stop's after its lines
    final meters = ref.watch(userLocationProvider.select((location) => switch (location.value) {
          final user? => (metersBetween(user, LatLng(place.lat, place.lon)) / 10).round() * 10,
          null => null,
        }));
    final details = [?place.address, if (meters != null) walkingDistance(meters)].join('\u00a0· ');

    return ListTile(
      leading: IconBubble(icon ?? typeIcon, color: icon == null && place.type == PlaceType.stopArea ? scheme.primary : null),
      title: Text(place.name),
      subtitle: place.lines.isNotEmpty
          ? Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                spacing: 4,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ...stopLineBadges(context, place.lines),
                  if (meters != null)
                    Padding(padding: const EdgeInsets.only(left: 4), child: Text(walkingDistance(meters))),
                ],
              ),
            )
          : details.isEmpty
              ? null
              // On a second line rather than how far it is cut ("Boulevard de Sébastopol · 2 mi…")
              : Text(details, maxLines: 2, overflow: TextOverflow.ellipsis),
      onTap: onTap,
    );
  }
}
