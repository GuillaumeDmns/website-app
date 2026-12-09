import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/features/go/go_trace.dart';
import 'package:website_app/features/go/go_trace_export.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/memory_store.dart';
import '../../support/samples.dart';
import '../../support/standard_backend.dart';
import '../../support/test_app.dart';

/// A session as [GoTrace] keeps it: the journey started at [start], a fix, then what the user said
Map<String, Object?> _session(DateTime start, JourneyOption journey, {int flags = 0, bool taken = false, Duration length = const Duration(minutes: 25)}) {
  String at(Duration after) => start.add(after).toIso8601String();
  return {
    'id': start.toIso8601String(),
    'events': [
      {'t': at(Duration.zero), 'kind': 'start', 'journey': jsonDecode(jsonEncode(journey))},
      {'t': at(const Duration(seconds: 5)), 'kind': 'fix', 'lat': 48.86, 'lon': 2.34, 'accuracy': 8},
      for (var flag = 0; flag < flags; flag++) {'t': at(Duration(minutes: 5 + flag)), 'kind': 'flag'},
      {'t': at(length), 'kind': 'stop'},
      if (taken) {'t': at(length), 'kind': 'taken', 'step': 1, 'departure': jsonDecode(jsonEncode(departure(start, trainNumber: 'A')))},
    ],
  };
}

Position _position(DateTime at) => Position(
      latitude: 48.86,
      longitude: 2.34,
      timestamp: at,
      accuracy: 8,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );

void main() {
  final start = DateTime(2026, 12, 8, 9, 4, 24);
  final byTrain = journey([
    walk(start, 300, to: point(chatelet)),
    transit(start.add(const Duration(minutes: 5)), 600, line: rerA, from: chatelet, to: gareDeLyon),
    transit(start.add(const Duration(minutes: 17)), 300, line: metro1, from: gareDeLyon, to: nation),
    walk(start.add(const Duration(minutes: 22)), 120, from: point(nation), to: address),
  ]);

  test('the last five sessions are kept, the latest last', () async {
    final store = MemoryStore();
    final trace = GoTrace(store);
    for (var index = 0; index < 7; index++) {
      final at = start.add(Duration(hours: index));
      trace.start(byTrain, at);
      trace.fix(_position(at), at);
      trace.stop(at.add(const Duration(minutes: 20)));
      await trace.flush();
    }
    // `stop` writes on its own: let it end
    await Future<void>.delayed(Duration.zero);
    final kept = await GoTrace.read(store);
    expect(kept.map((session) => session['id']), [for (var index = 2; index < 7; index++) start.add(Duration(hours: index)).toIso8601String()]);
  });

  test('a session told by its stations, its lines, its times and what the user said in it', () {
    final summary = GoTraceSummary.of(_session(start, byTrain, flags: 2, taken: true));
    // From the first ride's stop to the last one's: not "Ma position" nor an address
    expect((summary.from, summary.to), ('Châtelet', 'Nation'));
    expect(summary.lines.map((line) => line.name), ['A', '1']);
    expect((summary.start, summary.end), (start, start.add(const Duration(minutes: 25))));
    expect((summary.flags, summary.taken), (2, true));

    final onFoot = GoTraceSummary.of(_session(start, journey([walk(start, 600)])));
    expect((onFoot.from, onFoot.to), ('10 Rue de Rivoli', 'Châtelet'));
    expect(onFoot.lines, isEmpty);
    // A journey that can't be read any more: still listed, by its time
    final broken = GoTraceSummary.of({
      'id': start.toIso8601String(),
      'events': [
        {'t': start.toIso8601String(), 'kind': 'start', 'journey': {'sections': 'none'}},
      ],
    });
    expect((broken.from, broken.start), (null, start));
    expect(broken.lines, isEmpty);
  });

  test('each session exported to a file named after when it started', () {
    expect(GoTrace.fileName(start.toIso8601String()), 'go-trace-2026-12-08_0904.json');
    final session = _session(start, byTrain);
    expect(jsonDecode(GoTrace.export([session])), [jsonDecode(jsonEncode(session))]);
  });

  testWidgets('from the settings, without starting GO: the sessions listed, one exported on its own', (tester) async {
    final earlier = start.subtract(const Duration(days: 1));
    final store = MemoryStore();
    await store.writeJson(GoTrace.storageKey, [
      _session(earlier, journey([walk(earlier, 600)]), length: const Duration(minutes: 10)),
      _session(start, byTrain, flags: 1),
    ]);
    await pumpApp(tester, standardBackend(), store: store);
    final shared = <Map<Object?, Object?>>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('com.guillaumedamiens.live_notification/bridge'), (call) async {
      if (call.method == 'share') {
        shared.add(call.arguments as Map<Object?, Object?>);
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('com.guillaumedamiens.live_notification/bridge'), null));

    await tapOn(tester, find.byTooltip(currentL10n.account));
    await tapOn(tester, find.text(currentL10n.settingsTitle));
    await tester.scrollUntilVisible(find.text(currentL10n.goTracesTitle), 200, scrollable: find.byType(Scrollable).last);
    await tapOn(tester, find.text(currentL10n.goTracesTitle));

    // The latest first, each told by where it went, its lines and what was said in it
    final train = find.text('Châtelet → Nation');
    final onFoot = find.text('10 Rue de Rivoli → Châtelet');
    expect(train, findsOneWidget);
    expect(onFoot, findsOneWidget);
    expect(tester.getTopLeft(train).dy, lessThan(tester.getTopLeft(onFoot).dy));
    expect(find.byType(LineBadge), findsNWidgets(2));
    expect(find.text(currentL10n.goTraceWalk), findsOneWidget);
    expect(find.text(currentL10n.goTraceFlags(1)), findsOneWidget);
    expect(find.text(currentL10n.goTracesAll), findsOneWidget);

    await tapOn(tester, train);
    expect(shared, hasLength(1));
    expect(shared.single['fileName'], 'go-trace-2026-12-08_0904.json');
    final exported = jsonDecode(shared.single['text'] as String) as List;
    expect(exported.map((session) => (session as Map)['id']), [start.toIso8601String()]);
    expect(find.text('Châtelet → Nation'), findsNothing);
    await closeApp(tester);
  });
}
