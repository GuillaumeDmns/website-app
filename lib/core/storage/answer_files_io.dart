import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../config.dart';
import 'answers_store.dart';

/// Answers in files of their own, in the folder [name] of the app's cache ([answersFolder]), none longer than
/// [maxLength]; [earlier]: where the app's versions before them kept them
AnswersStore? answerFiles(String name, {AnswersStore? earlier, int maxLength = AnswersStore.maxLength}) {
  try {
    return AnswerFiles(answersFolder(name), earlier: earlier, maxLength: maxLength);
  } catch (e) {
    debugPrint('No folder for the answers: $e');
    return null;
  }
}

/// One file per answer, written and read off the screen's thread. Android's store of small documents is a single file,
/// written whole again at each change: sixty answers in it were as many times all of them as the app left the screen,
/// and each step of GO, which keeps its session there, wrote them all once more.
class AnswerFiles implements AnswersStore {
  AnswerFiles(this.folder, {this.earlier, this.maxLength = AnswersStore.maxLength});

  final Directory folder;
  final int maxLength;

  /// Read until the first answers are kept here, then forgotten
  AnswersStore? earlier;

  @override
  Future<KeptAnswer?> read(String key) async {
    final path = _pathOf(folder.path, key);
    try {
      final answer = await Isolate.run(() => _read(path, key));
      return answer ?? await earlier?.read(key);
    } catch (e) {
      debugPrint('Answer $path not read: $e');
      return null;
    }
  }

  @override
  Future<void> save(Map<String, KeptAnswer> answers) async {
    final (path, longest) = (folder.path, maxLength);
    try {
      await Isolate.run(() => _save(path, answers, longest));
    } catch (e) {
      debugPrint('Answers not kept: $e');
      return;
    }
    await _forgetEarlier();
  }

  @override
  Future<void> clear() async {
    final path = folder.path;
    try {
      await Isolate.run(() {
        final folder = Directory(path);
        if (folder.existsSync()) {
          folder.deleteSync(recursive: true);
        }
      });
    } catch (e) {
      debugPrint('Answers not forgotten: $e');
    }
    await _forgetEarlier();
  }

  Future<void> _forgetEarlier() async {
    final before = earlier;
    earlier = null;
    await before?.clear();
  }
}

String _pathOf(String folder, String key) => '$folder${Platform.pathSeparator}${answerFileName(key)}';

/// A file's name for [key], the same from one run to the next (FNV-1a, 64 bits): a request's address has characters
/// files can't have. The key is in the file, two of the same name being told apart when read.
String answerFileName(String key) {
  var hash = 0xcbf29ce484222325;
  for (final byte in utf8.encode(key)) {
    hash = (hash ^ byte) * 0x100000001b3;
  }
  // In two halves: Dart's integers are signed
  String half(int bits) => bits.toRadixString(16).padLeft(8, '0');
  return '${half(hash >>> 32)}${half(hash & 0xffffffff)}.json';
}

KeptAnswer? _read(String path, String key) {
  final file = File(path);
  if (!file.existsSync()) {
    return null;
  }
  final json = jsonDecode(file.readAsStringSync());
  return json is Map && json['key'] == key ? AnswersStore.decoded(json) : null;
}

void _save(String path, Map<String, KeptAnswer> answers, int longest) {
  final folder = Directory(path)..createSync(recursive: true);
  final written = <String>[];
  for (final MapEntry(:key, :value) in answers.entries) {
    if (AnswersStore.encoded(value, key: key, longest: longest) case final text?) {
      final file = _pathOf(path, key);
      // Whole or not at all: the system may stop the app meanwhile
      File('$file.tmp')
        ..writeAsStringSync(text, flush: true)
        ..renameSync(file);
      written.add(file);
    }
  }
  final names = written.toSet();
  final others = [
    for (final file in folder.listSync().whereType<File>())
      if (!names.contains(file.path)) (file: file, at: file.statSync().modified),
  ]..sort((a, b) => b.at.compareTo(a.at));
  final kept = [...written.reversed.map(File.new), for (final other in others) other.file];
  for (final old in kept.skip(AnswersStore.maxAnswers)) {
    old.deleteSync();
  }
}

/// The folder [name] of the app's cache on this device, which the system may empty when it lacks room: a file gone is an answer the
/// app doesn't have
@visibleForTesting
Directory answersFolder(String name, {Map<String, String>? environment}) {
  final variables = environment ?? Platform.environment;
  final home = variables['HOME'] ?? '';
  final own = '${AppConfig.storagePrefix}$name';
  Directory under(String folder, [String? app]) =>
      Directory([folder, ?app, own].join(Platform.pathSeparator));
  if (Platform.isAndroid) {
    // Flutter's temporary folder is `code_cache`, emptied at each update of the app: `cache` is beside it
    final temporary = Directory.systemTemp;
    final cache = Directory('${temporary.parent.path}/cache');
    return under(cache.existsSync() ? cache.path : temporary.path);
  }
  if (Platform.isIOS || Platform.isMacOS) {
    // The app's own container
    return home.isEmpty ? under(Directory.systemTemp.path) : under('$home/Library/Caches', 'com.guillaumedamiens.app');
  }
  if (Platform.isWindows) {
    final local = variables['LOCALAPPDATA'] ?? '';
    return under(local.isEmpty ? Directory.systemTemp.path : local, 'com.guillaumedamiens.app');
  }
  // XDG Base Directory Specification: relative paths don't count
  final cache = variables['XDG_CACHE_HOME'] ?? '';
  return under(cache.startsWith('/') ? cache : home.isEmpty ? Directory.systemTemp.path : '$home/.cache', 'com.guillaumedamiens.app');
}
