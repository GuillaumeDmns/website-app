import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/utils/refresh_beat.dart';

void main() {
  /// A beat on the test's clock, and that clock in seconds
  (RefreshBeat, int Function()) beatOf(WidgetTester tester) {
    final start = tester.binding.clock.now();
    Duration elapsed() => tester.binding.clock.now().difference(start);
    return (RefreshBeat(elapsed: elapsed), () => elapsed().inSeconds);
  }

  /// When each refresh planned by [plans] (name: due, flex) goes, in seconds
  Future<Map<String, int>> goes(WidgetTester tester, Map<String, (int, int)> plans) async {
    final went = <String, int>{};
    final (beat, seconds) = beatOf(tester);
    for (final MapEntry(:key, value: (due, flex)) in plans.entries) {
      beat.plan(Duration(seconds: due), flex: Duration(seconds: flex), run: () => went[key] = seconds());
    }
    await tester.pump(const Duration(minutes: 10));
    expect(beat.waiting, 0);
    return went;
  }

  testWidgets('alone, a refresh goes when it is due', (tester) async {
    expect(await goes(tester, {'departures': (31, 4)}), {'departures': 31});
    // Too far apart to go together
    expect(await goes(tester, {'departures': (31, 4), 'traffic': (60, 15)}), {'departures': 31, 'traffic': 60});
  });

  testWidgets('those due about the same time go together, at the last of their times', (tester) async {
    expect(await goes(tester, {'stop': (30, 4), 'ride': (32, 4), 'another': (34, 4)}), {'stop': 34, 'ride': 34, 'another': 34});
    // The traffic may wait for the departures, not the other way round for long
    expect(await goes(tester, {'traffic': (50, 15), 'departures': (62, 4)}), {'traffic': 62, 'departures': 62});
    expect(await goes(tester, {'departures': (50, 4), 'traffic': (62, 15)}), {'departures': 50, 'traffic': 62});
  });

  testWidgets('none waits past what it can', (tester) async {
    final went = await goes(tester, {'a': (10, 4), 'b': (13, 4), 'c': (16, 4)});
    expect(went, {'a': 13, 'b': 13, 'c': 16});
  });

  testWidgets('a refresh given up holds no one back', (tester) async {
    final went = <String>[];
    final (beat, seconds) = beatOf(tester);
    beat.plan(const Duration(seconds: 30), flex: const Duration(seconds: 4), run: () => went.add('a ${seconds()}'));
    final b = beat.plan(const Duration(seconds: 33), flex: const Duration(seconds: 4), run: () => went.add('b'));
    b.cancel();
    await tester.pump(const Duration(minutes: 1));
    expect(went, ['a 30']);
  });

  testWidgets('a refresh may plan the next one', (tester) async {
    final went = <int>[];
    final (beat, seconds) = beatOf(tester);
    void plan() => beat.plan(const Duration(seconds: 30), flex: Duration.zero, run: () {
          went.add(seconds());
          plan();
        });
    plan();
    await tester.pump(const Duration(seconds: 100));
    beat.dispose();
    await tester.pump(const Duration(seconds: 100));
    expect(went, [30, 60, 90]);
  });
}
