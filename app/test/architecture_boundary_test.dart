import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// ADR 0003, ADR 0010, ADR 0015 & ADR 0016 automated architecture boundary guardrails.
///
/// Enforces:
/// 1. Strict downward-only layer imports (`infra` / `agents` -> `session` -> `services` -> `ui`).
/// 2. Zero Flutter widget/material/cupertino (`flutter/*`, `material_ui/*`, `cupertino_ui/*`) imports outside `ui/` (shrink-only legacy baseline).
/// 3. Zero direct `ui/` imports of `polyglot_db.dart` (`session/polyglot_db.dart`).
/// 4. ADR 0015 host memory governance (bounded static caches, Composition Root registry coverage, cold-read isolation).
/// 5. ADR 0016 `knowledge/` decoupling from `polyglot_db.dart`, `ui/`, and Flutter widget packages.
///
/// Structural decomposition health (acyclicity, anti-fake-split `part` checks,
/// and advisory fan-out/complexity signals) is enforced by org-wide
/// `polyglot_guard` (`polyglot-acp/.github` `reusable-guard.yml`) rather than
/// mechanical per-file line ceilings.
///
/// Legacy entries listed below are **shrink-only baselines**:
/// - Adding new violations fails CI immediately.
/// - Fixing an existing violation without deleting its baseline entry also fails CI,
///   ensuring baselines move strictly toward zero.

const Map<String, int> _layerRank = <String, int>{
  'infra': 1,
  'agents': 1,
  'session': 2,
  'services': 3,
  'ui': 4,
};

/// Legacy ADR 0003 upward layer imports (Phase 1 completed: 0).
const Set<String> _legacyUpwardImportBaseline = <String>{};

/// Legacy `ui/` direct imports of `polyglot_db.dart` (Phase 1 completed: 0).
const Set<String> _legacyUiDbImportBaseline = <String>{};

/// Legacy non-UI imports of Flutter widget packages (`material_ui`, `cupertino_ui`,
/// `flutter/material`, `flutter/widgets`, `flutter/cupertino`).
///
/// Shrink-only: decompose `CefTabHandle.buildWidget()` into a `ui/` adapter and remove
/// this entry to reach zero.
const Set<String> _legacyNonUiWidgetImportBaseline = <String>{
  'infra/cef_browser_engine.dart -> package:material_ui/material_ui.dart',
};

/// Shrink-only allowlist of static mutable Map/LinkedHashMap/Set fields in `app/lib/`
/// (`ADR 0015` unbounded cache gate).
///
/// Entries listed here are either bounded caches (enforcing explicit max size +
/// eviction) or immutable-after-init lookup tables. Adding any new unbounded
/// `static final Map`/`LinkedHashMap`/`Set` fails CI immediately.
const Set<String> _allowedStaticMutableCollections = <String>{
  'services/web_chip_live_service.dart:_originCssCache',
  'ui/design/shortcut_key_bridge.dart:_logicalToKeyId',
  'ui/design/shortcut_key_bridge.dart:_modifierOnlyKeys',
  'ui/design/website_favicon.dart:_cache',
  'ui/design/website_favicon.dart:_inFlight',
};

/// Shrink-only allowlist of files outside `session/` permitted to call
/// `.ensureEntriesLoaded(` (`ADR 0015` default-deny cold-read isolation gate).
///
/// Read-only inspection paths (Local API `readSession`/`readSessionDiffs`,
/// search, diagnostics) MUST read via SQLite without hydrating controller RAM.
/// Only explicit write-bridges or active-session UI actions remain listed here.
const Set<String> _allowedExternalEnsureEntriesLoadedFiles = <String>{
  'services/local_api_service.dart',
  'services/relay/relay_host_handler.dart',
  'ui/shell/quick_prompt_coordinator.dart',
  'ui/shell/shell_session_actions.dart',
};

final RegExp _hostMemoryParticipantClassPattern = RegExp(
  r'\bclass\s+([A-Za-z_][A-Za-z0-9_]*)\b[^{]*\bimplements\b[^{]*\bHostMemoryParticipant\b',
  multiLine: true,
);

final RegExp _staticMutableCollectionPattern = RegExp(
  r'\bstatic\s+final\s+(?:'
  r'(?:LinkedHashMap|HashMap|Map|LinkedHashSet|HashSet|Set)\s*<[^;]*?>\s+([A-Za-z_][A-Za-z0-9_]*)\s*='
  r'|([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?:<[^;]*?>\s*\{|(?:LinkedHashMap|HashMap|Map|LinkedHashSet|HashSet|Set)\b)'
  r')',
  multiLine: true,
);

/// Strips line comments (`//`), nested block comments (`/* ... */`), and string
/// literals from Dart source so static regex checks never match comments or
/// embedded code samples.
String _stripCommentsAndStrings(String source) {
  final out = StringBuffer();
  var i = 0;
  final n = source.length;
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
          if (source.codeUnitAt(i) == 0x0A) out.writeCharCode(0x0A);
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
      i += isTriple ? 3 : 1;
      out.writeCharCode(0x20);
      while (i < n) {
        final cur = source.codeUnitAt(i);
        if (!isRaw && cur == 0x5C && i + 1 < n) {
          i += 2;
          continue;
        }
        if (isTriple) {
          if (i + 2 < n &&
              cur == ch &&
              source.codeUnitAt(i + 1) == ch &&
              source.codeUnitAt(i + 2) == ch) {
            i += 3;
            break;
          }
          if (cur == 0x0A) out.writeCharCode(0x0A);
          i++;
        } else {
          if (cur == ch) {
            i++;
            break;
          }
          i++;
        }
      }
      continue;
    }
    out.writeCharCode(ch);
    i++;
  }
  return out.toString();
}

final RegExp _directiveBlockPattern = RegExp(
  r'''(?:^|\n)\s*(?:import|export|part(?!\s+of\b))\s+[^;]*;''',
  multiLine: true,
);

final RegExp _quotedUriPattern = RegExp(r'''['"]([^'"]+)['"]''');

final RegExp _forbiddenWidgetPackagePattern = RegExp(
  r'''^package:(?:flutter/(?:material|widgets|cupertino)\.dart|material_ui/.*|cupertino_ui/.*|polyglot_ui_kit/.*)$''',
);

/// Strips `//` line comments, nested `/* ... */` block comments, and the body
/// after the file's top-level directive section (first non-directive top-level
/// declaration or `{`) so string literals inside code never produce false matches.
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
    // String literal (preserve quotes only at braceDepth == 0 so URIs remain intact;
    // inside declarations/bodies we have already stopped at `{`).
    if (ch == 0x27 /* ' */ || ch == 0x22 /* " */ ) {
      final isTriple =
          i + 2 < n &&
          source.codeUnitAt(i + 1) == ch &&
          source.codeUnitAt(i + 2) == ch;
      final isRaw = i > 0 && source.codeUnitAt(i - 1) == 0x72 /* r */;
      final delimLen = isTriple ? 3 : 1;
      // Triple-quoted strings never appear in Dart import/export/part URIs;
      // blank their content so embedded sample Dart code is ignored.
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
        cleaned.write(source.substring(i, i + delimLen));
      }
      i += delimLen;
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

/// Extracts all URIs from top-level `import`, `export`, and `part` directives,
/// including multi-line directives and conditional `if (...) 'uri'` branches.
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

Directory _resolveLibDir() {
  final direct = Directory('lib');
  if (direct.existsSync()) {
    return direct.absolute;
  }
  final nested = Directory(p.join('app', 'lib'));
  if (nested.existsSync()) {
    return nested.absolute;
  }
  throw StateError(
    'Unable to locate app/lib directory from ${Directory.current.path}',
  );
}

List<File> _collectHandwrittenDartFiles(Directory libDir) {
  final files = <File>[];
  for (final entity in libDir.listSync(recursive: true, followLinks: false)) {
    if (entity is! File || !entity.path.endsWith('.dart')) {
      continue;
    }
    final relPosix = _toRelativePosix(libDir, entity.path);
    if (relPosix.startsWith('l10n/generated/')) {
      continue;
    }
    files.add(entity);
  }
  files.sort((a, b) => a.path.compareTo(b.path));
  return files;
}

String _toRelativePosix(Directory libDir, String filePath) {
  final relative = p.relative(filePath, from: libDir.path);
  return p.posix.joinAll(p.split(relative));
}

String? _resolveInternalTargetPosix({
  required Directory libDir,
  required File sourceFile,
  required String uri,
}) {
  if (uri.startsWith('dart:')) {
    return null;
  }
  if (uri.startsWith('package:polyglot/')) {
    final normalized = p.posix.normalize(
      uri.substring('package:polyglot/'.length),
    );
    if (normalized.startsWith('../') || normalized == '..') {
      return null;
    }
    return normalized;
  }
  if (uri.startsWith('package:')) {
    return null;
  }
  final resolved = p.normalize(p.join(sourceFile.parent.path, uri));
  if (!p.isWithin(libDir.path, resolved)) {
    return null;
  }
  return _toRelativePosix(libDir, resolved);
}

void main() {
  final libDir = _resolveLibDir();
  final sourceFiles = _collectHandwrittenDartFiles(libDir);

  group('ADR 0003 & ADR 0010 architecture boundaries', () {
    test('enforces downward-only layer imports with shrink-only baseline', () {
      final observedUpward = <String>{};

      for (final file in sourceFiles) {
        final srcRel = _toRelativePosix(libDir, file.path);
        final srcLayer = srcRel.split('/').first;
        final srcRank = _layerRank[srcLayer];
        if (srcRank == null) {
          continue;
        }

        for (final uri in _extractDirectiveUris(file.readAsStringSync())) {
          final targetRel = _resolveInternalTargetPosix(
            libDir: libDir,
            sourceFile: file,
            uri: uri,
          );
          if (targetRel == null) {
            continue;
          }
          final targetLayer = targetRel.split('/').first;
          final targetRank = _layerRank[targetLayer];
          if (targetRank != null && targetRank > srcRank) {
            observedUpward.add('$srcRel -> $targetRel');
          }
        }
      }

      final newViolations =
          observedUpward.difference(_legacyUpwardImportBaseline).toList()
            ..sort();
      final staleBaseline =
          _legacyUpwardImportBaseline.difference(observedUpward).toList()
            ..sort();

      expect(
        newViolations,
        isEmpty,
        reason:
            'New upward layer imports violate ADR 0003 (infra/agents -> session -> services -> ui):\n'
            '${newViolations.join('\n')}',
      );
      expect(
        staleBaseline,
        isEmpty,
        reason:
            'Resolved upward imports must be removed from _legacyUpwardImportBaseline:\n'
            '${staleBaseline.join('\n')}',
      );
    });

    test('forbids Flutter widget/material/cupertino imports outside ui/ (shrink-only baseline)', () {
      final observedViolations = <String>{};

      for (final file in sourceFiles) {
        final srcRel = _toRelativePosix(libDir, file.path);
        final srcLayer = srcRel.split('/').first;
        if (srcLayer == 'ui' || !_layerRank.containsKey(srcLayer)) {
          continue;
        }

        for (final uri in _extractDirectiveUris(file.readAsStringSync())) {
          if (_forbiddenWidgetPackagePattern.hasMatch(uri)) {
            observedViolations.add('$srcRel -> $uri');
          }
        }
      }

      final newViolations =
          observedViolations
              .difference(_legacyNonUiWidgetImportBaseline)
              .toList()
            ..sort();
      final staleBaseline =
          _legacyNonUiWidgetImportBaseline
              .difference(observedViolations)
              .toList()
            ..sort();

      expect(
        newViolations,
        isEmpty,
        reason:
            'Non-UI layers must remain headless and must not import Flutter widget libraries:\n'
            '${newViolations.join('\n')}',
      );
      expect(
        staleBaseline,
        isEmpty,
        reason:
            'Resolved non-UI widget imports must be removed from _legacyNonUiWidgetImportBaseline:\n'
            '${staleBaseline.join('\n')}',
      );
    });

    test('forbids direct ui/ imports of polyglot_db.dart', () {
      final observedUiDb = <String>{};

      for (final file in sourceFiles) {
        final srcRel = _toRelativePosix(libDir, file.path);
        if (!srcRel.startsWith('ui/')) {
          continue;
        }

        for (final uri in _extractDirectiveUris(file.readAsStringSync())) {
          final targetRel = _resolveInternalTargetPosix(
            libDir: libDir,
            sourceFile: file,
            uri: uri,
          );
          if (targetRel != null &&
              p.posix.basename(targetRel) == 'polyglot_db.dart') {
            observedUiDb.add(srcRel);
          }
        }
      }

      final newViolations =
          observedUiDb.difference(_legacyUiDbImportBaseline).toList()..sort();
      final staleBaseline =
          _legacyUiDbImportBaseline.difference(observedUiDb).toList()..sort();

      expect(
        newViolations,
        isEmpty,
        reason:
            'UI files must not import polyglot_db.dart directly (route via session/ or services/):\n'
            '${newViolations.join('\n')}',
      );
      expect(
        staleBaseline,
        isEmpty,
        reason:
            'Resolved UI -> DB imports must be removed from _legacyUiDbImportBaseline:\n'
            '${staleBaseline.join('\n')}',
      );
    });

    test('ADR 0015: zero new unbounded static mutable Map/Set caches in app/lib/', () {
      final observed = <String>{};
      for (final file in sourceFiles) {
        final rel = _toRelativePosix(libDir, file.path);
        final source = _stripCommentsAndStrings(file.readAsStringSync());
        for (final match in _staticMutableCollectionPattern.allMatches(source)) {
          final fieldName = match.group(1) ?? match.group(2);
          if (fieldName != null) {
            observed.add('$rel:$fieldName');
          }
        }
      }

      final disallowed =
          observed.difference(_allowedStaticMutableCollections).toList()
            ..sort();
      final staleAllowlist =
          _allowedStaticMutableCollections.difference(observed).toList()
            ..sort();

      expect(
        disallowed,
        isEmpty,
        reason:
            'ADR 0015 forbids new unbounded static final Map/LinkedHashMap/Set fields in app/lib/. '
            'Use a bounded LruCache or explicitly bounded collection and register if justified:\n'
            '${disallowed.join('\n')}',
      );
      expect(
        staleAllowlist,
        isEmpty,
        reason:
            'Removed static mutable collections must be deleted from _allowedStaticMutableCollections:\n'
            '${staleAllowlist.join('\n')}',
      );
    });

    test(
      'ADR 0015: every HostMemoryParticipant held in Composition Root (app.dart) is registered in HostMemoryRegistry',
      () {
        final participantClasses = <String>{};
        for (final file in sourceFiles) {
          final stripped = _stripCommentsAndStrings(file.readAsStringSync());
          for (final match in _hostMemoryParticipantClassPattern.allMatches(
            stripped,
          )) {
            final className = match.group(1);
            if (className != null) {
              participantClasses.add(className);
            }
          }
        }

        // Sanity check so regex regressions cannot silently pass with 0 classes.
        expect(
          participantClasses,
          containsAll(<String>[
            'LogBuffer',
            'SessionManager',
            'AcpdEngineBridge',
            'HubRelayService',
            'BuiltInBrowserService',
            'WebChipLiveService',
          ]),
        );

        final appFile = File(p.join(libDir.path, 'app.dart'));
        expect(appFile.existsSync(), isTrue);
        final appSource = _stripCommentsAndStrings(appFile.readAsStringSync());

        expect(
          appSource.contains('HostMemoryRegistry()'),
          isTrue,
          reason:
              'Composition Root (app.dart) must instantiate HostMemoryRegistry.',
        );
        expect(
          appSource.contains('memoryRegistry:'),
          isTrue,
          reason:
              'Composition Root (app.dart) must pass memoryRegistry to PolyglotLocalApiService.',
        );

        final fieldPattern = RegExp(
          r'\b(?:late\s+)?final\s+([A-Za-z_][A-Za-z0-9_]*)\??\s+(_[A-Za-z0-9_]+)\s*;',
        );
        final missingRegistrations = <String>[];
        final discoveredAppParticipants = <String>[];
        for (final match in fieldPattern.allMatches(appSource)) {
          final typeName = match.group(1)!;
          final fieldName = match.group(2)!;
          if (!participantClasses.contains(typeName)) continue;
          discoveredAppParticipants.add('$typeName ($fieldName)');
          final regCall = RegExp(r'\bregister\(\s*' + RegExp.escape(fieldName) + r'\s*\)');
          if (!regCall.hasMatch(appSource)) {
            missingRegistrations.add('$typeName $fieldName');
          }
        }

        expect(
          discoveredAppParticipants.length,
          greaterThanOrEqualTo(6),
          reason:
              'Expected >= 6 HostMemoryParticipant fields in app.dart; found $discoveredAppParticipants',
        );
        expect(
          missingRegistrations,
          isEmpty,
          reason:
              'Every HostMemoryParticipant held in app.dart must be registered in _hostMemoryRegistry:\n'
              '${missingRegistrations.join('\n')}',
        );
      },
    );

    test(
      'ADR 0015: zero new external .ensureEntriesLoaded() cold-read bypasses outside session/',
      () {
        final callPattern = RegExp(r'\.ensureEntriesLoaded\s*\(');
        final observed = <String>{};
        for (final file in sourceFiles) {
          final rel = _toRelativePosix(libDir, file.path);
          if (rel.startsWith('session/')) continue;
          final stripped = _stripCommentsAndStrings(file.readAsStringSync());
          if (callPattern.hasMatch(stripped)) {
            observed.add(rel);
          }
        }

        final disallowed =
            observed
                .difference(_allowedExternalEnsureEntriesLoadedFiles)
                .toList()
              ..sort();
        final stale =
            _allowedExternalEnsureEntriesLoadedFiles
                .difference(observed)
                .toList()
              ..sort();

        expect(
          disallowed,
          isEmpty,
          reason:
              'ADR 0015 forbids new external .ensureEntriesLoaded() calls outside session/ '
              '(read-only inspection must use SQLite directly without hydrating controller RAM):\n'
              '${disallowed.join('\n')}',
        );
        expect(
          stale,
          isEmpty,
          reason:
              'Removed external .ensureEntriesLoaded() files must be deleted from '
              '_allowedExternalEnsureEntriesLoadedFiles:\n'
              '${stale.join('\n')}',
        );
      },
    );
    test('directive parser catches multi-line, conditional, part, and normalized package URIs', () {
      const sample = '''
// import '../services/commented_out.dart';
/* import '../services/block_commented.dart'; */
import
  '../services/multiline.dart';
export 'a.dart'
    if (dart.library.io) '../services/conditional.dart';
part '../services/part_file.dart';
part of '../services/ignored_part_of.dart';

const String fake = """
import '../services/fake_inside_string.dart';
""";
''';
      expect(
        _extractDirectiveUris(sample),
        equals(<String>[
          '../services/multiline.dart',
          'a.dart',
          '../services/conditional.dart',
          '../services/part_file.dart',
        ]),
      );
      expect(
        _resolveInternalTargetPosix(
          libDir: libDir,
          sourceFile: File(p.join(libDir.path, 'infra', 'sample.dart')),
          uri: 'package:polyglot/infra/../services/app_settings.dart',
        ),
        equals('services/app_settings.dart'),
      );
      expect(
        _forbiddenWidgetPackagePattern.hasMatch(
          'package:material_ui/material_ui.dart',
        ),
        isTrue,
      );
      expect(
        _forbiddenWidgetPackagePattern.hasMatch(
          'package:cupertino_ui/cupertino_ui.dart',
        ),
        isTrue,
      );
      expect(
        _forbiddenWidgetPackagePattern.hasMatch(
          'package:polyglot_ui_kit/polyglot_ui_kit.dart',
        ),
        isTrue,
      );
    });

    test(
      'ADR 0016: knowledge/ remains decoupled from polyglot_db.dart, ui/, and Flutter widget packages',
      () {
        final violations = <String>[];
        for (final file in sourceFiles) {
          final srcRel = _toRelativePosix(libDir, file.path);
          if (!srcRel.startsWith('knowledge/')) continue;
          for (final uri in _extractDirectiveUris(file.readAsStringSync())) {
            if (_forbiddenWidgetPackagePattern.hasMatch(uri)) {
              violations.add('$srcRel -> $uri (forbidden widget package)');
              continue;
            }
            final targetRel = _resolveInternalTargetPosix(
              libDir: libDir,
              sourceFile: file,
              uri: uri,
            );
            if (targetRel == null) continue;
            if (targetRel.startsWith('ui/')) {
              violations.add('$srcRel -> $targetRel (forbidden ui/ import)');
            }
            if (p.posix.basename(targetRel) == 'polyglot_db.dart') {
              violations.add(
                '$srcRel -> $targetRel (forbidden polyglot_db.dart coupling)',
              );
            }
          }
        }
        expect(
          violations,
          isEmpty,
          reason:
              'ADR 0016 requires app/lib/knowledge/ to stay decoupled from polyglot_db.dart, ui/, and Flutter widget libraries:\n'
              '${violations.join('\n')}',
        );
      },
    );
  });
}
