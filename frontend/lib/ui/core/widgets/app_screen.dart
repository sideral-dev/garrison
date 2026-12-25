import 'package:material_ui/material_ui.dart';

/// The outer widget of every screen: paints the background and keeps the content clear
/// of the status bar, the notch and the home indicator.
final class const AppScreen({
  super.key,
  required final Widget child,

  /// Widgets at the top right, such as the language and theme buttons.
  final List<Widget> actions = const [],
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            if (actions.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: actions,
                ),
              ),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}
