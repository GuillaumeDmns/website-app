import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../location/device_heading.dart';
import '../location/location_providers.dart';
import '../utils/geo.dart';

/// Marker drawn on the shared map: a colored dot, or any [child] (e.g. a line badge) named by its [image].
class MapPin {
  const MapPin({
    required this.point,
    required this.color,
    this.icon = Icons.circle,
    this.size = 14,
    this.label,
    this.onTap,
    this.child,
    this.image,
    this.childSize = const Size(40, 28),
    this.above = false,
    this.rotation,
    this.closeUp = false,
    this.zoom = PinZoom.any,
    this.opacity = 1,
    this.motion,
  }) : assert(child == null || image != null, 'A pin drawn by a child names its image');

  /// Where [closeUp] pins start showing: a few streets on the screen, a station's ways in and out apart
  static const closeUpZoom = 15.0;

  final LatLng point;
  final Color color;
  final IconData icon;
  final double size;
  final String? label;
  final VoidCallback? onTap;

  /// Replaces the dot, drawn in a [childSize] box
  final Widget? child;

  /// Names what [child] looks like, the same name for the same look: MapLibre draws a pin from an image of it, made
  /// once (`vehicle-C01371-late`, `callout-Rue Cantin`)
  final String? image;
  final Size childSize;

  /// Draws the marker above the point (like a callout) instead of centered on it
  final bool above;

  /// Degrees clockwise from north the marker is turned to, turning with the map (a vehicle's pointer); upright
  /// otherwise
  final double? rotation;

  /// Only shown from [closeUpZoom] on, under the other pins (a station's ways in and out: further out they crowd the
  /// station, and say nothing yet)
  final bool closeUp;

  /// The zooms it shows at: a stop's dot from afar, its lines closer, a Vélib station close ([PinZoom])
  final PinZoom zoom;

  /// How much of it shows: below 1, faded (a line's stops off the ride of the vehicle followed)
  final double opacity;

  /// Moves on its own (a line's vehicle and its callout): the map puts it where [PinMotion.at] says at each of its
  /// steps, turned the way it goes when it has a [rotation]; [point] and [rotation] are where it was when the overlay
  /// was made (the tests' map, the boxes of a screen reader). Shown at every zoom.
  final PinMotion? motion;

  /// Shown at [zoom], MapLibre's (its world 512 px wide at zoom 0; flutter_map's is one more)
  bool shownAt(double zoom) => (!closeUp || zoom >= closeUpZoom) && this.zoom.shows(zoom);
}

/// Where something that moves on its own is at any time (a vehicle along its line): the map moves it itself between two
/// overlays, as often as it moves a fraction of a pixel on the screen ([MapMotion]), instead of the page making a new
/// overlay for each of its steps
abstract interface class PinMotion {
  /// Where it is at [time] and the way it goes (degrees clockwise from north); null when it is nowhere
  ({LatLng point, double heading})? at(DateTime time);

  /// How fast it goes at [time] (m/s), 0 standing
  double speedAt(DateTime time);

  /// When it may move next, from [time]: [time] itself while it moves, when it leaves while it stands, null when it
  /// stands until it is given a new motion
  DateTime? movesAfter(DateTime time);
}

/// How often the map moves what moves on its own ([PinMotion]): each time the fastest of them has gone [step] pixels on
/// the screen (half a pixel: it glides), at most every [fastest], at least every [slowest] while something moves. A
/// metro followed from its page goes 3 to 4 px a second: 8 steps a second, the camera with it in the same frame; a whole
/// line on the screen, 1 or 2 px a second: one to four steps, only the vehicles sent to the map; nothing while they all
/// stand.
abstract final class MapMotion {
  static const step = 0.5;
  static const fastest = Duration(milliseconds: 40);
  static const slowest = Duration(seconds: 1);

  /// A wait while everything stands and nothing says when it leaves
  static const idle = Duration(minutes: 1);

  /// Meters a pixel covers at [zoom] (MapLibre's: its world 512 px wide at zoom 0) and [latitude]
  static double metersPerPixel(double latitude, double zoom) =>
      40075016.686 * math.cos(latitude * math.pi / 180) / (512 * math.pow(2, zoom));

  /// The wait before the next step for something going [speed] m/s at [latitude] seen at [zoom]: null when it doesn't
  /// move
  static Duration? delay(double speed, double latitude, double zoom) {
    if (speed <= 0) {
      return null;
    }
    final pixels = speed / metersPerPixel(latitude, zoom);
    final micros = (step / pixels * 1e6).round();
    return Duration(microseconds: micros.clamp(fastest.inMicroseconds, slowest.inMicroseconds));
  }

  /// The wait before the next step of things going [speed] m/s at most ([delay]); all standing, until [wake], when the
  /// first of them may leave ([PinMotion.movesAfter]; [idle] at most), null when none will
  static Duration? wait(double speed, double latitude, double zoom, {DateTime? wake, required DateTime now}) {
    final moving = delay(speed, latitude, zoom);
    if (moving != null || wake == null) {
      return moving;
    }
    final until = wake.difference(now);
    return until < fastest ? fastest : until > idle ? idle : until;
  }
}

/// The zooms a pin shows at (MapLibre's): a stop is nothing on the map from far out (the stops would cover it), a
/// dot from a part of the town on the screen, its marker with its lines from a neighbourhood. The map hides and shows
/// them itself as it zooms (layers with their zooms on MapLibre): nothing waits for the camera to rest.
enum PinZoom {
  /// Whatever the zoom
  any(),

  /// A train station seen from further out, before the stops: its pictogram, from [stationZoom] until [stopDotZoom]
  station(min: stationZoom, max: stopDotZoom),

  /// A metro station seen from further out: its pictogram, from [metroStationZoom] (closer than the trains': Paris'
  /// are too many further out) until [stopDotZoom]
  metroStation(min: metroStationZoom, max: stopDotZoom),

  /// A stop seen from afar: a dot, from [stopDotZoom] until [stopLinesZoom]
  stopDot(min: stopDotZoom, max: stopLinesZoom),

  /// A stop seen close: its marker with its lines, from [stopLinesZoom]
  stopLines(min: stopLinesZoom),

  /// Other pins worth seeing close only, under the stops' lines: the Vélib stations around, from [stopLinesZoom] (a
  /// neighbourhood on the screen; further out they pile up)
  close(min: stopLinesZoom);

  const PinZoom({this.min, this.max});

  /// From where the train stations show: a town and its suburbs on the screen
  static const stationZoom = 11.0;

  /// From where the metro stations show: the town on the screen
  static const metroStationZoom = 12.0;

  /// From where stops show as dots: a part of the town on the screen
  static const stopDotZoom = 13.0;

  /// From where stops show their lines: a neighbourhood on the screen (two or three metro stations)
  static const stopLinesZoom = 14.0;

  /// Shown from this zoom on
  final double? min;

  /// Shown until this zoom
  final double? max;

  bool shows(double zoom) => (min == null || zoom >= min!) && (max == null || zoom < max!);
}

/// Line drawn on the shared map
class MapPath {
  const MapPath({
    required this.points,
    required this.color,
    this.width = 5,
    this.dotted = false,
    this.parts = const [],
  });

  final List<LatLng> points;

  /// Other lines drawn as part of the same path (a line's branches): every edge under every line, so where they part
  /// or meet none is drawn over another one's
  final List<List<LatLng>> parts;

  /// [points] and the [parts]
  List<List<LatLng>> get lines => [points, ...parts];
  final Color color;
  final double width;

  /// Walking paths
  final bool dotted;

  /// Drawn in the same look (color, width, dots), wherever its lines run: the map moves its lines in place
  bool lookAlike(MapPath other) => color == other.color && width == other.width && dotted == other.dotted;

  /// Drawn the same: the map keeps its layer instead of sending it again
  bool sameAs(MapPath other) =>
      lookAlike(other) &&
      listEquals(points, other.points) &&
      parts.length == other.parts.length &&
      [for (var i = 0; i < parts.length; i++) listEquals(parts[i], other.parts[i])].every((same) => same);
}

/// The camera following the user (GO, [user]) on foot or by bike: the way ahead up, the user low in the visible part,
/// close, tilted to see further ahead; or [overhead] (the user in a vehicle, or a vehicle followed from a line's page):
/// north up, the followed in the middle, further out.
class MapFollow {
  const MapFollow({
    required this.position,
    required this.bearing,
    this.zoom = 18,
    this.compass = false,
    this.pitch = 0,
    this.overhead = false,
    this.user = false,
    this.icon,
    this.motion,
  });

  /// From overhead, north up, [position] in the middle of what is left above the panel, a few streets around ([zoom]):
  /// a vehicle moves too fast to be followed close up
  const MapFollow.overhead(LatLng position, {bool user = false, double zoom = 15, IconData? icon, PinMotion? motion})
      : this(position: position, bearing: 0, zoom: zoom, overhead: true, user: user, icon: icon, motion: motion);

  final LatLng position;

  /// Degrees clockwise from north: what is up on the screen
  final double bearing;
  final double zoom;

  /// Where the device points turns the map instead of [bearing] when it is known (the phone in the hand turns, the
  /// map turns): [bearing] is then only the fallback, without compass
  final bool compass;

  /// Degrees from looking straight down (MapLibre; flutter_map stays flat)
  final double pitch;

  /// See [MapFollow.overhead]
  final bool overhead;

  /// The user is followed (GO, [position] its last fix): the camera goes with GO's smoothed position instead, where the
  /// user dot is ([watchMapView]). Otherwise something else is (a vehicle from a line's page), the user dot staying
  /// where the user is.
  final bool user;

  /// What "Recentrer" shows, the map moved away from what it follows: the navigation arrow by default (the user), a
  /// vehicle's pictogram for a vehicle
  final IconData? icon;

  /// The place followed moves on its own (a vehicle followed): the camera goes with it at each of the map's steps
  /// ([MapMotion]), in the same frame as the vehicle; [position] is where it was when the overlay was made
  final PinMotion? motion;

  /// On foot or by bike: tilted, the way ahead seen further than from straight above
  static const firstPersonPitch = 45.0;

  MapFollow withBearing(double bearing) => MapFollow(
      position: position, bearing: bearing, zoom: zoom, compass: compass, pitch: pitch, overhead: overhead, user: user, icon: icon,
      motion: motion);

  MapFollow withPosition(LatLng position) => MapFollow(
      position: position, bearing: bearing, zoom: zoom, compass: compass, pitch: pitch, overhead: overhead, user: user, icon: icon,
      motion: motion);

  /// Followed without the map turning nor tilting, for a device asking for less motion: from above, north up, a little
  /// closer than in a vehicle
  MapFollow get steady => overhead ? this : MapFollow.overhead(position, user: user, zoom: 17, icon: icon, motion: motion);

  /// With less motion asked, the camera showing this view goes to [other] in one move, only once it is this far on the
  /// screen: a sixth of a phone's width, some 25 m on foot
  bool farFrom(MapFollow other) =>
      zoom != other.zoom ||
      overhead != other.overhead ||
      metersBetween(position, other.position) / MapMotion.metersPerPixel(position.latitude, zoom) > 60;

  /// The camera showing [other] only has to move a little, at once (no animation): a smoothed position redrawn several
  /// times a second, or the compass turning it
  bool closeTo(MapFollow other) =>
      zoom == other.zoom &&
      pitch == other.pitch &&
      overhead == other.overhead &&
      metersBetween(position, other.position) < 50 &&
      headingDelta(bearing, other.bearing).abs() < 25;

  /// Time constants of [glideTo] (s): turns catch up with the hand quickly, moves with the smoothed position
  static const turnLag = 0.07;
  static const moveLag = 0.12;

  /// Time between two steps of [glideTo]: while turning, a frame (the edges of the screen move fast); otherwise 25 a
  /// second, under a pixel each at a walking pace (each step draws the map, and the markers over it, again)
  static const turnStep = Duration(milliseconds: 16);
  static const moveStep = Duration(milliseconds: 40);

  /// When the step after this view, on the way to [target], is due: see [turnStep]
  Duration glideStepTo(MapFollow target) => headingDelta(bearing, target.bearing).abs() > 1 ? turnStep : moveStep;

  /// The camera showing this view [seconds] later on its way to [target]: part of the way (more the longer), [target]
  /// itself once there
  MapFollow glideTo(MapFollow target, double seconds) {
    final turn = 1 - math.exp(-seconds / turnLag);
    final move = 1 - math.exp(-seconds / moveLag);
    final nextBearing = (bearing + headingDelta(bearing, target.bearing) * turn + 360) % 360;
    final nextPosition = LatLng(
      position.latitude + (target.position.latitude - position.latitude) * move,
      position.longitude + (target.position.longitude - position.longitude) * move,
    );
    final there =
        headingDelta(nextBearing, target.bearing).abs() < 0.2 && metersBetween(nextPosition, target.position) < 0.05;
    return there
        ? target
        : MapFollow(
            position: nextPosition,
            bearing: nextBearing,
            zoom: target.zoom,
            compass: target.compass,
            pitch: target.pitch,
            overhead: target.overhead,
            user: target.user,
            icon: target.icon,
            motion: target.motion,
          );
  }

  /// The camera showing [other] doesn't need to move for this one: same place, zoom and tilt, less than half a degree
  /// apart
  bool sameView(MapFollow other) =>
      position == other.position &&
      zoom == other.zoom &&
      pitch == other.pitch &&
      overhead == other.overhead &&
      headingDelta(bearing, other.bearing).abs() < 0.5;
}

/// The heading of the follow camera, for the maps: the device's (kept from [deviceHeadingProvider] while the follow
/// asks for it) or the way's
class FollowHeading {
  /// New headings for the camera at most this often (they come about 16 times a second; the map glides between them)
  static const turnInterval = Duration(milliseconds: 50);

  /// The device turning less than this from the heading shown doesn't turn the map (degrees): a phone held still never
  /// gives quite the same heading twice (indoors, lying on a table, it wanders by 15°), and each turn of the camera
  /// has the map drawn for a good part of a second
  static const deadBand = 6.0;

  /// Headings this far apart from one to the next (degrees, about 25° a second) are a real turn: followed closely,
  /// without [deadBand]
  static const turnStep = 1.5;

  /// The device's heading the camera shows, null without compass or while nothing is followed with it
  double? device;

  /// The device's last heading, shown or not
  double? _last;

  Timer? _wait;
  bool _pending = false;

  /// [follow] with the device's heading when it asks for it and one is known
  MapFollow apply(MapFollow follow) => follow.compass && device != null ? follow.withBearing(device!) : follow;

  /// Keeps the device's [heading] and calls [turn] now, or at the end of the current [turnInterval]: the last heading
  /// is always shown, even when the device stops turning in between. Within [deadBand] of the heading shown, nothing,
  /// unless the device is turning.
  void update(double heading, void Function() turn) {
    final last = _last;
    _last = heading;
    final shown = device;
    final turning = last != null && headingDelta(last, heading).abs() >= turnStep;
    if (shown != null && !turning && headingDelta(shown, heading).abs() < deadBand) {
      return;
    }
    device = heading;
    _turn(turn);
  }

  void _turn(void Function() turn) {
    if (_wait != null) {
      _pending = true;
      return;
    }
    turn();
    _wait = Timer(turnInterval, () {
      _wait = null;
      if (_pending) {
        _pending = false;
        _turn(turn);
      }
    });
  }

  /// GO on foot or by bike: the device's heading turns the map (the sensor only runs meanwhile, and while the app is on
  /// screen: [deviceHeadingProvider]). Called while the map builds; [turn] moves the camera to the follow again, with
  /// the new heading
  void watch(WidgetRef ref, MapFollow? follow, void Function() turn) {
    if (follow?.compass ?? false) {
      ref.listen(deviceHeadingProvider, (_, next) {
        final heading = next.value;
        if (heading != null) {
          update(heading, turn);
        }
      });
    } else {
      device = null;
      _last = null;
    }
  }

  void dispose() => _wait?.cancel();
}

/// What a screen shows on the map, and where the camera should go.
/// A line of the network drawn under everything else (the home map's metro, trains, trams, buses close up): one
/// layer for all of them, each in its color, thinner further out
class NetworkLine {
  const NetworkLine({required this.id, required this.color, required this.lines, this.weight = 1, this.offsets = const [], this.local = false});

  final String id;
  final Color color;
  final List<List<LatLng>> lines;

  /// How thick next to the others (a bus thinner than a train)
  final double weight;

  /// One per line of [lines] (0 for those missing): how far it is drawn from where it runs, in line widths to the right
  /// of its way, the lines sharing a stretch side by side (MapLibre's `line-offset`; the tests' flutter_map draws them
  /// where they run)
  final List<double> offsets;

  /// Drawn for the part of the map shown only (the buses), others at each move of the map: under the lines of the whole
  /// network, and apart from them
  final bool local;

  /// The offset of [lines]' [index]th
  double offsetOf(int index) => index < offsets.length ? offsets[index] : 0;
}

class MapOverlay {
  const MapOverlay({
    this.pins = const [],
    this.paths = const [],
    this.network = const [],
    this.fit = const [],
    this.follow,
    this.opening = const [],
  });

  static const empty = MapOverlay();

  final List<MapPin> pins;
  final List<MapPath> paths;

  /// Under the paths: the lines of the network, the first at the bottom
  final List<NetworkLine> network;

  /// Points to frame when the overlay is shown; empty to leave the camera where it is
  final List<LatLng> fit;

  /// Instead of framing [fit], the camera follows the user (until they move the map themselves)
  final MapFollow? follow;

  /// Points framed once, when the map opens on the user (the home page: the user and the stops closest to them), unless
  /// the user moved the map or a page framed something first
  final List<LatLng> opening;

  MapOverlay withFollow(MapFollow? follow) =>
      MapOverlay(pins: pins, paths: paths, network: network, fit: fit, follow: follow, opening: opening);
}

/// A position of the user and how sure it is: the accuracy (m) of the fix it comes from, null when unknown
typedef UserPosition = ({LatLng position, double? accuracy});

/// Position shown as the user dot instead of the regular one (GO mode: more frequent fixes, smoothed between them), with
/// the accuracy of the fix it goes to; the map following the user follows it too
class PreciseUserPosition extends Notifier<UserPosition?> {
  @override
  UserPosition? build() => null;

  void set(LatLng? position, {double? accuracy}) =>
      state = position == null ? null : (position: position, accuracy: accuracy);
}

final preciseUserPositionProvider = NotifierProvider<PreciseUserPosition, UserPosition?>(PreciseUserPosition.new);

/// Overlays by route location: the map shows the one of the current page, so going back restores the previous one.
class MapOverlays extends Notifier<Map<String, MapOverlay>> {
  @override
  Map<String, MapOverlay> build() => const {};

  void set(String location, MapOverlay overlay) => state = {...state, location: overlay};

  void remove(String location) {
    // Called after the page is gone: the whole app may be gone too
    if (ref.mounted) {
      state = {...state}..remove(location);
    }
  }
}

final mapOverlaysProvider = NotifierProvider<MapOverlays, Map<String, MapOverlay>>(MapOverlays.new);

/// Location of the page shown in the panel, kept up to date by the router
class RouterLocation extends Notifier<String> {
  @override
  String build() => '/';

  void update(String location) {
    if (location != state) {
      state = location;
    }
  }
}

final routerLocationProvider = NotifierProvider<RouterLocation, String>(RouterLocation.new);

/// What the maps show: the overlay of the current page, where the user dot goes (the smoothed position when there is
/// one, GO's, else the regular one) and how sure that position is (the accuracy of its fix in meters, for the circle
/// around the dot; null when unknown). A follow of the user goes on the smoothed position too, so that the camera and
/// the dot agree; a vehicle followed keeps its own, the dot staying on the user.
({MapOverlay overlay, LatLng? user, double? accuracy}) watchMapView(WidgetRef ref) {
  final location = ref.watch(routerLocationProvider);
  final page = ref.watch(mapOverlaysProvider.select((overlays) => overlays[location])) ?? MapOverlay.empty;
  final precise = ref.watch(preciseUserPositionProvider);
  if (precise == null) {
    return (overlay: page, user: ref.watch(userLocationProvider).value, accuracy: ref.watch(userAccuracyProvider));
  }
  final follow = page.follow;
  final overlay = follow != null && follow.user ? page.withFollow(follow.withPosition(precise.position)) : page;
  return (overlay: overlay, user: precise.position, accuracy: precise.accuracy);
}

/// Publishes [overlay] for the page it is in while the page exists.
class MapOverlayScope extends ConsumerStatefulWidget {
  const MapOverlayScope({super.key, required this.overlay, required this.child});

  final MapOverlay overlay;
  final Widget child;

  @override
  ConsumerState<MapOverlayScope> createState() => _MapOverlayScopeState();
}

class _MapOverlayScopeState extends ConsumerState<MapOverlayScope> {
  String? _location;
  late final MapOverlays _overlays = ref.read(mapOverlaysProvider.notifier);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final before = _location;
    _location = GoRouterState.of(context).uri.toString();
    // The same page at another address (its parameters replaced: a line's vehicle opened): its overlay moves there
    if (before != null && before != _location) {
      Future.microtask(() => _overlays.remove(before));
    }
    _publish();
  }

  @override
  void didUpdateWidget(MapOverlayScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.overlay != widget.overlay) {
      _publish();
    }
  }

  void _publish() {
    final location = _location;
    if (location != null) {
      // Not during build: providers can't be modified while widgets build
      Future.microtask(() {
        if (mounted) {
          _overlays.set(location, widget.overlay);
        }
      });
    }
  }

  @override
  void dispose() {
    final location = _location;
    if (location != null) {
      Future.microtask(() => _overlays.remove(location));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
