import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/theme.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/stops/widgets/stop_alerts.dart';
import 'package:website_app/l10n/l10n.dart';

/// What touches a stop over its departures: a row each, at most three before "N autres ici" (La Défense at night)
void main() {
  setUp(() => useLocale(const Locale('fr')));

  Disruption works(int n) => Disruption(
        id: 'w$n',
        severity: DisruptionSeverity.disrupted,
        category: DisruptionCategory.works,
        title: 'Travaux $n',
        active: true,
        here: true,
      );

  Future<void> pump(WidgetTester tester, List<Disruption> disruptions) => tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        locale: const Locale('fr'),
        localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: StopAlerts(disruptions: disruptions, lines: const {})),
      ));

  testWidgets('three rows at most, the others unfolded in place', (tester) async {
    await pump(tester, [for (var n = 1; n <= 5; n++) works(n)]);
    expect(find.text('Travaux 1'), findsOneWidget);
    expect(find.text('Travaux 2'), findsOneWidget);
    expect(find.text('Travaux 3'), findsNothing);
    await tester.tap(find.text(currentL10n.moreAlertsHere(3)));
    await tester.pump();
    for (var n = 1; n <= 5; n++) {
      expect(find.text('Travaux $n'), findsOneWidget);
    }
    expect(find.text(currentL10n.moreAlertsHere(3)), findsNothing);
  });

  testWidgets('three of them all shown; none, nothing', (tester) async {
    await pump(tester, [for (var n = 1; n <= 3; n++) works(n)]);
    expect(find.text('Travaux 3'), findsOneWidget);
    await pump(tester, const []);
    expect(find.byType(Card), findsNothing);
  });
}
