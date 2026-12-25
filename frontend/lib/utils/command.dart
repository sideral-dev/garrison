import 'package:flutter/foundation.dart';
import 'package:garrison/utils/result.dart';

/// An action a view can start, with its state: running, failed or done.
///
/// A view model exposes one command per user action. The view listens to the command and
/// calls `execute`; a second call while it runs is ignored, so a double tap sends one
/// request.
///
/// `execute` never throws an [Exception]. An action is expected to return its failure
/// as a [Failure]; an [Exception] it throws anyway is a bug, which the command reports
/// and turns into a [Failure], so the screen shows an error instead of waiting forever.
/// Dart [Error]s propagate to the guarded zone / `ErrorReporter` after [isRunning]
/// resets in `finally`.
sealed class Command<T> extends ChangeNotifier {
  bool _running = false;
  bool _disposed = false;
  Result<T>? _result;

  /// Whether this command is currently executing.
  bool get isRunning => _running;

  /// The outcome of the last run, or null before the first one and while one runs.
  Result<T>? get result => _result;

  /// The exception of the last run when it failed.
  Exception? get error => switch (_result) {
    Failure(:final error) => error,
    _ => null,
  };

  /// Forgets the last outcome, for example after its error was shown.
  void clearResult() {
    if (_disposed) return;
    _result = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> _run(Future<Result<T>> Function() action) async {
    if (_running || _disposed) return;
    _running = true;
    _result = null;
    notifyListeners();
    try {
      _result = await action();
    } on Exception catch (error, stack) {
      _result = Result.failure(error);
      FlutterError.reportError(
        FlutterErrorDetails(exception: error, stack: stack, library: 'command'),
      );
    } finally {
      _running = false;
      // The screen may have gone while the action ran.
      if (!_disposed) notifyListeners();
    }
  }
}

/// A [Command] without arguments.
final class Command0<T>(final Future<Result<T>> Function() _action)
    extends Command<T> {
  Future<void> execute() => _run(_action);
}

/// A [Command] with one argument.
final class Command1<T, A>(final Future<Result<T>> Function(A argument) _action)
    extends Command<T> {
  Future<void> execute(A argument) => _run(() => _action(argument));
}
