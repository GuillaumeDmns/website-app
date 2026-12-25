import 'dart:convert';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:maplibre/maplibre.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/core/map/maplibre_overlay.dart';

void main() {
  const points = [LatLng(48.8584, 2.3470), LatLng(48.8611, 2.3372)];

  test('a path whose lines move in the same look keeps its layers, its lines changed in place', () {
    // GO on board: the ride faded up to the user, its color ahead, then the walk out
    MapPath done(double along) => MapPath(points: [points.first, LatLng(48.8590, 2.3470 - along)], color: const Color(0x4DFFCD00), width: 6);
    MapPath ahead(double along) => MapPath(points: [LatLng(48.8590, 2.3470 - along), points.last], color: const Color(0xFFFFCD00), width: 6);
    const walk = MapPath(points: points, color: Color(0xFF3C4654), dotted: true);
    String changes(List<MapPath> shown, List<MapPath> next) => pathChanges(shown, next).toString();

    // The user moved on: both parts of the ride move in place, nothing drawn again, the walk untouched
    expect(changes([done(0.001), ahead(0.001), walk], [done(0.002), ahead(0.002), walk]), (kept: 3, moved: [0, 1]).toString());
    // Nothing moved
    expect(changes([done(0.001), ahead(0.001), walk], [done(0.001), ahead(0.001), walk]), (kept: 3, moved: <int>[]).toString());
    // Off the ride, the walk going on: from the first path in another look, drawn again in order
    expect(changes([done(0.001), ahead(0.001), walk], [done(0.001), walk]), (kept: 1, moved: <int>[]).toString());
    // One path more at the end: the others kept, it added
    expect(changes([done(0.001)], [done(0.002), walk]), (kept: 1, moved: [0]).toString());
  });

  test('a walk is round dots on the map itself, nothing under them', () {
    final layers = mapLibrePathLayers(const MapPath(points: points, color: Color(0xFF3C4654), dotted: true));

    final dots = layers.single;
    expect(dots.layout, containsPair('line-cap', 'round'));
    // Dashes of no length: only their round ends, as wide as the line, one every two widths
    expect(dots.paint, containsPair('line-dasharray', [0, 2]));
    expect(dots.paint, containsPair('line-color', styleColor(const Color(0xFF3C4654))));
  });

  test('a ride is solid, on a light edge as faded as it', () {
    final faded = const Color(0xFFFFCD00).withValues(alpha: 0.3);
    final layers = mapLibrePathLayers(MapPath(points: points, color: faded, width: 6));

    expect(layers, hasLength(2));
    final [edge, line] = layers;
    expect(edge.paint, containsPair('line-color', styleColor(Colors.white.withValues(alpha: faded.a))));
    expect(edge.paint, containsPair('line-width', 9));
    expect(line.paint, containsPair('line-color', styleColor(faded)));
    expect(line.paint.containsKey('line-dasharray'), isFalse);
  });

  test("a line's branches are one path: every edge under every line, rounded where they meet", () {
    const branch = [LatLng(48.8584, 2.3470), LatLng(48.8500, 2.3300)];
    final path = MapPath(points: points, parts: const [branch], color: const Color(0xFFFFCD00), width: 6);

    final lines = (jsonDecode(pathGeoJson(path)) as Map<String, dynamic>)['features'] as List<dynamic>;
    expect(lines, hasLength(2));
    // One layer for the edges, one for the lines: none drawn over another one's
    final [edge, line] = mapLibrePathLayers(path);
    expect(edge.layout, containsPair('line-join', 'round'));
    expect(line.layout, containsPair('line-cap', 'round'));
    expect(path.sameAs(MapPath(points: points, parts: const [branch], color: const Color(0xFFFFCD00), width: 6)), isTrue);
    expect(path.sameAs(MapPath(points: points, color: const Color(0xFFFFCD00), width: 6)), isFalse);
  });

  test('pins as the map draws them: their image once there, a callout standing on its place, turned ones apart', () {
    const at = LatLng(48.8584, 2.3470);
    final pins = [
      const MapPin(point: at, color: Color(0xFF0A8F4E), label: 'Châtelet'),
      const MapPin(point: at, color: Color(0xFF0A8F4E), above: true, image: 'callout-Rue Cantin', child: SizedBox()),
      const MapPin(point: at, color: Color(0xFF1F2933), rotation: 90, image: 'vehicle-pointer', child: SizedBox()),
      const MapPin(point: at, color: Color(0xFF0A8F4E), image: 'not-drawn-yet', child: SizedBox()),
      const MapPin(point: at, color: Color(0xFF233A7E), closeUp: true, image: 'access-3', child: SizedBox()),
      const MapPin(point: at, color: Color(0xFF101215), zoom: PinZoom.stopDot, image: 'stop-dot', child: SizedBox(), opacity: 0.25),
    ];
    final data = jsonDecode(pinsGeoJson(pins, image: (pin) => pinImageName(pin, Colors.white), ready: (id) => id != 'not-drawn-yet'))
        as Map<String, Object?>;
    final features = [for (final feature in data['features']! as List) (feature as Map)['properties'] as Map];

    // Not there yet: left out until its image is on the map; the others keep their place in the list
    expect([for (final feature in features) feature['pin']], [0, 1, 2, 4, 5]);
    expect(features[0]['image'], startsWith('dot-'));
    expect(features[0]['anchor'], 'center');
    // A callout by its bottom, its arrow's tip on the place
    expect(features[1]['anchor'], 'bottom');
    expect(features[2], containsPair('rotate', 90));
    expect(features[2]['turned'], isTrue);
    expect(features[0]['turned'], isFalse);
    // A station's way in or out, for the layer shown close up only
    expect(features[3]['closeUp'], isTrue);
    expect(features[0]['closeUp'], isFalse);
    // Faded, or shown fully by default
    expect(features[4]['opacity'], 0.25);
    expect(features[0]['opacity'], 1);
    // For the layer of the zooms it shows at
    expect(features[0]['zoom'], 'any');
    expect(features[4]['zoom'], 'stopDot');
    expect((data['features']! as List).first, containsPair('geometry', {'type': 'Point', 'coordinates': [2.3470, 48.8584]}));
  });

  test('the pins moving on their own where they are at the time, turned the way they go, their callout upright', () {
    const at = LatLng(48.8584, 2.3470);
    final now = DateTime.utc(2026, 12, 15, 8);
    final motion = _Motion((point: const LatLng(48.86, 2.35), heading: 75.04));
    final pins = [
      MapPin(point: at, color: const Color(0xFF1F2933), rotation: 90, image: 'vehicle', motion: motion, child: const SizedBox()),
      MapPin(point: at, color: const Color(0xFF101215), above: true, image: 'callout', motion: motion, child: const SizedBox()),
      MapPin(point: at, color: const Color(0xFF1F2933), rotation: 90, image: 'nowhere', motion: _Motion(null), child: const SizedBox()),
    ];
    final data = jsonDecode(movingGeoJson(pins, now, image: (pin) => pin.image!, ready: (_) => true)) as Map<String, Object?>;
    final features = [for (final feature in data['features']! as List) feature as Map];
    Map properties(int index) => features[index]['properties'] as Map;

    expect(features[0]['geometry'], {'type': 'Point', 'coordinates': [2.35, 48.86]});
    expect(properties(0), containsPair('rotate', 75.0));
    expect(properties(0)['turned'], isTrue);
    expect(features[1]['geometry'], {'type': 'Point', 'coordinates': [2.35, 48.86]});
    expect(properties(1)['turned'], isFalse);
    expect(properties(1)['anchor'], 'bottom');
    // Nowhere on its motion: where the overlay put it
    expect(features[2]['geometry'], {'type': 'Point', 'coordinates': [2.3470, 48.8584]});
    expect(properties(2), containsPair('rotate', 90));
    // Told apart from the others when tapped
    expect([for (var i = 0; i < 3; i++) properties(i)['moving']], [true, true, true]);
    expect([for (var i = 0; i < 3; i++) properties(i)['pin']], [0, 1, 2]);
  });

  test('the map moves what moves as it goes half a pixel, waits for a departure while all stand, then for nothing', () {
    final now = DateTime.utc(2026, 12, 15, 8);
    expect(MapMotion.wait(12.7, 48.85, 14, now: now), MapMotion.delay(12.7, 48.85, 14));
    expect(MapMotion.wait(0, 48.85, 14, wake: now.add(const Duration(seconds: 12)), now: now), const Duration(seconds: 12));
    expect(MapMotion.wait(0, 48.85, 14, wake: now, now: now), MapMotion.fastest);
    expect(MapMotion.wait(0, 48.85, 14, wake: now.add(const Duration(hours: 1)), now: now), MapMotion.idle);
    expect(MapMotion.wait(0, 48.85, 14, now: now), isNull);
  });

  test('the pins are sent to the map only when they change', () {
    const at = LatLng(48.8584, 2.3470);
    const station = MapPin(point: at, color: Color(0xFF101215), zoom: PinZoom.station, image: 'station', child: SizedBox());
    MapPin bikes(int count) => MapPin(point: at, color: const Color(0xFF0A8F4E), image: 'bikes-$count', child: const SizedBox());
    final set = PinSet('source');
    final ready = <String>{'station', 'bikes-1'};
    String? send(List<MapPin> pins, {bool again = false}) {
      set.take(pins, again: again);
      return set.changed((pin) => pin.image!, ready.contains);
    }

    final one = bikes(1);
    expect(send([station, one]), contains('bikes-1'));
    expect(set.complete, isTrue);
    // The same ones in another list, or others that look the same: nothing
    expect(send([station, one]), isNull);
    expect(send([station, bikes(1)]), isNull);
    // One without its image yet: the others meanwhile, then it once it is drawn
    expect(send([station, bikes(2)]), isNot(contains('bikes')));
    expect(set.complete, isFalse);
    ready.add('bikes-2');
    expect(set.changed((pin) => pin.image!, ready.contains), contains('bikes-2'));
    expect(set.changed((pin) => pin.image!, ready.contains), isNull);
  });

  test("a dot's image is named after its look, the same look the same image", () {
    const pin = MapPin(point: LatLng(48.8584, 2.3470), color: Color(0xFF0A8F4E), icon: Icons.directions_transit, size: 22);
    expect(pinImageName(pin, Colors.white), pinImageName(pin, Colors.white));
    expect(pinImageName(pin, Colors.white), isNot(pinImageName(pin, Colors.black)));
    expect(pinImageName(const MapPin(point: LatLng(0, 0), color: Colors.red, image: 'badge', child: SizedBox()), Colors.white), 'badge');
  });

  test('the user dot, its heading lying under it, the circle of its accuracy doubled at each zoom level', () {
    const at = LatLng(60, 2);
    final user = jsonDecode(userGeoJson(at, dot: 'dot', heading: 30, cone: 'cone')) as Map<String, Object?>;
    final kinds = [for (final feature in user['features']! as List) ((feature as Map)['properties'] as Map)['kind']];
    expect(kinds, ['heading', 'dot']);
    // Nothing until the dot's image is there
    expect((jsonDecode(userGeoJson(at, heading: 30, cone: 'cone')) as Map)['features'], hasLength(1));
    expect((jsonDecode(userGeoJson(null, dot: 'dot')) as Map)['features'], isEmpty);

    final circle = jsonDecode(accuracyGeoJson(at, 30)) as Map<String, Object?>;
    final r0 = (((circle['features']! as List).single as Map)['properties'] as Map)['r0'] as num;
    // MapLibre at zoom 18, 60° north: 30 m are 201 px
    expect(r0 * math.pow(2, 18), closeTo(201, 0.5));
    expect((jsonDecode(accuracyGeoJson(at, null)) as Map)['features'], isEmpty);
  });

  test(
      "the overlay's layers from the bottom: the network, the circle, the close-up pins, the stops' dots, the Vélib "
      "stations, the pins, the turned pins (a line's vehicles, over its stops), the stops' lines, the heading, the dot; "
      "those moving on their own with the pins of their kind", () {
    // The network's lines at the bottom, under the paths (added over it, under the accuracy's circle)
    final all = overlayStyleLayers();
    expect([for (final layer in all.take(2)) layer.id], [MapLibreOverlay.localNetworkLayer, MapLibreOverlay.networkLayer]);
    expect((all.first.toJson()['paint']! as Map)['line-color'], ['get', 'color']);
    final layers = all.skip(2).toList();
    Map<String, Object?> layout(StyleLayer layer) => layer.toJson()['layout']! as Map<String, Object?>;
    expect([for (final layer in layers) layer.id], [
      MapLibreOverlay.accuracyLayer,
      MapLibreOverlay.closeUpPinsLayer,
      MapLibreOverlay.metroStationsLayer,
      MapLibreOverlay.stationsLayer,
      MapLibreOverlay.stopDotsLayer,
      MapLibreOverlay.closePinsLayer,
      MapLibreOverlay.pinsLayer,
      MapLibreOverlay.movingPinsLayer,
      MapLibreOverlay.turnedPinsLayer,
      MapLibreOverlay.movingTurnedLayer,
      MapLibreOverlay.stopLinesLayer,
      MapLibreOverlay.headingLayer,
      MapLibreOverlay.userLayer,
    ]);
    // A station's ways in and out from a few streets on the screen; the other pins at any zoom, apart from them
    final closeUp = layers[1] as SymbolStyleLayer;
    expect(closeUp.minZoom, MapPin.closeUpZoom);
    expect(closeUp.filter.toString(), contains('closeUp'));
    expect((layers[6] as SymbolStyleLayer).minZoom, 0);
    expect(layers[6].filter.toString(), contains('closeUp'));
    // The network's stations from a town on the screen until the stops show, alone, the metro's closer
    final metro = layers[2] as SymbolStyleLayer;
    expect((metro.minZoom, metro.maxZoom), (PinZoom.metroStationZoom, PinZoom.stopDotZoom));
    final stations = layers[3] as SymbolStyleLayer;
    expect((stations.minZoom, stations.maxZoom), (PinZoom.stationZoom, PinZoom.stopDotZoom));
    expect(stations.filter.toString(), contains('station'));
    // Apart from the other pins, which change under them every minute
    expect([for (final layer in layers) if (layer.toJson()['source'] == MapLibreOverlay.stationsSource) layer.id],
        [MapLibreOverlay.metroStationsLayer, MapLibreOverlay.stationsLayer]);
    // The stops, by the map itself as it zooms: their dots from a part of the town until their lines show, nothing
    // further out
    final dots = layers[4] as SymbolStyleLayer;
    expect((dots.minZoom, dots.maxZoom), (PinZoom.stopDotZoom, PinZoom.stopLinesZoom));
    expect(dots.filter.toString(), contains('stopDot'));
    final lines = layers[10] as SymbolStyleLayer;
    expect((lines.minZoom, lines.maxZoom), (PinZoom.stopLinesZoom, 24));
    expect(lines.filter.toString(), contains('stopLines'));
    // The Vélib stations around from a neighbourhood on the screen, under the stops' lines
    final close = layers[5] as SymbolStyleLayer;
    expect((close.minZoom, close.maxZoom), (PinZoom.stopLinesZoom, 24));
    expect(close.filter.toString(), contains('close'));
    expect(layers[6].filter.toString(), contains('any'));
    expect(layers[8], isA<SymbolStyleLayer>());
    expect(layout(layers[8]), containsPair('icon-rotation-alignment', 'map'));
    // The vehicles smaller further out, where a whole line is on the screen
    expect(layout(layers[8]), containsPair('icon-size', turnedPinSize));
    // The pins moving on their own from a source of their own, sent alone as they move: a vehicle's callout over the
    // pins, the vehicles over the turned ones
    expect([for (final layer in layers) if (layer.toJson()['source'] == MapLibreOverlay.movingSource) layer.id],
        [MapLibreOverlay.movingPinsLayer, MapLibreOverlay.movingTurnedLayer]);
    expect(layout(layers[7]), containsPair('icon-rotation-alignment', 'viewport'));
    expect(layout(layers[9]), containsPair('icon-rotation-alignment', 'map'));
    expect(layout(layers[9]), containsPair('icon-size', turnedPinSize));
    expect(layout(layers[6]), containsPair('icon-rotation-alignment', 'viewport'));
    // Images made at the screen's density and the map told so: shown at their size, no icon-size
    expect(layout(layers[6]).containsKey('icon-size'), isFalse);
    expect(layout(layers[6]), containsPair('icon-allow-overlap', true));
    // The heading lies on the map; the circle too
    expect(layout(layers[11]), containsPair('icon-pitch-alignment', 'map'));
    expect(layers[0].toJson()['paint'], containsPair('circle-pitch-alignment', 'map'));
  });

  test('the network as one feature a line, its color and weight', () {
    final data = jsonDecode(networkGeoJson([
      const NetworkLine(id: 'C01371', color: Color(0xFFFFCD00), lines: [
        [LatLng(48.85, 2.34), LatLng(48.86, 2.35)],
        [LatLng(48.86, 2.35), LatLng(48.87, 2.36)],
      ]),
      const NetworkLine(id: 'empty', color: Color(0xFF000000), lines: []),
      const NetworkLine(id: 'C02000', color: Color(0xFF82C8E6), weight: 0.6, lines: [
        [LatLng(48.85, 2.34), LatLng(48.85, 2.36)],
      ]),
    ])) as Map<String, Object?>;
    final features = [for (final feature in data['features']! as List) feature as Map];

    expect(features, hasLength(2));
    expect((features[0]['geometry'] as Map)['type'], 'MultiLineString');
    expect((features[0]['geometry'] as Map)['coordinates'], [
      [[2.34, 48.85], [2.35, 48.86]],
      [[2.35, 48.86], [2.36, 48.87]],
    ]);
    expect(features[0]['properties'], {'id': 'C01371', 'color': 'rgba(255, 205, 0, 1.000)', 'weight': 1, 'offset': 0});
    expect((features[1]['properties'] as Map)['weight'], 0.6);
  });

  test('the parts of a line sharing a stretch with others a feature of their own, with their offset', () {
    final data = jsonDecode(networkGeoJson([
      const NetworkLine(id: 'C01742', color: Color(0xFFEB2132), offsets: [-0.5, 0, -0.5], lines: [
        // Châtelet - Gare de Lyon beside the RER D, its branches alone, then Nation - Vincennes beside another line
        [LatLng(48.8584, 2.347), LatLng(48.8443, 2.373)],
        [LatLng(48.8443, 2.373), LatLng(48.8474, 2.4334)],
        [LatLng(48.8474, 2.4334), LatLng(48.8432, 2.4878)],
      ]),
      // A line without offsets (an older backend): where it runs
      const NetworkLine(id: 'C01371', color: Color(0xFFFFCD00), lines: [
        [LatLng(48.8584, 2.347), LatLng(48.8484, 2.3959)],
      ]),
    ])) as Map<String, Object?>;
    final features = [for (final feature in data['features']! as List) feature as Map];

    expect([for (final feature in features) ((feature['properties'] as Map)['id'], (feature['properties'] as Map)['offset'])],
        [('C01742', -0.5), ('C01742', 0), ('C01371', 0)]);
    expect((features[0]['geometry'] as Map)['coordinates'], hasLength(2));
  });

  test('the network is sent to the map once: another page or a kind crossed out only hides lines', () {
    const metro = NetworkLine(id: 'C01371', color: Color(0xFFFFCD00), lines: []);
    const train = NetworkLine(id: 'C01742', color: Color(0xFFEB2132), lines: []);
    const tram = NetworkLine(id: 'C01389', color: Color(0xFF0055A4), lines: []);
    final part = NetworkPart();

    expect(part.show(const []), isNull);
    var change = part.show([metro, train])!;
    expect(change.sent, [metro, train]);
    expect(change.ids, null);
    // The same lines in another list
    expect(part.show([metro, train]), isNull);
    // A page without the network, then back, then a kind crossed out: nothing sent
    change = part.show(const [])!;
    expect(change.sent, null);
    expect(change.ids, isEmpty);
    change = part.show([metro, train])!;
    expect(change.sent, null);
    expect(change.ids, null);
    change = part.show([train])!;
    expect(change.sent, null);
    expect(change.ids, ['C01742']);
    // One it doesn't have: the lines shown now
    change = part.show([metro, tram])!;
    expect(change.sent, [metro, tram]);
    expect(change.ids, null);
  });

  test("the network's layer shows every line, some of them, or none", () {
    Map<String, Object?> layer(List<String>? ids) => networkStyleLayer('network', 'source', ids: ids).toJson();

    expect(layer(null), isNot(contains('filter')));
    expect(layer(['C01371'])['filter'], ['in', ['get', 'id'], ['literal', ['C01371']]]);
    expect((layer(['C01371'])['layout']! as Map)['visibility'], isNot('none'));
    expect((layer(const [])['layout']! as Map)['visibility'], 'none');
  });

  test("the network's offsets follow its widths, zoom by zoom", () {
    // ['interpolate', ['linear'], ['zoom'], zoom, value, zoom, value…]
    List<Object> zooms(List<Object> expression) => [for (var i = 3; i < expression.length; i += 2) expression[i]];
    List<Object> values(List<Object> expression) => [for (var i = 4; i < expression.length; i += 2) expression[i]];

    expect(zooms(networkLineOffset), zooms(networkLineWidth));
    // ['*', width, ['get', 'weight']] and ['*', ['get', 'offset'], width, ['get', 'weight']]
    expect([for (final value in values(networkLineOffset)) (value as List)[2]], [for (final value in values(networkLineWidth)) (value as List)[1]]);
  });
}

/// A motion standing at [place]
class _Motion implements PinMotion {
  _Motion(this.place);

  final ({LatLng point, double heading})? place;

  @override
  ({LatLng point, double heading})? at(DateTime time) => place;

  @override
  double speedAt(DateTime time) => 0;

  @override
  DateTime? movesAfter(DateTime time) => null;
}
