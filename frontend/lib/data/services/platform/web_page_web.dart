import 'package:garrison/data/services/platform/web_page.dart';
import 'package:web/web.dart' as web;

final class const CurrentWebPage() implements WebPage {
  @override
  Uri? get origin {
    final parsed = Uri.tryParse(web.window.location.origin);
    if (parsed == null ||
        !parsed.hasScheme ||
        !parsed.hasAuthority ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      return null;
    }
    return parsed;
  }

  @override
  void navigateTo(Uri url) => web.window.location.assign(url.toString());

  @override
  void setLanguage(String tag) =>
      web.document.documentElement?.setAttribute('lang', tag);
}
