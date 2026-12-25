import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/api_exception.dart';
import 'package:website_app/core/storage/answer_files_io.dart';
import 'package:website_app/core/storage/network_answers.dart';
import 'package:website_app/features/home/line_paths.dart';
import 'package:website_app/features/home/map_stops.dart';

import '../../support/fake_backend.dart';
import '../../support/memory_store.dart';
import '../../support/samples.dart';
import '../../support/test_container.dart';

void main() {
  late FakeBackend backend;
  late Directory folder;
  var etag = 'W/"1"';
  var paths = <Object?>[];

  setUp(() {
    folder = Directory.systemTemp.createTempSync('network');
    addTearDown(() => folder.deleteSync(recursive: true));
    etag = 'W/"1"';
    paths = [
      {'line': metro1.toJson(), 'paths': [[[2.34, 48.85], [2.35, 48.86]]]},
    ];
    backend = FakeBackend()
      ..on('GET', '/api/v2/line-paths', (request) => request.headers['If-None-Match'] == etag
          ? const FakeResponse(null, status: 304)
          : FakeResponse(paths, etag: etag));
  });

  /// The app started: its container, the network's map kept in files
  start() => testContainer(backend, store: MemoryStore()..network = NetworkAnswers(AnswerFiles(folder, maxLength: NetworkAnswers.maxLength)));

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('the lines of an earlier start show without network, and are not sent again while they are the latest', () async {
    paths = [
      for (var i = 0; i < 3000; i++)
        {'line': metro1.toJson(), 'paths': [[[2.34, 48.85], [2.35, 48.86]]]},
    ];
    expect(await start().read(guidedLinePathsProvider.future), hasLength(3000));

    backend.down = true;
    expect(await start().read(guidedLinePathsProvider.future), hasLength(3000));

    await until(() => backend.requestsTo('/api/v2/line-paths').length == 2);

    backend.down = false;
    final app = start();
    var shown = 0;
    app.listen(guidedLinePathsProvider, (_, next) => shown += next.hasValue ? 1 : 0);
    final asked = backend.requestsTo('/api/v2/line-paths').length;
    final kept = await app.read(guidedLinePathsProvider.future);
    await until(() => backend.requestsTo('/api/v2/line-paths').length > asked);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(backend.requestsTo('/api/v2/line-paths'), hasLength(asked + 1));
    expect(backend.requestsTo('/api/v2/line-paths').last.headers['If-None-Match'], 'W/"1"');
    // Nothing drawn again
    expect(app.read(guidedLinePathsProvider).value, same(kept));
    expect(shown, 1);
  });

  test('changed since, they are shown as kept, then as they are now, and kept so', () async {
    await start().read(guidedLinePathsProvider.future);
    etag = 'W/"2"';
    paths = [...paths, {'line': rerA.toJson(), 'paths': [[[2.34, 48.85], [2.4, 48.86]]]}];

    final app = start();
    app.listen(guidedLinePathsProvider, (_, _) {});
    expect(await app.read(guidedLinePathsProvider.future), hasLength(1));
    await until(() => app.read(guidedLinePathsProvider).value?.length == 2);
    expect(app.read(guidedLinePathsProvider).value, hasLength(2));
    // Once: not asked again for having been read again
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(backend.requestsTo('/api/v2/line-paths'), hasLength(2));

    backend.down = true;
    expect(await start().read(guidedLinePathsProvider.future), hasLength(2));
  });

  test('a backend without ETag, or no place to keep them: asked at each start, as before', () async {
    backend.get('/api/v2/stations', [chatelet.toJson()]);
    expect(await start().read(stationsProvider.future), hasLength(1));
    expect(await start().read(stationsProvider.future), hasLength(1));
    expect(backend.requestsTo('/api/v2/stations'), hasLength(2));

    final without = testContainer(backend, store: MemoryStore());
    expect(await without.read(stationsProvider.future), hasLength(1));
  });

  test('never kept and out of reach: an error, asked again by whoever reads it next', () async {
    backend.down = true;
    final app = start();
    app.listen(stationsProvider, (_, _) {});
    await until(() => app.read(stationsProvider).hasError);
    expect(app.read(stationsProvider).error, isA<ApiException>());
    backend
      ..down = false
      ..get('/api/v2/stations', [chatelet.toJson()]);
    app.invalidate(stationsProvider);
    expect(await app.read(stationsProvider.future), hasLength(1));
  });
}
