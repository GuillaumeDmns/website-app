import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../app/routes.dart';
import '../../app/theme.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/map/map_overlay.dart';
import '../../core/utils/refresh.dart';
import '../../core/utils/time_format.dart';
import '../../l10n/l10n.dart';
import '../map_place/map_place_sheet.dart';
import '../journey/journey_request.dart';
import '../../core/widgets/ui.dart';

typedef BikeKey = ({double lat, double lon, int radius, int limit});

/// Vélib stations around a position, closest first, refreshed every minute while shown (the open data's pace)
final nearbyBikesProvider = FutureProvider.autoDispose.family<List<BikeStation>, BikeKey>((ref, key) async {
  ref.refreshEvery(const Duration(seconds: 60));
  return ref.mobilityApi.bikesNearby(key.lat, key.lon, radius: key.radius, limit: key.limit);
});

/// Vélib green under white text, on the map mostly: dark enough to read the bikes left in the sun (5.1:1), as the bike
/// rides drawn there. In the pages, [AppColors.bike]
const velibColor = Color(0xFF2E7D32);

/// Map pins of Vélib stations: the bikes available, faded when none can be taken; at the zooms of [zoom] (those around,
/// on the home map, close only: [PinZoom.close]); a tap opens a station's page, but the one [opened]
List<MapPin> bikeStationPins(BuildContext context, List<BikeStation> stations, {PinZoom zoom = PinZoom.any, String? opened}) => [
      for (final station in stations)
        MapPin(
          point: LatLng(station.lat, station.lon),
          color: velibColor,
          label: context.l10n.bikePinLabel(station.name, station.bikes),
          childSize: const Size(44, 24),
          onTap: station.id == opened ? null : () => openBikeStation(context, station),
          image: 'bike-${station.renting && station.bikes > 0}-${station.bikes}',
          zoom: zoom,
          child: _BikePin(station: station),
        ),
    ];

class _BikePin extends StatelessWidget {
  const _BikePin({required this.station});

  final BikeStation station;

  @override
  Widget build(BuildContext context) {
    final available = station.renting && station.bikes > 0;
    return Opacity(
      opacity: available ? 1 : 0.55,
      child: Container(
        decoration: BoxDecoration(
          color: available ? velibColor : Colors.grey.shade600,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white, width: 1.5),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 5),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.pedal_bike, size: 13, color: Colors.white),
            const SizedBox(width: 2),
            Text('${station.bikes}', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}

/// Mechanical and electric bikes, free docks
class BikeCounts extends StatelessWidget {
  const BikeCounts({super.key, required this.station, this.bikes = true, this.docks = true});

  final BikeStation station;
  final bool bikes;
  final bool docks;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    Widget count(IconData icon, int value, String tooltip, Color color) => Tooltip(
          message: tooltip,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: value > 0 ? color : muted),
              const SizedBox(width: 3),
              Text('$value', style: TextStyle(fontWeight: FontWeight.w600, color: value > 0 ? null : muted)),
            ],
          ),
        );

    if (!station.renting && !station.returning) {
      return Text(context.l10n.bikeStationClosed, style: TextStyle(color: Theme.of(context).colorScheme.error));
    }
    return Wrap(
      spacing: 12,
      children: [
        if (bikes) ...[
          count(Icons.pedal_bike, station.mechanical, context.l10n.bikesMechanical, context.colors.bike),
          count(Icons.electric_bike, station.electric, context.l10n.bikesElectric, context.colors.electricBike),
        ],
        if (docks) count(Icons.local_parking, station.docks, context.l10n.bikeDocksFree, context.colors.docks),
      ],
    );
  }
}

/// A station: name, distance, availability
class BikeStationTile extends StatelessWidget {
  const BikeStationTile({super.key, required this.station, this.onTap});

  final BikeStation station;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const CircleAvatar(backgroundColor: velibColor, foregroundColor: Colors.white, child: Icon(Icons.pedal_bike)),
      title: Text(station.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Padding(padding: const EdgeInsets.only(top: 2), child: BikeCounts(station: station)),
      trailing: station.distance == null ? null : WalkingDistance(meters: station.distance!),
      onTap: onTap ?? () => openBikeStation(context, station),
    );
  }
}

/// Vélib stations around a position, the closest first
class NearbyBikesSection extends ConsumerWidget {
  const NearbyBikesSection({super.key, required this.bikeKey});

  final BikeKey bikeKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stations = ref.watch(nearbyBikesProvider(bikeKey)).value ?? const <BikeStation>[];
    if (stations.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle('Vélib'),
        Card(
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: Column(children: [for (final station in stations.take(3)) BikeStationTile(station: station)]),
          ),
        ),
      ],
    );
  }
}

/// Opens [station] as a page of the panel, like a stop: the map above framed on it (an object is a page, a sheet is
/// for an action)
void openBikeStation(BuildContext context, BikeStation station) => context.push(Routes.bikeStation(station), extra: station);

/// What a station page shows: its bikes and free docks in three figures, whether it rents and takes bikes back, when
/// it said so, and "Y aller"
class BikeStationDetails extends ConsumerWidget {
  const BikeStationDetails({super.key, required this.station});

  final BikeStation station;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BikeFigures(station: station),
        if (!station.renting || !station.returning)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              !station.renting && !station.returning
                  ? context.l10n.bikeStationClosed
                  : !station.renting
                      ? context.l10n.bikeNoRenting
                      : context.l10n.bikeNoReturning,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        if (station.reportedAt != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(context.l10n.updatedAt(formatClock(station.reportedAt!)),
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
        const SizedBox(height: 16),
        // What a place's page offers, a station being one
        PlaceActions(
          place: JourneyPlace.point(name: context.l10n.bikeStationNamed(station.name), lat: station.lat, lon: station.lon),
        ),
      ],
    );
  }
}

/// A station's bikes and free docks in three figures read at a glance: side by side at one height, or one per row where
/// a third of the width would cut "mécaniques" (a small screen, a large text)
class BikeFigures extends StatelessWidget {
  const BikeFigures({super.key, required this.station});

  final BikeStation station;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final row = constraints.maxWidth < scaledWidth(context, 300);
          final counts = [
            for (final (icon, color, value, label) in [
              (Icons.pedal_bike, context.colors.bike, station.mechanical, context.l10n.bikesMechanicalCount(station.mechanical)),
              (Icons.electric_bike, context.colors.electricBike, station.electric, context.l10n.bikesElectricCount(station.electric)),
              (Icons.local_parking, context.colors.docks, station.docks, context.l10n.bikeDocksCount(station.docks)),
            ])
              _SheetCount(icon: icon, color: color, value: value, label: label, row: row),
          ];
          return row
              ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 8, children: counts)
              : IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: [for (final count in counts) Expanded(child: count)],
                  ),
                );
        },
      );
}

/// A figure of the station page: its icon, the number in large, what it counts, one under the other or in a [row]
class _SheetCount extends StatelessWidget {
  const _SheetCount({required this.icon, required this.color, required this.value, required this.label, this.row = false});

  final IconData icon;
  final Color color;
  final int value;
  final String label;
  final bool row;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final icon = Icon(this.icon, size: 22, color: value > 0 ? color : context.colors.muted);
    final figure = Text('$value', style: theme.textTheme.headlineSmall?.copyWith(fontSize: 28, height: 1.1, color: value > 0 ? null : context.colors.muted));
    final counted = Text(label, style: theme.textTheme.bodySmall?.copyWith(fontSize: 12, height: 1.3));
    return Container(
      padding: row ? const EdgeInsets.symmetric(horizontal: 12, vertical: 8) : const EdgeInsets.all(12),
      // A card like the others' on the page, whose grey the figures' was
      decoration: BoxDecoration(color: context.colors.card, borderRadius: BorderRadius.circular(14)),
      child: row
          ? Row(spacing: 10, children: [icon, figure, Expanded(child: counted)])
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [icon, const SizedBox(height: 6), figure, counted]),
    );
  }
}
