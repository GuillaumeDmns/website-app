import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/daily_trips/daily_trips.dart';
import 'package:website_app/features/favorites/favorites_screen.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/features/journey/widgets/journey_card.dart';
import 'package:website_app/features/search/recent_searches.dart';
import 'package:website_app/features/search/search_screen.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/memory_store.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// One gesture to save (Q4): the star, on a stop, a line, a place and a trip, all found in "Mes favoris"
void main() {
  GoRouter routerOf(WidgetTester tester) => GoRouter.of(tester.element(find.byType(Scaffold).first));

  /// "Mes favoris", from the home page's pill
  Future<void> openFavorites(WidgetTester tester) async {
    routerOf(tester).go(Routes.home);
    await settle(tester);
    await tapOn(tester, find.text(currentL10n.favoritesShort));
    expect(find.byType(FavoritesScreen), findsOneWidget);
  }

  Finder inFavorites(String text) => find.descendant(of: find.byType(FavoritesScreen), matching: find.text(text));

  /// [text] in "Mes favoris", scrolled to
  Future<void> expectInFavorites(WidgetTester tester, String text) async {
    await tester.dragUntilVisible(inFavorites(text), find.byType(ListView).last, const Offset(0, -200));
    expect(inFavorites(text), findsOneWidget, reason: text);
  }

  testWidgets('the star saves a stop, a line, a place and a trip with the same words; all in "Mes favoris", kept',
      (tester) async {
    final backend = standardBackend();
    final store = await pumpApp(tester, backend);

    // A stop
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.byTooltip(currentL10n.favoriteAdd));
    expect(find.text(currentL10n.favoriteAddedNamed('Châtelet')), findsOneWidget);

    // A trip, from the detail of an option
    await tapOn(tester, find.text(currentL10n.goThere));
    await tapOn(tester, find.byType(JourneyCard));
    await tapOn(tester, find.byTooltip(currentL10n.favoriteAdd));
    expect(find.textContaining(currentL10n.favoriteAddedNamed('').substring(4)), findsOneWidget);
    expect(store.values[DailyTrips.key], contains('C01371'));

    // A line
    routerOf(tester).push(Routes.line(metro1.id));
    await settle(tester);
    await tapOn(tester, find.byTooltip(currentL10n.favoriteAdd));
    expect(find.text(currentL10n.favoriteAddedNamed(metro1.label)), findsOneWidget);

    // A place, named at once from its message
    routerOf(tester).push(Routes.place(48.8597, 2.347, name: 'Pharmacie des Halles (Paris 1er)'));
    await settle(tester);
    await tapOn(tester, find.text(currentL10n.savePlaceShort));
    expect(find.text(currentL10n.placeAlreadySaved), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.favoriteRename));
    await tester.enterText(find.byType(TextField), 'Ma pharmacie');
    await tapOn(tester, find.widgetWithText(TextButton, currentL10n.favoriteRename));

    await openFavorites(tester);
    for (final text in ['Ma pharmacie', 'Châtelet', metro1.label, currentL10n.favoritesTrips]) {
      await expectInFavorites(tester, text);
    }

    // The app started again on the same device: all there
    await closeApp(tester);
    await pumpApp(tester, standardBackend(), store: store);
    await openFavorites(tester);
    for (final text in ['Ma pharmacie', 'Châtelet', metro1.label, currentL10n.favoritesTrips]) {
      await expectInFavorites(tester, text);
    }

    await closeApp(tester);
  });

  testWidgets('before typing, what is starred is listed once, not among the recent searches too', (tester) async {
    PlaceResult place(PlaceType type, String id, String name, double lat, double lon) =>
        PlaceResult(type: type, id: id, name: name, lat: lat, lon: lon);
    // As the search page keeps them, the starred ones chosen a few meters from their place for the pharmacy
    final doubles = [
      RecentSearch.place(place(PlaceType.stopArea, chatelet.id, 'Châtelet', chatelet.lat, chatelet.lon)),
      const RecentSearch.line(metro1),
      RecentSearch.place(place(PlaceType.poi, 'osm:N4001', 'Pharmacie des Halles', 48.85971, 2.34701)),
    ];
    final others = [
      RecentSearch.place(place(PlaceType.stopArea, nation.id, 'Nation', nation.lat, nation.lon)),
      const RecentSearch.line(rerA),
    ];
    final favorites = [
      Favorite(id: -1, kind: FavoriteKind.stop, label: 'Châtelet', lat: chatelet.lat, lon: chatelet.lon, stopAreaId: chatelet.id, stop: chatelet),
      const Favorite(id: -2, kind: FavoriteKind.line, line: metro1),
      const Favorite(id: -3, kind: FavoriteKind.place, label: 'Pharmacie des Halles', lat: 48.8597, lon: 2.347),
    ];
    Finder inSearch(String text) => find.descendant(of: find.byType(SearchScreen), matching: find.text(text));
    Future<MemoryStore> open(List<RecentSearch> recents) async {
      final store = await pumpApp(tester, standardBackend(), store: MemoryStore({
        'favorites': [for (final favorite in favorites) favorite.toJson()],
        'recent_searches': [for (final recent in recents) recent.toJson()],
      }));
      await tapOn(tester, find.text(currentL10n.homeSearchHint));
      return store;
    }

    final store = await open([...doubles, ...others]);
    for (final text in ['Châtelet', metro1.label, 'Pharmacie des Halles', currentL10n.recent, 'Nation', rerA.label]) {
      expect(inSearch(text), findsOneWidget, reason: text);
    }
    // Only hidden: still kept, for the day the star is taken off
    expect('${store.values['recent_searches']}', contains(chatelet.id));
    await closeApp(tester);

    // Nothing else searched: no title over nothing
    await open(doubles);
    expect(inSearch('Châtelet'), findsOneWidget);
    expect(inSearch(currentL10n.recent), findsNothing);

    await closeApp(tester);
  });

  testWidgets('what an earlier version saved is all in "Mes favoris": stars, places, the bookmarked places and trips',
      (tester) async {
    // As the app wrote them before (device copy of a guest's favorites, its daily trips)
    final trip = DailyTrip.of(
      journey([walk(DateTime.utc(2026, 10, 7, 7), 300), transit(DateTime.utc(2026, 10, 7, 7, 5), 480)]),
      const JourneyRequest(
        from: JourneyPlace.point(name: '10 Rue de Rivoli', lat: 48.8555, lon: 2.3604),
        to: JourneyPlace.point(name: 'Bureau', lat: 48.8484, lon: 2.3959),
      ),
      now: DateTime.utc(2026, 10, 7, 7),
    );
    final store = MemoryStore({
      'favorites': [
        {'id': -1, 'kind': 'HOME', 'label': '10 Rue de Rivoli (Paris)', 'lat': 48.8555, 'lon': 2.3604},
        {'id': -2, 'kind': 'WORK', 'label': '5 Avenue du Trône (Paris)', 'lat': 48.8484, 'lon': 2.3959},
        // "+ Lieu", then a bookmark of "Départs autour" (a point of the map)
        {'id': -3, 'kind': 'PLACE', 'label': 'Piscine Pontoise', 'lat': 48.8495, 'lon': 2.3521},
        {'id': -4, 'kind': 'PLACE', 'label': 'Gare de Lyon', 'lat': 48.844, 'lon': 2.374, 'stopAreaId': 'IDFM:70002'},
        {'id': -5, 'kind': 'STOP', 'label': 'Nation', 'lat': nation.lat, 'lon': nation.lon, 'stopAreaId': nation.id, 'stop': nation.toJson()},
        {'id': -6, 'kind': 'LINE', 'line': rerA.toJson()},
      ],
      DailyTrips.key: [trip.toJson()],
    });
    await pumpApp(tester, standardBackend(), store: store);

    await openFavorites(tester);
    for (final text in [
      currentL10n.home,
      '10 Rue de Rivoli (Paris)',
      currentL10n.work,
      'Piscine Pontoise',
      'Gare de Lyon',
      'Nation',
      rerA.label,
      currentL10n.dailyTripName(currentL10n.home, currentL10n.work),
    ]) {
      await expectInFavorites(tester, text);
    }
    // Nothing rewritten on the way
    expect(store.values['favorites'], contains('Piscine Pontoise'));

    await closeApp(tester);
  });

  testWidgets('a place is renamed, its address changed, or taken out from "Mes favoris", "Annuler" putting it back',
      (tester) async {
    final store = MemoryStore({
      'favorites': [
        {'id': -1, 'kind': 'PLACE', 'label': 'Piscine', 'lat': 48.8495, 'lon': 2.3521},
        {'id': -2, 'kind': 'PLACE', 'label': 'Boulangerie', 'lat': 48.86, 'lon': 2.35},
      ],
    });
    await pumpApp(tester, standardBackend(), store: store);
    await openFavorites(tester);

    await tapOn(tester, find.byTooltip(currentL10n.favoriteOptions('Piscine')));
    await tapOn(tester, find.text(currentL10n.favoriteRename));
    // No name, nothing to rename to
    await tester.enterText(find.byType(TextField), ' ');
    await tester.pump();
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, currentL10n.favoriteRename)).onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'Piscine Pontoise');
    await tester.pump();
    await tapOn(tester, find.widgetWithText(TextButton, currentL10n.favoriteRename));
    expect(inFavorites('Piscine Pontoise'), findsOneWidget);
    // In its place: before the bakery
    expect(store.values['favorites']!.indexOf('Piscine Pontoise'), lessThan(store.values['favorites']!.indexOf('Boulangerie')));

    await tapOn(tester, find.byTooltip(currentL10n.favoriteOptions('Boulangerie')));
    await tapOn(tester, find.text(currentL10n.favoriteRemove));
    expect(find.text(currentL10n.favoriteRemovedNamed('Boulangerie')), findsOneWidget);
    expect(inFavorites('Boulangerie'), findsNothing);
    await tapOn(tester, find.text(currentL10n.undo));
    expect(inFavorites('Boulangerie'), findsOneWidget);

    await closeApp(tester);
  });
}
