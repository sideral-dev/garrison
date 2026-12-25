import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Where the session token of this device lives, bound to the server that issued it.
abstract interface class TokenStore {
  /// The stored token for [server], or null when none is stored or the stored token
  /// belongs to another server.
  Future<String?> read(Uri server);

  Future<void> write(Uri server, String token);

  Future<void> clear();
}

/// Web: the session is an HttpOnly cookie that code cannot read, so nothing is stored.
final class const NoTokenStore() implements TokenStore {
  @override
  Future<String?> read(Uri server) async => null;

  @override
  Future<void> write(Uri server, String token) async {}

  @override
  Future<void> clear() async {}
}

/// iOS, Android and desktop: the token lives in the OS keystore (Keychain, Android
/// Keystore, libsecret, Windows Credential Manager), stored together with the canonical
/// server URL that issued it so a token can never be replayed to a different server.
///
/// When the keystore is temporarily unavailable, such as a Linux session without a
/// keyring or a locked keychain, the token lives in memory for this run and subsequent
/// operations retry the keystore instead of giving up permanently.
final class SecureTokenStore({
  final FlutterSecureStorage _storage = const FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
    // The login keychain: the data protection keychain needs a provisioning profile,
    // which comes with signing and is not set up.
    mOptions: MacOsOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
      usesDataProtectionKeychain: false,
    ),
  ),
}) implements TokenStore {
  static const _key = 'garrison.session';

  /// The server and token as last written or read, for when the keystore stops answering.
  Uri? _memoryServer;
  String? _memoryToken;
  var _pending = _PendingSync.none;

  @override
  Future<String?> read(Uri server) async {
    switch (_pending) {
      case _PendingSync.write:
        if (_memoryServer != server) {
          await clear();
          return null;
        }
        final token = _memoryToken;
        if (token != null) {
          try {
            await _storage.write(
              key: _key,
              value: jsonEncode({'server': server.toString(), 'token': token}),
            );
            _pending = _PendingSync.none;
          } on PlatformException {
            // Still locked: keep serving the in-memory token and retry later.
          }
        }
        return token;
      case _PendingSync.clear:
        try {
          await _storage.delete(key: _key);
          _pending = _PendingSync.none;
        } on PlatformException {
          // Still locked: keep refusing the stale stored token and retry later.
        }
        return null;
      case _PendingSync.none:
        try {
          final raw = await _storage.read(key: _key);
          if (raw == null) {
            _memoryServer = null;
            _memoryToken = null;
            return null;
          }
          final parsed = _decode(raw);
          if (parsed == null || parsed.server != server.toString()) {
            // Bound to another server or unreadable: clear it so it cannot be reused.
            await clear();
            return null;
          }
          _memoryServer = server;
          _memoryToken = parsed.token;
          return parsed.token;
        } on PlatformException {
          // A keyring that locked itself in the middle of a run must not sign the person
          // out: the token this run already knows for this server stays in use.
          return _memoryServer == server ? _memoryToken : null;
        }
    }
  }

  @override
  Future<void> write(Uri server, String token) async {
    _memoryServer = server;
    _memoryToken = token;
    try {
      await _storage.write(
        key: _key,
        value: jsonEncode({'server': server.toString(), 'token': token}),
      );
      _pending = _PendingSync.none;
    } on PlatformException {
      // Kept in memory for this run; later calls will retry persisting to the keystore.
      _pending = _PendingSync.write;
    }
  }

  @override
  Future<void> clear() async {
    _memoryServer = null;
    _memoryToken = null;
    try {
      await _storage.delete(key: _key);
      _pending = _PendingSync.none;
    } on PlatformException {
      // Cleared from memory; a later read/write/clear will retry deleting from the keystore.
      _pending = _PendingSync.clear;
    }
  }

  static ({String server, String token})? _decode(String raw) {
    try {
      return switch (jsonDecode(raw)) {
        {'server': final String server, 'token': final String token}
            when server.isNotEmpty && token.isNotEmpty =>
          (server: server, token: token),
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }
}

enum _PendingSync { none, write, clear }
