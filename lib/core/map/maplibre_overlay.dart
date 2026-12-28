import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:maplibre/maplibre.dart';

import 'map_overlay.dart';
import 'map_pins.dart';

/// What the MapLibre map draws of an overlay as layers of its own over its style: the paths, the pins, the user dot
/// and how sure its position is. Drawn by the map, they move with it, where Flutter widgets over the map are placed
/// once it has moved, a frame or more behind (they trailed it as it panned). Pins and the dot keep their looks: each
/// look is drawn once from its widget into an image the map draws (`MapPin.image`).
///
/// From the bottom: the network's lines, the paths, the circle of accuracy, the pins shown close up only (a station's ways in and out), the
/// pins turned with the map (a vehicle's pointer), the stops' dots from afar, the upright pins, the stops' markers with
/// their lines, the user's heading lying on the map, the user dot. The pins moving on their own ([MapPin.motion]: a
/// line's vehicles, their callout) are a source of their own, moved by [moveMoving] as often as they move on the screen
/// without the others being sent again; drawn with the pins of their kind.
class MapLibreOverlay {
  MapLibreOverlay(this._style, {required this.theme, required this.pixelRatio}) {
    _run(() async {
      for (final source in [localNetworkSource, networkSource, accuracySource, stationsSource, pinsSource, movingSource, userSource]) {
        await _style.sources.add(GeoJsonSource.data(id: source, data: const GeoJsonData.text(_empty)));
      }
      for (final layer in overlayStyleLayers()) {
        await _style.layers.add(layer);
      }
    });
  }

  /// The buses of the part of the map shown ([NetworkLine.local]), apart from the network's lines, which stay as they
  /// are: they change as the map moves close up
  static const localNetworkSource = 'overlay-network-local';
  static const networkSource = 'overlay-network';
  static const accuracySource = 'overlay-accuracy';

  /// The network's stations seen from further out, a thousand of them, apart from the other pins: they never change,
  /// and the map would work them out again at each change of one of those (the Vélib stations' bikes, every minute)
  static const stationsSource = 'overlay-stations';
  static const pinsSource = 'overlay-pins';

  /// The pins moving on their own, sent again at each of their steps: a few of them (a line's vehicles), apart from
  /// the others (a line's stops), which stay as they are
  static const movingSource = 'overlay-moving';
  static const userSource = 'overlay-user';

  static const localNetworkLayer = 'overlay-network-local';
  static const networkLayer = 'overlay-network';
  static const accuracyLayer = 'overlay-accuracy';
  static const closeUpPinsLayer = 'overlay-pins-close-up';
  static const turnedPinsLayer = 'overlay-pins-turned';
  static const stationsLayer = 'overlay-pins-stations';
  static const metroStationsLayer = 'overlay-pins-metro-stations';
  static const stopDotsLayer = 'overlay-pins-stop-dots';
  static const closePinsLayer = 'overlay-pins-close';
  static const pinsLayer = 'overlay-pins';
  static const movingPinsLayer = 'overlay-moving-pins';
  static const movingTurnedLayer = 'overlay-moving-turned';
  static const stopLinesLayer = 'overlay-pins-stop-lines';
  static const headingLayer = 'overlay-user-heading';
  static const userLayer = 'overlay-user';

  /// Images kept on the map beyond those shown: older unused ones are removed past this
  static const keptImages = 200;

  static const _empty = '{"type":"FeatureCollection","features":[]}';

  final StyleController _style;
  /// The screen's density, the images' (made at it for sharpness)
  final double pixelRatio;
  /// What the pins are drawn with (their colors, a dot's surface ring)
  ThemeData theme;
  bool _disposed = false;

  /// The map's changes, one after the other in the order asked (a path's layers under the overlay's, a source before
  /// its layers)
  Future<void> _queue = Future.value();

  void _run(Future<void> Function() change) {
    _queue = _queue.then((_) => _disposed ? null : change()).catchError((Object e) => debugPrint('Map overlay: $e'));
  }

  void dispose() => _disposed = true;

  // Paths

  final _paths = <({MapPath path, String id, int layers})>[];
  var _pathCount = 0;
  List<MapPath>? _pathsShown;

  /// Shows [paths], the first one at the bottom: those in the same look from the start keep their layers, their lines
  /// moved in place when they changed (see [pathChanges]); the others are drawn again in order
  void showPaths(List<MapPath> paths) {
    // Shown again at each step of the compass: the very same ones most of the time
    if (identical(paths, _pathsShown)) {
      return;
    }
    _pathsShown = paths;
    final (:kept, :moved) = pathChanges([for (final shown in _paths) shown.path], paths);
    for (final index in moved) {
      final (path: _, :id, :layers) = _paths[index];
      _paths[index] = (path: paths[index], id: id, layers: layers);
      final data = pathGeoJson(paths[index]);
      _run(() => _style.sources.updateGeoJsonData(id, GeoJsonData.text(data)));
    }
    if (kept == paths.length && kept == _paths.length) {
      return;
    }
    final gone = _paths.sublist(kept);
    _paths.removeRange(kept, _paths.length);
    final added = [
      for (final path in paths.skip(kept)) (path: path, id: 'overlay-path-${_pathCount++}', layers: mapLibrePathLayers(path)),
    ];
    _paths.addAll([for (final next in added) (path: next.path, id: next.id, layers: next.layers.length)]);
    _run(() async {
      for (final old in gone) {
        for (var index = 0; index < old.layers; index++) {
          await _style.layers.remove('${old.id}-$index');
        }
        await _style.sources.remove(old.id);
      }
      for (final next in added) {
        await _style.sources.add(GeoJsonSource.data(id: next.id, data: GeoJsonData.text(pathGeoJson(next.path))));
        for (final (index, layer) in next.layers.indexed) {
          await _style.layers.add(
            StyleLayer.fromJson({
              'id': '${next.id}-$index',
              'type': 'line',
              'source': next.id,
              'layout': layer.layout,
              'paint': layer.paint,
            }),
            belowLayerId: accuracyLayer,
          );
        }
      }
    });
  }

  // Network

  var _network = const <NetworkLine>[];

  final _wholeNetwork = NetworkPart();
  final _localNetwork = NetworkPart();

  /// Shows the network's [lines], sent to the map once ([NetworkPart]): the whole network is large, and every page but
  /// the home shows none
  void showNetwork(List<NetworkLine> lines) {
    if (identical(lines, _network)) {
      return;
    }
    _network = lines;
    _showPart(_wholeNetwork, [for (final line in lines) if (!line.local) line], networkSource, networkLayer);
    _showPart(_localNetwork, [for (final line in lines) if (line.local) line], localNetworkSource, localNetworkLayer);
  }

  void _showPart(NetworkPart part, List<NetworkLine> lines, String source, String layer) {
    final change = part.show(lines);
    if (change == null) {
      return;
    }
    final (:sent, :ids) = change;
    _run(() async {
      if (sent != null) {
        // Written off the screen's thread (the web has only that one)
        await _style.sources.updateGeoJsonData(source, GeoJsonData.text(await compute(networkGeoJson, sent)));
      }
      _style.layers[layer]?.updateFrom(networkStyleLayer(layer, source, ids: ids));
    });
  }

  // Images

  /// Images on the map, and being drawn
  final _images = <String>{};
  final _drawing = <String>{};

  /// The name of an image on the map: its look in the theme's brightness (a dot is ringed with the surface color)
  String _imageId(String look) => '${theme.brightness.name}/$look';

  /// Draws [build] into the image [id] unless it is there or on its way; the overlay is shown again once it is there
  void _draw(String id, Size size, Widget Function() build) {
    if (_images.contains(id) || _drawing.contains(id)) {
      return;
    }
    _drawing.add(id);
    final theme = this.theme;
    unawaited(() async {
      try {
        await _style.addImageFromWidget(
          id: id,
          widget: Theme(
            data: theme,
            child: Material(
              type: MaterialType.transparency,
              child: SizedBox.fromSize(size: size, child: Center(child: build())),
            ),
          ),
          // Made at the screen's density, shown at their size (the map is told their pixel ratio)
          logicalSize: size,
          imageSize: size * pixelRatio,
        );
        _images.add(id);
      } catch (e) {
        debugPrint('Map image $id not drawn: $e');
      } finally {
        _drawing.remove(id);
      }
      _showSoon();
    }());
  }

  bool _showScheduled = false;

  /// Images came: the pins and the dot waiting for them are shown, once for all of them
  void _showSoon() {
    if (_showScheduled || _disposed) {
      return;
    }
    _showScheduled = true;
    scheduleMicrotask(() {
      _showScheduled = false;
      _pushPins();
      movingChanged = true;
      _pushUser();
      _prune();
      onMovingChanged?.call();
    });
  }

  /// Past [keptImages], the images nothing shows any more are taken off the map
  void _prune() {
    if (_images.length <= keptImages) {
      return;
    }
    final used = {for (final pin in _pins) _imageId(pinImageName(pin, _outline)), _imageId(_dot), _imageId(_heading)};
    final unused = _images.difference(used).toList();
    _images.removeAll(unused);
    _run(() async {
      for (final id in unused) {
        await _style.removeImage(id);
      }
    });
  }

  // Pins

  List<MapPin> _pins = const [];
  Color _outline = Colors.white;

  /// The pins of [stationsSource], and those of [pinsSource]
  final _stationPins = PinSet(stationsSource);
  final _otherPins = PinSet(pinsSource);

  /// Shows [pins], the last ones on top, dots ringed with [outline]; those moving on their own as [moveMoving] says
  void showPins(List<MapPin> pins, {required Color outline, required ThemeData theme}) {
    final look = outline == _outline && theme.brightness == this.theme.brightness;
    // Shown again at each step of the compass: the very same ones most of the time, all there
    if (look && identical(pins, _pins) && _stationPins.complete && _otherPins.complete) {
      return;
    }
    _pins = pins;
    _outline = outline;
    this.theme = theme;
    _stationPins.take([for (final pin in pins) if (pin.motion == null && _isStation(pin)) pin], again: !look);
    _otherPins.take([for (final pin in pins) if (pin.motion == null && !_isStation(pin)) pin], again: !look);
    _takeMoving([for (final pin in pins) if (pin.motion != null) pin], again: !look);
    for (final pin in pins) {
      _draw(_imageId(pinImageName(pin, outline)), PinView.boxOf(pin), () => PinView.marker(pin, outline));
    }
    _pushPins();
  }

  static bool _isStation(MapPin pin) => pin.zoom == PinZoom.station || pin.zoom == PinZoom.metroStation;

  void _pushPins() {
    for (final set in [_stationPins, _otherPins]) {
      final data = set.changed((pin) => _imageId(pinImageName(pin, _outline)), _images.contains);
      if (data != null) {
        _run(() => _style.sources.updateGeoJsonData(set.source, GeoJsonData.text(data)));
      }
    }
  }

  /// The pin under [screenPoint] that can be tapped, the one drawn on top
  Future<MapPin?> tappedPin(MapController controller, Offset screenPoint) async {
    final (stations, others, moving) = (_stationPins.pins, _otherPins.pins, _moving);
    final features = await controller.queryRenderedFeatures(
      QueryGeometry.point(screenPoint),
      layerIds: const [
        pinsLayer, turnedPinsLayer, movingPinsLayer, movingTurnedLayer, closeUpPinsLayer, metroStationsLayer, stationsLayer,
        stopDotsLayer, closePinsLayer, stopLinesLayer,
      ],
    );
    MapPin? tapped;
    var top = -1;
    for (final feature in features) {
      // The stations under the others, the moving ones over them
      final moves = feature.properties['moving'] == true;
      final station =
          !moves && (feature.properties['zoom'] == PinZoom.station.name || feature.properties['zoom'] == PinZoom.metroStation.name);
      final pins = moves ? moving : station ? stations : others;
      final under = moves ? stations.length + others.length : station ? 0 : stations.length;
      final index = switch (feature.properties['pin']) {
        final num value => value.toInt(),
        final String value => int.tryParse(value),
        _ => null,
      };
      if (index != null && index < pins.length && under + index > top && pins[index].onTap != null) {
        top = under + index;
        tapped = pins[index];
      }
    }
    return tapped;
  }

  // Pins moving on their own

  List<MapPin> _moving = const [];
  String? _movingShown;

  /// The pins moving on their own changed other than by moving (others, another look): to be sent at once
  bool movingChanged = false;

  /// Told when [movingChanged] comes from the images drawn meanwhile
  void Function()? onMovingChanged;

  /// Some pins move on their own
  bool get moves => _moving.isNotEmpty;

  void _takeMoving(List<MapPin> pins, {required bool again}) {
    bool sameLook(MapPin a, MapPin b) =>
        identical(a.motion, b.motion) &&
        pinImageName(a, _outline) == pinImageName(b, _outline) &&
        a.above == b.above &&
        (a.rotation == null) == (b.rotation == null) &&
        a.opacity == b.opacity;
    final same = !again && pins.length == _moving.length && Iterable<int>.generate(pins.length).every((i) => sameLook(pins[i], _moving[i]));
    _moving = pins;
    if (!same) {
      movingChanged = true;
    }
    _fadeLabels(pins.isEmpty);
  }

  /// The map's labels fade in and out as they are placed again, which a source's change has it do: 300 ms of frames
  /// after each one, all the time with pins moving on their own (measured on the web: the map drawn on every frame of
  /// the screen). Off while they move, each of their steps is a single frame; the labels of the map then show and
  /// hide at once.
  bool _fading = true;

  void _fadeLabels(bool fade) {
    if (fade == _fading) {
      return;
    }
    _fading = fade;
    _run(() => _style.setPlacementTransitions(enabled: fade));
  }

  /// Puts the pins moving on their own where they are at [now] (sent to the map only when that changes what it draws),
  /// and says when to do it again ([MapMotion]): once the fastest of them has gone half a pixel at the camera's zoom,
  /// when the first of them leaves while they all stand, never while they stand for good
  Duration? moveMoving(DateTime now) {
    movingChanged = false;
    final data = movingGeoJson(_moving, now, image: (pin) => _imageId(pinImageName(pin, _outline)), ready: _images.contains);
    if (data != _movingShown) {
      _movingShown = data;
      _run(() => _style.sources.updateGeoJsonData(movingSource, GeoJsonData.text(data)));
    }
    var fastest = 0.0;
    DateTime? wake;
    for (final pin in _moving) {
      final motion = pin.motion!;
      fastest = math.max(fastest, motion.speedAt(now));
      final moves = motion.movesAfter(now);
      if (moves != null && (wake == null || moves.isBefore(wake))) {
        wake = moves;
      }
    }
    return _moving.isEmpty ? null : MapMotion.wait(fastest, _moving.first.point.latitude, _zoom, wake: wake, now: now);
  }

  // The user

  static const _dot = 'user-dot';
  static const _heading = 'user-heading';

  LatLng? _user;
  double? _accuracy;
  double? _userHeading;
  double _zoom = 0;
  String? _userShown;
  String? _accuracyShown;

  /// Shows the user dot at [position], its [heading] (degrees from north) when known, and the circle of its
  /// [accuracy] (meters) when wider than the dot's halo at [zoom]
  void showUser(LatLng? position, {double? accuracy, double? heading, required double zoom}) {
    _user = position;
    _accuracy = accuracy;
    _userHeading = heading;
    _zoom = zoom;
    if (position != null) {
      _draw(_imageId(_dot), UserDot.size, () => const UserDot());
      if (heading != null) {
        _draw(_imageId(_heading), UserDot.size, () => const HeadingCone());
      }
    }
    _pushUser();
  }

  /// The camera moved: the circle of accuracy shows from the zoom where it is wider than the dot's halo
  void zoomed(double zoom) {
    if (zoom != _zoom) {
      _zoom = zoom;
      _pushUser();
    }
  }

  void _pushUser() {
    final dot = _imageId(_dot);
    final heading = _imageId(_heading);
    final user = userGeoJson(
      _user,
      dot: _images.contains(dot) ? dot : null,
      heading: _userHeading,
      cone: _images.contains(heading) ? heading : null,
    );
    if (user != _userShown) {
      _userShown = user;
      _run(() => _style.sources.updateGeoJsonData(userSource, GeoJsonData.text(user)));
    }
    final position = _user;
    final shown = position != null && AccuracyCircle.radiusFor(_accuracy, position.latitude, _zoom, tileSize: 512) != null;
    final circle = accuracyGeoJson(shown ? position : null, _accuracy);
    if (circle != _accuracyShown) {
      _accuracyShown = circle;
      _run(() => _style.sources.updateGeoJsonData(accuracySource, GeoJsonData.text(circle)));
    }
  }
}

/// The pins of a source of the map, sent to it only when they change
@visibleForTesting
class PinSet {
  PinSet(this.source);

  final String source;
  List<MapPin> pins = const [];
  String? _shown;
  bool _stale = true;

  /// Every one of them has its image on the map, and is there
  bool complete = false;

  /// [pins] from now on; nothing to do when they are the very same ones, unless they are to be drawn [again] (the theme)
  void take(List<MapPin> pins, {required bool again}) {
    final same = pins.length == this.pins.length && !again &&
        Iterable<int>.generate(pins.length).every((index) => identical(pins[index], this.pins[index]));
    this.pins = pins;
    if (!same) {
      _stale = true;
    }
  }

  /// What the map is to be given, null when it has it already: those whose [image] is [ready]
  String? changed(String Function(MapPin pin) image, bool Function(String id) ready) {
    if (!_stale && complete) {
      return null;
    }
    complete = pins.every((pin) => ready(image(pin)));
    _stale = false;
    final data = pinsGeoJson(pins, image: image, ready: ready);
    if (data == _shown) {
      return null;
    }
    return _shown = data;
  }
}

/// The name of [pin]'s look: its own, else its dot's
String pinImageName(MapPin pin, Color outline) =>
    pin.image ?? 'dot-${pin.color.toARGB32()}-${pin.icon.codePoint}-${pin.size}-${outline.toARGB32()}';

/// The pins whose [image] is [ready] on the map as GeoJSON: where each one is, its image, how it stands on its point
/// (a callout by its bottom), its rotation and order (the last on top), and its place in [pins] (the one tapped)
String pinsGeoJson(List<MapPin> pins, {required String Function(MapPin pin) image, required bool Function(String id) ready}) =>
    jsonEncode({
      'type': 'FeatureCollection',
      'features': [
        for (final (index, pin) in pins.indexed)
          if (ready(image(pin))) _pinFeature(index, pin, image(pin), pin.point, pin.rotation),
      ],
    });

/// The pins moving on their own as GeoJSON, where each one is at [now] ([MapPin.motion]), turned the way it goes when
/// it turns with the map; marked as moving (the one tapped)
String movingGeoJson(List<MapPin> pins, DateTime now,
        {required String Function(MapPin pin) image, required bool Function(String id) ready}) =>
    jsonEncode({
      'type': 'FeatureCollection',
      'features': [
        for (final (index, pin) in pins.indexed)
          if (ready(image(pin)))
            if (pin.motion?.at(now) case final place?)
              _pinFeature(index, pin, image(pin), place.point, pin.rotation == null ? null : place.heading, moving: true)
            else
              _pinFeature(index, pin, image(pin), pin.point, pin.rotation, moving: true),
      ],
    });

Map<String, Object> _pinFeature(int index, MapPin pin, String image, LatLng point, double? rotation, {bool moving = false}) => {
      'type': 'Feature',
      'geometry': _point(point),
      'properties': {
        'pin': index,
        'image': image,
        'anchor': pin.above ? 'bottom' : 'center',
        // A moving one's rounded: standing, the same way written the same, not sent again
        'rotate': moving ? ((rotation ?? 0) * 10).round() / 10 : rotation ?? 0,
        'turned': rotation != null,
        'closeUp': pin.closeUp,
        'zoom': pin.zoom.name,
        'opacity': pin.opacity,
        if (moving) 'moving': true,
      },
    };

/// The user dot at [position] as GeoJSON once its image is there, and its [heading]'s cone
String userGeoJson(LatLng? position, {String? dot, double? heading, String? cone}) => jsonEncode({
      'type': 'FeatureCollection',
      'features': [
        if (position != null && heading != null && cone != null)
          {
            'type': 'Feature',
            'geometry': _point(position),
            'properties': {'image': cone, 'rotate': heading, 'kind': 'heading'},
          },
        if (position != null && dot != null)
          {
            'type': 'Feature',
            'geometry': _point(position),
            'properties': {'image': dot, 'rotate': 0, 'kind': 'dot'},
          },
      ],
    });

/// The circle of [accuracy] meters around [position] as GeoJSON, with its radius in pixels at zoom 0 (`r0`), which
/// the map doubles at each zoom level
String accuracyGeoJson(LatLng? position, double? accuracy) => jsonEncode({
      'type': 'FeatureCollection',
      'features': [
        if (position != null && accuracy != null)
          {
            'type': 'Feature',
            'geometry': _point(position),
            'properties': {
              // MapLibre's world is 512 px wide at zoom 0
              'r0': accuracy * 512 / (40075016.686 * math.cos(position.latitude * math.pi / 180)),
            },
          },
      ],
    });

/// [path] as GeoJSON, a line each for its points and its parts
/// How the map goes from the paths it shows to [next]: the first [kept] ones keep their layers, being in the same look
/// at the same place in the order, and those of them whose lines changed, [moved], get their new lines in place. A
/// path's layers removed then added again left the map without it for a frame or more: on a phone, the line ahead of a
/// vehicle followed or of the user in GO, cut again at each move, blinked.
({int kept, List<int> moved}) pathChanges(List<MapPath> shown, List<MapPath> next) {
  var kept = 0;
  while (kept < next.length && kept < shown.length && shown[kept].lookAlike(next[kept])) {
    kept++;
  }
  return (kept: kept, moved: [for (var index = 0; index < kept; index++) if (!shown[index].sameAs(next[index])) index]);
}

String pathGeoJson(MapPath path) => jsonEncode({
      'type': 'FeatureCollection',
      'features': [
        for (final line in path.lines)
          if (line.length >= 2)
            {
              'type': 'Feature',
              'geometry': {
                'type': 'LineString',
                'coordinates': [for (final point in line) _coordinates(point)],
              },
              'properties': <String, Object>{},
            },
      ],
    });

Map<String, Object> _point(LatLng point) => {'type': 'Point', 'coordinates': _coordinates(point)};

List<double> _coordinates(LatLng point) => [point.longitude, point.latitude];

/// The overlay's layers from the bottom, as the map's style describes them. Images are made at the screen's density
/// and the map is told so: shown at their size.
List<StyleLayer> overlayStyleLayers() {
  Map<String, Object> symbols({required bool turned, bool flat = false}) => {
        'icon-image': ['get', 'image'],
        'icon-anchor': ['coalesce', ['get', 'anchor'], 'center'],
        'icon-rotate': ['get', 'rotate'],
        'icon-rotation-alignment': turned ? 'map' : 'viewport',
        'icon-pitch-alignment': flat ? 'map' : 'viewport',
        // Every one of them, whatever it covers, in their order
        'icon-allow-overlap': true,
        'icon-ignore-placement': true,
        'symbol-z-order': 'source',
      };
  StyleLayer pins(String id, String source, List<Object> filter, Map<String, Object> layout,
          {double? minZoom, double? maxZoom}) =>
      StyleLayer.fromJson({
        'id': id,
        'type': 'symbol',
        'source': source,
        'minzoom': ?minZoom,
        'maxzoom': ?maxZoom,
        'filter': filter,
        'layout': layout,
        // Faded pins ([MapPin.opacity]); the user's dot has none
        'paint': {
          'icon-opacity': ['coalesce', ['get', 'opacity'], 1],
        },
      });
  // The upright pins shown at the zooms of [zoom], close up only or not ([MapPin.closeUp])
  StyleLayer upright(String id, PinZoom zoom, {bool closeUp = false, String source = MapLibreOverlay.pinsSource}) => pins(
        id,
        source,
        [
          'all',
          ['==', ['get', 'turned'], false],
          ['==', ['get', 'closeUp'], closeUp],
          ['==', ['get', 'zoom'], zoom.name],
        ],
        symbols(turned: false),
        minZoom: closeUp ? MapPin.closeUpZoom : zoom.min,
        maxZoom: zoom.max,
      );
  return [
    // The network's lines, each in its color, thinner further out ([networkLineWidth]), those sharing a stretch side by
    // side ([networkLineOffset])
    networkStyleLayer(MapLibreOverlay.localNetworkLayer, MapLibreOverlay.localNetworkSource),
    networkStyleLayer(MapLibreOverlay.networkLayer, MapLibreOverlay.networkSource),
    StyleLayer.fromJson({
      'id': MapLibreOverlay.accuracyLayer,
      'type': 'circle',
      'source': MapLibreOverlay.accuracySource,
      'paint': {
        // Doubled at each zoom level, from its radius at zoom 0
        'circle-radius': [
          'interpolate',
          ['exponential', 2],
          ['zoom'],
          0,
          ['get', 'r0'],
          24,
          ['*', ['get', 'r0'], 16777216],
        ],
        'circle-color': styleColor(AccuracyCircle.fill),
        'circle-stroke-color': styleColor(AccuracyCircle.border),
        'circle-stroke-width': 1,
        // Lying on the map, flattened when it is tilted
        'circle-pitch-alignment': 'map',
        'circle-pitch-scale': 'map',
      },
    }),
    // A station's ways in and out, close up only: under the other pins
    upright(MapLibreOverlay.closeUpPinsLayer, PinZoom.any, closeUp: true),
    // The stops: dots from afar under the other pins, their lines closer over them; nothing further out. The map
    // shows each layer at its zooms as it zooms, the stops of a view left behind gone at once. The Vélib stations
    // around close only, under the stops' lines.
    // From further out, the stations alone (the network's, before the stops of the part shown): the metro's under the
    // trains', closer
    upright(MapLibreOverlay.metroStationsLayer, PinZoom.metroStation, source: MapLibreOverlay.stationsSource),
    upright(MapLibreOverlay.stationsLayer, PinZoom.station, source: MapLibreOverlay.stationsSource),
    upright(MapLibreOverlay.stopDotsLayer, PinZoom.stopDot),
    upright(MapLibreOverlay.closePinsLayer, PinZoom.close),
    upright(MapLibreOverlay.pinsLayer, PinZoom.any),
    // Upright pins moving on their own (a vehicle's callout), at every zoom
    pins(MapLibreOverlay.movingPinsLayer, MapLibreOverlay.movingSource, const ['==', ['get', 'turned'], false],
        symbols(turned: false)),
    // The pins turned with the map, a line's vehicles: over the line's stops, which they stand on
    pins(MapLibreOverlay.turnedPinsLayer, MapLibreOverlay.pinsSource, const ['==', ['get', 'turned'], true], {
      ...symbols(turned: true),
      // Smaller further out, where a whole line is on the screen: half their size at a town on it
      'icon-size': turnedPinSize,
    }),
    pins(MapLibreOverlay.movingTurnedLayer, MapLibreOverlay.movingSource, const ['==', ['get', 'turned'], true], {
      ...symbols(turned: true),
      'icon-size': turnedPinSize,
    }),
    upright(MapLibreOverlay.stopLinesLayer, PinZoom.stopLines),
    pins(MapLibreOverlay.headingLayer, MapLibreOverlay.userSource, const ['==', ['get', 'kind'], 'heading'],
        symbols(turned: true, flat: true)),
    pins(MapLibreOverlay.userLayer, MapLibreOverlay.userSource, const ['==', ['get', 'kind'], 'dot'],
        symbols(turned: false)),
  ];
}

/// How big the pins turned with the map (a line's vehicles) are drawn as the map zooms: half their size from a town on
/// the screen ([zoom] 10), their own from a neighbourhood (13.5)
const turnedPinSize = ['interpolate', ['linear'], ['zoom'], 10, 0.5, 13.5, 1];

/// How thick a network line is drawn as the map zooms, times its weight ([NetworkLine.weight]): a hairline with the
/// whole region on the screen (MapLibre's zoom 9), a street's width close up (16)
const networkLineWidth = [
  'interpolate', ['linear'], ['zoom'],
  9, ['*', 1, ['get', 'weight']],
  13, ['*', 2.5, ['get', 'weight']],
  16, ['*', 4.5, ['get', 'weight']],
];

/// How far a network line is drawn from where it runs as the map zooms: its offset ([NetworkLine.offsets]) times its
/// width ([networkLineWidth], the same zooms), so that the lines sharing a stretch touch side by side
const networkLineOffset = [
  'interpolate', ['linear'], ['zoom'],
  9, ['*', ['get', 'offset'], 1, ['get', 'weight']],
  13, ['*', ['get', 'offset'], 2.5, ['get', 'weight']],
  16, ['*', ['get', 'offset'], 4.5, ['get', 'weight']],
];

/// The network under the page's own paths and pins: a little faded, the map's streets and names through it
const networkLineOpacity = 0.75;

/// The layer [id] of the network's lines of [source]: all of them, those of [ids] alone, or none (an empty list)
StyleLayer networkStyleLayer(String id, String source, {List<String>? ids}) => StyleLayer.fromJson({
      'id': id,
      'type': 'line',
      'source': source,
      if (ids != null && ids.isNotEmpty) 'filter': ['in', ['get', 'id'], ['literal', ids]],
      'layout': {'line-cap': 'round', 'line-join': 'round', if (ids?.isEmpty ?? false) 'visibility': 'none'},
      'paint': {
        'line-color': ['get', 'color'],
        'line-width': networkLineWidth,
        'line-offset': networkLineOffset,
        'line-opacity': networkLineOpacity,
      },
    });

/// Lines of the network the map holds, and which of them it shows: those it has already are hidden and shown by their
/// layer (another page, a kind of transport crossed out), never sent again
class NetworkPart {
  var _held = const <NetworkLine>[];
  var _shown = const <NetworkLine>[];

  /// What to change to show [lines]: the lines to send ([sent], null when the map has them), and the ones to show ([ids]:
  /// null for all of them, empty for none); null when nothing does
  ({List<NetworkLine>? sent, List<String>? ids})? show(List<NetworkLine> lines) {
    if (listEquals(lines, _shown)) {
      return null;
    }
    _shown = lines;
    if (lines.isEmpty) {
      return (sent: null, ids: const []);
    }
    if (_held.toSet().containsAll(lines)) {
      return (sent: null, ids: lines.length == _held.length ? null : [for (final line in lines) line.id]);
    }
    _held = lines;
    return (sent: lines, ids: null);
  }
}

/// The network's [lines] as GeoJSON: one MultiLineString a line and offset, its color, weight and offset
String networkGeoJson(List<NetworkLine> lines) => jsonEncode({
      'type': 'FeatureCollection',
      'features': [
        for (final line in lines)
          for (final MapEntry(key: offset, value: parts) in _partsByOffset(line).entries)
            {
              'type': 'Feature',
              'geometry': {
                'type': 'MultiLineString',
                'coordinates': [
                  for (final part in parts) [for (final point in part) _coordinates(point)],
                ],
              },
              'properties': {'id': line.id, 'color': styleColor(line.color), 'weight': line.weight, 'offset': offset},
            },
      ],
    });

/// [line]'s parts by their offset, in their order
Map<double, List<List<LatLng>>> _partsByOffset(NetworkLine line) {
  final parts = <double, List<List<LatLng>>>{};
  for (final (index, part) in line.lines.indexed) {
    (parts[line.offsetOf(index)] ??= []).add(part);
  }
  return parts;
}

/// A color as the map's style reads it, transparency included
String styleColor(Color color) =>
    'rgba(${(color.r * 255).round()}, ${(color.g * 255).round()}, ${(color.b * 255).round()}, ${color.a.toStringAsFixed(3)})';

/// Light edge of the paths: the map stays light in dark mode too
const _casing = Colors.white;

/// A style layer of a path: how its line is laid out and painted
typedef PathLayer = ({Map<String, Object> layout, Map<String, Object> paint});

/// The style layers of [path] on the MapLibre map: a solid path on a light edge as faded as it, a walk as round dots
/// on the map itself like Citymapper's (a light band under them hid the map)
List<PathLayer> mapLibrePathLayers(MapPath path) {
  if (path.dotted) {
    // Dashes of no length, their round ends drawn: round dots as wide as the line, one every two widths
    return [
      (
        layout: const {'line-cap': 'round', 'line-join': 'round'},
        paint: {'line-color': styleColor(path.color), 'line-width': path.width.round(), 'line-dasharray': const [0, 2]},
      ),
    ];
  }
  // Rounded where it bends and where a part ends on another one: branches meet without a notch
  const layout = {'line-cap': 'round', 'line-join': 'round'};
  return [
    (layout: layout, paint: {'line-color': styleColor(_casing.withValues(alpha: path.color.a)), 'line-width': (path.width + 3).round()}),
    (layout: layout, paint: {'line-color': styleColor(path.color), 'line-width': path.width.round()}),
  ];
}
