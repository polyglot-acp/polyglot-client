import 'dart:io';

import 'package:acp/acp.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'knowledge_service.dart';

/// Built-in `ADR 0008` `before_prompt` hook plugin that injects the policy-scoped
/// `<= 1.5 KB` [ActiveContextRadar] from `polyglot_knowledge.db` (`ADR 0016 §4`).
///
/// Privacy, isolation & performance invariants:
/// - Mainline only (`branchScope == HookBranchScope.mainline`).
/// - Hard zero-bleed for `FolderScope.isolated` folders (and unfiled coding
///   workspaces outside the personal scratch workspace).
/// - Strictly byte-bounded to `<= 1536` UTF-8 bytes via [ContextRadarBuilder].
/// - Pure local SQLite read executing in `< 5 ms` with zero network I/O and
///   zero background timers.
final class KnowledgeContextRadarHookPlugin extends BaseLifecycleHookRunner {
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

  final KnowledgeService knowledgeService;

  /// Optional scratch workspace path treated as personal general chat when a
  /// session is unfiled (matches `AppPaths.scratchWorkspaceDirPath`).
  final String? scratchWorkspacePath;

  final bool Function()? isEnabled;
  final int maxUtf8Bytes;
  final int protocolTimeoutMs;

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

    final currentPrompt = invoke.prompt;
    if (currentPrompt != null && currentPrompt.isNotEmpty) {
      return HostHookResultPayload(
        invocationId: invoke.invocationId,
        sessionId: invoke.sessionId,
        action: HookAction.continueAction,
        prompt: '${radar.promptText}\n\n$currentPrompt',
      );
    }

    if (invoke.blocks.isNotEmpty) {
      return HostHookResultPayload(
        invocationId: invoke.invocationId,
        sessionId: invoke.sessionId,
        action: HookAction.continueAction,
        blocks: <ContentBlock>[
          TextContent(radar.promptText),
          ...invoke.blocks,
        ],
      );
    }

    return HostHookResultPayload(
      invocationId: invoke.invocationId,
      sessionId: invoke.sessionId,
      action: HookAction.continueAction,
      prompt: radar.promptText,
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
