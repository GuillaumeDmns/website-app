import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../platform/app_shown.dart';

/// Meters moved before the regular position (the map's dot, nearby departures) changes
const regularDistanceFilter = 25;

/// Not having moved that far for this long, the user is still (at a stop, at home): the device looks for the position
/// every [stillInterval] until they move. Android turns its GPS off between two looks from 10 s apart, where the
/// regular 5 s keep it on all the while the app is shown (a fifth of what the app took of the battery on 12 December
/// 2026); on foot, [regularDistanceFilter] takes as long.
const stillAfter = Duration(seconds: 45);
const stillInterval = Duration(seconds: 20);

/// A fix surer than this (m) says where a still user is: without one yet, the GPS goes on looking for it
const _sureFix = 50.0;

/// How often GO needs a position fix, whatever the distance moved (a user waiting at a stop must not look like one
/// without GPS)
@immutable
class LocationNeed {
  const LocationNeed(this.interval);

  final Duration interval;

  @override
  bool operator ==(Object other) => other is LocationNeed && other.interval == interval;

  @override
  int get hashCode => interval.hashCode;

  @override
  String toString() => 'LocationNeed(${interval.inMilliseconds} ms)';
}

/// The device's position fixes, for the whole app. Geolocator keeps a single stream of positions on Android (a second
/// request gets the first one's stream, its settings included), so the app has this one feed: the regular settings
/// (the map's dot and the nearby departures: a fix every 25 m), opened again with GO's [need] while a journey is
/// followed, and back after. Closed while nobody listens, and while the app is not on screen unless GO needs it (its
/// foreground service keeps the journey followed with the screen off).
class PositionFeed {
  PositionFeed({
    Stream<Position> Function(LocationSettings settings)? open,
    Stream<bool> Function()? serviceEnabled,
    Duration standing = stillAfter,
  })  : _standingFor = standing,
        _open = open ?? _geolocator,
        // The device's status goes with the device's fixes: fixes of the tests' have none unless given
        _serviceEnabled = serviceEnabled ?? (open == null ? _geolocatorService : () => const Stream.empty());

  static Stream<Position> _geolocator(LocationSettings settings) => Geolocator.getPositionStream(locationSettings: settings);

  /// The device's location turned on or off (Android, iOS, macOS); nothing elsewhere
  static Stream<bool> _geolocatorService() {
    if (kIsWeb || !(defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS)) {
      return const Stream.empty();
    }
    return Geolocator.getServiceStatusStream().map((status) => status == ServiceStatus.enabled);
  }

  final Stream<Position> Function(LocationSettings settings) _open;
  final Stream<bool> Function() _serviceEnabled;

  /// The device's location turned on (true) or off (false), as it changes
  Stream<bool> get serviceEnabled => _serviceEnabled();

  /// The device's stream opened again with the same settings: Android's ends when the location is turned off, and
  /// gives nothing once it is back until asked again
  void reopen() {
    _opened = null;
    _update();
  }
  late final _fixes = StreamController<Position>.broadcast(onListen: _update, onCancel: _update);
  StreamSubscription<Position>? _subscription;

  /// What the device's stream was last opened for: null while closed
  ({LocationNeed? need, bool still})? _opened;

  /// The user hasn't moved for [stillAfter], from [_stood] ([regularDistanceFilter] away from it at most)
  bool _still = false;
  Position? _stood;
  Timer? _standing;
  final Duration _standingFor;
  LocationNeed? _need;
  LocationNeed? _shownNeed;
  bool _shown = true;
  bool _disposed = false;

  /// Changes waiting for the previous stream to be closed (Geolocator only forgets it then)
  Future<void> _switching = Future.value();

  /// The fixes as they come; errors (location turned off…) are passed on
  Stream<Position> get fixes => _fixes.stream;

  /// What GO needs now, null when no journey is followed
  LocationNeed? get need => _need;

  set need(LocationNeed? need) {
    if (need != _need) {
      _need = need;
      _restart();
      _update();
    }
  }

  /// What the page shown needs, with the app on screen only (looking for the vehicle the user is in): GO's goes first
  set shownNeed(LocationNeed? need) {
    if (need != _shownNeed) {
      _shownNeed = need;
      _restart();
      _update();
    }
  }

  /// What the device is asked now: GO's need, else the page's while it shows
  LocationNeed? get _asked => _need ?? (_shown ? _shownNeed : null);

  /// The app is on screen
  set shown(bool shown) {
    if (shown != _shown) {
      _shown = shown;
      _restart();
      _update();
    }
  }

  /// Maybe moving again: the position looked for as often as at first
  void _restart() {
    _standing?.cancel();
    _standing = null;
    _stood = null;
    _still = false;
  }

  void _onFix(Position fix) {
    _fixes.add(fix);
    // Android only: the others' settings have no interval, their distance alone saves the battery
    if (_asked != null || kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    final stood = _stood;
    if (stood == null ||
        Geolocator.distanceBetween(stood.latitude, stood.longitude, fix.latitude, fix.longitude) >= regularDistanceFilter) {
      _restart();
      _stood = fix;
      _update();
    }
    // Where they are is known well enough: still, unless they move meanwhile
    if (!_still && fix.accuracy <= _sureFix) {
      _standing ??= Timer(_standingFor, () {
        _standing = null;
        _still = true;
        _update();
      });
    }
  }

  /// Whether the device's stream is open, and for what (for the tests)
  ({LocationNeed? need})? get opened => switch (_opened) {
        final opened? => (need: opened.need),
        null => null,
      };

  void _update() {
    final wanted = !_disposed && _fixes.hasListener && (_shown || _need != null) ? (need: _asked, still: _asked == null && _still) : null;
    if (wanted == _opened) {
      return;
    }
    _opened = wanted;
    final previous = _subscription;
    _subscription = null;
    _switching = _switching.then((_) async {
      try {
        await previous?.cancel();
      } catch (_) {
        // Closed anyway
      }
      // Changed again meanwhile: the latest change opens it
      if (_disposed || wanted == null || wanted != _opened || _subscription != null) {
        return;
      }
      try {
        _subscription = _open(settingsFor(wanted.need, still: wanted.still)).listen(_onFix, onError: _fixes.addError);
      } catch (e) {
        _fixes.addError(e);
      }
    });
  }

  /// The device's settings: the app's regular ones, rarer for a [still] user, or GO's (every fix, at
  /// [LocationNeed.interval] where the platform allows choosing it)
  static LocationSettings settingsFor(LocationNeed? need, {bool still = false}) {
    if (need == null && still) {
      return AndroidSettings(accuracy: LocationAccuracy.high, distanceFilter: regularDistanceFilter, intervalDuration: stillInterval);
    }
    if (need == null) {
      return const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: regularDistanceFilter);
    }
    if (kIsWeb) {
      return WebSettings(accuracy: LocationAccuracy.best, distanceFilter: 0, maximumAge: Duration.zero);
    }
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => AndroidSettings(accuracy: LocationAccuracy.best, distanceFilter: 0, intervalDuration: need.interval),
      // On iOS the fixes go on with the app in the background (the `location` background mode of Info.plist; the blue
      // pill in the status bar says so), so that GO follows the journey with the screen off, as Android's service does
      TargetPlatform.iOS || TargetPlatform.macOS => AppleSettings(
          accuracy: LocationAccuracy.bestForNavigation,
          distanceFilter: 0,
          activityType: ActivityType.otherNavigation,
          pauseLocationUpdatesAutomatically: false,
          allowBackgroundLocationUpdates: true,
          showBackgroundLocationIndicator: true,
        ),
      _ => const LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: 0),
    };
  }

  void dispose() {
    _disposed = true;
    _standing?.cancel();
    _subscription?.cancel();
    _subscription = null;
    _fixes.close();
  }
}

final positionFeedProvider = Provider<PositionFeed>((ref) {
  final feed = PositionFeed();
  ref.listen(appShownProvider, (_, shown) => feed.shown = shown, fireImmediately: true);
  ref.onDispose(feed.dispose);
  return feed;
});
