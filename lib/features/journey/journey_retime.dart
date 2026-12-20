import 'package:flutter/foundation.dart';

import '../../core/api/models.dart';

/// Departures of a ride's line from its boarding stop to its alighting stop, from [after] on (now when null)
typedef RideKey = ({String lineId, String from, String to, DateTime? after});

/// Departures for a key, null while unknown
typedef RideLookup = List<Ride>? Function(RideKey key);

/// A ride of a retimed journey
class RidePlan {
  const RidePlan({required this.key, required this.ride, required this.earliest, this.alternatives = const []});

  /// Its departures, from the earliest boarding time
  final RideKey key;

  /// The departures of its other lines doing the same ride ([JourneySection.alternatives]), merged with [key]'s (see
  /// [mergedRides])
  final List<RideKey> alternatives;

  /// The departure taken, null when its departures are unknown
  final Ride? ride;

  /// When the traveller can be at the boarding stop at the earliest
  final DateTime earliest;
}

class RetimedJourney {
  const RetimedJourney(this.journey, this.rides);

  final JourneyOption journey;

  /// By section index
  final Map<int, RidePlan> rides;
}

/// Lists starting this soon start now (shared by every ride boarded soon)
const _nearFuture = Duration(minutes: 5);

/// A departure this much before the earliest boarding time is still taken (times are rounded)
const _tolerance = Duration(minutes: 1);

/// Key of the departures of [section] boarded from [earliest] on: to the minute, so that it stays the same between
/// refreshes
RideKey? rideKey(JourneySection section, DateTime earliest, DateTime now) {
  final lineId = section.line?.id;
  final from = section.from?.stopAreaId;
  final to = section.to?.stopAreaId;
  if (lineId == null || lineId.isEmpty || from == null || to == null) {
    return null;
  }
  final utc = earliest.toUtc();
  final after = earliest.isBefore(now.add(_nearFuture))
      ? null
      : DateTime.utc(utc.year, utc.month, utc.day, utc.hour, utc.minute);
  return (lineId: lineId, from: from, to: to, after: after);
}

/// Keys of the departures of [section]'s other lines ([JourneySection.alternatives]) doing the ride of [key]
List<RideKey> alternativeKeys(JourneySection section, RideKey key) => [
      for (final line in section.alternatives)
        if (line.id.isNotEmpty && line.id != key.lineId) (lineId: line.id, from: key.from, to: key.to, after: key.after),
    ];

/// The departures of [key]'s line merged with those of [alternatives] (each with its [Ride.lineId]), in the order they
/// leave: those of a line still unknown left out. Null while [key]'s own are unknown; [key]'s alone, as they are,
/// without alternatives.
List<Ride>? mergedRides(RideKey key, List<RideKey> alternatives, RideLookup lookup) {
  final own = lookup(key);
  if (own == null || alternatives.isEmpty) {
    return own;
  }
  final merged = [
    for (final ride in own) ride.copyWith(lineId: key.lineId),
    for (final other in alternatives)
      for (final ride in lookup(other) ?? const <Ride>[]) ride.copyWith(lineId: other.lineId),
  ];
  // (stable: a line's own order kept between departures of the same time)
  mergeSort(merged, compare: (a, b) => a.departure.time.compareTo(b.departure.time));
  return merged;
}

/// The departures of [plan]: its line's and its other lines' (see [mergedRides])
List<Ride>? planRides(RidePlan plan, RideLookup lookup) => mergedRides(plan.key, plan.alternatives, lookup);

/// Whether [ride] is one of [section]'s own line's: a list without lines ([Ride.lineId]) is its line's
bool onLineOf(Ride ride, JourneySection section) => ride.lineId == null || ride.lineId == section.line?.id;

/// Same departure in two lists (refreshes, or the list of another start time): never two lines' (a list without
/// lines, [Ride.lineId], is any line's)
bool sameRide(Ride a, Ride b) {
  if (a.lineId != null && b.lineId != null && a.lineId != b.lineId) {
    return false;
  }
  final x = a.departure;
  final y = b.departure;
  if (x.trainNumber != null && y.trainNumber != null) {
    return x.trainNumber == y.trainNumber;
  }
  return (x.aimedTime ?? x.time).difference(y.aimedTime ?? y.time).abs() < const Duration(seconds: 60);
}

/// Whether [a] and [b] are the same trip, whatever their departures: the same lines one after the other, from the same
/// first stop to the same end (a journey retimed, or another departure of the same option, is the same trip; GO's,
/// its walk made again from where the user was, too)
bool sameTrip(JourneyOption a, JourneyOption b) {
  // A ride moved to another of its lines ([JourneySection.alternatives]) is the same ride
  Set<String> lines(JourneySection ride) => {?ride.line?.id, for (final line in ride.alternatives) line.id};
  bool samePoint(JourneyPoint? x, JourneyPoint? y) =>
      x != null && y != null && (x.lat - y.lat).abs() < 0.0005 && (x.lon - y.lon).abs() < 0.0005;
  bool sameRide(JourneySection x, JourneySection y) =>
      x.line?.id == y.line?.id || lines(x).contains(y.line?.id) || lines(y).contains(x.line?.id);
  final (first, second) = (a.rides, b.rides);
  return first.isNotEmpty &&
      first.length == second.length &&
      first.indexed.every((entry) => sameRide(entry.$2, second[entry.$1])) &&
      samePoint(a.rides.first.from, b.rides.first.from) &&
      samePoint(a.sections.lastOrNull?.to, b.sections.lastOrNull?.to);
}

/// [journey] with each ride on a real departure, like Citymapper when another departure is chosen:
/// - a ride of [choices] (by section index) takes the chosen departure;
/// - another one keeps its planned departure while it can still be caught, else takes the first departure leaving
///   after the traveller gets to its stop (arrival of the previous ride, then the walk);
/// - walks follow the ride before them, waits fill the time until the ride after, and the sections before the first
///   ride end when it leaves;
/// - a ride on a departure whose stops are known stops where that one does: a direct train skips some of the planned
///   train's;
/// - a ride's departures are those of its line and of its other lines doing the same ride
///   ([JourneySection.alternatives], [mergedRides]): once its planned departure can't be caught, the first one
///   catchable among them (of those leaving the same minute, the one arriving first), the ride then on that one's
///   line ([Ride.lineId]), its other lines the planned one and the rest. GO too: the first departure of any of them.
///
/// Sections before [from] are kept as they are (GO mode: the part already done). [lookup] gives the departures of
/// a ride; without them its planned times are kept, or moved after the previous ride.
RetimedJourney retimeJourney(
  JourneyOption journey, {
  required RideLookup lookup,
  required DateTime now,
  Map<int, Ride> choices = const {},
  int from = 0,
}) {
  final sections = [...journey.sections];
  final rides = <int, RidePlan>{};
  final firstRide = sections.indexWhere((section) => section.kind == SectionKind.transit, from);
  if (firstRide < 0) {
    return RetimedJourney(journey, rides);
  }

  // When the traveller can be at the first ride's stop
  DateTime cursor;
  if (from > 0) {
    cursor = _lastEnd(sections, from) ?? now;
  } else {
    final start = journey.departure.isAfter(now) ? journey.departure : now;
    cursor = start.add(Duration(seconds: _walkingBefore(sections, firstRide)));
  }

  int? waitIndex;
  for (var i = firstRide; i < sections.length; i++) {
    final section = sections[i];
    switch (section.kind) {
      case SectionKind.transit:
        final earliest = cursor;
        final key = rideKey(section, earliest, now);
        final others = key == null ? const <RideKey>[] : alternativeKeys(section, key);
        final list = key == null ? null : mergedRides(key, others, lookup);
        final ride = _choose(section, list, choices[i], earliest);

        final DateTime departure;
        final DateTime arrival;
        if (ride != null) {
          departure = ride.departure.time;
          arrival = ride.arrivalAt ?? departure.add(Duration(seconds: section.duration));
        } else {
          departure = section.departure.isBefore(earliest.subtract(_tolerance)) ? earliest : section.departure;
          arrival = departure.add(Duration(seconds: section.duration));
        }
        sections[i] = _onLineOf(_moved(section, departure, arrival, ride), ride);
        if (key != null) {
          rides[i] = RidePlan(key: key, ride: ride, earliest: earliest, alternatives: others);
        }

        if (i == firstRide && from == 0) {
          // Leave so as to get there when it leaves
          var end = departure;
          for (var k = i - 1; k >= 0; k--) {
            final before = sections[k];
            final start = before.kind == SectionKind.wait ? end : end.subtract(Duration(seconds: before.duration));
            sections[k] = _moved(before, start, end, null);
            end = start;
          }
        } else if (waitIndex != null) {
          final wait = sections[waitIndex];
          sections[waitIndex] = _moved(wait, wait.departure, departure.isBefore(wait.departure) ? wait.departure : departure, null);
        }
        waitIndex = null;
        cursor = arrival;
      case SectionKind.wait:
        sections[i] = _moved(section, cursor, cursor, null);
        waitIndex = i;
      default:
        final end = cursor.add(Duration(seconds: section.duration));
        sections[i] = _moved(section, cursor, end, null);
        cursor = end;
    }
  }

  final departure = sections.first.departure;
  final arrival = sections.last.arrival;
  return RetimedJourney(
    journey.copyWith(
      sections: sections,
      departure: departure,
      arrival: arrival,
      duration: arrival.difference(departure).inSeconds,
    ),
    rides,
  );
}

/// [journeys] in the order they arrive, the planner's order between those arriving together: the order the results
/// are read in (by duration, else, which the planner doesn't sort by). Each with its index among [journeys].
List<({int index, JourneyOption journey})> byArrival(List<JourneyOption> journeys) => [
      for (final (index, journey) in journeys.indexed) (index: index, journey: journey),
    ]..sort((a, b) {
        final arrival = a.journey.arrival.compareTo(b.journey.arrival);
        return arrival != 0 ? arrival : a.index.compareTo(b.index);
      });

/// The lines doing [ride]: its own and the others ([JourneySection.alternatives])
Set<String> _linesOf(JourneySection ride) => {?ride.line?.id, for (final line in ride.alternatives) line.id};

/// Whether [a] and [b] go the same way, at other times: the same rides one after the other, each between the same
/// stop areas on a line they share, its own or one doing it as well ([JourneySection.alternatives]): `L / U` and
/// `U / L` are one way, `J / L` and an `L` the backend gave no other line too. Never for a journey without ride (a
/// walk, a Vélib ride): there is nothing to wait for.
bool sameWay(JourneyOption a, JourneyOption b) {
  final (first, second) = (a.rides, b.rides);
  if (first.isEmpty || first.length != second.length) {
    return false;
  }
  bool samePlace(JourneyPoint? x, JourneyPoint? y) => x != null && y != null &&
      (x.stopAreaId != null && y.stopAreaId != null
          ? x.stopAreaId == y.stopAreaId
          : (x.lat - y.lat).abs() < 0.0005 && (x.lon - y.lon).abs() < 0.0005);
  for (final (index, ride) in first.indexed) {
    final other = second[index];
    if (_linesOf(ride).intersection(_linesOf(other)).isEmpty ||
        !samePlace(ride.from, other.from) ||
        !samePlace(ride.to, other.to)) {
      return false;
    }
  }
  return true;
}

/// [journeys] with, on each ride, every line of the options going the same way ([sameWay]): an `L` beside a `J / L`
/// becomes `L / J`. The backend looks for a ride's other lines around its own departure, so the options of one way may
/// not have the same ones; sharing them all, a way is the same one whichever of its options arrives first, and its
/// card, its detail and GO miss none of its lines.
List<JourneyOption> withWayLines(List<JourneyOption> journeys) {
  var shared = journeys;
  // An option linking two others (`J / L` between an `L` and a `J`) joins them at the next round
  while (true) {
    final next = [
      for (final journey in shared)
        shared.where((other) => sameWay(journey, other)).fold(journey, _withLinesOf),
    ];
    if (listEquals(next, shared)) {
      return next;
    }
    shared = next;
  }
}

/// [journey] with the lines of [other]'s rides, the same way, added to its own rides' other lines
JourneyOption _withLinesOf(JourneyOption journey, JourneyOption other) {
  final rides = other.rides.iterator;
  return journey.copyWith(sections: [
    for (final section in journey.sections)
      if (section.kind == SectionKind.transit && rides.moveNext())
        section.copyWith(alternatives: [
          ...section.alternatives,
          for (final line in [?rides.current.line, ...rides.current.alternatives])
            if (!_linesOf(section).contains(line.id)) line,
        ])
      else
        section,
  ]);
}

/// [options] (in the order they arrive, [byArrival]) with each way once ([sameWay]), at its first arrival, and the
/// options of the same way arriving after it in [later]: like Citymapper, one card per way and its next departures,
/// not the same RER A three times
List<({int index, JourneyOption journey, List<({int index, JourneyOption journey})> later})> byWay(
  List<({int index, JourneyOption journey})> options,
) {
  final ways = <({int index, JourneyOption journey, List<({int index, JourneyOption journey})> later})>[];
  for (final option in options) {
    final way = ways.where((way) => sameWay(way.journey, option.journey)).firstOrNull;
    if (way != null) {
      way.later.add(option);
    } else {
      ways.add((index: option.index, journey: option.journey, later: []));
    }
  }
  return ways;
}

/// When the traveller can be at the boarding stop of the ride [index] of [journey]: end of the section before it
/// (waits aside), now for a first section
DateTime earliestBoarding(JourneyOption journey, int index, DateTime now) => _lastEnd(journey.sections, index) ?? now;

DateTime? _lastEnd(List<JourneySection> sections, int index) {
  for (var k = index - 1; k >= 0; k--) {
    if (sections[k].kind != SectionKind.wait) {
      return sections[k].arrival;
    }
  }
  return null;
}

int _walkingBefore(List<JourneySection> sections, int index) => sections
    .take(index)
    .where((section) => section.kind != SectionKind.wait)
    .fold(0, (total, section) => total + section.duration);

Ride? _choose(JourneySection section, List<Ride>? list, Ride? choice, DateTime earliest) {
  if (choice != null) {
    // Its latest real time: among the same departures (a line serving two stops of a stop area lists a vehicle twice,
    // arriving at each), the one arriving when the chosen one does
    final same = list?.where((ride) => sameRide(ride, choice)).toList() ?? const <Ride>[];
    return same.isEmpty
        ? choice
        : same.reduce((best, ride) => _arrivalGap(ride, choice.arrivalAt) < _arrivalGap(best, choice.arrivalAt) ? ride : best);
  }
  if (list == null) {
    return null;
  }
  final catchable = earliest.subtract(_tolerance);
  // Planned on its own line: the others' departures are not it
  final planned = plannedRide([
    for (final ride in list)
      if (onLineOf(ride, section)) ride,
  ], section.departure, arrival: section.arrival);
  final taken = planned != null && !planned.departure.cancelled && !planned.departure.time.isBefore(catchable)
      ? planned
      : list.where((ride) => !ride.departure.cancelled && !ride.departure.time.isBefore(catchable)).firstOrNull;
  return taken == null ? null : _firstToArrive(list, taken);
}

/// Among the departures leaving the same minute as [taken] (two trains of the line at the same time, a direct one and
/// a stopping one), the one arriving first: it costs no more waiting. A later one arriving sooner is left to the
/// traveller to choose.
Ride _firstToArrive(List<Ride> list, Ride taken) {
  DateTime minute(DateTime time) {
    final utc = time.toUtc();
    return DateTime.utc(utc.year, utc.month, utc.day, utc.hour, utc.minute);
  }

  final leaving = minute(taken.departure.time);
  var best = taken;
  for (final ride in list) {
    final arrival = ride.arrivalAt;
    final bestArrival = best.arrivalAt;
    if (!ride.departure.cancelled &&
        minute(ride.departure.time) == leaving &&
        arrival != null &&
        (bestArrival == null || arrival.isBefore(bestArrival))) {
      best = ride;
    }
  }
  return best;
}

Duration _arrivalGap(Ride ride, DateTime? arrival) =>
    ride.arrivalAt == null || arrival == null ? Duration.zero : ride.arrivalAt!.difference(arrival).abs();

/// The departure planned at [planned]: closest time, scheduled or real (a journey searched with real time gives a late
/// train's real time: the direct of 9:11 at 9:14:31, another train scheduled at 9:13 is not it), a few minutes off at
/// most. Among the same ones (a vehicle listed twice, arriving at two stops of a stop area), the one arriving closest to
/// [arrival], else the first
Ride? plannedRide(List<Ride> rides, DateTime planned, {DateTime? arrival}) {
  Ride? best;
  var bestGap = const Duration(minutes: 4);
  for (final ride in rides) {
    final real = ride.departure.time.difference(planned).abs();
    final scheduled = (ride.departure.aimedTime ?? ride.departure.time).difference(planned).abs();
    final gap = real < scheduled ? real : scheduled;
    final closer = best == null
        ? gap <= bestGap
        : gap < bestGap || (gap == bestGap && arrival != null && _arrivalGap(ride, arrival) < _arrivalGap(best, arrival));
    if (closer) {
      bestGap = gap;
      best = ride;
    }
  }
  return best;
}

/// [section] moved to [departure] → [arrival], its stop times spread the same way; a ride gets the real-time state
/// of the departure taken, and its stops when known (a direct train skips some of the planned one's)
JourneySection _moved(JourneySection section, DateTime departure, DateTime arrival, Ride? ride) {
  if (departure == section.departure && arrival == section.arrival && ride == null) {
    return section;
  }
  final rideStops = ride != null && ride.stops.length >= 2 ? ride.stops : null;
  final stops = rideStops ?? section.stops;
  final start = rideStops == null ? section.departure : rideStops.first.time;
  final end = rideStops == null ? section.arrival : rideStops.last.time;
  final newSpan = arrival.difference(departure).inSeconds;
  DateTime? stopTime(DateTime? time) {
    if (time == null || start == null || end == null) {
      return null;
    }
    final oldSpan = end.difference(start).inSeconds;
    final ratio = oldSpan <= 0 ? 0.0 : time.difference(start).inSeconds / oldSpan;
    return departure.add(Duration(seconds: (ratio * newSpan).round()));
  }

  return section.copyWith(
    departure: departure,
    arrival: arrival,
    duration: newSpan,
    stops: [for (final stop in stops) stop.copyWith(time: stopTime(stop.time))],
    headsign: ride?.destination ?? section.headsign,
    realtime: ride == null ? section.realtime : ride.departure.realtime,
    delay: ride == null
        ? section.delay
        : ride.departure.aimedTime == null
        ? null
        : ride.departure.time.difference(ride.departure.aimedTime!).inSeconds,
  );
}

/// [section] on the line of [ride] when it is one of its other lines: that line its own, the planned one first of its
/// others
JourneySection _onLineOf(JourneySection section, Ride? ride) {
  final lineId = ride?.lineId;
  final planned = section.line;
  if (lineId == null || planned == null || lineId == planned.id) {
    return section;
  }
  final line = section.alternatives.where((line) => line.id == lineId).firstOrNull;
  if (line == null) {
    return section;
  }
  return section.copyWith(
    line: line,
    alternatives: [planned, ...section.alternatives.where((other) => other.id != lineId)],
  );
}

/// [journey] with the sections from [from] on moved by [by]
JourneyOption shiftJourney(JourneyOption journey, {required int from, required Duration by}) {
  final sections = [
    for (final (index, section) in journey.sections.indexed)
      index < from ? section : _moved(section, section.departure.add(by), section.arrival.add(by), null),
  ];
  return journey.copyWith(
    sections: sections,
    arrival: sections.last.arrival,
    duration: sections.last.arrival.difference(journey.departure).inSeconds,
  );
}
