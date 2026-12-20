import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Automated boundary guardrails for `packages/polyglot_ui_kit` per ADR 0010
/// and ADR 0011.
///
/// Guarantees that `polyglot_ui_kit` stays 100% free of desktop-only native
/// plugins, FFI bindings, and desktop `app/` coupling so Android/mobile clients
/// can depend on it cleanly without pulling in desktop binaries.
const int _maxLinesPerFile = 1500;

final List<RegExp> _forbiddenImportPatterns = <RegExp>[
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
    if (ch == 0x2F && i + 1 < n && source.codeUnitAt(i + 1) == 0x2F) {
      i += 2;
      while (i < n && source.codeUnitAt(i) != 0x0A) {
        i++;
      }
      continue;
    }
    if (ch == 0x2F && i + 1 < n && source.codeUnitAt(i + 1) == 0x2A) {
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
    if (ch == 0x27 || ch == 0x22) {
      final isTriple =
          i + 2 < n &&
          source.codeUnitAt(i + 1) == ch &&
          source.codeUnitAt(i + 2) == ch;
      final isRaw = i > 0 && source.codeUnitAt(i - 1) == 0x72;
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
        if (!isRaw && cur == 0x5C && i + 1 < n) {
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
    if (ch == 0x7B) {
      braceDepth++;
      i++;
      continue;
    }
    if (ch == 0x7D) {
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

Directory _packageRoot() {
  final cwd = Directory.current;
  if (File('${cwd.path}/pubspec.yaml').existsSync() &&
      Directory('${cwd.path}/lib').existsSync()) {
    return cwd;
  }
  final candidate = Directory('${cwd.path}/packages/polyglot_ui_kit');
  if (candidate.existsSync()) return candidate;
  throw StateError(
    'Could not locate packages/polyglot_ui_kit from ${cwd.path}',
  );
}

void main() {
  final root = _packageRoot();
  final libDir = Directory('${root.path}/lib');

  List<File> dartFilesUnder(Directory dir) {
    final files =
        dir
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  String relPath(File file) {
    final normalizedRoot = root.path.replaceAll('\\', '/');
    final normalizedFile = file.path.replaceAll('\\', '/');
    return normalizedFile.startsWith('$normalizedRoot/')
        ? normalizedFile.substring(normalizedRoot.length + 1)
        : normalizedFile;
  }

  group('polyglot_ui_kit desktop-free & FFI-free boundary guardrails', () {
    test('zero forbidden desktop-plugin, FFI, or app imports in lib/', () {
      final violations = <String>[];
      for (final file in dartFilesUnder(libDir)) {
        final content = file.readAsStringSync();
        for (final uri in _extractDirectiveUris(content)) {
          for (final forbidden in _forbiddenImportPatterns) {
            if (forbidden.hasMatch(uri)) {
              violations.add('${relPath(file)} imports forbidden "$uri"');
            }
          }
        }
      }
      expect(
        violations,
        isEmpty,
        reason:
            'packages/polyglot_ui_kit must remain free of desktop plugins, '
            'dart:ffi, and app/ imports.\nViolations:\n${violations.join('\n')}',
      );
    });

    test('pubspec.yaml declares zero desktop-only plugins or FFI packages', () {
      final pubspec = File('${root.path}/pubspec.yaml').readAsStringSync();
      const forbiddenDeps = <String>[
        'window_manager',
        'nativeapi',
        'desktop_webview_window',
        'webview_cef',
        'file_selector',
        'sqlite3',
        'ffi:',
        'polyglot:',
      ];
      final violations = <String>[];
      for (final dep in forbiddenDeps) {
        if (RegExp('^\\s*$dep', multiLine: true).hasMatch(pubspec)) {
          violations.add('pubspec.yaml references forbidden dependency "$dep"');
        }
      }
      expect(violations, isEmpty, reason: violations.join('\n'));
    });

    test('every Dart file in lib/ stays within <= $_maxLinesPerFile LOC', () {
      final violations = <String>[];
      for (final file in dartFilesUnder(libDir)) {
        final lines = file.readAsLinesSync().length;
        if (lines > _maxLinesPerFile) {
          violations.add(
            '${relPath(file)}: $lines lines (ceiling $_maxLinesPerFile)',
          );
        }
      }
      expect(violations, isEmpty, reason: violations.join('\n'));
    });

    test('directive parser enforces real imports and ignores string literals', () {
      const sample = '''
/* nested /* comment import 'dart:ffi'; */ */
@Deprecated("import 'package:webview_cef/webview_cef.dart';")
import
  'package:acp/models.dart';
import 'package:acp/acp.dart';
export 'package:window_manager/window_manager.dart';
part 'src/sample.dart';
part of 'other.dart';
const snippet = """
import 'package:nativeapi/nativeapi.dart';
""";
void fn() {
  final s = "import 'package:polyglot/app.dart';";
  print(s);
}
''';
      final uris = _extractDirectiveUris(sample);
      expect(uris, <String>[
        'package:acp/models.dart',
        'package:acp/acp.dart',
        'package:window_manager/window_manager.dart',
        'src/sample.dart',
      ]);
      expect(
        _forbiddenImportPatterns.any((r) => r.hasMatch('package:acp/models.dart')),
        isFalse,
      );
      expect(
        _forbiddenImportPatterns.any((r) => r.hasMatch('package:acp/acp.dart')),
        isTrue,
      );
      expect(
        _forbiddenImportPatterns.any(
          (r) => r.hasMatch('package:window_manager/window_manager.dart'),
        ),
        isTrue,
      );
      expect(
        _forbiddenImportPatterns.any((r) => r.hasMatch('dart:ffi')),
        isTrue,
      );
    });
  });
}
