import 'package:flutter_test/flutter_test.dart';

import '../../polyglot_core/test/helpers/package_boundary_scanner.dart';

/// ADR 0010 & ADR 0011 automated desktop-free & FFI-free boundary guardrails
/// for `packages/polyglot_ui_kit`.
final List<RegExp> _forbiddenImports = <RegExp>[
  RegExp(r'^dart:ffi$'),
  RegExp(r'^package:ffi/'),
  RegExp(r'^package:acp/(?!models\.dart$)'),
  RegExp(r'^package:polyglot/'),
  RegExp(r'^package:window_manager/'),
  RegExp(r'^package:nativeapi/'),
  RegExp(r'^package:desktop_webview_window/'),
  RegExp(r'^package:webview_cef/'),
  RegExp(r'^package:file_selector/'),
  RegExp(r'^package:sqlite3/'),
];

const List<String> _forbiddenPubspecDeps = <String>[
  'window_manager',
  'nativeapi',
  'desktop_webview_window',
  'webview_cef',
  'file_selector',
  'sqlite3',
  'ffi:',
  'polyglot:',
];

void main() {
  test('polyglot_ui_kit enforces desktop/FFI-free imports, pubspec, and 1,500 LOC ceiling', () {
    final violations = collectDesktopFreeBoundaryViolations(
      packageName: 'polyglot_ui_kit',
      forbiddenImportPatterns: _forbiddenImports,
      forbiddenPubspecEntries: _forbiddenPubspecDeps,
    );
    expect(violations, isEmpty, reason: violations.join('\n'));
  });
}
