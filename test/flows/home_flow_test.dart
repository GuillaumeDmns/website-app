import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/features/bikes/bike_widgets.dart';
import 'package:website_app/features/stops/widgets/stop_departures_card.dart';
import 'package:website_app/core/widgets/skeleton.dart';
import 'package:website_app/features/home/home_blocks.dart';
import 'package:website_app/features/home/home_block_widgets.dart';
import 'package:website_app/core/utils/mode_kind.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/traffic/traffic_screen.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/app/routes.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/location/location_providers.dart';
import 'package:website_app/core/map/map_view.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/core/widgets/ui.dart';
import 'package:website_app/features/daily_trips/daily_trip_widgets.dart';
import 'package:website_app/features/daily_trips/daily_trips.dart';
import 'package:website_app/features/favorites/favorite_widgets.dart';
import 'package:website_app/features/home/home_screen.dart';
import 'package:website_app/features/home/map_stops.dart';
import 'package:website_app/features/home/nearby_departures.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/fake_backend.dart';
import '../support/memory_store.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// The whole app, tapped through like a user (the backend is faked)
void main() {
  testWidgets('a new guest sees the departures around them', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);

    expect(find.text(currentL10n.homeNearby), findsOneWidget);
    expect(find.text('Châtelet'), findsWidgets);
    expect(find.text('Nation'), findsWidgets);
    expect(backend.requestsTo('/api/auth/guest'), hasLength(1));
    expect(backend.requestsTo('/api/v2/nearby/departures').first.headers['Authorization'], 'Bearer guest-token');

    await closeApp(tester);
  });

  testWidgets('the kinds over the map and the place pills are touched on a 48 dp band, around their own size', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));

    for (final pill in [
      find.ancestor(of: find.text(currentL10n.home), matching: find.byType(TapTarget)),
      find.ancestor(of: find.text(currentL10n.favoritesShort), matching: find.byType(TapTarget)),
    ]) {
      expect(tester.getSize(pill.first).height, greaterThanOrEqualTo(minTapTarget));
    }
    // A kind's chip is touched on 48 dp too, but over the chip only: a tap just above the chip drawn still chooses it,
    // one just under it is the map's (a marker there)
    final bus = find.descendant(of: find.byType(MapKindChips), matching: find.byType(FilterChip)).at(ModeKind.bus.index);
    final band = find.ancestor(of: bus, matching: find.byType(GestureDetector)).first;
    expect(tester.getSize(band).height, greaterThanOrEqualTo(minTapTarget));
    final drawn = tester.getRect(bus);
    expect(tester.getRect(band).bottom, drawn.bottom);
    await tester.tapAt(Offset(drawn.center.dx, drawn.top - 10));
    await settle(tester);
    expect(container.read(mapHiddenKindsProvider), {ModeKind.bus});
    await tester.tapAt(Offset(drawn.center.dx, drawn.bottom + 6));
    await settle(tester);
    expect(container.read(mapHiddenKindsProvider), {ModeKind.bus});

    await closeApp(tester);
  });

  testWidgets('the kinds hidden over the map leave their departures out, Vélib included, the last one shown staying',
      (tester) async {
    final backend = standardBackend();
    final store = MemoryStore();
    await pumpApp(tester, backend, store: store);
    Finder chip(ModeKind kind) => find.descendant(of: find.byType(MapKindChips), matching: find.text(kind.label));
    // In the nearby cards (the traffic card shows disrupted lines too)
    Finder badgeOf(String lineId) => find.descendant(
          of: find.byType(NearbyDeparturesList),
          matching: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line.id == lineId),
        );

    expect(badgeOf('C02000'), findsWidgets);
    expect(badgeOf('C01371'), findsWidgets);

    // The metro and the trains hidden: the bus left
    await tapOn(tester, chip(ModeKind.metro));
    await tapOn(tester, chip(ModeKind.train));
    expect(badgeOf('C02000'), findsOneWidget);
    expect(badgeOf('C01371'), findsNothing);
    // Said in words under "À proximité", the chips being over the map
    expect(find.text(currentL10n.mapKindsHidden(2, 'Métro et RER · Train')), findsOneWidget);
    // Kept on the device
    expect(await store.readJson('map_hidden_kinds'), ['metro', 'train']);

    // Every transport hidden: Vélib alone
    await tapOn(tester, chip(ModeKind.tram));
    await tapOn(tester, chip(ModeKind.bus));
    expect(find.byType(NearbyDeparturesList), findsNothing);
    expect(find.text('Châtelet - Rivoli'), findsOneWidget);
    // The last one shown stays
    await tapOn(tester, chip(ModeKind.bikes));
    expect(find.text('Châtelet - Rivoli'), findsOneWidget);
    // On the map, close only: further out they pile up
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    final bikePins = [
      for (final pin in container.read(mapOverlaysProvider)[container.read(routerLocationProvider)]!.pins)
        if (pin.label!.startsWith('Châtelet - Rivoli')) pin,
    ];
    expect([for (final pin in bikePins) pin.zoom], [PinZoom.close]);

    // "Tout afficher" shows them all in the list only: the map keeps its choice
    expect(find.text(currentL10n.mapKindsHidden(4, 'Métro, RER · Train, tram et bus')), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.mapKindsShowAll));
    expect(badgeOf('C01371'), findsWidgets);
    expect(container.read(mapHiddenKindsProvider), {ModeKind.metro, ModeKind.train, ModeKind.tram, ModeKind.bus});
    expect(await store.readJson('map_hidden_kinds'), ['metro', 'train', 'tram', 'bus']);
    expect(find.text(currentL10n.mapKindsHiddenOnMap(4, 'Métro, RER · Train, tram et bus')), findsOneWidget);
    // and back
    await tapOn(tester, find.text(currentL10n.mapKindsHideHere));
    expect(find.byType(NearbyDeparturesList), findsNothing);
    // Shown all in the list again, then a chip touched: the list follows the map again
    await tapOn(tester, find.text(currentL10n.mapKindsShowAll));
    await tapOn(tester, chip(ModeKind.bus));
    expect(badgeOf('C02000'), findsWidgets);
    expect(badgeOf('C01371'), findsNothing);
    expect(find.text(currentL10n.mapKindsHidden(3, 'Métro, RER · Train et tram')), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets("the home map has the network's stations from further out, asked once", (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    final pins = container.read(mapOverlaysProvider)[container.read(routerLocationProvider)]!.pins;
    expect([for (final pin in pins) if (pin.zoom == PinZoom.station || pin.zoom == PinZoom.metroStation) pin.label], ['Châtelet', 'Gare de Lyon', 'Nation']);
    // Leaving and coming back asks nothing more
    await tapOn(tester, find.text('Châtelet').first);
    await tapOn(tester, find.byTooltip(currentL10n.back).first);
    expect(backend.requestsTo('/api/v2/stations'), hasLength(1));

    await closeApp(tester);
  });

  testWidgets('a long press on a stop around opens the menu of every favorite, which saves it', (tester) async {
    final store = await pumpApp(tester, standardBackend());

    await tester.longPress(find.descendant(of: find.byType(NearbyDeparturesList), matching: find.text('Châtelet')).first);
    await settle(tester);
    // A menu, never a toggle without a word
    expect(store.values['favorites'], isNull);
    await tapOn(tester, find.text(currentL10n.favoriteAdd));

    expect(find.text(currentL10n.favoriteAddedNamed('Châtelet')), findsOneWidget);
    expect(store.values['favorites'], contains('IDFM:70001'));

    await closeApp(tester);
  });

  testWidgets('a long press on a saved stop around takes it out, "Annuler" puts it back', (tester) async {
    final store = await pumpApp(tester, standardBackend());
    final card = find.descendant(of: find.byType(NearbyDeparturesList), matching: find.text('Châtelet'));

    await tester.longPress(card.first);
    await settle(tester);
    await tapOn(tester, find.text(currentL10n.favoriteAdd));
    expect(store.values['favorites'], contains('IDFM:70001'));

    // Now in its block, no more around (audit H4); taken out from the same menu, put back in one tap
    expect(card, findsNothing);
    final block = find.descendant(of: find.byType(StopBlocksView), matching: find.text('Châtelet'));
    await scrollTo(tester, block);
    await tester.longPress(block.first);
    await settle(tester);
    await tapOn(tester, find.text(currentL10n.favoriteRemove));
    expect(find.text(currentL10n.favoriteRemovedNamed('Châtelet')), findsOneWidget);
    expect(store.values['favorites'], isNot(contains('IDFM:70001')));
    await tapOn(tester, find.text(currentL10n.undo));
    expect(store.values['favorites'], contains('IDFM:70001'));

    await closeApp(tester);
  });

  testWidgets("a stop in a block is not repeated around; a block of one line leaves the stop's others around (H4)",
      (tester) async {
    final starred = Favorite(id: -1, kind: FavoriteKind.stop, label: 'Châtelet', lat: chatelet.lat, lon: chatelet.lon, stopAreaId: chatelet.id, stop: chatelet);
    Finder around(String text) => find.descendant(of: find.byType(NearbyDeparturesList), matching: find.text(text));
    Finder aroundBadge(String lineId) => find.descendant(
        of: find.byType(NearbyDeparturesList), matching: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line.id == lineId));

    await pumpApp(tester, standardBackend(), store: MemoryStore({'favorites': [starred.toJson()]}));
    await scrollTo(tester, find.byType(NearbyDeparturesList));
    expect(around('Châtelet'), findsNothing);
    // Châtelet the only stop around: said, rather than an empty list
    expect(find.text(currentL10n.nearbyAllSaved), findsOneWidget);
    // How fresh "Mes arrêts" is, as every block of real time
    expect(find.descendant(of: find.byType(StopBlocksView), matching: find.byType(UpdatedAgo<StopDepartures>)), findsOneWidget);
    await closeApp(tester);

    // Its block keeps the métro 1 alone: the RER and the bus of Châtelet stay around
    await pumpApp(tester, standardBackend(), store: MemoryStore({
      'favorites': [starred.toJson()],
      HomeLayoutController.key: HomeLayout(blocks: [StopBlock(stopId: chatelet.id, lineIds: {metro1.id}), const AroundBlock()]).toJson(),
    }));
    await scrollTo(tester, find.byType(NearbyDeparturesList));
    expect(around('Châtelet'), findsOneWidget);
    expect(aroundBadge(rerA.id), findsWidgets);
    expect(find.descendant(of: find.ancestor(of: around('Châtelet'), matching: find.byType(StopDeparturesCard)), matching: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line.id == metro1.id)), findsNothing);
    await closeApp(tester);
  });

  testWidgets('a Vélib station around says how far in minutes on foot, as the stops do (H6)', (tester) async {
    await pumpApp(tester, standardBackend());
    final station = find.ancestor(of: find.text('Châtelet - Rivoli'), matching: find.byType(BikeStationTile));
    await scrollTo(tester, station);
    expect(find.descendant(of: station, matching: find.byType(WalkingDistance)), findsOneWidget);
    expect(find.descendant(of: station, matching: find.text(currentL10n.minutesShort(2))), findsOneWidget);
    expect(find.descendant(of: station, matching: find.text('99\u00a0m')), findsNothing);
    await closeApp(tester);
  });

  final work = Favorite(id: -1, kind: FavoriteKind.work, label: 'Bureau', lat: nation.lat, lon: nation.lon);

  testWidgets('the work pill searches from where the user is, not from where the trip saved there starts', (tester) async {
    final saved = DateTime.utc(2026, 10, 7, 7);
    final trip = DailyTrip.of(
      journey([walk(saved, 300), transit(saved.add(const Duration(minutes: 5)), 480)]),
      const JourneyRequest(
        from: JourneyPlace.point(name: '10 Rue de Rivoli', lat: 48.86, lon: 2.34),
        to: JourneyPlace.point(name: 'Bureau', lat: 48.8484, lon: 2.3959),
      ),
      now: saved,
    );
    final backend = standardBackend();
    await pumpApp(tester, backend, store: MemoryStore({'favorites': [work.toJson()], DailyTrips.key: [trip.toJson()]}));

    final pill = find.descendant(of: find.byType(FavoriteShortcuts), matching: find.text(currentL10n.work));
    expect(pill, findsOneWidget);

    // From here, not from Rue de Rivoli; the start can be changed
    await tapOn(tester, pill);
    final search = backend.requestsTo('/api/v2/journeys').single;
    expect(search.queryParameters['from'], '${userPosition.latitude},${userPosition.longitude}');
    expect(search.queryParameters['to'], '${work.lat},${work.lon}');
    expect(find.text(currentL10n.myLocation), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('in the morning, the trip to work is the first card: when to leave and GO', (tester) async {
    final morning = todayAt(8);
    final saved = DateTime.utc(2026, 10, 7, 7);
    final trip = DailyTrip.of(
      journey([walk(saved, 300), transit(saved.add(const Duration(minutes: 5)), 480)]),
      const JourneyRequest(
        from: JourneyPlace.point(name: '10 Rue de Rivoli', lat: 48.86, lon: 2.34),
        to: JourneyPlace.point(name: 'Bureau', lat: 48.8484, lon: 2.3959),
      ),
      now: saved,
    );
    await pumpApp(tester, standardBackend(),
        store: MemoryStore({'favorites': [work.toJson()], DailyTrips.key: [trip.toJson()]}),
        overrides: [nowProvider.overrideWith((ref) => Stream.value(morning))]);

    // The suggestion and the trip are one card; not repeated under "Mes trajets"
    final card = find.ancestor(of: find.text(currentL10n.homeSuggestWork), matching: find.byType(DailyTripCard));
    expect(card, findsOneWidget);
    expect(find.descendant(of: card, matching: find.widgetWithText(FilledButton, currentL10n.go)), findsOneWidget);
    expect(find.byType(DailyTripCard), findsOneWidget);
    expect(find.text(currentL10n.dailyTripsTitle), findsNothing);

    await closeApp(tester);
  });

  testWidgets("the clock's ticks rebuild the suggestion, not the page and its map pins", (tester) async {
    final clock = StreamController<DateTime>.broadcast();
    addTearDown(clock.close);
    await pumpApp(tester, standardBackend(),
        store: MemoryStore({'favorites': [work.toJson()]}), overrides: [nowProvider.overrideWith((ref) => clock.stream)]);
    clock.add(todayAt(8));
    await settle(tester);

    var pageBuilds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      if (element.widget is HomeScreen) {
        pageBuilds++;
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    for (var tick = 1; tick <= 3; tick++) {
      clock.add(todayAt(8, tick));
      await tester.pump();
    }
    expect(pageBuilds, 0);

    await closeApp(tester);
  });

  testWidgets('in the morning without a daily trip, no "Aller au travail" chip: the Travail pill does it', (tester) async {
    final morning = todayAt(8);
    await pumpApp(tester, standardBackend(),
        store: MemoryStore({'favorites': [work.toJson()]}), overrides: [nowProvider.overrideWith((ref) => Stream.value(morning))]);

    expect(find.descendant(of: find.byType(FavoriteShortcuts), matching: find.text(currentL10n.work)), findsOneWidget);
    expect(find.text(currentL10n.homeSuggestWork), findsNothing);

    await closeApp(tester);
  });

  testWidgets('my lines tell their traffic in the block "Trafic", the network after them (H5)', (tester) async {
    await pumpApp(tester, standardBackend(), store: MemoryStore({
      'favorites': [
        Favorite(id: -5, kind: FavoriteKind.line, line: metro1).toJson(),
        Favorite(id: -6, kind: FavoriteKind.line, line: rerA).toJson(),
      ],
    }));

    await tester.dragUntilVisible(find.byType(TrafficBlockView), find.byType(CustomScrollView), const Offset(0, -200));
    await settle(tester);
    // The métro 1 is interrupted in the standard backend's traffic, the RER A runs normally
    expect(find.text(currentL10n.severityBlocking), findsOneWidget);
    expect(find.text(currentL10n.severityNormal), findsOneWidget);
    // In the block "Trafic", the network's count after them, not under a "Mes lignes" title (audit H5)
    final block = find.byType(TrafficBlockView);
    expect(find.descendant(of: block, matching: find.text(currentL10n.blockTraffic)), findsOneWidget);
    expect(find.text(currentL10n.myLines), findsNothing);
    expect(find.descendant(of: block, matching: find.byType(TrafficSummaryCard)), findsOneWidget);
    expect(
      tester.getTopLeft(find.descendant(of: block, matching: find.byType(TrafficSummaryCard))).dy,
      greaterThan(tester.getTopLeft(find.text(currentL10n.severityNormal)).dy),
    );

    await closeApp(tester);
  });

  testWidgets('a line of mine in works says "Travaux", as the traffic page and the widget do', (tester) async {
    await pumpApp(
      tester,
      standardBackend()
        ..get('/api/v2/traffic', [
          const LineTraffic(line: rerA, severity: DisruptionSeverity.disrupted, works: true, titles: ['RER A : travaux']).toJson(),
        ]),
      store: MemoryStore({
        'favorites': [Favorite(id: -6, kind: FavoriteKind.line, line: rerA).toJson()],
      }),
    );
    final block = find.byType(TrafficBlockView);
    await tester.dragUntilVisible(block, find.byType(CustomScrollView), const Offset(0, -200));
    await settle(tester);
    expect(find.descendant(of: block, matching: find.text(currentL10n.severityWorks)), findsOneWidget);
    expect(find.descendant(of: block, matching: find.text(currentL10n.severityDisrupted)), findsNothing);

    await closeApp(tester);
  });

  testWidgets('the kinds are over the map of the home page only, the ones hidden before shown hidden again', (tester) async {
    final store = MemoryStore({'map_hidden_kinds': ['bus']});
    await pumpApp(tester, standardBackend(), store: store);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));

    expect(find.byType(MapKindChips), findsOneWidget);
    expect(container.read(mapHiddenKindsProvider), {ModeKind.bus});
    // Not over another page's map
    await tapOn(tester, find.text('Châtelet'));
    expect(find.text(currentL10n.walkingConnections), findsOneWidget);
    expect(find.byType(MapKindChips), findsNothing);

    await closeApp(tester);
  });

  testWidgets('what the user saved comes first, the traffic then the departures around last', (tester) async {
    final store = MemoryStore({
      'favorites': [
        Favorite(id: -1, kind: FavoriteKind.stop, label: 'Nation', stopAreaId: nation.id, stop: nation).toJson(),
      ],
    });
    await pumpApp(tester, standardBackend(), store: store);

    double top(Finder finder) => tester.getTopLeft(finder.first).dy;
    expect(top(find.text(currentL10n.myStops)), lessThan(top(find.byType(TrafficSummaryCard))));
    await scrollTo(tester, find.text(currentL10n.homeNearby));
    expect(top(find.byType(TrafficSummaryCard, skipOffstage: false)), lessThan(top(find.text(currentL10n.homeNearby))));
    expect(top(find.text(currentL10n.homeNearby)), lessThan(top(find.byType(NearbyDeparturesList, skipOffstage: false))));

    await closeApp(tester);
  });

  testWidgets("a stop opened keeps its marker with its lines, and the stops around theirs", (tester) async {
    final backend = standardBackend();
    const hotelDeVille = StopAreaSummary(id: 'IDFM:70010', name: 'Hôtel de Ville', lat: 48.8592, lon: 2.3486, lines: [bus38]);
    backend.on('GET', '/api/v2/stops', (_) => FakeResponse([chatelet.toJson(), hotelDeVille.toJson()]));
    backend.get('/api/v2/stops/IDFM:70010', StopAreaDetail(id: hotelDeVille.id, name: hotelDeVille.name, lat: hotelDeVille.lat, lon: hotelDeVille.lon, lines: const [bus38]).toJson());
    await pumpApp(tester, backend);

    await tapOn(tester, find.text('Châtelet'));
    expect(find.text(currentL10n.walkingConnections), findsOneWidget);
    // The marker with its lines, not a plain pin; its own opens nothing
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    List<MapPin> pins() => container.read(mapOverlaysProvider)[container.read(routerLocationProvider)]!.pins;
    final own = pins().singleWhere((pin) => pin.child is StopMarker && pin.label == 'Châtelet');
    expect((own.child! as StopMarker).lines, [rerA, metro1, bus38]);
    expect(own.onTap, isNull);
    expect(pins().where((pin) => pin.icon == Icons.directions_transit), isEmpty);

    // Another stop's marker: its page instead of this one, going back leaves the stops
    pins().singleWhere((pin) => pin.child is StopMarker && pin.label == 'Hôtel de Ville').onTap!();
    await settle(tester);
    expect(container.read(routerLocationProvider), Routes.stop(hotelDeVille.id));
    await tapOn(tester, find.byTooltip(currentL10n.back));
    expect(container.read(routerLocationProvider), Routes.home);

    await closeApp(tester);
  });

  testWidgets('close enough, the stops of the part of the map shown have their markers; a tap opens one', (tester) async {
    final backend = standardBackend();
    // A stop the map shows, further than the departures listed around
    const hotelDeVille = StopAreaSummary(id: 'IDFM:70010', name: 'Hôtel de Ville', lat: 48.8592, lon: 2.3486, lines: [bus38]);
    backend.on('GET', '/api/v2/stops', (_) => FakeResponse([chatelet.toJson(), hotelDeVille.toJson()]));
    await pumpApp(tester, backend);

    // The box of the part of the map shown, from the GTFS
    final request = backend.requestsTo('/api/v2/stops').last.queryParameters;
    expect(request['minLat'] as double, lessThan(48.8584));
    expect(request['maxLat'] as double, greaterThan(48.8584));
    expect(request['minLon'] as double, lessThan(2.347));
    expect(request['maxLon'] as double, greaterThan(2.347));
    expect(request['limit'], mapStopsLimit);
    // One marker per stop with its lines: Châtelet once, though listed around too
    StopMarker marker(Element element) => element.widget as StopMarker;
    expect([for (final element in find.byType(StopMarker).evaluate()) marker(element).lines.length]..sort(), [1, 3]);

    // Further out, too far for the departures around: no marker left, not even theirs
    final container = ProviderScope.containerOf(tester.element(find.byType(StopMarker).first));
    final far = mapViewOf(const LatLng(48.8584, 2.347), 12, const Size(412, 915), tileSize: 256);
    container.read(mapViewProvider.notifier).update(far);
    await settle(tester);
    // The sheet went down, and the tests' map, whose camera hasn't moved, gave its own view again
    container.read(mapViewProvider.notifier).update(far);
    await settle(tester);
    expect(find.byType(StopMarker), findsNothing);

    // Closer again, a tap: the stop's page
    container.read(mapViewProvider.notifier).update(mapViewOf(const LatLng(48.8584, 2.347), 16, const Size(412, 915), tileSize: 256));
    await settle(tester);
    // Châtelet's
    await tester.tap(find.byWidgetPredicate((widget) => widget is StopMarker && widget.lines.length == 3));
    await settle(tester);
    expect(find.text(currentL10n.walkingConnections), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('the kinds hidden: the stops of the others only on the map, with their lines', (tester) async {
    await pumpApp(tester, standardBackend(), store: MemoryStore({'map_hidden_kinds': ['metro', 'train', 'tram']}));

    expect([for (final element in find.byType(StopMarker).evaluate()) (element.widget as StopMarker).lines], [
      [bus38],
    ]);

    await closeApp(tester);
  });
}
