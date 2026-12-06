import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../app/theme.dart';
import '../../core/map/map_overlay.dart';
import '../../core/map/map_view.dart';
import '../../core/utils/geo.dart';
import '../../core/widgets/skeleton.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../auth/account_photo.dart';
import '../auth/account_sheet.dart';
import '../bikes/bike_widgets.dart';
import '../daily_trips/daily_trip_widgets.dart';
import '../daily_trips/daily_trips.dart';
import '../favorites/favorite_widgets.dart';
import '../favorites/favorites_controller.dart';
import '../home_widget/home_widget_sync.dart';
import '../remote_config/remote_config_widgets.dart';
import '../traffic/traffic_screen.dart';
import '../traffic/traffic_providers.dart';
import 'line_paths.dart';
import 'map_stops.dart';
import 'nearby_departures.dart';
import '../../core/utils/mode_kind.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Only what the page shows of the origin: the map's center moves it at every pan when the position is unknown
    final (key, isUser) = ref.watch(nearbyOriginProvider.select((origin) => (nearbyKey(origin.position), origin.isUser)));
    // Zoomed out too far: nothing around, nothing asked (the sheet goes down, the map seen)
    final tooFar = ref.watch(nearbyTooFarProvider);
    // Lowered once the user zooms out that far from a closer view (not the first view, before the position is known)
    ref.listen(mapViewProvider, (before, now) {
      // The home page shown, not another one over it framing a whole journey
      if (before != null && now != null && !nearbyTooFar(before) && nearbyTooFar(now) &&
          ref.read(routerLocationProvider) == Routes.home) {
        PanelSheetScope.lower(context);
      }
    });
    final stops = tooFar ? const <StopDepartures>[] : ref.watch(nearbyDeparturesProvider(key)).value ?? const <StopDepartures>[];
    final bikeKey = (lat: key.lat, lon: key.lon, radius: 500, limit: 10);
    final bikes = tooFar ? const <BikeStation>[] : ref.watch(nearbyBikesProvider(bikeKey)).value ?? const <BikeStation>[];
    // Around the map's middle, not the user (no position): where the search is, pinned with its radius
    final searched = !isUser && !tooFar ? LatLng(key.lat, key.lon) : null;
    final scheme = Theme.of(context).colorScheme;
    final hidden = ref.watch(mapHiddenKindsProvider);
    final transitShown = ModeKind.values.any((kind) => kind != ModeKind.bikes && !hidden.contains(kind));
    // The list may show what the map hides ("Tout afficher" under it)
    final listed = ref.watch(nearbyHiddenKindsProvider);
    final transitListed = ModeKind.values.any((kind) => kind != ModeKind.bikes && !listed.contains(kind));
    final theme = Theme.of(context);

    return MapOverlayScope(
      // Stops above the stations; only the kinds shown. Close enough, every stop of the part of the map shown
      // has its marker with its lines; the ones around the user, listed at the bottom of the page, on top. Under them the
      // lines of the kinds shown: metro, trains and trams at every zoom, buses close up.
      overlay: MapOverlay(
          network: homeNetwork(ref, hidden),
          // The map opens on the user (within 100 m) and the stops closest to them
          opening: openingView(isUser ? LatLng(key.lat, key.lon) : null, stops),
          paths: [
        if (searched != null)
          MapPath(points: circlePoints(searched, nearbyRadius.toDouble()), color: scheme.primary.withValues(alpha: 0.6), width: 2),
      ], pins: [
        if (!hidden.contains(ModeKind.bikes)) ...bikeStationPins(context, bikes, zoom: PinZoom.close),
        // The network's stations from further out, then the stops of the part shown
        if (transitShown)
          ...stationPins(
            context,
            ref.watch(stationsProvider).value ?? const <StopAreaSummary>[],
            shows: hidden.isEmpty ? null : (mode) => kindShown(hidden, mode),
          ),
        if (transitShown)
          ...stopPins(
            context,
            [
              ...ref.watch(mapStopsProvider).value ?? const <StopAreaSummary>[],
              // The closest one last: on top
              for (final departures in stops.reversed) markerStop(departures),
            ],
            shows: hidden.isEmpty ? null : (mode) => kindShown(hidden, mode),
            severities: ref.watch(lineSeveritiesProvider),
          ),
        if (searched != null)
          MapPin(
            point: searched,
            color: scheme.primary,
            icon: Icons.search,
            size: 30,
            label: context.l10n.nearbySearchedHere,
          ),
      ]),
      child: RefreshIndicator(
        onRefresh: () => tooFar ? Future<void>.value() : ref.refresh(nearbyDeparturesProvider(key).future),
        child: CustomScrollView(
          controller: PanelScrollScope.of(context),
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              sliver: SliverToBoxAdapter(
                child: _SearchBox(onTap: () => context.push(Routes.search)),
              ),
            ),
            const SliverPadding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 0),
              sliver: SliverToBoxAdapter(child: RemoteNotice()),
            ),
            // Only with a daily trip there: a chip searching the way there was what the place's pill does already. Its own
            // consumer: the clock it follows (every 15 s) rebuilds it alone, not the page and its map pins
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
              sliver: SliverToBoxAdapter(
                child: Consumer(builder: (context, ref, _) {
                  final commute = ref.watch(commuteProvider);
                  return commute == null ? const SizedBox.shrink() : _Suggestion(place: commute.place, trip: commute.trip);
                }),
              ),
            ),
            // The pills' 48 dp touch band gives 4 dp of the space under them
            const SliverPadding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              sliver: SliverToBoxAdapter(child: FavoriteShortcuts()),
            ),
            // What the user saved first: their trips, stops and lines; then the traffic, and what is around last (its
            // stops are on the map already)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
              sliver: SliverToBoxAdapter(
                child: Consumer(builder: (context, ref, _) => DailyTripsSection(except: ref.watch(commuteProvider)?.trip.id)),
              ),
            ),
            const SliverPadding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 0),
              sliver: SliverToBoxAdapter(child: FavoriteStopsSection()),
            ),
            const SliverPadding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 0),
              sliver: SliverToBoxAdapter(child: FavoriteLinesSection()),
            ),
            const SliverPadding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
              sliver: SliverToBoxAdapter(child: TrafficSummaryCard()),
            ),
            const SliverToBoxAdapter(child: TrafficWidgetSync()),
            // Zoomed out too far: nothing around (the sheet went down)
            if (!tooFar) ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SectionTitle(
                        context.l10n.homeNearby,
                        trailing: UpdatedAgo(value: ref.watch(nearbyDeparturesProvider(key))),
                      ),
                      // The kinds hidden over the map, which the list leaves out too
                      const HiddenKindsLine(),
                      if (!isUser)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
                          child: Text(context.l10n.homeNoPosition, style: theme.textTheme.bodySmall),
                        ),
                      // Settings can only be opened on phones
                      if (!isUser && !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS))
                        if (ref.watch(locationIssueProvider) case final issue?)
                          TextButton.icon(
                            icon: const Icon(Icons.my_location, size: 18),
                            label: Text(issue == LocationIssue.serviceDisabled ? context.l10n.locationTurnOn : context.l10n.locationAllow),
                            onPressed: () => fixLocationIssue(ref, issue),
                          ),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 5, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: transitListed ? NearbyDeparturesList(position: key) : const SizedBox.shrink(),
                ),
              ),
              if (!listed.contains(ModeKind.bikes))
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
                  sliver: SliverToBoxAdapter(child: NearbyBikesSection(bikeKey: bikeKey)),
                ),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 32)),
            SliverToBoxAdapter(child: HomeWidgetSync(closest: stops.firstOrNull)),
          ],
        ),
      ),
    );
  }
}

/// Stops the map opens on, with the user
const _openingStops = 3;

/// What the map shows when it opens on [user]: them and the [_openingStops] stops closest to them (of [stops], the
/// departures around, closest first); nothing without a position or a stop
List<LatLng> openingView(LatLng? user, List<StopDepartures> stops) {
  if (user == null || stops.isEmpty) {
    return const [];
  }
  return [user, for (final departures in stops.take(_openingStops)) LatLng(departures.stop.lat, departures.stop.lon)];
}

/// The place the user likely heads to now and the daily trip there, both or none (see [_Suggestion]): computed with
/// the clock (every 15 s) and the position, its readers told only when it changes
final commuteProvider = Provider.autoDispose<({Favorite place, DailyTrip trip})?>((ref) {
  final place = suggestedPlace(ref, ref.watch(nowProvider).value ?? DateTime.now());
  final trip = place == null ? null : tripTo(ref.watch(dailyTripsProvider).value ?? const [], place);
  return place == null || trip == null ? null : (place: place, trip: trip);
});

/// The place the user likely heads to now: home in the evening, work in the morning (when saved, and away from it)
Favorite? suggestedPlace(Ref ref, DateTime now) {
  final hour = now.toLocal().hour;
  final kind = hour >= 16 || hour < 3
      ? FavoriteKind.home
      : hour >= 5 && hour < 11
          ? FavoriteKind.work
          : null;
  final favorites = ref.watch(favoritesProvider).value ?? const <Favorite>[];
  final place = kind == null ? null : favorites.where((favorite) => favorite.kind == kind).firstOrNull;
  final user = ref.watch(userLocationProvider).value;
  if (place == null || place.lat == null || (user != null && metersBetween(user, LatLng(place.lat!, place.lon!)) < 300)) {
    return null;
  }
  return place;
}

/// What the user likely wants now, in one tap: the daily trip to the suggested place, the suggestion and the trip
/// being the same thing, with GO and what threatens the trip ([DailyTripCard])
class _Suggestion extends StatelessWidget {
  const _Suggestion({required this.place, required this.trip});

  final Favorite place;
  final DailyTrip trip;

  @override
  Widget build(BuildContext context) {
    final home = place.kind == FavoriteKind.home;
    final icon = home ? Icons.home_rounded : Icons.work_rounded;
    final title = home ? context.l10n.homeSuggestHome : context.l10n.homeSuggestWork;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DailyTripCard(key: ValueKey('commute-${trip.id}-${place.kind}'), trip: trip, heading: (icon: icon, title: title)),
    );
  }
}

/// "Où allez-vous ?": the big entry of the app, opening the search
class _SearchBox extends StatelessWidget {
  const _SearchBox({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: context.colors.card,
      shape: StadiumBorder(side: BorderSide(color: context.colors.controlOutline)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 3, 4, 3),
          child: Row(
            children: [
              Icon(Icons.search, color: scheme.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  context.l10n.homeSearchHint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w500),
                ),
              ),
              const _AccountButton(),
            ],
          ),
        ),
      ),
    );
  }
}

/// Who uses the app, at the end of the search box like Google's apps: opens the account and the app's settings
/// ([showAccountSheet])
class _AccountButton extends StatelessWidget {
  const _AccountButton();

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: context.l10n.account,
      padding: const EdgeInsets.all(6),
      constraints: const BoxConstraints(),
      icon: const AccountAvatar(size: 36),
      onPressed: () => showAccountSheet(context),
    );
  }
}
