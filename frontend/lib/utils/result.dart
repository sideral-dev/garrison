/// The outcome of an operation that can fail: a value, or the exception that stopped it.
///
/// Repositories and services return it instead of throwing, so a caller cannot forget
/// the failure: a `switch` over a [Result] must handle both cases.
sealed class Result<T> {
  const factory ok(T value) = Ok<T>;
  const factory failure(Exception error) = Failure<T>;
}

final class const Ok<T>(final T value) implements Result<T>;

final class const Failure<T>(final Exception error) implements Result<T>;
