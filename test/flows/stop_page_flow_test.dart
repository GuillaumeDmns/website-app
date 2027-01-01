import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/utils/disruption_title.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/core/utils/paris_time.dart';
import 'package:website_app/features/service_hours/service_hours.dart';
import 'package:website_app/features/stops/stop_screen.dart';
import 'package:website_app/features/stops/widgets/stop_alerts.dart';
import 'package:website_app/features/stops/widgets/stop_departures_card.dart';
import 'package:website_app/features/stops/widgets/stop_line_chips.dart';
import 'package:website_app/features/vehicle/vehicle_screen.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/fake_backend.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// A stop's page: its lines (the replacement buses apart), its departures by line, where the next bus is
void main() {
  testWidgets('replacement buses apart, departures under their line with its frequency, the next bus 2 stops away', (tester) async {
    const replacementA = LineSummary(
        id: 'C01849', name: 'A', longName: 'Remplacement RER A', mode: TransportMode.bus, color: 'FF1400', textColor: 'FFFFFF', replacement: true);
    final now = DateTime.now().toUtc();
    DateTime inMinutes(int minutes) => now.add(Duration(minutes: minutes));
    final backend = standardBackend();
    backend.get('/api/v2/stops/IDFM:70001', const StopAreaDetail(
      id: 'IDFM:70001',
      name: 'Châtelet',
      lat: 48.8584,
      lon: 2.3470,
      lines: [metro1, bus38, replacementA],
    ).toJson());
    backend.get('/api/v2/stops/IDFM:70001/departures', StopDepartures(
      stop: chatelet,
      realtimeAvailable: true,
      lines: [
        LineDepartures(line: metro1, destination: 'Nation', departures: [departure(inMinutes(3))]),
        LineDepartures(line: bus38, destination: 'Gare de Lyon', departures: [departure(inMinutes(6)), departure(inMinutes(18))]),
        LineDepartures(line: bus38, destination: 'Porte d\'Orléans', departures: [departure(inMinutes(4))]),
      ],
    ).toJson());
    backend.get('/api/v2/stops/IDFM:70001/service-hours', StopServiceHours(stop: chatelet, date: serviceDayAt(DateTime.now()), lines: [
      LineServiceHours(line: bus38, date: serviceDayAt(DateTime.now()), directions: [
        ServiceDirection(name: 'Gare de Lyon', first: inMinutes(-300), last: inMinutes(300), frequencies: [
          Frequency(period: ServicePeriod.daytime, start: inMinutes(-60), end: inMinutes(60), departures: 10, minMinutes: 12, maxMinutes: 15),
        ]),
      ]),
    ]).toJson());
    // The bus of the 6 min departure: two stops before Châtelet
    backend.get('/api/v2/lines/C02000/vehicles', [
      Vehicle(
        id: 'bus',
        destination: 'Gare de Lyon',
        direction: 0,
        branch: 0,
        fromStopId: 'IDFM:1',
        toStopId: 'IDFM:2',
        toStopName: 'Hôtel de Ville',
        progress: 0.5,
        expectedAt: inMinutes(2),
        calls: [
          VehicleCall(stopId: 'IDFM:2', stopName: 'Hôtel de Ville', expectedAt: inMinutes(2)),
          VehicleCall(stopId: 'IDFM:3', stopName: 'Pont Neuf', expectedAt: inMinutes(4)),
          VehicleCall(stopId: chatelet.id, stopName: 'Châtelet', expectedAt: inMinutes(6)),
        ],
      ).toJson(),
    ]);
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));

    // The replacement bus a chip of its own, after the lines that always stop here
    final chips = tester.widget<StopLineChips>(find.byType(StopLineChips));
    expect([for (final filter in chips.filters) filter.line?.id], [metro1.id, bus38.id, replacementA.id]);
    // (once in the page: the stop's marker on the map has its lines too)
    expect(
      find.descendant(
        of: find.byType(DraggableScrollableSheet),
        matching: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line.id == replacementA.id),
      ),
      findsOneWidget,
    );

    // The bus 38's two destinations under one badge with its frequency; the metro's single row keeps its own
    // (exactly so: the day's hours further down say it too, after "En ce moment")
    expect(
      find.text(frequencyLabel(Frequency(period: ServicePeriod.daytime, start: now, end: now, departures: 10, minMinutes: 12, maxMinutes: 15))),
      findsOneWidget,
    );
    final rows = tester.widgetList<LineDeparturesRow>(find.byType(LineDeparturesRow)).toList();
    // Under their line's header, which opens the line; the metro before the bus, each line's next departure first
    expect([for (final row in rows) (row.row.destination, row.showBadge)], [
      ('Nation', false),
      ("Porte d'Orléans", false),
      ('Gare de Lyon', false),
    ]);
    expect([for (final header in tester.widgetList<StopLineHeader>(find.byType(StopLineHeader))) header.line.id], [metro1.id, bus38.id]);
    // Where its next bus is
    expect(rows[2].approach, currentL10n.departureVehicleAway(2));
    expect(find.textContaining(currentL10n.departureVehicleAway(2).replaceFirst('à', 'À')), findsOneWidget);
    expect(rows[1].approach, isNull);

    // A bus's departure opens that bus too, like a train's (V3): found by its planned time here, this stop in bold on
    // its ride
    backend.get('/api/v2/lines/C02000/run', VehicleRun(id: 'bus', destination: 'Gare de Lyon', next: [
      VehicleCall(stopId: 'IDFM:2', stopName: 'Hôtel de Ville', expectedAt: inMinutes(2)),
      VehicleCall(stopId: chatelet.id, stopName: 'Châtelet', expectedAt: inMinutes(6)),
    ]).toJson());
    await tapOn(tester, find.descendant(of: find.byType(LineDeparturesRow), matching: find.text('Gare de Lyon')));
    expect(find.byType(VehicleScreen), findsOneWidget);
    final request = backend.requestsTo('/api/v2/lines/C02000/run').single;
    expect(request.queryParameters['stop'], chatelet.id);
    expect(request.queryParameters['aimed'], isNotNull);
    expect(request.queryParameters.containsKey('trainNumber'), isFalse);
    expect(find.text('Hôtel de Ville'), findsOneWidget);
    expect(find.text(currentL10n.rideYourStop), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets("a large stop's page (design B): its lines as chips filtering what follows, what touches it first, the rest folded",
      (tester) async {
    final backend = standardBackend();
    Map<String, dynamic> at(Disruption disruption, bool here) => disruption.toJson()..['here'] = here;
    backend.get('/api/v2/stops/IDFM:70001/disruptions', [
      at(elevatorOutage, true),
      at(metroStopped, true),
      at(const Disruption(id: 'rer-a-far', severity: DisruptionSeverity.disrupted, category: DisruptionCategory.works,
          title: 'RER A : travaux à Boissy', active: true, lineIds: ['C01742']), false),
    ]);
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));

    // What touches the stop over its departures, one row each; works elsewhere on its lines folded under them
    expect(find.descendant(of: find.byType(StopAlerts), matching: find.text(titleBeside(metro1, metroStopped.title!))), findsOneWidget);
    expect(find.descendant(of: find.byType(StopAlerts), matching: find.text(currentL10n.brokenElevators(1))), findsOneWidget);
    expect(find.text(currentL10n.elsewhereOnLines(1)), findsOneWidget);
    expect(find.text('RER A : travaux à Boissy'), findsNothing);
    expect(tester.getTopLeft(find.byType(StopAlerts)).dy, lessThan(tester.getTopLeft(find.text(currentL10n.nextDepartures)).dy));
    expect(tester.getTopLeft(find.text(currentL10n.elsewhereOnLines(1))).dy, greaterThan(tester.getTopLeft(find.text('UPAC')).dy));

    // The RER's chip: its departures alone, and what touches the stop or that line
    Finder chip(String lineId) => find.descendant(
          of: find.byType(StopLineChips),
          matching: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line.id == lineId),
        );
    await tapOn(tester, chip(rerA.id));
    expect(find.text('UPAC'), findsOneWidget);
    expect(find.text('Nation'), findsNothing);
    expect(find.text(titleBeside(metro1, metroStopped.title!)), findsNothing);
    expect(find.text(currentL10n.brokenElevators(1)), findsOneWidget);
    expect(find.text(currentL10n.elsewhereOnLines(1)), findsOneWidget);
    // Its timetable from there
    expect(tester.widget<StopLineHeader>(find.byType(StopLineHeader)).line.id, rerA.id);

    // Again: every line
    await tapOn(tester, chip(rerA.id));
    expect(find.text('Nation'), findsOneWidget);
    expect(find.text(titleBeside(metro1, metroStopped.title!)), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets("a stop's departures say their line's last one, and in the place of a line without any, its service",
      (tester) async {
    const replacementA = LineSummary(id: 'C01849', name: 'A', mode: TransportMode.bus, color: 'FF1400', replacement: true);
    final now = DateTime.now().toUtc();
    DateTime inMinutes(int minutes) => now.add(Duration(minutes: minutes));
    final backend = standardBackend();
    backend.get('/api/v2/stops/IDFM:70001', const StopAreaDetail(id: 'IDFM:70001', name: 'Châtelet', lat: 48.8584, lon: 2.3470,
        lines: [metro1, rerA, replacementA]).toJson());
    backend.get('/api/v2/stops/IDFM:70001/departures', StopDepartures(stop: chatelet, realtimeAvailable: true, lines: [
      LineDepartures(line: metro1, destination: 'Nation', departures: [departure(inMinutes(3), aimed: inMinutes(2))]),
    ]).toJson());
    ServiceDirection direction(String name, int first, int last) => ServiceDirection(name: name, first: inMinutes(first), last: inMinutes(last));
    StopServiceHours day(DateTime date, List<LineServiceHours> lines) => StopServiceHours(stop: chatelet, date: date, lines: lines);
    final today = serviceDayAt(DateTime.now());
    final tomorrow = '${today.add(const Duration(days: 1))}'.substring(0, 10);
    backend.on('GET', '/api/v2/stops/IDFM:70001/service-hours', (request) => FakeResponse(switch (request.queryParameters['date']) {
          // The next service day: the RER from 5:40, say
          final date? when date == tomorrow => day(DateTime.parse(date), [
              LineServiceHours(line: rerA, date: DateTime.parse(date), directions: [direction('Fontenay-sous-Bois', 450, 1300)]),
            ]),
          _ => day(today, [
              LineServiceHours(line: metro1, date: today, directions: [direction('Nation', -900, 2)]),
              LineServiceHours(line: rerA, date: today, directions: [direction('Fontenay-sous-Bois', -900, -30)]),
              LineServiceHours(line: replacementA, date: today, directions: [direction('Gare Saint-Lazare', 150, 190)]),
            ]),
        }.toJson()));
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));

    // The metro's next departure is its last one
    final row = tester.widget<LineDeparturesRow>(find.byType(LineDeparturesRow));
    expect(row.last, row.row.departures.first);
    expect(find.textContaining(currentL10n.lastDeparture, findRichText: true), findsOneWidget);
    // The RER over tonight, when it resumes; the replacement bus's first one
    expect(find.text(currentL10n.serviceEndedResumes(formatClock(inMinutes(450)))), findsOneWidget);
    expect(find.text(currentL10n.firstDepartureAt(formatClock(inMinutes(150)))), findsOneWidget);
    expect(backend.requestsTo('/api/v2/stops/IDFM:70001/service-hours').map((request) => request.queryParameters['date']), contains(tomorrow));
    // In the order of their kinds, under their headers
    expect([for (final header in tester.widgetList<StopLineHeader>(find.byType(StopLineHeader))) header.line.id],
        [metro1.id, rerA.id, replacementA.id]);

    await closeApp(tester);
  });

  testWidgets("a large station at night: its lines without departure a row each, those starting soon first, the rest folded",
      (tester) async {
    final now = DateTime.now().toUtc();
    DateTime inMinutes(int minutes) => now.add(Duration(minutes: minutes));
    final buses = [for (var n = 1; n <= 7; n++) LineSummary(id: 'B$n', name: '${100 + n}', mode: TransportMode.bus)];
    final backend = standardBackend();
    backend.get('/api/v2/stops/IDFM:70001', StopAreaDetail(id: 'IDFM:70001', name: 'Châtelet', lat: 48.8584, lon: 2.3470,
        lines: [metro1, ...buses]).toJson());
    backend.get('/api/v2/stops/IDFM:70001/departures', StopDepartures(stop: chatelet, realtimeAvailable: true, lines: [
      LineDepartures(line: metro1, destination: 'Nation', departures: [departure(inMinutes(3))]),
    ]).toJson());
    final today = serviceDayAt(DateTime.now());
    backend.get('/api/v2/stops/IDFM:70001/service-hours', StopServiceHours(stop: chatelet, date: today, lines: [
      for (final (index, bus) in buses.indexed)
        LineServiceHours(line: bus, date: today, directions: [
          // The last one a night bus starting in 40 min, the others over
          index == 6
              ? ServiceDirection(name: 'Nuit', first: inMinutes(40), last: inMinutes(300))
              : ServiceDirection(name: 'Jour', first: inMinutes(-1000), last: inMinutes(-30)),
        ]),
    ]).toJson());
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));

    final headers = [for (final header in tester.widgetList<StopLineHeader>(find.byType(StopLineHeader))) header];
    // The metro, then the night bus first, three of those over, then "3 autres lignes"
    expect([for (final header in headers) header.line.id], [metro1.id, 'B7', 'B1', 'B2', 'B3']);
    expect(headers[1].frequency, currentL10n.firstDepartureAt(formatClock(inMinutes(40))));
    await tapOn(tester, find.text(currentL10n.moreLines(3)));
    expect(find.byType(StopLineHeader), findsNWidgets(8));

    await closeApp(tester);
  });

  testWidgets('each thing said once: a line not stopping its chip crossed and its card; short trains only among long ones; '
      'the walking connections with their lines', (tester) async {
    final now = DateTime.now().toUtc();
    DateTime inMinutes(int minutes) => now.add(Duration(minutes: minutes));
    Departure train(int minutes, TrainLength length) => departure(inMinutes(minutes), mission: 'UPAC').copyWith(trainLength: length);
    final backend = standardBackend();
    backend.get('/api/v2/stops/IDFM:70001', const StopAreaDetail(id: 'IDFM:70001', name: 'Châtelet', lat: 48.8584, lon: 2.3470,
        lines: [metro1, rerA, bus38],
        connections: [Connection(id: 'IDFM:70007', name: 'Les Halles', minTransferSeconds: 240, lines: [metro1])]).toJson());
    var lengths = [TrainLength.short, TrainLength.short];
    backend.on('GET', '/api/v2/stops/IDFM:70001/departures', (_) => FakeResponse(StopDepartures(stop: chatelet, realtimeAvailable: true, lines: [
          LineDepartures(line: rerA, destination: 'Boissy', departures: [train(4, lengths[0]), train(12, lengths[1])]),
        ]).toJson()));
    backend.get('/api/v2/stops/IDFM:70001/disruptions', [
      (const Disruption(id: 'closed', severity: DisruptionSeverity.blocking, category: DisruptionCategory.traffic,
          title: 'Bus 38 : arrêt Châtelet non desservi', active: true, lineIds: ['C02000'])).toJson()..['here'] = true,
    ]);
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));

    // The bus 38 not stopping here (standard backend's closed lines): its chip crossed, its card, nothing else
    expect(find.descendant(of: find.byType(StopLineChips), matching: find.byIcon(Icons.block)), findsOneWidget);
    expect(find.text('Arrêt Châtelet non desservi'), findsOneWidget);
    expect(find.text(currentL10n.notServedLines('Bus 38')), findsNothing);
    // Every train short: none says so
    expect(find.text('Train court'), findsNothing);
    // Les Halles with its lines
    expect(
      find.descendant(
        of: find.widgetWithText(ListTile, 'Les Halles'),
        matching: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line.id == metro1.id),
      ),
      findsOneWidget,
    );

    // A long one among them: the short one says it
    lengths = [TrainLength.short, TrainLength.long];
    ProviderScope.containerOf(tester.element(find.byType(StopScreen))).invalidate(stopDeparturesProvider(chatelet.id));
    await settle(tester);
    expect(find.text('Train court'), findsOneWidget);

    await closeApp(tester);
  });

  test('no approach under a departure that says it is there: standing, or due within 30 s', () {
    final now = DateTime.utc(2026, 11, 27, 20, 0);
    Vehicle vehicleAt(DateTime at) => Vehicle(
          id: 'v',
          direction: 0,
          branch: 0,
          fromStopId: 'IDFM:1',
          toStopId: 'IDFM:2',
          progress: 0.5,
          expectedAt: at,
          calls: [VehicleCall(stopId: 'IDFM:2', expectedAt: at)],
        );
    String? approach(Duration inTime, {bool? atStop}) {
      final at = now.add(inTime);
      return vehicleApproach(Departure(time: at, realtime: true, atStop: atStop), 'IDFM:2', [vehicleAt(at)], now);
    }

    expect(approach(const Duration(minutes: 2)), currentL10n.departureVehicleApproaching);
    expect(approach(const Duration(seconds: 25)), isNull);
    // "En approche" already said by the departure, within the minute
    expect(approach(const Duration(seconds: 50)), isNull);
    expect(approach(const Duration(minutes: 2), atStop: true), isNull);
    // A metro waiting at its terminus is there, not coming
    final at = now.add(const Duration(minutes: 2));
    final waiting = vehicleAt(at).copyWith(fromStopId: null, toStopId: 'IDFM:3');
    expect(
      vehicleApproach(Departure(time: at, realtime: true), 'IDFM:2', [waiting], now, mode: TransportMode.metro),
      currentL10n.vehicleAtPlatform,
    );
  });
}
