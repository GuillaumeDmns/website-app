import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../app/shell.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/map/map_overlay.dart';
import '../../core/utils/refresh.dart';
import '../../core/widgets/async_view.dart';
import '../../l10n/l10n.dart';
import 'bike_widgets.dart';

typedef BikeStationKey = ({String id, double lat, double lon});

/// A Vélib station as it is now: asked among the stations around its place (the backend has no request for one
/// station), refreshed every minute while shown (the open data's pace); null when gone
final bikeStationProvider = FutureProvider.autoDispose.family<BikeStation?, BikeStationKey>((ref, key) async {
  ref.refreshEvery(const Duration(seconds: 60));
  final around = await ref.mobilityApi.bikesNearby(key.lat, key.lon, radius: 100, limit: 10);
  return around.where((station) => station.id == key.id).firstOrNull;
});

/// A Vélib station, a page of the panel like a stop's (an object is a page, a sheet is for an action): the map above
/// framed on it, its name, its bikes and free docks, "Y aller". [initial] (the station tapped) shows at once, the live
/// counts replacing it as they come.
class BikeStationScreen extends ConsumerWidget {
  const BikeStationScreen({super.key, required this.id, required this.position, required this.name, this.initial});

  final String id;
  final LatLng position;
  final String name;
  final BikeStation? initial;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final live = ref.watch(bikeStationProvider((id: id, lat: position.latitude, lon: position.longitude)));
    final station = live.value ?? initial;

    return MapOverlayScope(
      overlay: MapOverlay(
        pins: [
          if (station != null)
            ...bikeStationPins(context, [station], opened: id)
          else
            MapPin(point: position, color: velibColor, icon: Icons.pedal_bike, size: 26, label: name),
        ],
        fit: [position],
      ),
      child: ListView(
        controller: PanelScrollScope.of(context),
        padding: const EdgeInsets.fromLTRB(4, 8, 16, 24),
        children: [
          Row(
            children: [
              IconButton(tooltip: context.l10n.back, icon: const Icon(Icons.arrow_back), onPressed: () => context.pop()),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(context.l10n.bikeStation, style: theme.textTheme.labelLarge?.copyWith(fontSize: 13, color: velibColor)),
                    Text(station?.name ?? name, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: station != null
                ? BikeStationDetails(station: station)
                : AsyncView<BikeStation?>(
                    value: live,
                    onRetry: () => ref.invalidate(bikeStationProvider((id: id, lat: position.latitude, lon: position.longitude))),
                    data: (_) => Text(context.l10n.bikeStationClosed, style: TextStyle(color: theme.colorScheme.error)),
                  ),
          ),
        ],
      ),
    );
  }
}
