import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:yaml/yaml.dart';

const String _uiModelBarrel = 'lib/models.dart';

void main() {
  final repoRoot = Directory.current;
  final violations = <String>[];

  final uiCount = _checkPackage(
    pkgDir: Directory(
      '${repoRoot.path}${Platform.pathSeparator}packages${Platform.pathSeparator}yingzao_ui',
    ),
    label: 'packages/yingzao_ui',
    isSharedUi: true,
    violations: violations,
  );

  final appCount = _checkPackage(
    pkgDir: Directory('${repoRoot.path}${Platform.pathSeparator}app'),
    label: 'app',
    isSharedUi: false,
    violations: violations,
  );

  if (violations.isNotEmpty) {
    stderr.writeln(
      'Yingzao Desktop architecture gate FAILED (${violations.length} violation(s)):',
    );
    for (final v in violations) {
      stderr.writeln('  - $v');
    }
    exitCode = 1;
    return;
  }

  stdout.writeln(
    'Yingzao Desktop architecture gate PASSED '
    '(packages/yingzao_ui: $uiCount file(s), app: $appCount file(s), '
    'DAG acyclic, static dependency boundaries intact).',
  );
}

int _checkPackage({
  required Directory pkgDir,
  required String label,
  required bool isSharedUi,
  required List<String> violations,
}) {
  final libDir = Directory('${pkgDir.path}${Platform.pathSeparator}lib');
  if (!libDir.existsSync()) {
    violations.add('$label: lib/ directory not found.');
    return 0;
  }

  final pkgName = _checkPubspecAndGetName(
    pkgDir: pkgDir,
    label: label,
    isSharedUi: isSharedUi,
    violations: violations,
  );
  if (pkgName == null) return 0;

  final barrelPath = 'lib/$pkgName.dart';
  final dartFiles =
      libDir
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

  final existingRelPaths = <String>{};
  final filesByRelPath = <String, File>{};
  for (final file in dartFiles) {
    final rel = _toRelPosixPath(pkgDir.path, file.path);
    existingRelPaths.add(rel);
    filesByRelPath[rel] = file;
  }

  final graph = <String, List<String>>{};

  for (final rel in filesByRelPath.keys) {
    final layer = isSharedUi
        ? _classifyUiLayer(rel, barrelPath)
        : _classifyAppLayer(rel);
    if (layer == null) {
      final allowed = isSharedUi
          ? '$barrelPath, $_uiModelBarrel, lib/src/{model,widgets}/'
          : 'lib/main.dart, lib/src/{shell,pages}/';
      violations.add(
        '$label/$rel: file is outside declared layer directories (allowed: $allowed).',
      );
      continue;
    }

    final file = filesByRelPath[rel]!;
    final parsed = parseString(
      content: file.readAsStringSync(),
      path: file.path,
      throwIfDiagnostics: false,
    );
    if (parsed.errors.isNotEmpty) {
      for (final err in parsed.errors) {
        violations.add(
          '$label/$rel: syntax error prevents arch check: ${err.message}',
        );
      }
      continue;
    }

    final isBarrel = layer == 'barrel' || layer == 'model_barrel';
    if (isBarrel && parsed.unit.declarations.isNotEmpty) {
      violations.add(
        '$label/$rel: public barrel must contain only `library;` and `export` '
        'directives, zero top-level declarations.',
      );
    }

    final edges = <String>[];
    for (final directive in parsed.unit.directives) {
      if (directive is PartDirective || directive is PartOfDirective) {
        violations.add(
          '$label/$rel: handwritten `part`/`part of` is forbidden under lib/ '
          '(Dart library privacy must stay enforced per file).',
        );
        continue;
      }

      if (directive is! NamespaceDirective) continue;

      final isExport = directive is ExportDirective;
      if (isBarrel && !isExport) {
        violations.add(
          '$label/$rel: public barrel must contain only `export` directives.',
        );
      }

      final uris = <String?>[
        directive.uri.stringValue,
        for (final cfg in directive.configurations) cfg.uri.stringValue,
      ];

      for (final rawUri in uris) {
        if (rawUri == null || rawUri.isEmpty) {
          violations.add('$label/$rel: unresolvable directive URI.');
          continue;
        }
        _checkDirectiveUri(
          label: label,
          isSharedUi: isSharedUi,
          sourceRel: rel,
          sourceLayer: layer,
          isExport: isExport,
          rawUri: rawUri,
          pkgName: pkgName,
          barrelPath: barrelPath,
          existingRelPaths: existingRelPaths,
          edges: edges,
          violations: violations,
        );
      }
    }

    graph[rel] = edges;
  }

  _checkCycles(label, graph, violations);
  return filesByRelPath.length;
}

String? _checkPubspecAndGetName({
  required Directory pkgDir,
  required String label,
  required bool isSharedUi,
  required List<String> violations,
}) {
  final pubspecFile = File('${pkgDir.path}${Platform.pathSeparator}pubspec.yaml');
  if (!pubspecFile.existsSync()) {
    violations.add('$label/pubspec.yaml not found.');
    return null;
  }

  final dynamic doc;
  try {
    doc = loadYaml(pubspecFile.readAsStringSync());
  } catch (e) {
    violations.add('$label/pubspec.yaml failed YAML parsing: $e');
    return null;
  }
  if (doc is! YamlMap) {
    violations.add('$label/pubspec.yaml root must be a YAML mapping.');
    return null;
  }

  final rawName = doc['name'];
  if (rawName is! String || rawName.trim().isEmpty) {
    violations.add('$label/pubspec.yaml is missing a valid string `name`.');
    return null;
  }

  const depSections = [
    'dependencies',
    'dev_dependencies',
    'dependency_overrides',
  ];
  for (final section in depSections) {
    final map = doc[section];
    if (map is! YamlMap) continue;
    for (final entry in map.entries) {
      final dep = entry.key.toString();
      final val = entry.value;
      if (isSharedUi) {
        // Shared UI carries a closed dependency budget: zero path/git repo deps
        // and only approved SDK/UI packages without an independent arch-gate PR.
        if (val is YamlMap && (val.containsKey('path') || val.containsKey('git'))) {
          violations.add(
            '$label/pubspec.yaml ($section.$dep): path/git dependencies are '
            'forbidden in shared presentation package.',
          );
          continue;
        }
        const closedUiBudget = {
          'flutter',
          'flutter_test',
          'flutter_lints',
          'material_ui',
          'markdown',
          're_highlight',
        };
        if (!closedUiBudget.contains(dep)) {
          violations.add(
            '$label/pubspec.yaml ($section): dependency "$dep" is outside the '
            'closed presentation dependency budget (requires an independent arch-gate PR).',
          );
        }
      } else {
        if (dep == 'sqlite3') {
          violations.add(
            '$label/pubspec.yaml ($section): direct `sqlite3` dependency is '
            'forbidden in Desktop shell (all SQLite access must go through polyglot_core).',
          );
        }
      }
    }
  }

  return rawName.trim();
}

void _checkDirectiveUri({
  required String label,
  required bool isSharedUi,
  required String sourceRel,
  required String sourceLayer,
  required bool isExport,
  required String rawUri,
  required String pkgName,
  required String barrelPath,
  required Set<String> existingRelPaths,
  required List<String> edges,
  required List<String> violations,
}) {
  if (rawUri.startsWith('dart:')) {
    if (isExport) {
      violations.add(
        '$label/$sourceRel ($sourceLayer): re-exporting Dart SDK library '
        '`$rawUri` is forbidden (prevents smuggling `dart:io` across layers).',
      );
      return;
    }
    if (rawUri == 'dart:io' && (isSharedUi || sourceLayer == 'pages')) {
      violations.add(
        '$label/$sourceRel ($sourceLayer): `dart:io` is forbidden here '
        '(OS/process/file I/O belongs strictly to `app/lib/src/shell/` or `main.dart`).',
      );
    }
    return;
  }

  if (rawUri.startsWith('package:')) {
    final slash = rawUri.indexOf('/');
    if (slash < 0) {
      violations.add('$label/$sourceRel: malformed package URI "$rawUri".');
      return;
    }
    final targetPkg = rawUri.substring('package:'.length, slash);
    final subPath = rawUri.substring(slash + 1);

    if (targetPkg == pkgName) {
      final targetRel = Uri(path: 'lib/$subPath').normalizePath().path;
      _recordInternalEdge(
        label: label,
        isSharedUi: isSharedUi,
        sourceRel: sourceRel,
        sourceLayer: sourceLayer,
        targetRel: targetRel,
        rawUri: rawUri,
        barrelPath: barrelPath,
        existingRelPaths: existingRelPaths,
        edges: edges,
        violations: violations,
      );
      return;
    }

    if (isExport) {
      violations.add(
        '$label/$sourceRel ($sourceLayer): re-exporting external package '
        '"$targetPkg" (`$rawUri`) is forbidden.',
      );
      return;
    }

    _checkExternalImportAllowed(
      label: label,
      isSharedUi: isSharedUi,
      sourceRel: sourceRel,
      sourceLayer: sourceLayer,
      targetPkg: targetPkg,
      rawUri: rawUri,
      violations: violations,
    );
    return;
  }

  if (rawUri.contains(':')) {
    violations.add('$label/$sourceRel: unsupported URI scheme "$rawUri".');
    return;
  }

  final resolved = Uri(path: sourceRel).resolve(rawUri).normalizePath().path;
  if (!resolved.startsWith('lib/') || resolved.contains('..')) {
    violations.add('$label/$sourceRel: relative directive "$rawUri" escapes lib/.');
    return;
  }
  _recordInternalEdge(
    label: label,
    isSharedUi: isSharedUi,
    sourceRel: sourceRel,
    sourceLayer: sourceLayer,
    targetRel: resolved,
    rawUri: rawUri,
    barrelPath: barrelPath,
    existingRelPaths: existingRelPaths,
    edges: edges,
    violations: violations,
  );
}

void _checkExternalImportAllowed({
  required String label,
  required bool isSharedUi,
  required String sourceRel,
  required String sourceLayer,
  required String targetPkg,
  required String rawUri,
  required List<String> violations,
}) {
  if (isSharedUi) {
    const allowedSharedUiPackages = {
      'flutter',
      'material_ui',
      'markdown',
      're_highlight',
    };
    if (!allowedSharedUiPackages.contains(targetPkg)) {
      violations.add(
        '$label/$sourceRel ($sourceLayer): external package "$targetPkg" is '
        'forbidden in shared presentation layer.',
      );
      return;
    }
    if (sourceLayer == 'model' && rawUri != 'package:flutter/foundation.dart') {
      violations.add(
        '$label/$sourceRel (model): only `package:flutter/foundation.dart` is '
        'allowed in view models, not widget or rendering libraries (`$rawUri`).',
      );
    }
    return;
  }

  // App (Desktop thin shell) rules
  if (targetPkg == 'sqlite3') {
    violations.add(
      '$label/$sourceRel ($sourceLayer): direct `sqlite3` import is forbidden '
      '(use `polyglot_core` LedgerStore).',
    );
    return;
  }

  if (targetPkg == 'yingzao_ui') {
    if (rawUri.startsWith('package:yingzao_ui/src/')) {
      violations.add(
        '$label/$sourceRel ($sourceLayer): importing internal `yingzao_ui/src/` '
        '(`$rawUri`) is forbidden; use public barrels instead.',
      );
      return;
    }
    if (sourceLayer == 'shell' && rawUri != 'package:yingzao_ui/models.dart') {
      violations.add(
        '$label/$sourceRel (shell): shell controllers may only import '
        '`package:yingzao_ui/models.dart`, not widget barrels (`$rawUri`).',
      );
    }
    return;
  }

  if (sourceLayer == 'shell') {
    if (targetPkg == 'material_ui' ||
        (targetPkg == 'flutter' && rawUri != 'package:flutter/foundation.dart')) {
      violations.add(
        '$label/$sourceRel (shell): Flutter widget library `$rawUri` is forbidden '
        'in `app/lib/src/shell/` (only `package:flutter/foundation.dart` is allowed).',
      );
    }
    return;
  }

  if (sourceLayer == 'pages') {
    if (targetPkg == 'polyglot_core') {
      violations.add(
        '$label/$sourceRel (pages): `polyglot_core` is forbidden in UI pages '
        '(pages must read view models and dispatch intents via `app/lib/src/shell/`).',
      );
    }
  }
}

void _recordInternalEdge({
  required String label,
  required bool isSharedUi,
  required String sourceRel,
  required String sourceLayer,
  required String targetRel,
  required String rawUri,
  required String barrelPath,
  required Set<String> existingRelPaths,
  required List<String> edges,
  required List<String> violations,
}) {
  if (!existingRelPaths.contains(targetRel)) {
    violations.add(
      '$label/$sourceRel: directive "$rawUri" resolved to missing file "$targetRel".',
    );
    return;
  }
  if (targetRel == sourceRel) {
    violations.add('$label/$sourceRel: self-import/export is forbidden.');
    return;
  }

  edges.add(targetRel);

  final targetLayer = isSharedUi
      ? _classifyUiLayer(targetRel, barrelPath)
      : _classifyAppLayer(targetRel);
  if (targetLayer == null) return;

  if (isSharedUi) {
    final sourceIsBarrel =
        sourceLayer == 'barrel' || sourceLayer == 'model_barrel';
    final targetIsBarrel =
        targetLayer == 'barrel' || targetLayer == 'model_barrel';
    if (!sourceIsBarrel && targetIsBarrel) {
      violations.add(
        '$label/$sourceRel ($sourceLayer): internal files must not import/export '
        'public barrels.',
      );
      return;
    }
    final allowed = switch (sourceLayer) {
      'barrel' => targetLayer != 'barrel',
      'model_barrel' => targetLayer == 'model',
      'model' => targetLayer == 'model',
      'widgets' => targetLayer == 'model' || targetLayer == 'widgets',
      _ => false,
    };
    if (!allowed) {
      violations.add(
        '$label/$sourceRel ($sourceLayer) -> $targetRel ($targetLayer): '
        'forbidden dependency direction.',
      );
    }
    return;
  }

  final allowed = switch (sourceLayer) {
    'entrypoint' => true,
    'shell' => targetLayer == 'shell',
    'pages' => targetLayer == 'shell' || targetLayer == 'pages',
    _ => false,
  };
  if (!allowed) {
    violations.add(
      '$label/$sourceRel ($sourceLayer) -> $targetRel ($targetLayer): '
      'forbidden dependency direction.',
    );
  }
}

String? _classifyUiLayer(String rel, String barrelPath) {
  if (rel == barrelPath) return 'barrel';
  if (rel == _uiModelBarrel) return 'model_barrel';
  if (!rel.startsWith('lib/src/')) return null;
  final parts = rel.substring('lib/src/'.length).split('/');
  if (parts.length < 2) return null;
  return switch (parts[0]) {
    'model' => 'model',
    'widgets' => 'widgets',
    _ => null,
  };
}

String? _classifyAppLayer(String rel) {
  if (rel == 'lib/main.dart') return 'entrypoint';
  if (!rel.startsWith('lib/src/')) return null;
  final parts = rel.substring('lib/src/'.length).split('/');
  if (parts.length < 2) return null;
  return switch (parts[0]) {
    'shell' => 'shell',
    'pages' => 'pages',
    _ => null,
  };
}

void _checkCycles(
  String label,
  Map<String, List<String>> graph,
  List<String> violations,
) {
  final state = <String, int>{};
  final stack = <String>[];
  final reported = <String>{};

  void dfs(String node) {
    state[node] = 1;
    stack.add(node);
    for (final next in graph[node] ?? const <String>[]) {
      final s = state[next] ?? 0;
      if (s == 1) {
        final idx = stack.indexOf(next);
        final cycle = [...stack.sublist(idx), next].join(' -> ');
        if (reported.add(cycle)) {
          violations.add('$label: import/export cycle detected: $cycle');
        }
      } else if (s == 0) {
        dfs(next);
      }
    }
    stack.removeLast();
    state[node] = 2;
  }

  for (final node in graph.keys) {
    if ((state[node] ?? 0) == 0) {
      dfs(node);
    }
  }
}

String _toRelPosixPath(String rootPath, String filePath) {
  var normRoot = rootPath.replaceAll('\\', '/');
  if (!normRoot.endsWith('/')) normRoot = '$normRoot/';
  final normFile = filePath.replaceAll('\\', '/');
  if (!normFile.startsWith(normRoot)) {
    throw StateError('File "$filePath" is outside root "$rootPath".');
  }
  return normFile.substring(normRoot.length);
}
