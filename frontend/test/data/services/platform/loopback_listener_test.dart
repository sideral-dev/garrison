import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/platform/loopback_listener.dart';

/// The listener on real sockets: what a browser on this machine would meet.
void main() {
  const page =
      '<!DOCTYPE html><html><body><p>You can close this window.</p></body></html>';

  Future<LoopbackCallback> listen({String shown = page}) async {
    final listener = await listenForCallback(
      path: '/auth/callback',
      page: shown,
    );
    if (listener == null) fail('the loopback interface took no listener');
    addTearDown(listener.close);
    return listener;
  }

  /// One request of a browser that knows nothing of earlier ones: a connection of
  /// its own.
  Future<({int status, String body, HttpHeaders headers})> request(
    int port,
    String target, {
    String method = 'GET',
  }) async {
    final browser = HttpClient();
    try {
      final request = await browser.openUrl(
        method,
        Uri.parse('http://127.0.0.1:$port$target'),
      );
      final response = await request.close();
      final body = await utf8.decodeStream(response);
      return (
        status: response.statusCode,
        body: body,
        headers: response.headers,
      );
    } finally {
      browser.close(force: true);
    }
  }

  test('it listens on a free port of the loopback interface, a new one each '
      'time', () async {
    final first = await listen();
    final second = await listen();

    expect(first.port, inInclusiveRange(1024, 65535));
    expect(second.port, inInclusiveRange(1024, 65535));
    expect(second.port, isNot(first.port));
    // Not reachable from another machine: only the loopback address is bound.
    for (final address in await NetworkInterface.list()) {
      for (final other in address.addresses) {
        if (other.isLoopback || other.type != InternetAddressType.IPv4) {
          continue;
        }
        await expectLater(
          Socket.connect(
            other,
            first.port,
            timeout: const Duration(seconds: 2),
          ),
          throwsA(isA<SocketException>()),
          reason: 'reachable at ${other.address}',
        );
      }
    }
  });

  test('the callback is answered with the page, and its query is the '
      'answer', () async {
    final listener = await listen();

    final response = await request(
      listener.port,
      '/auth/callback?code=one-time-code&state=a%20b',
    );

    expect(response.status, 200);
    expect(response.body, page);
    expect(response.headers.contentType?.mimeType, 'text/html');
    expect(response.headers.contentType?.charset, 'utf-8');
    // The page loads nothing and runs nothing, and no cache keeps the address.
    expect(
      response.headers.value('content-security-policy'),
      "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; form-action 'none'",
    );
    expect(response.headers.value('cache-control'), 'no-store');
    expect(response.headers.value('x-content-type-options'), 'nosniff');
    expect(response.headers.value('referrer-policy'), 'no-referrer');
    expect(await listener.answer, {'code': 'one-time-code', 'state': 'a b'});
  });

  test('after its one answer it is closed: a second request finds '
      'nobody', () async {
    final listener = await listen();
    expect((await request(listener.port, '/auth/callback?code=1')).status, 200);
    await listener.answer;
    await listener.close();

    await expectLater(
      request(listener.port, '/auth/callback?code=2'),
      throwsA(isA<SocketException>()),
    );
  });

  test('a second callback that arrives while the first is still being sent '
      'its page is not an answer', () async {
    // A page too large for the buffers of a connection: the first browser reads
    // nothing, so the listener is still sending when the second one asks.
    final listener = await listen(shown: 'x' * (32 * 1024 * 1024));
    final slow = await Socket.connect('127.0.0.1', listener.port);
    addTearDown(slow.destroy);
    slow.write(
      'GET /auth/callback?code=first HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n',
    );
    await slow.flush();
    expect(await listener.answer, {'code': 'first'});

    final second = await request(listener.port, '/auth/callback?code=second');

    expect(second.status, 404);
    expect(second.body, isEmpty);
    expect(await listener.answer, {'code': 'first'});
  });

  for (final (name, method, target) in [
    ('another path', 'GET', '/'),
    ('a path below the callback', 'GET', '/auth/callback/extra?code=1'),
    ('a path that only starts like it', 'GET', '/auth/callbacks?code=1'),
    ('a file a browser asks for by itself', 'GET', '/favicon.ico'),
    ('another method', 'POST', '/auth/callback?code=1'),
    ('a method that only asks', 'HEAD', '/auth/callback?code=1'),
  ]) {
    test('$name is not found, and the callback is still awaited', () async {
      final listener = await listen();
      Map<String, String>? answer;
      var answered = false;
      // Nothing waits for it here.
      final _ = listener.answer.then((value) {
        answered = true;
        answer = value;
      });

      final refused = await request(listener.port, target, method: method);

      expect(refused.status, 404);
      expect(refused.body, isNot(contains('close this window')));
      await pumpEventQueue();
      expect(answered, isFalse);

      expect(
        (await request(listener.port, '/auth/callback?code=2')).status,
        200,
      );
      await listener.close();
      expect(answer, {'code': '2'});
    });
  }

  test('closed before an answer came, it answers null and frees its '
      'port', () async {
    final listener = await listen();

    await listener.close();

    expect(await listener.answer, isNull);
    await expectLater(
      request(listener.port, '/auth/callback?code=late'),
      throwsA(isA<SocketException>()),
    );
    // Closing again changes nothing.
    await listener.close();
  });

  test('a callback without a query is an answer too: an empty one', () async {
    final listener = await listen();

    expect((await request(listener.port, '/auth/callback')).status, 200);

    expect(await listener.answer, isEmpty);
  });

  test('a callback with a foreign Host header or invalid percent encoding is '
      'refused without answering', () async {
    final listener = await listen();
    final socket = await Socket.connect('127.0.0.1', listener.port);
    addTearDown(socket.destroy);
    socket.write(
      'GET /auth/callback?code=rebind HTTP/1.1\r\nHost: evil.example\r\n\r\n',
    );
    await socket.flush();
    final first = await socket.first;
    expect(String.fromCharCodes(first), startsWith('HTTP/1.1 404'));

    final bad = await request(listener.port, '/auth/callback?code=%C0%AF');
    expect(bad.status, 400);

    // The listener is still waiting for the real callback.
    expect(
      (await request(listener.port, '/auth/callback?code=ok')).status,
      200,
    );
    expect(await listener.answer, {'code': 'ok'});
  });
}
