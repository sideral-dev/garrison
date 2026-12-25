import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:garrison/app.dart';
import 'package:garrison/config/app_config.dart';
import 'package:garrison/config/dependencies.dart';
import 'package:garrison/data/services/telemetry/error_reporter.dart';
import 'package:garrison/ui/features/shell/views/broken_view.dart';
import 'package:provider/provider.dart';

void main() {
  final errors = ErrorReporter();
  // Everything runs inside the guard, the binding included: an uncaught error from
  // anywhere in the app is reported.
  errors.guard(() {
    WidgetsFlutterBinding.ensureInitialized();
    errors.install();
    // Release: a widget that fails to build is replaced by a quiet placeholder, not
    // by the framework's grey box. Debug keeps the red error screen.
    if (!kDebugMode) ErrorWidget.builder = (_) => const BrokenView();
    // Web addresses without a `#`.
    usePathUrlStrategy();

    runApp(
      MultiProvider(
        providers: buildDependencies(
          config: AppConfig.fromEnvironment(),
          errors: errors,
        ),
        child: const GarrisonApp(),
      ),
    );
  });
}
