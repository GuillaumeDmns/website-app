import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/mode_kind.dart';
import '../../../l10n/l10n.dart';
import '../journey_preferences.dart';
import '../journey_request.dart';

/// Modes, accessibility, Vélib and walking speed, optionally kept for the next searches. Returns the updated request, null when dismissed.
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
  /// The kinds as on the map and in "Éviter" ([ModeKind])
  static const _kinds = JourneyRequest.choosableKinds;

  late Set<ModeKind> _selected = {for (final kind in _kinds) if (widget.request.allows(kind)) kind};
  late bool _wheelchair = widget.request.wheelchair;
  late WalkingSpeed _walkingSpeed = widget.request.walkingSpeed;
  late bool _bikeShare = widget.request.bikeShare;
  bool _remember = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      // Scrolls on small screens so that "Appliquer" stays reachable
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.l10n.options, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 16),
            Text(context.l10n.transportModes, style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final kind in _kinds)
                  FilterChip(
                    label: Text(kind.label),
                    selected: _selected.contains(kind),
                    onSelected: (selected) => setState(() {
                      final next = {..._selected};
                      selected ? next.add(kind) : next.remove(kind);
                      // At least one mode
                      if (next.isNotEmpty) {
                        _selected = next;
                      }
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.accessible),
              title: Text(context.l10n.wheelchairOption),
              subtitle: Text(context.l10n.wheelchairOptionHint),
              value: _wheelchair,
              onChanged: (value) => setState(() => _wheelchair = value),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.pedal_bike),
              title: Text(context.l10n.bikeShareOption),
              subtitle: Text(context.l10n.bikeShareOptionHint),
              value: _bikeShare,
              onChanged: (value) => setState(() => _bikeShare = value),
            ),
            const SizedBox(height: 8),
            Text(context.l10n.walkingSpeed, style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            SegmentedButton<WalkingSpeed>(
              showSelectedIcon: false,
              segments: [for (final speed in WalkingSpeed.values) ButtonSegment(value: speed, label: Text(speed.label))],
              selected: {_walkingSpeed},
              onSelectionChanged: (selection) => setState(() => _walkingSpeed = selection.first),
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(context.l10n.rememberOptions),
              subtitle: Text(context.l10n.rememberOptionsHint),
              value: _remember,
              onChanged: (value) => setState(() => _remember = value ?? false),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                // Every kind selected = no filter
                final request = widget.request
                    .withKinds(_selected)
                    .copyWith(wheelchair: _wheelchair, walkingSpeed: _walkingSpeed, bikeShare: _bikeShare);
                if (_remember) {
                  ref.read(journeyPreferencesProvider.notifier).save(request);
                }
                Navigator.pop(context, request);
              },
              child: Text(context.l10n.apply),
            ),
          ],
        ),
      ),
    );
  }
}
