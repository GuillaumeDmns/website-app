import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../api/models.dart';
import '../config.dart';

/// Holds the current tokens. Signed in: the access token stays in memory (a restarted app gets a new one from the
/// persisted refresh token). Without account: the device's guest token is persisted, so that it keeps its daily
/// allowance across restarts, and kept when an account signs out.
class TokenStore {
  TokenStore([FlutterSecureStorage? storage]) : _storage = _Storage(storage ?? const FlutterSecureStorage());

  // A dev build keeps its own tokens (they come from another backend)
  static final _refreshTokenKey = '${AppConfig.storagePrefix}refresh_token';
  static final _guestTokenKey = '${AppConfig.storagePrefix}guest_token';
  static final _guestExpiryKey = '${AppConfig.storagePrefix}guest_token_expiry';

  /// Renew this long before the access token expires
  static const _expiryMargin = Duration(seconds: 30);

  final _Storage _storage;

  String? _accessToken;
  DateTime? _accessExpiry;
  String? _refreshToken;
  String? _guestToken;
  DateTime? _guestExpiry;

  bool get signedIn => _refreshToken != null;

  /// Changes at each sign-in and sign-out: an answer asked under another session is not this one's, and must leave
  /// nothing of its account on the device
  int get session => _session;
  int _session = 0;

  /// The refresh token on its way to the server (a renewal), null otherwise. Signing out meanwhile doesn't send it:
  /// the same one received twice closes every session of the account. The renewal revokes what it gets instead.
  String? renewing;

  /// The account's access token when signed in, else the guest token
  String? get accessToken => signedIn ? _accessToken : _guestToken;

  String? get refreshToken => _refreshToken;

  /// The device's guest token, signed in or not (the home screen widget's background fetches, which never touch the
  /// account's session)
  String? get guestToken => _guestToken;

  bool get hasValidGuestToken =>
      _guestToken != null && _guestExpiry != null && DateTime.now().isBefore(_guestExpiry!.subtract(_expiryMargin));

  bool get hasValidAccessToken {
    final (token, expiry) = signedIn ? (_accessToken, _accessExpiry) : (_guestToken, _guestExpiry);
    return token != null && expiry != null && DateTime.now().isBefore(expiry.subtract(_expiryMargin));
  }

  /// The storage could not be read ([load]): not signed in, without knowing whether there is an account
  bool get unreadable => _storage.unreadable;

  Future<void> load() async {
    final session = _session;
    final refreshToken = await _storage.read(key: _refreshTokenKey);
    if (_session == session) {
      _refreshToken = refreshToken;
    }
    _guestToken = await _storage.read(key: _guestTokenKey);
    _guestExpiry = DateTime.tryParse(await _storage.read(key: _guestExpiryKey) ?? '');
  }

  /// Tokens of an account
  Future<void> save(AuthTokens tokens) async {
    if (!signedIn) {
      _session++;
    }
    _accessToken = tokens.jwt;
    _accessExpiry = DateTime.now().add(Duration(seconds: tokens.expiresIn ?? 300));
    if (tokens.refreshToken != null) {
      _refreshToken = tokens.refreshToken;
      await _storage.write(key: _refreshTokenKey, value: tokens.refreshToken);
    }
  }

  Future<void> saveGuest(AuthTokens tokens) async {
    _guestToken = tokens.jwt;
    _guestExpiry = DateTime.now().add(Duration(seconds: tokens.expiresIn ?? 300));
    await _storage.write(key: _guestTokenKey, value: _guestToken);
    await _storage.write(key: _guestExpiryKey, value: _guestExpiry!.toIso8601String());
  }

  /// Forgets the account (sign-out); the guest token stays
  Future<void> clear() async {
    _session++;
    _accessToken = null;
    _accessExpiry = null;
    _refreshToken = null;
    await _storage.delete(key: _refreshTokenKey);
  }

  /// Forgets a guest token the server rejected
  Future<void> clearGuest() async {
    _guestToken = null;
    _guestExpiry = null;
    await _storage.delete(key: _guestTokenKey);
    await _storage.delete(key: _guestExpiryKey);
  }
}

/// The device's secure storage, which may be missing or locked (Linux without a keyring): what it can't read or keep is
/// the last value given, in memory only. The app then works until it is closed, instead of asking a token at each
/// request, and a renewed token is never lost for the one before it, stored and used already.
class _Storage {
  _Storage(this._device);

  final FlutterSecureStorage _device;
  final _values = <String, String?>{};

  bool unreadable = false;

  /// Whose last value the device didn't take: its own is out of date
  final _unsaved = <String>{};

  Future<String?> read({required String key}) async {
    if (!_unsaved.contains(key)) {
      try {
        _values[key] = await _device.read(key: key);
      } catch (e) {
        unreadable = true;
        _failed(e);
      }
    }
    return _values[key];
  }

  Future<void> write({required String key, required String? value}) => _set(key, value, () => _device.write(key: key, value: value));

  Future<void> delete({required String key}) => _set(key, null, () => _device.delete(key: key));

  Future<void> _set(String key, String? value, Future<void> Function() save) async {
    _values[key] = value;
    // While it is being saved too: a reading meanwhile gives it already
    _unsaved.add(key);
    try {
      await save();
      if (_values[key] == value) {
        _unsaved.remove(key);
      }
    } catch (e) {
      _failed(e);
    }
  }

  /// Never the error's text nor the key's value: tokens are secrets
  static void _failed(Object error) => debugPrint('Secure storage unavailable: ${error.runtimeType}');
}
