import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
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
import '../../core/utils/mode_kind.dart';
import '../../core/utils/refresh.dart';
import '../../core/widgets/async_view.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../favorites/favorite_star.dart';
import 'home_blocks.dart';
import '../service_hours/service_hours.dart';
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

/// The kinds hidden from the map and the departures around (none: everything shown), kept on the device
class MapKindsController extends Notifier<Set<ModeKind>> {
  static const _key = 'map_hidden_kinds';

  @override
  Set<ModeKind> build() {
    _load();
    return const {};
  }

  Future<void> _load() async {
    final json = await ref.read(localStoreProvider).readJson(_key);
    if (json is List) {
      final hidden = {for (final name in json) ...ModeKind.values.where((kind) => kind.name == name)};
      // Never all of them: something is always shown
      if (hidden.length < ModeKind.values.length) {
        state = hidden;
      }
    }
  }

  /// [kind] shown or hidden; the last one shown stays
  void toggle(ModeKind kind) {
    final hidden = {...state};
    if (!hidden.remove(kind)) {
      if (hidden.length == ModeKind.values.length - 1) {
        return;
      }
      hidden.add(kind);
    }
    _save(hidden);
  }

  void showAll() => _save(const {});

  void _save(Set<ModeKind> hidden) {
    state = hidden;
    unawaited(ref.read(localStoreProvider).writeJson(_key, [for (final kind in hidden) kind.name]));
  }
}

/// The kinds of transport hidden from the map and the departures around
final mapHiddenKindsProvider = NotifierProvider<MapKindsController, Set<ModeKind>>(MapKindsController.new);

/// The kinds hidden over the map that the departures around show anyway: "Tout afficher" under them shows them all in
/// the list only, the map keeping its own choice; until that choice changes (the list follows the map again then)
class NearbyAllKindsController extends Notifier<Set<ModeKind>?> {
  @override
  Set<ModeKind>? build() => null;

  /// The list shows every kind while the map hides [hidden]
  void showAll(Set<ModeKind> hidden) => state = hidden;

  /// The list hides what the map hides again
  void followMap() => state = null;
}

final nearbyAllKindsProvider = NotifierProvider<NearbyAllKindsController, Set<ModeKind>?>(NearbyAllKindsController.new);

/// The kinds the departures around leave out: those hidden over the map, unless the list was asked to show them all
/// ([NearbyAllKindsController]) since they were hidden
final nearbyHiddenKindsProvider = Provider<Set<ModeKind>>((ref) {
  final hidden = ref.watch(mapHiddenKindsProvider);
  final all = ref.watch(nearbyAllKindsProvider);
  return all != null && setEquals(all, hidden) ? const {} : hidden;
});

/// Whether a line of [mode] is shown, given the kinds [hidden]
bool kindShown(Set<ModeKind> hidden, TransportMode mode) => !hidden.contains(ModeKind.of(mode));

/// Over the map of the home page, like Google Maps' layers: a chip per kind of transport, all shown at first; a tap
/// crosses one out and hides its stops, its departures around and the Vélib stations; another tap brings it back; the
/// last one shown can't be hidden. A kind shown is a full dark chip, one hidden a faded light outline struck through,
/// in both themes since the map stays light: what is shown stands out (the hidden ones, drawn full, read as chosen).
class MapKindChips extends ConsumerWidget {
  const MapKindChips({super.key});

  /// Over the map, which stays light in both themes: the same colors whatever the theme
  static const _shown = Color(0xFF16191D);
  static const _hiddenInk = Color(0xFF5F6670);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hidden = ref.watch(mapHiddenKindsProvider);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final kind in ModeKind.values)
            // Touched on a band of 48 dp as Material asks, but over the chip only, never under it: the map's markers
            // just under the chips are theirs (a tap there hid the buses)
            _UpwardTapBand(
              onTap: !hidden.contains(kind) && hidden.length == ModeKind.values.length - 1
                  ? null
                  : () => ref.read(mapHiddenKindsProvider.notifier).toggle(kind),
              child: FilterChip(
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                tooltip: hidden.contains(kind) ? context.l10n.mapKindHidden(kind.label) : context.l10n.mapKindShown(kind.label),
                avatar: hidden.contains(kind) ? const Icon(Icons.visibility_off, size: 16, color: _hiddenInk) : null,
                label: Text(kind.label),
                labelStyle: hidden.contains(kind)
                    ? const TextStyle(color: _hiddenInk, decoration: TextDecoration.lineThrough, decorationColor: _hiddenInk)
                    : const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                // Shown: full and dark, as the stops' markers
                backgroundColor: _shown,
                selected: hidden.contains(kind),
                // Hidden: a faded light outline
                selectedColor: Colors.white.withValues(alpha: 0.8),
                side: hidden.contains(kind) ? BorderSide(color: _hiddenInk.withValues(alpha: 0.5)) : BorderSide.none,
                showCheckmark: false,
                elevation: 2,
                pressElevation: 2,
                // The last one shown stays
                onSelected: !hidden.contains(kind) && hidden.length == ModeKind.values.length - 1
                    ? null
                    : (_) => ref.read(mapHiddenKindsProvider.notifier).toggle(kind),
              ),
            ),
        ],
      ),
    );
  }
}

/// A chip of [MapKindChips] in a band [minTapTarget] high, the chip at its bottom: the band over it is touched too
class _UpwardTapBand extends StatelessWidget {
  const _UpwardTapBand({required this.onTap, required this.child});

  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: minTapTarget),
          child: Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Align(alignment: Alignment.bottomCenter, widthFactor: 1, heightFactor: 1, child: child),
          ),
        ),
      );
}

/// [MapKindChips] over the map while the home page is shown (the shell puts it under GO's bar)
class HomeMapKinds extends ConsumerWidget {
  const HomeMapKinds({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(routerLocationProvider) != Routes.home) {
      return const SizedBox.shrink();
    }
    return const MapKindChips();
  }
}

/// Under "À proximité" when kinds are hidden over the map, which ones in words (`Tram et bus masqués`): the chips are
/// over the map, out of sight with the sheet raised. "Tout afficher" shows them all in the list only, the map keeping
/// its choice; then the line says they are hidden on the map, "Masquer ici aussi" hiding them in the list again.
class HiddenKindsLine extends ConsumerWidget {
  const HiddenKindsLine({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hidden = ref.watch(mapHiddenKindsProvider);
    if (hidden.isEmpty) {
      return const SizedBox.shrink();
    }
    final listShowsAll = ref.watch(nearbyHiddenKindsProvider).isEmpty;
    final theme = Theme.of(context);
    final names = hiddenKindsPhrase(hidden);
    return Row(
      children: [
        Icon(Icons.visibility_off, size: 16, color: context.colors.muted),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            listShowsAll ? context.l10n.mapKindsHiddenOnMap(hidden.length, names) : context.l10n.mapKindsHidden(hidden.length, names),
            style: theme.textTheme.bodySmall,
          ),
        ),
        TextButton(
          onPressed: listShowsAll
              ? () => ref.read(nearbyAllKindsProvider.notifier).followMap()
              : () => ref.read(nearbyAllKindsProvider.notifier).showAll(hidden),
          child: Text(listShowsAll ? context.l10n.mapKindsHideHere : context.l10n.mapKindsShowAll),
        ),
      ],
    );
  }
}

/// The kinds [hidden] in a sentence, in the chips' order: `Tram et bus`, `Métro, tram et bus`
String hiddenKindsPhrase(Set<ModeKind> hidden) {
  final names = [
    for (final (index, kind) in ModeKind.values.where(hidden.contains).indexed)
      index == 0 ? kind.label : kind.inSentence,
  ];
  return names.length == 1
      ? names.single
      : '${names.sublist(0, names.length - 1).join(', ')} ${currentL10n.and} ${names.last}';
}

/// Cards of the departures around [position], of the kinds shown ([MapKindChips])
class NearbyDeparturesList extends ConsumerWidget {
  const NearbyDeparturesList({super.key, required this.position, this.above = const []});

  final NearbyKey position;

  /// The home page's stop blocks: what they show is left out here, a stop whose every line is in them with it
  /// (audit H4: never the same departures twice, a minute apart)
  final List<StopBlock> above;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nearby = ref.watch(nearbyDeparturesProvider(position));
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final hidden = ref.watch(nearbyHiddenKindsProvider);

    return AsyncView(
      value: nearby,
      onRetry: () => ref.invalidate(nearbyDeparturesProvider(position)),
      data: (stops) {
        bool inBlock(String stopId, LineDepartures line) =>
            above.any((block) => block.stopId == stopId && block.shows(line.line.id, line.destination));
        final shown = [
          for (final departures in stops)
            if (hidden.isEmpty && above.isEmpty)
              departures
            else if (departures.lines.isEmpty)
              // No departure in two hours: said here, unless the stop has its block
              if (!above.any((block) => block.stopId == departures.stop.id)) departures else ...[]
            else if (departures.lines
                    .where((line) => kindShown(hidden, line.line.mode) && !inBlock(departures.stop.id, line))
                    .toList()
                case final lines when lines.isNotEmpty)
              departures.copyWith(lines: lines),
        ];
        // Nothing left: what is around is in the blocks above (the kinds hidden aside, said over the list)
        if (shown.isEmpty && stops.any((departures) => above.any((block) => block.stopId == departures.stop.id))) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
            child: Text(context.l10n.nearbyAllSaved, style: Theme.of(context).textTheme.bodySmall),
          );
        }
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
                  hours: ref.watch(stopServiceHoursProvider(departures.stop.id)).value,
                  // A long press opens the menu of every favorite: save the stop or take it out
                  onLongPress: () => showFavoriteMenu(context, ref, StopTarget(departures.stop)),
                ),
              ),
          ],
        );
      },
    );
  }
}
