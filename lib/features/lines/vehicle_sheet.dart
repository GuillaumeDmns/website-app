import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/routes.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/utils/colors.dart';
import '../../core/utils/punctuality.dart';
import '../../core/utils/time_format.dart';
import '../../core/widgets/departure_time.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import 'line_vehicles.dart';
import '../../app/theme.dart';

/// Mission of a vehicle: the stops it served with their real times (folded), its next stops with their times, kept up
/// to date while open
/// [onFollow]: "Suivre", the map keeping the vehicle in view
/// True when it was closed to open another page (a stop of the vehicle, its line): the page under it keeps it to open
/// it again when the user comes back ([LineScreen])
Future<bool?> showVehicleSheet(BuildContext context, {required LineSummary line, required Vehicle vehicle, VoidCallback? onFollow}) {
  final router = GoRouter.of(context);
  return showModalBottomSheet<bool>(
    context: context,
    // Above the whole app, not inside the panel or the bottom sheet
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (context) => _VehicleSheet(
      line: line,
      vehicle: vehicle,
      query: (lineId: line.id, vehicle: vehicle.id, stop: null, trainNumber: null, aimed: null),
      router: router,
      onFollow: onFollow,
    ),
  );
}

/// The train of a departure of [stopId]'s board, found by its number, else by its planned time there: where it is,
/// the stations it served with their real times, its next ones; "Voir la ligne" since the row no longer opens it
Future<void> showDepartureVehicleSheet(
  BuildContext context, {
  required LineSummary line,
  required String stopId,
  required Departure departure,
  String? destination,
}) {
  final router = GoRouter.of(context);
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (context) => _VehicleSheet(
      line: line,
      query: (
        lineId: line.id,
        vehicle: null,
        stop: stopId,
        trainNumber: departure.trainNumber,
        aimed: departure.aimedTime ?? departure.time,
      ),
      router: router,
      destination: destination,
      showLine: true,
    ),
  );
}

/// Several vehicles of one mark of the stop list (running the same way between the same two stops): which one to
/// open, each with its destination, its next stop and when it gets there, its delay
Future<Vehicle?> showVehicleChooser(
  BuildContext context, {
  required LineSummary line,
  required List<Vehicle> vehicles,
  required DateTime now,
}) =>
    showModalBottomSheet<Vehicle>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (context) {
        final theme = Theme.of(context);
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 8),
            children: [
              for (final vehicle in vehicles)
                ListTile(
                  leading: VehicleCapsule(line: line, scale: 0.8),
                  title: Text(
                    [?vehicle.name, context.l10n.towards(vehicle.destination ?? '?')].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    [
                      '${vehicle.toStopName ?? ''} · ${vehicleWhen(vehicle, now, line.mode, atStop: vehicle.expectedAt.difference(now).inSeconds < 30)}',
                      ?vehicleDelay(vehicle),
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: vehicleDelay(vehicle) == null ? context.colors.muted : context.colors.delayed,
                    ),
                  ),
                  onTap: () => Navigator.pop(context, vehicle),
                ),
            ],
          ),
        );
      },
    );

/// [vehicle] in a new fetch: same id, or (vehicles found from passages per stop have no lasting id) the one of the
/// same direction whose next stop is one [vehicle] had still to serve, expected there at about the same time (within
/// 90 s). Only its next stop counts: a vehicle never goes back, and the one behind, sharing times further down the
/// line where passages were chained wrongly, must not be taken for it
Vehicle? sameVehicle(Vehicle vehicle, List<Vehicle> vehicles) {
  for (final other in vehicles) {
    if (other.id == vehicle.id) {
      return other;
    }
  }
  final times = {for (final call in vehicle.calls) call.stopId: call.expectedAt};
  Vehicle? best;
  var bestGap = 91;
  for (final other in vehicles.where((other) => other.direction == vehicle.direction)) {
    final next = other.calls.firstOrNull;
    final time = next == null ? null : times[next.stopId];
    final gap = time == null ? null : next!.expectedAt.difference(time).inSeconds.abs();
    if (gap != null && gap < bestGap) {
      best = other;
      bestGap = gap;
    }
  }
  return best;
}

class _VehicleSheet extends ConsumerStatefulWidget {
  const _VehicleSheet({
    required this.line,
    required this.query,
    required this.router,
    this.vehicle,
    this.destination,
    this.showLine = false,
    this.onFollow,
  });

  final LineSummary line;

  /// The vehicle tapped on the line, null when opened from a departure (the journey found gives it)
  final Vehicle? vehicle;

  /// Its journey, for the stops it served
  final RunQuery query;
  final GoRouter router;

  /// The departure's destination, until its journey is found
  final String? destination;

  /// "Voir la ligne" by the close button
  final bool showLine;
  final VoidCallback? onFollow;

  @override
  ConsumerState<_VehicleSheet> createState() => _VehicleSheetState();
}

class _VehicleSheetState extends ConsumerState<_VehicleSheet> {
  /// As in the line's latest vehicles, once found there
  Vehicle? _latest;

  /// The stops it served are shown
  bool _pastShown = false;

  @override
  Widget build(BuildContext context) {
    final runAsync = ref.watch(vehicleRunProvider(widget.query));
    final run = runAsync.value;
    ref.listen(lineVehiclesProvider(widget.line.id), (_, next) {
      final known = _latest ?? widget.vehicle ?? run?.vehicle;
      final found = known == null || next.value == null ? null : sameVehicle(known, next.value!.vehicles);
      if (found != null) {
        setState(() => _latest = found);
      }
    });
    final vehicle = _latest ?? widget.vehicle ?? run?.vehicle;
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final theme = Theme.of(context);
    final mode = widget.line.mode;
    final color = parseHexColor(widget.line.color, theme.colorScheme.primary);
    // The stops it hasn't left yet: its own calls when placed on the line, else its journey's
    final calls = vehicle != null
        ? [
            for (final (index, call) in vehicle.calls.indexed)
              if (leavesAt(vehicle, index, mode).isAfter(now)) call,
          ]
        : [
            for (final call in run?.next ?? const <VehicleCall>[])
              if ((call.departureAt ?? call.expectedAt.add(standingTime(mode))).isAfter(now)) call,
          ];
    final past = run?.past ?? const <PastCall>[];
    final shownPast = _pastShown ? past : const <PastCall>[];
    // A stop's time moved by the real time: room for the planned one, struck through, on every row
    final retimed = calls.any((call) => RetimedClock.moved(call.expectedAt, _CallRow.plannedOf(call)) != 0) ||
        shownPast.any((call) => call.time != null && RetimedClock.moved(call.time!, _PastRow.plannedOf(call)) != 0);
    final name = vehicle?.name ?? run?.name;
    final subtitle = [widget.line.label, ?name].join(' · ');
    // Its delay as its next stop's clocks differ (the app's one rule, as its rows below)
    final delay = switch ((vehicle?.delaySeconds ?? calls.firstOrNull?.delaySeconds, vehicle?.expectedAt ?? calls.firstOrNull?.expectedAt)) {
      (final seconds?, final at?) => movedMinutes(at, at.subtract(Duration(seconds: seconds))),
      _ => 0,
    };
    // On a line of its own, the subtitle having no room left on a phone: a short train, when it left its last stop as
    // measured
    final details = [
      if ((vehicle?.trainLength ?? run?.trainLength) == TrainLength.short) context.l10n.shortTrain,
      if (vehicle?.leftAt case final leftAt?) context.l10n.vehicleLeftAt(formatClock(leftAt)),
    ].join(' · ');
    // Opened from a departure: its journey looked for, or not found
    final searching = vehicle == null && run == null && runAsync.isLoading;
    final notFound = vehicle == null && run == null && !runAsync.isLoading;

    void openStop(String stopId) {
      Navigator.pop(context, true);
      widget.router.push(Routes.stop(stopId));
    }

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
              child: Row(
                children: [
                  VehicleCapsule(line: widget.line, scale: 0.9),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.l10n.towards(vehicle?.destination ?? run?.destination ?? widget.destination ?? '?'),
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        Row(
                          children: [
                            Flexible(
                              child: Text(subtitle, style: theme.textTheme.bodySmall, overflow: TextOverflow.ellipsis),
                            ),
                            if (delay != 0) ...[
                              const SizedBox(width: 8),
                              Flexible(child: _DelayLabel(delay)),
                            ],
                          ],
                        ),
                        if (details.isNotEmpty)
                          Text(
                            '${details[0].toUpperCase()}${details.substring(1)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted),
                          ),
                      ],
                    ),
                  ),
                  if (widget.showLine)
                    IconButton(
                      tooltip: context.l10n.vehicleSeeLine,
                      icon: const Icon(Icons.route),
                      // The line opened with where the user is: the stop, the vehicle's direction, the vehicle open
                      onPressed: () {
                        Navigator.pop(context, true);
                        widget.router.push(Routes.line(
                          widget.line.id,
                          at: widget.query.stop,
                          direction: vehicle?.direction,
                          towards: vehicle == null ? widget.destination : null,
                          vehicle: vehicle?.id,
                        ));
                      },
                    ),
                  IconButton(
                    tooltip: context.l10n.close,
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            if (vehicle?.stale ?? false)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(context.l10n.vehicleStale, style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted)),
              ),
            if (widget.onFollow case final follow?)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: FilledButton.tonalIcon(
                  icon: const Icon(Icons.my_location),
                  label: Text(context.l10n.vehicleFollow),
                  onPressed: () {
                    Navigator.pop(context);
                    follow();
                  },
                ),
              ),
            const Divider(height: 1),
            if (searching)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (notFound)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Text(context.l10n.vehicleRunNotFound, style: theme.textTheme.bodyMedium),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  children: [
                    if (past.isNotEmpty)
                      _PastToggle(
                        count: past.length,
                        rail: mode.isRail,
                        actual: past.any((call) => call.measured),
                        shown: _pastShown,
                        onTap: () => setState(() => _pastShown = !_pastShown),
                      ),
                    for (final (i, call) in shownPast.indexed)
                      _PastRow(
                        call: call,
                        retimed: retimed,
                        color: color,
                        isFirst: i == 0,
                        onTap: () => openStop(call.stopId),
                      ),
                    if (calls.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(context.l10n.nextStopsUnavailable, style: theme.textTheme.bodyMedium),
                      ),
                    for (final (i, call) in calls.indexed)
                      _CallRow(
                        call: call,
                        retimed: retimed,
                        now: now,
                        mode: mode,
                        color: color,
                        isFirst: i == 0,
                        isLast: i == calls.length - 1,
                        joined: i == 0 && shownPast.isNotEmpty,
                        onTap: () => openStop(call.stopId),
                      ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Text(
                context.l10n.vehicleTimesNotice,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "5 gares desservies · heures réelles", unfolding them
class _PastToggle extends StatelessWidget {
  const _PastToggle({required this.count, required this.rail, required this.actual, required this.shown, required this.onTap});

  final int count;

  /// Stations rather than stops
  final bool rail;

  /// Some of their times were measured
  final bool actual;
  final bool shown;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = [
      rail ? context.l10n.vehicleServedStations(count) : context.l10n.vehicleServedStops(count),
      if (actual) context.l10n.vehicleActualTimes,
    ].join(' · ');
    return Semantics(
      button: true,
      expanded: shown,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: scaledHeight(context, 40)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 16, 4),
            child: Row(
              children: [
                Icon(shown ? Icons.expand_less : Icons.expand_more, size: 20, color: context.colors.muted),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted, fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A stop it served: when it was there (measured, else expected, muted), its planned time struck through when moved
class _PastRow extends StatelessWidget {
  const _PastRow({required this.call, required this.retimed, required this.color, required this.isFirst, required this.onTap});

  /// When it was planned there, matching [PastCall.time]
  static DateTime? plannedOf(PastCall call) => call.departure != null ? call.aimedDeparture : call.aimedArrival;

  final PastCall call;
  final bool retimed;
  final Color color;
  final bool isFirst;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final time = call.time;
    final muted = context.colors.muted;
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        height: scaledHeight(context, _CallRow._height),
        child: Row(
          children: [
            SizedBox(
              width: retimed ? 112 : 72,
              child: Padding(
                padding: const EdgeInsets.only(left: 20),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: time == null
                        ? const SizedBox.shrink()
                        : RetimedClock(
                            time: time,
                            planned: plannedOf(call),
                            // Measured: as sure as a time gets; else only expected
                            style: call.measured
                                ? const TextStyle(fontWeight: FontWeight.w600)
                                : TextStyle(color: muted, fontStyle: FontStyle.italic),
                          ),
                  ),
                ),
              ),
            ),
            SizedBox(
              width: 28,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Column(
                    children: [
                      Expanded(child: Container(width: 4, color: isFirst ? Colors.transparent : color)),
                      Expanded(child: Container(width: 4, color: color)),
                    ],
                  ),
                  // Filled: passed
                  Container(width: 10, height: 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                call.stopName ?? call.stopId,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: muted),
              ),
            ),
            if (call.platform != null)
              Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Text(context.l10n.platform(call.platform!), style: theme.textTheme.bodySmall?.copyWith(color: muted)),
              )
            else
              const SizedBox(width: 16),
          ],
        ),
      ),
    );
  }
}

/// A next stop: time, then the stop on the vehicle's line
class _CallRow extends StatelessWidget {
  const _CallRow({
    required this.call,
    required this.retimed,
    required this.now,
    required this.mode,
    required this.color,
    required this.isFirst,
    required this.isLast,
    required this.onTap,
    this.joined = false,
  });

  static const _height = 48.0;

  /// When the vehicle was planned at [call]: its time less its delay, null without one
  static DateTime? plannedOf(VehicleCall call) => switch (call.delaySeconds) {
        final delay? => call.expectedAt.subtract(Duration(seconds: delay)),
        null => null,
      };

  final VehicleCall call;

  /// Some stop's time moved: the time column has room for a planned time struck through
  final bool retimed;
  final DateTime now;
  final TransportMode mode;
  final Color color;
  final bool isFirst;
  final bool isLast;

  /// The stops it served are shown above: the line comes from them
  final bool joined;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final seconds = call.expectedAt.difference(now).inSeconds;
    final until = seconds <= 30
        ? atStopLabel(mode)
        : seconds < 3600
        ? context.l10n.minutesShort((seconds / 60).ceil())
        : null;

    return InkWell(
      onTap: onTap,
      child: SizedBox(
        // Taller with a larger text size, as much as its text
        height: scaledHeight(context, _height),
        child: Row(
          children: [
            SizedBox(
              width: retimed ? 112 : 72,
              child: Padding(
                padding: const EdgeInsets.only(left: 20),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      // Estimated from the usual rides, not the real time: in italics, not raised
                      child: RetimedClock(
                        time: call.expectedAt,
                        planned: plannedOf(call),
                        style: call.estimated
                            ? TextStyle(fontStyle: FontStyle.italic, color: context.colors.muted)
                            : const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (until != null)
                      // "à l'arrêt", "at the platform": smaller rather than over the line
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(until, maxLines: 1, style: theme.textTheme.bodySmall?.copyWith(
                          color: call.estimated ? context.colors.muted : context.colors.live,
                          fontStyle: call.estimated ? FontStyle.italic : null,
                        )),
                      ),
                  ],
                ),
              ),
            ),
            SizedBox(
              width: 28,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Column(
                    children: [
                      Expanded(child: Container(width: 4, color: isFirst && !joined ? Colors.transparent : color)),
                      Expanded(child: Container(width: 4, color: isLast ? Colors.transparent : color)),
                    ],
                  ),
                  Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surface,
                      shape: BoxShape.circle,
                      border: Border.all(color: color, width: 3),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                call.stopName ?? call.stopId,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: isFirst ? FontWeight.w600 : FontWeight.w400),
              ),
            ),
            if (call.platform != null)
              Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Text(context.l10n.platform(call.platform!), style: theme.textTheme.bodySmall),
              )
            else
              const SizedBox(width: 16),
          ],
        ),
      ),
    );
  }
}

/// `3 min de retard` or `2 min d'avance`, in words (a sign beside a time reads as a sum to make), from [shownOffset] off
class _DelayLabel extends StatelessWidget {
  const _DelayLabel(this.minutes);

  /// Late above 0, early below ([movedMinutes])
  final int minutes;

  @override
  Widget build(BuildContext context) {
    return Text(
      minutes > 0 ? context.l10n.goMinutesLate(minutes) : context.l10n.goMinutesEarly(-minutes),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: RetimedClock.colorOf(context, minutes), fontWeight: FontWeight.w600, fontSize: 12),
    );
  }
}
