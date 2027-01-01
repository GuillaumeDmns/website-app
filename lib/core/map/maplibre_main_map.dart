import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:maplibre/maplibre.dart';

import '../../l10n/l10n.dart';
import '../location/location_providers.dart';
import '../platform/app_attention.dart';
import '../platform/app_shown.dart';
import '../platform/reduced_motion.dart';
import '../utils/geo.dart';
import '../utils/refresh.dart';
import 'base_map_style.dart';
import 'map_overlay.dart';
import 'map_panel.dart';
import 'map_pins.dart';
import 'map_view.dart';
import 'maplibre_overlay.dart';

/// The web map is created at the window's size and resized by the browser after the frame that shows it
const _webResizeDelay = Duration(milliseconds: 50);

/// The map with MapLibre (MapLibre Native's C API on Android and iOS, maplibre-gl-js on the web): OpenFreeMap's vector tiles drawn
/// by the GPU. What a page shows on it, and the user dot, are layers of the map ([MapLibreOverlay]): they move with it.
/// The part hidden by the [panel] is the camera's padding: changing it without animation keeps what is in the middle of
/// the part left above (MapLibre's camera center is that of its padded area). See [MainMap].
class MapLibreMainMap extends ConsumerStatefulWidget {
  const MapLibreMainMap({super.key, this.panel, this.onLongPress});

  final MapPanel? panel;
  final void Function(BuildContext context, LatLng position)? onLongPress;

  @override
  ConsumerState<MapLibreMainMap> createState() => _MapLibreMainMapState();
}

class _MapLibreMainMapState extends ConsumerState<MapLibreMainMap> {
  MapController? _controller;
  bool _ready = false;

  /// Points framed last: pages republish their overlay when their data refreshes, the camera only moves when the
  /// points to frame change
  List<LatLng>? _framedFit;
  bool _centeredOnUser = false;

  /// The opening view framed ([MapOverlay.opening]), or the user moved the map before it came: it is not framed then
  bool _openingDone = false;
  Timer? _centerDebounce;

  /// Follow camera of the overlay (GO on foot), and whether the user moved the map away from it
  MapFollow? _following;
  bool _followPaused = false;

  /// What the camera shows of the follow (its heading the device's when known), and that heading
  MapFollow? _shown;
  final _heading = FollowHeading();

  /// The overlay shown, for the callbacks of the map
  MapOverlay _overlay = MapOverlay.empty;

  /// Where the user dot is and how sure, and the theme the pins are drawn with
  LatLng? _user;
  double? _accuracy;
  ThemeData? _theme;

  /// The overlay as layers of the map shown, once its style is loaded
  MapLibreOverlay? _layers;

  /// Size of the map last laid out: a frame computed at another size (the page still being laid out) is done again
  Size? _size;

  /// Small steps of the follow camera (the smoothed position, the compass) are eased step by step towards the last
  /// view asked ([MapFollow.glideStepTo]), so that the camera glides whatever the rate views come at, until it is
  /// there. A timer, not a ticker: a ticker draws every frame of the screen (up to 120 a second) while it runs.
  Timer? _glide;

  /// What the camera shows now, and where it glides to
  MapFollow? _camera;
  MapFollow? _target;
  EdgeInsets _followPadding = EdgeInsets.zero;
  DateTime? _lastGlide;

  /// A camera animation runs until this timer ends: the glide and the panel's moves wait for it (a move would stop it)
  Timer? _animation;

  /// The device asks for less motion ([reducedMotion]): the camera goes where it has to at once
  bool _reducedMotion = false;

  /// The camera's last jump until the map has it: the panel's moves wait for it, as for an animation
  Object? _jump;

  /// What moves on its own ([PinMotion]: a line's vehicles, the camera following one) is moved at each step of this
  /// timer, as often as it moves half a pixel on the screen ([MapMotion]), the camera and the vehicles in the same
  /// frame of the map; only while the app is on screen and someone looks at it ([_motionAllowed])
  Timer? _motion;

  /// The camera's zoom when the step was planned: zooming in far enough plans it again, sooner
  double _motionZoom = 0;
  bool _motionAllowed = true;

  /// The padding the camera was given last, and the panel's moves to follow once per frame
  EdgeInsets _cameraPadding = EdgeInsets.zero;
  bool _panelScheduled = false;

  /// How far the map is turned (degrees, north up at 0), as the camera moves: the compass shows it
  final _bearing = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    widget.panel?.addListener(_onPanel);
  }

  @override
  void dispose() {
    widget.panel?.removeListener(_onPanel);
    _glide?.cancel();
    _motion?.cancel();
    _animation?.cancel();
    _centerDebounce?.cancel();
    _heading.dispose();
    _bearing.dispose();
    _layers?.dispose();
    super.dispose();
  }

  double get _height => _size?.height ?? context.size?.height ?? 0;
  double get _livePanel => widget.panel?.live ?? 0;
  double get _restingPanel => widget.panel?.resting ?? 0;

  /// A camera animation of [duration] towards [padding] starts; the panel's moves meanwhile are followed after it
  void _animating(Duration duration, EdgeInsets padding) {
    _cameraPadding = padding;
    _animation?.cancel();
    _animation = Timer(duration, () {
      _animation = null;
      _followPanel();
    });
  }

  /// The camera to [update] ([padding] with it) in an animation, or at once when the device asks for less motion
  void _moveTo(MapController? controller, Duration duration, EdgeInsets padding, CameraUpdate update) {
    if (_reducedMotion) {
      _animation?.cancel();
      _animation = null;
      _cameraPadding = padding;
      if (controller != null) {
        unawaited(_jumpTo(controller, update));
      }
      return;
    }
    _animating(duration, padding);
    unawaited(controller?.animateCamera(update, animation: CameraAnimation.ease(duration: duration)));
  }

  Future<void> _jumpTo(MapController controller, CameraUpdate update) async {
    final jump = _jump = Object();
    try {
      await controller.moveCamera(update);
    } finally {
      if (identical(_jump, jump)) {
        _jump = null;
        _followPanel();
      }
    }
  }

  static Geographic _geo(LatLng point) => Geographic(lon: point.longitude, lat: point.latitude);

  void _frame(MapOverlay overlay) {
    final follow = overlay.follow;
    if (follow != null) {
      _follow(follow);
      return;
    }
    if (_following != null) {
      _stopFollowing();
    }
    final controller = _controller;
    if (_ready && controller != null && overlay.fit.isEmpty && _framedFit == null && !_openingDone && overlay.opening.length > 1) {
      _frameOpening(controller, overlay.opening);
    }
    if (!_ready || controller == null || overlay.fit.isEmpty || listEquals(overlay.fit, _framedFit)) {
      return;
    }
    // A page framed: the opening view would take its place
    _openingDone = true;
    _framedFit = overlay.fit;
    // Where the panel goes to rest: the page just changed, the sheet is on its way
    final padding = framePadding(_restingPanel, _height);
    const duration = Duration(milliseconds: 500);
    if (overlay.fit.length == 1) {
      _moveTo(controller, duration, padding,
        // North up: only a follow turns the map
        CameraUpdate.position(center: _geo(overlay.fit.single), zoom: 16, bearing: 0, pitch: 0, padding: padding),
      );
      return;
    }
    _moveTo(controller, duration, padding,
        CameraUpdate.bounds(_bounds(overlay.fit), bearing: 0, pitch: 0, padding: padding, maxZoom: 17));
  }

  /// The map opens on the user and the stops closest to them ([MapOverlay.opening]), once: a stop to go to in sight,
  /// where zoom 16 on the user alone often showed none
  void _frameOpening(MapController controller, List<LatLng> points) {
    _openingDone = true;
    final padding = framePadding(_restingPanel, _height);
    _moveTo(controller, const Duration(milliseconds: 500), padding,
        CameraUpdate.bounds(_bounds(points), bearing: 0, pitch: 0, padding: padding, maxZoom: 17));
  }

  /// "Ma position": the user in the middle of the part of the map above the panel, closer when zoomed out far
  void _toUser() {
    final controller = _controller;
    final user = _user;
    if (!_ready || controller == null || user == null) {
      return;
    }
    _openingDone = true;
    const duration = Duration(milliseconds: 500);
    final padding = framePadding(_restingPanel, _height);
    _moveTo(controller, duration, padding,
        CameraUpdate.position(center: _geo(user), zoom: math.max(controller.camera?.zoom ?? 16, 15), padding: padding));
  }

  /// The points' bounds, at least about 300 m wide so that close points aren't zoomed in too much
  static GeoBox _bounds(List<LatLng> points) {
    var south = points.first.latitude, north = south, west = points.first.longitude, east = west;
    for (final point in points) {
      south = point.latitude < south ? point.latitude : south;
      north = point.latitude > north ? point.latitude : north;
      west = point.longitude < west ? point.longitude : west;
      east = point.longitude > east ? point.longitude : east;
    }
    const minLat = 0.0027, minLon = 0.004;
    if (north - south < minLat) {
      final middle = (north + south) / 2;
      south = middle - minLat / 2;
      north = middle + minLat / 2;
    }
    if (east - west < minLon) {
      final middle = (east + west) / 2;
      west = middle - minLon / 2;
      east = middle + minLon / 2;
    }
    return GeoBox(west: west, south: south, east: east, north: north);
  }

  /// The user low in the visible part (above the panel), the way ahead up: the camera's padding puts its center at
  /// 72 % of the height left above the panel
  void _follow(MapFollow follow) {
    _following = follow;
    final controller = _controller;
    if (!_ready || controller == null || _followPaused) {
      return;
    }
    // Moving on its own: where it is now
    final motion = follow.motion;
    final view = _heading.apply(motion == null ? follow : follow.withPosition(motion.at(DateTime.now())?.point ?? follow.position));
    final shown = _shown;
    if (shown != null && shown.sameView(view)) {
      return;
    }
    // Less motion asked: the camera stays until the user is well away from its middle, then goes there at once
    if (_reducedMotion && motion == null && shown != null && !shown.farFrom(view)) {
      return;
    }
    _shown = view;
    _followPadding = followPadding(_livePanel, _height, overhead: view.overhead);
    // Moving on its own: the motion's steps take the camera with it
    if (motion != null && shown != null && shown.closeTo(view)) {
      _camera ??= shown;
      _planMotion();
      return;
    }
    // A small step (the smoothed position, the compass): glided to, step by step
    if (!_reducedMotion && shown != null && shown.closeTo(view)) {
      _camera ??= shown;
      _target = view;
      if (_glide == null) {
        _lastGlide = null;
        _glide = Timer(Duration.zero, _glideStep);
      }
      return;
    }
    _stopGlide();
    const duration = Duration(milliseconds: 700);
    _camera = view;
    _target = view;
    final padding = followPadding(_restingPanel, _height, overhead: view.overhead);
    _moveTo(
      controller,
      duration,
      padding,
      CameraUpdate.position(
        center: _geo(view.position),
        zoom: view.zoom,
        bearing: view.bearing,
        pitch: view.pitch,
        padding: padding,
      ),
    );
    if (motion != null) {
      _planMotion();
    }
  }

  /// A step of the glide: the camera goes part of the way to the target (more the longer since the last step), then
  /// the next step is due ([MapFollow.glideStepTo]), until it is there
  void _glideStep() {
    _glide = null;
    final camera = _camera;
    final target = _target;
    final controller = _controller;
    if (!mounted || camera == null || target == null || controller == null || _following == null || _followPaused ||
        _following?.motion != null) {
      return;
    }
    // An animation to the follow is running: the glide goes on after it
    if (_animation != null) {
      _lastGlide = null;
      _glide = Timer(MapFollow.moveStep, _glideStep);
      return;
    }
    final now = DateTime.now();
    final last = _lastGlide;
    _lastGlide = now;
    final shown = camera.glideTo(target, last == null ? 1 / 60 : math.min(0.1, now.difference(last).inMicroseconds / 1e6));
    _camera = shown;
    _cameraPadding = _followPadding;
    unawaited(controller.moveCamera(CameraUpdate.position(
      center: _geo(shown.position),
      zoom: shown.zoom,
      bearing: shown.bearing,
      pitch: shown.pitch,
      padding: _followPadding,
    )));
    if (shown != target) {
      _glide = Timer(shown.glideStepTo(target), _glideStep);
    }
  }

  void _stopGlide() {
    _glide?.cancel();
    _glide = null;
  }

  /// A step of what moves on its own, now unless one is planned already
  void _planMotion() {
    if (_motion == null) {
      _stepMotionIn(Duration.zero);
    }
  }

  void _stepMotionIn(Duration wait) {
    _motion?.cancel();
    _motion = _motionAllowed ? Timer(wait, _motionStep) : null;
  }

  /// Moves what moves on its own to where it is now: the vehicles, and the camera following one, in one frame of the
  /// map; then plans the next step, as soon as something has moved half a pixel
  void _motionStep() {
    _motion = null;
    final layers = _layers;
    if (!mounted || layers == null || !_motionAllowed) {
      return;
    }
    final now = DateTime.now();
    _motionZoom = _controller?.camera?.zoom ?? _motionZoom;
    final waits = [layers.moveMoving(now), _followMotion(now)].nonNulls;
    // The camera's move may have planned a step already
    _motion?.cancel();
    _motion = waits.isEmpty ? null : Timer(waits.reduce((a, b) => a < b ? a : b), _motionStep);
  }

  /// The camera of a follow whose place moves on its own ([MapFollow.motion], a vehicle followed): with it at each
  /// step, at once while it is within two pixels, gliding there first otherwise; null when there is none
  Duration? _followMotion(DateTime now) {
    final follow = _following;
    final motion = follow?.motion;
    final controller = _controller;
    if (follow == null || motion == null || _followPaused || !_ready || controller == null) {
      return null;
    }
    // An animation to it runs: the steps go on after it
    if (_animation != null) {
      _lastGlide = null;
      return MapFollow.moveStep;
    }
    final place = motion.at(now);
    if (place == null) {
      return null;
    }
    final target = _heading.apply(follow.withPosition(place.point));
    final camera = _camera;
    if (camera == null || !camera.closeTo(target)) {
      // Far from it: there in an animation ([_follow])
      _shown = null;
      _camera = null;
      _follow(follow);
      return MapFollow.moveStep;
    }
    final last = _lastGlide;
    _lastGlide = now;
    final pixels = metersBetween(camera.position, target.position) / MapMotion.metersPerPixel(target.position.latitude, target.zoom);
    final close = pixels <= 2 || _reducedMotion;
    final shown = close ? target : camera.glideTo(target, last == null ? 1 / 60 : math.min(0.1, now.difference(last).inMicroseconds / 1e6));
    _camera = shown;
    _shown = target;
    if (shown.position != camera.position || shown.bearing != camera.bearing || _cameraPadding != _followPadding) {
      _cameraPadding = _followPadding;
      unawaited(controller.moveCamera(CameraUpdate.position(
        center: _geo(shown.position),
        zoom: shown.zoom,
        bearing: shown.bearing,
        pitch: shown.pitch,
        padding: _followPadding,
      )));
    }
    if (!close) {
      return MapFollow.moveStep;
    }
    return MapMotion.wait(motion.speedAt(now), target.position.latitude, target.zoom, wake: motion.movesAfter(now), now: now);
  }

  /// The device turned: the camera turns with it
  void _turn() {
    final follow = _following;
    if (mounted && follow != null && follow.compass) {
      _follow(follow);
      // The user's heading turned too
      _showLayers();
    }
  }

  /// Shows the overlay, the user dot and its heading on the map's own layers
  void _showLayers() {
    final layers = _layers;
    final theme = _theme;
    if (layers == null || theme == null || !mounted) {
      return;
    }
    final follow = _overlay.follow;
    layers
      ..showNetwork(_overlay.network)
      ..showPaths(_overlay.paths)
      ..showPins(_overlay.pins, outline: theme.colorScheme.surface, theme: theme)
      ..showUser(
        _user,
        accuracy: _accuracy,
        heading: follow == null || follow.overhead ? null : _heading.apply(follow).bearing,
        zoom: _controller?.camera?.zoom ?? 0,
      );
    // Other pins moving on their own, or another look: shown at once
    if (layers.movingChanged) {
      _stepMotionIn(Duration.zero);
    }
  }

  @override
  void didUpdateWidget(covariant MapLibreMainMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.panel != oldWidget.panel) {
      oldWidget.panel?.removeListener(_onPanel);
      widget.panel?.addListener(_onPanel);
      _onPanel();
    }
  }

  /// The panel moved: followed once a frame, and what the map shows above it published once it rests
  void _onPanel() {
    _publishView();
    if (_panelScheduled) {
      return;
    }
    _panelScheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _panelScheduled = false;
      _followPanel();
    });
  }

  /// The camera keeps its center in the middle of the part of the map left above the panel (the user at 72 % of it when
  /// followed), at once: what is there stays there while the sheet moves. After the camera's own animation, which aims
  /// at where the panel rests.
  void _followPanel() {
    final controller = _controller;
    if (!mounted || !_ready || controller == null || _animation != null || _jump != null) {
      return;
    }
    final following = _following != null;
    final padding = following
        ? followPadding(_livePanel, _height, overhead: (_camera ?? _shown)?.overhead ?? false)
        : framePadding(_livePanel, _height);
    if (following) {
      _followPadding = padding;
    }
    // The glide's next step takes it
    if (padding == _cameraPadding || (following && !_followPaused && _glide != null)) {
      return;
    }
    final camera = following && !_followPaused ? _camera ?? _shown : null;
    // The map's latest camera, not `controller.camera`, the last frame drawn: right after a jump, that one put the map
    // back where it was before it
    final center = camera != null ? _geo(camera.position) : controller.getCamera().center;
    _cameraPadding = padding;
    unawaited(controller.moveCamera(
      CameraUpdate.position(center: center, zoom: camera?.zoom, bearing: camera?.bearing, padding: padding),
    ));
  }

  /// Frames (or follows) the overlay again, even if it is the one framed last
  void _reframe() {
    _framedFit = null;
    _following = null;
    _shown = null;
    _camera = null;
    _stopGlide();
    _frame(_overlay);
  }

  void _stopFollowing() {
    _following = null;
    _shown = null;
    _camera = null;
    _stopGlide();
    _followPaused = false;
    // North up again, then the page's points are framed
    _framedFit = null;
    if (_ready) {
      const duration = Duration(milliseconds: 500);
      final padding = framePadding(_restingPanel, _height);
      _moveTo(_controller, duration, padding, CameraUpdate.position(bearing: 0, pitch: 0, padding: padding));
    }
  }

  /// North up again, the compass' tap
  void _northUp() {
    final controller = _controller;
    if (!_ready || controller == null) {
      return;
    }
    const duration = Duration(milliseconds: 300);
    final padding = _cameraPadding;
    _moveTo(controller, duration, padding, CameraUpdate.position(bearing: 0, padding: padding));
  }

  void _recenter() {
    setState(() => _followPaused = false);
    final follow = _following;
    if (follow != null) {
      _following = null;
      _shown = null;
      _camera = null;
      _stopGlide();
      _follow(follow);
    }
  }

  void _onStyleLoaded(StyleController style) {
    for (final id in hiddenStyleLayers) {
      // A style without one of them (another version of it) is fine as it is
      unawaited(style.layers.remove(id).catchError((Object e) => debugPrint('Map layer $id not removed: $e')));
    }
    // Its colors left to the lines: greys, white roads, no railway references ([restyledBaseLayer])
    style.batch(() {
      for (final layer in style.layers.toList()) {
        if (restyledBaseLayer(layer.toJson()) case final restyled?) {
          layer.updateFrom(StyleLayer.fromJson(restyled));
        }
      }
    });
    // The overlay's layers on this style (the map may be created again)
    _layers?.dispose();
    _layers = MapLibreOverlay(style, theme: Theme.of(context), pixelRatio: View.of(context).devicePixelRatio)
      ..onMovingChanged = () {
        if (mounted) {
          _stepMotionIn(Duration.zero);
        }
      };
    _showLayers();
    if (_ready) {
      _reframe();
    }
    // What the map shows from the start, should its camera never move
    _publishView();
  }

  Future<void> _onClick(MapEventClick event) async {
    final controller = _controller;
    final layers = _layers;
    if (controller != null && layers != null) {
      (await layers.tappedPin(controller, event.screenPoint))?.onTap?.call();
    }
  }

  void _onCameraMoveStart(MapEventCameraMoveStart event) {
    if (event.reason == CameraChangeReason.gesture) {
      // Where the user takes the map, the opening view doesn't come over it
      _openingDone = true;
    }
    // Moving the map by hand stops following until "Recentrer"
    if (event.reason == CameraChangeReason.gesture && _following != null && !_followPaused) {
      setState(() => _followPaused = true);
    }
  }

  void _onLongPress(Geographic point) => widget.onLongPress?.call(context, LatLng(point.lat, point.lon));

  /// Once the camera rests: where it is, and what it shows (the stops there; MapLibre's world is 512 px wide at
  /// zoom 0). The camera's center is the middle of its padding, the part above the panel or lower: the view gives the
  /// map's own middle, and the part the panel hides where it rests.
  void _publishView() {
    _centerDebounce?.cancel();
    _centerDebounce = Timer(const Duration(milliseconds: 600), () {
      if (!mounted) {
        return;
      }
      final controller = _controller;
      final camera = controller?.camera;
      final size = _size ?? context.size;
      if (controller != null && camera != null) {
        final center = LatLng(camera.center.lat, camera.center.lon);
        ref.read(mapCenterProvider.notifier).update(center);
        if (size != null) {
          final middle = controller.toLngLat(size.center(Offset.zero));
          ref.read(mapViewProvider.notifier).update(mapViewOf(LatLng(middle.lat, middle.lon), camera.zoom, size,
              tileSize: 512, hidden: panelInset(_restingPanel, size.height), bearing: camera.bearing));
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final (overlay: shown, :user, :accuracy) = watchMapView(ref);
    _reducedMotion = reducedMotion(context);
    // Turned and tilted by the phone in the hand, the map is all motion: from above, north up
    final overlay = _reducedMotion && shown.follow != null ? shown.withFollow(shown.follow!.steady) : shown;
    // Off screen nothing is drawn, and a window left for an hour moves nothing (its vehicles are no longer asked)
    final allowed = ref.watch(appShownProvider) && ref.watch(attendedProvider.select((attention) => attention != Attention.gone));
    if (allowed != _motionAllowed) {
      _motionAllowed = allowed;
      if (allowed) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _stepMotionIn(Duration.zero);
          }
        });
      } else {
        _motion?.cancel();
        _motion = null;
      }
    }
    _overlay = overlay;
    _user = user;
    _accuracy = accuracy;
    _theme = Theme.of(context);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _frame(overlay);
      _showLayers();
    });

    _heading.watch(ref, overlay.follow, _turn);

    // First fix: go to the user unless a page already framed something
    ref.listen(userLocationProvider, (previous, next) {
      final position = next.value;
      if (position != null && !_centeredOnUser && _ready && overlay.follow == null) {
        _centeredOnUser = true;
        if (_framedFit == null) {
          // In the middle of the part of the map above the panel, not behind its edge
          const duration = Duration(milliseconds: 500);
          final padding = framePadding(_restingPanel, _height);
          _moveTo(_controller, duration, padding, CameraUpdate.position(center: _geo(position), zoom: 16, padding: padding));
        }
      }
    });

    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      if (size != _size) {
        _size = size;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _ready) {
            _reframe();
          }
        });
      }
      // Named for screen readers: the map engine's node otherwise took the credits under it as its label
      return Semantics(label: context.l10n.mapLabel, container: true, child: _map(context, user, overlay));
    });
  }

  Widget _map(BuildContext context, LatLng? user, MapOverlay overlay) {
    return MapLibreMap(
      options: MapOptions(
        style: const MapStyle.url(baseMapStyleUrl),
        initCamera: CameraUpdate.position(center: _geo(user ?? parisCenter), zoom: user != null ? 16 : 13),
        minZoom: 8,
        maxZoom: 19,
        // Turned by two fingers too (the compass puts north up again); tilted by GO on foot only
        movements: const MapMovements(rotate: true, pitch: false),
      ),
      onStyleLoaded: _onStyleLoaded,
      onCameraMove: (event) {
        _layers?.zoomed(event.camera.zoom);
        _bearing.value = event.camera.bearing;
        // Closer, what moves goes more pixels a second: its next step sooner
        if (_motion != null && (_layers?.moves ?? false) && event.camera.zoom > _motionZoom + 0.5) {
          _stepMotionIn(Duration.zero);
        }
      },
      onCameraMoveStart: _onCameraMoveStart,
      onCameraMoveEnd: (_) => _publishView(),
      onClick: (event) => unawaited(_onClick(event)),
      onLongClick: (event) => _onLongPress(event.point),
      onSecondaryClick: (event) => _onLongPress(event.point),
      children: [
        // The controller of the map actually shown: the map can be created again (the page laid out again), and the
        // overlay is then framed on the new one
        Builder(builder: (context) {
          final controller = MapController.maybeOf(context);
          if (controller != null && controller != _controller) {
            _controller = controller;
            _ready = true;
            // On the web, once the browser has given the map its size, after this frame
            WidgetsBinding.instance.addPostFrameCallback((_) => Timer(kIsWeb ? _webResizeDelay : Duration.zero, () {
                  if (mounted) {
                    _reframe();
                  }
                }));
          }
          return const SizedBox.shrink();
        }),
        // The pins for screen readers (drawn by the map): where they are, named, tappable; nothing seen nor touched
        if (MediaQuery.of(context).accessibleNavigation)
          WidgetLayer(
            allowInteraction: true,
            markers: [
              for (final pin in overlay.pins)
                if (pin.label != null && pin.shownAt(CameraPosition.maybeOf(context)?.zoom ?? 0))
                  Marker(
                    point: _geo(pin.point),
                    size: PinView.boxOf(pin),
                    alignment: pin.above ? Alignment.bottomCenter : Alignment.center,
                    child: Semantics(
                      label: pin.label,
                      button: pin.onTap != null,
                      onTap: pin.onTap,
                      child: SizedBox.fromSize(size: PinView.boxOf(pin)),
                    ),
                  ),
            ],
          ),
        if (_following != null && _followPaused)
          ListenableBuilder(
            listenable: widget.panel ?? const AlwaysStoppedAnimation(0),
            builder: (context, _) => RecenterButton(bottom: panelInset(_livePanel, _height), onPressed: _recenter, icon: _following?.icon),
          ),
        // Back to the user, whatever the page shows (following them, "Recentrer" does)
        if (overlay.follow == null && user != null)
          ListenableBuilder(
            listenable: widget.panel ?? const AlwaysStoppedAnimation(0),
            builder: (context, _) => MyLocationButton(bottom: panelInset(_livePanel, _height), onPressed: _toUser),
          ),
        // Turned by the user (not by the compass of a follow): north up again in a tap
        if (_following == null || _followPaused)
          ListenableBuilder(
            listenable: Listenable.merge([_bearing, widget.panel ?? const AlwaysStoppedAnimation(0)]),
            builder: (context, _) => CompassButton(
              bearing: _bearing.value,
              bottom: panelInset(_livePanel, _height) + (_following != null || (overlay.follow == null && user != null) ? RecenterButton.extent : 0),
              onPressed: _northUp,
            ),
          ),
        const _Attribution(),
      ],
    );
  }
}

/// Short credits, the full ones on the About page
class _Attribution extends StatelessWidget {
  const _Attribution();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.bottomLeft,
      child: Container(
        margin: const EdgeInsets.all(4),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        color: theme.colorScheme.surface.withValues(alpha: 0.7),
        // Its own node: read as text, not as the map's name
        child: Semantics(
          container: true,
          child: Text('© OpenFreeMap © OpenMapTiles © OpenStreetMap · IDFM', style: theme.textTheme.labelSmall?.copyWith(fontSize: 9)),
        ),
      ),
    );
  }
}
