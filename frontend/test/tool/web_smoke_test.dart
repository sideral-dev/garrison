import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/web_gzip.dart';
import '../../tool/web_smoke.dart';

/// The checks of the smoke test that need no browser: what it asks the server for,
/// how it judges the answers, and how it reads the browser's record of the network.
void main() {
  const manifest = '''
{"version": 1, "entries": [
  {"url": "main.dart.6a444bd0.wasm", "hash": "6a444bd0", "size": 9, "urlHashed": true},
  {"url": "assets/NOTICES.65a06263", "hash": "65a06263", "size": 9, "urlHashed": true},
  {"url": "canvaskit/skwasm.wasm", "hash": "eee8d996", "size": 9, "urlHashed": false},
  {"url": "canvaskit/canvaskit.js", "hash": "4719b51c", "size": 9, "urlHashed": false},
  {"url": "fallback-fonts/noto/v1/a.0.woff2", "hash": "1ea085e1", "size": 9, "urlHashed": false},
  {"url": "fallback-fonts/noto/v1/a.1.woff2", "hash": "c87e9489", "size": 9, "urlHashed": false}
]}''';

  test('every file named by its content is asked for, and of the others the '
      'ones the app starts with', () {
    expect(filesToCheck(manifest), [
      (path: 'main.dart.6a444bd0.wasm', namedByContent: true),
      (path: 'assets/NOTICES.65a06263', namedByContent: true),
      (path: 'index.html', namedByContent: false),
      (path: 'flutter_bootstrap.js', namedByContent: false),
      (path: 'flutter.js', namedByContent: false),
      (path: 'manifest.json', namedByContent: false),
      (path: 'version.json', namedByContent: false),
      (path: 'canvaskit/skwasm.wasm', namedByContent: false),
      (path: 'fallback-fonts/noto/v1/a.0.woff2', namedByContent: false),
    ]);
    expect(() => filesToCheck('[]'), throwsFormatException);
  });

  group('an answer', () {
    final content = utf8.encode('console.log("garrison");' * 50);
    final packed = gzip.encode(content);
    const revalidated = {...servedHeaders, 'cache-control': cacheRevalidated};
    const forGood = {...servedHeaders, 'cache-control': cacheForGood};

    List<String> problems(
      String path, {
      bool namedByContent = false,
      int status = 200,
      Map<String, String> headers = revalidated,
      List<int>? body,
      bool hasGz = true,
      bool acceptsGzip = false,
      bool tls = false,
    }) => servedProblems(
      (path: path, namedByContent: namedByContent),
      status: status,
      headers: headers,
      body: body ?? content,
      content: content,
      packed: hasGz ? packed : null,
      acceptsGzip: acceptsGzip,
      tls: tls,
    );

    test('with every header, the right caching and the file is accepted', () {
      expect(
        problems(
          'flutter.js',
          headers: {...revalidated, 'vary': 'Accept-Encoding'},
        ),
        isEmpty,
      );
      expect(
        problems(
          'main.dart.fefb035d.js',
          namedByContent: true,
          headers: {...forGood, 'vary': 'Origin, Accept-Encoding'},
        ),
        isEmpty,
      );
      expect(problems('favicon.png', hasGz: false), isEmpty);
    });

    for (final header in servedHeaders.keys) {
      test('without `$header` is refused', () {
        expect(
          problems(
            'favicon.png',
            hasGz: false,
            headers: {...revalidated}..remove(header),
          ),
          [contains('`$header` is missing')],
        );
      });
    }

    test('whose headers say something weaker is refused', () {
      expect(
        problems(
          'favicon.png',
          hasGz: false,
          headers: {
            ...revalidated,
            'cross-origin-embedder-policy': 'unsafe-none',
          },
        ),
        [contains('`cross-origin-embedder-policy` is "unsafe-none"')],
      );
      expect(
        problems(
          'favicon.png',
          hasGz: false,
          headers: {
            ...revalidated,
            'content-security-policy': "default-src 'self'",
          },
        ),
        hasLength(1),
      );
    });

    test('a file a deploy replaces must be asked for again every time', () {
      expect(problems('index.html', hasGz: false, headers: forGood), [
        contains('`cache-control` is "$cacheForGood", not "$cacheRevalidated"'),
      ]);
    });

    test('a file named by its content must be kept for good', () {
      expect(
        problems('main.dart.fefb035d.js', namedByContent: true, hasGz: false),
        [
          contains(
            '`cache-control` is "$cacheRevalidated", not "$cacheForGood"',
          ),
        ],
      );
    });

    test('the .gz copy goes to a client that accepts gzip, and only to it', () {
      const vary = {...revalidated, 'vary': 'Accept-Encoding'};
      const gzipped = {...vary, 'content-encoding': 'gzip'};

      expect(
        problems(
          'flutter.js',
          acceptsGzip: true,
          headers: gzipped,
          body: packed,
        ),
        isEmpty,
      );
      // Not packed although it could be.
      expect(problems('flutter.js', acceptsGzip: true, headers: vary), [
        contains('`content-encoding` is missing, not "gzip"'),
        'the body is not the .gz copy',
      ]);
      // Packed for a client that did not ask.
      expect(problems('flutter.js', headers: gzipped, body: packed), [
        contains('`content-encoding` is "gzip", not absent'),
        'the body is not the file',
      ]);
      // A cache between them must know the answer depends on the client.
      expect(
        problems(
          'flutter.js',
          acceptsGzip: true,
          headers: {...revalidated, 'content-encoding': 'gzip'},
          body: packed,
        ),
        ['`vary` does not name Accept-Encoding'],
      );
      // A file without a copy is sent as it is, whatever the client accepts.
      expect(problems('favicon.png', hasGz: false, acceptsGzip: true), isEmpty);
    });

    test('a module the browser cannot compile while it arrives is refused', () {
      expect(
        problems(
          'canvaskit/skwasm.wasm',
          hasGz: false,
          headers: {...revalidated, 'content-type': 'application/octet-stream'},
        ),
        [contains('`content-type` is "application/octet-stream"')],
      );
      expect(
        problems(
          'canvaskit/skwasm.wasm',
          hasGz: false,
          headers: {...revalidated, 'content-type': 'application/wasm'},
        ),
        isEmpty,
      );
    });

    test('HSTS over plain HTTP is refused; over TLS it is the server\'s to '
        'send', () {
      const hsts = {
        ...revalidated,
        'strict-transport-security': 'max-age=63072000',
      };
      expect(
        problems('favicon.png', hasGz: false, headers: hsts),
        hasLength(1),
      );
      expect(
        problems('favicon.png', hasGz: false, headers: hsts, tls: true),
        isEmpty,
      );
    });

    test('that is not a 200 is refused outright', () {
      expect(problems('index.html', status: 404), ['the status is 404']);
    });
  });

  group('against a server', () {
    late Directory root;
    late HttpServer server;

    /// Changes what the server sends, to play a server that gets one thing wrong.
    late void Function(HttpRequest request, File file, HttpHeaders headers)
    spoil;

    setUp(() async {
      root = Directory.systemTemp.createTempSync('garrison-web-smoke');
      void write(String path, String text) => File('${root.path}/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
      write('precache_manifest.json', manifest);
      for (final file in filesToCheck(manifest)) {
        write(file.path, '${file.path} ' * 200);
      }
      gzipTree(root);
      spoil = (_, _, _) {};

      // A server that does what section 2 of the plan says, in a few lines.
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) {
        final response = request.response;
        final path = request.uri.path.substring(1);
        var file = File('${root.path}/$path');
        if (!file.existsSync()) {
          if (path.contains('.')) {
            response.statusCode = HttpStatus.notFound;
            unawaited(response.close());
            return;
          }
          file = File('${root.path}/index.html');
        }
        final name = file.path.substring(root.path.length + 1);
        final byContent = filesToCheck(manifest)
            .any((entry) => entry.path == name && entry.namedByContent);
        servedHeaders.forEach(response.headers.set);
        response.headers
          ..set('cache-control', byContent ? cacheForGood : cacheRevalidated)
          ..set('vary', 'Accept-Encoding')
          ..contentType = name.endsWith('.wasm')
              ? ContentType('application', 'wasm')
              : ContentType.binary;
        final gz = File('${file.path}.gz');
        final wantsGzip = (request.headers.value('accept-encoding') ?? '')
            .contains('gzip');
        if (wantsGzip && gz.existsSync()) {
          response.headers.set('content-encoding', 'gzip');
          file = gz;
        }
        spoil(request, file, response.headers);
        response.add(file.readAsBytesSync());
        unawaited(response.close());
      });
      addTearDown(() async {
        await server.close(force: true);
        root.deleteSync(recursive: true);
      });
    });

    Uri app() => Uri.parse('http://127.0.0.1:${server.port}');

    test('a build served as the app needs it passes', () async {
      expect(
        await expectServedBuild(app(), root),
        filesToCheck(manifest).length,
      );
    });

    test('one header missing on one file fails, and says which', () async {
      spoil = (request, _, headers) {
        if (request.uri.path == '/flutter.js') {
          headers.removeAll('cross-origin-opener-policy');
        }
      };

      await expectLater(
        expectServedBuild(app(), root),
        throwsA(
          isA<SmokeFailure>().having(
            (failure) => failure.message,
            'message',
            allOf(
              contains('/flutter.js: `cross-origin-opener-policy` is missing'),
              isNot(contains('/index.html')),
            ),
          ),
        ),
      );
    });

    test('a server that never sends the packed copy fails', () async {
      spoil = (_, _, headers) => headers.removeAll('content-encoding');

      await expectLater(
        expectServedBuild(app(), root),
        throwsA(
          isA<SmokeFailure>().having(
            (failure) => failure.message,
            'message',
            contains('(gzip accepted): `content-encoding` is missing'),
          ),
        ),
      );
    });

    test('a server that answers a missing file with the app fails', () async {
      File('${root.path}/main.dart.00000000.js').writeAsStringSync('<html>');

      await expectLater(
        expectServedBuild(app(), root),
        throwsA(
          isA<SmokeFailure>().having(
            (failure) => failure.message,
            'message',
            contains('/main.dart.00000000.js: the status is 200, not 404'),
          ),
        ),
      );
    });

    test('a server that knows no route of the app fails', () async {
      File('${root.path}/index.html').deleteSync();
      File('${root.path}/index.html.gz').deleteSync();

      await expectLater(expectServedBuild(app(), root), throwsA(anything));
    });

    test('a build that was not made, or a server that is not there, is said '
        'so', () async {
      final port = server.port;
      await server.close(force: true);
      await expectLater(
        expectServedBuild(Uri.parse('http://127.0.0.1:$port'), root),
        throwsA(
          isA<SmokeFailure>().having(
            (failure) => failure.message,
            'message',
            contains('does not answer'),
          ),
        ),
      );

      File('${root.path}/precache_manifest.json').deleteSync();
      await expectLater(
        expectServedBuild(Uri.parse('http://127.0.0.1:$port'), root),
        throwsA(
          isA<SmokeFailure>().having(
            (failure) => failure.message,
            'message',
            contains('run `make build-web` first'),
          ),
        ),
      );
    });
  });

  group('what the browser asked the network for', () {
    String event(String method, Map<String, Object?> params) => jsonEncode({
      'message': {'method': method, 'params': params},
      'webview': 'ABC',
    });
    String request(String url) => event('Network.requestWillBeSent', {
      'requestId': '1',
      'request': {'url': url, 'method': 'GET'},
    });

    test('is every request and every socket, and nothing the page holds '
        'already', () {
      final urls = requestedUrls([
        request('http://localhost:18080/'),
        request('http://localhost:18080/main.dart.6a444bd0.wasm'),
        request('data:font/woff2;base64,AAAA'),
        request('blob:http://localhost:18080/0b0e7a1c'),
        event('Network.responseReceived', {
          'response': {'url': 'http://localhost:18080/ignored'},
        }),
        event('Network.webSocketCreated', {'url': 'wss://push.example.com/'}),
        event('Page.frameNavigated', {
          'frame': {'url': 'http://localhost:18080/'},
        }),
      ]);

      expect(urls.map((url) => '$url'), [
        'http://localhost:18080/',
        'http://localhost:18080/main.dart.6a444bd0.wasm',
        'wss://push.example.com/',
      ]);
    });

    test('an origin is the scheme, the host and the port, all three', () {
      final foreign = foreignUrls(
        [
          Uri.parse('http://localhost:18080/v1/me'),
          Uri.parse('https://authelia.localhost:9091/api/firstfactor'),
          Uri.parse('https://localhost:18080/v1/me'),
          Uri.parse('http://localhost:8010/api/1/envelope/'),
          Uri.parse('http://localhost.example.com:18080/'),
          Uri.parse('https://fonts.gstatic.com/s/roboto.woff2'),
          Uri.parse('wss://push.example.com/'),
          Uri.parse('about:blank'),
        ],
        ['http://localhost:18080', 'https://authelia.localhost:9091'],
      );

      expect(foreign.map((url) => '$url'), [
        'https://localhost:18080/v1/me',
        'http://localhost:8010/api/1/envelope/',
        'http://localhost.example.com:18080/',
        'https://fonts.gstatic.com/s/roboto.woff2',
        'wss://push.example.com/',
        'about:blank',
      ]);
    });
  });
}
