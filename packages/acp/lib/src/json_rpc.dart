import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'json_helpers.dart';

/// Standard JSON-RPC 2.0 and ACP error codes.
abstract final class AcpErrorCodes {
  static const int parseError = -32700;
  static const int invalidRequest = -32600;
  static const int methodNotFound = -32601;
  static const int invalidParams = -32602;
  static const int internalError = -32603;

  /// ACP-defined error indicating the client must authenticate first.
  static const int authRequired = -32000;

  /// ACP-defined error indicating a requested resource or session was not found.
  static const int resourceNotFound = -32002;
}

/// Direction of a logged wire frame.
enum AcpWireDirection { incoming, outgoing }

/// Raw NDJSON protocol frame emitted for logging/diagnostics.
final class AcpWireLogEntry {
  const AcpWireLogEntry({
    required this.timestamp,
    required this.direction,
    required this.rawLine,
  });

  final DateTime timestamp;
  final AcpWireDirection direction;
  final String rawLine;
}

/// JSON-RPC 2.0 error object.
final class JsonRpcError {
  const JsonRpcError({required this.code, required this.message, this.data});

  factory JsonRpcError.fromJson(Map<String, Object?> json) {
    final code = optionalInt(json, 'code');
    if (code == null) {
      throw const FormatException('Missing integer "code" in JSON-RPC error.');
    }
    return JsonRpcError(
      code: code,
      message: optionalString(json, 'message') ?? 'Unknown JSON-RPC error',
      data: json['data'],
    );
  }

  final int code;
  final String message;
  final Object? data;

  Map<String, Object?> toJson() => <String, Object?>{
    'code': code,
    'message': message,
    if (data != null) 'data': data,
  };

  @override
  String toString() => 'JsonRpcError($code: $message)';
}

/// Base exception for ACP transport and protocol errors.
sealed class AcpException implements Exception {
  const AcpException(this.message);
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// Error returned by the remote ACP agent in a JSON-RPC error response.
final class AcpRpcException extends AcpException {
  AcpRpcException({required this.method, required this.error})
    : super('ACP "$method" failed (${error.code}): ${error.message}');

  final String method;
  final JsonRpcError error;

  /// Whether this error indicates missing or expired authentication.
  bool get isAuthRequired {
    if (error.code == AcpErrorCodes.authRequired) return true;
    final lower = error.message.toLowerCase();
    return lower.contains('auth') ||
        lower.contains('login') ||
        lower.contains('sign in') ||
        lower.contains('unauthorized') ||
        lower.contains('unauthenticated');
  }
}

/// Transport-level error (closed stream, malformed JSON, unexpected EOF).
final class AcpTransportException extends AcpException {
  const AcpTransportException(super.message, {this.cause});

  final Object? cause;
}

/// Incoming JSON-RPC notification (no `id`).
final class JsonRpcNotification {
  const JsonRpcNotification({required this.method, this.params});

  final String method;
  final Map<String, Object?>? params;
}

/// Incoming JSON-RPC request from the remote agent (has both `id` and `method`).
final class JsonRpcIncomingRequest {
  const JsonRpcIncomingRequest({
    required this.id,
    required this.method,
    this.params,
  });

  /// JSON-RPC request ID (integer or string per JSON-RPC 2.0).
  final Object id;
  final String method;
  final Map<String, Object?>? params;
}

/// Handler for an incoming JSON-RPC request sent by the agent to the client.
///
/// Returns the `result` payload map, or throws [JsonRpcError] to reply with a
/// structured JSON-RPC error.
typedef JsonRpcRequestHandler = Future<Map<String, Object?>> Function(
  JsonRpcIncomingRequest request,
);

/// Bidirectional NDJSON JSON-RPC 2.0 peer over raw byte or line streams.
final class JsonRpcPeer {
  /// Creates a peer reading UTF-8 NDJSON lines from [incomingBytes] and writing
  /// UTF-8 NDJSON lines to [outgoingSink].
  factory JsonRpcPeer.fromByteStreams({
    required Stream<List<int>> incomingBytes,
    required StreamSink<List<int>> outgoingSink,
    DateTime Function()? clock,
  }) {
    final lines = incomingBytes
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    return JsonRpcPeer(
      incomingLines: lines,
      writeLine: (line) {
        outgoingSink.add(utf8.encode('$line\n'));
      },
      onCloseOutgoing: outgoingSink.close,
      clock: clock,
    );
  }

  /// Creates a peer over pre-framed NDJSON [incomingLines] and a [writeLine]
  /// callback.
  JsonRpcPeer({
    required Stream<String> incomingLines,
    required this._writeLine,
    this._onCloseOutgoing,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    _subscription = incomingLines.listen(
      _handleLine,
      onError: _handleStreamError,
      onDone: _handleStreamDone,
      cancelOnError: false,
    );
  }

  final void Function(String line) _writeLine;
  final Future<void> Function()? _onCloseOutgoing;
  final DateTime Function() _clock;

  final Map<Object, _PendingRequest> _pending = <Object, _PendingRequest>{};
  final Map<String, JsonRpcRequestHandler> _requestHandlers =
      <String, JsonRpcRequestHandler>{};
  final Queue<void Function()> _inboundQueue = Queue<void Function()>();
  bool _inboundDrainScheduled = false;

  // Delivered synchronously from inside [_drainNextInbound] (which already runs
  // on a microtask) so notifications finish reducing before the next queued
  // inbound request, response, or EOF frame executes.
  final StreamController<JsonRpcNotification> _notifications =
      StreamController<JsonRpcNotification>.broadcast(sync: true);
  final StreamController<AcpWireLogEntry> _wireLogs =
      StreamController<AcpWireLogEntry>.broadcast();
  final StreamController<AcpTransportException> _protocolErrors =
      StreamController<AcpTransportException>.broadcast();
  final Completer<void> _doneCompleter = Completer<void>();

  late final StreamSubscription<String> _subscription;
  int _nextId = 1;
  bool _closed = false;

  /// Stream of incoming JSON-RPC notifications from the remote peer.
  Stream<JsonRpcNotification> get notifications => _notifications.stream;

  /// Stream of raw incoming and outgoing NDJSON lines for diagnostics/Log tab.
  Stream<AcpWireLogEntry> get wireLogs => _wireLogs.stream;

  /// Stream of non-fatal parse/framing errors from malformed lines.
  Stream<AcpTransportException> get protocolErrors => _protocolErrors.stream;

  /// Completes when the underlying incoming stream ends or [close] is called.
  Future<void> get done => _doneCompleter.future;

  /// Whether this peer has been closed.
  bool get isClosed => _closed;

  /// Registers a handler for incoming agent requests with [method].
  void registerRequestHandler(String method, JsonRpcRequestHandler handler) {
    _requestHandlers[method] = handler;
  }

  /// Sends a JSON-RPC request and awaits its `result` map.
  Future<Map<String, Object?>> sendRequest(
    String method, [
    Map<String, Object?>? params,
  ]) {
    if (_closed) {
      return Future<Map<String, Object?>>.error(
        const AcpTransportException('Cannot send request on closed ACP peer.'),
      );
    }

    final id = _nextId++;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = _PendingRequest(method: method, completer: completer);

    _sendJson(<String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': ?params,
    });

    return completer.future;
  }

  /// Sends a fire-and-forget JSON-RPC notification.
  void sendNotification(String method, [Map<String, Object?>? params]) {
    if (_closed) {
      throw const AcpTransportException(
        'Cannot send notification on closed ACP peer.',
      );
    }
    _sendJson(<String, Object?>{
      'jsonrpc': '2.0',
      'method': method,
      'params': ?params,
    });
  }

  void _sendJson(Map<String, Object?> payload) {
    final line = jsonEncode(payload);
    _emitWireLog(AcpWireDirection.outgoing, line);
    try {
      _writeLine(line);
    } catch (error) {
      throw AcpTransportException(
        'Failed to write ACP message to transport: $error',
        cause: error,
      );
    }
  }

  void _emitWireLog(AcpWireDirection direction, String line) {
    if (_wireLogs.isClosed) return;
    _wireLogs.add(
      AcpWireLogEntry(timestamp: _clock(), direction: direction, rawLine: line),
    );
  }

  void _handleLine(String rawLine) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty) return;

    _emitWireLog(AcpWireDirection.incoming, trimmed);

    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException catch (error) {
      _reportProtocolError(
        AcpTransportException(
          'Malformed JSON from agent: ${error.message}',
          cause: error,
        ),
      );
      return;
    }

    if (decoded is! Map<Object?, Object?>) {
      _reportProtocolError(
        AcpTransportException(
          'Expected JSON-RPC object, got ${decoded.runtimeType}.',
        ),
      );
      return;
    }

    final map = requireJsonMap(decoded, context: 'JSON-RPC message');
    final hasId = map.containsKey('id') && map['id'] != null;
    final method = optionalString(map, 'method');

    if (method != null && hasId) {
      final requestId = map['id']!;
      final params = map['params'];
      _enqueueInbound(
        () => unawaited(_handleIncomingRequest(requestId, method, params)),
      );
      return;
    }

    if (method != null) {
      final params = map['params'];
      _enqueueInbound(() => _handleIncomingNotification(method, params));
      return;
    }

    if (hasId) {
      final responseId = map['id']!;
      _enqueueInbound(() => _handleIncomingResponse(responseId, map));
      return;
    }

    _reportProtocolError(
      const AcpTransportException(
        'Received JSON-RPC object without method or id.',
      ),
    );
  }

  /// Enqueues an inbound frame action on a single FIFO microtask queue so
  /// notifications, incoming request prologues, responses, and EOF run in
  /// strict wire order without ever blocking on long-running request handlers.
  void _enqueueInbound(void Function() action) {
    if (_closed) return;
    _inboundQueue.add(action);
    if (!_inboundDrainScheduled) {
      _inboundDrainScheduled = true;
      scheduleMicrotask(_drainNextInbound);
    }
  }

  void _drainNextInbound() {
    _inboundDrainScheduled = false;
    if (_closed || _inboundQueue.isEmpty) return;
    final next = _inboundQueue.removeFirst();
    try {
      next();
    } finally {
      if (!_closed && _inboundQueue.isNotEmpty && !_inboundDrainScheduled) {
        _inboundDrainScheduled = true;
        scheduleMicrotask(_drainNextInbound);
      }
    }
  }

  void _handleIncomingNotification(String method, Object? rawParams) {
    if (_notifications.isClosed) return;
    try {
      final params = optionalJsonMap(
        rawParams,
        context: 'notification "$method"',
      );
      _notifications.add(JsonRpcNotification(method: method, params: params));
    } on FormatException catch (error) {
      _reportProtocolError(
        AcpTransportException(
          'Invalid params for notification "$method": ${error.message}',
          cause: error,
        ),
      );
    }
  }

  Future<void> _handleIncomingRequest(
    Object id,
    String method,
    Object? rawParams,
  ) async {
    final handler = _requestHandlers[method];
    if (handler == null) {
      _trySendError(
        id,
        JsonRpcError(
          code: AcpErrorCodes.methodNotFound,
          message: 'Client does not implement method "$method".',
        ),
      );
      return;
    }

    final Map<String, Object?>? params;
    try {
      params = optionalJsonMap(rawParams, context: 'request "$method"');
    } on FormatException catch (error) {
      _trySendError(
        id,
        JsonRpcError(code: AcpErrorCodes.invalidParams, message: error.message),
      );
      return;
    }

    try {
      final result = await handler(
        JsonRpcIncomingRequest(id: id, method: method, params: params),
      );
      if (!_closed) {
        _sendJson(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': result,
        });
      }
    } on JsonRpcError catch (error) {
      _trySendError(id, error);
    } catch (error) {
      _trySendError(
        id,
        JsonRpcError(
          code: AcpErrorCodes.internalError,
          message: 'Client handler for "$method" failed: $error',
        ),
      );
    }
  }

  void _trySendError(Object id, JsonRpcError error) {
    if (_closed) return;
    try {
      _sendJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': error.toJson(),
      });
    } on AcpTransportException catch (transportError) {
      _reportProtocolError(transportError);
    }
  }

  void _handleIncomingResponse(Object id, Map<String, Object?> map) {
    final pending = _pending.remove(id);
    if (pending == null) {
      _reportProtocolError(
        AcpTransportException(
          'Received response for unknown request id "$id".',
        ),
      );
      return;
    }

    final rawError = map['error'];
    if (rawError != null) {
      try {
        final errMap = requireJsonMap(rawError, context: 'JSON-RPC error');
        final rpcError = JsonRpcError.fromJson(errMap);
        pending.completer.completeError(
          AcpRpcException(method: pending.method, error: rpcError),
        );
      } on FormatException catch (error) {
        pending.completer.completeError(
          AcpTransportException(
            'Malformed error response for "${pending.method}": ${error.message}',
            cause: error,
          ),
        );
      }
      return;
    }

    final rawResult = map['result'];
    if (rawResult == null) {
      pending.completer.complete(const <String, Object?>{});
      return;
    }
    try {
      final resultMap = requireJsonMap(
        rawResult,
        context: 'result of "${pending.method}"',
      );
      pending.completer.complete(resultMap);
    } on FormatException catch (error) {
      pending.completer.completeError(
        AcpTransportException(
          'Invalid result for "${pending.method}": ${error.message}',
          cause: error,
        ),
      );
    }
  }

  void _reportProtocolError(AcpTransportException error) {
    if (!_protocolErrors.isClosed) {
      _protocolErrors.add(error);
    }
  }

  void _handleStreamError(Object error, StackTrace stackTrace) {
    _reportProtocolError(
      AcpTransportException('Incoming ACP stream error: $error', cause: error),
    );
  }

  void _handleStreamDone() {
    _enqueueInbound(_finishStreamDone);
  }

  void _finishStreamDone() {
    if (_closed) return;
    _failPendingRequests(
      const AcpTransportException(
        'ACP connection closed before response arrived.',
      ),
    );
    _closed = true;
    _inboundQueue.clear();
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
    unawaited(_closeControllers());
  }

  void _failPendingRequests(AcpTransportException error) {
    if (_pending.isEmpty) return;
    final requests = _pending.values.toList(growable: false);
    _pending.clear();
    for (final request in requests) {
      if (!request.completer.isCompleted) {
        request.completer.completeError(error);
      }
    }
  }

  /// Closes the peer, fails any in-flight requests, and closes streams.
  Future<void> close() async {
    if (_closed) {
      await _closeControllers();
      return;
    }
    _closed = true;
    _inboundQueue.clear();
    _failPendingRequests(
      const AcpTransportException('ACP peer closed while request was pending.'),
    );
    await _subscription.cancel();
    if (_onCloseOutgoing != null) {
      try {
        await _onCloseOutgoing();
      } catch (_) {
        // Ignore broken-pipe errors when the child process already exited.
      }
    }
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
    await _closeControllers();
  }

  Future<void> _closeControllers() async {
    if (!_notifications.isClosed) await _notifications.close();
    if (!_wireLogs.isClosed) await _wireLogs.close();
    if (!_protocolErrors.isClosed) await _protocolErrors.close();
  }
}

final class _PendingRequest {
  const _PendingRequest({required this.method, required this.completer});

  final String method;
  final Completer<Map<String, Object?>> completer;
}
