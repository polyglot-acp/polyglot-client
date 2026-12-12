import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Native C-ABI callback signature pushed asynchronously from Rust Tokio workers.
///
/// Ownership contract: `eventJson` is allocated by Rust and MUST be freed by
/// calling [AcpdFfiBindings.freeString] after reading.
typedef AcpdEventCallbackNative =
    Void Function(Pointer<Utf8> eventJson, Pointer<Void> userData);

typedef _ProtocolVersionNative = Uint32 Function();
typedef _ProtocolVersionDart = int Function();

typedef _CreateNative = Pointer<Opaque> Function();
typedef _CreateDart = Pointer<Opaque> Function();

typedef _CreateWithConfigNative = Pointer<Opaque> Function(Pointer<Utf8>);
typedef _CreateWithConfigDart = Pointer<Opaque> Function(Pointer<Utf8>);

typedef _DestroyNative = Void Function(Pointer<Opaque>);
typedef _DestroyDart = void Function(Pointer<Opaque>);

typedef _ParseManifestNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _ParseManifestDart = Pointer<Utf8> Function(Pointer<Utf8>);

typedef _ResolveExecutableNative =
    Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _ResolveExecutableDart =
    Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);

typedef _FreeStringNative = Void Function(Pointer<Utf8>);
typedef _FreeStringDart = void Function(Pointer<Utf8>);

typedef _EngineSetCallbackNative =
    Pointer<Utf8> Function(
      Pointer<Opaque>,
      Pointer<NativeFunction<AcpdEventCallbackNative>>,
      Pointer<Void>,
    );
typedef _EngineSetCallbackDart =
    Pointer<Utf8> Function(
      Pointer<Opaque>,
      Pointer<NativeFunction<AcpdEventCallbackNative>>,
      Pointer<Void>,
    );

typedef _EngineReadJsonNative = Pointer<Utf8> Function(Pointer<Opaque>);
typedef _EngineReadJsonDart = Pointer<Utf8> Function(Pointer<Opaque>);

typedef _EngineSendEnvelopeNative =
    Pointer<Utf8> Function(Pointer<Opaque>, Pointer<Utf8>);
typedef _EngineSendEnvelopeDart =
    Pointer<Utf8> Function(Pointer<Opaque>, Pointer<Utf8>);

typedef _EnginePollEventNative =
    Pointer<Utf8> Function(Pointer<Opaque>, Uint32);
typedef _EnginePollEventDart = Pointer<Utf8> Function(Pointer<Opaque>, int);

/// Loaded dynamic library + resolved C-ABI symbol table for `acpd_ffi`.
final class AcpdFfiBindings {
  AcpdFfiBindings(DynamicLibrary lib, {this.libraryPath})
    : protocolVersion = lib
          .lookupFunction<_ProtocolVersionNative, _ProtocolVersionDart>(
            'acpd_protocol_version',
          ),
      create = lib.lookupFunction<_CreateNative, _CreateDart>('acpd_create'),
      createWithConfig = lib
          .lookupFunction<_CreateWithConfigNative, _CreateWithConfigDart>(
            'acpd_create_with_config',
          ),
      destroy = lib.lookupFunction<_DestroyNative, _DestroyDart>(
        'acpd_destroy',
      ),
      parseProviderManifestJson = lib
          .lookupFunction<_ParseManifestNative, _ParseManifestDart>(
            'acpd_parse_provider_manifest_json',
          ),
      resolveExecutableJson = lib
          .lookupFunction<_ResolveExecutableNative, _ResolveExecutableDart>(
            'acpd_resolve_executable_json',
          ),
      freeString = lib.lookupFunction<_FreeStringNative, _FreeStringDart>(
        'acpd_free_string',
      ),
      engineSetEventCallback = lib
          .lookupFunction<_EngineSetCallbackNative, _EngineSetCallbackDart>(
            'acpd_engine_set_event_callback',
          ),
      engineRegisterJson = lib
          .lookupFunction<_EngineReadJsonNative, _EngineReadJsonDart>(
            'acpd_engine_register_json',
          ),
      engineInventoryJson = lib
          .lookupFunction<_EngineReadJsonNative, _EngineReadJsonDart>(
            'acpd_engine_inventory_json',
          ),
      engineSendEnvelope = lib
          .lookupFunction<_EngineSendEnvelopeNative, _EngineSendEnvelopeDart>(
            'acpd_engine_send_envelope',
          ),
      enginePollEvent = lib
          .lookupFunction<_EnginePollEventNative, _EnginePollEventDart>(
            'acpd_engine_poll_event',
          );

  /// Path from which the dynamic library was loaded (null when resolved by OS search).
  final String? libraryPath;

  final int Function() protocolVersion;
  final Pointer<Opaque> Function() create;
  final Pointer<Opaque> Function(Pointer<Utf8>) createWithConfig;
  final void Function(Pointer<Opaque>) destroy;
  final Pointer<Utf8> Function(Pointer<Utf8>) parseProviderManifestJson;
  final Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>)
  resolveExecutableJson;
  final void Function(Pointer<Utf8>) freeString;

  final Pointer<Utf8> Function(
    Pointer<Opaque>,
    Pointer<NativeFunction<AcpdEventCallbackNative>>,
    Pointer<Void>,
  )
  engineSetEventCallback;
  final Pointer<Utf8> Function(Pointer<Opaque>) engineRegisterJson;
  final Pointer<Utf8> Function(Pointer<Opaque>) engineInventoryJson;
  final Pointer<Utf8> Function(Pointer<Opaque>, Pointer<Utf8>)
  engineSendEnvelope;
  final Pointer<Utf8> Function(Pointer<Opaque>, int) enginePollEvent;

  /// Consumes a Rust-allocated UTF-8 C string and immediately frees it via [freeString].
  String consumeRustString(Pointer<Utf8> ptr) {
    if (ptr == nullptr) return '';
    try {
      return ptr.toDartString();
    } finally {
      freeString(ptr);
    }
  }

  /// Resolves the platform-native shared library filename for `acpd-ffi`.
  static String get libraryFileName {
    if (Platform.isWindows) return 'acpd_ffi.dll';
    if (Platform.isMacOS) return 'libacpd_ffi.dylib';
    return 'libacpd_ffi.so';
  }

  /// Attempts to locate and open `acpd_ffi` using explicit overrides, bundled app
  /// directories, sibling `polyglot-acpd` workspace build artifacts, or OS default search.
  static AcpdFfiBindings? tryOpen({String? explicitPath}) {
    final candidates = _candidateLibraryPaths(explicitPath: explicitPath);
    for (final path in candidates) {
      if (!File(path).existsSync()) continue;
      try {
        return AcpdFfiBindings(DynamicLibrary.open(path), libraryPath: path);
      } on ArgumentError {
        // Try next candidate.
      }
    }
    try {
      return AcpdFfiBindings(
        DynamicLibrary.open(libraryFileName),
        libraryPath: libraryFileName,
      );
    } on ArgumentError {
      return null;
    }
  }

  static List<String> _candidateLibraryPaths({String? explicitPath}) {
    final out = <String>[];
    final seen = <String>{};
    void addPath(String? raw) {
      if (raw == null) return;
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return;
      final normalized = File(trimmed).absolute.path;
      if (seen.add(normalized)) {
        out.add(normalized);
      }
    }

    addPath(explicitPath);
    addPath(Platform.environment['POLYGLOT_ACPD_FFI_PATH']);

    final fileName = libraryFileName;
    final sep = Platform.pathSeparator;

    // 1. Bundled alongside executable (Windows exe dir, macOS Frameworks, Linux lib/).
    try {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      addPath('$exeDir$sep$fileName');
      addPath('$exeDir${sep}lib$sep$fileName');
      if (Platform.isMacOS) {
        addPath('$exeDir$sep..${sep}Frameworks$sep$fileName');
      }
    } catch (_) {}

    // 2. Walk up from current directory looking for staged platform acpd/ or sibling polyglot-acpd builds.
    final platformDir = Platform.isWindows
        ? 'windows'
        : Platform.isMacOS
        ? 'macos'
        : 'linux';
    var dir = Directory.current.absolute;
    for (var depth = 0; depth < 6; depth++) {
      addPath('${dir.path}$sep$platformDir${sep}acpd$sep$fileName');
      addPath('${dir.path}${sep}app$sep$platformDir${sep}acpd$sep$fileName');
      for (final repo in const ['polyglot-acpd-impl', 'polyglot-acpd']) {
        addPath('${dir.path}$sep$repo${sep}target${sep}release$sep$fileName');
        addPath('${dir.path}$sep$repo${sep}target${sep}debug$sep$fileName');
      }
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }

    return out;
  }
}
