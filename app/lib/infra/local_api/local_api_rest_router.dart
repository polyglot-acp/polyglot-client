import 'dart:convert';
import 'dart:io';

import 'local_api_contracts.dart';

/// HTTP+JSON REST router for `/v1/*` endpoints served by
/// `PolyglotLocalApiServer` (projects, worktrees, sessions, search, diffs,
/// idle-session reaping, and legacy `/v1/folders` aliases).
final class LocalApiRestRouter {
  const LocalApiRestRouter({required this.delegate});

  final PolyglotLocalApiDelegate delegate;

  /// Dispatches an authenticated `/v1/*` HTTP request.
  ///
  /// [restSegments] is the path segment slice immediately following `v1`.
  Future<void> handleRequest(
    HttpRequest request,
    List<String> restSegments,
  ) async {
    final resource = restSegments.first;
    final method = request.method.toUpperCase();

    if (resource == 'health' && restSegments.length == 1) {
      await _handleHealth(request, method);
      return;
    }

    if (resource == 'projects' || resource == 'folders') {
      final handled = await _handleProjectsResource(
        request,
        restSegments,
        method,
      );
      if (handled) return;
    }

    if (resource == 'sessions') {
      final handled = await _handleSessionsResource(
        request,
        restSegments,
        method,
      );
      if (handled) return;
    }

    await _writeJson(
      request.response,
      <String, Object?>{
        'ok': false,
        'error': 'Unknown route: ${request.uri.path}',
      },
      statusCode: HttpStatus.notFound,
    );
  }

  Future<void> _handleHealth(HttpRequest request, String method) async {
    if (method != 'GET') {
      await _writeMethodNotAllowed(request.response);
      return;
    }
    await _writeJson(request.response, <String, Object?>{
      'ok': true,
      'app': 'polyglot',
      'version': delegate.appVersion,
      'pid': pid,
      'memory': <String, Object?>{
        'rssBytes': ProcessInfo.currentRss,
        ...delegate.healthMemoryMetrics(),
      },
      'endpoints': const <String, String>{
        'rest': '/v1',
        'projects': '/v1/projects',
        'sessions': '/v1/sessions',
        'reapIdle': '/v1/sessions/reap-idle',
        'mcp': '/mcp',
      },
    });
  }

  Future<bool> _handleProjectsResource(
    HttpRequest request,
    List<String> restSegments,
    String method,
  ) async {
    if (restSegments.length == 1) {
      await _handleProjectsCollection(request, method);
      return true;
    }

    if (restSegments.length == 2 && restSegments[1] == 'search') {
      await _handleSessionSearch(request, method);
      return true;
    }

    if (restSegments.length == 2) {
      await _handleProjectById(
        request,
        Uri.decodeComponent(restSegments[1]),
        method,
      );
      return true;
    }

    if (restSegments.length == 3) {
      final id = Uri.decodeComponent(restSegments[1]);
      final sub = restSegments[2];
      if (sub == 'worktrees' || sub == 'workspaces') {
        await _handleProjectWorktrees(request, id, method);
        return true;
      }
      if (sub == 'transcript') {
        await _handleSessionTranscript(request, id, method);
        return true;
      }
      if (sub == 'diffs') {
        await _handleSessionDiffs(request, id, method);
        return true;
      }
    }

    return false;
  }

  Future<void> _handleProjectsCollection(
    HttpRequest request,
    String method,
  ) async {
    if (method == 'GET') {
      final refresh =
          request.uri.queryParameters['refresh']?.toLowerCase() == 'true';
      final resp = await delegate.listProjects(refreshWorktrees: refresh);
      await _writeApiResponse(request.response, resp);
      return;
    }
    if (method != 'POST') {
      await _writeMethodNotAllowed(request.response);
      return;
    }
    final body = await _readOptionalJsonBody(request);
    if (body == null) {
      await _writeBadRequest(request.response, 'Expected JSON object body');
      return;
    }
    final path = body['rootPath'] ?? body['path'];
    if (path is! String || path.trim().isEmpty) {
      await _writeBadRequest(
        request.response,
        'Missing required string field "path" (or "rootPath")',
      );
      return;
    }
    final resp = await delegate.addProject(
      path: path,
      name: _optionalString(body, 'name'),
      createIfMissing: body['createIfMissing'] == true,
      selectActive: body['selectActive'] == true,
      pinned: body['pinned'] == true,
    );
    await _writeApiResponse(request.response, resp);
  }

  Future<void> _handleProjectById(
    HttpRequest request,
    String id,
    String method,
  ) async {
    if (method == 'PATCH') {
      final body = await _readOptionalJsonBody(request);
      if (body == null) {
        await _writeBadRequest(request.response, 'Expected JSON object body');
        return;
      }
      final hasNameKey = body.containsKey('name');
      final rawName = body['name'];
      final isBlankName =
          rawName == null || (rawName is String && rawName.trim().isEmpty);
      final resp = await delegate.updateProject(
        idOrPath: id,
        name: rawName is String ? rawName : null,
        clearName: hasNameKey && isBlankName,
        pinned: _optionalBool(body, 'pinned'),
      );
      await _writeApiResponse(request.response, resp);
      return;
    }
    if (method == 'DELETE') {
      final resp = await delegate.removeProject(idOrPath: id);
      await _writeApiResponse(request.response, resp);
      return;
    }
    await _writeMethodNotAllowed(request.response);
  }

  Future<void> _handleProjectWorktrees(
    HttpRequest request,
    String projectId,
    String method,
  ) async {
    if (method == 'GET') {
      final refresh =
          request.uri.queryParameters['refresh']?.toLowerCase() != 'false';
      final resp = await delegate.listWorktrees(
        projectIdOrPath: projectId,
        refresh: refresh,
      );
      await _writeApiResponse(request.response, resp);
      return;
    }
    if (method != 'POST') {
      await _writeMethodNotAllowed(request.response);
      return;
    }
    final body = await _readOptionalJsonBody(request);
    if (body == null) {
      await _writeBadRequest(request.response, 'Expected JSON object body');
      return;
    }
    final resp = await delegate.createWorktree(
      projectIdOrPath: projectId,
      branch: _optionalString(body, 'branch'),
      worktreePath: _optionalString(body, 'path'),
      baseRef: _optionalString(body, 'baseRef'),
      createBranch: _optionalBool(body, 'createBranch') ?? true,
      selectActive: body['selectActive'] == true,
      kind: _optionalString(body, 'kind'),
      createIfMissing: body['createIfMissing'] == true,
    );
    await _writeApiResponse(request.response, resp);
  }

  Future<bool> _handleSessionsResource(
    HttpRequest request,
    List<String> restSegments,
    String method,
  ) async {
    if (restSegments.length == 1) {
      await _handleSessionsCollection(request, method);
      return true;
    }

    if (restSegments.length == 2 && restSegments[1] == 'search') {
      await _handleSessionSearch(request, method);
      return true;
    }

    if (restSegments.length == 2 && restSegments[1] == 'reap-idle') {
      await _handleReapIdleSessions(request, method);
      return true;
    }

    if (restSegments.length == 2) {
      await _handleSessionById(
        request,
        Uri.decodeComponent(restSegments[1]),
        method,
      );
      return true;
    }

    if (restSegments.length == 3) {
      final sessionId = Uri.decodeComponent(restSegments[1]);
      final sub = restSegments[2];
      if (sub == 'transcript') {
        await _handleSessionTranscript(request, sessionId, method);
        return true;
      }
      if (sub == 'diffs') {
        await _handleSessionDiffs(request, sessionId, method);
        return true;
      }
      if (sub == 'messages') {
        await _handleSessionMessages(request, sessionId, method);
        return true;
      }
    }

    return false;
  }

  Future<void> _handleSessionsCollection(
    HttpRequest request,
    String method,
  ) async {
    if (method == 'GET') {
      final qp = request.uri.queryParameters;
      final resp = await delegate.listSessions(
        projectId: qp['projectId'],
        workspacePath: qp['workspacePath'] ?? qp['folderPath'],
        pinned: _parseOptionalBoolQuery(qp['pinned']),
        limit: _optionalIntQuery(qp, 'limit'),
      );
      await _writeApiResponse(request.response, resp);
      return;
    }
    if (method != 'POST') {
      await _writeMethodNotAllowed(request.response);
      return;
    }
    final body = await _readOptionalJsonBody(request);
    if (body == null) {
      await _writeBadRequest(request.response, 'Expected JSON object body');
      return;
    }
    final rawWs = body['workspacePath'] ?? body['folderPath'];
    final headerSessionId =
        request.headers.value('x-polyglot-session-id')?.trim();
    final resp = await delegate.createSession(
      projectId: _optionalString(body, 'projectId'),
      workspacePath: rawWs is String ? rawWs : null,
      agentId: _optionalString(body, 'agentId'),
      title: _optionalString(body, 'title'),
      modelId: _optionalString(body, 'modelId'),
      thoughtLevel: _optionalString(body, 'thoughtLevel'),
      modeId: _optionalString(body, 'modeId'),
      initialPrompt: _optionalString(body, 'initialPrompt'),
      reasoningEffort: _optionalString(body, 'reasoningEffort'),
      callerSessionId: _nonEmptyOrNull(headerSessionId),
      select: _optionalBool(body, 'select') ?? true,
      createFolderIfMissing: body['createFolderIfMissing'] == true,
    );
    await _writeApiResponse(request.response, resp);
  }

  Future<void> _handleSessionSearch(HttpRequest request, String method) async {
    if (method != 'GET') {
      await _writeMethodNotAllowed(request.response);
      return;
    }
    final qp = request.uri.queryParameters;
    final query = (qp['q'] ?? qp['query'] ?? '').trim();
    if (query.isEmpty) {
      await _writeBadRequest(
        request.response,
        'Missing required query parameter "q" (or "query").',
      );
      return;
    }
    final resp = await delegate.searchSessions(
      query: query,
      projectId: qp['projectId'],
      limit: _optionalIntQuery(qp, 'limit'),
      scope: qp['scope'] ?? 'mainline',
      branchId: qp['branchId'],
    );
    await _writeApiResponse(request.response, resp);
  }

  Future<void> _handleReapIdleSessions(
    HttpRequest request,
    String method,
  ) async {
    if (method != 'POST') {
      await _writeMethodNotAllowed(request.response);
      return;
    }
    final body = await _readOptionalJsonBody(request);
    if (body == null) {
      await _writeBadRequest(request.response, 'Expected JSON object body');
      return;
    }
    final resp = await delegate.reapIdleSessions(
      includeActive: body['includeActive'] == true,
      unloadCold: body['unloadCold'] != false,
      forceEligibleNow: body['forceEligibleNow'] != false,
    );
    await _writeApiResponse(request.response, resp);
  }

  Future<void> _handleSessionById(
    HttpRequest request,
    String sessionId,
    String method,
  ) async {
    if (method == 'GET') {
      final resp = await delegate.getSession(sessionId: sessionId);
      await _writeApiResponse(request.response, resp);
      return;
    }
    if (method == 'PATCH') {
      final body = await _readOptionalJsonBody(request);
      if (body == null) {
        await _writeBadRequest(request.response, 'Expected JSON object body');
        return;
      }
      final rawWs = body['workspacePath'] ?? body['folderPath'];
      final resp = await delegate.updateSession(
        sessionId: sessionId,
        title: _optionalString(body, 'title'),
        pinned: _optionalBool(body, 'pinned'),
        workspacePath: rawWs is String ? rawWs : null,
        select: _optionalBool(body, 'select'),
      );
      await _writeApiResponse(request.response, resp);
      return;
    }
    if (method == 'DELETE') {
      final resp = await delegate.deleteSession(sessionId: sessionId);
      await _writeApiResponse(request.response, resp);
      return;
    }
    await _writeMethodNotAllowed(request.response);
  }

  Future<void> _handleSessionTranscript(
    HttpRequest request,
    String sessionId,
    String method,
  ) async {
    if (method != 'GET') {
      await _writeMethodNotAllowed(request.response);
      return;
    }
    final qp = request.uri.queryParameters;
    final resp = await delegate.readSession(
      sessionId: sessionId,
      tailTurns: _optionalIntQuery(qp, 'tailTurns'),
      fromEntry: _optionalIntQuery(qp, 'fromEntry'),
      maxEntries: _optionalIntQuery(qp, 'maxEntries'),
      includeThoughts: qp['includeThoughts']?.toLowerCase() == 'true',
      includeToolOutput: qp['includeToolOutput']?.toLowerCase() == 'true',
      includePlan: qp['includePlan']?.toLowerCase() != 'false',
      includeDiffs: qp['includeDiffs']?.toLowerCase() == 'true',
      maxCharsPerEntry: _optionalIntQuery(qp, 'maxCharsPerEntry'),
      scope: qp['scope'] ?? 'mainline',
      branchId: qp['branchId'],
    );
    await _writeApiResponse(request.response, resp);
  }

  Future<void> _handleSessionDiffs(
    HttpRequest request,
    String sessionId,
    String method,
  ) async {
    if (method != 'GET') {
      await _writeMethodNotAllowed(request.response);
      return;
    }
    final qp = request.uri.queryParameters;
    final resp = await delegate.readSessionDiffs(
      sessionId: sessionId,
      includeContent: qp['includeContent']?.toLowerCase() == 'true',
      maxCharsPerDiff: _optionalIntQuery(qp, 'maxCharsPerDiff'),
    );
    await _writeApiResponse(request.response, resp);
  }

  Future<void> _handleSessionMessages(
    HttpRequest request,
    String sessionId,
    String method,
  ) async {
    if (method != 'POST') {
      await _writeMethodNotAllowed(request.response);
      return;
    }
    final body = await _readOptionalJsonBody(request);
    if (body == null) {
      await _writeBadRequest(request.response, 'Expected JSON object body');
      return;
    }
    final prompt = body['prompt'] ?? body['message'] ?? body['text'];
    if (prompt is! String || prompt.trim().isEmpty) {
      await _writeBadRequest(
        request.response,
        'Missing required non-empty string field "prompt".',
      );
      return;
    }
    final rawFrom =
        body['fromSessionId'] ??
        body['callerSessionId'] ??
        request.headers.value('x-polyglot-session-id');
    final rawTimeout = body['timeoutSec'];
    final resp = await delegate.sendToSession(
      sessionId: sessionId,
      prompt: prompt,
      callerSessionId: rawFrom is String ? _nonEmptyOrNull(rawFrom.trim()) : null,
      waitForTurn: body['waitForTurn'] == true,
      timeoutSec: rawTimeout is num ? rawTimeout.toInt() : null,
      queueIfBusy: _optionalBool(body, 'queueIfBusy') ?? true,
      select: body['select'] == true,
    );
    await _writeApiResponse(request.response, resp);
  }

  Future<Map<String, Object?>?> _readOptionalJsonBody(
    HttpRequest request,
  ) async {
    final raw = await utf8.decoder.bind(request).join();
    if (raw.trim().isEmpty) return const <String, Object?>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) return null;
      return decoded.cast<String, Object?>();
    } on FormatException {
      return null;
    }
  }

  Future<void> _writeApiResponse(
    HttpResponse response,
    LocalApiResponse apiResponse,
  ) => _writeJson(
    response,
    apiResponse.body,
    statusCode: apiResponse.statusCode,
  );

  Future<void> _writeBadRequest(HttpResponse response, String message) =>
      _writeJson(
        response,
        <String, Object?>{'ok': false, 'error': message},
        statusCode: HttpStatus.badRequest,
      );

  Future<void> _writeMethodNotAllowed(HttpResponse response) => _writeJson(
    response,
    const <String, Object?>{'ok': false, 'error': 'Method not allowed'},
    statusCode: HttpStatus.methodNotAllowed,
  );

  Future<void> _writeJson(
    HttpResponse response,
    Map<String, Object?> payload, {
    int statusCode = HttpStatus.ok,
  }) async {
    final encoded = utf8.encode(jsonEncode(payload));
    response
      ..statusCode = statusCode
      ..headers.contentType = ContentType.json
      ..headers.contentLength = encoded.length
      ..add(encoded);
    await response.close();
  }

  static String? _optionalString(Map<String, Object?> map, String key) {
    final value = map[key];
    return value is String ? value : null;
  }

  static bool? _optionalBool(Map<String, Object?> map, String key) {
    final value = map[key];
    return value is bool ? value : null;
  }

  static int? _optionalIntQuery(Map<String, String> qp, String key) {
    final raw = qp[key];
    return raw != null ? int.tryParse(raw) : null;
  }

  static bool? _parseOptionalBoolQuery(String? raw) {
    if (raw == null) return null;
    final lower = raw.toLowerCase();
    if (lower == 'true') return true;
    if (lower == 'false') return false;
    return null;
  }

  static String? _nonEmptyOrNull(String? value) =>
      (value != null && value.isNotEmpty) ? value : null;
}
