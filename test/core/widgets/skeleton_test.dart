import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/utils/paris_time.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/location/location_providers.dart';
import 'package:website_app/core/offline/offline_banner.dart';
import 'package:website_app/core/offline/offline_cache.dart';
import 'package:website_app/core/widgets/departure_time.dart';
import 'package:website_app/core/widgets/async_view.dart';
import 'package:website_app/core/widgets/skeleton.dart';
import 'package:website_app/l10n/l10n.dart';

void main() {
  setUp(() => useLocale(const Locale('fr')));

  Widget app(Widget child, {List<DateTime> clock = const []}) => ProviderScope(
        overrides: [if (clock.isNotEmpty) nowProvider.overrideWith((ref) => Stream.fromIterable(clock))],
        child: MaterialApp(
          locale: const Locale('fr'),
          localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: child),
        ),
      );

  testWidgets('loading the first time shows grey cards, not a spinner', (tester) async {
    await tester.pumpWidget(app(AsyncView<int>(value: const AsyncValue.loading(), data: (value) => Text('$value'))));

    expect(find.byType(SkeletonCards), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.bySemanticsLabel(currentL10n.loading), findsOneWidget);
  });

  testWidgets('in a place lower than them (over a keyboard), the grey cards are cut below', (tester) async {
    await tester.pumpWidget(app(Column(children: [
      Expanded(child: AsyncView<int>(value: const AsyncValue.loading(), data: (value) => Text('$value'))),
      const SizedBox(height: 500),
    ])));

    // An overflow would fail the test
    expect(tester.getSize(find.byType(SkeletonCards)).height, 100);
  });

  testWidgets('tells how fresh the data is', (tester) async {
    final clock = StreamController<DateTime>();
    addTearDown(clock.close);
    await tester.pumpWidget(ProviderScope(
      overrides: [nowProvider.overrideWith((ref) => clock.stream)],
      child: MaterialApp(
        localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('fr'),
        home: const Scaffold(body: UpdatedAgo<int>(value: AsyncValue.data(1))),
      ),
    ));
    clock.add(DateTime.now());
    await tester.pump();
    expect(find.text(currentL10n.updatedJustNow), findsOneWidget);

    clock.add(DateTime.now().add(const Duration(seconds: 45)));
    // The clock's new time reaches the widget a frame later
    await tester.pump();
    await tester.pump();
    expect(find.text(currentL10n.updatedSecondsAgo(40)), findsOneWidget);
  });

  testWidgets('a block of several fetches is as fresh as the oldest of them', (tester) async {
    final clock = StreamController<DateTime>();
    addTearDown(clock.close);
    Widget app(List<AsyncValue<int>> values) => ProviderScope(
          overrides: [nowProvider.overrideWith((ref) => clock.stream)],
          child: MaterialApp(
            localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('fr'),
            home: Scaffold(body: UpdatedAgo<int>.all(values: values)),
          ),
        );
    // Nothing before any data
    await tester.pumpWidget(app(const [AsyncValue.loading(), AsyncValue.loading()]));
    expect(find.byType(Text), findsNothing);

    await tester.pumpWidget(app(const [AsyncValue.data(1), AsyncValue.loading()]));
    clock.add(DateTime.now().add(const Duration(seconds: 45)));
    await tester.pump();
    await tester.pump();
    expect(find.text(currentL10n.updatedSecondsAgo(40)), findsOneWidget);
    // The second one fresh, the first one still 45 s old: the block is
    await tester.pumpWidget(app(const [AsyncValue.data(1), AsyncValue.data(2)]));
    expect(find.text(currentL10n.updatedSecondsAgo(40)), findsOneWidget);
  });

  testWidgets('offline, data kept on the device are said as old as they are, never up to date (audit O1)', (tester) async {
    final clock = StreamController<DateTime>();
    addTearDown(clock.close);
    final now = parisInstant(2026, 12, 9, 22, 10);
    final container = ProviderContainer(overrides: [nowProvider.overrideWith((ref) => clock.stream)]);
    addTearDown(container.dispose);
    Widget app(AsyncValue<int> value) => UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('fr'),
            home: Scaffold(body: UpdatedAgo<int>(value: value)),
          ),
        );
    // The server stopped answering; the app served what it kept of 22:08
    container.read(offlineProvider.notifier).offline(parisInstant(2026, 12, 9, 22, 8));
    await tester.pumpWidget(app(const AsyncValue.data(1)));
    clock.add(now);
    await tester.pump();
    await tester.pump();
    expect(find.text(currentL10n.updatedJustNow), findsNothing);
    expect(find.text(currentL10n.dataFrom('22:08')), findsOneWidget);
    expect(find.byIcon(Icons.cloud_off), findsOneWidget);

    // Back online: new data, up to date
    container.read(offlineProvider.notifier).online();
    await tester.pumpWidget(app(const AsyncValue.data(2)));
    clock.add(DateTime.now());
    await tester.pump();
    await tester.pump();
    expect(find.text(currentL10n.updatedJustNow), findsOneWidget);
  });

  testWidgets('offline, a departure has no real-time signal and no vehicle said at the stop', (tester) async {
    final now = parisInstant(2026, 12, 9, 22, 10);
    final departure = Departure(time: now.add(const Duration(minutes: 4)), realtime: true, atStop: true);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    Widget app() => UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('fr'),
            home: Scaffold(body: DepartureTime(departure, now: now, mode: TransportMode.metro)),
          ),
        );
    await tester.pumpWidget(app());
    expect(find.byIcon(Icons.rss_feed), findsOneWidget);
    expect(find.text(currentL10n.departureAtPlatform), findsOneWidget);

    container.read(offlineProvider.notifier).offline(now);
    await tester.pump();
    expect(find.byIcon(Icons.rss_feed), findsNothing);
    expect(find.text('4'), findsOneWidget);
  });

  test('offline, the departures whose time passed are left out', () {
    final now = parisInstant(2026, 12, 9, 22, 10);
    Departure at(int minutes, {bool? atStop}) =>
        Departure(time: now.add(Duration(minutes: minutes)), realtime: true, atStop: atStop);
    const line = LineSummary(id: 'IDFM:C01371', name: '1', mode: TransportMode.metro);
    final departures = StopDepartures(
      stop: const StopAreaSummary(id: 'IDFM:70001', name: 'Châtelet', lat: 48.86, lon: 2.35),
      realtimeAvailable: true,
      lines: [
        LineDepartures(line: line, destination: 'Nation', departures: [at(-2, atStop: true), at(3, atStop: true), at(8)]),
        LineDepartures(line: line, destination: 'La Défense', departures: [at(-1)]),
      ],
    );
    final shown = offlineDepartures(departures, now);
    expect(shown.lines.first.departures.map((departure) => departure.time), [at(3).time, at(8).time]);
    expect(shown.lines.first.departures.first.atStop, isNull);
    expect(shown.lines.last.departures, isEmpty);
  });
}
