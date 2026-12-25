import 'dart:async';

import 'package:dio/dio.dart' show RequestOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/location/location_providers.dart';
import 'package:website_app/core/utils/paris_time.dart';
import 'package:website_app/features/stops/stop_screen.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/fake_backend.dart';
import '../support/memory_store.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// The app kept in memory through the night: the service hours of the day before (first and last departures, frequency)
/// don't stay the next day's
void main() {
  const path = '/api/v2/stops/IDFM:70001/service-hours';
  final starred = Favorite(
    id: -1, kind: FavoriteKind.stop, label: 'Châtelet', lat: chatelet.lat, lon: chatelet.lon, stopAreaId: chatelet.id, stop: chatelet, //
  );

  /// The home page with Châtelet starred, on the tests' clock at 10:00 in Paris; the backend's hours are those of the
  /// service day running then (5:30 to 0:40), the metro alone having departures
  Future<({FakeBackend backend, FakeHandler hours, DateTime Function() now, StreamController<DateTime> clock})> morning(WidgetTester tester) async {
    DateTime now() => tester.binding.clock.now().toUtc();
    await tester.pump(nextServiceDayAfter(now()).add(const Duration(hours: 7)).difference(now()));
    FakeResponse hours(RequestOptions _) {
      final day = serviceDayAt(now());
      LineServiceHours of(LineSummary line, String towards) => LineServiceHours(line: line, date: day, directions: [
            ServiceDirection(
              name: towards,
              first: parisInstant(day.year, day.month, day.day, 5, 30),
              last: parisInstant(day.year, day.month, day.day + 1, 0, 40),
            ),
          ]);
      return FakeResponse(StopServiceHours(stop: chatelet, date: day, lines: [of(metro1, 'Nation'), of(rerA, 'Boissy-Saint-Léger')]).toJson());
    }

    final backend = standardBackend()
      ..on('GET', '/api/v2/stops/IDFM:70001/departures', (_) => FakeResponse(StopDepartures(stop: chatelet, realtimeAvailable: true, lines: [
            LineDepartures(line: metro1, destination: 'Nation', departures: [departure(now().add(const Duration(minutes: 3)))]),
          ]).toJson()))
      ..on('GET', path, hours);
    final clock = StreamController<DateTime>.broadcast();
    addTearDown(clock.close);
    await pumpApp(tester, backend,
        store: MemoryStore({'favorites': [starred.toJson()]}), overrides: [nowProvider.overrideWith((ref) => clock.stream)]);
    clock.add(now());
    await settle(tester);
    expect(backend.requestsTo(path), hasLength(1));
    return (backend: backend, hours: hours, now: now, clock: clock);
  }

  /// The app in the background, then back on screen
  Future<void> away(WidgetTester tester, Duration duration) async {
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump(duration);
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);
  }

  testWidgets("asked once a service day: not again the same day, and the next one's as the app is back", (tester) async {
    final (:backend, hours: _, now: _, clock: _) = await morning(tester);
    await away(tester, const Duration(minutes: 20));
    await away(tester, const Duration(hours: 9));
    expect(backend.requestsTo(path), hasLength(1));

    await away(tester, const Duration(hours: 26));
    expect(backend.requestsTo(path), hasLength(2));

    await closeApp(tester);
  });

  for (final offline in [false, true]) {
    testWidgets('the next morning, a line without departure soon is never over from the day before${offline ? ', offline' : ''}',
        (tester) async {
      final (:backend, :hours, :now, :clock) = await morning(tester);
      if (offline) {
        backend.on('GET', path, (_) => const FakeResponse.unreachable());
      }
      await away(tester, const Duration(hours: 24));
      clock.add(now());
      await settle(tester);
      expect(backend.requestsTo(path).length, greaterThan(1));

      await tapOn(tester, find.text('Châtelet').first);
      clock.add(now());
      await settle(tester);
      expect(find.byType(StopScreen), findsOneWidget);
      expect(find.textContaining(currentL10n.serviceEnded), findsNothing);
      expect(find.text(currentL10n.serviceOver), findsNothing);
      // Today's hours: the RER runs, without departure soon
      expect(find.text(currentL10n.noDepartureTwoHours), offline ? findsNothing : findsOneWidget);
      if (offline) {
        // The network back: today's, without waiting for the next service day
        backend.on('GET', path, hours);
        await tester.pump(const Duration(minutes: 16));
        await settle(tester);
        expect(find.text(currentL10n.noDepartureTwoHours), findsOneWidget);
      }

      await closeApp(tester);
    });
  }
}
