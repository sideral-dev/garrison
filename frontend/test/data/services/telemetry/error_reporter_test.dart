import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/telemetry/error_reporter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> printed;
  late DebugPrintCallback originalPrint;

  setUp(() {
    printed = [];
    originalPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => printed.add(message ?? '');
  });

  tearDown(() => debugPrint = originalPrint);

  test('a report says where the error was caught, with its stack', () {
    final stack = StackTrace.fromString('#0 main (file.dart:1)');
    ErrorReporter()
      ..report(StateError('boom'), null, source: 'somewhere')
      ..report(Exception('api'), stack, source: 'home')
      ..report(Exception('no stack'), StackTrace.empty, source: 'zone');

    expect(printed, [
      '[somewhere] Bad state: boom',
      '[home] Exception: api',
      '#0 main (file.dart:1)',
      '[zone] Exception: no stack',
    ]);
  });

  test('uncaught framework and platform errors are reported', () {
    final frameworkHandler = FlutterError.onError;
    final platformHandler = PlatformDispatcher.instance.onError;
    addTearDown(() {
      FlutterError.onError = frameworkHandler;
      PlatformDispatcher.instance.onError = platformHandler;
    });
    final presented = <FlutterErrorDetails>[];
    FlutterError.onError = presented.add;

    ErrorReporter()
      ..install()
      // A second call must not chain the handlers twice.
      ..install();
    FlutterError.onError?.call(
      FlutterErrorDetails(exception: StateError('build')),
    );
    final handled = PlatformDispatcher.instance.onError?.call(
      StateError('async'),
      StackTrace.empty,
    );

    expect(printed, [
      '[framework] Bad state: build',
      '[platform] Bad state: async',
    ]);
    // Debug: the framework's own description still follows, once.
    expect(presented, hasLength(1));
    expect(handled, isTrue);
  });

  test('an asynchronous error nothing awaits is reported, as on the web where '
      'the platform has no handler', () async {
    final done = Completer<void>();

    ErrorReporter().guard(() {
      // Nobody awaits or catches this.
      unawaited(Future<void>.error(StateError('lost'), StackTrace.empty));
      Timer.run(done.complete);
    });
    await done.future;

    expect(printed, ['[zone] Bad state: lost']);
  });

  test('a synchronous error in the guarded body is reported too', () {
    ErrorReporter().guard(() => throw const FormatException('at startup'));

    expect(printed.first, '[zone] FormatException: at startup');
  });

  group('crash reporting', () {
    test('a reported error is sent, with its stack and source', () async {
      final reports = _RecordingReports();
      final errors = ErrorReporter();
      await errors.connect(() async => reports);
      final stack = StackTrace.current;

      errors.report(StateError('boom'), stack, source: 'command');
      await pumpEventQueue();

      final sent = reports.sent.single;
      expect(sent.error, isStateError);
      expect(sent.stack, same(stack));
      expect(sent.source, 'command');
    });

    test('before a server is connected an error is logged only', () {
      ErrorReporter().report(StateError('early'), null, source: 'zone');

      expect(printed, ['[zone] Bad state: early']);
    });

    test('crash reporting that cannot start leaves the app running', () async {
      final errors = ErrorReporter();

      await errors.connect(() async => throw const FormatException('bad DSN'));
      errors.report(StateError('later'), null, source: 'zone');

      expect(printed, [
        '[reports] crash reporting is off: FormatException: bad DSN',
        '[zone] Bad state: later',
      ]);
    });

    test('a report that cannot be sent is logged, and is not reported '
        'again', () async {
      final reports = _RecordingReports()
        ..onSend = () => throw Exception('offline');
      final errors = ErrorReporter();
      await errors.connect(() async => reports);

      errors.report(StateError('boom'), null, source: 'zone');
      await pumpEventQueue();

      expect(reports.sent, hasLength(1));
      expect(printed, [
        '[zone] Bad state: boom',
        '[reports] not sent: Exception: offline',
      ]);
    });
    test(
      'a report that throws an Error is logged and does not recurse',
      () async {
        final reports = _RecordingReports()
          ..onSend = () => throw StateError('sdk bug');
        final errors = ErrorReporter();
        await errors.connect(() async => reports);

        errors.report(StateError('boom'), null, source: 'zone');
        await pumpEventQueue();

        expect(reports.sent, hasLength(1));
        expect(printed, [
          '[zone] Bad state: boom',
          '[reports] not sent: Bad state: sdk bug',
        ]);
      },
    );
  });
}

typedef _Report = ({Object error, StackTrace? stack, String source});

final class _RecordingReports implements CrashReports {
  final List<_Report> sent = [];
  void Function()? onSend;

  @override
  Future<void> send(
    Object error,
    StackTrace? stack, {
    required String source,
  }) async {
    sent.add((error: error, stack: stack, source: source));
    onSend?.call();
  }
}
