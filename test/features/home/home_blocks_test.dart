import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/daily_trips/daily_trips.dart';
import 'package:website_app/features/favorites/favorites_controller.dart';
import 'package:website_app/features/home/home_blocks.dart';
import 'package:website_app/features/journey/journey_request.dart';

import '../../support/fake_backend.dart';
import '../../support/memory_store.dart';
import '../../support/samples.dart';
import '../../support/test_container.dart';

void main() {
  Favorite stop(int id, StopAreaSummary summary) =>
      Favorite(id: id, kind: FavoriteKind.stop, label: summary.name, lat: summary.lat, lon: summary.lon, stopAreaId: summary.id, stop: summary);
  final home = Favorite(id: -10, kind: FavoriteKind.home, label: '10 Rue de Rivoli', lat: 48.86, lon: 2.34);
  final work = Favorite(id: -11, kind: FavoriteKind.work, label: 'Bureau', lat: nation.lat, lon: nation.lon);
  const line = Favorite(id: -12, kind: FavoriteKind.line, line: rerA);
  final trip = DailyTrip.of(
    journey([walk(DateTime.utc(2026, 10, 7, 7), 300), transit(DateTime.utc(2026, 10, 7, 7, 5), 480)]),
    const JourneyRequest(
      from: JourneyPlace.point(name: '10 Rue de Rivoli', lat: 48.86, lon: 2.34),
      to: JourneyPlace.point(name: 'Bureau', lat: 48.8484, lon: 2.3959),
    ),
    now: DateTime.utc(2026, 10, 7, 7),
  );
  List<String> ids(List<HomeBlock> blocks) => [for (final block in blocks) block.id];

  group('the first home page', () {
    test("a new user's: what is around, then the traffic", () {
      expect(ids(firstHomeLayout(const [], const []).blocks), ['around', 'traffic']);
      // Home and work alone are no page of their own: their trip is offered on top
      expect(ids(shownBlocks(firstHomeLayout([home, work], const []), [home, work], const [])), ['trips', 'around', 'traffic']);
    });

    test("an earlier version's user: the page they had, in blocks (trips, stops, traffic, around)", () {
      final favorites = [stop(-1, chatelet), line, stop(-2, nation)];
      final layout = firstHomeLayout(favorites, [trip]);
      expect(ids(layout.blocks), ['trips', 'stop:IDFM:70001', 'stop:IDFM:70003', 'traffic', 'around']);
      expect(ids(shownBlocks(layout, favorites, [trip])), ids(layout.blocks));
      expect(ids(firstHomeLayout([line], const []).blocks), ['traffic', 'around']);
    });
  });

  group('the favorites feed the blocks', () {
    const layout = HomeLayout(blocks: [AroundBlock(), TrafficBlock()]);

    test('a stop starred comes at the bottom, unstarred it goes, and comes back in its place', () {
      final moved = HomeLayout(blocks: const [StopBlock(stopId: 'IDFM:70001'), AroundBlock(), TrafficBlock()]);
      expect(ids(shownBlocks(layout, [stop(-1, chatelet)], const [])), ['around', 'traffic', 'stop:IDFM:70001']);
      expect(ids(shownBlocks(moved, const [], const [])), ['around', 'traffic']);
      expect(ids(shownBlocks(moved, [stop(-3, chatelet)], const [])), ['stop:IDFM:70001', 'around', 'traffic']);
    });

    test('the first trip saved brings the trips on top; a line the traffic; what the user took out stays out', () {
      expect(ids(shownBlocks(newHomeLayout, const [], [trip])), ['trips', 'around', 'traffic']);
      expect(ids(shownBlocks(const HomeLayout(blocks: [AroundBlock()]), const [line], const [])), ['around', 'traffic']);
      final hidden = HomeLayout(blocks: const [AroundBlock()], hidden: {'trips', 'traffic', 'stop:IDFM:70001'});
      expect(ids(shownBlocks(hidden, [line, stop(-1, chatelet), home, work], [trip])), ['around']);
    });

    test('kept as JSON, a stop with its lines and directions', () {
      const blocks = HomeLayout(blocks: [
        TripsBlock(),
        StopBlock(stopId: 'IDFM:71264', lineIds: {'C01740'}, destinations: {'Paris Saint-Lazare'}),
        StopBlock(stopId: 'IDFM:71264', blockId: 'stop:IDFM:71264#2'),
        TrafficBlock(),
        AroundBlock(),
      ], hidden: {'stop:IDFM:70001'});
      final read = HomeLayout.fromJson(blocks.toJson())!;
      expect(read.blocks, blocks.blocks);
      expect(read.hidden, {'stop:IDFM:70001'});
      final bus = read.blocks[1] as StopBlock;
      expect(bus.shows('C01740', 'Paris Saint-Lazare'), isTrue);
      expect(bus.shows('C01740', 'Versailles Rive Droite'), isFalse);
      expect(bus.shows('C01742', 'Paris Saint-Lazare'), isFalse);
      // A block this version doesn't know is left out, not the page
      expect(HomeLayout.fromJson({'blocks': [{'type': 'weather'}, {'type': 'around'}]})!.blocks, [const AroundBlock()]);
    });
  });

  group('HomeLayoutController', () {
    late FakeBackend backend;
    late MemoryStore store;

    setUp(() {
      backend = FakeBackend();
      store = MemoryStore();
    });

    test("written once from the user's favorites, then moved, taken out, added and put back, kept", () async {
      await store.writeJson('favorites', [stop(-1, chatelet).toJson(), stop(-2, nation).toJson()]);
      await store.writeJson(DailyTrips.key, [trip.toJson()]);
      final container = testContainer(backend, store: store);
      await sessionOf(container);
      final layout = await container.read(homeLayoutProvider.future);
      expect(ids(layout!.blocks), ['trips', 'stop:IDFM:70001', 'stop:IDFM:70003', 'traffic', 'around']);
      expect(HomeLayout.fromJson(await store.readJson(HomeLayoutController.key))!.blocks, layout.blocks);

      final controller = container.read(homeLayoutProvider.notifier);
      await controller.move(4, 0);
      expect(ids(container.read(homeBlocksProvider)), ['around', 'trips', 'stop:IDFM:70001', 'stop:IDFM:70003', 'traffic']);
      final before = controller.current;
      await controller.remove(const StopBlock(stopId: 'IDFM:70001'));
      await controller.remove(const TrafficBlock());
      expect(ids(container.read(homeBlocksProvider)), ['around', 'trips', 'stop:IDFM:70003']);
      await controller.add(const StopBlock(stopId: 'IDFM:70003', lineIds: {'C01371'}));
      expect(ids(container.read(homeBlocksProvider)).last, startsWith('stop:IDFM:70003#'));

      final kept = HomeLayout.fromJson(await store.readJson(HomeLayoutController.key))!;
      expect(kept.hidden, {'stop:IDFM:70001', 'traffic'});
      expect(kept.blocks, hasLength(4));

      await controller.restore(before);
      expect(ids(container.read(homeBlocksProvider)), ['around', 'trips', 'stop:IDFM:70001', 'stop:IDFM:70003', 'traffic']);
      // A star given again brings its block back at the bottom
      await controller.remove(const StopBlock(stopId: 'IDFM:70001'));
      await controller.starred('stop:IDFM:70001');
      expect(ids(container.read(homeBlocksProvider)).last, 'stop:IDFM:70001');
    });

    test('a star given before it is read brings back what the user had taken out', () async {
      final store = MemoryStore({
        'home_blocks': const HomeLayout(blocks: [AroundBlock()], hidden: {'trips', 'traffic'}).toJson(),
      });
      final container = testContainer(backend, store: store);
      await sessionOf(container);
      await container.read(homeLayoutProvider.notifier).starred('trips');

      final layout = HomeLayout.fromJson(await store.readJson('home_blocks'))!;
      expect(ids(layout.blocks), ['around']);
      expect(layout.hidden, {'traffic'});
    });

    test('a stored page is read as it is, whatever the favorites', () async {
      await store.writeJson(HomeLayoutController.key, const HomeLayout(blocks: [TrafficBlock()]).toJson());
      await store.writeJson('favorites', [stop(-1, chatelet).toJson()]);
      final container = testContainer(backend, store: store);
      await sessionOf(container);

      expect(ids((await container.read(homeLayoutProvider.future))!.blocks), ['traffic']);
      await container.read(favoritesProvider.future);
      expect(ids(container.read(homeBlocksProvider)), ['traffic', 'stop:IDFM:70001']);
    });
  });
}
