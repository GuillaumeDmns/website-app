import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/core/widgets/ui.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/features/lines/line_screen.dart';
import 'package:website_app/features/lines/line_vehicles.dart';
import 'package:website_app/features/lines/widgets/line_stop_tile.dart';
import 'package:website_app/features/lines/widgets/vehicle_follow_card.dart';
import 'package:website_app/features/service_hours/service_hours.dart';
import 'package:website_app/features/stops/stop_screen.dart';
import 'package:website_app/features/stops/widgets/stop_departures_card.dart';
import 'package:website_app/features/vehicle/vehicle_screen.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/fake_backend.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// Where the user comes from travels with them: a line opened from a stop and a vehicle, Back opening again what was
/// left (F5)
void main() {
  test("a line's address carries where the user comes from, nothing when there is nothing", () {
    expect(Routes.line('C01371'), '/lines/C01371');
    expect(
      Uri.parse(Routes.line('C01371', at: 'IDFM:70001', direction: 1, vehicle: 'v1', follow: true)).queryParameters,
      {'at': 'IDFM:70001', 'dir': '1', 'vehicle': 'v1', 'follow': '1'},
    );
    // Following needs a vehicle
    expect(Routes.line('C01371', follow: true), '/lines/C01371');
  });

  Vehicle moving(DateTime now) => Vehicle(
        id: 'moving',
        destination: 'Nation',
        direction: 0,
        branch: 0,
        fromStopId: chatelet.id,
        toStopId: gareDeLyon.id,
        toStopName: 'Gare de Lyon',
        progress: 0.5,
        expectedAt: now.add(const Duration(seconds: 60)),
        calls: [
          VehicleCall(stopId: gareDeLyon.id, stopName: 'Gare de Lyon', expectedAt: now.add(const Duration(seconds: 60))),
          VehicleCall(stopId: nation.id, stopName: 'Nation', expectedAt: now.add(const Duration(minutes: 3))),
        ],
      );

  String location(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerLocationProvider);

  testWidgets("a departure of a stop opens its vehicle, then its line from there, the way it goes", (tester) async {
    await pumpApp(tester, standardBackend());
    await tapOn(tester, find.text('Châtelet'));
    expect(find.byType(StopScreen), findsOneWidget);

    // The metro 1 towards Nation: its vehicle first (V3), the line from there
    await tapOn(tester, find.descendant(of: find.byType(LineDeparturesRow), matching: find.text('Nation')).first);
    expect(find.byType(VehicleScreen), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.vehicleLine));
    expect(find.byType(LineScreen), findsOneWidget);
    expect(Uri.parse(location(tester)).queryParameters, {'at': chatelet.id, 'to': 'Nation'});
    // Opened on that direction, not both ways
    final filter = tester.widget<SegmentedButton<int>>(find.byType(SegmentedButton<int>));
    expect(filter.selected, {0});

    await closeApp(tester);
  });

  test("a vehicle's address: the vehicle, else the departure it was opened from; followed", () {
    expect(
      Uri.parse(Routes.vehicle('C01742', at: 'IDFM:70001', trainNumber: '154101', aimed: DateTime.utc(2026, 12, 7, 17, 55))).queryParameters,
      {'at': 'IDFM:70001', 'train': '154101', 'aimed': '2026-12-07T17:55:00.000Z'},
    );
    expect(Routes.vehicle('C01371', vehicle: 'v1', follow: true), '/vehicles/C01371?vehicle=v1&follow=1');
  });

  Future<void> openTheLine(WidgetTester tester) async {
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(
      tester,
      find.descendant(
        of: find.byType(DraggableScrollableSheet),
        matching: find.byWidgetPredicate((widget) => widget is StopLineHeader && widget.line.id == metro1.id),
      ),
    );
  }

  testWidgets("a line's vehicle opens as a page: back from one of its stops, the vehicle; back again, the line",
      (tester) async {
    final backend = standardBackend();
    backend.get('/api/v2/lines/C01371/vehicles', [moving(DateTime.now().toUtc()).toJson()]);
    await pumpApp(tester, backend);
    await openTheLine(tester);
    expect(Uri.parse(location(tester)).queryParameters, {'at': chatelet.id});

    await tapOn(tester, find.byType(LineVehicleMark));
    expect(find.byType(VehicleScreen), findsOneWidget);
    // With the stop the line was opened from
    expect(Uri.parse(location(tester)).queryParameters, {'vehicle': 'moving', 'at': chatelet.id});
    // The map above framed on it and its next stops, the vehicle drawn selected
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    final overlay = container.read(mapOverlaysProvider)[location(tester)]!;
    expect(overlay.fit, hasLength(3));
    expect(overlay.fit.last, LatLng(nation.lat, nation.lon));
    expect([for (final pin in overlay.pins) if (pin.child case final VehicleCapsule capsule when capsule.selected) capsule], hasLength(1));

    // One of its stops, then back: the vehicle again
    await tapOn(tester, find.descendant(of: find.byType(VehicleScreen), matching: find.text('Nation')).last);
    expect(find.byType(StopScreen), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(VehicleScreen), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(LineScreen), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets("Back while a vehicle is followed stops following it and stays on its page", (tester) async {
    final backend = standardBackend();
    backend.get('/api/v2/lines/C01371/vehicles', [moving(DateTime.now().toUtc()).toJson()]);
    await pumpApp(tester, backend);
    await openTheLine(tester);
    await tapOn(tester, find.byType(LineVehicleMark));
    await tapOn(tester, find.text(currentL10n.vehicleFollow));
    expect(find.byType(VehicleFollowCard), findsOneWidget);
    expect(Uri.parse(location(tester)).queryParameters, containsPair('follow', '1'));

    // The system's Back
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(VehicleScreen), findsOneWidget);
    expect(find.byType(VehicleFollowCard), findsNothing);
    expect(Uri.parse(location(tester)).queryParameters.containsKey('follow'), isFalse);

    await closeApp(tester);
  });

  testWidgets('a line opened with a vehicle followed in its address (an earlier link) follows it at once on its page',
      (tester) async {
    final backend = standardBackend();
    backend.get('/api/v2/lines/C01371/vehicles', [moving(DateTime.now().toUtc()).toJson()]);
    await pumpApp(tester, backend);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    // A link, a page reloaded
    unawaited(container.read(routerProvider).push(Routes.line(metro1.id, vehicle: 'moving', follow: true)));
    await settle(tester);
    expect(find.byType(VehicleScreen), findsOneWidget);
    expect(find.byType(VehicleFollowCard), findsOneWidget);
    // Back: the vehicle's page, then the line, which doesn't open it again
    await tester.binding.handlePopRoute();
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(LineScreen), findsOneWidget);
    expect(find.byType(VehicleScreen), findsNothing);

    await closeApp(tester);
  });

  testWidgets("a line opened from a stop: its hours at that stop, its list there, the stop bold", (tester) async {
    final backend = standardBackend();
    // A long line: Châtelet far down its list
    final stops = [
      for (var i = 0; i < 14; i++) StopRef(id: 'IDFM:7100$i', name: 'Station $i', lat: 48.85, lon: 2.30 + i * 0.002),
      for (final stop in [chatelet, gareDeLyon, nation]) StopRef(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon),
    ];
    backend.get('/api/v2/lines/C01371', LineDetail(line: metro1, directions: [
      LineDirection(directionId: 0, branches: [LineBranch(headsign: 'Nation', tripCount: 120, stops: stops)]),
      LineDirection(directionId: 1, branches: [LineBranch(headsign: 'Station 0', tripCount: 120, stops: stops.reversed.toList())]),
    ]).toJson());
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    // Its header on the stop's page (a departure opens its vehicle, its chip filters)
    await tapOn(
      tester,
      find.descendant(
        of: find.byType(DraggableScrollableSheet),
        matching: find.byWidgetPredicate((widget) => widget is StopLineHeader && widget.line.id == metro1.id),
      ),
    );
    expect(find.byType(LineScreen), findsOneWidget);

    // The list scrolled there: Châtelet's row on screen, bold, the first stations out of it
    final here = find.byWidgetPredicate((widget) => widget is LineStopTile && widget.origin != null);
    expect(tester.widget<LineStopTile>(here).stop.id, chatelet.id);
    expect(tester.getRect(here).bottom, lessThan(tester.view.physicalSize.height / tester.view.devicePixelRatio));
    expect(tester.getRect(here).top, greaterThan(tester.getRect(find.byType(DraggableScrollableSheet)).top));
    expect(find.text('Station 0').hitTestable(), findsNothing);
    expect(tester.widget<Text>(find.descendant(of: here, matching: find.text('Châtelet'))).style?.fontWeight, FontWeight.w600);

    // Back up the list: today's hours at Châtelet (its own timetable), not at the line's busiest stop
    tester.state<ScrollableState>(find.ancestor(of: here, matching: find.byType(Scrollable)).first).position.jumpTo(0);
    await settle(tester);
    expect(find.text('${currentL10n.serviceHoursTitle} ${currentL10n.serviceCountedAt('Châtelet')}'), findsOneWidget);
    expect(backend.requestsTo('/api/v2/stops/IDFM:70001/service-hours'), isNotEmpty);

    await closeApp(tester);
  });

  testWidgets("a line opened from a stop's badge: the direction leaving it when only one does", (tester) async {
    await pumpApp(tester, standardBackend());
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(
      tester,
      find.descendant(
        of: find.byType(DraggableScrollableSheet),
        matching: find.byWidgetPredicate((widget) => widget is StopLineHeader && widget.line.id == metro1.id),
      ),
    );
    // Châtelet is the end of the way back: towards Nation
    expect(tester.widget<SegmentedButton<int>>(find.byType(SegmentedButton<int>)).selected, {0});

    await closeApp(tester);
  });

  testWidgets("a line's direction chosen opens its timetable on it; both ways, on the first one", (tester) async {
    final backend = standardBackend()
      ..get('/api/v2/stops/IDFM:70002',
          StopAreaDetail(id: gareDeLyon.id, name: gareDeLyon.name, lat: gareDeLyon.lat, lon: gareDeLyon.lon, lines: [metro1]).toJson())
      ..on('GET', '/api/v2/stops/IDFM:70002/timetable', (request) => FakeResponse(Timetable(
            stop: gareDeLyon,
            line: metro1,
            date: todayAt(0),
            directions: [
              // Named after its main destinations
              for (final name in ['Nation', 'La Défense / Châtelet'])
                TimetableDirection(name: name, departures: [TimetableEntry(time: todayAt(12), destination: name)]),
            ],
          ).toJson()));
    await pumpApp(tester, backend);
    Future<String> openedOn(String line) async {
      final router = GoRouter.of(tester.element(find.byType(Scaffold).last));
      unawaited(router.push(line));
      await settle(tester);
      // The list opens on the stop, its head maybe scrolled away
      final timetable = find.widgetWithText(RoundAction, currentL10n.timetableShort);
      await tester.dragUntilVisible(timetable, find.byType(LineScreen), const Offset(0, 200));
      tester.widget<RoundAction>(timetable).onPressed!();
      await settle(tester);
      return (tester.widgetList<ChoiceChip>(find.byType(ChoiceChip)).singleWhere((chip) => chip.selected).label as Text).data!;
    }

    expect(await openedOn(Routes.line(metro1.id, at: gareDeLyon.id, direction: 1)), currentL10n.towards('La Défense / Châtelet'));
    // Another day, in the same direction, still in the address
    await tapOn(tester, find.text(currentL10n.timeTomorrowCapital));
    expect(tester.widgetList<ChoiceChip>(find.byType(ChoiceChip)).map((chip) => chip.selected), [false, true]);
    expect(Uri.parse(location(tester)).queryParameters['to'], 'Châtelet');

    expect(await openedOn(Routes.line(metro1.id, at: gareDeLyon.id)), currentL10n.towards('Nation'));
    expect(Uri.parse(location(tester)).queryParameters, {'line': metro1.id});

    await closeApp(tester);
  });

  test("a stop's direction found by the destinations of the line's", () {
    ServiceDirection named(String name) =>
        ServiceDirection(name: name, first: DateTime.utc(2026, 12, 7, 5), last: DateTime.utc(2026, 12, 7, 23));
    final hours = LineServiceHours(line: metro1, date: DateTime.utc(2026, 12, 7), directions: [
      named('La Défense'),
      named('Château de Vincennes / Nation'),
    ]);
    expect(stopDirectionTowards(hours, ['Nation', 'Château de Vincennes'])?.name, 'Château de Vincennes / Nation');
    expect(stopDirectionTowards(hours, ['La Défense'])?.name, 'La Défense');
    expect(stopDirectionTowards(hours, ['Pont de Sèvres']), isNull);

    final branch = LineBranch(headsign: 'Nation', tripCount: 1, stops: [
      for (final stop in [chatelet, gareDeLyon, nation]) StopRef(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon),
    ]);
    expect(leaves(branch, chatelet.id), isTrue);
    expect(leaves(branch, nation.id), isFalse);
    expect(leaves(branch, 'IDFM:99999'), isFalse);
  });

  test("a departure's destination finds its branch by its terminus or its last stop, word for word", () {
    final branch = LineBranch(headsign: 'La Défense', tripCount: 1, stops: [
      StopRef(id: chatelet.id, name: 'Place Mermoz', lat: 48.9, lon: 2.28),
      StopRef(id: nation.id, name: 'La Défense (voie Perronet Nord)', lat: 48.89, lon: 2.24),
    ]);
    expect(branchGoesTo(branch, 'La Défense (voie Perronet Nord)'), isTrue);
    expect(branchGoesTo(branch, 'La Défense'), isTrue);
    expect(branchGoesTo(branch, 'LA DEFENSE - GRANDE ARCHE'), isTrue);
    expect(branchGoesTo(branch, 'Place Mermoz'), isFalse);
    expect(branchGoesTo(branch, 'La Défenseur'), isFalse);
  });
}
