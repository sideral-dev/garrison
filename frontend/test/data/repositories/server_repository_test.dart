import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/repositories/server_repository.dart';
import 'package:garrison/data/services/api/api_client.dart';
import 'package:garrison/data/services/api/api_models.g.dart'
    show ApiOperation, ErrorCode;
import 'package:garrison/data/services/api/slow_requests.dart';
import 'package:garrison/data/services/preferences_store.dart';
import 'package:garrison/data/services/server_store.dart';
import 'package:garrison/data/services/telemetry/tracer.dart';
import 'package:garrison/domain/models/server_address.dart';
import 'package:garrison/domain/models/server_state.dart';
import 'package:garrison/utils/result.dart';
import 'package:http/http.dart' as http;

import '../../../testing/fake_api.dart';
import '../../../testing/fakes.dart';

void main() {
  late FakeApi api;
  late FakeTokenStore tokens;
  late FakePreferencesStore preferences;
  late ApiClient apiClient;

  ServerRepository repository({
    String? fixed,
    String? preset,
    bool release = false,
    PreferencesStore? store,
  }) => ServerRepository(
    api: apiClient,
    store: ServerStore(preferences: store ?? preferences),
    tokens: tokens,
    fixed: fixed == null ? null : Uri.parse(fixed),
    preset: preset == null ? null : Uri.parse(preset),
    release: release,
  );

  void serveApi({String basePath = ''}) {
    api = FakeApi(basePath: basePath);
    final slowRequests = SlowRequestTracker();
    addTearDown(slowRequests.dispose);
    apiClient = ApiClient(
      httpClient: api.client,
      tokens: tokens,
      tracer: Tracer(),
      slowRequests: slowRequests,
      retryDelays: const [],
    );
  }

  setUp(() {
    tokens = FakeTokenStore();
    preferences = FakePreferencesStore();
    serveApi();
  });

  Matcher chosen(String url) =>
      isA<ServerChosen>().having((state) => '${state.url}', 'url', url);

  Exception errorOf(Result<Object?> result) => switch (result) {
    Failure(:final error) => error,
    Ok() => fail('expected a failure, got $result'),
  };

  group('at startup', () {
    test('nothing is known until the stored choice is read', () async {
      final server = repository();
      final states = <ServerState>[];
      server.addListener(() => states.add(server.state));

      expect(server.state, isA<ServerLoading>());
      expect(server.url, isNull);
      expect(server.canChoose, isTrue);

      await server.load();

      expect(states, [isA<NoServer>()]);
      expect(server.url, isNull);
    });

    test('the stored server is chosen', () async {
      preferences.values['garrison.server'] =
          'https://garrison.example.com/base';
      final server = repository();

      await server.load();

      expect(server.state, chosen('https://garrison.example.com/base'));
      expect(server.url, Uri.parse('https://garrison.example.com/base'));
      // Reading it asks no server anything.
      expect(api.requests, isEmpty);
    });

    test('a build made for one server starts with it chosen', () async {
      final server = repository(preset: 'https://built-in.example.com');

      await server.load();

      expect(server.state, chosen('https://built-in.example.com'));
      expect(server.canChoose, isTrue);
      // It is the build's, not the person's: nothing is stored.
      expect(preferences.values, isEmpty);
    });

    test('the person\'s choice wins over the server of the build', () async {
      preferences.values['garrison.server'] = 'https://mine.example.com';
      final server = repository(preset: 'https://built-in.example.com');

      await server.load();

      expect(server.state, chosen('https://mine.example.com'));
    });

    for (final stored in [
      // Stored by a debug build, read by a release.
      'http://10.0.2.2:8080',
      'not an address',
      '',
    ]) {
      test(
        'a stored "$stored" this build does not accept is not used',
        () async {
          preferences.values['garrison.server'] = stored;

          final alone = repository(release: true);
          await alone.load();
          final withPreset = repository(
            release: true,
            preset: 'https://built-in.example.com',
          );
          await withPreset.load();

          expect(alone.state, isA<NoServer>());
          expect(withPreset.state, chosen('https://built-in.example.com'));
        },
      );
    }

    test('a debug build accepts what a debug build stored', () async {
      preferences.values['garrison.server'] = 'http://10.0.2.2:8080';
      final server = repository();

      await server.load();

      expect(server.state, chosen('http://10.0.2.2:8080'));
    });

    test('a store that fails in a way nobody expected still ends the loading '
        'state', () async {
      final server = repository(
        preset: 'https://built-in.example.com',
        store: _BrokenPreferences(),
      );

      await expectLater(server.load(), throwsStateError);

      expect(server.state, chosen('https://built-in.example.com'));
    });

    test('loading twice reads once', () async {
      final server = repository();
      await server.load();
      preferences.values['garrison.server'] = 'https://later.example.com';

      await server.load();

      expect(server.state, isA<NoServer>());
    });
  });

  group('the API client', () {
    test('asks the repository where the server is, at every call', () async {
      api.json(ApiOperation.getAuthMethods, authMethodsJson());
      final server = repository();
      Future<void> call() => apiClient
          .send(ApiOperation.getAuthMethods, parse: (json) => json)
          .whenSent;

      // Loading, then none: nothing is sent.
      await call();
      await server.load();
      await call();
      expect(api.requests, isEmpty);

      expect(await server.choose('first.example.com'), isA<Ok<Uri>>());
      await call();
      expect(await server.choose('second.example.com'), isA<Ok<Uri>>());
      await call();
      await server.forget();
      await call();

      expect(api.requests.map((request) => request.url.host), [
        // Each choice is checked, then used.
        'first.example.com',
        'first.example.com',
        'second.example.com',
        'second.example.com',
      ]);
    });
  });

  group('choosing', () {
    test(
      'a server that answers as garrison does is chosen and stored',
      () async {
        // Behind a path prefix: it is asked below the prefix.
        serveApi(basePath: '/base');
        api.json(ApiOperation.getAuthMethods, authMethodsJson());
        final server = repository();
        await server.load();
        final states = <ServerState>[];
        server.addListener(() => states.add(server.state));

        final result = await server.choose(' Garrison.Example.com/base/ ');

        expect(
          result,
          isA<Ok<Uri>>().having(
            (ok) => '${ok.value}',
            'url',
            'https://garrison.example.com/base',
          ),
        );
        expect(states, [chosen('https://garrison.example.com/base')]);
        expect(preferences.values, {
          'garrison.server': 'https://garrison.example.com/base',
        });
        final check = api.requests.single;
        expect(check.method, 'GET');
        expect(
          '${check.url}',
          'https://garrison.example.com/base/v1/auth/methods',
        );

        // The next start reads it back.
        final restarted = repository();
        await restarted.load();
        expect(restarted.state, chosen('https://garrison.example.com/base'));
      },
    );

    test(
      'the check never carries a token, and a token left from another server '
      'is deleted',
      () async {
        api.json(ApiOperation.getAuthMethods, authMethodsJson());
        tokens.token = 'token-of-the-server-before';
        final server = repository();
        await server.load();
        String? tokenWhenChosen = 'unset';
        server.addListener(() => tokenWhenChosen = tokens.token);

        expect(
          await server.choose('https://garrison.example.com'),
          isA<Ok<Uri>>(),
        );

        expect(api.requests.single.headers, isNot(contains('authorization')));
        // Gone before anybody hears of the new server.
        expect(tokenWhenChosen, isNull);
      },
    );

    for (final (text, problem) in [
      ('', ServerAddressProblem.empty),
      ('https://user@garrison.example.com', ServerAddressProblem.malformed),
      ('http://garrison.example.com', ServerAddressProblem.notSecure),
    ]) {
      test('"$text" is refused before anything is sent', () async {
        final server = repository();
        await server.load();

        final error = errorOf(await server.choose(text));

        expect(
          error,
          isA<InvalidServerAddress>().having(
            (e) => e.problem,
            'problem',
            problem,
          ),
        );
        expect(api.requests, isEmpty);
        expect(server.state, isA<NoServer>());
      });
    }

    test('http to this machine is a matter of the build', () async {
      api.json(ApiOperation.getAuthMethods, authMethodsJson());
      final debug = repository();
      final release = repository(release: true);

      expect(await debug.choose('http://localhost:8080'), isA<Ok<Uri>>());
      expect(
        errorOf(await release.choose('http://localhost:8080')),
        isA<InvalidServerAddress>(),
      );
    });

    group('an address where no garrison server answers is not chosen:', () {
      for (final (name, answer) in <(String, void Function(FakeApi))>[
        (
          'nothing answers',
          (api) => api.unreachable(ApiOperation.getAuthMethods),
        ),
        (
          'a web page answers',
          (api) => api.on(
            ApiOperation.getAuthMethods,
            (_) => http.Response('<html>It works!</html>', 200),
          ),
        ),
        (
          'other JSON answers',
          (api) => api.json(ApiOperation.getAuthMethods, {'status': 'ok'}),
        ),
        (
          'a redirect answers',
          (api) => api.on(
            ApiOperation.getAuthMethods,
            (_) => http.Response(
              '',
              301,
              headers: {'location': 'https://elsewhere.example.com'},
            ),
          ),
        ),
        (
          'nothing is found there',
          (api) => api.on(
            ApiOperation.getAuthMethods,
            (_) => http.Response('Not Found', 404),
          ),
        ),
        (
          'the server fails',
          (api) =>
              api.problem(ApiOperation.getAuthMethods, 500, ErrorCode.internal),
        ),
      ]) {
        test(name, () async {
          answer(api);
          tokens.token = 'session-token';
          preferences.values['garrison.server'] = 'https://before.example.com';
          final server = repository();
          await server.load();
          var notified = 0;
          server.addListener(() => notified++);

          final error = errorOf(await server.choose('garrison.example.com'));

          expect(error, isA<NoServerAnswers>());
          expect(api.requests, hasLength(1));
          // Everything stays as it was.
          expect(server.state, chosen('https://before.example.com'));
          expect(notified, 0);
          expect(tokens.token, 'session-token');
          expect(preferences.values, {
            'garrison.server': 'https://before.example.com',
          });
        });
      }

      test('the answer takes too long', () async {
        api.on(
          ApiOperation.getAuthMethods,
          (_) => Completer<http.Response>().future,
        );
        final slowRequests = SlowRequestTracker();
        addTearDown(slowRequests.dispose);
        final server = ServerRepository(
          api: ApiClient(
            httpClient: api.client,
            tokens: tokens,
            tracer: Tracer(),
            slowRequests: slowRequests,
            timeout: const Duration(milliseconds: 20),
          ),
          store: ServerStore(preferences: preferences),
          tokens: tokens,
          release: false,
        );
        await server.load();

        final error = errorOf(await server.choose('garrison.example.com'));

        expect(error, isA<NoServerAnswers>());
        expect(server.state, isA<NoServer>());
      });
    });
  });

  group('forgetting', () {
    test('the server, its stored address and the token are gone', () async {
      preferences.values.addAll({
        'garrison.server': 'https://garrison.example.com',
        'garrison.theme': 'dark',
      });
      tokens.token = 'session-token';
      final server = repository();
      await server.load();
      String? tokenWhenForgotten = 'unset';
      server.addListener(() => tokenWhenForgotten = tokens.token);

      await server.forget();

      expect(server.state, isA<NoServer>());
      expect(server.url, isNull);
      expect(preferences.values, {'garrison.theme': 'dark'});
      // Gone before anybody hears of the change.
      expect(tokenWhenForgotten, isNull);
    });

    test('the server of the build comes back at the next start only', () async {
      final server = repository(preset: 'https://built-in.example.com');
      await server.load();

      await server.forget();
      expect(server.state, isA<NoServer>());

      final restarted = repository(preset: 'https://built-in.example.com');
      await restarted.load();
      expect(restarted.state, chosen('https://built-in.example.com'));
    });
  });

  group('on the web', () {
    test('the server is known from the start and nothing is read', () async {
      preferences.values['garrison.server'] = 'https://stored.example.com';
      final server = repository(fixed: 'https://app.example.com');
      var notified = 0;
      server.addListener(() => notified++);

      expect(server.state, chosen('https://app.example.com'));
      expect(server.canChoose, isFalse);

      await server.load();

      expect(server.state, chosen('https://app.example.com'));
      expect(notified, 0);
    });

    test('nobody chooses another server, or none', () async {
      api.json(ApiOperation.getAuthMethods, authMethodsJson());
      final server = repository(fixed: 'https://app.example.com');

      final error = errorOf(await server.choose('https://other.example.com'));
      await server.forget();

      expect(error, isA<NoServerAnswers>());
      expect(server.state, chosen('https://app.example.com'));
      expect(api.requests, isEmpty);
      expect(preferences.values, isEmpty);
    });
  });
}

/// Preferences that fail with an error no store is known to throw.
final class _BrokenPreferences implements PreferencesStore {
  @override
  Future<String?> read(String key) async => throw StateError('a bug');

  @override
  Future<void> write(String key, String value) async {}

  @override
  Future<void> remove(String key) async {}
}
