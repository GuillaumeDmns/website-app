import 'dart:convert';

import 'local_store.dart';

/// An answer of the backend kept on the device, with when it came
typedef KeptAnswer = ({DateTime at, Object data});

/// Where the offline cache keeps the backend's answers on the device. Failures are ignored: it is only a cache.
/// One call at a time (`OfflineCacheInterceptor` queues them).
abstract interface class AnswersStore {
  /// Answers kept, the latest ones
  static const maxAnswers = 60;

  /// Bigger answers are not kept (localStorage holds about 5 MB on the web)
  static const maxLength = 300000;

  Future<KeptAnswer?> read(String key);

  /// Keeps [answers] (the latest last), beside those kept already
  Future<void> save(Map<String, KeptAnswer> answers);

  Future<void> clear();

  /// An answer as the JSON text kept, null when too long
  static String? encoded(KeptAnswer answer, {String? key, int longest = maxLength}) {
    final text = jsonEncode({'key': ?key, 'at': answer.at.toIso8601String(), 'data': answer.data});
    return text.length > longest ? null : text;
  }

  static KeptAnswer? decoded(Object? json) => switch (json) {
        {'data': final Object data} => (at: DateTime.tryParse('${json['at']}') ?? DateTime.now(), data: data),
        _ => null,
      };
}

/// The answers among the app's small documents: on the web, which has no files
class LocalAnswers implements AnswersStore {
  const LocalAnswers(this.store);

  final LocalStore store;

  static const _prefix = 'http_cache:';
  static const _indexKey = 'http_cache_index';

  @override
  Future<KeptAnswer?> read(String key) async => AnswersStore.decoded(await store.readJson('$_prefix$key'));

  @override
  Future<void> save(Map<String, KeptAnswer> answers) async {
    final written = <String>[];
    for (final MapEntry(:key, :value) in answers.entries) {
      if (AnswersStore.encoded(value) case final text?) {
        await store.writeEncoded('$_prefix$key', text);
        written.add('$_prefix$key');
      }
    }
    if (written.isEmpty) {
      return;
    }
    final keys = [...written.reversed, ...(await _index()).where((item) => !written.contains(item))];
    for (final old in keys.skip(AnswersStore.maxAnswers)) {
      await store.remove(old);
    }
    await store.writeJson(_indexKey, keys.take(AnswersStore.maxAnswers).toList());
  }

  @override
  Future<void> clear() async {
    for (final key in await _index()) {
      await store.remove(key);
    }
    await store.remove(_indexKey);
  }

  Future<List<String>> _index() async => switch (await store.readJson(_indexKey)) {
        final List<Object?> index => [for (final item in index) '$item'],
        _ => const [],
      };
}
