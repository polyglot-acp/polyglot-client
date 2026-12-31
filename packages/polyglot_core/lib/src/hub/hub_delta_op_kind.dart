/// Canonical `session.delta` operation kinds aligned with
/// `polyglot-acpd/spec/hub-protocol-v1.schema.json` and `acpd-core`'s
/// `TranscriptDeltaOp`.
///
/// Carries wire classification metadata so Desktop and Mobile clients share one
/// source of truth for frame coalescing ([isStreamingOnly]), live inventory
/// invalidation ([affectsInventory]), and durable snapshot persistence
/// ([persisted]).
enum HubDeltaOpKind {
  entryAppend(
    'entry_append',
    isStreamingOnly: false,
    affectsInventory: false,
    persisted: true,
  ),
  textAppend(
    'text_append',
    isStreamingOnly: true,
    affectsInventory: false,
    persisted: true,
  ),
  entryFinalize(
    'entry_finalize',
    isStreamingOnly: false,
    affectsInventory: true,
    persisted: true,
  ),
  toolCallPatch(
    'tool_call_patch',
    isStreamingOnly: false,
    affectsInventory: false,
    persisted: true,
  ),
  thoughtPatch(
    'thought_patch',
    isStreamingOnly: false,
    affectsInventory: false,
    persisted: true,
  ),
  localShellPatch(
    'local_shell_patch',
    isStreamingOnly: false,
    affectsInventory: false,
    persisted: true,
  ),
  planReplace(
    'plan_replace',
    isStreamingOnly: false,
    affectsInventory: false,
    persisted: true,
  ),
  goalUpdate(
    'goal_update',
    isStreamingOnly: false,
    affectsInventory: false,
    persisted: true,
  ),
  usageUpdate(
    'usage_update',
    isStreamingOnly: true,
    affectsInventory: false,
    persisted: true,
  ),
  configOptionsReplace(
    'config_options_replace',
    isStreamingOnly: false,
    affectsInventory: true,
    persisted: true,
  ),
  commandsReplace(
    'commands_replace',
    isStreamingOnly: false,
    affectsInventory: false,
    persisted: true,
  ),
  statusUpdate(
    'status_update',
    isStreamingOnly: false,
    affectsInventory: true,
    persisted: true,
  ),
  titleUpdate(
    'title_update',
    isStreamingOnly: false,
    affectsInventory: true,
    persisted: true,
  ),
  sessionMetaUpdate(
    'session_meta_update',
    isStreamingOnly: false,
    affectsInventory: true,
    persisted: true,
  ),
  entryUpdate(
    'entry_update',
    isStreamingOnly: false,
    affectsInventory: false,
    persisted: true,
  ),
  queueReplace(
    'queue_replace',
    isStreamingOnly: false,
    affectsInventory: true,
    persisted: true,
  ),
  affinitiesReplace(
    'affinities_replace',
    isStreamingOnly: false,
    affectsInventory: true,
    persisted: true,
  ),
  steerStateUpdate(
    'steer_state_update',
    isStreamingOnly: false,
    affectsInventory: false,
    persisted: false,
  ),
  backgroundTasksReplace(
    'background_tasks_replace',
    isStreamingOnly: false,
    affectsInventory: false,
    persisted: false,
  ),
  mainlineReset(
    'mainline_reset',
    isStreamingOnly: false,
    affectsInventory: true,
    persisted: true,
  ),
  mainlineUndoReset(
    'mainline_undo_reset',
    isStreamingOnly: false,
    affectsInventory: true,
    persisted: true,
  ),
  sideBranchesReplace(
    'side_branches_replace',
    isStreamingOnly: false,
    affectsInventory: true,
    persisted: true,
  ),
  branchHandlesReplace(
    'branch_handles_replace',
    isStreamingOnly: false,
    affectsInventory: false,
    persisted: true,
  ),
  subagentsReplace(
    'subagents_replace',
    isStreamingOnly: false,
    affectsInventory: false,
    persisted: true,
  );

  const HubDeltaOpKind(
    this.wireName, {
    required this.isStreamingOnly,
    required this.affectsInventory,
    required this.persisted,
  });

  /// Canonical snake_case `op` discriminator on the Hub Protocol v1 wire.
  final String wireName;

  /// Whether this op is unconditionally a high-frequency streaming/telemetry
  /// chunk safe to frame-coalesce.
  ///
  /// Note that [toolCallPatch] is conditionally streaming-only when it carries
  /// `terminalOutputDelta` with zero structural fields (including
  /// `terminalExitCode`); see [isStreamingOnlyOp].
  final bool isStreamingOnly;

  /// Whether this op unconditionally mutates session header/inventory metadata
  /// advertised in `node.inventory`.
  ///
  /// Note that [entryAppend] also affects inventory when `entry.type` is
  /// `user_prompt`, `provider_handoff`, or `local_shell`; see
  /// [payloadAffectsInventory].
  final bool affectsInventory;

  /// Whether this op mutates durable session state persisted across cold
  /// restarts (as opposed to ephemeral live runtime indicators such as
  /// [steerStateUpdate] and [backgroundTasksReplace]).
  final bool persisted;

  static final Map<String, HubDeltaOpKind> _byWireName =
      <String, HubDeltaOpKind>{for (final v in values) v.wireName: v};

  /// Parses a wire `op` string into its canonical [HubDeltaOpKind], or returns
  /// `null` for unknown/empty values.
  static HubDeltaOpKind? tryParse(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return _byWireName[trimmed];
  }

  /// Returns `true` when [rawOp] represents a high-frequency streaming append
  /// or telemetry op with zero structural mutations.
  static bool isStreamingOnlyOp(Map<Object?, Object?> rawOp) {
    final rawOpName = rawOp['op'];
    if (rawOpName is! String) return false;
    final kind = tryParse(rawOpName);
    if (kind == null) return false;
    if (kind.isStreamingOnly) return true;
    if (kind == HubDeltaOpKind.toolCallPatch) {
      final hasTerminalDelta = rawOp['terminalOutputDelta'] is String;
      final hasStructuralField =
          rawOp['status'] != null ||
          rawOp['title'] != null ||
          rawOp['kind'] != null ||
          rawOp['rawOutput'] != null ||
          rawOp['rawInput'] != null ||
          rawOp['locations'] != null ||
          rawOp['content'] != null ||
          rawOp['terminalExitCode'] != null;
      return hasTerminalDelta && !hasStructuralField;
    }
    return false;
  }

  /// Returns `true` when a `session.delta` [payload] contains at least one op
  /// that affects session-level metadata published in `node.inventory`.
  static bool payloadAffectsInventory(Map<String, Object?> payload) {
    final ops = payload['ops'];
    if (ops is! List) return false;
    for (final raw in ops) {
      if (raw is! Map) continue;
      final rawOpName = raw['op'];
      if (rawOpName is! String) continue;
      final kind = tryParse(rawOpName);
      if (kind == null) continue;
      if (kind.affectsInventory) return true;
      if (kind == HubDeltaOpKind.entryAppend) {
        final entry = raw['entry'];
        if (entry is Map) {
          final rawEntryType = entry['type'];
          final entryType = rawEntryType is String ? rawEntryType : null;
          if (entryType == 'user_prompt' ||
              entryType == 'provider_handoff' ||
              entryType == 'local_shell') {
            return true;
          }
        }
      }
    }
    return false;
  }
}
