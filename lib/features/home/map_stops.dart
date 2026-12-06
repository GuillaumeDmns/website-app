import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import '../../app/routes.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/map/map_overlay.dart';
import '../../core/map/map_view.dart';
import '../../core/widgets/line_badge.dart';
import '../traffic/disruption_widgets.dart';

/// From how close the map shows the stops of the part it shows, in meters per logical pixel: a part of the town on the
/// screen, where they show as dots ([PinZoom.stopDotZoom], MapLibre's zoom 13 around Paris, 6.3 m). Further out they
/// would cover the map.
const mapStopsMetersPerPixel = 6.6;

/// Stops asked for the map at most (the backend's limit): those closest to the middle of the part shown when it has
/// more, about 950 in the middle of Paris on a 1920 px wide window at [mapStopsMetersPerPixel]
const mapStopsLimit = 1500;

/// How much more than the part of the map shown its stops are asked for, on each side (a fraction of its width and
/// height): a small move shows stops already there
const mapStopsMargin = 0.1;

/// The farthest the box of stops goes from its middle, meters: very wide screens (the backend refuses a box over
/// half a degree)
const _maxHalfSide = 15000.0;

/// The stops to ask for a [MapView]: the box of the part of the map the user sees (above the panel), [mapStopsMargin]
/// wider on each side. Its middle is rounded to about 100 m and its sides to the next 100 m (100 m more for the
/// rounded middle): small moves of the map ask nothing new. Null when the map shows too much for them, or isn't known
/// yet.
({double minLat, double minLon, double maxLat, double maxLon})? mapStopsQuery(MapView? view) {
  if (view == null || view.metersPerPixel > mapStopsMetersPerPixel) {
    return null;
  }
  final area = visibleArea(view, margin: mapStopsMargin);
  double round(double value, int digits) {
    final factor = math.pow(10, digits);
    return (value * factor).roundToDouble() / factor;
  }
  double side(double meters) => math.min(((meters / 100).ceil() + 1) * 100.0, _maxHalfSide);
  final lat = round(area.center.latitude, 3);
  final lon = round(area.center.longitude, 3);
  final dLat = side(area.halfHeight) / metersPerDegree;
  final dLon = side(area.halfWidth) / (metersPerDegree * math.cos(lat * math.pi / 180));
  return (
    minLat: round(lat - dLat, 5),
    minLon: round(lon - dLon, 5),
    maxLat: round(lat + dLat, 5),
    maxLon: round(lon + dLon, 5),
  );
}

/// The stop areas of the part of the map shown ([mapStopsQuery]), with their lines, once it is close enough
/// ([mapStopsMetersPerPixel]); none further out (and the map hides those it has as soon as it zooms out: [PinZoom]).
/// From the GTFS only (`/api/v2/stops`): no real-time quota. While the stops of a new view are fetched, the previous
/// ones stay (the provider keeps its last value): the markers don't blink as the map moves.
final mapStopsProvider = FutureProvider.autoDispose<List<StopAreaSummary>>((ref) async {
  final query = ref.watch(mapViewProvider.select(mapStopsQuery));
  if (query == null) {
    return const [];
  }
  return ref.mobilityApi.stopsInBox(query.minLat, query.minLon, query.maxLat, query.maxLon, limit: mapStopsLimit);
});

/// Every station of the network's metro, trains and trams, with those lines only (`/api/v2/stations`, from the GTFS:
/// no real-time quota): asked once, kept while the app runs, like the lines' paths. The map shows those of the metro
/// and the trains from further out than the stops of the part it shows ([PinZoom.station]).
final stationsProvider = FutureProvider<List<StopAreaSummary>>((ref) => ref.mobilityApi.stations());

/// The pictograms of the [stations] of the trains, then of the metro, from further out than the stops
/// ([PinZoom.station], [PinZoom.metroStation]),
/// their lines among [shows]; a tap opens the station. The stops of the part shown take over from [PinZoom.stopDotZoom].
List<MapPin> stationPins(BuildContext context, Iterable<StopAreaSummary> stations, {bool Function(TransportMode mode)? shows}) => [
      for (final station in stations)
        if (stationKindOf(station.lines.where((line) => shows == null || shows(line.mode)).toList()) case final kind?
            when kind != StationKind.stop)
          MapPin(
            point: LatLng(station.lat, station.lon),
            color: StopMarker.box,
            label: station.name,
            onTap: () => context.push(Routes.stop(station.id)),
            zoom: kind == StationKind.metro ? PinZoom.metroStation : PinZoom.station,
            childSize: StationDot.box,
            image: 'stop-dot-${kind.name}',
            child: StationDot(kind: kind),
          ),
    ];

/// The stop of [departures] for its marker: with the lines of its departures when it comes without its own
StopAreaSummary markerStop(StopDepartures departures) => departures.stop.lines.isNotEmpty
    ? departures.stop
    : departures.stop.copyWith(lines: [for (final line in departures.lines) line.line]);

/// The lines a stop's marker shows, the heaviest modes first (trains, metro, tram, bus, night bus), then by name
List<LineSummary> markerLines(Iterable<LineSummary> lines) {
  int rank(TransportMode mode) => switch (mode) {
    TransportMode.rer || TransportMode.transilien || TransportMode.ter => 0,
    TransportMode.metro => 1,
    TransportMode.tram => 2,
    TransportMode.bus => 3,
    TransportMode.noctilien => 4,
  };
  final unique = {for (final line in lines) line.id.isEmpty ? '${line.mode.name}-${line.name}' : line.id: line}.values.toList();
  return unique
    ..sort((a, b) {
      final byMode = rank(a.mode).compareTo(rank(b.mode));
      if (byMode != 0) {
        return byMode;
      }
      final (nameA, nameB) = (a.name ?? '', b.name ?? '');
      final (numberA, numberB) = (int.tryParse(nameA), int.tryParse(nameB));
      return numberA != null && numberB != null ? numberA.compareTo(numberB) : nameA.compareTo(nameB);
    });
}

/// The pins of [stops] on the map, its lines among [shows] (every line by default; a stop without any of them is left
/// out), a tap opening the stop: progressively, as the map zooms in ([PinZoom]), nothing from far out, a dot
/// ([StopDot]) from a part of the town on the screen, its marker with its lines from a neighbourhood. A stop given
/// twice has one dot and one marker; the last ones are drawn on top. [severities] marks the interrupted lines. On the
/// page of the stop [opened], its own marker shows at every zoom and opens nothing, the others take its place (going
/// back leaves the stops, not through each one looked at).
List<MapPin> stopPins(
  BuildContext context,
  Iterable<StopAreaSummary> stops, {
  bool Function(TransportMode mode)? shows,
  Map<String, DisruptionSeverity> severities = const {},
  String? opened,
}) {
  final scheme = Theme.of(context).colorScheme;
  // Per stop, its dot then its marker
  final pins = <String, List<MapPin>>{};
  for (final stop in stops) {
    final lines = markerLines(stop.lines.where((line) => shows == null || shows(line.mode)));
    if (lines.isEmpty && (shows != null || stop.lines.isNotEmpty)) {
      continue;
    }
    final point = LatLng(stop.lat, stop.lon);
    final open = stop.id == opened
        ? null
        : () => opened == null ? context.push(Routes.stop(stop.id)) : context.pushReplacement(Routes.stop(stop.id));
    // Drawn again last: on top
    pins.remove(stop.id);
    final isOpened = stop.id == opened;
    // From afar, by its rank (the opened stop keeps its marker at every zoom): a station of the metro or the trains its
    // pictogram, a tram stop a dot, a bus stop nothing (close up only, with its lines): one point each looked alike
    final kind = stationKindOf(lines.isEmpty ? stop.lines : lines);
    final dot = isOpened || kind == null
        ? null
        : MapPin(
            point: point,
            color: StopMarker.box,
            label: stop.name,
            onTap: open,
            zoom: PinZoom.stopDot,
            childSize: kind == StationKind.stop ? StopDot.box : StationDot.box,
            image: 'stop-dot-${kind.name}',
            child: kind == StationKind.stop ? const StopDot() : StationDot(kind: kind),
          );
    final zoom = isOpened ? PinZoom.any : PinZoom.stopLines;
    if (lines.isEmpty) {
      // Its lines unknown: a plain dot
      pins[stop.id] = [
        ?dot,
        MapPin(point: point, color: scheme.primary, icon: Icons.directions_transit, size: 22, label: stop.name, onTap: open, zoom: zoom),
      ];
      continue;
    }
    final shown = lines.take(StopMarker.maxLines).toList();
    final more = lines.length - shown.length;
    final interrupted = {for (final line in shown) if (severities[line.id] == DisruptionSeverity.blocking) line.id};
    pins[stop.id] = [
      ?dot,
      MapPin(
        point: point,
        color: scheme.primary,
        label: stop.name,
        onTap: open,
        above: true,
        zoom: zoom,
        childSize: StopMarker.sizeOf(shown, more),
        // The same look for the same lines, whatever the stop
        image: 'stop-${shown.map((line) => '${line.mode.name}:${line.name}:${line.color}${interrupted.contains(line.id) ? '!' : ''}').join(',')}+$more',
        child: StopMarker(lines: shown, more: more, interrupted: interrupted),
      ),
    ];
  }
  return pins.values.expand((stop) => stop).toList();
}

/// A stop on the map: its lines' badges in a dark box pointing at it, `+2` for those it has no room for, a red mark
/// on an interrupted line. Dark in both themes: the map stays light.
class StopMarker extends StatelessWidget {
  const StopMarker({super.key, required this.lines, this.more = 0, this.interrupted = const {}});

  final List<LineSummary> lines;

  /// Lines left out
  final int more;

  /// Ids of the lines whose traffic is interrupted
  final Set<String> interrupted;

  /// Badges at most, the heaviest modes first ([markerLines])
  static const maxLines = 3;

  static const _badge = 18.0;
  static const _pointer = 6.0;
  /// Dark in both themes: the map stays light
  static const box = Color(0xFF101215);

  /// The box a marker of [lines] is drawn in, its point at the bottom center
  static Size sizeOf(List<LineSummary> lines, int more) {
    double width(LineSummary line) => switch (line.mode) {
      TransportMode.metro || TransportMode.rer || TransportMode.transilien || TransportMode.ter => _badge,
      // Up to four characters (`N122`, `T3a`)
      TransportMode.tram || TransportMode.bus || TransportMode.noctilien => _badge * 1.75,
    };
    final badges = lines.fold(0.0, (sum, line) => sum + width(line)) + (lines.length - 1) * 3;
    // Room for the red mark over the last badge's corner
    // `+2`, `+27` (Châtelet): 9 px a digit
    return Size(badges + (more > 0 ? 13 + 9 * '$more'.length : 0) + 12, _badge + 6 + _pointer + 4);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: box,
            borderRadius: BorderRadius.circular(8),
            boxShadow: const [BoxShadow(color: Color(0x59000000), blurRadius: 3, offset: Offset(0, 1))],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (index, line) in lines.indexed) ...[
                if (index > 0) const SizedBox(width: 3),
                WithSeverity(
                  severity: interrupted.contains(line.id) ? DisruptionSeverity.blocking : null,
                  dotSize: 11,
                  child: LineBadge(line, size: _badge),
                ),
              ],
              if (more > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 4, right: 2),
                  child: Text(
                    '+$more',
                    style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600, height: 1),
                  ),
                ),
            ],
          ),
        ),
        CustomPaint(size: const Size(10, _pointer), painter: _PointerPainter()),
      ],
    );
  }
}

/// What a stop is seen as from afar ([PinZoom.stopDot]): a station of the trains (RER, Transilien, TER) or of the metro
/// with its pictogram, a tram stop as a dot; a bus stop not at all (close up only)
enum StationKind { train, metro, stop }

/// How a stop of [lines] shows from afar, its heaviest mode's ([StationKind]); null for a bus stop (shown close only).
/// A stop whose lines aren't known keeps a dot.
StationKind? stationKindOf(List<LineSummary> lines) {
  if (lines.isEmpty) {
    return StationKind.stop;
  }
  final modes = {for (final line in lines) line.mode};
  if (modes.any((mode) => mode.isRail)) {
    return StationKind.train;
  }
  if (modes.contains(TransportMode.metro)) {
    return StationKind.metro;
  }
  return modes.contains(TransportMode.tram) ? StationKind.stop : null;
}

/// A station seen from afar ([PinZoom.stopDot]): its mode's pictogram, white on a disc as dark as a stop's marker,
/// ringed with white, larger than a stop's dot (a station is no bus pole)
class StationDot extends StatelessWidget {
  const StationDot({super.key, required this.kind});

  final StationKind kind;

  /// The disc's diameter, its white ring included
  static const size = 17.0;

  /// The box it is drawn in: room around it to tap it
  static const box = Size.square(24);

  @override
  Widget build(BuildContext context) => Center(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: StopMarker.box,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 1.5),
            boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 2)],
          ),
          child: Icon(kind == StationKind.metro ? Icons.subway : Icons.train, size: 10, color: Colors.white),
        ),
      );
}

/// A stop seen from afar, before its lines show ([PinZoom.stopDot]): a small dot as dark as its marker's box, ringed
/// in white to stand out on the map's streets, in the middle of a box wider than it, to tap it
class StopDot extends StatelessWidget {
  const StopDot({super.key});

  /// The dot's diameter, its white ring included
  static const size = 9.0;

  /// The box it is drawn in: room around the dot to tap it
  static const box = Size.square(20);

  @override
  Widget build(BuildContext context) => Center(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: StopMarker.box,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 1.5),
            boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 2)],
          ),
        ),
      );
}

/// The marker's point, under its box
class _PointerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width / 2, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = StopMarker.box);
  }

  @override
  bool shouldRepaint(_PointerPainter oldDelegate) => false;
}
