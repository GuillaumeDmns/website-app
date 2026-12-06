import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../app/routes.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../app/shell.dart';
import '../../core/map/map_overlay.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../journey/journey_preferences.dart';
import '../journey/journey_request.dart';

/// Address of a point of the map, null when there is none nearby
final mapPlaceProvider = FutureProvider.autoDispose.family<PlaceResult?, LatLng>(
  (ref, position) => ref.mobilityApi.reverse(position.latitude, position.longitude),
);

/// Long press on the map: the point opens as a page of the panel (an object is a page, a sheet is for an action), the
/// map above framed on it, its pin where the finger was
void openMapPlace(BuildContext context, LatLng position) => context.push(Routes.place(position.latitude, position.longitude));

/// A point of the map: its address, and going there, leaving from there or the departures around
class MapPlaceScreen extends ConsumerWidget {
  const MapPlaceScreen({super.key, required this.position});

  final LatLng position;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final address = ref.watch(mapPlaceProvider(position));
    return MapOverlayScope(
      overlay: MapOverlay(
        pins: [
          MapPin(
            point: position,
            color: theme.colorScheme.error,
            icon: Icons.place,
            size: 30,
            label: address.value?.name ?? context.l10n.pointOnMap,
          ),
        ],
        fit: [position],
      ),
      child: ListView(
        controller: PanelScrollScope.of(context),
        padding: const EdgeInsets.fromLTRB(4, 8, 16, 24),
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IconButton(tooltip: context.l10n.back, icon: const Icon(Icons.arrow_back), onPressed: () => context.pop()),
              Expanded(child: MapPlaceSheet(position: position, onOpen: (location) => context.push(location))),
            ],
          ),
        ],
      ),
    );
  }
}

/// The address of a point and what to do from there, in [MapPlaceScreen]
class MapPlaceSheet extends ConsumerWidget {
  const MapPlaceSheet({super.key, required this.position, required this.onOpen});

  final LatLng position;

  /// Opens a location of the app
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final address = ref.watch(mapPlaceProvider(position));
    // Without address (none nearby, no network), the point keeps a plain name
    final name = address.isLoading ? null : address.value?.name ?? l10n.pointOnMap;
    final place = JourneyPlace.point(name: name ?? l10n.pointOnMap, lat: position.latitude, lon: position.longitude);
    String journey(JourneyRequest request) => Routes.journey(ref.read(journeyPreferencesProvider).apply(request));

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 4, 0, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The address, its town under it: `21 Rue Jeanne-d'Arc` / `Paris`
            Row(
              children: [
                IconBubble(Icons.location_on, color: theme.colorScheme.error, size: 40),
                const SizedBox(width: 12),
                Expanded(
                  child: name == null
                      ? const LinearProgressIndicator()
                      : switch (RegExp(r'^(.*) \(([^)]*)\)$').firstMatch(name)) {
                          final match? => Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(match.group(1)!, style: theme.textTheme.titleMedium),
                                Text(match.group(2)!, style: theme.textTheme.bodySmall),
                              ],
                            ),
                          _ => Text(name, style: theme.textTheme.titleMedium),
                        },
                ),
              ],
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  icon: const Icon(Icons.directions, size: 18),
                  label: Text(l10n.goThere),
                  onPressed: name == null
                      ? null
                      : () => onOpen(journey(JourneyRequest(from: const JourneyPlace.currentLocation(), to: place))),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.trip_origin, size: 18),
                  label: Text(l10n.leaveFromHere),
                  onPressed: name == null ? null : () => onOpen(journey(JourneyRequest(from: place))),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.departure_board, size: 18),
                  label: Text(l10n.departuresAround),
                  onPressed: name == null ? null : () => onOpen(Routes.around(position.latitude, position.longitude, place.name)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
