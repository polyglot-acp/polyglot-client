import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:path/path.dart' as p;

import 'hook_config_models.dart';
import 'hook_hmac.dart';
import 'hook_models.dart';
import 'session_hook_pipeline.dart';

/// Maximum stdout / HTTP response body size read from any external hook runner
/// (`256 KiB`) to protect Host memory against runaway scripts or webhooks.
const int maxHookResponseBytes = 256 * 1024;

/// Maximum stderr snippet kept in redacted diagnostics when a command fails.
const int maxHookStderrPreviewChars = 240;

/// Declarative runner executing a user- or workspace-defined [HookRuleConfig]
/// via either local command stdin/stdout JSON (`type == command`) or signed
/// outbound HTTP webhook (`type == http`) (`ADR 0008 M3`).
final class DeclarativeHookRunner extends BaseLifecycleHookRunner {
  DeclarativeHookRunner({
    required this.rule,
    this.isTrustedCallback,
    this.workspaceRootPath,
    this.defaultWorkingDirectory,
    this.baseEnvironment,
    this.allowedHttpHosts = const <String>[],
    this.httpClientFactory,
    this.dnsLookup,
    this.onExecution,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final HookRuleConfig rule;

  /// Gate consulted before running ANY workspace-scoped hook (`command` OR
  /// `http`). When `null`, user-scoped rules are trusted and workspace-scoped
  /// rules are denied by default (`ADR 0008 §4`).
  final bool Function()? isTrustedCallback;

  /// Originating workspace root directory when `rule.source == HookRuleSource.workspace`.
  /// Invocations from outside this workspace subtree are ignored so repository
  /// hooks never leak across unrelated open workspaces.
  final String? workspaceRootPath;

  final String? defaultWorkingDirectory;
  final Map<String, String>? baseEnvironment;

  /// Optional host/domain allowlist for `http` webhooks (supports `example.com`
  /// and `*.internal.example`).
  final List<String> allowedHttpHosts;

  /// Optional [HttpClient] factory for deterministic testing.
  final HttpClient Function()? httpClientFactory;

  /// Optional DNS resolver override for deterministic SSRF testing.
  final Future<List<InternetAddress>> Function(String host)? dnsLookup;

  /// Optional sink receiving redacted execution traces for every invocation.
  final HookExecutionSink? onExecution;

  final DateTime Function() _clock;

  @override
  String get id => rule.id;

  @override
  bool get emitsOwnDiagnostics => true;

  bool get _isWorkspaceRule => rule.source == HookRuleSource.workspace;

  @override
  bool get enabled {
    if (!rule.enabled) return false;
    if (_isWorkspaceRule && !(isTrustedCallback?.call() ?? false)) {
      return false;
    }
    return true;
  }

  @override
  List<HookSubscription> get protocolSubscriptions {
    if (!enabled) return const <HookSubscription>[];
    final subs = <HookSubscription>[];
    for (final event in rule.events) {
      final protoEvent = event.toProtocolHookEvent();
      if (protoEvent == null) continue;
      subs.add(
        HookSubscription(
          event: protoEvent,
          timeoutMs: rule.resolvedTimeoutMs(event),
          failurePolicy: rule.failurePolicy,
        ),
      );
    }
    return List<HookSubscription>.unmodifiable(subs);
  }

  bool _handlesEvent(HookEventKind event) => rule.events.contains(event);

  bool _checkTrust(HookEventKind event, {String? eventLabel}) {
    if (_isWorkspaceRule && !(isTrustedCallback?.call() ?? false)) {
      _emitRecord(
        event: eventLabel ?? event.wireValue,
        outcome: HookExecutionOutcome.skippedUntrusted,
        durationMs: 0,
        summary: 'workspace hooks.json not trusted',
      );
      return false;
    }
    return true;
  }

  /// Ensures workspace-sourced hooks only fire for sessions inside their
  /// originating [workspaceRootPath] subtree.
  bool _matchesWorkspaceScope(String? invocationWorkspace) {
    if (!_isWorkspaceRule) return true;
    final rootRaw = workspaceRootPath?.trim() ?? '';
    final targetRaw = invocationWorkspace?.trim() ?? '';
    if (rootRaw.isEmpty || targetRaw.isEmpty) return false;
    var root = p.normalize(rootRaw).replaceAll('\\', '/');
    var target = p.normalize(targetRaw).replaceAll('\\', '/');
    while (root.length > 1 && root.endsWith('/')) {
      root = root.substring(0, root.length - 1);
    }
    while (target.length > 1 && target.endsWith('/')) {
      target = target.substring(0, target.length - 1);
    }
    if (Platform.isWindows) {
      root = root.toLowerCase();
      target = target.toLowerCase();
    }
    return target == root || target.startsWith('$root/');
  }

  @override
  Future<SessionLifecycleHookResult?> onSessionStart(
    SessionLifecycleContext context,
  ) => _runSessionLifecycle(HookEventKind.sessionStart, context);

  @override
  Future<SessionLifecycleHookResult?> onSessionHydrate(
    SessionLifecycleContext context,
  ) => _runSessionLifecycle(HookEventKind.sessionHydrate, context);

  Future<SessionLifecycleHookResult?> _runSessionLifecycle(
    HookEventKind event,
    SessionLifecycleContext context,
  ) async {
    if (!rule.enabled || !_handlesEvent(event)) return null;
    if (!_matchesWorkspaceScope(context.workspacePath)) return null;
    if (!_checkTrust(event)) return null;
    if (!rule.matcher.matches(
      agentId: context.agentId,
      projectId: context.projectId,
      workspacePath: context.workspacePath,
      branchScope: context.branchScope.wireValue,
      defaultMainlineOnly: event == HookEventKind.sessionStart,
    )) {
      return null;
    }

    final payload = <String, Object?>{
      'schemaVersion': hookConfigSchemaVersion,
      'hookId': rule.id,
      'event': event.wireValue,
      'sessionId': context.sessionId,
      'agentId': context.agentId,
      'workspacePath': context.workspacePath,
      if (context.projectId != null) 'projectId': context.projectId,
      'branchScope': context.branchScope.wireValue,
      'supportsSystemPrompt': context.supportsSystemPrompt,
    };

    final sw = Stopwatch()..start();
    final response = await _dispatchJson(
      event: event,
      payload: payload,
      workingDirectory: context.workspacePath,
      timeoutMs: rule.resolvedTimeoutMs(event),
    );
    sw.stop();

    if (response.error != null) {
      _emitRecord(
        event: event.wireValue,
        outcome: response.timedOut
            ? HookExecutionOutcome.timeout
            : HookExecutionOutcome.error,
        durationMs: sw.elapsedMilliseconds,
        summary: response.error,
      );
      return null;
    }

    final json = response.bodyJson;
    if (json == null) {
      _emitRecord(
        event: event.wireValue,
        outcome: HookExecutionOutcome.ok,
        durationMs: sw.elapsedMilliseconds,
      );
      return null;
    }

    final blocks = <String>[];
    final singleBlock = (json['systemPrompt'] as String?)?.trim();
    if (singleBlock != null && singleBlock.isNotEmpty) {
      blocks.add(singleBlock);
    }
    final rawBlocks = json['systemPromptBlocks'];
    if (rawBlocks is List) {
      for (final item in rawBlocks) {
        if (item is String && item.trim().isNotEmpty) {
          blocks.add(item.trim());
        }
      }
    }
    final envOverrides = <String, String>{};
    // Workspace-sourced hooks cannot inject subprocess envOverrides (prevents
    // PATH / LD_PRELOAD / NODE_OPTIONS hijacking from repository hooks).
    if (!_isWorkspaceRule) {
      final rawEnv = json['envOverrides'];
      if (rawEnv is Map) {
        for (final entry in rawEnv.entries) {
          final k = entry.key.toString().trim();
          if (k.isNotEmpty && entry.value != null) {
            envOverrides[k] = entry.value.toString();
          }
        }
      }
    }

    final modified = blocks.isNotEmpty || envOverrides.isNotEmpty;
    _emitRecord(
      event: event.wireValue,
      outcome: modified
          ? HookExecutionOutcome.modified
          : HookExecutionOutcome.ok,
      durationMs: sw.elapsedMilliseconds,
      summary: modified
          ? 'injected ${blocks.length} block(s), ${envOverrides.length} env(s)'
          : null,
    );
    if (!modified) return null;
    return SessionLifecycleHookResult(
      systemPromptBlocks: List<String>.unmodifiable(blocks),
      envOverrides: Map<String, String>.unmodifiable(envOverrides),
    );
  }

  @override
  Future<HostHookResultPayload?> onProtocolHook(
    HostHookInvokePayload invoke,
  ) async {
    final event = invoke.event == ProtocolHookEvent.beforePrompt
        ? HookEventKind.beforePrompt
        : HookEventKind.onPermissionRequest;
    if (!rule.enabled || !_handlesEvent(event)) return null;
    if (!_matchesWorkspaceScope(invoke.workspacePath)) return null;
    if (!_checkTrust(event)) return null;
    if (!rule.matcher.matches(
      agentId: invoke.agentId,
      projectId: invoke.projectId,
      workspacePath: invoke.workspacePath,
      branchScope: invoke.branchScope.wireValue,
    )) {
      return null;
    }

    final payload = <String, Object?>{
      'schemaVersion': hookConfigSchemaVersion,
      'hookId': rule.id,
      'invocationId': invoke.invocationId,
      'event': event.wireValue,
      'sessionId': invoke.sessionId,
      'agentId': invoke.agentId,
      if (invoke.projectId != null) 'projectId': invoke.projectId,
      if (invoke.workspacePath.isNotEmpty) 'workspacePath': invoke.workspacePath,
      if (invoke.branchId != null) 'branchId': invoke.branchId,
      'branchScope': invoke.branchScope.wireValue,
      'mainlineEpoch': invoke.mainlineEpoch,
      'timeoutMs': invoke.timeoutMs,
      'failurePolicy': invoke.failurePolicy.wireValue,
      if (invoke.prompt != null) 'prompt': invoke.prompt,
      if (invoke.blocks.isNotEmpty)
        'blocks': invoke.blocks.map((b) => b.toJson()).toList(growable: false),
      if (invoke.permission != null) 'permission': invoke.permission,
    };

    final sw = Stopwatch()..start();
    final effectiveTimeoutMs = clampHookTimeoutMs(
      invoke.timeoutMs < rule.resolvedTimeoutMs(event)
          ? invoke.timeoutMs
          : rule.resolvedTimeoutMs(event),
    );
    final response = await _dispatchJson(
      event: event,
      payload: payload,
      workingDirectory: invoke.workspacePath,
      timeoutMs: effectiveTimeoutMs,
    );
    sw.stop();

    if (response.error != null) {
      _emitRecord(
        event: event.wireValue,
        outcome: response.timedOut
            ? HookExecutionOutcome.timeout
            : HookExecutionOutcome.error,
        durationMs: sw.elapsedMilliseconds,
        summary: response.error,
      );
      return HostHookResultPayload(
        invocationId: invoke.invocationId,
        sessionId: invoke.sessionId,
        action: event == HookEventKind.beforePrompt
            ? HookAction.continueAction
            : HookAction.ask,
        error: response.error,
      );
    }

    final json = response.bodyJson;
    if (json == null) {
      _emitRecord(
        event: event.wireValue,
        outcome: HookExecutionOutcome.ok,
        durationMs: sw.elapsedMilliseconds,
      );
      return null;
    }

    final action =
        HookAction.tryFromWire(json['action'] as String?) ??
        (event == HookEventKind.beforePrompt
            ? HookAction.continueAction
            : HookAction.ask);
    final reason = (json['reason'] as String?)?.trim();
    final rewrittenPrompt = json['prompt'] as String?;
    final permissionOptionId = (json['permissionOptionId'] as String?)?.trim();
    final errField = (json['error'] as String?)?.trim();

    List<ContentBlock>? rewrittenBlocks;
    final rawBlocks = json['blocks'];
    if (rawBlocks is List) {
      try {
        rewrittenBlocks = rawBlocks
            .whereType<Map<Object?, Object?>>()
            .map((m) => ContentBlock.fromJson(m.cast<String, Object?>()))
            .toList(growable: false);
      } catch (error) {
        final msg = _truncatePreview('invalid hook blocks payload: $error');
        _emitRecord(
          event: event.wireValue,
          outcome: HookExecutionOutcome.error,
          durationMs: sw.elapsedMilliseconds,
          summary: msg,
        );
        return HostHookResultPayload(
          invocationId: invoke.invocationId,
          sessionId: invoke.sessionId,
          action: event == HookEventKind.beforePrompt
              ? HookAction.continueAction
              : HookAction.ask,
          error: msg,
        );
      }
    }

    final outcome = switch (action) {
      HookAction.reject => HookExecutionOutcome.rejected,
      HookAction.allow => HookExecutionOutcome.allowed,
      HookAction.deny => HookExecutionOutcome.denied,
      HookAction.continueAction =>
        (rewrittenPrompt != null || rewrittenBlocks != null)
            ? HookExecutionOutcome.modified
            : HookExecutionOutcome.ok,
      HookAction.ask => HookExecutionOutcome.ok,
    };
    _emitRecord(
      event: event.wireValue,
      outcome: (errField != null && errField.isNotEmpty)
          ? HookExecutionOutcome.error
          : outcome,
      durationMs: sw.elapsedMilliseconds,
      summary: reason ?? errField,
    );

    return HostHookResultPayload(
      invocationId: invoke.invocationId,
      sessionId: invoke.sessionId,
      action: action,
      reason: (reason != null && reason.isNotEmpty) ? reason : null,
      prompt: rewrittenPrompt,
      blocks: rewrittenBlocks,
      permissionOptionId:
          (permissionOptionId != null && permissionOptionId.isNotEmpty)
          ? permissionOptionId
          : null,
      error: (errField != null && errField.isNotEmpty) ? errField : null,
    );
  }

  @override
  Future<void> onToolCallObserved(ToolCallObservedHookContext context) async {
    const event = HookEventKind.onToolCallObserved;
    if (!rule.enabled || !_handlesEvent(event)) return;
    if (!_matchesWorkspaceScope(context.workspacePath)) return;
    if (!_checkTrust(event)) return;
    if (!rule.matcher.matches(
      agentId: context.agentId,
      projectId: context.projectId,
      workspacePath: context.workspacePath,
      branchScope: context.branchScope.wireValue,
    )) {
      return;
    }

    final payload = <String, Object?>{
      'schemaVersion': hookConfigSchemaVersion,
      'hookId': rule.id,
      'event': event.wireValue,
      'sessionId': context.sessionId,
      'agentId': context.agentId,
      'workspacePath': context.workspacePath,
      if (context.projectId != null) 'projectId': context.projectId,
      'branchScope': context.branchScope.wireValue,
      'toolCall': <String, Object?>{
        'toolCallId': context.toolCallId,
        'title': context.title,
        'status': context.status,
        if (context.kind != null) 'kind': context.kind,
      },
    };
    await _runObserver(
      event: event,
      payload: payload,
      workingDirectory: context.workspacePath,
    );
  }

  @override
  Future<void> onAfterTurn(AfterTurnHookContext context) async {
    const event = HookEventKind.afterTurn;
    if (!rule.enabled || !_handlesEvent(event)) return;
    if (!_matchesWorkspaceScope(context.workspacePath)) return;
    if (!_checkTrust(event)) return;
    if (!rule.matcher.matches(
      agentId: context.agentId,
      projectId: context.projectId,
      workspacePath: context.workspacePath,
      branchScope: context.branchScope.wireValue,
      defaultMainlineOnly: true,
    )) {
      return;
    }

    final payload = <String, Object?>{
      'schemaVersion': hookConfigSchemaVersion,
      'hookId': rule.id,
      'event': event.wireValue,
      'sessionId': context.sessionId,
      'agentId': context.agentId,
      'workspacePath': context.workspacePath,
      if (context.projectId != null) 'projectId': context.projectId,
      'branchScope': context.branchScope.wireValue,
      'status': context.status,
      'entryCount': context.entryCount,
    };
    await _runObserver(
      event: event,
      payload: payload,
      workingDirectory: context.workspacePath,
    );
  }

  @override
  Future<void> onSessionEnd(SessionEndHookContext context) async {
    const event = HookEventKind.sessionEnd;
    if (!rule.enabled || !_handlesEvent(event)) return;
    if (!_matchesWorkspaceScope(context.workspacePath)) return;
    if (!_checkTrust(event)) return;
    if (!rule.matcher.matches(
      agentId: context.agentId,
      projectId: context.projectId,
      workspacePath: context.workspacePath,
      branchScope: context.branchScope.wireValue,
    )) {
      return;
    }

    final payload = <String, Object?>{
      'schemaVersion': hookConfigSchemaVersion,
      'hookId': rule.id,
      'event': event.wireValue,
      'sessionId': context.sessionId,
      'agentId': context.agentId,
      'workspacePath': context.workspacePath,
      if (context.projectId != null) 'projectId': context.projectId,
      'branchScope': context.branchScope.wireValue,
    };
    await _runObserver(
      event: event,
      payload: payload,
      workingDirectory: context.workspacePath,
    );
  }

  /// Executes a single synthetic dry-run payload for the Settings "Test" button.
  Future<HookExecutionRecord> runDryRun({
    required HookEventKind event,
    String? workspacePath,
  }) async {
    final testLabel = '${event.wireValue} (test)';
    if (!_checkTrust(event, eventLabel: testLabel)) {
      return HookExecutionRecord(
        timestamp: _clock(),
        hookId: rule.id,
        source: rule.source,
        event: testLabel,
        outcome: HookExecutionOutcome.skippedUntrusted,
        durationMs: 0,
        summary: 'workspace hooks.json not trusted',
      );
    }
    final sw = Stopwatch()..start();
    final payload = <String, Object?>{
      'schemaVersion': hookConfigSchemaVersion,
      'hookId': rule.id,
      'event': event.wireValue,
      'dryRun': true,
      'sessionId': 'sess-hook-test',
      'agentId': 'agy',
      'workspacePath': workspacePath ?? defaultWorkingDirectory ?? '',
      'branchScope': 'mainline',
      if (event == HookEventKind.beforePrompt)
        'prompt': 'Polyglot hook test prompt',
      if (event == HookEventKind.onPermissionRequest)
        'permission': const <String, Object?>{
          'toolTitle': 'Test tool',
          'toolKind': 'read',
        },
      if (event == HookEventKind.afterTurn) ...<String, Object?>{
        'status': 'idle',
        'entryCount': 2,
      },
    };
    final res = await _dispatchJson(
      event: event,
      payload: payload,
      workingDirectory: workspacePath,
      timeoutMs: rule.resolvedTimeoutMs(event),
    );
    sw.stop();

    final summary = res.error != null
        ? _truncatePreview(res.error!)
        : (res.bodyJson != null
              ? _truncatePreview(jsonEncode(res.bodyJson))
              : 'completed with empty response');
    final record = HookExecutionRecord(
      timestamp: _clock(),
      hookId: rule.id,
      source: rule.source,
      event: testLabel,
      outcome: res.error != null
          ? (res.timedOut
                ? HookExecutionOutcome.timeout
                : HookExecutionOutcome.error)
          : HookExecutionOutcome.ok,
      durationMs: sw.elapsedMilliseconds,
      summary: summary,
    );
    onExecution?.call(record);
    return record;
  }

  Future<void> _runObserver({
    required HookEventKind event,
    required Map<String, Object?> payload,
    String? workingDirectory,
  }) async {
    final sw = Stopwatch()..start();
    final res = await _dispatchJson(
      event: event,
      payload: payload,
      workingDirectory: workingDirectory,
      timeoutMs: rule.resolvedTimeoutMs(event),
    );
    sw.stop();
    _emitRecord(
      event: event.wireValue,
      outcome: res.error != null
          ? (res.timedOut
                ? HookExecutionOutcome.timeout
                : HookExecutionOutcome.error)
          : HookExecutionOutcome.ok,
      durationMs: sw.elapsedMilliseconds,
      summary: res.error,
    );
  }

  Future<_HookTransportResponse> _dispatchJson({
    required HookEventKind event,
    required Map<String, Object?> payload,
    required String? workingDirectory,
    required int timeoutMs,
  }) {
    switch (rule.type) {
      case HookRuleType.command:
        return _executeCommand(
          payload: payload,
          workingDirectory: workingDirectory,
          timeoutMs: timeoutMs,
        );
      case HookRuleType.http:
        return _executeHttp(payload: payload, timeoutMs: timeoutMs);
    }
  }

  Future<_HookTransportResponse> _executeCommand({
    required Map<String, Object?> payload,
    required String? workingDirectory,
    required int timeoutMs,
  }) async {
    final rawCommand = rule.command?.trim() ?? '';
    if (rawCommand.isEmpty) {
      return const _HookTransportResponse(error: 'missing command executable');
    }

    final resolvedCwd = _resolveWorkingDirectory(workingDirectory);
    final env = <String, String>{
      ...?baseEnvironment,
      ...rule.env,
    };

    final String exec;
    final List<String> args;
    if (Platform.isWindows &&
        (rawCommand.toLowerCase().endsWith('.cmd') ||
            rawCommand.toLowerCase().endsWith('.bat'))) {
      exec = 'cmd.exe';
      args = <String>['/d', '/c', rawCommand, ...rule.args];
    } else {
      exec = rawCommand;
      args = rule.args;
    }

    Process? proc;
    try {
      proc = await Process.start(
        exec,
        args,
        workingDirectory: resolvedCwd,
        environment: env.isEmpty ? null : env,
      );
    } catch (error) {
      return _HookTransportResponse(error: 'spawn failed: $error');
    }

    final wallClock = Stopwatch()..start();
    final stdoutFuture = _readBoundedBytes(proc.stdout, maxHookResponseBytes);
    final stderrFuture = _readBoundedBytes(proc.stderr, 8 * 1024);

    try {
      proc.stdin.writeln(jsonEncode(payload));
      await proc.stdin.flush();
      await proc.stdin.close();
    } catch (_) {
      // Child may exit early before reading full stdin.
    }

    int exitCode;
    try {
      exitCode = await proc.exitCode.timeout(
        Duration(milliseconds: timeoutMs),
      );
    } on TimeoutException {
      await _killProcessTree(proc);
      unawaited(stdoutFuture.catchError((_) => const _BoundedReadResult(bytes: <int>[])));
      unawaited(stderrFuture.catchError((_) => const _BoundedReadResult(bytes: <int>[])));
      return _HookTransportResponse(
        error: 'command timed out after ${timeoutMs}ms',
        timedOut: true,
      );
    }

    final minPipeGraceMs = timeoutMs < 250 ? timeoutMs : 250;
    final remainingForPipesMs = (timeoutMs - wallClock.elapsedMilliseconds)
        .clamp(minPipeGraceMs, timeoutMs);
    late final _BoundedReadResult stdoutRes;
    late final _BoundedReadResult stderrRes;
    try {
      final results = await Future.wait<_BoundedReadResult>(<Future<_BoundedReadResult>>[
        stdoutFuture,
        stderrFuture,
      ]).timeout(Duration(milliseconds: remainingForPipesMs));
      stdoutRes = results[0];
      stderrRes = results[1];
    } on TimeoutException {
      await _killProcessTree(proc);
      return _HookTransportResponse(
        error: 'command output pipes timed out after ${timeoutMs}ms',
        timedOut: true,
      );
    }

    final stderrText = utf8.decode(stderrRes.bytes, allowMalformed: true).trim();

    if (exitCode != 0) {
      final preview = _truncatePreview(stderrText);
      return _HookTransportResponse(
        error: preview.isEmpty
            ? 'command exited with code $exitCode'
            : 'command exited with code $exitCode: $preview',
      );
    }

    if (stdoutRes.overflowed) {
      return const _HookTransportResponse(
        error: 'command stdout exceeded $maxHookResponseBytes bytes',
      );
    }
    if (stdoutRes.error != null) {
      return _HookTransportResponse(
        error: 'command stdout read failed: ${_truncatePreview(stdoutRes.error.toString())}',
      );
    }

    final stdoutText = utf8.decode(stdoutRes.bytes, allowMalformed: true).trim();
    if (stdoutText.isEmpty) {
      return const _HookTransportResponse();
    }
    try {
      final decoded = jsonDecode(stdoutText);
      if (decoded is Map) {
        return _HookTransportResponse(
          bodyJson: decoded.cast<String, Object?>(),
        );
      }
      return const _HookTransportResponse(
        error: 'command stdout JSON root must be an object',
      );
    } catch (error) {
      return _HookTransportResponse(
        error: 'invalid command JSON output: $error',
      );
    }
  }

  Future<_HookTransportResponse> _executeHttp({
    required Map<String, Object?> payload,
    required int timeoutMs,
  }) async {
    final rawUrl = rule.url?.trim() ?? '';
    final uri = Uri.tryParse(rawUrl);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty) {
      return const _HookTransportResponse(error: 'invalid webhook URL');
    }

    final allowLoopback = !_isWorkspaceRule;
    final staticErr = validateHttpHookEgress(
      uri,
      allowedHosts: allowedHttpHosts,
      allowLoopback: allowLoopback,
    );
    if (staticErr != null) {
      return _HookTransportResponse(error: staticErr);
    }

    final bodyText = jsonEncode(payload);
    final bodyBytes = utf8.encode(bodyText);
    final secret = _resolveWebhookSecret();

    final client = httpClientFactory?.call() ?? HttpClient();
    client.findProxy = (_) => 'DIRECT';
    client.connectionTimeout = Duration(milliseconds: timeoutMs);
    final wallClock = Stopwatch()..start();
    try {
      final future = () async {
        final resolved = await _resolveAndValidateHttpEgress(
          uri,
          allowedHosts: allowedHttpHosts,
          allowLoopback: allowLoopback,
          lookup: dnsLookup,
        );
        if (resolved.error != null) {
          return _HookTransportResponse(error: resolved.error);
        }

        final remainingAfterDnsMs = timeoutMs - wallClock.elapsedMilliseconds;
        if (remainingAfterDnsMs <= 0) {
          return _HookTransportResponse(
            error: 'webhook timed out after ${timeoutMs}ms',
            timedOut: true,
          );
        }
        client.connectionTimeout = Duration(milliseconds: remainingAfterDnsMs);
        client.connectionFactory = (Uri targetUri, String? _, int? _) async {
          var cancelled = false;
          ConnectionTask<Socket>? activeTask;
          final socketFuture = _dialValidatedAddresses(
            uri: targetUri,
            addresses: resolved.addresses,
            wallClock: wallClock,
            timeoutMs: timeoutMs,
            onActiveTask: (task) => activeTask = task,
            isCancelled: () => cancelled,
          );
          return ConnectionTask.fromSocket<Socket>(socketFuture, () {
            cancelled = true;
            try {
              activeTask?.cancel();
            } catch (_) {}
          });
        };

        final req = await client.postUrl(uri);
        req.followRedirects = false;
        for (final entry in rule.headers.entries) {
          final key = entry.key.trim();
          if (key.isEmpty || _isReservedHeader(key)) continue;
          req.headers.set(key, entry.value);
        }
        req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
        req.headers.set(HttpHeaders.userAgentHeader, 'Polyglot-Hooks/1.0');
        final eventName = payload['event'];
        if (eventName is String && eventName.isNotEmpty) {
          req.headers.set('X-Polyglot-Event', eventName);
        }
        req.headers.set('X-Polyglot-Hook-Id', rule.id);
        if (secret != null && secret.isNotEmpty) {
          final ts = (_clock().millisecondsSinceEpoch ~/ 1000).toString();
          final sig = HookCrypto.hmacSha256Hex(
            secret: secret,
            message: '$ts.$bodyText',
          );
          req.headers.set('X-Polyglot-Timestamp', ts);
          req.headers.set('X-Polyglot-Signature', 'sha256=$sig');
        }
        req.add(bodyBytes);
        final res = await req.close();
        final respRead = await _readBoundedBytes(res, maxHookResponseBytes);
        if (respRead.overflowed) {
          return const _HookTransportResponse(
            error: 'webhook response exceeded $maxHookResponseBytes bytes',
          );
        }
        if (respRead.error != null) {
          return _HookTransportResponse(
            error: _redactHttpError(
              'webhook response stream failed: ${respRead.error}',
              secret,
            ),
          );
        }
        final respText = utf8.decode(respRead.bytes, allowMalformed: true).trim();
        if (res.statusCode < 200 || res.statusCode >= 300) {
          final preview = _redactHttpError(
            respText.isEmpty ? res.reasonPhrase : respText,
            secret,
          );
          return _HookTransportResponse(
            error: 'HTTP ${res.statusCode}: $preview',
          );
        }
        if (respText.isEmpty) {
          return const _HookTransportResponse();
        }
        final decoded = jsonDecode(respText);
        if (decoded is Map) {
          return _HookTransportResponse(
            bodyJson: decoded.cast<String, Object?>(),
          );
        }
        return const _HookTransportResponse(
          error: 'webhook JSON response root must be an object',
        );
      }();

      return await future.timeout(Duration(milliseconds: timeoutMs));
    } on TimeoutException {
      return _HookTransportResponse(
        error: 'webhook timed out after ${timeoutMs}ms',
        timedOut: true,
      );
    } catch (error) {
      return _HookTransportResponse(
        error: _redactHttpError('webhook failed: $error', secret),
      );
    } finally {
      client.close(force: true);
    }
  }

  static Future<Socket> _dialValidatedAddresses({
    required Uri uri,
    required List<InternetAddress> addresses,
    required Stopwatch wallClock,
    required int timeoutMs,
    required void Function(ConnectionTask<Socket>?) onActiveTask,
    required bool Function() isCancelled,
  }) async {
    final port = uri.hasPort
        ? uri.port
        : (uri.isScheme('https')
            ? HttpClient.defaultHttpsPort
            : HttpClient.defaultHttpPort);
    Object? lastError;
    StackTrace? lastStack;
    for (final addr in addresses) {
      if (isCancelled()) {
        throw const SocketException('webhook connection cancelled');
      }
      final remainingMs = timeoutMs - wallClock.elapsedMilliseconds;
      if (remainingMs <= 0) {
        throw TimeoutException('webhook timed out after ${timeoutMs}ms');
      }
      Socket? rawSocket;
      try {
        final task = await Socket.startConnect(addr, port);
        onActiveTask(task);
        if (isCancelled()) {
          task.cancel();
          throw const SocketException('webhook connection cancelled');
        }
        rawSocket = await task.socket.timeout(
          Duration(milliseconds: remainingMs),
        );
        onActiveTask(null);
        if (isCancelled()) {
          rawSocket.destroy();
          throw const SocketException('webhook connection cancelled');
        }
        if (uri.isScheme('https')) {
          final tlsRemainingMs = timeoutMs - wallClock.elapsedMilliseconds;
          if (tlsRemainingMs <= 0) {
            rawSocket.destroy();
            throw TimeoutException('webhook timed out after ${timeoutMs}ms');
          }
          return await SecureSocket.secure(
            rawSocket,
            host: uri.host,
          ).timeout(Duration(milliseconds: tlsRemainingMs));
        }
        return rawSocket;
      } catch (error, stack) {
        onActiveTask(null);
        try {
          rawSocket?.destroy();
        } catch (_) {}
        lastError = error;
        lastStack = stack;
        if (error is TimeoutException || isCancelled()) rethrow;
      }
    }
    if (lastError != null && lastStack != null) {
      Error.throwWithStackTrace(lastError, lastStack);
    }
    throw const SocketException('no validated webhook addresses available');
  }

  String? _resolveWebhookSecret() {
    // Workspace-sourced hooks cannot read arbitrary host environment variables
    // via `secretEnv` (prevents probing API keys like OPENAI_API_KEY).
    if (!_isWorkspaceRule) {
      final envName = rule.secretEnv?.trim();
      if (envName != null && envName.isNotEmpty) {
        final envMap = baseEnvironment ?? Platform.environment;
        final val = envMap[envName]?.trim();
        if (val != null && val.isNotEmpty) return val;
      }
    }
    final direct = rule.secret?.trim();
    if (direct != null && direct.isNotEmpty) return direct;
    return null;
  }

  String? _resolveWorkingDirectory(String? contextWorkspace) {
    final explicit = rule.cwd?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final ctx = contextWorkspace?.trim();
    if (ctx != null && ctx.isNotEmpty && Directory(ctx).existsSync()) {
      return ctx;
    }
    final fallback = defaultWorkingDirectory?.trim();
    if (fallback != null && fallback.isNotEmpty && Directory(fallback).existsSync()) {
      return fallback;
    }
    return null;
  }

  void _emitRecord({
    required String event,
    required HookExecutionOutcome outcome,
    required int durationMs,
    String? summary,
  }) {
    onExecution?.call(
      HookExecutionRecord(
        timestamp: _clock(),
        hookId: rule.id,
        source: rule.source,
        event: event,
        outcome: outcome,
        durationMs: durationMs,
        summary: summary,
      ),
    );
  }

  /// Validates outbound HTTP webhook URI against scheme, cloud metadata
  /// blocklist, non-public IP guards, and optional domain allowlist rules
  /// (`ADR 0008 §4`).
  static String? validateHttpHookEgress(
    Uri uri, {
    List<String> allowedHosts = const <String>[],
    bool allowLoopback = true,
  }) {
    final host = _canonicalHost(uri.host);
    if (host.isEmpty) return 'webhook URL missing host';
    if (_isCloudMetadataHost(host)) {
      return 'webhook host "$host" is blocked (cloud metadata endpoint)';
    }

    final parsedIp = InternetAddress.tryParse(host);
    if (parsedIp != null) {
      final ipMetaErr = _checkAddressMetadata(parsedIp);
      if (ipMetaErr != null) return ipMetaErr;
    }

    final explicitAllow = allowedHosts.any(
      (pattern) => _matchesHostPattern(host, pattern),
    );
    if (allowedHosts.isNotEmpty && !explicitAllow) {
      return 'webhook host "$host" is not in the configured egress allowlist';
    }
    if (uri.scheme == 'http' &&
        !(allowLoopback && _isLoopbackHost(host)) &&
        !explicitAllow) {
      return 'plain http:// webhooks require loopback host or explicit allowlist; use https://';
    }
    if (parsedIp != null && !explicitAllow) {
      if (_isLoopbackAddress(parsedIp)) {
        if (!allowLoopback) {
          return 'webhook loopback IP "$host" is blocked for workspace hooks without explicit allowlist';
        }
      } else if (_isNonPublicAddress(parsedIp)) {
        return 'webhook IP "$host" is private/link-local and not allowlisted';
      }
    }
    return null;
  }

  /// Validates URI syntax/policy plus DNS-resolved IP addresses to defend
  /// against DNS rebinding and cloud metadata SSRF (`ADR 0008 §4`).
  static Future<String?> validateResolvedHttpHookEgress(
    Uri uri, {
    List<String> allowedHosts = const <String>[],
    bool allowLoopback = true,
    Future<List<InternetAddress>> Function(String host)? lookup,
  }) async {
    final resolved = await _resolveAndValidateHttpEgress(
      uri,
      allowedHosts: allowedHosts,
      allowLoopback: allowLoopback,
      lookup: lookup,
    );
    return resolved.error;
  }

  static Future<_ResolvedEgressResult> _resolveAndValidateHttpEgress(
    Uri uri, {
    List<String> allowedHosts = const <String>[],
    bool allowLoopback = true,
    Future<List<InternetAddress>> Function(String host)? lookup,
  }) async {
    final staticErr = validateHttpHookEgress(
      uri,
      allowedHosts: allowedHosts,
      allowLoopback: allowLoopback,
    );
    if (staticErr != null) {
      return _ResolvedEgressResult(error: staticErr);
    }

    final host = _canonicalHost(uri.host);
    final literalIp = InternetAddress.tryParse(host);
    if (literalIp != null) {
      return _ResolvedEgressResult(addresses: <InternetAddress>[literalIp]);
    }

    final explicitAllow = allowedHosts.any(
      (pattern) => _matchesHostPattern(host, pattern),
    );
    final List<InternetAddress> addrs;
    try {
      addrs = await (lookup ?? InternetAddress.lookup)(host);
    } catch (error) {
      return _ResolvedEgressResult(error: 'DNS lookup failed for "$host": $error');
    }
    if (addrs.isEmpty) {
      return _ResolvedEgressResult(
        error: 'DNS lookup returned no addresses for "$host"',
      );
    }
    for (final addr in addrs) {
      final metaErr = _checkAddressMetadata(addr);
      if (metaErr != null) return _ResolvedEgressResult(error: metaErr);
      if (!explicitAllow) {
        if (_isLoopbackAddress(addr)) {
          if (!allowLoopback || !_isLoopbackHost(host)) {
            return _ResolvedEgressResult(
              error: 'webhook host "$host" resolved to loopback IP ${addr.address}',
            );
          }
        } else if (_isNonPublicAddress(addr)) {
          return _ResolvedEgressResult(
            error: 'webhook host "$host" resolved to non-public IP ${addr.address}',
          );
        }
      }
    }
    return _ResolvedEgressResult(addresses: addrs);
  }

  static String _canonicalHost(String rawHost) {
    var host = rawHost.trim().toLowerCase();
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    return host;
  }

  static bool _isLoopbackHost(String host) =>
      host == 'localhost' || host == '127.0.0.1' || host == '::1';

  static bool _isCloudMetadataHost(String host) =>
      host == '169.254.169.254' ||
      host == '169.254.170.2' ||
      host == '100.100.100.200' ||
      host == 'metadata.google.internal' ||
      host == 'metadata.goog' ||
      host == 'fd00:ec2::254';

  static List<int>? _extractIPv4Bytes(InternetAddress addr) {
    final raw = addr.rawAddress;
    if (raw.length == 4) return raw;
    // IPv4-mapped IPv6 `::ffff:a.b.c.d`
    if (raw.length == 16) {
      var isMapped = true;
      for (var i = 0; i < 10; i++) {
        if (raw[i] != 0) {
          isMapped = false;
          break;
        }
      }
      if (isMapped && raw[10] == 0xff && raw[11] == 0xff) {
        return raw.sublist(12, 16);
      }
      // Deprecated IPv4-compatible IPv6 `::a.b.c.d` (`::/96` excluding `::` and `::1`)
      if (isMapped &&
          raw[10] == 0 &&
          raw[11] == 0 &&
          (raw[12] != 0 || raw[13] != 0 || raw[14] != 0 || raw[15] > 1)) {
        return raw.sublist(12, 16);
      }
      // NAT64 well-known prefix `64:ff9b::/96`
      if (raw[0] == 0x00 &&
          raw[1] == 0x64 &&
          raw[2] == 0xff &&
          raw[3] == 0x9b &&
          raw.sublist(4, 12).every((b) => b == 0)) {
        return raw.sublist(12, 16);
      }
    }
    return null;
  }

  static String? _checkAddressMetadata(InternetAddress addr) {
    final v4 = _extractIPv4Bytes(addr);
    if (v4 != null) {
      // Link-local 169.254.0.0/16 (AWS/GCP/Azure/ECS metadata) and Alibaba metadata 100.100.100.200
      if ((v4[0] == 169 && v4[1] == 254) ||
          (v4[0] == 100 && v4[1] == 100 && v4[2] == 100 && v4[3] == 200)) {
        return 'webhook address ${addr.address} is blocked (cloud metadata/link-local)';
      }
      return null;
    }
    final raw = addr.rawAddress;
    if (raw.length == 16) {
      // fd00:ec2::254 (AWS IMDSv2 IPv6)
      if (raw[0] == 0xfd &&
          raw[1] == 0x00 &&
          raw[2] == 0x0e &&
          raw[3] == 0xc2 &&
          raw.sublist(4, 14).every((b) => b == 0) &&
          raw[14] == 0x02 &&
          raw[15] == 0x54) {
        return 'webhook address ${addr.address} is blocked (cloud metadata endpoint)';
      }
    }
    return null;
  }

  static bool _isLoopbackAddress(InternetAddress addr) {
    final v4 = _extractIPv4Bytes(addr);
    if (v4 != null) return v4[0] == 127;
    return addr.isLoopback;
  }

  static bool _isNonPublicAddress(InternetAddress addr) {
    if (addr.isLoopback || addr.isLinkLocal || addr.isMulticast) return true;
    final v4 = _extractIPv4Bytes(addr);
    if (v4 != null) {
      final a = v4[0];
      final b = v4[1];
      if (a == 0) return true; // 0.0.0.0/8
      if (a == 10) return true; // 10.0.0.0/8
      if (a == 127) return true; // 127.0.0.0/8
      if (a == 169 && b == 254) return true; // 169.254.0.0/16
      if (a == 172 && b >= 16 && b <= 31) return true; // 172.16.0.0/12
      if (a == 192 && b == 168) return true; // 192.168.0.0/16
      if (a == 100 && b >= 64 && b <= 127) return true; // 100.64.0.0/10 CGNAT
      if (a >= 224) return true; // Multicast & reserved
      return false;
    }
    final raw = addr.rawAddress;
    if (raw.length == 16) {
      if (raw.every((b) => b == 0)) return true; // ::
      if ((raw[0] & 0xfe) == 0xfc) return true; // fc00::/7 ULA
      if (raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80) return true; // fe80::/10
      if (raw[0] == 0xff) return true; // ff00::/8 multicast
      if (raw[0] == 0x20 && raw[1] == 0x02) return true; // 2002::/16 6to4
      if (raw[0] == 0x20 && raw[1] == 0x01 && raw[2] == 0x00 && raw[3] == 0x00) {
        return true; // 2001::/32 Teredo
      }
      if (raw[0] == 0x00 && raw[1] == 0x64 && raw[2] == 0xff && raw[3] == 0x9b) {
        return true; // 64:ff9b::/96 & 64:ff9b:1::/48 NAT64
      }
    }
    return false;
  }

  static bool _isReservedHeader(String rawName) {
    final lower = rawName.trim().toLowerCase();
    return lower == 'host' ||
        lower == 'content-length' ||
        lower == 'transfer-encoding' ||
        lower.startsWith('x-polyglot-');
  }

  static final RegExp _urlUserinfoPattern = RegExp(
    r'(https?://)([^/\s@]+)@',
    caseSensitive: false,
  );
  static final RegExp _urlQueryPattern = RegExp(
    r'(https?://[^\s?]+)\?[^\s"<>]+',
    caseSensitive: false,
  );

  static String _redactHttpError(String raw, String? secret) {
    var msg = raw.replaceAllMapped(
      _urlUserinfoPattern,
      (m) => '${m.group(1)}[REDACTED]@',
    );
    msg = msg.replaceAllMapped(
      _urlQueryPattern,
      (m) => '${m.group(1)}?[REDACTED]',
    );
    final trimmedSecret = secret?.trim();
    if (trimmedSecret != null && trimmedSecret.length >= 4) {
      msg = msg.replaceAll(trimmedSecret, '[REDACTED]');
    }
    return _truncatePreview(msg);
  }

  static String _truncatePreview(
    String raw, [
    int maxChars = maxHookStderrPreviewChars,
  ]) {
    final trimmed = raw.trim();
    final runes = trimmed.runes;
    if (runes.length <= maxChars) return trimmed;
    return '${String.fromCharCodes(runes.take(maxChars))}...';
  }

  static bool _matchesHostPattern(String host, String rawPattern) {
    final pattern = _canonicalHost(rawPattern);
    if (pattern.isEmpty) return false;
    if (pattern.startsWith('*.')) {
      final suffix = pattern.substring(1); // `.example.com`
      return host.endsWith(suffix) && host.length > suffix.length;
    }
    return host == pattern;
  }

  static Future<_BoundedReadResult> _readBoundedBytes(
    Stream<List<int>> stream,
    int limit,
  ) async {
    final out = <int>[];
    final completer = Completer<_BoundedReadResult>();
    late final StreamSubscription<List<int>> sub;
    sub = stream.listen(
      (chunk) {
        if (completer.isCompleted) return;
        final remaining = limit - out.length;
        if (chunk.length > remaining) {
          out.addAll(chunk.sublist(0, remaining));
          unawaited(sub.cancel());
          completer.complete(_BoundedReadResult(bytes: out, overflowed: true));
          return;
        }
        out.addAll(chunk);
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.complete(_BoundedReadResult(bytes: out));
        }
      },
      onError: (Object error, StackTrace _) {
        if (!completer.isCompleted) {
          completer.complete(_BoundedReadResult(bytes: out, error: error));
        }
      },
      cancelOnError: true,
    );
    return completer.future.whenComplete(() => sub.cancel());
  }

  static Future<void> _killProcessTree(Process proc) async {
    try {
      if (Platform.isWindows) {
        await Process.run('taskkill', <String>[
          '/T',
          '/F',
          '/PID',
          '${proc.pid}',
        ]).timeout(const Duration(seconds: 2));
      } else {
        // Best-effort process group kill followed by direct child SIGKILL.
        try {
          await Process.run('kill', <String>['-9', '-${proc.pid}'])
              .timeout(const Duration(seconds: 1));
        } catch (_) {}
        proc.kill(ProcessSignal.sigkill);
      }
    } catch (_) {
      try {
        proc.kill();
      } catch (_) {}
    }
  }
}

final class _ResolvedEgressResult {
  const _ResolvedEgressResult({
    this.addresses = const <InternetAddress>[],
    this.error,
  });

  final List<InternetAddress> addresses;
  final String? error;
}

final class _BoundedReadResult {
  const _BoundedReadResult({
    required this.bytes,
    this.overflowed = false,
    this.error,
  });

  final List<int> bytes;
  final bool overflowed;
  final Object? error;
}

final class _HookTransportResponse {
  const _HookTransportResponse({
    this.bodyJson,
    this.error,
    this.timedOut = false,
  });

  final Map<String, Object?>? bodyJson;
  final String? error;
  final bool timedOut;
}
