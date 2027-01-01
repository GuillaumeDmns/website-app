import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../app/routes.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../app/shell.dart';
import '../../core/map/map_overlay.dart';
import '../../app/theme.dart';
import '../../core/widgets/page_back_button.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../favorites/favorite_star.dart';
import '../journey/journey_labels.dart';
import '../journey/journey_preferences.dart';
import '../journey/journey_request.dart';
import '../search/search_screen.dart';

/// Address of a point of the map, null when there is none nearby
final mapPlaceProvider = FutureProvider.autoDispose.family<PlaceResult?, LatLng>(
  (ref, position) => ref.mobilityApi.reverse(position.latitude, position.longitude),
);

/// Long press on the map: the point opens as a page of the panel (an object is a page, a sheet is for an action), the
/// map above framed on it, its pin where the finger was
void openMapPlace(BuildContext context, LatLng position) => context.push(Routes.place(position.latitude, position.longitude));

/// A place found by the search (an address, a shop…) opens as the same page as a point of the map
void openPlace(BuildContext context, PlaceResult place) =>
    context.push(Routes.place(place.lat, place.lon, name: place.name, address: place.address, category: place.category));

/// A place's page, the one of every place (a point of the map, an address or a shop found by the search): its name, and
/// going there, leaving from there, the departures around, saving it ([PlaceActions], a Vélib station's page has them
/// too)
class MapPlaceScreen extends ConsumerWidget {
  const MapPlaceScreen({super.key, required this.position, this.name, this.address, this.category});

  final LatLng position;

  /// Known (a place of the search): no address asked for the point
  final String? name;

  /// A place's street, its kind (OpenStreetMap's tag value), as the search gave them
  final String? address;
  final String? category;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final reverse = name == null ? ref.watch(mapPlaceProvider(position)) : null;
    // Without address (none nearby, no network), the point keeps a plain name
    final shown = name ?? (reverse!.isLoading ? null : reverse.value?.name ?? context.l10n.pointOnMap);
    return MapOverlayScope(
      overlay: MapOverlay(
        pins: [
          MapPin(
            point: position,
            color: theme.colorScheme.error,
            icon: Icons.place,
            size: 30,
            label: shown ?? context.l10n.pointOnMap,
          ),
        ],
        fit: [position],
      ),
      child: ListView(
        controller: PanelScrollScope.of(context),
        padding: const EdgeInsets.fromLTRB(4, 8, 16, 24),
        children: [
          MapPlaceSheet(position: position, name: shown, address: address, category: category),
        ],
      ),
    );
  }
}

/// The name of a place and what to do from there, in [MapPlaceScreen]; [name] null while its address is asked
class MapPlaceSheet extends StatelessWidget {
  const MapPlaceSheet({super.key, required this.position, required this.name, this.address, this.category});

  final LatLng position;
  final String? name;
  final String? address;
  final String? category;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = this.name;
    // `21 Rue Jeanne-d'Arc` / `Paris`; a shop's street under its name
    final parts = name == null ? null : placeParts(name);
    final under = [?address, ?parts?.town].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 4, 0, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const PageBackButton(),
              IconBubble(placeCategoryIcon(category) ?? Icons.location_on, color: theme.colorScheme.error, size: 40),
              const SizedBox(width: 12),
              Expanded(
                child: parts == null
                    ? const LinearProgressIndicator()
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Semantics(header: true, child: Text(parts.name, style: theme.textTheme.titleMedium)),
                          if (under.isNotEmpty) Text(under, style: theme.textTheme.bodySmall),
                        ],
                      ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // From the page's edge, as on a Vélib station's: under the back button, the main action lost 48 dp
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: PlaceActions(
              place: name == null
                  ? null
                  : JourneyPlace.point(name: name, lat: position.latitude, lon: position.longitude),
            ),
          ),
        ],
      ),
    );
  }
}

/// What to do with a place, the same on each place's page: "Y aller", "Partir d'ici" (the arrival chosen at once),
/// "Départs autour" and "Enregistrer" (a saved place, as the home page's pills: "Enregistré" once it is one).
/// [place] null while its name is unknown: nothing can be done yet.
class PlaceActions extends ConsumerWidget {
  const PlaceActions({super.key, required this.place});

  final JourneyPlace? place;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final place = this.place;
    String journey(JourneyRequest request) => Routes.journey(ref.read(journeyPreferencesProvider).apply(request));
    final saved = place != null && watchSaved(ref, PlaceTarget(place));

    Future<void> leaveFromHere() async {
      // The journey from here, then its arrival chosen at once: the one thing left to say
      final router = GoRouter.of(context);
      final request = ref.read(journeyPreferencesProvider).apply(JourneyRequest(from: place));
      router.push(Routes.journey(request));
      final to = await router.push<JourneyPlace>(Routes.pickPlace(currentL10n.journeyTo));
      if (to != null) {
        router.replace(Routes.journey(request.copyWith(to: to)));
      }
    }

    return Wrap(
      spacing: 8,
      // The pills' touch bands (48 dp) already keep their lines apart
      runSpacing: 4,
      children: [
        FilledButton.icon(
          icon: const Icon(Icons.directions, size: 18),
          label: Text(l10n.goThere),
          onPressed: place == null
              ? null
              : () => context.push(journey(JourneyRequest(from: const JourneyPlace.currentLocation(), to: place))),
        ),
        OutlinedButton.icon(
          icon: const Icon(Icons.trip_origin, size: 18),
          label: Text(l10n.leaveFromHere),
          onPressed: place == null ? null : leaveFromHere,
        ),
        OutlinedButton.icon(
          icon: const Icon(Icons.departure_board, size: 18),
          label: Text(l10n.departuresAround),
          onPressed: place == null ? null : () => context.push(Routes.around(place.lat!, place.lon!, place.name)),
        ),
        // The star of every favorite (Q4): saves the place, or takes it out
        OutlinedButton.icon(
          icon: Icon(saved ? Icons.star : Icons.star_border, size: 18, color: saved ? context.colors.warning : null),
          label: Text(saved ? l10n.placeAlreadySaved : l10n.savePlaceShort),
          onPressed: place == null ? null : () => toggleFavorite(context, ref, PlaceTarget(place)),
        ),
      ],
    );
  }
}
