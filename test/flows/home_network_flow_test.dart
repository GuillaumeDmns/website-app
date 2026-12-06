import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/core/utils/mode_kind.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/core/map/map_view.dart';
import 'package:website_app/features/home/nearby_departures.dart';

import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// The home map's network: the lines under its stops, of the kinds shown, the buses close up only
void main() {
  testWidgets('metro, trains and trams drawn at every zoom, the buses close up, under the others; hidden with their kind',
      (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend, positions: () => Stream<LatLng?>.value(null));
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    List<String> drawn() => [
          for (final line in container.read(mapOverlaysProvider)[container.read(routerLocationProvider)]!.network) line.id,
        ];
    void view(double zoom) => container
        .read(mapViewProvider.notifier)
        .update(mapViewOf(const LatLng(48.8584, 2.347), zoom, const Size(412, 915), tileSize: 512));

    // The whole region: the metro and the RER over it, no bus asked
    view(10);
    await settle(tester);
    expect(drawn(), [metro1.id, rerA.id]);
    expect(backend.requestsTo('/api/v2/line-paths/bus'), isEmpty);

    // A few streets: the buses too, under them, asked for a box snapped to the grid around the part shown
    view(16);
    await settle(tester);
    expect(drawn(), [bus38.id, metro1.id, rerA.id]);
    final asked = backend.requestsTo('/api/v2/line-paths/bus').single.queryParameters;
    expect(asked['minLat'], lessThanOrEqualTo(48.84));
    expect(asked['maxLon'], greaterThanOrEqualTo(2.36));
    // A small move: nothing asked again
    container.read(mapViewProvider.notifier).update(mapViewOf(const LatLng(48.8586, 2.3472), 16, const Size(412, 915), tileSize: 512));
    await settle(tester);
    expect(backend.requestsTo('/api/v2/line-paths/bus'), hasLength(1));

    // The metro and the buses hidden: their lines gone; asked once in all
    Finder chip(ModeKind kind) => find.descendant(of: find.byType(MapKindChips), matching: find.text(kind.label));
    await tapOn(tester, chip(ModeKind.metro));
    await tapOn(tester, chip(ModeKind.bus));
    expect(drawn(), [rerA.id]);
    expect(backend.requestsTo('/api/v2/line-paths'), hasLength(1));

    await closeApp(tester);
  });
}
