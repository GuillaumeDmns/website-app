import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/offline/offline_cache.dart';
import '../../core/platform/share.dart';
import '../../core/storage/local_store.dart';
import '../home_widget/home_widget_sync.dart';
import 'account_photo.dart';
import 'google/google_auth.dart';

/// [guest]: the app is used without account (guest token, capped usage, data on the device only)
enum AuthStatus { unknown, guest, signedIn }

/// Session state. Signed in as long as a refresh token is stored, a guest otherwise; the interceptor reports when the
/// refresh token is rejected.
class AuthController extends Notifier<AuthStatus> {
  @override
  AuthStatus build() {
    _restore();
    return AuthStatus.unknown;
  }

  Future<void> _restore() async {
    final tokenStore = ref.read(tokenStoreProvider);
    try {
      await tokenStore.load();
    } catch (_) {
      // Unreadable storage (e.g. keyring locked): carry on as a guest
    }
    final store = ref.read(localStoreProvider);
    if (tokenStore.signedIn) {
      // Also for the sessions started before the mark existed
      await store.writeJson(_accountDataKey, true);
    } else if (!tokenStore.unreadable && await store.readJson(_accountDataKey) == true) {
      // An account's copies without its session: brought by the transfer to a new phone, which leaves the tokens
      // behind. They are the account's, not a guest's (its favorites have the server's ids): signing in brings them back.
      // (Not with a keyring locked at this start: the session is there, and the daily trips are kept nowhere else.)
      await _clearUserData();
    }
    state = tokenStore.signedIn ? AuthStatus.signedIn : AuthStatus.guest;
  }

  /// Says that what the device keeps belongs to an account (true while signed in)
  static const _accountDataKey = 'account_data';

  /// The account's copies on the device (favorites, recent searches…) must not stay once it is gone
  Future<void> _clearUserData() async {
    final store = ref.read(localStoreProvider);
    await store.remove(_accountDataKey);
    await store.remove('favorites');
    await store.remove('recent_searches');
    await store.remove('go_session');
    await store.remove('journey_preferences');
    await store.remove('daily_trips');
    await store.remove('home_blocks');
    await ref.read(offlineCacheProvider).clearAll();
    await ref.read(accountPhotoProvider.notifier).set(null);
    await clearHomeWidget();
    await clearExports();
  }

  /// What was saved as a guest stays: the favorites join the account (see `FavoritesController`)
  Future<void> signInWithGoogle(String idToken) async {
    final tokens = await ref.read(authApiProvider).google(idToken);
    await _signedIn(tokens);
    // The account's picture, for its avatar: Google's own address of it, kept here only
    await ref.read(accountPhotoProvider.notifier).set(googlePhotoOf(idToken));
  }

  /// Linux, Windows: the sign-in through the browser ends with the account's tokens (`BrowserSignIn`)
  Future<void> signInWithTokens(AuthTokens tokens) => _signedIn(tokens);

  Future<void> _signedIn(AuthTokens tokens) async {
    await ref.read(offlineCacheProvider).clearAll();
    await ref.read(tokenStoreProvider).save(tokens);
    await ref.read(localStoreProvider).writeJson(_accountDataKey, true);
    state = AuthStatus.signedIn;
  }

  Future<void> signOut() async {
    final tokenStore = ref.read(tokenStoreProvider);
    final refreshToken = tokenStore.refreshToken;
    final renewing = tokenStore.renewing != null;
    // First, before what may take long: the answers on their way are then another session's (`TokenStore.session`)
    await tokenStore.clear();
    await _clearUserData();
    await signOutOfGoogle();
    state = AuthStatus.guest;
    // Being renewed, its renewal revokes it
    if (refreshToken != null && !renewing) {
      await ref.read(authApiProvider).logout(refreshToken);
    }
  }

  /// Deletes the account on the server, then forgets it here: the app carries on as a guest
  Future<void> deleteAccount() async {
    await ref.read(mobilityApiProvider).deleteAccount();
    await ref.read(tokenStoreProvider).clear();
    await _clearUserData();
    await signOutOfGoogle();
    state = AuthStatus.guest;
  }

  /// The refresh token was rejected: the app carries on as a guest
  Future<void> onSessionLost() async {
    await _clearUserData();
    state = AuthStatus.guest;
  }
}

final authControllerProvider = NotifierProvider<AuthController, AuthStatus>(AuthController.new);
