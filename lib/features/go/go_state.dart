import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../../core/api/models.dart';
import '../journey/journey_request.dart';
import 'go_tracker.dart';

/// A journey followed in GO mode
@immutable
class GoState {
  const GoState({
    required this.tracker,
    required this.request,
    required this.progress,
    required this.startedAt,
    required this.plannedArrival,
    this.muted = false,
    this.keepAwake = false,
    this.position,
    this.walkSpeed,
    this.vehicle,
    this.vehicleStep,
    this.realtimeDepartures = false,
    this.inVehicle = false,
    this.alert,
    this.alertAt,
    this.recalculating = false,
    this.error,
    this.retained,
    this.alightAlertsOff = const {},
    this.locationOff = false,
    this.tone,
    this.switched,
  });

  final GoTracker tracker;

  /// Destination and options, to recalculate
  final JourneyRequest request;
  final GoProgress progress;
  final DateTime startedAt;

  /// Arrival planned when GO was started (kept through recalculations and departures chosen), for the arrival summary
  final DateTime plannedArrival;

  /// No sound nor vibration for the alerts
  final bool muted;

  /// The screen stays on
  final bool keepAwake;

  /// Last position fix
  final LatLng? position;

  /// The user's walking pace (m/s), from the fixes' speeds while walking; null until known
  final double? walkSpeed;

  /// Real-time departure of the planned vehicle of the ride [vehicleStep] (the next one)
  final Departure? vehicle;
  final int? vehicleStep;

  /// The departures of the ride [vehicleStep] come with real time: one gone from them has left. Without it, only the
  /// schedule tells when a vehicle should come.
  final bool realtimeDepartures;

  /// On a move, the user rides something faster than the move goes (`GoVehicleSpeed`): the map follows overhead
  final bool inVehicle;

  /// Last alert given, and when
  final GoAlert? alert;
  final DateTime? alertAt;
  final bool recalculating;

  /// Last recalculation failure
  final String? error;

  /// The vehicle of the ride [step] was missed or cancelled and the next one was taken on its own: how much later
  /// the arrival is. Kept while the user waits for it.
  final ({int step, Duration later, bool cancelled})? retained;

  /// Rides (steps) whose getting-off alerts the user turned off ("Alerter quand descendre"): nothing felt for them
  final Set<int> alightAlertsOff;

  /// The device's location is turned off: the schedule leads until it is back
  final bool locationOff;

  /// The warning GO's glance holds (`goGlance`: a tone said stays at least [goToneHold]), kept by the controller
  final GoToneMemo? tone;

  /// GO aimed at another departure of the ride [step] on its own (`GoController._retarget`), the one aimed at before
  /// still to come: said at a glance ([GoWarning.switched]); [headsign] the direction before, to say a new one
  final ({int step, String? headsign})? switched;

  JourneyOption get journey => tracker.journey;

  /// Vehicle of the current ride (null when the next ride is not the current step)
  Departure? get currentVehicle => vehicleStep == progress.step ? vehicle : null;

  GoState copyWith({
    GoTracker? tracker,
    GoProgress? progress,
    bool? muted,
    bool? keepAwake,
    LatLng? position,
    double? walkSpeed,
    Departure? Function()? vehicle,
    int? Function()? vehicleStep,
    bool? realtimeDepartures,
    bool? inVehicle,
    GoAlert? alert,
    DateTime? alertAt,
    bool? recalculating,
    String? Function()? error,
    ({int step, Duration later, bool cancelled})? Function()? retained,
    Set<int>? alightAlertsOff,
    bool? locationOff,
    GoToneMemo? Function()? tone,
    ({int step, String? headsign})? Function()? switched,
  }) =>
      GoState(
        tracker: tracker ?? this.tracker,
        request: request,
        progress: progress ?? this.progress,
        startedAt: startedAt,
        plannedArrival: plannedArrival,
        muted: muted ?? this.muted,
        keepAwake: keepAwake ?? this.keepAwake,
        position: position ?? this.position,
        walkSpeed: walkSpeed ?? this.walkSpeed,
        vehicle: vehicle != null ? vehicle() : this.vehicle,
        vehicleStep: vehicleStep != null ? vehicleStep() : this.vehicleStep,
        realtimeDepartures: realtimeDepartures ?? this.realtimeDepartures,
        inVehicle: inVehicle ?? this.inVehicle,
        alert: alert ?? this.alert,
        alertAt: alertAt ?? this.alertAt,
        recalculating: recalculating ?? this.recalculating,
        error: error != null ? error() : this.error,
        retained: retained != null ? retained() : this.retained,
        alightAlertsOff: alightAlertsOff ?? this.alightAlertsOff,
        locationOff: locationOff ?? this.locationOff,
        tone: tone != null ? tone() : this.tone,
        switched: switched != null ? switched() : this.switched,
      );
}

/// A warning GO's glance said ([GoWarning]), for the step and phase it was said on: when it was first said and last
/// seen (`goGlance` holds it [goToneHold] past both)
@immutable
class GoToneMemo {
  const GoToneMemo({required this.warning, required this.step, required this.phase, required this.since, required this.seen});

  final GoWarning warning;
  final int step;
  final GoPhase phase;
  final DateTime since;
  final DateTime seen;
}

/// What GO's glance warns of, by increasing weight: walking too slowly for the ride ("Pressez le pas", then "Vous allez
/// le rater"), another departure aimed at ("Prenez plutôt le PEBU"), taken back off a vehicle the clock had the user on
/// ("Toujours à …"), the journey made again from where the user is, on GO's own ("Itinéraire recalculé")
enum GoWarning { hurry, late, switched, notBoarded, recalculated }

/// A warning said at a glance holds at least this long, and as long past the last moment it applied: no flicker
/// between "Pressez le pas", "Vous allez le rater" and a turn (GO's header, the notification)
const goToneHold = Duration(seconds: 20);

/// [memo] after [raw], the warning that applies at [now] on [step] in [phase] (null: none): a new one replaces the one
/// held once it was said [goToneHold], at once when weightier; the one held stays [goToneHold] past when it last applied
GoToneMemo? nextToneMemo(GoToneMemo? memo, GoWarning? raw, {required int step, required GoPhase phase, required DateTime now}) {
  final held = memo != null && memo.step == step && memo.phase == phase ? memo : null;
  if (held == null) {
    return raw == null ? null : GoToneMemo(warning: raw, step: step, phase: phase, since: now, seen: now);
  }
  if (raw == held.warning) {
    return GoToneMemo(warning: raw!, step: step, phase: phase, since: held.since, seen: now);
  }
  if (raw != null && (raw.index > held.warning.index || now.difference(held.since) >= goToneHold)) {
    return GoToneMemo(warning: raw, step: step, phase: phase, since: now, seen: now);
  }
  return now.difference(held.seen) < goToneHold ? held : (raw == null ? null : GoToneMemo(warning: raw, step: step, phase: phase, since: now, seen: now));
}

/// How the position fixes of GO come, for the development builds: is the device's GPS giving a fix every second?
@immutable
class GoFixStats {
  const GoFixStats({required this.at, required this.accuracy, this.interval});

  /// When the last fix came
  final DateTime at;

  /// Its accuracy (m)
  final double accuracy;

  /// Mean time between the last fixes, null after the first one
  final Duration? interval;
}

class GoFixStatsController extends Notifier<GoFixStats?> {
  final _times = <DateTime>[];

  @override
  GoFixStats? build() => null;

  void record(DateTime at, double accuracy) {
    _times.add(at);
    if (_times.length > 6) {
      _times.removeAt(0);
    }
    state = GoFixStats(
      at: at,
      accuracy: accuracy,
      interval: _times.length < 2 ? null : _times.last.difference(_times.first) ~/ (_times.length - 1),
    );
  }

  void clear() {
    _times.clear();
    state = null;
  }
}

final goFixStatsProvider = NotifierProvider<GoFixStatsController, GoFixStats?>(GoFixStatsController.new);
