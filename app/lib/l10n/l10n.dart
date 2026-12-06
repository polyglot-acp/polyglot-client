import 'package:flutter/widgets.dart';

import 'generated/app_localizations.dart';

export 'generated/app_localizations.dart';

/// Convenient, test-safe accessor for generated [AppLocalizations].
///
/// Inside [PolyglotApp], `AppLocalizations.of(context)` resolves the active
/// `en` / `zh-Hans` bundle. In isolated widget tests that omit
/// `localizationsDelegates`, this falls back cleanly to English instead of
/// throwing a null check error.
extension PolyglotL10nContext on BuildContext {
  AppLocalizations get l10n =>
      AppLocalizations.of(this) ?? lookupAppLocalizations(const Locale('en'));
}

/// Resolves an [AppLocalizations] instance outside a widget tree (for example
/// when building OS notifications or formatting non-widget labels).
AppLocalizations resolvePolyglotL10n(Locale? locale) {
  final lang = locale?.languageCode.toLowerCase();
  if (lang == 'zh') {
    return lookupAppLocalizations(const Locale('zh'));
  }
  return lookupAppLocalizations(const Locale('en'));
}
