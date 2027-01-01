import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/features/home/home_block_widgets.dart';
import 'package:website_app/features/home/home_blocks.dart';
import 'package:website_app/features/home/home_edit_screen.dart';
import 'package:website_app/features/home/nearby_departures.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/android_text_scaler.dart';
import '../support/memory_store.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// The home page in blocks (decided on 5/12): added, taken off, moved, kept
void main() {
  Future<void> openEdit(WidgetTester tester) async {
    await scrollTo(tester, find.text(currentL10n.homeEdit));
    await tapOn(tester, find.text(currentL10n.homeEdit));
    expect(find.byType(HomeEditScreen), findsOneWidget);
  }

  /// The blocks' titles in the edit page, in their order
  List<String> editRows(WidgetTester tester) => [
        for (final row in tester.widgetList<Text>(find.descendant(of: find.byType(SliverReorderableList), matching: find.byType(Text))))
          if (row.style?.fontWeight == FontWeight.w500) row.data ?? '',
      ];

  testWidgets('with a large text, the edit page says what each block shows to its last word', (tester) async {
    await pumpApp(tester, standardBackend(), textScaler: const AndroidTextScaler());
    await openEdit(tester);
    await tapOn(tester, find.text(currentL10n.dailyTripsTitle));
    expect(editRows(tester), contains(currentL10n.dailyTripsTitle));

    for (final hint in tester.renderObjectList<RenderParagraph>(find.descendant(of: find.byType(HomeEditScreen), matching: find.byType(RichText)))) {
      expect(hint.didExceedMaxLines, isFalse, reason: hint.text.toPlainText());
    }
    await closeApp(tester);
  });

  testWidgets("a new user's page: around then the traffic; blocks taken off, added, moved, kept at the next start",
      (tester) async {
    final store = await pumpApp(tester, standardBackend());
    expect(find.byType(NearbyDeparturesList), findsOneWidget);
    expect(find.text(currentL10n.dailyTripAdd), findsNothing);

    await openEdit(tester);
    expect(editRows(tester), [currentL10n.homeNearby, currentL10n.blockTraffic]);

    // Taken off in one tap, back in one tap
    await tapOn(tester, find.byTooltip(currentL10n.blockRemoveNamed(currentL10n.blockTraffic)));
    expect(editRows(tester), [currentL10n.homeNearby]);
    expect(find.text(currentL10n.blockRemoved(currentL10n.blockTraffic)), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.undo));
    expect(editRows(tester), [currentL10n.homeNearby, currentL10n.blockTraffic]);

    // The trips added, at the bottom, then moved to the top by their handle
    await tapOn(tester, find.text(currentL10n.dailyTripsTitle));
    expect(editRows(tester), [currentL10n.homeNearby, currentL10n.blockTraffic, currentL10n.dailyTripsTitle]);
    final handle = find.byIcon(Icons.drag_handle);
    final up = tester.getCenter(handle.first).dy - tester.getCenter(handle.last).dy - 20;
    await tester.timedDrag(handle.last, Offset(0, up), const Duration(milliseconds: 600));
    await settle(tester);
    expect(editRows(tester), [currentL10n.dailyTripsTitle, currentL10n.homeNearby, currentL10n.blockTraffic]);

    // What is around taken off
    await tapOn(tester, find.byTooltip(currentL10n.blockRemoveNamed(currentL10n.homeNearby)));
    await tapOn(tester, find.byTooltip(currentL10n.back));
    expect(find.byType(NearbyDeparturesList), findsNothing);
    expect(find.text(currentL10n.dailyTripAdd), findsOneWidget);

    // The app started again: the same page
    await closeApp(tester);
    await pumpApp(tester, standardBackend(), store: store);
    expect(find.byType(NearbyDeparturesList), findsNothing);
    expect(find.text(currentL10n.dailyTripAdd), findsOneWidget);
    await openEdit(tester);
    expect(editRows(tester), [currentL10n.dailyTripsTitle, currentL10n.blockTraffic]);

    await closeApp(tester);
  });

  testWidgets("a stop's block: its lines and direction chosen, its departures alone; taken off, the stop stays starred",
      (tester) async {
    final store = MemoryStore({
      'favorites': [
        Favorite(id: -1, kind: FavoriteKind.stop, label: 'Châtelet', lat: chatelet.lat, lon: chatelet.lon, stopAreaId: chatelet.id, stop: chatelet)
            .toJson(),
      ],
    });
    await pumpApp(tester, standardBackend(), store: store);
    final block = find.byType(StopBlocksView);
    Finder badges(String lineId) =>
        find.descendant(of: block, matching: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line.id == lineId));
    await scrollTo(tester, block);
    expect(badges(rerA.id), findsWidgets);

    await tester.longPress(find.descendant(of: block, matching: find.text('Châtelet')));
    await settle(tester);
    await tapOn(tester, find.text(currentL10n.blockStopLines));
    await tapOn(tester, find.byTooltip(metro1.label));
    expect(find.text(currentL10n.blockDirectionsTitle), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.towards('Nation')).last);
    await tapOn(tester, find.text(currentL10n.apply));

    final saved = HomeLayout.fromJson(await store.readJson(HomeLayoutController.key))!;
    expect(saved.blocks.whereType<StopBlock>().single.lineIds, {metro1.id});
    expect(saved.blocks.whereType<StopBlock>().single.destinations, {'Nation'});
    expect(badges(rerA.id), findsNothing);
    expect(badges(metro1.id), findsWidgets);

    // Off the page, still a favorite
    await tester.longPress(find.descendant(of: block, matching: find.text('Châtelet')));
    await settle(tester);
    await tapOn(tester, find.text(currentL10n.blockRemove));
    expect(block, findsNothing);
    expect(store.values['favorites'], contains(chatelet.id));

    await closeApp(tester);
  });

  testWidgets("a stop searched from \"Un arrêt\" is starred and gets one block, never two", (tester) async {
    final store = await pumpApp(tester, standardBackend());
    await openEdit(tester);
    await tapOn(tester, find.text(currentL10n.blockStop));
    await tapOn(tester, find.text(currentL10n.blockSearchStop));
    await tester.enterText(find.byType(TextField), 'chatelet');
    await settle(tester);
    await tapOn(tester, find.widgetWithText(ListTile, 'Châtelet (Paris)'));

    expect(store.values['favorites'], contains(chatelet.id));
    expect(editRows(tester).where((title) => title == 'Châtelet'), hasLength(1));

    await closeApp(tester);
  });

  testWidgets('every stop around in a block, buses hidden over the map: "À proximité" says they are above', (tester) async {
    final starred = Favorite(id: -1, kind: FavoriteKind.stop, label: 'Châtelet', lat: chatelet.lat, lon: chatelet.lon, stopAreaId: chatelet.id, stop: chatelet);
    await pumpApp(tester, standardBackend(), store: MemoryStore({
      'favorites': [starred.toJson()],
      'map_hidden_kinds': ['bus'],
    }));
    await scrollTo(tester, find.byType(NearbyDeparturesList));
    expect(find.text(currentL10n.nearbyAllSaved), findsOneWidget);
    expect(find.text(currentL10n.nearbyNothingForMode), findsNothing);

    await closeApp(tester);
  });
}
