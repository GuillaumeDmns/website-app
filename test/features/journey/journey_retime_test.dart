import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/journey/journey_retime.dart';

import '../../support/samples.dart';

void main() {
  final now = DateTime.utc(2026, 10, 10, 8, 0);
  DateTime at(int minutes) => now.add(Duration(minutes: minutes));

  // Walk 5 min to Châtelet, metro 1 planned at 8:10 to Gare de Lyon (8 min), wait, RER A at 8:25 to Nation (6 min)
  final planned = journey([
    walk(at(0), 300),
    transit(at(10), 480, to: gareDeLyon),
    wait(at(18), 420),
    transit(at(25), 360, line: rerA, from: gareDeLyon, to: nation),
  ]);

  RideLookup lookupOf(Map<String, List<Ride>> byLine) => (key) => byLine[key.lineId];

  group('rideKey', () {
    test('starts now for a ride boarded soon, at the minute otherwise', () {
      final section = planned.sections[1];

      expect(rideKey(section, at(3), now), (lineId: 'C01371', from: 'IDFM:70001', to: 'IDFM:70002', after: null));
      expect(rideKey(section, now.add(const Duration(minutes: 12, seconds: 40)), now)!.after, DateTime.utc(2026, 10, 10, 8, 12));
    });

    test('needs a GTFS line and two stop areas', () {
      final unknownLine = planned.sections[1].copyWith(line: const LineSummary(id: '', mode: TransportMode.bus));

      expect(rideKey(unknownLine, now, now), isNull);
      expect(rideKey(planned.sections[0], now, now), isNull);
    });
  });

  test('recognizes the same departure across refreshes', () {
    expect(sameRide(ride(at(10), trainNumber: '1'), ride(at(14), trainNumber: '1')), isTrue);
    expect(sameRide(ride(at(10), trainNumber: '1'), ride(at(10), trainNumber: '2')), isFalse);
    expect(sameRide(ride(at(10), aimed: at(9)), ride(at(12), aimed: at(9))), isTrue);
    expect(sameRide(ride(at(10)), ride(at(12))), isFalse);
  });

  test('finds the planned departure among the next ones', () {
    final rides = [ride(at(4)), ride(at(11), aimed: at(10)), ride(at(16))];

    expect(plannedRide(rides, at(10)), rides[1]);
    expect(plannedRide(rides, at(30)), isNull);
  });

  test('a journey searched with real time: the late train at its real time, not another one scheduled then', () {
    // The direct of 8:11 leaves at 8:14, the stopping train scheduled at 8:13 on time
    final late = ride(at(14), aimed: at(11), trainNumber: '1');
    final stopping = ride(at(13), aimed: at(13), trainNumber: '2');

    expect(plannedRide([stopping, late], at(14)), late);
  });

  test('a vehicle listed twice (a line serving two stops of a stop area): the first one is the planned one, the other '
      'one keeps its own arrival when chosen', () {
    final first = ride(at(10), ride: const Duration(minutes: 6));
    final second = ride(at(10), ride: const Duration(minutes: 10));
    expect(plannedRide([first, second], at(10)), first);
    // The journey on the second one (its arrival at 8:20): that one, not the first
    expect(plannedRide([first, second], at(10), arrival: at(20)), second);

    final retimed = retimeJourney(planned, lookup: lookupOf({'C01371': [first, second]}), now: now, choices: {1: second}).journey;
    expect(retimed.sections[1].arrival, at(20));
  });

  test('two departures of the same minute: the one arriving first is taken, not one leaving later even if sooner there',
      () {
    // Planned on the 8:10 arriving at 8:20; another one leaves 8:10 too and arrives at 8:16, a third at 8:12 for 8:15
    final stopping = ride(at(10), ride: const Duration(minutes: 10));
    final direct = ride(at(10).add(const Duration(seconds: 20)), aimed: at(10), ride: const Duration(minutes: 6));
    final later = ride(at(12), ride: const Duration(minutes: 3));
    final onStopping = journey([walk(at(0), 300), transit(at(10), 600)]);

    final retimed = retimeJourney(onStopping, lookup: lookupOf({'C01371': [stopping, direct, later]}), now: now).journey;
    expect(retimed.sections[1].arrival, direct.arrivalAt);
    // Chosen, the stopping one stays
    final chosen = retimeJourney(onStopping, lookup: lookupOf({'C01371': [stopping, direct, later]}), now: now, choices: {1: stopping});
    expect(chosen.journey.sections[1].arrival, at(20));
  });

  test('keeps the plan when its departures are unknown', () {
    final retimed = retimeJourney(planned, lookup: (_) => null, now: now);

    // The rides keep their times; the walk ends when the metro leaves
    expect(retimed.journey.sections.skip(1).map((section) => section.departure),
        planned.sections.skip(1).map((section) => section.departure));
    expect(retimed.journey.sections.first.departure, at(5));
    expect(retimed.rides.keys, [1, 3]);
    expect(retimed.rides[1]!.ride, isNull);
  });

  test('follows the real time of the planned departures', () {
    final metro = ride(at(12), aimed: at(10));
    final rer = ride(at(27), aimed: at(25), ride: const Duration(minutes: 6));

    final retimed = retimeJourney(planned, lookup: lookupOf({'C01371': [metro], 'C01742': [rer]}), now: now).journey;

    expect(retimed.sections[1].departure, at(12));
    expect(retimed.sections[1].delay, 120);
    expect(retimed.sections[1].realtime, isTrue);
    // The walk leaves later to get there when the metro leaves
    expect(retimed.sections[0].departure, at(7));
    // The wait fills the time until the RER
    expect(retimed.sections[2].departure, metro.arrivalAt);
    expect(retimed.sections[2].arrival, at(27));
    expect(retimed.arrival, at(33));
    expect(retimed.duration, at(33).difference(at(7)).inSeconds);
  });

  test('takes the next departure when the planned one can no longer be caught', () {
    final later = DateTime.utc(2026, 10, 10, 8, 8);
    // Leaving now, the walk ends at 8:13: the metro of 8:10 is gone
    final retimed = retimeJourney(
      planned,
      lookup: lookupOf({'C01371': [ride(at(10)), ride(at(15)), ride(at(20))]}),
      now: later,
    );

    expect(retimed.journey.sections[1].departure, at(15));
    expect(retimed.rides[1]!.earliest, at(13));
  });

  test('skips cancelled departures', () {
    final retimed = retimeJourney(
      planned,
      lookup: lookupOf({'C01371': [ride(at(10), status: DepartureStatus.cancelled), ride(at(14))]}),
      now: now,
    );

    expect(retimed.journey.sections[1].departure, at(14));
  });

  test('takes the departure chosen by the user, with its latest real time', () {
    final chosen = ride(at(20), trainNumber: '42');
    final retimed = retimeJourney(
      planned,
      lookup: lookupOf({'C01371': [ride(at(10)), ride(at(21), aimed: at(20), trainNumber: '42')]}),
      now: now,
      choices: {1: chosen},
    ).journey;

    expect(retimed.sections[1].departure, at(21));
    // The connection: first RER after the metro's arrival
    expect(retimed.sections[3].departure.isBefore(retimed.sections[1].arrival), isFalse);
  });

  test('stops where the departure taken does: an express train skips some of the planned one', () {
    // Planned: the RER A of 8:10 through Gare de Lyon (6 min). The express of 8:11 goes straight to Nation: its
    // schedule shifted by its delay says 8:12 → 8:16, the real time 8:17
    final stopping = journey([transit(at(10), 360, line: rerA, via: [gareDeLyon])]);
    final express = ride(at(12), aimed: at(11), ride: const Duration(minutes: 5)).copyWith(stops: [
      JourneyStop(name: 'Châtelet', lat: chatelet.lat, lon: chatelet.lon, time: at(12)),
      JourneyStop(name: 'Nation', lat: nation.lat, lon: nation.lon, time: at(16)),
    ]);

    final direct = retimeJourney(stopping, lookup: lookupOf({'C01742': [express]}), now: now, choices: {0: express}).journey;

    expect(direct.sections.single.stops.map((stop) => stop.name), ['Châtelet', 'Nation']);
    expect(direct.sections.single.stops.map((stop) => stop.time), [at(12), at(17)]);

    // The other way round: the train taken stops on the way, at its times shifted with it
    final stoppingRide = ride(at(13), aimed: at(12), ride: const Duration(minutes: 6)).copyWith(stops: [
      JourneyStop(name: 'Châtelet', lat: chatelet.lat, lon: chatelet.lon, time: at(13)),
      JourneyStop(name: 'Gare de Lyon', lat: gareDeLyon.lat, lon: gareDeLyon.lon, time: at(16)),
      JourneyStop(name: 'Nation', lat: nation.lat, lon: nation.lon, time: at(19)),
    ]);
    final through = retimeJourney(direct, lookup: lookupOf({'C01742': [stoppingRide]}), now: now, choices: {0: stoppingRide}).journey;

    expect(through.sections.single.stops.map((stop) => stop.name), ['Châtelet', 'Gare de Lyon', 'Nation']);
    expect(through.sections.single.stops[1].time, at(16));

    // Stops not known: the planned ones, at times moved with the departure
    final unknown = retimeJourney(stopping, lookup: lookupOf({'C01742': [ride(at(12), aimed: at(11))]}), now: now).journey;

    expect(unknown.sections.single.stops.map((stop) => stop.name), ['Châtelet', 'Gare de Lyon', 'Nation']);
    expect(unknown.sections.single.stops.first.time, at(12));
  });

  test('moves the later rides after a late one', () {
    final retimed = retimeJourney(
      planned,
      lookup: lookupOf({'C01371': [ride(at(30), aimed: at(10))]}),
      now: now,
    ).journey;

    // Planned at 8:25, the RER (departures unknown) leaves when the traveller gets there
    expect(retimed.sections[3].departure, retimed.sections[1].arrival);
  });

  test('leaves the part already done in GO mode', () {
    final retimed = retimeJourney(
      planned,
      lookup: lookupOf({'C01742': [ride(at(29), aimed: at(25))]}),
      now: at(20),
      from: 3,
    ).journey;

    expect(retimed.sections.take(3), planned.sections.take(3));
    expect(retimed.sections[3].departure, at(29));
    expect(earliestBoarding(planned, 3, now), planned.sections[1].arrival);
  });

  test('shifts the end of a journey', () {
    final shifted = shiftJourney(planned, from: 2, by: const Duration(minutes: 5));

    expect(shifted.sections[1].departure, planned.sections[1].departure);
    expect(shifted.sections[3].departure, at(30));
    expect(shifted.arrival, planned.arrival.add(const Duration(minutes: 5)));
    // Stop times move too
    expect(shifted.sections[3].stops.last.time, planned.sections[3].stops.last.time!.add(const Duration(minutes: 5)));
  });

  group('one card per way', () {
    JourneyOption metroAt(int minutes, {List<LineSummary> alternatives = const []}) => journey([
          walk(at(minutes - 10), 300),
          transit(at(minutes), 480, to: gareDeLyon).copyWith(alternatives: alternatives),
        ]);

    test('the same rides at other times go the same way, other lines or stops do not', () {
      expect(sameWay(metroAt(10), metroAt(20)), isTrue);
      // The same lines doing the ride, whichever is planned
      final rerAWithMetro = journey([transit(at(14), 360, line: rerA, to: gareDeLyon).copyWith(alternatives: [metro1])]);
      expect(sameWay(metroAt(10, alternatives: [rerA]), rerAWithMetro), isTrue);
      // A line in common: the same way (the RER A's other line not found for one of them)
      expect(sameWay(metroAt(10), rerAWithMetro), isTrue);
      expect(sameWay(metroAt(10), journey([transit(at(14), 360, line: rerA, to: gareDeLyon)])), isFalse);
      expect(sameWay(metroAt(10), journey([transit(at(10), 480, to: nation)])), isFalse);
      expect(sameWay(planned, metroAt(10)), isFalse);
      // Nothing to wait for on a walk
      expect(sameWay(journey([walk(at(0), 600)]), journey([walk(at(5), 600)])), isFalse);
    });

    // Châtelet → Gare de Lyon on [line], [alternatives] doing it too
    JourneyOption on(LineSummary line, int minutes, {List<LineSummary> alternatives = const []}) =>
        journey([transit(at(minutes), 360, line: line, to: gareDeLyon).copyWith(alternatives: alternatives)]);
    List<String> linesOf(JourneyOption journey) =>
        [for (final line in [journey.rides.first.line!, ...journey.rides.first.alternatives]) line.id];

    test('the options of one way share all their lines, whichever arrives first', () {
      // The first one without the other line: on its card too
      final ways = byWay(byArrival(withWayLines([on(metro1, 10), on(rerA, 20, alternatives: [metro1])])));

      expect(ways, hasLength(1));
      expect(linesOf(ways.first.journey), [metro1.id, rerA.id]);
      expect(linesOf(ways.first.later.single.journey), [rerA.id, metro1.id]);
    });

    test('an option on two lines joins those on each of them, in any order', () {
      final metro = on(metro1, 10);
      final rer = on(rerA, 20);
      final both = on(bus38, 30, alternatives: [metro1, rerA]);

      for (final options in [[metro, rer, both], [both, metro, rer], [rer, both, metro]]) {
        final shared = withWayLines(options);
        expect(byWay(byArrival(shared)), hasLength(1));
        for (final option in shared) {
          expect(linesOf(option).toSet(), {metro1.id, rerA.id, bus38.id});
          expect(linesOf(option), hasLength(3));
        }
      }
    });

    test('a ride\'s lines only go to the same ride, other ways and walks are left as they are', () {
      final transfer = journey([
        transit(at(10), 480, to: gareDeLyon),
        transit(at(25), 360, line: rerA, from: gareDeLyon, to: nation),
      ]);
      final later = journey([
        transit(at(20), 480, to: gareDeLyon).copyWith(alternatives: [bus38]),
        transit(at(35), 360, line: rerA, from: gareDeLyon, to: nation),
      ]);
      final others = [on(rerA, 5), journey([walk(at(0), 600)])];

      final shared = withWayLines([transfer, later, ...others]);

      expect([for (final ride in shared.first.rides) [for (final line in ride.alternatives) line.id]], [[bus38.id], isEmpty]);
      expect(shared.sublist(1), [later, ...others]);
    });

    test('keeps each way at its first arrival, with the same way\'s later options', () {
      final options = byArrival([metroAt(20), planned, metroAt(10), metroAt(30)]);

      final ways = byWay(options);

      expect(ways.map((way) => way.index), [2, 1]);
      expect(ways.first.later.map((option) => option.index), [0, 3]);
      expect(ways.last.later, isEmpty);
    });
  });

  group('other lines doing a ride', () {
    // Walk 5 min to Châtelet, metro 1 planned at 8:10 to Gare de Lyon (8 min), the RER A doing it too
    final shared = journey([
      walk(at(0), 300),
      transit(at(10), 480, to: gareDeLyon).copyWith(alternatives: [rerA]),
    ]);

    test('merges their departures in the order they leave, each with its line', () {
      final key = (lineId: metro1.id, from: chatelet.id, to: gareDeLyon.id, after: null);
      final other = (lineId: rerA.id, from: chatelet.id, to: gareDeLyon.id, after: null);
      final lookup = lookupOf({metro1.id: [ride(at(10)), ride(at(20))], rerA.id: [ride(at(14))]});

      final merged = mergedRides(key, [other], lookup)!;

      expect(merged.map((ride) => ride.departure.time), [at(10), at(14), at(20)]);
      expect(merged.map((ride) => ride.lineId), [metro1.id, rerA.id, metro1.id]);
      // Its own line's alone, as they are, without others
      expect(mergedRides(key, const [], lookup)!.first.lineId, isNull);
      // Its own unknown: unknown; another one unknown: left out
      expect(mergedRides(other, [key], lookupOf({})), isNull);
      expect(mergedRides(key, [(lineId: 'C09999', from: chatelet.id, to: gareDeLyon.id, after: null)], lookup), hasLength(2));
      expect(alternativeKeys(shared.sections[1], key), [other]);
    });

    test('never takes two lines\' departures for the same one', () {
      final a = ride(at(10)).copyWith(lineId: metro1.id);
      final b = ride(at(10)).copyWith(lineId: rerA.id);

      expect(sameRide(a, b), isFalse);
      expect(sameRide(a, ride(at(10))), isTrue);
    });

    test('keeps the planned departure while it can be caught, even with another line leaving first', () {
      final retimed = retimeJourney(
        shared,
        lookup: lookupOf({metro1.id: [ride(at(10)), ride(at(20))], rerA.id: [ride(at(7)), ride(at(8))]}),
        now: now,
      );

      final section = retimed.journey.sections[1];
      expect(section.departure, at(10));
      expect(section.line, metro1);
      expect(section.alternatives, [rerA]);
      expect(retimed.rides[1]!.alternatives.single.lineId, rerA.id);
    });

    test('takes the first departure catchable among the lines once the planned one is gone, on its line', () {
      // Leaving at 8:08, at the station at 8:13: the metro of 8:10 is gone, the RER A of 8:14 is the first one
      final retimed = retimeJourney(
        shared,
        lookup: lookupOf({
          metro1.id: [ride(at(10)), ride(at(20))],
          rerA.id: [ride(at(14), ride: const Duration(minutes: 4))],
        }),
        now: at(8),
      );

      final section = retimed.journey.sections[1];
      expect(section.departure, at(14));
      expect(section.arrival, at(18));
      expect(section.line, rerA);
      expect(section.alternatives, [metro1]);
      expect(retimed.rides[1]!.ride!.lineId, rerA.id);
    });

    test('of the departures leaving the same minute, the one arriving first, whatever its line', () {
      final retimed = retimeJourney(
        shared,
        lookup: lookupOf({
          metro1.id: [ride(at(15), ride: const Duration(minutes: 8))],
          rerA.id: [ride(at(15), ride: const Duration(minutes: 3))],
        }),
        now: at(8),
      );

      expect(retimed.journey.sections[1].line, rerA);
      expect(retimed.journey.sections[1].arrival, at(18));
    });

    test('takes another line\'s departure chosen by the user', () {
      final chosen = ride(at(20)).copyWith(lineId: rerA.id);
      final retimed = retimeJourney(
        shared,
        lookup: lookupOf({metro1.id: [ride(at(10)), ride(at(20))], rerA.id: [ride(at(20), ride: const Duration(minutes: 3))]}),
        now: now,
        choices: {1: chosen},
      );

      final section = retimed.journey.sections[1];
      expect(section.line, rerA);
      // Its own, not the metro of the same minute
      expect(section.arrival, at(23));
    });

    test('moved to another of its lines, still the same trip: GO follows it there', () {
      // The metro of 8:10 can't be caught from 8:08 (5 min walk): the RER A of 8:14
      final moved = retimeJourney(
        shared,
        lookup: lookupOf({metro1.id: [ride(at(10)), ride(at(20))], rerA.id: [ride(at(14))]}),
        now: at(8),
      ).journey;

      expect(moved.sections[1].line, rerA);
      expect(sameTrip(moved, shared), isTrue);
      expect(sameTrip(shared, moved), isTrue);
      expect(sameTrip(shared, journey([walk(at(0), 300), transit(at(10), 480, line: bus38, to: gareDeLyon)])), isFalse);
      // Its own line's departures now the RER A's
      expect(onLineOf(ride(at(14)).copyWith(lineId: rerA.id), moved.sections[1]), isTrue);
      expect(onLineOf(ride(at(20)).copyWith(lineId: metro1.id), moved.sections[1]), isFalse);
      expect(onLineOf(ride(at(20)), moved.sections[1]), isTrue);
    });
  });
}
