import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/offline/offline_cache.dart';
import 'package:website_app/core/storage/answer_files_io.dart';
import 'package:website_app/core/storage/answers_store.dart';

import '../../support/fake_backend.dart';
import '../../support/memory_store.dart';

/// The device's documents, the answers in real files beside them
class _Device extends MemoryStore {
  _Device(this.folder);

  final Directory folder;

  @override
  late final AnswersStore answers = AnswerFiles(folder, earlier: LocalAnswers(this));
}

void main() {
  late Directory folder;
  late _Device device;
  final at = DateTime(2026, 12, 25, 8);

  setUp(() {
    folder = Directory('${Directory.systemTemp.createTempSync('answers').path}/offline');
    addTearDown(() => folder.parent.deleteSync(recursive: true));
    device = _Device(folder);
  });

  List<File> files() => folder.existsSync() ? folder.listSync().whereType<File>().toList() : const [];

  test('answers kept in files, nothing of them in the documents, read again once the server is out of reach', () async {
    final backend = FakeBackend();
    OfflineCacheInterceptor cache() => OfflineCacheInterceptor(store: device, onOffline: (_) {}, onOnline: () {});
    final before = cache();
    final dio = backend.dio()..interceptors.add(before);
    for (var line = 0; line < 60; line++) {
      backend.get('/api/v2/lines/C$line', {'id': 'C$line', 'name': 'Métro'});
      await dio.get<Object>('/api/v2/lines/C$line');
    }
    await before.flush();
    expect(files(), hasLength(60));
    expect(device.values, isEmpty);

    // The app started again, without network
    backend.down = true;
    final offline = backend.dio()..interceptors.add(cache());
    for (final line in [0, 31, 59]) {
      expect((await offline.get<Object>('/api/v2/lines/C$line')).data, {'id': 'C$line', 'name': 'Métro'});
    }
    await expectLater(offline.get<Object>('/api/v2/lines/C60'), throwsA(isA<DioException>()));
  });

  test('signed out while the answers are being written: nothing stays', () async {
    final backend = FakeBackend()..get('/api/v2/me/favorites', [1]);
    final cache = OfflineCacheInterceptor(store: device, onOffline: (_) {}, onOnline: () {});
    await (backend.dio()..interceptors.add(cache)).get<Object>('/api/v2/me/favorites');

    final writing = cache.flush();
    await cache.clearAll();
    await writing;
    expect(folder.existsSync(), isFalse);
  });

  test('the latest sixty stay, the oldest ones go', () async {
    await device.answers.save({for (var i = 0; i < 40; i++) 'old$i': (at: at, data: i)});
    for (final file in files()) {
      file.setLastModifiedSync(at);
    }
    await device.answers.save({for (var i = 0; i < 40; i++) 'new$i': (at: at, data: i)});

    expect(files(), hasLength(AnswersStore.maxAnswers));
    for (var i = 0; i < 40; i++) {
      expect(await device.answers.read('new$i'), (at: at, data: i));
    }
    // More at once than are kept: the latest ones
    await device.answers.save({for (var i = 0; i < 70; i++) 'more$i': (at: at, data: i)});
    expect(files(), hasLength(AnswersStore.maxAnswers));
    expect(await device.answers.read('more0'), isNull);
    expect(await device.answers.read('more69'), (at: at, data: 69));
  });

  test('too long an answer is not kept; a file cut or another request of the same name reads as none', () async {
    await device.answers.save({'long': (at: at, data: 'x' * AnswersStore.maxLength), 'cut': (at: at, data: 1)});
    expect(await device.answers.read('long'), isNull);

    final file = File('${folder.path}/${answerFileName('cut')}');
    final text = file.readAsStringSync();
    file.writeAsStringSync(text.substring(0, 10));
    expect(await device.answers.read('cut'), isNull);
    file.writeAsStringSync(text.replaceFirst('"cut"', '"other"'));
    expect(await device.answers.read('cut'), isNull);
  });

  test("an earlier version's answers are read until the first ones are kept in files, then forgotten", () async {
    await LocalAnswers(device).save({'traffic': (at: at, data: 'before')});
    device.values['locale'] = '"fr"';
    expect((await device.answers.read('traffic'))?.data, 'before');

    await device.answers.save({'stop': (at: at, data: 'now')});
    expect(device.values.keys, ['locale']);
    expect((await device.answers.read('stop'))?.data, 'now');
    expect(await device.answers.read('traffic'), isNull);
  });

  test('a file named after its request, the same at each start', () {
    // FNV-1a's own test vectors
    expect(answerFileName(''), 'cbf29ce484222325.json');
    expect(answerFileName('a'), 'af63dc4c8601ec8c.json');
    expect(answerFileName('foobar'), '85944171f73967e8.json');
  });

  test("the app's cache folder on Linux", () {
    String folderOf(Map<String, String> environment) => answersFolder('offline', environment: environment).path;
    expect(folderOf({'HOME': '/home/me'}), '/home/me/.cache/com.guillaumedamiens.app/dev.offline');
    expect(folderOf({'HOME': '/home/me', 'XDG_CACHE_HOME': '/caches'}), '/caches/com.guillaumedamiens.app/dev.offline');
    expect(folderOf({'HOME': '/home/me', 'XDG_CACHE_HOME': 'caches'}), '/home/me/.cache/com.guillaumedamiens.app/dev.offline');
  }, skip: !Platform.isLinux);
}
