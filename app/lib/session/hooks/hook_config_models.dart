import 'dart:convert';
import 'dart:io';

import 'hook_models.dart';

/// Current schema version for declarative `hooks.json` files (`ADR 0008 M3`).
const int hookConfigSchemaVersion = 1;

/// All lifecycle event identifiers supported by declarative `hooks.json` rules
/// (`ADR 0008 §1`).
enum HookEventKind {
  sessionStart('session_start'),
  sessionHydrate('session_hydrate'),
  beforePrompt('before_prompt'),
  onPermissionRequest('on_permission_request'),
  onToolCallObserved('on_tool_call_observed'),
  afterTurn('after_turn'),
  sessionEnd('session_end');

  const HookEventKind(this.wireValue);
  final String wireValue;

  /// Whether this event requires an `acpd-core` protocol subscription.
  bool get isProtocolEvent =>
      this == HookEventKind.beforePrompt ||
      this == HookEventKind.onPermissionRequest;

  /// Converts a protocol event into its [ProtocolHookEvent] enum, or `null`.
  ProtocolHookEvent? toProtocolHookEvent() => switch (this) {
    HookEventKind.beforePrompt => ProtocolHookEvent.beforePrompt,
    HookEventKind.onPermissionRequest => ProtocolHookEvent.onPermissionRequest,
    _ => null,
  };

  static HookEventKind? tryParse(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    for (final kind in HookEventKind.values) {
      if (kind.wireValue == normalized) return kind;
    }
    return null;
  }
}

/// Origin tier of a hook rule for UI badges and workspace trust enforcement.
enum HookRuleSource {
  builtin('builtin'),
  user('user'),
  workspace('workspace');

  const HookRuleSource(this.wireValue);
  final String wireValue;
}

/// Execution transport for a declarative hook rule (`ADR 0008 §4`).
enum HookRuleType {
  command('command'),
  http('http');

  const HookRuleType(this.wireValue);
  final String wireValue;

  static HookRuleType? tryParse(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    for (final kind in HookRuleType.values) {
      if (kind.wireValue == normalized) return kind;
    }
    return null;
  }
}

/// Declarative scoping filter preventing personal or repository hooks from
/// leaking across unrelated workspaces, agents, or branches (`ADR 0008 §4`).
final class HookRuleMatcher {
  const HookRuleMatcher({
    this.agentIds = const <String>[],
    this.projectIds = const <String>[],
    this.workspaceGlobs = const <String>[],
    this.branchScopes = const <String>[],
  });

  static const HookRuleMatcher empty = HookRuleMatcher();

  final List<String> agentIds;
  final List<String> projectIds;
  final List<String> workspaceGlobs;
  final List<String> branchScopes;

  bool get isEmpty =>
      agentIds.isEmpty &&
      projectIds.isEmpty &&
      workspaceGlobs.isEmpty &&
      branchScopes.isEmpty;

  /// Returns `true` when the runtime context satisfies all configured matchers.
  ///
  /// When [defaultMainlineOnly] is `true` and [branchScopes] is empty, side
  /// branch runs are excluded by default (`ADR 0008 §4`).
  bool matches({
    required String agentId,
    String? projectId,
    String? workspacePath,
    String branchScope = 'mainline',
    bool defaultMainlineOnly = false,
  }) {
    if (agentIds.isNotEmpty) {
      final target = agentId.trim().toLowerCase();
      final matched = agentIds.any((a) => a.trim().toLowerCase() == target);
      if (!matched) return false;
    }
    if (projectIds.isNotEmpty) {
      final target = projectId?.trim() ?? '';
      if (target.isEmpty || !projectIds.contains(target)) return false;
    }
    if (workspaceGlobs.isNotEmpty) {
      final normalizedPath = _normalizeMatchPath(workspacePath ?? '');
      if (normalizedPath.isEmpty) return false;
      final matched = workspaceGlobs.any(
        (glob) => matchesGlob(normalizedPath, glob),
      );
      if (!matched) return false;
    }
    final effectiveBranchScopes = branchScopes.isNotEmpty
        ? branchScopes
        : (defaultMainlineOnly ? const <String>['mainline'] : const <String>[]);
    if (effectiveBranchScopes.isNotEmpty) {
      final target = branchScope.trim().toLowerCase();
      final matched = effectiveBranchScopes.any(
        (s) => s.trim().toLowerCase() == target,
      );
      if (!matched) return false;
    }
    return true;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    if (agentIds.isNotEmpty) 'agentIds': agentIds,
    if (projectIds.isNotEmpty) 'projectIds': projectIds,
    if (workspaceGlobs.isNotEmpty) 'workspaceGlobs': workspaceGlobs,
    if (branchScopes.isNotEmpty) 'branchScopes': branchScopes,
  };

  static HookRuleMatcher fromJson(Map<String, Object?>? json) {
    if (json == null) return empty;
    return HookRuleMatcher(
      agentIds: _readStringList(json['agentIds']),
      projectIds: _readStringList(json['projectIds']),
      workspaceGlobs: _readStringList(json['workspaceGlobs']),
      branchScopes: _readStringList(json['branchScopes']),
    );
  }

  /// Deterministic glob matcher supporting `*`, `**`, and `?` over normalized
  /// forward-slash paths (case-insensitive on Windows).
  static bool matchesGlob(String path, String rawPattern) {
    final normalizedPath = _normalizeMatchPath(path);
    final normalizedPattern = _normalizeMatchPath(rawPattern);
    if (normalizedPattern.isEmpty) return false;
    final regexBuf = StringBuffer('^');
    for (var i = 0; i < normalizedPattern.length; i++) {
      final ch = normalizedPattern[i];
      if (ch == '*') {
        final isDouble =
            i + 1 < normalizedPattern.length && normalizedPattern[i + 1] == '*';
        if (isDouble) {
          i++;
          // `**/` matches zero or more directories.
          if (i + 1 < normalizedPattern.length &&
              normalizedPattern[i + 1] == '/') {
            i++;
            regexBuf.write('(?:.*/)?');
          } else {
            regexBuf.write('.*');
          }
        } else {
          regexBuf.write('[^/]*');
        }
      } else if (ch == '?') {
        regexBuf.write('[^/]');
      } else {
        regexBuf.write(RegExp.escape(ch));
      }
    }
    regexBuf.write(r'$');
    final regex = RegExp(
      regexBuf.toString(),
      caseSensitive: !Platform.isWindows,
    );
    return regex.hasMatch(normalizedPath);
  }

  static String _normalizeMatchPath(String raw) {
    var out = raw.trim().replaceAll('\\', '/');
    while (out.length > 1 && out.endsWith('/')) {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }
}

/// Declarative configuration for a single user- or workspace-defined hook rule
/// (`ADR 0008 M3`).
final class HookRuleConfig {
  const HookRuleConfig({
    required this.id,
    required this.name,
    required this.type,
    required this.events,
    this.enabled = true,
    this.source = HookRuleSource.user,
    this.timeoutMs,
    this.failurePolicy = HookFailurePolicy.failOpen,
    this.matcher = HookRuleMatcher.empty,
    this.command,
    this.args = const <String>[],
    this.cwd,
    this.env = const <String, String>{},
    this.url,
    this.headers = const <String, String>{},
    this.secret,
    this.secretEnv,
  });

  final String id;
  final String name;
  final HookRuleType type;
  final List<HookEventKind> events;
  final bool enabled;
  final HookRuleSource source;
  final int? timeoutMs;
  final HookFailurePolicy failurePolicy;
  final HookRuleMatcher matcher;

  // Command runner fields (`type == command`).
  final String? command;
  final List<String> args;
  final String? cwd;
  final Map<String, String> env;

  // HTTP webhook runner fields (`type == http`).
  final String? url;
  final Map<String, String> headers;
  final String? secret;
  final String? secretEnv;

  /// Effective clamped timeout in milliseconds (`[50, 30000]`).
  int resolvedTimeoutMs(HookEventKind event) {
    final fallback = event == HookEventKind.onPermissionRequest
        ? defaultPermissionHookTimeoutMs
        : defaultBeforePromptHookTimeoutMs;
    return clampHookTimeoutMs(timeoutMs ?? fallback);
  }

  /// Validates required transport fields and returns a human-readable error
  /// message when invalid, or `null` when valid.
  String? validate() {
    if (id.trim().isEmpty) return 'Hook id is required.';
    if (events.isEmpty) return 'Select at least one lifecycle event.';
    switch (type) {
      case HookRuleType.command:
        if (command == null || command!.trim().isEmpty) {
          return 'Command executable is required for command hooks.';
        }
      case HookRuleType.http:
        final rawUrl = url?.trim() ?? '';
        final uri = Uri.tryParse(rawUrl);
        if (uri == null ||
            (uri.scheme != 'https' && uri.scheme != 'http') ||
            uri.host.isEmpty) {
          return 'A valid http:// or https:// URL is required for HTTP hooks.';
        }
    }
    return null;
  }

  HookRuleConfig copyWith({
    String? id,
    String? name,
    HookRuleType? type,
    List<HookEventKind>? events,
    bool? enabled,
    HookRuleSource? source,
    int? timeoutMs,
    bool clearTimeoutMs = false,
    HookFailurePolicy? failurePolicy,
    HookRuleMatcher? matcher,
    String? command,
    List<String>? args,
    String? cwd,
    Map<String, String>? env,
    String? url,
    Map<String, String>? headers,
    String? secret,
    String? secretEnv,
  }) => HookRuleConfig(
    id: id ?? this.id,
    name: name ?? this.name,
    type: type ?? this.type,
    events: events ?? this.events,
    enabled: enabled ?? this.enabled,
    source: source ?? this.source,
    timeoutMs: clearTimeoutMs ? null : (timeoutMs ?? this.timeoutMs),
    failurePolicy: failurePolicy ?? this.failurePolicy,
    matcher: matcher ?? this.matcher,
    command: command ?? this.command,
    args: args ?? this.args,
    cwd: cwd ?? this.cwd,
    env: env ?? this.env,
    url: url ?? this.url,
    headers: headers ?? this.headers,
    secret: secret ?? this.secret,
    secretEnv: secretEnv ?? this.secretEnv,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'enabled': enabled,
    'type': type.wireValue,
    'events': events.map((e) => e.wireValue).toList(growable: false),
    if (timeoutMs != null) 'timeoutMs': timeoutMs,
    'failurePolicy': failurePolicy.wireValue,
    if (!matcher.isEmpty) 'match': matcher.toJson(),
    if (type == HookRuleType.command) ...<String, Object?>{
      if (command != null) 'command': command,
      if (args.isNotEmpty) 'args': args,
      if (cwd != null && cwd!.trim().isNotEmpty) 'cwd': cwd,
      if (env.isNotEmpty) 'env': env,
    },
    if (type == HookRuleType.http) ...<String, Object?>{
      if (url != null) 'url': url,
      if (headers.isNotEmpty) 'headers': headers,
      if (secretEnv != null && secretEnv!.trim().isNotEmpty)
        'secretEnv': secretEnv,
      if (secret != null && secret!.isNotEmpty) 'secret': secret,
    },
  };

  static HookRuleConfig? tryFromJson(
    Map<String, Object?> json, {
    HookRuleSource source = HookRuleSource.user,
  }) {
    final id = (json['id'] as String?)?.trim() ?? '';
    final type = HookRuleType.tryParse(json['type'] as String?);
    if (id.isEmpty || type == null) return null;

    final rawEvents = json['events'];
    final events = <HookEventKind>[];
    if (rawEvents is List) {
      for (final item in rawEvents) {
        final parsed = HookEventKind.tryParse(item as String?);
        if (parsed != null && !events.contains(parsed)) {
          events.add(parsed);
        }
      }
    }
    if (events.isEmpty) return null;

    final rawName = (json['name'] as String?)?.trim();
    final name = (rawName != null && rawName.isNotEmpty) ? rawName : id;

    return HookRuleConfig(
      id: id,
      name: name,
      type: type,
      events: List<HookEventKind>.unmodifiable(events),
      enabled: json['enabled'] as bool? ?? true,
      source: source,
      timeoutMs: (json['timeoutMs'] as num?)?.toInt(),
      failurePolicy: HookFailurePolicy.fromWire(
        json['failurePolicy'] as String?,
      ),
      matcher: HookRuleMatcher.fromJson(
        (json['match'] as Map?)?.cast<String, Object?>(),
      ),
      command: (json['command'] as String?)?.trim(),
      args: _readStringList(json['args']),
      cwd: (json['cwd'] as String?)?.trim(),
      env: _readStringMap(json['env']),
      url: (json['url'] as String?)?.trim(),
      headers: _readStringMap(json['headers']),
      secret: json['secret'] as String?,
      secretEnv: (json['secretEnv'] as String?)?.trim(),
    );
  }
}

/// Top-level `hooks.json` document containing declarative hook rules.
final class HookConfigDocument {
  const HookConfigDocument({
    this.schemaVersion = hookConfigSchemaVersion,
    this.hooks = const <HookRuleConfig>[],
  });

  static const HookConfigDocument empty = HookConfigDocument();

  final int schemaVersion;
  final List<HookRuleConfig> hooks;

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': schemaVersion,
    'hooks': hooks.map((h) => h.toJson()).toList(growable: false),
  };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());

  /// Parses raw JSON text into a [HookConfigDocument], returning parse warnings
  /// for invalid rules without failing valid sibling entries.
  static ({HookConfigDocument document, List<String> warnings}) parse(
    String rawJson, {
    HookRuleSource source = HookRuleSource.user,
  }) {
    final warnings = <String>[];
    final trimmed = rawJson.trim();
    if (trimmed.isEmpty) {
      return (document: empty, warnings: warnings);
    }
    final dynamic decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (error) {
      return (
        document: empty,
        warnings: <String>['Invalid JSON syntax: $error'],
      );
    }
    if (decoded is! Map) {
      return (
        document: empty,
        warnings: const <String>['Root hooks.json value must be a JSON object.'],
      );
    }
    final root = decoded.cast<String, Object?>();
    final version = (root['schemaVersion'] as num?)?.toInt() ?? 1;
    if (version != hookConfigSchemaVersion) {
      warnings.add(
        'Unsupported schemaVersion $version (expected $hookConfigSchemaVersion); '
        'attempting best-effort parse.',
      );
    }
    final rawHooks = root['hooks'];
    if (rawHooks == null) {
      return (
        document: HookConfigDocument(schemaVersion: version),
        warnings: warnings,
      );
    }
    if (rawHooks is! List) {
      warnings.add('"hooks" field must be an array.');
      return (
        document: HookConfigDocument(schemaVersion: version),
        warnings: warnings,
      );
    }

    final parsed = <HookRuleConfig>[];
    final seenIds = <String>{};
    for (var i = 0; i < rawHooks.length; i++) {
      final item = rawHooks[i];
      if (item is! Map) {
        warnings.add('Hook entry #$i is not an object; skipped.');
        continue;
      }
      final rule = HookRuleConfig.tryFromJson(
        item.cast<String, Object?>(),
        source: source,
      );
      if (rule == null) {
        warnings.add('Hook entry #$i is missing valid id/type/events; skipped.');
        continue;
      }
      final validationError = rule.validate();
      if (validationError != null) {
        warnings.add('Hook "${rule.id}": $validationError');
        continue;
      }
      if (!seenIds.add(rule.id)) {
        warnings.add('Duplicate hook id "${rule.id}"; keeping first entry.');
        continue;
      }
      parsed.add(rule);
    }

    return (
      document: HookConfigDocument(
        schemaVersion: version,
        hooks: List<HookRuleConfig>.unmodifiable(parsed),
      ),
      warnings: List<String>.unmodifiable(warnings),
    );
  }
}

/// Terminal outcome recorded in redacted hook execution diagnostics.
enum HookExecutionOutcome {
  ok('ok'),
  modified('modified'),
  allowed('allowed'),
  denied('denied'),
  rejected('rejected'),
  skippedUntrusted('skipped_untrusted'),
  timeout('timeout'),
  error('error');

  const HookExecutionOutcome(this.wireValue);
  final String wireValue;
}

/// Single redacted execution trace emitted by [SessionHookPipeline] for
/// display in the Log tab and Settings Hooks diagnostics view (`ADR 0008 M3`).
final class HookExecutionRecord {
  const HookExecutionRecord({
    required this.timestamp,
    required this.hookId,
    required this.source,
    required this.event,
    required this.outcome,
    required this.durationMs,
    this.summary,
  });

  final DateTime timestamp;
  final String hookId;
  final HookRuleSource source;
  final String event;
  final HookExecutionOutcome outcome;
  final int durationMs;
  final String? summary;

  String formatDiagnosticLine() {
    final detail = (summary != null && summary!.trim().isNotEmpty)
        ? ' — ${summary!.trim()}'
        : '';
    return '[${source.wireValue}:$hookId] $event -> ${outcome.wireValue} '
        '(${durationMs}ms)$detail';
  }
}

/// Persisted trust decision binding a normalized workspace directory to the
/// exact SHA-256 content digest of its `.polyglot/hooks.json` file.
final class WorkspaceHookTrustEntry {
  const WorkspaceHookTrustEntry({
    required this.workspacePath,
    required this.contentSha256,
    required this.trustedAtIso,
  });

  final String workspacePath;
  final String contentSha256;
  final String trustedAtIso;

  Map<String, Object?> toJson() => <String, Object?>{
    'workspacePath': workspacePath,
    'contentSha256': contentSha256,
    'trustedAt': trustedAtIso,
  };

  static WorkspaceHookTrustEntry? tryFromJson(Map<String, Object?> json) {
    final path = (json['workspacePath'] as String?)?.trim() ?? '';
    final digest = (json['contentSha256'] as String?)?.trim() ?? '';
    final trustedAt = (json['trustedAt'] as String?)?.trim() ?? '';
    if (path.isEmpty || digest.isEmpty) return null;
    return WorkspaceHookTrustEntry(
      workspacePath: path,
      contentSha256: digest,
      trustedAtIso: trustedAt,
    );
  }
}

List<String> _readStringList(Object? raw) {
  if (raw is! List) return const <String>[];
  return List<String>.unmodifiable(
    raw
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty),
  );
}

Map<String, String> _readStringMap(Object? raw) {
  if (raw is! Map) return const <String, String>{};
  final out = <String, String>{};
  for (final entry in raw.entries) {
    final key = entry.key.toString().trim();
    if (key.isEmpty || entry.value == null) continue;
    out[key] = entry.value.toString();
  }
  return Map<String, String>.unmodifiable(out);
}
