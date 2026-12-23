import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/utils/refresh.dart';
import '../favorites/favorites_controller.dart';
import '../home/nearby_departures.dart';

/// Traffic state of the main lines and of every disrupted line, refreshed every minute while shown, as IDFM publishes it
final trafficProvider = FutureProvider.autoDispose<List<LineTraffic>>((ref) async {
  ref.refreshEvery(const Duration(minutes: 1));
  return ref.mobilityApi.traffic();
});

/// Worst active disruption of each disrupted line; empty while loading or on error (the traffic is a bonus there)
final lineSeveritiesProvider = Provider.autoDispose<Map<String, DisruptionSeverity>>((ref) {
  final traffic = ref.watch(trafficProvider).value ?? const <LineTraffic>[];
  return {
    for (final line in traffic)
      if (line.severity != null) line.line.id: line.severity!,
  };
});

/// Ids of the lines whose only trouble is works ([LineTraffic.works]): said "Travaux", with their own sign, wherever the
/// line is marked, as on the traffic page
final lineWorksProvider = Provider.autoDispose<Set<String>>((ref) {
  final traffic = ref.watch(trafficProvider).value ?? const <LineTraffic>[];
  return {for (final line in traffic) if (line.works) line.line.id};
});

/// What touches a line or a stop, asked again while its page stays open: with its departures or its vehicles, never on
/// its own (they were as the page opened, whatever came meanwhile)
const _openPage = Duration(minutes: 2);

final lineDisruptionsProvider = FutureProvider.autoDispose.family<List<Disruption>, String>((ref, lineId) {
  ref.refreshEvery(_openPage);
  return ref.mobilityApi.lineDisruptions(lineId);
});

final stopDisruptionsProvider = FutureProvider.autoDispose.family<List<Disruption>, String>((ref, stopAreaId) {
  ref.refreshEvery(_openPage);
  return ref.mobilityApi.stopDisruptions(stopAreaId);
});

/// Stop areas a line doesn't serve now (from its blocking disruptions), none when unknown
final lineClosedStopsProvider = FutureProvider.autoDispose.family<Set<String>, String>((ref, lineId) async {
  ref.refreshEvery(_openPage);
  return (await ref.mobilityApi.lineClosedStops(lineId)).toSet();
});

/// Lines that don't stop at a stop area now
final stopClosedLinesProvider = FutureProvider.autoDispose.family<Set<String>, String>((ref, stopAreaId) async {
  ref.refreshEvery(_openPage);
  return (await ref.mobilityApi.stopClosedLines(stopAreaId)).toSet();
});

/// The lines of the stop areas within [nearbyRadius] of the user, from the GTFS (`/api/v2/stops`, the map's own request:
/// no real-time quota); null while the user's position is unknown. The position rounded to 100 m: small moves don't
/// ask again.
final aroundLinesProvider = FutureProvider.autoDispose<Set<String>?>((ref) async {
  final key = ref.watch(userLocationProvider.select((location) => location.value == null ? null : nearbyKey(location.value!)));
  if (key == null) {
    return null;
  }
  const metersPerDegree = 111320.0;
  final dLat = nearbyRadius / metersPerDegree;
  final dLon = nearbyRadius / (metersPerDegree * math.cos(key.lat * math.pi / 180));
  final stops = await ref.mobilityApi.stopsInBox(key.lat - dLat, key.lon - dLon, key.lat + dLat, key.lon + dLon, limit: 100);
  final center = LatLng(key.lat, key.lon);
  const distance = Distance();
  return {
    for (final stop in stops)
      if (distance.as(LengthUnit.Meter, center, LatLng(stop.lat, stop.lon)) <= nearbyRadius)
        for (final line in stop.lines) line.id,
  };
});

/// The user's lines: those they saved and those of their saved stops
final myLinesProvider = Provider.autoDispose<Set<String>>((ref) {
  final favorites = ref.watch(favoritesProvider).value ?? const <Favorite>[];
  return {
    for (final favorite in favorites) ...[
      ?favorite.line?.id,
      for (final line in favorite.stop?.lines ?? const <LineSummary>[]) line.id,
    ],
  };
});

/// Which bus lines the traffic page lists: those around the user, the user's, or all of them
enum BusFilter { around, mine, all }

/// The filter the user chose for the traffic page's bus lines, kept while the app runs; null until they choose one
/// ([busFilterOf] then picks it)
class BusFilterController extends Notifier<BusFilter?> {
  @override
  BusFilter? build() => null;

  void choose(BusFilter filter) => state = filter;
}

final busFilterProvider = NotifierProvider<BusFilterController, BusFilter?>(BusFilterController.new);

/// The filter shown: the one chosen, else around the user when they are located, else their lines when they have
/// some, else all of them; never around an unknown position
BusFilter busFilterOf({BusFilter? chosen, required bool located, required bool hasLines}) {
  final otherwise = hasLines ? BusFilter.mine : BusFilter.all;
  final filter = chosen ?? (located ? BusFilter.around : otherwise);
  return filter == BusFilter.around && !located ? otherwise : filter;
}
