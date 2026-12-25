import 'dart:async';

import 'package:garrison/domain/models/app_language.dart';
import 'package:garrison/l10n/app_localizations.dart';
import 'package:garrison/ui/core/keys.dart';
import 'package:garrison/ui/core/localization.dart';
import 'package:garrison/ui/core/themes/app_theme.dart';
import 'package:garrison/ui/core/widgets/error_text.dart';
import 'package:garrison/ui/features/settings/view_models/settings_view_model.dart';
import 'package:material_ui/material_ui.dart';

/// The language menu and the theme button, shown at the top right of every screen,
/// and for a signed-in person whose server relays diagnostics the button that opens
/// that choice.
final class const SettingsActions({
  super.key,
  required final SettingsViewModel viewModel,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: viewModel,
      builder: (_, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (viewModel.offersDiagnostics)
            _DiagnosticsButton(viewModel: viewModel),
          _LanguageMenu(viewModel: viewModel),
          _ThemeToggle(viewModel: viewModel),
        ],
      ),
    );
  }
}

final class const _LanguageMenu({required final SettingsViewModel viewModel})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final current = viewModel.language(
      View.of(context).platformDispatcher.locales,
    );
    return MenuAnchor(
      menuChildren: [
        for (final language in viewModel.languages)
          RadioMenuButton<AppLanguage>(
            value: language,
            groupValue: current,
            onChanged: (_) => unawaited(viewModel.setLanguage(language)),
            // The key is on the text: the button hands its own key to a child.
            child: Text(
              _name(l10n, language),
              key: Keys.languageOption(language),
            ),
          ),
      ],
      builder: (_, controller, _) => IconButton(
        key: Keys.languageButton,
        tooltip: l10n.settingsLanguage,
        icon: const Icon(Icons.translate),
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }

  static String _name(AppLocalizations l10n, AppLanguage language) =>
      switch (language) {
        AppLanguage.english => l10n.languageEn,
        AppLanguage.portuguese => l10n.languagePt,
        AppLanguage.pseudo => l10n.languagePseudo,
      };
}

final class const _ThemeToggle({required final SettingsViewModel viewModel})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final brightness = Theme.of(context).brightness;
    final dark = brightness == Brightness.dark;
    return IconButton(
      key: Keys.themeToggle,
      tooltip: dark ? l10n.settingsThemeLight : l10n.settingsThemeDark,
      icon: Icon(dark ? Icons.dark_mode_outlined : Icons.light_mode_outlined),
      onPressed: () => unawaited(viewModel.toggleTheme(brightness)),
    );
  }
}

final class const _DiagnosticsButton({
  required final SettingsViewModel viewModel,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return IconButton(
      key: Keys.diagnosticsButton,
      tooltip: context.l10n.settingsDiagnostics,
      icon: const Icon(Icons.monitor_heart_outlined),
      onPressed: () => unawaited(
        showDialog<void>(
          context: context,
          // What a screen reader calls the area around the dialog.
          barrierLabel: context.l10n.actionClose,
          builder: (_) => _DiagnosticsDialog(viewModel: viewModel),
        ),
      ),
    );
  }
}

/// The one choice about diagnostics: whether the app sends them and what that means.
///
/// Off until the person turns it on. Automatically closes if the session ends.
final class const _DiagnosticsDialog({
  required final SettingsViewModel viewModel,
}) extends StatefulWidget {
  @override
  State<_DiagnosticsDialog> createState() => _DiagnosticsDialogState();
}

final class _DiagnosticsDialogState extends State<_DiagnosticsDialog> {
  bool _dismissing = false;

  @override
  void initState() {
    super.initState();
    widget.viewModel.addListener(_checkOffered);
  }

  @override
  void didUpdateWidget(_DiagnosticsDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewModel != widget.viewModel) {
      oldWidget.viewModel.removeListener(_checkOffered);
      widget.viewModel.addListener(_checkOffered);
    }
  }

  @override
  void dispose() {
    widget.viewModel.removeListener(_checkOffered);
    super.dispose();
  }

  void _checkOffered() {
    if (_dismissing || widget.viewModel.offersDiagnostics || !mounted) return;
    // Do not pop again if the dialog route is already animating out.
    if (ModalRoute.of(context)?.isCurrent case false) return;
    _dismissing = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final viewModel = widget.viewModel;
    return AlertDialog(
      title: Text(l10n.settingsDiagnostics),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: AppTheme.contentWidth),
        child: ListenableBuilder(
          listenable: viewModel,
          builder: (_, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              SwitchListTile(
                key: Keys.diagnosticsSwitch,
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.settingsDiagnosticsSend),
                subtitle: Text(l10n.settingsDiagnosticsExplanation),
                value: viewModel.sendsDiagnostics,
                onChanged: viewModel.isSavingDiagnostics
                    ? null
                    : (send) => unawaited(viewModel.setDiagnostics(send: send)),
              ),
              if (viewModel.diagnosticsError case final error?)
                ErrorText(l10n.errorMessage(error), key: Keys.diagnosticsError),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: Keys.diagnosticsClose,
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionClose),
        ),
      ],
    );
  }
}
