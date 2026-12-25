import 'package:garrison/ui/core/keys.dart';
import 'package:garrison/ui/core/localization.dart';
import 'package:material_ui/material_ui.dart';

/// The frame around every signed-in screen: the navigation and a top bar.
///
/// The layout follows the width of the window, not the platform. A wide window gets a
/// navigation rail that can be collapsed; a narrow one gets a drawer.
final class const AppShell({
  super.key,
  required final Widget child,

  /// The language and theme buttons.
  required final Widget settings,
}) extends StatefulWidget {
  /// From this width on the navigation sits next to the screen.
  static const double railBreakpoint = 840;

  @override
  State<AppShell> createState() => _AppShellState();
}

final class _AppShellState extends State<AppShell> {
  bool _railExtended = true;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= AppShell.railBreakpoint;
        return Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: false,
            leading: wide
                ? IconButton(
                    key: Keys.navigationToggle,
                    tooltip: _railExtended ? l10n.navCollapse : l10n.navExpand,
                    icon: const Icon(Icons.menu_open),
                    onPressed: () =>
                        setState(() => _railExtended = !_railExtended),
                  )
                : Builder(
                    builder: (context) => IconButton(
                      key: Keys.navigationToggle,
                      tooltip: l10n.navOpen,
                      icon: const Icon(Icons.menu),
                      onPressed: Scaffold.of(context).openDrawer,
                    ),
                  ),
            title: wide ? null : Text(l10n.appName),
            actions: [widget.settings, const SizedBox(width: 8)],
          ),
          drawer: wide
              ? null
              : Drawer(
                  key: Keys.navigationDrawer,
                  child: SafeArea(
                    child: Semantics(
                      container: true,
                      label: l10n.navLabel,
                      child: ListView(
                        children: [
                          ListTile(
                            key: Keys.navigationHome,
                            leading: const Icon(Icons.home_outlined),
                            title: Text(l10n.navHome),
                            selected: true,
                            onTap: () => Navigator.of(context).pop(),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
          body: SafeArea(
            child: Row(
              children: [
                if (wide) ...[
                  Semantics(
                    container: true,
                    label: l10n.navLabel,
                    child: NavigationRail(
                      key: Keys.navigationRail,
                      extended: _railExtended,
                      selectedIndex: 0,
                      leading: _railExtended
                          ? Padding(
                              padding: const EdgeInsets.all(12),
                              child: Text(
                                l10n.appName,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            )
                          : null,
                      destinations: [
                        NavigationRailDestination(
                          icon: const Icon(Icons.home_outlined),
                          selectedIcon: const Icon(
                            Icons.home,
                            key: Keys.navigationHome,
                          ),
                          label: Text(l10n.navHome),
                        ),
                      ],
                    ),
                  ),
                  const VerticalDivider(width: 1),
                ],
                Expanded(child: widget.child),
              ],
            ),
          ),
        );
      },
    );
  }
}
