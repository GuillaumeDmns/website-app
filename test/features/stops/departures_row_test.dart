import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/theme.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/core/widgets/departure_time.dart';
import 'package:website_app/features/stops/widgets/stop_departures_card.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/samples.dart';

void main() {
  setUp(() => useLocale(const Locale('fr')));
  final now = DateTime.utc(2026, 11, 14, 7);
  DateTime inMinutes(int minutes) => now.add(Duration(minutes: minutes, seconds: 20));

  group('the departures after the first one', () {
    test('their minutes counted once', () {
      final departures = [for (final minutes in [7, 12, 47]) departure(inMinutes(minutes))];
      expect(followingDepartures(departures, now), 'puis 12 et 47\u00a0min');
      expect(followingDepartures(departures.take(2).toList(), now), 'puis 12\u00a0min');
      expect(followingDepartures(departures, now, count: 1), 'puis 12\u00a0min');
    });

    test('on the scale of nearness, lowered within the sentence; the same one twice said once', () {
      final atPlatform = Departure(time: now.add(const Duration(seconds: 10)), realtime: true, atStop: true);
      expect(
        followingDepartures([departure(inMinutes(1)), atPlatform, departure(inMinutes(10))], now, mode: TransportMode.metro),
        'puis à quai et 10\u00a0min',
      );
      expect(
        followingDepartures([departure(inMinutes(1)), Departure(time: now.add(const Duration(seconds: 50)), realtime: true)], now),
        'puis en approche',
      );
      expect(followingDepartures([departure(inMinutes(1)), departure(inMinutes(2)), departure(inMinutes(2))], now), 'puis 2\u00a0min ×2');
    });

    test('none after it: nothing', () {
      expect(followingDepartures([departure(inMinutes(7))], now), isNull);
      expect(followingDepartures(const [], now), isNull);
    });

    test('over an hour ahead, every one a clock time: one unit in the sentence; a cancelled one left out', () {
      final departures = [
        departure(inMinutes(7)),
        departure(inMinutes(20), status: DepartureStatus.cancelled),
        departure(inMinutes(58)),
        departure(DateTime.utc(2026, 11, 14, 8, 5)),
      ];
      expect(followingDepartures(departures, now), 'puis ${formatClock(departures[2].time)} et ${formatClock(departures[3].time)}');
      // Within the hour, minutes
      expect(followingDepartures(departures.take(3).toList(), now), 'puis 58\u00a0min');
    });
  });

  test("a stop's rows, the next departure first (never by their names), those without any last", () {
    LineDepartures row(String destination, List<int> minutes) =>
        LineDepartures(line: rerA, destination: destination, departures: [for (final m in minutes) departure(inMinutes(m))]);
    final rows = [row('Boissy', [16]), row('Cergy', [6]), row('Marne-la-Vallée', []), row('Poissy', [5])];
    expect([for (final row in nextFirst(rows)) row.destination], ['Poissy', 'Cergy', 'Boissy', 'Marne-la-Vallée']);
  });

  testWidgets("a stop's card (Mes arrêts, À proximité): the next departure first", (tester) async {
    LineDepartures row(String destination, int minutes) =>
        LineDepartures(line: rerA, destination: destination, departures: [departure(inMinutes(minutes))]);
    await tester.pumpWidget(ProviderScope(child: MaterialApp(
      theme: AppTheme.lightTheme,
      locale: const Locale('fr'),
      localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: StopDeparturesCard(
          now: now,
          departures: StopDepartures(stop: chatelet, realtimeAvailable: true, lines: [
            row('Paris Saint-Lazare', 6),
            row('Saint-Cloud', 16),
            row('Saint-Nom-la-Bretèche', 5),
            row('Versailles Rive Droite', 1),
          ]),
        ),
      ),
    )));
    expect([for (final row in tester.widgetList<LineDeparturesRow>(find.byType(LineDeparturesRow))) row.row.destination],
        ['Versailles Rive Droite', 'Saint-Nom-la-Bretèche', 'Paris Saint-Lazare', 'Saint-Cloud']);
  });

  testWidgets('its last departure said first, the following ones up to it', (tester) async {
    final departures = [for (final minutes in [7, 12, 47]) departure(inMinutes(minutes))];
    Future<void> show(Departure? last) => tester.pumpWidget(ProviderScope(child: MaterialApp(
          theme: AppTheme.lightTheme,
          locale: const Locale('fr'),
          localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: LineDeparturesRow(row: LineDepartures(line: bus38, destination: 'Gare de Lyon', departures: departures), now: now, last: last),
          ),
        )));
    String details() => tester.widget<Text>(find.byWidgetPredicate((widget) => widget is Text && widget.textSpan != null)).textSpan!.toPlainText();
    await show(departures[2]);
    expect(details(), '${currentL10n.lastDepartureAt(formatClock(departures[2].time))} · puis 12\u00a0min');
    // The next but one: nothing in between to list
    await show(departures[1]);
    expect(details(), currentL10n.lastDepartureAt(formatClock(departures[1].time)));
    await show(departures[0]);
    expect(details(), currentL10n.lastDeparture);
    await show(null);
    expect(details(), 'puis 12 et 47\u00a0min');
  });

  test('a short train said only when another one is long', () {
    LineDepartures row(List<TrainLength?> lengths) => LineDepartures(line: rerA, destination: 'Boissy', departures: [
          for (final length in lengths) departure(inMinutes(5)).copyWith(trainLength: length),
        ]);
    expect(shortTrainsDiffer([row([TrainLength.short, TrainLength.short])]), isFalse);
    expect(shortTrainsDiffer([row([TrainLength.short, null])]), isFalse);
    expect(shortTrainsDiffer([row([TrainLength.short]), row([TrainLength.long])]), isTrue);
  });

  group('a line and destination of a stop', () {
    Future<void> pump(WidgetTester tester, LineDepartures row, {bool realtimeAvailable = true}) => tester.pumpWidget(ProviderScope(child: MaterialApp(
          theme: AppTheme.lightTheme,
          locale: const Locale('fr'),
          localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: LineDeparturesRow(row: row, now: now, realtimeAvailable: realtimeAvailable)),
        )));

    testWidgets('the destination in clear, one departure large, the next ones under the destination', (tester) async {
      await pump(tester, LineDepartures(line: bus38, destination: 'Gare de Lyon', departures: [
        for (final minutes in [7, 12, 47]) departure(inMinutes(minutes)),
      ]));

      expect(find.text('Gare de Lyon'), findsOneWidget);
      expect(find.text('puis 12 et 47\u00a0min'), findsOneWidget);
      // Not three times side by side, squeezing the destination
      expect(find.byType(DepartureTime), findsOneWidget);
    });

    testWidgets('only scheduled, its platform: said with the next ones', (tester) async {
      await pump(tester, LineDepartures(line: rerA, destination: 'Saint-Germain-en-Laye', departures: [
        departure(inMinutes(15), realtime: false).copyWith(platform: '2'),
        departure(inMinutes(51), realtime: false),
      ]));
      expect(find.text('puis 51\u00a0min · horaire prévu · voie\u00a02'), findsOneWidget);

      // The whole stop without real time is said above its rows, not on each
      await pump(tester, LineDepartures(line: rerA, destination: 'Saint-Germain-en-Laye', departures: [
        departure(inMinutes(15), realtime: false),
      ]), realtimeAvailable: false);
      expect(find.textContaining('oraire prévu'), findsNothing);
    });

    testWidgets('large text (×1.8): the details wrap on two lines rather than being cut', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pump(tester, LineDepartures(line: rerA, destination: 'Saint-Germain-en-Laye', departures: [
        departure(inMinutes(15), realtime: false).copyWith(platform: '2'),
        departure(inMinutes(51), realtime: false),
      ]));

      final details = tester.widget<Text>(find.text('puis 51\u00a0min · horaire prévu · voie\u00a02'));
      expect(details.maxLines, 2);
    });

    testWidgets('a note alone starts its line', (tester) async {
      await pump(tester, LineDepartures(line: bus38, destination: 'Gare de Lyon', departures: [departure(inMinutes(15), realtime: false)]));
      expect(find.text('Horaire prévu'), findsOneWidget);
    });
  });

  testWidgets('a screen reader says the next departure, then the following ones', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(ProviderScope(child: MaterialApp(
      theme: AppTheme.lightTheme,
      locale: const Locale('fr'),
      localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: LineDeparturesRow(
          now: now,
          onTap: () {},
          row: LineDepartures(line: bus38, destination: 'Porte d’Orléans', departures: [for (final m in [3, 12]) departure(inMinutes(m))]),
        ),
      ),
    )));
    final label = tester.getSemantics(find.byType(LineDeparturesRow)).label.replaceAll('\u00a0', ' ');
    final next = label.indexOf('3 min');
    expect(label, startsWith(bus38.label));
    expect(next, greaterThan(label.indexOf('Porte d’Orléans')));
    expect(label.indexOf('puis 12 min'), greaterThan(next));
    expect('puis'.allMatches(label), hasLength(1));
    semantics.dispose();
  });

  testWidgets('a departure cancelled: the word as it is, its planned time struck through', (tester) async {
    final cancelled = departure(inMinutes(12), status: DepartureStatus.cancelled);
    await tester.pumpWidget(ProviderScope(child: MaterialApp(
      theme: AppTheme.lightTheme,
      locale: const Locale('fr'),
      localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: LineDeparturesRow(now: now, row: LineDepartures(line: bus38, destination: 'Porte d’Orléans', departures: [cancelled])),
      ),
    )));
    TextDecoration? decoration(String text) => tester.widget<Text>(find.text(text)).style?.decoration;
    expect(decoration(currentL10n.departureCancelled), isNot(TextDecoration.lineThrough));
    expect(decoration(formatClock(cancelled.aimedTime ?? cancelled.time)), TextDecoration.lineThrough);
  });
}
