import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/tracking/position_fix.dart';
import 'package:website_app/features/go/go_ride_belief.dart';
import 'package:website_app/features/go/go_tracker.dart';

import '../../support/samples.dart';

/// What GO believes of a ride from what it sees: the departures listed, their real time, and the fixes
void main() {
  final start = DateTime.utc(2026, 10, 30, 7, 10);
  DateTime at(int seconds) => start.add(Duration(seconds: seconds));

  // The RER A from Châtelet at 7:10 to Nation through Gare de Lyon (7:15), at Nation at 7:20
  final tracker = GoTracker(journey([transit(at(0), 600, line: rerA, via: [gareDeLyon])]));
  final step = tracker.steps.single;
  final lyon = step.stopAlongs[1];
  final nationAlong = step.stopAlongs[2];

  /// A train leaving Châtelet at [departs], on the ride's stop times shifted as much
  Ride train(String number, DateTime departs, {bool realtime = true, bool atStop = false, DepartureStatus? status}) =>
      ride(departs, trainNumber: number, ride: const Duration(minutes: 10)).copyWith(
        departure: departure(departs, trainNumber: number, realtime: realtime, status: status).copyWith(atStop: atStop),
        stops: [
          for (final stop in step.section.stops) stop.copyWith(time: stop.time?.add(departs.difference(step.section.departure))),
        ],
      );

  RideContext context(List<Ride>? rides, {DateTime? received, Departure? aimed, List<DepartedRide>? measured}) => RideContext(
        ride: step,
        rides: rides,
        latest: rides,
        ridesAt: received,
        aimed: aimed,
        measured: measured,
        realtime: true,
      );

  PositionFix fix(DateTime time, double along, {double speed = 0, double accuracy = 8, double north = 0}) {
    final point = step.line.pointAt(along);
    return PositionFix(position: LatLng(point.latitude + north / 111320, point.longitude), accuracy: accuracy, at: time, speed: speed);
  }

  /// [belief] brought from [from] to [to] by a fix every 5 s, [where] the user is at each second since [from] (null: no fix)
  RideBelief through(RideBelief belief, RideContext context, int from, int to, PositionFix? Function(DateTime time, int second) where) {
    var current = belief;
    for (var second = from; second <= to; second += 5) {
      current = current.next(context, at(second), fix: where(at(second), second - from));
    }
    return current;
  }

  final first = train('1', at(0));
  final later = train('2', at(150));
  final listed = [first, later];

  test('waiting at the platform: on none of them while none is about to leave, unsure as one leaves, on none once it '
      'is gone', () {
    final seen = context(listed, received: at(-120), aimed: first.departure);
    var belief = through(RideBelief.start(0, at(-120)), seen, -120, -30, (time, _) => fix(time, 20));
    expect(belief.left, lessThan(0.05));
    // As the train leaves, a fix on the platform can't tell the user from someone in it
    belief = through(belief, seen, -25, 15, (time, _) => fix(time, 20));
    expect(belief.left, inExclusiveRange(0.05, 0.6));
    // Gone, the user still there
    belief = through(belief, seen, 20, 90, (time, _) => fix(time, 20));
    expect(belief.left, lessThan(0.1));
  });

  test('the departure that left when the user did, among those seen at the stop', () {
    // The first one aimed at; the user still on the platform as it leaves, then off with the second one at 7:12:30
    final seen = context(listed, received: at(-60), aimed: first.departure);
    var belief = through(RideBelief.start(0, at(-60)), seen, -60, 120, (time, _) => fix(time, 20));
    expect(belief.left, lessThan(0.1));
    belief = through(belief, seen, 125, 150, (time, _) => fix(time, 20));
    belief = through(belief, seen, 155, 200, (time, second) => fix(time, 20 + 9.0 * (second + 5), speed: 11));

    expect(belief.left, greaterThan(0.95));
    final likeliest = belief.likeliest!;
    expect(likeliest.ride.departure.trainNumber, '2');
    // Sure enough to be followed; the first one late (a time never updated), leaving with the user, still possible
    // until it is measured leaving (the SEBU of 18:20 on 30 November)
    expect(likeliest.share, greaterThan(0.6));
    expect(belief.onBoardOf(first.departure), lessThan(0.3));
    // Left about 7:12:30, where its times put it now
    expect(belief.leftAt(at(200))!.difference(at(150)).inSeconds.abs(), lessThanOrEqualTo(20));
    expect(belief.along, closeTo(20 + 9.0 * 50, 150));
  });

  test('two trains leaving together, nothing to tell them apart: the one aimed at', () {
    final twin = train('3', at(0));
    final seen = context([first, twin], received: at(-60), aimed: twin.departure);
    var belief = through(RideBelief.start(0, at(-60)), seen, -60, -5, (time, _) => fix(time, 20));
    belief = through(belief, seen, 0, 60, (time, second) => fix(time, 20 + 10.0 * (second + 5), speed: 11));
    expect(belief.likeliest!.ride.departure.trainNumber, '3');
  });

  test('a train gone while the user stays at the platform is not theirs: gone without them, never aimed at again', () {
    final seen = context(listed, received: at(-60), aimed: first.departure);
    final belief = through(RideBelief.start(0, at(-60)), seen, -60, 90, (time, _) => fix(time, 20));
    expect(belief.left, lessThan(0.1));
    final gone = belief.goneWithout(at(90));
    expect(gone, isNotNull);
    expect(gone!.difference(at(0)).inSeconds.abs(), lessThan(30));
    expect(belief.notTaken(first.departure, at(90)), isTrue);
    expect(belief.notTaken(later.departure, at(90)), isFalse);
  });

  test('a train the real time says is at the platform has not left, however late its time', () {
    // Still said at the stop at 7:14 though its time is 7:10: not gone, the user waiting for it
    final late = train('1', at(0), atStop: true);
    var belief = RideBelief.start(0, at(-60));
    for (var second = -60; second <= 240; second += 5) {
      final seen = context([late, later], received: at(second - second % 30), aimed: late.departure);
      belief = belief.next(seen, at(second), fix: fix(at(second), 20));
    }
    expect(belief.goneWithout(at(240)), isNull);
    // Then it leaves, the user with it
    final seen = context([late, later], received: at(240), aimed: late.departure);
    belief = through(belief, seen, 245, 290, (time, second) => fix(time, 20 + 9.0 * (second + 5), speed: 11));
    expect(belief.left, greaterThan(0.9));
    expect(belief.likeliest!.ride.departure.trainNumber, '1');
  });

  test('measured leaving with the user, minutes after its time: that train, not the next one', () {
    // Its time said 7:10, never updated; the user leaves at 7:13 as the second one is due; measured at 7:12:55
    final seen = context(listed, received: at(-60), aimed: first.departure);
    var belief = through(RideBelief.start(0, at(-60)), seen, -60, 175, (time, _) => fix(time, 20));
    belief = through(belief, seen, 180, 230, (time, second) => fix(time, 20 + 9.0 * (second + 5), speed: 11));
    final measured = context(listed, received: at(-60), aimed: first.departure, measured: [
      DepartedRide(trainNumber: '1', aimedTime: at(0), leftAt: at(175)),
    ]);
    belief = through(belief, measured, 235, 260, (time, second) => fix(time, 20 + 9.0 * (second + 60), speed: 11));
    expect(belief.likeliest!.ride.departure.trainNumber, '1');
    // As it left: on its measured time
    expect(belief.likeliest!.ride.departure.time, at(175));
  });

  test('measured leaving while the user is still on the platform: not theirs', () {
    final seen = context(listed, received: at(-60), aimed: first.departure, measured: [
      DepartedRide(trainNumber: '1', aimedTime: at(0), leftAt: at(5)),
    ]);
    final belief = through(RideBelief.start(0, at(-60)), seen, -60, 120, (time, _) => fix(time, 20));
    expect(belief.onBoardOf(first.departure), lessThan(0.05));
    expect(belief.goneWithout(at(120)), isNotNull);
  });

  test('a vehicle no departure received: on board all the same, left when the user did', () {
    // The list holds only the 7:12:30; the user leaves at 7:05 on a train the real time never gave
    final seen = context([later], received: at(-600), aimed: later.departure);
    var belief = through(RideBelief.start(0, at(-600)), seen, -600, -305, (time, _) => fix(time, 20));
    belief = through(belief, seen, -300, -240, (time, second) => fix(time, 20 + 10.0 * (second + 5), speed: 11));
    expect(belief.left, greaterThan(0.9));
    // Followed as none of those listed
    expect(belief.likeliest == null || belief.likeliest!.share < 0.5, isTrue);
    expect(belief.leftAt(at(-240))!.difference(at(-300)).inSeconds.abs(), lessThanOrEqualTo(20));
  });

  test('the user says they boarded: on one of them, from now', () {
    final seen = context(listed, received: at(-60), aimed: first.departure);
    final waiting = through(RideBelief.start(0, at(-60)), seen, -60, -10, (time, _) => fix(time, 20));
    final boarded = waiting.boarded();
    expect(boarded.left, closeTo(1, 0.01));
    expect(boarded.alighted, lessThan(0.01));
  });

  test('fixes weigh as much as they can be trusted: a rough one far from every place says little, a precise one off the '
      'line says the user is not on board', () {
    // On board the 7:10, seen along the line until 7:12
    final seen = context(listed, received: at(-60), aimed: first.departure);
    var belief = through(RideBelief.start(0, at(-60)), seen, -60, -5, (time, _) => fix(time, 20));
    belief = through(belief, seen, 0, 120, (time, second) => fix(time, 20 + 10.0 * (second + 5), speed: 11));
    expect(belief.left, greaterThan(0.99));

    // A rough position stuck at the platform (a cell tower): still on board
    final stuck = belief.next(seen, at(125), fix: fix(at(125), 0, accuracy: 120));
    expect(stuck.left, greaterThan(0.9));

    // Waiting instead, a precise fix 400 m off the line as the clock has the train leave: not on board
    final waiting = through(RideBelief.start(0, at(-60)), seen, -60, -5, (time, _) => fix(time, 20));
    final away = through(waiting, seen, 0, 60, (time, second) => fix(time, 0, north: 400 + second.toDouble(), speed: 1.2));
    expect(away.left, lessThan(0.2));
  });

  test('on board: where along, how long until the alighting stop, and off once there', () {
    final seen = context(listed, received: at(-60), aimed: first.departure);
    var belief = through(RideBelief.start(0, at(-60)), seen, -60, -5, (time, _) => fix(time, 20));
    // Seen until 7:13, then nothing (a tunnel): the clock runs it on its times
    belief = through(belief, seen, 0, 180, (time, second) => fix(time, step.line.length * second / 600, speed: 11));
    belief = through(belief, seen, 185, 450, (time, second) => null);
    expect(belief.riding, greaterThan(0.9));
    expect(belief.along, greaterThan(lyon));
    expect(belief.untilArrival, closeTo(150, 45));

    // Pulling in to Nation, then standing there
    belief = through(belief, seen, 455, 600, (time, second) => fix(time, nationAlong - 300 + 300 * second / 145, speed: second < 120 ? 6 : 0));
    expect(belief.alighted, greaterThan(0.5));
  });

  test('gone from the list a minute before it leaves: maybe it left, never surely, the user with it once they leave', () {
    // The first one dropped at 7:09 (the real time late), leaving at 7:10:20 with the user
    var belief = RideBelief.start(0, at(-120));
    for (var second = -120; second <= -25; second += 5) {
      final dropped = second >= -60;
      final seen = context(dropped ? [later] : listed, received: at(second - (second + 120) % 30), aimed: first.departure);
      belief = belief.next(seen, at(second), fix: fix(at(second), 20));
    }
    expect(belief.left, lessThan(0.1));
    final seen = context([later], received: at(0), aimed: first.departure);
    belief = through(belief, seen, -20, 15, (time, _) => fix(time, 20));
    belief = through(belief, seen, 20, 70, (time, second) => fix(time, 20 + 9.0 * (second + 5), speed: 11));
    expect(belief.left, greaterThan(0.9));
    expect(belief.likeliest!.ride.departure.trainNumber, '1');
  });
}
