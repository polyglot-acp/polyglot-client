import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart' show ValueChanged;
import 'package:path/path.dart' as p;

import '../infra/app_paths.dart';
import '../infra/log_buffer.dart';
import '../infra/process_runner.dart';
import 'agent_connection.dart';
import 'agent_detector.dart';
import 'agent_profile.dart';
import 'agent_quota.dart';
import 'composer_attachment.dart';

/// Normalized configuration slots exposed across heterogeneous ACP agents.
enum AgentConfigSlot {
  model,
  thoughtLevel,
  speed,
  mode,
  collaborationMode,
}

/// Cached, schema-driven capability snapshot for one ACP agent provider.
///
/// Persisted in SQLite (`agent_capabilities_cache`) so Polyglot renders exact
/// models, lunar effort scales, modes, and slash commands immediately on launch
/// at `~0%` idle CPU before spawning any child process.
final class AgentCapabilityProfile {
  const AgentCapabilityProfile({
    required this.agentId,
    this.agentName,
    this.agentVersion,
    this.tierLabel,
    this.capabilities = const AgentCapabilities(),
    this.configOptions = const [],
    this.thoughtLevelByModel = const {},
    this.authMethods = const [],
    this.commands = const [],
    this.updatedAt,
  });

  factory AgentCapabilityProfile.fromJson(Map<String, Object?> json) {
    final capsRaw = json['capabilities'];
    final caps = capsRaw is Map<Object?, Object?>
        ? AgentCapabilities.fromJson(capsRaw.cast<String, Object?>())
        : const AgentCapabilities();

    final cfgRaw = json['configOptions'];
    final cfg = cfgRaw is List<Object?>
        ? cfgRaw
              .whereType<Map<Object?, Object?>>()
              .map((m) => ConfigOption.fromJson(m.cast<String, Object?>()))
              .toList(growable: false)
        : const <ConfigOption>[];

    final thoughtMapRaw = json['thoughtLevelByModel'];
    final thoughtMap = <String, ConfigOption?>{};
    if (thoughtMapRaw is Map<Object?, Object?>) {
      for (final entry in thoughtMapRaw.entries) {
        final key = entry.key;
        if (key is! String || key.isEmpty) continue;
        final val = entry.value;
        if (val == null) {
          thoughtMap[key] = null;
        } else if (val is Map<Object?, Object?>) {
          thoughtMap[key] = ConfigOption.fromJson(val.cast<String, Object?>());
        }
      }
    }

    final authRaw = json['authMethods'];
    final auth = authRaw is List<Object?>
        ? authRaw
              .whereType<Map<Object?, Object?>>()
              .map((m) => AuthMethod.fromJson(m.cast<String, Object?>()))
              .toList(growable: false)
        : const <AuthMethod>[];

    final cmdsRaw = json['commands'];
    final cmds = cmdsRaw is List<Object?>
        ? cmdsRaw
              .whereType<Map<Object?, Object?>>()
              .map((m) => AvailableCommand.fromJson(m.cast<String, Object?>()))
              .toList(growable: false)
        : const <AvailableCommand>[];

    final updatedMs = json['updatedAtMs'];
    return AgentCapabilityProfile(
      agentId: (json['agentId'] as String?) ?? '',
      agentName: json['agentName'] as String?,
      agentVersion: json['agentVersion'] as String?,
      tierLabel: json['tierLabel'] as String?,
      capabilities: caps,
      configOptions: List<ConfigOption>.unmodifiable(cfg),
      thoughtLevelByModel: Map<String, ConfigOption?>.unmodifiable(thoughtMap),
      authMethods: List<AuthMethod>.unmodifiable(auth),
      commands: List<AvailableCommand>.unmodifiable(cmds),
      updatedAt: updatedMs is int
          ? DateTime.fromMillisecondsSinceEpoch(updatedMs)
          : null,
    );
  }

  final String agentId;
  final String? agentName;
  final String? agentVersion;
  final String? tierLabel;
  final AgentCapabilities capabilities;
  final List<ConfigOption> configOptions;

  /// Per-model reasoning/thinking-level schema discovered from live ACP
  /// responses. An explicit `null` value for a model key means that model
  /// advertises no reasoning effort control (e.g. orchestrator models).
  final Map<String, ConfigOption?> thoughtLevelByModel;
  final List<AuthMethod> authMethods;
  final List<AvailableCommand> commands;
  final DateTime? updatedAt;

  ConfigOption? optionForSlot(AgentConfigSlot slot) =>
      AgentAdapter.findOptionForSlot(configOptions, slot);

  /// Whether [thoughtLevelByModel] has an explicit entry (including `null`) for
  /// [modelId].
  bool hasThoughtLevelMetadataForModel(String? modelId) =>
      modelId != null && thoughtLevelByModel.containsKey(modelId);

  /// Resolves the reasoning/thinking-level [ConfigOption] bound to [modelId].
  ///
  /// Returns the model-specific option (or `null` when that model explicitly
  /// has no reasoning levels) if known, falling back to the provider-level
  /// slot only for unprobed models.
  ConfigOption? thoughtLevelForModel(String? modelId) {
    if (modelId != null && thoughtLevelByModel.containsKey(modelId)) {
      return thoughtLevelByModel[modelId];
    }
    return optionForSlot(AgentConfigSlot.thoughtLevel);
  }

  /// Returns [configOptions] projected for [modelId], updating the `model`
  /// selection and swapping/removing the `thoughtLevel` option to match the
  /// model's bound reasoning scale.
  List<ConfigOption> configOptionsForModel(String? modelId) {
    if (configOptions.isEmpty) return configOptions;
    final modelOpt = optionForSlot(AgentConfigSlot.model);
    final effectiveModelId =
        (modelId != null &&
            modelOpt != null &&
            modelOpt.options.any((c) => c.value == modelId))
        ? modelId
        : (modelId ?? modelOpt?.currentValue);
    final boundThought = thoughtLevelForModel(effectiveModelId);
    final existingThought = optionForSlot(AgentConfigSlot.thoughtLevel);

    final result = <ConfigOption>[];
    var insertedThought = false;
    for (final opt in configOptions) {
      if (modelOpt != null && opt.id == modelOpt.id && effectiveModelId != null) {
        if (opt.options.any((c) => c.value == effectiveModelId)) {
          result.add(opt.copyWith(currentValue: effectiveModelId));
        } else {
          result.add(opt);
        }
      } else if (existingThought != null && opt.id == existingThought.id) {
        if (boundThought != null) {
          result.add(boundThought);
          insertedThought = true;
        }
      } else {
        result.add(opt);
      }
    }
    if (!insertedThought && boundThought != null) {
      final modelIdx = modelOpt == null
          ? -1
          : result.indexWhere((o) => o.id == modelOpt.id);
      if (modelIdx >= 0) {
        result.insert(modelIdx + 1, boundThought);
      } else {
        result.add(boundThought);
      }
    }
    return List<ConfigOption>.unmodifiable(result);
  }

  int get modelCount => optionForSlot(AgentConfigSlot.model)?.options.length ?? 0;

  int get effortLevelCount =>
      optionForSlot(AgentConfigSlot.thoughtLevel)?.options.length ?? 0;

  bool get hasSpeedMode => optionForSlot(AgentConfigSlot.speed) != null;

  bool get hasCollaborationMode =>
      optionForSlot(AgentConfigSlot.collaborationMode) != null;

  AgentCapabilityProfile copyWith({
    String? agentName,
    String? agentVersion,
    String? tierLabel,
    AgentCapabilities? capabilities,
    List<ConfigOption>? configOptions,
    Map<String, ConfigOption?>? thoughtLevelByModel,
    List<AuthMethod>? authMethods,
    List<AvailableCommand>? commands,
    DateTime? updatedAt,
  }) => AgentCapabilityProfile(
    agentId: agentId,
    agentName: agentName ?? this.agentName,
    agentVersion: agentVersion ?? this.agentVersion,
    tierLabel: tierLabel ?? this.tierLabel,
    capabilities: capabilities ?? this.capabilities,
    configOptions: configOptions ?? this.configOptions,
    thoughtLevelByModel: thoughtLevelByModel ?? this.thoughtLevelByModel,
    authMethods: authMethods ?? this.authMethods,
    commands: commands ?? this.commands,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'agentId': agentId,
    'agentName': ?agentName,
    'agentVersion': ?agentVersion,
    'tierLabel': ?tierLabel,
    'capabilities': capabilities.toJson(),
    'configOptions': configOptions.map((o) => o.toJson()).toList(growable: false),
    if (thoughtLevelByModel.isNotEmpty)
      'thoughtLevelByModel': <String, Object?>{
        for (final entry in thoughtLevelByModel.entries)
          entry.key: entry.value?.toJson(),
      },
    'authMethods': authMethods.map((a) => a.toJson()).toList(growable: false),
    'commands': commands.map((c) => c.toJson()).toList(growable: false),
    if (updatedAt != null) 'updatedAtMs': updatedAt!.millisecondsSinceEpoch,
  };
}

/// Live handshake probe result used by the Custom ACP Profile Editor.
final class AgentHandshakeResult {
  const AgentHandshakeResult({
    required this.success,
    this.protocolVersion,
    this.agentName,
    this.agentVersion,
    this.loadSession = false,
    this.configOptionCount = 0,
    this.capabilityProfile,
    this.errorMessage,
  });

  final bool success;
  final int? protocolVersion;
  final String? agentName;
  final String? agentVersion;
  final bool loadSession;
  final int configOptionCount;
  final AgentCapabilityProfile? capabilityProfile;
  final String? errorMessage;
}

/// Unification contract for plugging any ACP-supported agent client into Polyglot.
///
/// Built-in adapters ([AntigravityAgentAdapter], [CodexAgentAdapter],
/// [GrokAgentAdapter]) and the universal [GenericAcpAgentAdapter] normalize
/// discovery, auth, capabilities, tier metadata, configOption slot resolution,
/// and multimodal prompt blocks.
abstract class AgentAdapter {
  const AgentAdapter(this.profile);

  final AgentProfile profile;

  String get id => profile.id;
  String get name => profile.name;
  AgentProviderKind get providerKind => profile.providerKind;
  bool get isBuiltIn => profile.isBuiltIn;

  /// Probes installation, version, and local auth readiness.
  Future<AgentDetectionResult> detect(
    ProcessRunner runner, {
    String? executableOverride,
    bool checkAuth = true,
  });

  /// Launches the ACP server and completes `initialize`.
  Future<AgentConnection> connect(
    ProcessRunner runner, {
    required String workingDirectory,
    String? executableOverride,
    LogBuffer? logBuffer,
    PermissionRequestHandler? onPermissionRequest,
    ElicitationRequestHandler? onElicitationRequest,
    ValueChanged<String>? onStderrLine,
  }) => AgentConnection.connect(
    profile: profile,
    processRunner: runner,
    workingDirectory: workingDirectory,
    executableOverride: executableOverride,
    logBuffer: logBuffer,
    onPermissionRequest: onPermissionRequest,
    onElicitationRequest: onElicitationRequest,
    onStderrLine: onStderrLine,
    initializeTimeout: connectTimeout,
  );

  /// Startup handshake timeout (npx-backed agents allow extra time for warm-up).
  Duration get connectTimeout => const Duration(seconds: 25);

  /// Whether this provider supports querying account-level rolling rate-limit
  /// windows (e.g., 5-hour and weekly subscription quotas).
  bool get supportsSubscriptionQuota => false;

  /// Whether this provider accepts Streamable HTTP MCP servers (`type: 'http'`)
  /// in `session/new` / `session/resume` / `session/load`.
  ///
  /// Defaults to the advertised ACP [AgentCapabilities.mcpCapabilities.http]
  /// flag; providers like Antigravity (`agy acp`) that accept HTTP MCP servers
  /// without advertising `mcpCapabilities` in `initialize` override this.
  bool supportsHttpMcp(AgentCapabilities capabilities) =>
      capabilities.mcpCapabilities.http;

  /// Capability probe for native mid-turn prompt steering without first
  /// cancelling the active turn.
  ///
  /// Defaults to inspecting `sessionCapabilities.steer` (or `_meta.steer`)
  /// reported during `initialize`; individual provider adapters may override
  /// this hook if they expose a provider-specific steer RPC.
  bool supportsNativeSteer(AgentCapabilities capabilities) {
    if (capabilities.sessionCapabilities.steer) return true;
    final meta = capabilities.meta;
    if (meta == null) return false;
    final raw = meta['steer'] ?? meta['supportsSteer'] ?? meta['midTurnSteer'];
    return raw != null && raw != false;
  }

  /// Resolves the JSON-RPC method name used for native mid-turn steering.
  String nativeSteerMethod(AgentCapabilities capabilities) =>
      capabilities.sessionCapabilities.steerMethod ?? 'session/steer';

  /// Attempts native mid-turn prompt steering when [supportsNativeSteer] is
  /// true. Returns `true` if the agent accepted the steer RPC natively, or
  /// `false` so [SessionController] falls back seamlessly to universal ACP
  /// cancel-and-send (`session/cancel` -> settle -> `session/prompt`).
  Future<bool> tryNativeSteer({
    required AcpClient client,
    required String sessionId,
    required List<ContentBlock> blocks,
    required AgentCapabilities capabilities,
  }) async {
    if (!supportsNativeSteer(capabilities)) return false;
    return client.steerPrompt(
      sessionId: sessionId,
      prompt: blocks,
      method: nativeSteerMethod(capabilities),
    );
  }

  /// Fetches the live subscription quota snapshot for this provider, or `null`
  /// if unsupported. Implementations should consume zero LLM tokens.
  Future<AgentQuotaSnapshot?> fetchUsageQuota(
    ProcessRunner runner, {
    String? executableOverride,
    String? workingDirectory,
    String? tierLabel,
    LogBuffer? logBuffer,
  }) async => null;

  /// Optional CLI logout fallback when the ACP server does not advertise
  /// `agentCapabilities.auth.logout` (e.g., `grok logout`).
  Future<bool> logoutViaCli(
    ProcessRunner runner, {
    String? executableOverride,
  }) async => false;

  /// Normalizes live `configOptions` returned by `session/new`,
  /// `session/set_config_option`, or `config_option_update` (no-op by default).
  List<ConfigOption> normalizeConfigOptions(List<ConfigOption> options) =>
      options;

  /// Extracts normalized [ConfigOption]s from live `initialize` / `session/new`
  /// payloads (preferring explicit `configOptions`, with provider-specific
  /// normalization when an agent reports `models`, `modes`, or `_meta`).
  List<ConfigOption> extractConfigOptions({
    InitializeResult? initResult,
    SessionNewResult? sessionResult,
  }) => normalizeConfigOptions(sessionResult?.configOptions ?? const []);

  /// Extracts advertised slash commands from live `initialize` / `session/new`
  /// metadata when an agent reports them ahead of `available_commands_update`.
  List<AvailableCommand> extractCommands({
    InitializeResult? initResult,
    SessionNewResult? sessionResult,
  }) => const [];

  /// Extracts subscription/account tier label when advertised by this agent.
  String? extractTierLabel({
    InitializeResult? initResult,
    SessionNewResult? sessionResult,
    AgentDetectionResult? detection,
  }) => sessionResult?.tierName ?? detection?.tierLabel;

  /// Converts user prompt text + uniform attachments into ACP [ContentBlock]s.
  Future<List<ContentBlock>> buildPromptBlocks({
    required String text,
    required List<ComposerAttachment> attachments,
    required PromptCapabilities capabilities,
  }) async {
    final blocks = <ContentBlock>[];
    final contextNotes = <String>[];

    for (final att in attachments) {
      switch (att.kind) {
        case ComposerAttachmentKind.image:
          var bytes = att.bytes;
          if (bytes == null && att.path != null) {
            try {
              final f = File(att.path!);
              if (await f.exists()) {
                bytes = await f.readAsBytes();
              }
            } catch (_) {
              // Unreadable image path; fall back to text note below.
            }
          }
          if (bytes != null && capabilities.image) {
            blocks.add(
              ImageContent(
                data: base64Encode(bytes),
                mimeType: att.mimeType ?? 'image/png',
                uri: att.path != null ? Uri.file(att.path!).toString() : null,
              ),
            );
          } else {
            contextNotes.add('[Attached image: ${att.displayName}]');
          }
        case ComposerAttachmentKind.file:
          final path = att.path;
          if (path == null) continue;
          final uri = Uri.file(path).toString();
          String? inlineText;
          try {
            final f = File(path);
            if (await f.exists()) {
              final len = await f.length();
              if (len <= 120 * 1024) {
                inlineText = await f.readAsString();
              }
            }
          } catch (_) {
            // Binary or unreadable file: fall back to resource link.
          }
          if (capabilities.embeddedContext && inlineText != null) {
            blocks.add(
              EmbeddedResourceContent(uri: uri, text: inlineText),
            );
          } else {
            blocks.add(
              ResourceLinkContent(
                uri: uri,
                name: att.relativePath ?? att.displayName,
                size: att.byteSize,
              ),
            );
          }
        case ComposerAttachmentKind.folder:
          final path = att.path;
          if (path == null) continue;
          blocks.add(
            ResourceLinkContent(
              uri: Uri.file(path).toString(),
              name: att.relativePath ?? att.displayName,
              description: 'Workspace folder reference',
            ),
          );
        case ComposerAttachmentKind.session:
          final note = _formatSessionReferenceBlock(
            att,
            effectiveNodeId: att.sourceNodeId,
            effectiveNodeName: att.sourceNodeName,
          );
          if (note != null) contextNotes.add(note);
        case ComposerAttachmentKind.quote:
          final note = _formatQuoteBlock(att);
          if (note != null) contextNotes.add(note);
      }
    }

    final finalText = contextNotes.isEmpty
        ? text
        : '${contextNotes.join('\n\n')}\n\n$text';
    blocks.insert(0, TextContent(finalText));
    return List<ContentBlock>.unmodifiable(blocks);
  }

  /// Formats composer session and quote attachments into inline XML context
  /// blocks tailored to a remote Relay node's perspective.
  ///
  /// - References to sessions residing on [targetNodeId] omit `nodeId` so the
  ///   remote agent reads them directly from its local Polyglot MCP server.
  /// - References to sessions residing on this desktop (`sourceNodeId == null`)
  ///   stamp [localNodeId] so the remote agent reads them back across the Hub
  ///   via `polyglot_read_session(id, nodeId)` / `polyglot_read_session_diffs`.
  /// - References to sessions on a third peer node preserve that peer's
  ///   `sourceNodeId`.
  static String formatRemoteContextAttachments(
    String text,
    List<ComposerAttachment> attachments, {
    required String targetNodeId,
    String? localNodeId,
    String? localDeviceName,
  }) {
    final trimmed = text.trim();
    if (attachments.isEmpty) return trimmed;
    final contextNotes = <String>[];
    final normalizedTarget = targetNodeId.trim();
    final normalizedLocal = localNodeId?.trim();
    final normalizedLocalName = localDeviceName?.trim();

    for (final att in attachments) {
      switch (att.kind) {
        case ComposerAttachmentKind.session:
          final rawNodeId = att.sourceNodeId?.trim();
          String? effectiveNodeId;
          String? effectiveNodeName;
          var missingLocalNodeId = false;
          if (rawNodeId == null || rawNodeId.isEmpty) {
            if (normalizedLocal != null &&
                normalizedLocal.isNotEmpty &&
                normalizedLocal != normalizedTarget) {
              effectiveNodeId = normalizedLocal;
              effectiveNodeName = normalizedLocalName;
            } else if (normalizedLocal == null || normalizedLocal.isEmpty) {
              missingLocalNodeId = true;
              effectiveNodeName = normalizedLocalName;
            }
          } else if (rawNodeId != normalizedTarget) {
            effectiveNodeId = rawNodeId;
            effectiveNodeName = att.sourceNodeName;
          }
          final note = _formatSessionReferenceBlock(
            att,
            effectiveNodeId: effectiveNodeId,
            effectiveNodeName: effectiveNodeName,
            missingRemoteNodeIdHint: missingLocalNodeId,
          );
          if (note != null) contextNotes.add(note);
        case ComposerAttachmentKind.quote:
          final note = _formatQuoteBlock(att);
          if (note != null) contextNotes.add(note);
        case ComposerAttachmentKind.file:
        case ComposerAttachmentKind.folder:
        case ComposerAttachmentKind.image:
          // Local filesystem paths/bytes cannot be read by a remote machine
          // directly unless explicitly uploaded; skip silently here.
          continue;
      }
    }

    if (contextNotes.isEmpty) return trimmed;
    final body = trimmed.isNotEmpty
        ? trimmed
        : 'Inspect attached context (${contextNotes.length})';
    return '${contextNotes.join('\n\n')}\n\n$body';
  }

  static String? _formatSessionReferenceBlock(
    ComposerAttachment att, {
    String? effectiveNodeId,
    String? effectiveNodeName,
    bool missingRemoteNodeIdHint = false,
  }) {
    final sessionId = att.sourceSessionId?.trim();
    if (sessionId == null || sessionId.isEmpty) return null;
    final nodeId = effectiveNodeId?.trim();
    final nodeName = effectiveNodeName?.trim();
    final hasRemoteNode = nodeId != null && nodeId.isNotEmpty;
    final attrs = <String>[
      'id="${_escapeXmlAttr(sessionId)}"',
      'title="${_escapeXmlAttr(att.displayName)}"',
      if (hasRemoteNode) 'nodeId="${_escapeXmlAttr(nodeId)}"',
      if ((hasRemoteNode || missingRemoteNodeIdHint) &&
          nodeName != null &&
          nodeName.isNotEmpty)
        'nodeName="${_escapeXmlAttr(nodeName)}"',
      if (att.projectName != null && att.projectName!.isNotEmpty)
        'project="${_escapeXmlAttr(att.projectName!)}"',
      if (att.workspacePath != null && att.workspacePath!.isNotEmpty)
        'workspace="${_escapeXmlAttr(att.workspacePath!)}"',
    ];
    final hint = hasRemoteNode
        ? 'Use polyglot_read_session or polyglot_read_session_diffs (MCP server polyglot_app) with id="$sessionId" and nodeId="$nodeId" to inspect this remote session\'s transcript, plan, or diffs on demand.'
        : missingRemoteNodeIdHint
        ? 'Call polyglot_list_nodes (MCP server polyglot_app) to locate the originating node for id="$sessionId", then pass its nodeId to polyglot_read_session or polyglot_read_session_diffs.'
        : 'Use polyglot_read_session or polyglot_read_session_diffs (MCP server polyglot_app) with id="$sessionId" to inspect its transcript, plan, or diffs on demand.';
    return '<polyglot_referenced_session ${attrs.join(' ')}>\n'
        '$hint\n'
        '</polyglot_referenced_session>';
  }

  static String? _formatQuoteBlock(ComposerAttachment att) {
    final quoted = att.quotedText;
    if (quoted == null || quoted.trim().isEmpty) return null;
    final attrs = <String>[
      if (att.sourceSessionId != null && att.sourceSessionId!.isNotEmpty)
        'session_id="${_escapeXmlAttr(att.sourceSessionId!)}"',
      if (att.sourceEntryId != null && att.sourceEntryId!.isNotEmpty)
        'entry_id="${_escapeXmlAttr(att.sourceEntryId!)}"',
      if (att.turnIndex != null && att.turnIndex! > 0) 'turn="${att.turnIndex}"',
      if (att.agentId != null && att.agentId!.isNotEmpty)
        'agent="${_escapeXmlAttr(att.agentId!)}"',
    ];
    final openTag = attrs.isEmpty
        ? '<polyglot_quote>'
        : '<polyglot_quote ${attrs.join(' ')}>';
    return '$openTag\n${quoted.trim()}\n</polyglot_quote>';
  }

  static String _escapeXmlAttr(String raw) => raw
      .replaceAll('&', '&amp;')
      .replaceAll('"', '&quot;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  /// Resolves a normalized [AgentConfigSlot] against raw ACP [configOptions].
  static ConfigOption? findOptionForSlot(
    List<ConfigOption> options,
    AgentConfigSlot slot,
  ) {
    for (final opt in options) {
      final cat = opt.category?.toLowerCase().trim() ?? '';
      final id = opt.id.toLowerCase().trim();
      final matches = switch (slot) {
        AgentConfigSlot.model => cat == 'model' || id == 'model',
        AgentConfigSlot.thoughtLevel =>
          cat == 'thought_level' ||
              id == 'thought_level' ||
              id == 'reasoning_effort' ||
              id == 'thinking_level',
        AgentConfigSlot.speed =>
          cat == 'speed' || id == 'fast-mode' || id == 'fast_mode' || id == 'speed',
        AgentConfigSlot.mode => cat == 'mode' || id == 'mode',
        AgentConfigSlot.collaborationMode =>
          cat == 'collaboration_mode' ||
              id == 'collaboration_mode' ||
              cat == '_collaboration_mode',
      };
      if (matches) return opt;
    }
    return null;
  }

  static int? _thoughtEffortRank(String raw) {
    final key = raw.trim().toLowerCase().replaceAll(RegExp(r'[\s-]+'), '_');
    return switch (key) {
      'off' || 'none' || 'disabled' || '0' => 0,
      'minimal' || 'min' => 1,
      'low' || 'fast' || 'light' => 2,
      'medium' || 'med' || 'moderate' || 'balanced' || 'default' || 'normal' =>
        3,
      'high' || 'deep' || 'thorough' => 4,
      'xhigh' || 'extra_high' || 'extra' || 'very_high' || 'max' || 'maximum' =>
        5,
      _ => null,
    };
  }

  /// Resolves a user's preferred thinking level against [thoughtOpt]'s
  /// available choices, matching exact values first, then equivalent aliases,
  /// and finally clamping to the nearest supported effort rank (e.g. `xhigh`
  /// gracefully resolves to `high` on models capped at `high`).
  static String? resolvePreferredThoughtLevel(
    ConfigOption? thoughtOpt,
    String? preferred,
  ) {
    if (thoughtOpt == null || thoughtOpt.options.isEmpty) return null;
    final trimmed = preferred?.trim();
    if (trimmed == null || trimmed.isEmpty) return thoughtOpt.currentValue;

    for (final choice in thoughtOpt.options) {
      if (choice.value == trimmed) return choice.value;
    }
    final lower = trimmed.toLowerCase();
    for (final choice in thoughtOpt.options) {
      if (choice.value.toLowerCase() == lower) return choice.value;
    }

    final targetRank = _thoughtEffortRank(trimmed);
    if (targetRank == null) return thoughtOpt.currentValue;

    // Pick the closest ranked choice (preferring nearest lower/equal rank on tie
    // so e.g. `xhigh` (5) clamps cleanly to `high` (4)).
    ConfigOptionChoice? best;
    var bestDist = 999;
    var bestRank = -1;
    for (final choice in thoughtOpt.options) {
      final rank = _thoughtEffortRank(choice.value);
      if (rank == null) continue;
      final dist = (rank - targetRank).abs();
      if (dist < bestDist || (dist == bestDist && rank > bestRank)) {
        best = choice;
        bestDist = dist;
        bestRank = rank;
      }
    }
    return best?.value ?? thoughtOpt.currentValue;
  }

  static int? _approvalModeTier(String raw) {
    final key = raw.trim().toLowerCase().replaceAll(RegExp(r'[\s_]+'), '-');
    return switch (key) {
      'plan' || 'read-only' || 'readonly' || 'ask-only' || 'architect' => 0,
      'default' || 'ask' || 'suggest' || 'standard' || 'normal' => 1,
      'accept-edits' ||
      'acceptedits' ||
      'workspace-write' ||
      'workspace-access' ||
      'auto-edit' =>
        2,
      'auto' || 'auto-review' || 'auto-approve' => 3,
      'full-access' ||
      'danger-full-access' ||
      'yolo' ||
      'dontask' ||
      'bypasspermissions' =>
        4,
      _ => null,
    };
  }

  /// Resolves a user's preferred approval / execution mode against [modeOpt].
  ///
  /// Always preserves client-side `'bypass-permissions'` across all providers,
  /// matches exact IDs first, and otherwise maps across equivalent approval
  /// tiers when switching providers (e.g. Codex `full-access` <-> Antigravity
  /// `auto`, Codex `read-only` <-> Antigravity `plan`).
  static String? resolvePreferredModeId(
    ConfigOption? modeOpt,
    String? preferred,
  ) {
    final trimmed = preferred?.trim();
    if (trimmed == 'bypass-permissions') return 'bypass-permissions';
    if (modeOpt == null || modeOpt.options.isEmpty) {
      return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    }
    if (trimmed == null || trimmed.isEmpty) return modeOpt.currentValue;

    for (final choice in modeOpt.options) {
      if (choice.value == trimmed) return choice.value;
    }
    final lower = trimmed.toLowerCase();
    for (final choice in modeOpt.options) {
      if (choice.value.toLowerCase() == lower) return choice.value;
    }

    final targetTier = _approvalModeTier(trimmed);
    if (targetTier == null) return modeOpt.currentValue;

    // Exact semantic tier match first; if unavailable (e.g. `full-access` (4)
    // on an agent whose max is `auto` (3)), pick the nearest supported tier
    // without silently jumping from permissive back to read-only.
    ConfigOptionChoice? best;
    var bestDist = 999;
    var bestTier = -1;
    for (final choice in modeOpt.options) {
      final tier = _approvalModeTier(choice.value);
      if (tier == null) continue;
      // Never escalate a read-only/plan preference into an auto-approve tier.
      if (targetTier == 0 && tier > 1) continue;
      final dist = (tier - targetTier).abs();
      if (dist < bestDist || (dist == bestDist && tier < bestTier)) {
        best = choice;
        bestDist = dist;
        bestTier = tier;
      }
    }
    return best?.value ?? modeOpt.currentValue;
  }
}

/// Built-in adapter for Google Antigravity (`agy acp`).
final class AntigravityAgentAdapter extends AgentAdapter {
  const AntigravityAgentAdapter(super.profile, {this.environment});

  final Map<String, String>? environment;

  /// Whether this profile is configured to use Polyglot's isolated Gemini API
  /// key / custom endpoint mode (`--app-data-dir polyglot-agy-api`).
  bool get isCustomApiMode =>
      profile.args.contains(AgentPresets.agyCustomApiAppDataDir) ||
      profile.env.containsKey('GEMINI_API_KEY');

  /// Concise tier badge shown when running in custom Gemini API key mode.
  String get customApiTierLabel {
    final rawBase = profile.env['GOOGLE_GEMINI_BASE_URL']?.trim() ?? '';
    if (rawBase.isNotEmpty) {
      final parsed = Uri.tryParse(rawBase);
      if (parsed != null && parsed.host.isNotEmpty) {
        return 'API · ${parsed.host}';
      }
      return 'Custom API';
    }
    return 'Gemini API Key';
  }

  /// Ensures `~/.gemini/polyglot-agy-api/settings.json` exists with
  /// `"modelProvider": "gemini"` while preserving any other CLI settings keys
  /// and leaving `~/.gemini/antigravity-cli/settings.json` untouched.
  static String? ensureCustomApiSettingsFile({
    Map<String, String>? environment,
  }) {
    final home = AppPaths.userHomeDir(environment: environment);
    if (home == null || home.isEmpty) return null;
    final dirPath = p.join(
      home,
      '.gemini',
      AgentPresets.agyCustomApiAppDataDir,
    );
    final filePath = p.join(dirPath, 'settings.json');
    try {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      final file = File(filePath);
      final map = <String, Object?>{};
      if (file.existsSync()) {
        try {
          final decoded = jsonDecode(file.readAsStringSync());
          if (decoded is Map<String, Object?>) {
            map.addAll(decoded);
          }
        } catch (_) {
          // Overwrite malformed isolated settings file cleanly.
        }
      }
      if (map['modelProvider'] != 'gemini') {
        map['modelProvider'] = 'gemini';
        file.writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert(map),
        );
      }
      return filePath;
    } catch (_) {
      return null;
    }
  }

  @override
  bool get supportsSubscriptionQuota => !isCustomApiMode;

  /// Antigravity (`agy acp`) connects to Streamable HTTP MCP servers passed in
  /// `session/new` / `session/resume` / `session/load` with Bearer headers
  /// even though its `initialize` payload omits `mcpCapabilities`.
  @override
  bool supportsHttpMcp(AgentCapabilities capabilities) => true;

  @override
  Future<AgentConnection> connect(
    ProcessRunner runner, {
    required String workingDirectory,
    String? executableOverride,
    LogBuffer? logBuffer,
    PermissionRequestHandler? onPermissionRequest,
    ElicitationRequestHandler? onElicitationRequest,
    ValueChanged<String>? onStderrLine,
  }) async {
    if (isCustomApiMode) {
      ensureCustomApiSettingsFile(environment: environment);
    }
    return super.connect(
      runner,
      workingDirectory: workingDirectory,
      executableOverride: executableOverride,
      logBuffer: logBuffer,
      onPermissionRequest: onPermissionRequest,
      onElicitationRequest: onElicitationRequest,
      onStderrLine: onStderrLine,
    );
  }

  @override
  Future<AgentDetectionResult> detect(
    ProcessRunner runner, {
    String? executableOverride,
    bool checkAuth = true,
  }) async {
    final detector = AgentDetector(processRunner: runner);
    if (isCustomApiMode) {
      ensureCustomApiSettingsFile(environment: environment);
      final base = await detector.detect(
        profile,
        executableOverride: executableOverride,
        checkAuth: false,
      );
      if (!base.installed) {
        return base;
      }
      final key = profile.env['GEMINI_API_KEY']?.trim() ?? '';
      if (key.isEmpty) {
        return base.copyWith(
          authStatus: AgentAuthStatus.notSignedIn,
          statusDetail:
              'Enter a Gemini API key in Settings → Agents → Antigravity.',
        );
      }
      return base.copyWith(
        authStatus: AgentAuthStatus.signedIn,
        tierLabel: customApiTierLabel,
        statusDetail: profile.env['GOOGLE_GEMINI_BASE_URL']?.trim().isNotEmpty ==
                true
            ? 'Custom endpoint: ${profile.env['GOOGLE_GEMINI_BASE_URL']}'
            : 'Using custom Gemini API key',
      );
    }
    return detector.detect(
      profile,
      executableOverride: executableOverride,
      checkAuth: checkAuth,
    );
  }

  @override
  Future<AgentQuotaSnapshot?> fetchUsageQuota(
    ProcessRunner runner, {
    String? executableOverride,
    String? workingDirectory,
    String? tierLabel,
    LogBuffer? logBuffer,
  }) async {
    final override = executableOverride?.trim();
    final commandToFind = (override != null && override.isNotEmpty)
        ? override
        : profile.command;
    final resolved = await runner.findExecutable(
      commandToFind,
      extraSearchPaths: profile.fallbackSearchPaths,
    );
    if (resolved == null) {
      throw StateError('Antigravity CLI ("$commandToFind") was not found.');
    }
    final out = await runner.run(
      resolved,
      const ['usage', '--json'],
      timeout: const Duration(seconds: 20),
    );
    final parsed = AgentQuotaSnapshot.parseAgyUsageJson(
      out.stdout,
      agentId: id,
      tierLabel: tierLabel,
    );
    if (parsed != null) return parsed;

    final combined = '${out.stderr}\n${out.stdout}'.toLowerCase();
    if (combined.contains('auth') ||
        combined.contains('login') ||
        combined.contains('sign in') ||
        combined.contains('unauthorized')) {
      throw StateError('Sign in to Antigravity to view subscription limits.');
    }
    throw StateError(
      out.succeeded
          ? 'Antigravity did not return quota windows.'
          : 'Failed to read Antigravity usage (exit ${out.exitCode}).',
    );
  }
}

/// Built-in adapter for OpenAI Codex (`@agentclientprotocol/codex-acp`).
final class CodexAgentAdapter extends AgentAdapter {
  const CodexAgentAdapter(super.profile, {this.environment});

  final Map<String, String>? environment;

  static Future<void>? _prewarmFuture;
  static bool _isPrewarming = false;

  /// True while a one-shot background `npx` cache pre-warm is downloading
  /// `@agentclientprotocol/codex-acp`.
  static bool get isPrewarming => _isPrewarming;

  @override
  Duration get connectTimeout => const Duration(seconds: 40);

  /// Extended timeout used only when `@agentclientprotocol/codex-acp` is not
  /// yet cached locally and `npx -y` must download the native package first.
  static const Duration coldStartConnectTimeout = Duration(seconds: 120);

  /// Searches local npm `_npx` cache directories for an already-downloaded
  /// `codex-acp` binary so subsequent launches bypass `npx` overhead.
  static String? findCachedCodexAcpBinary({Map<String, String>? environment}) {
    final env = environment ?? DesktopShellEnvironment.effectiveEnvironment;
    final home = AppPaths.userHomeDir(environment: env);
    final binName = Platform.isWindows ? 'codex-acp.cmd' : 'codex-acp';
    final cacheRoots = <String>[];

    final customCache =
        (env['npm_config_cache'] ?? env['NPM_CONFIG_CACHE'])?.trim();
    if (customCache != null && customCache.isNotEmpty) {
      cacheRoots.add(p.join(customCache, '_npx'));
    }
    if (Platform.isWindows) {
      final localAppData = env['LOCALAPPDATA']?.trim();
      if (localAppData != null && localAppData.isNotEmpty) {
        cacheRoots.add(p.join(localAppData, 'npm-cache', '_npx'));
      }
      if (home != null && home.isNotEmpty) {
        cacheRoots.add(p.join(home, 'AppData', 'Local', 'npm-cache', '_npx'));
      }
    }
    if (home != null && home.isNotEmpty) {
      cacheRoots.add(p.join(home, '.npm', '_npx'));
    }

    String? newestPath;
    DateTime? newestMtime;
    final seenRoots = <String>{};
    for (final rootPath in cacheRoots) {
      final normalizedRoot = p.normalize(rootPath);
      if (!seenRoots.add(normalizedRoot)) continue;
      final rootDir = Directory(normalizedRoot);
      if (!rootDir.existsSync()) continue;
      try {
        for (final entry in rootDir.listSync(followLinks: false)) {
          if (entry is! Directory) continue;
          final candidate = File(
            p.join(entry.path, 'node_modules', '.bin', binName),
          );
          if (!candidate.existsSync()) continue;
          final stat = candidate.statSync();
          if (newestMtime == null || stat.modified.isAfter(newestMtime)) {
            newestMtime = stat.modified;
            newestPath = candidate.path;
          }
        }
      } catch (_) {
        // Ignore unreadable cache folders safely.
      }
    }
    return newestPath;
  }

  /// Returns `true` when Codex is configured to use the default `npx` command
  /// and no cached `codex-acp` binary is present yet (or a pre-warm is still
  /// downloading it).
  static bool needsFirstTimeDownload({Map<String, String>? environment}) {
    if (_isPrewarming) return true;
    return findCachedCodexAcpBinary(environment: environment) == null;
  }

  /// One-shot semi-prewarm: populates the local `npx` cache via a short-lived
  /// `npx -y @agentclientprotocol/codex-acp --version` call that exits
  /// immediately once downloaded (preserving 0 idle background ACP processes).
  static Future<void> prewarmCacheInBackground(
    ProcessRunner runner, {
    String? executableOverride,
    Map<String, String>? environment,
    LogBuffer? logBuffer,
  }) async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    final override = executableOverride?.trim();
    if (override != null && override.isNotEmpty) return;
    if (_prewarmFuture != null) return _prewarmFuture;

    final env = environment ?? DesktopShellEnvironment.effectiveEnvironment;
    if (findCachedCodexAcpBinary(environment: env) != null) return;
    final globalBin = await runner.findExecutable('codex-acp');
    if (globalBin != null) return;

    final preset = AgentPresets.codex(environment: env);
    final npxPath = await runner.findExecutable(
      preset.command,
      extraSearchPaths: preset.fallbackSearchPaths,
    );
    if (npxPath == null) return;

    _isPrewarming = true;
    final future = _runPrewarm(runner, npxPath, logBuffer);
    _prewarmFuture = future;
    await future;
  }

  static Future<void> _runPrewarm(
    ProcessRunner runner,
    String npxPath,
    LogBuffer? logBuffer,
  ) async {
    logBuffer?.add(
      LogSource.app,
      'Pre-warming @agentclientprotocol/codex-acp cache in background…',
      tag: 'codex',
    );
    try {
      await runner.run(
        npxPath,
        const <String>['-y', '@agentclientprotocol/codex-acp', '--version'],
        timeout: coldStartConnectTimeout,
      );
    } catch (_) {
      // Fail open; connect() will retry with coldStartConnectTimeout.
    } finally {
      _isPrewarming = false;
    }
  }

  @override
  Future<AgentConnection> connect(
    ProcessRunner runner, {
    required String workingDirectory,
    String? executableOverride,
    LogBuffer? logBuffer,
    PermissionRequestHandler? onPermissionRequest,
    ElicitationRequestHandler? onElicitationRequest,
    ValueChanged<String>? onStderrLine,
  }) async {
    final override = executableOverride?.trim();
    final hasExplicitOverride = override != null && override.isNotEmpty;
    final env = environment ?? DesktopShellEnvironment.effectiveEnvironment;

    // Wait for any in-flight background pre-warm so two simultaneous `npx`
    // invocations do not race over the same `_npx` cache folder.
    if (!hasExplicitOverride && _isPrewarming && _prewarmFuture != null) {
      try {
        await _prewarmFuture;
      } catch (_) {}
    }

    AgentProfile effectiveProfile = profile;
    Duration effectiveTimeout = connectTimeout;

    if (!hasExplicitOverride &&
        profile.command == 'npx' &&
        runner is IoProcessRunner) {
      final cachedBin =
          await runner.findExecutable('codex-acp') ??
          findCachedCodexAcpBinary(environment: env);
      if (cachedBin != null) {
        effectiveProfile = profile.copyWith(
          command: cachedBin,
          args: const <String>[],
        );
      } else {
        effectiveTimeout = coldStartConnectTimeout;
      }
    }

    return AgentConnection.connect(
      profile: effectiveProfile,
      processRunner: runner,
      workingDirectory: workingDirectory,
      executableOverride: executableOverride,
      logBuffer: logBuffer,
      onPermissionRequest: onPermissionRequest,
      onElicitationRequest: onElicitationRequest,
      onStderrLine: onStderrLine,
      initializeTimeout: effectiveTimeout,
    );
  }

  @override
  bool get supportsSubscriptionQuota => true;

  @override
  Future<AgentQuotaSnapshot?> fetchUsageQuota(
    ProcessRunner runner, {
    String? executableOverride,
    String? workingDirectory,
    String? tierLabel,
    LogBuffer? logBuffer,
  }) async {
    // Always run the zero-token `/status` query inside an isolated scratch dir
    // (or caller-provided dir) so it works cleanly in folderless sessions too.
    String effectiveDir;
    final trimmedDir = workingDirectory?.trim();
    if (trimmedDir != null &&
        trimmedDir.isNotEmpty &&
        Directory(trimmedDir).existsSync()) {
      effectiveDir = trimmedDir;
    } else {
      final scratch = AppPaths.resolve(
        environment: environment,
      ).scratchWorkspaceDirPath;
      Directory(scratch).createSync(recursive: true);
      effectiveDir = scratch;
    }

    AgentConnection? conn;
    StreamSubscription<SessionUpdateEvent>? sub;
    try {
      conn = await connect(
        runner,
        workingDirectory: effectiveDir,
        executableOverride: executableOverride,
        logBuffer: logBuffer,
      );
      final buffer = StringBuffer();
      sub = conn.client.updates.listen((event) {
        final update = event.update;
        if (update is AgentMessageChunkUpdate) {
          final content = update.content;
          if (content is TextContent) {
            buffer.write(content.text);
          }
        }
      });

      final session = await conn.client
          .newSession(cwd: effectiveDir)
          .timeout(const Duration(seconds: 25));

      await conn.client
          .prompt(
            sessionId: session.sessionId,
            prompt: const [TextContent('/status')],
          )
          .timeout(const Duration(seconds: 25));

      final reply = buffer.toString().trim();
      final parsed = AgentQuotaSnapshot.parseCodexStatusMarkdown(
        reply,
        agentId: id,
        fallbackTierLabel: tierLabel,
      );
      if (parsed != null) return parsed;
      throw StateError(
        reply.isEmpty
            ? 'Codex did not return quota limits.'
            : 'Quota limits are unavailable for this Codex account (e.g., API key billing).',
      );
    } finally {
      await sub?.cancel();
      await conn?.disconnect();
    }
  }

  @override
  Future<AgentDetectionResult> detect(
    ProcessRunner runner, {
    String? executableOverride,
    bool checkAuth = true,
  }) async {
    final override = executableOverride?.trim();
    final commandToFind = (override != null && override.isNotEmpty)
        ? override
        : profile.command;
    final resolvedPath = await runner.findExecutable(
      commandToFind,
      extraSearchPaths: profile.fallbackSearchPaths,
    );
    if (resolvedPath == null) {
      return AgentDetectionResult(
        profile: profile,
        installed: false,
        authStatus: AgentAuthStatus.unknown,
        statusDetail: 'Node.js / npx not found on PATH.',
        fixHint: 'Install Node.js (npx) or set a local codex-acp binary in Settings.',
      );
    }

    final env = environment ?? Platform.environment;
    final localAuth = await _inspectLocalCodexAuth(env);
    return AgentDetectionResult(
      profile: profile,
      installed: true,
      resolvedPath: resolvedPath,
      authStatus: localAuth.status,
      tierLabel: localAuth.tierLabel,
      statusDetail: localAuth.detail,
      fixHint: localAuth.status == AgentAuthStatus.notSignedIn
          ? 'Sign in via Settings → Agents or run "codex login".'
          : null,
    );
  }

  Future<_CodexLocalAuthInfo> _inspectLocalCodexAuth(
    Map<String, String> env,
  ) async {
    final apiKey = env['OPENAI_API_KEY'] ?? profile.env['OPENAI_API_KEY'];
    if (apiKey != null && apiKey.trim().isNotEmpty) {
      return const _CodexLocalAuthInfo(
        status: AgentAuthStatus.signedIn,
        tierLabel: 'API Key',
        detail: 'OPENAI_API_KEY configured',
      );
    }

    final home = AppPaths.userHomeDir(environment: env);
    if (home != null) {
      final customGatewayAuth = await _inspectCodexCustomProviderAuth(
        home,
        env,
      );
      if (customGatewayAuth != null) {
        return customGatewayAuth;
      }

      final authFile = File(p.join(home, '.codex', 'auth.json'));
      try {
        if (await authFile.exists()) {
          final raw = await authFile.readAsString();
          final decoded = jsonDecode(raw);
          if (decoded is Map<Object?, Object?>) {
            final tokens = decoded['tokens'];
            final hasTokens = tokens is Map && tokens.isNotEmpty;
            final hasKey =
                decoded['OPENAI_API_KEY'] is String &&
                (decoded['OPENAI_API_KEY']! as String).trim().isNotEmpty;
            if (hasTokens) {
              final plan = _extractCodexPlanFromAuth(decoded);
              return _CodexLocalAuthInfo(
                status: AgentAuthStatus.signedIn,
                tierLabel: plan ?? 'ChatGPT Plus',
                detail: 'Signed in via ~/.codex',
              );
            }
            if (hasKey) {
              return const _CodexLocalAuthInfo(
                status: AgentAuthStatus.signedIn,
                tierLabel: 'API Key',
                detail: 'Signed in via ~/.codex',
              );
            }
          }
        }
      } catch (_) {
        // Ignore unreadable auth file; ACP authenticate handles login cleanly.
      }
    }

    return const _CodexLocalAuthInfo(
      status: AgentAuthStatus.notSignedIn,
      detail: 'Not signed in',
    );
  }

  /// Checks `~/.codex/config.toml` for a custom `model_provider` whose
  /// `[model_providers.<id>]` `env_key` is populated in [env] or [profile.env].
  Future<_CodexLocalAuthInfo?> _inspectCodexCustomProviderAuth(
    String home,
    Map<String, String> env,
  ) async {
    final configFile = File(p.join(home, '.codex', 'config.toml'));
    try {
      if (!await configFile.exists()) return null;
      final raw = await configFile.readAsString();
      String? activeProvider;
      String? currentSection;
      final providerEnvKeys = <String, String>{};
      final providerNames = <String, String>{};

      for (final rawLine in const LineSplitter().convert(raw)) {
        final line = rawLine.trim();
        if (line.isEmpty || line.startsWith('#')) continue;
        if (line.startsWith('[') && line.endsWith(']')) {
          currentSection = line.substring(1, line.length - 1).trim();
          continue;
        }
        final eq = line.indexOf('=');
        if (eq <= 0) continue;
        final key = line.substring(0, eq).trim();
        final value = _parseTomlStringValue(line.substring(eq + 1));
        if (value == null || value.isEmpty) continue;

        if (currentSection == null && key == 'model_provider') {
          activeProvider = value;
        } else if (currentSection != null &&
            currentSection.startsWith('model_providers.')) {
          final sectionProvider = _stripTomlQuotes(
            currentSection.substring('model_providers.'.length).trim(),
          );
          if (key == 'env_key') {
            providerEnvKeys[sectionProvider] = value;
          } else if (key == 'name') {
            providerNames[sectionProvider] = value;
          }
        }
      }

      if (activeProvider == null || activeProvider.isEmpty) return null;
      final envKey = providerEnvKeys[activeProvider];
      if (envKey == null || envKey.isEmpty) return null;
      final secret = env[envKey] ?? profile.env[envKey];
      if (secret == null || secret.trim().isEmpty) return null;

      final label = providerNames[activeProvider] ?? activeProvider;
      return _CodexLocalAuthInfo(
        status: AgentAuthStatus.signedIn,
        tierLabel: label,
        detail: '$envKey configured',
      );
    } catch (_) {
      return null;
    }
  }

  static String? _parseTomlStringValue(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('"')) {
      final end = trimmed.indexOf('"', 1);
      if (end > 1) return trimmed.substring(1, end).trim();
    } else if (trimmed.startsWith("'")) {
      final end = trimmed.indexOf("'", 1);
      if (end > 1) return trimmed.substring(1, end).trim();
    }
    return null;
  }

  static String _stripTomlQuotes(String raw) {
    if (raw.length >= 2 &&
        ((raw.startsWith('"') && raw.endsWith('"')) ||
            (raw.startsWith("'") && raw.endsWith("'")))) {
      return raw.substring(1, raw.length - 1);
    }
    return raw;
  }

  static String? _extractCodexPlanFromAuth(Map<Object?, Object?> auth) {
    final rawMode = auth['auth_mode']?.toString().toLowerCase();
    final tokens = auth['tokens'];
    if (tokens is Map<Object?, Object?>) {
      final idToken = tokens['id_token'];
      if (idToken is String) {
        final parts = idToken.split('.');
        if (parts.length >= 2) {
          try {
            final normalized = base64Url.normalize(parts[1]);
            final payload = jsonDecode(utf8.decode(base64Url.decode(normalized)));
            if (payload is Map<Object?, Object?>) {
              final authClaim = payload['https://api.openai.com/auth'];
              if (authClaim is Map<Object?, Object?>) {
                final plan = authClaim['chatgpt_plan_type']?.toString().trim();
                if (plan != null && plan.isNotEmpty) {
                  final pretty =
                      '${plan[0].toUpperCase()}${plan.substring(1).toLowerCase()}';
                  return 'ChatGPT $pretty';
                }
              }
            }
          } catch (_) {
            // Fall through cleanly if JWT payload differs.
          }
        }
      }
    }
    if (rawMode == 'chatgpt') return 'ChatGPT Plus';
    return null;
  }
}

final class _CodexLocalAuthInfo {
  const _CodexLocalAuthInfo({
    required this.status,
    this.tierLabel,
    this.detail,
  });

  final AgentAuthStatus status;
  final String? tierLabel;
  final String? detail;
}

/// Parsed browser / device-code URL prompt emitted on stderr by Grok Build
/// during headless ACP `authenticate` (`methodId: "grok.com"`).
final class GrokAuthPrompt {
  const GrokAuthPrompt({required this.url, this.deviceCode});

  final String url;
  final String? deviceCode;

  /// Converts to an ACP URL-mode [ElicitationRequest] understood natively by
  /// [AgentAuthDialog].
  ElicitationRequest toElicitationRequest() => ElicitationRequest(
    elicitationId: 'grok-auth',
    mode: 'url',
    url: url,
    message: deviceCode != null
        ? 'Open the verification page and confirm code: $deviceCode'
        : 'Complete sign-in with your Grok account in your browser.',
  );
}

/// Incremental stderr parser for Grok Build's headless OAuth / device-code
/// login output (`grok agent stdio` with `_meta.headless = true`).
final class GrokAuthStderrParser {
  String? _url;
  String? _deviceCode;
  bool _expectingCodeLine = false;

  static final RegExp _urlPattern = RegExp(r'(https?://\S+)');
  static final RegExp _deviceCodePattern = RegExp(
    r'^[A-Z0-9]{3,}(?:-[A-Z0-9]{3,})+$',
  );

  /// Consumes one stderr line and returns an updated [GrokAuthPrompt] whenever
  /// a new auth URL or confirmation code is discovered.
  GrokAuthPrompt? feedLine(String rawLine) {
    final line = rawLine.trim();
    if (line.isEmpty) return null;

    var changed = false;

    final urlMatch = _urlPattern.firstMatch(line);
    if (urlMatch != null) {
      final candidate = urlMatch.group(1)!.replaceAll(RegExp(r'[.,;)\]]+$'), '');
      final uri = Uri.tryParse(candidate);
      final isAuthUrl =
          uri != null &&
          (uri.host.endsWith('x.ai') ||
              uri.host.endsWith('grok.com') ||
              uri.path.contains('oauth') ||
              uri.path.contains('authorize') ||
              uri.path.contains('device'));
      if (isAuthUrl && _url != candidate) {
        _url = candidate;
        changed = true;
        final queryCode = uri.queryParameters['user_code']?.trim();
        if (queryCode != null && queryCode.isNotEmpty) {
          _deviceCode = queryCode.toUpperCase();
        }
      }
    }

    if (line.toLowerCase().contains('confirm this code')) {
      _expectingCodeLine = true;
    } else if (_expectingCodeLine) {
      final upper = line.toUpperCase();
      if (_deviceCodePattern.hasMatch(upper)) {
        if (_deviceCode != upper) {
          _deviceCode = upper;
          changed = true;
        }
        _expectingCodeLine = false;
      }
    }

    if (changed && _url != null) {
      return GrokAuthPrompt(url: _url!, deviceCode: _deviceCode);
    }
    return null;
  }
}

/// Built-in adapter for xAI Grok Build (`grok agent stdio`).
final class GrokAgentAdapter extends AgentAdapter {
  const GrokAgentAdapter(super.profile, {this.environment});

  final Map<String, String>? environment;

  static const String browserAuthMethodId = 'grok-browser';
  static const String deviceAuthMethodId = 'grok-device';
  static const String acpAuthMethodId = 'grok.com';

  @override
  Duration get connectTimeout => const Duration(seconds: 30);

  @override
  bool get supportsSubscriptionQuota => true;

  @override
  Future<AgentQuotaSnapshot?> fetchUsageQuota(
    ProcessRunner runner, {
    String? executableOverride,
    String? workingDirectory,
    String? tierLabel,
    LogBuffer? logBuffer,
  }) async {
    String effectiveDir;
    final trimmedDir = workingDirectory?.trim();
    if (trimmedDir != null &&
        trimmedDir.isNotEmpty &&
        Directory(trimmedDir).existsSync()) {
      effectiveDir = trimmedDir;
    } else {
      final scratch = AppPaths.resolve(
        environment: environment,
      ).scratchWorkspaceDirPath;
      Directory(scratch).createSync(recursive: true);
      effectiveDir = scratch;
    }

    AgentConnection? conn;
    try {
      conn = await connect(
        runner,
        workingDirectory: effectiveDir,
        executableOverride: executableOverride,
        logBuffer: logBuffer,
      );

      final billing = await conn.client
          .sendExtensionRequest('_x.ai/billing')
          .timeout(const Duration(seconds: 15));

      String? email;
      try {
        final authInfo = await conn.client
            .sendExtensionRequest('_x.ai/auth/info')
            .timeout(const Duration(seconds: 6));
        final rawEmail = authInfo['email'];
        if (rawEmail is String && rawEmail.trim().isNotEmpty) {
          email = rawEmail.trim();
        }
      } catch (_) {
        // Optional metadata; billing snapshot still succeeds without email.
      }

      final parsed = AgentQuotaSnapshot.parseGrokBillingJson(
        billing,
        agentId: id,
        accountEmail: email,
        fallbackTierLabel: tierLabel,
      );
      if (parsed != null) return parsed;
      throw StateError(
        'Quota limits are unavailable for this Grok account (e.g., API key billing).',
      );
    } on AcpRpcException catch (error) {
      if (error.isAuthRequired) {
        throw StateError('Sign in to Grok to view subscription limits.');
      }
      rethrow;
    } finally {
      await conn?.disconnect();
    }
  }

  @override
  Future<bool> logoutViaCli(
    ProcessRunner runner, {
    String? executableOverride,
  }) async {
    final override = executableOverride?.trim();
    final commandToFind = (override != null && override.isNotEmpty)
        ? override
        : profile.command;
    final resolved = await runner.findExecutable(
      commandToFind,
      extraSearchPaths: profile.fallbackSearchPaths,
    );
    if (resolved == null) return false;
    final out = await runner.run(
      resolved,
      const ['logout'],
      environment: profile.env.isEmpty ? null : profile.env,
      timeout: const Duration(seconds: 15),
    );
    return out.succeeded;
  }

  @override
  Future<AgentDetectionResult> detect(
    ProcessRunner runner, {
    String? executableOverride,
    bool checkAuth = true,
  }) async {
    final override = executableOverride?.trim();
    final commandToFind = (override != null && override.isNotEmpty)
        ? override
        : profile.command;
    final resolvedPath = await runner.findExecutable(
      commandToFind,
      extraSearchPaths: profile.fallbackSearchPaths,
    );
    if (resolvedPath == null) {
      return AgentDetectionResult(
        profile: profile,
        installed: false,
        authStatus: AgentAuthStatus.unknown,
        statusDetail: 'Grok CLI ("$commandToFind") not found.',
        fixHint:
            'Install Grok CLI (npm i -g @xai-official/grok) or set its executable path in Settings.',
      );
    }

    final version = await _readGrokVersion(runner, resolvedPath);
    final env = environment ?? Platform.environment;
    final localAuth = await _inspectLocalGrokAuth(env);

    return AgentDetectionResult(
      profile: profile,
      installed: true,
      resolvedPath: resolvedPath,
      version: version,
      authStatus: localAuth.status,
      tierLabel: localAuth.tierLabel,
      statusDetail: localAuth.detail,
      fixHint: localAuth.status == AgentAuthStatus.notSignedIn
          ? 'Sign in via Settings → Agents or click Sign in.'
          : null,
    );
  }

  Future<String?> _readGrokVersion(
    ProcessRunner runner,
    String executable,
  ) async {
    if (profile.versionArgs.isEmpty) return null;
    try {
      final result = await runner.run(
        executable,
        profile.versionArgs,
        environment: profile.env.isEmpty ? null : profile.env,
        timeout: const Duration(seconds: 5),
      );
      final raw = result.stdout.trim().isNotEmpty
          ? result.stdout.trim()
          : result.stderr.trim();
      if (raw.isEmpty) return null;
      final firstLine = raw.split('\n').first.trim();
      final semver = RegExp(r'(\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?)')
          .firstMatch(firstLine);
      return semver?.group(1) ?? firstLine;
    } catch (_) {
      return null;
    }
  }

  Future<_GrokLocalAuthInfo> _inspectLocalGrokAuth(
    Map<String, String> env,
  ) async {
    final apiKey = env['XAI_API_KEY'] ?? profile.env['XAI_API_KEY'];
    if (apiKey != null && apiKey.trim().isNotEmpty) {
      return const _GrokLocalAuthInfo(
        status: AgentAuthStatus.signedIn,
        tierLabel: 'API Key',
        detail: 'XAI_API_KEY configured',
      );
    }

    final grokHome = env['GROK_HOME']?.trim();
    final home = AppPaths.userHomeDir(environment: env);
    final authPath = (grokHome != null && grokHome.isNotEmpty)
        ? p.join(grokHome, 'auth.json')
        : (home != null ? p.join(home, '.grok', 'auth.json') : null);

    if (authPath != null) {
      final authFile = File(authPath);
      try {
        if (await authFile.exists()) {
          final raw = await authFile.readAsString();
          final decoded = jsonDecode(raw);
          if (decoded is Map<Object?, Object?>) {
            final parsed = _parseAuthJson(decoded);
            if (parsed != null) return parsed;
          }
        }
      } catch (_) {
        // Ignore malformed auth.json; ACP authenticate handles login cleanly.
      }
    }

    return const _GrokLocalAuthInfo(
      status: AgentAuthStatus.notSignedIn,
      detail: 'Not signed in',
    );
  }

  static _GrokLocalAuthInfo? _parseAuthJson(Map<Object?, Object?> root) {
    if (root.isEmpty) return null;
    final now = DateTime.now().toUtc();
    const tokenKeys = [
      'key',
      'access_token',
      'accessToken',
      'id_token',
      'idToken',
      'token',
    ];
    final entries = <Map<Object?, Object?>>[
      root,
      for (final v in root.values)
        if (v is Map<Object?, Object?>) v,
    ];
    for (final entry in entries) {
      final hasRefresh = _nonEmpty(entry['refresh_token']) ||
          _nonEmpty(entry['refreshToken']);
      final hasToken = tokenKeys.any((k) => _nonEmpty(entry[k]));
      if (!hasToken && !hasRefresh) continue;
      if (!hasRefresh &&
          _isExpired(entry['expires_at'] ?? entry['expiresAt'], now)) {
        continue;
      }
      return const _GrokLocalAuthInfo(
        status: AgentAuthStatus.signedIn,
        detail: 'Signed in via ~/.grok',
      );
    }
    return null;
  }

  static bool _nonEmpty(Object? v) => v is String && v.trim().isNotEmpty;

  static bool _isExpired(Object? raw, DateTime now) {
    if (raw is int) {
      final ms = raw > 1000000000000 ? raw : raw * 1000;
      return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).isBefore(now);
    }
    if (raw is String) {
      return DateTime.tryParse(raw.trim())?.toUtc().isBefore(now) ?? false;
    }
    return false;
  }

  @override
  List<ConfigOption> normalizeConfigOptions(List<ConfigOption> options) =>
      options
          .map((opt) {
            final isThought =
                AgentAdapter.findOptionForSlot(
                  [opt],
                  AgentConfigSlot.thoughtLevel,
                ) !=
                null;
            return (isThought && opt.options.length >= 2)
                ? opt.copyWith(options: _sortEffortChoicesAscending(opt.options))
                : opt;
          })
          .toList(growable: false);

  @override
  List<AvailableCommand> extractCommands({
    InitializeResult? initResult,
    SessionNewResult? sessionResult,
  }) {
    final raw = initResult?.meta?['availableCommands'];
    if (raw is! List<Object?>) return const [];
    return List<AvailableCommand>.unmodifiable([
      for (final item in raw)
        if (item is Map<Object?, Object?>)
          ...?_tryParseCommand(item),
    ]);
  }

  static List<AvailableCommand>? _tryParseCommand(Map<Object?, Object?> item) {
    try {
      return [AvailableCommand.fromJson(item.cast<String, Object?>())];
    } on FormatException {
      return null;
    }
  }

  /// Ensures reasoning effort levels run low → high so lunar phase icons
  /// illuminate smoothly from crescent (`low`) to full moon (`xhigh`/`max`).
  static List<ConfigOptionChoice> _sortEffortChoicesAscending(
    List<ConfigOptionChoice> choices,
  ) {
    int rank(String value) => switch (value.toLowerCase().trim()) {
      'off' || 'none' || '0' => 0,
      'minimal' => 1,
      'low' => 2,
      'medium' || 'med' => 3,
      'high' => 4,
      'xhigh' || 'extra_high' || 'extra-high' || 'extra' => 5,
      'max' => 6,
      'ultra' => 7,
      _ => 50,
    };
    final copy = List<ConfigOptionChoice>.of(choices);
    if (!copy.every((c) => rank(c.value) < 50)) {
      return List<ConfigOptionChoice>.unmodifiable(choices);
    }
    copy.sort((a, b) => rank(a.value).compareTo(rank(b.value)));
    return List<ConfigOptionChoice>.unmodifiable(copy);
  }
}

final class _GrokLocalAuthInfo {
  const _GrokLocalAuthInfo({
    required this.status,
    this.tierLabel,
    this.detail,
  });

  final AgentAuthStatus status;
  final String? tierLabel;
  final String? detail;
}

/// Universal adapter for any user-added custom stdio JSON-RPC 2.0 ACP server.
final class GenericAcpAgentAdapter extends AgentAdapter {
  const GenericAcpAgentAdapter(super.profile);

  @override
  Future<AgentDetectionResult> detect(
    ProcessRunner runner, {
    String? executableOverride,
    bool checkAuth = true,
  }) async {
    final detector = AgentDetector(processRunner: runner);
    return detector.detect(
      profile,
      executableOverride: executableOverride,
      checkAuth: false,
    );
  }
}

/// Factory resolving the appropriate [AgentAdapter] for any [AgentProfile].
abstract final class AgentAdapterFactory {
  static AgentAdapter forProfile(
    AgentProfile profile, {
    Map<String, String>? environment,
  }) => switch (profile.providerKind) {
    AgentProviderKind.antigravity => AntigravityAgentAdapter(
      profile,
      environment: environment,
    ),
    AgentProviderKind.codex => CodexAgentAdapter(
      profile,
      environment: environment,
    ),
    AgentProviderKind.grok => GrokAgentAdapter(
      profile,
      environment: environment,
    ),
    AgentProviderKind.custom => GenericAcpAgentAdapter(profile),
  };
}
