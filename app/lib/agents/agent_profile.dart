import 'dart:io';

import 'package:path/path.dart' as p;

import '../infra/app_paths.dart';

/// Canonical provider family used to resolve official icons and adapter hooks.
enum AgentProviderKind {
  antigravity('antigravity'),
  codex('codex'),
  grok('grok'),
  custom('custom');

  const AgentProviderKind(this.wireValue);
  final String wireValue;

  static AgentProviderKind fromWire(String? value) => switch (value) {
    'antigravity' || 'agy' => AgentProviderKind.antigravity,
    'codex' || 'openai' => AgentProviderKind.codex,
    'grok' || 'grok-build' || 'xai' => AgentProviderKind.grok,
    _ => AgentProviderKind.custom,
  };

  /// Provider-native auto-compaction environment variable mirrored from
  /// `polyglot-acpd/spec/providers/*.yaml`, when supported (`ADR 0004`).
  String? get nativeAutoCompactEnvVar => switch (this) {
    AgentProviderKind.antigravity => 'AGY_CLI_AUTO_COMPACT_OVERRIDE',
    AgentProviderKind.codex ||
    AgentProviderKind.grok ||
    AgentProviderKind.custom => null,
  };

  /// Whether this provider's native auto-compaction override accepts percentage
  /// syntax (e.g. `"25%"`) in addition to absolute token counts.
  bool get supportsNativePercentCompact =>
      this == AgentProviderKind.antigravity;

  /// Whether this provider accepts a native auto-compaction ceiling override.
  bool get supportsNativeAutoCompactOverride => nativeAutoCompactEnvVar != null;
}

/// Configuration describing how to locate and launch an ACP coding agent.
final class AgentProfile {
  const AgentProfile({
    required this.id,
    required this.name,
    required this.command,
    this.args = const [],
    this.env = const {},
    this.versionArgs = const ['--version'],
    this.authCheckArgs = const [],
    this.loginCommandHint,
    this.fallbackSearchPaths = const [],
    this.isBuiltIn = false,
    this.providerKind = AgentProviderKind.custom,
  });

  factory AgentProfile.fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final name = json['name'];
    final command = json['command'];
    if (id is! String || name is! String || command is! String) {
      throw const FormatException(
        'AgentProfile requires string fields "id", "name", and "command".',
      );
    }
    final rawArgs = json['args'];
    final args = rawArgs is List<Object?>
        ? rawArgs.whereType<String>().toList(growable: false)
        : const <String>[];
    final rawEnv = json['env'];
    final env = <String, String>{};
    if (rawEnv is Map<Object?, Object?>) {
      for (final MapEntry(:key, :value) in rawEnv.entries) {
        if (key is String && value is String) {
          env[key] = value;
        }
      }
    }
    final kindRaw = json['providerKind'];
    final kind = kindRaw is String
        ? AgentProviderKind.fromWire(kindRaw)
        : AgentProviderKind.fromWire(id);
    return AgentProfile(
      id: id,
      name: name,
      command: command,
      args: args,
      env: Map<String, String>.unmodifiable(env),
      loginCommandHint: json['loginCommandHint'] is String
          ? json['loginCommandHint']! as String
          : null,
      isBuiltIn: json['isBuiltIn'] is bool ? json['isBuiltIn']! as bool : false,
      providerKind: kind,
    );
  }

  final String id;
  final String name;
  final String command;
  final List<String> args;
  final Map<String, String> env;
  final List<String> versionArgs;
  final List<String> authCheckArgs;
  final String? loginCommandHint;
  final List<String> fallbackSearchPaths;
  final bool isBuiltIn;
  final AgentProviderKind providerKind;

  /// Human-readable command invocation summary (e.g. `agy acp`).
  String get commandSummary =>
      args.isEmpty ? command : '$command ${args.join(' ')}';

  AgentProfile copyWith({
    String? id,
    String? name,
    String? command,
    List<String>? args,
    Map<String, String>? env,
    List<String>? versionArgs,
    List<String>? authCheckArgs,
    String? loginCommandHint,
    List<String>? fallbackSearchPaths,
    bool? isBuiltIn,
    AgentProviderKind? providerKind,
  }) => AgentProfile(
    id: id ?? this.id,
    name: name ?? this.name,
    command: command ?? this.command,
    args: args ?? this.args,
    env: env ?? this.env,
    versionArgs: versionArgs ?? this.versionArgs,
    authCheckArgs: authCheckArgs ?? this.authCheckArgs,
    loginCommandHint: loginCommandHint ?? this.loginCommandHint,
    fallbackSearchPaths: fallbackSearchPaths ?? this.fallbackSearchPaths,
    isBuiltIn: isBuiltIn ?? this.isBuiltIn,
    providerKind: providerKind ?? this.providerKind,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'command': command,
    'args': args,
    'env': env,
    'loginCommandHint': ?loginCommandHint,
    'isBuiltIn': isBuiltIn,
    'providerKind': providerKind.wireValue,
  };
}

/// Built-in agent profile presets supported in M3 (Antigravity + Codex).
abstract final class AgentPresets {
  /// Relative `--app-data-dir` name under `~/.gemini/` used when Antigravity
  /// runs in Polyglot's custom Gemini API key / custom endpoint mode so the
  /// user's global `~/.gemini/antigravity-cli/settings.json` stays untouched.
  static const String agyCustomApiAppDataDir = 'polyglot-agy-api';

  /// Built-in preset for Google Antigravity (`agy acp`).
  ///
  /// When [useCustomApi] is `true`, launches `agy acp --app-data-dir polyglot-agy-api`
  /// with `GEMINI_API_KEY` (and optional `GOOGLE_GEMINI_BASE_URL`) injected.
  static AgentProfile agy({
    Map<String, String>? environment,
    bool useCustomApi = false,
    String apiKey = '',
    String baseUrl = '',
  }) {
    final env = environment ?? Platform.environment;
    final trimmedKey = apiKey.trim();
    final trimmedBaseUrl = baseUrl.trim();
    final customEnv = useCustomApi
        ? Map<String, String>.unmodifiable(<String, String>{
            if (trimmedKey.isNotEmpty) 'GEMINI_API_KEY': trimmedKey,
            if (trimmedBaseUrl.isNotEmpty)
              'GOOGLE_GEMINI_BASE_URL': trimmedBaseUrl,
          })
        : const <String, String>{};
    return AgentProfile(
      id: 'agy',
      name: 'Antigravity',
      command: 'agy',
      args: useCustomApi
          ? const ['acp', '--app-data-dir', agyCustomApiAppDataDir]
          : const ['acp'],
      env: customEnv,
      versionArgs: const ['--version'],
      authCheckArgs: useCustomApi ? const [] : const ['usage'],
      loginCommandHint: 'agy',
      fallbackSearchPaths: _agyFallbackPaths(env),
      isBuiltIn: true,
      providerKind: AgentProviderKind.antigravity,
    );
  }

  /// Built-in preset for OpenAI Codex via official `@agentclientprotocol/codex-acp`.
  static AgentProfile codex({Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    return AgentProfile(
      id: 'codex',
      name: 'Codex',
      command: 'npx',
      args: const ['-y', '@agentclientprotocol/codex-acp'],
      versionArgs: const [],
      authCheckArgs: const [],
      loginCommandHint: 'codex login',
      fallbackSearchPaths: _nodeFallbackPaths(env),
      isBuiltIn: true,
      providerKind: AgentProviderKind.codex,
    );
  }

  /// Built-in preset for xAI Grok Build (`grok agent stdio`).
  static AgentProfile grok({Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    return AgentProfile(
      id: 'grok',
      name: 'Grok',
      command: 'grok',
      args: const ['agent', 'stdio'],
      versionArgs: const ['--version'],
      authCheckArgs: const [],
      loginCommandHint: 'grok login',
      fallbackSearchPaths: _grokFallbackPaths(env),
      isBuiltIn: true,
      providerKind: AgentProviderKind.grok,
    );
  }

  /// Built-in presets (Antigravity + Codex + Grok).
  static List<AgentProfile> defaults({Map<String, String>? environment}) =>
      List<AgentProfile>.unmodifiable([
        agy(environment: environment),
        codex(environment: environment),
        grok(environment: environment),
      ]);

  static List<String> _agyFallbackPaths(Map<String, String> env) {
    final paths = <String>[];
    final home = AppPaths.userHomeDir(environment: env);
    if (Platform.isWindows) {
      final localAppData = env['LOCALAPPDATA'];
      if (localAppData != null && localAppData.isNotEmpty) {
        paths.add(p.join(localAppData, 'agy', 'bin', 'agy.exe'));
      }
      if (home != null) {
        paths.add(p.join(home, 'AppData', 'Local', 'agy', 'bin', 'agy.exe'));
      }
    } else {
      if (home != null) {
        paths.add(p.join(home, '.local', 'bin', 'agy'));
        paths.add(p.join(home, '.agy', 'bin', 'agy'));
      }
      paths.add('/opt/homebrew/bin/agy');
      paths.add('/usr/local/bin/agy');
    }
    return List<String>.unmodifiable(paths);
  }

  static List<String> _nodeFallbackPaths(Map<String, String> env) {
    final paths = <String>[];
    final home = AppPaths.userHomeDir(environment: env);
    if (Platform.isWindows) {
      final programFiles = env['ProgramFiles'];
      if (programFiles != null && programFiles.isNotEmpty) {
        paths.add(p.join(programFiles, 'nodejs', 'npx.cmd'));
      }
      if (home != null) {
        paths.add(p.join(home, 'AppData', 'Roaming', 'npm', 'codex-acp.cmd'));
      }
    } else {
      if (home != null) {
        paths.add(p.join(home, '.nvm', 'current', 'bin', 'npx'));
        paths.add(p.join(home, '.volta', 'bin', 'npx'));
      }
      paths.add('/opt/homebrew/bin/npx');
      paths.add('/usr/local/bin/npx');
    }
    return List<String>.unmodifiable(paths);
  }

  static List<String> _grokFallbackPaths(Map<String, String> env) {
    final paths = <String>[];
    final home = AppPaths.userHomeDir(environment: env);
    if (Platform.isWindows) {
      if (home != null) {
        paths.add(p.join(home, '.grok', 'bin', 'grok.exe'));
        paths.add(p.join(home, 'AppData', 'Roaming', 'npm', 'grok.cmd'));
        paths.add(p.join(home, 'AppData', 'Local', 'grok', 'bin', 'grok.exe'));
      }
      final appData = env['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        paths.add(p.join(appData, 'npm', 'grok.cmd'));
      }
    } else {
      if (home != null) {
        paths.add(p.join(home, '.grok', 'bin', 'grok'));
        paths.add(p.join(home, '.local', 'bin', 'grok'));
        paths.add(p.join(home, '.nvm', 'current', 'bin', 'grok'));
        paths.add(p.join(home, '.volta', 'bin', 'grok'));
      }
      paths.add('/opt/homebrew/bin/grok');
      paths.add('/usr/local/bin/grok');
    }
    return List<String>.unmodifiable(paths);
  }
}
