import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/api/api_error.dart';

void main() {
  ApiError fromResponse({
    int status = 400,
    Map<String, String> headers = const {},
    Object? body,
    String? raw,
    String? traceId,
  }) => ApiError.fromResponse(
    status: status,
    headers: headers,
    body: raw ?? (body == null ? '' : jsonEncode(body)),
    traceId: traceId,
  );

  test('a problem document becomes its code, trace ID, fields and detail', () {
    final error = fromResponse(
      body: {
        'type': 'about:blank',
        'title': 'Bad Request',
        'status': 400,
        'code': 'invalid_request',
        'detail': 'username is too short',
        'traceId': 'aaaabbbbccccddddaaaabbbbccccdddd',
        'errors': [
          {'field': '/username', 'code': 'too_short'},
          'not a field error',
          {'field': '/password', 'code': 'required', 'detail': 'missing'},
        ],
      },
      headers: {'trace-id': 'from-header'},
    );

    expect(error.code, ErrorCode.invalidRequest);
    expect(error.status, 400);
    expect(error.traceId, 'aaaabbbbccccddddaaaabbbbccccdddd');
    expect(error.detail, 'username is too short');
    expect(error.fields.map((field) => field.field), [
      '/username',
      '/password',
    ]);
    expect(error.isOffline, isFalse);
  });

  test('an unknown code from a newer server is internal', () {
    expect(
      fromResponse(body: {'code': 'quota_exceeded'}).code,
      ErrorCode.internal,
    );
  });

  test('a body that is not a problem document still gives an error', () {
    expect(fromResponse(status: 502, raw: '<html>').code, ErrorCode.internal);
    expect(fromResponse(status: 503, raw: '').code, ErrorCode.unavailable);
    expect(fromResponse(status: 500, raw: '[1]').code, ErrorCode.internal);
    expect(fromResponse(status: 500, raw: '"x"').fields, isEmpty);
  });

  test('the trace ID falls back to the header, then to the request', () {
    expect(fromResponse(headers: {'trace-id': 'h'}, traceId: 'r').traceId, 'h');
    expect(fromResponse(traceId: 'r').traceId, 'r');
    expect(fromResponse().traceId, isNull);
  });

  test('Retry-After is read when it is a positive number of seconds', () {
    Duration? retryAfter(String value) =>
        fromResponse(status: 429, headers: {'retry-after': value}).retryAfter;

    expect(retryAfter('30'), const Duration(seconds: 30));
    expect(retryAfter('0'), isNull);
    expect(retryAfter('-5'), isNull);
    expect(retryAfter('soon'), isNull);
  });

  test('a network failure is unavailable with status 0', () {
    const error = ApiError.network(traceId: 't');
    expect(error.code, ErrorCode.unavailable);
    expect(error.isOffline, isTrue);
    expect(error.traceId, 't');
  });

  test('the text of an error never holds the server detail', () {
    final error = fromResponse(
      status: 401,
      body: {'code': 'invalid_credentials', 'detail': 'password hunter2'},
    );
    expect(error.toString(), 'ApiError(401 invalid_credentials)');
  });

  test('value equality compares fields element-wise', () {
    final a = fromResponse(
      body: {
        'code': 'invalid_request',
        'errors': [
          {'field': '/username', 'code': 'too_short'},
        ],
      },
    );
    final b = fromResponse(
      body: {
        'code': 'invalid_request',
        'errors': [
          {'field': '/username', 'code': 'too_short'},
        ],
      },
    );
    final c = fromResponse(
      body: {
        'code': 'invalid_request',
        'errors': [
          {'field': '/username', 'code': 'required'},
        ],
      },
    );
    expect(a, equals(b));
    expect(a.hashCode, equals(b.hashCode));
    expect(a, isNot(equals(c)));
  });
}
