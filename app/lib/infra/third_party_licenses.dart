import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

bool _thirdPartyLicensesRegistered = false;

/// Registers license texts for non-pub third-party assets bundled with Polyglot
/// (SIL OFL 1.1 fonts, MIT icon packs, and Chromium Embedded Framework) into
/// Flutter's [LicenseRegistry] so they appear in `showLicensePage`.
void registerPolyglotThirdPartyLicenses() {
  if (_thirdPartyLicensesRegistered) return;
  _thirdPartyLicensesRegistered = true;

  LicenseRegistry.addLicense(() async* {
    const entries = <({List<String> packages, String assetPath})>[
      (
        packages: <String>['Newsreader (Font)'],
        assetPath: 'packages/polyglot_ui_kit/assets/fonts/OFL-Newsreader.txt',
      ),
      (
        packages: <String>['IBM Plex Sans (Font)'],
        assetPath: 'packages/polyglot_ui_kit/assets/fonts/OFL-IBMPlexSans.txt',
      ),
      (
        packages: <String>['JetBrains Mono (Font)'],
        assetPath: 'packages/polyglot_ui_kit/assets/fonts/OFL-JetBrainsMono.txt',
      ),
      (
        packages: <String>['Catppuccin Icons for VSCode'],
        assetPath:
            'packages/polyglot_ui_kit/assets/icons/catppuccin/LICENSE',
      ),
      (
        packages: <String>['@lobehub/icons'],
        assetPath: 'assets/icons/providers/LICENSE',
      ),
      (
        packages: <String>['Chromium Embedded Framework (CEF)'],
        assetPath: 'assets/licenses/CEF-LICENSE.txt',
      ),
    ];

    for (final entry in entries) {
      try {
        final text = await rootBundle.loadString(entry.assetPath);
        yield LicenseEntryWithLineBreaks(entry.packages, text);
      } catch (_) {
        // Ignore missing assets in minimal test harnesses.
      }
    }
  });
}
