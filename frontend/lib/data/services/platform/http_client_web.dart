import 'package:http/browser_client.dart';
import 'package:http/http.dart' as http;

/// Creates the browser HTTP client configured to include session cookies.
///
/// The session cookie is HttpOnly and SameSite=Lax; the browser attaches it.
http.Client createApiHttpClient() => BrowserClient()..withCredentials = true;
