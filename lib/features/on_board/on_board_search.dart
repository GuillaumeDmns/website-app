import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../../app/routes.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/location/position_feed.dart';
import '../../core/map/map_overlay.dart';
import '../../core/platform/app_shown.dart';
import '../../core/tracking/position_fix.dart';
import '../../core/utils/geo.dart';
import '../home/line_paths.dart';
import '../lines/line_screen.dart';
import '../lines/line_vehicles.dart';
import 'line_finder.dart';
import 'line_way.dart';
import 'on_board_belief.dart';
import 'on_board_trace.dart';

/// The modes the vehicles are looked for of (decided on 20 December 2026: trains, RER and trams first). The engine takes
/// any: the metro and the buses wait for real trips to check them on. The metro's lines are still weighed, so that a
/// user in the metro isn't said to be in the RER beside it.
const onBoardModes = {TransportMode.rer, TransportMode.transilien, TransportMode.ter, TransportMode.tram};

/// The user pressed "Je suis à bord": they most likely are
const _prior = 0.9;

/// A fix every so often while the page is shown, like GO's on board
const _need = LocationNeed(Duration(seconds: 3));

/// Their vehicles asked (the small estimated-timetable quota) of the likeliest lines only, and only once the user moved
const _linesAsked = 3;

/// Their stops asked (GTFS) of a few more: the metro's count against the trains
const _linesWeighed = 6;

/// Moved this far (m) beyond what the fixes may be off, the user is going somewhere
const _movedMeters = 150.0;

/// A guess under this is not worth showing, nor more than this many
const _shownFrom = 0.03;
const _shownAtMost = 4;

/// A guess takes the first place of the list only this many times likelier than the one there: rows swapping under the
/// finger at each fix would have the wrong one chosen
const _takesOver = 1.5;

/// Nothing found this long after the user started moving: said, with the lines around to choose from
const _givenUpAfter = Duration(minutes: 2);

/// Away from the page longer than this, what was seen no longer says where the user is: searched anew
const _staleAfter = Duration(seconds: 45);

/// What the search has come to
enum OnBoardStage {
  /// No position good enough yet
  locating,

  /// Not moving (at the platform, at home) or on foot
  still,

  /// Moving, no vehicle to show yet
  searching,

  /// Vehicles to choose from, or the one the user is surely in
  found,

  /// On a line of a mode not looked for yet (the metro)
  unsupported,

  /// Moving for a while, no vehicle fits
  notFound,
}

/// The search of the vehicle the user is in
@immutable
class OnBoardSearch {
  const OnBoardSearch({
    this.stage = OnBoardStage.locating,
    this.position,
    this.imprecise = false,
    this.lines = const [],
    this.guesses = const [],
    this.sure = false,
  });

  final OnBoardStage stage;

  /// Where the user is, by the last fix good enough
  final LatLng? position;

  /// The device only gives positions too rough to tell anything (the approximate location allowed)
  final bool imprecise;

  /// The lines looked at around, the likeliest first
  final List<LineSummary> lines;

  /// The vehicles the user may be in, in the order shown; one without its [OnBoardGuess.vehicle] is only known by its
  /// line and direction (its vehicles aren't followed in real time)
  final List<OnBoardGuess> guesses;

  /// The first of [guesses] surely is theirs
  final bool sure;
}

/// The search's clock, simulated in the tests to ride minutes of a trip
final onBoardClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// The network's lines to look for the user on ([LineFinder]), made once from the home map's
final lineFinderProvider = FutureProvider<LineFinder>((ref) async => LineFinder(await ref.watch(linePathsProvider.future)));

/// "Je suis à bord": looks for the vehicle the user is in while its page is on top and the app on screen. All of it
/// happens here: the server is only asked the stops and the vehicles of the lines around, as their own pages do.
class OnBoardSearchController extends Notifier<OnBoardSearch> {
  /// Read once: the search also ends as its provider goes, when no other can be read
  late final _now = ref.read(onBoardClockProvider);
  late final _trace = ref.read(onBoardTraceProvider);

  var _belief = const OnBoardBelief.start(prior: _prior);
  PositionFeed? _feed;
  StreamSubscription<Position>? _positions;
  Timer? _tick;
  DateTime? _pausedAt;
  var _reader = FixReader();

  /// How rough the device's last position was (m)
  double _accuracy = 0;

  /// When the user was first seen moving
  DateTime? _movedAt;

  /// The lines around by the last fixes, with their stops and, for the likeliest ones, their vehicles
  List<LineSummary> _near = const [];
  final _details = <String, ProviderSubscription<AsyncValue<LineDetail>>>{};
  final _vehicles = <String, ProviderSubscription<AsyncValue<({List<Vehicle> vehicles, DateTime fetchedAt})>>>{};

  /// What they gave, the same lists while they give nothing new (the belief is only worked out again when they change)
  final _waysOf = <String, List<LineWay>>{};
  List<LineWay> _ways = const [];
  List<LineVehicles> _given = const [];

  @override
  OnBoardSearch build() {
    ref.onDispose(_pause);
    // The page covered by another one, its provider still held by it
    ref.onCancel(_pause);
    ref.onResume(() => Future.microtask(_update));
    ref.listen(routerLocationProvider, (_, _) => _update());
    ref.listen(appShownProvider, (_, _) => _update());
    ref.listen(userLocationProvider, (_, _) => _update());
    ref.listen(lineFinderProvider, (_, _) {});
    // Known before the provider may go
    _now;
    _trace;
    Future.microtask(_update);
    return const OnBoardSearch();
  }

  /// Searches while the page is the one shown, the app on screen and the location allowed
  void _update() {
    if (!ref.mounted) {
      return;
    }
    final shown = ref.read(routerLocationProvider) == Routes.onBoard && ref.read(appShownProvider);
    if (!shown) {
      _pause();
    } else if (_positions == null && ref.read(userLocationProvider).value != null) {
      _start();
    }
  }

  void _start() {
    final pausedAt = _pausedAt;
    if (pausedAt == null || _now().difference(pausedAt) > _staleAfter) {
      _reset();
    }
    final feed = ref.read(positionFeedProvider);
    _feed = feed;
    feed.shownNeed = _need;
    _positions = feed.fixes.listen(_onFix, onError: (Object e) => debugPrint('On board: no position: $e'));
    _tick = Timer.periodic(const Duration(seconds: 5), (_) => _next(null));
    _trace?.start(_now());
    _ask();
  }

  void _pause() {
    if (_positions == null) {
      return;
    }
    _positions?.cancel();
    _positions = null;
    _tick?.cancel();
    _tick = null;
    _feed?.shownNeed = null;
    _feed = null;
    for (final subscription in [..._details.values, ..._vehicles.values]) {
      subscription.close();
    }
    _details.clear();
    _vehicles.clear();
    _pausedAt = _now();
    unawaited(_trace?.stop(_now()));
  }

  /// "Chercher encore": from what is seen from now on
  void again() {
    _reset();
    _ask();
    state = OnBoardSearch(position: state.position);
  }

  void _reset() {
    _belief = const OnBoardBelief.start(prior: _prior);
    _reader = FixReader();
    _accuracy = 0;
    _movedAt = null;
    _near = const [];
    _ways = const [];
    _given = const [];
  }

  /// [guess] is the user's vehicle, as they say
  void chosen(OnBoardGuess guess) => _trace?.chosen(guess, _now());

  void _onFix(Position position) {
    _accuracy = position.accuracy;
    _trace?.fix(position, _now());
    _next(_reader.read(position));
  }

  void _next(PositionFix? fix) {
    if (!ref.mounted || _positions == null) {
      return;
    }
    final now = _now();
    _belief = _belief.next(now, fix: fix, ways: _ways, vehicles: _given);
    final fixes = _belief.fixes;
    if (fix != null && fixes.isNotEmpty) {
      _movedAt ??= _moving(fixes) ? now : null;
      _near = ref.read(lineFinderProvider).value?.near(fixes) ?? const [];
      _ask();
    }
    final position = fixes.lastOrNull?.position ?? state.position;
    final guesses = _shown(state.guesses);
    state = OnBoardSearch(
      stage: _stage(now, guesses),
      position: position,
      imprecise: fixes.isEmpty && _accuracy > uselessAccuracy,
      lines: [for (final line in _near) if (onBoardModes.contains(line.mode)) line],
      guesses: guesses,
      sure: _belief.sure != null && _same(_belief.sure!, guesses.firstOrNull),
    );
  }

  /// The user is going somewhere: further from where they were first seen than the fixes may be off, or fast
  static bool _moving(List<PositionFix> fixes) {
    final last = fixes.last;
    return last.precise && (last.speed ?? 0) >= 6 ||
        fixes.any((fix) => metersBetween(fix.position, last.position) > _movedMeters + fix.accuracy + last.accuracy);
  }

  OnBoardStage _stage(DateTime now, List<OnBoardGuess> guesses) {
    final movedAt = _movedAt;
    if (_belief.fixes.isEmpty) {
      return OnBoardStage.locating;
    }
    if (movedAt == null || _belief.onFoot > 0.5) {
      return OnBoardStage.still;
    }
    final other = _belief.lines.firstOrNull?.way.line.mode;
    if (_near.isNotEmpty && (_near.every((line) => !onBoardModes.contains(line.mode)) || other != null && !onBoardModes.contains(other))) {
      return OnBoardStage.unsupported;
    }
    if (guesses.isNotEmpty) {
      return OnBoardStage.found;
    }
    return now.difference(movedAt) > _givenUpAfter ? OnBoardStage.notFound : OnBoardStage.searching;
  }

  /// The guesses worth showing, in the order they were [before] but for one much likelier than the first
  List<OnBoardGuess> _shown(List<OnBoardGuess> before) {
    if (_movedAt == null) {
      return const [];
    }
    final known = {for (final line in _given) if (line.vehicles.isNotEmpty) line.lineId};
    final worth = [
      for (final guess in _belief.guesses)
        if (onBoardModes.contains(guess.way.line.mode) && guess.probability >= _shownFrom)
          // Only its line known: shown once its vehicles were asked and none came (not followed in real time), when likely
          if (guess.vehicle != null ||
              guess.probability >= 0.25 && !known.contains(guess.way.line.id) && _given.any((line) => line.lineId == guess.way.line.id))
            guess,
    ].take(_shownAtMost).toList();
    final ordered = [
      for (final old in before) ?worth.where((guess) => _same(guess, old)).firstOrNull,
      for (final guess in worth) if (!before.any((old) => _same(guess, old))) guess,
    ];
    final best = worth.firstOrNull;
    if (best != null && !identical(best, ordered.first) && (_belief.sure != null || best.probability >= _takesOver * ordered.first.probability)) {
      ordered
        ..remove(best)
        ..insert(0, best);
    }
    return ordered;
  }

  static bool _same(OnBoardGuess a, OnBoardGuess? b) =>
      b != null && a.way.line.id == b.way.line.id && a.vehicle?.id == b.vehicle?.id && (a.vehicle != null || a.way.direction == b.way.direction);

  /// Asks the stops of the lines around, and the vehicles of the likeliest of those looked for once the user moves;
  /// what is no longer around is no longer asked
  void _ask() {
    final weighed = [
      ..._near.where((line) => onBoardModes.contains(line.mode)),
      ..._near.where((line) => !onBoardModes.contains(line.mode)),
    ].take(_linesWeighed).toList();
    _keep(_details, {for (final line in weighed) line.id}, (id) => ref.listen(lineDetailProvider(id), (_, _) => _gather(), fireImmediately: true));
    _keep(
      _vehicles,
      {if (_movedAt != null) for (final line in weighed.where((line) => onBoardModes.contains(line.mode)).take(_linesAsked)) line.id},
      (id) => ref.listen(lineVehiclesProvider(id), (_, _) => _gather(), fireImmediately: true),
    );
    _gather();
  }

  static void _keep<T>(Map<String, ProviderSubscription<T>> held, Set<String> wanted, ProviderSubscription<T> Function(String id) listen) {
    for (final id in held.keys.where((id) => !wanted.contains(id)).toList()) {
      held.remove(id)!.close();
    }
    for (final id in wanted) {
      held[id] ??= listen(id);
    }
  }

  /// The ways and the vehicles known now, the same lists when nothing changed
  void _gather() {
    final ways = [
      for (final MapEntry(key: id, value: detail) in _details.entries)
        if (detail.read().value case final detail?) ..._waysOf[id] ??= LineWay.of(detail),
    ];
    if (!listEquals(ways, _ways)) {
      _ways = ways;
    }
    final given = [
      for (final MapEntry(key: id, value: answer) in _vehicles.entries)
        if (answer.read().value case final answer?)
          _given.where((known) => known.lineId == id && known.fetchedAt == answer.fetchedAt).firstOrNull ??
              LineVehicles(lineId: id, vehicles: answer.vehicles, fetchedAt: answer.fetchedAt),
    ];
    if (!listEquals(given, _given)) {
      for (final line in given.where((line) => !_given.contains(line))) {
        _trace?.vehicles(line, _now());
      }
      _given = given;
    }
  }
}

final onBoardSearchProvider = NotifierProvider.autoDispose<OnBoardSearchController, OnBoardSearch>(OnBoardSearchController.new);
