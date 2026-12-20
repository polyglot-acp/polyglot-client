import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// ADR 0010 & ADR 0011 automated desktop-free boundary guardrails for
/// `packages/polyglot_core`.
///
/// Enforces:
/// 1. Zero Flutter SDK, UI widget, desktop plugin, FFI, SQLite, or desktop `app/`
///    imports anywhere inside `packages/polyglot_core/lib/`.
/// 2. `pubspec.yaml` remains pure-Dart with zero Flutter or desktop-plugin
///    dependencies.
/// 3. Every handwritten file in `lib/` stays within the ADR 0010 `1,500` LOC
///    ceiling.

const int _maxHandwrittenLines = 1500;

final List<RegExp> _forbiddenImportPatterns = <RegExp>[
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
  // Force FFI-free `package:acp/models.dart` rather than `acp.dart` or `src/*`.
  RegExp(r'^package:acp/(?!models\.dart$)'),
  RegExp(r'^dart:ffi$'),
  RegExp(r'^dart:ui$'),
  RegExp(r'process_runner\.dart$'),
  RegExp(r'desktop_window\.dart$'),
];

final RegExp _directiveBlockPattern = RegExp(
  r'''(?:^|\n)\s*(?:import|export|part(?!\s+of\b))\s+[^;]*;''',
  multiLine: true,
);

final RegExp _quotedUriPattern = RegExp(r'''['"]([^'"]+)['"]''');

/// Strips `//` line comments, nested `/* ... */` block comments, triple-quoted
/// strings, and `{ ... }` bodies while preserving top-level single/double-quoted
/// directive strings so string literals inside annotations or sample snippets
/// never cause false negatives or false positives.
String _extractDirectivePreamble(String source) {
  final cleaned = StringBuffer();
  var i = 0;
  final n = source.length;
  var braceDepth = 0;
  while (i < n) {
    final ch = source.codeUnitAt(i);
    // Line comment `// ...`
    if (ch == 0x2F /* / */ && i + 1 < n && source.codeUnitAt(i + 1) == 0x2F) {
      i += 2;
      while (i < n && source.codeUnitAt(i) != 0x0A /* \n */ ) {
        i++;
      }
      continue;
    }
    // Block comment `/* ... */` (Dart supports nesting)
    if (ch == 0x2F /* / */ && i + 1 < n && source.codeUnitAt(i + 1) == 0x2A) {
      var depth = 1;
      i += 2;
      while (i < n && depth > 0) {
        if (source.codeUnitAt(i) == 0x2F &&
            i + 1 < n &&
            source.codeUnitAt(i + 1) == 0x2A) {
          depth++;
          i += 2;
        } else if (source.codeUnitAt(i) == 0x2A &&
            i + 1 < n &&
            source.codeUnitAt(i + 1) == 0x2F) {
          depth--;
          i += 2;
        } else {
          if (source.codeUnitAt(i) == 0x0A) {
            cleaned.writeCharCode(0x0A);
          }
          i++;
        }
      }
      continue;
    }
    // String literal (single, double, raw, or triple-quoted).
    if (ch == 0x27 /* ' */ || ch == 0x22 /* " */ ) {
      final isTriple =
          i + 2 < n &&
          source.codeUnitAt(i + 1) == ch &&
          source.codeUnitAt(i + 2) == ch;
      final isRaw = i > 0 && source.codeUnitAt(i - 1) == 0x72 /* r */;
      if (isTriple) {
        i += 3;
        while (i < n) {
          if (!isRaw && source.codeUnitAt(i) == 0x5C && i + 1 < n) {
            i += 2;
            continue;
          }
          if (i + 2 < n &&
              source.codeUnitAt(i) == ch &&
              source.codeUnitAt(i + 1) == ch &&
              source.codeUnitAt(i + 2) == ch) {
            i += 3;
            break;
          }
          if (source.codeUnitAt(i) == 0x0A) {
            cleaned.writeCharCode(0x0A);
          }
          i++;
        }
        continue;
      }
      if (braceDepth == 0) {
        cleaned.writeCharCode(ch);
      }
      i += 1;
      while (i < n) {
        final cur = source.codeUnitAt(i);
        if (!isRaw && cur == 0x5C /* \ */ && i + 1 < n) {
          if (braceDepth == 0) {
            cleaned.write(source.substring(i, i + 2));
          }
          i += 2;
          continue;
        }
        if (cur == ch) {
          if (braceDepth == 0) {
            cleaned.writeCharCode(cur);
          }
          i++;
          break;
        }
        if (braceDepth == 0) {
          cleaned.writeCharCode(cur);
        }
        i++;
      }
      continue;
    }
    if (ch == 0x7B /* { */ ) {
      braceDepth++;
      i++;
      continue;
    }
    if (ch == 0x7D /* } */ ) {
      if (braceDepth > 0) braceDepth--;
      i++;
      continue;
    }
    if (braceDepth == 0) {
      cleaned.writeCharCode(ch);
    }
    i++;
  }
  return cleaned.toString();
}

List<String> _extractDirectiveUris(String source) {
  final cleaned = _extractDirectivePreamble(source);
  final uris = <String>[];
  for (final match in _directiveBlockPattern.allMatches(cleaned)) {
    final directive = match.group(0)!;
    for (final uriMatch in _quotedUriPattern.allMatches(directive)) {
      uris.add(uriMatch.group(1)!);
    }
  }
  return uris;
}

bool _isForbiddenImport(String uri) =>
    _forbiddenImportPatterns.any((pattern) => pattern.hasMatch(uri));

Directory _resolvePackageRoot() {
  final direct = Directory('lib');
  if (direct.existsSync() && File('pubspec.yaml').existsSync()) {
    return Directory.current.absolute;
  }
  final nested = Directory(p.join('packages', 'polyglot_core'));
  if (nested.existsSync()) {
    return nested.absolute;
  }
  throw StateError(
    'Unable to locate packages/polyglot_core from ${Directory.current.path}',
  );
}

void main() {
  final pkgRoot = _resolvePackageRoot();
  final libDir = Directory(p.join(pkgRoot.path, 'lib'));
  final dartFiles =
      libDir
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

  group('ADR 0011 desktop-free boundary guardrails', () {
    test('forbids Flutter, desktop plugins, FFI, and app/ imports in lib/', () {
      expect(dartFiles, isNotEmpty);
      final violations = <String>[];

      for (final file in dartFiles) {
        final rel = p.posix.joinAll(
          p.split(p.relative(file.path, from: libDir.path)),
        );
        for (final uri in _extractDirectiveUris(file.readAsStringSync())) {
          if (_isForbiddenImport(uri)) {
            violations.add('$rel -> $uri');
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'packages/polyglot_core must remain 100% pure-Dart & desktop-free:\n'
            '${violations.join('\n')}',
      );
    });

    test('pubspec.yaml declares zero Flutter or desktop-plugin dependencies', () {
      final pubspec = File(p.join(pkgRoot.path, 'pubspec.yaml')).readAsStringSync();
      for (final forbidden in const <String>[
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
      ]) {
        expect(
          pubspec.contains(forbidden),
          isFalse,
          reason: 'packages/polyglot_core/pubspec.yaml must not reference $forbidden',
        );
      }
    });

    test('enforces ADR 0010 1,500 LOC ceiling across lib/', () {
      final exceeded = <String>[];
      for (final file in dartFiles) {
        final rel = p.posix.joinAll(
          p.split(p.relative(file.path, from: libDir.path)),
        );
        final lines = file.readAsLinesSync().length;
        if (lines > _maxHandwrittenLines) {
          exceeded.add('$rel ($lines LOC > $_maxHandwrittenLines)');
        }
      }
      expect(exceeded, isEmpty);
    });

    test('directive parser handles strings in annotations, comments, multi-line, and conditional directives', () {
      const sample = '''
// import 'package:flutter/material.dart';
/* import 'dart:ffi'; */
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
        _extractDirectiveUris(sample),
        equals(<String>[
          'dart:ffi',
          'a.dart',
          'package:acp/src/acpd_ffi_bindings.dart',
          'part_file.dart',
        ]),
      );
      expect(_isForbiddenImport('package:acp/models.dart'), isFalse);
      expect(_isForbiddenImport('package:acp/acp.dart'), isTrue);
      expect(_isForbiddenImport('package:acp/src/acpd_ffi_bindings.dart'), isTrue);
      expect(_isForbiddenImport('package:ffi/ffi.dart'), isTrue);
      expect(_isForbiddenImport('dart:ui'), isTrue);
    });
  });
}
