import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/utils/command.dart';
import 'package:garrison/utils/result.dart';

void main() {
  test('a command reports running, then its result', () async {
    final gate = Completer<Result<int>>();
    final command = Command0(() => gate.future);
    final states = <bool>[];
    command.addListener(() => states.add(command.isRunning));

    final run = command.execute();
    expect(command.isRunning, isTrue);
    expect(command.result, isNull);

    gate.complete(const Result.ok(7));
    await run;
    expect(command.isRunning, isFalse);
    expect(command.result, isA<Ok<int>>().having((ok) => ok.value, 'value', 7));
    expect(command.error, isNull);
    expect(states, [true, false]);
  });

  test('a second call while running is ignored', () async {
    var calls = 0;
    final gate = Completer<Result<void>>();
    final command = Command0(() {
      calls++;
      return gate.future;
    });

    final first = command.execute();
    await command.execute();
    gate.complete(const Result.ok(null));
    await first;

    expect(calls, 1);
  });

  test(
    'a failure is kept until it is cleared or the command runs again',
    () async {
      final failure = Exception('no');
      var fail = true;
      final command = Command1<int, int>(
        (value) async => fail ? Result.failure(failure) : Result.ok(value),
      );

      await command.execute(1);
      expect(command.error, same(failure));

      command.clearResult();
      expect(command.error, isNull);
      expect(command.result, isNull);

      fail = false;
      await command.execute(5);
      expect(
        command.result,
        isA<Ok<int>>().having((ok) => ok.value, 'value', 5),
      );
    },
  );

  test('a command that is thrown out of stops running', () async {
    final command = Command0<void>(() async => throw StateError('bug'));

    await expectLater(command.execute(), throwsStateError);
    expect(command.isRunning, isFalse);
  });

  test('a command disposed while running does not notify', () async {
    final gate = Completer<Result<void>>();
    final command = Command0(() => gate.future);

    final run = command.execute();
    command.dispose();
    gate.complete(const Result.ok(null));

    await expectLater(run, completes);
  });

  group('an action that throws', () {
    late List<FlutterErrorDetails> reported;
    late FlutterExceptionHandler? original;

    setUp(() {
      reported = [];
      original = FlutterError.onError;
      FlutterError.onError = reported.add;
    });

    tearDown(() => FlutterError.onError = original);

    test('ends the command with a failure and is reported', () async {
      final bug = Exception('a bug');
      final command = Command0<int>(() async => throw bug);
      final states = <bool>[];
      command.addListener(() => states.add(command.isRunning));

      // It must not throw: nobody awaits a command a button started.
      await command.execute();

      expect(command.isRunning, isFalse);
      expect(command.error, same(bug));
      expect(states, [true, false]);
      expect(reported.single.exception, same(bug));
      expect(reported.single.library, 'command');
    });

    test('the command can run again afterwards', () async {
      var fail = true;
      final command = Command1<int, int>(
        (value) async => fail ? throw Exception('once') : Result.ok(value),
      );

      await command.execute(1);
      fail = false;
      await command.execute(2);

      expect(
        command.result,
        isA<Ok<int>>().having((ok) => ok.value, 'value', 2),
      );
      expect(reported, hasLength(1));
    });
  });
}
