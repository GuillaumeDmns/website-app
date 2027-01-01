import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../../app/routes.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/location/position_feed.dart';
import '../../core/map/map_overlay.dart';
import '../../core/platform/app_shown.dart';
import '../../core/platform/live_journey.dart';
import '../go/go_controller.dart';
import '../home/line_paths.dart';
import '../lines/line_screen.dart';
import '../lines/line_vehicles.dart';
import 'line_finder.dart';
import 'line_way.dart';
import 'on_board_belief.dart';
import 'on_board_seeker.dart';
import 'on_board_trace.dart';

/// A fix every so often while the page is shown: the first seconds after the train leaves count
const _need = LocationNeed(Duration(seconds: 2));

/// The screen stays on while the page searches, or the system turns it off after half a minute and the search with it: not
/// longer than this, for a phone left on the page
const _screenOnFor = Duration(minutes: 10);

/// Away from the page longer than this, what was seen no longer says where the user is: searched anew
const _staleAfter = Duration(seconds: 45);

/// A line's vehicles are told from their times this long after they were asked
const _toldFor = Duration(minutes: 3);

/// The search's clock, simulated in the tests to ride minutes of a trip
final onBoardClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// The network's lines to look for the user on ([LineFinder]), made once from the home map's
final lineFinderProvider = FutureProvider<LineFinder>((ref) async => LineFinder(await ref.watch(linePathsProvider.future)));

/// "Je suis à bord": looks for the vehicle the user is in ([OnBoardSeeker]) while its page is on top and the app on
/// screen: gives it the device's positions, and the stops and vehicles it wants of the lines around, asked as their own
/// pages do.
class OnBoardSearchController extends Notifier<OnBoardSearch> {
  /// Read once: the search also ends as its provider goes, when no other can be read
  late final _now = ref.read(onBoardClockProvider);
  late final _trace = ref.read(onBoardTraceProvider);
  late final _live = ref.read(liveJourneyProvider);

  /// GO keeps the screen on by itself
  bool _goKeepsScreen = false;
  Timer? _screenOn;

  var _seeker = OnBoardSeeker();
  PositionFeed? _feed;
  StreamSubscription<Position>? _positions;
  Timer? _tick;
  DateTime? _pausedAt;
  final _details = <String, ProviderSubscription<AsyncValue<LineDetail>>>{};
  final _vehicles = <String, ProviderSubscription<AsyncValue<({List<Vehicle> vehicles, DateTime fetchedAt})>>>{};
  final _waysOf = <String, List<LineWay>>{};
  /// What each line's vehicles were when last asked, for as long as their times say where they are
  final _given = <String, GivenVehicles>{};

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
    ref.listen(goControllerProvider.select((go) => go?.keepAwake ?? false), (_, keeps) => _goKeepsScreen = keeps, fireImmediately: true);
    // Known before the provider may go
    _now;
    _trace;
    _live;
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
      _seeker = OnBoardSeeker();
    }
    final feed = ref.read(positionFeedProvider);
    _feed = feed;
    feed.shownNeed = _need;
    _trace?.start(_now());
    _live.keepScreenOn(true);
    _screenOn = Timer(_screenOnFor, _releaseScreen);
    _positions = feed.fixes.listen(_onFix, onError: (Object e) => debugPrint('On board: no position: $e'));
    _tick = Timer.periodic(const Duration(seconds: 2), (_) => _sought(() => _seeker.tick(_now())));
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
    _releaseScreen();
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

  void _releaseScreen() {
    _screenOn?.cancel();
    if (_screenOn != null && !_goKeepsScreen) {
      _live.keepScreenOn(false);
    }
    _screenOn = null;
  }

  /// "Chercher encore": from what is seen from now on
  void again() => _sought(() => _seeker = OnBoardSeeker());

  /// [guess] is the user's vehicle, as they say
  void chosen(OnBoardGuess guess) => _trace?.chosen(guess, _now());

  void _onFix(Position position) {
    _trace?.fix(position, _now());
    _sought(() {
      _seeker
        ..finder = ref.read(lineFinderProvider).value
        ..fix(position, _now());
    });
  }

  /// [step] of the search done, what it now wants asked, and shown
  void _sought(void Function() step) {
    if (!ref.mounted || _positions == null) {
      return;
    }
    step();
    _ask();
  }

  void _ask() {
    _keep(_details, _seeker.linesWanted, (id) => ref.listen(lineDetailProvider(id), (_, _) => _gather()));
    _keep(_vehicles, _seeker.vehiclesWanted(_now()), (id) => ref.listen(lineVehiclesProvider(id), (_, _) => _gather()));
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

  /// What the server has said so far, given to the search
  void _gather() {
    if (!ref.mounted || _positions == null) {
      return;
    }
    for (final MapEntry(key: id, value: answer) in _vehicles.entries) {
      final said = answer.read().value;
      if (said != null && _given[id]?.fetchedAt != said.fetchedAt) {
        _given[id] = GivenVehicles(lineId: id, vehicles: said.vehicles, fetchedAt: said.fetchedAt);
        _trace?.vehicles(_given[id]!, _now());
      }
    }
    _given.removeWhere((_, line) => _now().difference(line.fetchedAt) > _toldFor);
    _seeker.know(
      _now(),
      ways: [
        for (final MapEntry(key: id, value: detail) in _details.entries)
          if (detail.read().value case final detail?) ..._waysOf[id] ??= LineWay.of(detail),
      ],
      vehicles: _given.values.toList(),
    );
    state = _seeker.search;
  }
}

final onBoardSearchProvider = NotifierProvider.autoDispose<OnBoardSearchController, OnBoardSearch>(OnBoardSearchController.new);
