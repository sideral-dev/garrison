import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/api/api_error.dart';
import 'package:garrison/domain/models/auth_methods.dart';
import 'package:garrison/domain/models/server_address.dart';
import 'package:garrison/domain/models/session_state.dart';

void main() {
  test('AuthMethods compares by value', () {
    const a = AuthMethods(hasPassword: true, hasSingleSignOn: false);
    const b = AuthMethods(hasPassword: true, hasSingleSignOn: false);
    const c = AuthMethods(hasPassword: false, hasSingleSignOn: true);
    expect(a, equals(b));
    expect(a.hashCode, equals(b.hashCode));
    expect(a, isNot(equals(c)));
  });

  test('server address errors compare by value', () {
    const a = InvalidServerAddress(ServerAddressProblem.malformed);
    const b = InvalidServerAddress(ServerAddressProblem.malformed);
    const c = InvalidServerAddress(ServerAddressProblem.notSecure);
    expect(a, equals(b));
    expect(a.hashCode, equals(b.hashCode));
    expect(a, isNot(equals(c)));

    expect(const NoServerAnswers(), equals(const NoServerAnswers()));
    expect(
      const NoServerAnswers().hashCode,
      equals(const NoServerAnswers().hashCode),
    );
  });

  test('SessionUnknown compares equivalent ApiError instances as equal', () {
    const a = SessionUnknown(ApiError.network(traceId: 't1'));
    const b = SessionUnknown(ApiError.network(traceId: 't1'));
    const c = SessionUnknown(ApiError.network(traceId: 't2'));
    expect(a, equals(b));
    expect(a.hashCode, equals(b.hashCode));
    expect(a, isNot(equals(c)));
  });
}
