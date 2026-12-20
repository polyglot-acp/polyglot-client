import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import 'hook_models.dart';

/// Host-side lifecycle hook coordinator executing ordered [LifecycleHookRunner]
/// plugins with strict size caps, error isolation, and zero-overhead
/// protocol subscription aggregation (`ADR 0008`).
final class SessionHookPipeline {
  SessionHookPipeline({
    List<LifecycleHookRunner> runners = const <LifecycleHookRunner>[],
    this.maxInjectedChars = defaultMaxHookInjectedChars,
  }) : _runners = List<LifecycleHookRunner>.of(runners);

  static const String _truncationMarker = '\n...[hook context truncated]';

  final List<LifecycleHookRunner> _runners;

  /// Hard character ceiling applied across all injected `SessionStart` /
  /// `SessionHydrate` context blocks (`ADR 0008 §3`).
  final int maxInjectedChars;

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

    for (final runner in _runners) {
      if (!runner.enabled) continue;
      try {
        final result = await invoke(runner, context);
        if (result == null || result.isEmpty) continue;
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

  Future<HostHookResultPayload> _evaluateBeforePrompt(
    HostHookInvokePayload invoke,
  ) async {
    var current = invoke;
    String? mutatedPrompt;
    List<ContentBlock>? mutatedBlocks;

    for (final runner in _runners) {
      if (!runner.enabled) continue;
      final subscribed = runner.protocolSubscriptions.any(
        (s) => s.event == ProtocolHookEvent.beforePrompt,
      );
      if (!subscribed) continue;

      try {
        final result = await runner.onProtocolHook(current);
        if (result == null) continue;
        if (result.error != null && result.error!.trim().isNotEmpty) {
          if (invoke.failurePolicy == HookFailurePolicy.failClosed) {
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
      } catch (error) {
        debugPrint(
          'SessionHookPipeline(before_prompt) runner "${runner.id}" threw: $error',
        );
        if (invoke.failurePolicy == HookFailurePolicy.failClosed) {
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
    for (final runner in _runners) {
      if (!runner.enabled) continue;
      final subscribed = runner.protocolSubscriptions.any(
        (s) => s.event == ProtocolHookEvent.onPermissionRequest,
      );
      if (!subscribed) continue;

      try {
        final result = await runner.onProtocolHook(invoke);
        if (result == null) continue;
        if (result.error != null && result.error!.trim().isNotEmpty) {
          if (invoke.failurePolicy == HookFailurePolicy.failClosed) {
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
      } catch (error) {
        debugPrint(
          'SessionHookPipeline(on_permission_request) runner "${runner.id}" threw: $error',
        );
        if (invoke.failurePolicy == HookFailurePolicy.failClosed) {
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

  /// Dispatches async `AfterTurn` observers without blocking turn settlement.
  Future<void> runAfterTurn(AfterTurnHookContext context) async {
    for (final runner in _runners) {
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
    for (final runner in _runners) {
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
