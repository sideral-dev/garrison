import 'package:garrison/data/services/platform/http_client_io.dart'
    if (dart.library.js_interop) 'package:garrison/data/services/platform/http_client_web.dart'
    as platform;
import 'package:http/http.dart' as http;

/// The HTTP client for API calls on this platform.
///
/// Web: the browser's own client, which sends the session cookie to the API origin.
/// Everywhere else: the `dart:io` client, which keeps no cookies.
http.Client createApiHttpClient() => platform.createApiHttpClient();
