import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/repositories/server_repository.dart';
import 'package:garrison/data/repositories/session_repository.dart';
import 'package:garrison/data/services/api/api_client.dart';
import 'package:garrison/data/services/api/api_error.dart';
import 'package:garrison/data/services/api/api_models.g.dart'
    show ApiOperation, SessionMode;
import 'package:garrison/data/services/api/slow_requests.dart';
import 'package:garrison/data/services/server_store.dart';
import 'package:garrison/data/services/single_sign_on.dart';
import 'package:garrison/data/services/telemetry/tracer.dart';
import 'package:garrison/domain/models/auth_methods.dart';
import 'package:garrison/domain/models/session_state.dart';
import 'package:garrison/domain/models/user.dart';
import 'package:garrison/utils/result.dart';
import 'package:http/http.dart' as http;

import '../../../testing/fake_api.dart';
import '../../../testing/fakes.dart';

void main() {
  late FakeApi api;
  late FakeTokenStore tokens;
  late FakePreferencesStore preferences;
  late ScriptedSingleSignOn singleSignOn;

  /// The server of the last [repository].
  late ServerRepository server;

  /// With [serverKnown] the server is `https://api.test` from the start, as on the
  /// web. Without, it is what [server] reads from [preferences] or is told to choose.
  SessionRepository repository({
    SessionMode mode = SessionMode.token,
    bool serverKnown = true,
  }) {
    final slowRequests = SlowRequestTracker();
    addTearDown(slowRequests.dispose);
    final apiClient = ApiClient(
      httpClient: api.client,
      tokens: tokens,
      tracer: Tracer(),
      slowRequests: slowRequests,
      retryDelays: const [],
    );
    server = ServerRepository(
      api: apiClient,
      store: ServerStore(preferences: preferences),
      tokens: tokens,
      fixed: serverKnown ? Uri.parse('https://api.test') : null,
      release: false,
    );
    return SessionRepository(
      api: apiClient,
      server: server,
      tokens: tokens,
      singleSignOn: singleSignOn,
      mode: mode,
    );
  }

  setUp(() {
    api = FakeApi();
    tokens = FakeTokenStore();
    preferences = FakePreferencesStore();
    singleSignOn = ScriptedSingleSignOn();
  });

  ApiError errorOf(Result<Object?> result) => switch (result) {
    Failure(error: final ApiError error) => error,
    _ => fail('expected a failure with an ApiError, got $result'),
  };

  group('restore', () {
    test('a failure nobody expected still ends the loading state', () async {
      api.on(ApiOperation.getMe, (_) => throw const FormatException('a bug'));
      final session = repository();

      // It is thrown on, so the uncaught-error handlers report it.
      await expectLater(session.restore(), throwsFormatException);

      expect(
        session.state,
        isA<SessionUnknown>().having(
          (state) => state.error,
          'error',
          isFormatException,
        ),
      );
    });

    test('a valid session gives the signed-in user', () async {
      api.signedIn(aliceJson);
      final session = repository();
      final states = <SessionState>[];
      session.addListener(() => states.add(session.state));
      expect(session.state, isA<SessionLoading>());

      await session.restore();

      expect(states, [isA<SignedIn>()]);
      expect(
        (session.state as SignedIn).user,
        const User(
          id: '7c9e6679-7425-40de-944b-e07fc1f90ae7',
          displayName: 'Alice Example',
          role: UserRole.user,
          diagnostics: UserDiagnostics(isAvailable: false, isOptedIn: false),
        ),
      );
    });

    test('no session means signed out', () async {
      api.signedOut();
      final session = repository();

      await session.restore();

      expect(session.state, isA<SignedOut>());
    });

    test('a server that cannot say leaves the session unknown', () async {
      api.unreachable(ApiOperation.getMe);
      final session = repository();

      await session.restore();

      expect(
        session.state,
        isA<SessionUnknown>().having(
          (state) => (state.error as ApiError).isOffline,
          'offline',
          isTrue,
        ),
      );
    });
  });

  group('the server', () {
    List<String> hostsAsked(ApiOperation operation) => [
      for (final request in api.requestsTo(operation)) request.url.host,
    ];

    test('while none is chosen nobody is asked who is signed in', () async {
      api.signedIn();
      final session = repository(serverKnown: false);
      var notified = 0;
      session.addListener(() => notified++);

      // Not read yet, then read: there is none.
      await session.restore();
      await server.load();
      await session.restore();
      await pumpEventQueue();

      expect(api.requests, isEmpty);
      expect(session.state, isA<SessionLoading>());
      expect(notified, 0);
    });

    test('once one is known the session is restored without being '
        'asked', () async {
      api.signedIn(aliceJson);
      tokens.token = 'session-token';
      preferences.values['garrison.server'] = 'https://garrison.example.com';
      final session = repository(serverKnown: false);

      await server.load();
      await pumpEventQueue();

      expect(session.state, isA<SignedIn>());
      final request = api.requests.single;
      expect('${request.url}', 'https://garrison.example.com/v1/me');
      expect(request.headers['authorization'], 'Bearer session-token');
    });

    test('another one starts the session over: nothing of the one before is '
        'remembered', () async {
      api
        ..signedIn()
        ..json(ApiOperation.getAuthMethods, authMethodsJson());
      tokens.token = 'token-of-the-first';
      preferences.values['garrison.server'] = 'https://first.example.com';
      final session = repository(serverKnown: false);
      await server.load();
      await pumpEventQueue();
      expect(await session.authMethods(), isA<Ok<AuthMethods>>());
      expect(session.state, isA<SignedIn>());
      final states = <SessionState>[];
      session.addListener(() => states.add(session.state));

      await server.forget();

      // Nobody is asked while there is no server.
      expect(states, [isA<SessionLoading>()]);
      expect(hostsAsked(ApiOperation.getMe), ['first.example.com']);

      api.signedOut(singleSignOn: false);
      expect(await server.choose('second.example.com'), isA<Ok<Uri>>());
      await pumpEventQueue();

      expect(states, [isA<SessionLoading>(), isA<SignedOut>()]);
      expect(hostsAsked(ApiOperation.getMe), [
        'first.example.com',
        'second.example.com',
      ]);
      // The first server's token went nowhere else.
      expect(
        api.requestsTo(ApiOperation.getMe).last.headers,
        isNot(contains('authorization')),
      );
      // The sign-in methods are the new server's, asked again.
      expect(
        await session.authMethods(),
        isA<Ok<AuthMethods>>().having(
          (ok) => ok.value.hasSingleSignOn,
          'hasSingleSignOn',
          isFalse,
        ),
      );
      expect(hostsAsked(ApiOperation.getAuthMethods), [
        'first.example.com',
        // The check of the address, then the session's own question.
        'second.example.com',
        'second.example.com',
      ]);
    });

    test('a failed single sign-on is forgotten with its server', () async {
      api.signedOut();
      preferences.values['garrison.server'] = 'https://first.example.com';
      final session = repository(serverKnown: false);
      await server.load();
      await pumpEventQueue();
      singleSignOn.answer(const SingleSignOnRefused(ErrorCode.forbidden));
      await pumpEventQueue();
      expect(session.singleSignOnError, isNotNull);

      await server.forget();

      expect(session.singleSignOnError, isNull);
      expect(session.state, isA<SessionLoading>());
    });

    test('an answer about who is signed in that comes after the server changed '
        'says nothing', () async {
      final answer = Completer<http.Response>();
      api.on(ApiOperation.getMe, (_) => answer.future);
      tokens.token = 'token-of-the-first';
      preferences.values['garrison.server'] = 'https://first.example.com';
      final session = repository(serverKnown: false);
      await server.load();
      await pumpEventQueue();
      expect(api.requestsTo(ApiOperation.getMe), hasLength(1));

      await server.forget();
      answer.complete(jsonResponse(adminJson));
      await pumpEventQueue();

      expect(session.state, isA<SessionLoading>());
    });

    test('a sign-in that is answered after the server changed starts no '
        'session and keeps no token', () async {
      final answer = Completer<http.Response>();
      api
        ..signedOut()
        ..on(ApiOperation.login, (_) => answer.future);
      preferences.values['garrison.server'] = 'https://first.example.com';
      final session = repository(serverKnown: false);
      await server.load();
      await pumpEventQueue();

      final signIn = session.signInWithPassword(
        username: 'admin',
        password: 'x',
      );
      await pumpEventQueue();
      await server.forget();
      answer.complete(jsonResponse(sessionJson(token: 'token-of-the-first')));

      expect(errorOf(await signIn).isOffline, isTrue);
      expect(tokens.token, isNull);
      expect(session.state, isA<SessionLoading>());
    });

    test('a disposed repository stops following the server', () async {
      api
        ..signedIn()
        ..json(ApiOperation.getAuthMethods, authMethodsJson());
      final session = repository(serverKnown: false)..dispose();

      await server.load();
      expect(await server.choose('garrison.example.com'), isA<Ok<Uri>>());
      await pumpEventQueue();

      expect(api.requestsTo(ApiOperation.getMe), isEmpty);
      expect(session.state, isA<SessionLoading>());
    });
  });

  group('sign-in methods', () {
    test('they are asked once, then remembered', () async {
      api.json(
        ApiOperation.getAuthMethods,
        authMethodsJson(singleSignOn: false),
      );
      final session = repository();

      final first = await session.authMethods();
      final second = await session.authMethods();

      expect(
        first,
        isA<Ok<AuthMethods>>()
            .having((ok) => ok.value.hasPassword, 'hasPassword', isTrue)
            .having(
              (ok) => ok.value.hasSingleSignOn,
              'hasSingleSignOn',
              isFalse,
            ),
      );
      expect(second, isA<Ok<AuthMethods>>());
      expect(api.requests, hasLength(1));
    });

    test('a failure is not remembered', () async {
      api.problem(ApiOperation.getAuthMethods, 429, ErrorCode.rateLimited);
      final session = repository();

      expect(errorOf(await session.authMethods()).code, ErrorCode.rateLimited);
      api.json(ApiOperation.getAuthMethods, authMethodsJson());
      expect(await session.authMethods(), isA<Ok<AuthMethods>>());
    });
  });

  group('password sign-in', () {
    test('token mode stores the token and publishes the user', () async {
      api.json(ApiOperation.login, sessionJson(token: 'session-token'));
      final session = repository();

      final result = await session.signInWithPassword(
        username: 'admin',
        password: 'correct horse',
      );

      expect(result, isA<Ok<User>>());
      expect(session.state, isA<SignedIn>());
      expect(tokens.token, 'session-token');
      expect(jsonDecode(api.requests.single.body), {
        'username': 'admin',
        'password': 'correct horse',
        'sessionMode': 'token',
      });
    });

    test('cookie mode stores nothing: the browser holds the cookie', () async {
      api.json(ApiOperation.login, sessionJson());
      final session = repository(mode: SessionMode.cookie);

      await session
          .signInWithPassword(username: 'admin', password: 'x')
          .whenSent;

      expect(session.state, isA<SignedIn>());
      expect(tokens.token, isNull);
      expect(
        (jsonDecode(api.requests.single.body) as Map)['sessionMode'],
        'cookie',
      );
    });

    test('wrong credentials leave the session as it was', () async {
      api.problem(ApiOperation.login, 401, ErrorCode.invalidCredentials);
      final session = repository();

      final result = await session.signInWithPassword(
        username: 'admin',
        password: 'wrong',
      );

      expect(errorOf(result).code, ErrorCode.invalidCredentials);
      expect(session.state, isA<SessionLoading>());
      expect(tokens.token, isNull);
    });

    test('token mode without a token in the answer is an error', () async {
      api.json(ApiOperation.login, sessionJson());
      final session = repository();

      final result = await session.signInWithPassword(
        username: 'admin',
        password: 'x',
      );

      expect(errorOf(result).code, ErrorCode.internal);
      expect(session.state, isNot(isA<SignedIn>()));
    });
  });

  group('single sign-on', () {
    test('starting opens the provider and waits for nothing', () async {
      final session = repository();

      expect(await session.startSingleSignOn(), isA<Ok<void>>());

      expect(singleSignOn.starts, 1);
      expect(api.requests, isEmpty);
      expect(session.state, isA<SessionLoading>());
      expect(session.singleSignOnError, isNull);
    });

    test('a provider page that cannot open is a failure', () async {
      singleSignOn.opens = false;

      final result = await repository().startSingleSignOn();

      expect(errorOf(result).code, ErrorCode.oidcFailed);
    });

    test('the code is traded for a session with the verifier', () async {
      api.json(
        ApiOperation.exchangeSession,
        sessionJson(user: aliceJson, token: 'sso-token'),
      );
      final session = repository();

      singleSignOn.answer(
        const SingleSignOnCode('one-time-code-0001', 'the-verifier'),
      );
      await pumpEventQueue();

      expect(
        session.state,
        isA<SignedIn>().having(
          (state) => state.user.displayName,
          'displayName',
          'Alice Example',
        ),
      );
      expect(tokens.token, 'sso-token');
      expect(session.singleSignOnError, isNull);
      expect(jsonDecode(api.requests.single.body), {
        'code': 'one-time-code-0001',
        'codeVerifier': 'the-verifier',
      });
    });

    test('an expired code is an error the screen can show', () async {
      api.problem(ApiOperation.exchangeSession, 400, ErrorCode.invalidCode);
      final session = repository();
      var notified = 0;
      session.addListener(() => notified++);

      singleSignOn.answer(const SingleSignOnCode('code', 'verifier'));
      await pumpEventQueue();

      expect(
        session.singleSignOnError,
        isA<ApiError>().having((e) => e.code, 'code', ErrorCode.invalidCode),
      );
      expect(session.state, isNot(isA<SignedIn>()));
      expect(notified, 1);
    });

    test(
      'a refusal keeps "forbidden" and turns the rest into oidc_failed',
      () async {
        final session = repository();
        ErrorCode? code() => switch (session.singleSignOnError) {
          ApiError(:final code) => code,
          _ => null,
        };

        singleSignOn.answer(const SingleSignOnRefused(ErrorCode.forbidden));
        await pumpEventQueue();
        expect(code(), ErrorCode.forbidden);

        singleSignOn.answer(const SingleSignOnRefused(ErrorCode.oidcFailed));
        await pumpEventQueue();
        expect(code(), ErrorCode.oidcFailed);
        expect(api.requests, isEmpty);
      },
    );

    test('a new attempt forgets the error of the last one', () async {
      final session = repository();
      singleSignOn.answer(const SingleSignOnRefused(ErrorCode.forbidden));
      await pumpEventQueue();
      expect(session.singleSignOnError, isNotNull);

      expect(await session.startSingleSignOn(), isA<Ok<void>>());

      expect(session.singleSignOnError, isNull);
    });

    test(
      'an answer that arrives after another sign-in changes nothing',
      () async {
        api.json(ApiOperation.login, sessionJson(token: 'password-token'));
        final session = repository();
        expect(
          await session.signInWithPassword(username: 'admin', password: 'x'),
          isA<Ok<User>>(),
        );

        singleSignOn
          ..answer(const SingleSignOnCode('late-code', 'verifier'))
          ..answer(const SingleSignOnRefused(ErrorCode.forbidden));
        await pumpEventQueue();

        expect(api.requestsTo(ApiOperation.exchangeSession), isEmpty);
        expect(tokens.token, 'password-token');
        expect(session.singleSignOnError, isNull);
      },
    );

    test('where the platform cannot finish it, it is not offered', () async {
      api.json(ApiOperation.getAuthMethods, authMethodsJson());
      singleSignOn.isAvailable = false;

      expect(
        await repository().authMethods(),
        isA<Ok<AuthMethods>>()
            .having(
              (ok) => ok.value.hasSingleSignOn,
              'hasSingleSignOn',
              isFalse,
            )
            .having((ok) => ok.value.hasPassword, 'hasPassword', isTrue),
      );
    });

    test('a disposed repository stops listening for answers', () {
      final session = repository();
      expect(singleSignOn.hasListener, isTrue);

      session.dispose();

      expect(singleSignOn.hasListener, isFalse);
      expect(singleSignOn.disposed, isTrue);
    });
  });

  group('sign-out', () {
    Future<SessionRepository> signedIn() async {
      api.json(ApiOperation.login, sessionJson(token: 'session-token'));
      final session = repository();
      await session
          .signInWithPassword(username: 'admin', password: 'x')
          .whenSent;
      return session;
    }

    test('the session ends on the server and on the device', () async {
      final session = await signedIn();
      api.on(ApiOperation.logout, (_) => jsonResponse(null, status: 204));

      final result = await session.signOut();

      expect(result, isA<Ok<void>>());
      expect(session.state, isA<SignedOut>());
      expect(tokens.token, isNull);
      expect(
        api.requestsTo(ApiOperation.logout).single.headers['authorization'],
        'Bearer session-token',
      );
    });

    test(
      'a session the server already ended still ends on the device',
      () async {
        final session = await signedIn();
        api.problem(ApiOperation.logout, 401, ErrorCode.unauthenticated);

        expect(await session.signOut(), isA<Ok<void>>());
        expect(session.state, isA<SignedOut>());
        expect(tokens.token, isNull);
      },
    );

    test('a server that fails keeps the session', () async {
      final session = await signedIn();
      api.problem(ApiOperation.logout, 500, ErrorCode.internal);

      final result = await session.signOut();

      expect(errorOf(result).code, ErrorCode.internal);
      expect(session.state, isA<SignedIn>());
      expect(tokens.token, 'session-token');
    });
  });

  group('diagnostics', () {
    UserDiagnostics? diagnosticsOf(SessionRepository session) =>
        switch (session.state) {
          SignedIn(:final user) => user.diagnostics,
          _ => null,
        };

    Future<SessionRepository> signedIn({bool optIn = false}) async {
      api.json(
        ApiOperation.login,
        sessionJson(
          user: withDiagnostics(adminJson, optIn: optIn),
          token: 'session-token',
        ),
      );
      final session = repository();
      await session
          .signInWithPassword(username: 'admin', password: 'x')
          .whenSent;
      return session;
    }

    test('the server says whether it relays them and what the person '
        'chose', () async {
      api.signedIn(withDiagnostics(aliceJson, optIn: true));
      final session = repository();

      await session.restore();

      expect(
        diagnosticsOf(session),
        const UserDiagnostics(isAvailable: true, isOptedIn: true),
      );
    });

    for (final optIn in [true, false]) {
      test('choosing ${optIn ? 'to send' : 'not to send'} them tells the '
          'server and publishes the person it answers', () async {
        final session = await signedIn(optIn: !optIn);
        api.json(
          ApiOperation.updateMe,
          withDiagnostics(adminJson, optIn: optIn),
        );
        var notified = 0;
        session.addListener(() => notified++);

        final result = await session.setDiagnosticsOptIn(optIn: optIn);

        expect(result, isA<Ok<User>>());
        expect(
          diagnosticsOf(session),
          UserDiagnostics(isAvailable: true, isOptedIn: optIn),
        );
        expect(notified, 1);
        final request = api.requestsTo(ApiOperation.updateMe).single;
        expect(request.method, 'PATCH');
        expect(request.headers['authorization'], 'Bearer session-token');
        expect(jsonDecode(request.body), {'diagnosticsOptIn': optIn});
      });
    }

    test('a server that fails leaves the choice as it was', () async {
      final session = await signedIn();
      api.problem(ApiOperation.updateMe, 500, ErrorCode.internal);
      var notified = 0;
      session.addListener(() => notified++);

      final result = await session.setDiagnosticsOptIn(optIn: true);

      expect(errorOf(result).code, ErrorCode.internal);
      expect(
        diagnosticsOf(session),
        const UserDiagnostics(isAvailable: true, isOptedIn: false),
      );
      expect(notified, 0);
    });

    test('a session the server no longer accepts ends', () async {
      final session = await signedIn();
      api.problem(ApiOperation.updateMe, 401, ErrorCode.unauthenticated);

      final result = await session.setDiagnosticsOptIn(optIn: true);

      expect(errorOf(result).code, ErrorCode.unauthenticated);
      expect(session.state, isA<SignedOut>());
      expect(tokens.token, isNull);
    });

    test('an answer that comes after signing out publishes nobody', () async {
      final session = await signedIn();
      final answer = Completer<http.Response>();
      api
        ..on(ApiOperation.updateMe, (_) => answer.future)
        ..on(ApiOperation.logout, (_) => jsonResponse(null, status: 204));

      final change = session.setDiagnosticsOptIn(optIn: true);
      await pumpEventQueue();
      expect(await session.signOut(), isA<Ok<void>>());
      answer.complete(jsonResponse(withDiagnostics(adminJson, optIn: true)));
      await change;

      expect(session.state, isA<SignedOut>());
    });
  });

  test('a session the server refuses later signs the device out', () async {
    api.json(ApiOperation.login, sessionJson(token: 'session-token'));
    final session = repository();
    await session.signInWithPassword(username: 'admin', password: 'x').whenSent;
    api.problem(ApiOperation.getMe, 401, ErrorCode.unauthenticated);

    await session.restore();

    expect(session.state, isA<SignedOut>());
    expect(tokens.token, isNull);
  });
}
