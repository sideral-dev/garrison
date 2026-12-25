final _badPercentEscape = RegExp(r'%(?![0-9a-fA-F]{2})');

/// Parses an untrusted URL [query] string, returning null if percent-encoding is
/// malformed or UTF-8 decoding fails.
Map<String, String>? safeParseQuery(String query) {
  if (_badPercentEscape.hasMatch(query)) return null;
  try {
    return Uri.splitQueryString(query);
  } on FormatException {
    return null;
  }
}

/// Parses query parameters from an untrusted [uri], returning null if
/// percent-encoding is malformed or UTF-8 decoding fails.
Map<String, String>? safeQueryParameters(Uri uri) => safeParseQuery(uri.query);
