import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/api_exception.dart';
import 'package:website_app/core/api/api_providers.dart';
import 'package:website_app/core/storage/local_store.dart';
import 'package:website_app/features/auth/auth_controller.dart';
import 'package:website_app/l10n/l10n.dart';
import 'package:flutter/services.dart';

import '../../support/fake_backend.dart';
import '../../support/memory_store.dart';
import '../../support/test_container.dart';

void main() {
  setUp(() => useLocale(const Locale('fr')));

  late FakeBackend backend;

  setUp(() => backend = FakeBackend());

  test('starts as a guest without refresh token, signed in with one', () async {
    expect(await sessionOf(testContainer(backend)), AuthStatus.guest);
    expect(await sessionOf(testContainer(backend, refreshToken: 'stored')), AuthStatus.signedIn);
  });

  test("an account's copies arriving without its session (a new phone) are dropped; a guest's stay", () async {
    final account = MemoryStore({'account_data': true, 'favorites': [], 'daily_trips': [], 'locale': 'fr'});
    expect(await sessionOf(testContainer(backend, store: account)), AuthStatus.guest);
    expect(account.values.keys, ['locale']);

    final guest = MemoryStore({'favorites': [], 'daily_trips': [], 'locale': 'fr'});
    expect(await sessionOf(testContainer(backend, store: guest)), AuthStatus.guest);
    expect(guest.values.keys, ['favorites', 'daily_trips', 'locale']);
  });

  test('what the device keeps is marked as an account\'s while signed in', () async {
    final store = MemoryStore();
    expect(await sessionOf(testContainer(backend, store: store, refreshToken: 'stored')), AuthStatus.signedIn);
    expect(store.values.keys, contains('account_data'));
  });

  test('signs in with Google, keeping what the guest saved', () async {
    final store = MemoryStore({'favorites': [], 'recent_searches': [], 'http_cache_index': ['http_cache:/api/v2/traffic?'], 'http_cache:/api/v2/traffic?': {}});
    final container = testContainer(backend, store: store);
    await sessionOf(container);
    backend.post('/api/auth/google', {'jwt': 'jwt', 'refreshToken': 'refresh', 'expiresIn': 3600});

    await container.read(authControllerProvider.notifier).signInWithGoogle('google-id-token');

    expect(backend.requestsTo('/api/auth/google').single.data, {'idToken': 'google-id-token'});
    expect(container.read(authControllerProvider), AuthStatus.signedIn);
    expect(container.read(tokenStoreProvider).accessToken, 'jwt');
    // The guest's favorites and searches stay; the cached answers of the guest go
    expect(store.values.keys, containsAll(['favorites', 'recent_searches']));
    expect(store.values.keys.where((key) => key.startsWith('http_cache')), isEmpty);
  });

  test('says when Google sign-in is refused', () async {
    final container = testContainer(backend);
    await sessionOf(container);
    backend.post('/api/auth/google', {'status': 401, 'detail': 'Invalid Google ID token'}, status: 401);

    await expectLater(container.read(authControllerProvider.notifier).signInWithGoogle('expired'),
        throwsA(isA<ApiException>().having((e) => e.message, 'message', currentL10n.googleSignInFailed)));
    expect(container.read(authControllerProvider), AuthStatus.guest);
  });

  test('signs out: the server forgets the session, the device the account', () async {
    final store = MemoryStore({'favorites': [], 'recent_searches': [], 'go_session': {}, 'journey_preferences': {}, 'locale': 'fr'});
    final container = testContainer(backend, store: store, refreshToken: 'stored');
    await sessionOf(container);
    backend.post('/api/logout', null, status: 204);

    await container.read(authControllerProvider.notifier).signOut();

    expect(backend.requestsTo('/api/logout').single.data, {'refreshToken': 'stored'});
    expect(container.read(authControllerProvider), AuthStatus.guest);
    expect(container.read(tokenStoreProvider).signedIn, isFalse);
    expect(store.values.keys, ['locale']);
  });

  group('signing out while the session is being renewed', () {
    late Completer<void> renewal;

    /// Signed in, a first request waiting for the renewal of the access token, whose answer is held; the other
    /// requests are answered at once
    Future<ProviderContainer> renewing() async {
      final container = testContainer(backend, refreshToken: 'stored');
      await sessionOf(container);
      backend.get('/api/v2/traffic', []);
      backend.post('/api/logout', null, status: 204);
      backend.held = renewal = Completer<void>();
      unawaited(container.read(mobilityApiProvider).traffic().then((_) {}, onError: (_) {}));
      while (backend.requestsTo('/api/token/refresh').isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      backend.held = null;
      return container;
    }

    Future<void> answered() async {
      renewal.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    test('the token it brings is not kept, but revoked', () async {
      final container = await renewing();
      await container.read(authControllerProvider.notifier).signOut();
      await answered();

      expect(container.read(authControllerProvider), AuthStatus.guest);
      expect(container.read(tokenStoreProvider).signedIn, isFalse);
      expect(await const FlutterSecureStorage().read(key: refreshTokenKey), isNull);
      // The token being renewed is never sent a second time: the server would close every session of the account
      expect(backend.requestsTo('/api/logout').map((request) => request.data), [{'refreshToken': 'next-refresh-token'}]);

      await container.read(mobilityApiProvider).traffic();
      expect(backend.requestsTo('/api/v2/traffic').map((request) => request.headers['Authorization']), everyElement('Bearer guest-token'));
    });

    test('a renewal that fails leaves the token to revoke', () async {
      final container = await renewing();
      backend.on('POST', '/api/token/refresh', (_) => const FakeResponse.unreachable());
      await container.read(authControllerProvider.notifier).signOut();
      await answered();

      expect(backend.requestsTo('/api/logout').map((request) => request.data), [{'refreshToken': 'stored'}]);
      expect(container.read(tokenStoreProvider).signedIn, isFalse);
    });

    test('a token refused then takes nothing from the guest', () async {
      final container = await renewing();
      backend.post('/api/token/refresh', null, status: 401);
      await container.read(authControllerProvider.notifier).signOut();
      await container.read(localStoreProvider).writeJson('daily_trips', []);
      await answered();

      expect(await container.read(localStoreProvider).readJson('daily_trips'), []);
    });
  });

  test('deletes the account, then carries on as a guest', () async {
    final store = MemoryStore({'favorites': []});
    final container = testContainer(backend, store: store, refreshToken: 'stored');
    await sessionOf(container);
    backend.delete('/api/v2/me');

    await container.read(authControllerProvider.notifier).deleteAccount();

    expect(backend.requestsTo('/api/v2/me', method: 'DELETE'), hasLength(1));
    expect(container.read(authControllerProvider), AuthStatus.guest);
    expect(store.values, isEmpty);
  });

  test("signing out and deleting the account forget its exports, still in the app's cache", () async {
    final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    const bridge = MethodChannel('com.guillaumedamiens.live_notification/bridge');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(bridge, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
    backend
      ..post('/api/logout', null, status: 204)
      ..delete('/api/v2/me');

    final signedOut = testContainer(backend, refreshToken: 'stored');
    await sessionOf(signedOut);
    await signedOut.read(authControllerProvider.notifier).signOut();
    expect(calls, ['clearExports']);

    final deleted = testContainer(backend, refreshToken: 'stored');
    await sessionOf(deleted);
    await deleted.read(authControllerProvider.notifier).deleteAccount();
    expect(calls, ['clearExports', 'clearExports']);
  });

  test('a lost session goes back to guest', () async {
    final store = MemoryStore({'favorites': []});
    final container = testContainer(backend, store: store, refreshToken: 'stored');
    await sessionOf(container);

    await container.read(authControllerProvider.notifier).onSessionLost();

    expect(container.read(authControllerProvider), AuthStatus.guest);
    expect(store.values, isEmpty);
  });
}
