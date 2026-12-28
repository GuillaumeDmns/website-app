import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../platform/app_shown.dart';
import '../storage/answers_store.dart';
import '../storage/local_store.dart';

/// When the app last fell back on cached data because the server could not be reached; null while online
class OfflineController extends Notifier<DateTime?> {
  @override
  DateTime? build() => null;

  void offline(DateTime dataAt) {
    if (state == null || dataAt.isBefore(state!)) {
      state = dataAt;
    }
  }

  void online() {
    if (state != null) {
      state = null;
    }
  }
}

/// Oldest cached data shown since the server stopped answering, null when online
final offlineProvider = NotifierProvider<OfflineController, DateTime?>(OfflineController.new);

/// Light offline mode: the last answers of the read endpoints (stops, lines, timetables, favorites, traffic,
/// journeys…) are kept on the device, and served when the server can't be reached. Real-time-only endpoints
/// (vehicles, where one is, the departures of a ride, those measured, Vélib, search, addresses of a point) are not kept:
/// stale data there would mislead; nor the stops and the buses' paths of the part of the map shown, a new answer at each
/// move of the map, which took the place of the stops, lines and timetables looked at. The first and last rides of a day
/// (`rides/span`) are the schedule's.
class OfflineCacheInterceptor extends Interceptor {
  OfflineCacheInterceptor({
    required this.store,
    required this.onOffline,
    required this.onOnline,
    this.flushAfter = const Duration(minutes: 5),
  });

  /// The answers wait in memory at most this long before they are written to the device
  final Duration flushAfter;

  final LocalStore store;
  final void Function(DateTime dataAt) onOffline;
  final void Function() onOnline;

  static final _excluded = RegExp(r'/(vehicles|run|departed|rides(?!/span)|bikes|search|reverse)\b|^/api/v2/(nearby|stops|line-paths/bus)$|^/api/v2/me(/export|/api-tokens)?$');

  /// Not kept, but said offline when the server can't be reached: the pages of a line and of a vehicle ask nothing else
  /// every 30 s, and nothing said why their vehicles were gone
  static final _whereVehiclesAre = RegExp(r'^/api/v2/lines/[^/]+/(vehicles|run)$');

  /// Among a request's `extra`: its answer is kept elsewhere (`NetworkAnswers`)
  static const keptApart = 'keptApart';

  static bool _cacheable(RequestOptions options) =>
      options.method == 'GET' &&
      options.path.startsWith('/api/v2/') &&
      !_excluded.hasMatch(options.path) &&
      options.extra[keptApart] != true;

  static String _key(RequestOptions options) => '${options.uri.path}?${options.uri.query}';

  /// The answers not written to the device yet, the latest of each request, oldest first. They are written together,
  /// never each one as it comes (several every 30 s on the home page): when the app leaves the screen ([flush],
  /// `offlineCacheProvider`), and after [flushAfter] at the latest.
  final _pending = <String, KeptAnswer>{};
  Timer? _flushTimer;

  /// One change at a time: two at once would leave answers behind (never cleared then)
  Future<void> _saving = Future.value();

  /// Writes the answers waiting in memory to the device
  Future<void> flush() {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_pending.isEmpty) {
      return _saving;
    }
    final entries = Map.of(_pending);
    _pending.clear();
    return _saving = _saving.then((_) => store.answers.save(entries));
  }

  /// Every answer kept, written or not (sign-in, sign-out: another account must not see them)
  Future<void> clearAll() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _pending.clear();
    return _saving = _saving.then((_) => store.answers.clear());
  }

  /// The app closes: what waits is written, nothing is kept for later
  void dispose() {
    flush();
  }

  @override
  void onResponse(Response<dynamic> response, ResponseInterceptorHandler handler) {
    onOnline();
    final data = response.data;
    if (_cacheable(response.requestOptions) && response.statusCode == 200 && data != null) {
      // The latest one last
      final key = _key(response.requestOptions);
      _pending.remove(key);
      _pending[key] = (at: DateTime.now(), data: data);
      _flushTimer ??= Timer(flushAfter, flush);
    }
    handler.next(response);
  }

  @override
  Future<void> onError(DioException err, ErrorInterceptorHandler handler) async {
    // No answer at all: network down or server unreachable (not a request given up by the app itself)
    final unreachable = err.response == null && err.type != DioExceptionType.cancel;
    if ((unreachable || _restarting(err.response)) && _cacheable(err.requestOptions)) {
      final key = _key(err.requestOptions);
      final cached = _pending[key] ?? await store.answers.read(key);
      if (cached != null) {
        final at = cached.at;
        onOffline(at);
        return handler.resolve(Response<dynamic>(
          requestOptions: err.requestOptions,
          data: cached.data,
          statusCode: 200,
          extra: {'offlineAt': at},
        ));
      }
      if (unreachable) {
        onOffline(DateTime.now());
      }
    } else if (unreachable && err.type != DioExceptionType.receiveTimeout && _whereVehiclesAre.hasMatch(err.requestOptions.path)) {
      // (a server too slow to say where they are answers the rest)
      onOffline(DateTime.now());
    }
    handler.next(err);
  }

  /// The proxy answering in place of the server, which is restarting (an update): the backend's own 503 say why, in a
  /// `code` (a quota used up, real time down)
  static bool _restarting(Response<dynamic>? response) =>
      const {502, 503, 504}.contains(response?.statusCode) && (response!.data is! Map || (response.data as Map)['code'] == null);
}

/// The app's offline cache: its answers are written when the app leaves the screen (screen off, another app, a tab
/// hidden), where a process may be stopped without notice, and before a desktop window closes, which ends the process at
/// once: without waiting for them, what was looked at in the last minutes was missing at the next start
final offlineCacheProvider = Provider<OfflineCacheInterceptor>((ref) {
  final cache = OfflineCacheInterceptor(
    store: ref.watch(localStoreProvider),
    onOffline: (at) => ref.read(offlineProvider.notifier).offline(at),
    onOnline: () => ref.read(offlineProvider.notifier).online(),
  );
  ref.listen(appShownProvider, (_, shown) {
    if (!shown) {
      cache.flush();
    }
  });
  final exit = AppLifecycleListener(onExitRequested: () async {
    // Never holding the window back for long, whatever the disk does
    await cache.flush().timeout(const Duration(seconds: 2), onTimeout: () {});
    return AppExitResponse.exit;
  });
  ref.onDispose(exit.dispose);
  ref.onDispose(cache.dispose);
  return cache;
});
