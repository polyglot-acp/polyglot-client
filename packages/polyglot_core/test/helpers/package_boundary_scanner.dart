import 'dart:io';

import 'package:path/path.dart' as p;

final RegExp _directiveBlockPattern = RegExp(
  r'''(?:^|\n)\s*(?:import|export|part(?!\s+of\b))\s+[^;]*;''',
  multiLine: true,
);

final RegExp _quotedUriPattern = RegExp(r'''['"]([^'"]+)['"]''');

/// Strips `//` line comments, nested `/* ... */` block comments, triple-quoted
/// strings, and `{ ... }` bodies while preserving top-level directive strings.
String extractDartDirectivePreamble(String source) {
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
          if (source.codeUnitAt(i) == 0x0A) cleaned.writeCharCode(0x0A);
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
          if (source.codeUnitAt(i) == 0x0A) cleaned.writeCharCode(0x0A);
          i++;
        }
        continue;
      }
      if (braceDepth == 0) cleaned.writeCharCode(ch);
      i += 1;
      while (i < n) {
        final cur = source.codeUnitAt(i);
        if (!isRaw && cur == 0x5C && i + 1 < n) {
          if (braceDepth == 0) cleaned.write(source.substring(i, i + 2));
          i += 2;
          continue;
        }
        if (cur == ch) {
          if (braceDepth == 0) cleaned.writeCharCode(cur);
          i++;
          break;
        }
        if (braceDepth == 0) cleaned.writeCharCode(cur);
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
    if (braceDepth == 0) cleaned.writeCharCode(ch);
    i++;
  }
  return cleaned.toString();
}

List<String> extractDartDirectiveUris(String source) {
  final cleaned = extractDartDirectivePreamble(source);
  final uris = <String>[];
  for (final match in _directiveBlockPattern.allMatches(cleaned)) {
    for (final uriMatch in _quotedUriPattern.allMatches(match.group(0)!)) {
      uris.add(uriMatch.group(1)!);
    }
  }
  return uris;
}

Directory resolvePackageRoot(String packageDirName) {
  if (Directory('lib').existsSync() && File('pubspec.yaml').existsSync()) {
    return Directory.current.absolute;
  }
  final nested = Directory(p.join('packages', packageDirName));
  if (nested.existsSync()) return nested.absolute;
  throw StateError(
    'Unable to locate packages/$packageDirName from ${Directory.current.path}',
  );
}

/// Collects ADR 0010 & ADR 0011 desktop-free boundary violations for pure-Dart
/// and cross-platform Flutter packages (returns an empty list when clean).
List<String> collectDesktopFreeBoundaryViolations({
  required String packageName,
  required List<RegExp> forbiddenImportPatterns,
  required List<String> forbiddenPubspecEntries,
  int maxHandwrittenLines = 1500,
}) {
  final pkgRoot = resolvePackageRoot(packageName);
  final libDir = Directory(p.join(pkgRoot.path, 'lib'));
  final dartFiles =
      libDir
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

  final violations = <String>[];
  if (dartFiles.isEmpty) {
    violations.add('packages/$packageName/lib/ contains no .dart files');
    return violations;
  }

  for (final file in dartFiles) {
    final rel = p.posix.joinAll(
      p.split(p.relative(file.path, from: libDir.path)),
    );
    final source = file.readAsStringSync();
    for (final uri in extractDartDirectiveUris(source)) {
      if (forbiddenImportPatterns.any((pattern) => pattern.hasMatch(uri))) {
        violations.add('forbidden import: $rel -> $uri');
      }
    }
    final lineCount = source.split('\n').length;
    if (lineCount > maxHandwrittenLines) {
      violations.add(
        'line ceiling exceeded: $rel ($lineCount LOC > $maxHandwrittenLines)',
      );
    }
  }

  final pubspec = File(p.join(pkgRoot.path, 'pubspec.yaml')).readAsStringSync();
  for (final forbidden in forbiddenPubspecEntries) {
    if (pubspec.contains(forbidden)) {
      violations.add(
        'forbidden pubspec dependency in packages/$packageName/pubspec.yaml: $forbidden',
      );
    }
  }
  return violations;
}
