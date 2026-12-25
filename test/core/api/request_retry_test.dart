import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/api_exception.dart';
import 'package:website_app/core/api/request_retry.dart';
import 'package:website_app/core/offline/offline_cache.dart';
import 'package:website_app/features/home/line_paths.dart';
import 'package:website_app/features/home/map_stops.dart';
import 'package:website_app/features/journey/journey_providers.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/features/stops/stop_screen.dart';
import 'package:website_app/features/traffic/traffic_providers.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/fake_backend.dart';
import '../../support/standard_backend.dart';
import '../../support/test_container.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useLocale(const Locale('fr'));

  Iterable<Duration> waits(Object error) => Iterable.generate(20, (count) => retryRequest(count, error)).takeWhile((wait) => wait != null).cast();

  test('an answer of the backend is never asked again on its own', () {
    for (final status in [400, 401, 404, 429, 500]) {
      expect(waits(ApiException('', statusCode: status)), isEmpty, reason: '$status');
    }
    expect(waits(const ApiException('', statusCode: 503, code: 'prim_unavailable')), isEmpty);
    expect(waits(StateError('a bug')), isEmpty);
  });

  test('no answer, or the server restarting: three times, further and further apart', () {
    const expected = [Duration(seconds: 1), Duration(seconds: 5), Duration(seconds: 15)];
    expect(waits(const ApiException('')), expected);
    expect(waits(const ApiException('', statusCode: 503)), expected);
  });

  testWidgets('a stop unknown is asked once, a stop without network four times, a journey search once', (tester) async {
    final backend = standardBackend();
    final container = testContainer(backend);
    backend.on('GET', '/api/v2/stops/*', (_) => FakeResponse.problem(404));
    container.listen(stopAreaProvider('IDFM:0'), (_, _) {});
    await tester.pump(const Duration(minutes: 1));
    expect(backend.requestsTo('/api/v2/stops/IDFM:0').length, 1);

    backend.down = true;
    container.listen(stopAreaProvider('IDFM:1'), (_, _) {});
    final journey = journeyPlanProvider(JourneyRequest(from: const JourneyPlace.point(name: 'A', lat: 48.86, lon: 2.35), to: const JourneyPlace.point(name: 'B', lat: 48.85, lon: 2.39)));
    container.listen(journey, (_, _) {});
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(backend.requestsTo('/api/v2/stops/IDFM:1').length, 4);
    expect(backend.requestsTo('/api/v2/journeys'), hasLength(1));
    expect(container.read(journey).isLoading, isFalse);

    // The network back: the page's stop comes on its own, the search waits for a gesture
    backend.down = false;
    container.invalidate(trafficProvider);
    container.listen(trafficProvider, (_, _) {});
    await tester.pump(const Duration(seconds: 1));
    expect(container.read(offlineProvider), isNull);
    expect(backend.requestsTo('/api/v2/journeys'), hasLength(1));
    container.dispose();
  });

  testWidgets("the app opened without network: the map's lines and stations come once it is back, not asked again after", (tester) async {
    final backend = standardBackend()..down = true;
    final container = testContainer(backend);
    container.listen(stationsProvider, (_, _) {});
    container.listen(guidedLinePathsProvider, (_, _) {});
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(container.read(stationsProvider).hasError, isTrue);

    backend.down = false;
    container.listen(trafficProvider, (_, _) {});
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(container.read(stationsProvider).value, isNotNull);
    expect(container.read(guidedLinePathsProvider).value, isNotNull);

    final asked = backend.requestsTo('/api/v2/stations').length;
    backend.down = true;
    container.invalidate(trafficProvider);
    await tester.pump(const Duration(seconds: 1));
    backend.down = false;
    await tester.pump(const Duration(seconds: 30));
    expect(backend.requestsTo('/api/v2/stations'), hasLength(asked));
    container.dispose();
  });
}
