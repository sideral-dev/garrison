import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_web_auth_2_platform_interface/flutter_web_auth_2_platform_interface.dart';
import 'package:garrison/data/services/platform/loopback_listener.dart';
import 'package:garrison/data/services/platform/system_browser.dart';
import 'package:garrison/data/services/platform/web_page.dart';
import 'package:garrison/data/services/preferences_store.dart';
import 'package:garrison/data/services/single_sign_on.dart';
import 'package:garrison/data/services/telemetry/span_exporter.dart';
import 'package:garrison/data/services/token_store.dart';
import 'package:garrison/utils/result.dart';

/// A [TokenStore] in memory, bound to the server that issued the token.
final class FakeTokenStore([this.token, this.server]) implements TokenStore {
  String? token;
  Uri? server;

  @override
  Future<String?> read(Uri server) async {
    if (this.server != null && this.server != server) return null;
    return token;
  }

  @override
  Future<void> write(Uri server, String token) async {
    this.server = server;
    this.token = token;
  }

  @override
  Future<void> clear() async {
    token = null;
    server = null;
  }
}

/// A [PreferencesStore] in memory.
final class FakePreferencesStore([Map<String, String>? values])
    implements PreferencesStore {
  final Map<String, String> values = {...?values};

  /// Runs before each read, for a test that plays a slow store.
  Future<void> Function(String key)? beforeRead;

  @override
  Future<String?> read(String key) async {
    await beforeRead?.call(key);
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> remove(String key) async => values.remove(key);
}

/// A [SystemBrowser] that records what it was asked to open.
final class FakeSystemBrowser({final bool opens = true})
    implements SystemBrowser {
  /// The URLs the app opened, in order.
  final List<Uri> opened = [];

  /// Called after each URL is opened, for a test that plays the browser.
  void Function(Uri url)? onOpen;

  @override
  Future<bool> open(Uri url) async {
    opened.add(url);
    onOpen?.call(url);
    return opens;
  }
}

/// One call of the app to the browser session of `flutter_web_auth_2`.
typedef WebAuthCall = ({
  Uri url,
  String callbackUrlScheme,
  Map<String, Object?> options,
});

/// A stand-in for the platform side of `flutter_web_auth_2` (Android, iOS, macOS): it
/// records what the app asked for, and a test plays the browser session.
final class FakeWebAuth extends FlutterWebAuth2Platform {
  final List<WebAuthCall> calls = [];
  final List<Completer<String>> _sessions = [];

  /// Whether sessions fail immediately with [MissingPluginException], simulating a
  /// platform without the plugin.
  bool missingPlugin = false;

  /// How often the app asked to end the sessions nobody answered.
  int cleared = 0;

  /// Makes this the platform the package talks to, until the test ends.
  void install() {
    final before = FlutterWebAuth2Platform.instance;
    FlutterWebAuth2Platform.instance = this;
    addTearDown(() => FlutterWebAuth2Platform.instance = before);
  }

  @override
  Future<String> authenticate({
    required String url,
    required String callbackUrlScheme,
    required Map<String, dynamic> options,
  }) {
    calls.add((
      url: Uri.parse(url),
      callbackUrlScheme: callbackUrlScheme,
      options: {...options},
    ));
    if (missingPlugin) {
      throw MissingPluginException('No implementation found for authenticate');
    }
    final session = Completer<String>();
    _sessions.add(session);
    return session.future;
  }

  @override
  Future<void> clearAllDanglingCalls() async => cleared++;

  /// The session [call] (the newest when null) ends at [link].
  void answer(String link, {int? call}) => _session(call).complete(link);

  /// The person closed the browser of session [call] (the newest when null).
  void close({int? call}) => fail('CANCELED', call: call);

  /// The platform ends session [call] (the newest when null) with error [code].
  void fail(String code, {int? call}) =>
      _session(call).completeError(PlatformException(code: code));

  Completer<String> _session(int? call) =>
      _sessions[call ?? _sessions.length - 1];
}

/// A [LoopbackCallback] in memory, for tests that cannot wait for real sockets.
///
/// A test plays the browser coming back by calling [deliver].
final class FakeLoopback({@override final int port = 49152})
    implements LoopbackCallback {
  final Completer<Map<String, String>?> _answer = Completer();

  /// Whether the listener gave its port back: after its answer, or closed.
  bool isClosed = false;

  /// The page this listener would answer with.
  String page = '';

  /// A [ListenForCallback] that hands out [listeners], in order.
  static ListenForCallback handingOut(List<FakeLoopback> listeners) {
    var next = 0;
    return ({required path, required page}) async =>
        listeners[next++]..page = page;
  }

  @override
  Future<Map<String, String>?> get answer => _answer.future;

  /// The browser asks for the callback with [query].
  void deliver(Map<String, String> query) {
    if (_answer.isCompleted) return;
    _answer.complete(query);
    isClosed = true;
  }

  @override
  Future<void> close() async {
    if (!_answer.isCompleted) _answer.complete(null);
    isClosed = true;
  }
}

/// A [SingleSignOn] a test answers for: the session code above it knows no platform.
final class ScriptedSingleSignOn implements SingleSignOn {
  final StreamController<SingleSignOnResult> _answers =
      StreamController.broadcast(sync: true);
  bool opens = true;
  int starts = 0;

  @override
  bool isAvailable = true;

  @override
  Future<bool> start() async {
    starts++;
    return opens;
  }

  @override
  Stream<SingleSignOnResult> get results => _answers.stream;

  /// The provider answers.
  void answer(SingleSignOnResult result) => _answers.add(result);

  bool get hasListener => _answers.hasListener;

  bool disposed = false;
  int cancels = 0;

  @override
  Future<void> cancel() async => cancels++;

  @override
  Future<void> dispose() async => disposed = true;
}

/// A [WebPage] that records where the app tried to go.
final class FakeWebPage({final Uri? pageOrigin}) implements WebPage {
  final List<Uri> navigations = [];
  String? language;

  @override
  Uri? get origin => pageOrigin;

  @override
  void navigateTo(Uri url) => navigations.add(url);

  @override
  void setLanguage(String tag) => language = tag;
}

/// A [SpanExporter] that keeps every span.
final class RecordingSpanExporter implements SpanExporter {
  final List<SpanData> spans = [];
  int flushes = 0;

  @override
  void add(SpanData span) => spans.add(span);

  @override
  Future<void> flush() async => flushes++;
}

extension SentOnly<T> on Future<Result<T>> {
  /// Waits for a call in a test that is about what was sent, not what came back.
  ///
  /// A `Result` must be used; this says in the test that it is left aside on purpose.
  Future<void> get whenSent async {
    await this;
  }
}
