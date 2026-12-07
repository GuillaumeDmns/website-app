import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';

import '../../app/routes.dart';
import '../../core/api/models.dart';
import '../../l10n/l10n.dart';
import 'line_vehicles.dart';
import '../../app/theme.dart';

/// Opens the vehicle of [departure] from [stopId]'s board, a page of the panel ([VehicleScreen]): found by the
/// backend by its train number at this stop, else by its planned time there
Future<void> openDepartureVehicle(
  BuildContext context, {
  required LineSummary line,
  required String stopId,
  required Departure departure,
  String? destination,
}) =>
    context.push(
      Routes.vehicle(
        line.id,
        at: stopId,
        trainNumber: departure.trainNumber,
        aimed: departure.aimedTime ?? departure.time,
        towards: destination,
      ),
      extra: line,
    );

/// A vehicle of the line page, opened as its page: true, the line page left for another one (until the line page opens
/// [VehicleScreen] itself)
Future<bool?> showVehicleSheet(BuildContext context, {required LineSummary line, required Vehicle vehicle, VoidCallback? onFollow}) async {
  await context.push(Routes.vehicle(line.id, vehicle: vehicle.id), extra: line);
  return true;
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

