import 'package:garrison/data/services/platform/web_page_stub.dart'
    if (dart.library.js_interop) 'package:garrison/data/services/platform/web_page_web.dart'
    as platform;

/// The browser page the web app runs in.
///
/// Outside the web every member does nothing.
abstract interface class WebPage {
  const factory current() = platform.CurrentWebPage;

  /// The page's origin, such as `https://app.example.com`.
  ///
  /// Null outside the web.
  Uri? get origin;

  /// Leaves the app for [url].
  ///
  /// The app starts again when the browser comes back.
  void navigateTo(Uri url);

  /// Sets the page language, for screen readers and spell checking.
  void setLanguage(String tag);
}
