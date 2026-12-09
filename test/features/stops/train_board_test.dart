import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/app/theme.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/features/stops/widgets/stop_departures_card.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/samples.dart';

void main() {
  setUp(() => useLocale(const Locale('fr')));
  final now = DateTime.utc(2026, 10, 28, 20);
  DateTime inMinutes(int minutes) => now.add(Duration(minutes: minutes));

  test("a train line's destinations in one board, in time order, as far as all of them are known", () {
    final board = trainBoard([
      // Every 7 min: its 5 departures run out at 31 min
      LineDepartures(line: rerA, destination: 'Paris Saint-Lazare', departures: [
        for (final minutes in [3, 10, 17, 24, 31]) departure(inMinutes(minutes)),
      ]),
      // Twice in the next hour: both known
      LineDepartures(line: rerA, destination: 'Maisons-Laffitte', departures: [departure(inMinutes(6)), departure(inMinutes(40))]),
    ], perDestination: 5);

    expect([for (final train in board) (train.departure.time.difference(now).inMinutes, train.destination[0])],
        [(3, 'P'), (6, 'M'), (10, 'P'), (17, 'P'), (24, 'P'), (31, 'P')]);
    // None ran out: all of them
    expect(trainBoard([LineDepartures(line: rerA, destination: 'Cergy', departures: [departure(inMinutes(5))])], perDestination: 5),
        hasLength(1));
  });

  test('in the order of the times printed: a train on time a few seconds early never comes before one printed earlier', () {
    // Bécon: FOPE due 18:57 expected 18:56:10, PEBU due 18:56 expected 18:56:40, POPI due 18:57 on the dot: printed
    // 18:57, 18:56, 18:57 when sorted on the expected times
    DateTime at(int minutes, [int seconds = 0]) => inMinutes(minutes).add(Duration(seconds: seconds));
    final board = trainBoard([
      LineDepartures(line: rerA, destination: 'F', departures: [departure(at(0, 10), aimed: at(1), mission: 'FOPE')]),
      LineDepartures(line: rerA, destination: 'P', departures: [departure(at(0, 40), aimed: at(0), mission: 'PEBU')]),
      LineDepartures(line: rerA, destination: 'Q', departures: [departure(at(1), mission: 'POPI')]),
      // Late enough for its new time to be printed: by that one
      LineDepartures(line: rerA, destination: 'R', departures: [departure(at(2), aimed: at(-2), mission: 'RAPE')]),
    ], perDestination: 5);

    expect([for (final train in board) train.departure.mission], ['PEBU', 'FOPE', 'POPI', 'RAPE']);
  });

  testWidgets('a train of the board: its time, its delay, its mission and destination, its platform', (tester) async {
    final delayed = departure(inMinutes(4), aimed: inMinutes(1), mission: 'POPU', status: DepartureStatus.delayed).copyWith(platform: 'A');
    await tester.pumpWidget(ProviderScope(child: MaterialApp(
      theme: AppTheme.lightTheme,
      locale: const Locale('fr'),
      localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: TrainDepartureRow(line: rerA, departure: delayed, destination: 'Paris Saint-Lazare', now: now),
      ),
    )));

    // The planned time struck through, the new one beside it in the delay's color: nothing to add up
    final planned = tester.widget<Text>(find.text(formatClock(inMinutes(1))));
    expect(planned.style?.decoration, TextDecoration.lineThrough);
    final now4 = tester.widget<Text>(find.text(formatClock(inMinutes(4))));
    expect(now4.style?.color, AppColors.light.delayed);
    expect(find.bySemanticsLabel(currentL10n.retimedClock(formatClock(inMinutes(4)), formatClock(inMinutes(1)))), findsOneWidget);
    expect(find.text('POPU'), findsOneWidget);
    expect(find.text('Paris Saint-Lazare'), findsOneWidget);
    expect(find.text('Voie A'), findsOneWidget);
  });

  testWidgets('a short train is said so under its destination, with the note of the real time', (tester) async {
    final short = departure(inMinutes(4), mission: 'POPU')
        .copyWith(platform: 'A', trainLength: TrainLength.short, note: 'Arrêt reporté voie B');
    await tester.pumpWidget(ProviderScope(child: MaterialApp(
      theme: AppTheme.lightTheme,
      locale: const Locale('fr'),
      localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Column(children: [
          TrainDepartureRow(line: rerA, departure: short, destination: 'Paris Saint-Lazare', now: now),
          TrainDepartureRow(line: rerA, departure: short.copyWith(status: DepartureStatus.missed), destination: 'Cergy', now: now),
        ]),
      ),
    )));

    expect(find.text('Train court · Arrêt reporté voie B'), findsOneWidget);
    // Passed without stopping: struck through like a cancelled one, no short train to wait for
    expect(find.text('Arrêt reporté voie B'), findsOneWidget);
  });
}
