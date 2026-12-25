import 'dart:async';

import 'package:flutter/foundation.dart';

/// Where reported errors are sent, when the signed-in person agreed to it: the
/// server's relay to the operator's crash reporting.
abstract interface class CrashReports {
  Future<void> send(Object error, StackTrace? stack, {required String source});
}

/// The one place uncaught errors end up.
///
/// Three hooks feed it, and together they see every error nothing else caught:
/// - [FlutterError.onError]: errors the framework catches (build, layout, paint,
///   gestures) and errors code hands over with [FlutterError.reportError];
/// - [PlatformDispatcher.onError]: uncaught asynchronous errors on iOS, Android and
///   desktop;
/// - the zone of [guard]: the same on the web, where the engine has no
///   [PlatformDispatcher.onError] (flutter/flutter#100277).
///
/// Every error is written to the device's own log, in every build and whatever the
/// person chose. It is also handed to the [CrashReports] that [connect] opened, which
/// send it only through the diagnostics gate. Do not report errors anywhere else.
final class ErrorReporter {
  static const _maxInFlight = 4;

  bool _installed = false;
  CrashReports? _reports;
  int _inFlight = 0;

  /// Starts handing reports to what [open] returns.
  ///
  /// Crash reporting that cannot start must not stop the app: the failure is logged
  /// and errors stay on the device.
  Future<void> connect(Future<CrashReports> Function() open) async {
    try {
      _reports = await open();
    } on Object catch (error) {
      debugPrint('[reports] crash reporting is off: $error');
    }
  }

  /// Reports [error], caught at [source]: to the device's log (the browser console,
  /// logcat, the terminal) in every build, and to the crash reports.
  void report(Object error, StackTrace? stack, {required String source}) {
    debugPrint('[$source] $error');
    if (stack != null && stack != StackTrace.empty) debugPrint('$stack');
    if (_reports case final reports? when _inFlight < _maxInFlight) {
      _inFlight++;
      unawaited(_send(reports, error, stack, source));
    }
  }

  Future<void> _send(
    CrashReports reports,
    Object error,
    StackTrace? stack,
    String source,
  ) async {
    try {
      await reports.send(error, stack, source: source);
    } on Object catch (failure) {
      // Logged, not reported: reporting a failed report (including an Error) would recurse forever.
      debugPrint('[reports] not sent: $failure');
    } finally {
      _inFlight--;
    }
  }

  /// Routes uncaught framework and platform errors to [report].
  void install() {
    if (_installed) return;
    _installed = true;

    final present = FlutterError.onError;
    FlutterError.onError = (details) {
      report(details.exception, details.stack, source: 'framework');
      // Debug: the framework's own description, with the widget that failed.
      if (kDebugMode) present?.call(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      report(error, stack, source: 'platform');
      // Handled: an uncaught error must not end the app.
      return true;
    };
  }

  /// Runs [body], normally the whole app, where an uncaught asynchronous error is
  /// reported instead of lost.
  ///
  /// The Flutter binding must be initialized inside [body]: it belongs to the zone it
  /// was created in.
  void guard(FutureOr<void> Function() body) {
    // The zone hands the error over; nothing is left to await.
    final _ = runZonedGuarded(
      body,
      (error, stack) => report(error, stack, source: 'zone'),
    );
  }
}
