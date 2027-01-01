import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/map/map_overlay.dart';
import '../features/go/go_controller.dart';
import '../features/journey/journey_request.dart';
import '../features/lines/line_screen.dart';
import '../features/stops/stop_screen.dart';
import '../l10n/l10n.dart';

/// Whether the page on screen names the window: the browser's tab, its history and its bookmarks. On the web only: on
/// the phones it would name the app in the list of the recent ones.
final pagesNameWindowProvider = Provider<bool>((ref) => kIsWeb);

/// The name of the page at [location] (`Châtelet`, `RER A`, `Info trafic`); null for the home page, and until a stop's
/// or a line's is known. Read from what the page loads for itself: no request of its own.
String? watchPageName(WidgetRef ref, String location, AppLocalizations l10n) {
  final uri = Uri.parse(location);
  return switch (uri.pathSegments) {
    ['stops', final id, 'timetable'] => switch (ref.watch(stopAreaProvider(id).select((stop) => stop.value?.name))) {
        final name? => '${l10n.scheduledTimetable} · $name',
        null => l10n.scheduledTimetable,
      },
    ['stops', final id, ...] => ref.watch(stopAreaProvider(id).select((stop) => stop.value?.name)),
    ['lines' || 'vehicles', final id] => ref.watch(lineDetailProvider(id).select((detail) => detail.value?.line.label)),
    ['bikes', _] || ['place'] || ['around'] => uri.queryParameters['name'],
    ['journey', ...] => switch (JourneyRequest.fromQuery(uri.queryParameters).to) {
        final to? => l10n.towards(to.name),
        null => null,
      },
    // Followed to where it goes
    ['go'] => switch (ref.watch(goControllerProvider.select((go) => go?.request.to))) {
        final to? => '${l10n.go} · ${l10n.towards(to.name)}',
        null => l10n.go,
      },
    ['search'] => l10n.searchTitle,
    ['traffic'] => l10n.trafficTitle,
    ['on-board'] => l10n.onBoardTitle,
    ['favorites'] => l10n.favoritesTitle,
    ['home-blocks'] => l10n.homeEdit,
    ['settings'] => l10n.settingsTitle,
    ['about'] => l10n.aboutTitle,
    ['privacy'] => l10n.privacy,
    ['account'] => l10n.accountTitle,
    ['login'] => l10n.signInAction,
    _ => null,
  };
}

/// Names the window after the page on screen, `Châtelet · Nav'` ([pagesNameWindowProvider])
class PageNamedWindow extends ConsumerWidget {
  const PageNamedWindow({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(pagesNameWindowProvider)) {
      return child;
    }
    final l10n = context.l10n;
    final name = watchPageName(ref, ref.watch(routerLocationProvider), l10n);
    return Title(
      title: name == null || name.isEmpty ? l10n.appTitle : '$name · ${l10n.appTitle}',
      color: Theme.of(context).colorScheme.primary,
      child: child,
    );
  }
}
