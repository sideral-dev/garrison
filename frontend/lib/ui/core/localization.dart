import 'package:flutter/widgets.dart';
import 'package:garrison/data/services/api/api_error.dart';
import 'package:garrison/l10n/app_localizations.dart';

extension LocalizedContext on BuildContext {
  /// The app's texts in the current language.
  AppLocalizations get l10n => AppLocalizations.of(this);
}

extension ErrorMessages on AppLocalizations {
  /// A sentence for the user about [error], in this language.
  ///
  /// An API error is shown through its code, never through the server's own text.
  String errorMessage(Exception error) => switch (error) {
    ApiError(isOffline: true) => failureOffline,
    ApiError(:final code) => errorCodeMessage(code),
    _ => errorInternal,
  };

  /// Returns the translation of an API error code.
  ///
  /// A new code in the contract does not compile until it has a case here.
  String errorCodeMessage(ErrorCode code) => switch (code) {
    ErrorCode.invalidRequest => errorInvalidRequest,
    ErrorCode.invalidCredentials => errorInvalidCredentials,
    ErrorCode.unauthenticated => errorUnauthenticated,
    ErrorCode.forbidden => errorForbidden,
    ErrorCode.notFound => errorNotFound,
    ErrorCode.methodNotAllowed => errorMethodNotAllowed,
    ErrorCode.conflict => errorConflict,
    ErrorCode.usernameTaken => errorUsernameTaken,
    ErrorCode.payloadTooLarge => errorPayloadTooLarge,
    ErrorCode.unsupportedMediaType => errorUnsupportedMediaType,
    ErrorCode.rateLimited => errorRateLimited,
    ErrorCode.oidcFailed => errorOidcFailed,
    ErrorCode.invalidCode => errorInvalidCode,
    ErrorCode.internal => errorInternal,
    ErrorCode.unavailable => errorUnavailable,
  };
}
