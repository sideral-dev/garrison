import 'dart:async';

import 'package:garrison/domain/models/auth_methods.dart';
import 'package:garrison/ui/core/keys.dart';
import 'package:garrison/ui/core/localization.dart';
import 'package:garrison/ui/core/themes/app_theme.dart';
import 'package:garrison/ui/core/widgets/app_screen.dart';
import 'package:garrison/ui/core/widgets/error_text.dart';
import 'package:garrison/ui/core/widgets/loading_spinner.dart';
import 'package:garrison/ui/features/auth/view_models/sign_in_view_model.dart';
import 'package:garrison/ui/features/auth/views/password_form.dart';
import 'package:material_ui/material_ui.dart';

/// A screen that offers the sign-in methods the server has enabled.
final class const SignInScreen({
  super.key,
  required final SignInViewModel viewModel,

  /// The language and theme buttons.
  required final Widget settings,

  /// Shown instead of the card when the methods cannot be loaded.
  ///
  /// `changeServer` is null where the person does not choose the server.
  required final Widget Function(
    Exception error,
    VoidCallback retry,
    VoidCallback? changeServer,
  )
  failureBuilder,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: viewModel,
      builder: (_, _) {
        if (viewModel.loadMethods.error case final error?) {
          return failureBuilder(
            error,
            () => unawaited(viewModel.loadMethods.execute()),
            viewModel.canChangeServer
                ? () => unawaited(viewModel.changeServer.execute())
                : null,
          );
        }
        return AppScreen(
          actions: [settings],
          child: switch (viewModel.methods) {
            null => const LoadingSpinner(),
            final methods => _SignInCard(
              viewModel: viewModel,
              methods: methods,
            ),
          },
        );
      },
    );
  }
}

final class const _SignInCard({
  required final SignInViewModel viewModel,
  required final AuthMethods methods,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: AppTheme.contentWidth),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Card(
                key: Keys.signInCard,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: _Methods(viewModel: viewModel, methods: methods),
                ),
              ),
              // Null in the moment after the server was forgotten.
              if (viewModel.serverHost case final host?)
                _Server(viewModel: viewModel, host: host),
            ],
          ),
        ),
      ),
    );
  }
}

/// What the card holds: a title and the sign-in methods the server offers.
final class const _Methods({
  required final SignInViewModel viewModel,
  required final AuthMethods methods,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 24,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Semantics(
              header: true,
              child: Text(l10n.signInTitle, style: theme.textTheme.titleLarge),
            ),
            Text(
              l10n.signInSubtitle,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        if (methods.hasPassword) PasswordForm(viewModel: viewModel),
        if (methods.hasPassword && methods.hasSingleSignOn)
          Row(
            spacing: 12,
            children: [
              const Expanded(child: Divider()),
              Text(
                l10n.signInOr,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const Expanded(child: Divider()),
            ],
          ),
        if (methods.hasSingleSignOn)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              OutlinedButton(
                key: Keys.signInSingleSignOn,
                onPressed: viewModel.singleSignOn.isRunning
                    ? null
                    : () => unawaited(viewModel.singleSignOn.execute()),
                child: Text(l10n.signInOidc),
              ),
              if (viewModel.singleSignOnError case final error?)
                ErrorText(
                  l10n.errorMessage(error),
                  key: Keys.signInSingleSignOnError,
                ),
            ],
          ),
        if (!methods.hasPassword && !methods.hasSingleSignOn)
          Text(l10n.signInNoMethods, key: Keys.signInUnavailable),
      ],
    );
  }
}

/// Names the server the person signs in to and, where the person chooses it, leads
/// back to the server screen.
final class const _Server({
  required final SignInViewModel viewModel,
  required final String host,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final busy = viewModel.isSigningIn || viewModel.changeServer.isRunning;
    // The line starts where the card starts and the button ends where it ends: both
    // on whole pixels. Centred, the text would start between two pixels and be drawn
    // blurred, which its muted colour cannot afford. The text takes the room it
    // needs and no more.
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: Text(
            l10n.signInServer(host),
            key: Keys.signInServer,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        if (viewModel.canChangeServer)
          TextButton(
            key: Keys.signInChangeServer,
            onPressed: busy
                ? null
                : () => unawaited(viewModel.changeServer.execute()),
            child: Text(l10n.actionChangeServer),
          ),
      ],
    );
  }
}
