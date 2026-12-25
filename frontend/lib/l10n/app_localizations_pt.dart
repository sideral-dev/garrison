// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Portuguese (`pt`).
class AppLocalizationsPt extends AppLocalizations {
  AppLocalizationsPt([String locale = 'pt']) : super(locale);

  @override
  String get appName => 'garrison';

  @override
  String get actionRetry => 'Tentar novamente';

  @override
  String get actionSignOut => 'Terminar sessão';

  @override
  String homeGreeting(String name) {
    return 'Olá, $name';
  }

  @override
  String get roleAdmin => 'Administrador';

  @override
  String get roleUser => 'Membro';

  @override
  String get navHome => 'Início';

  @override
  String get navLabel => 'Navegação principal';

  @override
  String get navOpen => 'Abrir navegação';

  @override
  String get navExpand => 'Expandir navegação';

  @override
  String get navCollapse => 'Recolher navegação';

  @override
  String get settingsLanguage => 'Idioma';

  @override
  String get settingsThemeLight => 'Mudar para o tema claro';

  @override
  String get settingsThemeDark => 'Mudar para o tema escuro';

  @override
  String get settingsDiagnostics => 'Diagnósticos';

  @override
  String get settingsDiagnosticsSend => 'Enviar diagnósticos';

  @override
  String get settingsDiagnosticsExplanation =>
      'A aplicação envia os relatórios de erros e os tempos dos seus pedidos para o seu servidor garrison, para ajudar a encontrar problemas.';

  @override
  String get actionClose => 'Fechar';

  @override
  String get languageEn => 'English';

  @override
  String get languagePt => 'Português (Portugal)';

  @override
  String get languagePseudo => 'Pseudoidioma';

  @override
  String get notFoundTitle => 'Esta página não existe.';

  @override
  String get notFoundGoHome => 'Ir para a página inicial';

  @override
  String get failureTitle => 'Ocorreu um erro.';

  @override
  String failureReference(String traceId) {
    return 'Referência: $traceId';
  }

  @override
  String get failureOffline =>
      'Não é possível contactar o servidor. Verifique a ligação.';

  @override
  String get connectionSlow =>
      'O servidor está a demorar mais do que o habitual…';

  @override
  String get loading => 'A carregar…';

  @override
  String get signInTitle => 'Iniciar sessão';

  @override
  String get signInSubtitle => 'Bem-vindo ao garrison.';

  @override
  String get signInUsername => 'Nome de utilizador';

  @override
  String get signInPassword => 'Palavra-passe';

  @override
  String get signInSubmit => 'Iniciar sessão';

  @override
  String get signInSubmitting => 'A iniciar sessão…';

  @override
  String get signInOidc => 'Iniciar sessão com autenticação única';

  @override
  String get signInOr => 'ou';

  @override
  String get signInNoMethods =>
      'Não é possível iniciar sessão. Contacte o administrador.';

  @override
  String signInServer(String host) {
    return 'Servidor: $host';
  }

  @override
  String get signInReturnTitle => 'De volta ao garrison';

  @override
  String get signInReturnMessage =>
      'Pode fechar esta janela e voltar ao garrison.';

  @override
  String get actionChangeServer => 'Mudar de servidor';

  @override
  String get serverTitle => 'Ligar ao seu servidor';

  @override
  String get serverSubtitle => 'Introduza o endereço do seu servidor garrison.';

  @override
  String get serverAddress => 'Endereço do servidor';

  @override
  String get serverSubmit => 'Ligar';

  @override
  String get serverSubmitting => 'A verificar…';

  @override
  String get serverAddressRequired => 'Introduza o endereço do servidor.';

  @override
  String get serverAddressInvalid =>
      'Verifique o endereço. É semelhante a garrison.example.com.';

  @override
  String get serverAddressNotSecure =>
      'O endereço tem de começar por https://.';

  @override
  String get serverNoAnswer =>
      'Nenhum servidor garrison responde neste endereço.';

  @override
  String get validationUsernameRequired => 'Introduza o nome de utilizador.';

  @override
  String get validationPasswordRequired => 'Introduza a palavra-passe.';

  @override
  String get errorInvalidRequest => 'Alguns dos dados não são válidos.';

  @override
  String get errorInvalidCredentials =>
      'O nome de utilizador ou a palavra-passe estão errados.';

  @override
  String get errorUnauthenticated => 'Inicie sessão para continuar.';

  @override
  String get errorForbidden => 'Não tem acesso a este conteúdo.';

  @override
  String get errorNotFound => 'Não foi possível encontrar este conteúdo.';

  @override
  String get errorMethodNotAllowed => 'Esta ação não é suportada.';

  @override
  String get errorConflict =>
      'Este conteúdo foi alterado noutro lado. Recarregue e tente novamente.';

  @override
  String get errorUsernameTaken =>
      'Este nome de utilizador já está a ser usado.';

  @override
  String get errorPayloadTooLarge =>
      'O conteúdo é demasiado grande para enviar.';

  @override
  String get errorUnsupportedMediaType =>
      'Este tipo de conteúdo não é suportado.';

  @override
  String get errorRateLimited =>
      'Demasiadas tentativas. Aguarde um momento e tente novamente.';

  @override
  String get errorOidcFailed =>
      'A autenticação única não foi concluída. Tente novamente.';

  @override
  String get errorInvalidCode =>
      'A ligação de início de sessão expirou. Comece de novo.';

  @override
  String get errorInternal => 'Ocorreu um erro do nosso lado.';

  @override
  String get errorUnavailable =>
      'O serviço não está disponível neste momento. Tente novamente em breve.';
}
