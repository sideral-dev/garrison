import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/server_store.dart';

import '../../../testing/fakes.dart';

void main() {
  test('the address is kept in the preferences, and nothing else is', () async {
    final preferences = FakePreferencesStore({'garrison.theme': 'dark'});
    final store = ServerStore(preferences: preferences);
    expect(await store.read(), isNull);

    await store.write(Uri.parse('https://garrison.example.com/base'));

    expect(preferences.values, {
      'garrison.theme': 'dark',
      'garrison.server': 'https://garrison.example.com/base',
    });
    // Another instance reads the same preferences, as after a restart.
    expect(
      await ServerStore(preferences: preferences).read(),
      'https://garrison.example.com/base',
    );
  });

  test('clearing forgets the address and leaves the other choices', () async {
    final preferences = FakePreferencesStore({
      'garrison.theme': 'dark',
      'garrison.server': 'https://garrison.example.com',
    });
    final store = ServerStore(preferences: preferences);

    await store.clear();

    expect(await store.read(), isNull);
    expect(preferences.values, {'garrison.theme': 'dark'});
  });
}
