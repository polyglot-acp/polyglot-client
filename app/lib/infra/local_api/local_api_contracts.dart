import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';

/// Structured response returned by [PolyglotLocalApiDelegate] methods and
/// translated into either HTTP+JSON REST responses or MCP tool results.
final class LocalApiResponse {
  const LocalApiResponse({
    required this.statusCode,
    required this.body,
  });

  const LocalApiResponse.ok(Map<String, Object?> payload)
    : statusCode = HttpStatus.ok,
      body = payload;

  const LocalApiResponse.created(Map<String, Object?> payload)
    : statusCode = HttpStatus.created,
      body = payload;

  factory LocalApiResponse.error(int statusCode, String message) =>
      LocalApiResponse(
        statusCode: statusCode,
        body: <String, Object?>{'ok': false, 'error': message},
      );

  final int statusCode;
  final Map<String, Object?> body;

  bool get isSuccess => statusCode >= 200 && statusCode < 300;
}

/// Service-layer bridge implemented by `PolyglotLocalApiService` so the
/// loopback server never imports Services, Session, or UI layers (ADR 0003).
abstract interface class PolyglotLocalApiDelegate {
  String get appVersion;

  Future<LocalApiResponse> listProjects({bool refreshWorktrees = false});

  Future<LocalApiResponse> addProject({
    required String path,
    String? name,
    bool createIfMissing = false,
    bool selectActive = false,
    bool pinned = false,
  });

  Future<LocalApiResponse> updateProject({
    required String idOrPath,
    String? name,
    bool clearName = false,
    bool? pinned,
  });

  Future<LocalApiResponse> removeProject({required String idOrPath});

  Future<LocalApiResponse> listWorktrees({
    required String projectIdOrPath,
    bool refresh = true,
  });

  Future<LocalApiResponse> createWorktree({
    required String projectIdOrPath,
    String? branch,
    String? worktreePath,
    String? baseRef,
    bool createBranch = true,
    bool selectActive = false,
    String? kind,
    bool createIfMissing = false,
  });

  Future<LocalApiResponse> listSessions({
    String? projectId,
    String? workspacePath,
    bool? pinned,
    int? limit,
  });

  Future<LocalApiResponse> getSession({required String sessionId});

  Future<LocalApiResponse> createSession({
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    String? modelId,
    String? thoughtLevel,
    String? modeId,
    String? initialPrompt,
    String? reasoningEffort,
    String? callerNodeId,
    String? callerSessionId,
    bool? notifyParentOnComplete,
    bool select = true,
    bool createFolderIfMissing = false,
  });

  Future<LocalApiResponse> updateSession({
    required String sessionId,
    String? title,
    bool? pinned,
    String? workspacePath,
    bool? select,
  });

  Future<LocalApiResponse> deleteSession({required String sessionId});

  Future<LocalApiResponse> readSession({
    required String sessionId,
    int? tailTurns,
    int? fromEntry,
    int? maxEntries,
    bool includeThoughts = false,
    bool includeToolOutput = false,
    bool includePlan = true,
    bool includeDiffs = false,
    int? maxCharsPerEntry,
    String scope = 'mainline',
    String? branchId,
    String? callerNodeId,
    String? callerSessionId,
  });

  Future<LocalApiResponse> searchSessions({
    required String query,
    String? projectId,
    int? limit,
    String scope = 'mainline',
    String? branchId,
  });

  Future<LocalApiResponse> readSessionDiffs({
    required String sessionId,
    bool includeContent = false,
    int? maxCharsPerDiff,
  });

  Future<LocalApiResponse> sendToSession({
    String? sessionId,
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    required String prompt,
    String? callerNodeId,
    String? callerSessionId,
    bool? notifyParentOnComplete,
    String? dispatchId,
    bool waitForTurn = false,
    int? timeoutSec,
    bool queueIfBusy = true,
    bool select = false,
  });

  /// Agent-initiated parallel side-branch fan-out (`polyglot_branch_fanout`, ADR 0007 M2).
  Future<LocalApiResponse> branchFanout({
    required String sessionId,
    required String prompt,
    required List<Map<String, Object?>> targets,
    String? anchorEntryId,
    bool? autoLand,
    String? returnPolicy,
    int fanoutDepth = 0,
    bool waitForCompletion = false,
    int? timeoutSec,
  });

  /// Side-branch explicit return to mainline (`polyglot_branch_return`, ADR 0007 M2/M3).
  Future<LocalApiResponse> branchReturn({
    required String sessionId,
    required String branchId,
    String? summary,
    bool disposeUpstream = true,
    bool switchAdopted = false,
    String? landedBy,
  });

  /// Pull-on-demand mainline delta, sibling summaries, and optional peer read (`polyglot_branch_peek`, ADR 0007 M2/M3).
  Future<LocalApiResponse> branchPeek({
    required String sessionId,
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  });

  /// Queries or toggles the global UI chain-of-thought (`ThoughtEntry`) display
  /// preference backing `polyglot_set_ui_mode` without mutating stored history.
  Future<LocalApiResponse> setChainOfThoughtVisibility({bool? visible});

  /// Returns host memory & session lifecycle telemetry for `GET /v1/health` (`ADR 0015`).
  Map<String, Object?> healthMemoryMetrics() => const <String, Object?>{};

  /// Reaps eligible idle local sessions without touching SQLite history (`ADR 0015`).
  Future<LocalApiResponse> reapIdleSessions({
    bool includeActive = false,
    bool unloadCold = true,
    bool forceEligibleNow = true,
  }) async => LocalApiResponse.error(HttpStatus.notImplemented, 'Unsupported');
}

/// Callback forwarding a Polyglot MCP tool call (`polyglot_*`) to a connected
/// remote peer node over the Relay Hub when `nodeId` is specified.
typedef RemoteMcpToolForwarder =
    Future<LocalApiResponse> Function({
      required String nodeId,
      required String toolName,
      required Map<String, Object?> args,
      String? callerSessionId,
      List<String> delegationChain,
    });

/// Callback returning online remote peer nodes and local node identity for the
/// `polyglot_list_nodes` MCP tool.
typedef RemoteNodesSummaryProvider = Map<String, Object?> Function();

/// Trusted host-verified permission context for an external MCP tool call
/// (`PLG-8` / `PLG-9`). Authored exclusively from server-side session state,
/// never from untrusted agent tool arguments.
final class ExternalMcpCallerContext {
  const ExternalMcpCallerContext({
    required this.nodeId,
    this.sessionId,
    this.providerId,
    this.bypassPermissions = false,
    this.readOnly = false,
  });

  final String nodeId;
  final String? sessionId;
  final String? providerId;
  final bool bypassPermissions;
  final bool readOnly;
}

/// Callback resolving host-verified session permission context for an external
/// MCP invocation (`PLG-9`).
typedef ExternalMcpCallerContextResolver =
    ExternalMcpCallerContext Function({
      required String callerNodeId,
      String? callerSessionId,
      String? callerBranchId,
    });

/// Callback requesting interactive host user approval for a challenged external
/// MCP tool call (`PLG-9`).
typedef ExternalMcpApprovalCallback =
    Future<bool> Function({
      required KeyringApprovalChallenge challenge,
      String? callerSessionId,
    });

/// Callback requesting interactive host user approval for a challenged
/// `polyglot_external_mcp_configure` call (`PLG-9`).
typedef ExternalMcpConfigureApprovalHandler =
    Future<bool> Function({
      required KeyringConfigureApprovalChallenge challenge,
      String? callerSessionId,
    });

/// Binding mounted onto [PolyglotLocalApiServer] to serve
/// `polyglot_external_mcp_search`, `polyglot_external_mcp_call`, and
/// `polyglot_external_mcp_configure` through the local `polyglot-keyring`
/// gateway (`PLG-9`).
final class ExternalMcpBridgeBinding {
  const ExternalMcpBridgeBinding({
    required this.getDispatcher,
    this.resolveCallerContext,
    this.onApprovalRequired,
    this.onConfigureApprovalRequired,
    this.getUnavailableMessage,
  });

  /// Returns the active [ExternalMcpGatewayDispatcher], or `null` when the
  /// local `polyglot-keyring` sidecar is unavailable.
  final ExternalMcpGatewayDispatcher? Function() getDispatcher;

  /// Optional host resolver populating verified `bypassPermissions`,
  /// `providerId`, and `readOnly` state from the calling session.
  final ExternalMcpCallerContextResolver? resolveCallerContext;

  /// Optional interactive approval callback triggered on `approval_required`.
  final ExternalMcpApprovalCallback? onApprovalRequired;

  /// Optional interactive approval callback triggered when
  /// `polyglot_external_mcp_configure` requires explicit human confirmation.
  final ExternalMcpConfigureApprovalHandler? onConfigureApprovalRequired;

  /// Optional secret-free diagnostic message when [getDispatcher] returns `null`.
  final String? Function()? getUnavailableMessage;
}
