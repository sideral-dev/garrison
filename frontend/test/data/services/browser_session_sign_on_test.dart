import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/data/services/browser_session_sign_on.dart';
import 'package:garrison/data/services/pkce.dart';
import 'package:garrison/data/services/single_sign_on.dart';

import '../../../testing/fakes.dart';

/// The browser session of Android, iOS and macOS, against a stand-in for the platform
/// side of `flutter_web_auth_2`: the package's own Dart code runs.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeWebAuth platform;
  late List<SingleSignOnResult> answers;
  Uri? server;

  BrowserSessionSingleSignOn signOn({String? scheme}) {
    final signOn = BrowserSessionSingleSignOn(
      server: () => server,
      scheme: scheme ?? BrowserSessionSingleSignOn.defaultScheme,
      random: Random(7),
    );
    signOn.results.listen(answers.add);
    addTearDown(signOn.dispose);
    return signOn;
  }

  setUp(() {
    platform = FakeWebAuth()..install();
    answers = [];
    server = Uri.parse('https://api.test/base');
  });

  test('the session opens the server with a PKCE challenge, and comes back by '
      'the app\'s own scheme', () async {
    final session = signOn();

    expect(await session.start(), isTrue);
    expect(session.isAvailable, isTrue);

    final call = platform.calls.single;
    expect(call.url.origin, 'https://api.test');
    expect(call.url.path, '/base/v1/auth/oidc/start');
    expect(call.url.queryParameters.keys, ['sessionMode', 'codeChallenge']);
    expect(call.url.queryParameters['sessionMode'], 'token');
    expect(
      call.url.queryParameters['codeChallenge'],
      matches(RegExp(r'^[A-Za-z0-9_-]{43}$')),
    );
    expect(call.callbackUrlScheme, 'dev.sideral.garrison');
  });

  test('a custom callback scheme is used and answers on another scheme are '
      'refused', () async {
    final session = signOn(scheme: 'com.acme.garrison');

    expect(await session.start(), isTrue);
    expect(platform.calls.single.callbackUrlScheme, 'com.acme.garrison');

    platform.answer('dev.sideral.garrison:/auth/callback?code=wrong-scheme');
    await pumpEventQueue();
    expect(
      answers.single,
      isA<SingleSignOnRefused>().having(
        (r) => r.code,
        'code',
        ErrorCode.oidcFailed,
      ),
    );

    answers.clear();
    expect(await session.start(), isTrue);
    platform.answer(
      'com.acme.garrison:/auth/callback?code=custom-code',
      call: 1,
    );
    await pumpEventQueue();
    expect(
      answers.single,
      isA<SingleSignOnCode>().having((a) => a.code, 'code', 'custom-code'),
    );
  });

  test('the page is never shown by a view inside the app, and the browser\'s '
      'own session is used', () async {
    await signOn().start();

    final options = platform.calls.single.options;
    // Linux and Windows, where the package's default is a web view.
    expect(options['useWebview'], isFalse);
    // Android: an Auth Tab where the browser has one.
    expect(options['preferAuthTabs'], isTrue);
    expect(options['customTabsPackageOrder'], isNull);
    expect(options['preferEphemeral'], isFalse);
    // Android: coming back without an answer ends the attempt.
    expect(options['cancelOnResume'], isTrue);
    // No https callback: nothing of the web is claimed.
    expect(options['httpsHost'], isNull);
    expect(options['httpsPath'], isNull);
  });

  test('starting waits for nobody: the person may never come back', () async {
    expect(await signOn().start(), isTrue);
    await pumpEventQueue();

    expect(answers, isEmpty);
  });

  test('the answer gives the code and the verifier of this attempt', () async {
    await signOn().start();

    platform.answer('dev.sideral.garrison:/auth/callback?code=one-time-code');
    await pumpEventQueue();

    final answer = answers.single;
    expect(
      answer,
      isA<SingleSignOnCode>().having((a) => a.code, 'code', 'one-time-code'),
    );
    // The verifier belongs to the challenge the server was given.
    expect(
      Pkce.challengeOf((answer as SingleSignOnCode).verifier),
      platform.calls.single.url.queryParameters['codeChallenge'],
    );
  });

  test('an answer with an error is a refusal', () async {
    await signOn().start();

    platform.answer('dev.sideral.garrison:/auth/callback?error=forbidden');
    await pumpEventQueue();

    expect(
      answers.single,
      isA<SingleSignOnRefused>().having(
        (r) => r.code,
        'code',
        ErrorCode.forbidden,
      ),
    );
  });

  for (final (name, link) in [
    ('neither code nor error', 'dev.sideral.garrison:/auth/callback?code='),
    ('no query at all', 'dev.sideral.garrison:/auth/callback'),
    ('another path', 'dev.sideral.garrison:/auth/other?code=c'),
    (
      'a path below the callback',
      'dev.sideral.garrison:/auth/callback/x?code=c',
    ),
    ('a host', 'dev.sideral.garrison://auth/callback?code=c'),
    ('a host and the path', 'dev.sideral.garrison://evil/auth/callback?code=c'),
    ('another scheme', 'garrison://auth/callback?code=c'),
    ('a web address', 'https://api.test/auth/callback?code=c'),
    ('the old scheme with the new path', 'garrison:/auth/callback?code=c'),
    ('nothing', ''),
    ('no address', 'not a link at all'),
  ]) {
    test('an answer with $name carries no code: the attempt failed', () async {
      await signOn().start();

      platform.answer(link);
      await pumpEventQueue();

      expect(
        answers.single,
        isA<SingleSignOnRefused>().having(
          (r) => r.code,
          'code',
          ErrorCode.oidcFailed,
        ),
      );
    });
  }

  test('a person who closes the browser ends the attempt, and nothing is '
      'said', () async {
    final session = signOn();
    await session.start();

    platform.close();
    await pumpEventQueue();
    expect(answers, isEmpty);

    // They can simply try again.
    expect(await session.start(), isTrue);
    platform.answer('dev.sideral.garrison:/auth/callback?code=second-try');
    await pumpEventQueue();
    expect(answers.single, isA<SingleSignOnCode>());
  });

  for (final code in [
    'NO_BROWSER',
    'SECURITY_EXCEPTION',
    'AUTH_TAB_VERIFICATION_FAILED',
    'CANNOT_RESTORE',
    'EUNKNOWN',
    'ACQUIRE_ROOT_VIEW_CONTROLLER_FAILED',
  ]) {
    test(
      'a session the platform ends with $code is a failed attempt',
      () async {
        await signOn().start();

        platform.fail(code);
        await pumpEventQueue();

        expect(
          answers.single,
          isA<SingleSignOnRefused>().having(
            (r) => r.code,
            'code',
            ErrorCode.oidcFailed,
          ),
        );
      },
    );
  }

  test('a platform without the plugin is a failed attempt, not an '
      'error', () async {
    platform.missingPlugin = true;

    expect(await signOn().start(), isTrue);
    await pumpEventQueue();

    expect(answers.single, isA<SingleSignOnRefused>());
  });

  test('without a chosen server no session opens', () async {
    server = null;

    expect(await signOn().start(), isFalse);

    expect(platform.calls, isEmpty);
  });

  test('the server is asked at every attempt', () async {
    final session = signOn();
    await session.start();
    server = Uri.parse('https://other.test');
    await session.start();

    expect(platform.calls.map((call) => '${call.url.origin}${call.url.path}'), [
      'https://api.test/base/v1/auth/oidc/start',
      'https://other.test/v1/auth/oidc/start',
    ]);
  });

  test('an answer for a server that is no longer the chosen one is '
      'dropped', () async {
    final started = server;
    final session = signOn();

    // Another server, and no server at all.
    for (final now in [Uri.parse('https://other.test'), null]) {
      server = started;
      await session.start();
      server = now;
      platform.answer('dev.sideral.garrison:/auth/callback?code=for-the-first');
      await pumpEventQueue();
      expect(answers, isEmpty);
    }

    // Going back does not revive it: a session answers once.
    server = started;
    await pumpEventQueue();
    expect(answers, isEmpty);
  });

  test('only the newest attempt is answered: an older session that ends later '
      'is not heard', () async {
    final session = signOn();
    await session.start();
    await session.start();

    platform.answer('dev.sideral.garrison:/auth/callback?code=old', call: 0);
    await pumpEventQueue();
    expect(answers, isEmpty);

    platform.answer('dev.sideral.garrison:/auth/callback?code=new', call: 1);
    await pumpEventQueue();

    final answer = answers.single as SingleSignOnCode;
    expect(answer.code, 'new');
    expect(
      Pkce.challengeOf(answer.verifier),
      platform.calls.last.url.queryParameters['codeChallenge'],
    );
  });

  test('an older session that fails or is closed later says nothing about the '
      'newest attempt', () async {
    final session = signOn();
    await session.start();
    await session.start();

    platform.fail('EUNKNOWN', call: 0);
    await pumpEventQueue();

    expect(answers, isEmpty);
  });

  test('Android: coming back to the app ends the sessions nobody '
      'answered', () async {
    await signOn().start();

    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    await pumpEventQueue();

    expect(platform.cleared, 1);
  });

  test('disposed, it hears no answer and opens no session', () async {
    final session = BrowserSessionSingleSignOn(server: () => server);
    final heard = <SingleSignOnResult>[];
    var done = false;
    session.results.listen(heard.add, onDone: () => done = true);
    await session.start();

    await session.dispose();
    platform.answer('dev.sideral.garrison:/auth/callback?code=late');
    await pumpEventQueue();

    expect(heard, isEmpty);
    expect(done, isTrue);
    expect(await session.start(), isFalse);
    expect(platform.calls, hasLength(1));
  });

  test(
    'malformed percent encoding in callback query is refused cleanly',
    () async {
      final session = signOn();
      await session.start();

      platform.answer('dev.sideral.garrison:/auth/callback?code=%C0%AF');
      await pumpEventQueue();

      expect(answers.single, isA<SingleSignOnRefused>());
    },
  );

  test('cancel drops pending attempts without closing the stream', () async {
    final session = signOn();
    await session.start();
    await session.cancel();

    platform.answer('dev.sideral.garrison:/auth/callback?code=stale');
    await pumpEventQueue();
    expect(answers, isEmpty);

    expect(await session.start(), isTrue);
    platform.answer('dev.sideral.garrison:/auth/callback?code=fresh');
    await pumpEventQueue();
    expect((answers.single as SingleSignOnCode).code, 'fresh');
  });
}
