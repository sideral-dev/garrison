import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/token_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final serverA = Uri.parse('https://a.example');
  final serverB = Uri.parse('https://b.example');

  test('the web store keeps nothing', () async {
    const store = NoTokenStore();
    await store.write(serverA, 'token');
    expect(await store.read(serverA), isNull);
    await store.clear();
  });

  group('the keystore', () {
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    test('a token is written, read and cleared', () async {
      final store = SecureTokenStore();
      expect(await store.read(serverA), isNull);

      await store.write(serverA, 'token-1');
      expect(await store.read(serverA), 'token-1');
      // A new instance reads the same keystore, as after a restart.
      expect(await SecureTokenStore().read(serverA), 'token-1');

      await store.clear();
      expect(await store.read(serverA), isNull);
    });

    test('the token is stored bound to its server under the app key', () async {
      await SecureTokenStore().write(serverA, 'token-1');
      expect(
        await const FlutterSecureStorage().read(key: 'garrison.session'),
        jsonEncode({'server': serverA.toString(), 'token': 'token-1'}),
      );
    });

    test(
      'a token bound to another server is refused and cleared on read',
      () async {
        final store = SecureTokenStore();
        await store.write(serverA, 'token-1');
        expect(await store.read(serverB), isNull);
        expect(await store.read(serverA), isNull);
      },
    );
  });

  group('without a keystore', () {
    test('the token lives in memory for this run only', () async {
      final store = SecureTokenStore(storage: _NoKeystore());

      await store.write(serverA, 'token-1');
      expect(await store.read(serverA), 'token-1');
      expect(await store.read(serverB), isNull);
      await store.write(serverA, 'token-2');
      expect(await store.read(serverA), 'token-2');

      await store.clear();
      expect(await store.read(serverA), isNull);
      // Nothing else holds it.
      expect(
        await SecureTokenStore(storage: _NoKeystore()).read(serverA),
        isNull,
      );
    });

    test('a keystore that fails on read gives no token', () async {
      expect(
        await SecureTokenStore(storage: _NoKeystore()).read(serverA),
        isNull,
      );
    });
  });

  test(
    'a keystore that locks temporarily recovers when unlocked again',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final keystore = _LockingKeystore();
      final store = SecureTokenStore(storage: keystore);
      await store.write(serverA, 'token-1');
      expect(await store.read(serverA), 'token-1');

      keystore.locked = true;

      // The person stays signed in for this run, only for the same server.
      expect(await store.read(serverA), 'token-1');
      expect(await store.read(serverB), isNull);
      await store.write(serverA, 'token-2');
      expect(await store.read(serverA), 'token-2');

      // Once unlocked, subsequent writes persist to the keystore again.
      keystore.locked = false;
      await store.write(serverA, 'token-3');
      expect(
        await SecureTokenStore(storage: keystore).read(serverA),
        'token-3',
      );

      await store.clear();
      expect(await store.read(serverA), isNull);
    },
  );

  test(
    'a token read at startup survives a keystore that locks later',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        'garrison.session': jsonEncode({
          'server': serverA.toString(),
          'token': 'stored',
        }),
      });
      final keystore = _LockingKeystore();
      final store = SecureTokenStore(storage: keystore);
      expect(await store.read(serverA), 'stored');

      keystore.locked = true;

      expect(await store.read(serverA), 'stored');
    },
  );

  test(
    'unlocking a keystore after a locked write keeps and persists the token',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final keystore = _LockingKeystore()..locked = true;
      final store = SecureTokenStore(storage: keystore);

      await store.write(serverA, 'in-memory-token');
      expect(await store.read(serverA), 'in-memory-token');

      keystore.locked = false;

      expect(await store.read(serverA), 'in-memory-token');
      expect(
        await SecureTokenStore(storage: keystore).read(serverA),
        'in-memory-token',
      );
    },
  );

  test('unlocking a keystore after a locked clear does not resurrect the old '
      'token', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final keystore = _LockingKeystore();
    final store = SecureTokenStore(storage: keystore);
    await store.write(serverA, 'old-token');

    keystore.locked = true;
    await store.clear();
    expect(await store.read(serverA), isNull);

    keystore.locked = false;

    expect(await store.read(serverA), isNull);
    expect(await SecureTokenStore(storage: keystore).read(serverA), isNull);
  });
}

/// A working keystore that can lock itself, as a Linux keyring does.
final class _LockingKeystore extends Fake implements FlutterSecureStorage {
  static const _real = FlutterSecureStorage();
  bool locked = false;

  void _check() {
    if (locked) throw PlatformException(code: 'KeyringLocked');
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _check();
    return _real.read(key: key);
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _check();
    await _real.write(key: key, value: value);
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _check();
    await _real.delete(key: key);
  }
}

final class _NoKeystore extends Fake implements FlutterSecureStorage {
  static PlatformException get _unavailable =>
      PlatformException(code: 'Libsecret error', message: 'no keyring');

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => throw _unavailable;

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => throw _unavailable;

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => throw _unavailable;
}
