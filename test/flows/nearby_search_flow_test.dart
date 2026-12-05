import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/core/location/location_providers.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/core/map/map_view.dart';
import 'package:website_app/core/utils/geo.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/test_app.dart';
import '../support/standard_backend.dart';

/// The map close enough for the departures around (the tests' map starts further out without a position than MapLibre)
Future<void> _close(WidgetTester tester, ProviderContainer container) async {
  container.read(mapViewProvider.notifier).update(mapViewOf(const LatLng(48.8584, 2.347), 15, const Size(412, 915), tileSize: 512));
  await settle(tester);
}

/// "À proximité" away from the user: where its search is, and nothing once the map shows too much
void main() {
  testWidgets('without a position, the search around the middle of the map is pinned there with its radius', (tester) async {
    await pumpApp(tester, standardBackend(), positions: () => Stream<LatLng?>.value(null));
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    await _close(tester, container);
    final overlay = container.read(mapOverlaysProvider)[container.read(routerLocationProvider)]!;

    final origin = container.read(nearbyOriginProvider);
    expect(origin.isUser, isFalse);
    final pin = overlay.pins.singleWhere((pin) => pin.label == currentL10n.nearbySearchedHere);
    expect(metersBetween(pin.point, origin.position), lessThan(100));
    final circle = overlay.paths.single;
    expect(metersBetween(pin.point, circle.points.first), closeTo(500, 1));

    await closeApp(tester);
  });

  testWidgets('the map zoomed out too far: no departures around, none asked, no pin', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend, positions: () => Stream<LatLng?>.value(null));
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    await _close(tester, container);
    expect(find.text(currentL10n.homeNearby, skipOffstage: false), findsOneWidget);

    container.read(mapViewProvider.notifier).update(mapViewOf(const LatLng(48.8584, 2.347), 10, const Size(412, 915), tileSize: 512));
    await settle(tester);
    final asked = backend.requestsTo('/api/v2/nearby/departures').length;

    expect(find.text(currentL10n.homeNearby, skipOffstage: false), findsNothing);
    final overlay = container.read(mapOverlaysProvider)[container.read(routerLocationProvider)]!;
    expect(overlay.pins.where((pin) => pin.label == currentL10n.nearbySearchedHere), isEmpty);
    expect(overlay.paths, isEmpty);
    // The map moved meanwhile: still nothing asked
    container.read(mapCenterProvider.notifier).update(const LatLng(48.87, 2.36));
    await settle(tester);
    expect(backend.requestsTo('/api/v2/nearby/departures'), hasLength(asked));

    // Closer again: back
    container.read(mapViewProvider.notifier).update(mapViewOf(const LatLng(48.87, 2.36), 15, const Size(412, 915), tileSize: 512));
    await settle(tester);
    expect(find.text(currentL10n.homeNearby, skipOffstage: false), findsOneWidget);

    await closeApp(tester);
  });
}
