import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/favorites/favorite_star.dart';
import 'package:website_app/features/follow/departure_follow.dart';
import 'package:website_app/features/follow/follow_widgets.dart';
import 'package:website_app/features/home/home_block_widgets.dart';
import 'package:website_app/features/home/home_blocks.dart';
import 'package:website_app/features/home/home_screen.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/android_text_scaler.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// The sheets and dialogs on a small phone turned on its side with a large text: nothing cut, their last action in reach
void main() {
  Future<(BuildContext, WidgetRef)> open(WidgetTester tester) async {
    await pumpApp(tester, standardBackend(), size: const Size(640, 360), textScaler: const AndroidTextScaler());
    final element = tester.element(find.byType(HomeScreen));
    return (element, element as WidgetRef);
  }

  /// [finder] scrolled to in its sheet, then really on screen
  Future<void> expectReached(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await settle(tester);
    expect(finder.hitTestable(), findsOneWidget);
    final rect = tester.getRect(finder);
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(360));
  }

  testWidgets("a favorite's menu", (tester) async {
    final (context, ref) = await open(tester);
    showFavoriteMenu(context, ref, const PlaceTarget(JourneyPlace.point(name: 'Bibliothèque Sainte-Geneviève', lat: 48.8471, lon: 2.3459)), more: [
      for (final label in ['Lignes et sens', "Retirer de l'accueil"]) (icon: Icons.tune, label: label, onTap: () {}),
    ]);
    await settle(tester);
    await expectReached(tester, find.text("Retirer de l'accueil"));
    await closeApp(tester);
  });

  testWidgets('a departure to follow', (tester) async {
    final (context, _) = await open(tester);
    showFollowDepartureSheet(
      context,
      FollowedDeparture(
        stopAreaId: chatelet.id,
        stopName: chatelet.name,
        line: metro1,
        destination: 'La Défense',
        departure: Departure(time: DateTime.now().add(const Duration(minutes: 6)), realtime: true),
      ),
    );
    await settle(tester);
    await expectReached(tester, find.text(currentL10n.followDeparture));
    await closeApp(tester);
  });

  testWidgets("the lines of a stop's block", (tester) async {
    final (context, ref) = await open(tester);
    chooseStopBlockLines(context, ref, StopBlock(stopId: chatelet.id));
    await settle(tester);
    await expectReached(tester, find.text(currentL10n.apply));
    await closeApp(tester);
  });
}
