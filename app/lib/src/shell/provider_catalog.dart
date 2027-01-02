import 'dart:io';

/// Concrete local launch configuration for an ACP provider CLI.
final class ProviderLaunchConfig {
  const ProviderLaunchConfig({
    required this.id,
    required this.displayName,
    required this.command,
    required this.args,
  });

  final String id;
  final String displayName;
  final String command;
  final List<String> args;
}

/// Resolves built-in ACP providers verified against `yingzao-acpd`.
List<ProviderLaunchConfig> builtInProviders() {
  final localAppData = Platform.environment['LOCALAPPDATA'];
  var agyCommand = 'agy';
  if (Platform.isWindows && localAppData != null && localAppData.isNotEmpty) {
    final candidate = '$localAppData\\agy\\bin\\agy.exe';
    if (File(candidate).existsSync()) {
      agyCommand = candidate;
    }
  }

  return <ProviderLaunchConfig>[
    ProviderLaunchConfig(
      id: 'agy',
      displayName: 'Antigravity (agy)',
      command: agyCommand,
      args: const <String>['acp'],
    ),
    const ProviderLaunchConfig(
      id: 'codex',
      displayName: 'Codex (codex-acp)',
      command: 'npx',
      args: <String>['-y', '@agentclientprotocol/codex-acp'],
    ),
  ];
}

ProviderLaunchConfig resolveProvider(String providerId) {
  final all = builtInProviders();
  for (final provider in all) {
    if (provider.id == providerId) return provider;
  }
  throw ArgumentError.value(
    providerId,
    'providerId',
    'Unsupported ACP provider',
  );
}

/// Isolated local data directory for Polyglot Yingzao (never touches legacy Polyglot).
Directory resolveYingzaoDataDir() {
  final envOverride = Platform.environment['YINGZAO_DATA_DIR'];
  if (envOverride != null && envOverride.trim().isNotEmpty) {
    return Directory(envOverride.trim())..createSync(recursive: true);
  }
  if (Platform.isWindows) {
    final localAppData = Platform.environment['LOCALAPPDATA'];
    if (localAppData != null && localAppData.isNotEmpty) {
      return Directory('$localAppData\\PolyglotYingzao')
        ..createSync(recursive: true);
    }
  }
  final home =
      Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.';
  return Directory('$home${Platform.pathSeparator}.polyglot-yingzao')
    ..createSync(recursive: true);
}

/// Default isolated scratch workspace when creating a new chat session.
String resolveDefaultWorkspacePath(Directory dataDir) {
  final dir = Directory(
    '${dataDir.path}${Platform.pathSeparator}workspace',
  )..createSync(recursive: true);
  return dir.path;
}

/// Resolves the `yingzao-acpd` executable path without hardcoding user paths.
///
/// Lookup order:
/// 1. `YINGZAO_ACPD_PATH` environment variable.
/// 2. Sibling binary next to `Platform.resolvedExecutable`.
/// 3. Sibling workspace build (`../polyglot-acpd-yingzao/target/{release,debug}/yingzao-acpd[.exe]`).
String? resolveAcpdExecutablePath() {
  final envPath = Platform.environment['YINGZAO_ACPD_PATH'];
  if (envPath != null && envPath.trim().isNotEmpty) {
    final file = File(envPath.trim());
    if (file.existsSync()) return file.path;
  }

  final binName = Platform.isWindows ? 'yingzao-acpd.exe' : 'yingzao-acpd';
  final exeDir = File(Platform.resolvedExecutable).parent;
  final sibling = File('${exeDir.path}${Platform.pathSeparator}$binName');
  if (sibling.existsSync()) return sibling.path;

  // Walk up from current directory looking for a sibling `polyglot-acpd-yingzao` worktree.
  var cur = Directory.current;
  for (var i = 0; i < 6; i++) {
    for (final profile in const <String>['release', 'debug']) {
      final candidate = File(
        '${cur.path}${Platform.pathSeparator}polyglot-acpd-yingzao'
        '${Platform.pathSeparator}target${Platform.pathSeparator}$profile'
        '${Platform.pathSeparator}$binName',
      );
      if (candidate.existsSync()) return candidate.path;
    }
    final parent = cur.parent;
    if (parent.path == cur.path) break;
    cur = parent;
  }
  return null;
}
