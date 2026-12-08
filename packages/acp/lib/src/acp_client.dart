import 'dart:async';

import 'json_helpers.dart';
import 'json_rpc.dart';
import 'protocol_types.dart';
import 'session_updates.dart';

/// Callback invoked when the agent sends `session/request_permission`.
typedef PermissionRequestHandler = Future<PermissionOutcome> Function(
  PermissionRequest request,
);

/// Callback invoked when the agent sends `elicitation/create` (`form` or `url`).
typedef ElicitationRequestHandler = Future<ElicitationResponse> Function(
  ElicitationRequest request,
);

/// Typed client for speaking the Agent Client Protocol (ACP) over [JsonRpcPeer].
final class AcpClient {
  /// Creates an [AcpClient] backed by raw stdio byte streams.
  factory AcpClient.fromByteStreams({
    required Stream<List<int>> incomingBytes,
    required StreamSink<List<int>> outgoingSink,
    PermissionRequestHandler? onPermissionRequest,
    ElicitationRequestHandler? onElicitationRequest,
    DateTime Function()? clock,
  }) => AcpClient(
    peer: JsonRpcPeer.fromByteStreams(
      incomingBytes: incomingBytes,
      outgoingSink: outgoingSink,
      clock: clock,
    ),
    onPermissionRequest: onPermissionRequest,
    onElicitationRequest: onElicitationRequest,
  );

  /// Creates an [AcpClient] over an existing [JsonRpcPeer].
  AcpClient({
    required this._peer,
    this._onPermissionRequest,
    this._onElicitationRequest,
  }) {
    _peer.registerRequestHandler(
      'session/request_permission',
      _handlePermissionRequest,
    );
    _peer.registerRequestHandler(
      'elicitation/create',
      _handleElicitationRequest,
    );
    _peer.registerRequestHandler(
      '_x.ai/ask_user_question',
      _handleGrokAskUserQuestion,
    );
    _notificationSub = _peer.notifications.listen(
      _handleNotification,
      onDone: () {
        if (!_updates.isClosed) {
          unawaited(_updates.close());
        }
        if (!_elicitationCompletions.isClosed) {
          unawaited(_elicitationCompletions.close());
        }
      },
    );
  }

  final JsonRpcPeer _peer;
  PermissionRequestHandler? _onPermissionRequest;
  ElicitationRequestHandler? _onElicitationRequest;
  // Forwarded synchronously from [JsonRpcPeer.notifications] (which itself
  // drains from a microtask FIFO queue) so `session/update` and
  // `elicitation/complete` listeners always run before subsequent inbound
  // requests or RPC responses in the same wire burst.
  final StreamController<SessionUpdateEvent> _updates =
      StreamController<SessionUpdateEvent>.broadcast(sync: true);
  final StreamController<ElicitationCompleteEvent> _elicitationCompletions =
      StreamController<ElicitationCompleteEvent>.broadcast(sync: true);
  final StreamController<AcpTransportException> _parseErrors =
      StreamController<AcpTransportException>.broadcast();
  late final StreamSubscription<JsonRpcNotification> _notificationSub;

  /// Stream of typed `session/update` notifications from the agent.
  Stream<SessionUpdateEvent> get updates => _updates.stream;

  /// Stream of `elicitation/complete` notifications from the agent.
  Stream<ElicitationCompleteEvent> get elicitationCompletions =>
      _elicitationCompletions.stream;

  /// Stream of raw incoming and outgoing NDJSON lines.
  Stream<AcpWireLogEntry> get wireLogs => _peer.wireLogs;

  /// Stream of non-fatal transport or notification parsing errors.
  Stream<AcpTransportException> get protocolErrors =>
      _StreamGroup.merge([_peer.protocolErrors, _parseErrors.stream]);

  /// Completes when the underlying transport disconnects or [close] is called.
  Future<void> get done => _peer.done;

  /// Whether the underlying peer is closed.
  bool get isClosed => _peer.isClosed;

  /// Sets or replaces the handler for incoming `session/request_permission` calls.
  set onPermissionRequest(PermissionRequestHandler? handler) {
    _onPermissionRequest = handler;
  }

  /// Sets or replaces the handler for incoming `elicitation/create` calls.
  set onElicitationRequest(ElicitationRequestHandler? handler) {
    _onElicitationRequest = handler;
  }

  /// Performs the initial ACP capability negotiation (`initialize`).
  Future<InitializeResult> initialize({
    int protocolVersion = acpProtocolVersion,
    ClientCapabilities clientCapabilities = const ClientCapabilities(),
    ClientInfo? clientInfo,
  }) async {
    final raw = await _peer.sendRequest(
      'initialize',
      InitializeParams(
        protocolVersion: protocolVersion,
        clientCapabilities: clientCapabilities,
        clientInfo: clientInfo,
      ).toJson(),
    );
    return InitializeResult.fromJson(raw);
  }

  /// Triggers an agent-offered authentication method (`authenticate`).
  Future<void> authenticate({
    required String methodId,
    Map<String, Object?>? meta,
  }) async {
    await _peer.sendRequest('authenticate', <String, Object?>{
      'methodId': methodId,
      '_meta': ?meta,
    });
  }

  /// Signs out of the current agent account (`logout`).
  Future<void> logout() async {
    await _peer.sendRequest('logout', const <String, Object?>{});
  }

  /// Starts a new session in [cwd] (`session/new`).
  Future<SessionNewResult> newSession({
    required String cwd,
    List<Map<String, Object?>> mcpServers = const [],
    Object? systemPrompt,
  }) async {
    final raw = await _peer.sendRequest(
      'session/new',
      SessionNewParams(
        cwd: cwd,
        mcpServers: mcpServers,
        systemPrompt: systemPrompt,
      ).toJson(),
    );
    return SessionNewResult.fromJson(raw);
  }

  /// Resumes a previously created session without replaying history (`session/resume`).
  Future<SessionNewResult> resumeSession({
    required String sessionId,
    required String cwd,
    List<Map<String, Object?>> mcpServers = const [],
    Object? systemPrompt,
  }) async {
    final raw = await _peer.sendRequest('session/resume', <String, Object?>{
      'sessionId': sessionId,
      'cwd': cwd,
      'mcpServers': mcpServers,
      'systemPrompt': ?systemPrompt,
    });
    return SessionNewResult.fromJson(raw, fallbackSessionId: sessionId);
  }

  /// Loads a previously created session with history replay (`session/load`).
  Future<SessionNewResult> loadSession({
    required String sessionId,
    required String cwd,
    List<Map<String, Object?>> mcpServers = const [],
    Object? systemPrompt,
  }) async {
    final raw = await _peer.sendRequest('session/load', <String, Object?>{
      'sessionId': sessionId,
      'cwd': cwd,
      'mcpServers': mcpServers,
      'systemPrompt': ?systemPrompt,
    });
    return SessionNewResult.fromJson(raw, fallbackSessionId: sessionId);
  }

  /// Forks an existing session on the agent side (`session/fork`).
  Future<SessionNewResult> forkSession({
    required String sessionId,
    required String cwd,
    List<Map<String, Object?>> mcpServers = const [],
  }) async {
    final raw = await _peer.sendRequest('session/fork', <String, Object?>{
      'sessionId': sessionId,
      'cwd': cwd,
      'mcpServers': mcpServers,
    });
    return SessionNewResult.fromJson(raw);
  }

  /// Lists sessions known to the agent (`session/list`).
  Future<SessionListResult> listSessions({String? cwd, String? cursor}) async {
    final raw = await _peer.sendRequest('session/list', <String, Object?>{
      'cwd': ?cwd,
      'cursor': ?cursor,
    });
    return SessionListResult.fromJson(raw);
  }

  /// Closes a session cleanly on the agent side (`session/close`).
  Future<void> closeSession({required String sessionId}) async {
    await _peer.sendRequest('session/close', <String, Object?>{
      'sessionId': sessionId,
    });
  }

  /// Sends a prompt turn to [sessionId] (`session/prompt`).
  Future<SessionPromptResult> prompt({
    required String sessionId,
    required List<ContentBlock> prompt,
  }) async {
    final raw = await _peer.sendRequest('session/prompt', <String, Object?>{
      'sessionId': sessionId,
      'prompt': prompt.map((block) => block.toJson()).toList(growable: false),
    });
    return SessionPromptResult.fromJson(raw);
  }

  /// Requests cooperative cancellation of the active turn (`session/cancel`).
  void cancel({required String sessionId}) {
    _peer.sendNotification('session/cancel', <String, Object?>{
      'sessionId': sessionId,
    });
  }

  /// Sends a native mid-turn steering prompt (`session/steer` or provider
  /// extension method) when supported by the connected agent.
  ///
  /// Returns `true` if accepted by the server, or `false` if the server
  /// responds with `-32601 Method not found` so callers can fall back cleanly
  /// to universal cancel-and-send.
  Future<bool> steerPrompt({
    required String sessionId,
    required List<ContentBlock> prompt,
    String method = 'session/steer',
  }) async {
    try {
      await _peer.sendRequest(method, <String, Object?>{
        'sessionId': sessionId,
        'prompt': prompt.map((block) => block.toJson()).toList(growable: false),
      });
      return true;
    } on AcpRpcException catch (err) {
      if (err.error.code == AcpErrorCodes.methodNotFound) {
        return false;
      }
      rethrow;
    }
  }

  /// Updates a session configuration option (`session/set_config_option`).
  Future<SetConfigOptionResult> setConfigOption({
    required String sessionId,
    required String configId,
    required String value,
  }) async {
    final raw = await _peer.sendRequest(
      'session/set_config_option',
      <String, Object?>{
        'sessionId': sessionId,
        'configId': configId,
        'value': value,
      },
    );
    return SetConfigOptionResult.fromJson(raw);
  }

  /// Sets the model using the legacy `session/set_model` method for agents that
  /// advertise `models` without `configOptions`.
  Future<void> setModel({
    required String sessionId,
    required String modelId,
  }) async {
    await _peer.sendRequest('session/set_model', <String, Object?>{
      'sessionId': sessionId,
      'modelId': modelId,
    });
  }

  /// Sets the execution mode using `session/set_mode`.
  Future<void> setMode({
    required String sessionId,
    required String modeId,
  }) async {
    await _peer.sendRequest('session/set_mode', <String, Object?>{
      'sessionId': sessionId,
      'modeId': modeId,
    });
  }

  /// Sends a provider-specific ACP extension RPC request (e.g. `_x.ai/billing`,
  /// `_x.ai/auth/info`).
  Future<Map<String, Object?>> sendExtensionRequest(
    String method, [
    Map<String, Object?> params = const <String, Object?>{},
  ]) => _peer.sendRequest(method, params);

  /// Sends a structured autonomous goal control action (`set`, `pause`,
  /// `resume`, `clear`) via the AIR `_session/goal` RPC, falling back cleanly
  /// to `_codex/session/goal_control` if the server uses the legacy alias.
  ///
  /// Returns a [GoalControlResult] with `accepted: true` even when the server
  /// acknowledges with `{}` (as `codex-acp` does).
  Future<GoalControlResult> controlGoal({
    required String sessionId,
    required String action,
    String? objective,
    int? tokenBudget,
  }) async {
    final params = <String, Object?>{
      'sessionId': sessionId,
      'action': action,
      'objective': ?objective,
      'tokenBudget': ?tokenBudget,
    };
    Map<String, Object?> raw;
    try {
      raw = await _peer.sendRequest('_session/goal', params);
    } on AcpRpcException catch (err) {
      if (err.error.code != AcpErrorCodes.methodNotFound) rethrow;
      raw = await _peer.sendRequest('_codex/session/goal_control', params);
    }
    if (raw['goal'] is Map<Object?, Object?> ||
        raw.containsKey('status') ||
        raw.containsKey('state')) {
      return GoalControlResult(
        accepted: true,
        snapshot: GoalSnapshot.fromJson(raw),
      );
    }
    return const GoalControlResult(accepted: true);
  }

  void _handleNotification(JsonRpcNotification notification) {
    if (notification.method == 'elicitation/complete') {
      final params = notification.params;
      if (params != null) {
        try {
          final event = ElicitationCompleteEvent.fromJson(params);
          if (!_elicitationCompletions.isClosed) {
            _elicitationCompletions.add(event);
          }
        } on FormatException catch (error) {
          _emitParseError(
            AcpTransportException(
              'Failed to parse elicitation/complete: ${error.message}',
              cause: error,
            ),
          );
        }
      }
      return;
    }
    if (notification.method == '_x.ai/session/update' ||
        notification.method == '_x.ai/session_notification') {
      final params = notification.params;
      if (params != null && params['update'] is Map<Object?, Object?>) {
        try {
          final event = SessionUpdateEvent.fromJson(params);
          if (!_updates.isClosed) {
            _updates.add(event);
          }
        } on FormatException catch (error) {
          _emitParseError(
            AcpTransportException(
              'Failed to parse ${notification.method}: ${error.message}',
              cause: error,
            ),
          );
        }
      }
      return;
    }
    if (notification.method != 'session/update') return;
    final params = notification.params;
    if (params == null) {
      _emitParseError(
        const AcpTransportException(
          'Received session/update with null params.',
        ),
      );
      return;
    }
    try {
      final event = SessionUpdateEvent.fromJson(params);
      if (!_updates.isClosed) {
        _updates.add(event);
      }
    } on FormatException catch (error) {
      _emitParseError(
        AcpTransportException(
          'Failed to parse session/update: ${error.message}',
          cause: error,
        ),
      );
    }
  }

  Future<Map<String, Object?>> _handlePermissionRequest(
    JsonRpcIncomingRequest request,
  ) async {
    final params = request.params;
    if (params == null) {
      throw const JsonRpcError(
        code: AcpErrorCodes.invalidParams,
        message: 'Missing params for session/request_permission.',
      );
    }
    final parsed = PermissionRequest.fromJson(params);
    final handler = _onPermissionRequest;
    if (handler == null) {
      return const PermissionCancelled().toResponseJson();
    }
    final outcome = await handler(parsed);
    return outcome.toResponseJson();
  }

  Future<Map<String, Object?>> _handleElicitationRequest(
    JsonRpcIncomingRequest request,
  ) async {
    final params = request.params;
    if (params == null) {
      throw const JsonRpcError(
        code: AcpErrorCodes.invalidParams,
        message: 'Missing params for elicitation/create.',
      );
    }
    final parsed = ElicitationRequest.fromJson(params);
    final handler = _onElicitationRequest;
    if (handler == null) {
      return const ElicitationResponse.cancel().toResponseJson();
    }
    final outcome = await handler(parsed);
    return outcome.toResponseJson();
  }

  /// Bridges Grok Build's `_x.ai/ask_user_question` client RPC onto Polyglot's
  /// standard [ElicitationRequestHandler] and translates the user's response
  /// back into Grok's `{outcome: "accepted", answers: {question: answer}}`
  /// wire schema.
  Future<Map<String, Object?>> _handleGrokAskUserQuestion(
    JsonRpcIncomingRequest request,
  ) async {
    final params = request.params;
    if (params == null) {
      throw const JsonRpcError(
        code: AcpErrorCodes.invalidParams,
        message: 'Missing params for _x.ai/ask_user_question.',
      );
    }
    final handler = _onElicitationRequest;
    if (handler == null) {
      return const <String, Object?>{'outcome': 'cancelled'};
    }

    final rawQuestions = params['questions'];
    final properties = <String, Object?>{};
    final questionKeys = <String>[];

    if (rawQuestions is List<Object?>) {
      for (var i = 0; i < rawQuestions.length; i++) {
        final rawQ = rawQuestions[i];
        if (rawQ is! Map<Object?, Object?>) continue;
        final questionText = (rawQ['question'] as String?)?.trim();
        if (questionText == null || questionText.isEmpty) continue;

        final header = (rawQ['header'] as String?)?.trim();
        final multiSelect =
            rawQ['multiSelect'] == true || rawQ['multi_select'] == true;
        final rawOptions = rawQ['options'];
        final oneOf = <Map<String, Object?>>[];
        if (rawOptions is List<Object?>) {
          for (final rawOpt in rawOptions) {
            if (rawOpt is String && rawOpt.trim().isNotEmpty) {
              final label = rawOpt.trim();
              oneOf.add(<String, Object?>{'const': label, 'title': label});
            } else if (rawOpt is Map<Object?, Object?>) {
              final label =
                  (rawOpt['label'] as String?)?.trim() ??
                  (rawOpt['value'] as String?)?.trim();
              if (label == null || label.isEmpty) continue;
              final desc = (rawOpt['description'] as String?)?.trim();
              oneOf.add(<String, Object?>{
                'const': label,
                'title': label,
                if (desc != null && desc.isNotEmpty) 'description': desc,
              });
            }
          }
        }

        final prop = <String, Object?>{
          'title': questionText,
          if (header != null && header.isNotEmpty) 'description': header,
        };
        if (multiSelect) {
          prop['type'] = 'array';
          prop['items'] = <String, Object?>{
            'type': 'string',
            if (oneOf.isNotEmpty) 'oneOf': oneOf,
          };
        } else {
          prop['type'] = 'string';
          if (oneOf.isNotEmpty) prop['oneOf'] = oneOf;
        }
        properties[questionText] = prop;
        questionKeys.add(questionText);
      }
    }

    final parsed = ElicitationRequest(
      mode: 'form',
      message: '',
      sessionId: optionalString(params, 'sessionId'),
      toolCallId: optionalString(params, 'toolCallId'),
      elicitationId: optionalString(params, 'toolCallId'),
      requestedSchema: <String, Object?>{
        'type': 'object',
        'properties': properties,
      },
      meta: const <String, Object?>{'x.ai/ask_user_question': true},
    );

    final outcome = await handler(parsed);
    if (outcome.action != ElicitationAction.accept) {
      return const <String, Object?>{'outcome': 'cancelled'};
    }

    final answers = <String, String>{};
    final content = outcome.content ?? const <String, Object?>{};
    for (final key in questionKeys) {
      final rawVal = content[key];
      if (rawVal is String && rawVal.trim().isNotEmpty) {
        answers[key] = rawVal.trim();
      } else if (rawVal is List<Object?>) {
        final joined = rawVal
            .map((e) => e?.toString().trim() ?? '')
            .where((s) => s.isNotEmpty)
            .join(', ');
        if (joined.isNotEmpty) answers[key] = joined;
      }
    }
    return <String, Object?>{'outcome': 'accepted', 'answers': answers};
  }

  void _emitParseError(AcpTransportException error) {
    if (!_parseErrors.isClosed) {
      _parseErrors.add(error);
    }
  }

  /// Closes the ACP client and underlying JSON-RPC peer.
  Future<void> close() async {
    await _notificationSub.cancel();
    await _peer.close();
    if (!_updates.isClosed) await _updates.close();
    if (!_elicitationCompletions.isClosed) {
      await _elicitationCompletions.close();
    }
    if (!_parseErrors.isClosed) await _parseErrors.close();
  }
}

/// Minimal dependency-free broadcast stream merger.
abstract final class _StreamGroup {
  static Stream<T> merge<T>(List<Stream<T>> streams) {
    late final StreamController<T> controller;
    final subscriptions = <StreamSubscription<T>>[];

    controller = StreamController<T>.broadcast(
      onListen: () {
        var remaining = streams.length;
        for (final stream in streams) {
          subscriptions.add(
            stream.listen(
              controller.add,
              onError: controller.addError,
              onDone: () {
                remaining--;
                if (remaining == 0 && !controller.isClosed) {
                  unawaited(controller.close());
                }
              },
            ),
          );
        }
      },
      onCancel: () async {
        for (final sub in subscriptions) {
          await sub.cancel();
        }
        subscriptions.clear();
      },
    );
    return controller.stream;
  }
}
