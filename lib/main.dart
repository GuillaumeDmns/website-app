import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:google_fonts/google_fonts.dart';

import 'app/app.dart';
import 'app/router.dart';
import 'core/config.dart';
import 'core/platform/desktop_entry.dart';
import 'core/platform/platforms.dart';
import 'core/telemetry/device.dart';
import 'core/telemetry/statistics.dart';
import 'core/telemetry/telemetry.dart';
import 'features/home_widget/home_widget_sync.dart';
import 'features/onboarding/onboarding.dart';
import 'l10n/l10n.dart';

Future<void> main() async {
  final startup = Stopwatch()..start();
  WidgetsFlutterBinding.ensureInitialized();
  reportUncaughtErrors();
  // The Linux app's icon in GNOME's dock, and the app in the applications list. Production only: the development
  // builds have the same app id, and the entry would open them
  if (isLinux && !AppConfig.isDev) {
    unawaited(registerDesktopEntry());
  }
  // Clean URLs on the web (/stops/IDFM:71264 instead of /#/stops/…)
  usePathUrlStrategy();
  // On the web, the browser's own menu opened over the app's at a right click (a departure, a saved place, the map);
  // the text fields then show Flutter's (copy, paste)
  if (kIsWeb) {
    unawaited(BrowserContextMenu.disableContextMenu());
  }

  // Inter comes from the app's assets (assets/google_fonts), never from Google's servers. Loading it is still
  // asynchronous: some widgets (chips) keep the size measured with the fallback font, so wait for it before the first
  // frame
  GoogleFonts.config.allowRuntimeFetching = false;
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(['Inter'], await rootBundle.loadString('assets/google_fonts/OFL.txt'));
  });
  GoogleFonts.inter();
  final (_, onboardingDone, language, _, widgetLocation, os, sendStatistics) = await (
    GoogleFonts.pendingFonts().timeout(const Duration(seconds: 3), onTimeout: () => const []),
    loadOnboardingDone(),
    loadLocale(),
    initHomeWidget(),
    initialWidgetLocation(),
    loadOsTag().timeout(const Duration(seconds: 2), onTimeout: () => null),
    loadSendStatistics(),
  ).wait;
  AppConfig.sendStatistics = sendStatistics;
  // Sent with every request, for the administration's counts (no identifier: see Telemetry)
  AppConfig.os = os;
  final view = PlatformDispatcher.instance.implicitView;
  if (view != null) {
    AppConfig.device = deviceKind(
      platform: defaultTargetPlatform,
      web: kIsWeb,
      shortestSide: view.physicalSize.shortestSide / view.devicePixelRatio,
    );
  }

  runApp(ProviderScope(
    overrides: [
      onboardingDoneProvider.overrideWith(() => OnboardingController(onboardingDone)),
      sendStatisticsProvider.overrideWith(() => SendStatisticsController(sendStatistics)),
      localeProvider.overrideWith(() => LocaleController(language.chosen, language.keptBySystem)),
      // Opened by a home screen widget: its stop, or the choice of its stop
      if (widgetLocation != null) initialLocationProvider.overrideWithValue(widgetLocation),
    ],
    child: const MobilityApp(),
  ));
  // Until the first frame is drawn
  WidgetsBinding.instance.addPostFrameCallback((_) => Telemetry.current?.timing('startup', startup.elapsed));
}

/// Errors nobody caught, counted for the administration (their type and place in the app's code, not their message),
/// then handled as before: shown in the console in debug builds
void reportUncaughtErrors() {
  final flutterHandler = FlutterError.onError;
  FlutterError.onError = (details) {
    Telemetry.current?.error(details.exception, details.stack);
    flutterHandler?.call(details);
  };
  final platformHandler = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (error, stack) {
    Telemetry.current?.error(error, stack);
    return platformHandler?.call(error, stack) ?? false;
  };
}
