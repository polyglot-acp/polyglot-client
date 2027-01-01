import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';

import 'local_api_contracts.dart';

/// Stateless local MCP tool executor shared between the loopback Streamable
/// HTTP MCP protocol handler and inbound cross-device `node.mcp.call` relay
/// dispatches (`RelayHostHandler`).
final class LocalApiMcpExecutor {
  const LocalApiMcpExecutor._();

  /// Dispatches a local built-in `polyglot_*` MCP tool invocation against
  /// [delegate] (and optional [externalMcpBridge] for `polyglot_external_mcp_*`).
  /// Returns `null` when [toolName] is not a built-in local tool.
  static Future<LocalApiResponse?> execute({
    required PolyglotLocalApiDelegate delegate,
    required String toolName,
    required Map<String, Object?> args,
    String? callerNodeId,
    String? callerSessionId,
    String? callerBranchId,
    ExternalMcpBridgeBinding? externalMcpBridge,
  }) async {
    final externalResp = await _executeExternalMcpTool(
      bridge: externalMcpBridge,
      toolName: toolName,
      args: args,
      callerNodeId: callerNodeId,
      callerSessionId: callerSessionId,
      callerBranchId: callerBranchId,
    );
    if (externalResp != null) return externalResp;

    final projectResp = await _executeProjectTool(delegate, toolName, args);
    if (projectResp != null) return projectResp;

    final sessionResp = await _executeSessionTool(
      delegate: delegate,
      toolName: toolName,
      args: args,
      callerNodeId: callerNodeId,
      callerSessionId: callerSessionId,
    );
    if (sessionResp != null) return sessionResp;

    final branchResp = await _executeBranchTool(
      delegate: delegate,
      toolName: toolName,
      args: args,
      callerSessionId: callerSessionId,
      callerBranchId: callerBranchId,
    );
    if (branchResp != null) return branchResp;

    if (toolName == 'polyglot_set_ui_mode') {
      return _executeSetUiModeTool(delegate: delegate, args: args);
    }

    return null;
  }

  static Future<LocalApiResponse?> _executeExternalMcpTool({
    required ExternalMcpBridgeBinding? bridge,
    required String toolName,
    required Map<String, Object?> args,
    String? callerNodeId,
    String? callerSessionId,
    String? callerBranchId,
  }) async {
    if (toolName != kToolExternalMcpSearch &&
        toolName != kToolExternalMcpCall &&
        toolName != kToolExternalMcpConfigure) {
      return null;
    }
    if (bridge == null) return null;

    final dispatcher = bridge.getDispatcher();
    if (dispatcher == null) {
      final detail =
          bridge.getUnavailableMessage?.call()?.trim() ??
          'Local polyglot-keyring gateway is unavailable.';
      return LocalApiResponse(
        statusCode: HttpStatus.serviceUnavailable,
        body: <String, Object?>{
          'ok': false,
          'code': 'vault_unavailable',
          'error': detail,
        },
      );
    }

    final effectiveNodeId =
        (callerNodeId != null && callerNodeId.trim().isNotEmpty)
        ? callerNodeId.trim()
        : 'local';
    final caller =
        bridge.resolveCallerContext?.call(
          callerNodeId: effectiveNodeId,
          callerSessionId: callerSessionId,
          callerBranchId: callerBranchId,
        ) ??
        ExternalMcpCallerContext(
          nodeId: effectiveNodeId,
          sessionId: callerSessionId,
          bypassPermissions: false,
          readOnly: callerBranchId != null && callerBranchId.trim().isNotEmpty,
        );

    final ExternalMcpDispatchResult result;
    if (toolName == kToolExternalMcpSearch) {
      result = await dispatcher.handleSearch(
        callerNodeId: caller.nodeId,
        callerSessionId: caller.sessionId,
        callerProviderId: caller.providerId,
        callerBypassPermissions: caller.bypassPermissions,
        callerReadOnly: caller.readOnly,
        args: args,
      );
    } else if (toolName == kToolExternalMcpCall) {
      result = await dispatcher.handleCall(
        callerNodeId: caller.nodeId,
        callerSessionId: caller.sessionId,
        callerProviderId: caller.providerId,
        callerBypassPermissions: caller.bypassPermissions,
        callerReadOnly: caller.readOnly,
        args: args,
        requestApproval: bridge.onApprovalRequired != null
            ? (challenge) => bridge.onApprovalRequired!(
                challenge: challenge,
                callerSessionId: caller.sessionId,
              )
            : null,
      );
    } else {
      result = await dispatcher.handleConfigure(
        callerNodeId: caller.nodeId,
        callerSessionId: caller.sessionId,
        callerProviderId: caller.providerId,
        callerBypassPermissions: caller.bypassPermissions,
        callerReadOnly: caller.readOnly,
        args: args,
        requestConfigureApproval: bridge.onConfigureApprovalRequired != null
            ? (challenge) => bridge.onConfigureApprovalRequired!(
                challenge: challenge,
                callerSessionId: caller.sessionId,
              )
            : null,
      );
    }
    return LocalApiResponse(statusCode: result.statusCode, body: result.body);
  }

  static Future<LocalApiResponse?> _executeProjectTool(
    PolyglotLocalApiDelegate delegate,
    String toolName,
    Map<String, Object?> args,
  ) {
    return switch (toolName) {
      'polyglot_list_projects' || 'polyglot_list_folders' =>
        delegate.listProjects(refreshWorktrees: args['refresh'] == true),
      'polyglot_add_project' || 'polyglot_add_folder' =>
        _addProject(delegate, args),
      'polyglot_update_project' || 'polyglot_update_folder' =>
        _updateProject(delegate, args),
      'polyglot_remove_project' || 'polyglot_remove_folder' =>
        _removeProject(delegate, args),
      'polyglot_list_worktrees' => _listWorktrees(delegate, args),
      'polyglot_create_worktree' => _createWorktree(delegate, args),
      _ => Future<LocalApiResponse?>.value(null),
    };
  }

  static Future<LocalApiResponse> _addProject(
    PolyglotLocalApiDelegate delegate,
    Map<String, Object?> args,
  ) async {
    final path = args['rootPath'] ?? args['path'];
    if (path is! String || path.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "path".',
      );
    }
    return delegate.addProject(
      path: path,
      name: _optionalString(args, 'name'),
      createIfMissing: args['createIfMissing'] == true,
      selectActive: args['selectActive'] == true,
      pinned: args['pinned'] == true,
    );
  }

  static Future<LocalApiResponse> _updateProject(
    PolyglotLocalApiDelegate delegate,
    Map<String, Object?> args,
  ) async {
    final idOrPath = args['id'] ?? args['projectId'] ?? args['path'];
    if (idOrPath is! String || idOrPath.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "id" (or "path").',
      );
    }
    final hasName = args.containsKey('name');
    final rawName = args['name'];
    final isBlankName =
        rawName == null || (rawName is String && rawName.trim().isEmpty);
    return delegate.updateProject(
      idOrPath: idOrPath,
      name: rawName is String ? rawName : null,
      clearName: hasName && isBlankName,
      pinned: _optionalBool(args, 'pinned'),
    );
  }

  static Future<LocalApiResponse> _removeProject(
    PolyglotLocalApiDelegate delegate,
    Map<String, Object?> args,
  ) async {
    final idOrPath = args['id'] ?? args['projectId'] ?? args['path'];
    if (idOrPath is! String || idOrPath.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "id" (or "path").',
      );
    }
    return delegate.removeProject(idOrPath: idOrPath);
  }

  static Future<LocalApiResponse> _listWorktrees(
    PolyglotLocalApiDelegate delegate,
    Map<String, Object?> args,
  ) async {
    final projectIdOrPath = args['projectId'] ?? args['id'] ?? args['path'];
    if (projectIdOrPath is! String || projectIdOrPath.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "projectId" (or "path").',
      );
    }
    return delegate.listWorktrees(
      projectIdOrPath: projectIdOrPath,
      refresh: _optionalBool(args, 'refresh') ?? true,
    );
  }

  static Future<LocalApiResponse> _createWorktree(
    PolyglotLocalApiDelegate delegate,
    Map<String, Object?> args,
  ) async {
    final projectIdOrPath = args['projectId'] ?? args['id'];
    if (projectIdOrPath is! String || projectIdOrPath.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "projectId".',
      );
    }
    return delegate.createWorktree(
      projectIdOrPath: projectIdOrPath,
      branch: _optionalString(args, 'branch'),
      worktreePath: _optionalString(args, 'path'),
      baseRef: _optionalString(args, 'baseRef'),
      createBranch: _optionalBool(args, 'createBranch') ?? true,
      selectActive: args['selectActive'] == true,
      kind: _optionalString(args, 'kind'),
      createIfMissing: args['createIfMissing'] == true,
    );
  }

  static Future<LocalApiResponse?> _executeSessionTool({
    required PolyglotLocalApiDelegate delegate,
    required String toolName,
    required Map<String, Object?> args,
    String? callerNodeId,
    String? callerSessionId,
  }) {
    return switch (toolName) {
      'polyglot_list_sessions' => _listSessions(delegate, args),
      'polyglot_create_session' => _createSession(
        delegate: delegate,
        args: args,
        callerNodeId: callerNodeId,
        callerSessionId: callerSessionId,
      ),
      'polyglot_update_session' => _updateSession(delegate, args),
      'polyglot_delete_session' => _deleteSession(delegate, args),
      'polyglot_read_session' => _readSession(
        delegate,
        args,
        callerNodeId: callerNodeId,
        callerSessionId: callerSessionId,
      ),
      'polyglot_search_sessions' => _searchSessions(delegate, args),
      'polyglot_read_session_diffs' => _readSessionDiffs(delegate, args),
      'polyglot_send_to_session' => _sendToSession(
        delegate: delegate,
        args: args,
        callerNodeId: callerNodeId,
        callerSessionId: callerSessionId,
      ),
      _ => Future<LocalApiResponse?>.value(null),
    };
  }

  static Future<LocalApiResponse> _listSessions(
    PolyglotLocalApiDelegate delegate,
    Map<String, Object?> args,
  ) {
    final rawWs = args['workspacePath'] ?? args['folderPath'];
    return delegate.listSessions(
      projectId: _optionalString(args, 'projectId'),
      workspacePath: rawWs is String ? rawWs : null,
      pinned: _optionalBool(args, 'pinned'),
      limit: _optionalInt(args, 'limit'),
    );
  }

  static Future<LocalApiResponse> _createSession({
    required PolyglotLocalApiDelegate delegate,
    required Map<String, Object?> args,
    String? callerNodeId,
    String? callerSessionId,
  }) {
    final rawWs = args['workspacePath'] ?? args['folderPath'];
    return delegate.createSession(
      projectId: _optionalString(args, 'projectId'),
      workspacePath: rawWs is String ? rawWs : null,
      agentId: _optionalString(args, 'agentId'),
      title: _optionalString(args, 'title'),
      modelId: _optionalString(args, 'modelId'),
      thoughtLevel: _optionalString(args, 'thoughtLevel'),
      modeId: _optionalString(args, 'modeId'),
      initialPrompt: _optionalString(args, 'initialPrompt'),
      reasoningEffort: _optionalString(args, 'reasoningEffort'),
      callerNodeId: callerNodeId,
      callerSessionId: callerSessionId,
      notifyParentOnComplete: _optionalBool(args, 'notifyParentOnComplete'),
      select: _optionalBool(args, 'select') ?? true,
      createFolderIfMissing: args['createFolderIfMissing'] == true,
    );
  }

  static Future<LocalApiResponse> _updateSession(
    PolyglotLocalApiDelegate delegate,
    Map<String, Object?> args,
  ) async {
    final sessionId = args['id'];
    if (sessionId is! String || sessionId.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "id".',
      );
    }
    final rawWs = args['workspacePath'] ?? args['folderPath'];
    return delegate.updateSession(
      sessionId: sessionId,
      title: _optionalString(args, 'title'),
      pinned: _optionalBool(args, 'pinned'),
      workspacePath: rawWs is String ? rawWs : null,
      select: _optionalBool(args, 'select'),
    );
  }

  static Future<LocalApiResponse> _deleteSession(
    PolyglotLocalApiDelegate delegate,
    Map<String, Object?> args,
  ) async {
    final sessionId = args['id'];
    if (sessionId is! String || sessionId.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "id".',
      );
    }
    return delegate.deleteSession(sessionId: sessionId);
  }

  static Future<LocalApiResponse> _readSession(
    PolyglotLocalApiDelegate delegate,
    Map<String, Object?> args, {
    String? callerNodeId,
    String? callerSessionId,
  }) async {
    final sessionId = args['id'] ?? args['sessionId'];
    if (sessionId is! String || sessionId.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "id" (or "sessionId").',
      );
    }
    return delegate.readSession(
      sessionId: sessionId,
      tailTurns: _optionalInt(args, 'tailTurns'),
      fromEntry: _optionalInt(args, 'fromEntry'),
      maxEntries: _optionalInt(args, 'maxEntries'),
      includeThoughts: args['includeThoughts'] == true,
      includeToolOutput: args['includeToolOutput'] == true,
      includePlan: _optionalBool(args, 'includePlan') ?? true,
      includeDiffs: args['includeDiffs'] == true,
      maxCharsPerEntry: _optionalInt(args, 'maxCharsPerEntry'),
      scope: _optionalString(args, 'scope') ?? 'mainline',
      branchId: _optionalString(args, 'branchId'),
      callerNodeId: callerNodeId,
      callerSessionId: callerSessionId,
    );
  }

  static Future<LocalApiResponse> _searchSessions(
    PolyglotLocalApiDelegate delegate,
    Map<String, Object?> args,
  ) async {
    final query = args['query'] ?? args['q'];
    if (query is! String || query.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "query".',
      );
    }
    return delegate.searchSessions(
      query: query,
      projectId: _optionalString(args, 'projectId'),
      limit: _optionalInt(args, 'limit'),
      scope: _optionalString(args, 'scope') ?? 'mainline',
      branchId: _optionalString(args, 'branchId'),
    );
  }

  static Future<LocalApiResponse> _readSessionDiffs(
    PolyglotLocalApiDelegate delegate,
    Map<String, Object?> args,
  ) async {
    final sessionId = args['id'] ?? args['sessionId'];
    if (sessionId is! String || sessionId.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "id" (or "sessionId").',
      );
    }
    return delegate.readSessionDiffs(
      sessionId: sessionId,
      includeContent: args['includeContent'] == true,
      maxCharsPerDiff: _optionalInt(args, 'maxCharsPerDiff'),
    );
  }

  static Future<LocalApiResponse> _sendToSession({
    required PolyglotLocalApiDelegate delegate,
    required Map<String, Object?> args,
    String? callerNodeId,
    String? callerSessionId,
  }) async {
    final prompt = args['prompt'] ?? args['message'] ?? args['text'];
    if (prompt is! String || prompt.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required non-empty string argument "prompt".',
      );
    }
    final rawSessionId = args['sessionId'] ?? args['id'];
    final rawWs = args['workspacePath'] ?? args['folderPath'];
    return delegate.sendToSession(
      sessionId: _nonEmptyTrimmed(rawSessionId),
      projectId: _optionalString(args, 'projectId'),
      workspacePath: rawWs is String ? rawWs : null,
      agentId: _optionalString(args, 'agentId'),
      title: _optionalString(args, 'title'),
      prompt: prompt,
      callerNodeId: callerNodeId,
      callerSessionId: callerSessionId,
      notifyParentOnComplete: _optionalBool(args, 'notifyParentOnComplete'),
      dispatchId: _optionalString(args, 'dispatchId'),
      waitForTurn: args['waitForTurn'] == true,
      timeoutSec: _optionalInt(args, 'timeoutSec'),
      queueIfBusy: _optionalBool(args, 'queueIfBusy') ?? true,
      select: args['select'] == true,
    );
  }

  static Future<LocalApiResponse?> _executeBranchTool({
    required PolyglotLocalApiDelegate delegate,
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    String? callerBranchId,
  }) {
    return switch (toolName) {
      'polyglot_branch_fanout' => _branchFanout(
        delegate: delegate,
        args: args,
        callerSessionId: callerSessionId,
        callerBranchId: callerBranchId,
      ),
      'polyglot_branch_return' => _branchReturn(
        delegate: delegate,
        args: args,
        callerSessionId: callerSessionId,
        callerBranchId: callerBranchId,
      ),
      'polyglot_branch_peek' => _branchPeek(
        delegate: delegate,
        args: args,
        callerSessionId: callerSessionId,
        callerBranchId: callerBranchId,
      ),
      _ => Future<LocalApiResponse?>.value(null),
    };
  }

  static Future<LocalApiResponse> _branchFanout({
    required PolyglotLocalApiDelegate delegate,
    required Map<String, Object?> args,
    String? callerSessionId,
    String? callerBranchId,
  }) async {
    if (callerBranchId != null && callerBranchId.trim().isNotEmpty) {
      return LocalApiResponse.error(
        HttpStatus.conflict,
        'max_fanout_depth_exceeded: side branches cannot invoke polyglot_branch_fanout (max_fanout_depth = 1).',
      );
    }
    final rawSid = args['sessionId'] ?? args['id'] ?? callerSessionId;
    final prompt = args['prompt'] ?? args['message'];
    final rawTargets = args['targets'];
    if (rawSid is! String || rawSid.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "sessionId".',
      );
    }
    if (prompt is! String || prompt.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required non-empty string argument "prompt".',
      );
    }
    if (rawTargets is! List || rawTargets.isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required non-empty array argument "targets".',
      );
    }
    return delegate.branchFanout(
      sessionId: rawSid.trim(),
      prompt: prompt,
      targets: _parseFanoutTargets(rawTargets),
      anchorEntryId: _optionalString(args, 'anchorEntryId'),
      autoLand: _optionalBool(args, 'autoLand'),
      returnPolicy: _optionalString(args, 'returnPolicy'),
      fanoutDepth: _optionalInt(args, 'fanoutDepth') ?? 0,
      waitForCompletion: args['waitForCompletion'] == true,
      timeoutSec: _optionalInt(args, 'timeoutSec'),
    );
  }

  static List<Map<String, Object?>> _parseFanoutTargets(List<Object?> raw) {
    final parsed = <Map<String, Object?>>[];
    for (final item in raw) {
      if (item is String && item.trim().isNotEmpty) {
        parsed.add(<String, Object?>{'agentProfileId': item.trim()});
      } else if (item is Map<Object?, Object?>) {
        parsed.add(item.map((k, v) => MapEntry(k.toString(), v)));
      }
    }
    return parsed;
  }

  static Future<LocalApiResponse> _branchReturn({
    required PolyglotLocalApiDelegate delegate,
    required Map<String, Object?> args,
    String? callerSessionId,
    String? callerBranchId,
  }) async {
    final rawSid = args['sessionId'] ?? args['id'] ?? callerSessionId;
    final resolvedBid =
        _nonEmptyTrimmed(args['branchId']) ??
        _nonEmptyTrimmed(callerBranchId);
    if (rawSid is! String || rawSid.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "sessionId".',
      );
    }
    if (resolvedBid == null) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "branchId" (omit only when calling from a branch-scoped MCP URL).',
      );
    }
    return delegate.branchReturn(
      sessionId: rawSid.trim(),
      branchId: resolvedBid,
      summary:
          _optionalString(args, 'summary') ?? _optionalString(args, 'message'),
      disposeUpstream: _optionalBool(args, 'disposeUpstream') ?? true,
      switchAdopted: args['switchAdopted'] == true,
      landedBy: 'agent',
    );
  }

  static Future<LocalApiResponse> _branchPeek({
    required PolyglotLocalApiDelegate delegate,
    required Map<String, Object?> args,
    String? callerSessionId,
    String? callerBranchId,
  }) async {
    final rawSid = args['sessionId'] ?? args['id'] ?? callerSessionId;
    if (rawSid is! String || rawSid.trim().isEmpty) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Missing required string argument "sessionId".',
      );
    }
    final resolvedPeekBid =
        _nonEmptyTrimmed(args['branchId']) ??
        _nonEmptyTrimmed(callerBranchId);
    return delegate.branchPeek(
      sessionId: rawSid.trim(),
      branchId: resolvedPeekBid,
      sinceEntryId: _optionalString(args, 'sinceEntryId'),
      includeSiblingSummaries:
          _optionalBool(args, 'includeSiblingSummaries') ?? true,
      readBranchId: _optionalString(args, 'readBranchId'),
    );
  }

  /// Handles `polyglot_set_ui_mode` MCP invocations by mapping `"room"`/`"studio"`
  /// onto Desktop's global chain-of-thought visibility toggle while preserving
  /// Mobile's canonical wire response fields.
  static Future<LocalApiResponse> _executeSetUiModeTool({
    required PolyglotLocalApiDelegate delegate,
    required Map<String, Object?> args,
  }) async {
    final rawForce = args['force'];
    if (rawForce != null && rawForce is! bool) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Argument "force" must be a boolean when provided.',
      );
    }
    final parsedMode = _parseUiModeTargetVisible(args['mode']);
    if (parsedMode.error != null) return parsedMode.error!;

    final targetVisible = parsedMode.visible;
    final rawResp = await delegate.setChainOfThoughtVisibility(
      visible: targetVisible,
    );
    if (!rawResp.isSuccess) return rawResp;

    final currentVisible =
        _optionalBool(rawResp.body, 'showChainOfThought') ??
        (targetVisible ?? true);
    final previousVisible =
        _optionalBool(rawResp.body, 'previous') ?? currentVisible;
    final currentMode = currentVisible ? 'studio' : 'room';
    final previousMode = previousVisible ? 'studio' : 'room';
    final changed =
        _optionalBool(rawResp.body, 'changed') ??
        (currentVisible != previousVisible);
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'mode': currentMode,
      'currentMode': currentMode,
      'previousMode': previousMode,
      'applied': targetVisible != null,
      'changed': changed,
      'visible': currentVisible,
      'showChainOfThought': currentVisible,
      'previousShowChainOfThought': previousVisible,
      if (rawForce == true) 'forced': true,
    });
  }

  static ({bool? visible, LocalApiResponse? error}) _parseUiModeTargetVisible(
    Object? rawMode,
  ) {
    if (rawMode == null) return (visible: null, error: null);
    if (rawMode is! String) {
      return (
        visible: null,
        error: LocalApiResponse.error(
          HttpStatus.badRequest,
          'Argument "mode" must be "room" or "studio" when provided.',
        ),
      );
    }
    final normalized = rawMode.trim().toLowerCase();
    if (normalized == 'room') return (visible: false, error: null);
    if (normalized == 'studio') return (visible: true, error: null);
    return (
      visible: null,
      error: LocalApiResponse.error(
        HttpStatus.badRequest,
        'Argument "mode" must be "room" or "studio" when provided.',
      ),
    );
  }

  static String? _optionalString(Map<String, Object?> map, String key) {
    final value = map[key];
    return value is String ? value : null;
  }

  static bool? _optionalBool(Map<String, Object?> map, String key) {
    final value = map[key];
    return value is bool ? value : null;
  }

  static int? _optionalInt(Map<String, Object?> map, String key) {
    final value = map[key];
    return value is num ? value.toInt() : null;
  }

  static String? _nonEmptyTrimmed(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
