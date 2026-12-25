import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/utils/safe_uri.dart';

void main() {
  test('safeQueryParameters parses valid and empty queries', () {
    expect(
      safeQueryParameters(Uri.parse('https://a.test/cb?error=oidc_failed')),
      {'error': 'oidc_failed'},
    );
    expect(safeQueryParameters(Uri.parse('https://a.test/cb')), isEmpty);
    expect(safeQueryParameters(Uri.parse('https://a.test/cb?a=1%202')), {
      'a': '1 2',
    });
  });

  for (final raw in [
    'https://a.test/cb?error=%FF',
    'https://a.test/cb?code=%C0%AF',
  ]) {
    test('safeQueryParameters returns null for invalid UTF-8 "$raw"', () {
      expect(safeQueryParameters(Uri.parse(raw)), isNull);
    });
  }

  test('safeParseQuery parses valid and empty query strings', () {
    expect(safeParseQuery(''), isEmpty);
    expect(safeParseQuery('error=oidc_failed'), {'error': 'oidc_failed'});
    expect(safeParseQuery('a=1%202'), {'a': '1 2'});
  });

  for (final query in [
    'error=%ZZ',
    'error=%',
    'error=%2',
    'error=%FF',
    'code=%C0%AF',
  ]) {
    test('safeParseQuery returns null for malformed query "$query"', () {
      expect(safeParseQuery(query), isNull);
    });
  }
}
