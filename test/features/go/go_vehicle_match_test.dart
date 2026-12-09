import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/go/go_vehicle_match.dart';
import 'package:website_app/features/go/go_tracker.dart';

import '../../support/samples.dart';

typedef _Position = ({DateTime time, double along});

void main() {
  final start = DateTime.utc(2026, 10, 30, 7, 10);
  DateTime at(int seconds) => start.add(Duration(seconds: seconds));

  const vincennes = StopAreaSummary(id: 'IDFM:70004', name: 'Vincennes', lat: 48.8474, lon: 2.4334);
  const fontenay = StopAreaSummary(id: 'IDFM:70005', name: 'Fontenay-sous-Bois', lat: 48.8432, lon: 2.4878);

  /// A train of the RER A leaving Châtelet at [departs], stopping at [stops]
  Ride train(String number, DateTime departs, List<StopAreaSummary> stops) => ride(departs, trainNumber: number).copyWith(stops: [
        for (final (index, stop) in stops.indexed)
          JourneyStop(name: stop.name, lat: stop.lat, lon: stop.lon, time: departs.add(Duration(minutes: 3 * index))),
      ]);

  /// The ride followed in GO: along the tracks through [through], stopping where [followed] does
  GoStep stepOf(Ride followed, List<StopAreaSummary> through, {StopAreaSummary to = nation}) =>
      GoStep(transit(followed.departure.time, 600, line: rerA, to: to, via: through).copyWith(stops: followed.stops), 0);

  /// Fixes every 3 s along [step]'s way at [speeds] (m/s, one per fix), from [from]; where they end
  _Position travel(VehicleMatch guess, GoStep step, _Position from, List<double> speeds) {
    var (:time, :along) = from;
    for (final speed in speeds) {
      guess.observe(time, step.line.pointAt(along), speed: speed, accuracy: 10);
      along += speed * 3;
      time = time.add(const Duration(seconds: 3));
    }
    return (time: time, along: along);
  }

  // From Châtelet to Nation: the stopping train of 7:10 through Gare de Lyon, the express of 7:10:30 straight there
  final stopping = train('1', at(0), [chatelet, gareDeLyon, nation]);
  final express = train('2', at(30), [chatelet, nation]);
  final onStopping = stepOf(stopping, [gareDeLyon]);
  final onExpress = stepOf(express, [gareDeLyon]);
  final lyon = onStopping.stopAlongs[1];

  test('the departure that left when the user did, among those seen at the stop', () {
    final later = train('3', at(150), [chatelet, nation]);
    final rides = [stopping, later, train('4', at(600), [chatelet, nation]), ride(at(140), trainNumber: '5').copyWith(arrivalAt: null)];

    // Seen leaving at 7:12:35: the train of 7:12:30, not the one followed two minutes before (nor one leaving too far
    // from then, nor one whose stops and arrival aren't known)
    final guess = VehicleMatch.start(0, onStopping, rides, departed: at(155));
    expect(guess.candidates, [stopping, later]);
    expect(guess.better, later);
    guess.follow(later);
    expect(guess.better, isNull);

    // Seen leaving when the one followed did: nothing to change
    expect(VehicleMatch.start(0, onStopping, rides, departed: at(5)).better, isNull);
  });

  test('an earlier train with the same stops: that one, not the one followed early', () {
    // Waiting for the stopping train of 7:19, the user takes the one of 7:10 (the line L at Saint-Lazare): another
    // train number
    final planned = train('9', at(540), [chatelet, gareDeLyon, nation]);
    final guess = VehicleMatch.start(0, stepOf(planned, [gareDeLyon]), [stopping, planned],
        departed: at(30), followed: planned.departure);
    expect(guess.candidates, [stopping]);
    expect(guess.better, stopping);

    // The train followed by its number, whatever its time: nothing to change
    final late = stopping.copyWith(departure: stopping.departure.copyWith(time: at(240)));
    expect(VehicleMatch.start(0, onStopping, [late], departed: at(250), followed: stopping.departure).better, isNull);

    // A metro: no numbers, the same stops 9 min apart are another one
    Ride metro(Ride train) => train.copyWith(departure: train.departure.copyWith(trainNumber: null));
    final unnumbered = VehicleMatch.start(0, stepOf(metro(planned), [gareDeLyon]), [metro(stopping), metro(planned)],
        departed: at(30), followed: metro(planned).departure);
    expect(unnumbered.better, metro(stopping));
  });

  test('the departure aimed at left at another time: the one that left when the user did, if any', () {
    final aimedLater = departure(at(600), trainNumber: '9');

    expect(VehicleMatch.start(0, onStopping, [stopping, express], departed: at(25), followed: aimedLater).better, express);
    expect(VehicleMatch.start(0, onStopping, [express], departed: at(-60), followed: aimedLater).better, isNull);
  });

  test('two trains with nothing to tell them apart: the one aimed at', () {
    // The same stops, 20 s apart, seen leaving between them
    final close = train('3', at(20), [chatelet, gareDeLyon, nation]);
    expect(VehicleMatch.start(0, onStopping, [stopping, close], departed: at(12), followed: stopping.departure).better, isNull);
    expect(VehicleMatch.start(0, onStopping, [stopping, close], departed: at(12), followed: close.departure).better, isNull);
    expect(VehicleMatch.start(0, onStopping, [stopping, close], departed: at(8), followed: close.departure).better, isNull);
  });

  test('a station run through: not the train stopping there', () {
    // Left 30 s apart: the times alone don't tell them apart
    final guess = VehicleMatch.start(0, onStopping, [stopping, express], departed: at(10));
    expect(guess.better, isNull);

    // At 15 m/s by Gare de Lyon
    travel(guess, onStopping, (time: at(150), along: lyon - 600), List.filled(30, 15));

    expect(guess.better, express);
  });

  test('a stop at a station only the stopping train serves: maybe a signal, a weak sign alone changes nothing', () {
    final guess = VehicleMatch.start(0, onExpress, [stopping, express], departed: at(25));
    expect(guess.better, isNull);

    // Slowing down by Gare de Lyon, 30 s there, leaving again
    var position = travel(guess, onExpress, (time: at(150), along: lyon - 400), [15, 15, 15, 15, 12, 9, 6, 3]);
    position = travel(guess, onExpress, position, List.filled(10, 0));
    travel(guess, onExpress, position, [2, 5, 8, 11, 14, 15, 15, 15, 15, 15, 15, 15]);

    expect(guess.better, isNull);
  });

  test('fixes too far apart, too slow or too blurred tell nothing', () {
    // Before Gare de Lyon, then 40 s later past it: it may have stopped in between
    final sparse = VehicleMatch.start(0, onStopping, [stopping, express], departed: at(10));
    var position = travel(sparse, onStopping, (time: at(150), along: lyon - 300), [15, 15]);
    travel(sparse, onStopping, (time: position.time.add(const Duration(seconds: 37)), along: lyon + 300), [15, 15]);
    expect(sparse.better, isNull);

    // Through it at 4 m/s (works on the line)
    final slow = VehicleMatch.start(0, onStopping, [stopping, express], departed: at(10));
    travel(slow, onStopping, (time: at(150), along: lyon - 300), List.filled(60, 4));
    expect(slow.better, isNull);

    // Fixes within 400 m only: never surely before nor beyond the station
    final blurred = VehicleMatch.start(0, onStopping, [stopping, express], departed: at(10));
    for (var k = 0; k < 30; k++) {
      blurred.observe(at(150 + 3 * k), onStopping.line.pointAt(lyon - 600 + 45.0 * k), speed: 15, accuracy: 400);
    }
    expect(blurred.better, isNull);
  });

  test('rough fixes say what their accuracy can\'t explain: through a station at 15 m/s within 80 m, the express', () {
    // Bécon → Saint-Lazare, Nov 30: only the network's positions on board, 40 to 150 m, the direct running through
    // Asnières, Clichy and Pont Cardinet at 18 m/s
    final rough = VehicleMatch.start(0, onStopping, [stopping, express], departed: at(10));
    for (var k = 0; k < 30; k++) {
      rough.observe(at(150 + 3 * k), onStopping.line.pointAt(lyon - 600 + 45.0 * k), speed: 15, accuracy: 80);
    }
    expect(rough.better, express);
  });

  test('the same stops: nothing to tell them apart but the time', () {
    final other = train('3', at(40), [chatelet, gareDeLyon, nation]);
    final guess = VehicleMatch.start(0, onStopping, [stopping, other], departed: at(10));

    travel(guess, onStopping, (time: at(150), along: lyon - 600), List.filled(30, 15));

    expect(guess.better, isNull);
  });

  test('a stop at a signal changes nothing; a station run through says the express', () {
    // To Fontenay: the stopping train serves Gare de Lyon, Nation and Vincennes, the express only Nation
    final everyStation = train('1', at(0), [chatelet, gareDeLyon, nation, vincennes, fontenay]);
    final fewStations = train('2', at(30), [chatelet, nation, fontenay]);
    final step = stepOf(fewStations, [gareDeLyon, nation, vincennes], to: fontenay);
    double alongOf(StopAreaSummary stop) => step.line.project(LatLng(stop.lat, stop.lon))!.along;
    final guess = VehicleMatch.start(0, step, [everyStation, fewStations], departed: at(30));
    expect(guess.better, isNull);

    // Held 30 s at a signal by Gare de Lyon: a weak sign, the express still
    var position = travel(guess, step, (time: at(150), along: alongOf(gareDeLyon) - 300), List.filled(6, 15));
    position = travel(guess, step, position, List.filled(10, 0));
    position = travel(guess, step, position, List.filled(12, 15));
    expect(guess.better, isNull);

    // Through Vincennes at full speed: the express, surely
    travel(guess, step, (time: position.time, along: alongOf(vincennes) - 600), List.filled(30, 20));
    expect(guess.better, isNull);
  });

  group('from the platform on', () {
    // The planned train of 7:10 six minutes late, seated in it at the platform; another one leaves on time at 7:11
    final late = train('1', at(360), [chatelet, gareDeLyon, nation]).copyWith(
        departure: departure(at(360), aimed: at(0), trainNumber: '1').copyWith(atStop: true));
    final onTime = train('2', at(60), [chatelet, gareDeLyon, nation]);
    final step = stepOf(train('1', at(0), [chatelet, gareDeLyon, nation]), [gareDeLyon]);

    test('a train gone while the user stays at the platform is not theirs', () {
      // Its real time a little off: said leaving at 7:11:30
      final lateSoon = late.copyWith(departure: late.departure.copyWith(time: at(90), atStop: null));
      final match = VehicleMatch(0, step)..seen([lateSoon, onTime], at(-120));
      for (var second = 0; second <= 150; second += 30) {
        match.stillAtPlatform(at(second));
      }
      // Leaving assumed at 7:11 (underground, no GPS to see it), when the other one left: not that one
      match.departed(at(60));
      expect(match.candidates, containsAll([lateSoon, onTime]));
      expect(match.better, isNull);
      match.follow(onTime);
      expect(match.better, lateSoon);

      // Had the user not been seen still on the platform, nothing to tell them apart
      final unseen = VehicleMatch.start(0, step, [lateSoon, onTime], departed: at(60));
      unseen.follow(onTime);
      expect(unseen.better, isNull);
    });

    test('a departure chosen while waiting is the one aimed at from then on; left with another one, that one', () {
      // Waiting for the 7:11 on time, the user chose the late 7:10 leaving at 7:16, then left at 7:11 all the same
      final later = late.copyWith(departure: late.departure.copyWith(atStop: null));
      final match = VehicleMatch(0, step, followed: onTime.departure)..seen([onTime, later], at(0));
      match.follow(later);
      match.departed(at(60));
      expect(match.better, onTime);
    });

    test('a train the real time says is at the platform has not left, however late its time', () {
      final match = VehicleMatch(0, step)
        ..seen([late.copyWith(departure: late.departure.copyWith(time: at(30))), onTime], at(240));
      match.stillAtPlatform(at(300));
      match.departed(at(330));
      expect(match.better, isNull);
    });

    test('a train late to leave, said at the stop until the user left with it: that one, whatever its time', () {
      // Its time still says 7:10 (never updated), the real time says it has arrived at 7:16 (IDFM's new real time); the
      // user leaves at 7:16:20, aiming at the 7:11 gone long before
      final standing = late.copyWith(departure: late.departure.copyWith(time: at(0), status: DepartureStatus.arrived));
      final match = VehicleMatch(0, step, followed: onTime.departure)..seen([standing, onTime], at(360));
      match.departed(at(380), measured: true);
      expect(match.better, standing);
    });

    test('a train the real time says has left left by then, whatever its time', () {
      // Its time still says 7:20, but the real time says it has left at 7:16:30 (IDFM's new real time); the user left
      // at 7:16:20
      final gone = train('3', at(600), [chatelet, gareDeLyon, nation]);
      final match = VehicleMatch(0, step, followed: onTime.departure)
        ..seen([gone, onTime], at(300))
        ..seen([gone.copyWith(departure: gone.departure.copyWith(status: DepartureStatus.departed, atStop: false))], at(390));
      match.departed(at(380), measured: true);
      expect(match.better?.departure.trainNumber, '3');
    });

    test('measured leaving with the user, a minute or two later: the train its time had said gone long before', () {
      // The trace of 30 November at Saint-Lazare: the 7:10 said gone at 7:10 (its time never updated), the user leaving
      // at 7:16:20 with it; GO follows the 7:11 it aimed at, until the real time measures the 7:10 leaving at 7:16:18
      final stale = late.copyWith(departure: late.departure.copyWith(time: at(0), atStop: null));
      final match = VehicleMatch(0, step, followed: onTime.departure)..seen([stale, onTime], at(-60));
      match.departed(at(380), measured: true);
      expect(match.candidates, isNot(contains(stale)));
      expect(match.better, isNull);

      match.measured([DepartedRide(trainNumber: '1', aimedTime: at(0), leftAt: at(378))]);

      expect(match.candidates, contains(stale));
      // Followed on when it really left, its stops shifted as much: on its stale time the user would seem behind it
      final better = match.better;
      expect(better?.departure.trainNumber, '1');
      expect(better?.departure.time, at(378));
      expect(better?.stops.first.time, stale.stops.first.time!.add(const Duration(seconds: 378)));
    });

    test('measured leaving before the user, still on the platform: not theirs', () {
      // Its time still says 7:16, the real time measured it leaving at 7:13 while the user waits on the platform; the
      // user leaves at 7:16 with the next one, leaving at 7:15:50
      final measuredEarly = late.copyWith(departure: late.departure.copyWith(atStop: null));
      final next = train('3', at(350), [chatelet, gareDeLyon, nation]);
      final match = VehicleMatch(0, step)..seen([measuredEarly, next], at(0));
      match.measured([DepartedRide(trainNumber: '1', aimedTime: at(0), leftAt: at(180))]);
      for (var second = 240; second <= 330; second += 30) {
        match.stillAtPlatform(at(second));
      }
      match.departed(at(360));
      match.follow(measuredEarly);
      expect(match.better, next);
    });

    test('measured leaving after a fix already saw the user away from the stop: not theirs', () {
      // The user, assumed to leave at 7:16 (rough fixes), seen down the line at 7:16:30; the train followed is measured
      // leaving at 7:16:40, the other one at 7:15:50
      final first = train('1', at(350), [chatelet, gareDeLyon, nation]);
      final second = train('2', at(400), [chatelet, gareDeLyon, nation]);
      final match = VehicleMatch(0, step, followed: second.departure)..seen([first, second], at(300));
      match.departed(at(360), seenAway: at(390));
      expect(match.better, isNull);

      match.measured([
        DepartedRide(trainNumber: '1', aimedTime: at(350), leftAt: at(350)),
        DepartedRide(trainNumber: '2', aimedTime: at(400), leftAt: at(400)),
      ]);

      expect(match.better?.departure.trainNumber, '1');
    });

    test('measured by its scheduled time when it has no number', () {
      final bus = ride(at(60), aimed: at(0)).copyWith(stops: onTime.stops);
      final match = VehicleMatch(0, step)..seen([bus], at(0));
      match.departed(at(400), measured: true);
      expect(match.candidates, isEmpty);

      match.measured([DepartedRide(aimedTime: at(0), leftAt: at(395))]);

      expect(match.candidates, [bus]);
    });

    test('not measured leaving though a later one was: it had not left, the one followed or not', () {
      // 7 December at Saint-Lazare: the NOPE of 18:09 "delayed" to the coming minute until 18:22, never gone; the NOPE
      // of 18:22 measured leaving at 18:22:46 with the user. Both listed at 7:16 when the user left; the ghost aimed at
      final ghost = train('1', at(360), [chatelet, gareDeLyon, nation])
          .copyWith(departure: departure(at(360), aimed: at(-420), trainNumber: '1', status: DepartureStatus.delayed));
      final taken = train('3', at(360), [chatelet, gareDeLyon, nation]);
      final match = VehicleMatch(0, step, followed: ghost.departure)..seen([ghost, taken], at(300));
      match.departed(at(360), seenAway: at(540));
      expect(match.better, isNull);

      match.measured([DepartedRide(trainNumber: '3', aimedTime: at(360), leftAt: at(406))]);

      final better = match.better;
      expect(better?.departure.trainNumber, '3');
      // On the time it left, its arrival too
      expect(better?.departure.time, at(406));
      expect(better?.arrivalAt, taken.arrivalAt!.add(const Duration(seconds: 46)));
    });

    test('measured after all, a late train whose time was not updated: its absence said nothing', () {
      final stale = train('1', at(0), [chatelet, gareDeLyon, nation]);
      final other = train('3', at(60), [chatelet, gareDeLyon, nation]);
      final match = VehicleMatch(0, step)..seen([stale, other], at(-60));
      match.measured([DepartedRide(trainNumber: '3', aimedTime: at(60), leftAt: at(60))]);
      expect(match.scoreOf(stale), -8);
      match.measured([
        DepartedRide(trainNumber: '3', aimedTime: at(60), leftAt: at(60)),
        DepartedRide(trainNumber: '1', aimedTime: at(0), leftAt: at(200)),
      ]);
      expect(match.scoreOf(stale), 0);
    });

    test('a metro listed without its stops: the one that left with the user, by where it arrives', () {
      // 6 December at Les Sablons, metro 1: the real time gives no stops; the 19:20 taken, the 19:23 aimed at
      Ride metro(int seconds) => ride(at(seconds), aimed: null).copyWith(departure: departure(at(seconds)).copyWith(aimedTime: null));
      final taken = metro(14);
      final aimed = metro(204);
      final match = VehicleMatch.start(0, step, [taken, aimed], departed: at(30), seenAway: at(80), followed: aimed.departure);
      expect(match.candidates, [taken, aimed]);
      expect(match.better, taken);
    });

    test('one leaving minutes after the user did had not left', () {
      final match = VehicleMatch.start(0, step, [onTime, late.copyWith(departure: late.departure.copyWith(time: at(220), atStop: null))],
          departed: at(60));
      expect(match.candidates, hasLength(2));
      // The planned one (7:10, its real time 7:13:40) is followed until then: the one that left with the user instead
      expect(match.better, onTime);
    });

    test('on board, the real time says another one is still at the stop: not that one', () {
      // Leaving 45 s after the user by its real time: not the one they left on, however soon after it is said there
      final other = train('3', at(120), [chatelet, gareDeLyon, nation]);
      // The late one aimed at is none of them: the one that left with the user
      final match = VehicleMatch.start(0, step, [onTime, other], departed: at(75), followed: late.departure);
      expect(match.better, onTime);
      match.follow(onTime);
      expect(match.better, isNull);
      match.seen([other.copyWith(departure: other.departure.copyWith(atStop: true))], at(150), userGone: true);
      expect(match.better, isNull);
      match.follow(other);
      expect(match.better, onTime);
    });

    test('the one the user left on still said at the stop just after: the real time late, not another one', () {
      // T6 at Mail de la Plaine, 4 December 2026: the tram of 18:26 taken (the next one aimed at), still "at the
      // stop" for the minute after it left with the user
      final taken = ride(at(0)).copyWith(stops: onTime.stops);
      final next = ride(at(150)).copyWith(stops: onTime.stops);
      // Assumed leaving then (no fix moving near the stop), the next one only less likely by its time
      final match = VehicleMatch.start(0, step, [taken, next], departed: at(0), measured: false, followed: next.departure);
      match.follow(taken);
      match.seen([taken.copyWith(departure: taken.departure.copyWith(atStop: true)), next], at(40), userGone: true);
      match.seen([taken.copyWith(departure: taken.departure.copyWith(atStop: true)), next], at(70), userGone: true);
      expect(match.better, isNull);
      // Still said there minutes later: then it is not the one
      match.seen([taken.copyWith(departure: taken.departure.copyWith(atStop: true)), next], at(150), userGone: true);
      expect(match.better, next);
    });

    test('behind where the one followed should be: maybe a slowdown, never another train on its own', () {
      // Same stops, 2 min 30 apart, following the one of 7:11: at 7:14 and 7:15 the user is only where the later one
      // should be, as the one of 7:11 would be had it slowed down
      final next = train('3', at(210), [chatelet, gareDeLyon, nation]);
      final match = VehicleMatch.start(0, step, [onTime, next], departed: at(135));
      match.follow(onTime);
      final lyonAt = step.line.project(LatLng(gareDeLyon.lat, gareDeLyon.lon))!.along;
      match.observe(at(240), step.line.pointAt(lyonAt * 0.4), speed: 10, accuracy: 10);
      match.observe(at(300), step.line.pointAt(lyonAt * 0.7), speed: 10, accuracy: 10);
      expect(match.better, isNull);
    });

    test('surely the one once ahead of every other by a strong sign\'s worth: kept until the alighting stop', () {
      // Still on the platform after the one of 7:10 left, seen leaving at 7:12:35 with the one of 7:12:30
      final later = train('3', at(150), [chatelet, gareDeLyon, nation]);
      final match = VehicleMatch(0, step, followed: late.departure)..seen([onTime, later], at(-60));
      for (var second = 0; second <= 120; second += 30) {
        match.stillAtPlatform(at(second));
      }
      match.departed(at(155), measured: true);
      expect(match.better, later);
      // Even should the journey be moved back to the other one, the one surely taken
      match.follow(onTime);
      expect(match.better, later);
      match.follow(later);
      expect(match.better, isNull);
    });

    test('a late train is expected where its delay puts it, once: its stops already have it', () {
      // The 7:10 three minutes late (its stops' times shifted by it, as the backend gives them), the 7:15 on time; at 7:16
      // the user is at Gare de Lyon, where the late one is (3 min a stop), just leaving for the other
      final lateStops = [
        for (final (index, stop) in [chatelet, gareDeLyon, nation].indexed)
          JourneyStop(name: stop.name, lat: stop.lat, lon: stop.lon, time: at(180).add(Duration(minutes: 3 * index))),
      ];
      final late = ride(at(180), aimed: at(0), trainNumber: '7').copyWith(stops: lateStops);
      final other = train('8', at(300), [chatelet, gareDeLyon, nation]);
      final match = VehicleMatch.start(0, step, [late, other], departed: at(185));
      match.follow(other);
      final lyonAt = step.line.project(LatLng(gareDeLyon.lat, gareDeLyon.lon))!.along;
      match.observe(at(360), step.line.pointAt(lyonAt), speed: 0, accuracy: 10);
      match.observe(at(420), step.line.pointAt(lyonAt + (step.line.length - lyonAt) / 3), speed: 10, accuracy: 10);
      expect(match.better?.departure.trainNumber, '7');
      // Where it should be all along: no point taken off for its position (expected twice its delay behind, the user
      // would seem ahead of it)
      expect(match.scoreOf(late), greaterThan(-1));
    });

    test('behind where it should be takes at most one position penalty off in all: a train held up stays likely', () {
      // The one of 7:11 held up: the user far behind where it should be minute after minute
      final held = train('1', at(60), [chatelet, gareDeLyon, nation]);
      final match = VehicleMatch.start(0, step, [held], departed: at(60), followed: held.departure);
      final before = match.scoreOf(held)!;
      final lyonAt = step.line.project(LatLng(gareDeLyon.lat, gareDeLyon.lon))!.along;
      for (var minute = 0; minute < 8; minute++) {
        match.observe(at(420 + 60 * minute), step.line.pointAt(lyonAt * minute / 16), speed: 2, accuracy: 10);
      }
      expect(match.scoreOf(held), closeTo(before - 4, 0.01));
    });

    test('where each one should be by its times, against where the GPS puts the user', () {
      // Same stops, 2 min 30 apart: at 7:14, the user where the one of 7:11 is
      final next = train('3', at(210), [chatelet, gareDeLyon, nation]);
      final match = VehicleMatch.start(0, step, [onTime, next], departed: at(135));
      match.follow(next);
      final lyonAt = step.line.project(LatLng(gareDeLyon.lat, gareDeLyon.lon))!.along;
      // 7:14 is Gare de Lyon for the one of 7:11 (3 min a stop), half of the way for the other
      match.observe(at(240), step.line.pointAt(lyonAt), speed: 0, accuracy: 10);
      match.observe(at(300), step.line.pointAt(lyonAt + 20), speed: 2, accuracy: 10);
      expect(match.better, onTime);
    });
  });
}
