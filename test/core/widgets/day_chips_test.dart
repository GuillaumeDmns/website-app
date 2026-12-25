import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/core/widgets/day_chips.dart';
import 'package:website_app/l10n/l10n.dart';

void main() {
  /// The chips of [today] with [day] chosen, and the days they give
  Future<List<DateTime>> show(WidgetTester tester, {required DateTime day, required DateTime today}) async {
    final chosen = <DateTime>[];
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('fr'),
      localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: DayChips(day: day, today: today, onChanged: chosen.add)),
    ));
    return chosen;
  }

  // Days of 25 and of 23 h: 24 h after midnight is still the same day, or already the one after at 1:00
  for (final today in [DateTime(2027, 10, 31), DateTime(2027, 3, 28)]) {
    testWidgets('"Demain" is the next day the day the clocks change ($today)', (tester) async {
      final tomorrow = dayOf(DateTime(today.year, today.month, today.day + 1));
      final chosen = await show(tester, day: dayOf(today), today: dayOf(today));
      await tester.tap(find.text('Demain'));
      expect(chosen, [tomorrow]);

      // Chosen, it is "Demain" that is
      await show(tester, day: tomorrow, today: dayOf(today));
      final selected = find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.selected == true);
      expect(find.descendant(of: selected, matching: find.text('Demain')), findsOneWidget);
    });
  }
}
