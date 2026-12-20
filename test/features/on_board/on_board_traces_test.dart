import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/features/on_board/on_board_seeker.dart';

import '../../support/on_board_replay.dart';

/// The page "Je suis à bord" opened during the rides of the GO traces of `traces/` (out of git, see
/// `go_traces_test.dart`), on the network of `traces/network/` ([TraceNetwork]): 90 s before the train starts rolling, and
/// once on board. Without them (the CI) nothing runs. Run before committing a change to `features/on_board` or
/// `core/tracking`:
///
///     flutter test test/features/on_board/on_board_traces_test.dart
///
/// Checked over all of them together, never trace by trace: the search is not to be tuned to one trip. The user wants
/// their vehicle found within 30 s with a fair GPS (20 December 2026): counted from when it rolls, or the page opens. The
/// departure taken is the one they said (`taken`), the vehicles running are made from what the trace knows
/// ([TraceRealTime]), the rivals on the same tracks from the timetable.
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

  for (final (name, opened, listedAtLeast) in const [('waiting at the platform', -90, 0.8), ('opened on board', 60, 0.7)]) {
    test('$name: the vehicle taken shown within 30 s', () {
      var rides = 0;
      var listed = 0;
      var first = 0;
      var sure = 0;
      var wrong = 0;
      for (final session in sessions) {
        final said = (expected[session['id']] as Map?) ?? const {};
        // `awaits`: the real time of that day was wrong, nothing can tell
        if (said['onBoard'] == false || said['awaits'] != null) {
          continue;
        }
        final events = _eventsOf(session);
        for (final (step, ride) in _stepsOf(events).indexed) {
          final truth = ride.kind != SectionKind.transit || !onBoardModes.contains(ride.line!.mode) || !network.knows(ride.line!.id)
              ? null
              : _taken(events, step, (said['taken'] as Map?)?['$step'] as String?);
          final rolling = truth == null ? null : _rolling(events, truth.time);
          final off = _offAt(events, step);
          if (truth == null || rolling == null || off.difference(rolling).inSeconds < (opened < 0 ? 45 : opened + 45)) {
            continue;
          }
          final from = rolling.add(Duration(seconds: opened));
          final zero = opened < 0 ? rolling : from;
          final taken = vehicleIdOf(truth);
          final states = seekOnBoard(events, network, from: from, to: off, rides: {step: ride});
          final soon = states.where((state) => state.at.difference(zero).inSeconds <= 30).last.search;
          rides++;
          listed += soon.guesses.any((guess) => guess.vehicle?.id == taken) ? 1 : 0;
          first += soon.guesses.firstOrNull?.vehicle?.id == taken ? 1 : 0;
          sure += states.any((state) => state.search.sure && state.search.guesses.first.vehicle?.id == taken) ? 1 : 0;
          wrong += states.any((state) => state.search.sure && state.search.guesses.first.vehicle?.id != taken) ? 1 : 0;
        }
      }
      // ignore: avoid_print
      print('$name: $rides rides, after 30 s the vehicle taken shown in $listed, first in $first; said for sure, right $sure, wrong $wrong');
      expect(rides, greaterThan(0));
      expect(listed / rides, greaterThanOrEqualTo(listedAtLeast));
      expect(wrong / rides, lessThan(0.2));
    }, timeout: const Timeout(Duration(minutes: 5)));
  }

  test('who boarded nothing (at home, on foot) is never said to be in a vehicle', () {
    var minutes = 0;
    for (final session in sessions) {
      final events = _eventsOf(session);
      final steps = _stepsOf(events);
      if ((expected[session['id']] as Map?)?['onBoard'] != false && steps.any((step) => step.kind == SectionKind.transit)) {
        continue;
      }
      final from = DateTime.parse(events.first['t'] as String);
      final to = DateTime.parse(events.last['t'] as String);
      // An hour left running at home is enough
      final states = seekOnBoard(events, network, from: from, to: to.difference(from).inMinutes > 60 ? from.add(const Duration(hours: 1)) : to);
      minutes += states.length ~/ 60;
      for (final (:at, :search, :belief) in states) {
        expect(search.sure, isFalse, reason: '${session['id']} at $at: $belief');
      }
    }
    // ignore: avoid_print
    print('$minutes minutes boarding nothing');
    expect(minutes, greaterThan(0));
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

/// When the train listed at [listed] was first seen rolling by the GPS: two fixes in a row sure of 4 m/s. The real time's
/// measured departure comes up to a minute sooner
DateTime? _rolling(List<Map<String, dynamic>> events, DateTime listed) {
  DateTime? fast;
  for (final event in events.where((event) => event['kind'] == 'fix')) {
    final at = DateTime.parse(event['t'] as String);
    if (at.isBefore(listed.subtract(const Duration(minutes: 1)))) {
      continue;
    }
    final position = positionOf(event);
    if (position.speed - position.speedAccuracy < 4) {
      fast = null;
    } else if (fast != null && at.difference(fast).inSeconds <= 20) {
      return fast;
    } else {
      fast = at;
    }
  }
  return null;
}

/// When GO had the user off the ride [step]
DateTime _offAt(List<Map<String, dynamic>> events, int step) {
  for (final event in events.where((event) => event['kind'] == 'progress')) {
    if ((event['step'] as int) > step) {
      return DateTime.parse(event['t'] as String);
    }
  }
  return DateTime.parse(events.last['t'] as String);
}

/// The departure the user took for the ride [step]: answered in the app, else [said] by hand (its train number or time); as
/// last listed
Departure? _taken(List<Map<String, dynamic>> events, int step, String? said) {
  Departure? taken;
  for (final event in events.where((event) => event['kind'] == 'taken' && event['step'] == step)) {
    taken = Departure.fromJson((event['departure'] as Map).cast<String, dynamic>());
  }
  for (final event in events.where((event) => event['kind'] == 'rides' && event['step'] == step)) {
    for (final json in event['rides'] as List) {
      final departure = Ride.fromJson((json as Map).cast<String, dynamic>()).departure;
      if (taken == null ? said != null && (departure.trainNumber == said || formatClock(departure.time) == said) : vehicleIdOf(departure) == vehicleIdOf(taken)) {
        taken = departure;
      }
    }
  }
  return taken;
}
