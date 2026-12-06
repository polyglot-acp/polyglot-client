import 'json_helpers.dart';
import 'protocol_types.dart';

/// Envelope for a `session/update` notification.
final class SessionUpdateEvent {
  const SessionUpdateEvent({required this.sessionId, required this.update});

  factory SessionUpdateEvent.fromJson(Map<String, Object?> params) {
    final sessionId =
        optionalString(params, 'sessionId') ??
        optionalString(params, 'session_id') ??
        requireString(params, 'sessionId', context: 'session/update');
    final updateMap = requireJsonMap(
      params['update'],
      context: 'session/update.update',
    );
    return SessionUpdateEvent(
      sessionId: sessionId,
      update: SessionUpdate.fromJson(updateMap),
    );
  }

  final String sessionId;
  final SessionUpdate update;
}

/// File location referenced by a tool call.
final class ToolCallLocation {
  const ToolCallLocation({required this.path, this.line});

  factory ToolCallLocation.fromJson(Map<String, Object?> json) =>
      ToolCallLocation(
        path: requireString(json, 'path', context: 'ToolCallLocation'),
        line: optionalInt(json, 'line'),
      );

  final String path;
  final int? line;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    if (line != null) 'line': line,
  };
}

/// Typed content item attached to a tool call (`content`, `diff`, `terminal`).
sealed class ToolCallContent {
  const ToolCallContent();

  factory ToolCallContent.fromJson(Map<String, Object?> json) {
    final type = optionalString(json, 'type') ?? 'unknown';
    return switch (type) {
      'content' => ToolCallBlockContent(
        ContentBlock.fromJson(
          requireJsonMap(json['content'], context: 'ToolCallBlockContent'),
        ),
      ),
      'diff' => ToolCallDiffContent(
        path: requireString(json, 'path', context: 'ToolCallDiffContent'),
        oldText: optionalString(json, 'oldText'),
        newText: requireString(json, 'newText', context: 'ToolCallDiffContent'),
      ),
      'terminal' => ToolCallTerminalContent(
        terminalId: requireString(
          json,
          'terminalId',
          context: 'ToolCallTerminalContent',
        ),
        command: optionalString(json, 'command'),
        output: optionalString(json, 'output'),
        exitCode: optionalInt(json, 'exitCode'),
      ),
      _ => ToolCallUnknownContent(
        type: type,
        raw: Map<String, Object?>.unmodifiable(json),
      ),
    };
  }

  Map<String, Object?> toJson();
}

final class ToolCallBlockContent extends ToolCallContent {
  const ToolCallBlockContent(this.block);
  final ContentBlock block;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'content',
    'content': block.toJson(),
  };
}

final class ToolCallDiffContent extends ToolCallContent {
  const ToolCallDiffContent({
    required this.path,
    required this.newText,
    this.oldText,
  });

  final String path;
  final String? oldText;
  final String newText;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'diff',
    'path': path,
    if (oldText != null) 'oldText': oldText,
    'newText': newText,
  };
}

final class ToolCallTerminalContent extends ToolCallContent {
  const ToolCallTerminalContent({
    required this.terminalId,
    this.command,
    this.output,
    this.exitCode,
  });

  final String terminalId;
  final String? command;
  final String? output;
  final int? exitCode;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'terminal',
    'terminalId': terminalId,
    if (command != null) 'command': command,
    if (output != null) 'output': output,
    if (exitCode != null) 'exitCode': exitCode,
  };
}

final class ToolCallUnknownContent extends ToolCallContent {
  const ToolCallUnknownContent({required this.type, required this.raw});
  final String type;
  final Map<String, Object?> raw;

  @override
  Map<String, Object?> toJson() => raw;
}

/// Lifecycle status of a tool call.
enum ToolCallStatus {
  pending('pending'),
  inProgress('in_progress'),
  completed('completed'),
  failed('failed');

  const ToolCallStatus(this.wireValue);

  final String wireValue;

  static ToolCallStatus? tryFromWire(String? value) => switch (value) {
    'pending' => ToolCallStatus.pending,
    'in_progress' => ToolCallStatus.inProgress,
    'completed' => ToolCallStatus.completed,
    'failed' => ToolCallStatus.failed,
    _ => null,
  };
}

/// Entry in an agent's execution plan (`plan` update).
final class PlanEntry {
  const PlanEntry({required this.content, required this.status, this.priority});

  factory PlanEntry.fromJson(Map<String, Object?> json) => PlanEntry(
    content:
        optionalString(json, 'content') ??
        optionalString(json, 'title') ??
        optionalString(json, 'step') ??
        requireString(json, 'content', context: 'PlanEntry'),
    status: optionalString(json, 'status') ?? 'pending',
    priority: optionalString(json, 'priority'),
  );

  final String content;
  final String status;
  final String? priority;

  Map<String, Object?> toJson() => <String, Object?>{
    'content': content,
    'status': status,
    if (priority != null) 'priority': priority,
  };
}

/// Slash command advertised via `available_commands_update`.
final class AvailableCommand {
  const AvailableCommand({
    required this.name,
    required this.description,
    this.inputHint,
    this.meta,
  });

  factory AvailableCommand.fromJson(Map<String, Object?> json) {
    final inputMap = optionalJsonMap(json['input'], context: 'command.input');
    final rawMeta = json['_meta'];
    final meta = rawMeta is Map<Object?, Object?>
        ? Map<String, Object?>.unmodifiable(
            requireJsonMap(rawMeta, context: 'AvailableCommand._meta'),
          )
        : null;
    return AvailableCommand(
      name: requireString(json, 'name', context: 'AvailableCommand'),
      description: optionalString(json, 'description') ?? '',
      inputHint: inputMap != null ? optionalString(inputMap, 'hint') : null,
      meta: meta,
    );
  }

  final String name;
  final String description;
  final String? inputHint;
  final Map<String, Object?>? meta;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'description': description,
    if (inputHint != null) 'input': <String, Object?>{'hint': inputHint},
    if (meta != null && meta!.isNotEmpty) '_meta': meta,
  };
}

/// Sealed algebraic type for all ACP `session/update` variants.
sealed class SessionUpdate {
  const SessionUpdate();

  factory SessionUpdate.fromJson(Map<String, Object?> json) {
    final kind = optionalString(json, 'sessionUpdate') ?? 'unknown';
    return switch (kind) {
      'agent_message_chunk' => AgentMessageChunkUpdate(
        content: ContentBlock.fromJson(
          requireJsonMap(
            json['content'],
            context: 'agent_message_chunk.content',
          ),
        ),
        messageId: optionalString(json, 'messageId'),
        phase: _extractAirPhase(json['_meta']),
      ),
      'agent_thought_chunk' => AgentThoughtChunkUpdate(
        content: ContentBlock.fromJson(
          requireJsonMap(
            json['content'],
            context: 'agent_thought_chunk.content',
          ),
        ),
        messageId: optionalString(json, 'messageId'),
      ),
      'user_message_chunk' => UserMessageChunkUpdate(
        content: ContentBlock.fromJson(
          requireJsonMap(
            json['content'],
            context: 'user_message_chunk.content',
          ),
        ),
        messageId: optionalString(json, 'messageId'),
      ),
      'tool_call' => _parseToolCallStart(json),
      'tool_call_update' => _parseToolCallPatch(json),
      'plan' => PlanUpdate(
        entries: optionalList(
          json,
          'entries',
          (raw) =>
              PlanEntry.fromJson(requireJsonMap(raw, context: 'PlanEntry')),
        ),
      ),
      'available_commands_update' => AvailableCommandsUpdate(
        commands: optionalList(
          json,
          'availableCommands',
          (raw) => AvailableCommand.fromJson(
            requireJsonMap(raw, context: 'AvailableCommand'),
          ),
        ),
      ),
      'current_mode_update' => CurrentModeUpdate(
        currentModeId: requireString(
          json,
          'currentModeId',
          context: 'current_mode_update',
        ),
      ),
      'config_option_update' => ConfigOptionUpdate(
        configOptions: optionalList(
          json,
          'configOptions',
          (raw) => ConfigOption.fromJson(
            requireJsonMap(raw, context: 'ConfigOption'),
          ),
        ),
      ),
      'session_info_update' => _parseSessionInfoUpdate(json),
      'usage_update' => _parseUsageUpdate(json),
      'goal_update' || 'goal_updated' || 'goal' => GoalUpdate(
        goal: GoalSnapshot.fromJson(json),
      ),
      'turn_completed' => _parseTurnCompletedUpdate(json),
      'subagent_spawned' => _parseSubagentActivityUpdate(json, isActive: true),
      'subagent_finished' => _parseSubagentActivityUpdate(
        json,
        isActive: false,
      ),
      _ => UnknownSessionUpdate(
        kind: kind,
        raw: Map<String, Object?>.unmodifiable(json),
      ),
    };
  }

  static ToolCallStartUpdate _parseToolCallStart(Map<String, Object?> json) =>
      ToolCallStartUpdate(
        toolCallId: requireString(json, 'toolCallId', context: 'tool_call'),
        name: optionalString(json, 'name'),
        title:
            optionalString(json, 'title') ??
            optionalString(json, 'name') ??
            'Tool call',
        kind: optionalString(json, 'kind'),
        status:
            ToolCallStatus.tryFromWire(optionalString(json, 'status')) ??
            ToolCallStatus.pending,
        locations: optionalList(
          json,
          'locations',
          (raw) => ToolCallLocation.fromJson(
            requireJsonMap(raw, context: 'ToolCallLocation'),
          ),
        ),
        content: optionalList(
          json,
          'content',
          (raw) => ToolCallContent.fromJson(
            requireJsonMap(raw, context: 'ToolCallContent'),
          ),
        ),
        rawInput: json.containsKey('rawInput') ? json['rawInput'] : json['args'],
        rawOutput: json['rawOutput'],
      );

  static ToolCallPatchUpdate _parseToolCallPatch(Map<String, Object?> json) {
    String? terminalOutputDelta;
    String? terminalMetaId;
    int? terminalExitCode;

    final rawMeta = json['_meta'];
    if (rawMeta is Map<Object?, Object?>) {
      final meta = requireJsonMap(rawMeta, context: 'tool_call_update._meta');
      terminalMetaId =
          optionalString(meta, 'terminal_id') ??
          optionalString(meta, 'terminalId');

      final rawDelta = meta['terminal_output_delta'] ?? meta['terminal_output'];
      if (rawDelta is String) {
        terminalOutputDelta = rawDelta;
      } else if (rawDelta is Map<Object?, Object?>) {
        final deltaMap = requireJsonMap(
          rawDelta,
          context: 'tool_call_update._meta.terminal_output',
        );
        terminalOutputDelta =
            optionalString(deltaMap, 'data') ??
            optionalString(deltaMap, 'output') ??
            optionalString(deltaMap, 'text');
        terminalMetaId ??=
            optionalString(deltaMap, 'terminal_id') ??
            optionalString(deltaMap, 'terminalId');
      }

      final rawExit = meta['terminal_exit'];
      if (rawExit is num) {
        terminalExitCode = rawExit.toInt();
      } else if (rawExit is Map<Object?, Object?>) {
        final exitMap = requireJsonMap(
          rawExit,
          context: 'tool_call_update._meta.terminal_exit',
        );
        terminalExitCode =
            optionalInt(exitMap, 'exit_code') ??
            optionalInt(exitMap, 'exitCode');
        terminalMetaId ??=
            optionalString(exitMap, 'terminal_id') ??
            optionalString(exitMap, 'terminalId');
      }
    }

    return ToolCallPatchUpdate(
      toolCallId: requireString(
        json,
        'toolCallId',
        context: 'tool_call_update',
      ),
      name: optionalString(json, 'name'),
      title: optionalString(json, 'title'),
      kind: optionalString(json, 'kind'),
      status: ToolCallStatus.tryFromWire(optionalString(json, 'status')),
      locations: json.containsKey('locations')
          ? optionalList(
              json,
              'locations',
              (raw) => ToolCallLocation.fromJson(
                requireJsonMap(raw, context: 'ToolCallLocation'),
              ),
            )
          : null,
      content: json.containsKey('content')
          ? optionalList(
              json,
              'content',
              (raw) => ToolCallContent.fromJson(
                requireJsonMap(raw, context: 'ToolCallContent'),
              ),
            )
          : null,
      rawInput: json.containsKey('rawInput')
          ? json['rawInput']
          : (json.containsKey('args') ? json['args'] : null),
      hasRawInput: json.containsKey('rawInput') || json.containsKey('args'),
      rawOutput: json.containsKey('rawOutput') ? json['rawOutput'] : null,
      hasRawOutput: json.containsKey('rawOutput'),
      terminalOutputDelta: terminalOutputDelta,
      terminalMetaId: terminalMetaId,
      terminalExitCode: terminalExitCode,
    );
  }

  static SessionInfoUpdate _parseSessionInfoUpdate(Map<String, Object?> json) {
    final rawMeta = json['_meta'];
    final meta = rawMeta is Map<Object?, Object?>
        ? Map<String, Object?>.unmodifiable(
            requireJsonMap(rawMeta, context: 'session_info_update._meta'),
          )
        : null;
    GoalSnapshot? goal;
    var hasGoalMeta = false;
    final rawJetbrains = meta?['jetbrains'];
    if (rawJetbrains is Map<Object?, Object?>) {
      final rawAir = rawJetbrains['air'];
      if (rawAir is Map<Object?, Object?> && rawAir.containsKey('goal')) {
        hasGoalMeta = true;
        final rawGoal = rawAir['goal'];
        if (rawGoal is Map<Object?, Object?>) {
          goal = GoalSnapshot.fromJson(
            requireJsonMap(
              rawGoal,
              context: 'session_info_update._meta.jetbrains.air.goal',
            ),
          );
        }
      }
    }
    String? threadStatus;
    final rawCodex = meta?['codex'];
    if (rawCodex is Map<Object?, Object?>) {
      final rawStatus = rawCodex['threadStatus'];
      if (rawStatus is Map<Object?, Object?>) {
        final type = rawStatus['type'];
        if (type is String && type.trim().isNotEmpty) {
          threadStatus = type.trim().toLowerCase();
        }
      }
    }
    return SessionInfoUpdate(
      title: optionalString(json, 'title'),
      updatedAt: optionalString(json, 'updatedAt'),
      goal: goal,
      hasGoalMeta: hasGoalMeta,
      threadStatus: threadStatus,
      meta: meta,
    );
  }

  static String? _extractAirPhase(Object? rawMeta) {
    if (rawMeta is! Map<Object?, Object?>) return null;
    final jb = rawMeta['jetbrains'];
    if (jb is! Map<Object?, Object?>) return null;
    final air = jb['air'];
    if (air is! Map<Object?, Object?>) return null;
    final phase = air['phase'];
    return phase is String && phase.trim().isNotEmpty ? phase.trim() : null;
  }

  static TurnCompletedUpdate _parseTurnCompletedUpdate(
    Map<String, Object?> json,
  ) {
    final usageMap = optionalJsonMap(
      json['usage'],
      context: 'turn_completed.usage',
    );
    return TurnCompletedUpdate(
      stopReason: StopReason.fromWire(
        optionalString(json, 'stop_reason') ??
            optionalString(json, 'stopReason'),
      ),
      usage: usageMap != null ? TokenUsage.fromJson(usageMap) : null,
      elapsedMs:
          optionalInt(json, 'elapsed_ms') ?? optionalInt(json, 'elapsedMs'),
      promptId:
          optionalString(json, 'prompt_id') ?? optionalString(json, 'promptId'),
    );
  }

  static SubagentActivityUpdate _parseSubagentActivityUpdate(
    Map<String, Object?> json, {
    required bool isActive,
  }) => SubagentActivityUpdate(
    subagentId:
        optionalString(json, 'subagent_id') ??
        optionalString(json, 'subagentId'),
    description:
        optionalString(json, 'description') ??
        optionalString(json, 'subagent_type') ??
        optionalString(json, 'subagentType'),
    isActive: isActive,
    status: optionalString(json, 'status'),
    tokensUsed:
        optionalInt(json, 'tokens_used') ?? optionalInt(json, 'tokensUsed'),
  );

  static UsageUpdate _parseUsageUpdate(Map<String, Object?> json) {
    final costMap = optionalJsonMap(json['cost'], context: 'usage_update.cost');
    return UsageUpdate(
      used: optionalInt(json, 'used') ?? 0,
      size: optionalInt(json, 'size') ?? 0,
      costAmount: costMap != null ? optionalDouble(costMap, 'amount') : null,
      costCurrency: costMap != null
          ? optionalString(costMap, 'currency')
          : null,
    );
  }
}

/// Streamed assistant text/content chunk (`agent_message_chunk`).
final class AgentMessageChunkUpdate extends SessionUpdate {
  const AgentMessageChunkUpdate({
    required this.content,
    this.messageId,
    this.phase,
  });

  final ContentBlock content;
  final String? messageId;

  /// Optional AIR message phase (e.g. `'commentary'` or `'final_answer'`).
  final String? phase;
}

/// Streamed assistant reasoning chunk (`agent_thought_chunk`).
final class AgentThoughtChunkUpdate extends SessionUpdate {
  const AgentThoughtChunkUpdate({required this.content, this.messageId});

  final ContentBlock content;
  final String? messageId;
}

/// Replayed user content chunk (`user_message_chunk`, e.g., during `session/load`).
final class UserMessageChunkUpdate extends SessionUpdate {
  const UserMessageChunkUpdate({required this.content, this.messageId});

  final ContentBlock content;
  final String? messageId;
}

/// New tool invocation started by the agent (`tool_call`).
final class ToolCallStartUpdate extends SessionUpdate {
  const ToolCallStartUpdate({
    required this.toolCallId,
    required this.title,
    required this.status,
    this.name,
    this.kind,
    this.locations = const [],
    this.content = const [],
    this.rawInput,
    this.rawOutput,
  });

  final String toolCallId;
  final String? name;
  final String title;
  final String? kind;
  final ToolCallStatus status;
  final List<ToolCallLocation> locations;
  final List<ToolCallContent> content;
  final Object? rawInput;
  final Object? rawOutput;
}

/// Incremental patch/upsert for an existing tool call (`tool_call_update`).
final class ToolCallPatchUpdate extends SessionUpdate {
  const ToolCallPatchUpdate({
    required this.toolCallId,
    this.name,
    this.title,
    this.kind,
    this.status,
    this.locations,
    this.content,
    this.rawInput,
    this.hasRawInput = false,
    this.rawOutput,
    this.hasRawOutput = false,
    this.terminalOutputDelta,
    this.terminalMetaId,
    this.terminalExitCode,
  });

  final String toolCallId;
  final String? name;
  final String? title;
  final String? kind;
  final ToolCallStatus? status;
  final List<ToolCallLocation>? locations;
  final List<ToolCallContent>? content;
  final Object? rawInput;
  final bool hasRawInput;
  final Object? rawOutput;
  final bool hasRawOutput;
  final String? terminalOutputDelta;
  final String? terminalMetaId;
  final int? terminalExitCode;
}

/// Updated execution plan (`plan`).
final class PlanUpdate extends SessionUpdate {
  const PlanUpdate({required this.entries});
  final List<PlanEntry> entries;
}

/// Updated slash command list (`available_commands_update`).
final class AvailableCommandsUpdate extends SessionUpdate {
  const AvailableCommandsUpdate({required this.commands});
  final List<AvailableCommand> commands;
}

/// Execution mode changed (`current_mode_update`).
final class CurrentModeUpdate extends SessionUpdate {
  const CurrentModeUpdate({required this.currentModeId});
  final String currentModeId;
}

/// Session configuration options updated (`config_option_update`).
final class ConfigOptionUpdate extends SessionUpdate {
  const ConfigOptionUpdate({required this.configOptions});
  final List<ConfigOption> configOptions;
}

/// Session metadata updated (`session_info_update`, e.g., auto-generated title,
/// AIR `_meta.jetbrains.air.goal` state, or Codex `_meta.codex.threadStatus`).
final class SessionInfoUpdate extends SessionUpdate {
  const SessionInfoUpdate({
    this.title,
    this.updatedAt,
    this.goal,
    this.hasGoalMeta = false,
    this.threadStatus,
    this.meta,
  });

  final String? title;
  final String? updatedAt;
  final GoalSnapshot? goal;
  final bool hasGoalMeta;
  final String? threadStatus;
  final Map<String, Object?>? meta;
}

/// Context window usage update (`usage_update`).
final class UsageUpdate extends SessionUpdate {
  const UsageUpdate({
    required this.used,
    required this.size,
    this.costAmount,
    this.costCurrency,
  });

  final int used;
  final int size;
  final double? costAmount;
  final String? costCurrency;
}

/// Lifecycle state of a session-level autonomous `/goal` run (Codex AIR
/// `_session/goal`, Antigravity `/goal`, Grok `/goal`).
enum GoalStatus {
  idle('idle'),
  active('active'),
  paused('paused'),
  blocked('blocked'),
  complete('complete'),
  limited('limited');

  const GoalStatus(this.wireValue);
  final String wireValue;

  static GoalStatus fromWire(String? raw) {
    final norm = raw?.trim().toLowerCase();
    if (norm == null || norm.isEmpty) return GoalStatus.idle;
    if (norm.contains('paused')) return GoalStatus.paused;
    if (norm.contains('limit') ||
        norm.contains('cancel') ||
        norm == 'interrupted' ||
        norm == 'budget_exceeded') {
      return GoalStatus.limited;
    }
    return switch (norm) {
      'active' || 'running' || 'in_progress' => GoalStatus.active,
      'blocked' || 'needs_input' => GoalStatus.blocked,
      'complete' || 'completed' || 'done' || 'goal_completed' =>
        GoalStatus.complete,
      _ => GoalStatus.idle,
    };
  }
}

/// Typed outcome returned by `AcpClient.controlGoal` so empty `{}` acknowledgements
/// (e.g. `codex-acp` `_session/goal`) are distinguished from unsupported RPCs.
final class GoalControlResult {
  const GoalControlResult({required this.accepted, this.snapshot});

  /// Whether the agent accepted the `_session/goal` control RPC.
  final bool accepted;

  /// Optional goal snapshot included in the RPC result, if returned by the server.
  final GoalSnapshot? snapshot;
}

/// Immutable snapshot of an active or completed autonomous goal on a session.
final class GoalSnapshot {
  const GoalSnapshot({
    required this.status,
    this.objective,
    this.tokenBudget,
    this.tokensUsed,
    this.timeBudgetSeconds,
    this.timeUsedSeconds,
    this.reason,
    this.phase,
    this.activeSubagent,
    this.workerRounds,
    this.verifyRounds,
    this.lastEvent,
  });

  factory GoalSnapshot.fromJson(Map<String, Object?> raw) {
    final rawGoal = raw['goal'];
    final map = rawGoal is Map<Object?, Object?>
        ? requireJsonMap(rawGoal, context: 'goal')
        : raw;
    final elapsedMs =
        optionalInt(map, 'elapsed_ms') ?? optionalInt(map, 'elapsedMs');
    final timeUsedSeconds =
        optionalInt(map, 'timeUsedSeconds') ??
        optionalInt(map, 'time_used_seconds') ??
        (elapsedMs != null ? (elapsedMs / 1000).round() : null);
    final isPlanning = optionalBool(map, 'planning') ?? false;
    final rawPhase = optionalString(map, 'phase')?.trim();
    final phase = isPlanning
        ? 'planning'
        : (rawPhase != null && rawPhase.isNotEmpty ? rawPhase : null);
    return GoalSnapshot(
      status: GoalStatus.fromWire(
        optionalString(map, 'status') ?? optionalString(map, 'state'),
      ),
      objective:
          optionalString(map, 'objective') ??
          optionalString(map, 'goal') ??
          optionalString(map, 'description'),
      tokenBudget:
          optionalInt(map, 'tokenBudget') ?? optionalInt(map, 'token_budget'),
      tokensUsed:
          optionalInt(map, 'tokensUsed') ?? optionalInt(map, 'tokens_used'),
      timeBudgetSeconds:
          optionalInt(map, 'timeBudgetSeconds') ??
          optionalInt(map, 'time_budget_seconds'),
      timeUsedSeconds: timeUsedSeconds,
      reason:
          optionalString(map, 'reason') ??
          optionalString(map, 'pause_message') ??
          optionalString(map, 'pauseMessage') ??
          optionalString(map, 'message'),
      phase: phase,
      activeSubagent:
          optionalString(map, 'activeSubagent') ??
          optionalString(map, 'active_subagent'),
      workerRounds:
          optionalInt(map, 'workerRounds') ??
          optionalInt(map, 'total_worker_rounds'),
      verifyRounds:
          optionalInt(map, 'verifyRounds') ??
          optionalInt(map, 'total_verify_rounds'),
      lastEvent:
          optionalString(map, 'lastEvent') ?? optionalString(map, 'last_event'),
    );
  }

  final GoalStatus status;
  final String? objective;
  final int? tokenBudget;
  final int? tokensUsed;
  final int? timeBudgetSeconds;
  final int? timeUsedSeconds;
  final String? reason;

  /// Execution phase (e.g. `'planning'`, `'executing'`, `'verifying'`).
  final String? phase;

  /// Description of an active helper subagent running on behalf of this goal
  /// (e.g. Grok's `'goal plan writer'`).
  final String? activeSubagent;
  final int? workerRounds;
  final int? verifyRounds;
  final String? lastEvent;

  /// Normalized token budget progress (`0.0` to `1.0`) when both budget & usage
  /// are reported by the agent.
  double? get tokenProgress {
    final budget = tokenBudget;
    final used = tokensUsed;
    if (budget == null || budget <= 0 || used == null) return null;
    return (used / budget).clamp(0.0, 1.0);
  }

  GoalSnapshot copyWith({
    GoalStatus? status,
    String? objective,
    int? tokenBudget,
    int? tokensUsed,
    int? timeBudgetSeconds,
    int? timeUsedSeconds,
    String? reason,
    String? phase,
    bool clearPhase = false,
    String? activeSubagent,
    bool clearActiveSubagent = false,
    int? workerRounds,
    int? verifyRounds,
    String? lastEvent,
  }) => GoalSnapshot(
    status: status ?? this.status,
    objective: objective ?? this.objective,
    tokenBudget: tokenBudget ?? this.tokenBudget,
    tokensUsed: tokensUsed ?? this.tokensUsed,
    timeBudgetSeconds: timeBudgetSeconds ?? this.timeBudgetSeconds,
    timeUsedSeconds: timeUsedSeconds ?? this.timeUsedSeconds,
    reason: reason ?? this.reason,
    phase: clearPhase ? null : (phase ?? this.phase),
    activeSubagent: clearActiveSubagent
        ? null
        : (activeSubagent ?? this.activeSubagent),
    workerRounds: workerRounds ?? this.workerRounds,
    verifyRounds: verifyRounds ?? this.verifyRounds,
    lastEvent: lastEvent ?? this.lastEvent,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'status': status.wireValue,
    if (objective != null) 'objective': objective,
    if (tokenBudget != null) 'tokenBudget': tokenBudget,
    if (tokensUsed != null) 'tokensUsed': tokensUsed,
    if (timeBudgetSeconds != null) 'timeBudgetSeconds': timeBudgetSeconds,
    if (timeUsedSeconds != null) 'timeUsedSeconds': timeUsedSeconds,
    if (reason != null) 'reason': reason,
    if (phase != null) 'phase': phase,
    if (activeSubagent != null) 'activeSubagent': activeSubagent,
    if (workerRounds != null) 'workerRounds': workerRounds,
    if (verifyRounds != null) 'verifyRounds': verifyRounds,
    if (lastEvent != null) 'lastEvent': lastEvent,
  };
}

/// Autonomous goal status / budget update (`goal_update` / `goal_updated`).
final class GoalUpdate extends SessionUpdate {
  const GoalUpdate({required this.goal});
  final GoalSnapshot goal;
}

/// Provider turn-completion telemetry (`_x.ai/session/update` `turn_completed`)
/// carrying per-turn token usage and elapsed duration.
final class TurnCompletedUpdate extends SessionUpdate {
  const TurnCompletedUpdate({
    required this.stopReason,
    this.usage,
    this.elapsedMs,
    this.promptId,
  });

  final StopReason stopReason;
  final TokenUsage? usage;
  final int? elapsedMs;
  final String? promptId;
}

/// Subagent lifecycle notification (`subagent_spawned` / `subagent_finished`),
/// used by Grok Build during autonomous `/goal` planning and verification.
final class SubagentActivityUpdate extends SessionUpdate {
  const SubagentActivityUpdate({
    this.subagentId,
    this.description,
    required this.isActive,
    this.status,
    this.tokensUsed,
  });

  final String? subagentId;
  final String? description;
  final bool isActive;
  final String? status;
  final int? tokensUsed;
}

/// Forward-compatible fallback for unrecognized `sessionUpdate` kinds.
final class UnknownSessionUpdate extends SessionUpdate {
  const UnknownSessionUpdate({required this.kind, required this.raw});

  final String kind;
  final Map<String, Object?> raw;
}

/// Typed inspection helpers for the nested `toolCall` payload of a
/// [PermissionRequest].
extension PermissionRequestToolCallDetails on PermissionRequest {
  /// Typed `locations` attached to this permission request's tool call.
  List<ToolCallLocation> get locations {
    final rawList = toolCall['locations'];
    if (rawList is! List<Object?>) return const [];
    final parsed = <ToolCallLocation>[];
    for (final raw in rawList) {
      if (raw is Map<Object?, Object?>) {
        try {
          parsed.add(
            ToolCallLocation.fromJson(raw.cast<String, Object?>()),
          );
        } on FormatException {
          // Ignore malformed optional location items.
        }
      }
    }
    return List<ToolCallLocation>.unmodifiable(parsed);
  }

  /// Typed `content` items (diffs, blocks, terminals) attached to the tool call.
  List<ToolCallContent> get content {
    final rawList = toolCall['content'];
    if (rawList is! List<Object?>) return const [];
    final parsed = <ToolCallContent>[];
    for (final raw in rawList) {
      if (raw is Map<Object?, Object?>) {
        try {
          parsed.add(
            ToolCallContent.fromJson(raw.cast<String, Object?>()),
          );
        } on FormatException {
          // Ignore malformed optional content items.
        }
      }
    }
    return List<ToolCallContent>.unmodifiable(parsed);
  }

  /// All typed [ToolCallDiffContent] blocks present on the permission request.
  List<ToolCallDiffContent> get diffs =>
      content.whereType<ToolCallDiffContent>().toList(growable: false);

  /// First diff block if this permission request proposes a file edit.
  ToolCallDiffContent? get primaryDiff {
    for (final item in content) {
      if (item is ToolCallDiffContent) return item;
    }
    return null;
  }
}
