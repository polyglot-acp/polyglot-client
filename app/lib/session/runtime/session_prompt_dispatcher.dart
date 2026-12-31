import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../../agents/agent_adapter.dart';
import '../../agents/agent_error.dart';
import '../../agents/agent_profile.dart';
import '../../agents/composer_attachment.dart';
import '../../infra/hub_protocol.dart';
import '../../infra/platform_browser.dart';
import '../hub_session_mapper.dart';
import '../skill_models.dart';
import '../slash_command_catalog.dart';
import '../transcript_models.dart';
import '../user_question.dart';
import 'remote_session_delegate.dart';
import 'session_runtime_host.dart';

/// Orchestrates turn execution, FIFO prompt queueing, Tier-1/Tier-2 mid-turn
/// steering, autonomous goal control, in-thread provider switching, unified
/// compaction, and permission/question responses.
///
/// Origin: ADR 0002 / ADR 0009 v2 / ADR 0010 (Phase 2b) — extracted from
/// `SessionController`.
final class SessionPromptDispatcher {
  SessionPromptDispatcher(this._host);

  /// Default wait window before escalating a cancelled turn to hard settle.
  static const Duration defaultCancelSettleTimeout = Duration(seconds: 4);

  final SessionRuntimeHost _host;

  Completer<void>? _activeTurnSettled;
  List<String> _activeDelegationChain = const <String>[];
  bool _promptRpcInFlight = false;
  Future<void> _enqueueChain = Future<void>.value();

  /// Serializes per-session `enqueuePrompt` dispatches so rapid consecutive
  /// calls wait for each prior `prompt.send` (`dispatchMode: 'enqueue'`) ack
  /// before dispatching the next, preventing client-side preparation or Rust
  /// `runtime.spawn` lock contention from reordering FIFO entries.
  void _serializeEnqueue(Future<void> Function() action) {
    _enqueueChain = _enqueueChain
        .then((_) => _host.isDisposed ? null : action())
        .catchError((Object error, StackTrace _) {
          debugPrint('Serialized enqueuePrompt failed: $error');
        });
  }

  /// Whether a normal prompt RPC turn is currently in flight.
  bool get isPromptRpcInFlight => _promptRpcInFlight;

  /// Active cross-session delegation chain for the currently executing turn.
  List<String> get activeDelegationChain => _activeDelegationChain;

  /// Future completing when the currently in-flight prompt turn settles.
  Future<void>? get activeTurnSettled => _activeTurnSettled?.future;

  /// Completes and clears any pending turn-settlement completer.
  void completeActiveTurnSettled() {
    final c = _activeTurnSettled;
    _activeTurnSettled = null;
    if (c != null && !c.isCompleted) {
      c.complete();
    }
  }

  /// Invoked by `SessionRustRuntimeBridge` when a `session.delta` transitions
  /// the turn status to `idle` or `error`.
  void onTurnSettledFromRust() {
    _promptRpcInFlight = false;
    _activeDelegationChain = const <String>[];
    completeActiveTurnSettled();
  }

  /// Splits attachments for a remote Hub prompt so cross-node session
  /// references get client-side `nodeId` rewriting while structured attachments
  /// (`quote`, `image`, `file`, `folder`) are forwarded once for host-side
  /// expansion without duplicating `<polyglot_quote>` blocks into `prompt`.
  ({String prompt, List<ComposerAttachment> attachments})
  _prepareRemotePromptPayload(
    String trimmed,
    List<ComposerAttachment> attachments,
    RemoteSessionDelegate remote,
  ) {
    if (attachments.isEmpty) {
      return (prompt: trimmed, attachments: const <ComposerAttachment>[]);
    }
    final sessionAtts = attachments
        .where((a) => a.kind == ComposerAttachmentKind.session)
        .toList(growable: false);
    final structuredAtts = attachments
        .where((a) => a.kind != ComposerAttachmentKind.session)
        .toList(growable: false);
    final wirePrompt = sessionAtts.isEmpty
        ? trimmed
        : AgentAdapter.formatRemoteContextAttachments(
            trimmed,
            sessionAtts,
            targetNodeId: remote.nodeId,
            localNodeId: remote.getLocalNodeId?.call(),
            localDeviceName: remote.getLocalDeviceName?.call(),
          );
    return (prompt: wirePrompt, attachments: structuredAtts);
  }

  /// Sends a user prompt (plus optional image/`@` file/folder attachments) via
  /// embedded Rust `AcpdEngine` (or [RemoteSessionDelegate] when mirrored).
  Future<void> sendPrompt(
    String text, {
    List<ComposerAttachment> attachments = const [],
    String? systemPrefix,
    SkillCatalogPort? skillsRegistry,
    bool isSteered = false,
    String? sourceNodeId,
    String? sourceSessionId,
    String? sourceSessionTitle,
    List<String> delegationChain = const [],
    bool? notifyParentOnComplete,
    String? dispatchId,
    String? senderDeviceName,
    HostTurnMeta? turnMeta,
  }) async {
    final effectiveSkills = skillsRegistry ?? _host.defaultSkillsRegistry;
    final trimmed = text.trim();
    if ((trimmed.isEmpty && attachments.isEmpty) || _host.isDisposed) return;

    // Route bare `/compact [instructions]` (case-insensitive, single- or multi-line)
    // through `session.compact` when idle across both local and remote sessions.
    // When busy, fall through to FIFO enqueueing with visible queue feedback.
    final compactMatch =
        (attachments.isEmpty && systemPrefix == null && sourceSessionId == null)
        ? RegExp(
            r'^/compact(?:\s+([\s\S]*))?$',
            caseSensitive: false,
          ).firstMatch(trimmed)
        : null;
    if (compactMatch != null &&
        !_host.state.isBusy &&
        !_host.state.usage.compactionInProgress) {
      final rawInstructions = compactMatch.group(1)?.trim() ?? '';
      await compactSession(
        instructions: rawInstructions.isEmpty ? null : rawInstructions,
      );
      return;
    }

    final remote = _host.remoteDelegate;
    if (remote != null) {
      final prepared = _prepareRemotePromptPayload(
        trimmed,
        attachments,
        remote,
      );
      if (prepared.prompt.trim().isEmpty && prepared.attachments.isEmpty) {
        return;
      }
      await remote.onSendPrompt(
        prepared.prompt,
        dispatchMode: compactMatch != null
            ? 'enqueue'
            : (isSteered ? 'steer' : 'normal'),
        attachments: prepared.attachments,
        turnMeta: turnMeta,
      );
      return;
    }

    _host.ensureEntriesLoaded();
    if (!_host.isRustEngineBacked) {
      _host.reportEngineUnavailable();
      return;
    }

    await _sendPromptViaRustEngine(
      trimmed,
      attachments: attachments,
      systemPrefix: systemPrefix,
      skillsRegistry: effectiveSkills,
      dispatchMode: compactMatch != null
          ? 'enqueue'
          : (isSteered ? 'steer' : 'normal'),
      sourceNodeId: sourceNodeId,
      sourceSessionId: sourceSessionId,
      sourceSessionTitle: sourceSessionTitle,
      delegationChain: delegationChain,
      notifyParentOnComplete: notifyParentOnComplete,
      dispatchId: dispatchId,
      senderDeviceName: senderDeviceName,
      turnMeta: turnMeta,
    );
  }

  Future<void> _sendPromptViaRustEngine(
    String trimmed, {
    List<ComposerAttachment> attachments = const [],
    String? systemPrefix,
    SkillCatalogPort? skillsRegistry,
    String dispatchMode = 'normal',
    String? workflowModeName,
    String? sourceNodeId,
    String? sourceSessionId,
    String? sourceSessionTitle,
    List<String> delegationChain = const [],
    bool? notifyParentOnComplete,
    String? dispatchId,
    String? senderDeviceName,
    Map<String, String>? configOverrides,
    Map<String, String>? restoreConfigAfterTurn,
    bool forceInterrupt = false,
    HostTurnMeta? turnMeta,
  }) => _host.runGuardedOperation(
    () => _sendPromptViaRustEngineGuarded(
      trimmed,
      attachments: attachments,
      systemPrefix: systemPrefix,
      skillsRegistry: skillsRegistry,
      dispatchMode: dispatchMode,
      workflowModeName: workflowModeName,
      sourceNodeId: sourceNodeId,
      sourceSessionId: sourceSessionId,
      sourceSessionTitle: sourceSessionTitle,
      delegationChain: delegationChain,
      notifyParentOnComplete: notifyParentOnComplete,
      dispatchId: dispatchId,
      senderDeviceName: senderDeviceName,
      configOverrides: configOverrides,
      restoreConfigAfterTurn: restoreConfigAfterTurn,
      forceInterrupt: forceInterrupt,
      turnMeta: turnMeta,
    ),
  );

  Future<void> _sendPromptViaRustEngineGuarded(
    String trimmed, {
    List<ComposerAttachment> attachments = const [],
    String? systemPrefix,
    SkillCatalogPort? skillsRegistry,
    String dispatchMode = 'normal',
    String? workflowModeName,
    String? sourceNodeId,
    String? sourceSessionId,
    String? sourceSessionTitle,
    List<String> delegationChain = const [],
    bool? notifyParentOnComplete,
    String? dispatchId,
    String? senderDeviceName,
    Map<String, String>? configOverrides,
    Map<String, String>? restoreConfigAfterTurn,
    bool forceInterrupt = false,
    HostTurnMeta? turnMeta,
  }) async {
    if (_host.isDisposed || !_host.isRustEngineBacked) return;
    await _host.ensureRustEngineHydrated();
    if (_host.isDisposed) return;

    var displayText = trimmed.isNotEmpty
        ? trimmed
        : (attachments.isNotEmpty
              ? 'Inspect attached context (${attachments.length})'
              : '');
    var wireText = trimmed;
    var effectiveSystemPrefix = systemPrefix;
    String? invokedSkillLabel;
    String? compatNotice;
    var restoreCollabPlanAfterTurn = false;
    String? restoreModeAfterTurn;
    final itemConfigOverrides = <String, String>{...?configOverrides};
    final itemRestoreConfig = <String, String>{...?restoreConfigAfterTurn};
    final isDeferredDispatch =
        dispatchMode == 'enqueue' || dispatchMode == 'steer';

    final parsedSlash = SlashCommandCatalog.parseLeadingSlash(trimmed);
    if (parsedSlash != null) {
      final cmdName = parsedSlash.command.toLowerCase();
      final args = parsedSlash.args;

      if (cmdName == 'plan') {
        final state = _host.state;
        final hasCollabPlan = state.collaborationModeConfigOption != null;
        final modeOpt = state.modeConfigOption;
        String? planModeValue;
        String? nonPlanFallbackMode;
        if (modeOpt != null) {
          for (final choice in modeOpt.options) {
            final lower = choice.value.toLowerCase();
            if (planModeValue == null && lower.contains('plan')) {
              planModeValue = choice.value;
            }
            if (lower == 'default') {
              nonPlanFallbackMode = choice.value;
            }
          }
          nonPlanFallbackMode ??= modeOpt.options
              .where((c) => !c.value.toLowerCase().contains('plan'))
              .firstOrNull
              ?.value;
        }
        if (args.isEmpty) {
          if (isDeferredDispatch) {
            // Bare `/plan` toggles session config directly (deferred cleanly while busy).
          }
          if (hasCollabPlan) {
            await _host.setCollaborationPlanMode(
              !state.isCollaborationPlanEnabled,
            );
            return;
          }
          if (planModeValue != null) {
            final currentMode = (state.currentModeId ?? '').toLowerCase();
            final isCurrentlyPlan =
                currentMode == planModeValue.toLowerCase() ||
                currentMode.contains('plan');
            if (isCurrentlyPlan) {
              if (nonPlanFallbackMode != null) {
                await _host.selectMode(nonPlanFallbackMode);
              }
            } else {
              await _host.selectMode(planModeValue);
            }
            return;
          }
          return;
        }
        if (hasCollabPlan) {
          if (!state.isCollaborationPlanEnabled) {
            if (isDeferredDispatch) {
              final collabOpt = state.collaborationModeConfigOption!;
              final planChoice = collabOpt.options
                  .where((o) => o.value.toLowerCase().contains('plan'))
                  .firstOrNull;
              if (planChoice != null) {
                itemConfigOverrides[collabOpt.id] = planChoice.value;
                itemRestoreConfig[collabOpt.id] = collabOpt.currentValue;
              }
            } else {
              await _host.setCollaborationPlanMode(true);
              restoreCollabPlanAfterTurn = true;
            }
          }
          wireText = args;
        } else if (planModeValue != null) {
          final previousModeId = state.currentModeId;
          final wasInPlan =
              previousModeId != null &&
              (previousModeId.toLowerCase() == planModeValue.toLowerCase() ||
                  previousModeId.toLowerCase().contains('plan'));
          if (!wasInPlan) {
            final restoreVal =
                (previousModeId != null && previousModeId.isNotEmpty)
                ? previousModeId
                : nonPlanFallbackMode;
            if (isDeferredDispatch) {
              final modeIdKey = modeOpt?.id ?? 'mode';
              itemConfigOverrides[modeIdKey] = planModeValue;
              if (restoreVal != null && restoreVal.isNotEmpty) {
                itemRestoreConfig[modeIdKey] = restoreVal;
              }
            } else {
              await _host.selectMode(planModeValue);
              restoreModeAfterTurn = restoreVal;
            }
          }
          final nativelyAdvertisesPlan = _host.state.availableCommands.any(
            (c) => c.name.toLowerCase() == 'plan',
          );
          wireText = nativelyAdvertisesPlan ? '/plan $args' : args;
        } else {
          effectiveSystemPrefix = [
            if (effectiveSystemPrefix != null &&
                effectiveSystemPrefix.trim().isNotEmpty)
              effectiveSystemPrefix.trim(),
            'Plan mode: draft a clear step-by-step plan and ask for confirmation before modifying files.',
          ].join('\n\n');
          wireText = args;
        }
      } else if (cmdName != 'goal') {
        final skill = skillsRegistry?.bySlug(parsedSlash.command);
        if (skill != null) {
          final plan = SkillCompatibilityBridge.buildInvocation(
            skill: skill,
            userArgs: args,
            providerKind: _host.profile.providerKind,
            advertisedCommands: _host.state.availableCommands,
          );
          wireText = plan.wirePrompt;
          displayText = plan.displayPrompt;
          invokedSkillLabel = skill.slug;
          compatNotice = plan.compatNotice;
        } else {
          final nativeCmd = SkillCompatibilityBridge.findNativeCommandName(
            parsedSlash.command,
            _host.state.availableCommands,
          );
          if (nativeCmd != null &&
              nativeCmd.toLowerCase() != parsedSlash.command.toLowerCase()) {
            wireText = args.isEmpty ? '/$nativeCmd' : '/$nativeCmd $args';
          }
        }
      }
    }

    final attSummaries = attachments
        .map(PromptAttachmentSummary.fromAttachment)
        .toList(growable: false);
    final normalizedDelegationChain = List<String>.unmodifiable(
      delegationChain.map((s) => s.trim()).where((s) => s.isNotEmpty),
    );
    final trimmedSourceId = sourceSessionId?.trim();
    final effectiveSourceId =
        (trimmedSourceId != null && trimmedSourceId.isNotEmpty)
        ? trimmedSourceId
        : null;
    final trimmedSourceTitle = sourceSessionTitle?.trim();
    final effectiveSourceTitle =
        (trimmedSourceTitle != null && trimmedSourceTitle.isNotEmpty)
        ? trimmedSourceTitle
        : null;
    final effectiveDelegationDepth = normalizedDelegationChain.isNotEmpty
        ? normalizedDelegationChain.length
        : (effectiveSourceId != null || effectiveSourceTitle != null
              ? 1
              : null);

    final isPureForceInterrupt =
        forceInterrupt &&
        wireText.trim().isEmpty &&
        attachments.isEmpty &&
        effectiveSourceId == null &&
        effectiveSourceTitle == null;

    final pendingShells = isPureForceInterrupt
        ? const <LocalShellEntry>[]
        : _host.takePendingShellContext();
    if (pendingShells.isNotEmpty) {
      final deliveredIds = pendingShells.map((e) => e.id).toSet();
      final state = _host.state;
      _host.setRawState(
        state.copyWith(
          entries: List<TranscriptEntry>.unmodifiable(
            state.entries.map(
              (e) => e is LocalShellEntry && deliveredIds.contains(e.id)
                  ? e.copyWith(contextDelivered: true)
                  : e,
            ),
          ),
        ),
      );
      _host.notifyStateChanged();
      _host.persistNow();
      for (final sh in pendingShells) {
        unawaited(
          _host.acpdEngine!.appendHostEntry(
            sessionId: _host.state.id,
            entry: sh.copyWith(contextDelivered: true),
            upsert: true,
          ),
        );
      }
    }

    final List<ContentBlock> blocks;
    String? hookFallbackPrefix;
    if (isPureForceInterrupt) {
      blocks = const <ContentBlock>[];
    } else {
      final promptBody = StringBuffer();
      if (effectiveSourceId != null || effectiveSourceTitle != null) {
        final attrParts = <String>[
          if (effectiveSourceId != null)
            'from_session_id="${effectiveSourceId.replaceAll('"', "'")}"',
          if (effectiveSourceTitle != null)
            'from_session_title="${effectiveSourceTitle.replaceAll('"', "'")}"',
          if (effectiveDelegationDepth != null)
            'depth="$effectiveDelegationDepth"',
        ].join(' ');
        promptBody.writeln(
          '<polyglot_cross_session_message $attrParts>\n'
          'This message was dispatched from another Polyglot session. '
          'You can inspect the originating session with `polyglot_read_session` if needed.\n'
          '</polyglot_cross_session_message>',
        );
        promptBody.writeln();
      }
      hookFallbackPrefix = _host.takePendingFirstPromptHookPrefix();
      if (hookFallbackPrefix != null && hookFallbackPrefix.trim().isNotEmpty) {
        promptBody.writeln(hookFallbackPrefix.trim());
        promptBody.writeln();
      }
      if (effectiveSystemPrefix != null &&
          effectiveSystemPrefix.trim().isNotEmpty) {
        promptBody.writeln(effectiveSystemPrefix.trim());
        promptBody.writeln();
      }
      if (pendingShells.isNotEmpty) {
        promptBody.writeln('<polyglot_local_shell_context>');
        for (final sh in pendingShells) {
          promptBody.writeln(sh.formatForAgentContext());
        }
        promptBody.writeln('</polyglot_local_shell_context>');
        promptBody.writeln();
      }
      promptBody.write(wireText);

      final adapter = AgentAdapterFactory.forProfile(_host.profile);
      blocks = await adapter.buildPromptBlocks(
        text: promptBody.toString().trim(),
        attachments: attachments,
        capabilities: const PromptCapabilities(
          image: true,
          audio: true,
          embeddedContext: true,
        ),
      );
    }
    final runtime = await _host.collectRustRuntimeOverrides();
    if (_host.isDisposed) return;

    final shouldAwaitTurn = dispatchMode == 'normal';
    Completer<void>? turnCompleter;
    if (shouldAwaitTurn) {
      turnCompleter = Completer<void>();
      _activeTurnSettled = turnCompleter;
      _promptRpcInFlight = true;
      _activeDelegationChain = normalizedDelegationChain;
    }

    try {
      final ack = await _host.acpdEngine!.sendPrompt(
        sessionId: _host.state.id,
        prompt: displayText,
        blocks: blocks,
        attachments: attSummaries,
        invokedSkillLabel: invokedSkillLabel,
        compatNotice: compatNotice,
        workflowModeName: workflowModeName,
        dispatchMode: dispatchMode,
        senderDeviceName: senderDeviceName?.trim().isNotEmpty == true
            ? senderDeviceName!.trim()
            : null,
        sourceNodeId: sourceNodeId?.trim().isNotEmpty == true
            ? sourceNodeId!.trim()
            : null,
        sourceSessionId: effectiveSourceId,
        sourceSessionTitle: effectiveSourceTitle,
        delegationDepth: effectiveDelegationDepth,
        delegationChain: normalizedDelegationChain,
        notifyParentOnComplete: notifyParentOnComplete,
        dispatchId: dispatchId,
        mcpServers: runtime.mcpServers,
        systemPrompt: runtime.systemPrompt,
        envOverrides: runtime.envOverrides,
        bypassPermissions: _host.state.bypassPermissions,
        configOverrides: itemConfigOverrides.isNotEmpty
            ? itemConfigOverrides
            : null,
        restoreConfigAfterTurn: itemRestoreConfig.isNotEmpty
            ? itemRestoreConfig
            : null,
        forceInterrupt: forceInterrupt,
        turnMeta: turnMeta,
      );
      final detail = ack['detail'] as String?;
      if (shouldAwaitTurn && turnCompleter != null) {
        if (detail == 'accepted') {
          await turnCompleter.future;
        } else {
          _promptRpcInFlight = false;
          _activeDelegationChain = const <String>[];
          if (identical(_activeTurnSettled, turnCompleter)) {
            completeActiveTurnSettled();
          }
        }
      }
    } catch (error) {
      if (hookFallbackPrefix != null && hookFallbackPrefix.trim().isNotEmpty) {
        _host.restorePendingFirstPromptHookPrefix(hookFallbackPrefix);
      }
      if (pendingShells.isNotEmpty) {
        _host.restorePendingShellContext(pendingShells);
      }
      if (turnCompleter != null) {
        _promptRpcInFlight = false;
        _activeDelegationChain = const <String>[];
        if (identical(_activeTurnSettled, turnCompleter)) {
          completeActiveTurnSettled();
        }
      }
      if (!_host.isDisposed) {
        final classified = classifyAgentError(error, _host.profile);
        _host.applyRustApplyResult(
          HubSessionMapper.applyError(
            _host.state,
            error: classified,
            now: _host.now(),
          ),
        );
      }
    } finally {
      if (!_host.isDisposed && shouldAwaitTurn) {
        if (restoreCollabPlanAfterTurn) {
          await _host.setCollaborationPlanMode(false);
        } else if (restoreModeAfterTurn != null) {
          await _host.selectMode(restoreModeAfterTurn);
        }
      }
    }
  }

  /// Appends a prompt into this session's non-blocking FIFO queue inside Rust
  /// `AcpdEngine` (or forwards `dispatchMode: 'enqueue'` for remote sessions).
  QueuedPromptItem? enqueuePrompt(
    String text, {
    List<ComposerAttachment> attachments = const [],
    String? workflowModeName,
    SkillCatalogPort? skillsRegistry,
    String? sourceNodeId,
    String? sourceSessionId,
    String? sourceSessionTitle,
    List<String> delegationChain = const [],
    bool? notifyParentOnComplete,
    String? dispatchId,
  }) {
    if (_host.isDisposed) return null;
    final trimmed = text.trim();
    if (trimmed.isEmpty && attachments.isEmpty) return null;

    final remote = _host.remoteDelegate;
    if (remote != null) {
      final prepared = _prepareRemotePromptPayload(
        trimmed,
        attachments,
        remote,
      );
      final effectiveWorkflowMode = workflowModeName?.trim();
      if (prepared.prompt.trim().isNotEmpty ||
          prepared.attachments.isNotEmpty ||
          (effectiveWorkflowMode != null && effectiveWorkflowMode.isNotEmpty)) {
        unawaited(
          remote.onSendPrompt(
            prepared.prompt,
            dispatchMode: 'enqueue',
            attachments: prepared.attachments,
            workflowModeName:
                (effectiveWorkflowMode != null &&
                    effectiveWorkflowMode.isNotEmpty)
                ? effectiveWorkflowMode
                : null,
          ),
        );
      }
      return null;
    }

    if (!_host.isRustEngineBacked) {
      _host.reportEngineUnavailable();
      return null;
    }

    final item = QueuedPromptItem(
      id: _host.nextQueueId(),
      text: trimmed,
      attachments: List<ComposerAttachment>.unmodifiable(attachments),
      workflowModeName: workflowModeName?.trim().isNotEmpty == true
          ? workflowModeName!.trim()
          : null,
      createdAt: _host.now(),
      sourceSessionId: sourceSessionId?.trim().isNotEmpty == true
          ? sourceSessionId!.trim()
          : null,
      sourceSessionTitle: sourceSessionTitle?.trim().isNotEmpty == true
          ? sourceSessionTitle!.trim()
          : null,
      delegationChain: List<String>.unmodifiable(
        delegationChain.map((s) => s.trim()).where((s) => s.isNotEmpty),
      ),
    );
    _serializeEnqueue(
      () => _sendPromptViaRustEngine(
        trimmed,
        attachments: attachments,
        skillsRegistry: skillsRegistry ?? _host.defaultSkillsRegistry,
        dispatchMode: 'enqueue',
        workflowModeName: item.workflowModeName,
        sourceNodeId: sourceNodeId,
        sourceSessionId: item.sourceSessionId,
        sourceSessionTitle: item.sourceSessionTitle,
        delegationChain: item.delegationChain,
        notifyParentOnComplete: notifyParentOnComplete,
        dispatchId: dispatchId,
      ),
    );
    return item;
  }

  Future<void> _sendQueueControl({
    required String action,
    String? itemId,
    String? text,
    String? workflowModeName,
    String? pauseReason,
  }) async {
    if (_host.isDisposed) return;
    final remote = _host.remoteDelegate;
    if (remote != null) {
      try {
        await remote.onControlQueue?.call(
          action: action,
          itemId: itemId,
          text: text,
          workflowModeName: workflowModeName,
          pauseReason: pauseReason,
        );
      } catch (err) {
        debugPrint('Remote prompt.queue.control ($action) failed: $err');
      }
      return;
    }
    if (!_host.isRustEngineBacked) return;
    if (!_host.isRustSessionRegistered) {
      await _host.ensureRustEngineHydrated();
      if (_host.isDisposed) return;
    }
    await _host.acpdEngine!.controlQueue(
      sessionId: _host.state.id,
      action: action,
      itemId: itemId,
      text: text,
      workflowModeName: workflowModeName,
      pauseReason: pauseReason,
    );
  }

  /// Updates an existing queued prompt in place.
  void updateQueuedPrompt(
    String id, {
    required String text,
    List<ComposerAttachment>? attachments,
    String? workflowModeName,
    bool clearWorkflowMode = false,
  }) {
    unawaited(
      _sendQueueControl(
        action: 'update',
        itemId: id,
        text: text.trim(),
        workflowModeName: clearWorkflowMode ? '' : workflowModeName,
      ),
    );
  }

  /// Removes a single queued prompt by [id].
  void removeQueuedPrompt(String id) {
    unawaited(_sendQueueControl(action: 'remove', itemId: id));
  }

  /// Clears all queued prompts for this session.
  void clearQueuedPrompts() {
    unawaited(_sendQueueControl(action: 'clear'));
  }

  /// Manually pauses auto-draining of queued prompts.
  void pauseQueue([
    PromptQueuePauseReason reason = PromptQueuePauseReason.manual,
  ]) {
    if (_host.isDisposed || _host.state.queuedPrompts.isEmpty) return;
    unawaited(_sendQueueControl(action: 'pause', pauseReason: reason.name));
  }

  /// Resumes a paused prompt queue inside Rust `AcpdEngine` (or on the owning
  /// remote Node for mirrored sessions).
  Future<void> resumeQueue({SkillCatalogPort? skillsRegistry}) =>
      _sendQueueControl(action: 'resume');

  /// Dispatches a prompt immediately even while a turn is running (delegating
  /// Tier-1 `_session/steering` or Tier-2 tool-boundary interrupt + manual hard
  /// interrupt escalation to Rust `AcpdEngine`, ADR-0002).
  Future<void> instantSendPrompt(
    String text, {
    List<ComposerAttachment> attachments = const [],
    SkillCatalogPort? skillsRegistry,
    Duration cancelSettleTimeout = defaultCancelSettleTimeout,
    String? senderDeviceName,
    bool forceInterrupt = false,
  }) async {
    final trimmed = text.trim();
    final effectiveForce =
        forceInterrupt ||
        _host.state.steerPhase == SteerPhase.awaitingToolBoundary;
    if ((trimmed.isEmpty && attachments.isEmpty && !effectiveForce) ||
        _host.isDisposed) {
      return;
    }
    final remote = _host.remoteDelegate;
    if (remote != null) {
      final prepared = _prepareRemotePromptPayload(
        trimmed,
        attachments,
        remote,
      );
      if (prepared.prompt.trim().isEmpty &&
          prepared.attachments.isEmpty &&
          !effectiveForce) {
        return;
      }
      await remote.onSendPrompt(
        prepared.prompt,
        dispatchMode: 'steer',
        attachments: prepared.attachments,
        forceInterrupt: effectiveForce,
      );
      return;
    }
    final effectiveSkills = skillsRegistry ?? _host.defaultSkillsRegistry;

    if (!_host.state.isBusy) {
      if (trimmed.isEmpty && attachments.isEmpty) return;
      await sendPrompt(
        trimmed,
        attachments: attachments,
        skillsRegistry: effectiveSkills,
        senderDeviceName: senderDeviceName,
      );
      return;
    }

    if (!_host.isRustEngineBacked) {
      _host.reportEngineUnavailable();
      return;
    }

    await _sendPromptViaRustEngine(
      trimmed,
      attachments: attachments,
      skillsRegistry: effectiveSkills,
      dispatchMode: 'steer',
      senderDeviceName: senderDeviceName,
      forceInterrupt: effectiveForce,
    );
  }

  /// Escalates a buffered Tier-2 tool-boundary steer into an immediate hard
  /// interrupt (`forceInterrupt: true`).
  Future<void> forceInterruptSteer() =>
      instantSendPrompt('', forceInterrupt: true);

  /// Sends a live autonomous goal control command (`pause`, `resume`, `clear`,
  /// `set`) via Rust `AcpdEngine`, falling back to `/goal <action>` if needed.
  Future<void> controlGoal(
    String action, {
    String? objective,
    int? tokenBudget,
  }) async {
    if (_host.isDisposed || !_host.isRustEngineBacked) return;
    final norm = action.trim().toLowerCase();
    await _host.ensureRustEngineHydrated();
    if (_host.isDisposed) return;
    try {
      await _host.acpdEngine!.controlGoal(
        sessionId: _host.state.id,
        action: norm,
        objective: objective,
        tokenBudget: tokenBudget,
      );
      return;
    } catch (_) {
      // Fall back to slash dispatch if provider lacks native AIR goal RPC.
    }

    if (norm == 'clear') {
      final wasBusy = _host.state.isBusy;
      if (wasBusy) cancelTurn();
      final current = _host.state;
      _host.updateState(current.copyWith(clearActiveGoal: true));
      if (!wasBusy &&
          _host.state.availableCommands.any(
            (c) => c.name.toLowerCase() == 'goal',
          ) &&
          _host.profile.providerKind != AgentProviderKind.antigravity) {
        unawaited(sendPrompt('/goal clear'));
      }
      return;
    }
    if (norm == 'pause') {
      final wasBusy = _host.state.isBusy;
      if (wasBusy) cancelTurn();
      final current = _host.state;
      _host.updateState(
        current.copyWith(
          activeGoal:
              (current.activeGoal ??
                      const GoalSnapshot(status: GoalStatus.paused))
                  .copyWith(status: GoalStatus.paused),
        ),
      );
      if (!wasBusy &&
          _host.profile.providerKind != AgentProviderKind.antigravity) {
        unawaited(sendPrompt('/goal pause'));
      }
      return;
    }
    if (norm == 'resume') {
      final current = _host.state;
      _host.updateState(
        current.copyWith(
          activeGoal:
              (current.activeGoal ??
                      const GoalSnapshot(status: GoalStatus.active))
                  .copyWith(status: GoalStatus.active),
        ),
      );
      final afterResume = _host.state;
      if (!afterResume.isBusy) {
        final goalPrompt =
            _host.profile.providerKind == AgentProviderKind.antigravity
            ? '/goal Continue working on: ${afterResume.activeGoal?.objective ?? 'the active goal'}'
            : '/goal resume';
        unawaited(sendPrompt(goalPrompt));
      }
    }
  }

  /// Switches this conversation to another ACP provider mid-thread (in-thread
  /// cross-provider relay) while preserving transcript, diffs, and SQLite state.
  Future<void> switchProvider({
    required AgentProfile targetProfile,
    String? targetModelId,
    String? targetThoughtLevel,
    String? targetModeId,
    String? executableOverride,
    AgentCapabilityProfile? cachedCapabilities,
  }) async {
    if (_host.isDisposed || _host.state.isBusy) return;
    _host.ensureEntriesLoaded();
    if (targetProfile.id == _host.profile.id) {
      if (targetModelId != null && targetModelId.isNotEmpty) {
        await _host.selectModel(targetModelId);
      }
      return;
    }
    final remote = _host.remoteDelegate;
    if (remote != null) {
      final switcher = remote.onSwitchProvider;
      if (switcher == null) return;
      await switcher(
        targetAgentId: targetProfile.id,
        targetModelId: targetModelId,
        targetThoughtLevel: targetThoughtLevel,
        targetModeId: targetModeId,
      );
      return;
    }
    if (!_host.isRustEngineBacked) {
      _host.reportEngineUnavailable();
      return;
    }

    // Hydrate while `profile` still points to the previous provider so any
    // snapshot emitted during `session.hydrate` never poisons `targetProfile`'s
    // capabilities cache (#7).
    await _host.runGuardedOperation(() async {
      await _host.ensureRustEngineHydrated();
      if (_host.isDisposed) return;
      await _host.acpdEngine!.ensureProviderProfile(
        targetProfile,
        executableOverride: executableOverride,
      );
      final runtime = await _host.collectRustRuntimeOverrides();
      if (_host.isDisposed) return;

      final validCaps =
          (cachedCapabilities != null &&
              cachedCapabilities.agentId == targetProfile.id)
          ? cachedCapabilities
          : null;
      final rawBaseOptions = validCaps != null
          ? validCaps.configOptionsForModel(targetModelId)
          : const <ConfigOption>[];
      final baseOptions = rawBaseOptions.isNotEmpty
          ? AgentAdapterFactory.forProfile(
              targetProfile,
            ).normalizeConfigOptions(rawBaseOptions)
          : const <ConfigOption>[];
      final resolvedModelLabel = baseOptions.isNotEmpty
          ? AgentAdapter.findOptionForSlot(
              baseOptions,
              AgentConfigSlot.model,
            )?.currentLabel
          : null;

      final prevProfile = _host.profile;
      final prevExecutableOverride = _host.executableOverride;
      final prevModelId = _host.preferredModelId;
      final prevThoughtLevel = _host.preferredThoughtLevel;
      final prevModeId = _host.preferredModeId;

      _host.profile = targetProfile;
      _host.executableOverride = executableOverride;
      _host.preferredModelId = targetModelId;
      final desiredThought = targetThoughtLevel ?? _host.preferredThoughtLevel;
      final desiredMode = _host.state.bypassPermissions
          ? SessionSnapshot.bypassPermissionsModeId
          : (targetModeId ?? _host.preferredModeId);
      _host.preferredThoughtLevel = desiredThought;
      _host.preferredModeId = desiredMode;

      final resolvedTargetModelId =
          targetModelId ??
          AgentAdapter.findOptionForSlot(
            baseOptions,
            AgentConfigSlot.model,
          )?.currentValue;
      try {
        await _host.acpdEngine!.switchProvider(
          sessionId: _host.state.id,
          targetAgentId: targetProfile.id,
          targetAgentName: targetProfile.name,
          targetModelLabel: resolvedModelLabel,
          mcpServers: runtime.mcpServers,
          systemPrompt: runtime.systemPrompt,
          envOverrides: runtime.envOverrides,
          compactionPolicy: _host.resolvedCompactionPolicyJson(
            modelIdOverride: resolvedTargetModelId,
            allowFallbackToState: false,
          ),
        );
      } catch (_) {
        _host.profile = prevProfile;
        _host.executableOverride = prevExecutableOverride;
        _host.preferredModelId = prevModelId;
        _host.preferredThoughtLevel = prevThoughtLevel;
        _host.preferredModeId = prevModeId;
        rethrow;
      }
      if (_host.isDisposed) return;
      _host.hookPipeline?.notifySessionContextReset(
        sessionId: _host.state.id,
        reason: 'provider_handoff',
      );
      final state = _host.state;
      final rawAffinity = state.providerSessions[targetProfile.id];
      final targetAffinity =
          (rawAffinity != null &&
              rawAffinity.isValidForEpoch(state.mainlineEpoch))
          ? rawAffinity
          : null;
      final nextParticipants =
          state.participatingAgentIds.contains(targetProfile.id)
          ? state.participatingAgentIds
          : List<String>.unmodifiable([
              ...state.participatingAgentIds,
              targetProfile.id,
            ]);
      // Only retain `state.configOptions` if a fresh snapshot for `targetProfile`
      // already populated them during `switchProvider`; never carry over stale
      // options from `prevProfile` (#7).
      final hasFreshTargetConfig =
          state.agentProfileId == targetProfile.id &&
          state.configOptions.isNotEmpty;
      final resolvedConfigOptions = baseOptions.isNotEmpty
          ? baseOptions
          : (hasFreshTargetConfig
                ? state.configOptions
                : const <ConfigOption>[]);
      final resolvedCommands = validCaps != null && validCaps.commands.isNotEmpty
          ? validCaps.commands
          : (state.agentProfileId == targetProfile.id
                ? state.availableCommands
                : const <AvailableCommand>[]);
      final resolvedTierLabel =
          validCaps?.tierLabel ??
          (state.agentProfileId == targetProfile.id
              ? state.activeTierLabel
              : null);
      _host.updateState(
        state.copyWith(
          agentProfileId: targetProfile.id,
          acpSessionId: targetAffinity?.acpSessionId,
          clearAcpSessionId: targetAffinity == null,
          isColdRestored: targetAffinity != null,
          participatingAgentIds: nextParticipants,
          clearModels: true,
          clearModes: true,
          configOptions: List<ConfigOption>.unmodifiable(resolvedConfigOptions),
          availableCommands: List<AvailableCommand>.unmodifiable(
            resolvedCommands,
          ),
          activeTierLabel: resolvedTierLabel,
          clearActiveTierLabel: resolvedTierLabel == null,
        ),
      );
    });
  }

  /// Cancels the currently running turn via `prompt.cancel`.
  void cancelTurn() {
    final remote = _host.remoteDelegate;
    if (remote != null) {
      remote.onCancelTurn();
      return;
    }
    if (_host.isRustEngineBacked) {
      _host.acpdEngine!.cancelTurn(_host.state.id);
    }
  }

  final Set<String> _cancellingBackgroundTaskIds = <String>{};

  /// Cancels a single detached background task via `session.background_task.cancel`
  /// without disturbing the active foreground turn (`TD-002b`).
  Future<void> cancelBackgroundTask(String taskId) async {
    final trimmed = taskId.trim();
    if (_host.isDisposed || trimmed.isEmpty) return;
    if (!_cancellingBackgroundTaskIds.add(trimmed)) return;
    try {
      final remote = _host.remoteDelegate;
      if (remote != null) {
        await remote.onCancelBackgroundTask?.call(trimmed);
        return;
      }
      if (!_host.isRustEngineBacked) return;
      if (!_host.isRustSessionRegistered) {
        await _host.ensureRustEngineHydrated();
        if (_host.isDisposed) return;
      }
      await _host.acpdEngine!.cancelBackgroundTask(
        sessionId: _host.state.id,
        taskId: trimmed,
      );
    } catch (err) {
      debugPrint('session.background_task.cancel ($trimmed) failed: $err');
    } finally {
      _cancellingBackgroundTaskIds.remove(trimmed);
    }
  }

  /// Triggers unified session compaction (`session.compact` on Rust `acpd-core`
  /// or Hub Relay for remote mirrored sessions) (`ADR 0004`, `ADR 0009 v2`).
  Future<void> compactSession({String? instructions}) async {
    if (_host.isDisposed) return;
    if (_host.state.status == SessionStatus.connecting ||
        _host.state.usage.compactionInProgress) {
      return;
    }
    final remote = _host.remoteDelegate;
    if (remote != null) {
      if (remote.onCompactSession == null) {
        _host.applyRustApplyResult(
          HubSessionMapper.applyError(
            _host.state,
            error: const AgentError(
              message:
                  'This remote relay session does not support session.compact.',
              fixHint:
                  'Upgrade the remote host node to a release with Hub Protocol v1 compaction support.',
            ),
            now: _host.now(),
          ),
        );
        return;
      }
      try {
        await remote.onCompactSession!(instructions: instructions);
      } catch (error) {
        debugPrint('SessionController(Remote).compactSession failed: $error');
        final errText = error.toString();
        final isNonFatalBusyReject =
            _host.state.isBusy ||
            errText.contains('already_compacting') ||
            errText.contains('session_busy');
        if (!_host.isDisposed && !isNonFatalBusyReject) {
          final classified = classifyAgentError(error, _host.profile);
          _host.applyRustApplyResult(
            HubSessionMapper.applyError(
              _host.state,
              error: classified,
              now: _host.now(),
            ),
          );
        }
      }
      return;
    }
    if (!_host.isRustEngineBacked) {
      _host.reportEngineUnavailable();
      return;
    }
    try {
      await _host.runGuardedOperation(() async {
        await _host.ensureRustEngineHydrated();
        if (_host.isDisposed) return;
        await _host.acpdEngine!.compactSession(
          sessionId: _host.state.id,
          instructions: instructions,
        );
      });
    } catch (error) {
      debugPrint('SessionController(Rust).compactSession failed: $error');
      final errText = error.toString();
      final isNonFatalBusyReject =
          _host.state.isBusy ||
          errText.contains('already_compacting') ||
          errText.contains('session_busy');
      if (!_host.isDisposed && !isNonFatalBusyReject) {
        final classified = classifyAgentError(error, _host.profile);
        _host.applyRustApplyResult(
          HubSessionMapper.applyError(
            _host.state,
            error: classified,
            now: _host.now(),
          ),
        );
      }
    }
  }

  /// Resolves an active `session/request_permission` prompt.
  void respondToPermission(PermissionOutcome outcome) {
    final remote = _host.remoteDelegate;
    if (remote != null) {
      remote.onRespondToPermission(outcome);
      return;
    }
    if (!_host.isRustEngineBacked) return;
    final state = _host.state;
    final aid = _host.acpdEngine!.activeApprovalIdFor(state.id);
    _host.applyRustApplyResult(HubSessionMapper.applyApprovalResolved(state));
    if (aid != null && aid.isNotEmpty) {
      final wireOutcome = switch (outcome) {
        PermissionSelected(:final optionId) => <String, Object?>{
          'kind': 'permission_selected',
          'optionId': optionId,
        },
        PermissionCancelled() => const <String, Object?>{
          'kind': 'permission_cancelled',
        },
      };
      unawaited(
        _host.acpdEngine!.decideApproval(
          approvalId: aid,
          sessionId: state.id,
          outcome: wireOutcome,
        ),
      );
    }
  }

  /// Submits answers for the active [SessionSnapshot.pendingQuestion], whether
  /// it originated from Antigravity's turn-based `ask_question` tool or a live
  /// ACP `elicitation/create` (`form` / `url`) request.
  Future<void> submitQuestionAnswers(
    Map<String, UserQuestionAnswer> answers,
  ) async {
    final state = _host.state;
    final pending = state.pendingQuestion;
    if (pending == null || _host.isDisposed) return;

    switch (pending.mode) {
      case QuestionReplyMode.followUpPrompt:
        final formatted = pending.formatFollowUpPrompt(answers).trim();
        _host.applyRustApplyResult(
          HubSessionMapper.applyApprovalResolved(state),
        );
        if (formatted.isNotEmpty) {
          await sendPrompt(formatted);
        }
      case QuestionReplyMode.elicitationForm:
        final content = pending.buildElicitationContent(answers);
        final remote = _host.remoteDelegate;
        if (remote != null) {
          remote.onRespondToQuestion?.call(
            HubApprovalOutcome.elicitationAccept(content),
          );
          return;
        }
        final aid = _host.acpdEngine?.activeApprovalIdFor(state.id);
        _host.applyRustApplyResult(
          HubSessionMapper.applyApprovalResolved(state),
        );
        if (_host.isRustEngineBacked && aid != null && aid.isNotEmpty) {
          await _host.acpdEngine!.decideApproval(
            approvalId: aid,
            sessionId: state.id,
            outcome: <String, Object?>{
              'kind': 'elicitation_accept',
              'content': content,
            },
          );
        }
      case QuestionReplyMode.elicitationUrl:
        final url = pending.url;
        if (url != null && url.trim().isNotEmpty) {
          await PlatformBrowser.openUrl(url);
        }
        if (_host.isDisposed) return;
        final remote = _host.remoteDelegate;
        if (remote != null) {
          remote.onRespondToQuestion?.call(
            HubApprovalOutcome.elicitationAccept(),
          );
          return;
        }
        final latestState = _host.state;
        final aid = _host.acpdEngine?.activeApprovalIdFor(latestState.id);
        _host.applyRustApplyResult(
          HubSessionMapper.applyApprovalResolved(latestState),
        );
        if (_host.isRustEngineBacked && aid != null && aid.isNotEmpty) {
          await _host.acpdEngine!.decideApproval(
            approvalId: aid,
            sessionId: latestState.id,
            outcome: const <String, Object?>{'kind': 'elicitation_accept'},
          );
        }
    }
  }

  /// Dismisses (`decline: false`) or explicitly declines (`decline: true`) the
  /// active [SessionSnapshot.pendingQuestion].
  void dismissPendingQuestion({bool decline = false}) {
    final state = _host.state;
    final pending = state.pendingQuestion;
    if (pending == null) return;
    final remote = _host.remoteDelegate;
    if (pending.mode != QuestionReplyMode.followUpPrompt) {
      if (remote != null) {
        remote.onRespondToQuestion?.call(
          decline
              ? HubApprovalOutcome.elicitationDecline()
              : HubApprovalOutcome.elicitationCancel(),
        );
        return;
      }
      final aid = _host.acpdEngine?.activeApprovalIdFor(state.id);
      _host.applyRustApplyResult(HubSessionMapper.applyApprovalResolved(state));
      if (_host.isRustEngineBacked && aid != null && aid.isNotEmpty) {
        unawaited(
          _host.acpdEngine!.decideApproval(
            approvalId: aid,
            sessionId: state.id,
            outcome: <String, Object?>{
              'kind': decline ? 'elicitation_decline' : 'elicitation_cancel',
            },
          ),
        );
      }
      return;
    }
    _host.applyRustApplyResult(HubSessionMapper.applyApprovalResolved(state));
    if (decline && !_host.isDisposed) {
      unawaited(sendPrompt('I prefer not to answer — please continue.'));
    }
  }
}
