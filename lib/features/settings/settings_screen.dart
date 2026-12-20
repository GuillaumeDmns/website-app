import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../app/theme.dart';
import '../../core/config.dart';
import '../../core/platform/notification_access.dart';
import '../../core/telemetry/statistics.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../go/go_trace_export.dart';
import '../on_board/on_board_trace.dart';
import '../journey/journey_preferences.dart';
import '../journey/journey_request.dart';

/// Whether the app may post notifications (Android), asked again each time the app comes back on screen (from the
/// system's settings); null elsewhere
final notificationsEnabledProvider = FutureProvider.autoDispose<bool?>((ref) {
  final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(lifecycle.dispose);
  return ref.watch(notificationAccessProvider).enabled();
});

/// The app's settings in one page (`/settings`, from the account sheet; audit R1): the language as a list, what every
/// journey search applies (walking speed, step-free journeys: also chosen under the search, kept the same), the
/// notifications (Android) and the anonymous statistics (also under what they are, on the privacy page); in the
/// development and beta builds, GO's traces to export (no session started to get at a past one).
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final muted = context.colors.muted;
    final locale = ref.watch(localeProvider);
    final preferences = ref.watch(journeyPreferencesProvider);
    final notifications = ref.watch(notificationsEnabledProvider).value;
    Widget heading(String text) => SectionTitle(text, padding: const EdgeInsets.fromLTRB(16, 20, 16, 4));

    return ListView(
      controller: PanelScrollScope.of(context),
      padding: const EdgeInsets.fromLTRB(4, 8, 8, 24),
      children: [
        Row(
          children: [
            IconButton(
              tooltip: l10n.back,
              icon: const Icon(Icons.arrow_back),
              onPressed: () => context.canPop() ? context.pop() : context.go(Routes.home),
            ),
            Expanded(
              child: Text(l10n.settingsTitle, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
            ),
          ],
        ),
        heading(l10n.language),
        RadioGroup<String>(
          groupValue: locale.languageCode,
          onChanged: (code) {
            if (code != null && code != locale.languageCode) {
              ref.read(localeProvider.notifier).select(Locale(code));
            }
          },
          child: Column(
            children: [
              for (final supported in supportedLocales)
                RadioListTile<String>(
                  value: supported.languageCode,
                  // Each in its own language, as the system's lists
                  title: Text(switch (supported.languageCode) {
                    'fr' => 'Français',
                    'en' => 'English',
                    _ => supported.languageCode,
                  }),
                ),
            ],
          ),
        ),
        heading(l10n.settingsJourneys),
        ListTile(
          leading: const Icon(Icons.directions_walk),
          title: Text(l10n.walkingSpeed),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SegmentedButton<WalkingSpeed>(
              segments: [for (final speed in WalkingSpeed.values) ButtonSegment(value: speed, label: Text(speed.label))],
              selected: {preferences.walkingSpeed},
              showSelectedIcon: false,
              onSelectionChanged: (speeds) => ref.read(journeyPreferencesProvider.notifier).saveWalkingSpeed(speeds.single),
            ),
          ),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.accessible),
          title: Text(l10n.wheelchairJourneys),
          subtitle: Text(l10n.settingsWheelchairHint),
          value: preferences.wheelchair,
          onChanged: (on) => ref.read(journeyPreferencesProvider.notifier).saveWheelchair(on),
        ),
        if (notifications != null) ...[
          heading(l10n.settingsNotifications),
          ListTile(
            leading: Icon(notifications ? Icons.notifications_active_outlined : Icons.notifications_off_outlined),
            title: Text(notifications ? l10n.settingsNotificationsOn : l10n.settingsNotificationsOff),
            subtitle: Text(l10n.settingsNotificationsHint),
            trailing: const Icon(Icons.open_in_new, size: 18),
            onTap: () async {
              final access = ref.read(notificationAccessProvider);
              if (notifications) {
                await access.openSettings();
              } else {
                await access.turnOn();
              }
              ref.invalidate(notificationsEnabledProvider);
            },
          ),
        ],
        heading(l10n.settingsStatistics),
        SwitchListTile(
          secondary: const Icon(Icons.insights_outlined),
          title: Text(l10n.settingsStatisticsSwitch),
          subtitle: Text(l10n.settingsStatisticsHint),
          value: ref.watch(sendStatisticsProvider),
          onChanged: (on) => ref.read(sendStatisticsProvider.notifier).set(on),
        ),
        ListTile(
          leading: const SizedBox(width: 24),
          title: Text(l10n.settingsStatisticsWhat, style: TextStyle(color: theme.colorScheme.primary, fontWeight: FontWeight.w600)),
          trailing: Icon(Icons.chevron_right, color: muted),
          onTap: () => context.push(Routes.privacy),
        ),
        if (AppConfig.isDev || AppConfig.isBeta) ...[
          heading(l10n.settingsDevelopment),
          ListTile(
            leading: const Icon(Icons.route_outlined),
            title: Text(l10n.goTracesTitle),
            trailing: Icon(Icons.chevron_right, color: muted),
            onTap: () => showGoTraceExport(context, ref),
          ),
          ListTile(
            leading: const Icon(Icons.train_outlined),
            title: Text(l10n.onBoardTracesTitle),
            trailing: Icon(Icons.chevron_right, color: muted),
            onTap: () => exportOnBoardTraces(context, ref),
          ),
        ],
      ],
    );
  }
}
