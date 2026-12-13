import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/infra/third_party_licenses.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('registers bundled OFL fonts, MIT icons, and CEF BSD-3 licenses', () async {
    registerPolyglotThirdPartyLicenses();

    final packages = <String>{};
    await for (final entry in LicenseRegistry.licenses) {
      packages.addAll(entry.packages);
    }

    expect(packages, contains('Newsreader (Font)'));
    expect(packages, contains('IBM Plex Sans (Font)'));
    expect(packages, contains('JetBrains Mono (Font)'));
    expect(packages, contains('Catppuccin Icons for VSCode'));
    expect(packages, contains('@lobehub/icons'));
    expect(packages, contains('Chromium Embedded Framework (CEF)'));
  });
}
