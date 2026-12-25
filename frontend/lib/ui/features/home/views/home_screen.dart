import 'dart:async';

import 'package:garrison/domain/models/user.dart';
import 'package:garrison/ui/core/keys.dart';
import 'package:garrison/ui/core/localization.dart';
import 'package:garrison/ui/features/home/view_models/home_view_model.dart';
import 'package:material_ui/material_ui.dart';

/// A screen that greets the signed-in person and lets them sign out.
final class const HomeScreen({
  super.key,
  required final HomeViewModel viewModel,
}) extends StatefulWidget {
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

final class _HomeScreenState extends State<HomeScreen> {
  @override
  void initState() {
    super.initState();
    widget.viewModel.signOut.addListener(_showSignOutError);
  }

  @override
  void dispose() {
    widget.viewModel.signOut.removeListener(_showSignOutError);
    super.dispose();
  }

  void _showSignOutError() {
    final error = widget.viewModel.signOut.error;
    if (error == null || !mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.l10n.errorMessage(error))));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: widget.viewModel,
      builder: (_, _) {
        final user = widget.viewModel.user;
        if (user == null) return const SizedBox.shrink();
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 12,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    l10n.homeGreeting(user.displayName),
                    key: Keys.homeGreeting,
                    style: theme.textTheme.headlineMedium,
                    textAlign: TextAlign.center,
                  ),
                ),
                Text(
                  switch (user.role) {
                    UserRole.admin => l10n.roleAdmin,
                    UserRole.user => l10n.roleUser,
                  },
                  key: Keys.homeRole,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 4),
                OutlinedButton(
                  key: Keys.signOut,
                  onPressed: widget.viewModel.signOut.isRunning
                      ? null
                      : () => unawaited(widget.viewModel.signOut.execute()),
                  child: Text(l10n.actionSignOut),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
