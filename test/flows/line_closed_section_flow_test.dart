import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/features/lines/widgets/line_stop_tile.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// A section of a line cut by a disruption (the RER D from Stade de France to Creil): not served on the list, grey on
/// the map
void main() {
  testWidgets("a line's cut section is said not served on its list and drawn grey on its map", (tester) async {
    final backend = standardBackend();
    // Cut from Châtelet to Nation, its terminus: Gare de Lyon and Nation not served
    backend.get('/api/v2/lines/C01371/closed-stops', [gareDeLyon.id, nation.id]);
    await pumpApp(tester, backend);

    await tapOn(tester, find.text('Châtelet'));
    await tapOn(
      tester,
      find.descendant(
        of: find.byType(DraggableScrollableSheet),
        matching: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line.id == metro1.id),
      ),
    );

    // The list, as for a bus's skipped stops
    expect(
      find.descendant(of: find.widgetWithText(LineStopTile, 'Nation'), matching: find.text(currentL10n.notServed)),
      findsWidgets,
    );
    expect(
      find.descendant(of: find.widgetWithText(LineStopTile, 'Châtelet'), matching: find.text(currentL10n.notServed)),
      findsNothing,
    );

    // The map: the line in its color, the cut section over it in grey, from Châtelet to the end; its stops faded
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    final overlay = container.read(mapOverlaysProvider)[container.read(routerLocationProvider)]!;
    final grey = Theme.of(tester.element(find.byType(MapOverlayScope).last)).colorScheme.outline;
    final cut = overlay.paths.where((path) => path.color == grey).toList();
    expect(cut, hasLength(1));
    expect(cut.single.points.first.latitude, closeTo(chatelet.lat, 0.001));
    expect(cut.single.points.first.longitude, closeTo(chatelet.lon, 0.001));
    double opacityOf(String name) => overlay.pins.firstWhere((pin) => pin.label == name).opacity;
    expect(opacityOf('Nation'), lessThan(1));
    expect(opacityOf('Gare de Lyon'), lessThan(1));
    expect(opacityOf('Châtelet'), 1);

    await closeApp(tester);
  });
}
