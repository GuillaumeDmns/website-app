import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:website_app/features/bikes/bike_station_screen.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/platform/live_journey.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/features/follow/follow_widgets.dart';
import 'package:website_app/features/home_widget/android_widgets.dart';
import 'package:website_app/features/journey/journey_screen.dart';
import 'package:website_app/features/map_place/map_place_sheet.dart';
import 'package:website_app/features/lines/widgets/line_stop_tile.dart';
import 'package:website_app/features/stops/stop_screen.dart';
import 'package:website_app/l10n/l10n.dart';
import 'package:website_app/features/traffic/disruption_widgets.dart';
import 'package:website_app/features/traffic/traffic_screen.dart';

import 'package:website_app/features/stops/widgets/stop_line_chips.dart';

import '../support/fake_live_journey.dart';
import '../support/memory_store.dart';
import '../support/fake_backend.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// Browsing the network as a guest: home, search, stop, line, traffic, favorites
void main() {
  /// A line's header over its departures on a stop's page (its chip filters them)
  Finder headerOf(String lineId) => find.byWidgetPredicate((widget) => widget is StopLineHeader && widget.line.id == lineId);

  testWidgets('a departure of a stop followed from a long press, until stopped', (tester) async {
    final live = FakeLiveJourney();
    await pumpApp(tester, standardBackend(), overrides: [liveJourneyProvider.overrideWithValue(live)]);
    await tapOn(tester, find.text('Châtelet'));

    // The RER's train of the board
    await tester.longPress(find.text('UPAC'));
    await settle(tester);
    expect(find.text(currentL10n.followDepartureHint), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.followDeparture));

    // In the system's notification, and over the map with "Arrêter"
    expect(live.departures.single.title, 'RER A · Fontenay-sous-Bois');
    expect(live.departures.single.status, contains('voie A'));
    expect(find.byType(FollowBar), findsOneWidget);
    expect(find.text(currentL10n.followStop), findsOneWidget);

    await tapOn(tester, find.text(currentL10n.followStop));
    expect(find.text(currentL10n.followStop), findsNothing);
    expect(live.stops, greaterThan(0));
    await closeApp(tester);
  });

  testWidgets('from the nearby stop to its line, saved as a favorite', (tester) async {
    final backend = standardBackend();
    final store = await pumpApp(tester, backend);

    // The nearby stop card opens the stop
    await tapOn(tester, find.text('Châtelet'));
    expect(find.text(currentL10n.walkingConnections), findsOneWidget);
    expect(find.text('Les Halles'), findsOneWidget);
    // Elevator outages are grouped
    expect(find.textContaining('ascenseur en panne'), findsOneWidget);
    expect(backend.requestsTo('/api/v2/stops/IDFM:70001'), hasLength(1));
    // The bus 38 doesn't stop here now: its chip crossed, its card
    expect(find.descendant(of: find.byType(StopLineChips), matching: find.byIcon(Icons.block)), findsOneWidget);
    // The RER as a station's board: its mission, its platform
    expect(find.text('UPAC'), findsOneWidget);
    expect(find.text('Voie A'), findsOneWidget);

    // Today's service of its lines, from the schedule, folded: the last metro soon; a direction unfolds its frequencies
    await tapOn(tester, find.text(currentL10n.serviceHoursTitle));
    expect(find.text(currentL10n.lastDepartureIn('40\u00a0min')), findsOneWidget);
    expect(find.text(currentL10n.frequencyNow(currentL10n.frequencyEvery('4\u2060–\u20606\u00a0min'))), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.towards('Fontenay-sous-Bois')));
    expect(find.text(currentL10n.periodDaytime), findsOneWidget);

    // Its line, from its header over its departures (a departure opens its vehicle)
    await tapOn(tester, headerOf('C01371'));
    expect(find.text('Gare de Lyon'), findsWidgets);
    expect(find.textContaining('trafic interrompu'), findsWidgets);
    expect(find.textContaining(currentL10n.betweenStops('Châtelet', 'Nation')), findsOneWidget);
    expect(backend.requestsTo('/api/v2/lines/C01371/vehicles'), isNotEmpty);
    // The direction shown's service, counted at its busiest stop
    expect(find.text('${currentL10n.serviceHoursTitle} ${currentL10n.serviceCountedAt('Châtelet')}'), findsOneWidget);
    expect(find.text(currentL10n.lastDepartureIn('40\u00a0min')), findsOneWidget);

    // Saved on the device (guest), from the page's top (it opened scrolled to Châtelet in its stop list)
    tester.state<ScrollableState>(find.ancestor(of: find.byType(LineStopTile).first, matching: find.byType(Scrollable)).first)
        .position.jumpTo(0);
    await settle(tester);
    await tapOn(tester, find.byTooltip(currentL10n.favoriteAdd));
    expect(find.byTooltip(currentL10n.favoriteRemove), findsOneWidget);
    expect(store.values['favorites'], contains('C01371'));
    expect(backend.requestsTo('/api/v2/me/favorites'), isEmpty);

    // Back home: the favorite line is there
    await tapOn(tester, find.byTooltip(currentL10n.back));
    await tapOn(tester, find.byTooltip(currentL10n.back));
    expect(find.text(currentL10n.homeNearby), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(DraggableScrollableSheet),
        matching: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line.id == 'C01371'),
      ),
      findsWidgets,
    );

    await closeApp(tester);
  });

  testWidgets('searching a stop opens it and remembers it', (tester) async {
    final backend = standardBackend();
    final store = await pumpApp(tester, backend);

    await tapOn(tester, find.text(currentL10n.homeSearchHint));
    await tester.enterText(find.byType(TextField), 'chat');
    await settle(tester);
    expect(backend.requestsTo('/api/v2/search').last.queryParameters['q'], 'chat');
    // Where the user is, about 100 m: close places first
    expect(backend.requestsTo('/api/v2/search').last.queryParameters['lat'], '48.858');
    expect(backend.requestsTo('/api/v2/search').last.queryParameters['lon'], '2.347');
    expect(find.text('10 Rue de Rivoli (Paris)'), findsOneWidget);

    await tapOn(tester, find.text('Châtelet (Paris)'));
    expect(find.text(currentL10n.walkingConnections), findsOneWidget);
    expect(store.values['recent_searches'], contains('IDFM:70001'));

    await closeApp(tester);
  });

  testWidgets('a place found shows its kind, its street and how far it is, and leads there', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);

    await tapOn(tester, find.text(currentL10n.homeSearchHint));
    await tester.enterText(find.byType(TextField), 'pharmacie');
    await settle(tester);
    // From where the user is, about 10 m: an address only how far
    expect(find.byIcon(Icons.local_pharmacy_outlined), findsOneWidget);
    // In minutes on foot, as every distance of the app (audit H6)
    expect(find.text('Boulevard de Sébastopol\u00a0· ${currentL10n.minutesOnFoot(2)}'), findsOneWidget);
    expect(find.text(currentL10n.minutesOnFoot(6)), findsOneWidget);

    // Its page, the one of every place: its name and street, then the way there
    await tapOn(tester, find.text('Pharmacie des Halles (Paris 1er)'));
    expect(backend.requestsTo('/api/v2/journeys'), isEmpty);
    expect(find.text('Pharmacie des Halles'), findsOneWidget);
    expect(find.text('Boulevard de Sébastopol · Paris 1er'), findsOneWidget);
    for (final action in [currentL10n.leaveFromHere, currentL10n.departuresAround, currentL10n.savePlaceShort]) {
      expect(find.text(action), findsOneWidget);
    }
    await tapOn(tester, find.text(currentL10n.goThere));
    expect(backend.requestsTo('/api/v2/journeys').last.queryParameters['to'], '48.8597,2.347');

    await closeApp(tester);
  });

  testWidgets('the empty search offers the starred stops and lines; a stop found says its mode and how far it is',
      (tester) async {
    final backend = standardBackend();
    backend.get('/api/v2/me/favorites', [
      Favorite(id: 2, kind: FavoriteKind.stop, label: 'Gare de Lyon', stopAreaId: gareDeLyon.id, stop: gareDeLyon).toJson(),
      const Favorite(id: 3, kind: FavoriteKind.line, line: bus38).toJson(),
    ]);
    await pumpApp(tester, backend, refreshToken: 'refresh');

    await tapOn(tester, find.text(currentL10n.homeSearchHint));
    expect(find.widgetWithText(ListTile, 'Gare de Lyon'), findsOneWidget);
    expect(find.widgetWithText(ListTile, bus38.label), findsOneWidget);

    // Châtelet, its trains first: the train's pictogram, its lines then how far it is
    await tester.enterText(find.byType(TextField), 'chatelet');
    await settle(tester);
    final chatelet = find.widgetWithText(ListTile, 'Châtelet (Paris)');
    expect(find.descendant(of: chatelet, matching: find.byIcon(Icons.train)), findsOneWidget);
    expect(find.descendant(of: chatelet, matching: find.textContaining(RegExp(r'^\d+\smin à pied$'))), findsOneWidget);

    // A starred stop opens its page
    await tester.enterText(find.byType(TextField), '');
    await settle(tester);
    await tapOn(tester, find.widgetWithText(ListTile, 'Gare de Lyon'));
    expect(backend.requestsTo('/api/v2/stops/IDFM:70002'), isNotEmpty);

    await closeApp(tester);
  });

  testWidgets("a place's page: leaving from there asks the arrival at once; saved, it says so", (tester) async {
    final backend = standardBackend();
    backend.get('/api/v2/places/reverse',
        const PlaceResult(type: PlaceType.address, id: 'a', name: '15 Rue Cantin (Asnières-sur-Seine)', lat: 48.8590, lon: 2.3450).toJson());
    backend.post('/api/v2/me/favorites',
        const Favorite(id: 9, kind: FavoriteKind.place, label: '15 Rue Cantin (Asnières-sur-Seine)', lat: 48.8590, lon: 2.3450).toJson());
    await pumpApp(tester, backend);
    GoRouter.of(tester.element(find.byType(Scaffold).first)).push(Routes.place(48.8590, 2.3450));
    await settle(tester);
    expect(find.text('15 Rue Cantin'), findsOneWidget);

    await tapOn(tester, find.text(currentL10n.savePlaceShort));
    expect(find.text(currentL10n.placeAlreadySaved), findsOneWidget);

    // The departures around: the map framed on the point and the stops listed, not on the point alone
    await tapOn(tester, find.text(currentL10n.departuresAround));
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    final around = container.read(mapOverlaysProvider)[container.read(routerLocationProvider)]!;
    expect(around.fit, hasLength(2));
    await tapOn(tester, find.byTooltip(currentL10n.back).first);

    // The search of the arrival, over the journey from here
    await tapOn(tester, find.text(currentL10n.leaveFromHere));
    expect(find.text(currentL10n.searchPickHint(currentL10n.journeyTo)), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'chatelet');
    await settle(tester);
    await tapOn(tester, find.text('Châtelet (Paris)'));
    final request = backend.requestsTo('/api/v2/journeys').last.queryParameters;
    expect(request['from'], '48.859,2.345');
    expect(request['to'], 'IDFM:70001');

    await closeApp(tester);
  });

  testWidgets('a search without result says what can be searched, and the long press on the map', (tester) async {
    final backend = standardBackend()..on('GET', '/api/v2/search', (_) => FakeResponse(const SearchResult(places: [], lines: []).toJson()));
    await pumpApp(tester, backend);
    await tapOn(tester, find.text(currentL10n.homeSearchHint));
    await tester.enterText(find.byType(TextField), 'xyzzy');
    await settle(tester);

    expect(find.text(currentL10n.noResults), findsOneWidget);
    expect(find.text(currentL10n.noResultsHint), findsOneWidget);
    expect(find.text(currentL10n.noResultsMapHint), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('the traffic summary leads to the traffic of every line', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);

    // One line under the departures around: how many lines, the worst ones
    await scrollTo(tester, find.byType(TrafficSummaryCard));
    expect(find.descendant(of: find.byType(TrafficSummaryCard), matching: find.textContaining('perturbée')), findsOneWidget);
    await tapOn(tester, find.byType(TrafficSummaryCard));
    expect(find.textContaining('Trafic interrompu'), findsWidgets);
    // Bus lines under their own title, the ones around the user
    expect(find.textContaining('ligne de bus perturbée'), findsOneWidget);
    // The RER A in works: the works sign on its badge, not a severity dot, and said so to a screen reader (the
    // legend has the other one)
    await scrollTo(tester, find.byType(TrafficLegend));
    expect(find.byType(WorksSign), findsNWidgets(2));
    expect(find.ancestor(of: find.byType(WorksSign), matching: find.byWidgetPredicate(
        (widget) => widget is Tooltip && (widget.message ?? '').endsWith('travaux'))), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('a broken link to a place opens the home page, not a point in the ocean', (tester) async {
    await pumpApp(tester, standardBackend());
    final router = GoRouter.of(tester.element(find.text(currentL10n.homeSearchHint)));
    for (final link in ['/place?lat=abc&lon=2', '/place?lat=200&lon=2', '/around?name=Ici', '/bikes/123?lat=48.8']) {
      router.go(link);
      await settle(tester);
      expect(router.state.uri.path, Routes.home, reason: link);
    }
    router.go('/place?lat=48.86&lon=2.34');
    await settle(tester);
    expect(find.byType(MapPlaceScreen), findsOneWidget);
    // A journey to nowhere: its end is left to choose
    router.go('/journey?from=48.86,2.34&to=95.0,500.0');
    await settle(tester);
    expect(tester.takeException(), isNull);

    await closeApp(tester);
  });

  testWidgets('a place handed over by another app opens the journeys to it over the home page', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);
    final router = ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerProvider);

    // As Android gives the router the link the app is opened with
    await router.routeInformationProvider.didPushRouteInformation(RouteInformation(uri: Uri.parse('geo:48.8606,2.3376?q=Louvre')));
    await settle(tester);

    expect(find.text('Page Not Found'), findsNothing);
    expect(backend.requestsTo('/api/v2/journeys').last.queryParameters, containsPair('to', '48.8606,2.3376'));
    expect(find.text('Louvre'), findsWidgets);
    // Back: the home page
    router.pop();
    await settle(tester);
    expect(find.text(currentL10n.homeSearchHint), findsOneWidget);

    // A launcher shortcut, as Android gives its link to the router (path and query): the traffic, over the home page too
    await router.routeInformationProvider.didPushRouteInformation(RouteInformation(uri: Uri.parse('/traffic?launch=1')));
    await settle(tester);
    expect(find.byType(TrafficScreen), findsOneWidget);
    router.pop();
    await settle(tester);
    expect(find.byType(TrafficScreen), findsNothing);
    expect(find.text(currentL10n.homeSearchHint), findsOneWidget);
    await router.routeInformationProvider.didPushRouteInformation(
        RouteInformation(uri: Uri.parse('/journey?from=here&to=48.850000%2C2.350000&toName=Maison&launch=1')));
    await settle(tester);
    expect(backend.requestsTo('/api/v2/journeys').last.queryParameters, containsPair('to', '48.85,2.35'));
    router.pop();
    await settle(tester);

    // A link the app knows nothing of: the home page, not an error
    await router.routeInformationProvider.didPushRouteInformation(RouteInformation(uri: Uri.parse('geo:0,0')));
    await settle(tester);
    expect(find.text('Page Not Found'), findsNothing);
    expect(find.text(currentL10n.homeSearchHint), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('a journey opened from the launcher or another app is step-free for who chose it', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend, store: MemoryStore({
      'journey_preferences': {'wheelchair': true, 'walk': 'SLOW'},
    }));
    final router = GoRouter.of(tester.element(find.text(currentL10n.homeSearchHint)));
    Future<Map<String, dynamic>> open(String link) async {
      await router.routeInformationProvider.didPushRouteInformation(RouteInformation(uri: Uri.parse(link)));
      await settle(tester);
      final asked = backend.requestsTo('/api/v2/journeys').last.queryParameters;
      router.go(Routes.home);
      await settle(tester);
      return asked;
    }

    for (final link in ['/journey?from=here&to=48.850000%2C2.350000&toName=Maison&launch=1', 'geo:48.8606,2.3376?q=Louvre']) {
      final asked = await open(link);
      expect(asked['wheelchair'].toString(), 'true', reason: link);
      expect(asked, containsPair('walkingSpeed', 'SLOW'), reason: link);
    }
    // A link shared keeps its own options
    expect((await open('/journey?from=48.86,2.34&to=48.850000%2C2.350000&toName=Maison'))['wheelchair'].toString(), isNot('true'));

    await closeApp(tester);
  });

  testWidgets('a text handed over by another app is searched at once', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend, overrides: [initialLocationProvider.overrideWithValue('/search?q=Nation')]);

    expect(find.widgetWithText(TextField, 'Nation'), findsOneWidget);
    expect(backend.requestsTo('/api/v2/search').single.queryParameters, containsPair('q', 'Nation'));

    await closeApp(tester);
  });

  testWidgets('what is chosen there joins the recent searches, in place of none', (tester) async {
    final store = MemoryStore({
      'recent_searches': [
        for (final line in [metro1, rerA, bus38]) {'line': line.toJson()},
      ],
    });
    await pumpApp(tester, standardBackend(), store: store, overrides: [initialLocationProvider.overrideWithValue('/search?q=Nation')]);
    await tapOn(tester, find.text('Châtelet (Paris)'));

    expect(await store.readJson('recent_searches'), hasLength(4));

    await closeApp(tester);
  });

  testWidgets('without network, the last data stay with a notice', (tester) async {
    final backend = standardBackend();
    final store = await pumpApp(tester, backend);
    await closeApp(tester);

    backend.down = true;
    await pumpApp(tester, backend, store: store);

    expect(find.text('Nation'), findsWidgets);
    expect(find.textContaining(currentL10n.offlineSince('').split('{').first.trim()), findsOneWidget);

    // Raised, the sheet still says it (audit O1), and its blocks never say they are up to date
    await tester.drag(find.byType(DraggableScrollableSheet), const Offset(0, -3000));
    await settle(tester);
    expect(find.textContaining(currentL10n.offlineSince('').split('{').first.trim()), findsOneWidget);
    expect(find.text(currentL10n.updatedJustNow), findsNothing);

    await closeApp(tester);
  });

  testWidgets('started by a launcher shortcut or the quick settings tile, the app opens its page over the home page',
      (tester) async {
    // The link the app is started with (not one it gets while running): the session isn't read yet, as on a device,
    // whose storage takes a moment
    await pumpApp(tester, standardBackend(),
        store: _SlowStore(), overrides: [initialLocationProvider.overrideWithValue('/traffic?launch=1')]);

    expect(find.byType(TrafficScreen), findsOneWidget);

    final router = ProviderScope.containerOf(tester.element(find.byType(TrafficScreen))).read(routerProvider);
    router.pop();
    await settle(tester);
    expect(find.byType(TrafficScreen), findsNothing);
    expect(find.text(currentL10n.homeSearchHint), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('started by a widget tapped or a place of another app, the app opens it over the home page', (tester) async {
    addTearDown(tester.platformDispatcher.clearDefaultRouteNameTestValue);
    // The link Android started the app with, and what the app took from the widget's side (`initialWidgetLocation`)
    for (final (link, overrides, page) in [
      (
        'guillaumedamiens://stop?id=${chatelet.id}',
        [initialLocationProvider.overrideWithValue(launchLocation('/stops/${Uri.encodeComponent(chatelet.id)}'))],
        find.byType(StopScreen),
      ),
      ('guillaumedamiens://traffic', [initialLocationProvider.overrideWithValue(launchLocation(Routes.traffic))], find.byType(TrafficScreen)),
      ('geo:48.8606,2.3376?q=Louvre', <Override>[], find.byType(JourneyScreen)),
    ]) {
      tester.platformDispatcher.defaultRouteNameTestValue = link;
      await pumpApp(tester, standardBackend(), store: _SlowStore(), overrides: overrides);
      expect(page, findsOneWidget, reason: link);

      ProviderScope.containerOf(tester.element(page)).read(routerProvider).pop();
      await settle(tester);
      expect(page, findsNothing, reason: link);
      expect(find.text(currentL10n.homeSearchHint), findsOneWidget, reason: link);
      await closeApp(tester);
    }
  });

  testWidgets('the app speaks English when asked', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);

    // The language in the settings, a list of them (audit R1)
    await tapOn(tester, find.byTooltip(currentL10n.account));
    await tapOn(tester, find.text(currentL10n.settingsTitle));
    expect(tester.widget<RadioGroup<String>>(find.byType(RadioGroup<String>)).groupValue, 'fr');
    await tapOn(tester, find.text('English'));
    expect(find.text('Settings'), findsOneWidget);
    await tapOn(tester, find.byTooltip(currentL10n.back));

    expect(find.text('Nearby'), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('a long press on the map names the point and goes there', (tester) async {
    final backend = standardBackend();
    backend.get('/api/v2/places/reverse',
        const PlaceResult(type: PlaceType.address, id: 'address:1', name: '2 Rue Jean Lantier 75001 Paris', lat: 48.8584, lon: 2.347).toJson());
    await pumpApp(tester, backend);

    // Beside Châtelet's marker, in the middle of the map
    await tester.longPressAt(const Offset(80, 120));
    await settle(tester);

    expect(backend.requestsTo('/api/v2/places/reverse'), hasLength(1));
    // A page of the panel, not a sheet over the map: the map above framed on the point, its pin there
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    final location = container.read(routerLocationProvider);
    expect(Uri.parse(location).path, Routes.placePath);
    final overlay = container.read(mapOverlaysProvider)[location]!;
    expect(overlay.fit, hasLength(1));
    expect(overlay.pins.single.point, overlay.fit.single);
    expect(find.byType(BottomSheet), findsNothing);
    final sheet = find.byType(MapPlaceSheet);
    expect(find.descendant(of: sheet, matching: find.text('2 Rue Jean Lantier 75001 Paris')), findsOneWidget);
    await tapOn(tester, find.descendant(of: sheet, matching: find.text(currentL10n.goThere)));

    // The journey there, from the user's position; back, the point's page again
    expect(find.byType(MapPlaceSheet), findsNothing);
    expect(find.text('2 Rue Jean Lantier 75001 Paris'), findsWidgets);
    expect(backend.requestsTo('/api/v2/journeys').last.queryParameters['to'], startsWith('48.'));
    await tapOn(tester, find.byTooltip(currentL10n.back).first);
    expect(find.byType(MapPlaceScreen), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('a Vélib station opens as a page, like a stop: the map framed on it, its counts, "Y aller"', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);
    // The sheet raised, down to the stations around
    await tester.drag(find.text(currentL10n.homeSearchHint), const Offset(0, -700));
    await settle(tester);
    await tester.scrollUntilVisible(find.text('Châtelet - Rivoli'), 200, scrollable: find.byType(Scrollable).first);
    await tapOn(tester, find.text('Châtelet - Rivoli'));

    expect(find.byType(BikeStationScreen), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    final location = container.read(routerLocationProvider);
    expect(location, startsWith('${Routes.bikesPath}/'));
    expect(container.read(mapOverlaysProvider)[location]!.fit, hasLength(1));
    expect(find.text(currentL10n.goThere), findsOneWidget);
    // Back home
    await tapOn(tester, find.byTooltip(currentL10n.back));
    expect(find.byType(BikeStationScreen), findsNothing);

    await closeApp(tester);
  });

  testWidgets('a point of the map without address keeps a plain name', (tester) async {
    final backend = standardBackend();
    backend.get('/api/v2/places/reverse', {'status': 404, 'detail': 'Not found'}, status: 404);
    await pumpApp(tester, backend);

    // Beside Châtelet's marker, in the middle of the map
    await tester.longPressAt(const Offset(80, 120));
    await settle(tester);
    await tapOn(tester, find.descendant(of: find.byType(MapPlaceSheet), matching: find.text(currentL10n.departuresAround)));

    expect(find.text(currentL10n.pointOnMap), findsWidgets);
    expect(backend.requestsTo('/api/v2/nearby/departures'), isNotEmpty);

    await closeApp(tester);
  });
}

/// A device's storage: its answers take a moment
class _SlowStore extends MemoryStore {
  @override
  Future<Object?> readJson(String key) async {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    return super.readJson(key);
  }
}
