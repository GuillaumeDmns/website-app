import 'package:material_ui/material_ui.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/features/stops/stop_screen.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/app/panel_scope.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/features/lines/line_screen.dart';
import 'package:website_app/features/lines/line_vehicles.dart';
import 'package:website_app/features/lines/widgets/line_stop_tile.dart';
import 'package:website_app/features/lines/widgets/vehicle_follow_card.dart';
import 'package:website_app/features/vehicle/vehicle_screen.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// The vehicles of a line on its page: capsules turned the way they go, gliding along, selected and followed
void main() {
  testWidgets('vehicles glide along the line, pointing the way they go', (tester) async {
    final backend = standardBackend();
    final now = DateTime.now().toUtc();
    final vehicles = [
      // Halfway from Châtelet to Gare de Lyon, two minutes late
      Vehicle(
        id: 'moving',
        destination: 'Nation',
        direction: 0,
        branch: 0,
        fromStopId: chatelet.id,
        toStopId: gareDeLyon.id,
        toStopName: 'Gare de Lyon',
        progress: 0.5,
        expectedAt: now.add(const Duration(seconds: 60)),
        delaySeconds: 120,
        trainLength: TrainLength.short,
        leftAt: now.subtract(const Duration(seconds: 50)),
      ).toJson(),
      // Missing from the latest real time
      Vehicle(
        id: 'stale',
        destination: 'Nation',
        direction: 0,
        branch: 0,
        fromStopId: gareDeLyon.id,
        toStopId: nation.id,
        toStopName: 'Nation',
        progress: 0.3,
        expectedAt: now.add(const Duration(seconds: 90)),
        stale: true,
      ).toJson(),
      // The other way, from Nation to Gare de Lyon
      Vehicle(
        id: 'back',
        destination: 'Châtelet',
        direction: 1,
        branch: 0,
        fromStopId: nation.id,
        toStopId: gareDeLyon.id,
        toStopName: 'Gare de Lyon',
        progress: 0.4,
        expectedAt: now.add(const Duration(seconds: 80)),
      ).toJson(),
    ];
    backend.get('/api/v2/lines/C01371/vehicles', vehicles);
    await pumpApp(tester, backend);

    await tapOn(tester, find.text('Châtelet'));
    // Its badge in the stop's page (the stop's marker on the map has one too)
    await tapOn(
      tester,
      find.descendant(
        of: find.byType(DraggableScrollableSheet),
        matching: find.byWidgetPredicate((widget) => widget is StopLineHeader && widget.line.id == metro1.id),
      ),
    );

    // From Châtelet, the end of its way back: opened towards Nation, both ways a tap away
    expect(tester.widget<SegmentedButton<int>>(find.byType(SegmentedButton<int>)).selected, {0});
    tester.state<ScrollableState>(find.ancestor(of: find.byType(LineStopTile).first, matching: find.byType(Scrollable)).first)
        .position.jumpTo(0);
    await settle(tester);
    await tapOn(tester, find.text(currentL10n.lineBothDirections));

    // On the map, a capsule turned the way it goes (the map turns it), nothing of its delay on it
    final map = find.byType(fm.FlutterMap);
    final onMap = find.descendant(of: map, matching: find.byType(VehicleCapsule));
    // Both ways by default: the whole line and every vehicle
    expect(onMap, findsNWidgets(3));
    expect(tester.widgetList<VehicleCapsule>(onMap).where((capsule) => capsule.selected || capsule.atStop), isEmpty);
    // Châtelet → Gare de Lyon goes south-east
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    List<MapPin> pins() => container.read(mapOverlaysProvider)[container.read(routerLocationProvider)]!.pins;
    expect(pins().firstWhere((pin) => pin.rotation != null).rotation, inInclusiveRange(90, 180));

    // On the stop list, on the rail between the stops (no row of their own), how many there are above them; the
    // other direction's pointing up the list
    expect(find.textContaining('3 trains'), findsOneWidget);
    expect(find.byType(LineVehicleMark), findsNWidgets(3));
    Finder mark(String id) => find.byWidgetPredicate((widget) => widget is LineVehicleMark && widget.vehicles.any((vehicle) => vehicle.id == id));
    LineVehicleMark markOf(String id) => tester.widget<LineVehicleMark>(mark(id));
    expect([for (final id in ['moving', 'stale', 'back']) markOf(id).reverse], [false, false, true]);
    expect([for (final id in ['moving', 'stale', 'back']) markOf(id).vehicles.length], [1, 1, 1]);
    // Châtelet → Gare de Lyon, between their dots
    double dotY(String name) => tester.getCenter(find.widgetWithText(LineStopTile, name)).dy;
    expect(tester.getCenter(mark('moving')).dy, inExclusiveRange(dotY('Châtelet'), dotY('Gare de Lyon')));
    // Both ways between Gare de Lyon and Nation: back to back, each against the stop it goes to
    final back = tester.getRect(mark('back'));
    final stale = tester.getRect(mark('stale'));
    expect(back.center.dy, lessThan(stale.center.dy));
    expect(back.center.dy - dotY('Gare de Lyon'), lessThan(dotY('Nation') - back.center.dy));
    expect(dotY('Nation') - stale.center.dy, lessThan(stale.center.dy - dotY('Gare de Lyon')));
    expect(back.overlaps(stale), isFalse);
    // Its page, opened from the list: its delay; Back to the line
    await tapOn(tester, mark('moving'));
    final page = find.byType(VehicleScreen);
    expect(page, findsOneWidget);
    expect(find.descendant(of: page, matching: find.textContaining(currentL10n.goMinutesLate(2))), findsOneWidget);
    // A short train, when it left Châtelet: on a line of their own, under the line and its delay
    final details = 'Train court · ${currentL10n.vehicleLeftAt(formatClock(now.subtract(const Duration(seconds: 50))))}';
    expect(find.descendant(of: page, matching: find.text(details)), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(LineScreen), findsOneWidget);

    // With a keyboard too: reached with Tab, opened with Enter
    bool reached() =>
        FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<LineVehicleMark>()?.vehicles.first.id == 'moving';
    for (var tabs = 0; tabs < 40 && !reached(); tabs++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(reached(), isTrue);
    // The next fetch gives the vehicles in another order: still on the same one
    backend.get('/api/v2/lines/C01371/vehicles', vehicles.reversed.toList());
    container.invalidate(lineVehiclesProvider);
    await settle(tester);
    expect(reached(), isTrue);
    // What Enter asks in a browser, unlike on the other platforms
    expect(Actions.maybeFind<ButtonActivateIntent>(FocusManager.instance.primaryFocus!.context!), isNotNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(page, findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    backend.get('/api/v2/lines/C01371/vehicles', vehicles);
    container.invalidate(lineVehiclesProvider);
    await settle(tester);

    // Both ways, a metro's directions run side by side: one path, the other direction's only where it serves other
    // stops (a bus's two ways are both drawn, often by other streets); one direction, its own
    Iterable<fm.Polyline> linePaths() => tester
        .widgetList<fm.PolylineLayer>(find.byType(fm.PolylineLayer))
        .expand((layer) => layer.polylines)
        .where((polyline) => polyline.strokeWidth == 6);
    expect(linePaths(), hasLength(1));

    // One direction: its vehicles listed, the other one's faded on the map
    await tapOn(tester, find.text(currentL10n.towards('Nation')));
    expect(linePaths(), hasLength(1));
    expect(find.textContaining('2 trains vers Nation'), findsOneWidget);
    expect(find.byType(LineVehicleMark), findsNWidgets(2));
    expect(tester.widgetList<VehicleCapsule>(onMap).where((capsule) => capsule.faded), hasLength(1));
    await tapOn(tester, find.text(currentL10n.lineBothDirections));
    expect(find.byType(LineVehicleMark), findsNWidgets(3));

    // No trail behind them: the line's branches only
    final paths = tester.widgetList<fm.PolylineLayer>(find.byType(fm.PolylineLayer)).expand((layer) => layer.polylines);
    expect(paths.where((polyline) => polyline.strokeWidth > 6), isEmpty);

    // It moves on between two fetches, every second
    final before = tester.getCenter(onMap.first);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1500)));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.getCenter(onMap.first), isNot(before));

    // Its page open from the map: it is selected there, its next stop over it
    await tapOn(tester, onMap.first);
    bool selected() => tester.widgetList<VehicleCapsule>(onMap).any((capsule) => capsule.selected);
    expect(find.byType(VehicleScreen), findsOneWidget);
    expect(selected(), isTrue);
    expect(find.descendant(of: map, matching: find.byType(VehicleCallout)), findsOneWidget);
    expect(tester.widget<VehicleCallout>(find.byType(VehicleCallout)).stop, 'Gare de Lyon');

    // Followed on the map from its page: the page is its card alone, the sheet lowered to it, the map above; still
    // selected, until stopped
    double sheetTop() =>
        tester.getTopLeft(find.byWidgetPredicate((widget) => widget is PanelSheetScope)).dy;
    final sheetBefore = sheetTop();
    await tapOn(tester, find.text(currentL10n.vehicleFollow));
    expect(find.byType(VehicleFollowCard), findsOneWidget);
    expect(selected(), isTrue);
    expect(find.text(currentL10n.vehicleNextStop), findsOneWidget);
    expect(find.descendant(of: find.byType(VehicleFollowCard), matching: find.text('Gare de Lyon')), findsOneWidget);
    expect(find.descendant(of: find.byType(VehicleFollowCard), matching: find.text(currentL10n.goMinutesLate(2))), findsOneWidget);
    expect(sheetTop(), greaterThan(sheetBefore + 100));
    // Its ride drawn over the line faded: the part ahead in the line's color, wider, the part run faded
    List<fm.Polyline> drawn() =>
        tester.widgetList<fm.PolylineLayer>(find.byType(fm.PolylineLayer)).expand((layer) => layer.polylines).toList();
    final ahead = drawn().where((polyline) => polyline.strokeWidth == 7).toList();
    expect(ahead, hasLength(1));
    expect(ahead.single.color.a, 1);
    final ran = drawn().where((polyline) => polyline.strokeWidth == 6).toList();
    expect(ran, hasLength(1));
    expect(ran.single.color.a, lessThan(1));
    // They meet where the vehicle is
    expect(ran.single.points.last, ahead.single.points.first);
    // Its stops ahead shown fully, those it served faded (the stops off the screen once the camera is on the
    // vehicle: read from the page's overlay)
    Iterable<double> stopOpacities() => tester
        .widget<MapOverlayScope>(find.byType(MapOverlayScope).last)
        .overlay
        .pins
        .where((pin) => pin.child == null)
        .map((pin) => pin.opacity);
    expect(stopOpacities(), contains(1.0));
    expect(stopOpacities().where((opacity) => opacity < 1), isNotEmpty);
    // Stopped: its page again, the sheet back where it was
    await tapOn(tester, find.text(currentL10n.vehicleFollowStop));
    expect(find.byType(VehicleFollowCard), findsNothing);
    expect(find.byType(VehicleScreen), findsOneWidget);
    expect(sheetTop(), moreOrLessEquals(sheetBefore, epsilon: 2));

    await closeApp(tester);
  });

  testWidgets('a line with branches: every branch listed on its own lane, its trains not stopping everywhere', (tester) async {
    StopRef at(String id, double km) => StopRef(id: id, name: 'Gare $id', lat: 48.8, lon: 2.0 + km * 0.013662);
    StopRef off(String id, double km) => StopRef(id: id, name: 'Gare $id', lat: 48.8 + km * 0.009, lon: 2.0 + 2 * 0.013662);
    const line = LineSummary(id: 'C09999', name: 'Z', mode: TransportMode.transilien, color: '00A88F', textColor: 'FFFFFF');
    final backend = standardBackend();
    backend.get('/api/v2/lines/C09999', LineDetail(line: line, directions: [
      LineDirection(directionId: 0, branches: [
        LineBranch(headsign: 'Gare D', tripCount: 100, stops: [at('A', 0), at('B', 1), at('C', 2), at('D', 10)]),
        LineBranch(headsign: 'Gare D', tripCount: 60, stops: [at('A', 0), at('D', 10)]),
        // A branch joining at C, from F through E
        LineBranch(headsign: 'Gare D', tripCount: 40, stops: [off('F', 6), off('E', 3), at('C', 2), at('D', 10)]),
        // Another way from A to C, by W
        LineBranch(headsign: 'Gare D', tripCount: 20, stops: [at('A', 0), off('W', 1), at('C', 2), at('D', 10)]),
      ]),
    ]).toJson());
    final now = DateTime.now().toUtc();
    backend.get('/api/v2/lines/C09999/vehicles', [
      Vehicle(id: 'direct', name: 'ZOPA', destination: 'Gare D', direction: 0, branch: 1, fromStopId: 'A', toStopId: 'D',
          toStopName: 'Gare D', progress: 0.5, expectedAt: now.add(const Duration(minutes: 4))).toJson(),
      Vehicle(id: 'joining', destination: 'Gare D', direction: 0, branch: 2, fromStopId: 'E', toStopId: 'C',
          toStopName: 'Gare C', progress: 0.5, expectedAt: now.add(const Duration(minutes: 1))).toJson(),
    ]);
    backend.get('/api/v2/lines/C09999/disruptions', []);
    await pumpApp(tester, backend);
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerProvider).push(Routes.line('C09999'));
    await settle(tester);

    Finder mark(String id) => find.byWidgetPredicate((widget) => widget is LineVehicleMark && widget.vehicles.any((vehicle) => vehicle.id == id));
    double rowY(Finder row) => tester.getCenter(row).dy;
    // The direct train on the rail among the stops it runs past: halfway from A to D, past C (2 km of 10)
    expect(mark('direct'), findsOneWidget);
    expect(rowY(mark('direct')), greaterThan(rowY(find.widgetWithText(LineStopTile, 'Gare C'))));
    // Every branch listed, nothing folded: the train joining at C between E and C, on E's lane
    LineStopTile stopTile(String name) =>
        tester.widget<LineStopTile>(find.byWidgetPredicate((widget) => widget is LineStopTile && widget.stop.name == name));
    expect(find.text('Gare E'), findsOneWidget);
    expect(find.text('Gare W'), findsOneWidget);
    expect(mark('joining'), findsOneWidget);
    expect(rowY(mark('joining')), greaterThan(rowY(find.widgetWithText(LineStopTile, 'Gare E'))));
    expect(rowY(mark('joining')), lessThan(rowY(find.widgetWithText(LineStopTile, 'Gare C'))));
    expect(tester.getCenter(mark('joining')).dx, moreOrLessEquals(tester.getTopLeft(find.byType(LineStopTile).first).dx + laneX(2), epsilon: 1));
    // The other way from A to C, by W, on its own lane; both bend into C
    expect(stopTile('Gare W').rail.lane, 1);
    expect(stopTile('Gare A').rail.toBottom, {0, 1});
    expect(stopTile('Gare C').rail.fromTop, {0, 1, 2});
    expect(stopTile('Gare A').terminus, isTrue);

    await closeApp(tester);
  });

  testWidgets('several vehicles the same way between two stops: one mark, how many on it, a choice when tapped', (tester) async {
    final backend = standardBackend();
    final now = DateTime.now().toUtc();
    Vehicle between(String id, double progress, int seconds) => Vehicle(
          id: id,
          destination: 'Nation',
          direction: 0,
          branch: 0,
          fromStopId: chatelet.id,
          toStopId: gareDeLyon.id,
          toStopName: 'Gare de Lyon',
          progress: progress,
          expectedAt: now.add(Duration(seconds: seconds)),
        );
    backend.get('/api/v2/lines/C01371/vehicles', [between('first', 0.8, 30).toJson(), between('second', 0.2, 150).toJson()]);
    await pumpApp(tester, backend);
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerProvider).push(Routes.line(metro1.id));
    await settle(tester);

    final marks = tester.widgetList<LineVehicleMark>(find.byType(LineVehicleMark)).toList();
    expect(marks, hasLength(1));
    expect(marks.single.vehicles.map((vehicle) => vehicle.id), unorderedEquals(['first', 'second']));
    expect(find.descendant(of: find.byType(LineVehicleMark), matching: find.text('2')), findsOneWidget);

    // A tap: which one, told apart by when each gets to its next stop (its clock time too), then its page
    await tapOn(tester, find.byType(LineVehicleMark));
    expect(find.text(currentL10n.towards('Nation')), findsNWidgets(3));
    expect(find.textContaining(formatClock(now.add(const Duration(seconds: 150)))), findsOneWidget);
    await tapOn(tester, find.textContaining('Gare de Lyon · 3\u00a0min'));
    expect(find.text(currentL10n.vehicleFollow), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('a run ending short of the terminus is said apart, with why', (tester) async {
    final backend = standardBackend();
    final now = DateTime.now().toUtc();
    backend.get('/api/v2/lines/C01371/vehicles', [
      for (final (id, destination) in [('to-nation', 'Nation'), ('short', 'Gare de Lyon')])
        Vehicle(
          id: id,
          destination: destination,
          direction: 0,
          branch: 0,
          fromStopId: chatelet.id,
          toStopId: gareDeLyon.id,
          toStopName: 'Gare de Lyon',
          progress: 0.5,
          expectedAt: now.add(const Duration(seconds: 60)),
        ).toJson(),
    ]);
    backend.get('/api/v2/lines/C01371/disruptions', [
      const Disruption(
        id: 'works',
        severity: DisruptionSeverity.disrupted,
        category: DisruptionCategory.works,
        title: 'Métro 1 : travaux',
        message: 'Un train sur deux a pour terminus Gare de Lyon.',
        active: true,
        lineIds: ['C01371'],
      ).toJson(),
    ]);
    await pumpApp(tester, backend);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    container.read(routerProvider).push(Routes.line(metro1.id, direction: 0));
    await settle(tester);

    expect(find.textContaining(currentL10n.liveTrains(1, 'Nation')), findsOneWidget);
    expect(
      find.textContaining('${currentL10n.towardsVehicles(currentL10n.liveTrainsCount(1), 'Gare de Lyon')} · '
          '${currentL10n.partialTerminus} (${currentL10n.partialTerminusWorks})'),
      findsOneWidget,
    );

    await closeApp(tester);
  });

  testWidgets('the server gone, the line says why its vehicles are no longer there', (tester) async {
    final backend = standardBackend();
    backend.get('/api/v2/lines/C01371/vehicles', [
      Vehicle(
        id: 'moving',
        destination: 'Nation',
        direction: 0,
        branch: 0,
        fromStopId: chatelet.id,
        toStopId: gareDeLyon.id,
        toStopName: 'Gare de Lyon',
        progress: 0.5,
        expectedAt: DateTime.now().toUtc().add(const Duration(minutes: 5)),
      ).toJson(),
    ]);
    await pumpApp(tester, backend);
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerProvider).push(Routes.line(metro1.id, direction: 0));
    await settle(tester);
    expect(find.byType(LineVehicleMark), findsOneWidget);
    expect(find.text(currentL10n.liveUnavailable, skipOffstage: false), findsNothing);

    backend.down = true;
    await settle(tester, const Duration(seconds: 40));
    expect(find.byType(LineVehicleMark), findsNothing);
    expect(find.text(currentL10n.liveUnavailable, skipOffstage: false), findsOneWidget);
    // And at the top of the page
    expect(find.textContaining(currentL10n.offlineSince('').split('{').first.trim()), findsOneWidget);

    backend.down = false;
    await settle(tester, const Duration(seconds: 40));
    expect(find.byType(LineVehicleMark), findsOneWidget);
    expect(find.text(currentL10n.liveUnavailable, skipOffstage: false), findsNothing);

    await closeApp(tester);
  });
}
