import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

bool _uiKitLicensesRegistered = false;

/// Package name used to resolve bundled `polyglot_ui_kit` assets and fonts.
const String polyglotUiKitPackageName = 'polyglot_ui_kit';

/// Registers bundled third-party licenses shipped inside `polyglot_ui_kit`
/// (SIL OFL 1.1 fonts and MIT Catppuccin SVG file icons) into Flutter's
/// [LicenseRegistry].
void registerPolyglotUiKitLicenses() {
  if (_uiKitLicensesRegistered) return;
  _uiKitLicensesRegistered = true;

  LicenseRegistry.addLicense(() async* {
    const entries = <({List<String> packages, String assetPath})>[
      (
        packages: <String>['Newsreader (Font)'],
        assetPath:
            'packages/$polyglotUiKitPackageName/assets/fonts/OFL-Newsreader.txt',
      ),
      (
        packages: <String>['IBM Plex Sans (Font)'],
        assetPath:
            'packages/$polyglotUiKitPackageName/assets/fonts/OFL-IBMPlexSans.txt',
      ),
      (
        packages: <String>['JetBrains Mono (Font)'],
        assetPath:
            'packages/$polyglotUiKitPackageName/assets/fonts/OFL-JetBrainsMono.txt',
      ),
      (
        packages: <String>['Catppuccin Icons for VSCode'],
        assetPath:
            'packages/$polyglotUiKitPackageName/assets/icons/catppuccin/LICENSE',
      ),
    ];

    for (final entry in entries) {
      try {
        final text = await rootBundle.loadString(entry.assetPath);
        yield LicenseEntryWithLineBreaks(entry.packages, text);
      } catch (_) {
        // Ignore missing assets in minimal headless test harnesses.
      }
    }
  });
}
