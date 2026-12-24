import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/routes.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/platform/notification_access.dart';
import '../../l10n/l10n.dart';
import '../auth/auth_controller.dart';
import '../favorites/favorite_widgets.dart';
import '../favorites/favorites_controller.dart';
import '../../core/widgets/ui.dart';
import 'onboarding.dart';
import '../../app/theme.dart';

/// Shown once per device at the first start: what the app does, the location permission, home and work, the
/// notifications and what they are for (Android, when not allowed yet: never asked as GO starts, audit N1), then
/// (without account) what an account adds.
class WelcomeScreen extends ConsumerStatefulWidget {
  const WelcomeScreen({super.key, this.from});

  /// Page to open at the end
  final String? from;

  @override
  ConsumerState<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends ConsumerState<WelcomeScreen> {
  final _pages = PageController();
  int _page = 0;

  /// The notifications not allowed yet (Android): their page, before the account's (signing in leaves the pages)
  bool _askNotifications = false;

  @override
  void initState() {
    super.initState();
    ref.read(notificationAccessProvider).enabled().then((enabled) {
      // Not once the user is past the places: the pages would move under them
      if (enabled == false && mounted && _page < 3) {
        setState(() => _askNotifications = true);
      }
    });
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  bool get _accountPage => ref.read(authControllerProvider) != AuthStatus.signedIn;

  int get _pageCount => 3 + (_askNotifications ? 1 : 0) + (_accountPage ? 1 : 0);

  /// [signIn]: to the sign-in page, back to [WelcomeScreen.from] afterwards
  Future<void> _finish({bool signIn = false}) async {
    final router = GoRouter.of(context);
    await ref.read(onboardingDoneProvider.notifier).complete();
    final from = widget.from ?? Routes.home;
    router.go(signIn ? Routes.signIn(from) : from);
  }

  void _next() => _page == _pageCount - 1
      ? _finish()
      : _pages.nextPage(duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    ref.watch(authControllerProvider);
    return Scaffold(
      // The page's buttons as the scaffold's bottom bar: a message (an address saved) shows above them, not over them
      bottomNavigationBar: SafeArea(
        child: Align(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
              child: Row(
                children: [
                  for (var i = 0; i < _pageCount; i++)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      margin: const EdgeInsets.only(right: 6),
                      width: i == _page ? 22 : 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: i == _page ? scheme.primary : context.colors.controlOutline,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  const SizedBox(width: 6),
                  // What the dots leave, on two lines if need be: "Continue without an account" ran off a small phone
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      heightFactor: 1,
                      // On the account's page, going on without one: a secondary button, the page's own sign-in being
                      // the filled one (audit OB1)
                      child: _accountPage && _page == _pageCount - 1
                          ? OutlinedButton(
                              style: OutlinedButton.styleFrom(minimumSize: const Size(140, 48)),
                              onPressed: _next,
                              child: Text(context.l10n.continueAsGuest, textAlign: TextAlign.center),
                            )
                          : FilledButton(
                              // The theme makes filled buttons full width
                              style: FilledButton.styleFrom(minimumSize: const Size(140, 48)),
                              onPressed: _next,
                              child: Text(_page == _pageCount - 1 ? context.l10n.letsGo : context.l10n.next),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(onPressed: _finish, child: Text(context.l10n.skip)),
                ),
                Expanded(
                  child: PageView(
                    controller: _pages,
                    onPageChanged: (page) => setState(() => _page = page),
                    children: [
                      const _IntroPage(),
                      const _LocationPage(),
                      const _PlacesPage(),
                      if (_askNotifications) const _NotificationsPage(),
                      if (_accountPage) _AccountPage(onSignIn: () => _finish(signIn: true)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Page extends StatelessWidget {
  const _Page({required this.icon, required this.title, required this.text, this.children = const []});

  final IconData icon;
  final String title;
  final String text;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(icon, size: 64, color: theme.colorScheme.primary),
          const SizedBox(height: 24),
          Semantics(
            header: true,
            child: Text(title, textAlign: TextAlign.center, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 12),
          Text(text, textAlign: TextAlign.center, style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          const SizedBox(height: 24),
          ...children,
        ],
      ),
    );
  }
}

class _IntroPage extends StatelessWidget {
  const _IntroPage();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget feature(IconData icon, String title, String text) => ListTile(
          leading: Icon(icon, color: scheme.primary),
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(text),
        );
    final l10n = context.l10n;
    return _Page(
      icon: Icons.directions_transit_filled,
      title: l10n.welcomeTitle,
      text: l10n.welcomeText,
      children: [
        // What sets the app apart first: GO and a vehicle followed live (audit OB1)
        feature(Icons.navigation, l10n.welcomeGoTitle, l10n.welcomeGoText),
        feature(Icons.train_outlined, l10n.welcomeLiveTitle, l10n.welcomeLiveText),
        feature(Icons.near_me_outlined, l10n.welcomeNearbyTitle, l10n.welcomeNearbyText),
        feature(Icons.traffic_outlined, l10n.welcomeTrafficTitle, l10n.welcomeTrafficText),
      ],
    );
  }
}

class _LocationPage extends ConsumerWidget {
  const _LocationPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final position = ref.watch(userLocationProvider);
    final issue = ref.watch(locationIssueProvider);
    final mobile = !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

    return _Page(
      icon: Icons.my_location,
      title: context.l10n.welcomeLocationTitle,
      text: context.l10n.welcomeLocationText,
      children: [
        switch (position) {
          AsyncValue(value: _?) => ListTile(
              leading: Icon(Icons.check_circle, color: context.colors.live),
              title: Text(context.l10n.locationFound),
            ),
          AsyncValue(isLoading: true) => const Center(child: CircularProgressIndicator()),
          _ when issue != null && mobile => FilledButton.tonalIcon(
              icon: const Icon(Icons.my_location),
              label: Text(issue == LocationIssue.serviceDisabled ? context.l10n.locationTurnOn : context.l10n.locationAllow),
              onPressed: () => fixLocationIssue(ref, issue),
            ),
          _ => Text(
              context.l10n.welcomeLocationUnavailable,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
        },
      ],
    );
  }
}

class _PlacesPage extends ConsumerWidget {
  const _PlacesPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final favorites = ref.watch(favoritesProvider).value ?? const <Favorite>[];
    Favorite? find(FavoriteKind kind) => favorites.where((favorite) => favorite.kind == kind).firstOrNull;

    final scheme = Theme.of(context).colorScheme;

    /// The home page's pills' icons and colors: green home, blue work
    Widget place(FavoriteKind kind, IconData icon, Color color, String title) {
      final favorite = find(kind);
      return Card(
        child: ListTile(
          leading: IconBubble(icon, color: color, size: 36),
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(favorite?.label ?? context.l10n.addAddress, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: Icon(favorite == null ? Icons.add : Icons.edit_outlined),
          onTap: () => chooseFavoritePlace(context, ref, kind),
        ),
      );
    }

    return _Page(
      icon: Icons.home_work_outlined,
      title: context.l10n.welcomePlacesTitle,
      text: context.l10n.welcomePlacesText,
      children: [
        place(FavoriteKind.home, Icons.home_rounded, scheme.primary, context.l10n.home),
        place(FavoriteKind.work, Icons.work_rounded, scheme.secondary, context.l10n.work),
      ],
    );
  }
}

/// The notifications, with what they are for: GO saying when to leave and get off with the screen off, a departure
/// followed coming. Asked here once rather than as GO starts, over its first card (audit N1); turned on later from
/// GO, a departure followed or the settings.
class _NotificationsPage extends ConsumerStatefulWidget {
  const _NotificationsPage();

  @override
  ConsumerState<_NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends ConsumerState<_NotificationsPage> {
  /// Allowed now; null until asked
  bool? _on;

  /// Back from the app's notification settings: what the user chose there
  late final _lifecycle = AppLifecycleListener(onResume: _check);

  @override
  void initState() {
    super.initState();
    _lifecycle;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    if (_on == null) {
      return;
    }
    final enabled = await ref.read(notificationAccessProvider).enabled();
    if (mounted && enabled != null) {
      setState(() => _on = enabled);
    }
  }

  Future<void> _allow() async {
    final access = ref.read(notificationAccessProvider);
    final answer = await access.ask();
    if (answer == NotificationAnswer.blocked) {
      await access.openSettings();
    }
    if (mounted) {
      setState(() => _on = answer == NotificationAnswer.granted);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return _Page(
      icon: Icons.notifications_active_outlined,
      title: l10n.welcomeNotificationsTitle,
      text: l10n.welcomeNotificationsText,
      children: [
        switch (_on) {
          true => ListTile(
              leading: Icon(Icons.check_circle, color: context.colors.live),
              title: Text(l10n.welcomeNotificationsOn),
            ),
          _ => FilledButton.tonalIcon(
              icon: const Icon(Icons.notifications_outlined),
              label: Text(l10n.welcomeNotificationsAllow),
              onPressed: _allow,
            ),
        },
        if (_on == false) ...[
          const SizedBox(height: 12),
          Text(l10n.welcomeNotificationsLater, textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)),
        ],
      ],
    );
  }
}

/// Without account: the limits, and what signing in adds
class _AccountPage extends StatelessWidget {
  const _AccountPage({required this.onSignIn});

  final VoidCallback onSignIn;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _Page(
      icon: Icons.account_circle_outlined,
      title: l10n.welcomeAccountTitle,
      text: l10n.welcomeAccountText,
      children: [
        // The one filled button: going on without one is the secondary button below ("Continuer sans compte")
        FilledButton.icon(icon: const Icon(Icons.login), label: Text(l10n.signInAction), onPressed: onSignIn),
      ],
    );
  }
}
