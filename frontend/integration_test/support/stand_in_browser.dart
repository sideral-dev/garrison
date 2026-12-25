// A stand-in for the system browser in the end-to-end tests of single sign-on, where
// no person is there to type a password.
//
//   dart integration_test/support/stand_in_browser.dart <url>
//
// It does what a browser and a person do with the address the app opens: follow the
// server's redirects to the identity provider of the local stack (Authelia), sign in
// there with the documented development account, and follow the redirects back. It
// stops where a browser would:
// - at a page (the app's loopback listener on a desktop), and says `page <url>`;
// - at an address that is no web address (`dev.sideral.garrison:/auth/callback?...`,
//   which a phone's browser hands to the app), and says `link <url>`.
// Everything else is real: the app, the API, the provider.
//
// Environment:
//   GARRISON_E2E_CA        the local CA that signed the provider's certificate
//                        (default ../deploy/compose/.generated/ca.crt)
//   GARRISON_E2E_API_AS    `<address the app uses>=<address from here>`, for an app on
//                        an Android emulator: `http://10.0.2.2:18080=http://localhost:18080`
import 'dart:convert';
import 'dart:io';

/// The account of the local identity provider (deploy/compose/authelia/users.yml).
const _username = 'alice';
const _password = 'garrison-dev-password';

/// A flow has a handful of redirects. More is a loop.
const _maxSteps = 20;

Future<void> main(List<String> arguments) async {
  if (arguments.length != 1) {
    stderr.writeln('usage: dart stand_in_browser.dart <url>');
    exitCode = 64;
    return;
  }
  final environment = Platform.environment;
  final context = SecurityContext(withTrustedRoots: true)
    ..setTrustedCertificates(
      environment['GARRISON_E2E_CA'] ?? '../deploy/compose/.generated/ca.crt',
    );
  final client = HttpClient(context: context);
  try {
    final end = await browse(
      client,
      Uri.parse(arguments.single),
      apiAs: environment['GARRISON_E2E_API_AS'],
    );
    stdout.writeln(end);
  } on StandInFailure catch (failure) {
    stderr.writeln('stand-in browser: ${failure.message}');
    exitCode = 1;
  } on IOException catch (error) {
    stderr.writeln('stand-in browser: $error');
    exitCode = 1;
  } finally {
    client.close(force: true);
  }
}

/// Why the stand-in could not finish what a person would have.
final class const StandInFailure(final String message) implements Exception;

/// Goes to [start] and on from there, signing in at the provider on the way. Returns
/// `page <url>` or `link <url>`: where it ended.
Future<String> browse(HttpClient client, Uri start, {String? apiAs}) async {
  final cookies = <String, Map<String, String>>{};
  var url = _seenFromHere(start, apiAs);
  for (var step = 0; step < _maxSteps; step++) {
    stderr.writeln('GET ${url.origin}${url.path}');
    final response = await _send(client, 'GET', url, cookies);
    final location = response.headers.value(HttpHeaders.locationHeader);
    if (response.statusCode >= 300 &&
        response.statusCode < 400 &&
        location != null) {
      await response.drain<void>();
      final next = url.resolve(location);
      // What a phone's browser hands to the app that owns the scheme.
      if (next.scheme != 'http' && next.scheme != 'https') return 'link $next';
      url = _seenFromHere(next, apiAs);
      continue;
    }
    final body = await utf8.decodeStream(response);
    if (response.statusCode != HttpStatus.ok) {
      throw StandInFailure(
        '${url.origin}${url.path} answered ${response.statusCode}: '
        '${body.length > 300 ? body.substring(0, 300) : body}',
      );
    }
    // The provider's sign-in page: a person types their name and password.
    final flow = url.queryParameters['flow_id'];
    if (flow == null) return 'page $url';
    url = await _signIn(client, url, flow, cookies);
  }
  throw const StandInFailure('too many redirects');
}

/// Signs in on the provider's page at [page], as its form does, and returns where the
/// provider sends the browser next.
Future<Uri> _signIn(
  HttpClient client,
  Uri page,
  String flow,
  Map<String, Map<String, String>> cookies,
) async {
  final form = page.replace(path: '/api/firstfactor', query: '');
  stderr.writeln('POST ${form.origin}${form.path} as $_username');
  final response = await _send(
    client,
    'POST',
    form,
    cookies,
    json: {
      'username': _username,
      'password': _password,
      'keepMeLoggedIn': false,
      'flow': page.queryParameters['flow'],
      'flowID': flow,
    },
  );
  final body = await utf8.decodeStream(response);
  final redirect = switch (_decode(body)) {
    {'status': 'OK', 'data': {'redirect': final String redirect}} => redirect,
    _ => null,
  };
  if (response.statusCode != HttpStatus.ok || redirect == null) {
    throw StandInFailure(
      'the provider did not sign $_username in: ${response.statusCode} '
      '${body.length > 300 ? body.substring(0, 300) : body}',
    );
  }
  return page.resolve(redirect);
}

Object? _decode(String body) {
  try {
    return jsonDecode(body);
  } on FormatException {
    return null;
  }
}

/// One request, with the cookies of its host, as a browser keeps them. Redirects are
/// not followed here: each one is a step of its own.
Future<HttpClientResponse> _send(
  HttpClient client,
  String method,
  Uri url,
  Map<String, Map<String, String>> cookies, {
  Map<String, Object?>? json,
}) async {
  final request = await client.openUrl(method, url);
  request.followRedirects = false;
  final jar = cookies[url.host] ?? const {};
  if (jar.isNotEmpty) {
    request.headers.set(
      HttpHeaders.cookieHeader,
      [for (final MapEntry(:key, :value) in jar.entries) '$key=$value']
          .join('; '),
    );
  }
  if (json != null) {
    request.headers.contentType = ContentType.json;
    request.add(utf8.encode(jsonEncode(json)));
  }
  final response = await request.close();
  for (final cookie in response.cookies) {
    (cookies[url.host] ??= {})[cookie.name] = cookie.value;
  }
  return response;
}

/// [url] as this program reaches it, when the app names the API by another address
/// than this machine does ([apiAs]: `<the app's>=<from here>`).
Uri _seenFromHere(Uri url, String? apiAs) {
  if (apiAs == null || apiAs.isEmpty) return url;
  final [theirs, ours] = [for (final part in apiAs.split('=')) Uri.parse(part)];
  if (url.origin != theirs.origin) return url;
  return url.replace(scheme: ours.scheme, host: ours.host, port: ours.port);
}
