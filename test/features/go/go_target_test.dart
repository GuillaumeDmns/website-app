import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/go/go_guidance.dart';

import '../../support/samples.dart';

/// The departure GO aims at before the user is on the ride (principle 7): of those they can catch getting onto the
/// platform [catchMargin] early, the one arriving first
void main() {
  final start = DateTime.utc(2026, 11, 25, 8, 0);
  DateTime at(int minutes, [int seconds = 0]) => start.add(Duration(minutes: minutes, seconds: seconds));
  Ride train(String number, int leaves, int arrives) =>
      ride(at(leaves), trainNumber: number, ride: Duration(minutes: arrives - leaves));

  // The line L at Bécon: a stopping train at 8:14 arriving 8:24, a direct at 8:16 arriving 8:23, the next stopping
  // train at 8:25 arriving 8:35
  final stopping = train('135060', 14, 24);
  final direct = train('134540', 16, 23);
  final next = train('135064', 25, 35);
  final rides = [stopping, direct, next];
  final now = at(5);

  test('of those caught with 45 s to spare on the platform, the one arriving first: never a stopping train leaving first',
      () {
    // On the platform by 8:10: the direct, though the stopping train leaves before it
    expect(targetRide(rides, at(10), now), direct);
    // By 8:15:15: the direct leaves 45 s after, just enough
    expect(targetRide(rides, at(15, 15), now), direct);
    // By 8:15:30: only 30 s before it, too tight: better the next one than one missed
    expect(targetRide(rides, at(15, 30), now), next);
  });

  test('the earlier one aimed at again as soon as it can be caught; the one aimed at kept while it possibly can', () {
    // Aiming at the next one, the user walking faster: the direct is back
    expect(targetRide(rides, at(10), now, current: next), direct);
    // Aiming at the direct, a little slower: on the platform 30 s before it leaves, kept (the estimate wobbles by
    // seconds: Saint-Lazare, 8 December, the 18:59 then the 19:05 a second later, then the 18:59 again)
    expect(targetRide(rides, at(15, 30), now, current: direct), direct);
    expect(targetRide(rides, at(15, 45), now, current: direct), direct);
    // Not aimed at, the same estimate doesn't make it the one: better the next one than one missed
    expect(targetRide(rides, at(15, 30), now, current: next), next);
    // Slower still: the next one
    expect(targetRide(rides, at(15, 50), now, current: direct), next);
  });

  test('on the platform the one there is tried, with no margin', () {
    expect(targetRide(rides, at(15, 50), at(15, 50), onPlatform: true), direct);
  });

  test('on the platform, a train the real time says is there is tried, its time past or not (G5)', () {
    // The direct's stale time says 8:16, it is still at the platform at 8:17: caught; not from the street
    final there = direct.copyWith(departure: direct.departure.copyWith(atStop: true));
    expect(targetRide([stopping, there, next], at(17), at(17), onPlatform: true), there);
    expect(targetRide([stopping, there, next], at(17), at(17)), next);
    // Said gone: not
    final gone = there.copyWith(departure: there.departure.copyWith(status: DepartureStatus.departed));
    expect(targetRide([stopping, gone, next], at(17), at(17), onPlatform: true), next);
  });

  test('the user\'s own choice is kept until it leaves, whatever arrives first', () {
    // The stopping train chosen in a card: kept though the direct arrives first, and though it is tight
    expect(targetRide(rides, at(10), now, current: stopping, held: true), stopping);
    expect(targetRide(rides, at(14, 30), at(13, 50), current: stopping, held: true), stopping);
    // Gone: the first one arriving of those caught
    expect(targetRide(rides, at(14, 30), at(14, 10), current: stopping, held: true), direct);
  });

  test('a cancelled departure is never aimed at; without any to catch, the one aimed at stays', () {
    final cancelled = direct.copyWith(departure: direct.departure.copyWith(status: DepartureStatus.cancelled));
    expect(targetRide([stopping, cancelled, next], at(10), now), stopping);
    expect(targetRide([direct], at(20), now, current: direct), direct);
    expect(targetRide([], at(20), now), isNull);
  });
}
