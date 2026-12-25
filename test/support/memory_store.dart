import 'dart:convert';

import 'package:website_app/core/storage/answers_store.dart';
import 'package:website_app/core/storage/local_store.dart';
import 'package:website_app/core/storage/network_answers.dart';

/// [LocalStore] in memory (no platform plugin in the tests)
class MemoryStore implements LocalStore {
  MemoryStore([Map<String, Object?>? initial]) {
    initial?.forEach(writeJson);
  }

  /// Stored documents, as JSON text like the real store
  final values = <String, String>{};

  @override
  AnswersStore get answers => LocalAnswers(this);

  /// The map of the network kept, none unless a test gives it
  @override
  NetworkAnswers? network;

  @override
  Future<Object?> readJson(String key) async => values[key] == null ? null : jsonDecode(values[key]!);

  @override
  Future<void> writeJson(String key, Object? value) async => values[key] = jsonEncode(value);

  @override
  Future<void> writeEncoded(String key, String json) async => values[key] = json;

  @override
  Future<void> remove(String key) async => values.remove(key);
}
