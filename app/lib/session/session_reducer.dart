import 'dart:collection';
import 'dart:convert';

import 'package:acp/acp.dart';

import '../agents/agent_connection.dart';
import '../agents/composer_attachment.dart';
import 'agent_state_event.dart';
import 'goal_format.dart';
import 'transcript_models.dart';
import 'user_question.dart';

/// Output of a pure session state transition.
final class SessionReduceResult {
  const SessionReduceResult(this.state, {this.activityTransition});

  final SessionSnapshot state;
  final AgentActivityState? activityTransition;
}

/// Pure, deterministic reducer mapping ACP updates and lifecycle events onto
/// immutable [SessionSnapshot] state.
abstract final class SessionReducer {
  /// Marks a session as created/resumed after `session/new`, `session/resume`,
  /// or `session/load` succeeds.
  static SessionReduceResult applySessionCreated(
    SessionSnapshot state,
    SessionNewResult result, {
    DateTime? now,
    String? tierLabel,
    bool usedNativeResume = false,
  }) {
    final nextProviderSessions = Map<String, ProviderSessionAffinity>.of(
      state.providerSessions,
    );
    final existing = nextProviderSessions[state.agentProfileId];
    final syncedCount =
        usedNativeResume &&
            existing != null &&
            existing.acpSessionId == result.sessionId
        ? existing.syncedEntryCount
        : 0;
    nextProviderSessions[state.agentProfileId] = ProviderSessionAffinity(
      acpSessionId: result.sessionId,
      syncedEntryCount: syncedCount,
    );

    return SessionReduceResult(
      state.copyWith(
        acpSessionId: result.sessionId,
        providerSessions: Map<String, ProviderSessionAffinity>.unmodifiable(
          nextProviderSessions,
        ),
        status: SessionStatus.idle,
        activityState: AgentActivityState.idle,
        models: result.models ?? state.models,
        modes: result.modes ?? state.modes,
        configOptions: result.configOptions.isNotEmpty
            ? result.configOptions
            : state.configOptions,
        isColdRestored: false,
        activeTierLabel: tierLabel ?? result.tierName ?? state.activeTierLabel,
        updatedAt: now ?? state.updatedAt,
        clearError: true,
        clearRecoveryNotice: true,
      ),
      activityTransition: AgentActivityState.idle,
    );
  }

  /// Records a new user prompt and transitions the session into an active turn.
  static SessionReduceResult startPrompt(
    SessionSnapshot state, {
    required String text,
    required String entryId,
    required DateTime now,
    List<PromptAttachmentSummary> attachments = const [],
    String? invokedSkillLabel,
    String? compatNotice,
    GoalSnapshot? activeGoal,
    bool isSteered = false,
    String? sourceSessionId,
    String? sourceSessionTitle,
    int? delegationDepth,
    String? senderDeviceName,
  }) {
    final finalized = _finalizeStreamingTail(state.entries, now);
    final updated = List<TranscriptEntry>.unmodifiable([
      ...finalized,
      UserPromptEntry(
        id: entryId,
        timestamp: now,
        text: text,
        attachments: List<PromptAttachmentSummary>.unmodifiable(attachments),
        invokedSkillLabel: invokedSkillLabel,
        compatNotice: compatNotice,
        isSteered: isSteered,
        sourceSessionId: sourceSessionId,
        sourceSessionTitle: sourceSessionTitle,
        delegationDepth: delegationDepth,
        senderDeviceName: senderDeviceName,
      ),
    ]);
    return SessionReduceResult(
      state.copyWith(
        status: SessionStatus.running,
        activityState: AgentActivityState.thinking,
        entries: updated,
        activeGoal: activeGoal,
        participatingAgentIds: state.effectiveParticipatingAgentIds,
        updatedAt: now,
        clearPendingQuestion: true,
        clearError: true,
      ),
      activityTransition: AgentActivityState.thinking,
    );
  }

  /// Appends a mid-turn steered user prompt while keeping the active turn
  /// running without resetting the in-flight RPC lifecycle.
  static SessionReduceResult appendSteeredPrompt(
    SessionSnapshot state, {
    required String text,
    required String entryId,
    required DateTime now,
    List<PromptAttachmentSummary> attachments = const [],
    String? senderDeviceName,
  }) {
    final finalized = _finalizeStreamingTail(state.entries, now);
    final updated = List<TranscriptEntry>.unmodifiable([
      ...finalized,
      UserPromptEntry(
        id: entryId,
        timestamp: now,
        text: text,
        attachments: List<PromptAttachmentSummary>.unmodifiable(attachments),
        isSteered: true,
        senderDeviceName: senderDeviceName,
      ),
    ]);
    return SessionReduceResult(
      state.copyWith(
        status: SessionStatus.running,
        activityState: AgentActivityState.thinking,
        entries: updated,
        updatedAt: now,
        clearError: true,
      ),
      activityTransition: AgentActivityState.thinking,
    );
  }

  /// Appends [item] to the session's FIFO prompt queue.
  static SessionSnapshot enqueuePrompt(
    SessionSnapshot state,
    QueuedPromptItem item,
  ) => state.copyWith(
    queuedPrompts: List<QueuedPromptItem>.unmodifiable([
      ...state.queuedPrompts,
      item,
    ]),
  );

  /// Updates an existing queued prompt in place by [id].
  static SessionSnapshot updateQueuedPrompt(
    SessionSnapshot state, {
    required String id,
    required String text,
    List<ComposerAttachment>? attachments,
    String? workflowModeName,
    bool clearWorkflowMode = false,
  }) {
    final idx = state.queuedPrompts.indexWhere((q) => q.id == id);
    if (idx < 0) return state;
    final copy = List<QueuedPromptItem>.of(state.queuedPrompts);
    copy[idx] = copy[idx].copyWith(
      text: text,
      attachments: attachments,
      workflowModeName: workflowModeName,
      clearWorkflowMode: clearWorkflowMode,
    );
    return state.copyWith(
      queuedPrompts: List<QueuedPromptItem>.unmodifiable(copy),
    );
  }

  /// Removes the queued prompt with [id]; resets queue pause state when empty.
  static SessionSnapshot removeQueuedPrompt(
    SessionSnapshot state,
    String id,
  ) {
    final next = state.queuedPrompts
        .where((q) => q.id != id)
        .toList(growable: false);
    if (next.length == state.queuedPrompts.length) return state;
    return state.copyWith(
      queuedPrompts: List<QueuedPromptItem>.unmodifiable(next),
      isQueuePaused: next.isEmpty ? false : state.isQueuePaused,
      queuePauseReason: next.isEmpty
          ? PromptQueuePauseReason.none
          : state.queuePauseReason,
    );
  }

  /// Reorders a queued prompt from [oldIndex] to [newIndex].
  static SessionSnapshot reorderQueuedPrompt(
    SessionSnapshot state, {
    required int oldIndex,
    required int newIndex,
  }) {
    final len = state.queuedPrompts.length;
    if (oldIndex < 0 || oldIndex >= len || newIndex < 0 || newIndex >= len) {
      return state;
    }
    if (oldIndex == newIndex) return state;
    final copy = List<QueuedPromptItem>.of(state.queuedPrompts);
    final moved = copy.removeAt(oldIndex);
    copy.insert(newIndex, moved);
    return state.copyWith(
      queuedPrompts: List<QueuedPromptItem>.unmodifiable(copy),
    );
  }

  /// Pops the head of the FIFO queue, returning the updated snapshot + item.
  static ({SessionSnapshot state, QueuedPromptItem? next}) popNextQueuedPrompt(
    SessionSnapshot state,
  ) {
    if (state.queuedPrompts.isEmpty) {
      return (state: state, next: null);
    }
    final head = state.queuedPrompts.first;
    final rest = state.queuedPrompts.sublist(1);
    return (
      state: state.copyWith(
        queuedPrompts: List<QueuedPromptItem>.unmodifiable(rest),
        isQueuePaused: rest.isEmpty ? false : state.isQueuePaused,
        queuePauseReason: rest.isEmpty
            ? PromptQueuePauseReason.none
            : state.queuePauseReason,
      ),
      next: head,
    );
  }

  /// Clears all queued prompts and resets pause state.
  static SessionSnapshot clearQueuedPrompts(SessionSnapshot state) {
    if (state.queuedPrompts.isEmpty && !state.isQueuePaused) return state;
    return state.copyWith(
      queuedPrompts: const <QueuedPromptItem>[],
      isQueuePaused: false,
      queuePauseReason: PromptQueuePauseReason.none,
    );
  }

  /// Pauses automatic queue draining with [reason].
  static SessionSnapshot pauseQueue(
    SessionSnapshot state,
    PromptQueuePauseReason reason,
  ) {
    if (state.queuedPrompts.isEmpty) return state;
    return state.copyWith(
      isQueuePaused: true,
      queuePauseReason: reason == PromptQueuePauseReason.none
          ? PromptQueuePauseReason.manual
          : reason,
    );
  }

  /// Clears queue pause state so queued prompts can auto-drain cleanly.
  static SessionSnapshot resumeQueue(SessionSnapshot state) => state.copyWith(
    isQueuePaused: false,
    queuePauseReason: PromptQueuePauseReason.none,
  );

  /// Updates or clears the active autonomous `/goal` status snapshot.
  static SessionReduceResult setActiveGoal(
    SessionSnapshot state,
    GoalSnapshot? goal,
  ) {
    if (goal == null || goal.status == GoalStatus.idle) {
      return SessionReduceResult(state.copyWith(clearActiveGoal: true));
    }
    final prev = state.activeGoal;
    final keepSubagent = goal.status == GoalStatus.active;
    final merged = prev == null
        ? goal
        : GoalSnapshot(
            status: goal.status,
            objective: goal.objective ?? prev.objective,
            tokenBudget: goal.tokenBudget ?? prev.tokenBudget,
            tokensUsed: goal.tokensUsed ?? prev.tokensUsed,
            timeBudgetSeconds: goal.timeBudgetSeconds ?? prev.timeBudgetSeconds,
            timeUsedSeconds: goal.timeUsedSeconds ?? prev.timeUsedSeconds,
            reason: goal.reason,
            phase:
                goal.phase ??
                (goal.status == GoalStatus.active ? prev.phase : null),
            activeSubagent: keepSubagent
                ? (goal.activeSubagent ?? prev.activeSubagent)
                : null,
            workerRounds: goal.workerRounds ?? prev.workerRounds,
            verifyRounds: goal.verifyRounds ?? prev.verifyRounds,
            lastEvent: goal.lastEvent ?? prev.lastEvent,
          );
    return SessionReduceResult(state.copyWith(activeGoal: merged));
  }

  /// Switches the active provider mid-thread (in-thread cross-provider relay)
  /// and manages the pending trailing [ProviderHandoffEntry] divider:
  /// - Switching from A → B appends a pending handoff banner (`from: A, to: B`).
  /// - Switching again before sending a turn (B → C) coalesces/replaces it (`from: A, to: C`).
  /// - Switching back to A before sending a turn cancels and removes the banner.
  static SessionReduceResult applyProviderSwitch(
    SessionSnapshot state, {
    required String toAgentId,
    required String toAgentName,
    String? toModelLabel,
    required String entryId,
    required DateTime now,
    List<ConfigOption> cachedConfigOptions = const [],
    List<AvailableCommand> cachedCommands = const [],
    String? tierLabel,
    String? restoredAcpSessionId,
  }) {
    final finalized = _finalizeStreamingTail(state.entries, now);
    final hasPendingTail =
        finalized.isNotEmpty && finalized.last is ProviderHandoffEntry;
    final pendingTail = hasPendingTail
        ? finalized.last as ProviderHandoffEntry
        : null;
    final originAgentId = pendingTail?.fromAgentId ?? state.agentProfileId;
    final baseEntries = hasPendingTail
        ? List<TranscriptEntry>.unmodifiable(
            finalized.sublist(0, finalized.length - 1),
          )
        : finalized;

    final revertedToOrigin = toAgentId == originAgentId;

    // Persist outgoing provider's session affinity before switching away.
    final nextProviderSessions = Map<String, ProviderSessionAffinity>.of(
      state.providerSessions,
    );
    final prevAcpId = state.acpSessionId;
    if (prevAcpId != null && prevAcpId.isNotEmpty) {
      final existing = nextProviderSessions[state.agentProfileId];
      nextProviderSessions[state.agentProfileId] = ProviderSessionAffinity(
        acpSessionId: prevAcpId,
        syncedEntryCount:
            existing != null && existing.acpSessionId == prevAcpId
            ? existing.syncedEntryCount
            : baseEntries.length,
      );
    }

    final targetAffinity = nextProviderSessions[toAgentId];
    final targetAcpId = restoredAcpSessionId ?? targetAffinity?.acpSessionId;
    final canRestoreAcp = targetAcpId != null && targetAcpId.isNotEmpty;

    final deltaStart = targetAffinity?.syncedEntryCount ?? 0;
    final diffCount = canRestoreAcp
        ? state.diffsSince(deltaStart).length
        : state.allDiffs.length;
    final note = canRestoreAcp
        ? (diffCount > 0
              ? 'Resuming session + $diffCount new ${diffCount == 1 ? 'diff' : 'diffs'}'
              : (baseEntries.length > deltaStart
                    ? 'Resuming session + recent updates carried over'
                    : 'Resuming previous session'))
        : (diffCount > 0
              ? 'Summary + $diffCount ${diffCount == 1 ? 'diff' : 'diffs'} carried over'
              : (baseEntries.isNotEmpty
                    ? 'Conversation summary carried over'
                    : null));

    final nextEntries = (!revertedToOrigin && baseEntries.isNotEmpty)
        ? List<TranscriptEntry>.unmodifiable([
            ...baseEntries,
            ProviderHandoffEntry(
              id: pendingTail?.id ?? entryId,
              timestamp: now,
              fromAgentId: originAgentId,
              toAgentId: toAgentId,
              toAgentName: toAgentName,
              toModelLabel: toModelLabel,
              summaryNote: note,
            ),
          ])
        : baseEntries;

    // Derive participating agents cleanly from committed history + active target
    // so cancelling a pending switch never leaves an unused ghost provider icon.
    final nextParticipants = <String>[];
    void addParticipant(String? aid) {
      if (aid != null && aid.isNotEmpty && !nextParticipants.contains(aid)) {
        nextParticipants.add(aid);
      }
    }

    for (final entry in baseEntries) {
      switch (entry) {
        case AssistantMessageEntry(:final agentId):
          addParticipant(agentId);
        case ToolCallEntry(:final agentId):
          addParticipant(agentId);
        case ThoughtEntry(:final agentId):
          addParticipant(agentId);
        case ProviderHandoffEntry(:final fromAgentId, :final toAgentId):
          addParticipant(fromAgentId);
          addParticipant(toAgentId);
        case UserPromptEntry() || LocalShellEntry():
          break;
      }
    }
    if (nextParticipants.isEmpty) {
      addParticipant(originAgentId);
    }
    addParticipant(toAgentId);

    return SessionReduceResult(
      state.copyWith(
        agentProfileId: toAgentId,
        acpSessionId: canRestoreAcp ? targetAcpId : null,
        clearAcpSessionId: !canRestoreAcp,
        providerSessions: Map<String, ProviderSessionAffinity>.unmodifiable(
          nextProviderSessions,
        ),
        status: SessionStatus.idle,
        activityState: AgentActivityState.idle,
        entries: nextEntries,
        configOptions: cachedConfigOptions,
        availableCommands: cachedCommands,
        isColdRestored: canRestoreAcp,
        participatingAgentIds: List<String>.unmodifiable(nextParticipants),
        activeTierLabel: tierLabel,
        updatedAt: now,
        clearActiveGoal: true,
        clearPendingPermission: true,
        clearPendingQuestion: true,
        clearError: true,
      ),
      activityTransition: AgentActivityState.idle,
    );
  }

  /// Updates the displayed target model label on a pending trailing
  /// [ProviderHandoffEntry] when the user picks another model on the newly
  /// selected provider before sending the next prompt.
  static SessionSnapshot updatePendingHandoffModel(
    SessionSnapshot state, {
    required String? modelLabel,
  }) {
    if (state.entries.isEmpty || state.entries.last is! ProviderHandoffEntry) {
      return state;
    }
    final tail = state.entries.last as ProviderHandoffEntry;
    if (tail.toAgentId != state.agentProfileId ||
        tail.toModelLabel == modelLabel) {
      return state;
    }
    final updatedEntries = List<TranscriptEntry>.of(state.entries);
    updatedEntries[updatedEntries.length - 1] = ProviderHandoffEntry(
      id: tail.id,
      timestamp: tail.timestamp,
      fromAgentId: tail.fromAgentId,
      toAgentId: tail.toAgentId,
      toAgentName: tail.toAgentName,
      toModelLabel: modelLabel,
      summaryNote: tail.summaryNote,
    );
    return state.copyWith(
      entries: List<TranscriptEntry>.unmodifiable(updatedEntries),
    );
  }

  /// Reduces one incoming ACP [SessionUpdate] into the next [SessionSnapshot].
  static SessionReduceResult reduceUpdate(
    SessionSnapshot state,
    SessionUpdate update, {
    required DateTime now,
    required String Function() nextEntryId,
  }) => switch (update) {
    final AgentThoughtChunkUpdate chunk => _applyThoughtChunk(
      state,
      chunk,
      now: now,
      nextEntryId: nextEntryId,
    ),
    final AgentMessageChunkUpdate chunk => _applyMessageChunk(
      state,
      chunk,
      now: now,
      nextEntryId: nextEntryId,
    ),
    final UserMessageChunkUpdate chunk => _applyUserChunk(
      state,
      chunk,
      now: now,
      nextEntryId: nextEntryId,
    ),
    final ToolCallStartUpdate tool => _applyToolCallStart(
      state,
      tool,
      now: now,
      nextEntryId: nextEntryId,
    ),
    final ToolCallPatchUpdate patch => _applyToolCallPatch(
      state,
      patch,
      now: now,
      nextEntryId: nextEntryId,
    ),
    final PlanUpdate planUpdate => SessionReduceResult(
      state.copyWith(plan: List<PlanEntry>.unmodifiable(planUpdate.entries)),
    ),
    final AvailableCommandsUpdate cmds => SessionReduceResult(
      state.copyWith(
        availableCommands: List<AvailableCommand>.unmodifiable(cmds.commands),
      ),
    ),
    final CurrentModeUpdate modeUpdate => _applyModeUpdate(
      state,
      modeUpdate.currentModeId,
    ),
    final ConfigOptionUpdate cfgUpdate => SessionReduceResult(
      state.copyWith(
        configOptions: List<ConfigOption>.unmodifiable(cfgUpdate.configOptions),
      ),
    ),
    final SessionInfoUpdate info => _applySessionInfoUpdate(state, info),
    final UsageUpdate usageUpdate => SessionReduceResult(
      state.copyWith(
        usage: state.usage.copyWith(
          contextUsed: usageUpdate.used,
          contextSize: usageUpdate.size,
        ),
      ),
    ),
    final GoalUpdate goalUpdate => setActiveGoal(state, goalUpdate.goal),
    final TurnCompletedUpdate turnDone => _applyTurnCompletedUpdate(
      state,
      turnDone,
    ),
    final SubagentActivityUpdate subagent => _applySubagentActivityUpdate(
      state,
      subagent,
    ),
    UnknownSessionUpdate() => SessionReduceResult(state),
  };

  /// Finalizes an active turn once `session/prompt` resolves.
  static SessionReduceResult finishPrompt(
    SessionSnapshot state, {
    required SessionPromptResult result,
    required DateTime now,
    int? turnDurationMs,
    bool preserveQueueOnCancel = false,
  }) {
    var finalized = _finalizeStreamingTail(state.entries, now);
    var pendingQ = state.pendingQuestion;
    if (pendingQ != null &&
        pendingQ.mode == QuestionReplyMode.followUpPrompt &&
        finalized.isNotEmpty &&
        finalized.last is AssistantMessageEntry) {
      final tail = finalized.last as AssistantMessageEntry;
      final stripped = pendingQ.stripDuplicateFallbackText(tail.text);
      final mutable = List<TranscriptEntry>.of(finalized);
      if (stripped.trim().isEmpty) {
        mutable.removeLast();
      } else if (stripped != tail.text) {
        mutable[mutable.length - 1] = tail.copyWith(text: stripped);
      }
      finalized = List<TranscriptEntry>.unmodifiable(mutable);
    } else if (pendingQ == null &&
        result.stopReason != StopReason.cancelled &&
        finalized.isNotEmpty &&
        finalized.last is AssistantMessageEntry) {
      final tail = finalized.last as AssistantMessageEntry;
      final extracted = PendingQuestionPrompt.extractFromGenUiText(
        tail.text,
        id: 'genui-${tail.id}',
        now: now,
      );
      if (extracted != null) {
        pendingQ = extracted.prompt;
        final mutable = List<TranscriptEntry>.of(finalized);
        if (extracted.cleanedText.trim().isEmpty) {
          mutable.removeLast();
        } else {
          mutable[mutable.length - 1] = tail.copyWith(
            text: extracted.cleanedText,
          );
        }
        finalized = List<TranscriptEntry>.unmodifiable(mutable);
      }
    }

    final effectiveDurationMs =
        (turnDurationMs != null && turnDurationMs > 0) ? turnDurationMs : null;
    TokenUsage? resolvedTurnUsage = result.usage;
    {
      var lastUserIdx = -1;
      for (var i = finalized.length - 1; i >= 0; i--) {
        if (finalized[i] is UserPromptEntry) {
          lastUserIdx = i;
          break;
        }
      }
      for (var i = finalized.length - 1; i > lastUserIdx; i--) {
        final entry = finalized[i];
        if (entry is AssistantMessageEntry) {
          resolvedTurnUsage ??= entry.turnUsage;
          if (result.usage != null ||
              (effectiveDurationMs != null && entry.turnDurationMs == null)) {
            final mutable = List<TranscriptEntry>.of(finalized);
            mutable[i] = entry.copyWith(
              turnUsage: result.usage ?? entry.turnUsage,
              turnDurationMs: entry.turnDurationMs ?? effectiveDurationMs,
            );
            finalized = List<TranscriptEntry>.unmodifiable(mutable);
          }
          break;
        }
      }
    }

    final awaitingFollowUpQuestion =
        pendingQ != null && result.stopReason != StopReason.cancelled;
    final nextActivity = result.stopReason == StopReason.cancelled
        ? AgentActivityState.idle
        : (awaitingFollowUpQuestion
              ? AgentActivityState.needsPermission
              : AgentActivityState.done);

    // Advance the active provider's native session affinity watermark once the
    // turn completes so future round-trip switches replay only later delta turns.
    Map<String, ProviderSessionAffinity>? nextProviderSessions;
    final activeAcpId = state.acpSessionId;
    if (activeAcpId != null &&
        activeAcpId.isNotEmpty &&
        result.stopReason != StopReason.cancelled) {
      final updated = Map<String, ProviderSessionAffinity>.of(
        state.providerSessions,
      );
      updated[state.agentProfileId] = ProviderSessionAffinity(
        acpSessionId: activeAcpId,
        syncedEntryCount: finalized.length,
      );
      nextProviderSessions = Map<String, ProviderSessionAffinity>.unmodifiable(
        updated,
      );
    }

    // Detect Antigravity HTML goal outcome sentinels (`<!-- GOAL_COMPLETE -->`)
    // on the finalized assistant reply so the Goal Control Strip updates cleanly.
    GoalSnapshot? nextGoal = state.activeGoal;
    if (finalized.isNotEmpty && finalized.last is AssistantMessageEntry) {
      final outcome = GoalPromptFormat.detectOutcome(
        (finalized.last as AssistantMessageEntry).text,
      );
      if (outcome != null) {
        final nextStatus = outcome == GoalOutcome.completed
            ? GoalStatus.complete
            : GoalStatus.limited;
        nextGoal = (state.activeGoal ?? const GoalSnapshot(status: GoalStatus.active))
            .copyWith(status: nextStatus);
      }
    }

    var nextQueuePaused = state.isQueuePaused;
    var nextPauseReason = state.queuePauseReason;
    if (state.queuedPrompts.isNotEmpty) {
      if (result.stopReason == StopReason.cancelled && !preserveQueueOnCancel) {
        nextQueuePaused = true;
        nextPauseReason = PromptQueuePauseReason.cancelled;
      } else if (awaitingFollowUpQuestion) {
        nextQueuePaused = true;
        nextPauseReason = PromptQueuePauseReason.pendingQuestion;
      } else if (result.stopReason != StopReason.endTurn &&
          result.stopReason != StopReason.cancelled) {
        nextQueuePaused = true;
        nextPauseReason = PromptQueuePauseReason.error;
      }
    }

    return SessionReduceResult(
      state.copyWith(
        status: SessionStatus.idle,
        activityState: nextActivity,
        entries: finalized,
        activeGoal: nextGoal,
        providerSessions: nextProviderSessions,
        usage: resolvedTurnUsage != null
            ? state.usage.copyWith(lastTurnUsage: resolvedTurnUsage)
            : state.usage,
        lastStopReason: result.stopReason,
        updatedAt: now,
        pendingQuestion: result.stopReason == StopReason.cancelled
            ? null
            : pendingQ,
        clearPendingPermission: true,
        clearPendingQuestion: result.stopReason == StopReason.cancelled,
        isQueuePaused: nextQueuePaused,
        queuePauseReason: nextPauseReason,
      ),
      activityTransition: nextActivity,
    );
  }

  /// Finalizes an unsolicited autonomous goal turn (e.g. Codex Turn 2+ streamed
  /// after the initial `session/prompt` RPC already resolved).
  static SessionReduceResult finishAutonomousTurn(
    SessionSnapshot state, {
    required DateTime now,
    StopReason stopReason = StopReason.endTurn,
    TokenUsage? usage,
    int? turnDurationMs,
    bool preserveQueueOnCancel = false,
  }) {
    var finalized = _finalizeStreamingTail(state.entries, now);
    final effectiveDurationMs =
        (turnDurationMs != null && turnDurationMs > 0) ? turnDurationMs : null;
    TokenUsage? resolvedUsage = usage;

    var lastUserIdx = -1;
    for (var i = finalized.length - 1; i >= 0; i--) {
      if (finalized[i] is UserPromptEntry) {
        lastUserIdx = i;
        break;
      }
    }
    for (var i = finalized.length - 1; i > lastUserIdx; i--) {
      final entry = finalized[i];
      if (entry is AssistantMessageEntry) {
        resolvedUsage ??= entry.turnUsage;
        if ((usage != null && entry.turnUsage == null) ||
            (effectiveDurationMs != null && entry.turnDurationMs == null)) {
          final mutable = List<TranscriptEntry>.of(finalized);
          mutable[i] = entry.copyWith(
            turnUsage: entry.turnUsage ?? usage,
            turnDurationMs: entry.turnDurationMs ?? effectiveDurationMs,
          );
          finalized = List<TranscriptEntry>.unmodifiable(mutable);
        }
        break;
      }
    }

    Map<String, ProviderSessionAffinity>? nextProviderSessions;
    final activeAcpId = state.acpSessionId;
    if (activeAcpId != null &&
        activeAcpId.isNotEmpty &&
        stopReason != StopReason.cancelled) {
      final updated = Map<String, ProviderSessionAffinity>.of(
        state.providerSessions,
      );
      updated[state.agentProfileId] = ProviderSessionAffinity(
        acpSessionId: activeAcpId,
        syncedEntryCount: finalized.length,
      );
      nextProviderSessions = Map<String, ProviderSessionAffinity>.unmodifiable(
        updated,
      );
    }

    final nextActivity = stopReason == StopReason.cancelled
        ? AgentActivityState.idle
        : AgentActivityState.done;

    var nextQueuePaused = state.isQueuePaused;
    var nextPauseReason = state.queuePauseReason;
    if (state.queuedPrompts.isNotEmpty) {
      if (stopReason == StopReason.cancelled && !preserveQueueOnCancel) {
        nextQueuePaused = true;
        nextPauseReason = PromptQueuePauseReason.cancelled;
      } else if (stopReason != StopReason.endTurn &&
          stopReason != StopReason.cancelled) {
        nextQueuePaused = true;
        nextPauseReason = PromptQueuePauseReason.error;
      }
    }

    return SessionReduceResult(
      state.copyWith(
        status: SessionStatus.idle,
        activityState: nextActivity,
        entries: finalized,
        providerSessions: nextProviderSessions,
        usage: resolvedUsage != null
            ? state.usage.copyWith(lastTurnUsage: resolvedUsage)
            : state.usage,
        lastStopReason: stopReason,
        updatedAt: now,
        clearPendingPermission: true,
        isQueuePaused: nextQueuePaused,
        queuePauseReason: nextPauseReason,
      ),
      activityTransition: nextActivity,
    );
  }

  /// Updates the set of canonical file paths confirmed deleted on disk,
  /// returning [state] unchanged when the set contents have not changed.
  static SessionSnapshot setDeletedFilePaths(
    SessionSnapshot state,
    Set<String> deletedKeys,
  ) {
    final normalized = <String>{
      for (final raw in deletedKeys)
        if (raw.trim().isNotEmpty) canonicalFileKey(raw),
    };
    if (state.deletedFilePaths.length == normalized.length &&
        state.deletedFilePaths.containsAll(normalized)) {
      return state;
    }
    return state.copyWith(
      deletedFilePaths: Set<String>.unmodifiable(normalized),
    );
  }

  /// Marks the session as errored after a failed connect or prompt call.
  static SessionReduceResult fail(
    SessionSnapshot state, {
    required AgentError error,
    required DateTime now,
  }) {
    final finalized = _finalizeStreamingTail(state.entries, now);
    final shouldPauseQueue = state.queuedPrompts.isNotEmpty;
    return SessionReduceResult(
      state.copyWith(
        status: SessionStatus.error,
        activityState: AgentActivityState.error,
        entries: finalized,
        error: error,
        clearRecoveryNotice: true,
        clearPendingPermission: true,
        clearPendingQuestion: true,
        isQueuePaused: shouldPauseQueue ? true : state.isQueuePaused,
        queuePauseReason: shouldPauseQueue
            ? PromptQueuePauseReason.error
            : state.queuePauseReason,
      ),
      activityTransition: AgentActivityState.error,
    );
  }

  /// Records an active `session/request_permission` prompt awaiting user action.
  ///
  /// Also merges any diff/location content carried on [request] onto the
  /// matching [ToolCallEntry] so Review & Changes stay accurate even after a
  /// subsequent status-only `tool_call_update`.
  static SessionReduceResult setPendingPermission(
    SessionSnapshot state, {
    required PermissionRequest request,
    required DateTime now,
  }) {
    var nextEntries = state.entries;
    final tcId = request.toolCallId;
    final reqContent = request.content;
    final reqLocations = request.locations;
    if (tcId != null && (reqContent.isNotEmpty || reqLocations.isNotEmpty)) {
      final idx = state.entries.indexWhere(
        (entry) => entry is ToolCallEntry && entry.toolCallId == tcId,
      );
      if (idx >= 0) {
        final copy = List<TranscriptEntry>.of(state.entries);
        final existing = copy[idx] as ToolCallEntry;
        copy[idx] = existing.copyWith(
          locations: existing.locations.isEmpty && reqLocations.isNotEmpty
              ? reqLocations
              : existing.locations,
          content: _mergeToolContent(existing.content, reqContent),
        );
        nextEntries = List<TranscriptEntry>.unmodifiable(copy);
      }
    }

    var nextPlan = state.plan;
    // Strict fallback for Codex Plan mode (`kind: "switch_mode"`,
    // `rawInput.plan`): if the model hasn't already populated `state.plan` via
    // `polyglot_plan:update_plan`, extract steps strictly from its explicit
    // `## Steps` or fenced ```polyglot-steps block (never guessing free prose).
    if (nextPlan.isEmpty &&
        request.toolCall['kind'] == 'switch_mode' &&
        request.toolCall['rawInput'] is Map<Object?, Object?>) {
      final rawIn = request.toolCall['rawInput']! as Map<Object?, Object?>;
      final planText = rawIn['plan'];
      if (planText is String && planText.trim().isNotEmpty) {
        final parsed = extractStrictPlanStepsFromMarkdown(planText);
        if (parsed != null && parsed.isNotEmpty) {
          nextPlan = List<PlanEntry>.unmodifiable(parsed);
        }
      }
    }

    final shouldPauseQueue = state.queuedPrompts.isNotEmpty;
    return SessionReduceResult(
      state.copyWith(
        status: SessionStatus.needsPermission,
        activityState: AgentActivityState.needsPermission,
        entries: nextEntries,
        plan: nextPlan,
        pendingPermission: PendingPermission(request: request, receivedAt: now),
        isQueuePaused: shouldPauseQueue ? true : state.isQueuePaused,
        queuePauseReason: shouldPauseQueue
            ? PromptQueuePauseReason.pendingPermission
            : state.queuePauseReason,
      ),
      activityTransition: AgentActivityState.needsPermission,
    );
  }

  /// Clears a resolved permission prompt and returns to `working`.
  static SessionReduceResult clearPendingPermission(SessionSnapshot state) =>
      SessionReduceResult(
        state.copyWith(
          status: SessionStatus.running,
          activityState: AgentActivityState.working,
          clearPendingPermission: true,
        ),
        activityTransition: AgentActivityState.working,
      );

  /// Records a live incoming ACP `elicitation/create` user question/URL prompt.
  static SessionReduceResult setPendingQuestion(
    SessionSnapshot state, {
    required PendingQuestionPrompt prompt,
    required DateTime now,
  }) {
    final finalized = _finalizeStreamingTail(state.entries, now);
    final shouldPauseQueue = state.queuedPrompts.isNotEmpty;
    return SessionReduceResult(
      state.copyWith(
        entries: finalized,
        pendingQuestion: prompt,
        activityState: AgentActivityState.needsPermission,
        isQueuePaused: shouldPauseQueue ? true : state.isQueuePaused,
        queuePauseReason: shouldPauseQueue
            ? PromptQueuePauseReason.pendingQuestion
            : state.queuePauseReason,
      ),
      activityTransition: AgentActivityState.needsPermission,
    );
  }

  /// Clears a resolved or dismissed question prompt.
  static SessionReduceResult clearPendingQuestion(SessionSnapshot state) {
    final nextActivity = state.status == SessionStatus.running
        ? AgentActivityState.working
        : AgentActivityState.idle;
    return SessionReduceResult(
      state.copyWith(
        activityState: nextActivity,
        clearPendingQuestion: true,
      ),
      activityTransition: nextActivity,
    );
  }

  static SessionStatus _statusForIncomingContent(SessionSnapshot state) =>
      state.status == SessionStatus.idle &&
              state.activeGoal?.status == GoalStatus.active
          ? SessionStatus.running
          : state.status;

  static List<TranscriptEntry> _replaceLastEntry(
    List<TranscriptEntry> existing,
    TranscriptEntry replacement,
  ) {
    final copy = List<TranscriptEntry>.of(existing, growable: false);
    copy[copy.length - 1] = replacement;
    return UnmodifiableListView<TranscriptEntry>(copy);
  }

  static List<TranscriptEntry> _appendEntry(
    List<TranscriptEntry> existing,
    TranscriptEntry entry,
  ) {
    final len = existing.length;
    final copy = List<TranscriptEntry>.filled(len + 1, entry, growable: false);
    for (var i = 0; i < len; i++) {
      copy[i] = existing[i];
    }
    return UnmodifiableListView<TranscriptEntry>(copy);
  }

  static SessionReduceResult _applyThoughtChunk(
    SessionSnapshot state,
    AgentThoughtChunkUpdate chunk, {
    required DateTime now,
    required String Function() nextEntryId,
  }) {
    final text = _extractText(chunk.content);
    if (text.isEmpty) return SessionReduceResult(state);

    final nextStatus = _statusForIncomingContent(state);
    final existing = state.entries;
    if (existing.isNotEmpty) {
      final last = existing.last;
      if (last is ThoughtEntry && !last.isCompleted) {
        return SessionReduceResult(
          state.copyWith(
            status: nextStatus,
            activityState: AgentActivityState.thinking,
            entries: _replaceLastEntry(
              existing,
              last.copyWith(text: '${last.text}$text'),
            ),
            preserveDiffCaches: true,
          ),
          activityTransition: AgentActivityState.thinking,
        );
      }
      if (last is AssistantMessageEntry && last.isStreaming) {
        final len = existing.length;
        final nextEntry = ThoughtEntry(
          id: nextEntryId(),
          timestamp: now,
          text: text,
          startedAt: now,
          agentId: state.agentProfileId,
          modelId: state.currentModelId,
          modelLabel: state.currentModelLabel,
        );
        final copy = List<TranscriptEntry>.filled(
          len + 1,
          nextEntry,
          growable: false,
        );
        for (var i = 0; i < len - 1; i++) {
          copy[i] = existing[i];
        }
        copy[len - 1] = last.copyWith(isStreaming: false);
        return SessionReduceResult(
          state.copyWith(
            status: nextStatus,
            activityState: AgentActivityState.thinking,
            entries: UnmodifiableListView<TranscriptEntry>(copy),
            preserveDiffCaches: true,
          ),
          activityTransition: AgentActivityState.thinking,
        );
      }
    }

    return SessionReduceResult(
      state.copyWith(
        status: nextStatus,
        activityState: AgentActivityState.thinking,
        entries: _appendEntry(
          existing,
          ThoughtEntry(
            id: nextEntryId(),
            timestamp: now,
            text: text,
            startedAt: now,
            agentId: state.agentProfileId,
            modelId: state.currentModelId,
            modelLabel: state.currentModelLabel,
          ),
        ),
        preserveDiffCaches: true,
      ),
      activityTransition: AgentActivityState.thinking,
    );
  }

  static SessionReduceResult _applyMessageChunk(
    SessionSnapshot state,
    AgentMessageChunkUpdate chunk, {
    required DateTime now,
    required String Function() nextEntryId,
  }) {
    final text = _extractText(chunk.content);
    if (text.isEmpty) return SessionReduceResult(state);

    final nextStatus = _statusForIncomingContent(state);
    final existing = state.entries;
    if (existing.isNotEmpty) {
      final last = existing.last;
      if (last is AssistantMessageEntry &&
          last.isStreaming &&
          (chunk.messageId == null || last.messageId == chunk.messageId)) {
        return SessionReduceResult(
          state.copyWith(
            status: nextStatus,
            activityState: AgentActivityState.talking,
            entries: _replaceLastEntry(
              existing,
              last.copyWith(text: '${last.text}$text'),
            ),
            preserveDiffCaches: true,
          ),
          activityTransition: AgentActivityState.talking,
        );
      }
      if ((last is ThoughtEntry && !last.isCompleted) ||
          (last is AssistantMessageEntry && last.isStreaming)) {
        final len = existing.length;
        final nextEntry = AssistantMessageEntry(
          id: nextEntryId(),
          timestamp: now,
          text: text,
          isStreaming: true,
          messageId: chunk.messageId,
          agentId: state.agentProfileId,
          modelId: state.currentModelId,
          modelLabel: state.currentModelLabel,
        );
        final copy = List<TranscriptEntry>.filled(
          len + 1,
          nextEntry,
          growable: false,
        );
        for (var i = 0; i < len - 1; i++) {
          copy[i] = existing[i];
        }
        copy[len - 1] = last is ThoughtEntry
            ? last.copyWith(completedAt: now)
            : (last as AssistantMessageEntry).copyWith(isStreaming: false);
        return SessionReduceResult(
          state.copyWith(
            status: nextStatus,
            activityState: AgentActivityState.talking,
            entries: UnmodifiableListView<TranscriptEntry>(copy),
            preserveDiffCaches: true,
          ),
          activityTransition: AgentActivityState.talking,
        );
      }
    }

    return SessionReduceResult(
      state.copyWith(
        status: nextStatus,
        activityState: AgentActivityState.talking,
        entries: _appendEntry(
          existing,
          AssistantMessageEntry(
            id: nextEntryId(),
            timestamp: now,
            text: text,
            isStreaming: true,
            messageId: chunk.messageId,
            agentId: state.agentProfileId,
            modelId: state.currentModelId,
            modelLabel: state.currentModelLabel,
          ),
        ),
        preserveDiffCaches: true,
      ),
      activityTransition: AgentActivityState.talking,
    );
  }

  static SessionReduceResult _applyUserChunk(
    SessionSnapshot state,
    UserMessageChunkUpdate chunk, {
    required DateTime now,
    required String Function() nextEntryId,
  }) {
    final text = _extractText(chunk.content);
    if (text.isEmpty) return SessionReduceResult(state);
    final entries = List<TranscriptEntry>.unmodifiable([
      ..._finalizeStreamingTail(state.entries, now),
      UserPromptEntry(id: nextEntryId(), timestamp: now, text: text),
    ]);
    return SessionReduceResult(state.copyWith(entries: entries));
  }

  static SessionReduceResult _applyToolCallStart(
    SessionSnapshot state,
    ToolCallStartUpdate tool, {
    required DateTime now,
    required String Function() nextEntryId,
  }) {
    // Some ACP agents (including live `agy acp` and Polyglot's built-in
    // `polyglot_plan:update_plan` MCP tool) publish live execution plans via
    // checklist tool calls instead of emitting `sessionUpdate: "plan"`. Map
    // them directly into `state.plan` and suppress internal Guardian Reviews
    // for `polyglot_plan` so the transcript stays calm and clutter-free.
    if (isInternalPlanToolCall(tool)) {
      final extracted = _extractPlanEntriesFromInput(tool.rawInput);
      final entries = List<TranscriptEntry>.of(state.entries)
        ..removeWhere(
          (entry) =>
              entry is ToolCallEntry && entry.toolCallId == tool.toolCallId,
        );
      return SessionReduceResult(
        state.copyWith(
          entries: List<TranscriptEntry>.unmodifiable(entries),
          plan: extracted != null
              ? List<PlanEntry>.unmodifiable(extracted)
              : state.plan,
        ),
      );
    }

    // Intercept interactive `ask_question` tool calls (e.g. Antigravity) into
    // a first-class structured Question Card instead of an opaque tool row.
    final askQuestion = PendingQuestionPrompt.tryFromAskQuestionTool(
      toolCallId: tool.toolCallId,
      name: tool.name,
      title: tool.title,
      rawInput: tool.rawInput,
      now: now,
    );
    if (askQuestion != null) {
      final entries = List<TranscriptEntry>.of(
        _finalizeStreamingTail(state.entries, now),
      )..removeWhere(
          (entry) =>
              entry is ToolCallEntry && entry.toolCallId == tool.toolCallId,
        );
      // Never downgrade a live mid-turn ACP `elicitation/create` prompt back
      // to a turn-based `followUpPrompt` if the `tool_call` notification
      // arrives after `elicitation/create` due to async stream scheduling.
      final hasLiveElicitation =
          state.pendingQuestion != null &&
          state.pendingQuestion!.mode != QuestionReplyMode.followUpPrompt;
      return SessionReduceResult(
        state.copyWith(
          entries: List<TranscriptEntry>.unmodifiable(entries),
          pendingQuestion: hasLiveElicitation
              ? state.pendingQuestion
              : askQuestion,
        ),
      );
    }

    final entries = List<TranscriptEntry>.of(
      _finalizeStreamingTail(state.entries, now),
    );
    final existingIdx = entries.indexWhere(
      (entry) => entry is ToolCallEntry && entry.toolCallId == tool.toolCallId,
    );
    final nextEntry = ToolCallEntry(
      id: existingIdx >= 0 ? entries[existingIdx].id : nextEntryId(),
      timestamp: existingIdx >= 0 ? entries[existingIdx].timestamp : now,
      toolCallId: tool.toolCallId,
      title: tool.title,
      kind: tool.kind,
      status: tool.status,
      locations: tool.locations,
      content: tool.content,
      rawInput: tool.rawInput,
      rawOutput: tool.rawOutput,
      agentId: state.agentProfileId,
    );
    if (existingIdx >= 0) {
      entries[existingIdx] = nextEntry;
    } else {
      entries.add(nextEntry);
    }

    final transition =
        tool.status == ToolCallStatus.pending ||
            tool.status == ToolCallStatus.inProgress
        ? AgentActivityState.working
        : null;
    return SessionReduceResult(
      state.copyWith(
        status: _statusForIncomingContent(state),
        activityState: transition ?? state.activityState,
        entries: List<TranscriptEntry>.unmodifiable(entries),
      ),
      activityTransition: transition,
    );
  }

  static SessionReduceResult _applyToolCallPatch(
    SessionSnapshot state,
    ToolCallPatchUpdate patch, {
    required DateTime now,
    required String Function() nextEntryId,
  }) {
    final entries = List<TranscriptEntry>.of(
      _finalizeStreamingTail(state.entries, now),
    );
    final existingIdx = entries.indexWhere(
      (entry) => entry is ToolCallEntry && entry.toolCallId == patch.toolCallId,
    );
    final existingTitle = existingIdx >= 0
        ? (entries[existingIdx] as ToolCallEntry).title
        : null;
    if (_isPlanChecklistTool(patch.name, patch.title ?? existingTitle)) {
      final candidateInput = patch.hasRawInput
          ? patch.rawInput
          : (existingIdx >= 0
                ? (entries[existingIdx] as ToolCallEntry).rawInput
                : null);
      final extracted = _extractPlanEntriesFromInput(candidateInput);
      if (extracted != null) {
        if (existingIdx >= 0) {
          entries.removeAt(existingIdx);
        }
        return SessionReduceResult(
          state.copyWith(
            entries: List<TranscriptEntry>.unmodifiable(entries),
            plan: List<PlanEntry>.unmodifiable(extracted),
          ),
        );
      }
    }

    if (PendingQuestionPrompt.isAskQuestionTool(
          patch.name,
          patch.title ?? existingTitle,
        ) ||
        state.pendingQuestion?.id == patch.toolCallId) {
      if (existingIdx >= 0) {
        entries.removeAt(existingIdx);
      }
      final isTerminal =
          patch.status == ToolCallStatus.completed ||
          patch.status == ToolCallStatus.failed;
      if (isTerminal) {
        return SessionReduceResult(
          state.copyWith(
            entries: List<TranscriptEntry>.unmodifiable(entries),
            clearPendingQuestion: state.pendingQuestion?.id == patch.toolCallId,
          ),
        );
      }
      // Never downgrade a live mid-turn ACP `elicitation/create` prompt back
      // to a turn-based `followUpPrompt` when a status patch arrives.
      final alreadyLiveForm =
          state.pendingQuestion != null &&
          state.pendingQuestion!.mode != QuestionReplyMode.followUpPrompt;
      if (alreadyLiveForm) {
        return SessionReduceResult(
          state.copyWith(
            entries: List<TranscriptEntry>.unmodifiable(entries),
          ),
        );
      }
      final candidateInput = patch.hasRawInput
          ? patch.rawInput
          : (existingIdx >= 0
                ? (entries[existingIdx] as ToolCallEntry).rawInput
                : null);
      final parsed = PendingQuestionPrompt.tryFromAskQuestionTool(
        toolCallId: patch.toolCallId,
        name: patch.name ?? 'ask_question',
        title: patch.title ?? existingTitle,
        rawInput: candidateInput,
        now: now,
      );
      return SessionReduceResult(
        state.copyWith(
          entries: List<TranscriptEntry>.unmodifiable(entries),
          pendingQuestion: parsed ?? state.pendingQuestion,
        ),
      );
    }

    if (existingIdx >= 0) {
      final existing = entries[existingIdx] as ToolCallEntry;
      final mergedContent = patch.content != null
          ? _mergeToolContent(existing.content, patch.content!)
          : existing.content;
      final finalContent = _applyTerminalMeta(mergedContent, patch);
      entries[existingIdx] = existing.copyWith(
        title: patch.title,
        kind: patch.kind,
        status: patch.status,
        locations: patch.locations,
        content: identical(finalContent, existing.content)
            ? null
            : finalContent,
        rawInput: patch.rawInput,
        updateRawInput: patch.hasRawInput,
        rawOutput: patch.rawOutput,
        updateRawOutput: patch.hasRawOutput,
      );
    } else {
      final initialContent = _applyTerminalMeta(
        patch.content ?? const [],
        patch,
      );
      entries.add(
        ToolCallEntry(
          id: nextEntryId(),
          timestamp: now,
          toolCallId: patch.toolCallId,
          title: patch.title ?? 'Tool call',
          kind: patch.kind,
          status: patch.status ?? ToolCallStatus.inProgress,
          locations: patch.locations ?? const [],
          content: initialContent,
          rawInput: patch.rawInput,
          rawOutput: patch.rawOutput,
          agentId: state.agentProfileId,
        ),
      );
    }

    final transition =
        patch.status == ToolCallStatus.pending ||
            patch.status == ToolCallStatus.inProgress
        ? AgentActivityState.working
        : null;
    return SessionReduceResult(
      state.copyWith(
        activityState: transition ?? state.activityState,
        entries: List<TranscriptEntry>.unmodifiable(entries),
      ),
      activityTransition: transition,
    );
  }

  static SessionReduceResult _applyModeUpdate(
    SessionSnapshot state,
    String modeId,
  ) {
    final updatedConfigs = state.configOptions
        .map(
          (opt) => (opt.category == 'mode' || opt.id == 'mode')
              ? ConfigOption(
                  id: opt.id,
                  name: opt.name,
                  type: opt.type,
                  currentValue: modeId,
                  category: opt.category,
                  description: opt.description,
                  options: opt.options,
                )
              : opt,
        )
        .toList(growable: false);
    return SessionReduceResult(
      state.copyWith(
        modes: state.modes?.copyWith(currentModeId: modeId),
        configOptions: List<ConfigOption>.unmodifiable(updatedConfigs),
      ),
    );
  }

  static SessionReduceResult _applyTurnCompletedUpdate(
    SessionSnapshot state,
    TurnCompletedUpdate turnDone,
  ) {
    var entries = state.entries;
    final hasUsage = turnDone.usage != null;
    final hasDuration = turnDone.elapsedMs != null && turnDone.elapsedMs! > 0;
    if (hasUsage || hasDuration) {
      var lastUserIdx = -1;
      for (var i = entries.length - 1; i >= 0; i--) {
        if (entries[i] is UserPromptEntry) {
          lastUserIdx = i;
          break;
        }
      }
      for (var i = entries.length - 1; i > lastUserIdx; i--) {
        final entry = entries[i];
        if (entry is AssistantMessageEntry) {
          final mutable = List<TranscriptEntry>.of(entries);
          mutable[i] = entry.copyWith(
            turnUsage: turnDone.usage ?? entry.turnUsage,
            turnDurationMs: hasDuration
                ? turnDone.elapsedMs
                : entry.turnDurationMs,
          );
          entries = List<TranscriptEntry>.unmodifiable(mutable);
          break;
        }
      }
    }
    return SessionReduceResult(
      state.copyWith(
        entries: entries,
        usage: turnDone.usage != null
            ? state.usage.copyWith(lastTurnUsage: turnDone.usage)
            : state.usage,
      ),
    );
  }

  static SessionReduceResult _applySubagentActivityUpdate(
    SessionSnapshot state,
    SubagentActivityUpdate subagent,
  ) {
    final activeGoal = state.activeGoal;
    if (activeGoal == null) {
      return SessionReduceResult(state);
    }
    if (subagent.isActive) {
      final desc = subagent.description?.trim();
      final nextGoal = activeGoal.copyWith(
        activeSubagent: (desc != null && desc.isNotEmpty) ? desc : 'subagent',
      );
      return SessionReduceResult(
        state.copyWith(
          activeGoal: nextGoal,
          activityState: AgentActivityState.thinking,
        ),
        activityTransition: AgentActivityState.thinking,
      );
    }
    final nextTokens =
        subagent.tokensUsed != null &&
            (activeGoal.tokensUsed == null ||
                subagent.tokensUsed! > activeGoal.tokensUsed!)
        ? subagent.tokensUsed
        : activeGoal.tokensUsed;
    return SessionReduceResult(
      state.copyWith(
        activeGoal: activeGoal.copyWith(
          clearActiveSubagent: true,
          tokensUsed: nextTokens,
        ),
      ),
    );
  }

  static SessionReduceResult _applySessionInfoUpdate(
    SessionSnapshot state,
    SessionInfoUpdate info,
  ) {
    var next = state;
    final cleanTitle = info.title?.trim();
    if (cleanTitle != null && cleanTitle.isNotEmpty) {
      next = next.copyWith(title: cleanTitle);
    }
    if (info.hasGoalMeta) {
      next = setActiveGoal(next, info.goal).state;
    }
    if (info.threadStatus == 'active' &&
        next.status == SessionStatus.idle &&
        next.activeGoal?.status == GoalStatus.active) {
      next = next.copyWith(
        status: SessionStatus.running,
        activityState: AgentActivityState.thinking,
      );
      return SessionReduceResult(
        next,
        activityTransition: AgentActivityState.thinking,
      );
    }
    return SessionReduceResult(next);
  }

  /// Preserves previously captured [ToolCallDiffContent] items and accumulated
  /// [ToolCallTerminalContent] output/exitCode when a later patch omits them.
  static List<ToolCallContent> _mergeToolContent(
    List<ToolCallContent> existing,
    List<ToolCallContent> incoming,
  ) {
    if (incoming.isEmpty) return existing;
    final existingTerminals = <String, ToolCallTerminalContent>{
      for (final t in existing.whereType<ToolCallTerminalContent>())
        t.terminalId: t,
    };
    final mergedIncoming = incoming
        .map((item) {
          if (item is ToolCallTerminalContent) {
            final prev = existingTerminals[item.terminalId];
            if (prev != null) {
              return ToolCallTerminalContent(
                terminalId: item.terminalId,
                command: item.command ?? prev.command,
                output: item.output ?? prev.output,
                exitCode: item.exitCode ?? prev.exitCode,
              );
            }
          }
          return item;
        })
        .toList(growable: false);

    final incomingHasDiff = mergedIncoming.any((c) => c is ToolCallDiffContent);
    if (incomingHasDiff) {
      return List<ToolCallContent>.unmodifiable(mergedIncoming);
    }
    final preservedDiffs = existing
        .whereType<ToolCallDiffContent>()
        .toList(growable: false);
    if (preservedDiffs.isEmpty) {
      return List<ToolCallContent>.unmodifiable(mergedIncoming);
    }
    return List<ToolCallContent>.unmodifiable([
      ...preservedDiffs,
      ...mergedIncoming,
    ]);
  }

  /// Applies Codex `_meta.terminal_output_delta` / `_meta.terminal_output` /
  /// `_meta.terminal_exit` patches onto the matching [ToolCallTerminalContent],
  /// creating one if the tool call has not yet attached a terminal block.
  static List<ToolCallContent> _applyTerminalMeta(
    List<ToolCallContent> content,
    ToolCallPatchUpdate patch,
  ) {
    final delta = patch.terminalOutputDelta;
    final exitCode = patch.terminalExitCode;
    if ((delta == null || delta.isEmpty) && exitCode == null) {
      return content;
    }
    final targetId = patch.terminalMetaId ?? patch.toolCallId;
    final next = List<ToolCallContent>.of(content);
    var matchIdx = next.indexWhere(
      (c) => c is ToolCallTerminalContent && c.terminalId == targetId,
    );
    if (matchIdx < 0 && patch.terminalMetaId == null) {
      matchIdx = next.indexWhere((c) => c is ToolCallTerminalContent);
    }
    if (matchIdx >= 0) {
      final prev = next[matchIdx] as ToolCallTerminalContent;
      final nextOutput = (delta != null && delta.isNotEmpty)
          ? '${prev.output ?? ''}$delta'
          : prev.output;
      next[matchIdx] = ToolCallTerminalContent(
        terminalId: prev.terminalId,
        command: prev.command,
        output: nextOutput,
        exitCode: exitCode ?? prev.exitCode,
      );
    } else {
      next.add(
        ToolCallTerminalContent(
          terminalId: targetId,
          output: (delta != null && delta.isNotEmpty) ? delta : null,
          exitCode: exitCode,
        ),
      );
    }
    return List<ToolCallContent>.unmodifiable(next);
  }

  static List<TranscriptEntry> _finalizeStreamingTail(
    List<TranscriptEntry> entries,
    DateTime now,
  ) {
    if (entries.isEmpty) return entries;
    final last = entries.last;
    if (last is ThoughtEntry && !last.isCompleted) {
      final copy = List<TranscriptEntry>.of(entries);
      copy[copy.length - 1] = last.copyWith(completedAt: now);
      return List<TranscriptEntry>.unmodifiable(copy);
    }
    if (last is AssistantMessageEntry && last.isStreaming) {
      final copy = List<TranscriptEntry>.of(entries);
      copy[copy.length - 1] = last.copyWith(isStreaming: false);
      return List<TranscriptEntry>.unmodifiable(copy);
    }
    return entries;
  }

  /// Returns `true` for internal plan checklist tool calls (`update_steps`,
  /// `polyglot_plan: update_plan`, `TodoWrite`) and internal Codex Guardian
  /// Reviews targeting `polyglot_plan` so they stay out of the transcript.
  static bool isInternalPlanToolCall(ToolCallStartUpdate tool) {
    if (_isPlanChecklistTool(tool.name, tool.title)) return true;
    final raw = tool.rawInput;
    if (raw is Map<Object?, Object?>) {
      if (raw['server'] == 'polyglot_plan') return true;
      final action = raw['action'];
      if (action is Map<Object?, Object?> &&
          action['server'] == 'polyglot_plan') {
        return true;
      }
    }
    return false;
  }

  /// Strictly extracts ordered [PlanEntry] items from a Plan-mode Markdown body
  /// ONLY when it contains either:
  /// 1. A fenced ` ```polyglot-steps ` JSON array (`[{"title": ..., "status": ...}]`), or
  /// 2. An explicit `## Steps` (or `### Steps`) heading containing numbered
  ///    (`1. ...`) or checklist (`- [ ] ...` / `- [x] ...`) items.
  ///
  /// Never guesses steps from arbitrary unstructured prose.
  static List<PlanEntry>? extractStrictPlanStepsFromMarkdown(String markdown) {
    // 1. Check for strict fenced ```polyglot-steps JSON block
    final fenced = RegExp(
      r'```polyglot-steps\s*\r?\n([\s\S]*?)```',
      caseSensitive: false,
    ).firstMatch(markdown);
    if (fenced != null) {
      final extracted = _extractPlanEntriesFromInput(fenced.group(1));
      if (extracted != null && extracted.isNotEmpty) return extracted;
    }

    // 2. Check for an explicit `## Steps` / `### Steps` section
    final lines = const LineSplitter().convert(markdown);
    final headingIdx = lines.indexWhere(
      (line) => RegExp(
        r'^\s*#{1,4}\s+steps\s*$',
        caseSensitive: false,
      ).hasMatch(line),
    );
    if (headingIdx < 0) return null;

    final numberedRe = RegExp(r'^\s*\d+[.)]\s+(.+)$');
    final checkboxRe = RegExp(r'^\s*[-*]\s+\[([ xX~-])\]\s+(.+)$');
    final headingRe = RegExp(r'^\s*#{1,6}\s+');

    final entries = <PlanEntry>[];
    for (var i = headingIdx + 1; i < lines.length; i++) {
      final line = lines[i];
      if (headingRe.hasMatch(line)) break;
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        if (entries.isNotEmpty) {
          // Allow blank lines between numbered items, stop only at non-list prose
          continue;
        }
        continue;
      }
      final cb = checkboxRe.firstMatch(line);
      if (cb != null) {
        final mark = cb.group(1)!.toLowerCase();
        final text = cb.group(2)!.trim();
        if (text.isNotEmpty) {
          final status = switch (mark) {
            'x' => 'completed',
            '~' => 'in_progress',
            '-' => 'skipped',
            _ => 'pending',
          };
          entries.add(PlanEntry(content: text, status: status));
        }
        continue;
      }
      final num = numberedRe.firstMatch(line);
      if (num != null) {
        final text = num.group(1)!.trim();
        if (text.isNotEmpty) {
          entries.add(PlanEntry(content: text, status: 'pending'));
        }
        continue;
      }
      // Non-list prose line ends the strict Steps section once items started
      if (entries.isNotEmpty) break;
    }
    return entries.isEmpty ? null : List<PlanEntry>.unmodifiable(entries);
  }

  static bool _isPlanChecklistTool(String? name, String? title) {
    const toolNames = <String>{
      'update_steps',
      'update_plan',
      'todowrite',
      'todo_write',
      'write_todos',
    };
    final normName = name?.toLowerCase().trim();
    if (normName != null &&
        (toolNames.contains(normName) ||
            normName.endsWith(':update_plan') ||
            normName.endsWith('.update_plan'))) {
      return true;
    }
    final normTitle = title?.toLowerCase().trim() ?? '';
    for (final candidate in toolNames) {
      if (normTitle == candidate ||
          normTitle == 'run $candidate' ||
          normTitle.endsWith(' $candidate') ||
          normTitle.endsWith(':$candidate') ||
          normTitle.endsWith(': $candidate')) {
        return true;
      }
    }
    return false;
  }

  static List<PlanEntry>? _extractPlanEntriesFromInput(Object? rawInput) {
    Object? root = rawInput;
    if (root is String && root.trim().isNotEmpty) {
      try {
        root = jsonDecode(root);
      } catch (_) {
        return null;
      }
    }

    // Unwrap MCP tool-call envelope `{server, tool, arguments: {steps: [...]}}`
    if (root is Map<Object?, Object?> &&
        root['arguments'] is Map<Object?, Object?>) {
      root = root['arguments'];
    }

    Object? rawItems;
    if (root is List<Object?>) {
      rawItems = root;
    } else if (root is Map<Object?, Object?>) {
      for (final key in const ['steps', 'plan', 'todos', 'entries']) {
        if (root.containsKey(key)) {
          rawItems = root[key];
          break;
        }
      }
    }
    if (rawItems is String && rawItems.trim().isNotEmpty) {
      try {
        rawItems = jsonDecode(rawItems);
      } catch (_) {
        return null;
      }
    }
    if (rawItems is! List<Object?> || rawItems.isEmpty) return null;

    final entries = <PlanEntry>[];
    for (final item in rawItems) {
      if (item is! Map<Object?, Object?>) continue;
      String? content;
      for (final key in const ['title', 'content', 'step', 'subject', 'text']) {
        final v = item[key];
        if (v is String && v.trim().isNotEmpty) {
          content = v.trim();
          break;
        }
      }
      if (content == null) continue;
      final rawStatus = (item['status'] is String
              ? (item['status']! as String)
              : 'pending')
          .toLowerCase()
          .trim();
      final status = switch (rawStatus) {
        'done' || 'completed' || 'complete' => 'completed',
        'in_progress' || 'inprogress' || 'running' || 'active' => 'in_progress',
        'skipped' || 'cancelled' || 'canceled' => 'skipped',
        'failed' || 'error' => 'failed',
        _ => 'pending',
      };
      final rawPriority = item['priority'];
      final priority = rawPriority is String && rawPriority.trim().isNotEmpty
          ? rawPriority.trim().toLowerCase()
          : null;
      entries.add(
        PlanEntry(content: content, status: status, priority: priority),
      );
    }
    return entries.isEmpty ? null : entries;
  }

  static String _extractText(ContentBlock block) => switch (block) {
    TextContent(:final text) => text,
    ResourceLinkContent(:final name, :final uri) => '[$name]($uri)',
    EmbeddedResourceContent(:final text?) => text,
    EmbeddedResourceContent(:final uri) => uri,
    ImageContent() => '',
    UnknownContent() => '',
  };
}
