import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/data/services/loopback_sign_on.dart';
import 'package:garrison/data/services/pkce.dart';
import 'package:garrison/data/services/platform/loopback_listener.dart';
import 'package:garrison/data/services/single_sign_on.dart';

import '../../../testing/fakes.dart';

/// Single sign-on of Linux and Windows on real sockets: the test plays the system
/// browser, which the server sends back to the app's listener.
void main() {
  late FakeSystemBrowser browser;
  late List<SingleSignOnResult> answers;
  Uri? server;

  LoopbackSingleSignOn signOn({FakeSystemBrowser? withBrowser}) {
    final signOn = LoopbackSingleSignOn(
      server: () => server,
      browser: withBrowser ?? browser,
      page: () => (
        languageTag: 'pt-PT',
        title: 'De volta ao garrison',
        message: 'Pode fechar <esta> janela & voltar.',
      ),
      random: Random(7),
    );
    signOn.results.listen(answers.add);
    addTearDown(signOn.dispose);
    return signOn;
  }

  /// The port the server was told for the attempt that opened [url].
  int portOf(Uri url) => int.parse(url.queryParameters['loopbackPort'] ?? '');

  /// What a browser does when the server redirects it to the listener.
  Future<({int status, String body})> comeBack(
    int port,
    String target, {
    String method = 'GET',
  }) async {
    final client = HttpClient();
    try {
      final request = await client.openUrl(
        method,
        Uri.parse('http://127.0.0.1:$port$target'),
      );
      final response = await request.close();
      return (
        status: response.statusCode,
        body: await utf8.decodeStream(response),
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> listens(int port) async {
    try {
      final socket = await Socket.connect('127.0.0.1', port);
      socket.destroy();
      return true;
    } on SocketException {
      return false;
    }
  }

  setUp(() {
    browser = FakeSystemBrowser();
    answers = [];
    server = Uri.parse('https://api.test/base');
  });

  test(
    'the browser opens the server with a PKCE challenge and the port the app '
    'listens on',
    () async {
      final loopback = signOn();

      expect(await loopback.start(), isTrue);
      expect(loopback.isAvailable, isTrue);

      final url = browser.opened.single;
      expect(url.origin, 'https://api.test');
      expect(url.path, '/base/v1/auth/oidc/start');
      expect(url.queryParameters.keys, [
        'sessionMode',
        'codeChallenge',
        'loopbackPort',
      ]);
      expect(url.queryParameters['sessionMode'], 'token');
      expect(
        url.queryParameters['codeChallenge'],
        matches(RegExp(r'^[A-Za-z0-9_-]{43}$')),
      );
      // What the server accepts, and somebody is there.
      expect(portOf(url), inInclusiveRange(1024, 65535));
      expect(await listens(portOf(url)), isTrue);
    },
  );

  test('the listener is open before the browser is: a fast answer is not '
      'missed', () async {
    final loopback = signOn();
    Future<bool>? reachable;
    browser.onOpen = (url) => reachable = listens(portOf(url));

    await loopback.start();

    expect(await reachable, isTrue);
  });

  test('the answer gives the code and the verifier of this attempt, and the '
      'browser gets a page to close', () async {
    await signOn().start();
    final url = browser.opened.single;

    final page = await comeBack(
      portOf(url),
      '/auth/callback?code=one-time-code',
    );
    await pumpEventQueue();

    final answer = answers.single as SingleSignOnCode;
    expect(answer.code, 'one-time-code');
    expect(
      Pkce.challengeOf(answer.verifier),
      url.queryParameters['codeChallenge'],
    );
    expect(page.status, 200);
    // In the app's language, and whatever the texts hold stays text.
    expect(page.body, contains('<html lang="pt-PT">'));
    expect(page.body, contains('<title>De volta ao garrison</title>'));
    expect(page.body, contains('<h1>De volta ao garrison</h1>'));
    expect(
      page.body,
      contains('<p>Pode fechar &lt;esta&gt; janela &amp; voltar.</p>'),
    );
    // It needs nothing from anywhere and runs nothing.
    for (final forbidden in [
      '<script',
      'src=',
      'href=',
      'http',
      'url(',
      '@import',
    ]) {
      expect(page.body, isNot(contains(forbidden)), reason: forbidden);
    }
    // One answer: the port is given back.
    expect(await listens(portOf(url)), isFalse);
  });

  test('an answer with an error is a refusal', () async {
    await signOn().start();

    await comeBack(
      portOf(browser.opened.single),
      '/auth/callback?error=forbidden',
    );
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

  test('an answer with neither code nor error is a refusal', () async {
    await signOn().start();

    await comeBack(portOf(browser.opened.single), '/auth/callback');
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

  test('what is not the callback is not an answer', () async {
    await signOn().start();
    final port = portOf(browser.opened.single);

    expect((await comeBack(port, '/?code=wrong-path')).status, 404);
    expect((await comeBack(port, '/favicon.ico')).status, 404);
    expect(
      (await comeBack(
        port,
        '/auth/callback?code=posted',
        method: 'POST',
      )).status,
      404,
    );
    await pumpEventQueue();
    expect(answers, isEmpty);

    await comeBack(port, '/auth/callback?code=right');
    await pumpEventQueue();
    expect((answers.single as SingleSignOnCode).code, 'right');
  });

  test('a second request finds nobody: an answer is taken once', () async {
    await signOn().start();
    final port = portOf(browser.opened.single);
    await comeBack(port, '/auth/callback?code=first');
    await pumpEventQueue();

    await expectLater(
      comeBack(port, '/auth/callback?code=second'),
      throwsA(isA<SocketException>()),
    );
    expect((answers.single as SingleSignOnCode).code, 'first');
  });

  test('a new attempt closes the one before: only its port answers, with its '
      'verifier', () async {
    final loopback = signOn();
    await loopback.start();
    await loopback.start();
    final [first, second] = browser.opened;

    expect(portOf(second), isNot(portOf(first)));
    expect(await listens(portOf(first)), isFalse);

    await comeBack(portOf(second), '/auth/callback?code=c');
    await pumpEventQueue();

    expect(
      Pkce.challengeOf((answers.single as SingleSignOnCode).verifier),
      second.queryParameters['codeChallenge'],
    );
  });

  test('an answer for a server that is no longer the chosen one is dropped, '
      'for good', () async {
    final started = server;
    final loopback = signOn();

    // Another server, and no server at all.
    for (final now in [Uri.parse('https://other.test'), null]) {
      server = started;
      await loopback.start();
      server = now;
      final port = portOf(browser.opened.last);
      // The browser still gets its page: it cannot know.
      expect((await comeBack(port, '/auth/callback?code=c')).status, 200);
      await pumpEventQueue();
      expect(answers, isEmpty);
      // And the port is given back all the same.
      expect(await listens(port), isFalse);
    }
  });

  test('the server is asked at every attempt', () async {
    final loopback = signOn();
    await loopback.start();
    server = Uri.parse('https://other.test');
    await loopback.start();

    expect(browser.opened.map((url) => '${url.origin}${url.path}'), [
      'https://api.test/base/v1/auth/oidc/start',
      'https://other.test/v1/auth/oidc/start',
    ]);
  });

  test(
    'without a chosen server nothing listens and no browser opens',
    () async {
      server = null;

      expect(await signOn().start(), isFalse);

      expect(browser.opened, isEmpty);
    },
  );

  test('a browser that does not open leaves nothing listening', () async {
    browser = FakeSystemBrowser(opens: false);

    expect(await signOn().start(), isFalse);

    expect(await listens(portOf(browser.opened.single)), isFalse);
    expect(answers, isEmpty);
  });

  test('a system that gives no port is "not started", not an error', () async {
    final loopback = LoopbackSingleSignOn(
      server: () => server,
      browser: browser,
      page: () => (languageTag: 'en', title: 't', message: 'm'),
      listen: ({required path, required page}) async => null,
    );
    addTearDown(loopback.dispose);

    expect(await loopback.start(), isFalse);

    expect(browser.opened, isEmpty);
  });

  test('the listener is asked for the callback path, with the page of the '
      'moment', () async {
    final asked = <({String path, String page})>[];
    var title = 'Back to garrison';
    final listener = FakeLoopback();
    final loopback = LoopbackSingleSignOn(
      server: () => server,
      browser: browser,
      page: () => (languageTag: 'en', title: title, message: 'Close it.'),
      listen: ({required path, required page}) async {
        asked.add((path: path, page: page));
        return listener;
      },
    );
    addTearDown(loopback.dispose);

    title = 'Changed since the app started';
    await loopback.start();

    expect(asked.single.path, '/auth/callback');
    expect(
      asked.single.page,
      contains('<h1>Changed since the app started</h1>'),
    );
    expect(browser.opened.single.queryParameters['loopbackPort'], '49152');
  });

  test('disposed, it gives its port back, hears nothing and starts '
      'nothing', () async {
    final loopback = LoopbackSingleSignOn(
      server: () => server,
      browser: browser,
      page: () => (languageTag: 'en', title: 't', message: 'm'),
    );
    final heard = <SingleSignOnResult>[];
    var done = false;
    loopback.results.listen(heard.add, onDone: () => done = true);
    await loopback.start();
    final port = portOf(browser.opened.single);

    await loopback.dispose();

    expect(await listens(port), isFalse);
    expect(done, isTrue);
    expect(heard, isEmpty);
    expect(await loopback.start(), isFalse);
    expect(browser.opened, hasLength(1));
  });

  test('overlapping start calls let the newest attempt supersede an older one '
      'that finishes binding first', () async {
    final firstBind = Completer<LoopbackCallback?>();
    final secondBind = Completer<LoopbackCallback?>();
    var calls = 0;
    final loopback = LoopbackSingleSignOn(
      server: () => server,
      browser: browser,
      page: () => (languageTag: 'en', title: 't', message: 'm'),
      listen: ({required path, required page}) =>
          ++calls == 1 ? firstBind.future : secondBind.future,
    );
    loopback.results.listen(answers.add);
    addTearDown(loopback.dispose);

    final firstStart = loopback.start();
    final secondStart = loopback.start();

    final firstListener = FakeLoopback();
    final secondListener = FakeLoopback(port: 49153);
    firstBind.complete(firstListener);
    secondBind.complete(secondListener);

    expect(await firstStart, isFalse);
    expect(await secondStart, isTrue);
    expect(firstListener.isClosed, isTrue);
    expect(secondListener.isClosed, isFalse);
    expect(browser.opened.single.queryParameters['loopbackPort'], '49153');
  });
}
