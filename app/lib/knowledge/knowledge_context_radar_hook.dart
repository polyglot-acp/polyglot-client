import 'dart:io';

import 'package:acp/acp.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../session/hooks/session_hook_pipeline.dart';
import 'knowledge_service.dart';

/// Built-in `ADR 0008` `before_prompt` hook plugin that injects the policy-scoped
/// `<= 1.5 KB` [ActiveContextRadar] from `polyglot_knowledge.db` (`ADR 0016 §4`).
///
/// Privacy, isolation, visibility & performance invariants:
/// - Mainline only (`branchScope == HookBranchScope.mainline`).
/// - Hard zero-bleed for `FolderScope.isolated` folders (and unfiled coding
///   workspaces outside the personal scratch workspace).
/// - Strictly byte-bounded to `<= 1536` UTF-8 bytes via [ContextRadarBuilder].
/// - Never mutates visible `prompt` (`result.prompt` is always `null`); injects
///   exclusively via `<polyglot_context_radar>` in `blocks` so stored
///   `user_prompt.text` remains clean user text.
/// - Deduplicates per `(sessionId, rev, agentId, mainlineEpoch)` so a given
///   knowledge revision injects at most once per session until `rev` advances
///   or a lifecycle reset (compaction, provider handoff, mainline reset,
///   hydration, or session end) clears the session entry.
/// - Pure local SQLite read executing in `< 5 ms` with zero network I/O and
///   zero background timers.
final class KnowledgeContextRadarHookPlugin extends BaseLifecycleHookRunner
    implements SessionContextResetObserver {
  KnowledgeContextRadarHookPlugin({
    required this.knowledgeService,
    this.scratchWorkspacePath,
    this.isEnabled,
    this.maxUtf8Bytes = KnowledgeGuardrails.maxRadarUtf8Bytes,
    this.protocolTimeoutMs = defaultProtocolTimeoutMs,
  });

  /// Stable built-in plugin ID (`ADR 0008 §4`).
  static const String pluginId = 'knowledge-context-radar';

  /// Fast local SQLite hook timeout well above the `< 5 ms` target budget.
  static const int defaultProtocolTimeoutMs = 500;

  /// Delimiter tags wrapping wire-injected Context Radar blocks.
  static const String radarOpenTag = '<polyglot_context_radar>';
  static const String radarCloseTag = '</polyglot_context_radar>';

  static const int _maxTrackedSessions = 2048;

  /// Wraps raw [promptText] with canonical `<polyglot_context_radar>` tags.
  static String wrapRadarText(String promptText) =>
      '$radarOpenTag\n$promptText\n$radarCloseTag';

  final KnowledgeService knowledgeService;

  /// Optional scratch workspace path treated as personal general chat when a
  /// session is unfiled (matches `AppPaths.scratchWorkspaceDirPath`).
  final String? scratchWorkspacePath;

  final bool Function()? isEnabled;
  final int maxUtf8Bytes;
  final int protocolTimeoutMs;

  final Map<String, ({int rev, String agentId, int mainlineEpoch})>
  _lastInjectedBySession =
      <String, ({int rev, String agentId, int mainlineEpoch})>{};

  @override
  String get id => pluginId;

  @override
  bool get enabled => isEnabled?.call() ?? true;

  @override
  List<HookSubscription> get protocolSubscriptions => <HookSubscription>[
    HookSubscription(
      event: ProtocolHookEvent.beforePrompt,
      timeoutMs: protocolTimeoutMs,
      failurePolicy: HookFailurePolicy.failOpen,
    ),
  ];

  /// Clears cached revision deduplication state for [sessionId] so the next
  /// eligible prompt re-injects the active Context Radar.
  void resetSession(String sessionId) {
    _lastInjectedBySession.remove(sessionId);
  }

  /// Last injected knowledge revision for [sessionId], or `null` if none.
  int? lastInjectedRevForSession(String sessionId) =>
      _lastInjectedBySession[sessionId]?.rev;

  /// Computes the policy-scoped [ActiveContextRadar] for [sessionId] and
  /// [workspacePath] without mutating state.
  ActiveContextRadar buildRadarForContext({
    required String sessionId,
    String workspacePath = '',
    String? nodeId,
  }) {
    final isPersonalUnfiled = _isPersonalUnfiledWorkspace(workspacePath);
    return knowledgeService.buildContextRadar(
      sessionId: sessionId,
      nodeId: nodeId,
      forceIsolatedIfUnfiled: !isPersonalUnfiled,
      maxUtf8Bytes: maxUtf8Bytes,
    );
  }

  @override
  Future<SessionLifecycleHookResult?> onSessionStart(
    SessionLifecycleContext context,
  ) async {
    resetSession(context.sessionId);
    return null;
  }

  @override
  Future<SessionLifecycleHookResult?> onSessionHydrate(
    SessionLifecycleContext context,
  ) async {
    resetSession(context.sessionId);
    return null;
  }

  @override
  Future<void> onSessionEnd(SessionEndHookContext context) async {
    resetSession(context.sessionId);
  }

  @override
  void onSessionContextReset({
    required String sessionId,
    required String reason,
  }) {
    resetSession(sessionId);
  }

  @override
  Future<HostHookResultPayload?> onProtocolHook(
    HostHookInvokePayload invoke,
  ) async {
    if (!enabled ||
        invoke.event != ProtocolHookEvent.beforePrompt ||
        invoke.branchScope != HookBranchScope.mainline) {
      return null;
    }

    final radar = buildRadarForContext(
      sessionId: invoke.sessionId,
      workspacePath: invoke.workspacePath,
    );
    if (radar.isolated ||
        radar.promptText.isEmpty ||
        (radar.includedFolderNames.isEmpty &&
            radar.includedDigestAnchors.isEmpty)) {
      return null;
    }

    final previous = _lastInjectedBySession[invoke.sessionId];
    if (previous != null &&
        previous.rev == radar.rev &&
        previous.agentId == invoke.agentId &&
        previous.mainlineEpoch == invoke.mainlineEpoch) {
      return null;
    }

    _recordInjected(
      sessionId: invoke.sessionId,
      rev: radar.rev,
      agentId: invoke.agentId,
      mainlineEpoch: invoke.mainlineEpoch,
    );

    final radarBlock = TextContent(wrapRadarText(radar.promptText));
    final currentPrompt = invoke.prompt;
    final List<ContentBlock> nextBlocks;
    if (invoke.blocks.isNotEmpty) {
      nextBlocks = <ContentBlock>[radarBlock, ...invoke.blocks];
    } else if (currentPrompt != null && currentPrompt.isNotEmpty) {
      nextBlocks = <ContentBlock>[radarBlock, TextContent(currentPrompt)];
    } else {
      nextBlocks = <ContentBlock>[radarBlock];
    }

    return HostHookResultPayload(
      invocationId: invoke.invocationId,
      sessionId: invoke.sessionId,
      action: HookAction.continueAction,
      blocks: nextBlocks,
    );
  }

  void _recordInjected({
    required String sessionId,
    required int rev,
    required String agentId,
    required int mainlineEpoch,
  }) {
    _lastInjectedBySession.remove(sessionId);
    if (_lastInjectedBySession.length >= _maxTrackedSessions) {
      _lastInjectedBySession.remove(_lastInjectedBySession.keys.first);
    }
    _lastInjectedBySession[sessionId] = (
      rev: rev,
      agentId: agentId,
      mainlineEpoch: mainlineEpoch,
    );
  }

  bool _isPersonalUnfiledWorkspace(String workspacePath) {
    final normalized = _normalizePath(workspacePath);
    if (normalized.isEmpty) return true;
    final scratch = scratchWorkspacePath;
    if (scratch == null || scratch.trim().isEmpty) return false;
    return normalized == _normalizePath(scratch);
  }

  static String _normalizePath(String raw) {
    var normalized = raw.trim().replaceAll('\\', '/');
    while (normalized.length > 1 && normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }
}
