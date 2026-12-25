import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/preferences_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  test('a value is written and read back', () async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    final store = SharedPreferencesStore();

    expect(await store.read('garrison.language'), isNull);
    await store.write('garrison.language', 'pt-PT');

    expect(await store.read('garrison.language'), 'pt-PT');
    // A new instance reads the same store, as after a restart.
    expect(await SharedPreferencesStore().read('garrison.language'), 'pt-PT');
  });

  test('a removed value is gone, and the others stay', () async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    final store = SharedPreferencesStore();
    await store.write('garrison.server', 'https://garrison.example.com');
    await store.write('garrison.theme', 'dark');

    await store.remove('garrison.server');

    expect(await SharedPreferencesStore().read('garrison.server'), isNull);
    expect(await store.read('garrison.theme'), 'dark');
  });

  // What each platform's store throws when it cannot work: a plugin error, a damaged
  // file, and on the web an error of the browser that is no Dart exception.
  for (final failure in <Object>[
    PlatformException(code: 'unavailable'),
    const FormatException('damaged file'),
    StateError('SecurityError: the operation is insecure'),
  ]) {
    test('storage that fails with ${failure.runtimeType} remembers nothing and '
        'fails nothing', () async {
      final store = SharedPreferencesStore(preferences: _NoStorage(failure));

      await store.write('garrison.theme', 'dark');
      await store.remove('garrison.theme');
      expect(await store.read('garrison.theme'), isNull);
    });
  }
}

final class _NoStorage(final Object _failure)
    extends Fake
    implements SharedPreferencesAsync {
  @override
  Future<String?> getString(String key) =>
      Error.throwWithStackTrace(_failure, StackTrace.current);

  @override
  Future<void> setString(String key, String value) =>
      Error.throwWithStackTrace(_failure, StackTrace.current);

  @override
  Future<void> remove(String key) =>
      Error.throwWithStackTrace(_failure, StackTrace.current);
}
