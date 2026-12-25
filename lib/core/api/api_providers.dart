import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/auth/auth_controller.dart';
import '../auth/token_store.dart';
import '../config.dart';
import '../offline/offline_cache.dart';
import '../platform/app_shown.dart';
import '../utils/refresh.dart';
import '../utils/wall_clock.dart';
import '../storage/local_store.dart';
import 'auth_api.dart';
import 'auth_interceptor.dart';
import 'client_headers.dart';
import 'connections_stub.dart' if (dart.library.io) 'connections_io.dart';
import 'fresh_answers.dart';
import 'mobility_api.dart';

final tokenStoreProvider = Provider<TokenStore>((ref) => TokenStore());

/// How the app's clients reach the backend, the home screen widget's in the background too: a server that accepts and
/// never answers (a tunnel, a Wi-Fi sign-in page) is given up on
BaseOptions backendOptions() => BaseOptions(
      baseUrl: AppConfig.apiBaseUrl,
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 20),
    );

/// New clients of the backend (the tests give them a fake backend), all on the same connections, kept from a request to
/// the next ([keptConnections]; the browser's own on the web) until the app leaves the screen, unless GO goes on there
final dioFactoryProvider = Provider<Dio Function()>((ref) {
  final connections = keptConnections();
  if (connections != null) {
    Timer? left;
    ref.listen(appShownProvider, (_, shown) {
      left?.cancel();
      if (!shown) {
        // After what is sent as the app leaves (the statistics, the widgets), before the system freezes it
        left = Timer(const Duration(seconds: 5), () {
          if (!ref.read(followedOffScreenProvider)) {
            closeIdleConnections(connections);
          }
        });
      }
    });
    ref.onDispose(() {
      left?.cancel();
      connections.close();
    });
  }
  return () {
    final dio = Dio(backendOptions());
    if (connections != null) {
      dio.httpClientAdapter = connections;
    }
    return dio;
  };
});

final authApiProvider = Provider<AuthApi>((ref) => AuthApi(ref.watch(dioFactoryProvider)()..interceptors.add(const ClientHeaders())));

/// Authenticated client
final apiDioProvider = Provider<Dio>((ref) {
  final dio = ref.watch(dioFactoryProvider)();
  // On the web, the browser keeps them itself
  if (!kIsWeb) {
    dio.interceptors.add(FreshAnswers(
      now: ref.watch(wallClockProvider),
      offline: () => ref.read(offlineProvider) != null,
    ));
  }
  dio.interceptors.add(const ClientHeaders());
  dio.interceptors.add(AuthInterceptor(
    tokenStore: ref.watch(tokenStoreProvider),
    authApi: ref.watch(authApiProvider),
    dio: dio,
    onSessionLost: () => ref.read(authControllerProvider.notifier).onSessionLost(),
  ));
  dio.interceptors.add(ref.watch(offlineCacheProvider));
  return dio;
});

final mobilityApiProvider = Provider<MobilityApi>((ref) => MobilityApi(ref.watch(apiDioProvider), network: ref.watch(localStoreProvider).network));

/// The API never given an answer kept for offline: the home screen widgets have their own copy, with its date, and an
/// old answer taken for a new one would be said fresh there
final widgetsApiProvider = Provider<MobilityApi>((ref) {
  final dio = ref.watch(apiDioProvider);
  return MobilityApi(dio.clone(
    interceptors: Interceptors()
      ..clear(keepImplyContentTypeInterceptor: false)
      ..addAll([
        for (final interceptor in dio.interceptors)
          // Its answers are kept all the same
          interceptor is OfflineCacheInterceptor ? InterceptorsWrapper(onResponse: interceptor.onResponse) : interceptor,
      ]),
  ));
});

extension CancellableApi on Ref {
  /// The API for what this provider reads itself: its requests still on their way are given up when it is disposed
  /// or built again (the page left, the text typed further, the map moved), instead of going on to the end for
  /// nobody, on the device's network and the backend's quotas. A provider refreshed ([RefreshEvery.refreshEvery]) is
  /// when the backend says its answer will be renewed; one that failed for want of network, as soon as it is back (what
  /// is asked once while the app runs, the map's lines and stations, stayed missing until the app was closed).
  MobilityApi get mobilityApi {
    final cancelToken = CancelToken();
    onDispose(cancelToken.cancel);
    var unreachable = false;
    listen(offlineProvider, (since, now) {
      if (unreachable && since != null && now == null) {
        invalidateSelf();
      }
    });
    return watch(mobilityApiProvider).cancelledWith(cancelToken, onFresh: freshFor, onUnreachable: () => unreachable = true, onChanged: () {
      if (mounted) {
        invalidateSelf();
      }
    });
  }
}
