import 'dart:async';

import 'package:garrison/domain/models/server_address.dart';
import 'package:garrison/l10n/app_localizations.dart';
import 'package:garrison/ui/core/keys.dart';
import 'package:garrison/ui/core/localization.dart';
import 'package:garrison/ui/core/themes/app_theme.dart';
import 'package:garrison/ui/core/widgets/app_screen.dart';
import 'package:garrison/ui/core/widgets/error_text.dart';
import 'package:garrison/ui/features/server/view_models/server_view_model.dart';
import 'package:material_ui/material_ui.dart';

/// A screen that asks for the address of the garrison server on platforms where the
/// person chooses it (every platform except the web).
final class const ServerScreen({
  super.key,
  required final ServerViewModel viewModel,

  /// The language and theme buttons.
  required final Widget settings,
}) extends StatefulWidget {
  @override
  State<ServerScreen> createState() => _ServerScreenState();
}

final class _ServerScreenState extends State<ServerScreen> {
  final _address = TextEditingController();

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _submit() => unawaited(widget.viewModel.connect.execute(_address.text));

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return AppScreen(
      actions: [widget.settings],
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: AppTheme.contentWidth),
            child: Card(
              key: Keys.serverCard,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ListenableBuilder(
                  listenable: widget.viewModel,
                  builder: (_, _) {
                    final viewModel = widget.viewModel;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 16,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 4,
                          children: [
                            Semantics(
                              header: true,
                              child: Text(
                                l10n.serverTitle,
                                style: theme.textTheme.titleLarge,
                              ),
                            ),
                            Text(
                              l10n.serverSubtitle,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                        TextField(
                          key: Keys.serverAddress,
                          controller: _address,
                          decoration: InputDecoration(
                            labelText: l10n.serverAddress,
                          ),
                          autocorrect: false,
                          enableSuggestions: false,
                          keyboardType: TextInputType.url,
                          autofillHints: const [AutofillHints.url],
                          textInputAction: TextInputAction.go,
                          onSubmitted: (_) => _submit(),
                        ),
                        if (viewModel.error case final error?)
                          ErrorText(
                            _message(l10n, error),
                            key: Keys.serverError,
                          ),
                        FilledButton(
                          key: Keys.serverSubmit,
                          onPressed: viewModel.isConnecting ? null : _submit,
                          child: Text(
                            viewModel.isConnecting
                                ? l10n.serverSubmitting
                                : l10n.serverSubmit,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _message(AppLocalizations l10n, Exception error) =>
      switch (error) {
        InvalidServerAddress(:final problem) => switch (problem) {
          ServerAddressProblem.empty => l10n.serverAddressRequired,
          ServerAddressProblem.malformed => l10n.serverAddressInvalid,
          ServerAddressProblem.notSecure => l10n.serverAddressNotSecure,
        },
        NoServerAnswers() => l10n.serverNoAnswer,
        _ => l10n.errorMessage(error),
      };
}
