import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/features/traffic/disruption_widgets.dart';
import 'package:website_app/features/traffic/traffic_providers.dart';
import 'package:website_app/features/traffic/traffic_screen.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/android_text_scaler.dart';
import '../support/fake_backend.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// The traffic page on IDFM's levels (T1): one mark per level in the list as in the grid, a legend, and the bus lines
/// around the user or theirs rather than hundreds of them
void main() {
  const bus69 = LineSummary(id: 'C01069', name: '69', mode: TransportMode.bus, color: 'A0006E', textColor: 'FFFFFF');

  FakeBackend backend() => standardBackend()
    ..get('/api/v2/traffic', [
      LineTraffic(line: metro1, severity: DisruptionSeverity.blocking, titles: [metroStopped.title!]).toJson(),
      const LineTraffic(line: rerA, works: true).toJson(),
      // Around Châtelet
      const LineTraffic(line: bus38, severity: DisruptionSeverity.disrupted, titles: ['Bus 38 : manifestation']).toJson(),
      // Far from it
      const LineTraffic(line: bus69, severity: DisruptionSeverity.blocking, titles: ['Bus 69 : déviation']).toJson(),
    ]);

  Future<void> openTraffic(WidgetTester tester) async {
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    unawaited(container.read(routerProvider).push(Routes.traffic));
    await settle(tester);
    expect(find.byType(TrafficScreen), findsOneWidget);
  }

  Finder badgeOf(LineSummary line) => find.byWidgetPredicate((widget) => widget is LineBadge && widget.line.id == line.id);

  testWidgets('a large text on a small phone: the home page and a stop say their words whole', (tester) async {
    await pumpApp(tester, backend(), size: const Size(320, 640), textScaler: const AndroidTextScaler());
    RenderParagraph paragraph(String text) =>
        tester.renderObject<RenderParagraph>(find.descendant(of: find.text(text).first, matching: find.byType(RichText)));
    expect(paragraph(currentL10n.homeSearchHint).didExceedMaxLines, isFalse);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    unawaited(container.read(routerProvider).push(Uri(path: Routes.aroundPath, queryParameters: {
      'lat': '${chatelet.lat}',
      'lon': '${chatelet.lon}',
      'name': 'Châtelet',
    }).toString()));
    await settle(tester);
    // "Y aller" its icon alone: the name keeps the width
    expect(find.text(currentL10n.goThere), findsNothing);
    expect(find.byTooltip(currentL10n.goThere), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('a large text on a small phone: the level goes on two lines, the names of the choice one size', (tester) async {
    await pumpApp(tester, backend(), size: const Size(320, 640), textScaler: const AndroidTextScaler());
    // An overflow would fail the test
    await openTraffic(tester);
    expect(find.text(severityLabel(DisruptionSeverity.blocking)), findsWidgets);
    double height(String name) => tester.getRect(find.text(name)).height;
    expect(height(currentL10n.trafficFilterAll), closeTo(height(currentL10n.trafficFilterAround), 0.01));
    await closeApp(tester);
  });

  testWidgets('the bus lines around the user first, theirs or all of them a tap away', (tester) async {
    final requests = backend();
    await pumpApp(tester, requests);
    await openTraffic(tester);

    // Around Châtelet: the 38, not the 69
    expect(find.text(currentL10n.disruptedBusLines(2)), findsOneWidget);
    final filter = tester.widget<SegmentedButton<BusFilter>>(find.byType(SegmentedButton<BusFilter>));
    expect(filter.selected, {BusFilter.around});
    expect(badgeOf(bus38), findsOneWidget);
    expect(badgeOf(bus69), findsNothing);
    // Asked from the GTFS's stops within 500 m, around the user
    final box = requests.requestsTo('/api/v2/stops').map((request) => request.queryParameters).lastWhere((query) => query['limit'] == 100);
    expect(box['minLat'] as double, closeTo(48.8584 - 0.0045, 0.001));
    expect(box['maxLon'] as double, closeTo(2.3470 + 0.0068, 0.001));

    // Theirs: none saved, said how to have some
    await tapOn(tester, find.text(currentL10n.trafficFilterMine));
    expect(find.text(currentL10n.trafficMineHint), findsOneWidget);
    expect(badgeOf(bus38), findsNothing);

    // All of them; the choice kept when the page opens again
    await tapOn(tester, find.text(currentL10n.trafficFilterAll));
    expect(badgeOf(bus69), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    await openTraffic(tester);
    expect(badgeOf(bus69), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('without a position, no "around me": all the bus lines', (tester) async {
    await pumpApp(tester, backend(), position: null);
    await openTraffic(tester);

    expect(find.text(currentL10n.trafficFilterAround), findsNothing);
    expect(tester.widget<SegmentedButton<BusFilter>>(find.byType(SegmentedButton<BusFilter>)).selected, {BusFilter.all});
    expect(badgeOf(bus69), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('a line has the same mark in the list as on its badge in the grid, and the grid a legend', (tester) async {
    await pumpApp(tester, backend());
    await openTraffic(tester);

    // The metro 1 interrupted: its level's mark next to its word, and on its badge's corner
    final marks = tester.widgetList<TrafficMark>(find.byType(TrafficMark)).where((mark) => mark.severity == DisruptionSeverity.blocking);
    expect(marks.length, greaterThanOrEqualTo(2));
    expect(find.descendant(of: find.byType(TrafficMark), matching: find.byIcon(severityIcon(DisruptionSeverity.blocking))), findsWidgets);
    // The RER A's works: the works sign, said "Travaux"
    await scrollTo(tester, find.byType(TrafficLegend));
    expect(find.descendant(of: find.byType(TrafficLegend), matching: find.text(currentL10n.severityBlocking)), findsOneWidget);
    expect(find.descendant(of: find.byType(TrafficLegend), matching: find.text(currentL10n.severityWorks)), findsOneWidget);
    expect(find.descendant(of: find.byType(TrafficLegend), matching: find.byType(WorksSign)), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets("the home page's summary marks a line in works as the traffic page does", (tester) async {
    // Works rated disrupted by IDFM, nothing else: the works sign, not the disrupted mark
    await pumpApp(tester, standardBackend()
      ..get('/api/v2/traffic', [
        const LineTraffic(line: rerA, severity: DisruptionSeverity.disrupted, works: true, titles: ['RER A : travaux']).toJson(),
      ]));
    await scrollTo(tester, find.byType(TrafficSummaryCard));
    expect(find.descendant(of: find.byType(TrafficSummaryCard), matching: find.byType(WorksSign)), findsOneWidget);

    await closeApp(tester);
  });

  test('the filter shown: the one chosen, else around a known position, else the user\'s lines, else all', () {
    expect(busFilterOf(located: true, hasLines: true), BusFilter.around);
    expect(busFilterOf(located: false, hasLines: true), BusFilter.mine);
    expect(busFilterOf(located: false, hasLines: false), BusFilter.all);
    expect(busFilterOf(chosen: BusFilter.all, located: true, hasLines: true), BusFilter.all);
    // Never around an unknown position
    expect(busFilterOf(chosen: BusFilter.around, located: false, hasLines: false), BusFilter.all);
  });
}
