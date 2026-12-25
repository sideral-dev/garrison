import 'package:meta/meta.dart';

/// Why a text is not the address of a server.
enum ServerAddressProblem {
  /// Nothing was typed.
  empty,

  /// Not an address, or one with parts a server's address does not have.
  malformed,

  /// An `http` address that this build does not accept.
  notSecure,
}

/// A text that cannot be the address of a server.
///
/// It never carries the text: that is what the person typed.
@immutable
final class const InvalidServerAddress(final ServerAddressProblem problem)
    implements Exception {
  @override
  bool operator ==(Object other) =>
      other is InvalidServerAddress && other.problem == problem;

  @override
  int get hashCode => Object.hash(InvalidServerAddress, problem);

  @override
  String toString() => 'InvalidServerAddress(${problem.name})';
}

/// No garrison server answers at the address: nothing answered, or something else did.
@immutable
final class const NoServerAnswers() implements Exception {
  @override
  bool operator ==(Object other) => other is NoServerAnswers;

  @override
  int get hashCode => (NoServerAnswers).hashCode;
}
