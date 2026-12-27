import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/location/position_feed.dart';
import '../../core/map/map_overlay.dart';
import '../../core/platform/app_shown.dart';
import '../../core/platform/go_system.dart';
import '../../core/platform/live_journey.dart';
import '../../core/storage/local_store.dart';
import '../../core/utils/geo.dart';
import '../../core/utils/refresh.dart';
import '../../l10n/l10n.dart';
import '../auth/auth_controller.dart';
import '../follow/departure_follow.dart';
import '../journey/journey_providers.dart';
import '../journey/journey_request.dart';
import '../journey/journey_retime.dart';
import 'go_cards.dart';
import 'go_glance.dart';
import 'go_guidance.dart';
import 'go_live.dart';
import 'go_smoother.dart';
import 'go_state.dart';
import 'go_trace.dart';
import 'go_tracker.dart';
import 'go_departure_identity.dart';

const _storageKey = 'go_session';

/// How often GO needs a position fix at the moment of [state]: every second on foot or by bike while the app is on
/// screen (the map follows the user), every two seconds in the background (the turns are still felt ahead); less while
/// waiting at the stop or riding, where the tracker only needs to see the vehicle leave and the stops go by. Null once
/// arrived: the app's regular positions.
LocationNeed? goLocationNeed(GoState? state, {required bool shown}) => switch (state?.progress.phase) {
      null || GoPhase.arrived => null,
      GoPhase.moving => LocationNeed(Duration(seconds: shown ? 1 : 2)),
      GoPhase.waiting => const LocationNeed(Duration(seconds: 5)),
      GoPhase.onBoard => const LocationNeed(Duration(seconds: 3)),
    };

/// The speed [fix] is sure of (m/s): its speed less its accuracy, null when unknown. A phone lying indoors reports
/// 2.5 ± 2.1 m/s: still for GO (no smoothed walk, no boarding seen, no pace)
double? sureSpeed(Position fix) => fix.speed < 0 ? null : math.max(0, fix.speed - math.max(0, fix.speedAccuracy));

/// When the position of [fix] was first given, [previous] being the fix before it, whose position was first given at
/// [since]: the same position given again with a new time (the system's last one, underground) is no fresher, and no
/// sign that the user is still there; nor is a rough one within the accuracies of the one before, less and less sure of
/// it (the system holding its last position while the GPS is lost: 30 November, 230 m out of Saint-Lazare at 160 to
/// 280 m for a minute and a half, the train in the Batignolles tunnel). With [rough] (waiting, on board), neither is any
/// rough position within the accuracies of the one before (a cell tower, the GPS stuck at a station while the metro
/// takes the user five stations away): only a rough one that moved says something.
DateTime positionSince(Position fix, Position? previous, DateTime? since, {bool rough = false}) {
  if (previous == null || since == null) {
    return fix.timestamp;
  }
  if (previous.latitude == fix.latitude && previous.longitude == fix.longitude) {
    return since;
  }
  final within = fix.accuracy > _preciseAccuracy && previous.accuracy > _preciseAccuracy &&
      metersBetween(LatLng(fix.latitude, fix.longitude), LatLng(previous.latitude, previous.longitude)) <=
          math.max(fix.accuracy, previous.accuracy);
  final held = within && fix.accuracy > previous.accuracy;
  return within && (rough || held) ? since : fix.timestamp;
}

/// A fix this precise is the GPS's (see [GoTracker])
const _preciseAccuracy = 30.0;

/// Whether [alert] is felt (sound, vibration): not when muted, nor a getting-off alert of a ride whose alerts the user
/// turned off ("Alerter quand descendre")
bool goAlertFelt(GoState state, GoAlert alert) {
  if (state.muted) {
    return false;
  }
  final alighting = alert.kind == 'prepare' || alert.kind == 'alight';
  return !alighting || !state.alightAlertsOff.contains(int.tryParse(alert.id.split('-').last));
}

/// GO session: feeds the [GoTracker] with high-accuracy positions (the app's [PositionFeed], asked as often as the
/// moment needs, [goLocationNeed]), a 5 s clock and the real-time departures of the next ride (`rideChoicesProvider`,
/// its other lines' included, every 30 s, shared with the cards showing them), gives the alerts, and keeps the session on the device so that it
/// survives a restart. On board, the journey follows the departure the user most likely left on, of those seen at the
/// stop ([RideBelief], the tracker's).
class GoController extends Notifier<GoState?> {
  DateTime _now() => ref.read(goClockProvider)();

  /// What the session received and made of it (development builds)
  GoTrace? get _trace => ref.read(goTraceProvider);

  PositionFeed? _feed;
  StreamSubscription<Position>? _positions;
  Timer? _tick;
  static const _tickEvery = Duration(seconds: 5);
  Timer? _departuresTimer;
  Position? _lastFix;

  /// When the position of [_lastFix] was first given ([positionSince])
  DateTime? _fixSince;

  /// What the map shows of the fixes, redrawn ([GoSmoother.redrawInterval]) while it moves and the app is on screen
  final _smoother = GoSmoother();
  Timer? _smoothTimer;
  bool _shown = true;

  /// The user's pace on the moves (m/s), averaged over the fixes
  final _walkPace = GoWalkPace();

  /// A move ridden in a vehicle, from the fixes' speeds
  final _vehicleSpeed = GoVehicleSpeed();

  /// The turn last felt (its offset on the walk of that step), to give each one once
  String? _turnFelt;

  /// A session just started (not taken up again, not recalculated from the user's position): its first usable fix says
  /// whether the user is away from where the journey starts (G8, `GoTracker.started`)
  bool _checkStart = false;

  /// The ride being waited for and the departure first aimed at for it: no boarding [_giveUpAfter] past that, GO ends
  final _waitedFor = <int, DateTime>{};

  /// The rides whose vehicle was already missed: the next ones go without a new alert (G4)
  final _missedSteps = <int>{};

  /// Precise fixes away from the stop of the ride waited for, after a departure left without the user: walking away
  /// from it for [_walkAwayFor] makes the journey again from where they are (G4)
  final _awayFixes = <({DateTime at, double meters})>[];

  /// No boarding this long past the departure first aimed at: GO ends, and says so (G4, the hour of "manqué" on 28 Nov)
  static const _giveUpAfter = Duration(minutes: 30);

  /// Walking away from the stop: this far (m, the fixes' accuracy taken off) for this long, by precise fixes only
  static const _walkAwayMeters = 300.0;
  static const _walkAwayFor = Duration(minutes: 1);

  /// Faster than this (m/s, by the fix's sure speed or between two fixes), the user rides something: not walking away
  static const _walkingAwaySpeed = 2.5;

  /// After the arrival, the session closes itself
  Timer? _closeTimer;
  static const _closeAfter = Duration(minutes: 2);

  /// Last content sent to the system notification, to only send changes
  String? _lastLive;
  int _lastLiveProgress = -1;

  /// Departures of the next ride listened to, and for which ride (step and tracker) of which key; the last ones
  /// received, to replace a missed vehicle at once
  ProviderSubscription<AsyncValue<List<Ride>>>? _departures;
  ({RideKey key, GoTracker tracker, int step})? _departuresOf;
  List<Ride>? _rides;

  /// A missed or cancelled vehicle being replaced by the next one
  bool _retaining = false;

  /// The departure aimed at is being moved to another one ([_retarget])
  bool _retargeting = false;

  /// The departure [_retarget] last moved away from, and when: not aimed at again for [_backAfter]
  ({int step, Departure departure, DateTime at})? _leftTarget;

  /// How long a departure just left is not aimed at again
  static const _backAfter = Duration(seconds: 30);

  /// The departure the user chose in a card for a ride, kept while it can be caught ([choose], [_retarget])
  ({int step, Departure departure})? _chosenByUser;

  /// For each ride boarded, when the user left and the departures seen at its stop then ([takenOptions])
  final _boardings = <int, ({DateTime departed, List<Ride> rides})>{};

  /// The departures the user may have taken for the ride [step], about when they left, in time order: what the
  /// development and beta builds ask once arrived ([GoTrace.taken]); empty for a ride not boarded
  List<Ride> takenOptions(int step) {
    final boarding = _boardings[step];
    if (boarding == null) {
      return const [];
    }
    bool near(Ride ride) => ride.departure.time.difference(boarding.departed).abs() <= const Duration(minutes: 8);
    return [for (final ride in boarding.rides) if (near(ride) && ride.departure.cancelled != true) ride]
      ..sort((a, b) => a.departure.time.compareTo(b.departure.time));
  }

  /// Departures received for each ride of the journey followed by [_seenFor] (by step), the departed ones kept: those
  /// the user may have boarded; and when last received
  final _seen = <int, List<Ride>>{};
  final _seenAt = <int, DateTime>{};

  /// The last list of departures received for each ride: what the real time says now
  final _listed = <int, List<Ride>>{};
  GoTracker? _seenFor;

  /// The ride each list of [_seen] is for (its line, its stops): kept when the journey moves to another departure
  /// ([choose]) while the ride stays the same
  final _seenRide = <int, ({String lineId, String from, String to})>{};

  /// On board a ride, the departure the journey follows for it ([_followBelief]); the journey being moved to another one
  ({int step, Departure departure})? _onBoard;
  bool _following = false;

  /// When the departures measured leaving the boarding stop were last asked ([_askMeasured])
  DateTime? _measuredAskedAt;

  /// The departures last measured leaving the boarding stop of a ride, for the tracker they were asked for: given at
  /// once to a match started again for that ride (the user taken back off a vehicle), not 30 s later
  ({GoTracker tracker, int step, List<DepartedRide> departed})? _measured;

  /// The device's location turned on and off
  StreamSubscription<bool>? _service;

  /// The location back (turned on again, a session taken up after a restart): from when fixes are new, the rough one
  /// waiting for a second one to agree with it, and the next fix to place anywhere on the journey ([GoInput.relocate])
  DateTime? _reacquireFrom;

  /// The device gives no position (not allowed): asked again once the app is active again, see [_positionsAllowed]
  bool _positionsRefused = false;
  AppLifecycleListener? _lifecycle;
  Position? _reacquireRough;
  Position? _beforeOff;
  bool _relocateNext = false;

  /// When the last precise fix came: after minutes without one (a long tunnel), the next may be anywhere
  DateTime? _lastPreciseAt;
  static const _longWithoutPrecise = Duration(minutes: 3);

  /// After boarding, the ride's departures followed a few minutes more (see [_watchBoarded]), and which ones
  ProviderSubscription<AsyncValue<List<Ride>>>? _boarded;
  ({RideKey key, GoTracker tracker, int step})? _boardKey;
  static const _boardedWatch = Duration(minutes: 5);


  @override
  GoState? build() {
    ref.listen(authControllerProvider, (previous, status) {
      // Signed out: the followed journey was the account's. Ended as "Terminer" does, its notification and the service
      // keeping the app running included
      if (previous == AuthStatus.signedIn && status == AuthStatus.guest && state != null) {
        stop();
      }
    });
    // Off screen (screen off, app in the background): nothing to draw, fewer fixes
    _shown = ref.read(appShownProvider);
    ref.listen(appShownProvider, (_, shown) {
      _shown = shown;
      if (!shown) {
        unawaited(_trace?.flush());
      }
      _smoothen();
      _askPositions();
    });
    ref.onDispose(_stopFeeds);
    // "Terminer" in the notification ("Arrêter" for a departure followed without a journey)
    ref.read(liveJourneyProvider).onStop(() {
      ref.read(departureFollowProvider.notifier).stop();
      stop();
    });
    _restore();
    return null;
  }

  /// Starts following [journey]; [request] gives the destination and options to recalculate
  void start(JourneyOption journey, JourneyRequest? request) {
    // The notifications are never asked here, over GO's first card (audit N1): at the end of the welcome pages, or by
    // GO's notice when they are off ("Les activer", `GoSystemChecks.fix`)
    ref.read(goEndedProvider.notifier).set(null);
    _begin(journey, _requestFor(journey, request), muted: state?.muted ?? false, keepAwake: state?.keepAwake ?? false);
    _checkStart = true;
  }

  void stop() {
    if (state != null) {
      _trace?.stop(_now());
    }
    _boardings.clear();
    _closeTimer?.cancel();
    _closeTimer = null;
    _stopFeeds();
    state = null;
    _lastLive = null;
    ref.read(liveJourneyProvider).stop();
    ref.read(localStoreProvider).remove(_storageKey);
  }

  void next() => _setProgress((tracker, progress) => tracker.next(progress));

  void jumpTo(int step) => _setProgress((tracker, progress) => tracker.jumpTo(progress, step));

  /// "Je suis ici" on [card]: GO goes on from there, on board for a ride's card, [along] meters along a move (out of
  /// the station got off at, for a walk's card after it)
  void hereAt(GoCard card, {double along = 0}) {
    if (state != null) {
      _trace?.here(card.kind.name, card.step, along, _now());
    }
    _setProgress((tracker, progress) => switch (card.kind) {
          GoCardKind.ride => tracker.next(tracker.jumpTo(progress, card.step)),
          GoCardKind.walk => tracker.jumpTo(progress, card.step, along: along),
          _ => tracker.jumpTo(progress, card.step),
        });
  }

  /// "Alerter quand descendre" for the ride [step]: off, its getting-off alerts are not felt
  void setAlightAlert(int step, bool on) {
    final current = state;
    if (current == null) {
      return;
    }
    final off = {...current.alightAlertsOff};
    on ? off.remove(step) : off.add(step);
    state = current.copyWith(alightAlertsOff: off);
    _save();
  }

  void dismissIssue() => _setProgress((tracker, progress) => tracker.dismissIssue(progress));

  /// Takes [ride] for the ride [step] (in progress or to come) instead of the planned departure (missed, cancelled,
  /// or another one preferred): the journey moves to it from there, the following connections included. [retained]:
  /// taken on its own for a missed or cancelled vehicle, said as such with how much later the arrival is. [byUser]:
  /// chosen in a card, kept while it can be caught ([_retarget] aims at no other one).
  Future<void> choose(int step, Ride ride, {bool retained = false, bool cancelled = false, bool byUser = false}) async {
    final current = state;
    if (current == null || step < current.progress.step || step >= current.tracker.steps.length) {
      return;
    }
    _trace?.choose(step, ride, _now(), byUser: byUser);
    if (byUser) {
      _chosenByUser = (step: step, departure: ride.departure);
    } else if (_chosenByUser case final chosen? when chosen.step == step && !sameVehicleDeparture(chosen.departure, ride.departure)) {
      _chosenByUser = null;
    }
    final previousEta = current.tracker.eta(current.progress, current.currentVehicle);
    var journey = await _retimedWith(current, step, ride);
    // GO ended meanwhile
    if (!ref.mounted) {
      return;
    }

    final latest = state;
    if (latest == null || latest.tracker != current.tracker) {
      return;
    }
    final progress = latest.progress;
    final tracker = GoTracker(journey);
    final chosen = tracker.chosen(progress, step);
    state = GoState(
      tracker: tracker,
      request: latest.request,
      progress: chosen,
      startedAt: latest.startedAt,
      plannedArrival: latest.plannedArrival,
      muted: latest.muted,
      keepAwake: latest.keepAwake,
      position: latest.position,
      retained: retained ? (step: step, later: tracker.eta(chosen, null).difference(previousEta), cancelled: cancelled) : null,
      // That departure from now on, found again in the departures by what it is, not by its time
      vehicle: ride.departure,
      vehicleStep: step,
      alightAlertsOff: latest.alightAlertsOff,
      locationOff: latest.locationOff,
      // The user's own choice: nothing of GO's to say of it
      tone: byUser ? null : latest.tone,
      switched: byUser ? null : latest.switched,
    );
    _save();
    // The departures followed go on with the screen off
    ref.read(followedOffScreenProvider.notifier).set(true);
    _watchDepartures();
    _update();
  }

  /// [current]'s journey with [ride] taken for the ride [step], the departures of the following rides fetched as the
  /// retiming asks for them
  Future<JourneyOption> _retimedWith(GoState current, int step, Ride ride) async {
    final sectionIndex = current.tracker.steps[step].sectionIndex;
    return (await _retimed(current.journey, from: sectionIndex, choices: {sectionIndex: ride})).journey;
  }

  /// [journey] retimed from its section [from] on ([retimeJourney]), the departures of its rides fetched as the
  /// retiming asks for them, but those of [choices], given; its other lines' too ([JourneySection.alternatives]): a
  /// departure of one of them taken, the ride goes on that line
  Future<RetimedJourney> _retimed(JourneyOption journey, {required int from, Map<int, Ride> choices = const {}}) async {
    final api = ref.read(mobilityApiProvider);
    final now = _now();
    final known = <RideKey, List<Ride>>{};
    var retimed = retimeJourney(journey, lookup: (key) => known[key], now: now, choices: choices, from: from);
    for (var round = 0; round < 6; round++) {
      final missing = [
        for (final MapEntry(key: index, value: plan) in retimed.rides.entries)
          if (!choices.containsKey(index))
            for (final key in [plan.key, ...plan.alternatives])
              if (!known.containsKey(key)) key,
      ];
      if (missing.isEmpty) {
        break;
      }
      for (final key in missing) {
        try {
          known[key] = await api.lineRides(key.lineId, from: key.from, to: key.to, after: key.after, limit: 8);
        } catch (e) {
          known[key] = const [];
        }
      }
      retimed = retimeJourney(journey, lookup: (key) => known[key], now: now, choices: choices, from: from);
    }
    return retimed;
  }

  /// On board, the journey follows the departure the user most likely left on, of those seen at the stop (the tracker's
  /// [RideBelief]), without a word to the user: another one once it is surely likelier than the one followed. The
  /// departures measured leaving are asked as long as they are weighed.
  void _followBelief(GoState state) {
    final progress = state.progress;
    final belief = progress.belief;
    final step = progress.step;
    if (belief == null || belief.step != step || (progress.phase != GoPhase.waiting && progress.phase != GoPhase.onBoard)) {
      return;
    }
    // When the departures really left, asked as long as they are weighed (not only when departures come)
    final board = _boardKey;
    if (board != null && board.step == step && board.tracker == state.tracker) {
      _askMeasured(board);
    }
    if (progress.phase != GoPhase.onBoard) {
      return;
    }
    _boardings[step] ??= (departed: progress.departedAt ?? _now(), rides: [...?_seen[step]]);
    final likeliest = belief.likeliest;
    if (likeliest == null || likeliest.planned || likeliest.share < _followShare || _following) {
      return;
    }
    final followed = _onBoard?.step == step ? _onBoard!.departure : null;
    // The same one: followed again on the time it was measured leaving, when that moved it (a late train's stale time)
    final section = state.tracker.steps[step].section;
    final same = followed != null && sameVehicleDeparture(likeliest.ride.departure, followed);
    if (same && likeliest.ride.departure.time.difference(section.departure).abs() < const Duration(seconds: 30) ||
        followed != null && !same && likeliest.probability < _followRatio * belief.onBoardOf(followed)) {
      return;
    }
    _following = true;
    unawaited(_followRide(step, likeliest.ride).whenComplete(() => _following = false));
  }

  /// Another departure is followed on board once it is this much of what the user may have left on…
  static const _followShare = 0.6;

  /// …and this much likelier than the one followed
  static const _followRatio = 3.0;

  /// On board the ride [step], the vehicle is guessed to be [ride], not the one followed (a direct train, not the
  /// stopping one): the journey follows it from there on, its stops, its arrival and the connections after it, the
  /// user still where they are on board
  Future<void> _followRide(int step, Ride ride) async {
    final current = state;
    if (current == null || current.progress.step != step || current.progress.phase != GoPhase.onBoard) {
      return;
    }
    final journey = await _retimedWith(current, step, ride);
    if (!ref.mounted) {
      return;
    }
    final latest = state;
    if (latest == null || latest.tracker != current.tracker || latest.progress.step != step || latest.progress.phase != GoPhase.onBoard) {
      return;
    }
    final tracker = GoTracker(journey);
    state = latest.copyWith(
      tracker: tracker,
      progress: tracker.onAnotherVehicle(latest.progress),
      vehicle: () => ride.departure,
      vehicleStep: () => step,
    );
    _onBoard = (step: step, departure: ride.departure);
    _trace?.follow(step, ride, _now());
    // The departures seen are the same ones, for the same ride of the journey moved to that vehicle
    if (_seenFor == latest.tracker) {
      _seenFor = tracker;
    }
    if (_boardKey?.tracker == latest.tracker) {
      _boardKey = (key: _boardKey!.key, tracker: tracker, step: _boardKey!.step);
    }
    if (_measured case final measured? when measured.tracker == latest.tracker) {
      _measured = (tracker: tracker, step: measured.step, departed: measured.departed);
    }
    _save();
    _watchDepartures();
    _update();
  }

  void toggleKeepAwake() {
    final current = state;
    if (current != null) {
      state = current.copyWith(keepAwake: !current.keepAwake);
      ref.read(liveJourneyProvider).keepScreenOn(!current.keepAwake);
      _save();
    }
  }

  void toggleMute() {
    final current = state;
    if (current != null) {
      state = current.copyWith(muted: !current.muted);
      _save();
    }
  }

  /// "Recalculer", only when the user asks for it: GO never replaces the journey followed on its own. On foot (a walk
  /// or a transfer in progress), the walk again from where the user is to where it went, the rest of the journey kept:
  /// the rides after it on the departures then caught, a later one when the new walk is longer ([_walkAgain]).
  /// Otherwise, or without a walking path, a new journey from the current position to the same destination with the
  /// same options, its first option followed.
  /// [fromStop]: on GO's own, the user seen walking away from the stop of a ride they let go (G4): said once done
  Future<void> recalculate({bool fromStop = false}) async {
    final current = state;
    if (current == null || current.recalculating) {
      return;
    }
    final position = current.position ?? ref.read(userLocationProvider).value;
    final to = current.request.to;
    if (position == null || to == null) {
      state = current.copyWith(error: () => currentL10n.goLocationUnavailable);
      return;
    }

    state = current.copyWith(recalculating: true, error: () => null);
    try {
      if (await _walkAgain(current, position) || !ref.mounted || state?.startedAt != current.startedAt) {
        return;
      }
      final request = current.request;
      final plan = await ref.read(mobilityApiProvider).journeys(
            from: '${position.latitude},${position.longitude}',
            to: to.stopAreaId ?? '${to.lat},${to.lon}',
            modes: request.modes,
            wheelchair: request.wheelchair,
            walkingSpeed: request.walkingSpeed.apiName,
            bikeShare: request.bikeShare,
          );
      // Ended meanwhile, or another journey followed: not started again
      if (!ref.mounted || state?.startedAt != current.startedAt) {
        return;
      }
      final journey = plan.journeys.firstOrNull;
      if (journey == null) {
        state = state?.copyWith(recalculating: false, error: () => currentL10n.goNoJourneyFound);
        return;
      }
      final again = request.copyWith(from: JourneyPlace.point(name: currentL10n.myLocation, lat: position.latitude, lon: position.longitude));
      _begin(
        // Its ends named as the user chose them, as a search's
        again.namesOf(journey),
        again,
        muted: current.muted,
        keepAwake: current.keepAwake,
        plannedArrival: current.plannedArrival,
      );
      // Made again on GO's own: said a while
      final begun = state;
      if (fromStop && begun != null) {
        state = begun.copyWith(
          tone: () => nextToneMemo(null, GoWarning.recalculated,
              step: begun.progress.step, phase: begun.progress.phase, now: _now()),
        );
      }
    } catch (e) {
      if (ref.mounted && state?.startedAt == current.startedAt) {
        state = state?.copyWith(recalculating: false, error: () => currentL10n.goRecalculateFailed('$e'));
      }
    }
  }

  /// The move in progress walked again from [position] to its end (`/api/v2/journeys/walk`), the rest of [current]'s
  /// journey kept and retimed from there: the following rides keep their departure while it can be caught, else take
  /// the first one after the new walk. False when the step in progress is no walk, or no walking path was found.
  Future<bool> _walkAgain(GoState current, LatLng position) async {
    final tracker = current.tracker;
    final stepIndex = current.progress.step;
    if (stepIndex >= tracker.steps.length) {
      return false;
    }
    final step = tracker.steps[stepIndex];
    final to = step.section.to;
    if (to == null || step.section.kind != SectionKind.walk && step.section.kind != SectionKind.transfer) {
      return false;
    }
    final answer = await ref.read(mobilityApiProvider).walk(
          from: '${position.latitude},${position.longitude}',
          to: to.stopAreaId ?? '${to.lat},${to.lon}',
          walkingSpeed: current.request.walkingSpeed.apiName,
        );
    final walk = answer?.sections.where((section) => section.kind == SectionKind.walk).firstOrNull;
    final latest = state;
    if (walk == null || !ref.mounted || latest == null || latest.tracker != tracker) {
      return false;
    }
    final now = _now();
    final index = step.sectionIndex;
    final sections = [...current.journey.sections];
    // Its kind and end kept (the stop and its name), from where the user is now
    sections[index] = walk.copyWith(
      kind: step.section.kind,
      departure: now,
      arrival: now.add(Duration(seconds: walk.duration)),
      from: JourneyPoint(name: currentL10n.myLocation, lat: position.latitude, lon: position.longitude),
      to: to,
    );
    final walked = current.journey.copyWith(sections: sections);
    final retimed = await _retimed(walked, from: index + 1);
    final again = state;
    if (!ref.mounted || again == null || again.tracker != tracker) {
      return false;
    }
    // Without a ride after it, nothing was retimed: the journey ends with the new walk
    final arrival = retimed.journey.sections.last.arrival;
    final journey = retimed.journey.copyWith(
      departure: current.journey.departure,
      arrival: arrival,
      duration: arrival.difference(current.journey.departure).inSeconds,
    );
    final next = GoTracker(journey);
    // The departure aimed at for the next ride: the one the new walk catches
    final nextRide = retimed.rides.entries.where((entry) => entry.key > index).firstOrNull;
    final nextStep = nextRide == null ? null : next.steps.indexWhere((candidate) => candidate.sectionIndex == nextRide.key);
    final aimed = nextRide?.value.ride?.departure;
    if (_chosenByUser case final chosen? when chosen.step == nextStep && (aimed == null || !sameVehicleDeparture(chosen.departure, aimed))) {
      _chosenByUser = null;
    }
    _leftTarget = null;
    _trace?.walk(stepIndex, sections[index], now);
    final keptVehicle = again.vehicleStep != nextStep;
    state = again.copyWith(
      tracker: next,
      progress: next.jumpTo(again.progress, stepIndex).copyWith(lastFixAt: again.progress.lastFixAt),
      vehicle: () => aimed ?? (keptVehicle ? again.vehicle : null),
      vehicleStep: () => aimed != null ? nextStep : (keptVehicle ? again.vehicleStep : null),
      recalculating: false,
      retained: () => null,
    );
    _save();
    _watchDepartures();
    _update();
    return true;
  }

  // Internals

  void _begin(
    JourneyOption journey,
    JourneyRequest request, {
    required bool muted,
    bool keepAwake = false,
    DateTime? plannedArrival,
    GoProgress? progress,
    DateTime? startedAt,
    Set<int> alightAlertsOff = const {},
  }) {
    _closeTimer?.cancel();
    _closeTimer = null;
    // One live notification: the journey's, not a departure followed from a stop
    ref.read(departureFollowProvider.notifier).handOver();
    _walkPace.reset();
    _vehicleSpeed.reset();
    _turnFelt = null;
    // Another journey: its rides are not the ones chosen nor boarded
    _chosenByUser = null;
    _leftTarget = null;
    _boardings.clear();
    _checkStart = false;
    _waitedFor.clear();
    _missedSteps.clear();
    _awayFixes.clear();
    final tracker = GoTracker(journey);
    state = GoState(
      tracker: tracker,
      request: request,
      // The GPS gets its usual time for a first fix before the clock leads (GoTracker.followsSchedule): a session taken
      // up again after a restart (the last fix isn't kept with it), or started from a journey looked at for a while,
      // never skips a step by the schedule while that fix comes
      progress: (progress ?? tracker.initial()).copyWith(lastFixAt: _now()),
      startedAt: startedAt ?? _now(),
      plannedArrival: plannedArrival ?? journey.arrival,
      muted: muted,
      keepAwake: keepAwake,
      alightAlertsOff: alightAlertsOff,
    );
    ref.read(liveJourneyProvider).keepScreenOn(keepAwake);
    _trace?.start(journey, _now());
    _save();
    _startFeeds();
  }

  /// Destination and options: from the search when known, else the end of the journey
  static JourneyRequest _requestFor(JourneyOption journey, JourneyRequest? request) {
    final end = journey.sections.lastOrNull?.to;
    final to = request?.to != null && !request!.to!.isCurrentLocation
        ? request.to!
        : end == null
            ? null
            : end.stopAreaId != null
                ? JourneyPlace.stopArea(name: end.name, id: end.stopAreaId!, lat: end.lat, lon: end.lon)
                : JourneyPlace.point(name: end.name, lat: end.lat, lon: end.lon);
    return (request ?? const JourneyRequest()).copyWith(to: to, datetime: () => null, arriveBy: false);
  }

  void _setProgress(GoProgress Function(GoTracker tracker, GoProgress progress) change) {
    final current = state;
    if (current == null) {
      return;
    }
    state = current.copyWith(progress: change(current.tracker, current.progress));
    _save();
    // A correction: the ride whose departures matter may have changed
    _watchDepartures();
    _update();
  }

  void _startFeeds() {
    _stopFeeds();
    final feed = ref.read(positionFeedProvider);
    _feed = feed;
    _positions = feed.fixes.listen(_onFix, onError: (Object e) {
      debugPrint('GO positions unavailable: $e');
      if (e is LocationServiceDisabledException) {
        _onService(false);
      } else {
        _positionsRefused = true;
      }
    });
    _lifecycle = AppLifecycleListener(onResume: _positionsAllowed);
    _service = feed.serviceEnabled.listen(_onService, onError: (Object e) => debugPrint('GO location status unavailable: $e'));
    _askPositions();
    unawaited(_seed());
    _tick = Timer.periodic(_tickEvery, (_) => _update());
    _departuresTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      _watchDepartures();
      _watchBoarded();
    });
    _watchDepartures();
    _update();
  }

  /// The device's location turned off: the schedule leads, the card says so with a way to turn it on; back on, the
  /// device's stream is opened again and the next good fix may be anywhere on the journey
  void _onService(bool enabled) {
    final current = state;
    if (current == null || current.locationOff == !enabled) {
      return;
    }
    if (enabled) {
      _reacquire();
      _feed?.reopen();
    } else {
      _beforeOff = _lastFix ?? _beforeOff;
      // Its last fix says nothing of where the user goes now
      _lastFix = null;
      _fixSince = null;
    }
    _trace?.service(enabled, _now());
    state = current.copyWith(locationOff: !enabled);
    _update();
  }

  /// The app active again (back from the system's settings, or from its prompt): the device's stream, ended when the
  /// position was refused, is opened again once it is allowed, and the next good fix may be anywhere on the journey
  Future<void> _positionsAllowed() async {
    if (!_positionsRefused || await ref.read(goSystemChecksProvider).locationDenied()) {
      return;
    }
    // (stopped, or back by itself meanwhile)
    if (_positionsRefused && _feed != null) {
      _positionsRefused = false;
      _reacquire();
      _feed?.reopen();
    }
  }

  /// The location back: fixes from now on only, a precise one or two rough ones agreeing, then placed anywhere on the
  /// journey
  void _reacquire() {
    _reacquireFrom = _now();
    _reacquireRough = null;
  }

  /// [position] is good enough to place the user again after the location came back (see [_reacquire])
  bool _reacquired(Position position) {
    final from = _reacquireFrom;
    if (from == null) {
      return true;
    }
    final last = _beforeOff;
    final givenAgain = last != null && last.latitude == position.latitude && last.longitude == position.longitude;
    if (position.timestamp.isBefore(from.subtract(const Duration(seconds: 2))) || givenAgain) {
      return false;
    }
    if (position.accuracy > _preciseAccuracy) {
      final first = _reacquireRough;
      final agree = first != null && (first.latitude != position.latitude || first.longitude != position.longitude) &&
          metersBetween(LatLng(first.latitude, first.longitude), LatLng(position.latitude, position.longitude)) <=
              math.max(first.accuracy, position.accuracy);
      if (!agree) {
        _reacquireRough = position;
        return false;
      }
    }
    _reacquireFrom = null;
    _reacquireRough = null;
    _beforeOff = null;
    _relocateNext = true;
    return true;
  }

  void _onFix(Position position) {
    _positionsRefused = false;
    _trace?.fix(position, _now());
    if (state?.locationOff == true) {
      // Fixes again: the location is back (its status may come later, or never on this platform)
      _onService(true);
    }
    if (!_reacquired(position)) {
      return;
    }
    if (position.accuracy <= _preciseAccuracy) {
      final last = _lastPreciseAt;
      if (last != null && position.timestamp.difference(last) > _longWithoutPrecise) {
        _relocateNext = true;
      }
      _lastPreciseAt = position.timestamp;
    }
    final phase = state?.progress.phase;
    // A rough position staying put waiting or on board: stuck at the station on a line running underground, the user
    // staying there elsewhere (Saint-Lazare's platforms, under the roof: principle 8)
    final mode = state?.tracker.stepOf(state!.progress)?.section.line?.mode;
    _fixSince = positionSince(position, _lastFix, _fixSince,
        rough: (phase == GoPhase.waiting || phase == GoPhase.onBoard) && (mode?.runsUnderground ?? true));
    _lastFix = position;
    final now = _now();
    ref.read(goFixStatsProvider.notifier).record(now, position.accuracy);
    final current = state;
    final step = current?.tracker.stepOf(current.progress);
    final speed = sureSpeed(position);
    if (step != null && !step.isRide) {
      _vehicleSpeed.add(step.section.kind, speed);
    }
    // The pace on foot or by bike, from decent fixes while really moving (G9)
    if (step != null && !step.isRide) {
      _walkPace.add(LatLng(position.latitude, position.longitude), position.timestamp, position.accuracy, speed);
    }
    _smoother.fix(
      LatLng(position.latitude, position.longitude),
      now,
      speed: speed,
      accuracy: position.accuracy,
      // Going on along the way on foot or by bike only
      path: step == null || step.isRide ? null : step.line,
    );
    _update();
    _smoothen();
  }

  /// GO's first high-accuracy fix may take seconds (the GPS starting): the last known position meanwhile, so that the
  /// map follows the user at once instead of framing the whole journey
  Future<void> _seed() async {
    Position? known;
    try {
      known = kIsWeb ? null : await Geolocator.getLastKnownPosition();
    } catch (_) {
      // Not on this platform
    }
    if (_lastFix != null || _positions == null) {
      return;
    }
    if (known != null && _now().difference(known.timestamp) < const Duration(minutes: 1)) {
      _onFix(known);
      return;
    }
    final position = ref.read(userLocationProvider).value;
    if (position != null) {
      _onFix(Position(
        latitude: position.latitude,
        longitude: position.longitude,
        timestamp: _now(),
        // The app's regular positions: within 25 m
        accuracy: 25,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: -1,
        speedAccuracy: 0,
      ));
    }
  }

  /// The positions GO needs now from the app's feed
  void _askPositions() => _feed?.need = goLocationNeed(state, shown: _shown);

  /// Shows the smoothed position, redrawn while it moves and the app is on screen (nothing drawn screen off)
  void _smoothen() {
    final position = _smoother.at(_now());
    if (position != null) {
      ref.read(preciseUserPositionProvider.notifier).set(position, accuracy: _lastFix?.accuracy);
    }
    if (_smoothTimer != null || !_shown || !_smoother.moving(_now())) {
      return;
    }
    _smoothTimer = Timer(_smoother.redrawInterval, () {
      _smoothTimer = null;
      _smoothen();
    });
  }

  void _stopFeeds() {
    _lastFix = null;
    _fixSince = null;
    // Not during a build: providers can't be modified while widgets build
    Future.microtask(() {
      try {
        ref.read(preciseUserPositionProvider.notifier).set(null);
        ref.read(goFixStatsProvider.notifier).clear();
        // Started again meanwhile (a recalculation): still followed
        ref.read(followedOffScreenProvider.notifier).set(_tick != null);
      } catch (_) {
        // Disposed
      }
    });
    _positions?.cancel();
    _positions = null;
    _positionsRefused = false;
    _lifecycle?.dispose();
    _lifecycle = null;
    // The app's regular positions again
    _feed?.need = null;
    _feed = null;
    _smoothTimer?.cancel();
    _smoothTimer = null;
    _smoother.reset();
    _tick?.cancel();
    _tick = null;
    _departuresTimer?.cancel();
    _departuresTimer = null;
    _departures?.close();
    _departures = null;
    _departuresOf = null;
    _rides = null;
    _seen.clear();
    _seenAt.clear();
    _listed.clear();
    _seenRide.clear();
    _seenFor = null;
    _onBoard = null;
    _chosenByUser = null;
    _leftTarget = null;
    _boarded?.close();
    _boarded = null;
    _boardKey = null;
    _service?.cancel();
    _service = null;
    _reacquireFrom = null;
    _reacquireRough = null;
    _relocateNext = false;
    _lastPreciseAt = null;
  }

  /// The 5 s clock's beat, for a trace played again on a simulated clock (`test/support/go_replay.dart`)
  @visibleForTesting
  void tick() => _update();

  void _update() {
    final current = state;
    if (current == null) {
      return;
    }
    final fix = _lastFix;
    final position = fix == null ? null : LatLng(fix.latitude, fix.longitude);
    final input = GoInput(
      now: _now(),
      position: position,
      accuracy: fix?.accuracy,
      speed: fix == null ? null : sureSpeed(fix),
      fixAt: fix == null ? null : _fixSince,
      vehicle: current.vehicle,
      vehicleStep: current.vehicleStep,
      // Those that may have taken the user (principle 6): seen at the stop of each ride, departed ones kept
      departures: _seenFor == current.tracker
          ? {
              for (final MapEntry(:key, :value) in _seen.entries)
                key: (rides: value, latest: _listed[key] ?? value, at: _seenAt[key] ?? _now()),
            }
          : const {},
      measured: switch (_measured) {
        final measured? when measured.tracker == current.tracker => {measured.step: measured.departed},
        _ => const {},
      },
      realtimeDepartures: current.realtimeDepartures,
      relocate: _relocateNext && fix != null,
    );
    if (fix != null) {
      _relocateNext = false;
    }
    var before = current.progress;
    // Its first usable fix: started away from the journey's start, or not (G8)
    if (_checkStart && position != null && fix!.accuracy <= 100 && input.now.difference(_fixSince ?? input.now) <= const Duration(seconds: 30)) {
      _checkStart = false;
      before = current.tracker.started(before, position, fix.accuracy);
    }
    var (progress, alerts) = current.tracker.update(before, input);
    final boarded = progress.phase == GoPhase.onBoard &&
        (current.progress.phase != GoPhase.onBoard || current.progress.step != progress.step);
    // On board: the departure the journey follows, the one it aimed at
    if (boarded) {
      final aimed = current.vehicleStep == progress.step ? current.vehicle : null;
      _onBoard = aimed == null ? null : (step: progress.step, departure: aimed);
    }
    // Taken back off a vehicle (the fixes say the user never left on it): which one, the one the journey followed on
    // board (the tracker is given the departures of the next ride then)
    if (progress.phase == GoPhase.waiting && current.progress.phase == GoPhase.onBoard && progress.step == current.progress.step &&
        progress.refusedVehicle == null) {
      final on = (_onBoard?.step == progress.step ? _onBoard?.departure : null) ?? current.currentVehicle;
      if (on != null) {
        progress = progress.copyWith(refusedVehicle: () => on);
      }
    }

    final changed = progress.step != current.progress.step ||
        progress.phase != current.progress.phase ||
        progress.stopIndex != current.progress.stopIndex ||
        progress.issue != current.progress.issue ||
        progress.fired.length != current.progress.fired.length;

    if (progress.step != current.progress.step) {
      // A new move: its own pace (on foot after a bike, say)
      _walkPace.reset();
      _vehicleSpeed.reset();
    }
    var next = current.copyWith(progress: progress, position: position, walkSpeed: _walkPace.pace, inVehicle: _vehicleSpeed.inVehicle);
    // The vehicle kept on its own is said until the user is on board (or elsewhere)
    if (current.retained case final retained?
        when progress.step != retained.step || progress.phase != GoPhase.waiting) {
      next = next.copyWith(retained: () => null);
    }
    // The warning said at a glance holds a while (no flicker): taken back off a vehicle, else too slow for the ride
    final warning = alerts.any((alert) => alert.id.startsWith('$notBoardedAlert-')) ? GoWarning.notBoarded : rawWarning(next, input.now);
    next = next.copyWith(tone: () => nextToneMemo(next.tone, warning, step: progress.step, phase: progress.phase, now: input.now));
    // Felt in the app; the ongoing notification says what to do now, and only what must be done at once rings in a
    // notification of its own while the app isn't on screen
    if (alerts.isNotEmpty) {
      final alert = alerts.last;
      next = next.copyWith(alert: alert, alertAt: _now());
      if (goAlertFelt(current, alert)) {
        feelGoAlert(alert);
        if (!_shown && goAlertRings(alert)) {
          ref.read(liveJourneyProvider).alert(alert.title, alert.body);
        }
      }
    }
    state = next;
    _trace?.progress(progress, input.now);
    _askPositions();
    _publishLive(next);
    _feelTurn(next);
    _followBelief(next);

    if (changed) {
      _save();
      // On board, the departures watched are the next ride's; back at the stop (a correction), this one's again
      if (progress.step != current.progress.step || progress.phase != current.progress.phase) {
        _watchDepartures();
      }
      _watchBoarded();
    }
    if (_givesUp(next, input.now)) {
      return;
    }
    _walkedAway(next, fix, input.now);
    _replaceMissed(next);
    _retarget(next);
    if (progress.phase == GoPhase.arrived) {
      _stopFeeds();
      _lastLive = null;
      ref.read(liveJourneyProvider).stop();
      // The summary stays a while, then the session ends on its own
      _closeTimer ??= Timer(_closeAfter, () {
        _closeTimer = null;
        if (state?.progress.phase == GoPhase.arrived) {
          stop();
        }
      });
    }
  }

  /// A missed or cancelled vehicle: the next departure of the line is taken on its own (another one can be chosen,
  /// or the journey recalculated), so that the user never has to act to know what to do next
  void _replaceMissed(GoState state) {
    final issue = state.progress.issue;
    final rides = _rides;
    final step = state.tracker.stepOf(state.progress);
    if (_retaining || (issue != GoIssue.missed && issue != GoIssue.cancelled) || step == null || !step.isRide ||
        rides == null || _departuresOf?.step != state.progress.step || _departuresOf?.tracker != state.tracker) {
      return;
    }
    final now = _now();
    final planned = state.tracker.expectedDeparture(step, state.progress, state.currentVehicle);
    final ride = replacementRide(rides, issue!, planned, now);
    if (ride == null) {
      return;
    }
    // Missed again at the same stop: the next one aimed at without a new word (G4), the user staying there
    final again = issue == GoIssue.missed && !_missedSteps.add(state.progress.step);
    _retaining = true;
    choose(state.progress.step, ride, retained: !again, cancelled: issue == GoIssue.cancelled).whenComplete(() => _retaining = false);
  }

  /// No boarding [_giveUpAfter] past the departure first aimed at for the ride waited for (at its stop, or away from
  /// the journey's start): GO ends, and says so (G4: never an hour of "manqué" again, nor a session forgotten at home)
  bool _givesUp(GoState state, DateTime now) {
    final progress = state.progress;
    final tracker = state.tracker;
    // The ride waited for: the one in progress at its stop, else (away) the next one
    final ride = progress.phase == GoPhase.waiting
        ? progress.step
        : progress.away && progress.phase == GoPhase.moving
            ? tracker.steps.indexWhere((step) => step.isRide, progress.step)
            : -1;
    if (ride < 0) {
      return false;
    }
    final step = tracker.steps[ride];
    final first = _waitedFor[ride] ??= tracker.expectedDeparture(step, progress, state.vehicleStep == ride ? state.vehicle : null);
    if (now.isBefore(first.add(_giveUpAfter))) {
      return false;
    }
    final line = step.section.line?.label ?? '';
    final minutes = _giveUpAfter.inMinutes;
    stop();
    ref.read(goEndedProvider.notifier).set(currentL10n.goGaveUp(line, minutes));
    unawaited(ref.read(liveJourneyProvider).alert(currentL10n.goGaveUpTitle, currentL10n.goGaveUp(line, minutes)));
    return true;
  }

  /// Waiting for a ride after a departure left without the user, precise fixes seeing them walk away from its stop
  /// ([_walkAwayMeters] for [_walkAwayFor], farther and farther): the journey made again from where they are, without a
  /// tap (G4, Q5). Never on rough positions (the network's, 100 m and more off): one precise fix back near the stop and
  /// nothing happens
  void _walkedAway(GoState state, Position? fix, DateTime now) {
    final progress = state.progress;
    final step = state.tracker.stepOf(progress);
    final start = step?.start;
    final first = _waitedFor[progress.step];
    if (step == null || !step.isRide || progress.phase != GoPhase.waiting || progress.away || start == null ||
        first == null || !now.isAfter(first) || progress.stepSince == null || state.recalculating) {
      _awayFixes.clear();
      return;
    }
    final since = _fixSince;
    // A precise fix, new (not the same position given again)
    if (fix == null || fix.accuracy > _preciseAccuracy || since == null || since != fix.timestamp ||
        (_awayFixes.isNotEmpty && !fix.timestamp.isAfter(_awayFixes.last.at))) {
      return;
    }
    final here = LatLng(fix.latitude, fix.longitude);
    final meters = metersBetween(here, start) - fix.accuracy;
    // On foot: riding something (a vehicle GO didn't see them board) is no walking away
    final riding = (sureSpeed(fix) ?? 0) > _walkingAwaySpeed ||
        _awayFixes.isNotEmpty &&
            (meters - _awayFixes.last.meters) / math.max(1, fix.timestamp.difference(_awayFixes.last.at).inSeconds) > _walkingAwaySpeed;
    if (meters <= _walkAwayMeters || riding || step.alongInPlatformZone(here, fix.accuracy) != null) {
      _awayFixes.clear();
      return;
    }
    _awayFixes.add((at: fix.timestamp, meters: meters));
    final firstAway = _awayFixes.first;
    if (fix.timestamp.difference(firstAway.at) >= _walkAwayFor && meters > firstAway.meters) {
      _awayFixes.clear();
      unawaited(recalculate(fromStop: true));
    }
  }

  /// Before the user is on the next ride, the departure aimed at follows when they can be at its stop and how sure that
  /// is ([readyAtRide]): kept while possibly caught, another one aimed at only when surely caught ([targetRide], principle
  /// 7: nothing flickers in between). Nothing is said of it: the cards and the notification simply show that departure's
  /// times.
  void _retarget(GoState state) {
    final rides = _rides;
    final of = _departuresOf;
    final progress = state.progress;
    if (_retaining || _retargeting || _following || rides == null || of == null || of.tracker != state.tracker ||
        of.step < progress.step) {
      return;
    }
    // At the stop until on board (principle 7): the one there is tried; once on board, the ride's belief works out which
    if (of.step == progress.step && progress.phase != GoPhase.waiting) {
      return;
    }
    final ride = state.tracker.steps[of.step];
    final aimed = state.vehicleStep == of.step ? state.vehicle : null;
    final own = [for (final listed in rides) if (onLineOf(listed, ride.section)) listed];
    final current = aimed == null
        ? plannedRide(own, state.tracker.plannedDeparture(ride, progress), arrival: ride.section.arrival)
        : own.where((ride) => sameVehicleDeparture(ride.departure, aimed)).firstOrNull;
    final now = _now();
    final waitingHere = of.step == progress.step;
    // When the one aimed at leaves: its real time, else its planned time (gone from the departures once left)
    final leaves = state.tracker.expectedDeparture(ride, progress, aimed);
    // The user's own choice: never swapped for one arriving earlier, only once it can't be caught
    final chosen = _chosenByUser;
    final held = chosen != null && chosen.step == of.step && current != null && sameVehicleDeparture(current.departure, chosen.departure);
    final platformAt = readyAtRide(state, of.step, now);
    // The one aimed at left: missed when the user got onto the platform after it (the tracker says it, [_replaceMissed]
    // replaces it); let go when they were there before it and the ride's belief says they didn't leave on it (about the
    // stop by the fixes since), the next one simply aimed at. Unsure, nothing changes: they may be on it, late at the
    // platform or gone (principle 8: the real time may say a train gone a minute before it leaves, or drop it a while)
    final gone = waitingHere && leaves.isBefore(now);
    final onPlatform = state.tracker.onPlatformAt(progress);
    if (gone && (onPlatform == null || onPlatform.isAfter(leaves))) {
      return;
    }
    final belief = progress.belief;
    if (gone && (belief == null || belief.step != of.step || belief.goneWithout(now) == null)) {
      return;
    }
    // Never one the belief says left without the user (a train said at the stop a minute and more after it left)
    final candidates = belief == null || belief.step != of.step ? rides : [for (final ride in rides) if (!belief.notTaken(ride.departure, now)) ride];
    final target = targetRide(candidates, platformAt, now,
        current: gone ? null : current, held: held && !gone, onPlatform: !platformAt.isAfter(now));
    if (target == null || current != null && sameDeparture(target, current) && !gone) {
      return;
    }
    // Never back to one just left: the GPS wandering at the limit would swap them every few seconds
    final left = _leftTarget;
    if (left != null && left.step == of.step && sameVehicleDeparture(left.departure, target.departure) &&
        now.difference(left.at) < _backAfter) {
      return;
    }
    if (current != null && !sameDeparture(target, current)) {
      _leftTarget = (step: of.step, departure: current.departure, at: now);
    }
    // Another train aimed at while the one before is still to come: said as such (Q5: what GO does, never a question),
    // with the new direction when it changes; one gone (let go) is simply followed by the next one. Only a train told
    // apart (its mission, its platform) or another direction: the next metro or bus is just the next one
    final switching = current != null && !gone && !sameDeparture(target, current) &&
        (target.departure.mission != null || target.departure.platform != null || !sameDestination(target.destination, current.destination));
    final headsign = ride.section.headsign;
    _retargeting = true;
    choose(of.step, target).then((_) {
      final latest = this.state;
      if (!switching || latest == null || latest.vehicleStep != of.step || latest.vehicle == null ||
          !sameVehicleDeparture(latest.vehicle!, target.departure)) {
        return;
      }
      final progress = latest.progress;
      this.state = latest.copyWith(
        switched: () => (step: of.step, headsign: headsign),
        tone: () => nextToneMemo(latest.tone, GoWarning.switched, step: progress.step, phase: progress.phase, now: _now()),
      );
      _publishLive(this.state!);
    }).whenComplete(() => _retargeting = false);
  }

  /// The ride [step] of the journey on the times the API now gives [ride], the departure it follows, once they moved
  /// (a train announced later, its arrival with it): the cards and the notification show the API's times only
  void _followTimes(int step, Ride ride, GoState state) {
    if (_retaining || _retargeting || _following || step >= state.tracker.steps.length) {
      return;
    }
    final section = state.tracker.steps[step].section;
    final arrival = rideArrival(ride);
    final moved = ride.departure.time.difference(section.departure).abs() >= const Duration(seconds: 30) ||
        arrival != null && arrival.difference(section.arrival).abs() >= const Duration(seconds: 30);
    if (!moved) {
      return;
    }
    _retargeting = true;
    choose(step, ride).whenComplete(() => _retargeting = false);
  }

  /// Progress in the system notification (Android), when its text changes or every 15 s of progress
  void _publishLive(GoState state) {
    if (state.progress.phase == GoPhase.arrived) {
      return;
    }
    final update = goLiveUpdate(state, _now());
    final key = '${update.title}|${update.status}|${update.chip}|${update.info}|${state.progress.step}';
    if (key == _lastLive && (update.progress - _lastLiveProgress).abs() < 15) {
      return;
    }
    _lastLive = key;
    _lastLiveProgress = update.progress;
    ref.read(liveJourneyProvider).update(update);
  }

  /// A turn of the walk close ahead (15 m): felt once, like a navigation app, unless muted
  void _feelTurn(GoState state) {
    final step = state.tracker.stepOf(state.progress);
    if (state.muted || step == null || state.progress.phase != GoPhase.moving) {
      return;
    }
    final maneuver = nextManeuver(step, state.progress.along);
    if (maneuver == null || maneuver.meters > 15) {
      return;
    }
    final key = '${state.progress.step}-${maneuver.walk.offset}';
    if (key != _turnFelt) {
      _turnFelt = key;
      HapticFeedback.mediumImpact();
      Future.delayed(const Duration(milliseconds: 180), HapticFeedback.mediumImpact);
    }
  }

  /// Real-time departures of the next ride's line at its boarding stop, and of its other lines doing the ride
  /// ([rideChoicesProvider]: the first one of any of them may be taken): listened to from where the traveller gets
  /// there (checked every 30 s and at each step, as that time moves), the provider re-fetching them every 30 s
  void _watchDepartures() {
    final current = state;
    if (current == null) {
      return;
    }
    final progress = current.progress;
    // On board, the vehicle of the ride is known: look at the following ride
    final start = progress.phase == GoPhase.onBoard ? progress.step + 1 : progress.step;
    final steps = current.tracker.steps;
    final index = [for (var i = start; i < steps.length; i++) i].where((i) => steps[i].isRide).firstOrNull;
    final ride = index == null ? null : steps[index];
    final now = _now();
    final earliest = ride == null || index == progress.step
        ? now
        : earliestBoarding(current.journey, ride.sectionIndex, now).add(progress.shift);
    final key = ride == null ? null : rideKey(ride.section, earliest, now);
    if (ride == null || index == null || key == null) {
      _departures?.close();
      _departures = null;
      _departuresOf = null;
      state = current.copyWith(vehicle: () => null, vehicleStep: () => null, realtimeDepartures: false);
      return;
    }
    final of = (key: key, tracker: current.tracker, step: index);
    if (index == progress.step && progress.phase == GoPhase.waiting) {
      _boardKey = of;
    }
    if (of == _departuresOf) {
      return;
    }
    final previous = _departures;
    _departuresOf = of;
    _rides = null;
    // Listened to before the previous listener goes: the same departures (the journey moved to another vehicle) are not
    // asked again
    _departures = ref.listen(
      rideChoicesProvider(rideChoicesKey(ride.section, key)),
      (_, departures) => _onDepartures(of, departures),
      fireImmediately: true,
    );
    previous?.close();
  }

  void _onDepartures(({RideKey key, GoTracker tracker, int step}) of, AsyncValue<List<Ride>> departures) {
    final rides = departures.value;
    final latest = state;
    if (departures.hasError) {
      debugPrint('GO departures unavailable: ${departures.error}');
    }
    if (rides == null || latest == null || latest.tracker != of.tracker) {
      return;
    }
    _rides = rides;
    _remember(of, rides, latest);
    // The departure followed, found again by what it is (its train number, else its scheduled time: a late train's time
    // is minutes off its schedule, another train's may be closer); else the planned vehicle: same scheduled time (a few
    // minutes of tolerance); among departures of the same minute, the one arriving when the ride does, as the
    // departures card picks it (its mission is the card's header)
    final ride = of.tracker.steps[of.step];
    final followed = latest.vehicleStep == of.step ? latest.vehicle : null;
    // The vehicle followed is one of the ride's line (another line's taken, the journey moves to that line)
    final own = [for (final listed in rides) if (onLineOf(listed, ride.section)) listed];
    // Gone from the list once it left: its last known time is still when it left, and it is no longer at the stop (the
    // 13:30 at Bécon, kept "at the stop" once gone, was never missed)
    final vehicle = (followed == null ? null : own.where((ride) => sameVehicleDeparture(ride.departure, followed)).firstOrNull)
            ?.departure ??
        (followed?.atStop == true ? followed!.copyWith(atStop: false) : followed) ??
        plannedRide(
          own,
          of.tracker.plannedDeparture(ride, latest.progress),
          arrival: ride.section.arrival.add(latest.progress.shift),
        )?.departure;
    state = latest.copyWith(
      vehicle: () => vehicle,
      vehicleStep: () => of.step,
      realtimeDepartures: rides.any((ride) => ride.departure.realtime),
    );
    // The departure followed, still to leave, on its times as the API now gives them
    final followedRide = vehicle == null ? null : own.where((ride) => sameVehicleDeparture(ride.departure, vehicle)).firstOrNull;
    final progress = latest.progress;
    if (followedRide != null && !(of.step == progress.step && progress.phase == GoPhase.onBoard)) {
      _followTimes(of.step, followedRide, state!);
    }
    _retarget(state!);
  }

  /// The departures [rides] received for the ride of [of], the departed ones kept: those the user may be on
  void _remember(({RideKey key, GoTracker tracker, int step}) of, List<Ride> rides, GoState latest) {
    _trace?.rides(of.step, rides, _now());
    if (_seenFor != of.tracker) {
      // The journey moved to another departure (one aimed at, chosen): the same rides keep what was seen at their stops,
      // a departure gone from the lists since included (6 December, the metro 1 of 16:22 at La Défense, dropped from
      // the list half a minute before its time, the next one aimed at: forgotten, the user on board it was never seen
      // so)
      for (final step in [..._seen.keys]) {
        final section = step < of.tracker.steps.length ? of.tracker.steps[step].section : null;
        // Moved to another of its lines ([JourneySection.alternatives]): the same ride, whose lists had them all
        final lines = {?section?.line?.id, for (final line in section?.alternatives ?? const <LineSummary>[]) line.id};
        final known = _seenRide[step];
        if (known == null || !lines.contains(known.lineId) || known.from != section?.from?.stopAreaId ||
            known.to != section?.to?.stopAreaId) {
          _seen.remove(step);
          _seenRide.remove(step);
        }
      }
      _seenFor = of.tracker;
    }
    _seenRide[of.step] = (lineId: of.key.lineId, from: of.key.from, to: of.key.to);
    final seen = _seen.putIfAbsent(of.step, () => []);
    for (final ride in rides) {
      final known = seen.indexWhere((other) => sameDeparture(other, ride));
      if (known >= 0) {
        seen[known] = ride;
      } else {
        seen.add(ride);
      }
    }
    _seenAt[of.step] = _now();
    _listed[of.step] = rides;
    // The ride waited for or ridden: when its departures really left, asked with them
    final progress = latest.progress;
    if (of.step == progress.step && (progress.phase == GoPhase.waiting || progress.phase == GoPhase.onBoard)) {
      _askMeasured(of);
    }
  }

  /// When the departures really left the boarding stop (IDFM's new real time, a minute or two after they did, from
  /// the backend's network snapshot: `/lines/{id}/departed`), asked with the departures while they are weighed,
  /// every 30 s at most: the ride's belief weighs them again by these times ([GoInput.measured])
  void _askMeasured(({RideKey key, GoTracker tracker, int step}) of) {
    final now = _now();
    final asked = _measuredAskedAt;
    if (asked != null && now.difference(asked) < const Duration(seconds: 30)) {
      return;
    }
    _measuredAskedAt = now;
    // Its other lines' too: the user may be on one of theirs
    final section = of.tracker.steps[of.step].section;
    final api = ref.read(mobilityApiProvider);
    final lines = [of.key.lineId, for (final other in alternativeKeys(section, of.key)) other.lineId];
    Future.wait([for (final lineId in lines) api.lineDeparted(lineId, from: of.key.from)])
        .then((lists) => [for (final list in lists) ...list])
        .then((departed) {
      if (!ref.mounted || state?.tracker != of.tracker) {
        return;
      }
      _trace?.departed(of.step, departed, _now());
      _measured = (tracker: of.tracker, step: of.step, departed: departed);
    }, onError: (Object error) => debugPrint('GO measured departures unavailable: $error'));
  }

  /// After boarding, the departures of the ride taken a few minutes more (no request of their own: the ones waited for):
  /// the real time of the vehicles that left about then (a late one still at the platform) says which one the user is on
  void _watchBoarded() {
    final current = state;
    final progress = current?.progress;
    final departed = progress?.departedAt;
    final of = _boardKey;
    final keep = current != null && progress!.phase == GoPhase.onBoard && of != null && of.step == progress.step &&
        of.tracker == current.tracker && departed != null && _now().difference(departed) < _boardedWatch;
    if (!keep) {
      _boarded?.close();
      _boarded = null;
      if (progress?.phase != GoPhase.waiting) {
        _boardKey = null;
      }
      return;
    }
    _boarded ??= ref.listen(rideChoicesProvider(rideChoicesKey(of.tracker.steps[of.step].section, of.key)), (_, departures) {
      final rides = departures.value;
      final latest = state;
      if (rides != null && latest != null) {
        _remember(of, rides, latest);
      }
    });
  }

  Future<void> _save() async {
    final current = state;
    if (current == null) {
      return;
    }
    await ref.read(localStoreProvider).writeJson(_storageKey, {
      'journey': current.journey.toJson(),
      'request': current.request.toQuery(),
      'progress': current.progress.toJson(),
      'startedAt': current.startedAt.toIso8601String(),
      'plannedArrival': current.plannedArrival.toIso8601String(),
      'muted': current.muted,
      'keepAwake': current.keepAwake,
      'alightOff': current.alightAlertsOff.toList(),
    });
  }

  /// Session kept on the device, unless it is over (30 min after the arrival, or finished from the notification while
  /// the app wasn't running)
  Future<void> _restore() async {
    final store = ref.read(localStoreProvider);
    if (await ref.read(liveJourneyProvider).stopRequested()) {
      await store.remove(_storageKey);
      return;
    }
    final json = await store.readJson(_storageKey);
    if (json is! Map<String, dynamic> || state != null) {
      return;
    }
    try {
      // Through JSON again: nested objects were stored with their toJson
      final journey = JourneyOption.fromJson(json['journey'] as Map<String, dynamic>);
      final progress = GoProgress.fromJson(json['progress'] as Map<String, dynamic>);
      final end = (progress.arrivedAt ?? journey.arrival.add(progress.shift)).add(const Duration(minutes: 30));
      if (_now().isAfter(end)) {
        await store.remove(_storageKey);
        return;
      }
      _begin(
        journey,
        JourneyRequest.fromQuery((json['request'] as Map).cast<String, String>()),
        muted: json['muted'] == true,
        keepAwake: json['keepAwake'] == true,
        plannedArrival: DateTime.tryParse(json['plannedArrival'] as String? ?? ''),
        progress: progress,
        startedAt: DateTime.tryParse(json['startedAt'] as String? ?? ''),
        alightAlertsOff: {...?(json['alightOff'] as List?)?.cast<int>()},
      );
      // Wherever the user got while the app was gone
      _relocateNext = true;
    } catch (e) {
      debugPrint('GO session unreadable: $e');
      await store.remove(_storageKey);
    }
  }
}

final goControllerProvider = NotifierProvider<GoController, GoState?>(GoController.new);

/// Why GO ended on its own, when it did (G4: no boarding for too long): said on GO's page; null otherwise
class GoEnded extends Notifier<String?> {
  @override
  String? build() => null;

  void set(String? why) => state = why;
}

final goEndedProvider = NotifierProvider<GoEnded, String?>(GoEnded.new);

/// GO's clock: the device's, a simulated one in the tests and when a trace is played again
final goClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);
