import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_providers.dart';
import '../map/map_overlay.dart';
import 'statistics.dart';

/// What the app reports of its own use, for the administration: counts added up on the device and sent at most every
/// hour (and when the app goes to the background) to `POST /api/v2/telemetry`, where they are summed per day over
/// every device. Never an identifier, a stop, a line, a position or an error's message: which feature was opened, the
/// type and place in the app's code of an error nobody caught, and how long loads took, nothing else. Kept in memory
/// only: what an app killed before sending had counted is lost. Nothing is counted nor sent while the user has turned
/// the statistics off (`sendStatisticsProvider`, privacy page).
class Telemetry {
  Telemetry(this._send, {bool Function()? enabled}) : _enabled = enabled ?? (() => true);

  /// Sends a batch; throws when it couldn't
  final Future<void> Function(Map<String, dynamic> batch) _send;

  /// Whether the user lets the app send its statistics, read at each count
  final bool Function() _enabled;

  /// Counts kept per name, as the backend caps them
  static const maxCount = 1000;

  /// Different names kept, as the backend caps them
  static const maxEntries = 50;

  final _features = <String, int>{};
  final _errors = <(String, String), int>{};
  final _timings = <String, List<int>>{};
  bool _sending = false;

  /// The telemetry of the app running, for the error handlers set before any provider (`main.dart`); null in tests
  /// that don't start the app
  static Telemetry? current;

  bool get isEmpty => _features.isEmpty && _errors.isEmpty && _timings.isEmpty;

  /// A feature opened: `stop`, `line`, `journey`, `go`, `map`, `search`, `traffic`, `bikes`, `favorite` (added)
  void feature(String name) {
    if (!_enabled()) {
      return;
    }
    if (_features.containsKey(name) || _features.length < maxEntries) {
      _features[name] = ((_features[name] ?? 0) + 1).clamp(0, maxCount);
    }
  }

  /// An error nobody caught: its type and the first place of the app's own code in [stack]
  void error(Object error, StackTrace? stack) {
    if (!_enabled()) {
      return;
    }
    final key = (errorKind(error), appFrame(stack));
    if (_errors.containsKey(key) || _errors.length < maxEntries) {
      _errors[key] = ((_errors[key] ?? 0) + 1).clamp(0, maxCount);
    }
  }

  /// How long [name] took: `startup`, `departures`, `journey`
  void timing(String name, Duration elapsed) {
    if (!_enabled()) {
      return;
    }
    final values = _timings[name] ?? (_timings.length < maxEntries ? (_timings[name] = []) : null);
    if (values != null && values.length < maxCount) {
      values.add(elapsed.inMilliseconds);
    }
  }

  /// What was counted since the last batch, as the backend reads it
  Map<String, dynamic> get batch => {
        'features': Map.of(_features),
        'errors': [
          for (final MapEntry(key: (kind, where), value: count) in _errors.entries) {'kind': kind, 'where': where, 'count': count},
        ],
        'timings': {for (final MapEntry(:key, :value) in _timings.entries) key: List.of(value)},
      };

  /// Forgets what was counted and not sent yet: the user turned the statistics off
  void clear() {
    _features.clear();
    _errors.clear();
    _timings.clear();
  }

  /// Sends what was counted, then forgets it; kept for the next time when the server can't be reached
  Future<void> flush() async {
    if (!_enabled()) {
      clear();
      return;
    }
    if (isEmpty || _sending) {
      return;
    }
    _sending = true;
    final sent = batch;
    final features = Map.of(_features);
    final errors = Map.of(_errors);
    final timings = {for (final MapEntry(:key, :value) in _timings.entries) key: value.length};
    try {
      await _send(sent);
      // Only what was sent: counted meanwhile stays
      for (final MapEntry(:key, :value) in features.entries) {
        _features.update(key, (count) => count - value);
      }
      _features.removeWhere((_, count) => count <= 0);
      for (final MapEntry(:key, :value) in errors.entries) {
        _errors.update(key, (count) => count - value);
      }
      _errors.removeWhere((_, count) => count <= 0);
      for (final MapEntry(:key, :value) in timings.entries) {
        _timings[key]!.removeRange(0, value);
      }
      _timings.removeWhere((_, values) => values.isEmpty);
    } catch (_) {
      // Kept for the next batch
    } finally {
      _sending = false;
    }
  }
}

/// An error's type as the backend accepts it (`FormatException`, `_TypeError`)
String errorKind(Object error) {
  final name = error.runtimeType.toString().replaceAll(RegExp(r'[^A-Za-z0-9_$<>]'), '_');
  final kind = RegExp(r'^[A-Za-z_$]').hasMatch(name) ? name : '_$name';
  return kind.length > 60 ? kind.substring(0, 60) : kind;
}

final _appFrame = RegExp(r'(?:package:|packages/)website_app/([A-Za-z0-9_./-]+\.dart)[ :](\d+)');

/// The first place of the app's own code in [stack] (`features/stops/stop_screen.dart:42`), `unknown` without one
/// (an error of Flutter or a package, or a minified web build)
String appFrame(StackTrace? stack) {
  final match = _appFrame.firstMatch(stack?.toString() ?? '');
  if (match == null) {
    return 'unknown';
  }
  final file = match.group(1)!;
  return '${file.length > 90 ? file.substring(file.length - 90) : file}:${match.group(2)}';
}

/// The feature a page of the app is (its path: `/stops/IDFM:71264`), null for the others (home, about…)
String? featureOfLocation(String location) {
  final path = Uri.tryParse(location)?.path ?? location;
  return switch (path) {
    '/journey' => 'journey',
    '/go' => 'go',
    '/search' => 'search',
    '/traffic' => 'traffic',
    _ when path.startsWith('/stops/') => 'stop',
    _ when path.startsWith('/lines/') => 'line',
    // A Vélib station's page, a point of the map's (its long press)
    _ when path.startsWith('/bikes/') => 'bikes',
    '/place' => 'map',
    _ => null,
  };
}

/// Pushed to the server every hour and when the app is hidden; the pages opened counted as the router shows them
final telemetryProvider = Provider<Telemetry>((ref) {
  final telemetry = Telemetry(
    (batch) => ref.read(mobilityApiProvider).sendTelemetry(batch),
    enabled: () => ref.read(sendStatisticsProvider),
  );
  Telemetry.current = telemetry;
  ref.listen(sendStatisticsProvider, (_, on) {
    if (!on) {
      telemetry.clear();
    }
  });
  final timer = Timer.periodic(const Duration(hours: 1), (_) => telemetry.flush());
  final lifecycle = AppLifecycleListener(onHide: () => unawaited(telemetry.flush()));
  ref.listen(routerLocationProvider, (previous, next) {
    final feature = featureOfLocation(next);
    final before = previous == null ? null : Uri.tryParse(previous)?.path;
    if (feature != null && Uri.tryParse(next)?.path != before) {
      telemetry.feature(feature);
    }
  });
  ref.onDispose(() {
    timer.cancel();
    lifecycle.dispose();
    if (Telemetry.current == telemetry) {
      Telemetry.current = null;
    }
  });
  return telemetry;
});
