import 'package:integration_test/integration_test_driver.dart';

/// Host side of `flutter drive`: waits for the tests in the browser and reports them.
Future<void> main() => integrationDriver();
