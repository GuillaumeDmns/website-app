import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/api_providers.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/auth/token_store.dart';
import 'package:website_app/features/auth/auth_controller.dart';

import '../../support/fake_backend.dart';
import '../../support/test_container.dart';

/// A secure storage that can be missing or locked, as Linux's without a keyring
class _Keyring implements FlutterSecureStorage {
  _Keyring(this.values, {this.readable = true, this.writable = true});

  final Map<String, String> values;
  bool readable;
  bool writable;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final key = invocation.namedArguments[#key] as String;
    final read = invocation.memberName == #read;
    if (!(read ? readable : writable)) {
      final locked = Exception('Failed to unlock the keyring');
      return read ? Future<String?>.error(locked) : Future<void>.error(locked);
    }
    if (read) {
      return Future<String?>.value(values[key]);
    }
    if (invocation.memberName == #write) {
      values[key] = invocation.namedArguments[#value] as String;
    } else {
      values.remove(key);
    }
    return Future<void>.value();
  }
}

void main() {
  late FakeBackend backend;

  setUp(() => backend = FakeBackend()..get('/api/v2/traffic', []));

  /// The app's providers on [keyring]
  Future<ProviderContainer> containerOn(_Keyring keyring) async {
    final container = testContainer(backend, overrides: [tokenStoreProvider.overrideWithValue(TokenStore(keyring))]);
    await sessionOf(container);
    return container;
  }

  Iterable<Object?> bearers() => backend.requestsTo('/api/v2/traffic').map((request) => request.headers['Authorization']);

  test('without a keyring, the app works as a guest, its token asked once', () async {
    final container = await containerOn(_Keyring({}, readable: false, writable: false));
    expect(container.read(authControllerProvider), AuthStatus.guest);

    for (var i = 0; i < 3; i++) {
      await container.read(mobilityApiProvider).traffic();
    }

    expect(bearers(), ['Bearer guest-token', 'Bearer guest-token', 'Bearer guest-token']);
    expect(backend.requestsTo('/api/auth/guest'), hasLength(1));
  });

  test('without a keyring, an account stays signed in until the app is closed', () async {
    final container = await containerOn(_Keyring({}, readable: false, writable: false));
    // Its access token already over: renewed at the first request
    await container.read(authControllerProvider.notifier).signInWithTokens(const AuthTokens(jwt: 'jwt', refreshToken: 'refresh', expiresIn: 0));

    await container.read(mobilityApiProvider).traffic();
    await container.read(mobilityApiProvider).traffic();

    expect(container.read(authControllerProvider), AuthStatus.signedIn);
    expect(backend.requestsTo('/api/token/refresh').single.data, {'refreshToken': 'refresh'});
    expect(bearers(), ['Bearer access-token', 'Bearer access-token']);
    expect(container.read(tokenStoreProvider).refreshToken, 'next-refresh-token');

    await container.read(authControllerProvider.notifier).signOut();
    expect(container.read(tokenStoreProvider).signedIn, isFalse);
  });

  test('a renewed token that could not be stored is not replaced by the one before it, used already', () async {
    final keyring = _Keyring({refreshTokenKey: 'used'}, writable: false);
    final tokens = TokenStore(keyring);
    await tokens.load();
    await tokens.save(const AuthTokens(jwt: 'jwt', refreshToken: 'renewed'));

    await tokens.load();
    expect(tokens.refreshToken, 'renewed');

    // Stored once the keyring takes it
    keyring.writable = true;
    await tokens.save(const AuthTokens(jwt: 'jwt', refreshToken: 'last'));
    expect(keyring.values[refreshTokenKey], 'last');
    // What another isolate stores since is read
    keyring.values[refreshTokenKey] = 'elsewhere';
    await tokens.load();
    expect(tokens.refreshToken, 'elsewhere');
  });
}
