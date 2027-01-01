import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/config.dart';
import '../../core/platform/share.dart';
import '../../core/storage/local_store.dart';
import '../../l10n/l10n.dart';
import 'on_board_belief.dart';

/// What "Je suis à bord" received during a search, in the development and beta builds (agreed on 20 December 2026): every
/// position as the device gave it, the vehicles of the lines around as the backend did, and the one the user said was
/// theirs. To look for the same vehicle again in a test: the RER and the trams have no trace of GO's yet. Kept on the
/// device only, the last [sessions] searches, until exported from the settings.
class OnBoardTrace {
  OnBoardTrace(this._store);

  static const storageKey = 'on_board_traces';
  static const sessions = 10;

  /// About half an hour of positions and vehicles
  static const _maxEvents = 1500;

  final LocalStore _store;
  List<Map<String, Object?>>? _events;
  String? _id;

  void start(DateTime at) {
    _id = at.toIso8601String();
    _events = [];
  }

  /// As GO's traces write it: the tests read both
  void fix(Position position, DateTime at) => _add(at, 'fix', {
        'lat': position.latitude,
        'lon': position.longitude,
        'accuracy': position.accuracy,
        'speed': position.speed,
        'speedAccuracy': position.speedAccuracy,
        'timestamp': position.timestamp.toIso8601String(),
      });

  void vehicles(GivenVehicles line, DateTime at) => _add(at, 'vehicles', {
        'line': line.lineId,
        'fetchedAt': line.fetchedAt.toIso8601String(),
        'vehicles': jsonDecode(jsonEncode(line.vehicles)),
      });

  /// The user said they are in [guess]
  void chosen(OnBoardGuess guess, DateTime at) => _add(at, 'chosen', {
        'line': guess.way.line.id,
        'direction': guess.way.direction,
        'vehicle': guess.vehicle?.id,
        'name': guess.vehicle?.name,
      });

  /// The search is over: kept when it saw something
  Future<void> stop(DateTime at) async {
    final events = _events;
    final id = _id;
    _events = null;
    _id = null;
    if (events == null || id == null || events.isEmpty) {
      return;
    }
    final kept = await read(_store);
    kept.add({'id': id, 'events': events});
    while (kept.length > sessions) {
      kept.removeAt(0);
    }
    await _store.writeJson(storageKey, kept);
  }

  void _add(DateTime at, String kind, Map<String, Object?> data) {
    final events = _events;
    if (events != null && events.length < _maxEvents) {
      events.add({'t': at.toIso8601String(), 'kind': kind, ...data});
    }
  }

  /// The searches kept, the latest last
  static Future<List<Map<String, Object?>>> read(LocalStore store) async {
    final json = await store.readJson(storageKey);
    return json is List ? [for (final session in json) if (session is Map) session.cast<String, Object?>()] : [];
  }

  static String export(List<Map<String, Object?>> sessions) => const JsonEncoder.withIndent(' ').convert(sessions);
}

/// None in the published app
final onBoardTraceProvider = Provider<OnBoardTrace?>((ref) => AppConfig.isDev || AppConfig.isBeta ? OnBoardTrace(ref.read(localStoreProvider)) : null);

/// The searches kept, in one file (`on-board-traces-2026-12-21_0904.json`, after the last one)
Future<void> exportOnBoardTraces(BuildContext context, WidgetRef ref) async {
  final sessions = await OnBoardTrace.read(ref.read(localStoreProvider));
  if (!context.mounted) {
    return;
  }
  if (sessions.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l10n.onBoardTracesNone)));
    return;
  }
  final last = '${sessions.last['id']}'.replaceAll(':', '').replaceFirst('T', '_');
  await exportText(
    context,
    title: context.l10n.onBoardTracesTitle,
    fileName: 'on-board-traces-${last.length > 15 ? last.substring(0, 15) : last}.json',
    text: OnBoardTrace.export(sessions),
  );
}
