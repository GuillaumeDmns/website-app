import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/features/on_board/on_board_belief.dart';

import '../../support/on_board_replay.dart';

/// The vehicles the user really took, looked for from a cold start in the GO traces of `traces/` (out of git, see
/// `go_traces_test.dart`), on the network of `traces/network/` ([TraceNetwork]). Without them (the CI) nothing runs.
/// Run before committing a change to `features/on_board` or `core/tracking`:
///
///     flutter test test/features/on_board/on_board_traces_test.dart
///
/// Checked over all of them together, never trace by trace: the engine is not to be tuned to one trip. The rides are the
/// ones GO saw the user on, the departure taken the one they said (`taken`), the vehicles running made from what the trace
/// knows ([replayOnBoard]); the rivals on the same tracks come from the timetable.
void main() {
  final folder = Directory('traces/network');
  if (!File('${folder.path}/line-paths.json').existsSync()) {
    test('On board traces: none in traces/ (they stay on the developer\'s machine)', () {}, skip: 'no traces/network folder');
    return;
  }
  final network = TraceNetwork(folder);
  final expected = (jsonDecode(File('traces/expected.json').readAsStringSync()) as Map).cast<String, dynamic>();
  final sessions = [
    for (final file in Directory('traces').listSync().whereType<File>().toList()..sort((a, b) => a.path.compareTo(b.path)))
      if (file.path.endsWith('.json') && !file.path.endsWith('expected.json'))
        for (final session in jsonDecode(file.readAsStringSync()) as List) (session as Map).cast<String, dynamic>(),
  ];

  test('the vehicle taken is found, seldom another one said for sure', () {
    var starts = 0;
    var rightLine = 0;
    var listed = 0;
    var sure = 0;
    var wrong = 0;
    for (final session in sessions) {
      final said = (expected[session['id']] as Map?) ?? const {};
      // `awaits`: the real time of that day was wrong, nothing can tell
      if (said['onBoard'] == false || said['awaits'] != null) {
        continue;
      }
      final events = _eventsOf(session);
      final steps = _stepsOf(events);
      for (final (step, from, to) in _ridesOf(events)) {
        final ride = steps[step];
        final truth = _taken(events, step, (said['taken'] as Map?)?['$step'] as String?);
        if (truth == null || !network.knows(ride.line!.id)) {
          continue;
        }
        for (final later in const [0, 60, 120, 180, 300]) {
          final start = from.add(Duration(seconds: later));
          if (to.difference(start) < const Duration(seconds: 45)) {
            break;
          }
          final states = replayOnBoard(events, network, from: start, to: to, prior: 0.9, rides: {step: ride});
          if (states.isEmpty) {
            continue;
          }
          final taken = vehicleIdOf(truth);
          bool isTaken(OnBoardGuess guess) => guess.vehicle?.id == taken;
          final afterAMinute = states.lastWhere((state) => state.at.difference(start) <= const Duration(minutes: 1), orElse: () => states.first).belief;
          final surely = [for (final state in states) ?state.belief.sure];
          starts++;
          rightLine += afterAMinute.lines.firstOrNull?.way.line.id == ride.line!.id ? 1 : 0;
          listed += afterAMinute.guesses.take(3).any(isTaken) ? 1 : 0;
          sure += surely.any(isTaken) ? 1 : 0;
          wrong += surely.any((guess) => !isTaken(guess)) ? 1 : 0;
        }
      }
    }
    // ignore: avoid_print
    print('$starts cold starts: after a minute the right line first $rightLine, the vehicle in the first three $listed; '
        'surely found $sure, surely wrong at a moment $wrong');
    expect(starts, greaterThan(0));
    expect(rightLine / starts, greaterThan(0.75));
    expect(listed / starts, greaterThan(0.75));
    expect(sure / starts, greaterThan(0.6));
    expect(wrong / starts, lessThan(0.08));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('who boarded nothing (at home, on foot) is never said on board', () {
    var windows = 0;
    for (final session in sessions) {
      final events = _eventsOf(session);
      final steps = _stepsOf(events);
      final walkOnly = steps.every((step) => step.kind != SectionKind.transit);
      if ((expected[session['id']] as Map?)?['onBoard'] != false && !walkOnly) {
        continue;
      }
      final last = DateTime.parse(events.last['t'] as String);
      final rides = {
        for (final (index, step) in steps.indexed)
          if (step.kind == SectionKind.transit && step.line != null && network.knows(step.line!.id)) index: step,
      };
      for (var from = DateTime.parse(events.first['t'] as String); from.isBefore(last); from = from.add(const Duration(minutes: 2))) {
        final states = replayOnBoard(events, network, from: from, to: from.add(const Duration(minutes: 3)), prior: 0.1, rides: rides);
        windows += states.isEmpty ? 0 : 1;
        for (final (:at, :belief) in states) {
          expect(belief.aboard, lessThan(0.9), reason: '${session['id']} at $at: $belief');
        }
      }
    }
    // ignore: avoid_print
    print('$windows windows of 3 minutes boarding nothing');
    expect(windows, greaterThan(0));
  }, timeout: const Timeout(Duration(minutes: 5)));
}

List<Map<String, dynamic>> _eventsOf(Map<String, dynamic> session) =>
    [for (final event in session['events'] as List) (event as Map).cast<String, dynamic>()];

/// The journey's steps as GO counts them (its sections but the waits)
List<JourneySection> _stepsOf(List<Map<String, dynamic>> events) {
  final start = events.firstWhere((event) => event['kind'] == 'start');
  final journey = JourneyOption.fromJson((start['journey'] as Map).cast<String, dynamic>());
  return [for (final section in journey.sections) if (section.kind != SectionKind.wait && section.from != null && section.to != null) section];
}

/// When GO had the user on board, and of which step
List<(int, DateTime, DateTime)> _ridesOf(List<Map<String, dynamic>> events) {
  final rides = <(int, DateTime, DateTime)>[];
  (int, DateTime)? current;
  for (final event in events.where((event) => event['kind'] == 'progress')) {
    final at = DateTime.parse(event['t'] as String);
    if (event['phase'] == 'onBoard') {
      current ??= (event['step'] as int, at);
    } else if (current != null) {
      rides.add((current.$1, current.$2, at));
      current = null;
    }
  }
  return rides;
}

/// The departure the user took for the ride [step]: answered in the app, else [said] by hand (its train number or time)
Departure? _taken(List<Map<String, dynamic>> events, int step, String? said) {
  for (final event in events.where((event) => event['kind'] == 'taken' && event['step'] == step)) {
    return Departure.fromJson((event['departure'] as Map).cast<String, dynamic>());
  }
  if (said == null) {
    return null;
  }
  for (final event in events.where((event) => event['kind'] == 'rides' && event['step'] == step)) {
    for (final json in event['rides'] as List) {
      final departure = Ride.fromJson((json as Map).cast<String, dynamic>()).departure;
      if (departure.trainNumber == said || formatClock(departure.time) == said) {
        return departure;
      }
    }
  }
  return null;
}
