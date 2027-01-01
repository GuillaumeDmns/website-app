import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/theme.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/core/widgets/day_chips.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/core/widgets/ui.dart';
import 'package:website_app/features/bikes/bike_widgets.dart';
import 'package:website_app/features/go/widgets/go_card_parts.dart';
import 'package:website_app/features/journey/widgets/journey_card.dart';
import 'package:website_app/features/journey/widgets/journey_timeline.dart';
import 'package:website_app/features/lines/widgets/line_stop_tile.dart';
import 'package:website_app/features/stops/widgets/stop_departures_card.dart';
import 'package:website_app/features/vehicle/vehicle_ride.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/android_text_scaler.dart';
import '../../support/samples.dart';

/// The pages' shared pieces with Android's largest text, and on a small screen
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await initializeDateFormatting();
  });

  Widget page(Widget child, {bool large = true, double width = 380, Size screen = const Size(412, 915)}) => MediaQuery(
        data: MediaQueryData(size: screen, textScaler: large ? const AndroidTextScaler() : TextScaler.noScaling),
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          locale: const Locale('fr'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
          home: Scaffold(body: Align(alignment: Alignment.topLeft, child: SizedBox(width: width, child: child))),
        ),
      );

  int linesOf(WidgetTester tester, String text) {
    final paragraph = tester.renderObject<RenderParagraph>(find.descendant(of: find.text(text), matching: find.byType(RichText)));
    return paragraph.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: text.length)).map((box) => box.top.round()).toSet().length;
  }

  testWidgets('the times of a journey stay on one line with a large text', (tester) async {
    await tester.pumpWidget(page(const TimelineRow(color: Colors.red, time: '00:43', child: Text('Châtelet'))));
    expect(linesOf(tester, '00:43'), 1);
  });

  for (final large in [false, true]) {
    testWidgets("a vehicle's stops say their whole name in the height of their row${large ? ' with a large text' : ''}", (tester) async {
      const names = ['Champs-Élysées - Clemenceau', 'Palais Royal - Musée du Louvre', 'Nation'];
      await tester.pumpWidget(page(
        SingleChildScrollView(
          child: VehicleRide(
            ride: RideData(stops: [for (final name in names) RideStop(stopId: name, name: name, time: DateTime.utc(2026, 12, 25, 18, 10))]),
            color: Colors.amber,
            mode: TransportMode.metro,
            now: DateTime.utc(2026, 12, 25, 18),
          ),
        ),
        large: large,
        width: large ? 412 : 320,
      ));

      final rows = [for (final name in names) tester.getCenter(find.text(name)).dy];
      expect(rows[1] - rows[0], closeTo(rows[2] - rows[1], 0.1), reason: 'the rail keeps its steps');
      for (final name in names) {
        final paragraph = tester.renderObject<RenderParagraph>(find.descendant(of: find.text(name), matching: find.byType(RichText)));
        expect(paragraph.didExceedMaxLines, isFalse, reason: name);
      }
    });
  }

  testWidgets('a journey\'s walking instructions push the next stop down, whatever their lines', (tester) async {
    const long = 'Prenez la sortie 7, place Sainte-Opportune, puis tournez à droite dans la rue des Halles et continuez';
    for (final large in [false, true]) {
      await tester.pumpWidget(page(
        const Column(children: [
          TimelineRow(color: Colors.red, dotted: true, child: ListTile(leading: Icon(Icons.turn_right), title: Text(long))),
          TimelineRow(color: Colors.red, time: '00:43', dot: true, child: Text('Châtelet')),
        ]),
        large: large,
      ));
      expect(tester.getTopLeft(find.text('Châtelet')).dy, greaterThanOrEqualTo(tester.getBottomLeft(find.text(long)).dy));
    }
  });

  testWidgets("a line's stop says its name beside what is said of it, with a large text and on a small screen", (tester) async {
    const rail = RailSpec(color: Colors.red, lane: 0);
    for (final large in [false, true]) {
      await tester.pumpWidget(page(
        const SingleChildScrollView(
          child: Column(children: [
            LineStopTile(stop: StopRef(id: '1', name: 'Montparnasse - Bienvenue', lat: 48.85, lon: 2.35), rail: rail, closed: true),
            LineStopTile(stop: StopRef(id: '2', name: 'Vernouillet - Verneuil', lat: 48.85, lon: 2.35), rail: rail),
            LineStopTile(stop: StopRef(id: '3', name: 'Nation', lat: 48.85, lon: 2.35), rail: rail, origin: 'Votre gare'),
          ]),
        ),
        large: large,
        width: large ? 400 : 320,
        screen: Size(large ? 412 : 320, 915),
      ));
      expect(tester.takeException(), isNull);
      for (final name in ['Montparnasse - Bienvenue', 'Vernouillet - Verneuil', 'Nation']) {
        final paragraph = tester.renderObject<RenderParagraph>(find.descendant(of: find.text(name), matching: find.byType(RichText)));
        expect(paragraph.didExceedMaxLines, isFalse, reason: name);
      }
      expect(find.byTooltip('Non desservi'), findsOneWidget);
      expect(find.text('Votre gare'), findsOneWidget);
    }
  });

  testWidgets('a round action says its whole name with a large text', (tester) async {
    await tester.pumpWidget(page(RoundAction(icon: Icons.schedule, label: 'Fiche horaire', onPressed: () {}), width: 110));
    final label = tester.renderObject<RenderParagraph>(find.descendant(of: find.text('Fiche horaire'), matching: find.byType(RichText)));
    expect(label.didExceedMaxLines, isFalse);
  });

  testWidgets('a round action of one word is made smaller instead of broken', (tester) async {
    await tester.pumpWidget(page(RoundAction(icon: Icons.ios_share, label: 'Partager', onPressed: () {}), width: 80));
    expect(linesOf(tester, 'Partager'), 1);
    expect(tester.getRect(find.text('Partager')).width, lessThanOrEqualTo(80));
  });

  testWidgets("GO's figure keeps its unit beside it with a large text", (tester) async {
    await tester.pumpWidget(page(
      const GoCardHeader(leading: Icon(Icons.train), title: 'Nation', figure: '7', unit: 'min', figureLabel: 'départ dans'),
      width: 240,
    ));
    final figure = tester.getRect(find.text('7'));
    final unit = tester.getRect(find.text('min'));
    expect(unit.left, greaterThan(figure.left));
    expect(unit.top, lessThan(figure.bottom));
  });

  testWidgets('a choice of a segmented button is never cut nor broken', (tester) async {
    await tester.pumpWidget(page(const SegmentLabel('Normale', among: ['Lente', 'Normale']), width: 40));
    expect(linesOf(tester, 'Normale'), 1);
    expect(tester.getSize(find.byType(SegmentLabel)).width, lessThanOrEqualTo(40));
  });

  testWidgets('the names of a segmented button keep one size', (tester) async {
    double height(String text) => tester.getRect(find.text(text)).height;
    const names = ['Autour de moi', 'Toutes'];
    await tester.pumpWidget(page(
      Row(children: [for (final name in names) SizedBox(width: 60, child: SegmentLabel(name, among: names))]),
    ));
    expect(height('Toutes'), closeTo(height('Autour de moi'), 0.01));
  });

  testWidgets('the name of a metro line stays within its circle with a large text', (tester) async {
    await tester.pumpWidget(page(const Align(alignment: Alignment.topLeft, child: LineBadge(metro1, size: 28))));
    final badge = tester.getRect(find.byType(LineBadge));
    expect(badge.size, const Size(28, 28));
    final fitted = tester.getRect(find.byType(FittedBox));
    expect(badge.deflate(28 * 0.16 - 0.01).contains(fitted.topLeft), isTrue);
  });

  testWidgets("a Vélib station's figures: side by side at one height, one per row with a large text", (tester) async {
    Rect figure(String text) => tester.getRect(find.ancestor(of: find.text(text), matching: find.byType(Container)).first);
    const station = BikeStation(id: '1', name: 'Châtelet - Rivoli', lat: 48.859, lon: 2.348, mechanical: 5, electric: 3, docks: 10);

    await tester.pumpWidget(page(const BikeFigures(station: station), large: false));
    expect(figure('5').top, figure('10').top);
    expect(figure('5').height, figure('10').height);

    await tester.pumpWidget(page(const BikeFigures(station: station)));
    expect(figure('3').top, greaterThan(figure('5').bottom));
    expect(figure('3').width, 380);
  });

  testWidgets('the days are touched on 48 dp', (tester) async {
    final today = DateTime(2026, 12, 23);
    DateTime? chosen;
    await tester.pumpWidget(page(DayChips(day: today, today: today, onChanged: (day) => chosen = day), large: false));
    // Just above the chip itself, which is 36 high
    final chip = tester.getRect(find.ancestor(of: find.text('Demain'), matching: find.byType(TapTarget)));
    expect(chip.height, greaterThanOrEqualTo(48));
    await tester.tapAt(chip.topCenter + const Offset(0, 2));
    expect(chosen, DateTime(2026, 12, 24));
  });

  test('a switch turned off is seen: its outline and thumb at 3:1 on the page', () {
    double contrast(Color a, Color b) {
      final (la, lb) = (a.computeLuminance(), b.computeLuminance());
      return (la > lb ? la + 0.05 : lb + 0.05) / (la > lb ? lb + 0.05 : la + 0.05);
    }

    for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
      final outline = theme.switchTheme.trackOutlineColor!.resolve({})!;
      expect(contrast(outline, theme.scaffoldBackgroundColor), greaterThanOrEqualTo(3));
      expect(theme.switchTheme.thumbColor!.resolve({}), outline);
      // On, Material's own
      expect(theme.switchTheme.trackOutlineColor!.resolve({WidgetState.selected}), isNull);
    }
  });

  testWidgets('a big stop says how many lines its badges leave out', (tester) async {
    Future<void> show(int count) => tester.pumpWidget(page(Builder(
          builder: (context) => Wrap(
            children: stopLineBadges(context, [for (var i = 0; i < count; i++) LineSummary(id: 'C$i', name: '$i', mode: TransportMode.bus)], shown: 8),
          ),
        )));
    await show(13);
    expect(find.byType(LineBadge), findsNWidgets(8));
    expect(find.text('+5'), findsOneWidget);
    await show(8);
    expect(find.byType(LineBadge), findsNWidgets(8));
    expect(find.textContaining('+'), findsNothing);
  });

  testWidgets("a departure's destination on two lines rather than cut", (tester) async {
    final now = DateTime.utc(2026, 11, 14, 7);
    const destination = 'Marne-la-Vallée Chessy';
    final next = departure(now.add(const Duration(minutes: 12)));
    for (final row in [
      LineDeparturesRow(now: now, row: LineDepartures(line: rerA, destination: destination, departures: [next])),
      TrainDepartureRow(now: now, line: rerA, destination: destination, departure: next.copyWith(mission: 'QIKY')),
    ]) {
      // With a large text, on a usual phone, on a small one
      for (final (large, screen, lines) in [
        (true, const Size(412, 915), 2),
        (false, const Size(412, 915), 1),
        (false, const Size(320, 640), 2),
      ]) {
        await tester.pumpWidget(ProviderScope(child: page(row, large: large, screen: screen, width: screen.width - 32)));
        expect(tester.widget<Text>(find.text(destination)).maxLines, lines, reason: '${row.runtimeType} $screen');
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('a way walked from end to end says its duration once', (tester) async {
    final start = DateTime.utc(2026, 11, 14, 7);
    final journey = JourneyOption(departure: start, arrival: start.add(const Duration(hours: 2)), duration: 7200, sections: [walk(start, 7200)]);
    await tester.pumpWidget(ProviderScope(child: page(JourneyCard(journey: journey, now: start, onTap: () {}))));
    expect(find.text(formatDuration(7200)), findsOneWidget);
    expect(find.text('120'), findsNothing);
    expect(find.byIcon(Icons.directions_walk), findsOneWidget);
  });
}
