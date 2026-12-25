import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_pt.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegates.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        ...GlobalMaterialLocalizations.delegates,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('en', 'XA'),
    Locale('pt'),
  ];

  /// The product name. Not translated.
  ///
  /// In en, this message translates to:
  /// **'garrison'**
  String get appName;

  /// Button that repeats a failed request.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get actionRetry;

  /// Button that ends the session.
  ///
  /// In en, this message translates to:
  /// **'Sign out'**
  String get actionSignOut;

  /// Greeting on the home screen.
  ///
  /// In en, this message translates to:
  /// **'Hello, {name}'**
  String homeGreeting(String name);

  /// Name of the admin role.
  ///
  /// In en, this message translates to:
  /// **'Administrator'**
  String get roleAdmin;

  /// Name of the user role.
  ///
  /// In en, this message translates to:
  /// **'Member'**
  String get roleUser;

  /// Navigation entry for the home screen.
  ///
  /// In en, this message translates to:
  /// **'Home'**
  String get navHome;

  /// Accessibility label of the navigation area.
  ///
  /// In en, this message translates to:
  /// **'Main navigation'**
  String get navLabel;

  /// Tooltip of the button that opens the navigation drawer on a narrow window.
  ///
  /// In en, this message translates to:
  /// **'Open navigation'**
  String get navOpen;

  /// Tooltip of the button that widens the navigation rail.
  ///
  /// In en, this message translates to:
  /// **'Expand navigation'**
  String get navExpand;

  /// Tooltip of the button that narrows the navigation rail.
  ///
  /// In en, this message translates to:
  /// **'Collapse navigation'**
  String get navCollapse;

  /// Label of the language menu.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get settingsLanguage;

  /// Tooltip of the theme button while the dark theme is on.
  ///
  /// In en, this message translates to:
  /// **'Switch to the light theme'**
  String get settingsThemeLight;

  /// Tooltip of the theme button while the light theme is on.
  ///
  /// In en, this message translates to:
  /// **'Switch to the dark theme'**
  String get settingsThemeDark;

  /// Tooltip of the button, and title of the dialog, about sending diagnostics.
  ///
  /// In en, this message translates to:
  /// **'Diagnostics'**
  String get settingsDiagnostics;

  /// Label of the switch that lets the app send its error reports and request timings.
  ///
  /// In en, this message translates to:
  /// **'Send diagnostics'**
  String get settingsDiagnosticsSend;

  /// One sentence under the diagnostics switch that says what is sent, and where.
  ///
  /// In en, this message translates to:
  /// **'The app sends its error reports and the timing of its requests to your garrison server, to help find problems.'**
  String get settingsDiagnosticsExplanation;

  /// Button that closes a dialog.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get actionClose;

  /// Name of the English language, in English.
  ///
  /// In en, this message translates to:
  /// **'English'**
  String get languageEn;

  /// Name of European Portuguese, in Portuguese.
  ///
  /// In en, this message translates to:
  /// **'Português (Portugal)'**
  String get languagePt;

  /// Name of the development-only pseudo-language.
  ///
  /// In en, this message translates to:
  /// **'Pseudo-language'**
  String get languagePseudo;

  /// Shown for an unknown address.
  ///
  /// In en, this message translates to:
  /// **'This page does not exist.'**
  String get notFoundTitle;

  /// Button on the not-found screen.
  ///
  /// In en, this message translates to:
  /// **'Go to the home page'**
  String get notFoundGoHome;

  /// Title of the full-screen error.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong.'**
  String get failureTitle;

  /// Trace ID a user can quote to support.
  ///
  /// In en, this message translates to:
  /// **'Reference: {traceId}'**
  String failureReference(String traceId);

  /// Shown when a request never reached the server.
  ///
  /// In en, this message translates to:
  /// **'The server cannot be reached. Check your connection.'**
  String get failureOffline;

  /// Notice while a request is slow.
  ///
  /// In en, this message translates to:
  /// **'The server is taking longer than usual…'**
  String get connectionSlow;

  /// Accessibility label of a progress indicator.
  ///
  /// In en, this message translates to:
  /// **'Loading…'**
  String get loading;

  /// Title of the sign-in card.
  ///
  /// In en, this message translates to:
  /// **'Sign in'**
  String get signInTitle;

  /// Subtitle of the sign-in card.
  ///
  /// In en, this message translates to:
  /// **'Welcome to garrison.'**
  String get signInSubtitle;

  /// Label of the username field.
  ///
  /// In en, this message translates to:
  /// **'Username'**
  String get signInUsername;

  /// Label of the password field.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get signInPassword;

  /// Button that submits the password form.
  ///
  /// In en, this message translates to:
  /// **'Sign in'**
  String get signInSubmit;

  /// The submit button while the request runs.
  ///
  /// In en, this message translates to:
  /// **'Signing in…'**
  String get signInSubmitting;

  /// Button that starts single sign-on.
  ///
  /// In en, this message translates to:
  /// **'Sign in with single sign-on'**
  String get signInOidc;

  /// Separator between the password form and single sign-on.
  ///
  /// In en, this message translates to:
  /// **'or'**
  String get signInOr;

  /// Shown when the server offers no sign-in method.
  ///
  /// In en, this message translates to:
  /// **'Sign-in is not available. Ask your administrator.'**
  String get signInNoMethods;

  /// Under the sign-in card: the server the person signs in to.
  ///
  /// In en, this message translates to:
  /// **'Server: {host}'**
  String signInServer(String host);

  /// Title of the page the system browser shows when single sign-on has handed its answer to the desktop app.
  ///
  /// In en, this message translates to:
  /// **'Back to garrison'**
  String get signInReturnTitle;

  /// Text of the page the system browser shows when single sign-on has handed its answer to the desktop app. Shown whether sign-in worked or not: the app says which.
  ///
  /// In en, this message translates to:
  /// **'You can close this window and return to garrison.'**
  String get signInReturnMessage;

  /// Button that leads back to the server screen: under the sign-in card, and where a server does not answer.
  ///
  /// In en, this message translates to:
  /// **'Change server'**
  String get actionChangeServer;

  /// Title of the card that asks for the server's address.
  ///
  /// In en, this message translates to:
  /// **'Connect to your server'**
  String get serverTitle;

  /// Subtitle of the card that asks for the server's address.
  ///
  /// In en, this message translates to:
  /// **'Enter the address of your garrison server.'**
  String get serverSubtitle;

  /// Label of the field for the server's address.
  ///
  /// In en, this message translates to:
  /// **'Server address'**
  String get serverAddress;

  /// Button that checks the server's address and goes on.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get serverSubmit;

  /// The connect button while the address is checked.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get serverSubmitting;

  /// Shown when the address field is empty.
  ///
  /// In en, this message translates to:
  /// **'Enter the address of the server.'**
  String get serverAddressRequired;

  /// Shown when what was typed is not the address of a server. The example address is not translated.
  ///
  /// In en, this message translates to:
  /// **'Check the address. It looks like garrison.example.com.'**
  String get serverAddressInvalid;

  /// Shown for an address that starts with http://.
  ///
  /// In en, this message translates to:
  /// **'The address must start with https://.'**
  String get serverAddressNotSecure;

  /// Shown when nothing answers at the address, or something that is not garrison.
  ///
  /// In en, this message translates to:
  /// **'No garrison server answers at this address.'**
  String get serverNoAnswer;

  /// Shown when the username field is empty.
  ///
  /// In en, this message translates to:
  /// **'Enter your username.'**
  String get validationUsernameRequired;

  /// Shown when the password field is empty.
  ///
  /// In en, this message translates to:
  /// **'Enter your password.'**
  String get validationPasswordRequired;

  /// Shown for the API error code `invalid_request`.
  ///
  /// In en, this message translates to:
  /// **'Some of the information is not valid.'**
  String get errorInvalidRequest;

  /// Shown for the API error code `invalid_credentials`.
  ///
  /// In en, this message translates to:
  /// **'The username or password is wrong.'**
  String get errorInvalidCredentials;

  /// Shown for the API error code `unauthenticated`.
  ///
  /// In en, this message translates to:
  /// **'Sign in to continue.'**
  String get errorUnauthenticated;

  /// Shown for the API error code `forbidden`.
  ///
  /// In en, this message translates to:
  /// **'You do not have access to this.'**
  String get errorForbidden;

  /// Shown for the API error code `not_found`.
  ///
  /// In en, this message translates to:
  /// **'This could not be found.'**
  String get errorNotFound;

  /// Shown for the API error code `method_not_allowed`.
  ///
  /// In en, this message translates to:
  /// **'This action is not supported.'**
  String get errorMethodNotAllowed;

  /// Shown for the API error code `conflict`.
  ///
  /// In en, this message translates to:
  /// **'This conflicts with a change made elsewhere. Reload and try again.'**
  String get errorConflict;

  /// Shown for the API error code `username_taken`.
  ///
  /// In en, this message translates to:
  /// **'This username is taken.'**
  String get errorUsernameTaken;

  /// Shown for the API error code `payload_too_large`.
  ///
  /// In en, this message translates to:
  /// **'This is too large to send.'**
  String get errorPayloadTooLarge;

  /// Shown for the API error code `unsupported_media_type`.
  ///
  /// In en, this message translates to:
  /// **'This kind of content is not supported.'**
  String get errorUnsupportedMediaType;

  /// Shown for the API error code `rate_limited`.
  ///
  /// In en, this message translates to:
  /// **'Too many attempts. Wait a moment and try again.'**
  String get errorRateLimited;

  /// Shown for the API error code `oidc_failed`.
  ///
  /// In en, this message translates to:
  /// **'Single sign-on did not complete. Try again.'**
  String get errorOidcFailed;

  /// Shown for the API error code `invalid_code`.
  ///
  /// In en, this message translates to:
  /// **'The sign-in link has expired. Start again.'**
  String get errorInvalidCode;

  /// Shown for the API error code `internal`.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong on our side.'**
  String get errorInternal;

  /// Shown for the API error code `unavailable`.
  ///
  /// In en, this message translates to:
  /// **'The service is not available right now. Try again soon.'**
  String get errorUnavailable;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'pt'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when language+country codes are specified.
  switch (locale.languageCode) {
    case 'en':
      {
        switch (locale.countryCode) {
          case 'XA':
            return AppLocalizationsEnXa();
        }
        break;
      }
  }

  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'pt':
      return AppLocalizationsPt();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
