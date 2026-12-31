import 'dart:async';
import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'acpd_ffi_bindings.dart';
import 'acpd_mcp_spec.dart';
import 'json_helpers.dart';

/// Exception thrown when an `acpd-ffi` native call fails.
final class AcpdFfiException implements Exception {
  const AcpdFfiException(this.message, {this.notFound = false});

  final String message;
  final bool notFound;

  @override
  String toString() => 'AcpdFfiException: $message';
}

/// Embedded Rust `polyglot-acpd` FFI runtime exposing the Polyglot Node/Hub
/// Protocol v1 engine (`acpd_engine_*`), zero-polling event push callbacks via
/// `NativeCallable.listener`, and declarative YAML provider parsing.
final class AcpdFfiRuntime {
  AcpdFfiRuntime._({
    required this.bindings,
    required this._handle,
  }) {
    _engineCallable = NativeCallable<AcpdEventCallbackNative>.listener(
      _onNativeEngineEvent,
    );
    _engineCallable.keepIsolateAlive = false;
    final ackPtr = bindings.engineSetEventCallback(
      _handle,
      _engineCallable.nativeFunction,
      nullptr,
    );
    bindings.consumeRustString(ackPtr);
  }

  /// Opens `acpd_ffi` and creates a configured Rust `AcpdHandle`.
  /// Returns `null` if the native shared library is unavailable on this system.
  static AcpdFfiRuntime? tryCreate({
    String? libraryPath,
    String? nodeId,
    String? nodeName,
    String? providersDir,
    String? dataDir,
    List<String> manifestsYaml = const <String>[],
    int? coalesceWindowMs,
  }) {
    final bindings = AcpdFfiBindings.tryOpen(explicitPath: libraryPath);
    if (bindings == null) return null;

    final config = <String, Object?>{
      'nodeId': ?nodeId,
      'nodeName': ?nodeName,
      'providersDir': ?providersDir,
      'dataDir': ?dataDir,
      if (manifestsYaml.isNotEmpty) 'manifestsYaml': manifestsYaml,
      'coalesceWindowMs': ?coalesceWindowMs,
    };

    final Pointer<Opaque> handle;
    if (config.isEmpty) {
      handle = bindings.create();
    } else {
      final cfgPtr = jsonEncode(config).toNativeUtf8();
      try {
        handle = bindings.createWithConfig(cfgPtr);
      } finally {
        calloc.free(cfgPtr);
      }
    }
    if (handle == nullptr) {
      throw const AcpdFfiException('Failed to initialize Rust AcpdHandle.');
    }
    return AcpdFfiRuntime._(bindings: bindings, handle: handle);
  }

  final AcpdFfiBindings bindings;
  Pointer<Opaque> _handle;
  bool _disposed = false;

  late final NativeCallable<AcpdEventCallbackNative> _engineCallable;
  final StreamController<Map<String, Object?>> _engineEvents =
      StreamController<Map<String, Object?>>.broadcast();

  bool get isDisposed => _disposed;
  String? get libraryPath => bindings.libraryPath;
  int get protocolVersion => bindings.protocolVersion();

  /// Stream of outgoing Polyglot Node/Hub Protocol v1 envelopes pushed
  /// asynchronously from the embedded Rust `AcpdEngine` with zero polling.
  Stream<Map<String, Object?>> get engineEvents => _engineEvents.stream;

  /// Loads the canonical `polyglot_app` MCP protocol specification from Rust
  /// `acpd-core::mcp` (`ADR 0005`).
  AcpdMcpProtocolSpec loadMcpProtocolSpec() => bindings.loadMcpProtocolSpec();

  /// Validates and canonicalizes a `polyglot_app` MCP `tools/call` invocation
  /// against Rust `acpd-core::mcp` (`ADR 0005`).
  AcpdMcpToolValidationResult validateMcpToolCall(
    String toolName,
    Map<String, Object?> arguments, {
    List<String> enabledExtensions = const <String>[],
  }) => bindings.validateMcpToolCall(
    toolName,
    arguments,
    enabledExtensions: enabledExtensions,
  );

  /// Parses and validates a declarative `spec/providers/*.yaml` manifest via
  /// Rust `acpd-core`.
  Map<String, Object?> parseProviderManifestYaml(String yaml) {
    final yamlPtr = yaml.toNativeUtf8();
    try {
      final raw = bindings.consumeRustString(
        bindings.parseProviderManifestJson(yamlPtr),
      );
      final decoded = requireJsonMap(
        jsonDecode(raw),
        context: 'acpd_parse_provider_manifest_json',
      );
      if (decoded['ok'] != true) {
        throw AcpdFfiException(
          optionalString(decoded, 'error') ?? 'Failed to parse provider YAML',
        );
      }
      return requireJsonMap(
        decoded['manifest'],
        context: 'acpd_parse_provider_manifest_json.manifest',
      );
    } finally {
      calloc.free(yamlPtr);
    }
  }

  /// Resolves an executable using Rust `acpd-core` PATH + fallback-path
  /// template rules.
  String? resolveExecutable(
    String command, {
    List<String> fallbackSearchPaths = const <String>[],
  }) {
    final cmdPtr = command.toNativeUtf8();
    final fbPtr = jsonEncode(fallbackSearchPaths).toNativeUtf8();
    try {
      final raw = bindings.consumeRustString(
        bindings.resolveExecutableJson(cmdPtr, fbPtr),
      );
      final decoded = requireJsonMap(
        jsonDecode(raw),
        context: 'acpd_resolve_executable_json',
      );
      if (decoded['ok'] != true) return null;
      return optionalString(decoded, 'path');
    } finally {
      calloc.free(cmdPtr);
      calloc.free(fbPtr);
    }
  }

  /// Returns the embedded engine's `node.register` Hub Protocol v1 envelope.
  Map<String, Object?> getNodeRegisterEnvelope() {
    _ensureNotDisposed();
    final raw = bindings.consumeRustString(
      bindings.engineRegisterJson(_handle),
    );
    return requireJsonMap(jsonDecode(raw), context: 'acpd_engine_register_json');
  }

  /// Returns the embedded engine's current `node.inventory` Hub Protocol v1 envelope.
  Map<String, Object?> getNodeInventoryEnvelope() {
    _ensureNotDisposed();
    final raw = bindings.consumeRustString(
      bindings.engineInventoryJson(_handle),
    );
    return requireJsonMap(
      jsonDecode(raw),
      context: 'acpd_engine_inventory_json',
    );
  }

  /// Dispatches a Polyglot Node/Hub Protocol v1 envelope into the embedded Rust engine.
  void sendEngineEnvelope(Map<String, Object?> envelope) {
    _ensureNotDisposed();
    final ptr = jsonEncode(envelope).toNativeUtf8();
    try {
      final raw = bindings.consumeRustString(
        bindings.engineSendEnvelope(_handle, ptr),
      );
      final decoded = requireJsonMap(
        jsonDecode(raw),
        context: 'acpd_engine_send_envelope',
      );
      if (decoded['ok'] != true) {
        throw AcpdFfiException(
          optionalString(decoded, 'error') ?? 'Failed to send engine envelope',
        );
      }
    } finally {
      calloc.free(ptr);
    }
  }

  void _onNativeEngineEvent(Pointer<Utf8> eventPtr, Pointer<Void> _) {
    if (eventPtr == nullptr) return;
    final raw = bindings.consumeRustString(eventPtr);
    if (_disposed || _engineEvents.isClosed) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<Object?, Object?>) {
        _engineEvents.add(decoded.cast<String, Object?>());
      }
    } catch (_) {
      // Ignore malformed engine event frames.
    }
  }

  void _ensureNotDisposed() {
    if (_disposed || _handle == nullptr) {
      throw const AcpdFfiException('AcpdFfiRuntime has been disposed.');
    }
  }

  /// Destroys the Rust `AcpdHandle`, terminates all supervised child process trees,
  /// and releases all native callbacks.
  void dispose() {
    if (_disposed) return;
    _disposed = true;

    final clearAck = bindings.engineSetEventCallback(_handle, nullptr, nullptr);
    bindings.consumeRustString(clearAck);

    bindings.destroy(_handle);
    _handle = nullptr;

    _engineCallable.close();
    if (!_engineEvents.isClosed) {
      unawaited(_engineEvents.close());
    }
  }
}
