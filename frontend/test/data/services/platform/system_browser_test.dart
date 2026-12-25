import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/platform/system_browser.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const launcher = MethodChannel('plugins.flutter.io/url_launcher');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final url = Uri.parse('https://api.test/v1/auth/oidc/start');

  tearDown(() => messenger.setMockMethodCallHandler(launcher, null));

  test('the URL is handed to the device, outside the app', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(launcher, (call) async {
      calls.add(call);
      return true;
    });

    expect(await const PlatformSystemBrowser().open(url), isTrue);

    final launch = calls.singleWhere((call) => call.method == 'launch');
    final arguments = launch.arguments as Map<Object?, Object?>;
    expect(arguments['url'], url.toString());
    // Not inside the app: no web view.
    expect(arguments['useWebView'], isFalse);
  });

  test('a device with nothing to open it says so', () async {
    messenger.setMockMethodCallHandler(launcher, (call) async => false);

    expect(await const PlatformSystemBrowser().open(url), isFalse);
  });

  test('a launcher that fails is "not opened", not an error', () async {
    messenger.setMockMethodCallHandler(
      launcher,
      (call) => throw PlatformException(code: 'ACTIVITY_NOT_FOUND'),
    );

    expect(await const PlatformSystemBrowser().open(url), isFalse);
  });
}
