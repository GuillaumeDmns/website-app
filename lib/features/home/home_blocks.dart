import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/models.dart';
import '../../core/storage/local_store.dart';
import '../auth/auth_controller.dart';
import '../daily_trips/daily_trips.dart';
import '../favorites/favorites_controller.dart';

/// A block of the home page (decided on 5/12, audit Q7): stacked under the search and the places' pills, added,
/// removed and moved by the user ([HomeLayoutController]); the favorites feed them (Q4).
@immutable
sealed class HomeBlock {
  const HomeBlock();

  /// Unique on the page (the key of its row while it is moved)
  String get id;

  /// What the user took out stays out ([HomeLayout.hidden]): the same for every block of one thing
  String get hideKey => id;

  Map<String, dynamic> toJson();

  static HomeBlock? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) {
      return null;
    }
    return switch (json['type']) {
      'around' => const AroundBlock(),
      'trips' => const TripsBlock(),
      'traffic' => const TrafficBlock(),
      'stop' when json['stop'] is String => StopBlock(
          stopId: json['stop'] as String,
          blockId: json['id'] is String ? json['id'] as String : null,
          lineIds: (json['lines'] as List?)?.whereType<String>().toSet(),
          destinations: (json['to'] as List?)?.whereType<String>().toSet(),
        ),
      _ => null,
    };
  }

  @override
  bool operator ==(Object other) => other is HomeBlock && jsonEncode(other.toJson()) == jsonEncode(toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

/// "À proximité": the departures and Vélib stations around the user (the map's middle without a position)
class AroundBlock extends HomeBlock {
  const AroundBlock();

  @override
  String get id => 'around';

  @override
  Map<String, dynamic> toJson() => {'type': 'around'};
}

/// The daily trips, when to leave for each
class TripsBlock extends HomeBlock {
  const TripsBlock();

  @override
  String get id => 'trips';

  @override
  Map<String, dynamic> toJson() => {'type': 'trips'};
}

/// The traffic of the user's lines, then of the network
class TrafficBlock extends HomeBlock {
  const TrafficBlock();

  @override
  String get id => 'traffic';

  @override
  Map<String, dynamic> toJson() => {'type': 'traffic'};
}

/// The next departures of a starred stop, of some of its lines ([lineIds], all when null) towards some of their
/// destinations ([destinations], all when null)
class StopBlock extends HomeBlock {
  const StopBlock({required this.stopId, this.blockId, this.lineIds, this.destinations});

  final String stopId;
  /// Its own id, a second block of the same stop's; null for the first
  final String? blockId;
  final Set<String>? lineIds;
  final Set<String>? destinations;

  /// The first block of a stop is named after it; another one of the same stop (another line) has its own
  @override
  String get id => blockId ?? 'stop:$stopId';

  @override
  String get hideKey => 'stop:$stopId';

  /// Whether the block shows [line]'s departures towards [destination]
  bool shows(String lineId, String destination) =>
      (lineIds == null || lineIds!.contains(lineId)) && (destinations == null || destinations!.contains(destination));

  StopBlock filtered({required Set<String>? lineIds, required Set<String>? destinations}) =>
      StopBlock(stopId: stopId, blockId: blockId, lineIds: lineIds, destinations: destinations);

  @override
  Map<String, dynamic> toJson() => {
        'type': 'stop',
        'stop': stopId,
        'id': ?blockId,
        if (lineIds != null) 'lines': [...lineIds!],
        if (destinations != null) 'to': [...destinations!],
      };
}

/// The blocks as the user left them, and what they took out (never put back by itself)
@immutable
class HomeLayout {
  const HomeLayout({required this.blocks, this.hidden = const {}});

  final List<HomeBlock> blocks;

  /// [HomeBlock.hideKey]s the user took out: a starred stop, the trips or the traffic, which come by themselves
  /// otherwise ([shownBlocks])
  final Set<String> hidden;

  Map<String, dynamic> toJson() => {
        'blocks': [for (final block in blocks) block.toJson()],
        'hidden': [...hidden],
      };

  static HomeLayout? fromJson(Object? json) {
    if (json is! Map<String, dynamic> || json['blocks'] is! List) {
      return null;
    }
    return HomeLayout(
      blocks: [for (final block in json['blocks'] as List) ?HomeBlock.fromJson(block)],
      hidden: {...?(json['hidden'] as List?)?.whereType<String>()},
    );
  }
}

/// A new user's home page: what is around, then the traffic (owner's choice of 9/12); the trips come with the first
/// one saved, a stop with its star
const newHomeLayout = HomeLayout(blocks: [AroundBlock(), TrafficBlock()]);

/// The home page the first time this version opens it: a new user's ([newHomeLayout]); for a user of an earlier
/// version, the page they had, in blocks: their trips, their stops, the traffic, what is around
HomeLayout firstHomeLayout(List<Favorite> favorites, List<DailyTrip> trips) {
  final stops = _starredStops(favorites);
  final lines = favorites.any((favorite) => favorite.kind == FavoriteKind.line);
  if (stops.isEmpty && trips.isEmpty && !lines) {
    return newHomeLayout;
  }
  return HomeLayout(blocks: [
    if (trips.isNotEmpty) const TripsBlock(),
    for (final stop in stops) StopBlock(stopId: stop),
    const TrafficBlock(),
    const AroundBlock(),
  ]);
}

List<String> _starredStops(List<Favorite> favorites) => [
      for (final favorite in favorites)
        if (favorite.kind == FavoriteKind.stop && favorite.stopAreaId != null) favorite.stopAreaId!,
    ];

/// The blocks shown: [layout]'s, a stop's only while it is starred; and what the favorites bring that the user didn't
/// take out: the trips on top with the first one saved (or home and work saved, the trip between them offered there), a
/// starred stop at the bottom, the traffic with a starred line
List<HomeBlock> shownBlocks(HomeLayout layout, List<Favorite> favorites, List<DailyTrip> trips) {
  final stops = _starredStops(favorites);
  final blocks = [
    for (final block in layout.blocks)
      if (block is! StopBlock || stops.contains(block.stopId)) block,
  ];
  bool missing(HomeBlock block) => !layout.hidden.contains(block.hideKey) && !layout.blocks.any((other) => other.hideKey == block.hideKey);
  // Home and work saved: the trip between them is offered (H2's "Enregistrer le trajet Maison → Travail")
  final commute = favorites.any((favorite) => favorite.kind == FavoriteKind.home) && favorites.any((favorite) => favorite.kind == FavoriteKind.work);
  if ((trips.isNotEmpty || commute) && missing(const TripsBlock())) {
    blocks.insert(0, const TripsBlock());
  }
  for (final stop in stops) {
    if (missing(StopBlock(stopId: stop))) {
      blocks.add(StopBlock(stopId: stop));
    }
  }
  if (favorites.any((favorite) => favorite.kind == FavoriteKind.line) && missing(const TrafficBlock())) {
    blocks.add(const TrafficBlock());
  }
  return blocks;
}

/// The home page's blocks, kept on the device (`home_blocks`, cleared at sign-out like the account's other copies):
/// never sent anywhere. The first time, the page the user had ([firstHomeLayout]), once their favorites and trips are
/// known.
class HomeLayoutController extends AsyncNotifier<HomeLayout?> {
  static const key = 'home_blocks';

  @override
  Future<HomeLayout?> build() async {
    if (ref.watch(authControllerProvider) == AuthStatus.unknown) {
      return null;
    }
    final store = ref.read(localStoreProvider);
    final saved = HomeLayout.fromJson(await store.readJson(key));
    if (saved != null) {
      return saved;
    }
    try {
      final first = firstHomeLayout(await ref.read(favoritesProvider.future), await ref.read(dailyTripsProvider.future));
      await store.writeJson(key, first.toJson());
      return first;
    } catch (e) {
      // Favorites unknown (an account offline without its copy): what the page shows, not kept, asked again next time
      debugPrint('Home layout unknown: $e');
      return null;
    }
  }

  /// The blocks as shown now, the base of every change
  List<HomeBlock> get _shown => shownBlocks(
        state.value ?? newHomeLayout,
        ref.read(favoritesProvider).value ?? const [],
        ref.read(dailyTripsProvider).value ?? const [],
      );

  Set<String> get _hidden => state.value?.hidden ?? const {};

  Future<void> _write(HomeLayout layout) async {
    state = AsyncData(layout);
    await ref.read(localStoreProvider).writeJson(key, layout.toJson());
  }

  /// The page as it is now (what [restore] puts back)
  HomeLayout get current => HomeLayout(blocks: _shown, hidden: _hidden);

  /// Puts the page back as it was ([current] before a block was taken off)
  Future<void> restore(HomeLayout layout) => _write(layout);

  /// Moves the block at [from] to [to] (indexes of the blocks shown, [to] after taking it out)
  Future<void> move(int from, int to) {
    final blocks = [..._shown];
    final block = blocks.removeAt(from);
    blocks.insert(to.clamp(0, blocks.length), block);
    return _write(HomeLayout(blocks: blocks, hidden: _hidden));
  }

  /// Takes [block] off the page; a stop stays starred, found in "Mes favoris"
  Future<void> remove(HomeBlock block) => _write(HomeLayout(
        blocks: [for (final other in _shown) if (other.id != block.id) other],
        hidden: {..._hidden, if (!_shown.any((other) => other.id != block.id && other.hideKey == block.hideKey)) block.hideKey},
      ));

  /// Puts [block] at the bottom of the page (a stop's after the others of the same stop get their own id)
  Future<void> add(HomeBlock block) {
    final shown = _shown;
    final added = block is StopBlock && shown.any((other) => other.id == block.id)
        ? StopBlock(stopId: block.stopId, blockId: 'stop:${block.stopId}#${DateTime.now().microsecondsSinceEpoch}', lineIds: block.lineIds, destinations: block.destinations)
        : block;
    if (added is! StopBlock && shown.any((other) => other.id == added.id)) {
      return Future.value();
    }
    return _write(HomeLayout(blocks: [...shown, added], hidden: {..._hidden}..remove(added.hideKey)));
  }

  /// [block] changed (a stop's lines and directions), in its place
  Future<void> replace(HomeBlock block) =>
      _write(HomeLayout(blocks: [for (final other in _shown) other.id == block.id ? block : other], hidden: _hidden));

  /// A star just given: what it feeds comes back if the user had taken it out (a stop at the bottom, the trips,
  /// the traffic)
  Future<void> starred(String hideKey) async {
    // As kept when not read yet (a page opened by its link), without waiting for the favorites as [build] may
    final layout = state.value ?? HomeLayout.fromJson(await ref.read(localStoreProvider).readJson(key));
    if (layout != null && layout.hidden.contains(hideKey)) {
      await _write(HomeLayout(blocks: layout.blocks, hidden: {...layout.hidden}..remove(hideKey)));
    }
  }
}

final homeLayoutProvider = AsyncNotifierProvider<HomeLayoutController, HomeLayout?>(HomeLayoutController.new);

/// The blocks the home page shows ([shownBlocks]); while the layout is read, the one it will be
final homeBlocksProvider = Provider<List<HomeBlock>>((ref) {
  final favorites = ref.watch(favoritesProvider).value ?? const <Favorite>[];
  final trips = ref.watch(dailyTripsProvider).value ?? const <DailyTrip>[];
  final layout = ref.watch(homeLayoutProvider).value ?? firstHomeLayout(favorites, trips);
  return shownBlocks(layout, favorites, trips);
});
