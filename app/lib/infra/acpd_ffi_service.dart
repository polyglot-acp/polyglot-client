import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import 'log_buffer.dart';

/// Canonical internal engine `nodeId` used by Desktop's embedded Rust `acpd-ffi`
/// runtime. Shared as a single source of truth across `AcpdFfiService`,
/// `AcpdEngineBridge`, `HubRelayService`, and `RelayHostHandler`.
const String kDesktopLocalEngineNodeId = 'desktop-ffi';

/// Host infrastructure adapter managing the embedded Rust `polyglot-acpd` FFI
/// runtime (`acpd_ffi.dll` / `libacpd_ffi.dylib` / `libacpd_ffi.so`).
///
/// Origin: ADR 0005 / ADR 0006 / ADR 0010 (Phase 1 — relocated from `services/`
/// to `infra/` so `agents/` and `services/` share native FFI bootstrap without
/// upward layer imports).
///
/// Exposes the Node/Hub Protocol v1 engine (`acpd_engine_*`) with zero-polling
/// event push callbacks ([engineEvents], [sendEngineEnvelope],
/// [getNodeRegisterEnvelope], [getNodeInventoryEnvelope]) plus declarative
/// `spec/providers/*.yaml` manifest parsing.
final class AcpdFfiService extends ChangeNotifier {
  AcpdFfiService({
    AcpdFfiRuntime? runtime,
    String nodeId = kDesktopLocalEngineNodeId,
    this.logBuffer,
  }) : _runtime = runtime, // ignore: prefer_initializing_formals
       nodeId = nodeId.trim().isNotEmpty
           ? nodeId.trim()
           : kDesktopLocalEngineNodeId;

  /// Attempts to open the native `acpd-ffi` library and initialize an embedded
  /// Rust runtime. Returns an unavailable (no-op) service if the shared library
  /// is not present on disk or disabled via `POLYGLOT_DISABLE_ACPD_FFI=1`.
  factory AcpdFfiService.initialize({
    String? libraryPath,
    String? dataDir,
    String? providersDir,
    String nodeId = kDesktopLocalEngineNodeId,
    String? nodeName,
    LogBuffer? logBuffer,
    bool registerAsShared = true,
  }) {
    final resolvedNodeId = nodeId.trim().isNotEmpty
        ? nodeId.trim()
        : kDesktopLocalEngineNodeId;
    final disabled =
        (Platform.environment['POLYGLOT_DISABLE_ACPD_FFI'] ?? '').trim() == '1';
    AcpdFfiRuntime? runtime;
    if (!kIsWeb && !disabled) {
      try {
        runtime = AcpdFfiRuntime.tryCreate(
          libraryPath: libraryPath,
          dataDir: dataDir,
          providersDir: providersDir,
          nodeId: resolvedNodeId,
          nodeName: nodeName,
        );
      } catch (err) {
        logBuffer?.add(
          LogSource.app,
          'Rust acpd-ffi initialization failed ($err); falling back to Dart ACP transport.',
          tag: 'acpd-ffi',
        );
      }
    }
    final service = AcpdFfiService(
      runtime: runtime,
      nodeId: resolvedNodeId,
      logBuffer: logBuffer,
    );
    if (runtime != null) {
      logBuffer?.add(
        LogSource.app,
        'Loaded Rust acpd-ffi (protocol v${runtime.protocolVersion}) from ${runtime.libraryPath ?? 'system path'}.',
        tag: 'acpd-ffi',
      );
    }
    if (registerAsShared) {
      _shared = service;
    }
    return service;
  }

  static AcpdFfiService? _shared;

  /// Process-wide active [AcpdFfiService] installed by `PolyglotApp`.
  static AcpdFfiService? get shared => _shared;

  /// Returns the shared [AcpdFfiRuntime] if initialized and live, or lazily
  /// probes the native library once when running outside `PolyglotApp` (e.g. CLI
  /// or integration tests) unless `POLYGLOT_DISABLE_ACPD_FFI=1`.
  static AcpdFfiRuntime? trySharedRuntime() {
    final current = _shared;
    if (current != null) {
      return current.isAvailable ? current._runtime : null;
    }
    if (kIsWeb ||
        (Platform.environment['POLYGLOT_DISABLE_ACPD_FFI'] ?? '').trim() ==
            '1') {
      return null;
    }
    final initialized = AcpdFfiService.initialize(
      nodeId: kDesktopLocalEngineNodeId,
      registerAsShared: true,
    );
    return initialized.isAvailable ? initialized._runtime : null;
  }

  /// Replaces the shared service instance (used in tests and app teardown).
  static void setShared(AcpdFfiService? service) {
    _shared = service;
  }

  AcpdFfiRuntime? _runtime;

  /// Effective internal `nodeId` passed to the embedded Rust `acpd-ffi` engine.
  final String nodeId;
  final LogBuffer? logBuffer;
  bool _disposed = false;

  /// Underlying Rust FFI runtime, or `null` when running in pure-Dart fallback mode.
  AcpdFfiRuntime? get runtime => _disposed ? null : _runtime;

  /// Whether the native Rust `acpd-ffi` library is loaded and active.
  bool get isAvailable => !_disposed && _runtime != null && !_runtime!.isDisposed;

  /// Path from which `acpd_ffi` was loaded, if available.
  String? get loadedLibraryPath => _runtime?.libraryPath;

  /// Supported Polyglot Node/Hub Protocol version reported by Rust `acpd-ffi`.
  int? get protocolVersion => isAvailable ? _runtime!.protocolVersion : null;

  /// Outgoing Node/Hub Protocol v1 envelopes pushed asynchronously from Rust `AcpdEngine`.
  Stream<Map<String, Object?>> get engineEvents =>
      isAvailable ? _runtime!.engineEvents : const Stream.empty();

  /// Returns the embedded engine's `node.register` envelope, if available.
  Map<String, Object?>? getNodeRegisterEnvelope() =>
      isAvailable ? _runtime!.getNodeRegisterEnvelope() : null;

  /// Returns the embedded engine's current `node.inventory` envelope, if available.
  Map<String, Object?>? getNodeInventoryEnvelope() =>
      isAvailable ? _runtime!.getNodeInventoryEnvelope() : null;

  /// Sends a Node/Hub Protocol v1 envelope directly into the embedded Rust `AcpdEngine`.
  bool sendEngineEnvelope(Map<String, Object?> envelope) {
    if (!isAvailable) return false;
    _runtime!.sendEngineEnvelope(envelope);
    return true;
  }

  /// Parses and validates a declarative `spec/providers/*.yaml` manifest using Rust `acpd-core`.
  Map<String, Object?>? parseProviderManifestYaml(String yaml) {
    if (!isAvailable) return null;
    return _runtime!.parseProviderManifestYaml(yaml);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (identical(_shared, this)) {
      _shared = null;
    }
    _runtime?.dispose();
    _runtime = null;
    super.dispose();
  }
}
