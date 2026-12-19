import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// ADR 0003 & ADR 0010 automated architecture boundary guardrails.
///
/// Enforces:
/// 1. Strict downward-only layer imports (`infra` / `agents` -> `session` -> `services` -> `ui`).
/// 2. Zero Flutter widget/material/cupertino imports outside `ui/`.
/// 3. Zero direct `ui/` imports of `infra/polyglot_db.dart`.
/// 4. Shrink-only monolith file-size ratchet (`< 1,500` LOC for all non-baseline files).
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

const int _defaultMaxHandwrittenLines = 1500;

/// Shrink-only baseline of legacy ADR 0003 upward layer imports (Phase 1 target: 0).
const Set<String> _legacyUpwardImportBaseline = <String>{
  'agents/agent_adapter.dart -> services/acpd_engine_bridge.dart',
  'agents/agent_detector.dart -> services/acpd_ffi_service.dart',
  'agents/agent_registry.dart -> services/acpd_engine_bridge.dart',
  'agents/agent_registry.dart -> services/app_settings.dart',
  'infra/desktop_window.dart -> services/app_settings.dart',
  'infra/diagnostics_bundle.dart -> session/transcript_models.dart',
  'infra/polyglot_db.dart -> session/agent_state_event.dart',
  'infra/polyglot_db.dart -> session/transcript_models.dart',
  'session/session_controller.dart -> services/acpd_engine_bridge.dart',
  'session/session_controller.dart -> services/shell_assistant_service.dart',
  'session/session_controller.dart -> services/skills_registry.dart',
  'session/slash_command_catalog.dart -> services/skills_registry.dart',
};

/// Shrink-only baseline of legacy `ui/` direct imports of `infra/polyglot_db.dart` (Phase 1 target: 0).
const Set<String> _legacyUiDbImportBaseline = <String>{
  'ui/features/palette/command_palette.dart',
  'ui/features/settings/settings_dialog.dart',
  'ui/features/transcript/transcript_search_bar.dart',
  'ui/shell/app_shell.dart',
  'ui/shell/sidebar_panel.dart',
};

/// Shrink-only line ceilings for legacy files that already exceeded 1,500 LOC when ADR 0010 landed.
///
/// Each ceiling includes a small bugfix grace margin above the initial baseline; when a file
/// is decomposed below 1,500 LOC, remove it from this map.
const Map<String, int> _legacyMonolithLineCeilings = <String, int>{
  'agents/agent_adapter.dart': 1850,
  'infra/computer_use_engine.dart': 2350,
  'infra/hub_protocol.dart': 1800,
  'infra/managed_cdp_browser.dart': 2300,
  'infra/polyglot_db.dart': 2450,
  'infra/polyglot_local_api_server.dart': 2450,
  'services/app_settings.dart': 3150,
  'services/built_in_browser_service.dart': 2150,
  'services/computer_use_service.dart': 1950,
  'services/hub_relay_service.dart': 2750,
  'services/local_api_service.dart': 1900,
  'services/relay/relay_host_handler.dart': 1950,
  'services/shell_assistant_service.dart': 2000,
  'services/web_chip_actions.dart': 1700,
  'services/web_chip_yaml_plugin.dart': 3500,
  'session/hub_session_mapper.dart': 2100,
  'session/session_controller.dart': 5600,
  'session/transcript_models.dart': 3200,
  'ui/design/astrodynamics_plate.dart': 1800,
  'ui/design/atmosphere_backdrop.dart': 3400,
  'ui/design/web_chip_presets.dart': 2900,
  'ui/design/web_chip_site_theme.dart': 2750,
  'ui/features/browser/docked_browser_tab.dart': 2150,
  'ui/features/composer/composer_bar.dart': 6650,
  'ui/features/composer/composer_focus_dialog.dart': 1800,
  'ui/features/composer/composer_overlays.dart': 2550,
  'ui/features/graph/turn_graph_tab.dart': 3550,
  'ui/features/preview/plugins/code_diff_preview_plugin.dart': 1600,
  'ui/features/quick_prompt/quick_prompt_panel_app.dart': 1700,
  'ui/features/review/diff_view.dart': 2000,
  'ui/features/review/review_tab.dart': 1800,
  'ui/features/settings/computer_use_settings_tab.dart': 1850,
  'ui/features/settings/settings_dialog.dart': 3250,
  'ui/features/settings/web_chips_settings_tab.dart': 2400,
  'ui/features/transcript/anchor_side_branches_strip.dart': 1600,
  'ui/features/transcript/markdown_view.dart': 2550,
  'ui/features/transcript/tool_call_row.dart': 2150,
  'ui/features/transcript/transcript_view.dart': 5200,
  'ui/features/transcript/web_chip_interactive_card.dart': 1900,
  'ui/features/usage/usage_widgets.dart': 1600,
  'ui/shell/app_shell.dart': 4350,
  'ui/shell/sidebar_panel.dart': 3200,
};

final RegExp _directivePattern = RegExp(
  r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''',
);

final RegExp _forbiddenWidgetPackagePattern = RegExp(
  r'''^package:flutter/(material|widgets|cupertino)\.dart$''',
);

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
    return uri.substring('package:polyglot/'.length);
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

        for (final line in file.readAsLinesSync()) {
          final match = _directivePattern.firstMatch(line);
          if (match == null) {
            continue;
          }
          final targetRel = _resolveInternalTargetPosix(
            libDir: libDir,
            sourceFile: file,
            uri: match.group(1)!,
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

    test('forbids Flutter widget/material/cupertino imports outside ui/', () {
      final violations = <String>[];

      for (final file in sourceFiles) {
        final srcRel = _toRelativePosix(libDir, file.path);
        final srcLayer = srcRel.split('/').first;
        if (srcLayer == 'ui' || !_layerRank.containsKey(srcLayer)) {
          continue;
        }

        final lines = file.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final match = _directivePattern.firstMatch(lines[i]);
          if (match == null) {
            continue;
          }
          final uri = match.group(1)!;
          if (_forbiddenWidgetPackagePattern.hasMatch(uri)) {
            violations.add('$srcRel:${i + 1} -> $uri');
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Non-UI layers must remain headless and must not import Flutter widget libraries:\n'
            '${violations.join('\n')}',
      );
    });

    test('forbids direct ui/ imports of infra/polyglot_db.dart (shrink-only)', () {
      final observedUiDb = <String>{};

      for (final file in sourceFiles) {
        final srcRel = _toRelativePosix(libDir, file.path);
        if (!srcRel.startsWith('ui/')) {
          continue;
        }

        for (final line in file.readAsLinesSync()) {
          final match = _directivePattern.firstMatch(line);
          if (match == null) {
            continue;
          }
          final targetRel = _resolveInternalTargetPosix(
            libDir: libDir,
            sourceFile: file,
            uri: match.group(1)!,
          );
          if (targetRel == 'infra/polyglot_db.dart' ||
              targetRel == 'infra/storage/polyglot_db.dart') {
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

    test('enforces shrink-only file-size ratchet for handwritten Dart files', () {
      final exceeded = <String>[];
      final staleBaseline = <String>[];
      final observedFiles = <String, int>{};

      for (final file in sourceFiles) {
        final rel = _toRelativePosix(libDir, file.path);
        final lineCount = file.readAsLinesSync().length;
        observedFiles[rel] = lineCount;

        final ceiling =
            _legacyMonolithLineCeilings[rel] ?? _defaultMaxHandwrittenLines;
        if (lineCount > ceiling) {
          exceeded.add('$rel ($lineCount LOC > ceiling $ceiling)');
        }
      }

      for (final entry in _legacyMonolithLineCeilings.entries) {
        final actual = observedFiles[entry.key];
        if (actual == null || actual < _defaultMaxHandwrittenLines) {
          staleBaseline.add(
            '${entry.key} (actual: ${actual ?? 'removed'}, ceiling: ${entry.value})',
          );
        }
      }

      expect(
        exceeded,
        isEmpty,
        reason:
            'Files exceeded the ADR 0010 LOC ceiling; decompose instead of expanding monoliths:\n'
            '${exceeded.join('\n')}',
      );
      expect(
        staleBaseline,
        isEmpty,
        reason:
            'Decomposed or removed monoliths must be deleted from _legacyMonolithLineCeilings:\n'
            '${staleBaseline.join('\n')}',
      );
    });
  });
}
