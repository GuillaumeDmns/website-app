import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/favorites/place_shortcuts.dart';
import '../features/go/go_spoken_alerts.dart';
import '../core/config.dart';
import '../core/location/location_providers.dart';
import '../core/map/map_overlay.dart';
import '../core/telemetry/telemetry.dart';
import '../features/home_widget/home_widget_sync.dart';
import '../features/remote_config/remote_config.dart';
import '../features/remote_config/remote_config_widgets.dart';
import '../l10n/l10n.dart';
import 'page_names.dart';
import 'router.dart';
import 'theme.dart';

class MobilityApp extends ConsumerStatefulWidget {
  const MobilityApp({super.key});

  @override
  ConsumerState<MobilityApp> createState() => _MobilityAppState();
}

class _MobilityAppState extends ConsumerState<MobilityApp> with WidgetsBindingObserver {
  /// The position had been given up (location off, permission refused, no fix) when the app last left the screen
  bool _leftWithoutPosition = false;

  // Back from the system settings (location turned on, permission granted): look for the position again, where a page
  // uses it (not the widget's setup, which never asks for it). Only when the app was left after the position was given
  // up: a window the system shows while the position is looked for (the permission, Google's location accuracy) takes
  // the app off screen too, and closing it must not ask again, or a refusal brings the window back without end
  late final _lifecycle = AppLifecycleListener(
    onInactive: () {
      final position = ref.read(userLocationProvider.exists) ? ref.read(userLocationProvider) : null;
      _leftWithoutPosition = position != null && !position.isLoading && position.hasValue && position.value == null;
    },
    onResume: () {
      if (_leftWithoutPosition) {
        _leftWithoutPosition = false;
        ref.invalidate(userLocationProvider);
      }
    },
  );

  /// A home screen widget tapped while the app runs: its stop, or its setup
  StreamSubscription<String>? _widgetClicks;

  /// The app's messages at the bottom: they belong to the page they were shown on, in the language they were written in
  final _messenger = GlobalKey<ScaffoldMessengerState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _widgetClicks = ref.read(widgetClicksProvider).listen((location) => ref.read(routerProvider).push(location));
  }

  /// The system's language changed, or the app's own on its page of the system settings (Android 13+)
  @override
  void didChangeLocales(List<Locale>? locales) => ref.read(localeProvider.notifier).systemChanged();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _widgetClicks?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _lifecycle;
    ref.watch(placeShortcutsSyncProvider);
    ref.watch(telemetryProvider);
    ref.watch(widgetsOnLeavingProvider);
    final locale = ref.watch(localeProvider);
    // A message ("Favori supprimé · Annuler") is about the page it was shown on: gone with it (it followed the user
    // across pages, covering GO's button), and with the language (the messenger is above the tree rebuilt for it)
    ref.listen(routerLocationProvider, (_, _) => _messenger.currentState?.clearSnackBars());
    ref.listen(localeProvider, (_, _) => _messenger.currentState?.clearSnackBars());
    return MaterialApp.router(
      scaffoldMessengerKey: _messenger,
      onGenerateTitle: (context) => context.l10n.appTitle,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: ThemeMode.system,
      routerConfig: ref.watch(routerProvider),
      locale: locale,
      supportedLocales: supportedLocales,
      localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
      // Rebuilt from scratch when the language changes: texts formatted outside widgets (currentL10n) follow
      builder: (context, child) {
        final app = GoSpokenAlerts(child: KeyedSubtree(
          key: ValueKey(locale),
          // flutter_map (the tests' map) and maplibre still build their widgets (the attribution, …) from Flutter's own
          // Material library, which only reads its own ThemeData and MaterialLocalizations: the bridge gives them
          // the app's. To drop once they have moved to material_ui.
          // ignore: deprecated_member_use
          child: MaterialUiCompatibilityBridge(
            // A version the backend no longer supports: nothing else to show
            child: ref.watch(updateRequiredProvider) ? const UpdateRequiredScreen() : PageNamedWindow(child: child!),
          ),
        ));
        // Never mistaken for the production app
        if (AppConfig.isDev) {
          return Banner(message: 'DEV', location: BannerLocation.topEnd, color: Colors.orange.shade800, child: app);
        }
        // Nor the beta app, which uses the production backend too
        if (AppConfig.isBeta) {
          return Banner(message: 'BETA', location: BannerLocation.topEnd, color: AppTheme.brand, child: app);
        }
        return app;
      },
    );
  }
}
