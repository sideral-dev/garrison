import 'package:flutter/widgets.dart';
import 'package:garrison/domain/models/app_language.dart';

/// The keys of every interactive widget and of every text a test reads.
///
/// Tests find widgets by these keys, never by text or type, so a translation or a
/// restyle does not break them.
abstract final class Keys {
  static const signInCard = ValueKey('sign-in-card');
  static const signInUsername = ValueKey('sign-in-username');
  static const signInPassword = ValueKey('sign-in-password');
  static const signInSubmit = ValueKey('sign-in-submit');
  static const signInError = ValueKey('sign-in-error');
  static const signInSingleSignOn = ValueKey('sign-in-oidc');
  static const signInSingleSignOnError = ValueKey('sign-in-oidc-error');
  static const signInUnavailable = ValueKey('sign-in-unavailable');
  static const signInServer = ValueKey('sign-in-server');
  static const signInChangeServer = ValueKey('sign-in-change-server');

  static const serverCard = ValueKey('server-card');
  static const serverAddress = ValueKey('server-address');
  static const serverSubmit = ValueKey('server-submit');
  static const serverError = ValueKey('server-error');

  static const homeGreeting = ValueKey('home-greeting');
  static const homeRole = ValueKey('home-role');
  static const signOut = ValueKey('sign-out');

  static const languageButton = ValueKey('language-button');
  static const themeToggle = ValueKey('theme-toggle');
  static const diagnosticsButton = ValueKey('diagnostics-button');
  static const diagnosticsSwitch = ValueKey('diagnostics-switch');
  static const diagnosticsError = ValueKey('diagnostics-error');
  static const diagnosticsClose = ValueKey('diagnostics-close');

  static const failureScreen = ValueKey('failure-screen');
  static const failureMessage = ValueKey('failure-message');
  static const failureTraceId = ValueKey('failure-trace-id');
  static const failureRetry = ValueKey('failure-retry');
  static const failureChangeServer = ValueKey('failure-change-server');

  static const notFoundTitle = ValueKey('not-found-title');
  static const notFoundHome = ValueKey('not-found-home');

  static const slowConnectionNotice = ValueKey('slow-connection-notice');
  static const loading = ValueKey('loading');

  static const navigationRail = ValueKey('app-sidebar');
  static const navigationDrawer = ValueKey('app-drawer');
  static const navigationToggle = ValueKey('sidebar-toggle');
  static const navigationHome = ValueKey('nav-home');

  static ValueKey<String> languageOption(AppLanguage language) =>
      ValueKey('language-option-${language.tag}');
}
