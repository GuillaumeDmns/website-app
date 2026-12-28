import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/fresh_answers.dart';

import '../../support/fake_backend.dart';

void main() {
  var now = DateTime(2026, 12, 12, 18);
  setUp(() => now = DateTime(2026, 12, 12, 18));

  (FakeBackend, Dio) client() {
    final backend = FakeBackend();
    return (backend, backend.dio()..interceptors.add(FreshAnswers(now: () => now)));
  }

  test('the same answer is not asked again while the server says it is the latest', () async {
    final (backend, dio) = client();
    backend.on('GET', '/api/v2/stops/*/departures', (_) => const FakeResponse({'lines': <Object>[]}, maxAge: 31));

    await dio.get<Object>('/api/v2/stops/IDFM:70001/departures', queryParameters: {'limit': 5});
    now = now.add(const Duration(seconds: 20));
    final again = await dio.get<Object>('/api/v2/stops/IDFM:70001/departures', queryParameters: {'limit': 5});

    expect(again.data, {'lines': <Object>[]});
    // What is left of it: the next refresh is due then
    expect(maxAgeOf(again), const Duration(seconds: 11));
    expect(backend.requests, hasLength(1));

    // Another stop, another answer; and this one once it is renewed
    await dio.get<Object>('/api/v2/stops/IDFM:70002/departures', queryParameters: {'limit': 5});
    now = now.add(const Duration(seconds: 11));
    await dio.get<Object>('/api/v2/stops/IDFM:70001/departures', queryParameters: {'limit': 5});
    expect(backend.requests, hasLength(3));
  });

  test('what the server says nothing of is always asked', () async {
    final (backend, dio) = client();
    backend.get('/api/v2/me/favorites', <Object>[]);

    await dio.get<Object>('/api/v2/me/favorites');
    await dio.get<Object>('/api/v2/me/favorites');

    expect(backend.requests, hasLength(2));
  });

  test('offline, where the vehicles are is asked again; the rest is still given', () async {
    final backend = FakeBackend();
    var offline = false;
    final dio = backend.dio()..interceptors.add(FreshAnswers(now: () => now, offline: () => offline));
    const paths = ['/api/v2/lines/C01371/vehicles', '/api/v2/lines/C01371/run', '/api/v2/lines/C01371'];
    for (final path in paths) {
      backend.on('GET', path, (_) => const FakeResponse(<Object>[], maxAge: 31));
      await dio.get<Object>(path);
    }
    offline = true;
    for (final path in paths) {
      await dio.get<Object>(path);
    }

    expect([for (final path in paths) backend.requestsTo(path).length], [2, 2, 1]);
  });

  test('errors are not kept, nor the large answers asked once', () async {
    final (backend, dio) = client();
    backend.on('GET', '/api/v2/traffic', (_) => const FakeResponse({'status': 503}, status: 503, maxAge: 60));
    backend.on('GET', '/api/v2/stations', (_) => const FakeResponse(<Object>[], maxAge: 600));

    for (var i = 0; i < 2; i++) {
      await expectLater(dio.get<Object>('/api/v2/traffic'), throwsA(isA<DioException>()));
      await dio.get<Object>('/api/v2/stations');
    }

    expect(backend.requests, hasLength(4));
  });
}
