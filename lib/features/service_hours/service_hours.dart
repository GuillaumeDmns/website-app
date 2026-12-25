import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/routes.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/utils/paris_time.dart';
import '../../core/utils/refresh.dart';
import '../../core/utils/time_format.dart';
import '../../core/utils/wall_clock.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../../app/theme.dart';

/// First and last departures of the lines of a stop area today, and their frequency (GTFS: no real-time call)
final stopServiceHoursProvider = FutureProvider.autoDispose.family<StopServiceHours, String>((ref, stopAreaId) async {
  _askNextServiceDay(ref);
  final hours = await ref.mobilityApi.stopServiceHours(stopAreaId);
  return _ofADayGone(ref, hours.date) ? hours.copyWith(lines: const []) : hours;
});

/// The app stays in memory through the night: the hours are asked again once the service day has changed, never before
/// (the same answer all day long)
void _askNextServiceDay(Ref ref) {
  final now = ref.read(wallClockProvider)();
  ref.refreshEvery(nextServiceDayAfter(now).difference(now) + const Duration(minutes: 1));
}

/// Hours kept from an earlier service day, all that is left offline: today's service would be said over by them. Nothing
/// is said of it instead, and today's are asked again before long.
bool _ofADayGone(Ref ref, DateTime date) {
  final gone = ref.mounted && dayOf(date).isBefore(serviceDayAt(ref.read(wallClockProvider)()));
  if (gone) {
    ref.refreshEvery(const Duration(minutes: 15));
  }
  return gone;
}

/// The service day after [StopServiceHours.date] at a stop: when a line resumes once its service is over
final stopNextServiceHoursProvider = FutureProvider.autoDispose.family<StopServiceHours, ({String stopAreaId, DateTime date})>(
  (ref, key) => ref.mobilityApi.stopServiceHours(key.stopAreaId, date: key.date),
);

/// First and last departures of each direction of a line today, and its frequency
final lineServiceHoursProvider = FutureProvider.autoDispose.family<LineServiceHours, String>((ref, lineId) async {
  _askNextServiceDay(ref);
  final hours = await ref.mobilityApi.lineServiceHours(lineId);
  return _ofADayGone(ref, hours.date) ? hours.copyWith(directions: const []) : hours;
});

/// A last departure this close is announced
const lastDepartureWarning = Duration(minutes: 60);

/// `toutes les 4 min`, `toutes les 2–4 min`, `toutes les 1 h 05`; the number of departures for a single one
String frequencyLabel(Frequency frequency) {
  final min = frequency.minMinutes;
  final max = frequency.maxMinutes ?? min;
  if (min == null || max == null) {
    return currentL10n.departuresCount(frequency.departures);
  }
  final interval = min == max
      ? formatDuration(min * 60)
      : max < 60
      ? '$min\u2060–\u2060${formatDuration(max * 60)}'
      : '${formatDuration(min * 60)}\u2060–\u2060${formatDuration(max * 60)}';
  return currentL10n.frequencyEvery(interval);
}

String periodLabel(ServicePeriod period) => switch (period) {
  ServicePeriod.earlyMorning => currentL10n.periodEarlyMorning,
  ServicePeriod.morningPeak => currentL10n.periodMorningPeak,
  ServicePeriod.daytime => currentL10n.periodDaytime,
  ServicePeriod.eveningPeak => currentL10n.periodEveningPeak,
  ServicePeriod.evening => currentL10n.periodEvening,
  ServicePeriod.night => currentL10n.periodNight,
};

/// What matters now about a direction's service: its last departure soon, the service over or not started yet,
/// else how often it leaves
({String text, bool warning}) serviceStatus(ServiceDirection direction, DateTime now) {
  if (now.isAfter(direction.last)) {
    return (text: currentL10n.serviceOver, warning: true);
  }
  if (now.isBefore(direction.first)) {
    return (text: currentL10n.serviceNotStarted(formatClock(direction.first)), warning: false);
  }
  final untilLast = direction.last.difference(now);
  if (untilLast <= lastDepartureWarning) {
    return (text: currentL10n.lastDepartureIn(formatDuration(untilLast.inSeconds)), warning: true);
  }
  final frequency = direction.frequencyAt(now);
  return (text: frequency == null ? '' : currentL10n.frequencyNow(frequencyLabel(frequency)), warning: false);
}

/// The direction of a stop's line [hours] a row of its departures goes towards ([destination], one of a direction's
/// names, `A / B`); its only one when no name says; null otherwise
ServiceDirection? directionTowards(LineServiceHours hours, String destination) =>
    hours.directions.where((direction) => direction.name.split(' / ').contains(destination)).firstOrNull ??
    (hours.directions.length == 1 ? hours.directions.single : null);

/// Whether [departure] is the last of its direction today (its planned time that of [direction]'s last, to the minute)
bool isLastDeparture(Departure departure, ServiceDirection direction) =>
    (departure.aimedTime ?? departure.time).difference(direction.last).inSeconds.abs() < 60;

/// The last departure of [direction] today among [departures] (not cancelled), null when it isn't listed: a row of
/// departures says it first, in the warning color (the audit's S2)
Departure? lastDepartureOf(List<Departure> departures, ServiceDirection? direction) => direction == null
    ? null
    : departures.where((departure) => !departure.cancelled && isLastDeparture(departure, direction)).firstOrNull;

/// The last departure today among [departures] of a row of [hours]' line towards [destination]: by its direction
/// ([directionTowards]), else by the last of any of them (a direction is named after its main destinations: Bécon's
/// last train to Versailles Rive Droite is the last of "Saint-Nom-la-Bretèche - Forêt de Marly / Nanterre Université")
Departure? lastDepartureOfLine(LineServiceHours hours, List<Departure> departures, String destination) {
  final direction = directionTowards(hours, destination);
  if (direction != null) {
    return lastDepartureOf(departures, direction);
  }
  return hours.directions.map((direction) => lastDepartureOf(departures, direction)).nonNulls.firstOrNull;
}

/// What a line without departure in the next two hours says in their place (the audit's S2): its first departure when
/// its day hasn't started (`Premier départ 00:47`: a night bus, the buses replacing a train tonight), its service over
/// and when it resumes ([next], the following service day's hours, when known: `Service terminé, reprise 06:09`),
/// else nothing in the next two hours. Null without its hours.
String? lineServiceNote(LineServiceHours? hours, DateTime now, {LineServiceHours? next}) {
  final directions = hours?.directions ?? const <ServiceDirection>[];
  if (directions.isEmpty) {
    return null;
  }
  if (directions.every((direction) => now.isAfter(direction.last))) {
    final resumes = [
      for (final direction in next?.directions ?? const <ServiceDirection>[])
        if (direction.first.isAfter(now)) direction.first,
    ]..sort();
    return resumes.isEmpty ? currentL10n.serviceEnded : currentL10n.serviceEndedResumes(formatClock(resumes.first));
  }
  final starts = [for (final direction in directions) direction.first]..sort();
  if (now.isBefore(starts.first)) {
    return currentL10n.firstDepartureAt(formatClock(starts.first));
  }
  return currentL10n.noDepartureTwoHours;
}

/// Today's first and last departures of each line of a stop, per direction, folded under its title (a stop's page
/// shows its departures first); a row unfolds its frequencies
class StopServiceHoursSection extends ConsumerStatefulWidget {
  const StopServiceHoursSection({super.key, required this.stopAreaId, this.lineIds});

  final String stopAreaId;

  /// The lines kept by the stop's filter; null for all of them
  final Set<String>? lineIds;

  @override
  ConsumerState<StopServiceHoursSection> createState() => _StopServiceHoursSectionState();
}

class _StopServiceHoursSectionState extends ConsumerState<StopServiceHoursSection> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final stopAreaId = widget.stopAreaId;
    final hours = ref.watch(stopServiceHoursProvider(stopAreaId));
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final theme = Theme.of(context);
    final keep = widget.lineIds;
    final rows = [
      for (final line in hours.value?.lines ?? const <LineServiceHours>[])
        if (keep == null || keep.contains(line.line.id))
          for (final direction in line.directions) (line.line, direction),
    ];
    // A bonus of the stop page: nothing while loading, a short line on failure
    return switch (hours) {
      AsyncData() when rows.isNotEmpty => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: AppCard(
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: () => setState(() => _open = !_open),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
                  child: Row(
                    children: [
                      Icon(Icons.schedule, color: theme.colorScheme.onSurfaceVariant),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(context.l10n.serviceHoursTitle, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                        ),
                      ),
                      Icon(_open ? Icons.expand_less : Icons.expand_more, color: theme.colorScheme.onSurfaceVariant),
                    ],
                  ),
                ),
              ),
              if (_open)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 12, 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (index, (line, direction)) in rows.indexed) ...[
                        if (index > 0) const Divider(indent: 36),
                        ServiceDirectionTile(
                          line: line,
                          direction: direction,
                          now: now,
                          // The line from this stop, towards this direction's destinations
                          onLine: () => context.push(Routes.line(line.id, at: stopAreaId, towards: direction.name)),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
      AsyncError() when !hours.hasValue => Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 0),
        child: Text(context.l10n.serviceHoursUnavailable, style: theme.textTheme.bodySmall),
      ),
      _ => const SizedBox.shrink(),
    };
  }
}

/// A direction's first and last departures and what matters now; tapped, its frequency over the day
class ServiceDirectionTile extends StatefulWidget {
  const ServiceDirectionTile({super.key, this.line, required this.direction, required this.now, this.onLine, this.named = false});

  /// Shown as a badge (stop pages); null on a line's page
  final LineSummary? line;

  /// Where it goes said, its first and last departures on the right, without a badge (a line's page both ways)
  final bool named;
  final ServiceDirection direction;
  final DateTime now;
  final VoidCallback? onLine;

  @override
  State<ServiceDirectionTile> createState() => _ServiceDirectionTileState();
}

class _ServiceDirectionTileState extends State<ServiceDirectionTile> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final direction = widget.direction;
    final status = serviceStatus(direction, widget.now);
    final line = widget.line;
    final named = line != null || widget.named;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => setState(() => _open = !_open),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                if (line != null) ...[
                  InkWell(onTap: widget.onLine, child: LineBadge(line, size: 26)),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        !named ? context.l10n.serviceFirstLast(formatClock(direction.first), formatClock(direction.last))
                            : context.l10n.towards(direction.name),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w500),
                      ),
                      if (status.text.isNotEmpty)
                        Text(
                          status.text,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: status.warning ? context.colors.warning : muted,
                            fontWeight: status.warning ? FontWeight.w600 : null,
                          ),
                        ),
                    ],
                  ),
                ),
                if (named) ...[
                  const SizedBox(width: 8),
                  Text(
                    context.l10n.serviceFirstLast(formatClock(direction.first), formatClock(direction.last)),
                    style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
                  ),
                ],
                Icon(_open ? Icons.expand_less : Icons.expand_more, size: 20, color: muted),
              ],
            ),
          ),
        ),
        if (_open)
          Padding(
            padding: EdgeInsets.only(left: line == null ? 0 : 36, bottom: 8),
            child: FrequencyTable(direction: direction, now: widget.now),
          ),
      ],
    );
  }
}

/// Frequency of each period of the day, the current one raised
class FrequencyTable extends StatelessWidget {
  const FrequencyTable({super.key, required this.direction, required this.now});

  final ServiceDirection direction;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final current = direction.frequencyAt(now);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final frequency in direction.frequencies)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: DefaultTextStyle.merge(
              style: TextStyle(
                fontWeight: frequency == current ? FontWeight.w600 : null,
                color: frequency == current ? null : theme.colorScheme.onSurfaceVariant,
              ),
              child: Wrap(
                spacing: 12,
                children: [
                  SizedBox(
                    width: MediaQuery.textScalerOf(context).scale(120),
                    child: Text(periodLabel(frequency.period)),
                  ),
                  Text(
                    '${formatClock(frequency.start)}–${formatClock(frequency.end)}',
                    style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
                  ),
                  Text(frequencyLabel(frequency)),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// The direction of a stop's [hours] (its timetable's) going to [destinations] (a direction of the line's detail): the
/// one naming most of them; null when none does
ServiceDirection? stopDirectionTowards(LineServiceHours hours, List<String> destinations) =>
    mostNamed(hours.directions, (direction) => direction.name, destinations);

/// Of a stop's [directions], each [nameOf]d after its main destinations (`A / B`), the one naming most of [destinations]
T? mostNamed<T>(List<T> directions, String Function(T direction) nameOf, List<String> destinations) {
  T? best;
  var most = 0;
  for (final direction in directions) {
    final names = nameOf(direction).split(' / ').toSet();
    final shared = destinations.where(names.contains).length;
    if (shared > most) {
      most = shared;
      best = direction;
    }
  }
  return best;
}

/// Today's first and last departures of a line, what matters now, and its frequencies unfolded on demand. Opened from a
/// stop ([at]): at that stop, the direction shown ([direction], found by its [destinations]) or every direction leaving
/// it both ways; else (or when the stop's timetable doesn't have it) the direction shown counted at its busiest stop.
class LineServiceHoursSummary extends ConsumerWidget {
  const LineServiceHoursSummary({super.key, required this.lineId, required this.direction, this.at, this.destinations = const []});

  final String lineId;

  /// Index of the direction shown in the line's detail; null both ways
  final int? direction;

  /// The stop the user comes from
  final String? at;

  /// The destinations of each direction of the line's detail
  final List<List<String>> destinations;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final at = this.at;
    final direction = this.direction;
    if (at != null) {
      final stop = ref.watch(stopServiceHoursProvider(at));
      if (stop.isLoading && !stop.hasValue) {
        // Never another stop's hours meanwhile
        return const SizedBox.shrink();
      }
      final hours = stop.value?.lines.where((line) => line.line.id == lineId).firstOrNull;
      final services = hours == null
          ? const <ServiceDirection>[]
          : direction == null
              ? hours.directions
              : [?(direction < destinations.length ? stopDirectionTowards(hours, destinations[direction]) : null)];
      if (services.isNotEmpty) {
        return _card(context, context.l10n.serviceCountedAt(stop.value!.stop.name), [
          for (final service in services) ServiceDirectionTile(direction: service, now: now, named: direction == null),
        ]);
      }
    }
    final hours = ref.watch(lineServiceHoursProvider(lineId)).value;
    final service = hours?.directions.where((candidate) => candidate.direction == (direction ?? 0)).firstOrNull;
    if (service == null) {
      return const SizedBox.shrink();
    }
    return _card(context, service.at == null ? null : context.l10n.serviceCountedAt(service.at!.name), [
      ServiceDirectionTile(direction: service, now: now),
    ]);
  }

  /// `Horaires du jour à Gare de Lyon`, then the directions
  Widget _card(BuildContext context, String? counted, List<Widget> tiles) {
    final theme = Theme.of(context);
    return AppCard(
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            [context.l10n.serviceHoursTitle, ?counted].join(' '),
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          ...tiles,
        ],
      ),
    );
  }
}
