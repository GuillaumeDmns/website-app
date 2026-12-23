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
import '../../core/utils/kept.dart';
import '../../core/widgets/skeleton.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../auth/account_photo.dart';
import '../auth/account_sheet.dart';
import '../bikes/bike_widgets.dart';
import '../daily_trips/daily_trip_widgets.dart';
import '../favorites/favorite_widgets.dart';
import '../home_widget/home_widget_sync.dart';
import '../remote_config/remote_config_widgets.dart';
import '../traffic/traffic_providers.dart';
import 'home_block_widgets.dart';
import 'home_blocks.dart';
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
    final bikeKey = (lat: key.lat, lon: key.lon, radius: 500, limit: 10);
    // The list may show what the map hides ("Tout afficher" under it)
    final listed = ref.watch(nearbyHiddenKindsProvider);
    final transitListed = ModeKind.values.any((kind) => kind != ModeKind.bikes && !listed.contains(kind));
    final blocks = ref.watch(homeBlocksProvider);

    return _HomeMap(
      position: key,
      isUser: isUser,
      bikeKey: bikeKey,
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
            // The pills' 48 dp touch band gives 4 dp of the space under them
            const SliverPadding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              sliver: SliverToBoxAdapter(child: FavoriteShortcuts()),
            ),
            // The blocks the user chose and ordered (decided on 5/12): their trips, stops, the traffic, what is around
            for (final group in groupBlocks(blocks))
              switch (group.first) {
                AroundBlock() when tooFar => const SliverToBoxAdapter(child: SizedBox.shrink()),
                AroundBlock() => SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
                    sliver: SliverToBoxAdapter(
                      child: _AroundBlock(
                        position: key,
                        above: blocks.whereType<StopBlock>().toList(),
                        isUser: isUser,
                        bikeKey: bikeKey,
                        transitListed: transitListed,
                        bikesListed: !listed.contains(ModeKind.bikes),
                      ),
                    ),
                  ),
                TripsBlock() => const SliverPadding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 0),
                    sliver: SliverToBoxAdapter(child: DailyTripsSection()),
                  ),
                TrafficBlock() => const SliverPadding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 0),
                    sliver: SliverToBoxAdapter(child: TrafficBlockView()),
                  ),
                StopBlock() => SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
                    sliver: SliverToBoxAdapter(child: StopBlocksView(blocks: [for (final block in group) block as StopBlock])),
                  ),
              },
            const SliverToBoxAdapter(child: TrafficWidgetSync()),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: Center(
                  child: TextButton.icon(
                    icon: const Icon(Icons.dashboard_customize_outlined, size: 18),
                    label: Text(context.l10n.homeEdit),
                    onPressed: () => context.push(Routes.homeEdit),
                  ),
                ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 32)),
            SliverToBoxAdapter(
              child: Consumer(
                builder: (context, ref, _) =>
                    HomeWidgetSync(closest: tooFar ? null : ref.watch(nearbyDeparturesProvider(key)).value?.firstOrNull),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What the map shows under the home page, [child]: each made and drawn apart from the other. The thousand pins of the
/// network are worked out again only when what they show changes, not at each refresh of the departures nor of the list.
class _HomeMap extends ConsumerStatefulWidget {
  const _HomeMap({required this.position, required this.isUser, required this.bikeKey, required this.child});

  final NearbyKey position;
  final bool isUser;
  final BikeKey bikeKey;
  final Widget child;

  @override
  ConsumerState<_HomeMap> createState() => _HomeMapState();
}

class _HomeMapState extends ConsumerState<_HomeMap> {
  final _network = Kept<List<NetworkLine>>();
  final _stations = Kept<List<MapPin>>();
  final _stops = Kept<List<MapPin>>();
  final _bikes = Kept<List<MapPin>>();
  final _overlay = Kept<MapOverlay>();

  /// The stops around with their lines, the same list while they are the same stops: their departures come again every
  /// 30 s, their markers don't change
  List<StopAreaSummary> _around = const [];

  /// The Vélib stations around, the same list while nothing changed at them
  List<BikeStation> _stationsOfBikes = const [];

  /// The lines' worst disruptions, the same map while they are the same: the traffic comes again every minute
  Map<String, DisruptionSeverity> _severities = const {};

  @override
  Widget build(BuildContext context) {
    final tooFar = ref.watch(nearbyTooFarProvider);
    final around = [
      if (!tooFar)
        // The closest one last: on top
        for (final departures in (ref.watch(nearbyDeparturesProvider(widget.position)).value ?? const <StopDepartures>[]).reversed)
          markerStop(departures),
    ];
    if (!listEquals(around, _around)) {
      _around = around;
    }
    final bikes = tooFar ? const <BikeStation>[] : ref.watch(nearbyBikesProvider(widget.bikeKey)).value ?? const <BikeStation>[];
    if (!listEquals(bikes, _stationsOfBikes)) {
      _stationsOfBikes = bikes;
    }
    final user = LatLng(widget.position.lat, widget.position.lon);
    // Around the map's middle, not the user (no position): where the search is, pinned with its radius
    final searched = !widget.isUser && !tooFar ? user : null;
    final scheme = Theme.of(context).colorScheme;
    final hidden = ref.watch(mapHiddenKindsProvider);
    final transitShown = ModeKind.values.any((kind) => kind != ModeKind.bikes && !hidden.contains(kind));
    final shows = hidden.isEmpty ? null : (TransportMode mode) => kindShown(hidden, mode);
    final l10n = context.l10n;

    // Stops above the stations; only the kinds shown. Close enough, every stop of the part of the map shown has its
    // marker with its lines; the ones around the user, listed at the bottom of the page, on top. Under them the lines of
    // the kinds shown: metro, trains and trams at every zoom, buses close up.
    final (guided, buses) = homeLines(ref, hidden);
    final network = _network.of([guided, buses, hidden], () => homeNetwork(guided, buses, hidden));
    final stations = !transitShown ? const <MapPin>[] : _stations.of(
      [ref.watch(stationsProvider).value, hidden, l10n],
      () => stationPins(context, ref.read(stationsProvider).value ?? const [], shows: shows),
    );
    final mapStops = transitShown ? ref.watch(mapStopsProvider).value ?? const <StopAreaSummary>[] : const <StopAreaSummary>[];
    final severities = transitShown ? ref.watch(lineSeveritiesProvider) : const <String, DisruptionSeverity>{};
    if (!mapEquals(severities, _severities)) {
      _severities = severities;
    }
    final stops = !transitShown ? const <MapPin>[] : _stops.of(
      [mapStops, _around, _severities, hidden, scheme.primary, l10n],
      () => stopPins(context, [...mapStops, ..._around], shows: shows, severities: _severities),
    );
    final bikePins = hidden.contains(ModeKind.bikes)
        ? const <MapPin>[]
        : _bikes.of([_stationsOfBikes, scheme, l10n], () => bikeStationPins(context, _stationsOfBikes, zoom: PinZoom.close));

    return MapOverlayScope(
      overlay: _overlay.of(
        [network, stations, stops, bikePins, searched, scheme.primary, _around, widget.isUser, l10n],
        () => MapOverlay(
          network: network,
          // The map opens on the user (within 100 m) and the stops closest to them
          opening: openingView(widget.isUser ? user : null, _around.reversed.toList()),
          paths: [
            if (searched != null)
              MapPath(points: circlePoints(searched, nearbyRadius.toDouble()), color: scheme.primary.withValues(alpha: 0.6), width: 2),
          ],
          pins: [
            ...bikePins,
            // The network's stations from further out, then the stops of the part shown
            ...stations,
            ...stops,
            if (searched != null)
              MapPin(point: searched, color: scheme.primary, icon: Icons.search, size: 30, label: l10n.nearbySearchedHere),
          ],
        ),
      ),
      child: widget.child,
    );
  }
}

/// What is around the user (the map's middle without their position): the departures, then the Vélib stations
class _AroundBlock extends ConsumerWidget {
  const _AroundBlock({required this.position, required this.above, required this.isUser, required this.bikeKey, required this.transitListed, required this.bikesListed});

  final NearbyKey position;

  /// The stop blocks on the page: what they show is not repeated here (audit H4)
  final List<StopBlock> above;
  final bool isUser;
  final BikeKey bikeKey;
  final bool transitListed;
  final bool bikesListed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(
          context.l10n.homeNearby,
          trailing: UpdatedAgo(value: ref.watch(nearbyDeparturesProvider(position))),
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
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.my_location, size: 18),
                label: Text(issue == LocationIssue.serviceDisabled ? context.l10n.locationTurnOn : context.l10n.locationAllow),
                onPressed: () => fixLocationIssue(ref, issue),
              ),
            ),
        const SizedBox(height: 5),
        if (transitListed) NearbyDeparturesList(position: position, above: above),
        if (bikesListed) NearbyBikesSection(bikeKey: bikeKey),
      ],
    );
  }
}

/// Stops the map opens on, with the user
const _openingStops = 3;

/// What the map shows when it opens on [user]: them and the [_openingStops] stops closest to them (of [stops], those
/// around, closest first); nothing without a position or a stop
List<LatLng> openingView(LatLng? user, List<StopAreaSummary> stops) {
  if (user == null || stops.isEmpty) {
    return const [];
  }
  return [user, for (final stop in stops.take(_openingStops)) LatLng(stop.lat, stop.lon)];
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
                // Whole whatever the text size: "Où allez-vou…" on a small phone
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    context.l10n.homeSearchHint,
                    maxLines: 1,
                    softWrap: false,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w500),
                  ),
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
