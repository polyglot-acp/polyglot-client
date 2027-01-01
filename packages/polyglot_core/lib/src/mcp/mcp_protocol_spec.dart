import 'package:acp/models.dart';
import 'package:meta/meta.dart';

import '../keyring/keyring_external_mcp_handler.dart';
import 'mcp_types.dart';

/// Canonical ordered list of the 19 cross-platform `polyglot_app` core MCP
/// tools aligned with `acpd-core::mcp` (`ADR 0005` / `PLG-73` / `PLG-77`).
const List<String> kPolyglotCoreToolNames = <String>[
  'polyglot_list_nodes',
  'polyglot_list_projects',
  'polyglot_add_project',
  'polyglot_update_project',
  'polyglot_remove_project',
  'polyglot_list_worktrees',
  'polyglot_create_worktree',
  'polyglot_list_sessions',
  'polyglot_create_session',
  'polyglot_update_session',
  'polyglot_delete_session',
  'polyglot_read_session',
  'polyglot_search_sessions',
  'polyglot_read_session_diffs',
  'polyglot_send_to_session',
  'polyglot_branch_fanout',
  'polyglot_branch_return',
  'polyglot_branch_peek',
  'polyglot_set_reasoning_effort',
];

/// Session-creation parameters that remain symmetric between
/// `polyglot_create_session` and `polyglot_send_to_session` (implicit creation
/// path) (`ADR 0005`).
const List<String> kSharedSessionCreationParams = <String>[
  'bypassPermissions',
  'agentId',
  'workspacePath',
  'projectId',
  'nodeId',
  'title',
];

/// Allowed step status values accepted by `polyglot_plan:update_plan`.
const Set<String> kPlanStepStatuses = <String>{
  'pending',
  'in_progress',
  'completed',
  'skipped',
  'failed',
};

/// Official ACP `session/new` `systemPrompt` instruction for `polyglot_plan`
/// (`PLG-73` / `PLG-77`).
const String kPlanProtocolInstruction =
    'Polyglot Plan Protocol:\n'
    '1. For any multi-step task (3+ steps) and whenever you are in Plan mode, '
    'call the MCP tool `polyglot_plan:update_plan` with the full ordered `steps` '
    'array (`{ "title": "<concise imperative step>", "status": "pending" | '
    '"in_progress" | "completed" | "skipped" | "failed" }`) so the user sees live '
    'progress in Polyglot\'s Plan panel.\n'
    '2. Update `polyglot_plan:update_plan` as you move between steps (mark the '
    'active step `in_progress` and finished steps `completed`).\n'
    '3. When in Plan mode, ALWAYS call `polyglot_plan:update_plan` with all '
    'planned steps as `pending` BEFORE presenting your final plan, AND include '
    'a `## Steps` section in your proposed plan where each step is a single '
    'numbered line (`1. <concise imperative step>`).';

/// Pre-built ACP `systemPrompt` append block carrying [kPlanProtocolInstruction].
const Map<String, Object?> kPlanSystemPromptAppend = <String, Object?>{
  'mode': 'append',
  'content': <Map<String, Object?>>[
    <String, Object?>{'type': 'text', 'text': kPlanProtocolInstruction},
  ],
};

/// Default platform-neutral `<polyglot_branch_protocol>` mainline system
/// instruction (`ADR 0007` / `PLG-73` / `PLG-77`).
const String kMainlineBranchSystemInstruction =
    '<polyglot_branch_protocol>\n'
    'You can orchestrate isolated side branches on this session using the Polyglot MCP tools:\n'
    '- `polyglot_branch_fanout`: spawn 1–$kDefaultMaxFanoutTargets parallel read-only side branches. Set `returnPolicy` to `"direct"` for single-turn direct return onto `main`, or `"manual"` to keep side branches open where users can compare/adopt and branch agents can call `polyglot_branch_return` when ready. Nested fan-out depth is capped at `max_fanout_depth = $kDefaultMaxFanoutDepth`.\n'
    '- `polyglot_branch_peek`: inspect mainline updates since fork and sibling branch summary previews without polluting context.\n'
    '- `polyglot_branch_return`: land a branch conclusion onto canonical `main` (inside a side branch, `branchId` defaults to your own branch).\n'
    '</polyglot_branch_protocol>';

/// Builds a `<polyglot_branch_protocol>` system instruction customized with
/// the host's currently available [availableAgentIds] and depth/target bounds.
String buildMainlineBranchSystemInstruction({
  Iterable<String> availableAgentIds = const <String>[],
  int maxTargets = kDefaultMaxFanoutTargets,
  int maxFanoutDepth = kDefaultMaxFanoutDepth,
}) {
  final ids = <String>[];
  for (final raw in availableAgentIds) {
    final trimmed = raw.trim();
    if (trimmed.isNotEmpty && !ids.contains(trimmed)) {
      ids.add(trimmed);
    }
  }
  final agentSuffix = ids.isEmpty ? '' : ' (available agent IDs: ${ids.join(', ')})';
  return '<polyglot_branch_protocol>\n'
      'You can orchestrate isolated side branches on this session using the Polyglot MCP tools:\n'
      '- `polyglot_branch_fanout`: spawn 1–$maxTargets parallel read-only side branches$agentSuffix. Set `returnPolicy` to `"direct"` for single-turn direct return onto `main`, or `"manual"` to keep side branches open where users can compare/adopt and branch agents can call `polyglot_branch_return` when ready. Nested fan-out depth is capped at `max_fanout_depth = $maxFanoutDepth`.\n'
      '- `polyglot_branch_peek`: inspect mainline updates since fork and sibling branch summary previews without polluting context.\n'
      '- `polyglot_branch_return`: land a branch conclusion onto canonical `main` (inside a side branch, `branchId` defaults to your own branch).\n'
      '</polyglot_branch_protocol>';
}

/// Canonical JSON Schema tool definition for `polyglot_plan:update_plan`
/// (`PLG-73` / `PLG-77`).
const Map<String, Object?> kPolyglotPlanToolDefinition = <String, Object?>{
  'name': kPolyglotPlanToolName,
  'description':
      'Update the user-visible Polyglot execution plan checklist for the '
      'current task. Always pass the full ordered list of steps with their '
      'current status.',
  'annotations': <String, Object?>{
    'readOnlyHint': true,
    'destructiveHint': false,
    'idempotentHint': true,
    'openWorldHint': false,
  },
  'inputSchema': <String, Object?>{
    'type': 'object',
    'additionalProperties': false,
    'required': <String>['steps'],
    'properties': <String, Object?>{
      'steps': <String, Object?>{
        'type': 'array',
        'minItems': 1,
        'description':
            'Full ordered list of steps (typically 3 to 10 concise imperative items).',
        'items': <String, Object?>{
          'type': 'object',
          'additionalProperties': false,
          'required': <String>['title', 'status'],
          'properties': <String, Object?>{
            'title': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'description': 'Concise imperative step title (2-8 words).',
            },
            'status': <String, Object?>{
              'type': 'string',
              'enum': <String>[
                'pending',
                'in_progress',
                'completed',
                'skipped',
                'failed',
              ],
              'description': 'Current execution status of this step.',
            },
          },
        },
      },
    },
  },
};

/// Canonical platform-neutral `nodeId` routing parameter schema (`ADR 0005`).
const Map<String, Object?> kCanonicalNodeIdPropertySchema = <String, Object?>{
  'type': 'string',
  'description':
      'Optional Polyglot node ID (from polyglot_list_nodes). Omit (or pass the '
      'local node ID) to run locally; pass a remote nodeId to forward over the '
      'Relay Hub (or "all" on polyglot_list_sessions / polyglot_search_sessions).',
};

/// Canonical JSON Schema tool definition for `polyglot_set_reasoning_effort`
/// (`PLG-73` / `PLG-77`).
const Map<String, Object?> kSetReasoningEffortToolDefinition = <String, Object?>{
  'name': 'polyglot_set_reasoning_effort',
  'description':
      'Query or update the live reasoning / thought-level effort config option '
      'for a Polyglot session on the local node or a target remote node '
      '(Last-Write-Wins). Pass a canonical tier ("low", "medium", "high", '
      '"xhigh") or an exact advertised value from the session\'s reasoning '
      'config option. Omit "effort" to query the current effort and allowed '
      'values without mutating state. Disabling / zero-reasoning values '
      '("none", "off", "disabled", "0", budget 0) are rejected.',
  'annotations': <String, Object?>{
    'readOnlyHint': false,
    'destructiveHint': false,
    'idempotentHint': true,
    'openWorldHint': false,
  },
  'inputSchema': <String, Object?>{
    'type': 'object',
    'properties': <String, Object?>{
      'effort': <String, Object?>{
        'type': 'string',
        'description':
            'Optional target reasoning effort: canonical tier ("low", '
            '"medium", "high", "xhigh") or an exact advertised value from the '
            'session\'s reasoning config option. Omit to query without mutating state.',
      },
      'sessionId': <String, Object?>{
        'type': 'string',
        'minLength': 1,
        'description':
            'Optional target session ID. Defaults to the calling session when '
            'invoked from a session-scoped MCP endpoint.',
      },
      'nodeId': kCanonicalNodeIdPropertySchema,
    },
  },
};

/// Thrown when an [McpHostExtension] declares an empty tool name, collides
/// with a reserved `polyglot_app` core tool (or legacy alias), collides with
/// built-in external MCP tools, or duplicates another extension tool.
final class McpToolRegistryCollisionException implements Exception {
  const McpToolRegistryCollisionException(this.message);

  final String message;

  @override
  String toString() => 'McpToolRegistryCollisionException: $message';
}

/// Maps a raw tool name (including backwards-compatible `*_folder*` aliases)
/// to its canonical `polyglot_app` core tool name, or `null` if [rawName] is
/// not one of the 19 core tools (`ADR 0005` / `PLG-73`).
String? resolveCanonicalCoreToolName(String rawName) => switch (rawName.trim()) {
  'polyglot_list_nodes' => 'polyglot_list_nodes',
  'polyglot_list_projects' || 'polyglot_list_folders' => 'polyglot_list_projects',
  'polyglot_add_project' || 'polyglot_add_folder' => 'polyglot_add_project',
  'polyglot_update_project' ||
  'polyglot_update_folder' => 'polyglot_update_project',
  'polyglot_remove_project' ||
  'polyglot_remove_folder' => 'polyglot_remove_project',
  'polyglot_list_worktrees' => 'polyglot_list_worktrees',
  'polyglot_create_worktree' => 'polyglot_create_worktree',
  'polyglot_list_sessions' => 'polyglot_list_sessions',
  'polyglot_create_session' => 'polyglot_create_session',
  'polyglot_update_session' => 'polyglot_update_session',
  'polyglot_delete_session' => 'polyglot_delete_session',
  'polyglot_read_session' => 'polyglot_read_session',
  'polyglot_search_sessions' => 'polyglot_search_sessions',
  'polyglot_read_session_diffs' => 'polyglot_read_session_diffs',
  'polyglot_send_to_session' => 'polyglot_send_to_session',
  'polyglot_branch_fanout' => 'polyglot_branch_fanout',
  'polyglot_branch_return' => 'polyglot_branch_return',
  'polyglot_branch_peek' => 'polyglot_branch_peek',
  'polyglot_set_reasoning_effort' => 'polyglot_set_reasoning_effort',
  _ => null,
};

/// Strictly validates and parses `polyglot_plan:update_plan` arguments
/// (`{"steps": [{"title": "<non-empty>", "status": "pending"|"in_progress"|"completed"|"skipped"|"failed"}]}`)
/// into immutable [PlanEntry] items (`PLG-73` / `PLG-77`).
///
/// Returns `null` when [raw] violates the contract (missing/empty `steps`,
/// non-string/blank `title`, unknown `status`, or undeclared properties).
List<PlanEntry>? parseStrictPlanSteps(Object? raw) {
  if (raw is! Map<Object?, Object?>) return null;
  for (final key in raw.keys) {
    if (key != 'steps') return null;
  }
  final rawSteps = raw['steps'];
  if (rawSteps is! List<Object?> || rawSteps.isEmpty) return null;

  final entries = <PlanEntry>[];
  for (final item in rawSteps) {
    if (item is! Map<Object?, Object?>) return null;
    for (final key in item.keys) {
      if (key != 'title' && key != 'status') return null;
    }
    final title = item['title'];
    if (title is! String || title.trim().isEmpty) return null;
    final status = item['status'];
    if (status is! String || !kPlanStepStatuses.contains(status)) return null;
    entries.add(PlanEntry(content: title.trim(), status: status));
  }
  return entries.isEmpty ? null : List<PlanEntry>.unmodifiable(entries);
}

/// Immutable MCP protocol specification consumed by `PolyglotMcpRouter`
/// (`ADR 0005` / `PLG-73` / `PLG-77`).
///
/// Supports either:
/// - Host-injected JSON maps decoded from Rust `acpd_mcp_protocol_spec_json`
///   ([PolyglotMcpProtocolSpec.fromJson]), or
/// - The built-in cross-platform default specification
///   ([PolyglotMcpProtocolSpec.defaults]).
///
/// Invariant: All exposed maps and lists are deeply unmodifiable so shared
/// instances cannot be mutated across requests.
@immutable
final class PolyglotMcpProtocolSpec {
  PolyglotMcpProtocolSpec({
    this.serverName = kPolyglotAppMcpServerName,
    this.planServerName = kPolyglotPlanMcpServerName,
    this.defaultProtocolVersion = kDefaultMcpProtocolVersion,
    required this.instructions,
    this.planProtocolInstruction = kPlanProtocolInstruction,
    this.mainlineBranchSystemInstruction = kMainlineBranchSystemInstruction,
    required List<Map<String, Object?>> coreTools,
    Map<String, Map<String, Object?>> standardExtensionTools =
        const <String, Map<String, Object?>>{},
    Map<String, Object?> planTool = kPolyglotPlanToolDefinition,
  }) : coreTools = List<Map<String, Object?>>.unmodifiable(
         coreTools.map(_freezeJsonMap),
       ),
       standardExtensionTools = Map<String, Map<String, Object?>>.unmodifiable(
         <String, Map<String, Object?>>{
           for (final MapEntry(:key, :value) in standardExtensionTools.entries)
             key: _freezeJsonMap(value),
         },
       ),
       planTool = _freezeJsonMap(planTool);

  /// Built-in cross-platform default specification aligned with
  /// `acpd-core::mcp` (19 core tools + `polyglot_plan` / `update_plan`).
  factory PolyglotMcpProtocolSpec.defaults() => _defaultInstance;

  /// Parses a protocol specification map returned by Rust
  /// `acpd_mcp_protocol_spec_json` (accepting either the direct `spec` object
  /// or an outer `{"ok": true, "spec": {...}}` envelope).
  ///
  /// Forward-compatibility: when an older `acpd-ffi` binary omits
  /// `polyglot_set_reasoning_effort` or additive session-creation fields
  /// (`initialPrompt`, `reasoningEffort`, `notifyParentOnComplete`), missing
  /// entries are overlaid via `putIfAbsent` so the Rust SoT always wins once
  /// upgraded.
  factory PolyglotMcpProtocolSpec.fromJson(Map<String, Object?> rawJson) {
    final Map<String, Object?> json;
    final nestedSpec = rawJson['spec'];
    if (nestedSpec is Map<Object?, Object?>) {
      json = _deepCopyJsonMap(nestedSpec);
    } else {
      json = _deepCopyJsonMap(rawJson);
    }

    final fallback = _defaultInstance;
    final serverName = _nonEmptyString(json['serverName']) ?? fallback.serverName;
    final rawPlanServer = json['planServer'];
    final planServer = rawPlanServer is Map<Object?, Object?>
        ? _deepCopyJsonMap(rawPlanServer)
        : null;
    final planServerName =
        _nonEmptyString(planServer?['serverName']) ?? fallback.planServerName;
    final defaultProtocolVersion =
        _nonEmptyString(json['defaultProtocolVersion']) ??
        fallback.defaultProtocolVersion;
    final instructions =
        _nonEmptyString(json['instructions']) ?? fallback.instructions;
    final planInstruction =
        _nonEmptyString(json['planProtocolInstruction']) ??
        _nonEmptyString(planServer?['instructions']) ??
        fallback.planProtocolInstruction;
    final branchInstruction =
        _nonEmptyString(json['mainlineBranchSystemInstruction']) ??
        fallback.mainlineBranchSystemInstruction;

    final parsedCore = <Map<String, Object?>>[];
    final seenCore = <String>{};
    final rawCoreTools = json['coreTools'];
    if (rawCoreTools is List<Object?>) {
      for (final item in rawCoreTools) {
        if (item is! Map<Object?, Object?>) continue;
        final copy = _deepCopyJsonMap(item);
        final name = _nonEmptyString(copy['name']);
        if (name == null || !seenCore.add(name)) continue;
        _applyCoreCompatibilityOverlay(name, copy);
        parsedCore.add(copy);
      }
    }
    if (parsedCore.isEmpty) {
      parsedCore.addAll(fallback.copyCoreTools());
    } else if (!seenCore.contains('polyglot_set_reasoning_effort')) {
      parsedCore.add(_deepCopyJsonMap(kSetReasoningEffortToolDefinition));
    }

    final parsedStdExt = <String, Map<String, Object?>>{};
    final rawStdExt = json['standardExtensionTools'];
    if (rawStdExt is Map<Object?, Object?>) {
      for (final MapEntry(:key, :value) in rawStdExt.entries) {
        if (key is! String || value is! Map<Object?, Object?>) continue;
        parsedStdExt[key] = _deepCopyJsonMap(value);
      }
    }

    Map<String, Object?>? parsedPlanTool;
    final rawPlanTools = planServer?['tools'];
    if (rawPlanTools is List<Object?>) {
      final expectedPlanToolName =
          _nonEmptyString(planServer?['toolName']) ?? kPolyglotPlanToolName;
      for (final item in rawPlanTools) {
        if (item is! Map<Object?, Object?>) continue;
        final copy = _deepCopyJsonMap(item);
        if (_nonEmptyString(copy['name']) == expectedPlanToolName) {
          parsedPlanTool = copy;
          break;
        }
      }
    }
    final planTool = parsedPlanTool ?? kPolyglotPlanToolDefinition;

    return PolyglotMcpProtocolSpec(
      serverName: serverName,
      planServerName: planServerName,
      defaultProtocolVersion: defaultProtocolVersion,
      instructions: instructions,
      planProtocolInstruction: planInstruction,
      mainlineBranchSystemInstruction: branchInstruction,
      coreTools: parsedCore,
      standardExtensionTools: parsedStdExt,
      planTool: planTool,
    );
  }

  static final PolyglotMcpProtocolSpec _defaultInstance =
      PolyglotMcpProtocolSpec(
        instructions: _kDefaultInitializeInstructions,
        coreTools: _buildDefaultCoreTools(),
      );

  /// Canonical application MCP server name (`polyglot_app`).
  final String serverName;

  /// Canonical plan MCP server name (`polyglot_plan`).
  final String planServerName;

  /// Default MCP protocol version (`2025-06-18`).
  final String defaultProtocolVersion;

  /// Authoritative `initialize.instructions` for `polyglot_app`.
  final String instructions;

  /// Authoritative plan protocol instruction for `polyglot_plan`.
  final String planProtocolInstruction;

  /// Authoritative mainline branch protocol system instruction.
  final String mainlineBranchSystemInstruction;

  /// Canonical 19 cross-platform core tool schemas.
  final List<Map<String, Object?>> coreTools;

  /// Opt-in standard host extension schemas keyed by canonical tool name.
  final Map<String, Map<String, Object?>> standardExtensionTools;

  /// Canonical `polyglot_plan:update_plan` tool definition.
  final Map<String, Object?> planTool;

  /// Returns deep mutable copies of all [coreTools].
  List<Map<String, Object?>> copyCoreTools() =>
      coreTools.map(_deepCopyJsonMap).toList(growable: true);

  /// Returns a deep mutable copy of the standard extension schema for [name],
  /// or `null` when absent.
  Map<String, Object?>? standardExtensionTool(String name) {
    final tool = standardExtensionTools[name];
    return tool == null ? null : _deepCopyJsonMap(tool);
  }

  /// Resolves the canonical `nodeId` parameter schema from [coreTools], falling
  /// back to [kCanonicalNodeIdPropertySchema].
  Map<String, Object?> resolveNodeIdPropertySchema() {
    for (final tool in coreTools) {
      final schema = tool['inputSchema'];
      if (schema is! Map<Object?, Object?>) continue;
      final props = schema['properties'];
      if (props is! Map<Object?, Object?>) continue;
      final nodeId = props['nodeId'];
      if (nodeId is Map<Object?, Object?>) {
        return _deepCopyJsonMap(nodeId);
      }
    }
    return _deepCopyJsonMap(kCanonicalNodeIdPropertySchema);
  }

  /// Validates that [extensions] declare non-empty, collision-free tool names
  /// against all 19 core tools (plus legacy aliases), external MCP tools (when
  /// [includeExternalMcpTools] is `true`), and each other.
  ///
  /// Throws [McpToolRegistryCollisionException] on any conflict.
  void validateExtensionToolNames(
    List<McpHostExtension> extensions, {
    bool includeExternalMcpTools = false,
  }) {
    final externalNames = includeExternalMcpTools
        ? const <String>{
            kToolExternalMcpSearch,
            kToolExternalMcpCall,
            kToolExternalMcpConfigure,
          }
        : const <String>{};
    final seenExtensionTools = <String, String>{};

    for (final ext in extensions) {
      for (final rawTool in ext.toolDefinitions) {
        final rawName = rawTool['name'];
        final name = rawName is String ? rawName.trim() : '';
        if (name.isEmpty) {
          throw McpToolRegistryCollisionException(
            'Extension "${ext.id}" declared a tool with an empty name.',
          );
        }
        if (resolveCanonicalCoreToolName(name) != null) {
          throw McpToolRegistryCollisionException(
            'Extension "${ext.id}" tool "$name" collides with a reserved '
            'polyglot_app core tool.',
          );
        }
        if (externalNames.contains(name)) {
          throw McpToolRegistryCollisionException(
            'Extension "${ext.id}" tool "$name" collides with a built-in '
            'external MCP keyring tool.',
          );
        }
        final existingOwner = seenExtensionTools[name];
        if (existingOwner != null) {
          throw McpToolRegistryCollisionException(
            'Duplicate extension tool "$name" declared by both '
            '"$existingOwner" and "${ext.id}".',
          );
        }
        seenExtensionTools[name] = ext.id;
      }
    }
  }

  /// Builds the deterministic `tools/list` catalog combining the 19 core tools,
  /// optional `PLG-8`/`PLG-9` external MCP keyring tools, and validated host
  /// [extensions] (injecting `nodeId` into extensions that opt in).
  List<Map<String, Object?>> buildAppToolsList({
    List<McpHostExtension> extensions = const <McpHostExtension>[],
    bool includeExternalMcpTools = false,
  }) {
    validateExtensionToolNames(
      extensions,
      includeExternalMcpTools: includeExternalMcpTools,
    );
    final nodeIdSchema = resolveNodeIdPropertySchema();
    final out = <Map<String, Object?>>[];
    final seen = <String>{};

    for (final tool in copyCoreTools()) {
      final name = _nonEmptyString(tool['name']);
      if (name == null || !seen.add(name)) continue;
      out.add(tool);
    }

    if (includeExternalMcpTools) {
      // Exact PLG-8/PLG-9 schemas: additionalProperties=false, zero nodeId or
      // privilege fields.
      for (final fallbackTool in buildExternalMcpToolDefinitions()) {
        final name = fallbackTool['name']! as String;
        if (!seen.add(name)) continue;
        final canonical = standardExtensionTool(name) ?? fallbackTool;
        out.add(_deepCopyJsonMap(canonical));
      }
    }

    for (final ext in extensions) {
      for (final rawTool in ext.toolDefinitions) {
        final tool = _deepCopyJsonMap(rawTool);
        final name = _nonEmptyString(tool['name']);
        if (name == null || !seen.add(name)) continue;
        if (ext.injectNodeIdProperty) {
          _ensureNodeIdProperty(tool, nodeIdSchema);
        }
        out.add(tool);
      }
    }

    return out;
  }

  /// Looks up a core tool definition by canonical or legacy-aliased [toolName].
  Map<String, Object?>? lookupCoreTool(String toolName) {
    final canonical = resolveCanonicalCoreToolName(toolName);
    if (canonical == null) return null;
    for (final tool in coreTools) {
      if (tool['name'] == canonical) return tool;
    }
    return null;
  }

  /// Returns `true` when [toolDefinition] explicitly annotates
  /// `annotations.readOnlyHint == true`.
  static bool isToolDefinitionReadOnly(Map<String, Object?>? toolDefinition) {
    final annotations = toolDefinition?['annotations'];
    return annotations is Map<Object?, Object?> &&
        annotations['readOnlyHint'] == true;
  }
}

const String _kChildWakeupGuidance =
    'Delegated turns automatically wake the parent session via '
    'orchestration.child_completed upon completion; do not poll with timers.';

const Map<String, Map<String, Object?>> _kCreateSessionOverlayProperties =
    <String, Map<String, Object?>>{
      'initialPrompt': <String, Object?>{
        'type': 'string',
        'description':
            'Optional first user prompt to dispatch atomically immediately '
            'after creating the session. Omit to create an empty session shell.',
      },
      'reasoningEffort': <String, Object?>{
        'type': 'string',
        'description':
            'Optional initial reasoning/thinking effort level (e.g. "low", '
            '"medium", "high", "xhigh") applied before dispatching '
            'initialPrompt.',
      },
      'notifyParentOnComplete': <String, Object?>{
        'type': 'boolean',
        'description':
            'Automatically wakes the calling parent session via '
            'orchestration.child_completed when initialPrompt finishes '
            '(defaults to true when invoked from a parent session).',
      },
    };

const Map<String, Map<String, Object?>> _kSendToSessionOverlayProperties =
    <String, Map<String, Object?>>{
      'notifyParentOnComplete': <String, Object?>{
        'type': 'boolean',
        'description':
            'Automatically wakes the calling parent session via '
            'orchestration.child_completed when the delegated turn finishes '
            '(defaults to true when waitForTurn is false).',
      },
    };

void _applyCoreCompatibilityOverlay(
  String toolName,
  Map<String, Object?> tool,
) {
  final Map<String, Map<String, Object?>>? extraProps = switch (toolName) {
    'polyglot_create_session' => _kCreateSessionOverlayProperties,
    'polyglot_send_to_session' => _kSendToSessionOverlayProperties,
    _ => null,
  };
  if (extraProps == null) return;

  final currentDesc = (tool['description'] as String?) ?? '';
  if (!currentDesc.contains('orchestration.child_completed')) {
    tool['description'] = currentDesc.isEmpty
        ? _kChildWakeupGuidance
        : '$currentDesc $_kChildWakeupGuidance';
  }

  final props = _ensureInputSchemaProperties(tool);
  for (final MapEntry(:key, :value) in extraProps.entries) {
    props.putIfAbsent(key, () => _deepCopyJsonMap(value));
  }
}

void _ensureNodeIdProperty(
  Map<String, Object?> tool,
  Map<Object?, Object?> nodeIdSchema,
) {
  final props = _ensureInputSchemaProperties(tool);
  props.putIfAbsent('nodeId', () => _deepCopyJsonMap(nodeIdSchema));
}

Map<String, Object?> _ensureInputSchemaProperties(Map<String, Object?> tool) {
  final rawSchema = tool['inputSchema'];
  final schema = rawSchema is Map<String, Object?>
      ? rawSchema
      : (tool['inputSchema'] = <String, Object?>{'type': 'object'});
  final rawProps = schema['properties'];
  return rawProps is Map<String, Object?>
      ? rawProps
      : (schema['properties'] = <String, Object?>{});
}

String? _nonEmptyString(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

Map<String, Object?> _deepCopyJsonMap(Map<Object?, Object?> source) =>
    <String, Object?>{
      for (final MapEntry(:key, :value) in source.entries)
        if (key is String) key: _deepCopyJsonValue(value),
    };

Object? _deepCopyJsonValue(Object? value) {
  if (value is Map<Object?, Object?>) return _deepCopyJsonMap(value);
  if (value is List<Object?>) {
    return List<Object?>.of(value.map(_deepCopyJsonValue));
  }
  return value;
}

Map<String, Object?> _freezeJsonMap(Map<Object?, Object?> source) =>
    Map<String, Object?>.unmodifiable(<String, Object?>{
      for (final MapEntry(:key, :value) in source.entries)
        if (key is String) key: _freezeJsonValue(value),
    });

Object? _freezeJsonValue(Object? value) {
  if (value is Map<Object?, Object?>) return _freezeJsonMap(value);
  if (value is List<Object?>) {
    return List<Object?>.unmodifiable(value.map(_freezeJsonValue));
  }
  return value;
}

const String _kDefaultInitializeInstructions = '''
Polyglot App MCP Server (`$kPolyglotAppMcpServerName`) — Multi-Session & Cross-Device Orchestration Guide

1. ASYNC-FIRST DISPATCH RULE (MANDATORY for `polyglot_send_to_session`)
- Default to asynchronous dispatch (`"waitForTurn": false`).
- Long-running tasks (writing or editing code, debugging, refactoring, building, installing dependencies, running test suites, or multi-step workflows) MUST NEVER set `"waitForTurn": true`. Blocking with `waitForTurn: true` freezes the caller session's entire turn until timeout.
- Only set `"waitForTurn": true` for ultra-short probes or quick factual queries expected to complete in under 15s (and set a tight `"timeoutSec"`, e.g. 15).
- For long-running work: dispatch with `"waitForTurn": false`, record the returned `sessionId`, and inspect progress non-blockingly using `polyglot_read_session` (`tailTurns`, `includeToolOutput: false`). Delegated turns automatically wake the parent session via `orchestration.child_completed` upon completion; do not poll with timers.

2. PERMISSION SYMMETRY & INHERITANCE (`polyglot_create_session` & `polyglot_send_to_session`)
- Both `polyglot_create_session` and `polyglot_send_to_session` (when `sessionId` is omitted to create a new sibling session) accept the same session-creation parameters: `bypassPermissions`, `agentId`, `workspacePath`, `projectId`, `nodeId`, and `title`.
- `bypassPermissions` semantics & no-escalation security boundary:
  - Pass `false` explicitly to require interactive approvals (downgrading from a bypass-enabled caller is always allowed).
  - Pass `true` explicitly ONLY from a trusted non-session caller or a calling session that already runs with `bypassPermissions: true`. An approval-gated calling session (`bypassPermissions: false`) CANNOT escalate a child session or side branch to `bypassPermissions: true` (rejected with `permission_escalation_denied`).
  - Omit `bypassPermissions` on `polyglot_send_to_session` (implicit session creation) to inherit the calling session's `bypassPermissions` policy (defaults to `false` when no caller session context exists).
  - Omit `bypassPermissions` on `polyglot_create_session` to default to `false`.

3. CROSS-DEVICE ROUTING (`nodeId`)
- Call `polyglot_list_nodes` to discover the local node and online remote nodes connected via the Relay Hub.
- Pass `nodeId` on any `polyglot_*` tool to target a remote node (or `"all"` on `polyglot_list_sessions` / `polyglot_search_sessions`).
''';

List<Map<String, Object?>> _buildDefaultCoreTools() {
  final out = <Map<String, Object?>>[
    <String, Object?>{
      'name': 'polyglot_list_nodes',
      'description':
          'List the local Polyglot node and all online remote desktop, mobile, '
          'or cloud nodes connected to the Relay Hub along with their platform, '
          'projects, and sessions. Use any returned nodeId with other '
          'polyglot_* tools to inspect sessions, read diffs, or dispatch work '
          'across devices.',
      'annotations': const <String, Object?>{
        'readOnlyHint': true,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{},
      },
    },
  ];

  final baseTools = <Map<String, Object?>>[
    <String, Object?>{
      'name': 'polyglot_list_projects',
      'description':
          'List registered logical projects along with their discovered Git '
          'worktrees, linked workspaces, active workspace path, and session '
          'counts on the local node or a target remote node.',
      'annotations': const <String, Object?>{
        'readOnlyHint': true,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'refresh': <String, Object?>{
            'type': 'boolean',
            'description':
                'When true, re-run Git worktree discovery for registered Git '
                'projects before returning.',
          },
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_add_project',
      'description':
          'Register a directory as a logical Project on the local node or a '
          'target remote node, optionally creating the directory on disk when '
          'createIfMissing is true.',
      'annotations': const <String, Object?>{
        'readOnlyHint': false,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'required': <String>['path'],
        'properties': <String, Object?>{
          'path': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description': 'Absolute directory path to register.',
          },
          'name': <String, Object?>{
            'type': 'string',
            'description': 'Optional display name alias shown in Projects.',
          },
          'createIfMissing': <String, Object?>{
            'type': 'boolean',
            'description':
                'When true, create the directory on disk if it does not exist.',
          },
          'selectActive': <String, Object?>{
            'type': 'boolean',
            'description':
                'When true, set this directory as the active workspace.',
          },
          'pinned': <String, Object?>{
            'type': 'boolean',
            'description': 'When true, pin this project to the top of Projects.',
          },
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_update_project',
      'description':
          'Rename a registered project\'s display alias or toggle its pinned '
          'state on the local or target remote node.',
      'annotations': const <String, Object?>{
        'readOnlyHint': false,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'required': <String>['id'],
        'properties': <String, Object?>{
          'id': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description': 'Registered project ID (or normalized root path).',
          },
          'name': <String, Object?>{
            'type': 'string',
            'description':
                'New display name alias (pass empty string to reset).',
          },
          'pinned': <String, Object?>{
            'type': 'boolean',
            'description': 'Pin (true) or unpin (false) the project.',
          },
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_remove_project',
      'description':
          'Remove a project from Polyglot\'s Projects list on the local or '
          'target remote node without deleting any files on disk.',
      'annotations': const <String, Object?>{
        'readOnlyHint': false,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'required': <String>['id'],
        'properties': <String, Object?>{
          'id': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description': 'Registered project ID (or normalized path).',
          },
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_list_worktrees',
      'description':
          'List all concrete workspaces (main checkout, Git worktrees, and '
          'linked workspace folders) belonging to a registered Project on the '
          'local or target remote node.',
      'annotations': const <String, Object?>{
        'readOnlyHint': true,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'required': <String>['projectId'],
        'properties': <String, Object?>{
          'projectId': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description': 'Owning project ID or directory path.',
          },
          'refresh': <String, Object?>{
            'type': 'boolean',
            'description':
                'When true (default), refresh Git worktree discovery first.',
          },
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_create_worktree',
      'description':
          'Create a new Git worktree (or attach a linked non-Git workspace '
          'directory when kind="linked_folder") under a registered Project on '
          'the local or target remote node.',
      'annotations': const <String, Object?>{
        'readOnlyHint': false,
        'destructiveHint': false,
        'idempotentHint': false,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'required': <String>['projectId'],
        'properties': <String, Object?>{
          'projectId': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description': 'Owning project ID or root directory path.',
          },
          'branch': <String, Object?>{
            'type': 'string',
            'description': 'Git branch name to check out or create.',
          },
          'path': <String, Object?>{
            'type': 'string',
            'description': 'Optional target directory path.',
          },
          'baseRef': <String, Object?>{
            'type': 'string',
            'description': 'Optional base Git ref or commit SHA.',
          },
          'createBranch': <String, Object?>{
            'type': 'boolean',
            'description': 'When true (default), create the branch.',
          },
          'selectActive': <String, Object?>{
            'type': 'boolean',
            'description': 'When true, select the created workspace active.',
          },
          'kind': <String, Object?>{
            'type': 'string',
            'enum': <String>['worktree', 'linked_folder'],
            'description': 'Workspace kind ("worktree" or "linked_folder").',
          },
          'createIfMissing': <String, Object?>{
            'type': 'boolean',
            'description': 'Create directory on disk if missing.',
          },
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_list_sessions',
      'description':
          'List Polyglot sessions on the local node, on a specific remote '
          'nodeId, or across all online nodes with nodeId="all", with optional '
          'projectId, workspacePath, pinned, and limit filters.',
      'annotations': const <String, Object?>{
        'readOnlyHint': true,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'projectId': <String, Object?>{
            'type': 'string',
            'description': 'Optional project ID filter.',
          },
          'workspacePath': <String, Object?>{
            'type': 'string',
            'description': 'Optional workspace or worktree directory filter.',
          },
          'pinned': <String, Object?>{
            'type': 'boolean',
            'description': 'Optional pinned status filter.',
          },
          'limit': <String, Object?>{
            'type': 'integer',
            'minimum': 1,
            'description': 'Maximum number of sessions to return.',
          },
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_create_session',
      'description':
          'Create and optionally select a new Polyglot session attached to a '
          'Project root or specific workspace directory on the local or target '
          'remote node. Optionally pass initialPrompt (and reasoningEffort) to '
          'create and dispatch atomically. $_kChildWakeupGuidance',
      'annotations': const <String, Object?>{
        'readOnlyHint': false,
        'destructiveHint': false,
        'idempotentHint': false,
        'openWorldHint': false,
      },
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'projectId': const <String, Object?>{
            'type': 'string',
            'description': 'Optional registered project ID for the new session.',
          },
          'workspacePath': const <String, Object?>{
            'type': 'string',
            'description': 'Optional workspace directory path for the session.',
          },
          'agentId': const <String, Object?>{
            'type': 'string',
            'description': 'Optional ACP agent profile ID.',
          },
          'title': const <String, Object?>{
            'type': 'string',
            'description': 'Optional initial session title.',
          },
          'modelId': const <String, Object?>{
            'type': 'string',
            'description': 'Optional initial model identifier.',
          },
          'thoughtLevel': const <String, Object?>{
            'type': 'string',
            'description': 'Optional initial thought level value.',
          },
          'modeId': const <String, Object?>{
            'type': 'string',
            'description': 'Optional initial ACP session mode identifier.',
          },
          'bypassPermissions': const <String, Object?>{
            'type': 'boolean',
            'description':
                'Optional permission bypass flag (defaults to false; non-bypass '
                'calling sessions cannot escalate to true).',
          },
          'select': const <String, Object?>{
            'type': 'boolean',
            'description':
                'When true (default), make the new session active in the UI.',
          },
          'createFolderIfMissing': const <String, Object?>{
            'type': 'boolean',
            'description':
                'When true and workspacePath is provided, create it if missing.',
          },
          ..._kCreateSessionOverlayProperties,
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_update_session',
      'description':
          'Update a Polyglot session\'s title, pinned status, workspace '
          'directory, or active selection on the local or target remote node.',
      'annotations': const <String, Object?>{
        'readOnlyHint': false,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'required': <String>['id'],
        'properties': <String, Object?>{
          'id': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description': 'Target Polyglot session ID to update.',
          },
          'title': <String, Object?>{
            'type': 'string',
            'description': 'New custom display title for the session.',
          },
          'pinned': <String, Object?>{
            'type': 'boolean',
            'description': 'Pin (true) or unpin (false) the session.',
          },
          'workspacePath': <String, Object?>{
            'type': 'string',
            'description': 'Workspace directory to associate with the session.',
          },
          'select': <String, Object?>{
            'type': 'boolean',
            'description': 'When true, switch the host UI to this session.',
          },
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_delete_session',
      'description':
          'Close and permanently delete a Polyglot session by ID on the local '
          'or target remote node.',
      'annotations': const <String, Object?>{
        'readOnlyHint': false,
        'destructiveHint': true,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'required': <String>['id'],
        'properties': <String, Object?>{
          'id': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description': 'Target Polyglot session ID to delete.',
          },
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_read_session',
      'description':
          'Read bounded transcript entries, active task plan, and optional '
          'diff summaries from a Polyglot session by ID on the local or target '
          'remote node. Auto-routes to the owning remote node when nodeId is '
          'omitted.',
      'annotations': const <String, Object?>{
        'readOnlyHint': true,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'required': <String>['id'],
        'properties': <String, Object?>{
          'id': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description': 'Target Polyglot session ID.',
          },
          'tailTurns': <String, Object?>{
            'type': 'integer',
            'minimum': 1,
            'maximum': 100,
            'description':
                'Return the last N turns (default 12, max 100; ignored when '
                'fromEntry is set).',
          },
          'fromEntry': <String, Object?>{
            'type': 'integer',
            'minimum': 0,
            'description': 'Optional 0-based transcript entry offset.',
          },
          'maxEntries': <String, Object?>{
            'type': 'integer',
            'minimum': 1,
            'maximum': 200,
            'description': 'Maximum entries to return (default 80, max 200).',
          },
          'includeThoughts': <String, Object?>{
            'type': 'boolean',
            'description': 'Include agent reasoning blocks (default false).',
          },
          'includeToolOutput': <String, Object?>{
            'type': 'boolean',
            'description': 'Include truncated tool outputs (default false).',
          },
          'includePlan': <String, Object?>{
            'type': 'boolean',
            'description': 'Include active task plan (default true).',
          },
          'includeDiffs': <String, Object?>{
            'type': 'boolean',
            'description': 'Include modified file diff summaries (default false).',
          },
          'maxCharsPerEntry': <String, Object?>{
            'type': 'integer',
            'minimum': 256,
            'maximum': 32000,
            'description': 'Character cap per entry (default 8000, max 32000).',
          },
          'scope': <String, Object?>{
            'type': 'string',
            'enum': <String>['mainline', 'branch', 'all_active'],
            'description':
                'Transcript visibility scope ("mainline", "branch", or '
                '"all_active").',
          },
          'branchId': <String, Object?>{
            'type': 'string',
            'description': 'Target side branch ID when scope is "branch".',
          },
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_search_sessions',
      'description':
          'Full-text search across Polyglot session titles and transcripts on '
          'the local node, on a specific remote nodeId, or across all online '
          'nodes (nodeId="all"), optionally scoped to a projectId.',
      'annotations': const <String, Object?>{
        'readOnlyHint': true,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'required': <String>['query'],
        'properties': <String, Object?>{
          'query': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description': 'Non-empty search keywords or phrase.',
          },
          'projectId': <String, Object?>{
            'type': 'string',
            'description': 'Optional project ID filter.',
          },
          'limit': <String, Object?>{
            'type': 'integer',
            'minimum': 1,
            'maximum': 100,
            'description': 'Maximum matching sessions (default 20, max 100).',
          },
          'scope': <String, Object?>{
            'type': 'string',
            'enum': <String>['mainline', 'branch', 'all_active'],
            'description': 'Transcript search scope ("mainline", "branch", or "all_active").',
          },
          'branchId': <String, Object?>{
            'type': 'string',
            'description': 'Optional side branch ID when scope is "branch".',
          },
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_read_session_diffs',
      'description':
          'Read the structured list of file edits/diffs (and optionally '
          'bounded oldText/newText contents) produced in a local or remote '
          'Polyglot session.',
      'annotations': const <String, Object?>{
        'readOnlyHint': true,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'required': <String>['id'],
        'properties': <String, Object?>{
          'id': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description': 'Target Polyglot session ID.',
          },
          'includeContent': <String, Object?>{
            'type': 'boolean',
            'description': 'Include bounded oldText/newText bodies (default false).',
          },
          'maxCharsPerDiff': <String, Object?>{
            'type': 'integer',
            'minimum': 256,
            'maximum': 64000,
            'description': 'Character cap per diff field when includeContent is true.',
          },
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_send_to_session',
      'description':
          'Dispatch a prompt to an existing local or remote Polyglot session '
          '(or omit sessionId to implicitly create a new sibling session with '
          'symmetric creation options including bypassPermissions). '
          'Async-first: always pass waitForTurn=false for long-running work '
          'and inspect progress via polyglot_read_session. $_kChildWakeupGuidance',
      'annotations': const <String, Object?>{
        'readOnlyHint': false,
        'destructiveHint': false,
        'idempotentHint': false,
        'openWorldHint': true,
      },
      'inputSchema': <String, Object?>{
        'type': 'object',
        'required': const <String>['prompt'],
        'properties': <String, Object?>{
          'sessionId': const <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description':
                'Existing target Polyglot session ID. Omit to implicitly '
                'create a new sibling session.',
          },
          'projectId': const <String, Object?>{
            'type': 'string',
            'description': 'Optional project ID when creating a sibling session.',
          },
          'workspacePath': const <String, Object?>{
            'type': 'string',
            'description': 'Optional workspace path when creating a sibling session.',
          },
          'agentId': const <String, Object?>{
            'type': 'string',
            'description': 'Optional ACP agent ID when creating a sibling session.',
          },
          'title': const <String, Object?>{
            'type': 'string',
            'description': 'Optional title when creating a sibling session.',
          },
          'bypassPermissions': const <String, Object?>{
            'type': 'boolean',
            'description':
                'Optional permission bypass flag when implicitly creating a '
                'sibling session (inherits caller policy when omitted; '
                'non-bypass callers cannot escalate to true).',
          },
          'prompt': const <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description': 'Non-empty prompt text to dispatch.',
          },
          'dispatchId': const <String, Object?>{
            'type': 'string',
            'description': 'Optional idempotency key for the dispatch.',
          },
          'waitForTurn': const <String, Object?>{
            'type': 'boolean',
            'description':
                'Wait for turn completion (default false; reserve true strictly '
                'for ultra-short <15s probes).',
          },
          'timeoutSec': const <String, Object?>{
            'type': 'integer',
            'minimum': 5,
            'maximum': 600,
            'description':
                'Maximum seconds to wait when waitForTurn is true (default 120, '
                'range 5..600).',
          },
          'queueIfBusy': const <String, Object?>{
            'type': 'boolean',
            'description': 'Enqueue FIFO if target session is busy (default true).',
          },
          'select': const <String, Object?>{
            'type': 'boolean',
            'description': 'Switch host UI to target session (default false).',
          },
          ..._kSendToSessionOverlayProperties,
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_branch_fanout',
      'description':
          'Fan out a prompt in parallel to one or more models as isolated '
          'attached side branches on a local or remote Polyglot session '
          '(max_fanout_depth = $kDefaultMaxFanoutDepth). Side branches default '
          'to read-only unless a target binds an isolated Git worktree with '
          'bypassPermissions=true.',
      'annotations': const <String, Object?>{
        'readOnlyHint': false,
        'destructiveHint': false,
        'idempotentHint': false,
        'openWorldHint': true,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'required': <String>['prompt', 'targets'],
        'properties': <String, Object?>{
          'sessionId': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description':
                'Target Polyglot session ID (defaults to calling session).',
          },
          'prompt': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description': 'Prompt text dispatched to every target branch.',
          },
          'targets': <String, Object?>{
            'type': 'array',
            'minItems': 1,
            'maxItems': kDefaultMaxFanoutTargets,
            'description':
                'Non-empty list of 1-$kDefaultMaxFanoutTargets target agent '
                'profile IDs (strings) or target objects {agentProfileId, '
                'title?, worktreePath?, bypassPermissions?, configOverrides?}.',
            'items': <String, Object?>{
              'oneOf': <Object?>[
                <String, Object?>{'type': 'string', 'minLength': 1},
                <String, Object?>{
                  'type': 'object',
                  'required': <String>['agentProfileId'],
                  'properties': <String, Object?>{
                    'agentProfileId': <String, Object?>{
                      'type': 'string',
                      'minLength': 1,
                    },
                    'title': <String, Object?>{'type': 'string'},
                    'worktreePath': <String, Object?>{'type': 'string'},
                    'bypassPermissions': <String, Object?>{'type': 'boolean'},
                    'configOverrides': <String, Object?>{'type': 'object'},
                  },
                },
              ],
            },
          },
          'anchorEntryId': <String, Object?>{
            'type': 'string',
            'description': 'Optional mainline entry ID to anchor branches to.',
          },
          'autoLand': <String, Object?>{
            'type': 'boolean',
            'description':
                'Auto-land short single-turn replies onto mainline when true.',
          },
          'returnPolicy': <String, Object?>{
            'type': 'string',
            'enum': <String>['direct', 'manual', 'agent_decided'],
            'description':
                'Return policy ("direct" or "manual"; legacy "agent_decided" '
                'aliases "manual").',
          },
          'waitForCompletion': <String, Object?>{
            'type': 'boolean',
            'description':
                'Wait until spawned branches finish their initial turn (default false).',
          },
          'timeoutSec': <String, Object?>{
            'type': 'integer',
            'minimum': 5,
            'maximum': 600,
            'description': 'Max seconds to wait when waitForCompletion is true.',
          },
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_branch_return',
      'description':
          'Explicitly land a side branch back onto canonical mainline on a '
          'local or remote Polyglot session with a concise natural summary '
          'message and transcript index pointer back to the full branch history.',
      'annotations': const <String, Object?>{
        'readOnlyHint': false,
        'destructiveHint': false,
        'idempotentHint': false,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'sessionId': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description': 'Owning session ID (defaults to calling session).',
          },
          'branchId': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description':
                'Side branch ID to land (defaults to calling branch when '
                'invoked from a branch-scoped MCP endpoint).',
          },
          'summary': <String, Object?>{
            'type': 'string',
            'description': 'Concise natural summary to post onto mainline.',
          },
          'disposeUpstream': <String, Object?>{
            'type': 'boolean',
            'description': 'Close upstream provider branch session (default true).',
          },
          'switchAdopted': <String, Object?>{
            'type': 'boolean',
            'description':
                'Replace an already-adopted sibling reply at the same anchor.',
          },
        },
      },
    },
    <String, Object?>{
      'name': 'polyglot_branch_peek',
      'description':
          'Pull active mainline delta entries, sibling landed summary indices, '
          'and optional full sibling peer transcript entries strictly on demand '
          'on a local or remote Polyglot session.',
      'annotations': const <String, Object?>{
        'readOnlyHint': true,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'sessionId': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description': 'Owning session ID (defaults to calling session).',
          },
          'branchId': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description':
                'Optional side branch ID used to compute mainline delta since fork.',
          },
          'sinceEntryId': <String, Object?>{
            'type': 'string',
            'description': 'Optional mainline entry ID cursor.',
          },
          'includeSiblingSummaries': <String, Object?>{
            'type': 'boolean',
            'description': 'Include landed sibling branch summaries (default true).',
          },
          'readBranchId': <String, Object?>{
            'type': 'string',
            'description': 'Optional sibling branch ID to inspect full entries.',
          },
        },
      },
    },
    _deepCopyJsonMap(kSetReasoningEffortToolDefinition),
  ];

  for (final tool in baseTools) {
    final copy = _deepCopyJsonMap(tool);
    _ensureNodeIdProperty(copy, kCanonicalNodeIdPropertySchema);
    out.add(copy);
  }
  return out;
}
