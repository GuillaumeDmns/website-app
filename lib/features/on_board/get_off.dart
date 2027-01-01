import 'package:latlong2/latlong.dart';

import '../../core/api/models.dart';
import '../journey/journey_labels.dart';
import '../lines/line_vehicles.dart';
import '../vehicle/vehicle_ride.dart';

/// [vehicle]'s [ride] with the stop it last left in front when the ride doesn't have it (its journey not found, or
/// without the stops it served: the RATP's), as far as [detail] names it: where GO has the user board it
RideData getOffRide(RideData ride, Vehicle? vehicle, LineDetail detail) {
  final left = vehicle?.fromStopId;
  final at = ride.at;
  if (left == null || at == null || at >= 0 || ride.stops.any((stop) => stop.stopId == left)) {
    return ride;
  }
  final place = detail.directions.expand((direction) => direction.branches).expand((branch) => branch.stops).where((stop) => stop.id == left).firstOrNull;
  if (place == null) {
    return ride;
  }
  return RideData(stops: [RideStop(stopId: left, name: place.name, time: vehicle!.leftAt, served: true), ...ride.stops], at: at + 1);
}

/// Where the user may get off the vehicle they are in, among [ride]'s stops ([getOffRide]): its stops after where it
/// is (after the one it stands at), as indexes of [RideData.stops]
List<int> getOffStops(RideData ride) => [for (var index = _boardedAt(ride) + 1; index < ride.stops.length; index++) index];

/// Whether the user may be in the vehicle of [ride] ([getOffRide]) by now: opened at the platform of [at], where they get
/// on, only once it is there or has left (GO would have them board it at an earlier stop otherwise); anywhere without [at]
bool mayBeAboard(RideData ride, String? at) => at == null || ride.stops.indexWhere((stop) => stop.stopId == at) <= _boardedAt(ride);

/// The stop the vehicle last left, or stands at (its first one while it hasn't left it): where GO has the user board it
int _boardedAt(RideData ride) {
  final ahead = ride.firstAhead;
  return ride.standing || ahead == 0 ? ahead : ahead - 1;
}

/// What GO follows to get the user off at [ride]'s stop [alighting] ([getOffRide]; "Je suis à bord", PLAN.md D2): a
/// journey of a single ride on the vehicle they are in, from the stop it last left (or stands at) to that one, at its
/// real time's times, on [branch]'s path ([path]). GO then starts on board (`GoController.startAboard`), and says when to
/// get ready and get off as on any journey. Null when the stops or their times aren't known enough.
JourneyOption? getOffJourney({
  required LineDetail detail,
  required LineBranch branch,
  required BranchPath path,
  required RideData ride,
  required int alighting,
  String? destination,
  required DateTime now,
}) {
  final boarding = _boardedAt(ride);
  if (alighting <= boarding || alighting >= ride.stops.length) {
    return null;
  }
  final places = <String, StopRef>{
    for (final direction in detail.directions)
      for (final branch in direction.branches)
        for (final stop in branch.stops) stop.id: stop,
  };
  final from = ride.stops[boarding];
  final to = ride.stops[alighting];
  final (start, end) = (places[from.stopId], places[to.stopId]);
  final arrival = to.time;
  if (start == null || end == null || arrival == null) {
    return null;
  }
  // It left the stop then (or stands there until then): GO's clock runs from it
  final departure = from.time ?? now;
  double alongOf(StopRef stop) {
    final index = path.stopIds.indexOf(stop.id);
    return index >= 0 ? path.stopAlongs[index] : path.line.project(LatLng(stop.lat, stop.lon))?.along ?? 0;
  }

  final shape = path.between(alongOf(start), alongOf(end));
  final section = JourneySection(
    kind: SectionKind.transit,
    departure: departure,
    arrival: arrival,
    duration: arrival.difference(departure).inSeconds,
    from: JourneyPoint(name: from.name, lat: start.lat, lon: start.lon, stopAreaId: start.id),
    to: JourneyPoint(name: to.name, lat: end.lat, lon: end.lon, stopAreaId: end.id),
    line: detail.line,
    headsign: destination ?? branch.headsign,
    stops: [
      for (final stop in ride.stops.sublist(boarding, alighting + 1))
        if (places[stop.stopId] case final place?) JourneyStop(name: stop.name, lat: place.lat, lon: place.lon, time: stop.time),
    ],
    realtime: true,
    shape: shape.length >= 2
        ? [for (final point in shape) [point.longitude, point.latitude]]
        : [[start.lon, start.lat], [end.lon, end.lat]],
  );
  return JourneyOption(
    type: aboardJourneyType,
    departure: departure,
    arrival: arrival,
    duration: section.duration,
    sections: [section],
  );
}
