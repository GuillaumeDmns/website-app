import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/map/map_overlay.dart';
import '../../core/map/map_view.dart';
import '../../core/utils/colors.dart';
import '../../core/utils/geo.dart';
import '../../core/utils/mode_kind.dart';

/// From how close the home map draws the bus lines, in meters per logical pixel: a few streets on the screen
/// (MapLibre's zoom 15.5 around Paris). Further out their hundreds of lines hide the town.
const busPathsMetersPerPixel = 2.5;

/// The grid the box of bus lines snaps to, in degrees: moves inside its cells ask nothing new
const _busGrid = 0.02;

/// The widest box of bus lines the backend answers, in degrees
const _maxBusBox = 0.1;

/// The bus lines' box for a [MapView]: the part of the map shown, a little wider, snapped out to [_busGrid]; null
/// further out than [busPathsMetersPerPixel], or on a screen too wide for the backend's box
({double minLat, double minLon, double maxLat, double maxLon})? busPathsQuery(MapView? view) {
  if (view == null || view.metersPerPixel > busPathsMetersPerPixel) {
    return null;
  }
  final area = visibleArea(view, margin: 0.1);
  final dLat = area.halfHeight / metersPerDegree;
  final dLon = area.halfWidth / (metersPerDegree * math.cos(area.center.latitude * math.pi / 180));
  double down(double value) => (value / _busGrid).floorToDouble() * _busGrid;
  double up(double value) => (value / _busGrid).ceilToDouble() * _busGrid;
  double round(double value) => (value * 1e5).roundToDouble() / 1e5;
  final box = (
    minLat: round(down(area.center.latitude - dLat)),
    minLon: round(down(area.center.longitude - dLon)),
    maxLat: round(up(area.center.latitude + dLat)),
    maxLon: round(up(area.center.longitude + dLon)),
  );
  if (box.maxLat - box.minLat > _maxBusBox + 1e-9 || box.maxLon - box.minLon > _maxBusBox + 1e-9) {
    return null;
  }
  return box;
}

/// A line's paths as the map draws them, in its color (buses thinner), with its kind for the map's filter
typedef KindLine = ({ModeKind kind, NetworkLine line});

/// [paths] as the map draws them: beside the lines sharing a stretch ([LinePaths.offsets])
KindLine networkLine(LinePaths paths) {
  final kind = ModeKind.of(paths.line.mode);
  return (
    kind: kind,
    line: NetworkLine(
      id: paths.line.id,
      color: parseHexColor(paths.line.color, Colors.grey.shade600),
      lines: [for (final path in paths.paths) shapePoints(path)],
      offsets: paths.offsets,
      local: kind == ModeKind.bus,
      weight: switch (kind) {
        ModeKind.metro || ModeKind.train => 1,
        ModeKind.tram => 0.8,
        ModeKind.bus || ModeKind.bikes => 0.6,
      },
    ),
  );
}

/// Every metro, RER, train, tram and cable car line of the network: asked once (from the GTFS: no real-time quota),
/// kept while the app runs
final guidedLinePathsProvider = FutureProvider<List<KindLine>>((ref) async {
  final paths = await ref.watch(linePathsProvider.future);
  return [for (final line in paths) networkLine(line)];
});

/// The same as the backend gives them, asked once: where the lines run, to find the one the user is on
/// (`lineFinderProvider`)
final linePathsProvider = FutureProvider<List<LinePaths>>((ref) => ref.mobilityApi.guidedLinePaths());

/// The bus lines of the part of the map shown, close up only ([busPathsQuery]); the previous ones stay while the next
/// are fetched
final busLinePathsProvider = FutureProvider.autoDispose<List<KindLine>>((ref) async {
  final query = ref.watch(mapViewProvider.select(busPathsQuery));
  if (query == null) {
    return const [];
  }
  final paths = await ref.mobilityApi.busLinePaths(query.minLat, query.minLon, query.maxLat, query.maxLon);
  return [for (final line in paths) networkLine(line)];
});

/// The lines of the home map, but those of the kinds [hidden]: the guided ones, and the buses close up
(List<KindLine> guided, List<KindLine> buses) homeLines(WidgetRef ref, Set<ModeKind> hidden) => (
      ref.watch(guidedLinePathsProvider).value ?? const <KindLine>[],
      hidden.contains(ModeKind.bus) ? const <KindLine>[] : ref.watch(busLinePathsProvider).value ?? const <KindLine>[],
    );

/// The lines the home map draws under its stops, those of the kinds shown: the buses (close up) under the trams, the
/// trams under the metro and the trains (the backend's order: metro, trains, trams, buses)
List<NetworkLine> homeNetwork(List<KindLine> guided, List<KindLine> buses, Set<ModeKind> hidden) {
  int rank(ModeKind kind) => switch (kind) {
        ModeKind.bus || ModeKind.bikes => 0,
        ModeKind.tram => 1,
        ModeKind.metro => 2,
        ModeKind.train => 3,
      };
  final shown = [
    for (final line in [...buses, ...guided])
      if (!hidden.contains(line.kind)) line,
  ];
  // Stable: each kind keeps the backend's order
  return [for (final line in _byRank(shown, rank)) line.line];
}

/// [lines] by [rank], those of the same rank in their order
List<KindLine> _byRank(List<KindLine> lines, int Function(ModeKind kind) rank) {
  final indexed = [for (final (index, line) in lines.indexed) (index: index, line: line)]
    ..sort((a, b) {
      final byRank = rank(a.line.kind).compareTo(rank(b.line.kind));
      return byRank != 0 ? byRank : a.index.compareTo(b.index);
    });
  return [for (final entry in indexed) entry.line];
}
