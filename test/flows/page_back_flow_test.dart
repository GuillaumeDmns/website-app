import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/features/journey/widgets/journey_card.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// The top of a page: its back button, always there and always leading somewhere, and its title, a heading
void main() {
  ProviderContainer containerOf(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));

  testWidgets('a page opened alone (a shared link, the web reloaded): its back button goes to the home page', (tester) async {
    await pumpApp(tester, standardBackend());
    for (final location in [Routes.stop(chatelet.id), Routes.line(metro1.id), Routes.favorites]) {
      containerOf(tester).read(routerProvider).go(location);
      await settle(tester);

      await tapOn(tester, find.byTooltip(currentL10n.back).last);

      expect(tester.takeException(), isNull);
      expect(containerOf(tester).read(routerLocationProvider), Routes.home, reason: location);
    }

    await closeApp(tester);
  });

  testWidgets('a page that failed to load can be left by its back button', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);
    backend.down = true;
    containerOf(tester).read(routerProvider).push(Routes.stop(nation.id));
    await settle(tester);
    expect(find.text(currentL10n.retry), findsWidgets);

    await tapOn(tester, find.byTooltip(currentL10n.back).last);

    expect(containerOf(tester).read(routerLocationProvider), Routes.home);
    await closeApp(tester);
  });

  testWidgets("each page's title is a heading, which a screen reader goes to", (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpApp(tester, standardBackend());
    for (final (location, title) in [
      (Routes.stop(chatelet.id), chatelet.name),
      (Routes.line(metro1.id), metro1.label),
      (Routes.favorites, currentL10n.favoritesTitle),
      (Routes.traffic, currentL10n.trafficTitle),
      (Routes.settings, currentL10n.settingsTitle),
      (Routes.privacy, currentL10n.privacy),
    ]) {
      containerOf(tester).read(routerProvider).go(location);
      await settle(tester);
      expect(
        find.semantics.byPredicate((node) => node.label == title && node.flagsCollection.isHeader),
        findsOne,
        reason: location,
      );
    }
    semantics.dispose();
    await closeApp(tester);
  });

  testWidgets('pages without a visible title: a heading too, and which end of a journey each place is', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpApp(tester, standardBackend());
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    expect(find.semantics.byPredicate((node) => node.flagsCollection.isHeader && node.label == currentL10n.settingsJourneys), findsOne);
    // The start and the end told apart by their words, not by their icon alone
    for (final label in ['${currentL10n.journeyFrom}, ${currentL10n.myLocation}', '${currentL10n.journeyTo}, Châtelet']) {
      expect(find.semantics.byPredicate((node) => node.label == label && node.flagsCollection.isButton), findsOne, reason: label);
    }

    await tapOn(tester, find.byType(JourneyCard).first);
    expect(find.semantics.byPredicate((node) => node.flagsCollection.isHeader && node.label.contains(currentL10n.arrivalAt('').trim())), findsOne);

    semantics.dispose();
    await closeApp(tester);
  });
}
