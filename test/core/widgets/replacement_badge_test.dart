import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/features/home/map_stops.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/samples.dart';

/// A bus replacing a train is drawn as a bus, never as the train (the audit's S5)
void main() {
  setUp(() => useLocale(const Locale('fr')));
  const replacementA = LineSummary(id: 'C01849', name: 'A', mode: TransportMode.bus, color: 'EB2132', textColor: 'FFFFFF', replacement: true);

  BoxDecoration decorationOf(WidgetTester tester, LineSummary line) => tester
      .widget<Container>(find.descendant(of: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line == line), matching: find.byType(Container)))
      .decoration! as BoxDecoration;

  testWidgets("its badge: white framed in the train's color, a bus before its name; the RER's its own", (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Row(children: [LineBadge(replacementA), LineBadge(rerA)])));

    final replacement = decorationOf(tester, replacementA);
    expect(replacement.color, Colors.white);
    expect((replacement.border! as Border).top.color, const Color(0xFFEB2132));
    expect(find.descendant(of: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line == replacementA), matching: find.byIcon(Icons.directions_bus)),
        findsOneWidget);
    expect(decorationOf(tester, rerA).color, const Color(0xFFEB2132));
    expect(find.descendant(of: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line == rerA), matching: find.byType(Icon)), findsNothing);
    // Said as such to a screen reader
    expect(find.bySemanticsLabel('Bus de remplacement A'), findsOneWidget);
  });

  testWidgets('on the map, its marker shows it as a bus', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Center(child: StopMarker(lines: [replacementA]))));
    expect(find.byIcon(Icons.directions_bus), findsOneWidget);
  });
}
