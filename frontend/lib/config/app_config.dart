import 'package:flutter/foundation.dart';
import 'package:garrison/utils/server_url_policy.dart';

/// Build-time settings, passed with `--dart-define` (see the Makefile).
///
/// They are compiled into the app and ship to every client: never put a secret in one.
/// This is the only file that reads the build environment.
final class const AppConfig({
  /// Base URL of the garrison API the build was made for, without a trailing slash.
  ///
  /// Null in every build released for more than one server: the web app talks to the
  /// origin it is loaded from, and elsewhere the person names the server.
  final Uri? apiUrl,

  /// The app's version, as in `pubspec.yaml`.
  ///
  /// Names the release in error reports.
  final String version = 'dev',

  /// Custom URI scheme for native single sign-on callbacks (RFC 8252, section 7.1).
  ///
  /// The server redirects Android, iOS and macOS browser sessions to
  /// `<authCallbackScheme>:/auth/callback`.
  final String authCallbackScheme = defaultAuthCallbackScheme,
}) {
  /// Default reverse-domain scheme when `AUTH_CALLBACK_SCHEME` is not passed at build time.
  static const defaultAuthCallbackScheme = 'dev.sideral.garrison';

  factory fromEnvironment() => AppConfig.parse(
    // ignore: do_not_use_environment, this is the one place that reads it.
    apiUrl: const String.fromEnvironment('API_URL'),
    // ignore: do_not_use_environment, this is the one place that reads it.
    version: const String.fromEnvironment('APP_VERSION'),
    // ignore: do_not_use_environment, this is the one place that reads it.
    authCallbackScheme: const String.fromEnvironment('AUTH_CALLBACK_SCHEME'),
    release: kReleaseMode,
    web: kIsWeb,
  );

  /// Parses and validates raw build-time values.
  ///
  /// [apiUrl], [version] and [authCallbackScheme] are all optional. A [release] build
  /// never accepts `http` (matching `parseServerUrl`), and on the [web] it is given no
  /// API at all: it talks to the origin it is loaded from, which is all its
  /// Content-Security-Policy allows.
  factory parse({
    required String apiUrl,
    required String version,
    required String authCallbackScheme,
    required bool release,
    required bool web,
    bool? allowEmulatorHost,
  }) {
    final api = _optionalUrl(
      'API_URL',
      apiUrl,
      release: release,
      allowEmulatorHost: allowEmulatorHost,
    );
    if (api != null && release && web) {
      throw const FormatException(
        'API_URL must not be set when building a release for the web',
      );
    }
    return AppConfig(
      apiUrl: api,
      version: version.isEmpty ? 'dev' : version,
      authCallbackScheme: _parseCallbackScheme(authCallbackScheme),
    );
  }

  static const _maxCallbackSchemeLength = 253;
  static final _reverseDomainScheme = RegExp(
    r'^[a-z][a-z0-9-]*(\.[a-z0-9-]+)+$',
  );

  static String _parseCallbackScheme(String value) {
    if (value.isEmpty) return defaultAuthCallbackScheme;
    if (value.length > _maxCallbackSchemeLength ||
        !_reverseDomainScheme.hasMatch(value)) {
      throw const FormatException(
        'AUTH_CALLBACK_SCHEME must be a lowercase reverse-domain URI scheme',
      );
    }
    return value;
  }

  static Uri? _optionalUrl(
    String name,
    String value, {
    required bool release,
    bool? allowEmulatorHost,
  }) {
    if (value.isEmpty) return null;
    if (notInServerUrl.hasMatch(value)) {
      throw FormatException('$name is not an http(s) URL');
    }
    final schemeEnd = value.indexOf('://');
    if (schemeEnd < 0) {
      throw FormatException('$name is not an http(s) URL');
    }
    final authority = value
        .substring(schemeEnd + 3)
        .split(RegExp('[/?#]'))
        .first;
    final url = Uri.tryParse(value);
    if (url == null ||
        !url.hasAuthority ||
        url.host.isEmpty ||
        url.host.contains('%') ||
        authority.contains('@') ||
        url.port < 1 ||
        url.port > 65535 ||
        (url.scheme != 'http' && url.scheme != 'https') ||
        url.hasQuery ||
        url.hasFragment) {
      throw FormatException('$name is not an http(s) URL');
    }
    if (url.scheme == 'http' &&
        !isAllowedHttpServerHost(
          url.host,
          release: release,
          allowEmulatorHost: allowEmulatorHost,
        )) {
      throw FormatException(
        '$name must use https (or loopback in non-release builds)',
      );
    }
    final path = url.path.replaceFirst(RegExp(r'/+$'), '');
    return Uri(
      scheme: url.scheme,
      host: url.host,
      port: url.hasPort ? url.port : null,
      path: path,
    );
  }
}
