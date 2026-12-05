import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/core/map/map_pins.dart';
import 'package:website_app/l10n/l10n.dart';

void main() {
  useLocale(const Locale('fr'));

  Future<void> pump(WidgetTester tester, double bearing, VoidCallback onPressed) => tester.pumpWidget(MaterialApp(
        locale: const Locale('fr'),
        localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Stack(children: [CompassButton(bearing: bearing, bottom: 0, onPressed: onPressed)]),
        ),
      ));

  testWidgets('the compass shows only on a map turned, its needle pointing north, a tap puts north up', (tester) async {
    var taps = 0;
    await pump(tester, 0, () => taps++);
    expect(find.byTooltip(currentL10n.northUp), findsNothing);
    // A wobble of the fingers is no turn
    await pump(tester, 359.5, () => taps++);
    expect(find.byTooltip(currentL10n.northUp), findsNothing);

    await pump(tester, 90, () => taps++);
    expect(find.byTooltip(currentL10n.northUp), findsOneWidget);
    final needle = tester.widget<Transform>(find.descendant(of: find.byType(FloatingActionButton), matching: find.byType(Transform)).first);
    // The screen's top to the east: north on its left
    expect(needle.transform.getRotation().entry(0, 1), closeTo(math.sin(math.pi / 2), 1e-9));
    await tester.tap(find.byTooltip(currentL10n.northUp));
    expect(taps, 1);
  });
}
