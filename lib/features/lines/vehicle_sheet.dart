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
import 'line_vehicles.dart';
import '../../app/theme.dart';

/// Mission of a vehicle: its next stops with their times, kept up to date while open
/// [onFollow]: "Suivre", the map keeping the vehicle in view
Future<void> showVehicleSheet(BuildContext context, {required LineSummary line, required Vehicle vehicle, VoidCallback? onFollow}) {
  final router = GoRouter.of(context);
  return showModalBottomSheet<void>(
    context: context,
    // Above the whole app, not inside the panel or the bottom sheet
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (context) => _VehicleSheet(line: line, vehicle: vehicle, router: router, onFollow: onFollow),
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
  const _VehicleSheet({required this.line, required this.vehicle, required this.router, this.onFollow});

  final LineSummary line;
  final Vehicle vehicle;
  final GoRouter router;
  final VoidCallback? onFollow;

  @override
  ConsumerState<_VehicleSheet> createState() => _VehicleSheetState();
}

class _VehicleSheetState extends ConsumerState<_VehicleSheet> {
  late Vehicle _vehicle = widget.vehicle;

  @override
  Widget build(BuildContext context) {
    ref.listen(lineVehiclesProvider(widget.line.id), (_, next) {
      final found = next.value == null ? null : sameVehicle(_vehicle, next.value!.vehicles);
      if (found != null) {
        setState(() => _vehicle = found);
      }
    });
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final theme = Theme.of(context);
    final color = parseHexColor(widget.line.color, theme.colorScheme.primary);
    // The stops it hasn't left yet
    final calls = [
      for (final (index, call) in _vehicle.calls.indexed)
        if (leavesAt(_vehicle, index, widget.line.mode).isAfter(now)) call,
    ];
    // A stop's time moved by the real time: room for the planned one, struck through, on every row
    final retimed = calls.any((call) => RetimedClock.moved(call.expectedAt, _CallRow.plannedOf(call)) != 0);
    final subtitle = [
      widget.line.label,
      if (_vehicle.name != null) _vehicle.name!,
    ].join(' · ');
    // On a line of its own, the subtitle having no room left on a phone: a short train, when it left its last stop as
    // measured
    final details = [
      if (_vehicle.trainLength == TrainLength.short) context.l10n.shortTrain,
      if (_vehicle.leftAt case final leftAt?) context.l10n.vehicleLeftAt(formatClock(leftAt)),
    ].join(' · ');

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
                          context.l10n.towards(_vehicle.destination ?? '?'),
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        Row(
                          children: [
                            Flexible(
                              child: Text(subtitle, style: theme.textTheme.bodySmall, overflow: TextOverflow.ellipsis),
                            ),
                            if (_DelayLabel.shown(_vehicle.delaySeconds)) ...[
                              const SizedBox(width: 8),
                              Flexible(child: _DelayLabel(_vehicle.delaySeconds!)),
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
                  IconButton(
                    tooltip: context.l10n.close,
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            if (_vehicle.stale)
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
            if (calls.isEmpty)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Text(context.l10n.nextStopsUnavailable, style: theme.textTheme.bodyMedium),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: calls.length,
                  itemBuilder: (context, i) => _CallRow(
                    call: calls[i],
                    retimed: retimed,
                    now: now,
                    mode: widget.line.mode,
                    color: color,
                    isFirst: i == 0,
                    isLast: i == calls.length - 1,
                    onTap: () {
                      Navigator.pop(context);
                      widget.router.push(Routes.stop(calls[i].stopId));
                    },
                  ),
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
        // Taller with a larger text size
        height: MediaQuery.textScalerOf(context).scale(_height),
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
                      child: RetimedClock(
                        time: call.expectedAt,
                        planned: plannedOf(call),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (until != null)
                      // "à l'arrêt", "at the platform": smaller rather than over the line
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(until, maxLines: 1, style: theme.textTheme.bodySmall?.copyWith(color: context.colors.live)),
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
                      Expanded(child: Container(width: 4, color: isFirst ? Colors.transparent : color)),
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
  const _DelayLabel(this.seconds);

  final int seconds;

  static bool shown(int? seconds) =>
      seconds != null && (showsLate(Duration(seconds: seconds)) || showsEarly(Duration(seconds: seconds)));

  @override
  Widget build(BuildContext context) {
    final minutes = (seconds / 60).round();
    return Text(
      minutes > 0 ? context.l10n.goMinutesLate(minutes) : context.l10n.goMinutesEarly(-minutes),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: RetimedClock.colorOf(context, minutes), fontWeight: FontWeight.w600, fontSize: 12),
    );
  }
}
