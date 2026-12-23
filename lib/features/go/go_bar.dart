import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../core/map/map_overlay.dart';
import '../../core/widgets/line_badge.dart';
import '../../l10n/l10n.dart';
import 'go_controller.dart';
import 'go_instruction.dart';
import 'go_state.dart';
import 'go_tracker.dart';
import 'widgets/go_top_bar.dart';

/// Floating bar over the map while a journey is followed: on the other pages, the current instruction (tap to open GO),
/// the latest alert in it for a few seconds; on the GO page, Citymapper's controls ([GoTopBar]): what to do now and the
/// alerts are in GO's cards there. On a wide screen GO's controls are in the side panel ([GoPanelHeader]), nothing here.
class GoBar extends ConsumerWidget {
  const GoBar({super.key});

  static const _alertDuration = Duration(seconds: 20);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(goControllerProvider);
    final onGoPage = ref.watch(routerLocationProvider).startsWith(Routes.go);
    if (state == null) {
      return const SizedBox.shrink();
    }
    if (onGoPage) {
      return isWideLayout(context) ? const SizedBox.shrink() : GoTopBar(state: state);
    }
    // The GO state changes every 5 s at least: fresher than nowProvider
    final now = DateTime.now();
    final alert = state.alert != null && state.alertAt != null && now.difference(state.alertAt!) < _alertDuration
        ? state.alert
        : null;
    return _Compact(state: state, alert: alert, now: now);
  }
}

class _Compact extends StatelessWidget {
  const _Compact({required this.state, required this.alert, required this.now});

  final GoState state;
  final GoAlert? alert;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final instruction = goInstruction(state, now);
    final alert = this.alert;
    final urgent = alert?.urgent ?? instruction.urgent;
    final background = alert != null ? (urgent ? scheme.error : scheme.inverseSurface) : scheme.primaryContainer;
    final foreground = alert != null ? (urgent ? scheme.onError : scheme.onInverseSurface) : scheme.onPrimaryContainer;

    return Material(
      color: background,
      elevation: 6,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => context.push(Routes.go),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
          child: Row(
            children: [
              if (alert != null)
                Icon(urgent ? Icons.notifications_active : Icons.notifications, color: foreground)
              else if (instruction.line != null)
                LineBadge(instruction.line!, size: 28)
              else
                Icon(instruction.icon, color: foreground),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(alert?.title ?? instruction.title,
                        // An alert is what to do now: said whole
                        maxLines: alert == null ? 1 : 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(color: foreground, fontWeight: FontWeight.w600)),
                    if ((alert?.body ?? instruction.subtitle) case final text?)
                      Text(text, maxLines: alert == null ? 1 : 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(color: foreground)),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(color: foreground, borderRadius: BorderRadius.circular(10)),
                child: Text(context.l10n.go, style: TextStyle(color: background, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
