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
import '../../l10n/l10n.dart';
import '../vehicle/vehicle_ride.dart';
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
    final known = _latest ?? widget.vehicle ?? run?.vehicle;
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final theme = Theme.of(context);
    final mode = widget.line.mode;
    final color = parseHexColor(widget.line.color, theme.colorScheme.primary);
    // Moved along since its fetch, as on the map
    final fetchedAt = ref.watch(lineVehiclesProvider(widget.line.id)).value?.fetchedAt;
    final placed = known == null || fetchedAt == null ? null : vehicleAt(known, fetchedAt, now, mode);
    final vehicle = placed?.vehicle ?? known;
    final ride = rideOf(run: run, vehicle: vehicle, progress: placed?.progress, mode: mode, now: now);
    final name = vehicle?.name ?? run?.name;
    final subtitle = [widget.line.label, ?name].join(' · ');
    // Its delay as its next stop's clocks differ (the app's one rule, as its rows below)
    final next = ride.firstAhead < ride.stops.length ? ride.stops[ride.firstAhead] : null;
    final delay = switch ((vehicle?.delaySeconds, vehicle?.expectedAt, next?.time, next?.planned)) {
      (final seconds?, final at?, _, _) => movedMinutes(at, at.subtract(Duration(seconds: seconds))),
      (_, _, final time?, final planned?) => movedMinutes(time, planned),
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
            else if (ride.stops.isEmpty)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Text(context.l10n.nextStopsUnavailable, style: theme.textTheme.bodyMedium),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  children: [
                    VehicleRide(
                      ride: ride,
                      color: color,
                      mode: mode,
                      now: now,
                      origin: widget.query.stop,
                      marker: vehicleOnRail(widget.line, atStop: ride.standing),
                      markerLabel: vehicle == null ? null : rideMarkerLabel(vehicle, now, mode),
                      openAtPosition: true,
                      onStopTap: openStop,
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
