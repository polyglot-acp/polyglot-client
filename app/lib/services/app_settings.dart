import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../agents/agent_ports.dart';
import '../infra/cu_backend_presets.dart';
import '../infra/json_store.dart';
import '../infra/process_runner.dart';
import '../session/transcript_models.dart'
    show BranchReturnPolicy, BranchTargetSpec, kMaxBroadcastTargets;
import 'command_registry.dart';

export '../session/transcript_models.dart'
    show BranchReturnPolicy, BranchTargetSpec, kMaxBroadcastTargets;

/// User interface display language preference persisted in settings.
enum LocalePreference {
  system('system'),
  en('en'),
  zhHans('zh-Hans');

  const LocalePreference(this.wireValue);
  final String wireValue;

  static LocalePreference fromWire(String? value) => switch (value) {
    'en' => LocalePreference.en,
    'zh' ||
    'zh-Hans' ||
    'zh_Hans' ||
    'zh-CN' ||
    'zh_CN' => LocalePreference.zhHans,
    _ => LocalePreference.system,
  };
}

/// Default thread targeted when summoning the Quick-Prompt floating window.
enum QuickPromptTargetMode {
  recentSession('recent_session'),
  newGeneral('new_general');

  const QuickPromptTargetMode(this.wireValue);
  final String wireValue;

  static QuickPromptTargetMode fromWire(String? value) => switch (value) {
    'new_general' => QuickPromptTargetMode.newGeneral,
    _ => QuickPromptTargetMode.recentSession,
  };
}

/// User theme preference persisted in settings.
enum ThemePreference {
  system('system'),
  light('light'),
  dark('dark');

  const ThemePreference(this.wireValue);
  final String wireValue;

  static ThemePreference fromWire(String? value) => switch (value) {
    'light' => ThemePreference.light,
    'dark' => ThemePreference.dark,
    _ => ThemePreference.system,
  };
}

/// Preset external editor commands supporting `{file}` and `{line}` templates.
enum ExternalEditorPreset {
  vscode('vscode', 'VS Code', 'code --goto "{file}:{line}"'),
  cursor('cursor', 'Cursor', 'cursor --goto "{file}:{line}"'),
  zed('zed', 'Zed', 'zed "{file}:{line}"'),
  system('system', 'System', ''),
  custom('custom', 'Custom', '');

  const ExternalEditorPreset(this.wireValue, this.label, this.defaultCommand);

  final String wireValue;
  final String label;
  final String defaultCommand;

  static ExternalEditorPreset fromWire(String? value) => switch (value) {
    'cursor' => ExternalEditorPreset.cursor,
    'zed' => ExternalEditorPreset.zed,
    'system' => ExternalEditorPreset.system,
    'custom' => ExternalEditorPreset.custom,
    _ => ExternalEditorPreset.vscode,
  };
}

/// Customizable keyboard submission behavior while the active agent turn is
/// busy (M4-I Prompt Queue & Instant Send).
enum BusySubmitBehavior {
  /// `Enter` queues the draft; `Ctrl+Enter` / `⌘+Enter` interrupts & sends now.
  enterQueuesCtrlEnterSteers(
    'queue_on_enter',
    'Enter queues · Ctrl+Enter steers',
  ),

  /// `Enter` interrupts & sends immediately; `Ctrl+Enter` / `⌘+Enter` queues.
  enterSteersCtrlEnterQueues(
    'steer_on_enter',
    'Enter steers · Ctrl+Enter queues',
  );

  const BusySubmitBehavior(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static BusySubmitBehavior fromWire(String? value) => switch (value) {
    'steer_on_enter' => BusySubmitBehavior.enterSteersCtrlEnterQueues,
    _ => BusySubmitBehavior.enterQueuesCtrlEnterSteers,
  };
}

/// Preferred icon rendering strategy for website chips (M4-I).
enum WebChipIconPreference {
  /// Prefer live fetched favicons with bundled crisp brand SVGs as frame-0 /
  /// offline fallback.
  liveFaviconFirst('live_favicon', 'Live + Bundled'),

  /// Always paint bundled crisp brand SVGs when available; use cached live
  /// favicons for all other sites.
  bundledSvgFirst('bundled_svg', 'Bundled SVGs'),

  /// Monochrome bundled SVGs or globe icon only (zero network favicon fetches).
  minimalMonochrome('monochrome', 'Monochrome');

  const WebChipIconPreference(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static WebChipIconPreference fromWire(String? value) => switch (value) {
    'bundled_svg' => WebChipIconPreference.bundledSvgFirst,
    'monochrome' => WebChipIconPreference.minimalMonochrome,
    _ => WebChipIconPreference.liveFaviconFirst,
  };
}

/// Supported desktop browsers for consented profile/bookmarks/history import
/// and CDP session attachment (M4-J).
enum BrowserImportSource {
  none('none', 'None'),
  edge('edge', 'Microsoft Edge'),
  chrome('chrome', 'Google Chrome');

  const BrowserImportSource(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static BrowserImportSource fromWire(String? value) => switch (value) {
    'edge' => BrowserImportSource.edge,
    'chrome' => BrowserImportSource.chrome,
    _ => BrowserImportSource.none,
  };
}

/// Agent Browser Use MCP backend exposed to ACP agents (M4-J).
enum BrowserMcpProvider {
  /// Zero-Node thin in-app HTTP MCP driving Polyglot's docked Browser tab.
  builtIn('built_in', 'Built-in'),

  /// Official Microsoft `@playwright/mcp` stdio server (accessibility-tree
  /// automation attached via CDP or standalone) alongside Built-in MCP.
  playwrightMcp('playwright_mcp', 'Playwright MCP'),

  /// Official Google `chrome-devtools-mcp` stdio server (`--autoConnect` for
  /// Chrome 144+ or `--browserUrl` CDP) alongside Built-in MCP.
  chromeDevToolsMcp('chrome_devtools_mcp', 'Chrome DevTools');

  const BrowserMcpProvider(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static BrowserMcpProvider fromWire(String? value) => switch (value) {
    'playwright_mcp' => BrowserMcpProvider.playwrightMcp,
    'chrome_devtools_mcp' => BrowserMcpProvider.chromeDevToolsMcp,
    _ => BrowserMcpProvider.builtIn,
  };
}

/// Approval policy governing agent-driven cross-session prompt dispatch
/// (`polyglot_send_to_session` / `POST /v1/sessions/{id}/messages`, M4.5 Phase 3).
enum CrossSessionSendPolicy {
  /// Always prompt the user before dispatching a turn to another session.
  alwaysAsk('always_ask'),

  /// Auto-allow dispatches between sessions belonging to the same logical
  /// Project; prompt for cross-project or external REST dispatches.
  sameProjectAuto('same_project_auto'),

  /// Auto-allow all cross-session dispatches (cycle and recursion depth limits
  /// remain strictly enforced).
  allowAll('allow_all');

  const CrossSessionSendPolicy(this.wireValue);
  final String wireValue;

  static CrossSessionSendPolicy fromWire(String? value) => switch (value) {
    'same_project_auto' => CrossSessionSendPolicy.sameProjectAuto,
    'allow_all' => CrossSessionSendPolicy.allowAll,
    _ => CrossSessionSendPolicy.alwaysAsk,
  };
}

/// Execution privilege tier for Cross-Platform Computer Use (M4-K).
enum ComputerUseTier {
  /// Standard user-space UIA/AX + capture + input (instant, zero UAC on Windows).
  standard('standard', 'Standard (User Apps)'),

  /// Elevated desktop parity (`uiAccess="true"` signed helper under
  /// `%ProgramFiles%\Polyglot` on Windows; full TCC + stable signing on macOS).
  elevated('elevated', 'Elevated (Admin Parity)');

  const ComputerUseTier(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static ComputerUseTier fromWire(String? value) => switch (value) {
    'elevated' => ComputerUseTier.elevated,
    _ => ComputerUseTier.standard,
  };
}

/// User-authored custom website chip preset rule persisted in `settings.json`
/// and registered into `WebChipPresetRegistry` as a first-class plugin.
///
/// A rule can either define a custom regex/template matcher (`presetId == null`)
/// or bind a self-hosted / enterprise domain pattern to a built-in preset
/// (`presetId` such as `'gitlab'`, `'github'`, `'bitbucket'`, `'codeberg'`, or
/// `'jira'`) so matching URLs inherit full native chip formatting, card theme,
/// quick actions, and live metadata enrichment.
@immutable
final class WebChipCustomRuleConfig {
  const WebChipCustomRuleConfig({
    required this.id,
    required this.name,
    required this.hostPattern,
    this.presetId,
    this.pathPattern,
    this.siteLabel,
    this.kindBadge,
    this.labelTemplate,
    this.enabled = true,
  });

  factory WebChipCustomRuleConfig.fromJson(Map<String, Object?> json) {
    final id = (json['id'] as String?)?.trim() ?? '';
    final name = (json['name'] as String?)?.trim() ?? '';
    final host = (json['hostPattern'] as String?)?.trim() ?? '';
    final rawPreset = (json['presetId'] as String?)?.trim().toLowerCase();
    final path = (json['pathPattern'] as String?)?.trim();
    final site = (json['siteLabel'] as String?)?.trim();
    final badge = (json['kindBadge'] as String?)?.trim();
    final template = (json['labelTemplate'] as String?)?.trim();
    return WebChipCustomRuleConfig(
      id: id.isEmpty ? 'custom-${host.hashCode.abs()}' : id,
      name: name.isEmpty ? host : name,
      hostPattern: host,
      presetId: rawPreset != null && rawPreset.isNotEmpty ? rawPreset : null,
      pathPattern: path != null && path.isNotEmpty ? path : null,
      siteLabel: site != null && site.isNotEmpty ? site : null,
      kindBadge: badge != null && badge.isNotEmpty ? badge : null,
      labelTemplate: template != null && template.isNotEmpty ? template : null,
      enabled: json['enabled'] is bool ? json['enabled']! as bool : true,
    );
  }

  final String id;
  final String name;
  final String hostPattern;

  /// Optional built-in preset plugin ID (`'gitlab'`, `'github'`, `'bitbucket'`,
  /// `'codeberg'`, `'jira'`) that this host pattern aliases to.
  final String? presetId;
  final String? pathPattern;
  final String? siteLabel;
  final String? kindBadge;
  final String? labelTemplate;
  final bool enabled;

  /// Whether this rule aliases a self-hosted/custom domain to a built-in preset.
  bool get isPresetAlias => presetId != null && presetId!.isNotEmpty;

  /// Normalizes a hostname for case-insensitive comparison, stripping trailing
  /// dots and leading `www.` on 3+ label domains.
  static String normalizeHost(String rawHost) {
    var h = rawHost.trim().toLowerCase();
    while (h.endsWith('.')) {
      h = h.substring(0, h.length - 1);
    }
    if (h.startsWith('www.') && h.split('.').length >= 3) {
      h = h.substring(4);
    }
    return h;
  }

  /// Normalizes a user-entered host pattern or pasted URL into a canonical
  /// `host` or `host:port` pattern (preserving wildcard `*` / `*.` syntax).
  static String normalizeHostPattern(String rawPattern) {
    var value = rawPattern.trim().toLowerCase();
    if (value.isEmpty) return '';
    String? scheme;
    if (value.startsWith('https://')) {
      scheme = 'https';
      value = value.substring(8);
    } else if (value.startsWith('http://')) {
      scheme = 'http';
      value = value.substring(7);
    }
    final authority = value.split(RegExp(r'[/?#]')).first;
    final atIdx = authority.lastIndexOf('@');
    var hostPort = atIdx >= 0 ? authority.substring(atIdx + 1) : authority;

    String? portStr;
    final portMatch = RegExp(r':(\d+)$').firstMatch(hostPort);
    if (portMatch != null) {
      final parsedPort = int.tryParse(portMatch.group(1)!);
      hostPort = hostPort.substring(0, portMatch.start);
      if (parsedPort != null && parsedPort > 0 && parsedPort <= 65535) {
        final isDefaultPort =
            (scheme == 'https' && parsedPort == 443) ||
            (scheme == 'http' && parsedPort == 80);
        if (!isDefaultPort) {
          portStr = '$parsedPort';
        }
      }
    }

    while (hostPort.endsWith('.')) {
      hostPort = hostPort.substring(0, hostPort.length - 1);
    }
    if (!hostPort.startsWith('*.') &&
        hostPort.startsWith('www.') &&
        hostPort.split('.').length >= 3) {
      hostPort = hostPort.substring(4);
    }
    if (hostPort.isEmpty) return '';
    return portStr != null ? '$hostPort:$portStr' : hostPort;
  }

  /// Returns whether [rawHost] (and optional [port]) matches [rawPattern].
  static bool matchesHostPattern(
    String rawHost,
    String rawPattern, {
    int? port,
  }) {
    final normalizedHost = normalizeHost(rawHost);
    if (normalizedHost.isEmpty) return false;
    final pattern = normalizeHostPattern(rawPattern);
    if (pattern.isEmpty) return false;

    String patternHost = pattern;
    int? patternPort;
    final portMatch = RegExp(r':(\d+)$').firstMatch(pattern);
    if (portMatch != null) {
      patternPort = int.tryParse(portMatch.group(1)!);
      patternHost = pattern.substring(0, portMatch.start);
    }
    if (patternPort != null && port != patternPort) {
      return false;
    }
    if (patternHost.isEmpty) return false;
    if (patternHost.startsWith('*.')) {
      final suffix = patternHost.substring(2);
      return normalizedHost == suffix || normalizedHost.endsWith('.$suffix');
    }
    if (patternHost.contains('*')) {
      final escaped = RegExp.escape(patternHost).replaceAll(r'\*', '.*');
      return RegExp('^$escaped\$').hasMatch(normalizedHost);
    }
    return normalizedHost == patternHost ||
        normalizedHost.endsWith('.$patternHost');
  }

  /// Returns `true` when this rule is enabled and [uri] matches [hostPattern].
  bool matchesUri(Uri uri) {
    if (!enabled) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;
    if (uri.host.trim().isEmpty) return false;
    return matchesHostPattern(uri.host, hostPattern, port: uri.port);
  }

  WebChipCustomRuleConfig copyWith({
    String? name,
    String? hostPattern,
    String? presetId,
    bool clearPresetId = false,
    String? pathPattern,
    bool clearPathPattern = false,
    String? siteLabel,
    bool clearSiteLabel = false,
    String? kindBadge,
    bool clearKindBadge = false,
    String? labelTemplate,
    bool clearLabelTemplate = false,
    bool? enabled,
  }) => WebChipCustomRuleConfig(
    id: id,
    name: name ?? this.name,
    hostPattern: hostPattern ?? this.hostPattern,
    presetId: clearPresetId ? null : (presetId ?? this.presetId),
    pathPattern: clearPathPattern ? null : (pathPattern ?? this.pathPattern),
    siteLabel: clearSiteLabel ? null : (siteLabel ?? this.siteLabel),
    kindBadge: clearKindBadge ? null : (kindBadge ?? this.kindBadge),
    labelTemplate: clearLabelTemplate
        ? null
        : (labelTemplate ?? this.labelTemplate),
    enabled: enabled ?? this.enabled,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'hostPattern': hostPattern,
    'presetId': ?presetId,
    'pathPattern': ?pathPattern,
    'siteLabel': ?siteLabel,
    'kindBadge': ?kindBadge,
    'labelTemplate': ?labelTemplate,
    'enabled': enabled,
  };

  @override
  bool operator ==(Object other) =>
      other is WebChipCustomRuleConfig &&
      other.id == id &&
      other.name == name &&
      other.hostPattern == hostPattern &&
      other.presetId == presetId &&
      other.pathPattern == pathPattern &&
      other.siteLabel == siteLabel &&
      other.kindBadge == kindBadge &&
      other.labelTemplate == labelTemplate &&
      other.enabled == enabled;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    hostPattern,
    presetId,
    pathPattern,
    siteLabel,
    kindBadge,
    labelTemplate,
    enabled,
  );
}

/// Immutable user settings persisted locally as JSON.
/// Backward-compatible alias for [ProjectRecord].
typedef ProjectFolder = ProjectRecord;

/// A logical project shown in Polyglot's sidebar `Projects` section and managed
/// via both the UI and Polyglot's Local Control API.
///
/// Decoupled from concrete execution workspaces: a single [ProjectRecord] owns
/// its primary [rootPath], automatically aggregates any Git worktrees sharing
/// [gitCommonDir], and may also hold explicit [extraWorkspacePaths].
final class ProjectRecord {
  const ProjectRecord({
    required this.id,
    required String path,
    this.name,
    this.gitCommonDir,
    this.extraWorkspacePaths = const <String>[],
    this.pinned = false,
    this.createdAtMs = 0,
  }) : rootPath = path;

  factory ProjectRecord.fromJson(Map<String, Object?> json) {
    final rawPath = json['rootPath'] ?? json['path'];
    final normalizedPath = rawPath is String && rawPath.trim().isNotEmpty
        ? p.normalize(rawPath.trim())
        : '';
    final rawId = json['id'];
    final id = rawId is String && rawId.trim().isNotEmpty
        ? rawId.trim()
        : normalizedPath;
    final rawName = json['name'];
    final name = rawName is String && rawName.trim().isNotEmpty
        ? rawName.trim()
        : null;
    final rawGitCommon = json['gitCommonDir'];
    final gitCommonDir =
        rawGitCommon is String && rawGitCommon.trim().isNotEmpty
        ? p.normalize(rawGitCommon.trim())
        : null;
    final extras = <String>[];
    final seenExtras = <String>{};
    final rawExtras = json['extraWorkspacePaths'];
    if (rawExtras is List<Object?>) {
      for (final item in rawExtras) {
        if (item is! String) continue;
        final trimmed = item.trim();
        if (trimmed.isEmpty) continue;
        final norm = p.normalize(trimmed);
        if (norm.toLowerCase() == normalizedPath.toLowerCase()) continue;
        if (seenExtras.add(norm.toLowerCase())) {
          extras.add(norm);
        }
      }
    }
    final rawPinned = json['pinned'];
    final rawCreated = json['createdAtMs'];
    return ProjectRecord(
      id: id,
      path: normalizedPath,
      name: name,
      gitCommonDir: gitCommonDir,
      extraWorkspacePaths: List<String>.unmodifiable(extras),
      pinned: rawPinned is bool ? rawPinned : false,
      createdAtMs: rawCreated is num ? rawCreated.toInt() : 0,
    );
  }

  /// Stable identifier for this logical project.
  final String id;

  /// Normalized absolute path to the project's primary root directory on disk.
  final String rootPath;

  /// Alias of [rootPath] kept for backward compatibility.
  String get path => rootPath;

  /// Optional custom display name overriding the root directory basename.
  final String? name;

  /// Canonical Git common directory (`.git`) when this project is backed by a
  /// Git repository; used to automatically group all linked Git worktrees.
  final String? gitCommonDir;

  /// Additional explicitly linked workspace/worktree directories belonging to
  /// this logical project.
  final List<String> extraWorkspacePaths;

  /// Whether this project is pinned to the top of the `Projects` list.
  final bool pinned;

  /// Creation timestamp in milliseconds since Unix epoch.
  final int createdAtMs;

  /// Whether this project is backed by a detected Git repository.
  bool get isGitRepo => gitCommonDir != null && gitCommonDir!.isNotEmpty;

  /// User-visible label: custom [name] when set, otherwise the root basename.
  String get displayName {
    final custom = name?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    final normalized = p.normalize(rootPath);
    final base = p.basename(normalized);
    return base.isNotEmpty ? base : normalized;
  }

  ProjectRecord copyWith({
    String? id,
    String? path,
    String? rootPath,
    String? name,
    bool clearName = false,
    String? gitCommonDir,
    bool clearGitCommonDir = false,
    List<String>? extraWorkspacePaths,
    bool? pinned,
    int? createdAtMs,
  }) => ProjectRecord(
    id: id ?? this.id,
    path: rootPath ?? path ?? this.rootPath,
    name: clearName ? null : (name ?? this.name),
    gitCommonDir: clearGitCommonDir
        ? null
        : (gitCommonDir ?? this.gitCommonDir),
    extraWorkspacePaths: extraWorkspacePaths ?? this.extraWorkspacePaths,
    pinned: pinned ?? this.pinned,
    createdAtMs: createdAtMs ?? this.createdAtMs,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'rootPath': rootPath,
    'path': rootPath,
    'name': ?name,
    'gitCommonDir': ?gitCommonDir,
    if (extraWorkspacePaths.isNotEmpty)
      'extraWorkspacePaths': extraWorkspacePaths,
    'pinned': pinned,
    'createdAtMs': createdAtMs,
  };
}

/// Persisted provider + concrete model + reasoning effort target slot used by
/// Composer Broadcast and inline Composer Fork (ADR 0007 v2 #5a, #9).
@immutable
final class BroadcastTargetSlot {
  const BroadcastTargetSlot({
    required this.agentId,
    this.modelId,
    this.modelName,
    this.thoughtLevel,
  });

  factory BroadcastTargetSlot.fromJson(Map<String, Object?> json) {
    final rawAgent = (json['agentId'] ?? json['agentProfileId']) as String?;
    final agentId = rawAgent?.trim() ?? '';
    final modelId = (json['modelId'] as String?)?.trim();
    final modelName = (json['modelName'] as String?)?.trim();
    final thoughtLevel = (json['thoughtLevel'] as String?)?.trim();
    return BroadcastTargetSlot(
      agentId: agentId,
      modelId: modelId != null && modelId.isNotEmpty ? modelId : null,
      modelName: modelName != null && modelName.isNotEmpty ? modelName : null,
      thoughtLevel: thoughtLevel != null && thoughtLevel.isNotEmpty
          ? thoughtLevel
          : null,
    );
  }

  final String agentId;
  final String? modelId;
  final String? modelName;
  final String? thoughtLevel;

  /// Converts this persisted slot into a wire [BranchTargetSpec], forwarding
  /// `model` and `thought_level` in `configOverrides`.
  BranchTargetSpec toBranchTargetSpec({
    String? title,
    String? worktreePath,
    bool bypassPermissions = false,
  }) {
    final overrides = <String, String>{
      if (modelId != null && modelId!.trim().isNotEmpty)
        'model': modelId!.trim(),
      if (thoughtLevel != null && thoughtLevel!.trim().isNotEmpty)
        'thought_level': thoughtLevel!.trim(),
    };
    final effectiveTitle = (title != null && title.trim().isNotEmpty)
        ? title.trim()
        : (modelName != null && modelName!.trim().isNotEmpty
              ? modelName!.trim()
              : null);
    return BranchTargetSpec(
      agentProfileId: agentId.trim(),
      title: effectiveTitle,
      worktreePath: worktreePath,
      bypassPermissions: bypassPermissions,
      configOverrides: overrides.isNotEmpty ? overrides : null,
    );
  }

  BroadcastTargetSlot copyWith({
    String? agentId,
    String? modelId,
    bool clearModelId = false,
    String? modelName,
    bool clearModelName = false,
    String? thoughtLevel,
    bool clearThoughtLevel = false,
  }) => BroadcastTargetSlot(
    agentId: agentId ?? this.agentId,
    modelId: clearModelId ? null : (modelId ?? this.modelId),
    modelName: clearModelName ? null : (modelName ?? this.modelName),
    thoughtLevel: clearThoughtLevel
        ? null
        : (thoughtLevel ?? this.thoughtLevel),
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'agentId': agentId,
    if (modelId != null && modelId!.isNotEmpty) 'modelId': modelId,
    if (modelName != null && modelName!.isNotEmpty) 'modelName': modelName,
    if (thoughtLevel != null && thoughtLevel!.isNotEmpty)
      'thoughtLevel': thoughtLevel,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BroadcastTargetSlot &&
          agentId == other.agentId &&
          modelId == other.modelId &&
          modelName == other.modelName &&
          thoughtLevel == other.thoughtLevel;

  @override
  int get hashCode => Object.hash(agentId, modelId, modelName, thoughtLevel);
}

/// Per-model auto-compaction ceiling policy (`ADR 0004`, `ADR 0009`).
///
/// Keyed in [AppSettings.modelCompactionPolicies] by canonical `agentId::modelId`
/// (with optional `agentId` fallback) so 1M-context models and 200k-context
/// models maintain independent compaction budgets.
final class ModelCompactionPolicy {
  const ModelCompactionPolicy({
    this.enabled = false,
    this.budgetTokens,
    this.budgetPercent,
    this.forwardNativeEnv = true,
  });

  factory ModelCompactionPolicy.fromJson(Map<String, Object?> json) =>
      ModelCompactionPolicy(
        enabled: json['enabled'] == true,
        budgetTokens: json['budgetTokens'] is num
            ? (json['budgetTokens']! as num).round()
            : null,
        budgetPercent: json['budgetPercent'] is num
            ? (json['budgetPercent']! as num).round().clamp(1, 99)
            : null,
        forwardNativeEnv: json['forwardNativeEnv'] is bool
            ? json['forwardNativeEnv']! as bool
            : true,
      );

  static const ModelCompactionPolicy nativeDefault = ModelCompactionPolicy();

  final bool enabled;
  final int? budgetTokens;
  final int? budgetPercent;
  final bool forwardNativeEnv;

  bool get isNativeDefault =>
      !enabled && budgetTokens == null && budgetPercent == null;

  bool get hasConfiguredBudget =>
      (budgetTokens != null && budgetTokens! > 0) ||
      (budgetPercent != null && budgetPercent! >= 1 && budgetPercent! <= 99);

  ModelCompactionPolicy copyWith({
    bool? enabled,
    int? budgetTokens,
    bool clearBudgetTokens = false,
    int? budgetPercent,
    bool clearBudgetPercent = false,
    bool? forwardNativeEnv,
  }) => ModelCompactionPolicy(
    enabled: enabled ?? this.enabled,
    budgetTokens: clearBudgetTokens
        ? null
        : (budgetTokens ?? this.budgetTokens),
    budgetPercent: clearBudgetPercent
        ? null
        : (budgetPercent ?? this.budgetPercent),
    forwardNativeEnv: forwardNativeEnv ?? this.forwardNativeEnv,
  );

  /// Parses flexible custom user budget strings such as `"25%"`, `"180k"`,
  /// `"0.5m"`, `"256,000"`, or `"200000"`. Returns `null` when invalid.
  static ({int? tokens, int? percent})? parseCustomBudget(String raw) {
    final trimmed = raw.trim().replaceAll(',', '').replaceAll('_', '');
    if (trimmed.isEmpty) return null;
    if (trimmed.endsWith('%')) {
      final numPart = trimmed.substring(0, trimmed.length - 1).trim();
      final parsed = double.tryParse(numPart);
      if (parsed == null || parsed.isNaN || !parsed.isFinite) return null;
      final pct = parsed.round();
      if (pct < 5 || pct > 99) return null;
      return (tokens: null, percent: pct);
    }
    final lower = trimmed.toLowerCase();
    var multiplier = 1.0;
    var numPart = lower;
    if (lower.endsWith('k')) {
      multiplier = 1000.0;
      numPart = lower.substring(0, lower.length - 1).trim();
    } else if (lower.endsWith('m')) {
      multiplier = 1000000.0;
      numPart = lower.substring(0, lower.length - 1).trim();
    }
    final parsed = double.tryParse(numPart);
    if (parsed == null || parsed.isNaN || !parsed.isFinite || parsed <= 0) {
      return null;
    }
    final tokens = (parsed * multiplier).round();
    if (tokens < 4000 || tokens > 10000000) return null;
    return (tokens: tokens, percent: null);
  }

  /// Wire payload consumed by Rust `acpd-core` (`ADR 0004`).
  ///
  /// When [enabled] is `false` (Native default), omits budget limits and
  /// disables native env forwarding so the provider uses its own ceiling.
  Map<String, Object?> toCompactionPolicyJson() => <String, Object?>{
    'postTurnAutoCompact': enabled,
    if (enabled && budgetTokens != null && budgetTokens! > 0)
      'budgetTokens': budgetTokens,
    if (enabled &&
        budgetPercent != null &&
        budgetPercent! >= 1 &&
        budgetPercent! <= 99)
      'budgetPercent': budgetPercent,
    'forwardNativeEnv': enabled && forwardNativeEnv,
  };

  Map<String, Object?> toJson() => <String, Object?>{
    'enabled': enabled,
    if (budgetTokens != null) 'budgetTokens': budgetTokens,
    if (budgetPercent != null) 'budgetPercent': budgetPercent,
    'forwardNativeEnv': forwardNativeEnv,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ModelCompactionPolicy &&
          enabled == other.enabled &&
          budgetTokens == other.budgetTokens &&
          budgetPercent == other.budgetPercent &&
          forwardNativeEnv == other.forwardNativeEnv;

  @override
  int get hashCode =>
      Object.hash(enabled, budgetTokens, budgetPercent, forwardNativeEnv);
}

final class AppSettings implements AgentSettingsSnapshot {
  const AppSettings({
    this.agentExecutablePaths = const {},
    this.defaultWorkspace,
    this.accentColorId = defaultAccentColorId,
    this.themePreference = ThemePreference.system,
    this.recentWorkspaces = const [],
    this.projectFolders = const [],
    this.localApiEnabled = true,
    this.crossSessionSendEnabled = true,
    this.crossSessionSendPolicy = CrossSessionSendPolicy.alwaysAsk,
    this.crossSessionMaxDepth = defaultCrossSessionMaxDepth,
    this.broadcastSingleRoundDefault = true,
    this.defaultBranchReturnPolicy = BranchReturnPolicy.direct,
    this.agentAutonomousBranchingEnabled = true,
    this.enableRecentSessionDigestHook = true,
    this.savedBroadcastTargets = const [],
    this.branchBypassConsentDismissed = false,
    this.hubRelayEnabled = false,
    this.hubRelayUrl = '',
    this.hubRelayToken = '',
    this.hubRelayDeviceId = '',
    this.hubRelayDeviceName = '',
    this.hubRelayNodeId = '',
    this.hubRelayShareLocalNode = true,
    this.irohRelayUrl = '',
    this.hasCompletedFirstRun = false,
    this.preferredModelId,
    this.preferredThoughtLevel,
    this.preferredModeId,
    this.preferredModelByAgent = const {},
    this.preferredThoughtLevelByAgent = const {},
    this.preferredModeByAgent = const {},
    this.glowEffectsEnabled = true,
    this.fileIconThemeId = defaultFileIconThemeId,
    this.atmospherePluginId = defaultAtmospherePluginId,
    this.atmospherePluginOptions = const {},
    this.sidebarWidth = defaultSidebarWidth,
    this.contextPanelWidth = defaultContextPanelWidth,
    this.defaultAgentId = defaultAgentIdFallback,
    this.developerDiagnosticsEnabled = false,
    this.preferredReviewAgentId,
    this.preferredReviewModelId,
    this.preferredReviewThoughtLevel,
    this.preferredReviewModeId = 'read-only',
    this.preferredReviewIncludeSummary = true,
    this.preferredReviewIncludeDiffs = true,
    this.preferredReviewIncludeTerminal = false,
    this.preferredReviewPrompt,
    this.openFileLinksInPreview = true,
    this.defaultMarkdownPreviewPluginId = 'markdown',
    this.externalEditorPreset = ExternalEditorPreset.vscode,
    this.externalEditorCustomCommand,
    this.showImageThumbnails = true,
    this.showChainOfThought = true,
    this.disabledSkillSources = const [],
    this.syncHubSkillsToProviders = false,
    this.localePreference = LocalePreference.system,
    this.customShortcuts = const {},
    this.quickPromptEnabled = true,
    this.quickPromptHotkey = DefaultShortcuts.quickPrompt,
    this.quickPromptTargetMode = QuickPromptTargetMode.recentSession,
    this.busySubmitBehavior = BusySubmitBehavior.enterQueuesCtrlEnterSteers,
    this.persistPromptQueue = false,
    this.webChipPresetsEnabled = true,
    this.webChipIconPreference = WebChipIconPreference.liveFaviconFirst,
    this.disabledWebChipPlugins = const [],
    this.customWebChipRules = const [],
    this.interactiveWebChipsEnabled = true,
    this.webChipLiveFetchEnabled = true,
    this.webChipUseLocalGhCli = true,
    this.builtInBrowserEnabled = true,
    this.openWebLinksInBuiltInBrowser = false,
    this.browserImportConsentGranted = false,
    this.preferredBrowserImportSource = BrowserImportSource.edge,
    this.preferredBrowserProfileDir,
    this.cdpAttachEnabled = false,
    this.cdpEndpointUrl = defaultCdpEndpointUrl,
    this.browserMcpEnabled = true,
    this.browserMcpProvider = BrowserMcpProvider.builtIn,
    this.chromeDevToolsAutoConnect = false,
    this.builtInBrowserCdpPort = defaultBuiltInBrowserCdpPort,
    this.browserBlockedDomains = const [],
    AppProxyMode? proxyMode,
    bool proxyEnabled = false,
    this.proxyUrl = '',
    this.proxyApplyToBuiltInBrowser = true,
    this.builtInBrowserProxyBypassDomains = const [],
    this.agyUseCustomApi = false,
    this.agyApiKey = '',
    this.agyBaseUrl = '',
    this.petEnabled = false,
    this.petGodotPath = '',
    this.petRuntimePath = '',
    this.petPackPath = '',
    this.petPreset = 'balanced',
    this.petHudAnchor = '',
    this.petHudScriptPath = '',
    this.petSleepMinutes = defaultPetSleepMinutes,
    this.petWindowX,
    this.petWindowY,
    this.petScale = 1.0,
    this.petAlwaysOnTop = true,
    this.petAudioEnabled = false,
    this.petAudioVolume = 0.6,
    this.petAudioMuteWhenFocused = true,
    this.petRecentPacks = const <String>[],
    this.computerUseEnabled = false,
    this.computerUseTier = ComputerUseTier.standard,
    this.computerUseBackend = ComputerUseBackendId.auto,
    this.computerUseCustomCommand = '',
    this.computerUseCustomArgs = '',
    this.computerUseCuaMode = CuaConnectionMode.sandbox,
    this.computerUseCuaSandboxName = '',
    this.computerUseCuaDirectUrl = '',
    this.computerUseCuaDirectTarget = '',
    this.computerUseCuaDirectToken = '',
    this.computerUseRequireApproval = true,
    this.computerUsePauseOnMouseMove = true,
    this.computerUseMcpEnabled = true,
    this.computerUseBlockedApps = defaultComputerUseBlockedApps,
    this.showTelemetryStatusBar = true,
    this.modelCompactionPolicies = const <String, ModelCompactionPolicy>{},
  }) : proxyMode =
           proxyMode ??
           (proxyEnabled ? AppProxyMode.custom : AppProxyMode.inherit);

  static const String defaultAccentColorId = 'supernova';
  static const String defaultFileIconThemeId = 'catppuccin';
  static const String defaultAtmospherePluginId = 'kepler-orbital';
  static const String defaultAgentIdFallback = 'agy';
  static const int defaultPetSleepMinutes = 10;
  static const double defaultSidebarWidth = 236;
  static const double defaultContextPanelWidth = 420;
  static const String defaultCdpEndpointUrl = 'http://127.0.0.1:9222';
  static const int defaultBuiltInBrowserCdpPort = 9223;
  static const List<String> defaultComputerUseBlockedApps = <String>[
    '1Password',
    'Bitwarden',
    'KeePass',
    'Keychain Access',
    'Credential Manager',
  ];

  factory AppSettings.fromJson(Map<String, Object?> json) {
    final execPaths = <String, String>{};
    final rawExec = json['agentExecutablePaths'];
    if (rawExec is Map<Object?, Object?>) {
      for (final MapEntry(:key, :value) in rawExec.entries) {
        if (key is String && value is String && value.trim().isNotEmpty) {
          execPaths[key] = value.trim();
        }
      }
    }

    final rawRecents = json['recentWorkspaces'];
    final recents = rawRecents is List<Object?>
        ? rawRecents
              .whereType<String>()
              .map((item) => item.trim())
              .where((item) => item.isNotEmpty)
              .toList(growable: false)
        : const <String>[];

    final parsedProjects = <ProjectRecord>[];
    final seenProjectPaths = <String>{};
    final rawProjects = json['projects'] ?? json['projectFolders'];
    if (rawProjects is List<Object?>) {
      for (final item in rawProjects) {
        if (item is! Map<Object?, Object?>) continue;
        final folder = ProjectRecord.fromJson(item.cast<String, Object?>());
        if (folder.rootPath.isEmpty) continue;
        final dedupKey = folder.rootPath.toLowerCase();
        if (!seenProjectPaths.add(dedupKey)) continue;
        parsedProjects.add(folder);
      }
    }
    final rawLocalApiEnabled = json['localApiEnabled'];
    final rawCrossSessionSendEnabled = json['crossSessionSendEnabled'];
    final rawCrossSessionSendPolicy = json['crossSessionSendPolicy'];
    final rawCrossSessionMaxDepth = json['crossSessionMaxDepth'];
    final rawBroadcastSingleRoundDefault = json['broadcastSingleRoundDefault'];
    final rawDefaultBranchReturnPolicy = json['defaultBranchReturnPolicy'];
    final rawAgentAutonomousBranchingEnabled =
        json['agentAutonomousBranchingEnabled'];
    final rawEnableRecentSessionDigestHook =
        json['enableRecentSessionDigestHook'];
    final rawSavedBroadcastTargets = json['savedBroadcastTargets'];
    final parsedBroadcastTargets = rawSavedBroadcastTargets is List<Object?>
        ? rawSavedBroadcastTargets
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => BroadcastTargetSlot.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .where((slot) => slot.agentId.isNotEmpty)
              .take(kMaxBroadcastTargets)
              .toList(growable: false)
        : const <BroadcastTargetSlot>[];
    final rawBranchBypassConsentDismissed =
        json['branchBypassConsentDismissed'];
    final rawHubRelayEnabled = json['hubRelayEnabled'];
    final rawHubRelayUrl = json['hubRelayUrl'];
    final rawHubRelayToken = json['hubRelayToken'];
    final rawHubRelayDeviceId = json['hubRelayDeviceId'];
    final rawHubRelayDeviceName = json['hubRelayDeviceName'];
    final rawHubRelayNodeId = json['hubRelayNodeId'];
    final rawHubRelayShareLocalNode = json['hubRelayShareLocalNode'];
    final rawIrohRelayUrl = json['irohRelayUrl'];

    final defaultWs = json['defaultWorkspace'];
    final accent = json['accentColorId'];
    final theme = json['themePreference'];
    final firstRun = json['hasCompletedFirstRun'];
    Map<String, String> parseStringMap(Object? raw) {
      if (raw is! Map<Object?, Object?>) return const {};
      final out = <String, String>{};
      for (final MapEntry(:key, :value) in raw.entries) {
        if (key is String &&
            key.trim().isNotEmpty &&
            value is String &&
            value.trim().isNotEmpty) {
          out[key.trim()] = value.trim();
        }
      }
      return Map<String, String>.unmodifiable(out);
    }

    final prefModel = json['preferredModelId'];
    final prefThought = json['preferredThoughtLevel'];
    final prefMode = json['preferredModeId'];
    final prefModelByAgent = parseStringMap(json['preferredModelByAgent']);
    final prefThoughtByAgent = parseStringMap(
      json['preferredThoughtLevelByAgent'],
    );
    final prefModeByAgent = parseStringMap(json['preferredModeByAgent']);
    final glowEnabled = json['glowEffectsEnabled'];
    final iconTheme = json['fileIconThemeId'];
    final atmospherePlugin = json['atmospherePluginId'];
    final atmosphereOptions = parseStringMap(json['atmospherePluginOptions']);
    final rawSidebarWidth = json['sidebarWidth'];
    final rawContextWidth = json['contextPanelWidth'];
    final defaultAgent = json['defaultAgentId'];
    final devDiag = json['developerDiagnosticsEnabled'];
    final revAgent = json['preferredReviewAgentId'];
    final revModel = json['preferredReviewModelId'];
    final revThought = json['preferredReviewThoughtLevel'];
    final revMode = json['preferredReviewModeId'];
    final revSummary = json['preferredReviewIncludeSummary'];
    final revDiffs = json['preferredReviewIncludeDiffs'];
    final revTerm = json['preferredReviewIncludeTerminal'];
    final revPrompt = json['preferredReviewPrompt'];
    final openInPreview = json['openFileLinksInPreview'];
    final mdPluginId = json['defaultMarkdownPreviewPluginId'];
    final extPreset = json['externalEditorPreset'];
    final extCustomCmd = json['externalEditorCustomCommand'];
    final showThumbnails = json['showImageThumbnails'];
    final showCot = json['showChainOfThought'];
    final rawLocale = json['localePreference'];
    final rawQuickPromptEnabled = json['quickPromptEnabled'];
    final rawQuickPromptHotkey = json['quickPromptHotkey'];
    final rawQuickPromptTarget = json['quickPromptTargetMode'];

    final parsedCustomShortcuts = <String, ShortcutDescriptor?>{};
    final rawCustomShortcuts = json['customShortcuts'];
    if (rawCustomShortcuts is Map<Object?, Object?>) {
      for (final MapEntry(:key, :value) in rawCustomShortcuts.entries) {
        if (key is! String || key.trim().isEmpty) continue;
        if (value == null) {
          parsedCustomShortcuts[key.trim()] = null;
        } else {
          final desc = ShortcutDescriptor.fromJson(value);
          if (desc != null) {
            parsedCustomShortcuts[key.trim()] = desc;
          }
        }
      }
    }

    return AppSettings(
      agentExecutablePaths: Map<String, String>.unmodifiable(execPaths),
      defaultWorkspace: defaultWs is String && defaultWs.trim().isNotEmpty
          ? defaultWs.trim()
          : null,
      accentColorId: accent is String && accent.trim().isNotEmpty
          ? accent.trim()
          : defaultAccentColorId,
      themePreference: ThemePreference.fromWire(theme is String ? theme : null),
      recentWorkspaces: List<String>.unmodifiable(recents),
      projectFolders: List<ProjectFolder>.unmodifiable(parsedProjects),
      localApiEnabled: rawLocalApiEnabled is bool ? rawLocalApiEnabled : true,
      crossSessionSendEnabled: rawCrossSessionSendEnabled is bool
          ? rawCrossSessionSendEnabled
          : true,
      crossSessionSendPolicy: CrossSessionSendPolicy.fromWire(
        rawCrossSessionSendPolicy is String ? rawCrossSessionSendPolicy : null,
      ),
      crossSessionMaxDepth: rawCrossSessionMaxDepth is num
          ? rawCrossSessionMaxDepth.toInt().clamp(1, maxCrossSessionMaxDepth)
          : defaultCrossSessionMaxDepth,
      broadcastSingleRoundDefault: rawBroadcastSingleRoundDefault is bool
          ? rawBroadcastSingleRoundDefault
          : true,
      defaultBranchReturnPolicy: BranchReturnPolicy.fromWire(
        rawDefaultBranchReturnPolicy is String
            ? rawDefaultBranchReturnPolicy
            : null,
        fallback: BranchReturnPolicy.direct,
      ),
      agentAutonomousBranchingEnabled:
          rawAgentAutonomousBranchingEnabled is bool
          ? rawAgentAutonomousBranchingEnabled
          : true,
      enableRecentSessionDigestHook:
          rawEnableRecentSessionDigestHook is bool
          ? rawEnableRecentSessionDigestHook
          : true,
      savedBroadcastTargets: List<BroadcastTargetSlot>.unmodifiable(
        parsedBroadcastTargets,
      ),
      branchBypassConsentDismissed: rawBranchBypassConsentDismissed is bool
          ? rawBranchBypassConsentDismissed
          : false,
      hubRelayEnabled: rawHubRelayEnabled is bool ? rawHubRelayEnabled : false,
      hubRelayUrl: rawHubRelayUrl is String ? rawHubRelayUrl.trim() : '',
      hubRelayToken: rawHubRelayToken is String ? rawHubRelayToken.trim() : '',
      hubRelayDeviceId: rawHubRelayDeviceId is String
          ? rawHubRelayDeviceId.trim()
          : '',
      hubRelayDeviceName: rawHubRelayDeviceName is String
          ? rawHubRelayDeviceName.trim()
          : '',
      hubRelayNodeId: rawHubRelayNodeId is String
          ? rawHubRelayNodeId.trim()
          : '',
      hubRelayShareLocalNode: rawHubRelayShareLocalNode is bool
          ? rawHubRelayShareLocalNode
          : true,
      irohRelayUrl: rawIrohRelayUrl is String
          ? (tryNormalizeIrohRelayUrl(rawIrohRelayUrl) ?? '')
          : '',
      hasCompletedFirstRun: firstRun is bool ? firstRun : false,
      preferredModelId: prefModel is String && prefModel.trim().isNotEmpty
          ? prefModel.trim()
          : null,
      preferredThoughtLevel:
          prefThought is String && prefThought.trim().isNotEmpty
          ? prefThought.trim()
          : null,
      preferredModeId: prefMode is String && prefMode.trim().isNotEmpty
          ? prefMode.trim()
          : null,
      preferredModelByAgent: prefModelByAgent,
      preferredThoughtLevelByAgent: prefThoughtByAgent,
      preferredModeByAgent: prefModeByAgent,
      glowEffectsEnabled: glowEnabled is bool ? glowEnabled : true,
      fileIconThemeId: iconTheme is String && iconTheme.trim().isNotEmpty
          ? iconTheme.trim()
          : defaultFileIconThemeId,
      atmospherePluginId:
          atmospherePlugin is String && atmospherePlugin.trim().isNotEmpty
          ? atmospherePlugin.trim()
          : defaultAtmospherePluginId,
      atmospherePluginOptions: atmosphereOptions,
      sidebarWidth: rawSidebarWidth is num
          ? rawSidebarWidth.toDouble().clamp(180.0, 420.0)
          : defaultSidebarWidth,
      contextPanelWidth: rawContextWidth is num
          ? rawContextWidth.toDouble().clamp(280.0, 1200.0)
          : defaultContextPanelWidth,
      defaultAgentId: defaultAgent is String && defaultAgent.trim().isNotEmpty
          ? defaultAgent.trim()
          : defaultAgentIdFallback,
      developerDiagnosticsEnabled: devDiag is bool ? devDiag : false,
      preferredReviewAgentId: revAgent is String && revAgent.trim().isNotEmpty
          ? revAgent.trim()
          : null,
      preferredReviewModelId: revModel is String && revModel.trim().isNotEmpty
          ? revModel.trim()
          : null,
      preferredReviewThoughtLevel:
          revThought is String && revThought.trim().isNotEmpty
          ? revThought.trim()
          : null,
      preferredReviewModeId: revMode is String && revMode.trim().isNotEmpty
          ? revMode.trim()
          : 'read-only',
      preferredReviewIncludeSummary: revSummary is bool ? revSummary : true,
      preferredReviewIncludeDiffs: revDiffs is bool ? revDiffs : true,
      preferredReviewIncludeTerminal: revTerm is bool ? revTerm : false,
      preferredReviewPrompt: revPrompt is String && revPrompt.trim().isNotEmpty
          ? revPrompt.trim()
          : null,
      openFileLinksInPreview: openInPreview is bool ? openInPreview : true,
      defaultMarkdownPreviewPluginId:
          mdPluginId is String && mdPluginId.trim().isNotEmpty
          ? mdPluginId.trim()
          : 'markdown',
      externalEditorPreset: ExternalEditorPreset.fromWire(
        extPreset is String ? extPreset : null,
      ),
      externalEditorCustomCommand:
          extCustomCmd is String && extCustomCmd.trim().isNotEmpty
          ? extCustomCmd.trim()
          : null,
      showImageThumbnails: showThumbnails is bool ? showThumbnails : true,
      showChainOfThought: showCot is bool ? showCot : true,
      disabledSkillSources: json['disabledSkillSources'] is List<Object?>
          ? (json['disabledSkillSources']! as List<Object?>)
                .whereType<String>()
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .toList(growable: false)
          : const [],
      syncHubSkillsToProviders: json['syncHubSkillsToProviders'] is bool
          ? json['syncHubSkillsToProviders']! as bool
          : false,
      localePreference: LocalePreference.fromWire(
        rawLocale is String ? rawLocale : null,
      ),
      customShortcuts: Map<String, ShortcutDescriptor?>.unmodifiable(
        parsedCustomShortcuts,
      ),
      quickPromptEnabled: rawQuickPromptEnabled is bool
          ? rawQuickPromptEnabled
          : true,
      quickPromptHotkey:
          ShortcutDescriptor.fromJson(rawQuickPromptHotkey) ??
          DefaultShortcuts.quickPrompt,
      quickPromptTargetMode: QuickPromptTargetMode.fromWire(
        rawQuickPromptTarget is String ? rawQuickPromptTarget : null,
      ),
      busySubmitBehavior: BusySubmitBehavior.fromWire(
        json['busySubmitBehavior'] is String
            ? json['busySubmitBehavior']! as String
            : null,
      ),
      persistPromptQueue: json['persistPromptQueue'] is bool
          ? json['persistPromptQueue']! as bool
          : false,
      webChipPresetsEnabled: json['webChipPresetsEnabled'] is bool
          ? json['webChipPresetsEnabled']! as bool
          : true,
      webChipIconPreference: WebChipIconPreference.fromWire(
        json['webChipIconPreference'] is String
            ? json['webChipIconPreference']! as String
            : null,
      ),
      disabledWebChipPlugins: json['disabledWebChipPlugins'] is List<Object?>
          ? (json['disabledWebChipPlugins']! as List<Object?>)
                .whereType<String>()
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .toList(growable: false)
          : const [],
      customWebChipRules: json['customWebChipRules'] is List<Object?>
          ? (json['customWebChipRules']! as List<Object?>)
                .whereType<Map<Object?, Object?>>()
                .map(
                  (m) => WebChipCustomRuleConfig.fromJson(
                    m.cast<String, Object?>(),
                  ),
                )
                .where((r) => r.hostPattern.isNotEmpty)
                .toList(growable: false)
          : const [],
      interactiveWebChipsEnabled: json['interactiveWebChipsEnabled'] is bool
          ? json['interactiveWebChipsEnabled']! as bool
          : true,
      webChipLiveFetchEnabled: json['webChipLiveFetchEnabled'] is bool
          ? json['webChipLiveFetchEnabled']! as bool
          : true,
      webChipUseLocalGhCli: json['webChipUseLocalGhCli'] is bool
          ? json['webChipUseLocalGhCli']! as bool
          : true,
      builtInBrowserEnabled: json['builtInBrowserEnabled'] is bool
          ? json['builtInBrowserEnabled']! as bool
          : true,
      openWebLinksInBuiltInBrowser: json['openWebLinksInBuiltInBrowser'] is bool
          ? json['openWebLinksInBuiltInBrowser']! as bool
          : false,
      browserImportConsentGranted: json['browserImportConsentGranted'] is bool
          ? json['browserImportConsentGranted']! as bool
          : false,
      preferredBrowserImportSource: BrowserImportSource.fromWire(
        json['preferredBrowserImportSource'] is String
            ? json['preferredBrowserImportSource']! as String
            : 'edge',
      ),
      preferredBrowserProfileDir:
          json['preferredBrowserProfileDir'] is String &&
              (json['preferredBrowserProfileDir']! as String).trim().isNotEmpty
          ? (json['preferredBrowserProfileDir']! as String).trim()
          : null,
      cdpAttachEnabled: json['cdpAttachEnabled'] is bool
          ? json['cdpAttachEnabled']! as bool
          : false,
      cdpEndpointUrl:
          json['cdpEndpointUrl'] is String &&
              (json['cdpEndpointUrl']! as String).trim().isNotEmpty
          ? (json['cdpEndpointUrl']! as String).trim()
          : defaultCdpEndpointUrl,
      browserMcpEnabled: json['browserMcpEnabled'] is bool
          ? json['browserMcpEnabled']! as bool
          : true,
      browserMcpProvider: BrowserMcpProvider.fromWire(
        json['browserMcpProvider'] as String?,
      ),
      chromeDevToolsAutoConnect: json['chromeDevToolsAutoConnect'] is bool
          ? json['chromeDevToolsAutoConnect']! as bool
          : false,
      builtInBrowserCdpPort:
          json['builtInBrowserCdpPort'] is num &&
              (json['builtInBrowserCdpPort']! as num).toInt() >= 1024 &&
              (json['builtInBrowserCdpPort']! as num).toInt() <= 65535
          ? (json['builtInBrowserCdpPort']! as num).toInt()
          : defaultBuiltInBrowserCdpPort,
      browserBlockedDomains: json['browserBlockedDomains'] is List<Object?>
          ? (json['browserBlockedDomains']! as List<Object?>)
                .whereType<String>()
                .map((s) => s.trim().toLowerCase())
                .where((s) => s.isNotEmpty)
                .toList(growable: false)
          : const [],
      proxyMode: json['proxyMode'] is String
          ? AppProxyMode.fromWire(json['proxyMode'] as String?)
          : (json['proxyEnabled'] is bool && json['proxyEnabled']! as bool
                ? AppProxyMode.custom
                : AppProxyMode.inherit),
      proxyUrl: json['proxyUrl'] is String
          ? (json['proxyUrl']! as String).trim()
          : '',
      proxyApplyToBuiltInBrowser: json['proxyApplyToBuiltInBrowser'] is bool
          ? json['proxyApplyToBuiltInBrowser']! as bool
          : true,
      builtInBrowserProxyBypassDomains:
          json['builtInBrowserProxyBypassDomains'] is List<Object?>
          ? (json['builtInBrowserProxyBypassDomains']! as List<Object?>)
                .whereType<String>()
                .map((s) => s.trim().toLowerCase())
                .where((s) => s.isNotEmpty)
                .toList(growable: false)
          : const [],
      agyUseCustomApi: json['agyUseCustomApi'] is bool
          ? json['agyUseCustomApi']! as bool
          : false,
      agyApiKey: json['agyApiKey'] is String
          ? (json['agyApiKey']! as String).trim()
          : '',
      agyBaseUrl: json['agyBaseUrl'] is String
          ? (json['agyBaseUrl']! as String).trim()
          : '',
      petEnabled: json['petEnabled'] is bool
          ? json['petEnabled']! as bool
          : false,
      petGodotPath: json['petGodotPath'] is String
          ? (json['petGodotPath']! as String).trim()
          : '',
      petRuntimePath: json['petRuntimePath'] is String
          ? (json['petRuntimePath']! as String).trim()
          : '',
      petPackPath: json['petPackPath'] is String
          ? (json['petPackPath']! as String).trim()
          : '',
      petPreset:
          json['petPreset'] is String &&
              (json['petPreset']! as String).trim().isNotEmpty
          ? (json['petPreset']! as String).trim().toLowerCase()
          : 'balanced',
      petHudAnchor: json['petHudAnchor'] is String
          ? (json['petHudAnchor']! as String).trim().toLowerCase()
          : '',
      petHudScriptPath: json['petHudScriptPath'] is String
          ? (json['petHudScriptPath']! as String).trim()
          : '',
      petSleepMinutes: json['petSleepMinutes'] is num
          ? (json['petSleepMinutes']! as num).round().clamp(0, 120)
          : defaultPetSleepMinutes,
      petWindowX: json['petWindowX'] is num
          ? (json['petWindowX']! as num).round()
          : null,
      petWindowY: json['petWindowY'] is num
          ? (json['petWindowY']! as num).round()
          : null,
      petScale: json['petScale'] is num
          ? (json['petScale']! as num).toDouble().clamp(
              minPetScale,
              maxPetScale,
            )
          : 1.0,
      petAlwaysOnTop: json['petAlwaysOnTop'] is bool
          ? json['petAlwaysOnTop']! as bool
          : true,
      petAudioEnabled: json['petAudioEnabled'] is bool
          ? json['petAudioEnabled']! as bool
          : false,
      petAudioVolume: json['petAudioVolume'] is num
          ? (json['petAudioVolume']! as num).toDouble().clamp(0.0, 1.0)
          : 0.6,
      petAudioMuteWhenFocused: json['petAudioMuteWhenFocused'] is bool
          ? json['petAudioMuteWhenFocused']! as bool
          : true,
      petRecentPacks: json['petRecentPacks'] is List<Object?>
          ? (json['petRecentPacks']! as List<Object?>)
                .whereType<String>()
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .take(8)
                .toList(growable: false)
          : const <String>[],
      computerUseEnabled: json['computerUseEnabled'] is bool
          ? json['computerUseEnabled']! as bool
          : false,
      computerUseTier: ComputerUseTier.fromWire(
        json['computerUseTier'] is String
            ? json['computerUseTier']! as String
            : null,
      ),
      computerUseBackend: ComputerUseBackendId.fromWire(
        json['computerUseBackend'] is String
            ? json['computerUseBackend']! as String
            : null,
      ),
      computerUseCustomCommand: json['computerUseCustomCommand'] is String
          ? (json['computerUseCustomCommand']! as String).trim()
          : '',
      computerUseCustomArgs: json['computerUseCustomArgs'] is String
          ? (json['computerUseCustomArgs']! as String).trim()
          : '',
      computerUseCuaMode: CuaConnectionMode.fromWire(
        json['computerUseCuaMode'] is String
            ? json['computerUseCuaMode']! as String
            : null,
      ),
      computerUseCuaSandboxName: json['computerUseCuaSandboxName'] is String
          ? (json['computerUseCuaSandboxName']! as String).trim()
          : '',
      computerUseCuaDirectUrl: json['computerUseCuaDirectUrl'] is String
          ? (json['computerUseCuaDirectUrl']! as String).trim()
          : '',
      computerUseCuaDirectTarget: json['computerUseCuaDirectTarget'] is String
          ? (json['computerUseCuaDirectTarget']! as String).trim()
          : '',
      computerUseCuaDirectToken: json['computerUseCuaDirectToken'] is String
          ? (json['computerUseCuaDirectToken']! as String).trim()
          : '',
      computerUseRequireApproval: json['computerUseRequireApproval'] is bool
          ? json['computerUseRequireApproval']! as bool
          : true,
      computerUsePauseOnMouseMove: json['computerUsePauseOnMouseMove'] is bool
          ? json['computerUsePauseOnMouseMove']! as bool
          : true,
      computerUseMcpEnabled: json['computerUseMcpEnabled'] is bool
          ? json['computerUseMcpEnabled']! as bool
          : true,
      computerUseBlockedApps: json['computerUseBlockedApps'] is List<Object?>
          ? (json['computerUseBlockedApps']! as List<Object?>)
                .whereType<String>()
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .toList(growable: false)
          : defaultComputerUseBlockedApps,
      showTelemetryStatusBar: json['showTelemetryStatusBar'] is bool
          ? json['showTelemetryStatusBar']! as bool
          : true,
      modelCompactionPolicies: _parseModelCompactionPolicies(
        json['modelCompactionPolicies'],
      ),
    );
  }

  static Map<String, ModelCompactionPolicy> _parseModelCompactionPolicies(
    Object? raw,
  ) {
    if (raw is! Map<Object?, Object?>) {
      return const <String, ModelCompactionPolicy>{};
    }
    final out = <String, ModelCompactionPolicy>{};
    for (final MapEntry(:key, :value) in raw.entries) {
      if (key is! String || value is! Map<Object?, Object?>) continue;
      final normKey = key.trim().toLowerCase();
      if (normKey.isEmpty) continue;
      out[normKey] = ModelCompactionPolicy.fromJson(
        value.cast<String, Object?>(),
      );
    }
    return Map<String, ModelCompactionPolicy>.unmodifiable(out);
  }

  /// Optional per-agent executable path overrides keyed by agent profile ID.
  final Map<String, String> agentExecutablePaths;

  /// Optional default workspace directory opened for new sessions.
  final String? defaultWorkspace;

  /// Selected UI accent color identifier (resolved by the UI theme layer).
  final String accentColorId;

  /// Light / dark / system theme setting.
  final ThemePreference themePreference;

  /// Most-recently-used workspace paths (most recent first).
  final List<String> recentWorkspaces;

  /// Persistent project folders shown in the sidebar `Projects` list.
  final List<ProjectFolder> projectFolders;

  /// Whether Polyglot's loopback Local Control API (`127.0.0.1` REST + MCP)
  /// is enabled.
  final bool localApiEnabled;

  /// Default maximum recursion depth for cross-session agent delegation (`A -> B -> C`).
  static const int defaultCrossSessionMaxDepth = 2;

  /// Upper bound on configurable cross-session delegation depth.
  static const int maxCrossSessionMaxDepth = 5;

  /// Master opt-in toggle for `polyglot_send_to_session` / `POST /v1/sessions/{id}/messages`.
  final bool crossSessionSendEnabled;

  /// Approval policy controlling whether cross-session dispatches prompt the user.
  final CrossSessionSendPolicy crossSessionSendPolicy;

  /// Maximum delegation depth allowed for chained cross-session dispatches (`1..5`).
  final int crossSessionMaxDepth;

  /// When `true` (default), Composer Broadcast dispatches a single round and
  /// exits broadcast mode automatically back to single-agent mainline chat, and
  /// omitted broadcast/fanout defaults align with single-round dispatch.
  final bool broadcastSingleRoundDefault;

  /// Default landing policy (`direct`, `manual`, or `agentDecided`) seeded into
  /// Composer Broadcast, Turn Graph, and omitted `polyglot_branch_fanout` calls.
  final BranchReturnPolicy defaultBranchReturnPolicy;

  /// Master toggle allowing agents to autonomously fan out side branches and
  /// return conclusions via `polyglot_branch_*` MCP tools (ADR 0007).
  @override
  final bool agentAutonomousBranchingEnabled;

  /// Whether the built-in `recent-session-digest` SessionStart hook plugin
  /// injects workspace-scoped recent session context from `polyglot.db` (ADR 0008).
  @override
  final bool enableRecentSessionDigestHook;

  /// Remembered `(agentId, modelId, modelName, thoughtLevel)` target slots
  /// restored across sessions when opening Composer Broadcast or Fork
  /// (ADR 0007 v2 #5a, #9).
  final List<BroadcastTargetSlot> savedBroadcastTargets;

  /// Whether the desktop user has dismissed the one-time parallel side-branch
  /// Bypass Permission explanation dialog (`#6`).
  final bool branchBypassConsentDismissed;

  /// 2-mode normalized UI return policy (`direct` | `manual`), treating legacy
  /// `agentDecided` cleanly as `manual` while preserving wire compatibility.
  BranchReturnPolicy get effectiveUiBranchReturnPolicy =>
      defaultBranchReturnPolicy.normalizedUiMode;

  /// Whether outbound connection to a `polyglot-server` Relay Hub is enabled (M6.1).
  final bool hubRelayEnabled;

  /// Base HTTP(S) URL of the configured `polyglot-server` instance.
  final String hubRelayUrl;

  /// Per-device revocable bearer token issued by `POST /v1/pair`.
  final String hubRelayToken;

  /// Server-assigned device ID returned during pairing.
  final String hubRelayDeviceId;

  /// Friendly device name shown to peer devices on the Relay Hub.
  final String hubRelayDeviceName;

  /// Stable Node ID advertised in `node.register` (defaults to [hubRelayDeviceId]).
  final String hubRelayNodeId;

  /// Whether this desktop registers as a shareable Node on the Relay Hub.
  final bool hubRelayShareLocalNode;

  /// Optional self-hosted `iroh-relay` HTTPS URL enabling Direct P2P QUIC
  /// traversal (`PLG-43`). Empty string disables the iroh listener (default).
  final String irohRelayUrl;

  /// Whether a paired Relay Hub URL and device token are saved.
  bool get hasHubRelayPairing =>
      hubRelayUrl.trim().isNotEmpty && hubRelayToken.trim().isNotEmpty;

  /// Whether a validated self-hosted `https://` iroh relay URL is configured.
  bool get hasValidIrohRelayUrl =>
      tryNormalizeIrohRelayUrl(irohRelayUrl)?.isNotEmpty == true;

  /// Normalizes and validates an optional `iroh-relay` URL (`PLG-43`).
  ///
  /// Returns `''` when [raw] is empty/whitespace (disabled), the canonical
  /// `https://` URL string when valid, or `null` if malformed, non-HTTPS,
  /// missing a host, using port `0` / out-of-range port, containing query
  /// parameters or fragments, or carrying credentials / `@` in the authority.
  static String? tryNormalizeIrohRelayUrl(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return '';
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null) return null;
    if (parsed.scheme.toLowerCase() != 'https') return null;
    if (parsed.host.trim().isEmpty) return null;
    if (parsed.userInfo.isNotEmpty) return null;
    if (parsed.hasQuery || parsed.hasFragment) return null;
    if (parsed.hasPort && (parsed.port <= 0 || parsed.port > 65535)) {
      return null;
    }
    final schemeEnd = trimmed.indexOf('://');
    if (schemeEnd < 0) return null;
    final afterScheme = trimmed.substring(schemeEnd + 3);
    final slashIdx = afterScheme.indexOf('/');
    final authoritySegment =
        slashIdx >= 0 ? afterScheme.substring(0, slashIdx) : afterScheme;
    if (authoritySegment.contains('@')) return null;
    return parsed.toString();
  }

  /// Validates [raw] via [tryNormalizeIrohRelayUrl], throwing [ArgumentError]
  /// if non-empty and not a valid `https://` URL without credentials.
  static String validateIrohRelayUrl(String raw) {
    final normalized = tryNormalizeIrohRelayUrl(raw);
    if (normalized == null) {
      throw ArgumentError.value(
        raw,
        'irohRelayUrl',
        'iroh relay URL must be empty or a valid https:// URL with a host.',
      );
    }
    return normalized;
  }

  /// Whether the first-run Agents card has been dismissed/completed.
  final bool hasCompletedFirstRun;

  /// Last model chosen by the user, re-applied on new sessions when supported.
  final String? preferredModelId;

  /// Last thinking effort chosen by the user (e.g. `low`, `medium`, `high`, `xhigh`).
  final String? preferredThoughtLevel;

  /// Last execution mode chosen by the user (e.g. `default`, `plan`, `auto`).
  final String? preferredModeId;

  /// Per-agent remembered model IDs (`agentId -> modelId`).
  final Map<String, String> preferredModelByAgent;

  /// Per-agent remembered thinking effort levels (`agentId -> level`).
  final Map<String, String> preferredThoughtLevelByAgent;

  /// Per-agent remembered approval / execution mode IDs (`agentId -> modeId`,
  /// including `bypass-permissions`).
  final Map<String, String> preferredModeByAgent;

  /// Returns the preferred model ID for [agentId], falling back to the global
  /// [preferredModelId] when no per-agent preference exists yet.
  String? preferredModelForAgent(String agentId) =>
      preferredModelByAgent[agentId] ?? preferredModelId;

  /// Returns the preferred thinking level for [agentId], falling back to the
  /// global [preferredThoughtLevel].
  String? preferredThoughtLevelForAgent(String agentId) =>
      preferredThoughtLevelByAgent[agentId] ?? preferredThoughtLevel;

  /// Returns the preferred approval / execution mode for [agentId], falling
  /// back to the global [preferredModeId].
  String? preferredModeForAgent(String agentId) =>
      preferredModeByAgent[agentId] ?? preferredModeId;

  /// Whether the optional independent Glow Layer renders behind active icons.
  final bool glowEffectsEnabled;

  /// Selected file icon pack identifier (`catppuccin` or `minimal`).
  final String fileIconThemeId;

  /// Active empty-state backdrop plugin (`kepler-orbital`, `minimal-halo`, `none`).
  final String atmospherePluginId;

  /// Persisted plugin-level option values for atmosphere backdrops (key -> value).
  final Map<String, String> atmospherePluginOptions;

  /// User-adjusted width of the collapsible left sessions sidebar.
  final double sidebarWidth;

  /// User-adjusted width of the collapsible right context panel (Review/Plan/Changes/Log).
  final double contextPanelWidth;

  /// Default ACP agent provider ID used for new sessions (`agy`, `codex`, or custom).
  @override
  final String defaultAgentId;

  /// Developer-facing switch (OFF by default) gating the ACP event stream / Log
  /// tab, cache badges, and local SQLite storage telemetry.
  final bool developerDiagnosticsEnabled;

  /// Remembered defaults for 1-click `Fork & Review with…`.
  final String? preferredReviewAgentId;
  final String? preferredReviewModelId;
  final String? preferredReviewThoughtLevel;
  final String preferredReviewModeId;
  final bool preferredReviewIncludeSummary;
  final bool preferredReviewIncludeDiffs;
  final bool preferredReviewIncludeTerminal;
  final String? preferredReviewPrompt;

  /// Whether clicking `file://` links opens in Polyglot's built-in Preview Hub.
  final bool openFileLinksInPreview;

  /// Preferred preview plugin for Markdown files (`markdown` or `code-editor`).
  final String defaultMarkdownPreviewPluginId;

  /// Selected external editor preset (`vscode`, `cursor`, `zed`, `system`, `custom`).
  final ExternalEditorPreset externalEditorPreset;

  /// Optional custom external editor command template using `{file}` and `{line}`.
  final String? externalEditorCustomCommand;

  /// Whether image attachments render thumbnails & open in the centered lightbox.
  final bool showImageThumbnails;

  /// Whether model reasoning (`ThoughtEntry` / CoT) blocks render in
  /// transcripts and side branches. Pure display preference; underlying traces
  /// remain persisted so toggling back on reveals historical thoughts.
  final bool showChainOfThought;

  /// Optional list of federated skill source IDs (`antigravity`, `codex`,
  /// `grok`, `claude`, `agents`) explicitly disabled in `Settings -> Skills`.
  final List<String> disabledSkillSources;

  /// Opt-in Stage 1 auto-discovery projection: mirrors `~/.polyglot/skills`
  /// via symlinks (or managed copies) into `~/.agents/skills` and installed
  /// native provider skill directories without overwriting user skills.
  final bool syncHubSkillsToProviders;

  /// Display language preference (`system`, `en`, `zh-Hans`).
  final LocalePreference localePreference;

  /// Persisted custom keybindings keyed by `AppCommand.id` (`null` = unbound).
  final Map<String, ShortcutDescriptor?> customShortcuts;

  /// Whether the M4-G Quick-Prompt global hotkey & floating window are enabled.
  final bool quickPromptEnabled;

  /// Global OS hotkey chord that toggles the Quick-Prompt floating window.
  final ShortcutDescriptor quickPromptHotkey;

  /// Default session targeted when summoning Quick-Prompt.
  final QuickPromptTargetMode quickPromptTargetMode;

  /// Keyboard submit mapping while an agent turn is actively running.
  final BusySubmitBehavior busySubmitBehavior;

  /// Whether queued prompts persist across app restarts in SQLite (`false` =
  /// ephemeral in-memory per live session).
  final bool persistPromptQueue;

  /// Master toggle for built-in and custom website chip preset plugins.
  final bool webChipPresetsEnabled;

  /// Icon resolution strategy for website chips (bundled SVGs vs live favicons).
  final WebChipIconPreference webChipIconPreference;

  /// Built-in website chip plugin IDs explicitly disabled in Settings.
  final List<String> disabledWebChipPlugins;

  /// User-defined custom website chip preset rules registered alongside built-ins.
  final List<WebChipCustomRuleConfig> customWebChipRules;

  /// Whether clicking a website chip opens the interactive rich preview popover
  /// card instead of jumping directly to the browser (M4-I Phase 2).
  final bool interactiveWebChipsEnabled;

  /// Whether interactive website chips may lazily fetch live basic metadata
  /// using built-in browser cookies/sessions and safe APIs (M4-I Phase 2).
  final bool webChipLiveFetchEnabled;

  /// Whether GitHub interactive chips may use an authenticated local `gh` CLI
  /// session when available for richer PR/Issue metadata (M4-I Phase 2).
  final bool webChipUseLocalGhCli;

  /// Master enable switch for Polyglot's built-in desktop browser (M4-J).
  final bool builtInBrowserEnabled;

  /// Whether direct web-link opens target Polyglot's built-in browser instead
  /// of the system external browser.
  final bool openWebLinksInBuiltInBrowser;

  /// Explicit user consent to read local Edge/Chrome profile metadata,
  /// bookmarks, and read-only history snapshots (M4-J).
  final bool browserImportConsentGranted;

  /// Preferred browser (`edge` or `chrome`) for consented profile import.
  final BrowserImportSource preferredBrowserImportSource;

  /// Selected profile folder name inside Edge/Chrome (e.g. `Default`, `Profile 1`).
  final String? preferredBrowserProfileDir;

  /// Whether to attach to a user-consented localhost Chrome/Edge CDP endpoint
  /// for live session/auth reuse (e.g. `chrome://inspect/#remote-debugging`).
  final bool cdpAttachEnabled;

  /// Localhost CDP base URL (e.g. `http://127.0.0.1:9222`).
  final String cdpEndpointUrl;

  /// Whether to expose Browser MCP tools to ACP agents.
  final bool browserMcpEnabled;

  /// Selected Browser Use MCP backend (`Built-in`, `Playwright MCP`, or
  /// `Chrome DevTools MCP`).
  final BrowserMcpProvider browserMcpProvider;

  /// When using `chrome-devtools-mcp`, pass `--autoConnect` to attach directly
  /// to Chrome 144+ via `chrome://inspect/#remote-debugging`.
  final bool chromeDevToolsAutoConnect;

  /// Optional localhost CDP port exposed by Windows WebView2 for third-party
  /// MCP attachment to Polyglot's own docked Browser tab.
  final int builtInBrowserCdpPort;

  /// Domains blocked from agent-driven browser navigation/reading.
  final List<String> browserBlockedDomains;

  /// Application-wide proxy routing mode (`inherit`, `custom`, or `direct`).
  final AppProxyMode proxyMode;

  /// Legacy convenience getter equivalent to `proxyMode == AppProxyMode.custom`.
  bool get proxyEnabled => proxyMode == AppProxyMode.custom;

  /// Proxy URL applied to ACP agent child processes and (optionally) the
  /// Built-in Browser when [proxyMode] is [AppProxyMode.custom].
  final String proxyUrl;

  /// Whether built-in Antigravity (`agy acp`) should authenticate via a custom
  /// `GEMINI_API_KEY` (and optional `GOOGLE_GEMINI_BASE_URL`) inside an isolated
  /// `--app-data-dir` instead of the user's Google Account OAuth session.
  @override
  final bool agyUseCustomApi;

  /// Custom `GEMINI_API_KEY` injected into `agy acp` when [agyUseCustomApi] is
  /// `true`. Stored locally in `settings.json` and never printed to diagnostics.
  @override
  final String agyApiKey;

  /// Optional custom `GOOGLE_GEMINI_BASE_URL` for Gemini-compatible proxies or
  /// gateways when [agyUseCustomApi] is `true`. Empty uses the official Gemini API.
  @override
  final String agyBaseUrl;

  /// Whether the optional Godot 3D desktop pet runtime (M5) should auto-launch.
  final bool petEnabled;

  /// Optional explicit path to the Godot 4.7+ executable (empty = auto-detect).
  final String petGodotPath;

  /// Optional explicit path to the `pet_runtime/` project folder (empty = auto-detect).
  final String petRuntimePath;

  /// Optional path to a `.pet.zip` bundle or unpacked pet pack directory.
  final String petPackPath;

  /// Godot pet performance preset (`eco`, `balanced`, `high`).
  final String petPreset;

  /// Optional Status HUD anchor override (`head_left`, `head_right`, `shoulder_left`,
  /// `bottom_center`, `hidden`, or empty to inherit `pet.json`).
  final String petHudAnchor;

  /// Optional custom `.gd` Status HUD plugin script path (empty = inherit `pet.json`
  /// or built-in fallback HUD).
  final String petHudScriptPath;

  /// Minutes of all-sessions-idle before the desktop pet gently dozes into
  /// `sleep` (`0` disables auto-sleep).
  final int petSleepMinutes;

  /// Persisted logical/physical desktop X coordinate for the floating pet window.
  final int? petWindowX;

  /// Persisted logical/physical desktop Y coordinate for the floating pet window.
  final int? petWindowY;

  /// Safe minimum scale multiplier (`10%`) preventing 0x0 GPU swapchains.
  static const double minPetScale = 0.10;

  /// Default UI slider maximum scale multiplier (`200%`); manual input may exceed this.
  static const double sliderMaxPetScale = 2.00;

  /// Hard upper scale multiplier (`500%`) keeping HiDPI window textures within GPU limits.
  static const double maxPetScale = 5.00;

  /// Relative scale multiplier (`0.10` – `5.00`) for the floating pet window.
  final double petScale;

  /// Whether the floating desktop pet stays above normal application windows.
  final bool petAlwaysOnTop;

  /// Whether opt-in pet notification chimes / pack audio clips are enabled.
  final bool petAudioEnabled;

  /// Normalized audio volume (`0.0` – `1.0`) when [petAudioEnabled] is true.
  final double petAudioVolume;

  /// Suppresses pet notification chimes while the main Polyglot window is focused.
  final bool petAudioMuteWhenFocused;

  /// Recently selected `.pet.zip` / folder / `.glb` / `.vrm` paths for quick switching.
  final List<String> petRecentPacks;

  /// Whether [proxyUrl] applies to Polyglot's Built-in Browser. When `false`,
  /// the Built-in Browser explicitly runs direct (`--no-proxy-server`).
  final bool proxyApplyToBuiltInBrowser;

  /// Domains, hosts, IPs, or wildcard patterns (e.g. `192.0.2.10`,
  /// `*.internal.example`) that the Built-in Browser accesses directly without
  /// going through [proxyUrl].
  final List<String> builtInBrowserProxyBypassDomains;

  /// Active trimmed proxy URL when [proxyEnabled] is enabled and non-empty.
  String? get effectiveProxyUrl {
    if (!proxyEnabled) return null;
    final trimmed = proxyUrl.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Master opt-in switch for Cross-Platform Computer Use (M4-K).
  final bool computerUseEnabled;

  /// Selected Windows/macOS execution tier (`standard` vs `elevated`).
  final ComputerUseTier computerUseTier;

  /// Selected Computer Use automation backend (`auto`, `terminator`,
  /// `peekaboo`, `cua`, `builtin`, or `custom`).
  final ComputerUseBackendId computerUseBackend;

  /// Executable path/command when [computerUseBackend] is [ComputerUseBackendId.custom].
  final String computerUseCustomCommand;

  /// Whitespace-separated CLI arguments when [computerUseBackend] is [ComputerUseBackendId.custom].
  final String computerUseCustomArgs;

  /// Connection mode for CUA (`sandbox` VM/container vs `direct` host/remote).
  final CuaConnectionMode computerUseCuaMode;

  /// Target CUA sandbox name (e.g. `dev`) in [CuaConnectionMode.sandbox] mode.
  final String computerUseCuaSandboxName;

  /// Optional `cua-spacesd` / daemon loopback or LAN URL in [CuaConnectionMode.direct] mode.
  final String computerUseCuaDirectUrl;

  /// Target direct host alias/name (e.g. `local-host` or `host`) in [CuaConnectionMode.direct] mode.
  final String computerUseCuaDirectTarget;

  /// Optional auth token for direct CUA daemon/spacesd connections (passed via env vars only).
  final String computerUseCuaDirectToken;

  /// Structured view of the active CUA dual-mode configuration.
  CuaBackendConfig get cuaBackendConfig => CuaBackendConfig(
    mode: computerUseCuaMode,
    sandboxName: computerUseCuaSandboxName,
    directUrl: computerUseCuaDirectUrl,
    directTarget: computerUseCuaDirectTarget,
    directToken: computerUseCuaDirectToken,
  );

  /// Whether Computer Use actions require explicit user approval before running.
  final bool computerUseRequireApproval;

  /// Automatically pause Computer Use when physical mouse movement is detected.
  final bool computerUsePauseOnMouseMove;

  /// Whether to expose `PolyglotComputerUseMcpServer` to MCP-capable ACP agents.
  final bool computerUseMcpEnabled;

  /// Sensitive application names blocked from Computer Use inspection/input.
  final List<String> computerUseBlockedApps;

  /// Whether the full-width bottom KDE-style telemetry status bar is visible (`ADR 0009`).
  final bool showTelemetryStatusBar;

  /// Per-model auto-compaction policies keyed strictly by `agentId::modelId` (`ADR 0009 v2`).
  final Map<String, ModelCompactionPolicy> modelCompactionPolicies;

  /// Builds the canonical storage key for a provider/model compaction budget.
  static String compactionModelKey(String agentId, [String? modelId]) {
    final normAgent = agentId.trim().toLowerCase();
    final normModel = modelId?.trim().toLowerCase() ?? '';
    return normModel.isNotEmpty ? '$normAgent::$normModel' : normAgent;
  }

  /// Splits a canonical `agentId::modelId` compaction key into its parts.
  static ({String agentId, String? modelId}) parseCompactionModelKey(
    String key,
  ) {
    final idx = key.indexOf('::');
    if (idx < 0) {
      return (agentId: key.trim(), modelId: null);
    }
    final agentId = key.substring(0, idx).trim();
    final modelId = key.substring(idx + 2).trim();
    return (agentId: agentId, modelId: modelId.isEmpty ? null : modelId);
  }

  /// Resolves the exact per-model compaction policy for `(agentId, modelId)`.
  ///
  /// Never falls back from a specific `agentId::modelId` to a bare `agentId`
  /// entry so policies saved for one model never leak across sibling models.
  ModelCompactionPolicy compactionPolicyFor({
    required String agentId,
    String? modelId,
  }) {
    final normModel = modelId?.trim() ?? '';
    if (normModel.isEmpty) {
      return ModelCompactionPolicy.nativeDefault;
    }
    final exactKey = compactionModelKey(agentId, normModel);
    return modelCompactionPolicies[exactKey] ??
        ModelCompactionPolicy.nativeDefault;
  }

  /// Returns a copy with [policy] saved under `agentId::modelId` (preserving
  /// disabled entries that remember a custom threshold so re-enabling restores it).
  AppSettings withModelCompactionPolicy({
    required String agentId,
    String? modelId,
    required ModelCompactionPolicy policy,
  }) {
    final normModel = modelId?.trim() ?? '';
    if (normModel.isEmpty) return this;
    final key = compactionModelKey(agentId, normModel);
    final next = Map<String, ModelCompactionPolicy>.from(
      modelCompactionPolicies,
    );
    if (policy.isNativeDefault) {
      next.remove(key);
    } else {
      next[key] = policy;
    }
    return copyWith(
      modelCompactionPolicies: Map<String, ModelCompactionPolicy>.unmodifiable(
        next,
      ),
    );
  }

  /// Returns a copy with the saved model policy at [key] removed.
  AppSettings withoutModelCompactionPolicy(String key) {
    if (!modelCompactionPolicies.containsKey(key)) return this;
    final next = Map<String, ModelCompactionPolicy>.from(
      modelCompactionPolicies,
    )..remove(key);
    return copyWith(
      modelCompactionPolicies: Map<String, ModelCompactionPolicy>.unmodifiable(
        next,
      ),
    );
  }

  /// Serializes the active dual-track compaction policy for `acpd-core` (`ADR 0004`).
  @override
  Map<String, Object?> toCompactionPolicyJson({
    String? agentId,
    String? modelId,
  }) {
    if (agentId != null && agentId.trim().isNotEmpty) {
      return compactionPolicyFor(
        agentId: agentId,
        modelId: modelId,
      ).toCompactionPolicyJson();
    }
    return ModelCompactionPolicy.nativeDefault.toCompactionPolicyJson();
  }

  /// Active command template resolved from [externalEditorPreset] and custom override.
  String get effectiveExternalEditorCommand {
    if (externalEditorPreset == ExternalEditorPreset.custom) {
      return externalEditorCustomCommand?.trim() ?? '';
    }
    return externalEditorPreset.defaultCommand;
  }

  /// Display name shown on `Open in <Editor>` buttons.
  String get externalEditorLabel =>
      externalEditorPreset == ExternalEditorPreset.system
      ? 'Open'
      : (externalEditorPreset == ExternalEditorPreset.custom
            ? 'Editor'
            : externalEditorPreset.label);

  /// Returns the configured executable path override for [agentId], if any.
  @override
  String? executableOverrideFor(String agentId) =>
      agentExecutablePaths[agentId];

  /// Returns the built-in website chip preset ID (e.g. `'gitlab'`, `'github'`,
  /// `'jira'`) explicitly bound to [uri] via an enabled self-hosted alias rule,
  /// or `null` if none applies.
  String? resolveAliasedWebChipPresetId(Uri uri) {
    if (!webChipPresetsEnabled) return null;
    for (final rule in customWebChipRules) {
      final targetPreset = rule.presetId;
      if (targetPreset == null || targetPreset.isEmpty) continue;
      if (!rule.enabled) continue;
      if (disabledWebChipPlugins.contains(targetPreset)) continue;
      if (rule.matchesUri(uri)) return targetPreset;
    }
    return null;
  }

  AppSettings copyWith({
    Map<String, String>? agentExecutablePaths,
    String? defaultWorkspace,
    bool clearDefaultWorkspace = false,
    String? accentColorId,
    ThemePreference? themePreference,
    List<String>? recentWorkspaces,
    List<ProjectFolder>? projectFolders,
    bool? localApiEnabled,
    bool? crossSessionSendEnabled,
    CrossSessionSendPolicy? crossSessionSendPolicy,
    int? crossSessionMaxDepth,
    bool? broadcastSingleRoundDefault,
    BranchReturnPolicy? defaultBranchReturnPolicy,
    bool? agentAutonomousBranchingEnabled,
    bool? enableRecentSessionDigestHook,
    List<BroadcastTargetSlot>? savedBroadcastTargets,
    bool? branchBypassConsentDismissed,
    bool? hubRelayEnabled,
    String? hubRelayUrl,
    String? hubRelayToken,
    String? hubRelayDeviceId,
    String? hubRelayDeviceName,
    String? hubRelayNodeId,
    bool? hubRelayShareLocalNode,
    String? irohRelayUrl,
    bool? hasCompletedFirstRun,
    String? preferredModelId,
    bool clearPreferredModelId = false,
    String? preferredThoughtLevel,
    bool clearPreferredThoughtLevel = false,
    String? preferredModeId,
    bool clearPreferredModeId = false,
    Map<String, String>? preferredModelByAgent,
    Map<String, String>? preferredThoughtLevelByAgent,
    Map<String, String>? preferredModeByAgent,
    bool? glowEffectsEnabled,
    String? fileIconThemeId,
    String? atmospherePluginId,
    Map<String, String>? atmospherePluginOptions,
    double? sidebarWidth,
    double? contextPanelWidth,
    String? defaultAgentId,
    bool? developerDiagnosticsEnabled,
    String? preferredReviewAgentId,
    String? preferredReviewModelId,
    String? preferredReviewThoughtLevel,
    String? preferredReviewModeId,
    bool? preferredReviewIncludeSummary,
    bool? preferredReviewIncludeDiffs,
    bool? preferredReviewIncludeTerminal,
    String? preferredReviewPrompt,
    bool clearPreferredReviewPrompt = false,
    bool? openFileLinksInPreview,
    String? defaultMarkdownPreviewPluginId,
    ExternalEditorPreset? externalEditorPreset,
    String? externalEditorCustomCommand,
    bool clearExternalEditorCustomCommand = false,
    bool? showImageThumbnails,
    bool? showChainOfThought,
    List<String>? disabledSkillSources,
    bool? syncHubSkillsToProviders,
    LocalePreference? localePreference,
    Map<String, ShortcutDescriptor?>? customShortcuts,
    bool? quickPromptEnabled,
    ShortcutDescriptor? quickPromptHotkey,
    QuickPromptTargetMode? quickPromptTargetMode,
    BusySubmitBehavior? busySubmitBehavior,
    bool? persistPromptQueue,
    bool? webChipPresetsEnabled,
    WebChipIconPreference? webChipIconPreference,
    List<String>? disabledWebChipPlugins,
    List<WebChipCustomRuleConfig>? customWebChipRules,
    bool? interactiveWebChipsEnabled,
    bool? webChipLiveFetchEnabled,
    bool? webChipUseLocalGhCli,
    bool? builtInBrowserEnabled,
    bool? openWebLinksInBuiltInBrowser,
    bool? browserImportConsentGranted,
    BrowserImportSource? preferredBrowserImportSource,
    String? preferredBrowserProfileDir,
    bool clearPreferredBrowserProfileDir = false,
    bool? cdpAttachEnabled,
    String? cdpEndpointUrl,
    bool? browserMcpEnabled,
    BrowserMcpProvider? browserMcpProvider,
    bool? chromeDevToolsAutoConnect,
    int? builtInBrowserCdpPort,
    List<String>? browserBlockedDomains,
    AppProxyMode? proxyMode,
    bool? proxyEnabled,
    String? proxyUrl,
    bool? proxyApplyToBuiltInBrowser,
    List<String>? builtInBrowserProxyBypassDomains,
    bool? agyUseCustomApi,
    String? agyApiKey,
    String? agyBaseUrl,
    bool? petEnabled,
    String? petGodotPath,
    String? petRuntimePath,
    String? petPackPath,
    String? petPreset,
    String? petHudAnchor,
    String? petHudScriptPath,
    int? petSleepMinutes,
    int? petWindowX,
    int? petWindowY,
    bool clearPetWindowPosition = false,
    double? petScale,
    bool? petAlwaysOnTop,
    bool? petAudioEnabled,
    double? petAudioVolume,
    bool? petAudioMuteWhenFocused,
    List<String>? petRecentPacks,
    bool? computerUseEnabled,
    ComputerUseTier? computerUseTier,
    ComputerUseBackendId? computerUseBackend,
    String? computerUseCustomCommand,
    String? computerUseCustomArgs,
    CuaConnectionMode? computerUseCuaMode,
    String? computerUseCuaSandboxName,
    String? computerUseCuaDirectUrl,
    String? computerUseCuaDirectTarget,
    String? computerUseCuaDirectToken,
    bool? computerUseRequireApproval,
    bool? computerUsePauseOnMouseMove,
    bool? computerUseMcpEnabled,
    List<String>? computerUseBlockedApps,
    bool? showTelemetryStatusBar,
    Map<String, ModelCompactionPolicy>? modelCompactionPolicies,
  }) => AppSettings(
    agentExecutablePaths: agentExecutablePaths ?? this.agentExecutablePaths,
    defaultWorkspace: clearDefaultWorkspace
        ? null
        : (defaultWorkspace ?? this.defaultWorkspace),
    accentColorId: accentColorId ?? this.accentColorId,
    themePreference: themePreference ?? this.themePreference,
    recentWorkspaces: recentWorkspaces ?? this.recentWorkspaces,
    projectFolders: projectFolders ?? this.projectFolders,
    localApiEnabled: localApiEnabled ?? this.localApiEnabled,
    crossSessionSendEnabled:
        crossSessionSendEnabled ?? this.crossSessionSendEnabled,
    crossSessionSendPolicy:
        crossSessionSendPolicy ?? this.crossSessionSendPolicy,
    crossSessionMaxDepth: (crossSessionMaxDepth ?? this.crossSessionMaxDepth)
        .clamp(1, maxCrossSessionMaxDepth),
    broadcastSingleRoundDefault:
        broadcastSingleRoundDefault ?? this.broadcastSingleRoundDefault,
    defaultBranchReturnPolicy:
        defaultBranchReturnPolicy ?? this.defaultBranchReturnPolicy,
    agentAutonomousBranchingEnabled:
        agentAutonomousBranchingEnabled ?? this.agentAutonomousBranchingEnabled,
    enableRecentSessionDigestHook:
        enableRecentSessionDigestHook ?? this.enableRecentSessionDigestHook,
    savedBroadcastTargets: savedBroadcastTargets ?? this.savedBroadcastTargets,
    branchBypassConsentDismissed:
        branchBypassConsentDismissed ?? this.branchBypassConsentDismissed,
    hubRelayEnabled: hubRelayEnabled ?? this.hubRelayEnabled,
    hubRelayUrl: hubRelayUrl ?? this.hubRelayUrl,
    hubRelayToken: hubRelayToken ?? this.hubRelayToken,
    hubRelayDeviceId: hubRelayDeviceId ?? this.hubRelayDeviceId,
    hubRelayDeviceName: hubRelayDeviceName ?? this.hubRelayDeviceName,
    hubRelayNodeId: hubRelayNodeId ?? this.hubRelayNodeId,
    hubRelayShareLocalNode:
        hubRelayShareLocalNode ?? this.hubRelayShareLocalNode,
    irohRelayUrl: irohRelayUrl ?? this.irohRelayUrl,
    hasCompletedFirstRun: hasCompletedFirstRun ?? this.hasCompletedFirstRun,
    preferredModelId: clearPreferredModelId
        ? null
        : (preferredModelId ?? this.preferredModelId),
    preferredThoughtLevel: clearPreferredThoughtLevel
        ? null
        : (preferredThoughtLevel ?? this.preferredThoughtLevel),
    preferredModeId: clearPreferredModeId
        ? null
        : (preferredModeId ?? this.preferredModeId),
    preferredModelByAgent: preferredModelByAgent ?? this.preferredModelByAgent,
    preferredThoughtLevelByAgent:
        preferredThoughtLevelByAgent ?? this.preferredThoughtLevelByAgent,
    preferredModeByAgent: preferredModeByAgent ?? this.preferredModeByAgent,
    glowEffectsEnabled: glowEffectsEnabled ?? this.glowEffectsEnabled,
    fileIconThemeId: fileIconThemeId ?? this.fileIconThemeId,
    atmospherePluginId: atmospherePluginId ?? this.atmospherePluginId,
    atmospherePluginOptions:
        atmospherePluginOptions ?? this.atmospherePluginOptions,
    sidebarWidth: sidebarWidth ?? this.sidebarWidth,
    contextPanelWidth: contextPanelWidth ?? this.contextPanelWidth,
    defaultAgentId: defaultAgentId ?? this.defaultAgentId,
    developerDiagnosticsEnabled:
        developerDiagnosticsEnabled ?? this.developerDiagnosticsEnabled,
    preferredReviewAgentId:
        preferredReviewAgentId ?? this.preferredReviewAgentId,
    preferredReviewModelId:
        preferredReviewModelId ?? this.preferredReviewModelId,
    preferredReviewThoughtLevel:
        preferredReviewThoughtLevel ?? this.preferredReviewThoughtLevel,
    preferredReviewModeId: preferredReviewModeId ?? this.preferredReviewModeId,
    preferredReviewIncludeSummary:
        preferredReviewIncludeSummary ?? this.preferredReviewIncludeSummary,
    preferredReviewIncludeDiffs:
        preferredReviewIncludeDiffs ?? this.preferredReviewIncludeDiffs,
    preferredReviewIncludeTerminal:
        preferredReviewIncludeTerminal ?? this.preferredReviewIncludeTerminal,
    preferredReviewPrompt: clearPreferredReviewPrompt
        ? null
        : (preferredReviewPrompt ?? this.preferredReviewPrompt),
    openFileLinksInPreview:
        openFileLinksInPreview ?? this.openFileLinksInPreview,
    defaultMarkdownPreviewPluginId:
        defaultMarkdownPreviewPluginId ?? this.defaultMarkdownPreviewPluginId,
    externalEditorPreset: externalEditorPreset ?? this.externalEditorPreset,
    externalEditorCustomCommand: clearExternalEditorCustomCommand
        ? null
        : (externalEditorCustomCommand ?? this.externalEditorCustomCommand),
    showImageThumbnails: showImageThumbnails ?? this.showImageThumbnails,
    showChainOfThought: showChainOfThought ?? this.showChainOfThought,
    disabledSkillSources: disabledSkillSources ?? this.disabledSkillSources,
    syncHubSkillsToProviders:
        syncHubSkillsToProviders ?? this.syncHubSkillsToProviders,
    localePreference: localePreference ?? this.localePreference,
    customShortcuts: customShortcuts ?? this.customShortcuts,
    quickPromptEnabled: quickPromptEnabled ?? this.quickPromptEnabled,
    quickPromptHotkey: quickPromptHotkey ?? this.quickPromptHotkey,
    quickPromptTargetMode: quickPromptTargetMode ?? this.quickPromptTargetMode,
    busySubmitBehavior: busySubmitBehavior ?? this.busySubmitBehavior,
    persistPromptQueue: persistPromptQueue ?? this.persistPromptQueue,
    webChipPresetsEnabled: webChipPresetsEnabled ?? this.webChipPresetsEnabled,
    webChipIconPreference: webChipIconPreference ?? this.webChipIconPreference,
    disabledWebChipPlugins:
        disabledWebChipPlugins ?? this.disabledWebChipPlugins,
    customWebChipRules: customWebChipRules ?? this.customWebChipRules,
    interactiveWebChipsEnabled:
        interactiveWebChipsEnabled ?? this.interactiveWebChipsEnabled,
    webChipLiveFetchEnabled:
        webChipLiveFetchEnabled ?? this.webChipLiveFetchEnabled,
    webChipUseLocalGhCli: webChipUseLocalGhCli ?? this.webChipUseLocalGhCli,
    builtInBrowserEnabled: builtInBrowserEnabled ?? this.builtInBrowserEnabled,
    openWebLinksInBuiltInBrowser:
        openWebLinksInBuiltInBrowser ?? this.openWebLinksInBuiltInBrowser,
    browserImportConsentGranted:
        browserImportConsentGranted ?? this.browserImportConsentGranted,
    preferredBrowserImportSource:
        preferredBrowserImportSource ?? this.preferredBrowserImportSource,
    preferredBrowserProfileDir: clearPreferredBrowserProfileDir
        ? null
        : (preferredBrowserProfileDir ?? this.preferredBrowserProfileDir),
    cdpAttachEnabled: cdpAttachEnabled ?? this.cdpAttachEnabled,
    cdpEndpointUrl: cdpEndpointUrl ?? this.cdpEndpointUrl,
    browserMcpEnabled: browserMcpEnabled ?? this.browserMcpEnabled,
    browserMcpProvider: browserMcpProvider ?? this.browserMcpProvider,
    chromeDevToolsAutoConnect:
        chromeDevToolsAutoConnect ?? this.chromeDevToolsAutoConnect,
    builtInBrowserCdpPort: builtInBrowserCdpPort ?? this.builtInBrowserCdpPort,
    browserBlockedDomains: browserBlockedDomains ?? this.browserBlockedDomains,
    proxyMode:
        proxyMode ??
        (proxyEnabled != null
            ? (proxyEnabled ? AppProxyMode.custom : AppProxyMode.inherit)
            : this.proxyMode),
    proxyUrl: proxyUrl ?? this.proxyUrl,
    proxyApplyToBuiltInBrowser:
        proxyApplyToBuiltInBrowser ?? this.proxyApplyToBuiltInBrowser,
    builtInBrowserProxyBypassDomains:
        builtInBrowserProxyBypassDomains ??
        this.builtInBrowserProxyBypassDomains,
    agyUseCustomApi: agyUseCustomApi ?? this.agyUseCustomApi,
    agyApiKey: agyApiKey ?? this.agyApiKey,
    agyBaseUrl: agyBaseUrl ?? this.agyBaseUrl,
    petEnabled: petEnabled ?? this.petEnabled,
    petGodotPath: petGodotPath ?? this.petGodotPath,
    petRuntimePath: petRuntimePath ?? this.petRuntimePath,
    petPackPath: petPackPath ?? this.petPackPath,
    petPreset: petPreset ?? this.petPreset,
    petHudAnchor: petHudAnchor ?? this.petHudAnchor,
    petHudScriptPath: petHudScriptPath ?? this.petHudScriptPath,
    petSleepMinutes: (petSleepMinutes ?? this.petSleepMinutes).clamp(0, 120),
    petWindowX: clearPetWindowPosition ? null : (petWindowX ?? this.petWindowX),
    petWindowY: clearPetWindowPosition ? null : (petWindowY ?? this.petWindowY),
    petScale: (petScale ?? this.petScale).clamp(minPetScale, maxPetScale),
    petAlwaysOnTop: petAlwaysOnTop ?? this.petAlwaysOnTop,
    petAudioEnabled: petAudioEnabled ?? this.petAudioEnabled,
    petAudioVolume: (petAudioVolume ?? this.petAudioVolume).clamp(0.0, 1.0),
    petAudioMuteWhenFocused:
        petAudioMuteWhenFocused ?? this.petAudioMuteWhenFocused,
    petRecentPacks: petRecentPacks ?? this.petRecentPacks,
    computerUseEnabled: computerUseEnabled ?? this.computerUseEnabled,
    computerUseTier: computerUseTier ?? this.computerUseTier,
    computerUseBackend: computerUseBackend ?? this.computerUseBackend,
    computerUseCustomCommand:
        computerUseCustomCommand ?? this.computerUseCustomCommand,
    computerUseCustomArgs: computerUseCustomArgs ?? this.computerUseCustomArgs,
    computerUseCuaMode: computerUseCuaMode ?? this.computerUseCuaMode,
    computerUseCuaSandboxName:
        computerUseCuaSandboxName ?? this.computerUseCuaSandboxName,
    computerUseCuaDirectUrl:
        computerUseCuaDirectUrl ?? this.computerUseCuaDirectUrl,
    computerUseCuaDirectTarget:
        computerUseCuaDirectTarget ?? this.computerUseCuaDirectTarget,
    computerUseCuaDirectToken:
        computerUseCuaDirectToken ?? this.computerUseCuaDirectToken,
    computerUseRequireApproval:
        computerUseRequireApproval ?? this.computerUseRequireApproval,
    computerUsePauseOnMouseMove:
        computerUsePauseOnMouseMove ?? this.computerUsePauseOnMouseMove,
    computerUseMcpEnabled: computerUseMcpEnabled ?? this.computerUseMcpEnabled,
    computerUseBlockedApps:
        computerUseBlockedApps ?? this.computerUseBlockedApps,
    showTelemetryStatusBar:
        showTelemetryStatusBar ?? this.showTelemetryStatusBar,
    modelCompactionPolicies:
        modelCompactionPolicies ?? this.modelCompactionPolicies,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'agentExecutablePaths': agentExecutablePaths,
    'defaultWorkspace': ?defaultWorkspace,
    'accentColorId': accentColorId,
    'themePreference': themePreference.wireValue,
    'recentWorkspaces': recentWorkspaces,
    'projects': projectFolders
        .map((folder) => folder.toJson())
        .toList(growable: false),
    'projectFolders': projectFolders
        .map((folder) => folder.toJson())
        .toList(growable: false),
    'localApiEnabled': localApiEnabled,
    'crossSessionSendEnabled': crossSessionSendEnabled,
    'crossSessionSendPolicy': crossSessionSendPolicy.wireValue,
    'crossSessionMaxDepth': crossSessionMaxDepth,
    'broadcastSingleRoundDefault': broadcastSingleRoundDefault,
    'defaultBranchReturnPolicy': defaultBranchReturnPolicy.wireValue,
    'agentAutonomousBranchingEnabled': agentAutonomousBranchingEnabled,
    'enableRecentSessionDigestHook': enableRecentSessionDigestHook,
    'savedBroadcastTargets': savedBroadcastTargets
        .map((slot) => slot.toJson())
        .toList(growable: false),
    'branchBypassConsentDismissed': branchBypassConsentDismissed,
    'hubRelayEnabled': hubRelayEnabled,
    if (hubRelayUrl.isNotEmpty) 'hubRelayUrl': hubRelayUrl,
    if (hubRelayToken.isNotEmpty) 'hubRelayToken': hubRelayToken,
    if (hubRelayDeviceId.isNotEmpty) 'hubRelayDeviceId': hubRelayDeviceId,
    if (hubRelayDeviceName.isNotEmpty) 'hubRelayDeviceName': hubRelayDeviceName,
    if (hubRelayNodeId.isNotEmpty) 'hubRelayNodeId': hubRelayNodeId,
    'hubRelayShareLocalNode': hubRelayShareLocalNode,
    if (irohRelayUrl.isNotEmpty) 'irohRelayUrl': irohRelayUrl,
    'hasCompletedFirstRun': hasCompletedFirstRun,
    'preferredModelId': ?preferredModelId,
    'preferredThoughtLevel': ?preferredThoughtLevel,
    'preferredModeId': ?preferredModeId,
    if (preferredModelByAgent.isNotEmpty)
      'preferredModelByAgent': preferredModelByAgent,
    if (preferredThoughtLevelByAgent.isNotEmpty)
      'preferredThoughtLevelByAgent': preferredThoughtLevelByAgent,
    if (preferredModeByAgent.isNotEmpty)
      'preferredModeByAgent': preferredModeByAgent,
    'glowEffectsEnabled': glowEffectsEnabled,
    'fileIconThemeId': fileIconThemeId,
    'atmospherePluginId': atmospherePluginId,
    if (atmospherePluginOptions.isNotEmpty)
      'atmospherePluginOptions': atmospherePluginOptions,
    'sidebarWidth': sidebarWidth,
    'contextPanelWidth': contextPanelWidth,
    'defaultAgentId': defaultAgentId,
    'developerDiagnosticsEnabled': developerDiagnosticsEnabled,
    'preferredReviewAgentId': ?preferredReviewAgentId,
    'preferredReviewModelId': ?preferredReviewModelId,
    'preferredReviewThoughtLevel': ?preferredReviewThoughtLevel,
    'preferredReviewModeId': preferredReviewModeId,
    'preferredReviewIncludeSummary': preferredReviewIncludeSummary,
    'preferredReviewIncludeDiffs': preferredReviewIncludeDiffs,
    'preferredReviewIncludeTerminal': preferredReviewIncludeTerminal,
    'preferredReviewPrompt': ?preferredReviewPrompt,
    'openFileLinksInPreview': openFileLinksInPreview,
    'defaultMarkdownPreviewPluginId': defaultMarkdownPreviewPluginId,
    'externalEditorPreset': externalEditorPreset.wireValue,
    'externalEditorCustomCommand': ?externalEditorCustomCommand,
    'showImageThumbnails': showImageThumbnails,
    'showChainOfThought': showChainOfThought,
    'disabledSkillSources': disabledSkillSources,
    'syncHubSkillsToProviders': syncHubSkillsToProviders,
    'localePreference': localePreference.wireValue,
    'customShortcuts': <String, Object?>{
      for (final MapEntry(:key, :value) in customShortcuts.entries)
        key: value?.toJson(),
    },
    'quickPromptEnabled': quickPromptEnabled,
    'quickPromptHotkey': quickPromptHotkey.toJson(),
    'quickPromptTargetMode': quickPromptTargetMode.wireValue,
    'busySubmitBehavior': busySubmitBehavior.wireValue,
    'persistPromptQueue': persistPromptQueue,
    'webChipPresetsEnabled': webChipPresetsEnabled,
    'webChipIconPreference': webChipIconPreference.wireValue,
    'disabledWebChipPlugins': disabledWebChipPlugins,
    'customWebChipRules': customWebChipRules
        .map((r) => r.toJson())
        .toList(growable: false),
    'interactiveWebChipsEnabled': interactiveWebChipsEnabled,
    'webChipLiveFetchEnabled': webChipLiveFetchEnabled,
    'webChipUseLocalGhCli': webChipUseLocalGhCli,
    'builtInBrowserEnabled': builtInBrowserEnabled,
    'openWebLinksInBuiltInBrowser': openWebLinksInBuiltInBrowser,
    'browserImportConsentGranted': browserImportConsentGranted,
    'preferredBrowserImportSource': preferredBrowserImportSource.wireValue,
    'preferredBrowserProfileDir': ?preferredBrowserProfileDir,
    'cdpAttachEnabled': cdpAttachEnabled,
    'cdpEndpointUrl': cdpEndpointUrl,
    'browserMcpEnabled': browserMcpEnabled,
    'browserMcpProvider': browserMcpProvider.wireValue,
    'chromeDevToolsAutoConnect': chromeDevToolsAutoConnect,
    'builtInBrowserCdpPort': builtInBrowserCdpPort,
    'browserBlockedDomains': browserBlockedDomains,
    'proxyMode': proxyMode.wireValue,
    'proxyEnabled': proxyEnabled,
    'proxyUrl': proxyUrl,
    'proxyApplyToBuiltInBrowser': proxyApplyToBuiltInBrowser,
    'builtInBrowserProxyBypassDomains': builtInBrowserProxyBypassDomains,
    'agyUseCustomApi': agyUseCustomApi,
    'agyApiKey': agyApiKey,
    'agyBaseUrl': agyBaseUrl,
    'petEnabled': petEnabled,
    'petGodotPath': petGodotPath,
    'petRuntimePath': petRuntimePath,
    'petPackPath': petPackPath,
    'petPreset': petPreset,
    'petHudAnchor': petHudAnchor,
    'petHudScriptPath': petHudScriptPath,
    'petSleepMinutes': petSleepMinutes,
    'petWindowX': ?petWindowX,
    'petWindowY': ?petWindowY,
    'petScale': petScale,
    'petAlwaysOnTop': petAlwaysOnTop,
    'petAudioEnabled': petAudioEnabled,
    'petAudioVolume': petAudioVolume,
    'petAudioMuteWhenFocused': petAudioMuteWhenFocused,
    'petRecentPacks': petRecentPacks,
    'computerUseEnabled': computerUseEnabled,
    'computerUseTier': computerUseTier.wireValue,
    'computerUseBackend': computerUseBackend.wireValue,
    'computerUseCustomCommand': computerUseCustomCommand,
    'computerUseCustomArgs': computerUseCustomArgs,
    'computerUseCuaMode': computerUseCuaMode.wireValue,
    'computerUseCuaSandboxName': computerUseCuaSandboxName,
    'computerUseCuaDirectUrl': computerUseCuaDirectUrl,
    'computerUseCuaDirectTarget': computerUseCuaDirectTarget,
    'computerUseCuaDirectToken': computerUseCuaDirectToken,
    'computerUseRequireApproval': computerUseRequireApproval,
    'computerUsePauseOnMouseMove': computerUsePauseOnMouseMove,
    'computerUseMcpEnabled': computerUseMcpEnabled,
    'computerUseBlockedApps': computerUseBlockedApps,
    'showTelemetryStatusBar': showTelemetryStatusBar,
    if (modelCompactionPolicies.isNotEmpty)
      'modelCompactionPolicies': <String, Object?>{
        for (final MapEntry(:key, :value) in modelCompactionPolicies.entries)
          key: value.toJson(),
      },
  };
}

/// Loads, holds, and persists [AppSettings] via [JsonStore].
final class SettingsService extends ChangeNotifier
    implements AgentSettingsPort {
  SettingsService({
    required this._store,
    AppSettings initial = const AppSettings(),
  }) : _settings = initial;

  final JsonStore _store;
  AppSettings _settings;
  bool _loaded = false;

  @override
  AppSettings get settings => _settings;
  bool get isLoaded => _loaded;

  /// Loads settings from disk, falling back to defaults if absent or unreadable.
  Future<void> load() async {
    try {
      final raw = await _store.read();
      if (raw != null) {
        _settings = AppSettings.fromJson(raw);
      }
    } catch (_) {
      // Keep default settings if the stored file is malformed.
    } finally {
      _loaded = true;
      notifyListeners();
    }
  }

  /// Applies [mutate], notifies listeners immediately, and persists to disk.
  Future<void> update(AppSettings Function(AppSettings current) mutate) async {
    final next = mutate(_settings);
    _settings = next;
    notifyListeners();
    await _store.write(next.toJson());
  }

  /// Sets or clears the executable override for [agentId].
  Future<void> setAgentExecutablePath(String agentId, String? path) {
    final trimmed = path?.trim();
    return update((current) {
      final map = Map<String, String>.of(current.agentExecutablePaths);
      if (trimmed == null || trimmed.isEmpty) {
        map.remove(agentId);
      } else {
        map[agentId] = trimmed;
      }
      return current.copyWith(
        agentExecutablePaths: Map<String, String>.unmodifiable(map),
      );
    });
  }

  /// Sets or clears the default workspace path.
  Future<void> setDefaultWorkspace(String? path) {
    final trimmed = path?.trim();
    return update(
      (current) => trimmed == null || trimmed.isEmpty
          ? current.copyWith(clearDefaultWorkspace: true)
          : current.copyWith(defaultWorkspace: trimmed),
    );
  }

  /// Updates the user-selectable accent color identifier.
  Future<void> setAccentColorId(String accentColorId) =>
      update((current) => current.copyWith(accentColorId: accentColorId));

  /// Updates the light/dark/system theme preference.
  Future<void> setThemePreference(ThemePreference preference) =>
      update((current) => current.copyWith(themePreference: preference));

  /// Marks the first-run Agents onboarding card as completed.
  Future<void> markFirstRunCompleted() =>
      update((current) => current.copyWith(hasCompletedFirstRun: true));

  /// Saves or clears the preferred model ID so new sessions reuse it when
  /// offered. When [agentId] is supplied, also persists per-agent memory.
  Future<void> setPreferredModelId(String? modelId, {String? agentId}) {
    final trimmed = modelId?.trim();
    return update((current) {
      final map = Map<String, String>.of(current.preferredModelByAgent);
      if (trimmed == null || trimmed.isEmpty) {
        if (agentId != null) map.remove(agentId);
        return current.copyWith(
          clearPreferredModelId:
              agentId == null || agentId == current.defaultAgentId,
          preferredModelByAgent: Map<String, String>.unmodifiable(map),
        );
      }
      if (agentId != null) map[agentId] = trimmed;
      return current.copyWith(
        preferredModelId: trimmed,
        preferredModelByAgent: Map<String, String>.unmodifiable(map),
      );
    });
  }

  /// Saves or clears the preferred thinking effort level so new sessions reuse
  /// it. When [agentId] is supplied, also persists per-agent memory.
  Future<void> setPreferredThoughtLevel(String? level, {String? agentId}) {
    final trimmed = level?.trim();
    return update((current) {
      final map = Map<String, String>.of(current.preferredThoughtLevelByAgent);
      if (trimmed == null || trimmed.isEmpty) {
        if (agentId != null) map.remove(agentId);
        return current.copyWith(
          clearPreferredThoughtLevel:
              agentId == null || agentId == current.defaultAgentId,
          preferredThoughtLevelByAgent: Map<String, String>.unmodifiable(map),
        );
      }
      if (agentId != null) map[agentId] = trimmed;
      return current.copyWith(
        preferredThoughtLevel: trimmed,
        preferredThoughtLevelByAgent: Map<String, String>.unmodifiable(map),
      );
    });
  }

  /// Saves or clears the preferred approval / execution mode ID so new sessions
  /// reuse it. When [agentId] is supplied, also persists per-agent memory.
  Future<void> setPreferredModeId(String? modeId, {String? agentId}) {
    final trimmed = modeId?.trim();
    return update((current) {
      final map = Map<String, String>.of(current.preferredModeByAgent);
      if (trimmed == null || trimmed.isEmpty) {
        if (agentId != null) map.remove(agentId);
        return current.copyWith(
          clearPreferredModeId:
              agentId == null || agentId == current.defaultAgentId,
          preferredModeByAgent: Map<String, String>.unmodifiable(map),
        );
      }
      if (agentId != null) map[agentId] = trimmed;
      return current.copyWith(
        preferredModeId: trimmed,
        preferredModeByAgent: Map<String, String>.unmodifiable(map),
      );
    });
  }

  /// Toggles the optional independent Glow Layer on or off.
  Future<void> setGlowEffectsEnabled(bool enabled) =>
      update((current) => current.copyWith(glowEffectsEnabled: enabled));

  /// Selects the active file icon pack (`catppuccin` or `minimal`).
  Future<void> setFileIconThemeId(String themeId) =>
      update((current) => current.copyWith(fileIconThemeId: themeId));

  /// Selects the active empty-state atmosphere backdrop plugin (`kepler-orbital`,
  /// `minimal-halo`, or `none`).
  Future<void> setAtmospherePluginId(String pluginId) =>
      update((current) => current.copyWith(atmospherePluginId: pluginId));

  /// Updates a single plugin-level option for the atmosphere backdrop.
  Future<void> setAtmospherePluginOption(String key, String value) => update(
    (current) => current.copyWith(
      atmospherePluginOptions: <String, String>{
        ...current.atmospherePluginOptions,
        key: value,
      },
    ),
  );

  /// Saves the user-resized left sidebar width.
  Future<void> setSidebarWidth(double width) => update(
    (current) => current.copyWith(sidebarWidth: width.clamp(180.0, 420.0)),
  );

  /// Saves the user-resized right context panel width.
  Future<void> setContextPanelWidth(double width) => update(
    (current) =>
        current.copyWith(contextPanelWidth: width.clamp(280.0, 1200.0)),
  );

  /// Updates the default ACP agent provider ID for new sessions.
  @override
  Future<void> setDefaultAgentId(String agentId) =>
      update((current) => current.copyWith(defaultAgentId: agentId));

  /// Toggles developer diagnostics (ACP event stream, cache stats, storage telemetry).
  Future<void> setDeveloperDiagnosticsEnabled(bool enabled) => update(
    (current) => current.copyWith(developerDiagnosticsEnabled: enabled),
  );

  /// Persists the user's preferred `Fork & Review` reviewer model & options.
  Future<void> saveReviewPreferences({
    String? agentId,
    String? modelId,
    String? thoughtLevel,
    String? modeId,
    bool? includeSummary,
    bool? includeDiffs,
    bool? includeTerminal,
    String? promptTemplate,
    bool clearPromptTemplate = false,
  }) => update(
    (current) => current.copyWith(
      preferredReviewAgentId: agentId ?? current.preferredReviewAgentId,
      preferredReviewModelId: modelId ?? current.preferredReviewModelId,
      preferredReviewThoughtLevel:
          thoughtLevel ?? current.preferredReviewThoughtLevel,
      preferredReviewModeId: modeId ?? current.preferredReviewModeId,
      preferredReviewIncludeSummary:
          includeSummary ?? current.preferredReviewIncludeSummary,
      preferredReviewIncludeDiffs:
          includeDiffs ?? current.preferredReviewIncludeDiffs,
      preferredReviewIncludeTerminal:
          includeTerminal ?? current.preferredReviewIncludeTerminal,
      preferredReviewPrompt: promptTemplate,
      clearPreferredReviewPrompt: clearPromptTemplate,
    ),
  );

  Future<void> setOpenFileLinksInPreview(bool enabled) =>
      update((current) => current.copyWith(openFileLinksInPreview: enabled));

  Future<void> setDefaultMarkdownPreviewPluginId(String pluginId) => update(
    (current) => current.copyWith(defaultMarkdownPreviewPluginId: pluginId),
  );

  Future<void> setExternalEditorPreset(ExternalEditorPreset preset) =>
      update((current) => current.copyWith(externalEditorPreset: preset));

  Future<void> setExternalEditorCustomCommand(String? command) {
    final trimmed = command?.trim();
    return update(
      (current) => trimmed == null || trimmed.isEmpty
          ? current.copyWith(clearExternalEditorCustomCommand: true)
          : current.copyWith(externalEditorCustomCommand: trimmed),
    );
  }

  Future<void> setShowImageThumbnails(bool enabled) =>
      update((current) => current.copyWith(showImageThumbnails: enabled));

  /// Toggles visibility of model chain-of-thought (`ThoughtEntry`) blocks across
  /// transcripts and side branches without altering stored entries.
  Future<void> setShowChainOfThought(bool enabled) =>
      update((current) => current.copyWith(showChainOfThought: enabled));

  Future<void> setSkillSourceEnabled(String sourceId, bool enabled) => update((
    current,
  ) {
    final next = Set<String>.of(current.disabledSkillSources);
    if (enabled) {
      next.remove(sourceId);
    } else {
      next.add(sourceId);
    }
    return current.copyWith(
      disabledSkillSources: List<String>.unmodifiable(next.toList()..sort()),
    );
  });

  /// Toggles opt-in projection of `~/.polyglot/skills` into `~/.agents/skills`
  /// and installed native provider skill directories.
  Future<void> setSyncHubSkillsToProviders(bool enabled) =>
      update((current) => current.copyWith(syncHubSkillsToProviders: enabled));

  /// Updates the display language preference (`system`, `en`, `zh-Hans`).
  Future<void> setLocalePreference(LocalePreference preference) =>
      update((current) => current.copyWith(localePreference: preference));

  /// Persists a custom shortcut binding for [commandId] (or explicit `null` to
  /// unbind). Optionally clears a conflicting [clearConflictCommandId] in the
  /// same atomic settings write.
  Future<void> setCustomShortcut(
    String commandId,
    ShortcutDescriptor? shortcut, {
    ShortcutDescriptor? defaultShortcut,
    String? clearConflictCommandId,
  }) => update((current) {
    final next = Map<String, ShortcutDescriptor?>.of(current.customShortcuts);
    if (clearConflictCommandId != null && clearConflictCommandId != commandId) {
      next[clearConflictCommandId] = null;
    }
    if (shortcut == defaultShortcut) {
      next.remove(commandId);
    } else {
      next[commandId] = shortcut;
    }
    return current.copyWith(
      customShortcuts: Map<String, ShortcutDescriptor?>.unmodifiable(next),
    );
  });

  /// Restores [commandId] to its built-in default shortcut.
  Future<void> resetCustomShortcut(String commandId) => update((current) {
    if (!current.customShortcuts.containsKey(commandId)) return current;
    final next = Map<String, ShortcutDescriptor?>.of(current.customShortcuts)
      ..remove(commandId);
    return current.copyWith(
      customShortcuts: Map<String, ShortcutDescriptor?>.unmodifiable(next),
    );
  });

  /// Restores every customized in-app shortcut to its built-in default.
  Future<void> resetAllCustomShortcuts() => update(
    (current) => current.copyWith(
      customShortcuts: const <String, ShortcutDescriptor?>{},
    ),
  );

  /// Enables or disables the global Quick-Prompt floating window hotkey.
  Future<void> setQuickPromptEnabled(bool enabled) =>
      update((current) => current.copyWith(quickPromptEnabled: enabled));

  /// Updates the global OS hotkey used to toggle Quick-Prompt.
  Future<void> setQuickPromptHotkey(ShortcutDescriptor hotkey) =>
      update((current) => current.copyWith(quickPromptHotkey: hotkey));

  /// Resets the global Quick-Prompt hotkey to `Alt+Space` / `⌥Space`.
  Future<void> resetQuickPromptHotkey() => update(
    (current) =>
        current.copyWith(quickPromptHotkey: DefaultShortcuts.quickPrompt),
  );

  /// Updates the default target thread mode when opening Quick-Prompt.
  Future<void> setQuickPromptTargetMode(QuickPromptTargetMode mode) =>
      update((current) => current.copyWith(quickPromptTargetMode: mode));

  Future<void> setBusySubmitBehavior(BusySubmitBehavior behavior) =>
      update((current) => current.copyWith(busySubmitBehavior: behavior));

  Future<void> setPersistPromptQueue(bool enabled) =>
      update((current) => current.copyWith(persistPromptQueue: enabled));

  Future<void> setWebChipPresetsEnabled(bool enabled) =>
      update((current) => current.copyWith(webChipPresetsEnabled: enabled));

  Future<void> setWebChipIconPreference(WebChipIconPreference preference) =>
      update((current) => current.copyWith(webChipIconPreference: preference));

  Future<void> setWebChipPluginEnabled(String pluginId, bool enabled) =>
      update((current) {
        final next = Set<String>.of(current.disabledWebChipPlugins);
        if (enabled) {
          next.remove(pluginId);
        } else {
          next.add(pluginId);
        }
        return current.copyWith(
          disabledWebChipPlugins: List<String>.unmodifiable(
            next.toList()..sort(),
          ),
        );
      });

  Future<void> upsertCustomWebChipRule(WebChipCustomRuleConfig rule) => update((
    current,
  ) {
    final list = List<WebChipCustomRuleConfig>.of(current.customWebChipRules);
    final idx = list.indexWhere((r) => r.id == rule.id);
    if (idx >= 0) {
      list[idx] = rule;
    } else {
      list.add(rule);
    }
    return current.copyWith(
      customWebChipRules: List<WebChipCustomRuleConfig>.unmodifiable(list),
    );
  });

  Future<void> removeCustomWebChipRule(String ruleId) => update(
    (current) => current.copyWith(
      customWebChipRules: List<WebChipCustomRuleConfig>.unmodifiable(
        current.customWebChipRules.where((r) => r.id != ruleId),
      ),
    ),
  );

  /// Binds a self-hosted or custom domain [hostPattern] (e.g. `git.corp.dev`,
  /// `*.corp.dev`, or a pasted URL) to a built-in preset [presetId] such as
  /// `'gitlab'`, `'github'`, `'bitbucket'`, `'codeberg'`, or `'jira'`.
  ///
  /// Re-adding the same normalized host pattern for the same preset updates and
  /// re-enables the existing rule instead of creating duplicates.
  Future<void> addSelfHostedWebChipDomain({
    required String presetId,
    required String hostPattern,
    required String presetDisplayName,
    String? siteLabel,
  }) {
    final normalizedPreset = presetId.trim().toLowerCase();
    final normalizedHost = WebChipCustomRuleConfig.normalizeHostPattern(
      hostPattern,
    );
    if (normalizedPreset.isEmpty || normalizedHost.isEmpty) {
      return Future<void>.value();
    }
    final trimmedLabel = siteLabel?.trim();
    final explicitSiteLabel = trimmedLabel != null && trimmedLabel.isNotEmpty
        ? trimmedLabel
        : null;
    return update((current) {
      final list = List<WebChipCustomRuleConfig>.of(current.customWebChipRules);
      final existingIdx = list.indexWhere(
        (r) =>
            r.presetId == normalizedPreset &&
            WebChipCustomRuleConfig.normalizeHostPattern(r.hostPattern) ==
                normalizedHost,
      );
      if (existingIdx >= 0) {
        list[existingIdx] = list[existingIdx].copyWith(
          name: explicitSiteLabel ?? presetDisplayName,
          hostPattern: normalizedHost,
          siteLabel: explicitSiteLabel,
          clearSiteLabel: explicitSiteLabel == null,
          enabled: true,
        );
      } else {
        list.add(
          WebChipCustomRuleConfig(
            id: 'alias-$normalizedPreset-${DateTime.now().microsecondsSinceEpoch}',
            name: explicitSiteLabel ?? presetDisplayName,
            hostPattern: normalizedHost,
            presetId: normalizedPreset,
            siteLabel: explicitSiteLabel,
            enabled: true,
          ),
        );
      }
      return current.copyWith(
        customWebChipRules: List<WebChipCustomRuleConfig>.unmodifiable(list),
      );
    });
  }

  Future<void> setInteractiveWebChipsEnabled(bool enabled) => update(
    (current) => current.copyWith(interactiveWebChipsEnabled: enabled),
  );

  Future<void> setWebChipLiveFetchEnabled(bool enabled) =>
      update((current) => current.copyWith(webChipLiveFetchEnabled: enabled));

  Future<void> setWebChipUseLocalGhCli(bool enabled) =>
      update((current) => current.copyWith(webChipUseLocalGhCli: enabled));

  Future<void> setBuiltInBrowserEnabled(bool enabled) =>
      update((current) => current.copyWith(builtInBrowserEnabled: enabled));

  Future<void> setOpenWebLinksInBuiltInBrowser(bool enabled) => update(
    (current) => current.copyWith(openWebLinksInBuiltInBrowser: enabled),
  );

  Future<void> setBrowserImportConsentGranted(bool granted) => update(
    (current) => current.copyWith(browserImportConsentGranted: granted),
  );

  Future<void> setPreferredBrowserProfile({
    required BrowserImportSource source,
    String? profileDir,
  }) => update(
    (current) => current.copyWith(
      preferredBrowserImportSource: source,
      preferredBrowserProfileDir: profileDir,
      clearPreferredBrowserProfileDir: profileDir == null,
    ),
  );

  Future<void> setCdpAttachEnabled(bool enabled) =>
      update((current) => current.copyWith(cdpAttachEnabled: enabled));

  Future<void> setCdpEndpointUrl(String url) => update(
    (current) => current.copyWith(
      cdpEndpointUrl: url.trim().isEmpty
          ? AppSettings.defaultCdpEndpointUrl
          : url.trim(),
    ),
  );

  Future<void> setBrowserMcpEnabled(bool enabled) =>
      update((current) => current.copyWith(browserMcpEnabled: enabled));

  Future<void> setBrowserMcpProvider(BrowserMcpProvider provider) =>
      update((current) => current.copyWith(browserMcpProvider: provider));

  Future<void> setChromeDevToolsAutoConnect(bool enabled) =>
      update((current) => current.copyWith(chromeDevToolsAutoConnect: enabled));

  Future<void> setBuiltInBrowserCdpPort(int port) => update(
    (current) =>
        current.copyWith(builtInBrowserCdpPort: port.clamp(1024, 65535)),
  );

  Future<void> setBrowserBlockedDomains(List<String> domains) => update(
    (current) => current.copyWith(
      browserBlockedDomains: List<String>.unmodifiable(
        domains.map((d) => d.trim().toLowerCase()).where((d) => d.isNotEmpty),
      ),
    ),
  );

  Future<void> setProxyMode(AppProxyMode mode) =>
      update((current) => current.copyWith(proxyMode: mode));

  Future<void> setProxyEnabled(bool enabled) => update(
    (current) => current.copyWith(
      proxyMode: enabled ? AppProxyMode.custom : AppProxyMode.inherit,
    ),
  );

  Future<void> setProxyUrl(String url) =>
      update((current) => current.copyWith(proxyUrl: url.trim()));

  Future<void> setProxyApplyToBuiltInBrowser(bool apply) =>
      update((current) => current.copyWith(proxyApplyToBuiltInBrowser: apply));

  Future<void> setBuiltInBrowserProxyBypassDomains(List<String> domains) =>
      update((current) {
        final seen = <String>{};
        final normalized = <String>[];
        for (final raw in domains) {
          final entry = raw.trim().toLowerCase();
          if (entry.isEmpty || !seen.add(entry)) continue;
          normalized.add(entry);
        }
        return current.copyWith(
          builtInBrowserProxyBypassDomains: List<String>.unmodifiable(
            normalized,
          ),
        );
      });

  Future<void> setComputerUseEnabled(bool enabled) =>
      update((current) => current.copyWith(computerUseEnabled: enabled));

  Future<void> setComputerUseTier(ComputerUseTier tier) =>
      update((current) => current.copyWith(computerUseTier: tier));

  Future<void> setComputerUseBackend(ComputerUseBackendId backend) =>
      update((current) => current.copyWith(computerUseBackend: backend));

  Future<void> setComputerUseCustomCommand(String command) => update(
    (current) => current.copyWith(computerUseCustomCommand: command.trim()),
  );

  Future<void> setComputerUseCustomArgs(String args) =>
      update((current) => current.copyWith(computerUseCustomArgs: args.trim()));

  Future<void> setComputerUseCuaMode(CuaConnectionMode mode) =>
      update((current) => current.copyWith(computerUseCuaMode: mode));

  Future<void> setComputerUseCuaSandboxName(String name) => update(
    (current) => current.copyWith(computerUseCuaSandboxName: name.trim()),
  );

  Future<void> setComputerUseCuaDirectUrl(String url) => update(
    (current) => current.copyWith(computerUseCuaDirectUrl: url.trim()),
  );

  Future<void> setComputerUseCuaDirectTarget(String target) => update(
    (current) => current.copyWith(computerUseCuaDirectTarget: target.trim()),
  );

  Future<void> setComputerUseCuaDirectToken(String token) => update(
    (current) => current.copyWith(computerUseCuaDirectToken: token.trim()),
  );

  Future<void> setComputerUseRequireApproval(bool required) => update(
    (current) => current.copyWith(computerUseRequireApproval: required),
  );

  Future<void> setComputerUsePauseOnMouseMove(bool enabled) => update(
    (current) => current.copyWith(computerUsePauseOnMouseMove: enabled),
  );

  Future<void> setComputerUseMcpEnabled(bool enabled) =>
      update((current) => current.copyWith(computerUseMcpEnabled: enabled));

  Future<void> setComputerUseBlockedApps(List<String> apps) => update(
    (current) => current.copyWith(
      computerUseBlockedApps: List<String>.unmodifiable(
        apps.map((a) => a.trim()).where((a) => a.isNotEmpty),
      ),
    ),
  );

  Future<void> setLocalApiEnabled(bool enabled) =>
      update((current) => current.copyWith(localApiEnabled: enabled));

  Future<void> setCrossSessionSendEnabled(bool enabled) =>
      update((current) => current.copyWith(crossSessionSendEnabled: enabled));

  Future<void> setCrossSessionSendPolicy(CrossSessionSendPolicy policy) =>
      update((current) => current.copyWith(crossSessionSendPolicy: policy));

  Future<void> setCrossSessionMaxDepth(int depth) => update(
    (current) => current.copyWith(
      crossSessionMaxDepth: depth.clamp(1, AppSettings.maxCrossSessionMaxDepth),
    ),
  );

  Future<void> setBroadcastSingleRoundDefault(bool enabled) => update(
    (current) => current.copyWith(broadcastSingleRoundDefault: enabled),
  );

  Future<void> setDefaultBranchReturnPolicy(BranchReturnPolicy policy) =>
      update((current) => current.copyWith(defaultBranchReturnPolicy: policy));

  Future<void> setAgentAutonomousBranchingEnabled(bool enabled) => update(
    (current) => current.copyWith(agentAutonomousBranchingEnabled: enabled),
  );

  Future<void> setEnableRecentSessionDigestHook(bool enabled) => update(
    (current) => current.copyWith(enableRecentSessionDigestHook: enabled),
  );

  /// Persists the user's selected broadcast/fork Model + Effort target slots
  /// (capped at [kMaxBroadcastTargets]).
  Future<void> setSavedBroadcastTargets(List<BroadcastTargetSlot> targets) =>
      update((current) {
        final cleaned = targets
            .map(
              (slot) => BroadcastTargetSlot(
                agentId: slot.agentId.trim(),
                modelId: slot.modelId?.trim().isNotEmpty == true
                    ? slot.modelId!.trim()
                    : null,
                modelName: slot.modelName?.trim().isNotEmpty == true
                    ? slot.modelName!.trim()
                    : null,
                thoughtLevel: slot.thoughtLevel?.trim().isNotEmpty == true
                    ? slot.thoughtLevel!.trim()
                    : null,
              ),
            )
            .where((slot) => slot.agentId.isNotEmpty)
            .take(kMaxBroadcastTargets)
            .toList(growable: false);
        return current.copyWith(
          savedBroadcastTargets: List<BroadcastTargetSlot>.unmodifiable(
            cleaned,
          ),
        );
      });

  /// Persists whether the desktop user dismissed the first-time parallel
  /// branch Bypass Permission confirmation dialog (`#6`).
  Future<void> setBranchBypassConsentDismissed(bool dismissed) => update(
    (current) => current.copyWith(branchBypassConsentDismissed: dismissed),
  );

  Future<void> setProjectFolders(List<ProjectFolder> folders) => update(
    (current) => current.copyWith(
      projectFolders: List<ProjectFolder>.unmodifiable(folders),
    ),
  );

  Future<void> setAgyApiConfig({
    required bool useCustomApi,
    required String apiKey,
    required String baseUrl,
  }) => update(
    (current) => current.copyWith(
      agyUseCustomApi: useCustomApi,
      agyApiKey: apiKey.trim(),
      agyBaseUrl: baseUrl.trim(),
    ),
  );

  Future<void> setPetEnabled(bool enabled) =>
      update((current) => current.copyWith(petEnabled: enabled));

  Future<void> setPetConfig({
    bool? enabled,
    String? godotPath,
    String? runtimePath,
    String? packPath,
    String? preset,
    String? hudAnchor,
    String? hudScriptPath,
    int? sleepMinutes,
    int? windowX,
    int? windowY,
    bool clearWindowPosition = false,
    double? scale,
    bool? alwaysOnTop,
    bool? audioEnabled,
    double? audioVolume,
    bool? audioMuteWhenFocused,
    List<String>? recentPacks,
  }) => update(
    (current) => current.copyWith(
      petEnabled: enabled,
      petGodotPath: godotPath?.trim(),
      petRuntimePath: runtimePath?.trim(),
      petPackPath: packPath?.trim(),
      petPreset: preset?.trim().toLowerCase(),
      petHudAnchor: hudAnchor?.trim().toLowerCase(),
      petHudScriptPath: hudScriptPath?.trim(),
      petSleepMinutes: sleepMinutes?.clamp(0, 120),
      petWindowX: windowX,
      petWindowY: windowY,
      clearPetWindowPosition: clearWindowPosition,
      petScale: scale?.clamp(AppSettings.minPetScale, AppSettings.maxPetScale),
      petAlwaysOnTop: alwaysOnTop,
      petAudioEnabled: audioEnabled,
      petAudioVolume: audioVolume?.clamp(0.0, 1.0),
      petAudioMuteWhenFocused: audioMuteWhenFocused,
      petRecentPacks: recentPacks,
    ),
  );

  Future<void> recordRecentPetPack(String packPath) => update((current) {
    final clean = packPath.trim();
    if (clean.isEmpty) return current;
    final next = <String>[
      clean,
      ...current.petRecentPacks.where((e) => e.trim() != clean),
    ].take(8).toList(growable: false);
    return current.copyWith(petRecentPacks: next);
  });

  Future<void> removeRecentPetPack(String packPath) => update((current) {
    final clean = packPath.trim();
    final next = current.petRecentPacks
        .where((e) => e.trim() != clean)
        .toList(growable: false);
    return current.copyWith(petRecentPacks: next);
  });

  Future<void> setPetWindowPosition(int x, int y) =>
      update((current) => current.copyWith(petWindowX: x, petWindowY: y));

  Future<void> clearPetWindowPosition() =>
      update((current) => current.copyWith(clearPetWindowPosition: true));

  Future<void> setHubRelayConfig({
    bool? enabled,
    String? url,
    String? token,
    String? deviceId,
    String? deviceName,
    String? nodeId,
    bool? shareLocalNode,
    String? irohRelayUrl,
  }) {
    final normalizedIrohRelayUrl = irohRelayUrl != null
        ? AppSettings.validateIrohRelayUrl(irohRelayUrl)
        : null;
    return update(
      (current) => current.copyWith(
        hubRelayEnabled: enabled,
        hubRelayUrl: url?.trim(),
        hubRelayToken: token?.trim(),
        hubRelayDeviceId: deviceId?.trim(),
        hubRelayDeviceName: deviceName?.trim(),
        hubRelayNodeId: nodeId?.trim(),
        hubRelayShareLocalNode: shareLocalNode,
        irohRelayUrl: normalizedIrohRelayUrl,
      ),
    );
  }

  /// Validates and persists the optional self-hosted `https://` iroh-relay URL
  /// (`PLG-43`). Pass an empty string to disable the iroh P2P listener.
  Future<void> setIrohRelayUrl(String url) =>
      setHubRelayConfig(irohRelayUrl: url);

  Future<void> clearHubRelayPairing() => update(
    (current) => current.copyWith(
      hubRelayEnabled: false,
      hubRelayToken: '',
      hubRelayDeviceId: '',
      hubRelayNodeId: '',
    ),
  );
}
