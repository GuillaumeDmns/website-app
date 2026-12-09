import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../api/models.dart';
import '../location/location_providers.dart';
import '../utils/time_format.dart';
import 'offline_cache.dart';

/// Height the shell keeps for [OfflineBanner] at the top of the bottom sheet, under its handle
const offlineBannerHeight = 40.0;

/// When the data of [at] came, as the offline notices say it: `22:08` today, `lun. 22:08` another day
String offlineWhen(DateTime at, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final local = at.toLocal();
  return DateTime(local.year, local.month, local.day) == today ? formatClock(local) : '${formatDay(local, today)} ${formatClock(local)}';
}

/// "Hors ligne · données de 22:08" while the server can't be reached: at the top of the page's panel (the bottom
/// sheet, under its handle, at every height; the side panel), with the data it speaks of, never over the map alone
class OfflineBanner extends ConsumerWidget {
  const OfflineBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final since = ref.watch(offlineProvider);
    if (since == null) {
      return const SizedBox.shrink();
    }
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final scheme = Theme.of(context).colorScheme;

    return Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Material(
          color: scheme.inverseSurface,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.cloud_off, size: 16, color: scheme.onInverseSurface),
                const SizedBox(width: 6),
                Text(
                  context.l10n.offlineSince(offlineWhen(since, now)),
                  style: TextStyle(color: scheme.onInverseSurface, fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Departures shown while offline: nothing says the ones whose time passed left or not, nor that a vehicle is still
/// at the stop; their minutes count from the time the data gave (the real-time signal is left out by `DepartureTime`)
StopDepartures offlineDepartures(StopDepartures departures, DateTime now) => departures.copyWith(
      lines: [
        for (final line in departures.lines)
          line.copyWith(
            departures: [
              for (final departure in line.departures)
                if (!departure.time.isBefore(now)) departure.atStop == null ? departure : departure.copyWith(atStop: null),
            ],
          ),
      ],
    );

/// [departures] as they can be shown now: [offlineDepartures] while the server can't be reached
StopDepartures shownDepartures(WidgetRef ref, StopDepartures departures, DateTime now) =>
    ref.watch(offlineProvider.select((since) => since != null)) ? offlineDepartures(departures, now) : departures;
