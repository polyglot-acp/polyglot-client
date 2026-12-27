import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import 'hook_config_models.dart';
import 'hook_models.dart';

/// Optional callback notified whenever a hook runner completes or fails.
typedef HookExecutionSink = void Function(HookExecutionRecord record);

/// Optional observer interface for in-process hook runners that cache
/// per-session prompt context (e.g. Context Radar revision deduplication)
/// and must reset when a session compacts, switches providers, or resets
/// mainline.
abstract interface class SessionContextResetObserver {
  void onSessionContextReset({
    required String sessionId,
    required String reason,
  });
}

/// Host-side lifecycle hook coordinator executing ordered [LifecycleHookRunner]
/// plugins with strict size caps, error isolation, redacted diagnostics, and
/// zero-overhead protocol subscription aggregation (`ADR 0008`).
final class SessionHookPipeline {
  SessionHookPipeline({
    List<LifecycleHookRunner> runners = const <LifecycleHookRunner>[],
    this.maxInjectedChars = defaultMaxHookInjectedChars,
    this.onExecution,
  }) : _runners = List<LifecycleHookRunner>.of(runners);

  static const String _truncationMarker = '\n...[hook context truncated]';

  final List<LifecycleHookRunner> _runners;

  /// Hard character ceiling applied across all injected `SessionStart` /
  /// `SessionHydrate` context blocks (`ADR 0008 §3`).
  final int maxInjectedChars;

  /// Optional sink receiving redacted execution traces (wired by
  /// `HooksConfigService` into `LogBuffer` and Settings diagnostics).
  HookExecutionSink? onExecution;

  /// Read-only view of registered hook runners.
  List<LifecycleHookRunner> get runners =>
      List<LifecycleHookRunner>.unmodifiable(_runners);

  /// Registers an additional hook runner dynamically (e.g. M3 config reload).
  void addRunner(LifecycleHookRunner runner) {
    _runners.add(runner);
  }

  /// Removes all runners matching [id].
  void removeRunnerById(String id) {
    _runners.removeWhere((r) => r.id == id);
  }

  /// Replaces all registered runners atomically while keeping existing
  /// [SessionController] references bound to this pipeline instance.
  void replaceRunners(Iterable<LifecycleHookRunner> nextRunners) {
    _runners
      ..clear()
      ..addAll(nextRunners);
  }

  void _recordExecution(HookExecutionRecord record) {
    try {
      onExecution?.call(record);
    } catch (_) {
      // Diagnostic sinks must never disrupt hook execution.
    }
  }

  /// Collects deduplicated protocol-boundary hook subscriptions for enabled
  /// runners. Returns an empty list when no runner subscribes so `acpd-core`
  /// incurs zero RPC overhead on the hot path.
  List<HookSubscription> collectProtocolSubscriptions() {
    final merged = <ProtocolHookEvent, HookSubscription>{};
    for (final runner in _runners) {
      if (!runner.enabled) continue;
      for (final sub in runner.protocolSubscriptions) {
        final existing = merged[sub.event];
        if (existing == null) {
          merged[sub.event] = sub;
          continue;
        }
        final policy =
            (existing.failurePolicy == HookFailurePolicy.failClosed ||
                sub.failurePolicy == HookFailurePolicy.failClosed)
            ? HookFailurePolicy.failClosed
            : HookFailurePolicy.failOpen;
        final timeout = existing.resolvedTimeoutMs > sub.resolvedTimeoutMs
            ? existing.resolvedTimeoutMs
            : sub.resolvedTimeoutMs;
        merged[sub.event] = HookSubscription(
          event: sub.event,
          timeoutMs: timeout,
          failurePolicy: policy,
        );
      }
    }
    return List<HookSubscription>.unmodifiable(merged.values);
  }

  /// Runs Host-direct `SessionStart` hooks and returns bounded mutations.
  Future<SessionLifecycleHookResult> runSessionStart(
    SessionLifecycleContext context,
  ) => _runLifecycle(
    context,
    invoke: (runner, ctx) => runner.onSessionStart(ctx),
    phaseLabel: 'SessionStart',
  );

  /// Runs Host-direct `SessionHydrate` hooks and returns bounded mutations.
  Future<SessionLifecycleHookResult> runSessionHydrate(
    SessionLifecycleContext context,
  ) => _runLifecycle(
    context,
    invoke: (runner, ctx) => runner.onSessionHydrate(ctx),
    phaseLabel: 'SessionHydrate',
  );

  Future<SessionLifecycleHookResult> _runLifecycle(
    SessionLifecycleContext context, {
    required Future<SessionLifecycleHookResult?> Function(
      LifecycleHookRunner runner,
      SessionLifecycleContext ctx,
    )
    invoke,
    required String phaseLabel,
  }) async {
    final collectedBlocks = <String>[];
    final envOverrides = <String, String>{};
    var remainingChars = maxInjectedChars > 0 ? maxInjectedChars : 0;

    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (!runner.enabled) continue;
      final sw = Stopwatch()..start();
      try {
        final result = await invoke(runner, context);
        sw.stop();
        if (result == null || result.isEmpty) continue;
        if (!runner.emitsOwnDiagnostics) {
          _recordExecution(
            HookExecutionRecord(
              timestamp: DateTime.now(),
              hookId: runner.id,
              source: HookRuleSource.builtin,
              event: phaseLabel == 'SessionHydrate'
                  ? HookEventKind.sessionHydrate.wireValue
                  : HookEventKind.sessionStart.wireValue,
              outcome: HookExecutionOutcome.modified,
              durationMs: sw.elapsedMilliseconds,
              summary:
                  'injected ${result.systemPromptBlocks.length} block(s), '
                  '${result.envOverrides.length} env override(s)',
            ),
          );
        }
        envOverrides.addAll(result.envOverrides);
        for (final rawBlock in result.systemPromptBlocks) {
          final block = rawBlock.trim();
          if (block.isEmpty || remainingChars <= 0) continue;
          if (block.length <= remainingChars) {
            collectedBlocks.add(block);
            remainingChars -= block.length;
          } else {
            final keep = remainingChars - _truncationMarker.length;
            if (keep > 0) {
              collectedBlocks.add(
                '${block.substring(0, keep)}$_truncationMarker',
              );
            } else {
              collectedBlocks.add(block.substring(0, remainingChars));
            }
            remainingChars = 0;
          }
        }
      } catch (error) {
        sw.stop();
        _recordExecution(
          HookExecutionRecord(
            timestamp: DateTime.now(),
            hookId: runner.id,
            source: HookRuleSource.builtin,
            event: phaseLabel == 'SessionHydrate'
                ? HookEventKind.sessionHydrate.wireValue
                : HookEventKind.sessionStart.wireValue,
            outcome: HookExecutionOutcome.error,
            durationMs: sw.elapsedMilliseconds,
            summary: error.toString(),
          ),
        );
        debugPrint(
          'SessionHookPipeline($phaseLabel) runner "${runner.id}" failed: $error',
        );
      }
    }

    if (collectedBlocks.isEmpty && envOverrides.isEmpty) {
      return SessionLifecycleHookResult.empty;
    }
    return SessionLifecycleHookResult(
      systemPromptBlocks: List<String>.unmodifiable(collectedBlocks),
      envOverrides: Map<String, String>.unmodifiable(envOverrides),
    );
  }

  /// Evaluates an inbound `acpd-core` `host.hook.invoke` RPC across enabled
  /// runners sequentially and produces a deterministic `host.hook.result`.
  Future<HostHookResultPayload> evaluateProtocolHook(
    HostHookInvokePayload invoke,
  ) async {
    switch (invoke.event) {
      case ProtocolHookEvent.beforePrompt:
        return _evaluateBeforePrompt(invoke);
      case ProtocolHookEvent.onPermissionRequest:
        return _evaluatePermission(invoke);
    }
  }

  HookFailurePolicy? _runnerPolicyForEvent(
    LifecycleHookRunner runner,
    ProtocolHookEvent event,
  ) {
    HookFailurePolicy? policy;
    for (final sub in runner.protocolSubscriptions) {
      if (sub.event != event) continue;
      if (sub.failurePolicy == HookFailurePolicy.failClosed) {
        return HookFailurePolicy.failClosed;
      }
      policy ??= sub.failurePolicy;
    }
    return policy;
  }

  Future<HostHookResultPayload> _evaluateBeforePrompt(
    HostHookInvokePayload invoke,
  ) async {
    final totalBudgetMs = clampHookTimeoutMs(invoke.timeoutMs);
    final deadlineWatch = Stopwatch()..start();
    var current = invoke;
    String? mutatedPrompt;
    List<ContentBlock>? mutatedBlocks;

    final candidates = <({LifecycleHookRunner runner, HookFailurePolicy policy})>[];
    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (!runner.enabled) continue;
      final runnerPolicy = _runnerPolicyForEvent(
        runner,
        ProtocolHookEvent.beforePrompt,
      );
      if (runnerPolicy != null) {
        candidates.add((runner: runner, policy: runnerPolicy));
      }
    }

    for (var i = 0; i < candidates.length; i++) {
      final entry = candidates[i];
      final runner = entry.runner;
      final runnerPolicy = entry.policy;

      final remainingMs = totalBudgetMs - deadlineWatch.elapsedMilliseconds;
      if (remainingMs <= 0) {
        final anyRemainingFailClosed = candidates
            .skip(i)
            .any((c) => c.policy == HookFailurePolicy.failClosed);
        if (anyRemainingFailClosed) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.reject,
            error: 'before_prompt hook pipeline timed out after ${totalBudgetMs}ms',
            reason: 'before_prompt hook pipeline timed out after ${totalBudgetMs}ms',
          );
        }
        break;
      }

      try {
        // Runners that manage their own internal deadline & diagnostics (e.g.
        // DeclarativeHookRunner) get brief grace to finish process-tree cleanup
        // and emit their timeout record after their internal timer expires.
        final outerTimeoutMs =
            remainingMs + (runner.emitsOwnDiagnostics ? 500 : 0);
        final result = await runner
            .onProtocolHook(
              current.copyWith(timeoutMs: remainingMs.clamp(1, maxHookTimeoutMs)),
            )
            .timeout(Duration(milliseconds: outerTimeoutMs));
        if (result == null) continue;
        if (result.error != null && result.error!.trim().isNotEmpty) {
          if (runnerPolicy == HookFailurePolicy.failClosed) {
            return HostHookResultPayload(
              invocationId: invoke.invocationId,
              sessionId: invoke.sessionId,
              action: HookAction.reject,
              error: result.error,
              reason: result.reason ?? result.error,
            );
          }
          continue;
        }
        if (result.action == HookAction.reject ||
            result.action == HookAction.deny) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.reject,
            reason: result.reason,
          );
        }
        if (result.prompt != null) {
          mutatedPrompt = result.prompt;
          current = current.copyWith(prompt: result.prompt);
        }
        if (result.blocks != null) {
          mutatedBlocks = result.blocks;
          current = current.copyWith(blocks: result.blocks);
        }
      } on TimeoutException {
        if (runnerPolicy == HookFailurePolicy.failClosed) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.reject,
            error: 'before_prompt hook "${runner.id}" timed out after ${totalBudgetMs}ms',
            reason: 'before_prompt hook "${runner.id}" timed out after ${totalBudgetMs}ms',
          );
        }
      } catch (error) {
        debugPrint(
          'SessionHookPipeline(before_prompt) runner "${runner.id}" threw: $error',
        );
        if (runnerPolicy == HookFailurePolicy.failClosed) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.reject,
            error: error.toString(),
          );
        }
      }
    }

    return HostHookResultPayload(
      invocationId: invoke.invocationId,
      sessionId: invoke.sessionId,
      action: HookAction.continueAction,
      prompt: mutatedPrompt,
      blocks: mutatedBlocks,
    );
  }

  Future<HostHookResultPayload> _evaluatePermission(
    HostHookInvokePayload invoke,
  ) async {
    final totalBudgetMs = clampHookTimeoutMs(invoke.timeoutMs);
    final deadlineWatch = Stopwatch()..start();

    final candidates = <({LifecycleHookRunner runner, HookFailurePolicy policy})>[];
    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (!runner.enabled) continue;
      final runnerPolicy = _runnerPolicyForEvent(
        runner,
        ProtocolHookEvent.onPermissionRequest,
      );
      if (runnerPolicy != null) {
        candidates.add((runner: runner, policy: runnerPolicy));
      }
    }

    for (var i = 0; i < candidates.length; i++) {
      final entry = candidates[i];
      final runner = entry.runner;
      final runnerPolicy = entry.policy;

      final remainingMs = totalBudgetMs - deadlineWatch.elapsedMilliseconds;
      if (remainingMs <= 0) {
        final anyRemainingFailClosed = candidates
            .skip(i)
            .any((c) => c.policy == HookFailurePolicy.failClosed);
        if (anyRemainingFailClosed) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.deny,
            error: 'on_permission_request hook pipeline timed out after ${totalBudgetMs}ms',
            reason: 'on_permission_request hook pipeline timed out after ${totalBudgetMs}ms',
          );
        }
        break;
      }

      try {
        final outerTimeoutMs =
            remainingMs + (runner.emitsOwnDiagnostics ? 500 : 0);
        final result = await runner
            .onProtocolHook(
              invoke.copyWith(timeoutMs: remainingMs.clamp(1, maxHookTimeoutMs)),
            )
            .timeout(Duration(milliseconds: outerTimeoutMs));
        if (result == null) continue;
        if (result.error != null && result.error!.trim().isNotEmpty) {
          if (runnerPolicy == HookFailurePolicy.failClosed) {
            return HostHookResultPayload(
              invocationId: invoke.invocationId,
              sessionId: invoke.sessionId,
              action: HookAction.deny,
              error: result.error,
              reason: result.reason ?? result.error,
            );
          }
          continue;
        }
        if (result.action == HookAction.allow ||
            result.action == HookAction.deny ||
            result.action == HookAction.reject) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: result.action == HookAction.reject
                ? HookAction.deny
                : result.action,
            permissionOptionId: result.permissionOptionId,
            reason: result.reason,
          );
        }
      } on TimeoutException {
        if (runnerPolicy == HookFailurePolicy.failClosed) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.deny,
            error: 'on_permission_request hook "${runner.id}" timed out after ${totalBudgetMs}ms',
            reason: 'on_permission_request hook "${runner.id}" timed out after ${totalBudgetMs}ms',
          );
        }
      } catch (error) {
        debugPrint(
          'SessionHookPipeline(on_permission_request) runner "${runner.id}" threw: $error',
        );
        if (runnerPolicy == HookFailurePolicy.failClosed) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.deny,
            error: error.toString(),
          );
        }
      }
    }

    return HostHookResultPayload(
      invocationId: invoke.invocationId,
      sessionId: invoke.sessionId,
      action: HookAction.ask,
    );
  }

  /// Dispatches async `OnToolCallObserved` observers on terminal tool
  /// transitions without ever blocking streaming delta application (`ADR 0008`).
  Future<void> runToolCallObserved(ToolCallObservedHookContext context) async {
    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (!runner.enabled) continue;
      try {
        await runner.onToolCallObserved(context);
      } catch (error) {
        debugPrint(
          'SessionHookPipeline(OnToolCallObserved) runner "${runner.id}" failed: $error',
        );
      }
    }
  }

  /// Dispatches async `AfterTurn` observers without blocking turn settlement.
  Future<void> runAfterTurn(AfterTurnHookContext context) async {
    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (!runner.enabled) continue;
      try {
        await runner.onAfterTurn(context);
      } catch (error) {
        debugPrint(
          'SessionHookPipeline(AfterTurn) runner "${runner.id}" failed: $error',
        );
      }
    }
  }

  /// Dispatches async `SessionEnd` observers on session close/deletion.
  Future<void> runSessionEnd(SessionEndHookContext context) async {
    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (!runner.enabled) continue;
      try {
        await runner.onSessionEnd(context);
      } catch (error) {
        debugPrint(
          'SessionHookPipeline(SessionEnd) runner "${runner.id}" failed: $error',
        );
      }
    }
  }

  /// Notifies in-process runners implementing [SessionContextResetObserver]
  /// that [sessionId]'s upstream LLM context was reset (e.g. `compaction`,
  /// `provider_handoff`, or `mainline_reset`).
  void notifySessionContextReset({
    required String sessionId,
    required String reason,
  }) {
    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (runner case final SessionContextResetObserver observer) {
        try {
          observer.onSessionContextReset(sessionId: sessionId, reason: reason);
        } catch (error) {
          debugPrint(
            'SessionHookPipeline(contextReset:$reason) runner "${runner.id}" failed: $error',
          );
        }
      }
    }
  }

  /// Formats injected blocks into a deterministic delimited header used when
  /// an upstream provider does not advertise `sessionCapabilities.systemPrompt`
  /// (`ADR 0008 §3`).
  static String formatFirstPromptFallbackPrefix(List<String> blocks) {
    final nonEmpty = blocks
        .map((b) => b.trim())
        .where((b) => b.isNotEmpty)
        .toList(growable: false);
    if (nonEmpty.isEmpty) return '';
    return '<polyglot_session_context>\n'
        '${nonEmpty.join('\n\n')}\n'
        '</polyglot_session_context>';
  }
}
