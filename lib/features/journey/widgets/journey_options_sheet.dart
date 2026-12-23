import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme.dart';
import '../../../core/widgets/ui.dart';
import '../../../l10n/l10n.dart';
import '../journey_preferences.dart';
import '../journey_request.dart';

/// The walking speed, the one option that isn't on the row under the search (the time, step-free journeys, Vélib and
/// the modes to avoid are, each in one place: never twice in two forms). Kept for the next searches, as it is the
/// traveller's own pace. Returns the updated request, null when dismissed.
Future<JourneyRequest?> showJourneyOptions(BuildContext context, JourneyRequest request) {
  return showModalBottomSheet<JourneyRequest>(
    context: context,
    // Above the whole app, not inside the panel or the bottom sheet
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => _JourneyOptionsSheet(request: request),
  );
}

class _JourneyOptionsSheet extends ConsumerStatefulWidget {
  const _JourneyOptionsSheet({required this.request});

  final JourneyRequest request;

  @override
  ConsumerState<_JourneyOptionsSheet> createState() => _JourneyOptionsSheetState();
}

class _JourneyOptionsSheetState extends ConsumerState<_JourneyOptionsSheet> {
  late WalkingSpeed _walkingSpeed = widget.request.walkingSpeed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      // Scrolls on small screens so that "Appliquer" stays reachable
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(context.l10n.walkingSpeed, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(context.l10n.walkingSpeedKept, style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted)),
            const SizedBox(height: 16),
            SegmentedButton<WalkingSpeed>(
              showSelectedIcon: false,
              segments: [for (final speed in WalkingSpeed.values) ButtonSegment(value: speed, label: SegmentLabel(speed.label))],
              selected: {_walkingSpeed},
              onSelectionChanged: (selection) => setState(() => _walkingSpeed = selection.first),
            ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: () {
                ref.read(journeyPreferencesProvider.notifier).saveWalkingSpeed(_walkingSpeed);
                Navigator.pop(context, widget.request.copyWith(walkingSpeed: _walkingSpeed));
              },
              child: Text(context.l10n.apply),
            ),
          ],
        ),
      ),
    );
  }
}
