import 'package:garrison/data/services/api/api_client.dart';
import 'package:garrison/data/services/api/api_models.g.dart' show ApiOperation;
import 'package:garrison/data/services/telemetry/diagnostics.dart';
import 'package:garrison/data/services/telemetry/error_reporter.dart';
import 'package:garrison/utils/result.dart';
import 'package:sentry/sentry.dart';

/// A [CrashReports] implementation that writes error reports in Sentry's format and
/// hands them to the server's relay (`POST /v1/diagnostics/errors`).
///
/// The server forwards the reports to the operator's GlitchTip. This is the only file
/// that uses the Sentry SDK, and it uses it to write the report, not to send it: the
/// SDK gets a transport that goes through the API client, so it opens no connection of
/// its own and holds no credentials. Nothing is written or sent while the [Diagnostics]
/// gate is closed.
///
/// A report carries the exception, its stack, where it was caught, the release, the
/// environment and the name and version of the operating system. Nothing else about
/// the device and nothing about the person: no user, no address, no request, no host
/// name, no locale, no memory or screen size, no breadcrumbs.
final class SentryCrashReports implements CrashReports {
  new _(this._gate);

  final Diagnostics _gate;

  /// A placeholder DSN required by the Sentry SDK at startup.
  ///
  /// It names no server: nothing is sent to it, and the relay puts the server's own
  /// DSN in its place.
  static const placeholderDsn = 'https://garrison@relay.invalid/0';

  /// What the relay takes: 256 KiB.
  static const maxEnvelopeBytes = 256 * 1024;

  /// Starts the SDK.
  static Future<CrashReports> start({
    required ApiClient api,
    required Diagnostics gate,
    required String release,
    required String environment,
  }) async {
    await Sentry.init((options) {
      options
        // The SDK has already read `SENTRY_DSN`, `SENTRY_RELEASE`,
        // `SENTRY_ENVIRONMENT` and `SENTRY_DIST` from the build's defines and, on
        // desktop, from the environment of the process. None of them is kept.
        ..dsn = placeholderDsn
        ..release = release
        ..environment = environment
        ..dist = null
        ..transport = _RelayTransport(api, gate, options)
        ..sendDefaultPii = false
        // No trail of log lines or HTTP calls travels with an error.
        ..maxBreadcrumbs = 0
        ..enablePrintBreadcrumbs = false
        ..recordHttpBreadcrumbs = false
        ..captureFailedRequests = false
        // GlitchTip has no use for the SDK's own statistics.
        ..sendClientReports = false
        ..beforeSend = _onlyTheError;
      // `ErrorReporter` is the one path of an error. What the SDK would catch and
      // send by itself, past the device's log, is switched off.
      for (final integration in options.integrations) {
        if (integration is IsolateErrorIntegration ||
            integration is RunZonedGuardedIntegration) {
          options.removeIntegration(integration);
        }
      }
    });
    return SentryCrashReports._(gate);
  }

  @override
  Future<void> send(
    Object error,
    StackTrace? stack, {
    required String source,
  }) async {
    if (!_gate.isOpen) return;
    final _ = await Sentry.captureException(
      error,
      stackTrace: stack,
      withScope: (scope) => scope.setTag('source', source),
    );
  }

  /// Removes what must not leave the device, whatever the SDK collects by default:
  /// on every platform the device's processors and memory, the app's memory, the
  /// locale and the time zone; on the web also the page's address and the screen.
  static SentryEvent _onlyTheError(SentryEvent event, Hint hint) {
    final system = event.contexts.operatingSystem;
    return event
      ..user = null
      ..request = null
      ..serverName = null
      ..breadcrumbs = null
      ..transaction = null
      ..dist = null
      ..modules = null
      ..contexts = Contexts(
        operatingSystem: system == null
            ? null
            : SentryOperatingSystem(name: system.name, version: system.version),
      );
  }
}

/// Sends what the SDK wrote through the API client, like any request of the app.
final class _RelayTransport(
  final ApiClient _api,
  final Diagnostics _gate,
  final SentryOptions _options,
) implements Transport {
  @override
  Future<SentryId?> send(SentryEnvelope envelope) async {
    if (!_gate.isOpen) return const SentryId.empty();
    final bytes = <int>[];
    await for (final chunk in envelope.envelopeStream(_options)) {
      if (bytes.length + chunk.length > SentryCrashReports.maxEnvelopeBytes) {
        return const SentryId.empty();
      }
      bytes.addAll(chunk);
    }
    // The gate may have closed while the report was written: then it is not sent.
    if (!_gate.isOpen) {
      return const SentryId.empty();
    }
    final result = await _api.relay(
      ApiOperation.relayErrors,
      body: bytes,
      contentType: 'application/x-sentry-envelope',
    );
    return switch (result) {
      Ok() => envelope.header.eventId,
      // Not sent, and not tried again: the error is in the device's log.
      Failure() => const SentryId.empty(),
    };
  }
}
