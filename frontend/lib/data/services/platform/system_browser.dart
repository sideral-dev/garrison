import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

/// The device's own browser.
abstract interface class SystemBrowser {
  /// Opens [url] outside the app.
  ///
  /// Returns false when no browser took it.
  Future<bool> open(Uri url);
}

/// [SystemBrowser] through `url_launcher`.
final class const PlatformSystemBrowser() implements SystemBrowser {
  @override
  Future<bool> open(Uri url) async {
    try {
      return await launchUrl(url, mode: LaunchMode.externalApplication);
    } on PlatformException {
      return false;
    }
  }
}
