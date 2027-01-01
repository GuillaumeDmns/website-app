import '../../core/api/models.dart';
import '../../core/utils/punctuality.dart';
import '../../core/utils/time_format.dart';
import '../../l10n/l10n.dart';
import 'journey_labels.dart';

/// `Itinéraire Maison → Nation`. "Ma position" says nothing to who receives it: `Itinéraire vers Nation`, and a journey
/// back to it ends at a point on the map, as its link says.
String journeyShareTitle(JourneyOption journey) {
  final from = journey.sections.firstOrNull?.from?.name ?? '';
  final to = journey.sections.lastOrNull?.to?.name ?? '';
  final here = currentL10n.myLocation;
  final end = to == here ? currentL10n.pointOnMap : to;
  return from == here ? currentL10n.journeyShareTitleTo(end) : currentL10n.journeyShareTitle(from, end);
}

/// What a shared journey says over its link, at the times its page shows: `18:12 → 18:47 · RER A, métro 1` (its day
/// before when it isn't today), then the first train to catch, `Direction Nation à 18:20 depuis Châtelet`; one without
/// public transport its duration and distance alone, `35 min à pied · 2,4 km`
String journeyShareText(JourneyOption journey, DateTime now) {
  final rides = journey.rides;
  if (rides.isEmpty) {
    return _moveText(journey);
  }
  final day = formatDay(journey.departure, now);
  final first = rides.first;
  final destination = first.headsign;
  final stop = first.from?.name;
  return [
    '${day == currentL10n.today ? '' : '$day, '}${formatClock(journey.departure)} → ${formatClock(journey.arrival)}'
        ' · ${_lineNames([for (final ride in rides) ?ride.line])}',
    if (destination != null && stop != null)
      currentL10n.journeyShareRide(
        destination,
        formatClock(shownTime(first.departure, first.departure.subtract(Duration(seconds: first.delay ?? 0)))),
        stopName(stop),
      ),
  ].join('\n');
}

/// `RER A, métro 1`: within the sentence, a common name isn't capitalized
String _lineNames(List<LineSummary> lines) => [
      for (final (index, line) in lines.indexed)
        switch (line) {
          LineSummary(replacement: true) || LineSummary(mode: TransportMode.metro || TransportMode.tram || TransportMode.bus)
              when index > 0 =>
            '${line.label[0].toLowerCase()}${line.label.substring(1)}',
          _ => line.label,
        },
    ].join(', ');

String _moveText(JourneyOption journey) {
  final duration = formatDuration(journey.duration);
  final meters = journey.sections.fold(0, (sum, section) => sum + (section.length ?? 0));
  final kinds = {for (final section in journey.sections) section.kind};
  return [
    if (journey.sections.any(isBikeShare))
      '${currentL10n.journeyBikeShare} · $duration'
    else if (kinds.contains(SectionKind.bike))
      '${currentL10n.sectionBike} · $duration'
    else if (kinds.contains(SectionKind.car))
      '${currentL10n.sectionCar} · $duration'
    else
      currentL10n.walkFor(duration),
    if (meters > 0) formatDistance(meters),
  ].join(' · ');
}
