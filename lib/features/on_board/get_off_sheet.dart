import 'package:material_ui/material_ui.dart';

import '../../app/theme.dart';
import '../../core/utils/time_format.dart';
import '../../l10n/l10n.dart';
import '../vehicle/vehicle_ride.dart';
import 'get_off.dart';

/// "Me prévenir de descendre": the stop where the user gets off, among the vehicle's next ones ([getOffStops]), with
/// when it gets there; the index of the one chosen in [ride]'s stops, null when none was
Future<int?> chooseGetOff(BuildContext context, {required RideData ride}) => showModalBottomSheet<int>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (context) {
        final theme = Theme.of(context);
        final l10n = context.l10n;
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.6,
          maxChildSize: 0.9,
          builder: (context, scroll) => SafeArea(
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.only(bottom: 8),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                  child: Text(l10n.onBoardGetOffTitle, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text(l10n.onBoardGetOffHint, style: theme.textTheme.bodyMedium?.copyWith(color: context.colors.muted)),
                ),
                for (final index in getOffStops(ride))
                  ListTile(
                    title: Text(ride.stops[index].name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: ride.stops[index].time == null
                        ? null
                        : Text(
                            formatClock(ride.stops[index].time!),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontFeatures: const [FontFeature.tabularFigures()],
                              color: ride.stops[index].estimated ? context.colors.muted : null,
                            ),
                          ),
                    onTap: () => Navigator.pop(context, index),
                  ),
              ],
            ),
          ),
        );
      },
    );
