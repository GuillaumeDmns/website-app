import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/utils/refresh.dart';
import 'package:website_app/core/utils/refresh_beat.dart';
import 'package:website_app/core/utils/wall_clock.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  // The app on screen
  setUp(() => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));

  var shown = true;

  /// Screen off or back on, through the states the system goes through
  void screen({required bool on}) {
    if (on == shown) {
      return;
    }
    shown = on;
    for (final lifecycle in on
        ? [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]
        : [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      binding.handleAppLifecycleStateChanged(lifecycle);
    }
  }

  tearDown(() => screen(on: true));

  /// How long the phone has slept, its timers standing still
  var slept = Duration.zero;
  setUp(() => slept = Duration.zero);

  /// A provider fetched every minute, counting its fetches
  ({ProviderContainer container, FutureProvider<int> provider, int Function() fetches}) minutely({
    bool whileFollowed = false,
    bool reloadWhenHidden = false,
    Duration period = const Duration(minutes: 1),
    Duration? Function(int fetch)? maxAge,
  }) {
    var fetches = 0;
    final provider = FutureProvider.autoDispose<int>((ref) async {
      ref.refreshEvery(period, whileFollowed: whileFollowed, reloadWhenHidden: reloadWhenHidden);
      fetches++;
      if (maxAge?.call(fetches) case final maxAge?) {
        ref.freshFor(maxAge);
      }
      return fetches;
    });
    // The beat on the tests' clock
    final start = binding.clock.now();
    final container = ProviderContainer(overrides: [
      wallClockProvider.overrideWithValue(() => binding.clock.now().add(slept)),
      refreshBeatProvider.overrideWith((ref) {
        final beat = RefreshBeat(elapsed: () => binding.clock.now().difference(start));
        ref.onDispose(beat.dispose);
        return beat;
      }),
    ]);
    addTearDown(container.dispose);
    container.listen(provider, (_, _) {});
    return (container: container, provider: provider, fetches: () => fetches);
  }

  testWidgets('fetched again each period on screen', (tester) async {
    final data = minutely();
    await tester.pump(const Duration(minutes: 3, seconds: 5));
    expect(data.fetches(), 4);
  });

  testWidgets('fetched again as the backend says it has something new, not a period later', (tester) async {
    // The answer is renewed in 8 s, then every 31 s
    final data = minutely(period: const Duration(seconds: 30), maxAge: (fetch) => Duration(seconds: fetch == 1 ? 8 : 31));
    await tester.pump(const Duration(seconds: 8));
    expect(data.fetches(), 1);
    await tester.pump(const Duration(seconds: 1));
    expect(data.fetches(), 2);
    await tester.pump(const Duration(seconds: 30));
    expect(data.fetches(), 2);
    await tester.pump(const Duration(seconds: 2));
    expect(data.fetches(), 3);
  });

  testWidgets('never at once again, nor after too long, whatever the backend says', (tester) async {
    final eager = minutely(maxAge: (_) => const Duration(seconds: 1));
    final rare = minutely(maxAge: (_) => const Duration(minutes: 5));
    await tester.pump(const Duration(milliseconds: 2900));
    expect(eager.fetches(), 1);
    await tester.pump(const Duration(seconds: 86));
    expect(rare.fetches(), 1);
    await tester.pump(const Duration(seconds: 2));
    expect(rare.fetches(), 2);
  });

  testWidgets('what is asked rarely on purpose stays so', (tester) async {
    // A journey for later: its departures are renewed every 31 s, two minutes are enough
    final data = minutely(period: const Duration(minutes: 2), maxAge: (_) => const Duration(seconds: 31));
    await tester.pump(const Duration(seconds: 119));
    expect(data.fetches(), 1);
    await tester.pump(const Duration(seconds: 2));
    expect(data.fetches(), 2);
  });

  testWidgets('a window left open asks less often, then nothing, until it is touched', (tester) async {
    await tester.pumpWidget(const SizedBox.expand());
    final data = minutely();
    await tester.pump(const Duration(minutes: 15, seconds: 1));
    final attended = data.fetches();
    expect(attended, inInclusiveRange(15, 16));

    // Every 3 min for the rest of the hour
    for (var minute = 15; minute < 60; minute++) {
      await tester.pump(const Duration(minutes: 1));
    }
    final elsewhere = data.fetches();
    expect(elsewhere - attended, inInclusiveRange(14, 16));

    // A night
    for (var hour = 0; hour < 8; hour++) {
      await tester.pump(const Duration(hours: 1));
    }
    expect(data.fetches() - elsewhere, lessThanOrEqualTo(1));

    // Someone is back: fetched at once, then as before
    final night = data.fetches();
    await tester.tapAt(const Offset(10, 10));
    await tester.pump(const Duration(milliseconds: 10));
    expect(data.fetches(), night + 1);
    await tester.pump(const Duration(minutes: 1, seconds: 1));
    expect(data.fetches(), night + 2);
  });

  testWidgets('a journey followed for an hour without a touch: as often to its end', (tester) async {
    await tester.pumpWidget(const SizedBox.expand());
    final data = minutely();
    data.container.read(followedOffScreenProvider.notifier).set(true);
    for (var minute = 0; minute < 90; minute++) {
      await tester.pump(const Duration(minutes: 1));
    }
    expect(data.fetches(), inInclusiveRange(90, 91));

    // Arrived, nobody in front of it: nothing more
    data.container.read(followedOffScreenProvider.notifier).set(false);
    for (var minute = 0; minute < 30; minute++) {
      await tester.pump(const Duration(minutes: 1));
    }
    expect(data.fetches(), lessThanOrEqualTo(92));
  });

  testWidgets('touched again while it asks less often: what would have come is fetched at once', (tester) async {
    await tester.pumpWidget(const SizedBox.expand());
    final data = minutely();
    // Every 3 min from the fifteenth minute: fetched at the eighteenth, then due at the twenty-first
    await tester.pump(const Duration(minutes: 18, seconds: 30));
    final before = data.fetches();
    await tester.pump(const Duration(seconds: 70));
    expect(data.fetches(), before);
    await tester.tapAt(const Offset(10, 10));
    await tester.pump(const Duration(milliseconds: 10));
    expect(data.fetches(), before + 1);
  });

  testWidgets('nothing fetched off screen, once when back', (tester) async {
    final data = minutely();
    await tester.pump(const Duration(seconds: 5));
    screen(on: false);
    await tester.pump(const Duration(hours: 1));
    expect(data.fetches(), 1);

    screen(on: true);
    await tester.pump(const Duration(seconds: 5));
    expect(data.fetches(), 2);
    // And on from there
    await tester.pump(const Duration(minutes: 1));
    expect(data.fetches(), 3);
  });

  testWidgets('back on screen before the period ends: nothing fetched early', (tester) async {
    final data = minutely();
    screen(on: false);
    await tester.pump(const Duration(seconds: 20));
    screen(on: true);
    await tester.pump(const Duration(seconds: 20));
    expect(data.fetches(), 1);
    await tester.pump(const Duration(seconds: 25));
    expect(data.fetches(), 2);
  });

  testWidgets('back after the phone slept, its timers standing still: fetched at once', (tester) async {
    final data = minutely();
    await tester.pump(const Duration(seconds: 10));
    screen(on: false);
    slept = const Duration(minutes: 20);
    screen(on: true);
    await tester.pump(const Duration(milliseconds: 10));
    expect(data.fetches(), 2);
    await tester.pump(const Duration(minutes: 1));
    expect(data.fetches(), 3);

    // A short sleep: at its time, not a period after it
    await tester.pump(const Duration(seconds: 5));
    screen(on: false);
    slept += const Duration(seconds: 40);
    screen(on: true);
    await tester.pump(const Duration(seconds: 12));
    expect(data.fetches(), 3);
    await tester.pump(const Duration(seconds: 5));
    expect(data.fetches(), 4);
  });

  testWidgets('what GO follows goes on off screen, only while it follows', (tester) async {
    final followed = minutely(whileFollowed: true);
    final other = minutely();
    // Each has its own container: both told that GO follows
    followed.container.read(followedOffScreenProvider.notifier).set(true);
    other.container.read(followedOffScreenProvider.notifier).set(true);
    screen(on: false);
    await tester.pump(const Duration(minutes: 3, seconds: 5));
    expect(followed.fetches(), 4);
    expect(other.fetches(), 1);

    followed.container.read(followedOffScreenProvider.notifier).set(false);
    await tester.pump(const Duration(minutes: 10));
    expect(followed.fetches(), 4);
  });

  testWidgets('a period ended off screen while followed again: fetched then', (tester) async {
    final data = minutely(whileFollowed: true);
    screen(on: false);
    await tester.pump(const Duration(minutes: 2));
    expect(data.fetches(), 1);
    data.container.read(followedOffScreenProvider.notifier).set(true);
    await tester.pump(const Duration(seconds: 1));
    expect(data.fetches(), 2);
  });

  testWidgets('outdated data is reloaded when back, for its readers not to show it', (tester) async {
    final data = minutely(reloadWhenHidden: true);
    await tester.pump(const Duration(seconds: 1));
    screen(on: false);
    await tester.pump(const Duration(minutes: 5));
    screen(on: true);
    expect(data.container.read(data.provider).isReloading, isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(data.container.read(data.provider).value, 2);
  });

  testWidgets('a clock ticks on screen only', (tester) async {
    final ticking = <DateTime>[];
    final hidden = <DateTime>[];
    final subscriptions = [
      clockEvery(const Duration(seconds: 15), shown: true).listen(ticking.add),
      clockEvery(const Duration(seconds: 15), shown: false).listen(hidden.add),
    ];
    await tester.pump(const Duration(minutes: 1));
    expect(ticking, hasLength(5));
    expect(hidden, hasLength(1));
    for (final subscription in subscriptions) {
      subscription.cancel();
    }
  });
}
