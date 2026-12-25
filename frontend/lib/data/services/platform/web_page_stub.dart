import 'package:garrison/data/services/platform/web_page.dart';

final class const CurrentWebPage() implements WebPage {
  @override
  Uri? get origin => null;

  @override
  void navigateTo(Uri url) {}

  @override
  void setLanguage(String tag) {}
}
