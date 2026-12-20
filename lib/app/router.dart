import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../core/map/map_overlay.dart';
import '../core/utils/geo.dart';
import '../core/api/models.dart';
import '../features/favorites/favorites_screen.dart';
import '../features/home/home_edit_screen.dart';
import '../features/bikes/bike_station_screen.dart';
import '../features/map_place/map_place_sheet.dart';
import '../features/about/about_screen.dart';
import '../features/about/privacy_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/auth/account_screen.dart';
import '../features/auth/auth_controller.dart';
import '../features/auth/login_screen.dart';
import '../features/go/go_screen.dart';
import '../features/home/around_screen.dart';
import '../features/home/home_screen.dart';
import '../features/home_widget/widget_setup_screen.dart';
import '../features/journey/journey_detail_screen.dart';
import '../features/journey/journey_preferences.dart';
import '../features/journey/journey_request.dart';
import '../features/journey/journey_screen.dart';
import '../features/lines/line_screen.dart';
import '../features/vehicle/vehicle_screen.dart';
import '../features/on_board/on_board_screen.dart';
import '../features/onboarding/onboarding.dart';
import '../features/onboarding/welcome_screen.dart';
import '../features/search/search_screen.dart';
import '../features/stops/stop_screen.dart';
import '../features/stops/timetable_screen.dart';
import '../features/traffic/traffic_screen.dart';
import '../l10n/l10n.dart';
import 'routes.dart';
import '../features/home_widget/android_widgets.dart';
import 'shell.dart';

/// Where the app opens: the home page, or what a home screen widget asked for (`main.dart`)
final initialLocationProvider = Provider<String>((ref) => Routes.home);

/// Opens [location], asked for from outside the app (a launcher shortcut, the quick settings tile, a place of another
/// app), over the home page. A journey search gets what the traveller is, as every new one in the app: a shortcut kept
/// by the launcher doesn't know of step-free journeys chosen since.
Future<void> _openAsked(Ref ref, GoRouter router, String location) async {
  final uri = Uri.parse(location);
  if (uri.path != Routes.journeyPath) {
    router.push(location);
    return;
  }
  await ref.read(journeyPreferencesProvider.notifier).loaded;
  if (ref.mounted) {
    router.push(Routes.journey(ref.read(journeyPreferencesProvider).apply(JourneyRequest.fromQuery(uri.queryParameters))));
  }
}

final routerProvider = Provider<GoRouter>((ref) {
  // Re-evaluates the redirect when the session changes, without rebuilding the router
  final authListenable = ValueNotifier<AuthStatus>(ref.read(authControllerProvider));
  ref.listen(authControllerProvider, (_, status) => authListenable.value = status);
  ref.onDispose(authListenable.dispose);

  final initialLocation = ref.read(initialLocationProvider);
  late final GoRouter router;
  router = GoRouter(
    initialLocation: initialLocation,
    // Before the link Android started the app with, which go_router takes first: of a widget's tap
    // (`guillaumedamiens://stop?id=…`), it only sees an empty path, the home page
    overridePlatformDefaultLocation: initialLocation != Routes.home,
    refreshListenable: authListenable,
    // Not one of the app's pages. Android hands the router every link the app is opened with: a launcher shortcut
    // (`guillaumedamiens://go?…`) or a place from another app (`geo:…`) opens what it asks for over the home page,
    // which going back finds; anything else (a mistyped address on the web) the home page
    onException: (context, state, router) {
      final asked = widgetLaunchLocation(state.uri);
      // Marked like a launcher shortcut: started by the link, the app keeps it until the session is known
      router.go(asked == null ? Routes.home : launchLocation(asked));
    },
    redirect: (context, state) {
      final status = authListenable.value;
      // A launcher shortcut or the quick settings tile (`launchLink`): its page over the home page, which going back
      // finds, instead of alone. Once the app is there: started by the link, it first waits for the session on the
      // splash page (or shows the welcome pages), which keep the link in `from` and come back to it; pushed before,
      // the page would be gone with them
      if (state.uri.queryParameters[launchParameter] == '1' && status != AuthStatus.unknown && ref.read(onboardingDoneProvider)) {
        final asked = withoutLaunch(state.uri);
        Future.microtask(() => _openAsked(ref, router, asked));
        return Routes.home;
      }
      final location = state.matchedLocation;
      final onAuthPage = location == Routes.login;

      // The requested page is kept in `from` through the splash and sign-in pages (deep links, web reloads)
      final from = state.uri.queryParameters['from'];
      final waiting = location == Routes.splash || onAuthPage;
      String withFrom(String path) => Uri(
            path: path,
            queryParameters: {'from': waiting ? (from ?? Routes.home) : state.uri.toString()},
          ).toString();

      return switch (status) {
        AuthStatus.unknown => location == Routes.splash ? null : withFrom(Routes.splash),
        // Welcome pages once per device (a restored session may skip the splash page, so from any page). The search
        // and the sign-in pages stay reachable: the welcome pages use them; the legal notice too, for whoever opens its link.
        // Nor the widget's setup, which Android opens when it is placed.
        _ when !ref.read(onboardingDoneProvider) && location != Routes.welcome && location != Routes.search && !onAuthPage &&
            location != Routes.privacy && !location.startsWith('/legal/') && !location.startsWith('/widget/') =>
          Uri(path: Routes.welcome, queryParameters: {'from': waiting ? (from ?? Routes.home) : state.uri.toString()}).toString(),
        _ when location == Routes.splash => from ?? Routes.home,
        // Signed in: back to the page that asked for it
        AuthStatus.signedIn when onAuthPage => from ?? Routes.home,
        _ => null,
      };
    },
    routes: [
      _route(path: Routes.splash, builder: (context, state) => const _SplashScreen()),
      _route(path: Routes.login, builder: (context, state) => const LoginScreen()),
      _route(path: Routes.welcome, builder: (context, state) => WelcomeScreen(from: state.uri.queryParameters['from'])),
      // The web pages of the legal notice, opened in the app (Android's app links): the same, as the app's pages
      GoRoute(path: Routes.legalPrivacyPage, redirect: (context, state) => Routes.privacy),
      GoRoute(path: Routes.legalAccountDeletionPage, redirect: (context, state) => Routes.account),
      _route(
        path: '/widget/:widgetId',
        builder: (context, state) => WidgetSetupScreen(
          widgetId: int.tryParse(state.pathParameters['widgetId']!) ?? 0,
          configure: state.uri.queryParameters['configure'] == '1',
        ),
      ),
      ShellRoute(
        pageBuilder: (context, state, child) => _instant(state, AppShell(child: child)),
        routes: [
          _route(path: Routes.home, builder: (context, state) => const HomeScreen()),
          _route(
            path: Routes.search,
            builder: (context, state) => SearchScreen(
              pickTitle: state.uri.queryParameters['pick'],
              allowCurrentLocation: state.uri.queryParameters['here'] != '0',
              initialQuery: state.uri.queryParameters['q'],
            ),
          ),
          _route(
            path: Routes.journeyPath,
            builder: (context, state) => JourneyScreen(
              request: JourneyRequest.fromQuery(state.uri.queryParameters).withoutPastTime(DateTime.now()),
              saveTrip: state.uri.queryParameters['save'] == '1',
            ),
          ),
          _route(path: Routes.journeyDetail, builder: (context, state) => JourneyDetailScreen(query: state.uri.query)),
          _route(path: Routes.traffic, builder: (context, state) => const TrafficScreen()),
          _route(path: Routes.about, builder: (context, state) => const AboutScreen()),
          _route(path: Routes.settings, builder: (context, state) => const SettingsScreen()),
          _route(path: Routes.privacy, builder: (context, state) => const PrivacyScreen()),
          _route(path: Routes.account, builder: (context, state) => const AccountScreen()),
          _route(path: Routes.favorites, builder: (context, state) => const FavoritesScreen()),
          _route(path: Routes.homeEdit, builder: (context, state) => const HomeEditScreen()),
          _route(path: Routes.onBoard, builder: (context, state) => const OnBoardScreen()),
          _route(path: Routes.go, builder: (context, state) => const GoScreen()),
          _route(
            path: Routes.aroundPath,
            redirect: _withPosition,
            builder: (context, state) {
              final query = state.uri.queryParameters;
              return AroundScreen(
                position: _positionOf(state)!,
                name: query['name'] ?? currentL10n.place,
              );
            },
          ),
          _route(
            path: '${Routes.bikesPath}/:id',
            redirect: _withPosition,
            builder: (context, state) {
              final query = state.uri.queryParameters;
              return BikeStationScreen(
                id: state.pathParameters['id']!,
                position: _positionOf(state)!,
                name: query['name'] ?? '',
                initial: state.extra is BikeStation ? state.extra! as BikeStation : null,
              );
            },
          ),
          _route(
            path: Routes.placePath,
            redirect: _withPosition,
            builder: (context, state) {
              final query = state.uri.queryParameters;
              return MapPlaceScreen(
                position: _positionOf(state)!,
                name: query['name'],
                address: query['address'],
                category: query['category'],
              );
            },
          ),
          _route(
            path: '/stops/:stopAreaId',
            builder: (context, state) => StopScreen(stopAreaId: state.pathParameters['stopAreaId']!),
          ),
          _route(
            path: '/stops/:stopAreaId/timetable',
            builder: (context, state) => TimetableScreen(
              stopAreaId: state.pathParameters['stopAreaId']!,
              lineId: state.uri.queryParameters['line'],
              date: DateTime.tryParse(state.uri.queryParameters['date'] ?? ''),
              towards: state.uri.queryParameters['to'],
            ),
          ),
          _route(
            path: '${Routes.vehiclesPath}/:lineId',
            builder: (context, state) {
              final query = state.uri.queryParameters;
              return VehicleScreen(
                lineId: state.pathParameters['lineId']!,
                vehicle: query['vehicle'],
                at: query['at'],
                trainNumber: query['train'],
                aimed: DateTime.tryParse(query['aimed'] ?? ''),
                towards: query['to'],
                follow: query['follow'] == '1',
                aboard: query['aboard'] == '1',
                line: state.extra is LineSummary ? state.extra! as LineSummary : null,
              );
            },
          ),
          _route(
            path: '/lines/:lineId',
            builder: (context, state) {
              final query = state.uri.queryParameters;
              return LineScreen(
                lineId: state.pathParameters['lineId']!,
                at: query['at'],
                direction: int.tryParse(query['dir'] ?? ''),
                towards: query['to'],
                vehicle: query['vehicle'],
                follow: query['follow'] == '1',
              );
            },
          ),
        ],
      ),
    ],
  );

  // The map shows the overlay of the page on top: `router.state` is that page, pushed ones included
  // (`currentConfiguration.uri` stays on the page under the pushed ones). The delegate notifies while widgets build
  // (e.g. after a redirect), when providers can't be modified: update just after.
  void updateLocation() => Future.microtask(() => ref.read(routerLocationProvider.notifier).update(
        router.state.uri.toString(),
      ));
  router.routerDelegate.addListener(updateLocation);
  ref.onDispose(() {
    router.routerDelegate.removeListener(updateLocation);
    router.dispose();
  });

  return router;
});

/// Pages switch at once, without a transition: the panel swaps them in place over the map, and only the page on top
/// takes the sheet's scroll controller ([PanelScrollScope]). go_router animates the pages of a material_ui
/// MaterialApp: these are the pages it built while the app's MaterialApp was still Flutter's own.
Page<void> _instant(GoRouterState state, Widget child) => NoTransitionPage<void>(
      key: state.pageKey,
      name: state.name ?? state.path,
      arguments: {...state.pathParameters, ...state.uri.queryParameters},
      restorationId: state.pageKey.value,
      child: child,
    );

/// Where a place's address says it is, null when it doesn't or can't be read (a link cut on its way)
LatLng? _positionOf(GoRouterState state) => positionOf(state.uri.queryParameters['lat'], state.uri.queryParameters['lon']);

/// A place without its position is no page: the home page, not a point in the ocean at 0,0
String? _withPosition(BuildContext context, GoRouterState state) => _positionOf(state) == null ? Routes.home : null;

GoRoute _route({required String path, required GoRouterWidgetBuilder builder, GoRouterRedirect? redirect}) =>
    GoRoute(path: path, redirect: redirect, pageBuilder: (context, state) => _instant(state, builder(context, state)));

class _SplashScreen extends StatelessWidget {
  const _SplashScreen();

  @override
  Widget build(BuildContext context) => const Scaffold(body: Center(child: CircularProgressIndicator()));
}
