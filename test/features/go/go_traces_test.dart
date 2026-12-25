import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/paris_time.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/features/go/go_controller.dart';
import 'package:website_app/features/go/go_tracker.dart';
import 'package:website_app/features/go/go_departure_identity.dart';

import '../../support/go_replay.dart';

/// Real journeys played again: every session of the GO traces exported into `traces/` (at the root of the app, out of
/// git: the user's trips are no one else's, `.git/info/exclude`), checked against what the user says happened.
/// Without that folder (the CI) nothing runs. Run before committing a change to GO:
///
///     flutter test test/features/go/go_traces_test.dart
///
/// Each export holds the last sessions of the device; the same session in several exports is played once (the
/// longest copy). What happened comes from the trace itself (`taken` events: the train answered once arrived, in the
/// development and beta builds) and from `traces/expected.json`, written by hand for the older traces:
///
///     {
///       "<session id>": {
///         "note": "Bécon → Saint-Lazare, chose the late 15:15 then took the 15:11",
///         "taken": {"1": "134618"},
///         "onBoard": false,
///         "taps": [{"t": "2026-11-26T15:07:30", "step": 1, "train": "135954"}]
///       }
///     }
///
/// `awaits`: why the departure taken can't be checked yet (what data is missing); every other check still runs.
/// `taken`: per ride (step of the journey) the departure taken, by its train number, else its time (`15:11`, local
/// time of the device, scheduled or real); `onBoard: false`: the user boarded nothing (a session left running at home,
/// where an older GO got on board by the clock); `taps`: the departures chosen in a card before the traces kept them
/// (`choose` events), the same way.
///
/// Checked for every session: played to its end; the departure aimed at never swaps back and forth before boarding
/// (A, B, then A again within 3 minutes, the user choosing nothing); never waiting for a departure gone 2.5 min ago
/// without saying it is missed (but for one the user was taken back off, kept 5 min: they may be seated in it); the end
/// reached when the trace reached it; and on board each ride, never before the departure GO follows left (a minute's
/// leeway), that departure the one taken.
void main() {
  final folder = Directory('traces');
  final sessions = _sessions(folder);
  if (sessions.isEmpty) {
    test('GO traces: none in traces/ (they stay on the developer\'s machine)', () {}, skip: 'no traces/ folder');
    return;
  }
  final expected = _expected(File('${folder.path}/expected.json'));

  for (final session in sessions) {
    final id = session['id'] as String;
    final said = expected[id] ?? const <String, Object?>{};
    final note = said['note'];
    test('GO trace $id${note is String ? ': $note' : ''}', () async {
      final events = [for (final event in session['events'] as List) (event as Map).cast<String, Object?>()];
      final seen = _ridesSeen(events);
      final measured = _measured(events);
      final taps = <DateTime, Future<void> Function(GoController)>{};
      for (final tap in (said['taps'] as List?) ?? const []) {
        final map = (tap as Map).cast<String, Object?>();
        final step = map['step'] as int;
        final ride = _find(seen[step] ?? const [], map['train'] as String);
        expect(ride, isNotNull, reason: 'tap ${map['t']}: no departure ${map['train']} seen for the ride $step');
        taps[DateTime.parse(map['t'] as String)] = (controller) => controller.choose(step, ride!, byUser: true);
      }

      final replayed = await replayGoTrace(session, taps: taps);
      expect(replayed, isNotEmpty);
      final tapped = {for (final at in taps.keys) at, for (final event in events) if (event['kind'] == 'choose' && event['byUser'] == true) DateTime.parse(event['t'] as String)};

      // The departure taken for each ride: answered in the app, else written by hand
      final taken = <int, Departure>{};
      for (final event in events.where((event) => event['kind'] == 'taken')) {
        taken[event['step'] as int] = Departure.fromJson((event['departure'] as Map).cast<String, dynamic>());
      }
      for (final MapEntry(:key, :value) in ((said['taken'] as Map?) ?? const {}).entries) {
        final step = int.parse(key as String);
        final ride = _find(seen[step] ?? const [], value as String);
        expect(ride, isNotNull, reason: 'taken: no departure $value seen for the ride $step');
        taken[step] = ride!.departure;
      }

      final summary = <String>[];
      final steps = replayed.last.state.tracker.steps;
      for (final (step, ride) in steps.indexed) {
        if (!ride.isRide) {
          continue;
        }
        // Before boarding: no swapping back and forth on its own
        final aimed = <({DateTime at, String id})>[];
        for (final (:at, :state) in replayed) {
          final progress = state.progress;
          final before = progress.step < step || progress.step == step && progress.phase == GoPhase.waiting;
          final vehicle = state.vehicleStep == step ? state.vehicle : null;
          if (!before || vehicle == null) {
            continue;
          }
          final key = _identity(vehicle);
          if (aimed.isEmpty || aimed.last.id != key) {
            aimed.add((at: at, id: key));
          }
        }
        for (var i = 2; i < aimed.length; i++) {
          final (a, b, c) = (aimed[i - 2], aimed[i - 1], aimed[i]);
          final chosen = tapped.any((at) => !at.isBefore(a.at) && !at.isAfter(c.at.add(const Duration(seconds: 5))));
          expect(a.id == c.id && c.at.difference(a.at) < const Duration(minutes: 3) && !chosen, isFalse,
              reason: 'ride $step: aimed at ${a.id}, ${b.id} then ${c.id} again by ${_clock(c.at)}');
        }

        // Waiting: never for a departure gone minutes ago without a word (missed, the next one kept); not travelling
        // (12 km from the stop), nothing to say
        for (final (:at, :state) in said['onBoard'] == false ? const <GoReplayed>[] : replayed) {
          final progress = state.progress;
          final vehicle = state.vehicleStep == step ? state.vehicle : null;
          // The vehicle the user was taken back off (still at the stop) is kept a while: they may be seated in it, late
          final kept = progress.refusedVehicle;
          final refused = kept != null && vehicle != null && sameVehicleDeparture(vehicle, kept) &&
              vehicle.time.isAfter(at.subtract(const Duration(minutes: 5)));
          if (progress.step == step && progress.phase == GoPhase.waiting && vehicle != null && vehicle.atStop != true && !refused &&
              vehicle.time.isBefore(at.subtract(const Duration(minutes: 2, seconds: 30))) && progress.issue == null) {
            fail('ride $step: at ${_clock(at)} still waiting for ${_identity(vehicle)}, gone at ${_clock(vehicle.time)}');
          }
        }

        // On board: the departure followed, the one taken
        final onBoard = replayed.where((replayed) => replayed.state.progress.step == step && replayed.state.progress.phase == GoPhase.onBoard);
        if (said['onBoard'] == false) {
          expect(onBoard, isEmpty, reason: 'ride $step: on board from ${onBoard.isEmpty ? '' : _clock(onBoard.first.at)}, never boarded');
        }
        if (onBoard.isEmpty) {
          summary.add('ride $step: never on board');
          expect(taken[step], isNull, reason: 'ride $step: taken, never on board');
          continue;
        }
        final last = onBoard.last;
        final section = last.state.tracker.steps[step].section;
        final followed = _closest(seen[step] ?? const [], section, measured[step] ?? const []);
        // The boarding that held: one by the clock taken back (principle 4) doesn't count
        var boarded = replayed.indexWhere((replayed) => identical(replayed, last));
        while (boarded > 0 && replayed[boarded - 1].state.progress.step == step &&
            replayed[boarded - 1].state.progress.phase == GoPhase.onBoard) {
          boarded--;
        }
        final boardedAt = replayed[boarded].at;
        summary.add('ride $step: on board ${_clock(boardedAt)}–${_clock(last.at)}, follows '
            '${followed == null ? '?' : _identity(followed.departure)} (${_clock(section.departure)} → ${_clock(section.arrival)})'
            '${taken[step] == null ? '' : ', taken ${_identity(taken[step]!)}'}');
        // Never on board before it left
        if (followed != null) {
          expect(boardedAt.isBefore(followed.departure.time.subtract(const Duration(seconds: 60))), isFalse,
              reason: 'ride $step: on board at ${_clock(boardedAt)}, ${_identity(followed.departure)} leaving at '
                  '${_clock(followed.departure.time)}');
        }
        // `awaits`: the departure taken can't be told from what this trace holds (the real time saying a train left
        // minutes before it did); checked again once the data says it (a feed of the departures recorded)
        final awaits = said['awaits'];
        if (taken[step] case final truth? when awaits == null) {
          expect(followed != null && sameVehicleDeparture(followed.departure, truth), isTrue,
              reason: 'ride $step: follows ${followed == null ? 'none' : _identity(followed.departure)}, took ${_identity(truth)}');
        } else if (taken[step] != null) {
          summary.add('ride $step: the departure taken not checked, awaiting $awaits');
        }
        // The departure taken, as it left (measured, else as last listed): on board within minutes of its leaving (the
        // user on it, GO saw them leave), off no earlier than shortly before it could get to the alighting stop (a rough
        // fix near it taken for the arrival: 10 December, off at 9:07:37 for a train arriving at 9:09:56)
        final truth = taken[step];
        final takenRide = truth == null ? null : (seen[step] ?? const <Ride>[]).where((ride) => sameVehicleDeparture(ride.departure, truth)).firstOrNull;
        if (truth != null && takenRide != null) {
          final asLeft = _asLeft(takenRide, measured[step] ?? const []);
          expect(boardedAt.isAfter(asLeft.departure.time.add(_boardingLag)), isFalse,
              reason: 'ride $step: on board at ${_clock(boardedAt)}, ${_identity(truth)} left at ${_clock(asLeft.departure.time)}');
          final arrival = asLeft.arrivalAt ?? asLeft.stops.lastOrNull?.time;
          final after = replayed.indexWhere((replayed) => identical(replayed, last)) + 1;
          final off = after < replayed.length && replayed[after].state.progress.step > step ? replayed[after].at : null;
          if (arrival != null && off != null) {
            summary.add('ride $step: off at ${_clock(off)}, ${_identity(truth)} due at ${_clock(arrival)}');
            expect(off.isBefore(arrival.subtract(_alightingLead)), isFalse,
                reason: 'ride $step: off at ${_clock(off)}, ${_identity(truth)} due at ${_clock(arrival)}');
          }
        }
      }

      // Never off the way while the last fix may still be on the line of the ride just left (principle 8)
      final fixes = [for (final event in events) if (event['kind'] == 'fix') event];
      for (final (:at, :state) in replayed) {
        final progress = state.progress;
        if (progress.issue != GoIssue.offRoute || progress.phase != GoPhase.moving || progress.step == 0) {
          continue;
        }
        final ride = state.tracker.steps[progress.step - 1];
        final fix = fixes.lastWhere((fix) => !DateTime.parse(fix['t'] as String).isAfter(at), orElse: () => const {});
        if (!ride.isRide || fix.isEmpty) {
          continue;
        }
        final projection = ride.line.project(LatLng((fix['lat'] as num).toDouble(), (fix['lon'] as num).toDouble()));
        final accuracy = (fix['accuracy'] as num).toDouble();
        expect(projection != null && projection.distance - accuracy <= 50 && projection.along < ride.line.length, isFalse,
            reason: 'step ${progress.step}: off the way at ${_clock(at)}, the fix on the ride\'s line');
      }

      if (events.any((event) => event['kind'] == 'progress' && event['phase'] == 'arrived')) {
        expect(replayed.any((replayed) => replayed.state.progress.phase == GoPhase.arrived), isTrue, reason: 'never arrived');
      }
      // ignore: avoid_print
      print('$id\n  ${summary.join('\n  ')}');
    });
  }
}

/// Seen on board this long after the departure taken left, GO saw the user leave late
const _boardingLag = Duration(minutes: 4);

/// Off this long before the departure taken was due at the alighting stop, GO had the user get off early (the real
/// time's arrival is no measure: a train often gets in a minute early)
const _alightingLead = Duration(minutes: 2);

/// The sessions of every export in [folder], each once (its longest copy), in time order
List<Map<String, Object?>> _sessions(Directory folder) {
  if (!folder.existsSync()) {
    return const [];
  }
  final byId = <String, Map<String, Object?>>{};
  final files = folder.listSync().whereType<File>().where((file) => file.path.endsWith('.json') && !file.path.endsWith('expected.json'));
  for (final file in files) {
    final json = jsonDecode(file.readAsStringSync());
    for (final session in json is List ? json : const []) {
      final map = (session as Map).cast<String, Object?>();
      final id = map['id'];
      final events = map['events'];
      if (id is! String || events is! List || !events.any((event) => event is Map && event['kind'] == 'start')) {
        continue;
      }
      final known = byId[id];
      if (known == null || (known['events'] as List).length < events.length) {
        byId[id] = map;
      }
    }
  }
  return byId.values.toList()..sort((a, b) => (a['id'] as String).compareTo(b['id'] as String));
}

Map<String, Map<String, Object?>> _expected(File file) {
  if (!file.existsSync()) {
    return const {};
  }
  final json = jsonDecode(file.readAsStringSync()) as Map;
  return {for (final MapEntry(:key, :value) in json.entries) key as String: (value as Map).cast<String, Object?>()};
}

/// The departures received for each ride, each once with its last known times (gone from the lists once left)
Map<int, List<Ride>> _ridesSeen(List<Map<String, Object?>> events) {
  final seen = <int, List<Ride>>{};
  for (final event in events.where((event) => event['kind'] == 'rides')) {
    final list = seen.putIfAbsent(event['step'] as int, () => []);
    for (final json in event['rides'] as List) {
      final ride = Ride.fromJson((json as Map).cast<String, dynamic>());
      final known = list.indexWhere((other) => sameDeparture(other, ride));
      known >= 0 ? list[known] = ride : list.add(ride);
    }
  }
  return seen;
}

/// A departure by its train number, else by its time in Paris (`15:11`), scheduled or real
Ride? _find(List<Ride> rides, String said) {
  final byNumber = rides.where((ride) => ride.departure.trainNumber == said).firstOrNull;
  if (byNumber != null) {
    return byNumber;
  }
  return rides
      .where((ride) => formatClock(ride.departure.time) == said || ride.departure.aimedTime != null && formatClock(ride.departure.aimedTime!) == said)
      .firstOrNull;
}

/// The departures measured leaving each ride's stop (`departed` events), each once
Map<int, List<DepartedRide>> _measured(List<Map<String, Object?>> events) {
  final measured = <int, List<DepartedRide>>{};
  for (final event in events.where((event) => event['kind'] == 'departed')) {
    final list = measured.putIfAbsent(event['step'] as int, () => []);
    for (final json in event['departed'] as List) {
      final departed = DepartedRide.fromJson((json as Map).cast<String, dynamic>());
      list.removeWhere((other) => other.trainNumber == departed.trainNumber && other.aimedTime == departed.aimedTime);
      list.add(departed);
    }
  }
  return measured;
}

/// [ride] as it left: on its measured time ([measured], found as the ride's belief finds it), its stops shifted as much,
/// as the journey follows a departure known to have left (`RideBelief.likeliest`); else as last listed
Ride _asLeft(Ride ride, List<DepartedRide> measured) {
  final departure = ride.departure;
  final found = measured.where((measured) => departure.trainNumber != null
      ? measured.trainNumber == departure.trainNumber
      : measured.aimedTime != null && measured.aimedTime == departure.aimedTime).firstOrNull;
  if (found == null) {
    return ride;
  }
  final shift = found.leftAt.difference(departure.time);
  return ride.copyWith(
    departure: departure.copyWith(time: found.leftAt),
    arrivalAt: ride.arrivalAt?.add(shift),
    stops: [for (final stop in ride.stops) stop.copyWith(time: stop.time?.add(shift))],
  );
}

/// Of [rides], the one closest to leaving at [departure] and arriving at [arrival]: the one the journey follows. A
/// departure measured leaving ([measured]) is the journey's on that time: a ghost listed at the same minute as the train
/// taken (7 December, the NOPE of 18:09 "delayed" to 18:22) is not the one followed on the time it really left.
Ride? _closest(List<Ride> rides, JourneySection section, List<DepartedRide> measured) {
  // The journey on a departure takes its stops (a direct train's few): those first, then the closest times (a train's
  // real time moves on after it was chosen)
  final names = [for (final stop in section.stops) stop.name];
  bool sameStops(Ride ride) => names.length < 2 || ride.stops.length < 2 || _sameNames([for (final stop in ride.stops) stop.name], names);
  final candidates = rides.where(sameStops).toList();
  Ride? best;
  Duration? bestGap;
  for (final listed in candidates.isEmpty ? rides : candidates) {
    final ride = _asLeft(listed, measured);
    final arrives = ride.arrivalAt ?? ride.stops.lastOrNull?.time;
    final gap = ride.departure.time.difference(section.departure).abs() +
        (arrives == null ? Duration.zero : arrives.difference(section.arrival).abs());
    if (bestGap == null || gap < bestGap) {
      best = listed;
      bestGap = gap;
    }
  }
  return best;
}

bool _sameNames(List<String> a, List<String> b) => a.length == b.length && [for (var i = 0; i < a.length; i++) a[i] == b[i]].every((same) => same);

String _identity(Departure departure) => [
      ?departure.trainNumber,
      ?departure.mission,
      formatClock(departure.aimedTime ?? departure.time),
    ].join(' ');

String _clock(DateTime time) {
  final local = parisTime(time);
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
}
