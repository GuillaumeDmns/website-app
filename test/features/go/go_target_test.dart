import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/go/go_guidance.dart';

import '../../support/samples.dart';

/// The departure GO aims at before the user is on the ride (principle 7: sure to act, unsure to keep)
void main() {
  final start = DateTime.utc(2026, 11, 25, 8, 0);
  DateTime at(int minutes, [int seconds = 0]) => start.add(Duration(minutes: minutes, seconds: seconds));
  Ride train(String number, int leaves, int arrives) =>
      ride(at(leaves), trainNumber: number, ride: Duration(minutes: arrives - leaves));
  ReadyAt ready(int minutes, [int seconds = 0, int spread = 30]) => (at: at(minutes, seconds), spread: Duration(seconds: spread));

  // The line L at Bécon: a stopping train at 8:14 arriving 8:24, a direct at 8:16 arriving 8:23, the next stopping
  // train at 8:25 arriving 8:35
  final stopping = train('135060', 14, 24);
  final direct = train('134540', 16, 23);
  final next = train('135064', 25, 35);
  final rides = [stopping, direct, next];

  test('of those the user can surely catch, the one arriving first: never a stopping train leaving first', () {
    // At the stop by 8:10 give or take 30 s: the direct, though the stopping train leaves before it
    expect(targetRide(rides, ready(10)), direct);
    // By 8:15:30 ± 30 s: the direct leaves just as surely
    expect(targetRide(rides, ready(15, 30)), direct);
    // By 8:15:45: not surely; none aimed at, the next one
    expect(targetRide(rides, ready(15, 45)), next);
    // Far from the stop, by 8:13:30 ± 3 min: the direct can't surely be caught
    expect(targetRide(rides, ready(13, 30, 180)), next);
  });

  test('the one aimed at kept while it can possibly be caught; another one only surely caught and a minute earlier', () {
    // Aiming at the stopping train: the direct arrives a minute earlier and is surely caught
    expect(targetRide(rides, ready(10), current: stopping), direct);
    // By 8:16:20 ± 30 s: the direct possibly caught, kept (the user may hurry)
    expect(targetRide(rides, ready(16, 20), current: direct), direct);
    // By 8:16:40: gone, the next one
    expect(targetRide(rides, ready(16, 40), current: direct), next);
    // Another one arriving only 30 s earlier: the one aimed at stays
    final close = train('135062', 15, 22);
    final almost = close.copyWith(arrivalAt: at(22, 30));
    expect(targetRide([direct, almost], ready(10), current: direct), direct);
    expect(targetRide([direct, close], ready(10), current: direct), close);
  });

  test('an earlier train is never aimed at when the user would only just make it', () {
    // Bécon, 13:29:26: the 13:37 planned, the user 2 min from the platform give or take 45 s; the 13:30:40 arrives
    // before the 13:37 but can't surely be caught: the 13:37 stays
    final early = train('133522', 30, 40);
    final planned = train('135166', 37, 47);
    expect(targetRide([early, planned], ready(31, 30, 45), current: planned), planned);
    // With 3 minutes to spare, it is
    expect(targetRide([early, planned], ready(27, 0, 30), current: planned), early);
  });

  test('the user\'s own choice is never swapped for one arriving earlier, only for the next one once it can\'t be caught', () {
    // The stopping train chosen in a card: kept though the direct, surely caught, arrives first
    expect(targetRide(rides, ready(10), current: stopping, held: true), stopping);
    // Gone: the first one arriving of those surely caught
    expect(targetRide(rides, ready(15, 30), current: stopping, held: true), direct);
  });

  test('a cancelled departure is never aimed at; without any to catch, the one aimed at stays', () {
    final cancelled = direct.copyWith(departure: direct.departure.copyWith(status: 'cancelled'));
    expect(targetRide([stopping, cancelled, next], ready(10)), stopping);
    expect(targetRide([direct], ready(20), current: direct), direct);
    expect(targetRide([], ready(20)), isNull);
  });
}
