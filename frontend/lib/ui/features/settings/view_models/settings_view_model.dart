import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:garrison/data/repositories/session_repository.dart';
import 'package:garrison/data/repositories/settings_repository.dart';
import 'package:garrison/domain/models/app_language.dart';
import 'package:garrison/domain/models/session_state.dart';
import 'package:garrison/domain/models/theme_preference.dart';
import 'package:garrison/domain/models/user.dart';
import 'package:garrison/utils/command.dart';

/// State of the language menu, the theme button and the diagnostics switch.
final class SettingsViewModel({
  required final SettingsRepository _settings,
  required final SessionRepository _session,

  /// Whether the pseudo-language is offered: debug builds only.
  required final bool _debug,
}) extends ChangeNotifier {
  this {
    _lastDiagnostics = _diagnostics;
    _settings.addListener(_onSettingsChanged);
    _session.addListener(_onSessionChanged);
    _saveDiagnostics.addListener(_onSaveChanged);
  }

  late final Command1<User, bool> _saveDiagnostics = Command1(
    (optIn) => _session.setDiagnosticsOptIn(optIn: optIn),
  );

  /// What the person just chose, while the server is told.
  bool? _chosenDiagnostics;
  UserDiagnostics? _lastDiagnostics;
  bool _disposed = false;

  void _onSettingsChanged() {
    if (!_disposed) notifyListeners();
  }

  void _onSessionChanged() {
    if (_disposed) return;
    final current = _diagnostics;
    if (current == _lastDiagnostics) return;
    _lastDiagnostics = current;
    notifyListeners();
  }

  void _onSaveChanged() {
    if (!_disposed) notifyListeners();
  }

  List<AppLanguage> get languages => AppLanguage.choices(debug: _debug);

  /// The language in use when the device prefers [deviceLocales].
  AppLanguage language(List<Locale> deviceLocales) =>
      _settings.language ?? AppLanguage.forDevice(deviceLocales);

  Future<void> setLanguage(AppLanguage language) =>
      _settings.setLanguage(language);

  /// Switches to the theme opposite to the one on screen, whose brightness is
  /// [current].
  Future<void> toggleTheme(Brightness current) => _settings.setTheme(
    current == Brightness.dark ? ThemePreference.light : ThemePreference.dark,
  );

  UserDiagnostics? get _diagnostics => switch (_session.state) {
    SignedIn(:final user) => user.diagnostics,
    SessionLoading() || SignedOut() || SessionUnknown() => null,
  };

  /// Whether sending diagnostics is a choice here: somebody is signed in, and the
  /// server relays them.
  bool get offersDiagnostics => _diagnostics?.isAvailable ?? false;

  /// Whether the app sends its diagnostics.
  ///
  /// Uses what the person just chose, or else what the server holds. Off until the
  /// person says otherwise.
  bool get sendsDiagnostics =>
      _chosenDiagnostics ?? _diagnostics?.isOptedIn ?? false;

  /// Whether the server is being told the choice.
  bool get isSavingDiagnostics => _saveDiagnostics.isRunning;

  /// Why the last choice was not taken.
  Exception? get diagnosticsError => _saveDiagnostics.error;

  /// Tells the server whether the app may send its diagnostics.
  ///
  /// When the server does not take the choice, [sendsDiagnostics] goes back to what
  /// it holds.
  Future<void> setDiagnostics({required bool send}) async {
    if (_disposed || isSavingDiagnostics) return;
    _chosenDiagnostics = send;
    try {
      await _saveDiagnostics.execute(send);
    } finally {
      _chosenDiagnostics = null;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _settings.removeListener(_onSettingsChanged);
    _session.removeListener(_onSessionChanged);
    _saveDiagnostics
      ..removeListener(_onSaveChanged)
      ..dispose();
    super.dispose();
  }
}
