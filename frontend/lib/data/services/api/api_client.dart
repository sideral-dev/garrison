import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:garrison/data/services/api/api_error.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/data/services/api/slow_requests.dart';
import 'package:garrison/data/services/telemetry/tracer.dart';
import 'package:garrison/data/services/token_store.dart';
import 'package:garrison/utils/result.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

/// The only code that calls the garrison API.
///
/// Every request goes to the server [chosenServer] names at that moment, and gets:
/// - a span, sent as the W3C `traceparent` header so the backend joins the trace
///   (the header alone for the app's own diagnostics, see [relay]);
/// - the session: a cookie on web (the browser adds it), a bearer token elsewhere;
/// - timing: a request in flight for too long shows the slow-connection notice;
/// - a deadline, and for `GET` a retry when the network or the server failed.
///
/// No redirect is followed. An API never redirects, so a redirect means a wrong
/// address, a captive portal or a proxy, and the session must not travel on to it.
/// Outside the web the redirect arrives as its 3xx status; a browser refuses it and
/// reports a failed request. Either way it is a failure.
///
/// The HTTP client it is given must report every transport failure as an
/// [http.ClientException] (see `createApiHttpClient`).
///
/// A failure is always an [ApiError] inside a [Failure], never a thrown exception.
/// Repositories call it; views and view models never do.
final class ApiClient({
  required final http.Client _httpClient,
  required final TokenStore _tokens,
  required final Tracer _tracer,
  required final SlowRequestTracker _slowRequests,

  /// How long one attempt may take.
  final Duration timeout = const Duration(seconds: 30),

  /// The pause before each retry of a `GET`.
  ///
  /// Its length is the number of retries.
  final List<Duration> retryDelays = const [
    Duration(milliseconds: 300),
    Duration(milliseconds: 900),
  ],
}) {
  /// Maximum response body size buffered from the API (4 MiB).
  static const maxResponseBytes = 4 * 1024 * 1024;

  /// Called when the server refuses the session of a request that needs one.
  void Function()? onSessionRefused;

  /// The chosen server's base URL, without a trailing slash.
  ///
  /// It is asked at every request, so a request never goes to a server chosen earlier.
  /// `ServerRepository` sets it. While it is unset or answers null, no server is
  /// chosen and every call fails without sending anything.
  Uri? Function()? chosenServer;

  /// Calls [operation] and reads its JSON answer with [parse].
  ///
  /// [parse] gets null when the answer has no body.
  ///
  /// [server] sends the call to another server than the chosen one, to ask an address
  /// whether a garrison server answers there. Such a call never carries the session.
  @useResult
  Future<Result<T>> send<T>(
    ApiOperation operation, {
    Map<String, Object?>? body,
    required T Function(Object? json) parse,
    Uri? server,
  }) async {
    final target = server ?? chosenServer?.call();
    if (target == null) {
      return const Result.failure(ApiError.network());
    }
    final isChosen = server == null;
    final retries = operation.method == 'GET'
        ? retryDelays
        : const <Duration>[];
    final content = body == null
        ? null
        : (bytes: utf8.encode(jsonEncode(body)), type: 'application/json');
    for (var attempt = 0; ; attempt++) {
      if (isChosen && chosenServer?.call() != target) {
        return const Result.failure(ApiError.network());
      }
      final (result, :retryable) = await _attempt(
        operation,
        content,
        parse,
        target,
        isChosen: isChosen,
        recorded: true,
      );
      if (retryable && attempt < retries.length) {
        await Future<void>.delayed(retries[attempt]);
        if (isChosen && chosenServer?.call() != target) {
          return const Result.failure(ApiError.network());
        }
        continue;
      }
      _noticeRefusal(operation, result, target, isChosen: isChosen);
      return result;
    }
  }

  /// Hands the app's own diagnostics to [operation], one of the two relays: [body] as
  /// it is, said to be of [contentType].
  ///
  /// The request carries the session and a `traceparent` like any other. Unlike
  /// [send] it leaves no span, because sending spans would then make spans for ever;
  /// it does not count for the slow-connection notice, because nobody waits for it;
  /// and it is sent once.
  @useResult
  Future<Result<void>> relay(
    ApiOperation operation, {
    required List<int> body,
    required String contentType,
  }) async {
    final target = chosenServer?.call();
    if (target == null) {
      return const Result.failure(ApiError.network());
    }
    final (result, retryable: _) = await _attempt(
      operation,
      (bytes: body, type: contentType),
      (_) {},
      target,
      isChosen: true,
      recorded: false,
    );
    _noticeRefusal(operation, result, target, isChosen: true);
    return result;
  }

  /// Tells the session when the chosen server refused it.
  void _noticeRefusal(
    ApiOperation operation,
    Result<Object?> result,
    Uri target, {
    required bool isChosen,
  }) {
    if (result case Failure(error: ApiError(code: ErrorCode.unauthenticated))
        when operation.needsSession &&
            isChosen &&
            chosenServer?.call() == target) {
      onSessionRefused?.call();
    }
  }

  /// Runs one exchange with the server.
  ///
  /// `retryable` says the failure may be passing: the server was not reached, or
  /// answered 5xx. A request that ran out of time is not tried again: the person has
  /// waited long enough. When [recorded] is false, the request leaves no span and
  /// does not trigger the slow-connection notice (see [relay]).
  Future<(Result<T>, {bool retryable})> _attempt<T>(
    ApiOperation operation,
    ({List<int> bytes, String type})? body,
    T Function(Object? json) parse,
    Uri server, {
    required bool isChosen,
    required bool recorded,
  }) async {
    final span = _tracer.startRequest(
      operation.method,
      operation.path,
      recorded: recorded,
    );
    final id = Object();
    if (recorded) _slowRequests.started(id);
    // Completing it ends the request, so one that ran out of time does not stay open.
    final abort = Completer<void>();
    try {
      final response = await _sendWithToken(
        operation,
        body,
        server,
        span: span,
        abort: abort,
        isChosen: isChosen,
      ).timeout(timeout);
      if (response == null) {
        span.end(null);
        return (
          Result<T>.failure(ApiError.network(traceId: span.traceId)),
          retryable: false,
        );
      }
      span.end(response.statusCode);

      final traceId = response.headers['trace-id'] ?? span.traceId;
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return (
          Result<T>.failure(
            ApiError.fromResponse(
              status: response.statusCode,
              headers: response.headers,
              body: utf8.decode(response.bodyBytes, allowMalformed: true),
              traceId: traceId,
            ),
          ),
          retryable: response.statusCode >= 500,
        );
      }
      try {
        final text = utf8.decode(response.bodyBytes);
        return (
          Result.ok(parse(text.isEmpty ? null : jsonDecode(text))),
          retryable: false,
        );
      } on FormatException {
        // A success whose body breaks the contract is the server's fault.
        return (
          Result<T>.failure(
            ApiError.malformed(status: response.statusCode, traceId: traceId),
          ),
          retryable: false,
        );
      }
    } on _ResponseTooLarge catch (error) {
      span.end(error.statusCode);
      return (
        Result<T>.failure(
          ApiError.malformed(
            status: error.statusCode,
            traceId: error.traceId ?? span.traceId,
          ),
        ),
        retryable: false,
      );
    } on http.ClientException {
      span.end(null);
      return (
        Result<T>.failure(ApiError.network(traceId: span.traceId)),
        retryable: true,
      );
    } on TimeoutException {
      if (!abort.isCompleted) abort.complete();
      span.end(null);
      return (
        Result<T>.failure(ApiError.network(traceId: span.traceId)),
        retryable: false,
      );
    } finally {
      if (recorded) _slowRequests.finished(id);
    }
  }

  Future<http.Response?> _sendWithToken(
    ApiOperation operation,
    ({List<int> bytes, String type})? body,
    Uri server, {
    required RequestSpan span,
    required Completer<void> abort,
    required bool isChosen,
  }) async {
    final request =
        http.AbortableRequest(
            operation.method,
            server.replace(path: '${server.path}${operation.path}'),
            abortTrigger: abort.future,
          )
          ..followRedirects = false
          ..headers['accept'] = 'application/json'
          ..headers['traceparent'] = span.header;
    if (operation.needsSession && isChosen) {
      final token = await _tokens.read(server);
      // Re-verify after the async keystore read so a token is never sent after a server switch.
      if (chosenServer?.call() != server) return null;
      if (token != null) {
        request.headers['authorization'] = 'Bearer $token';
      }
    }
    if (body != null) {
      request
        ..headers['content-type'] = body.type
        ..bodyBytes = body.bytes;
    }
    return _exchange(request, abort);
  }

  Future<http.Response> _exchange(
    http.BaseRequest request,
    Completer<void> abort,
  ) async {
    final streamed = await _httpClient.send(request);
    final declared = streamed.contentLength;
    if (declared != null && declared > maxResponseBytes) {
      if (!abort.isCompleted) abort.complete();
      throw _ResponseTooLarge(
        streamed.statusCode,
        streamed.headers['trace-id'],
      );
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in streamed.stream) {
      if (builder.length + chunk.length > maxResponseBytes) {
        if (!abort.isCompleted) abort.complete();
        throw _ResponseTooLarge(
          streamed.statusCode,
          streamed.headers['trace-id'],
        );
      }
      builder.add(chunk);
    }
    return http.Response.bytes(
      builder.takeBytes(),
      streamed.statusCode,
      request: streamed.request,
      headers: streamed.headers,
      isRedirect: streamed.isRedirect,
      persistentConnection: streamed.persistentConnection,
      reasonPhrase: streamed.reasonPhrase,
    );
  }
}

final class const _ResponseTooLarge(final int statusCode, final String? traceId)
    implements Exception;
