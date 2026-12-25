import 'dart:async';

import 'package:flutter/services.dart';
import 'package:garrison/ui/core/keys.dart';
import 'package:garrison/ui/core/localization.dart';
import 'package:garrison/ui/core/widgets/error_text.dart';
import 'package:garrison/ui/features/auth/view_models/sign_in_view_model.dart';
import 'package:material_ui/material_ui.dart';

/// The username and password fields with their submit button.
final class const PasswordForm({
  super.key,
  required final SignInViewModel viewModel,
}) extends StatefulWidget {
  @override
  State<PasswordForm> createState() => _PasswordFormState();
}

final class _PasswordFormState extends State<PasswordForm> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode();

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    await widget.viewModel.submitPassword(
      username: _username.text,
      password: _password.text,
    );
    if (mounted &&
        widget.viewModel.missing == null &&
        widget.viewModel.passwordError == null) {
      TextInput.finishAutofillContext();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final viewModel = widget.viewModel;
    final problem = switch (viewModel.missing) {
      MissingField.username => l10n.validationUsernameRequired,
      MissingField.password => l10n.validationPasswordRequired,
      null => switch (viewModel.passwordError) {
        final error? => l10n.errorMessage(error),
        null => null,
      },
    };

    return AutofillGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          TextField(
            key: Keys.signInUsername,
            controller: _username,
            decoration: InputDecoration(labelText: l10n.signInUsername),
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.text,
            autofillHints: const [AutofillHints.username],
            textInputAction: TextInputAction.next,
            onSubmitted: (_) => _passwordFocus.requestFocus(),
          ),
          TextField(
            key: Keys.signInPassword,
            controller: _password,
            focusNode: _passwordFocus,
            decoration: InputDecoration(labelText: l10n.signInPassword),
            obscureText: true,
            enableSuggestions: false,
            autocorrect: false,
            autofillHints: const [AutofillHints.password],
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => unawaited(_submit()),
          ),
          if (problem != null) ErrorText(problem, key: Keys.signInError),
          FilledButton(
            key: Keys.signInSubmit,
            onPressed: viewModel.isSigningIn
                ? null
                : () => unawaited(_submit()),
            child: Text(
              viewModel.isSigningIn ? l10n.signInSubmitting : l10n.signInSubmit,
            ),
          ),
        ],
      ),
    );
  }
}
