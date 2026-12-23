import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../app/theme.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/map/map_overlay.dart';
import '../../core/offline/offline_banner.dart';
import '../../core/platform/share.dart';
import '../../core/utils/mode_kind.dart';
import '../../core/utils/refresh.dart';
import '../../core/widgets/async_view.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/page_back_button.dart';
import '../../core/widgets/skeleton.dart';
import '../../core/widgets/ui.dart';
import '../../core/telemetry/telemetry.dart';
import '../../l10n/l10n.dart';
import '../favorites/favorite_star.dart';
import '../follow/departure_follow.dart';
import '../follow/follow_widgets.dart';
import '../home/map_stops.dart';
import '../lines/line_vehicles.dart';
import '../lines/vehicle_sheet.dart';
import '../journey/journey_preferences.dart';
import '../journey/journey_request.dart';
import '../service_hours/service_hours.dart';
import '../traffic/disruption_widgets.dart';
import '../traffic/traffic_providers.dart';
import 'widgets/stop_alerts.dart';
import 'widgets/stop_departures_card.dart';
import 'widgets/stop_line_chips.dart';

final stopAreaProvider = FutureProvider.autoDispose.family<StopAreaDetail, String>(
  (ref, stopAreaId) => ref.mobilityApi.stopArea(stopAreaId),
);

/// Departures of a stop area, refreshed every 30 s while shown
/// Departures asked per line and destination (the API's most): enough for a station's board of its trains
const stopDeparturesLimit = 5;

final stopDeparturesProvider = FutureProvider.autoDispose.family<StopDepartures, String>((ref, stopAreaId) async {
  ref.refreshEvery(const Duration(seconds: 30));
  final telemetry = ref.read(telemetryProvider);
  final watch = Stopwatch()..start();
  final departures = await ref.mobilityApi.stopDepartures(stopAreaId, limit: stopDeparturesLimit);
  telemetry.timing('departures', watch.elapsed);
  return departures;
});

class StopScreen extends ConsumerWidget {
  const StopScreen({super.key, required this.stopAreaId});

  final String stopAreaId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stop = ref.watch(stopAreaProvider(stopAreaId));
    final scheme = Theme.of(context).colorScheme;
    final detail = stop.value;

    return MapOverlayScope(
      overlay: detail == null
          ? MapOverlay.empty
          : MapOverlay(
              pins: [
                for (final quay in detail.quays)
                  MapPin(point: LatLng(quay.lat, quay.lon), color: scheme.secondary, size: 8, label: quay.name),
                // The same marker as on the page it was opened from, with its lines, and the stops around it: the map
                // doesn't change as a stop opens
                ...stopPins(
                  context,
                  [
                    ...ref.watch(mapStopsProvider).value ?? const <StopAreaSummary>[],
                    StopAreaSummary(id: detail.id, name: detail.name, lat: detail.lat, lon: detail.lon, lines: detail.lines),
                  ],
                  severities: ref.watch(lineSeveritiesProvider),
                  opened: detail.id,
                ),
              ],
              fit: [LatLng(detail.lat, detail.lon)],
            ),
      child: AsyncView(
        value: stop,
        onRetry: () => ref.invalidate(stopAreaProvider(stopAreaId)),
        page: true,
        data: (detail) => _StopContent(detail: detail),
      ),
    );
  }
}

class _StopContent extends ConsumerStatefulWidget {
  const _StopContent({required this.detail});

  final StopAreaDetail detail;

  @override
  ConsumerState<_StopContent> createState() => _StopContentState();
}

/// The audit's design B: the title and actions, the lines as chips that filter what follows (pinned once scrolled), what
/// touches the stop now, its departures by line; then, folded, its lines' disruptions elsewhere and to come, today's
/// service, the walking connections
class _StopContentState extends ConsumerState<_StopContent> {
  /// [StopFilter.id] of the chip chosen; null for every line
  String? _filter;

  @override
  Widget build(BuildContext context) {
    final detail = widget.detail;
    final theme = Theme.of(context);
    final departures = ref.watch(stopDeparturesProvider(detail.id));
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final closedLines = ref.watch(stopClosedLinesProvider(detail.id)).value ?? const <String>{};
    final filters = StopFilter.of(detail.lines);
    final filter = filters.where((filter) => filter.id == _filter).firstOrNull;
    final keep = filter?.ids;
    void goThere() => context.push(
      Routes.journey(
        ref
            .read(journeyPreferencesProvider)
            .apply(
              JourneyRequest(
                from: const JourneyPlace.currentLocation(),
                to: JourneyPlace.stopArea(name: detail.name, id: detail.id, lat: detail.lat, lon: detail.lon),
              ),
            ),
      ),
    );

    // What touches the stop now over its departures; its lines' disruptions elsewhere and to come folded under them
    final lines = {for (final line in detail.lines) line.id: line};
    final disruptions = [
      for (final disruption in ref.watch(stopDisruptionsProvider(detail.id)).value ?? const <Disruption>[])
        if (keep == null || disruption.lineIds.isEmpty || disruption.lineIds.any(keep.contains)) disruption,
    ];
    final here = disruptions.where((disruption) => disruption.active && disruption.here != false).toList();
    final elsewhere = disruptions.where((disruption) => disruption.active && disruption.here == false).toList();
    final upcoming = disruptions.where((disruption) => !disruption.active).toList();
    Widget? badges(Disruption disruption) {
      final shown = disruption.lineIds.map((id) => lines[id]).nonNulls.take(2).toList();
      return shown.isEmpty
          ? null
          : Row(mainAxisSize: MainAxisSize.min, children: [for (final line in shown) LineBadge(line, size: 20)]);
    }

    return RefreshIndicator(
      onRefresh: () => ref.refresh(stopDeparturesProvider(detail.id).future),
      child: CustomScrollView(
        controller: PanelScrollScope.of(context),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(4, 0, 16, 0),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const PageBackButton(),
                      Expanded(
                        child: Text(detail.name, style: theme.textTheme.headlineSmall, maxLines: 2, overflow: TextOverflow.ellipsis),
                      ),
                      if (detail.wheelchairBoarding == 1)
                        Tooltip(
                          message: context.l10n.wheelchairAccessible,
                          child: IconBubble(Icons.accessible, color: theme.colorScheme.secondary, size: 28),
                        ),
                      FavoriteStar(
                        target: StopTarget(
                          StopAreaSummary(id: detail.id, name: detail.name, lat: detail.lat, lon: detail.lon, lines: detail.lines),
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 0, 4),
                    child: Row(
                      // A label may take two lines: the discs stay in line
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        Expanded(child: RoundAction(icon: Icons.directions, label: context.l10n.goThere, primary: true, onPressed: goThere)),
                        if (detail.lines.isNotEmpty)
                          Expanded(
                            child: RoundAction(
                              icon: Icons.schedule,
                              label: context.l10n.timetableShort,
                              onPressed: () => context.push(Routes.timetable(detail.id, lineId: filter?.line?.id)),
                            ),
                          ),
                        Expanded(
                          child: RoundAction(
                            icon: Icons.ios_share,
                            label: context.l10n.share,
                            onPressed: () => shareLink(context, title: detail.name, location: Routes.stop(detail.id)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          // Its lines as filters, kept in sight while the departures scroll by
          if (filters.isNotEmpty)
            PinnedHeaderSliver(
              child: ColoredBox(
                color: theme.colorScheme.surface,
                child: Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: StopLineChips(
                    filters: filters,
                    selected: filter?.id,
                    closed: closedLines,
                    onSelected: (id) => setState(() => _filter = id),
                  ),
                ),
              ),
            ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            // Built whole: a few cards, which the tests and the screen reader find without scrolling
            sliver: SliverToBoxAdapter(
              child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                StopAlerts(disruptions: here, lines: lines),
                SectionTitle(context.l10n.nextDepartures, trailing: UpdatedAgo(value: departures)),
                AppCard(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                  child: AsyncView(
                    value: departures,
                    loading: const SkeletonCards(count: 3, height: 52),
                    onRetry: () => ref.invalidate(stopDeparturesProvider(detail.id)),
                    data: (departures) => _DepartureList(departures: departures, now: now, stop: detail, keep: keep),
                  ),
                ),
                if (elsewhere.isNotEmpty || upcoming.isNotEmpty) const SizedBox(height: 12),
                if (elsewhere.isNotEmpty)
                  FoldedDisruptions(
                    disruptions: elsewhere,
                    title: context.l10n.elsewhereOnLines(elsewhere.length),
                    icon: worksIcon,
                    leading: badges,
                  ),
                if (upcoming.isNotEmpty)
                  FoldedDisruptions(
                    disruptions: upcoming,
                    title: context.l10n.upcomingDisruptions(upcoming.length),
                    icon: Icons.event_outlined,
                    leading: badges,
                  ),
                StopServiceHoursSection(stopAreaId: detail.id, lineIds: keep),
                if (detail.connections.isNotEmpty) ...[
                  SectionTitle(context.l10n.walkingConnections),
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        for (final (index, connection) in detail.connections.indexed) ...[
                          if (index > 0) const Divider(indent: 56),
                          ListTile(
                            leading: const IconBubble(Icons.directions_walk, size: 32),
                            title: Text(connection.name),
                            // What one finds there, as in the search
                            subtitle: connection.lines.isEmpty
                                ? null
                                : Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Wrap(
                                      spacing: 4,
                                      runSpacing: 4,
                                      children: [for (final line in connection.lines) LineBadge(line, size: 20)],
                                    ),
                                  ),
                            trailing: connection.minTransferSeconds == null
                                ? const Icon(Icons.chevron_right)
                                : Text(
                                    context.l10n.minutesShort((connection.minTransferSeconds! / 60).ceil()),
                                    style: theme.textTheme.bodySmall,
                                  ),
                            onTap: () => context.push(Routes.stop(connection.id)),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DepartureList extends ConsumerWidget {
  const _DepartureList({required this.departures, required this.now, required this.stop, this.keep});

  final StopDepartures departures;
  final DateTime now;
  final StopAreaDetail stop;

  /// The lines a chip keeps; null for all of them
  final Set<String>? keep;

  /// At most this many lines have their vehicles asked, to say where the next one is (one request a minute each where
  /// the backend has no snapshot of the whole network)
  static const _approachLines = 4;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A long press on a departure offers to follow it
    final summary = StopAreaSummary(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon, lines: stop.lines);
    VoidCallback? follow(LineDepartures row, String destination, Departure? departure) =>
        followDepartureAction(context, ref, stop: summary, line: row.line, destination: destination, departure: departure);
    final departures = shownDepartures(ref, this.departures, now);
    final rows = departures.lines
        .where((line) => line.departures.isNotEmpty && (keep == null || keep!.contains(line.line.id)))
        .toList();
    // The departure followed from here, if any: its bell
    final followed = ref.watch(departureFollowProvider);
    bool follows(LineSummary line, String destination, List<Departure> candidates) =>
        followed != null &&
        followed.stopAreaId == stop.id &&
        followed.line.id == line.id &&
        followed.destination == destination &&
        candidates.any((candidate) => sameStopDeparture(candidate, followed.departure));
    final theme = Theme.of(context);
    // Where the vehicles of the lines on the road (bus, tram) are, for their next departure
    final watched = {
      for (final row in rows)
        if (!row.line.mode.isRail && departures.realtimeAvailable) row.line.id,
    }.take(_approachLines);
    final vehicles = {
      for (final id in watched) id: ref.watch(shownLineVehiclesProvider(id)).value?.vehicles ?? const <Vehicle>[],
    };
    // Each line's frequency now, over its line's departures
    final hours = ref.watch(stopServiceHoursProvider(stop.id)).value;
    String? frequencyOf(LineSummary line) {
      for (final lineHours in hours?.lines ?? const <LineServiceHours>[]) {
        if (lineHours.line.id != line.id) {
          continue;
        }
        for (final direction in lineHours.directions) {
          if (direction.frequencyAt(now) case final frequency?) {
            return frequencyLabel(frequency);
          }
        }
      }
      return null;
    }

    Widget departureRow(LineDepartures row, {bool showBadge = true}) => LineDeparturesRow(
          row: row,
          now: now,
          sayShortTrain: shortTrainsDiffer(rows.where((other) => other.line.id == row.line.id)),
          last: lastOf(hours, row),
          realtimeAvailable: departures.realtimeAvailable,
          showBadge: showBadge,
          approach: switch (row.departures.firstOrNull) {
            final first? => vehicleApproach(first, stop.id, vehicles[row.line.id] ?? const [], now, mode: row.line.mode),
            null => null,
          },
          // Its vehicle, whatever the mode: where it is, its next stops; its line from there
          onTap: switch (row.departures.firstOrNull) {
            final first? => () =>
                openDepartureVehicle(context, line: row.line, stopId: stop.id, departure: first, destination: row.destination),
            null => () => context.push(Routes.line(row.line.id, at: stop.id, towards: row.destination)),
          },
          onLongPress: follow(row, row.destination, row.departures.firstOrNull),
          followed: follows(row.line, row.destination, row.departures),
        ).still();

    final groups = _groups(rows);
    // The lines without departure in the next two hours, what their service says in their place (closed ones aside: their
    // chip and card say it); the next service day asked once one's is over, for when it resumes
    final closed = ref.watch(stopClosedLinesProvider(stop.id)).value ?? const <String>{};
    final listed = {for (final row in rows) row.line.id};
    final silent = [
      for (final line in stop.lines)
        if (!listed.contains(line.id) && !closed.contains(line.id) && (keep == null || keep!.contains(line.id)))
          if (hours?.lines.where((hours) => hours.line.id == line.id).firstOrNull case final lineHours?) (line, lineHours),
    ];
    final over = silent.any((entry) => entry.$2.directions.every((direction) => now.isAfter(direction.last)));
    final next = over && hours != null
        ? ref.watch(stopNextServiceHoursProvider((
            stopAreaId: stop.id,
            date: DateTime(hours.date.year, hours.date.month, hours.date.day + 1),
          ))).value
        : null;
    int rank(LineSummary line) => ModeKind.transit.indexOf(ModeKind.of(line.mode));
    // Those starting soon first (a night bus, the replacement buses tonight), in the order they start; the ones over last
    DateTime soonest(LineServiceHours hours) => hours.directions.every((direction) => now.isAfter(direction.last))
        ? DateTime(9999)
        : hours.directions.map((direction) => direction.first).reduce((a, b) => a.isBefore(b) ? a : b);
    final notes = [
      for (final (line, lineHours) in silent)
        if (lineServiceNote(lineHours, now, next: next?.lines.where((hours) => hours.line.id == line.id).firstOrNull)
            case final note?)
          (line: line, note: note, soonest: soonest(lineHours)),
    ]..sort((a, b) {
        final kind = rank(a.line).compareTo(rank(b.line));
        return kind != 0 ? kind : a.soonest.compareTo(b.soonest);
      });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!departures.realtimeAvailable)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: NoticeLine(icon: Icons.schedule, text: context.l10n.realtimeUnavailable),
          ),
        if (rows.isEmpty && notes.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(context.l10n.noDepartureTwoHours, style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
          ),
        for (final (index, group) in groups.indexed) ...[
          if (index > 0) const Divider(height: 1),
          // Its badge and frequency once, opening the line; its departures under them
          StopLineHeader(
            line: group.first.line,
            frequency: frequencyOf(group.first.line),
            onTap: () => context.push(Routes.line(group.first.line.id, at: stop.id)),
          ),
          if (group.first.line.mode.isRail)
            for (final (index, train) in trainBoard(group, perDestination: stopDeparturesLimit).take(_trainsShown).indexed) ...[
              if (index > 0) const Divider(indent: 48),
              TrainDepartureRow(
                line: group.first.line,
                departure: train.departure,
                destination: train.destination,
                now: now,
                showBadge: false,
                sayShortTrain: shortTrainsDiffer(group),
                last: switch (hours?.lines.where((line) => line.line.id == group.first.line.id).firstOrNull) {
                  final line? => lastDepartureOfLine(line, [train.departure], train.destination) != null,
                  null => false,
                },
                // That very train: where it is, the stations it served, its next ones
                onTap: () => openDepartureVehicle(context, line: group.first.line, stopId: stop.id, departure: train.departure, destination: train.destination),
                onLongPress: follow(group.first, train.destination, train.departure),
                followed: follows(group.first.line, train.destination, [train.departure]),
              ).still(),
            ]
          else
            for (final (index, row) in group.indexed) ...[
              if (index > 0) const Divider(indent: 48),
              departureRow(row, showBadge: false),
            ],
        ],
        // A row each after the lines that leave soon, its header saying it; the many of a large station at night folded
        if (notes.isNotEmpty) ...[
          if (groups.isNotEmpty) const Divider(height: 1),
          _SilentLines(lines: [for (final entry in notes) (line: entry.line, note: entry.note)], stopId: stop.id),
        ],
      ],
    );
  }

  /// The rows of each line together, the next departure first; the lines by kind as their chips (metro, RER · Train,
  /// tram, bus), the next departure first within a kind
  static List<List<LineDepartures>> _groups(List<LineDepartures> rows) {
    final lines = <String, List<LineDepartures>>{};
    for (final row in nextFirst(rows)) {
      lines.putIfAbsent(row.line.id, () => []).add(row);
    }
    int rank(LineDepartures row) => ModeKind.transit.indexOf(ModeKind.of(row.line.mode));
    // By kind, then in the order of their first departure (the order they were met in)
    final groups = lines.values.toList();
    final order = {for (final (index, group) in groups.indexed) group: index};
    return groups..sort((a, b) {
        final kind = rank(a.first).compareTo(rank(b.first));
        return kind != 0 ? kind : order[a]!.compareTo(order[b]!);
      });
  }

  /// At most, per train line: the timetable has the others
  static const _trainsShown = 10;
}

/// Where the vehicle of [departure] from [stopId] is, among [vehicles] of its line: `en approche` when its next stop
/// is this one, `à 2 arrêts d'ici` further, `à quai` (`à l'arrêt` for a bus, [mode]) when it stands there already
/// (a metro waiting at its terminus); null when the departure itself says it is there or coming (`À quai`,
/// `En approche`: within the minute, as `departureLabel`) or not found (the vehicle expected at the stop within 90 s of
/// the departure)
String? vehicleApproach(Departure departure, String stopId, List<Vehicle> vehicles, DateTime now, {TransportMode? mode}) {
  if ((departure.atStop ?? false) || departure.time.difference(now).inSeconds < 60) {
    return null;
  }
  for (final vehicle in vehicles) {
    final index = vehicle.calls.indexWhere(
      (call) => call.stopId == stopId && call.expectedAt.difference(departure.time).inSeconds.abs() <= 90,
    );
    if (index == 0 && (vehicle.fromStopId == null || (vehicle.progress >= 1 && vehicle.toStopId == stopId))) {
      return mode == null ? currentL10n.vehicleAtStop : atStopLabel(mode);
    }
    if (index >= 0) {
      return index == 0 ? currentL10n.departureVehicleApproaching : currentL10n.departureVehicleAway(index);
    }
  }
  return null;
}

/// The lines of a stop without departure in the next two hours, a row each (its header with what its service says,
/// `Service terminé, reprise 06:09`), at most [_shown] before "N autres lignes" unfolding them in place
class _SilentLines extends StatefulWidget {
  const _SilentLines({required this.lines, required this.stopId});

  final List<({LineSummary line, String note})> lines;
  final String stopId;

  static const _shown = 4;

  @override
  State<_SilentLines> createState() => _SilentLinesState();
}

class _SilentLinesState extends State<_SilentLines> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final lines = widget.lines;
    final folded = !_all && lines.length > _SilentLines._shown + 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, entry) in (folded ? lines.take(_SilentLines._shown) : lines).indexed) ...[
          if (index > 0) const Divider(height: 1, indent: 48),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: StopLineHeader(
              line: entry.line,
              frequency: entry.note,
              onTap: () => context.push(Routes.line(entry.line.id, at: widget.stopId)),
            ),
          ),
        ],
        if (folded)
          InkWell(
            onTap: () => setState(() => _all = true),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(48, 10, 0, 10),
              child: Text(
                context.l10n.moreLines(lines.length - _SilentLines._shown),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w600),
              ),
            ),
          ),
      ],
    );
  }
}

/// A line's badge over its departures, with how often it runs now (`toutes les 12–15 min`); a chevron: it opens the line
class StopLineHeader extends StatelessWidget {
  const StopLineHeader({super.key, required this.line, required this.frequency, required this.onTap});

  final LineSummary line;

  /// How often it runs now (`toutes les 12–15 min`); without departure soon, what its service says
  final String? frequency;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final muted = context.colors.muted;
    return Semantics(
      button: true,
      label: context.l10n.lineOpen(line.label),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(
            children: [
              LineBadge(line, size: 24),
              const SizedBox(width: 12),
              Expanded(
                child: frequency == null
                    ? const SizedBox.shrink()
                    : Text(
                        frequency!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: muted),
                      ),
              ),
              Icon(Icons.chevron_right, size: 20, color: muted),
            ],
          ),
        ),
      ),
    );
  }
}
