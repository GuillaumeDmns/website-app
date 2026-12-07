import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/features/stops/widgets/stop_departures_card.dart';
import 'package:website_app/features/lines/line_screen.dart';
import 'package:website_app/features/vehicle/vehicle_screen.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/android_text_scaler.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// A train of a station's board opened: where it is, the stations it served with their real times, its next ones
void main() {
  Finder inSheet(Finder finder) => find.descendant(of: find.byType(VehicleScreen), matching: finder);

  Future<void> openTheTrain(WidgetTester tester) async {
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.byType(TrainDepartureRow));
  }

  testWidgets('a train of the board shows the stations it served, as measured, then its next ones', (tester) async {
    final backend = standardBackend();
    final now = DateTime.now().toUtc();
    DateTime at(int minutes) => now.add(Duration(minutes: minutes));
    backend.get('/api/v2/lines/C01742/run', VehicleRun(
      id: 'SNCF:VehicleJourney::154101',
      name: 'UPAC',
      trainNumber: '154101',
      destination: 'Fontenay-sous-Bois',
      past: [
        // Left La Défense 2 min late, as measured
        PastCall(stopId: 'IDFM:70010', stopName: 'La Défense', departure: at(-9), aimedDeparture: at(-11), measured: true,
            delaySeconds: 120, platform: '1'),
        // Gone by Auber as expected, not measured
        PastCall(stopId: 'IDFM:70011', stopName: 'Auber', arrival: at(-2), departure: at(-1), aimedDeparture: at(-3), delaySeconds: 120),
      ],
      next: [
        VehicleCall(stopId: chatelet.id, stopName: 'Châtelet', expectedAt: at(5), delaySeconds: 120, platform: 'A'),
        VehicleCall(stopId: gareDeLyon.id, stopName: 'Gare de Lyon', expectedAt: at(8), delaySeconds: 120),
        VehicleCall(stopId: nation.id, stopName: 'Nation', expectedAt: at(11), delaySeconds: 120),
      ],
    ).toJson());
    await pumpApp(tester, backend);

    await openTheTrain(tester);

    // That very train: by its number at this stop
    final request = backend.requestsTo('/api/v2/lines/C01742/run').single;
    expect(request.queryParameters['trainNumber'], '154101');
    expect(request.queryParameters['stop'], chatelet.id);
    // Its mission and where it goes; its platform here (V6); not when it left Auber, not measured
    expect(inSheet(find.text('UPAC · Fontenay-sous-Bois')), findsOneWidget);
    expect(inSheet(find.text('RER A')), findsOneWidget);
    expect(inSheet(find.text(currentL10n.vehiclePlatformAt(currentL10n.goPlatform('A'), 'Châtelet').replaceFirst('v', 'V'))), findsOneWidget);
    expect(inSheet(find.text(currentL10n.goMinutesLate(2))), findsOneWidget);
    expect(inSheet(find.text('Nation')), findsOneWidget);
    // Its stations served at once, above where it is: when it left them, the planned times struck through; the
    // station of the board in bold
    expect(inSheet(find.text('La Défense')), findsOneWidget);
    expect(inSheet(find.text('Auber')), findsOneWidget);
    expect(inSheet(find.text(formatClock(at(-9)))), findsOneWidget);
    expect(inSheet(find.text(formatClock(at(-11)))), findsOneWidget);
    expect(inSheet(find.text(currentL10n.platform('1'))), findsOneWidget);
    // In time order, before its next stops
    expect(tester.getCenter(inSheet(find.text('La Défense'))).dy, lessThan(tester.getCenter(inSheet(find.text('Auber'))).dy));
    expect(tester.getCenter(inSheet(find.text('Auber'))).dy, lessThan(tester.getCenter(inSheet(find.text('Nation'))).dy));
    expect(tester.widget<Text>(inSheet(find.text('Châtelet'))).style?.fontWeight, FontWeight.w600);
    expect(inSheet(find.text(currentL10n.rideYourStation)), findsOneWidget);
    expect(tester.widget<Text>(inSheet(find.text('La Défense'))).style?.color, isNot(tester.widget<Text>(inSheet(find.text('Nation'))).style?.color));

    // Its line, which the row no longer opens
    await tapOn(tester, find.text(currentL10n.vehicleLine));
    expect(find.byType(LineScreen), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets("the stops the real time doesn't give yet come with their estimated times, in italics", (tester) async {
    final backend = standardBackend();
    final now = DateTime.now().toUtc();
    DateTime at(int minutes) => now.add(Duration(minutes: minutes));
    // A metro 1 at its terminus: the RATP gives that stop alone, the backend adds the line's next ones
    backend.get('/api/v2/lines/C01742/run', VehicleRun(
      id: 'RATP:1',
      destination: 'Nation',
      next: [
        VehicleCall(stopId: chatelet.id, stopName: 'Châtelet', expectedAt: at(2)),
        VehicleCall(stopId: gareDeLyon.id, stopName: 'Gare de Lyon', expectedAt: at(5), estimated: true),
        VehicleCall(stopId: nation.id, stopName: 'Nation', expectedAt: at(8), estimated: true),
      ],
    ).toJson());
    await pumpApp(tester, backend);

    await openTheTrain(tester);

    expect(inSheet(find.text('Nation')), findsWidgets);
    TextStyle? styleOf(DateTime time) {
      final text = tester.widget<Text>(inSheet(find.text(formatClock(time))).first);
      return text.style;
    }
    expect(styleOf(at(2))?.fontStyle, isNot(FontStyle.italic));
    expect(styleOf(at(5))?.fontStyle, FontStyle.italic);
    expect(styleOf(at(8))?.fontStyle, FontStyle.italic);
    await closeApp(tester);
  });

  testWidgets("large text (×1.8, Android's nonlinear scaling): the times of its stops hold in their rows", (tester) async {
    final backend = standardBackend();
    final now = DateTime.now().toUtc();
    DateTime at(int minutes) => now.add(Duration(minutes: minutes));
    backend.get('/api/v2/lines/C01742/run', VehicleRun(
      id: 'SNCF:VehicleJourney::154101',
      name: 'UPAC',
      trainNumber: '154101',
      destination: 'Fontenay-sous-Bois',
      past: [
        PastCall(stopId: 'IDFM:70010', stopName: 'La Défense', departure: at(-9), aimedDeparture: at(-11), measured: true,
            delaySeconds: 120, platform: '1'),
      ],
      next: [
        // At the platform now, then later ones: moved by the real time (the planned time struck through above), on time
        VehicleCall(stopId: chatelet.id, stopName: 'Châtelet', expectedAt: now, delaySeconds: 120, platform: 'A'),
        VehicleCall(stopId: gareDeLyon.id, stopName: 'Gare de Lyon', expectedAt: at(8), delaySeconds: 180),
        VehicleCall(stopId: nation.id, stopName: 'Nation', expectedAt: at(11), delaySeconds: 0),
        VehicleCall(stopId: 'IDFM:70020', stopName: 'Vincennes', expectedAt: at(75)),
      ],
    ).toJson());
    await pumpApp(tester, backend, textScaler: const AndroidTextScaler());

    // Every row laid out without overflowing (an overflow is reported as an error). The stop's page opened directly:
    // at this size the departures around are below the sheet's fold
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerProvider).push(Routes.stop(chatelet.id));
    await settle(tester);
    await tapOn(tester, find.byType(TrainDepartureRow).first);
    expect(inSheet(find.text('Gare de Lyon')), findsOneWidget);
    expect(inSheet(find.text('Vincennes')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await closeApp(tester);
  });

  testWidgets('a train the real time does not have yet says so', (tester) async {
    final backend = standardBackend();
    backend.get('/api/v2/lines/C01742/run', {'message': 'Vehicle journey not found'}, status: 404);
    await pumpApp(tester, backend);

    await openTheTrain(tester);

    expect(inSheet(find.text(currentL10n.vehicleRunNotFoundOf('train'))), findsOneWidget);
    expect(inSheet(find.text(currentL10n.towards('Fontenay-sous-Bois'))), findsOneWidget);
    await closeApp(tester);
  });
}
