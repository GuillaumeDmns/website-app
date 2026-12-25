import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/app/theme.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/lines/line_vehicles.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/features/vehicle/vehicle_ride.dart';
import 'package:website_app/features/vehicle/vehicle_screen.dart';
import 'package:website_app/l10n/l10n.dart';

void main() {
  setUp(() => useLocale(const Locale('fr')));

  final now = DateTime.utc(2026, 12, 7, 17, 53);
  DateTime at(int minutes) => now.add(Duration(minutes: minutes));
  VehicleCall call(String id, int minutes, {int? delay, bool estimated = false}) =>
      VehicleCall(stopId: id, stopName: 'Stop $id', expectedAt: at(minutes), delaySeconds: delay, estimated: estimated);
  PastCall past(String id, int minutes, {bool measured = true}) =>
      PastCall(stopId: id, stopName: 'Stop $id', departure: at(minutes), aimedDeparture: at(minutes), measured: measured);
  Vehicle vehicle({String? from = 'b', String to = 'c', double progress = 0.4, List<VehicleCall>? calls}) => Vehicle(
        id: 'v',
        direction: 0,
        branch: 0,
        fromStopId: from,
        toStopId: to,
        toStopName: 'Stop $to',
        progress: progress,
        expectedAt: at(2),
        calls: calls ?? [call('c', 2), call('d', 5)],
      );

  group('rideBranch', () {
    LineBranch branch(List<String> ids) =>
        LineBranch(headsign: ids.last, tripCount: 1, stops: [for (final id in ids) StopRef(id: id, name: 'Stop $id', lat: 48.8, lon: 2.3)]);
    // Two branches meeting at b; the other way
    final fromX = branch(['x', 'b', 'c', 'd']);
    final fromA = branch(['a', 'b', 'c', 'd']);
    final back = branch(['d', 'c', 'b', 'a']);
    final detail = LineDetail(
      line: const LineSummary(id: 'L', name: 'A', mode: TransportMode.rer),
      directions: [
        LineDirection(directionId: 0, branches: [fromX, fromA]),
        LineDirection(directionId: 1, branches: [back]),
      ],
    );
    VehicleRun run(List<String> served) => VehicleRun(id: 'r', past: [for (final id in served) past(id, -5)], next: [call('c', 2), call('d', 5)]);

    test('past the junction, the branch it comes from rather than the one it was placed on', () {
      expect(rideBranch(detail, vehicle(), run(['a', 'b'])), fromA);
      expect(rideBranch(detail, vehicle(), run(['x', 'b'])), fromX);
    });

    test("the stops it served unknown: the backend's", () {
      expect(rideBranch(detail, vehicle(), null), fromX);
      expect(rideBranch(detail, vehicle(), run([])), fromX);
    });

    test('never the other direction, nor a branch without its next stop', () {
      expect(rideBranch(detail, vehicle(to: 'x', calls: [call('x', 2)]), run(['a', 'b'])), fromX);
    });

    test('not placed: the branch serving most of its stops; none, no branch', () {
      expect(rideBranch(detail, null, run(['a', 'b'])), fromA);
      expect(rideBranch(detail, null, null), isNull);
    });
  });

  group('rideOnBranch', () {
    final branch = [for (final id in ['a', 'b', 'c', 'd', 'e']) StopRef(id: id, name: 'Stop $id', lat: 48.8, lon: 2.3)];
    RideData rideBy(List<String> ids) => RideData(stops: [for (final id in ids) RideStop(stopId: id, name: 'Stop $id')]);

    test('a short turn: from its first stop to its terminus', () {
      expect(rideOnBranch(branch, rideBy(['b', 'c', 'd']), fromStart: true, destination: 'Stop d'), (first: 1, last: 3));
    });

    test("not known from its start: from the branch's", () {
      expect(rideOnBranch(branch, rideBy(['c', 'd']), fromStart: false, destination: 'Stop d'), (first: 0, last: 3));
    });

    test('the real time stops before the terminus: on to the stop it goes to', () {
      expect(rideOnBranch(branch, rideBy(['a', 'b']), fromStart: true, destination: 'Stop d'), (first: 0, last: 3));
    });

    test("a destination that is no stop's name, or none: to the branch's end", () {
      expect(rideOnBranch(branch, rideBy(['b', 'c']), fromStart: true, destination: 'Elsewhere'), (first: 1, last: 4));
      expect(rideOnBranch(branch, rideBy(['b', 'c']), fromStart: true), (first: 1, last: 4));
    });

    test('coming from another branch: from where it joins this one', () {
      expect(rideOnBranch(branch, rideBy(['x', 'y', 'c', 'd']), fromStart: true, destination: 'Stop d'), (first: 2, last: 3));
    });

    test('no stop of its ride known there: the whole branch', () {
      expect(rideOnBranch(branch, rideBy([]), fromStart: true, destination: 'Stop d'), (first: 0, last: 4));
    });
  });

  group('rideOf', () {
    test('the stops served, then the next ones, the vehicle between the stop left and the next', () {
      final ride = rideOf(
        run: VehicleRun(id: 'r', past: [past('a', -6), past('b', -2)], next: [call('c', 2), call('d', 5)]),
        vehicle: vehicle(),
        progress: 0.4,
        mode: TransportMode.transilien,
        now: now,
      );

      expect([for (final stop in ride.stops) stop.stopId], ['a', 'b', 'c', 'd']);
      expect([for (final stop in ride.stops) stop.served], [true, true, false, false]);
      expect(ride.at, closeTo(1.4, 0.001));
      expect(ride.standing, isFalse);
      expect(ride.firstAhead, 2);
    });

    test('standing at its next stop: on that stop', () {
      final ride = rideOf(run: null, vehicle: vehicle(progress: 1), progress: 1, mode: TransportMode.metro, now: now);

      expect(ride.at, 0);
      expect(ride.standing, isTrue);
    });

    test("the run's next stops the vehicle has passed since are served", () {
      // The run fetched when it went to c; it goes to d now
      final ride = rideOf(
        run: VehicleRun(id: 'r', past: [past('b', -4)], next: [call('c', -1), call('d', 2), call('e', 5)]),
        vehicle: vehicle(from: 'c', to: 'd', calls: [call('d', 2), call('e', 5)]),
        progress: 0.5,
        mode: TransportMode.rer,
        now: now,
      );

      expect([for (final stop in ride.stops) stop.stopId], ['b', 'c', 'd', 'e']);
      expect([for (final stop in ride.stops) stop.served], [true, true, false, false]);
      expect(ride.stops[1].measured, isFalse);
      expect(ride.at, closeTo(1.5, 0.001));
    });

    test('a stop the run says served where the vehicle still stands is ahead', () {
      final ride = rideOf(
        run: VehicleRun(id: 'r', past: [past('b', -4), past('c', 0, measured: false)]),
        vehicle: vehicle(from: 'b', to: 'c', progress: 1, calls: [call('c', 0), call('d', 3)]),
        progress: 1,
        mode: TransportMode.rer,
        now: now,
      );

      expect([for (final stop in ride.stops) stop.stopId], ['b', 'c', 'd']);
      expect(ride.at, 1);
    });

    test('not placed: the stops left as their times say, no vehicle', () {
      final ride = rideOf(
        run: VehicleRun(id: 'r', next: [call('a', -3), call('b', 4, delay: 120), call('c', 9, estimated: true)]),
        mode: TransportMode.bus,
        now: now,
      );

      expect([for (final stop in ride.stops) stop.served], [true, false, false]);
      expect(ride.at, isNull);
      expect(ride.stops[1].planned, at(2));
      expect(ride.stops[2].estimated, isTrue);
    });
  });

  group('VehicleRide', () {
    final line = LineSummary(id: 'C01740', name: 'L', mode: TransportMode.transilien, color: '7584BC');
    Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          locale: const Locale('fr'),
          localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ListView(children: [child])),
        ));
    RideData ride({double? position = 1.4}) => RideData(
          stops: [
            RideStop(stopId: 'a', name: 'Puteaux', time: at(-6), served: true, measured: true),
            RideStop(stopId: 'b', name: 'La Défense', time: at(-2), served: true, measured: true),
            RideStop(stopId: 'c', name: 'Bécon les Bruyères', time: at(2), platform: 'C'),
            RideStop(stopId: 'd', name: 'Gare Saint-Lazare', time: at(10)),
            RideStop(stopId: 'e', name: 'Terminus', time: at(14)),
          ],
          at: position,
        );

    testWidgets('every stop on the rail, the served ones faded, the vehicle on its own row between two, the origin bold',
        (tester) async {
      String? tapped;
      await pump(
        tester,
        VehicleRide(
          ride: ride(),
          color: Colors.indigo,
          mode: TransportMode.transilien,
          now: now,
          origin: 'c',
          marker: vehicleOnRail(line),
          markerLabel: 'En route · Bécon les Bruyères dans 2 min',
          onStopTap: (id) => tapped = id,
        ),
      );

      double y(String text) => tester.getCenter(find.text(text)).dy;
      expect(y('La Défense'), lessThan(y('En route · Bécon les Bruyères dans 2 min')));
      expect(y('En route · Bécon les Bruyères dans 2 min'), lessThan(y('Bécon les Bruyères')));
      expect(tester.getCenter(find.byType(VehicleCapsule)).dy, closeTo(y('En route · Bécon les Bruyères dans 2 min'), 1));
      expect(tester.widget<Text>(find.text('Bécon les Bruyères')).style?.fontWeight, FontWeight.w600);
      expect(find.text(currentL10n.rideYourStation), findsOneWidget);
      expect(tester.widget<Text>(find.text('Puteaux')).style?.color, AppColors.light.muted);
      expect(tester.widget<Text>(find.text('Gare Saint-Lazare')).style?.color, isNull);
      expect(find.text(currentL10n.platform('C')), findsOneWidget);

      await tester.tap(find.text('Gare Saint-Lazare'));
      expect(tapped, 'd');
    });

    testWidgets('standing at a stop: the vehicle over its dot, said there', (tester) async {
      await pump(
        tester,
        VehicleRide(ride: ride(position: 2), color: Colors.indigo, mode: TransportMode.transilien, now: now, marker: vehicleOnRail(line)),
      );

      expect(tester.getCenter(find.byType(VehicleCapsule)).dy, closeTo(tester.getCenter(find.text('Bécon les Bruyères')).dy, 12));
      expect(find.text(currentL10n.vehicleAtPlatform), findsOneWidget);
    });

    testWidgets('a window: the stop left, the next ones, how many more', (tester) async {
      await pump(
        tester,
        VehicleRide(ride: ride(), color: Colors.indigo, mode: TransportMode.transilien, now: now, marker: vehicleOnRail(line), window: 3),
      );

      expect(find.text('Puteaux'), findsNothing);
      expect(find.text('La Défense'), findsOneWidget);
      expect(find.text('Bécon les Bruyères'), findsOneWidget);
      expect(find.text('Gare Saint-Lazare'), findsOneWidget);
      expect(find.text('Terminus'), findsNothing);
      expect(find.text(currentL10n.rideMoreStops(1, 'Terminus')), findsOneWidget);
    });

    testWidgets('opened on the vehicle when many stops were served before it', (tester) async {
      final long = RideData(
        stops: [
          for (var i = 0; i < 30; i++)
            RideStop(stopId: '$i', name: 'Stop $i', time: at(i - 25), served: i < 25, measured: i < 25),
        ],
        at: 24.5,
      );
      await pump(
        tester,
        VehicleRide(
          ride: long,
          color: Colors.indigo,
          mode: TransportMode.metro,
          now: now,
          marker: vehicleOnRail(line),
          markerLabel: 'here',
          openAtPosition: true,
        ),
      );
      await tester.pump();

      final screen = tester.getSize(find.byType(Scaffold)).height;
      expect(tester.getCenter(find.text('here')).dy, inExclusiveRange(0, screen));
      expect(find.text('Stop 0').hitTestable(), findsNothing);
    });
  });

  group('header', () {
    test('its mission and where it goes, else where it goes', () {
      const line = LineSummary(id: 'C01740', name: 'L', mode: TransportMode.transilien, color: '7584BC');
      expect(vehicleTitle('PEBU', 'Paris Saint-Lazare', line: line), 'PEBU · Paris Saint-Lazare');
      expect(vehicleTitle(null, 'Nation', line: line), currentL10n.towards('Nation'));
      // A train's number is no mission
      expect(vehicleTitle('135334', 'Gare Saint-Lazare', line: line), currentL10n.towards('Gare Saint-Lazare'));
      expect(missionOf(['135334', 'POPI']), 'POPI');
      // Where it goes not known: never `Vers ?`
      expect(vehicleTitle('PEBU', null, line: line), 'PEBU');
      expect(vehicleTitle('135334', null, line: line), line.label);
      expect(vehicleTitle(null, '', line: line), line.label);
    });

    test('where and when it left its last stop, as measured only', () {
      final ride = RideData(stops: [
        RideStop(stopId: 'a', name: 'La Défense', time: at(-2), served: true, measured: true),
        RideStop(stopId: 'b', name: 'Bécon', time: at(3)),
      ], at: 0.5);
      expect(vehicleLeft(ride, null), currentL10n.vehicleLeftFrom('La Défense', formatClock(at(-2))));
      // Its own measure of the stop it left first
      expect(vehicleLeft(ride, vehicle(from: 'a', calls: []).copyWith(leftAt: at(-1))), currentL10n.vehicleLeftFrom('La Défense', formatClock(at(-1))));
      final expected = RideData(stops: [RideStop(stopId: 'a', name: 'La Défense', time: at(-2), served: true), ride.stops.last], at: 0.5);
      expect(vehicleLeft(expected, null), isNull);
    });
  });

  test('following: a bus closer than a train, the same zoom all along a stretch', () {
    const pixels = 250.0;
    final bus = followZoom(400, 48.85, pixels: pixels, mode: TransportMode.bus);
    final train = followZoom(3000, 48.85, pixels: pixels, mode: TransportMode.rer);
    expect(bus, greaterThan(train));
    expect(bus % 0.5, 0);
    expect(followZoom(10, 48.85, pixels: pixels, mode: TransportMode.bus), followZoom(250, 48.85, pixels: pixels, mode: TransportMode.bus));
    expect(followZoom(10, 48.85, pixels: pixels, mode: TransportMode.transilien), 15);
  });
}
