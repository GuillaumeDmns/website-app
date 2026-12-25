import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'go_controller.dart';

/// Has a screen reader say GO's alerts as they come ("Descendez à Nation"), whatever page or sheet is open: on screen
/// they only change a card's header, and are felt. Those the user doesn't want to feel ([goAlertFelt]: muted, the ride's
/// getting-off alerts off) aren't said either; off screen the system's notification does it.
///
/// A live region, read when its text changes: Android no longer wants an app to announce a text by itself. Nothing is
/// drawn, and nothing is there but for the seconds after an alert.
class GoSpokenAlerts extends ConsumerWidget {
  const GoSpokenAlerts({super.key, required this.child});

  final Widget child;

  static const _duration = Duration(seconds: 20);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The GO state changes every 5 s at least: the alert goes with it
    final spoken = ref.watch(goControllerProvider.select((state) {
      final (alert, at) = (state?.alert, state?.alertAt);
      if (state == null || alert == null || at == null || !goAlertFelt(state, alert)) {
        return null;
      }
      return ref.read(goClockProvider)().difference(at) < _duration ? [alert.title, ?alert.body].join('. ') : null;
    }));
    return Stack(
      fit: StackFit.passthrough,
      children: [
        // Apart: rebuilt from scratch when the language changes, it must be gone before the new one comes, which
        // several children side by side don't do
        KeyedSubtree(child: child),
        if (spoken != null)
          Positioned(top: 0, left: 0, width: 1, height: 1, child: Semantics(container: true, liveRegion: true, label: spoken, child: const SizedBox.expand())),
      ],
    );
  }
}
