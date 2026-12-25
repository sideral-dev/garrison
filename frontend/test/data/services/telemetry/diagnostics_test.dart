import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/repositories/server_repository.dart';
import 'package:garrison/data/repositories/session_repository.dart';
import 'package:garrison/data/services/api/api_client.dart';
import 'package:garrison/data/services/api/api_error.dart';
import 'package:garrison/data/services/api/api_models.g.dart'
    show ApiOperation, SessionMode;
import 'package:garrison/data/services/api/slow_requests.dart';
import 'package:garrison/data/services/server_store.dart';
import 'package:garrison/data/services/telemetry/diagnostics.dart';
import 'package:garrison/data/services/telemetry/tracer.dart';
import 'package:garrison/domain/models/session_state.dart';
import 'package:garrison/domain/models/user.dart';
import 'package:garrison/utils/result.dart';

import '../../../../testing/fake_api.dart';
import '../../../../testing/fakes.dart';

void main() {
  User user({required bool available, required bool optIn}) => User(
    id: '0b0e7a1c-7d5a-4f6e-9c0a-3f1d2b4c5e6f',
    displayName: 'admin',
    role: UserRole.admin,
    diagnostics: UserDiagnostics(isAvailable: available, isOptedIn: optIn),
  );

  group('the gate is open only for a signed-in person who agreed, on a server '
      'that relays', () {
    for (final (name, state, open) in <(String, SessionState, bool)>[
      ('nobody is known yet', const SessionLoading(), false),
      ('nobody is signed in', const SignedOut(), false),
      (
        'the server could not say',
        const SessionUnknown(ApiError.network()),
        false,
      ),
      (
        'signed in, agreed, relayed',
        SignedIn(user(available: true, optIn: true)),
        true,
      ),
      (
        'signed in, not agreed',
        SignedIn(user(available: true, optIn: false)),
        false,
      ),
      (
        // An agreement left from when the server did relay.
        'signed in, agreed, not relayed',
        SignedIn(user(available: false, optIn: true)),
        false,
      ),
      (
        'signed in, neither',
        SignedIn(user(available: false, optIn: false)),
        false,
      ),
    ]) {
      test(name, () {
        final session = ValueNotifier<SessionState>(state);
        final gate = Diagnostics(session: session, state: () => session.value);

        expect(gate.isOpen, open);
      });
    }
  });

  test('listeners hear of each opening and closing, and of nothing else', () {
    final session = ValueNotifier<SessionState>(const SessionLoading());
    final gate = Diagnostics(session: session, state: () => session.value);
    final heard = <bool>[];
    gate.addListener(() => heard.add(gate.isOpen));

    session
      ..value = const SignedOut()
      ..value = SignedIn(user(available: true, optIn: false))
      ..value = SignedIn(user(available: true, optIn: true))
      // The same person again, as after asking the server once more.
      ..value = SignedIn(user(available: true, optIn: true))
      ..value = const SignedOut()
      ..value = const SessionLoading();

    expect(heard, [true, false]);
  });

  test('a disposed gate stops following the session', () {
    final session = ValueNotifier<SessionState>(const SignedOut());
    final gate = Diagnostics(session: session, state: () => session.value)
      ..dispose();

    session.value = SignedIn(user(available: true, optIn: true));

    expect(gate.isOpen, isFalse);
  });

  // The gate on the real session, as the app wires it.
  group('with the session', () {
    late FakeApi api;
    late FakeTokenStore tokens;
    late ServerRepository server;
    late SessionRepository session;
    late Diagnostics gate;
    late List<bool> heard;

    setUp(() {
      api = FakeApi()..json(ApiOperation.getAuthMethods, authMethodsJson());
      tokens = FakeTokenStore();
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
        store: ServerStore(preferences: FakePreferencesStore()),
        tokens: tokens,
        preset: Uri.parse('https://api.test'),
        release: false,
      );
      session = SessionRepository(
        api: apiClient,
        server: server,
        tokens: tokens,
        singleSignOn: ScriptedSingleSignOn(),
        mode: SessionMode.token,
      );
      gate = Diagnostics(session: session, state: () => session.state);
      heard = [];
      gate.addListener(() => heard.add(gate.isOpen));
    });

    // Starts the app with optIn stored on the server for the signed-in person.
    Future<void> start({required bool optIn}) async {
      api.signedIn(withDiagnostics(adminJson, optIn: optIn));
      tokens.token = 'session-token';
      await server.load();
      await pumpEventQueue();
      expect(session.state, isA<SignedIn>());
    }

    test('signing in as somebody who agreed opens it', () async {
      api
        ..signedOut()
        ..json(
          ApiOperation.login,
          sessionJson(
            user: withDiagnostics(adminJson, optIn: true),
            token: 'session-token',
          ),
        );
      await server.load();
      await pumpEventQueue();
      expect(gate.isOpen, isFalse);

      await session
          .signInWithPassword(username: 'admin', password: 'x')
          .whenSent;

      expect(heard, [true]);
    });

    test('a stored session of somebody who agreed opens it at start', () async {
      await start(optIn: true);

      expect(heard, [true]);
    });

    test('signing in as somebody who did not agree leaves it closed', () async {
      await start(optIn: false);

      expect(gate.isOpen, isFalse);
      expect(heard, isEmpty);
    });

    test('agreeing opens it, withdrawing closes it', () async {
      await start(optIn: false);

      api.json(ApiOperation.updateMe, withDiagnostics(adminJson, optIn: true));
      expect(await session.setDiagnosticsOptIn(optIn: true), isA<Ok<User>>());
      expect(heard, [true]);

      api.json(ApiOperation.updateMe, withDiagnostics(adminJson, optIn: false));
      expect(await session.setDiagnosticsOptIn(optIn: false), isA<Ok<User>>());
      expect(heard, [true, false]);
    });

    test('an agreement the server did not take leaves it closed', () async {
      await start(optIn: false);
      api.problem(ApiOperation.updateMe, 500, ErrorCode.internal);

      expect(
        await session.setDiagnosticsOptIn(optIn: true),
        isA<Failure<User>>(),
      );

      expect(gate.isOpen, isFalse);
    });

    test('signing out closes it', () async {
      await start(optIn: true);
      api.on(ApiOperation.logout, (_) => jsonResponse(null, status: 204));

      expect(await session.signOut(), isA<Ok<void>>());

      expect(heard, [true, false]);
    });

    test('a session the server ends closes it', () async {
      await start(optIn: true);
      // Any request that needs the session can be the one that is refused.
      api.problem(ApiOperation.updateMe, 401, ErrorCode.unauthenticated);

      expect(
        await session.setDiagnosticsOptIn(optIn: true),
        isA<Failure<User>>(),
      );

      expect(session.state, isA<SignedOut>());
      expect(heard, [true, false]);
    });

    test('forgetting the server closes it', () async {
      await start(optIn: true);

      await server.forget();

      expect(heard, [true, false]);
    });

    test('another server closes it until somebody who agreed signs in '
        'there', () async {
      await start(optIn: true);
      await server.forget();

      api.signedOut();
      expect(await server.choose('other.example.com'), isA<Ok<Uri>>());
      await pumpEventQueue();

      expect(session.state, isA<SignedOut>());
      expect(heard, [true, false]);
    });

    test(
      'a server that cannot say who is signed in leaves it closed',
      () async {
        await start(optIn: true);
        api.unreachable(ApiOperation.getMe);

        await session.restore();

        expect(session.state, isA<SessionUnknown>());
        expect(heard, [true, false]);
      },
    );
  });
}
