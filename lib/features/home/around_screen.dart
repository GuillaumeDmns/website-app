import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../core/api/models.dart';
import '../../core/map/map_overlay.dart';
import '../../l10n/l10n.dart';
import '../favorites/favorite_widgets.dart';
import '../favorites/favorites_controller.dart';
import '../journey/journey_preferences.dart';
import '../journey/journey_request.dart';
import 'map_stops.dart';
import 'nearby_departures.dart';

/// Departures around a searched address or place
class AroundScreen extends ConsumerWidget {
  const AroundScreen({super.key, required this.position, required this.name});

  final LatLng position;
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = nearbyKey(position);
    final stops = ref.watch(nearbyDeparturesProvider(key)).value ?? const <StopDepartures>[];
    final theme = Theme.of(context);

    return MapOverlayScope(
      overlay: MapOverlay(
        pins: [
          MapPin(point: position, color: theme.colorScheme.error, icon: Icons.place, size: 26, label: name),
          ...stopPins(context, [for (final departures in stops.reversed) markerStop(departures)]),
        ],
        // The point and the stops listed under it, the closest three: what the page is about, on the map
        fit: [
          position,
          for (final departures in stops.take(3)) LatLng(markerStop(departures).lat, markerStop(departures).lon),
        ],
      ),
      child: ListView(
        controller: PanelScrollScope.of(context),
        padding: const EdgeInsets.fromLTRB(4, 8, 16, 24),
        children: [
          Row(
            children: [
              IconButton(tooltip: context.l10n.back, icon: const Icon(Icons.arrow_back), onPressed: () => context.pop()),
              Expanded(
                child: Text(name, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
              ),
              IconButton(
                tooltip: context.l10n.savePlace,
                icon: const Icon(Icons.bookmark_add_outlined),
                onPressed: () => runFavoriteAction(
                  context,
                  () => ref.read(favoritesProvider.notifier).savePlace(
                        FavoriteKind.place,
                        JourneyPlace.point(name: name, lat: position.latitude, lon: position.longitude),
                      ),
                  success: context.l10n.placeSaved,
                ),
              ),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
                icon: const Icon(Icons.directions, size: 18),
                label: Text(context.l10n.goThere),
                onPressed: () => context.push(Routes.journey(ref.read(journeyPreferencesProvider).apply(JourneyRequest(
                  from: const JourneyPlace.currentLocation(),
                  to: JourneyPlace.point(name: name, lat: position.latitude, lon: position.longitude),
                )))),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 0, 12),
            child: Text(context.l10n.departuresNearby, style: theme.textTheme.titleSmall),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: NearbyDeparturesList(position: key),
          ),
        ],
      ),
    );
  }
}
