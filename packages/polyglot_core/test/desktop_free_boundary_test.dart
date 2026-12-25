import 'package:test/test.dart';

import 'helpers/package_boundary_scanner.dart';

/// ADR 0010 & ADR 0011 automated desktop-free boundary guardrails for
/// `packages/polyglot_core`.
final List<RegExp> _forbiddenImports = <RegExp>[
  RegExp(r'^package:flutter/'),
  RegExp(r'^package:material_ui/'),
  RegExp(r'^package:cupertino_ui/'),
  RegExp(r'^package:window_manager/'),
  RegExp(r'^package:nativeapi/'),
  RegExp(r'^package:webview_cef/'),
  RegExp(r'^package:desktop_webview_window/'),
  RegExp(r'^package:sqlite3/'),
  RegExp(r'^package:file_selector/'),
  RegExp(r'^package:polyglot/'),
  RegExp(r'^package:ffi/'),
  RegExp(r'^package:acp/(?!models\.dart$)'),
  RegExp(r'^dart:ffi$'),
  RegExp(r'^dart:ui$'),
  RegExp(r'process_runner\.dart$'),
  RegExp(r'desktop_window\.dart$'),
];

const List<String> _forbiddenPubspecDeps = <String>[
  'sdk: flutter',
  'window_manager',
  'nativeapi',
  'webview_cef',
  'desktop_webview_window',
  'sqlite3',
  'material_ui',
  'cupertino_ui',
  'file_selector',
  'ffi:',
  'polyglot:',
];

void main() {
  group('ADR 0011 desktop-free boundary guardrails (polyglot_core)', () {
    test('enforces forbidden imports, pubspec deps, and 1,500 LOC ceiling', () {
      final violations = collectDesktopFreeBoundaryViolations(
        packageName: 'polyglot_core',
        forbiddenImportPatterns: _forbiddenImports,
        forbiddenPubspecEntries: _forbiddenPubspecDeps,
      );
      expect(violations, isEmpty, reason: violations.join('\n'));
    });

    test('directive parser handles comments, annotations, multi-line, and conditional directives', () {
      const sample = '''
// import 'package:flutter/material.dart';
/* nested /* comment import 'dart:ffi'; */ */
@Deprecated('see https://example.com/{not-a-brace}')
import
  'dart:ffi';
export 'a.dart'
    if (dart.library.io) 'package:acp/src/acpd_ffi_bindings.dart';
part 'part_file.dart';
part of 'ignored_part_of.dart';

const String sampleDoc = """
import 'package:flutter/widgets.dart';
""";
''';
      expect(
        extractDartDirectiveUris(sample),
        equals(<String>[
          'dart:ffi',
          'a.dart',
          'package:acp/src/acpd_ffi_bindings.dart',
          'part_file.dart',
        ]),
      );
      expect(_forbiddenImports.any((r) => r.hasMatch('package:acp/models.dart')), isFalse);
      expect(_forbiddenImports.any((r) => r.hasMatch('package:acp/acp.dart')), isTrue);
      expect(_forbiddenImports.any((r) => r.hasMatch('package:ffi/ffi.dart')), isTrue);
      expect(_forbiddenImports.any((r) => r.hasMatch('dart:ui')), isTrue);
    });
  });
}
