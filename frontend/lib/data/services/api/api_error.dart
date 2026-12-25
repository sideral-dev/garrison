import 'dart:convert';

import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:meta/meta.dart';

export 'package:garrison/data/services/api/api_models.g.dart'
    show ErrorCode, FieldError;

/// A failed API call.
///
/// [code] is the stable error code of the API contract. Show the user its translation,
/// never [detail]. A code this app does not know, sent by a newer server, becomes
/// [ErrorCode.internal], as the contract asks.
@immutable
final class const ApiError({
  required final ErrorCode code,

  /// The HTTP status, or 0 when the server could not be reached at all.
  required final int status,

  /// Trace ID of the failed request, to quote in a report.
  final String? traceId,
  final List<FieldError> fields = const [],

  /// How long to wait before trying again, for [ErrorCode.rateLimited].
  final Duration? retryAfter,

  /// English explanation from the server.
  ///
  /// For logs and reports, never for display.
  final String? detail,
}) implements Exception {
  /// The server could not be reached, or did not answer in time.
  const new network({String? traceId})
    : this(code: ErrorCode.unavailable, status: 0, traceId: traceId);

  /// The server answered with something the contract does not allow.
  const new malformed({required int status, String? traceId})
    : this(code: ErrorCode.internal, status: status, traceId: traceId);

  /// Builds the error from a failed response.
  ///
  /// [body] may be empty or not JSON.
  factory fromResponse({
    required int status,
    required Map<String, String> headers,
    required String body,
    String? traceId,
  }) {
    final problem = _decodeObject(body);
    final seconds = int.tryParse(headers['retry-after'] ?? '');
    final fieldErrors = <FieldError>[];
    if (problem['errors'] case final List<Object?> errors) {
      for (final error in errors) {
        try {
          fieldErrors.add(FieldError.fromJson(error));
        } on FormatException {
          // One unreadable entry does not hide the others.
        }
      }
    }
    return ApiError(
      code:
          ErrorCode.tryParse(problem['code']) ??
          (status == 503 ? ErrorCode.unavailable : ErrorCode.internal),
      status: status,
      traceId: switch (problem['traceId']) {
        final String id => id,
        _ => headers['trace-id'] ?? traceId,
      },
      fields: fieldErrors,
      retryAfter: seconds != null && seconds > 0
          ? Duration(seconds: seconds)
          : null,
      detail: switch (problem['detail']) {
        final String detail => detail,
        _ => null,
      },
    );
  }

  bool get isOffline => status == 0;

  static Map<String, Object?> _decodeObject(String body) {
    try {
      if (jsonDecode(body) case final Map<String, Object?> object) {
        return object;
      }
    } on FormatException {
      // Not JSON: a proxy's error page, for example.
    }
    return const {};
  }

  static bool _sameFields(List<FieldError> a, List<FieldError> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].field != b[i].field ||
          a[i].code != b[i].code ||
          a[i].detail != b[i].detail) {
        return false;
      }
    }
    return true;
  }

  @override
  bool operator ==(Object other) =>
      other is ApiError &&
      other.code == code &&
      other.status == status &&
      other.traceId == traceId &&
      other.retryAfter == retryAfter &&
      other.detail == detail &&
      _sameFields(other.fields, fields);

  @override
  int get hashCode => Object.hash(
    ApiError,
    code,
    status,
    traceId,
    retryAfter,
    detail,
    Object.hashAll([
      for (final field in fields)
        Object.hash(field.field, field.code, field.detail),
    ]),
  );

  // The detail may quote user input, so it stays out of logs that print this.
  @override
  String toString() => 'ApiError($status ${code.wire})';
}
