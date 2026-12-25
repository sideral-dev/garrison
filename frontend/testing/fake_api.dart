import 'dart:async';
import 'dart:convert';

import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A stand-in for the garrison API: it answers requests from a table and records them.
///
/// A request no answer was set for fails the test: nothing is answered by accident.
final class FakeApi({
  /// The path prefix the API is served under, for a server that is not at the root
  /// of its host.
  final String basePath = '',
}) {
  final Map<ApiOperation, FutureOr<http.Response> Function(http.Request)>
  _answers = {};

  /// Every request the app sent, in order.
  final List<http.Request> requests = [];

  late final http.Client client = MockClient((request) async {
    requests.add(request);
    for (final MapEntry(key: operation, value: answer) in _answers.entries) {
      if (_isCallTo(operation, request)) {
        return answer(request);
      }
    }
    throw StateError('no answer set for ${request.method} ${request.url.path}');
  });

  /// The requests sent to [operation].
  List<http.Request> requestsTo(ApiOperation operation) => [
    for (final request in requests)
      if (_isCallTo(operation, request)) request,
  ];

  bool _isCallTo(ApiOperation operation, http.Request request) =>
      operation.method == request.method &&
      '$basePath${operation.path}' == request.url.path;

  /// Answers [operation] with whatever [answer] returns or throws.
  void on(
    ApiOperation operation,
    FutureOr<http.Response> Function(http.Request request) answer,
  ) => _answers[operation] = answer;

  /// Answers [operation] with [body] as JSON.
  void json(ApiOperation operation, Object? body, {int status = 200}) =>
      on(operation, (_) => jsonResponse(body, status: status));

  /// Answers [operation] with a problem document.
  void problem(
    ApiOperation operation,
    int status,
    ErrorCode code, {
    String? traceId,
    Map<String, String> headers = const {},
  }) => on(
    operation,
    (_) => problemResponse(status, code, traceId: traceId, headers: headers),
  );

  /// Makes [operation] fail as if the server could not be reached.
  void unreachable(ApiOperation operation) =>
      on(operation, (_) => throw http.ClientException('connection refused'));

  /// Nobody is signed in and both sign-in methods are offered.
  void signedOut({bool password = true, bool singleSignOn = true}) {
    problem(ApiOperation.getMe, 401, ErrorCode.unauthenticated);
    json(
      ApiOperation.getAuthMethods,
      authMethodsJson(password: password, singleSignOn: singleSignOn),
    );
  }

  /// [user] is signed in.
  void signedIn([Map<String, Object?> user = adminJson]) =>
      json(ApiOperation.getMe, user);
}

http.Response jsonResponse(
  Object? body, {
  int status = 200,
  Map<String, String> headers = const {},
}) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json', ...headers},
);

http.Response problemResponse(
  int status,
  ErrorCode code, {
  String? traceId,
  Map<String, String> headers = const {},
}) => jsonResponse(
  {
    'type': 'about:blank',
    'title': code.wire,
    'status': status,
    'code': code.wire,
    'traceId': ?traceId,
  },
  status: status,
  headers: {'trace-id': ?traceId, ...headers},
);

/// A server that relays no diagnostics.
const noDiagnosticsJson = <String, Object?>{'available': false, 'optIn': false};

/// [user] on a server that relays diagnostics, with the person's choice.
Map<String, Object?> withDiagnostics(
  Map<String, Object?> user, {
  required bool optIn,
}) => {
  ...user,
  'diagnostics': {'available': true, 'optIn': optIn},
};

const adminJson = <String, Object?>{
  'id': '0b0e7a1c-7d5a-4f6e-9c0a-3f1d2b4c5e6f',
  'username': 'admin',
  'displayName': 'admin',
  'role': 'admin',
  'createdAt': '2026-12-01T10:00:00Z',
  'diagnostics': noDiagnosticsJson,
};

const aliceJson = <String, Object?>{
  'id': '7c9e6679-7425-40de-944b-e07fc1f90ae7',
  'displayName': 'Alice Example',
  'email': 'alice@example.invalid',
  'role': 'user',
  'createdAt': '2026-12-02T10:00:00Z',
  'diagnostics': noDiagnosticsJson,
};

Map<String, Object?> sessionJson({
  Map<String, Object?> user = adminJson,
  String? token,
}) => {'user': user, 'expiresAt': '2026-12-31T10:00:00Z', 'token': ?token};

Map<String, Object?> authMethodsJson({
  bool password = true,
  bool singleSignOn = true,
}) => {
  'password': {'enabled': password, 'signupEnabled': false},
  'oidc': {'enabled': singleSignOn},
};
