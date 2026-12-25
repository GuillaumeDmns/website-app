import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/api/models.dart';
import '../../../core/utils/colors.dart';
import '../../../core/widgets/line_badge.dart';
import '../../../l10n/l10n.dart';
import '../../vehicle/vehicle_ride.dart';
import '../line_vehicles.dart';

/// A vehicle followed on the map, the whole page while it is (design "Suivi d'un véhicule"): the map above shows it,
/// the sheet lowered to this card: where it goes and its delay, its next stop large with when it gets there, its ride
/// folded to three stops around it on the rail of its page ([VehicleRide]: the stop it left, the next one, the one
/// after), how fresh its position is; all its stops, and stopping.
class VehicleFollowCard extends StatelessWidget {
  const VehicleFollowCard({
    super.key,
    required this.line,
    required this.vehicle,
    required this.atStop,
    required this.now,
    this.fetchedAt,
    required this.ride,
    this.origin,
    required this.onStops,
    required this.onStop,
  });

  final LineSummary line;

  /// As it is now, moved along since the last fetch
  final Vehicle vehicle;

  /// Standing at its next stop
  final bool atStop;
  final DateTime now;

  /// When its position was fetched
  final DateTime? fetchedAt;

  /// Its ride, the vehicle on it
  final RideData ride;

  /// The stop the user comes from, in bold
  final String? origin;

  /// Shows every stop of its ride
  final VoidCallback onStops;
  final VoidCallback onStop;

  /// How many stops of its ride the card shows
  static const window = 3;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final color = parseHexColor(line.color, theme.colorScheme.primary);
    final delay = vehicleDelay(vehicle);
    final next = vehicle.calls.firstOrNull;
    final seconds = fetchedAt == null ? null : math.max(0, now.difference(fetchedAt!).inSeconds);
    final age = seconds == null
        ? null
        : seconds < 60
            ? l10n.liveFetchedSecondsAgo(seconds)
            : l10n.liveFetchedMinutesAgo(seconds ~/ 60);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            LineBadge(line, size: 28),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                vehicleTitle(vehicle.name, vehicle.destination, line: line),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            if (delay != null) ...[
              const SizedBox(width: 8),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: context.colors.delayed.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  child: Text(
                    delay,
                    style: theme.textTheme.labelMedium?.copyWith(color: context.colors.delayed, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        Text(l10n.vehicleNextStop, style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted)),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text(
                vehicle.toStopName ?? next?.stopName ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.headlineSmall,
              ),
            ),
            const SizedBox(width: 12),
            Text(
              vehicleWhen(vehicle, now, line.mode, atStop: atStop),
              style: theme.textTheme.headlineSmall?.copyWith(color: context.colors.live),
            ),
          ],
        ),
        if (ride.stops.isNotEmpty) ...[
          const SizedBox(height: 8),
          // Flush with the card's edge: the rail's time column has its own margin
          Transform.translate(
            offset: const Offset(-20, 0),
            child: VehicleRide(
              ride: ride,
              color: color,
              mode: line.mode,
              now: now,
              origin: origin,
              marker: vehicleOnRail(line, atStop: ride.standing),
              markerLabel: rideMarkerLabel(vehicle, now, line.mode),
              window: window,
            ),
          ),
        ],
        const SizedBox(height: 12),
        Text(
          [
            vehicle.stale ? l10n.vehicleStale : l10n.vehicleFollowPosition,
            ?age,
          ].join(' · '),
          style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: FilledButton.tonal(
                onPressed: onStops,
                child: Text(l10n.vehicleAllStops, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
            const SizedBox(width: 10),
            OutlinedButton(onPressed: onStop, child: Text(l10n.vehicleFollowStop)),
          ],
        ),
      ],
    );
  }
}
