// Smoke test of the release web build, in the pinned Chrome.
//
//   dart run tool/web_smoke.dart
//
// The API of the e2e stack serves the release build (`WEB_DIR`), so the app and its API are one
// origin. The test checks what only the real build, the real server and a real browser
// can show:
// - the server sends the build with the headers the app relies on: no framing, the
//   cross-origin isolation headers, no sniffing, `no-cache` for the files a deploy
//   replaces and a year for the files named by their content, and the `.gz` copies to
//   a client that accepts gzip;
// - the page is cross-origin isolated, which the multi-threaded renderer needs;
// - Chrome gets the WebAssembly build, and the app starts within its time budget;
// - the app starts under its Content-Security-Policy, with no blocked request;
// - the browser talks to the app's own origin only, and to the identity provider
//   while the person signs in there: every request it made is looked at;
// - text in a script the bundled font lacks gets its font from the app's own origin,
//   and no such font is fetched before that text is on screen;
// - single sign-on: the page goes to the identity provider (Authelia) and comes back
//   signed in, with the session in a cookie;
// - a browser without the WebAssembly features gets the JavaScript build, which starts
//   too (fallback for older browsers and engines not in `wasmAllowList`);
// - a browser that blocks storage still gets the sign-in screen.
// Needs `make build-web` and the e2e stack (`make e2e` at the root starts it).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:webdriver/async_io.dart';

const _autheliaCertificate = '../deploy/compose/.generated/authelia.crt';

/// The identity provider of the local stack.
const _provider = 'https://authelia.localhost:9091';
const _alice = (
  username: 'alice',
  password: 'garrison-dev-password',
  displayName: 'Alice Example',
);
const _signInButton = 'Sign in with single sign-on';

/// The longest the release build may take from opening the page to its first screen,
/// on a warm machine. Far above what it takes (about a second): it catches a start
/// that became several times slower, not a slow runner.
const startBudget = Duration(seconds: 5);

Future<void> main() async {
  final environment = Platform.environment;
  final bin = environment['BIN'] ?? '../.bin';
  final driverPort = int.parse(environment['CHROMEDRIVER_PORT'] ?? '4445');
  // The API serves the app: the app's address is the API's.
  final appUrl = (environment['E2E_API_URL'] ?? 'http://localhost:18080')
      .replaceFirst(RegExp(r'/+$'), '');

  final chromedriver = await Process.start('$bin/chromedriver', [
    '--port=$driverPort',
  ]);
  unawaited(chromedriver.stdout.drain<void>());
  unawaited(chromedriver.stderr.drain<void>());

  // One browser per scenario: each starts from a clean profile. Whatever the
  // scenario does, the browser must have talked to the app's own origin only, and to
  // alsoTalksTo.
  Future<void> scenario(
    String name,
    Future<void> Function(WebDriver driver) body, {
    Map<String, Object?> preferences = const {},
    String? beforeEveryPage,
    List<String> alsoTalksTo = const [],
  }) async {
    final driver = await _connect(driverPort, '$bin/chrome', preferences);
    try {
      if (beforeEveryPage != null) {
        final _ = await driver.postRequest('goog/cdp/execute', {
          'cmd': 'Page.addScriptToEvaluateOnNewDocument',
          'params': {'source': beforeEveryPage},
        });
      }
      await body(driver);
      await _expectOwnOriginOnly(driver, [appUrl, ...alsoTalksTo]);
    } on SmokeFailure catch (failure, stack) {
      Error.throwWithStackTrace(
        SmokeFailure('$name: ${failure.message}'),
        stack,
      );
    } finally {
      await driver.quit();
    }
  }

  try {
    final served = await expectServedBuild(
      Uri.parse(appUrl),
      // The folder the API serves: the smoke test compares its answers with it.
      Directory(environment['WEB_BUILD'] ?? 'build/web-release'),
    );

    final wasm = Stopwatch();
    await scenario(
      'WebAssembly build',
      // Signing in goes through the identity provider, and nowhere else.
      alsoTalksTo: const [_provider],
      (driver) async {
        wasm.start();
        await _start(driver, appUrl, wasm: true);
        wasm.stop();
        await _expectFallbackFontsOnDemand(driver, appUrl);
        await _signInThroughProvider(driver, appUrl);
        await _expectQuietConsole(driver);
      },
    );

    final javaScript = Stopwatch();
    await scenario(
      'JavaScript build',
      // Flutter's loader asks the browser to validate small modules that use the
      // WebAssembly features the app needs. This browser says no to all of them.
      beforeEveryPage: 'WebAssembly.validate = () => false;',
      (driver) async {
        javaScript.start();
        await _start(driver, appUrl, wasm: false);
        javaScript.stop();
        await _expectQuietConsole(driver);
      },
    );

    await scenario(
      'storage blocked',
      // Chrome's "block all cookies": reading localStorage then throws.
      preferences: const {'profile.default_content_setting_values.cookies': 2},
      (driver) async {
        await driver.get('$appUrl/');
        if (await driver.execute(_storageWorks, []) != false) {
          throw const SmokeFailure('the browser did not block storage');
        }
        await _enableSemantics(driver);
        await _waitForText(driver, _signInButton);
      },
    );

    for (final (name, time) in [
      ('WebAssembly', wasm),
      ('JavaScript', javaScript),
    ]) {
      if (time.elapsed > startBudget) {
        throw SmokeFailure(
          'the $name build took ${time.elapsedMilliseconds} ms to start, over '
          'the budget of ${startBudget.inMilliseconds} ms',
        );
      }
    }
    stdout.writeln(
      'web smoke passed: the API serves the build ($served files checked: '
      'headers, caching, gzip); WebAssembly build (start '
      '${wasm.elapsedMilliseconds} ms) cross-origin isolated, with CSP, fonts '
      'on demand, single sign-on and cookie session; JavaScript build (start '
      '${javaScript.elapsedMilliseconds} ms); blocked storage; own origin only',
    );
  } on SmokeFailure catch (failure) {
    stderr.writeln('frontend: web smoke failed: ${failure.message}');
    exitCode = 1;
  } finally {
    chromedriver.kill();
  }
}

/// The headers every file of the web build is served with.
const servedHeaders = {
  // The policy for what the page loads is a tag in index.html; a tag cannot forbid
  // framing, so the server says it.
  'content-security-policy': "frame-ancestors 'none'",
  // Cross-origin isolation, which the multi-threaded WebAssembly renderer needs.
  'cross-origin-opener-policy': 'same-origin',
  'cross-origin-embedder-policy': 'require-corp',
  'cross-origin-resource-policy': 'same-origin',
  'x-content-type-options': 'nosniff',
  'referrer-policy': 'no-referrer',
};

/// A file a deploy replaces under the same name: the browser asks again every time.
const cacheRevalidated = 'no-cache';

/// A file named by its content: it never changes, so it is kept for a year.
const cacheForGood = 'public, max-age=31536000, immutable';

/// One file of the build as the server must send it.
typedef ServedFile = ({String path, bool namedByContent});

/// The files [expectServedBuild] asks for: every file the build named by its content,
/// and of the others the ones the app starts with and one of each kind.
///
/// [manifest] is the build's `precache_manifest.json`.
List<ServedFile> filesToCheck(String manifest) {
  final entries = switch (jsonDecode(manifest)) {
    {'entries': final List<Object?> entries} => entries,
    _ => throw const FormatException('precache_manifest.json has no entries'),
  };
  final byContent = <String>[];
  final byName = <String>[];
  for (final entry in entries) {
    if (entry case {'url': final String url, 'urlHashed': final bool hashed}) {
      (hashed ? byContent : byName).add(url);
    }
  }
  String? firstBelow(String folder) =>
      byName.where((url) => url.startsWith(folder)).firstOrNull;
  return [
    for (final path in byContent) (path: path, namedByContent: true),
    for (final path in [
      'index.html',
      'flutter_bootstrap.js',
      'flutter.js',
      'manifest.json',
      'version.json',
      'canvaskit/skwasm.wasm',
      ?firstBelow('fallback-fonts/'),
    ])
      (path: path, namedByContent: false),
  ];
}

/// What is wrong with the answer for [file], whose bytes on disk are [content]:
/// [status], [headers] (names in lower case) and [body] as they arrived when the
/// client said it [acceptsGzip]. [packed] is the `.gz` copy next to the file, if any.
List<String> servedProblems(
  ServedFile file, {
  required int status,
  required Map<String, String> headers,
  required List<int> body,
  required List<int> content,
  List<int>? packed,
  required bool acceptsGzip,
  required bool tls,
}) {
  final problems = <String>[];
  void expectHeader(String name, String? wanted) {
    final got = headers[name];
    if (got != wanted) {
      problems.add(
        '`$name` is ${got == null ? 'missing' : '"$got"'}, not '
        '${wanted == null ? 'absent' : '"$wanted"'}',
      );
    }
  }

  if (status != HttpStatus.ok) return ['the status is $status'];
  servedHeaders.forEach(expectHeader);
  expectHeader(
    'cache-control',
    file.namedByContent ? cacheForGood : cacheRevalidated,
  );
  if (!tls) expectHeader('strict-transport-security', null);
  if (file.path.endsWith('.wasm')) {
    // The browser compiles a module while it downloads only under this type.
    expectHeader('content-type', 'application/wasm');
  }
  if (acceptsGzip && packed != null) {
    expectHeader('content-encoding', 'gzip');
    if (!_same(body, packed)) problems.add('the body is not the .gz copy');
  } else {
    expectHeader('content-encoding', null);
    if (!_same(body, content)) problems.add('the body is not the file');
  }
  if (packed != null &&
      !(headers['vary'] ?? '').toLowerCase().contains('accept-encoding')) {
    // A cache must not hand the packed copy to a client that cannot read it.
    problems.add('`vary` does not name Accept-Encoding');
  }
  return problems;
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Asks the server at [app] for the files of the build in [root] and fails unless
/// each arrives as the app needs it: see [servedProblems]. Also: a route of the app
/// gets index.html, and a missing file gets a 404, not the app. Returns how many
/// files were checked.
Future<int> expectServedBuild(Uri app, Directory root) async {
  final manifest = File('${root.path}/precache_manifest.json');
  if (!manifest.existsSync()) {
    throw SmokeFailure(
      '${manifest.path} is missing: run `make build-web` first',
    );
  }
  // No transparent unpacking and no redirects: the answers are judged as they are.
  final client = HttpClient()..autoUncompress = false;
  Future<({int status, Map<String, String> headers, List<int> body})> get(
    String path, {
    required bool gzip,
  }) async {
    try {
      final request = await client.getUrl(app.resolve('/$path'));
      request.followRedirects = false;
      request.headers.removeAll(HttpHeaders.acceptEncodingHeader);
      if (gzip) request.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
      final response = await request.close();
      final headers = <String, String>{};
      response.headers.forEach(
        (name, values) => headers[name.toLowerCase()] = values.join(', '),
      );
      final body = await response.fold<List<int>>(
        [],
        (bytes, chunk) => bytes..addAll(chunk),
      );
      return (status: response.statusCode, headers: headers, body: body);
    } on IOException catch (error, stack) {
      Error.throwWithStackTrace(
        SmokeFailure('the API at $app does not answer for /$path: $error'),
        stack,
      );
    }
  }

  try {
    final files = filesToCheck(manifest.readAsStringSync());
    final problems = <String>[];
    for (final file in files) {
      final onDisk = File('${root.path}/${file.path}');
      final gz = File('${onDisk.path}.gz');
      for (final acceptsGzip in [true, false]) {
        final answer = await get(file.path, gzip: acceptsGzip);
        problems.addAll([
          for (final problem in servedProblems(
            file,
            status: answer.status,
            headers: answer.headers,
            body: answer.body,
            content: onDisk.readAsBytesSync(),
            packed: gz.existsSync() ? gz.readAsBytesSync() : null,
            acceptsGzip: acceptsGzip,
            tls: app.scheme == 'https',
          ))
            '/${file.path}${acceptsGzip ? ' (gzip accepted)' : ''}: $problem',
        ]);
      }
    }

    // A route of the app is no file: the server answers with the app.
    final route = await get('sign-in', gzip: false);
    final index = File('${root.path}/index.html').readAsBytesSync();
    if (route.status != HttpStatus.ok || !_same(route.body, index)) {
      problems.add('/sign-in: the server does not answer with index.html');
    } else if (route.headers['cache-control'] != cacheRevalidated) {
      problems.add('/sign-in: `cache-control` is not "$cacheRevalidated"');
    }
    // A file that is not there is missing, not the app: a browser that asks for an
    // old script must not get HTML.
    final missing = await get('main.dart.00000000.js', gzip: false);
    if (missing.status != HttpStatus.notFound) {
      problems.add(
        '/main.dart.00000000.js: the status is ${missing.status}, not 404',
      );
    }
    if (problems.isNotEmpty) {
      throw SmokeFailure(
        'the API does not serve the web build as the app needs it:\n  '
        '${problems.join('\n  ')}',
      );
    }
    return files.length;
  } finally {
    client.close(force: true);
  }
}

/// Opens the app and waits for the sign-in screen, on the build expected.
Future<void> _start(
  WebDriver driver,
  String appUrl, {
  required bool wasm,
}) async {
  await driver.get('$appUrl/');
  await _enableSemantics(driver);
  await _waitForText(driver, _signInButton);

  // The loader keeps the WebAssembly renderer here when it chose that build.
  final ranWasm = await driver.execute(
    'return window._flutter_skwasmInstance !== undefined;',
    [],
  );
  if (ranWasm != wasm) {
    throw SmokeFailure(
      wasm
          ? 'Chrome got the JavaScript build, not the WebAssembly one'
          : 'the browser got the WebAssembly build, not the JavaScript one',
    );
  }

  // The policy is the one tool/web_csp.dart wrote: the app's own origin, no other.
  final policy = await driver.execute(_readPolicy, []);
  if (policy is! String || !policy.contains("default-src 'self'")) {
    throw const SmokeFailure('the page has no Content-Security-Policy');
  }
  if (!policy.split('; ').contains("connect-src 'self'") ||
      policy.contains('://')) {
    throw SmokeFailure('the policy allows more than the own origin: $policy');
  }

  // The headers the server sent made the page cross-origin isolated.
  if (await driver.execute('return self.crossOriginIsolated === true;', []) !=
      true) {
    throw const SmokeFailure('the page is not cross-origin isolated');
  }
}

/// Types text the bundled font cannot draw and expects its fonts to come from the
/// app, and only then.
Future<void> _expectFallbackFontsOnDemand(
  WebDriver driver,
  String appUrl,
) async {
  Future<List<String>> fetchedFonts() async => [
    for (final url in await driver.execute(_fontRequests, []) as List<Object?>)
      '$url',
  ];
  final early = await fetchedFonts();
  if (early.isNotEmpty) {
    throw SmokeFailure(
      'fonts were fetched before any text needed them: $early',
    );
  }

  // Japanese and Arabic: neither is in Roboto.
  final field = await driver.findElement(
    const By.cssSelector('input:not([type="password"])'),
  );
  await field.click();
  // Clicking the semantic <input> sets document.activeElement immediately,
  // before Flutter processes SemanticsAction.focus and runs
  // SemanticsTextEditingStrategy.activate() (which attaches the `input`
  // listener, resets the element to the initial editing state, and finally
  // applies EditableTextStyle via `style.font`). Waiting for `style.fontFamily`
  // ensures Flutter is listening before CDP Input.insertText runs.
  await _waitFor(
    () async =>
        await driver.execute(
          'const el = document.activeElement; '
          'return el?.tagName === "INPUT" && el.style.fontFamily !== "";',
          [],
        ) ==
        true,
    'clicking the input did not activate text editing',
  );
  // WebDriver `sendKeys` relies on OS keyboard layout mappings, which drop
  // non-ASCII characters in headless Chrome on Linux. CDP `Input.insertText`
  // commits Unicode text directly to the focused input on every platform.
  final _ = await driver.postRequest('goog/cdp/execute', {
    'cmd': 'Input.insertText',
    'params': {'text': '日本語 مرحبا'},
  });
  await _waitFor(
    () async => (await fetchedFonts()).isNotEmpty,
    'no fallback font was fetched for text the bundled font lacks',
  );
  final foreign = [
    for (final url in await fetchedFonts())
      if (!url.startsWith('$appUrl/fallback-fonts/')) url,
  ];
  if (foreign.isNotEmpty) {
    throw SmokeFailure('fonts came from somewhere else than the app: $foreign');
  }
  await field.clear();
}

Future<void> _signInThroughProvider(WebDriver driver, String appUrl) async {
  await _clickText(driver, _signInButton);

  // Authelia's own sign-in page.
  await _waitFor(
    () async => (await driver.currentUrl).startsWith('$_provider/'),
    'the page did not go to the identity provider',
  );
  await _waitForElement(driver, '#username-textfield');
  await (await driver.findElement(const By.cssSelector('#username-textfield')))
      .sendKeys(_alice.username);
  await (await driver.findElement(const By.cssSelector('#password-textfield')))
      .sendKeys(_alice.password);
  await (await driver.findElement(const By.cssSelector('#sign-in-button')))
      .click();

  // Back in the app, signed in with the name the provider sent.
  await _waitFor(
    () async => (await driver.currentUrl) == '$appUrl/',
    'the page did not come back to the app',
  );
  await _enableSemantics(driver);
  await _waitForText(driver, 'Hello, ${_alice.displayName}');

  // The session is an HttpOnly cookie: scripts see neither it nor a token.
  final visible = await driver.execute(
    'return document.cookie + " " + JSON.stringify(Object.keys(localStorage));',
    [],
  );
  if ('$visible'.toLowerCase().contains('session') ||
      '$visible'.toLowerCase().contains('token')) {
    throw SmokeFailure('a script can read the session: $visible');
  }
}

Future<void> _expectQuietConsole(WebDriver driver) async {
  final problems = [
    await for (final entry in driver.logs.get(LogType.browser))
      if (_isProblem(entry)) '${entry.level}: ${entry.message}',
  ];
  if (problems.isNotEmpty) {
    throw SmokeFailure('the browser reported:\n  ${problems.join('\n  ')}');
  }
}

/// The address of every request and every socket in [events], the messages of
/// Chrome's performance log: what the pages asked the network for.
///
/// `data:` and `blob:` addresses name bytes the page already holds, and are left out.
List<Uri> requestedUrls(Iterable<String> events) {
  final urls = <Uri>[];
  for (final event in events) {
    final url = switch (jsonDecode(event)) {
      {
        'message': {
          'method': 'Network.requestWillBeSent',
          'params': {'request': {'url': final String url}},
        },
      } =>
        url,
      {
        'message': {
          'method': 'Network.webSocketCreated' || 'Network.webTransportCreated',
          'params': {'url': final String url},
        },
      } =>
        url,
      _ => null,
    };
    final parsed = url == null ? null : Uri.tryParse(url);
    if (parsed == null || parsed.scheme == 'data' || parsed.scheme == 'blob') {
      continue;
    }
    urls.add(parsed);
  }
  return urls;
}

/// Of [urls], the ones that do not belong to an origin in [allowed].
List<Uri> foreignUrls(List<Uri> urls, List<String> allowed) {
  // Scheme, host and port: `Uri.origin` knows http and https only, and a socket
  // (`wss:`) is a request too.
  String origin(Uri url) => '${url.scheme}://${url.host}:${url.port}';
  final origins = {for (final allowed in allowed) origin(Uri.parse(allowed))};
  return [
    for (final url in urls)
      if (!url.hasAuthority || !origins.contains(origin(url))) url,
  ];
}

/// Fails when the browser asked anything of an origin that is not in [allowed]. It
/// reads Chrome's own record of the network, so a request counts whether it was
/// answered, blocked or failed, and whoever made it: the page, a worker, the loader.
Future<void> _expectOwnOriginOnly(
  WebDriver driver,
  List<String> allowed,
) async {
  final urls = requestedUrls([
    await for (final entry in driver.logs.get(LogType.performance))
      ?entry.message,
  ]);
  if (urls.isEmpty) {
    throw const SmokeFailure(
      'the browser recorded no request: nothing was checked',
    );
  }
  final foreign = foreignUrls(urls, allowed);
  if (foreign.isNotEmpty) {
    throw SmokeFailure(
      'the browser talked to more than ${allowed.join(' and ')}:\n  '
      '${foreign.toSet().join('\n  ')}',
    );
  }
}

/// A console error is a failure, except the 401 that tells a signed-out app so.
bool _isProblem(LogEntry entry) {
  final message = entry.message ?? '';
  if (message.contains('Content Security Policy') ||
      message.contains('Refused to') ||
      // The engine's warnings about a fallback font it could not load.
      message.contains('permanently unavailable') ||
      message.contains('Failed to parse font')) {
    return true;
  }
  if (entry.level != 'SEVERE') return false;
  return !RegExp(r'/v1/me - Failed to load resource: .* status of 401')
      .hasMatch(message);
}

Future<WebDriver> _connect(
  int port,
  String chrome,
  Map<String, Object?> preferences,
) async {
  const disabledFeatures =
      'NetworkTimeServiceQuerying,OptimizationHints,MediaRouter';
  final spkiPin = await _autheliaKeyHash();
  final uri = Uri.parse('http://localhost:$port/');
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (true) {
    try {
      return await createDriver(
        uri: uri,
        spec: WebDriverSpec.W3c,
        desired: {
          'browserName': 'chrome',
          // The console, and every request the browser makes.
          'goog:loggingPrefs': {'browser': 'ALL', 'performance': 'ALL'},
          'goog:chromeOptions': {
            'binary': chrome,
            'prefs': preferences,
            'args': [
              '--headless=new',
              '--window-size=1280,800',
              // Headless Linux runners have no GPU, and Chrome disables software
              // WebGL unless SwiftShader is opted in; skwasm requires WebGL
              // (same flags as Flutter's own `web_driver_service.dart`).
              if (Platform.isLinux) ...[
                '--use-gl=angle',
                '--use-angle=swiftshader',
                '--enable-unsafe-swiftshader',
                '--disable-gpu-sandbox',
              ],
              // Chrome contacts nothing on its own account: no component updates,
              // no time service, no hints, no device discovery.
              '--disable-component-update',
              '--disable-features=$disabledFeatures',
              // Chrome trusts the local Authelia certificate, and only that one: the
              // flag pins it by the hash of its public key.
              '--ignore-certificate-errors-spki-list=$spkiPin',
            ],
          },
        },
      );
    } on SocketException {
      // chromedriver is still starting.
      if (DateTime.now().isAfter(deadline)) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }
}

Future<String> _autheliaKeyHash() async {
  const command =
      'openssl x509 -in $_autheliaCertificate -pubkey -noout '
      '| openssl pkey -pubin -outform der '
      '| openssl dgst -sha256 -binary | openssl base64';
  final result = await Process.run('sh', ['-c', command]);
  if (result.exitCode != 0) {
    throw const SmokeFailure(
      'cannot read $_autheliaCertificate: run `make up` first',
    );
  }
  return (result.stdout as String).trim();
}

/// Flutter builds its accessibility tree in the page only when asked. The tree is how
/// this test finds texts and buttons, as a screen reader does.
Future<void> _enableSemantics(WebDriver driver) async {
  await _waitForElement(driver, 'flt-semantics-placeholder');
  await driver.execute(
    'document.querySelector("flt-semantics-placeholder").click();',
    [],
  );
}

const _storageWorks = '''
try {
  window.localStorage.getItem('garrison.theme');
  return true;
} catch (error) {
  return false;
}
''';

/// Every font file the page fetched so far, by URL. The bundled fonts are assets of
/// the build; anything else with a font's extension is a fallback font.
const _fontRequests = '''
return performance.getEntriesByType('resource')
  .map((entry) => entry.name)
  .filter((url) => /\\.(woff2?|ttf|otf)(\\?|\$)/.test(url) && !url.includes('/assets/'));
''';

const _readPolicy = '''
return document.querySelector(
  'meta[http-equiv="Content-Security-Policy"]')?.content ?? '';
''';

const _findByText = '''
const wanted = arguments[0];
for (const node of document.querySelectorAll('flt-semantics, flt-semantics *')) {
  const label = node.getAttribute('aria-label') ?? '';
  const own = [...node.childNodes]
    .filter((child) => child.nodeType === Node.TEXT_NODE)
    .map((child) => child.textContent).join('');
  if (label === wanted || own.trim() === wanted) return node;
}
return null;
''';

Future<void> _waitForText(WebDriver driver, String text) => _waitFor(
  () async => await driver.execute(_findByText, [text]) != null,
  'the text "$text" did not appear',
);

Future<void> _clickText(WebDriver driver, String text) async {
  final element = await driver.execute(_findByText, [text]);
  if (element is! WebElement) {
    throw SmokeFailure('nothing to click for "$text"');
  }
  await element.click();
}

Future<void> _waitForElement(WebDriver driver, String selector) => _waitFor(
  () async =>
      await driver.execute(
        'return document.querySelector(arguments[0]) !== null;',
        [selector],
      ) ==
      true,
  '`$selector` did not appear',
);

Future<void> _waitFor(Future<bool> Function() done, String failure) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (!await done()) {
    if (DateTime.now().isAfter(deadline)) throw SmokeFailure(failure);
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
}

/// What the smoke test found wrong.
final class const SmokeFailure(final String message) implements Exception {
  @override
  String toString() => message;
}
