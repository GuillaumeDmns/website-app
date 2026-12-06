import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../../app/theme.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../app/routes.dart';
import '../../core/location/location_providers.dart';
import '../../core/map/map_overlay.dart';
import '../../core/map/map_view.dart';
import 'map_stops.dart';
import '../../core/storage/local_store.dart';
import '../../core/utils/refresh.dart';
import '../../core/widgets/async_view.dart';
import '../../l10n/l10n.dart';
import '../favorites/favorite_widgets.dart';
import '../favorites/favorites_controller.dart';
import '../stops/widgets/stop_departures_card.dart';

typedef NearbyKey = ({double lat, double lon});

/// Rounds a position to about 100 m so that small moves don't refetch
NearbyKey nearbyKey(LatLng position) {
  double round(double value) => (value * 1000).roundToDouble() / 1000;
  return (lat: round(position.latitude), lon: round(position.longitude));
}

/// Meters around where the departures around are looked for (the backend's search)
const nearbyRadius = 500;

/// [view] zoomed out too far for the departures around: no stop is shown on it either ([mapStopsMetersPerPixel])
bool nearbyTooFar(MapView view) => view.metersPerPixel > mapStopsMetersPerPixel;

/// The map shown zoomed out too far for the departures around ([nearbyTooFar])
final nearbyTooFarProvider =
    Provider<bool>((ref) => ref.watch(mapViewProvider.select((view) => view != null && nearbyTooFar(view))));

/// Departures around a position, refreshed every 30 s while shown
final nearbyDeparturesProvider = FutureProvider.autoDispose.family<List<StopDepartures>, NearbyKey>((ref, key) async {
  ref.refreshEvery(const Duration(seconds: 30));
  return ref.mobilityApi.nearbyDepartures(key.lat, key.lon, radius: nearbyRadius);
});

/// A kind of transport the map and the departures around show, each on its own: metro, trains (RER, Transilien, TER),
/// trams, buses (and Noctiliens), Vélib
enum MapKind {
  metro,
  train,
  tram,
  bus,
  bikes;

  String get label => switch (this) {
    metro => currentL10n.modeMetro,
    train => currentL10n.filterTrain,
    tram => currentL10n.filterTram,
    bus => currentL10n.filterBus,
    bikes => 'Vélib',
  };

  static MapKind of(TransportMode mode) => switch (mode) {
    TransportMode.metro => metro,
    TransportMode.rer || TransportMode.transilien || TransportMode.ter => train,
    TransportMode.tram => tram,
    TransportMode.bus || TransportMode.noctilien => bus,
  };
}

/// The kinds hidden from the map and the departures around (none: everything shown), kept on the device
class MapKindsController extends Notifier<Set<MapKind>> {
  static const _key = 'map_hidden_kinds';

  @override
  Set<MapKind> build() {
    _load();
    return const {};
  }

  Future<void> _load() async {
    final json = await ref.read(localStoreProvider).readJson(_key);
    if (json is List) {
      final hidden = {for (final name in json) ...MapKind.values.where((kind) => kind.name == name)};
      // Never all of them: something is always shown
      if (hidden.length < MapKind.values.length) {
        state = hidden;
      }
    }
  }

  /// [kind] shown or hidden; the last one shown stays
  void toggle(MapKind kind) {
    final hidden = {...state};
    if (!hidden.remove(kind)) {
      if (hidden.length == MapKind.values.length - 1) {
        return;
      }
      hidden.add(kind);
    }
    _save(hidden);
  }

  void showAll() => _save(const {});

  void _save(Set<MapKind> hidden) {
    state = hidden;
    unawaited(ref.read(localStoreProvider).writeJson(_key, [for (final kind in hidden) kind.name]));
  }
}

/// The kinds of transport hidden from the map and the departures around
final mapHiddenKindsProvider = NotifierProvider<MapKindsController, Set<MapKind>>(MapKindsController.new);

/// Whether a line of [mode] is shown, given the kinds [hidden]
bool kindShown(Set<MapKind> hidden, TransportMode mode) => !hidden.contains(MapKind.of(mode));

/// Over the map of the home page, like Google Maps' layers: a chip per kind of transport, all shown at first; a tap
/// crosses one out (dark and struck through, like the journey's modes avoided) and hides its stops, its departures
/// around and the Vélib stations; another tap brings it back; the last one shown can't be hidden
class MapKindChips extends ConsumerWidget {
  const MapKindChips({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hidden = ref.watch(mapHiddenKindsProvider);
    final scheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final kind in MapKind.values)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilterChip(
                tooltip: hidden.contains(kind) ? context.l10n.mapKindHidden(kind.label) : context.l10n.mapKindShown(kind.label),
                avatar: hidden.contains(kind) ? Icon(Icons.visibility_off, size: 16, color: scheme.surface) : null,
                label: Text(kind.label),
                labelStyle: hidden.contains(kind)
                    ? TextStyle(color: scheme.surface, decoration: TextDecoration.lineThrough, decorationColor: scheme.surface)
                    : null,
                backgroundColor: scheme.surface,
                selected: hidden.contains(kind),
                selectedColor: scheme.onSurface,
                showCheckmark: false,
                elevation: 2,
                // The last one shown stays
                onSelected: !hidden.contains(kind) && hidden.length == MapKind.values.length - 1
                    ? null
                    : (_) => ref.read(mapHiddenKindsProvider.notifier).toggle(kind),
              ),
            ),
        ],
      ),
    );
  }
}

/// [MapKindChips] over the map while the home page is shown (the shell puts it under GO's bar)
class HomeMapKinds extends ConsumerWidget {
  const HomeMapKinds({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(routerLocationProvider) != Routes.home) {
      return const SizedBox.shrink();
    }
    return const Padding(padding: EdgeInsets.only(top: 4), child: MapKindChips());
  }
}

/// Under "À proximité" when kinds are hidden: which ones, a tap showing them all again (the chips are over the map,
/// out of sight with the sheet raised)
class HiddenKindsLine extends ConsumerWidget {
  const HiddenKindsLine({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hidden = ref.watch(mapHiddenKindsProvider);
    if (hidden.isEmpty) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final names = [for (final kind in MapKind.values) if (hidden.contains(kind)) kind.label].join(', ');
    return Row(
      children: [
        Icon(Icons.visibility_off, size: 16, color: context.colors.muted),
        const SizedBox(width: 6),
        Expanded(child: Text(context.l10n.mapKindsHidden(names), style: theme.textTheme.bodySmall)),
        TextButton(
          onPressed: () => ref.read(mapHiddenKindsProvider.notifier).showAll(),
          child: Text(context.l10n.mapKindsShowAll),
        ),
      ],
    );
  }
}

/// Cards of the departures around [position], of the kinds shown ([MapKindChips])
class NearbyDeparturesList extends ConsumerWidget {
  const NearbyDeparturesList({super.key, required this.position});

  final NearbyKey position;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nearby = ref.watch(nearbyDeparturesProvider(position));
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final hidden = ref.watch(mapHiddenKindsProvider);

    return AsyncView(
      value: nearby,
      onRetry: () => ref.invalidate(nearbyDeparturesProvider(position)),
      data: (stops) {
        final shown = [
          for (final departures in stops)
            if (hidden.isEmpty)
              departures
            else if (departures.lines.where((line) => kindShown(hidden, line.line.mode)).toList() case final lines when lines.isNotEmpty)
              departures.copyWith(lines: lines),
        ];
        if (shown.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              stops.isEmpty ? context.l10n.nearbyNoStop : context.l10n.nearbyNothingForMode,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          );
        }
        return Column(
          children: [
            for (final departures in shown)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: StopDeparturesCard(
                  departures: departures,
                  now: now,
                  // A long press saves the stop (or takes it out, "Annuler" putting it back) without opening it
                  onLongPress: () {
                    final favorites = ref.read(favoritesProvider.notifier);
                    final saved = favorites.stopFavorite(departures.stop.id);
                    HapticFeedback.mediumImpact();
                    if (saved != null) {
                      removeFavorite(context, favorites, saved, context.l10n.favoriteStopRemoved(departures.stop.name));
                      return;
                    }
                    runFavoriteAction(
                      context,
                      () => favorites.toggleStop(departures.stop),
                      success: context.l10n.favoriteSaved(departures.stop.name),
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }
}
