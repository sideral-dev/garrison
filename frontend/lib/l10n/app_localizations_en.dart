// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appName => 'garrison';

  @override
  String get actionRetry => 'Try again';

  @override
  String get actionSignOut => 'Sign out';

  @override
  String homeGreeting(String name) {
    return 'Hello, $name';
  }

  @override
  String get roleAdmin => 'Administrator';

  @override
  String get roleUser => 'Member';

  @override
  String get navHome => 'Home';

  @override
  String get navLabel => 'Main navigation';

  @override
  String get navOpen => 'Open navigation';

  @override
  String get navExpand => 'Expand navigation';

  @override
  String get navCollapse => 'Collapse navigation';

  @override
  String get settingsLanguage => 'Language';

  @override
  String get settingsThemeLight => 'Switch to the light theme';

  @override
  String get settingsThemeDark => 'Switch to the dark theme';

  @override
  String get settingsDiagnostics => 'Diagnostics';

  @override
  String get settingsDiagnosticsSend => 'Send diagnostics';

  @override
  String get settingsDiagnosticsExplanation =>
      'The app sends its error reports and the timing of its requests to your garrison server, to help find problems.';

  @override
  String get actionClose => 'Close';

  @override
  String get languageEn => 'English';

  @override
  String get languagePt => 'Português (Portugal)';

  @override
  String get languagePseudo => 'Pseudo-language';

  @override
  String get notFoundTitle => 'This page does not exist.';

  @override
  String get notFoundGoHome => 'Go to the home page';

  @override
  String get failureTitle => 'Something went wrong.';

  @override
  String failureReference(String traceId) {
    return 'Reference: $traceId';
  }

  @override
  String get failureOffline =>
      'The server cannot be reached. Check your connection.';

  @override
  String get connectionSlow => 'The server is taking longer than usual…';

  @override
  String get loading => 'Loading…';

  @override
  String get signInTitle => 'Sign in';

  @override
  String get signInSubtitle => 'Welcome to garrison.';

  @override
  String get signInUsername => 'Username';

  @override
  String get signInPassword => 'Password';

  @override
  String get signInSubmit => 'Sign in';

  @override
  String get signInSubmitting => 'Signing in…';

  @override
  String get signInOidc => 'Sign in with single sign-on';

  @override
  String get signInOr => 'or';

  @override
  String get signInNoMethods =>
      'Sign-in is not available. Ask your administrator.';

  @override
  String signInServer(String host) {
    return 'Server: $host';
  }

  @override
  String get signInReturnTitle => 'Back to garrison';

  @override
  String get signInReturnMessage =>
      'You can close this window and return to garrison.';

  @override
  String get actionChangeServer => 'Change server';

  @override
  String get serverTitle => 'Connect to your server';

  @override
  String get serverSubtitle => 'Enter the address of your garrison server.';

  @override
  String get serverAddress => 'Server address';

  @override
  String get serverSubmit => 'Connect';

  @override
  String get serverSubmitting => 'Checking…';

  @override
  String get serverAddressRequired => 'Enter the address of the server.';

  @override
  String get serverAddressInvalid =>
      'Check the address. It looks like garrison.example.com.';

  @override
  String get serverAddressNotSecure => 'The address must start with https://.';

  @override
  String get serverNoAnswer => 'No garrison server answers at this address.';

  @override
  String get validationUsernameRequired => 'Enter your username.';

  @override
  String get validationPasswordRequired => 'Enter your password.';

  @override
  String get errorInvalidRequest => 'Some of the information is not valid.';

  @override
  String get errorInvalidCredentials => 'The username or password is wrong.';

  @override
  String get errorUnauthenticated => 'Sign in to continue.';

  @override
  String get errorForbidden => 'You do not have access to this.';

  @override
  String get errorNotFound => 'This could not be found.';

  @override
  String get errorMethodNotAllowed => 'This action is not supported.';

  @override
  String get errorConflict =>
      'This conflicts with a change made elsewhere. Reload and try again.';

  @override
  String get errorUsernameTaken => 'This username is taken.';

  @override
  String get errorPayloadTooLarge => 'This is too large to send.';

  @override
  String get errorUnsupportedMediaType =>
      'This kind of content is not supported.';

  @override
  String get errorRateLimited =>
      'Too many attempts. Wait a moment and try again.';

  @override
  String get errorOidcFailed => 'Single sign-on did not complete. Try again.';

  @override
  String get errorInvalidCode => 'The sign-in link has expired. Start again.';

  @override
  String get errorInternal => 'Something went wrong on our side.';

  @override
  String get errorUnavailable =>
      'The service is not available right now. Try again soon.';
}

/// The translations for English (`en_XA`).
class AppLocalizationsEnXa extends AppLocalizationsEn {
  AppLocalizationsEnXa() : super('en_XA');

  @override
  String get appName => '[gárrísöñ~~~]';

  @override
  String get actionRetry => '[Trý ágáíñ~~~]';

  @override
  String get actionSignOut => '[Sígñ öüt~~~]';

  @override
  String homeGreeting(String name) {
    return '[Héllö, $name~~~~]';
  }

  @override
  String get roleAdmin => '[Ádmíñístrátör~~~~]';

  @override
  String get roleUser => '[Mémbér~~]';

  @override
  String get navHome => '[Hömé~~]';

  @override
  String get navLabel => '[Máíñ ñávígátíöñ~~~~~]';

  @override
  String get navOpen => '[Öpéñ ñávígátíöñ~~~~~]';

  @override
  String get navExpand => '[Éxpáñd ñávígátíöñ~~~~~~]';

  @override
  String get navCollapse => '[Çöllápsé ñávígátíöñ~~~~~~]';

  @override
  String get settingsLanguage => '[Láñgüágé~~~]';

  @override
  String get settingsThemeLight => '[Swítçh tö thé líght thémé~~~~~~~~]';

  @override
  String get settingsThemeDark => '[Swítçh tö thé dárk thémé~~~~~~~~]';

  @override
  String get settingsDiagnostics => '[Díágñöstíçs~~~~]';

  @override
  String get settingsDiagnosticsSend => '[Séñd díágñöstíçs~~~~~]';

  @override
  String get settingsDiagnosticsExplanation =>
      '[Thé ápp séñds íts érrör répörts áñd thé tímíñg öf íts réqüésts tö ýöür gárrísöñ sérvér, tö hélp fíñd pröbléms.~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~]';

  @override
  String get actionClose => '[Çlösé~~]';

  @override
  String get languageEn => '[Éñglísh~~~]';

  @override
  String get languagePt => '[Pörtügüês (Pörtügál)~~~~~~]';

  @override
  String get languagePseudo => '[Pséüdö-láñgüágé~~~~~]';

  @override
  String get notFoundTitle => '[Thís págé döés ñöt éxíst.~~~~~~~~]';

  @override
  String get notFoundGoHome => '[Gö tö thé hömé págé~~~~~~]';

  @override
  String get failureTitle => '[Söméthíñg wéñt wröñg.~~~~~~~]';

  @override
  String failureReference(String traceId) {
    return '[Référéñçé: $traceId~~~~~~]';
  }

  @override
  String get failureOffline =>
      '[Thé sérvér çáññöt bé réáçhéd. Çhéçk ýöür çöññéçtíöñ.~~~~~~~~~~~~~~~~]';

  @override
  String get connectionSlow =>
      '[Thé sérvér ís tákíñg löñgér tháñ üsüál…~~~~~~~~~~~~]';

  @override
  String get loading => '[Löádíñg…~~~]';

  @override
  String get signInTitle => '[Sígñ íñ~~~]';

  @override
  String get signInSubtitle => '[Wélçömé tö gárrísöñ.~~~~~~]';

  @override
  String get signInUsername => '[Üsérñámé~~~]';

  @override
  String get signInPassword => '[Pásswörd~~~]';

  @override
  String get signInSubmit => '[Sígñ íñ~~~]';

  @override
  String get signInSubmitting => '[Sígñíñg íñ…~~~~]';

  @override
  String get signInOidc => '[Sígñ íñ wíth síñglé sígñ-öñ~~~~~~~~~]';

  @override
  String get signInOr => '[ör~]';

  @override
  String get signInNoMethods =>
      '[Sígñ-íñ ís ñöt áváíláblé. Ásk ýöür ádmíñístrátör.~~~~~~~~~~~~~~~]';

  @override
  String signInServer(String host) {
    return '[Sérvér: $host~~~~~]';
  }

  @override
  String get signInReturnTitle => '[Báçk tö gárrísöñ~~~~~]';

  @override
  String get signInReturnMessage =>
      '[Ýöü çáñ çlösé thís wíñdöw áñd rétürñ tö gárrísöñ.~~~~~~~~~~~~~~~]';

  @override
  String get actionChangeServer => '[Çháñgé sérvér~~~~]';

  @override
  String get serverTitle => '[Çöññéçt tö ýöür sérvér~~~~~~~]';

  @override
  String get serverSubtitle =>
      '[Éñtér thé áddréss öf ýöür gárrísöñ sérvér.~~~~~~~~~~~~~]';

  @override
  String get serverAddress => '[Sérvér áddréss~~~~~]';

  @override
  String get serverSubmit => '[Çöññéçt~~~]';

  @override
  String get serverSubmitting => '[Çhéçkíñg…~~~]';

  @override
  String get serverAddressRequired =>
      '[Éñtér thé áddréss öf thé sérvér.~~~~~~~~~~]';

  @override
  String get serverAddressInvalid =>
      '[Çhéçk thé áddréss. Ít lööks líké gárrísöñ.éxámplé.çöm.~~~~~~~~~~~~~~~~~]';

  @override
  String get serverAddressNotSecure =>
      '[Thé áddréss müst stárt wíth https://.~~~~~~~~~~~~]';

  @override
  String get serverNoAnswer =>
      '[Ñö gárrísöñ sérvér áñswérs át thís áddréss.~~~~~~~~~~~~~]';

  @override
  String get validationUsernameRequired => '[Éñtér ýöür üsérñámé.~~~~~~]';

  @override
  String get validationPasswordRequired => '[Éñtér ýöür pásswörd.~~~~~~]';

  @override
  String get errorInvalidRequest =>
      '[Sömé öf thé íñförmátíöñ ís ñöt válíd.~~~~~~~~~~~~]';

  @override
  String get errorInvalidCredentials =>
      '[Thé üsérñámé ör pásswörd ís wröñg.~~~~~~~~~~~]';

  @override
  String get errorUnauthenticated => '[Sígñ íñ tö çöñtíñüé.~~~~~~]';

  @override
  String get errorForbidden => '[Ýöü dö ñöt hávé áççéss tö thís.~~~~~~~~~~]';

  @override
  String get errorNotFound => '[Thís çöüld ñöt bé föüñd.~~~~~~~~]';

  @override
  String get errorMethodNotAllowed =>
      '[Thís áçtíöñ ís ñöt süppörtéd.~~~~~~~~~]';

  @override
  String get errorConflict =>
      '[Thís çöñflíçts wíth á çháñgé mádé élséwhéré. Rélöád áñd trý ágáíñ.~~~~~~~~~~~~~~~~~~~~]';

  @override
  String get errorUsernameTaken => '[Thís üsérñámé ís tákéñ.~~~~~~~]';

  @override
  String get errorPayloadTooLarge => '[Thís ís töö lárgé tö séñd.~~~~~~~~]';

  @override
  String get errorUnsupportedMediaType =>
      '[Thís kíñd öf çöñtéñt ís ñöt süppörtéd.~~~~~~~~~~~~]';

  @override
  String get errorRateLimited =>
      '[Töö máñý áttémpts. Wáít á möméñt áñd trý ágáíñ.~~~~~~~~~~~~~~~]';

  @override
  String get errorOidcFailed =>
      '[Síñglé sígñ-öñ díd ñöt çömplété. Trý ágáíñ.~~~~~~~~~~~~~]';

  @override
  String get errorInvalidCode =>
      '[Thé sígñ-íñ líñk hás éxpíréd. Stárt ágáíñ.~~~~~~~~~~~~~]';

  @override
  String get errorInternal => '[Söméthíñg wéñt wröñg öñ öür sídé.~~~~~~~~~~]';

  @override
  String get errorUnavailable =>
      '[Thé sérvíçé ís ñöt áváíláblé ríght ñöw. Trý ágáíñ sööñ.~~~~~~~~~~~~~~~~~]';
}
