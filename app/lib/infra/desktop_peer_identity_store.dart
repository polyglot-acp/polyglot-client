import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Domain separation prefix matching `polyglot-server/internal/auth/peer_key.go`
/// (`PairKeyProofPrefix`) for `POST /v1/pair`.
const String kPairKeyProofPrefix = 'polyglot-pair-key-v1:';

/// Domain separation prefix matching `polyglot-server/internal/auth/peer_key.go`
/// (`PeerKeyProofPrefix`) for `PUT /v1/devices/me/peer-key`.
const String kPeerKeyProofPrefix = 'polyglot-peer-key-v1:';

/// Byte length of an Ed25519 private key seed (RFC 8032).
const int kEd25519SeedBytes = 32;

/// Byte length of an Ed25519 public key (RFC 8032).
const int kEd25519PublicKeyBytes = 32;

/// Byte length of an Ed25519 signature (RFC 8032).
const int kEd25519SignatureBytes = 64;

/// Abstract local secret storage used by [DesktopPeerIdentityStore] so
/// production desktop builds protect the 32-byte Ed25519 private seed using
/// OS-protected storage or strict `0600` file permissions while unit tests use
/// an isolated pure in-memory store (`PLG-41`).
abstract interface class DesktopSecretProtector {
  Future<Uint8List?> readSecret(String key);

  Future<void> writeSecret(String key, Uint8List bytes);

  Future<void> deleteSecret(String key);
}

/// Pure in-memory [DesktopSecretProtector] for deterministic unit tests.
final class MemoryDesktopSecretProtector implements DesktopSecretProtector {
  final Map<String, Uint8List> _secrets = <String, Uint8List>{};

  @override
  Future<Uint8List?> readSecret(String key) async {
    final stored = _secrets[key];
    return stored == null ? null : Uint8List.fromList(stored);
  }

  @override
  Future<void> writeSecret(String key, Uint8List bytes) async {
    _secrets[key] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> deleteSecret(String key) async {
    _secrets.remove(key);
  }
}

/// Production desktop [DesktopSecretProtector] backed by a user-only file path.
///
/// - On Windows: encrypts secret bytes with user-scoped Windows DPAPI
///   (`CryptProtectData` / `CryptUnprotectData` via `crypt32.dll`) prefixed
///   with a 4-byte `PGDP` envelope header so another OS user cannot read the
///   seed from disk.
/// - On macOS / Linux: writes atomically via a temporary file hardened to
///   `0600` (and parent directory hardened to `0700` best-effort) before
///   renaming into place.
final class FileDesktopSecretProtector implements DesktopSecretProtector {
  FileDesktopSecretProtector({
    required this.directoryPath,
    this.defaultFileName = 'peer_identity.key',
    this.enableWindowsDpapi = true,
    this._dpapiProtectOverride,
    this._dpapiUnprotectOverride,
    this._posixChmodRunner,
  });

  /// Creates a protector rooted at the parent directory of [filePath], storing
  /// the default key directly at [filePath].
  factory FileDesktopSecretProtector.forFile(
    String filePath, {
    bool enableWindowsDpapi = true,
    Uint8List? Function(Uint8List plain)? dpapiProtectOverride,
    Uint8List Function(Uint8List cipher)? dpapiUnprotectOverride,
    Future<int> Function(String mode, String path)? posixChmodRunner,
  }) => FileDesktopSecretProtector(
    directoryPath: p.dirname(filePath),
    defaultFileName: p.basename(filePath),
    enableWindowsDpapi: enableWindowsDpapi,
    dpapiProtectOverride: dpapiProtectOverride,
    dpapiUnprotectOverride: dpapiUnprotectOverride,
    posixChmodRunner: posixChmodRunner,
  );

  static const List<int> _dpapiHeader = <int>[0x50, 0x47, 0x44, 0x50]; // "PGDP"

  final String directoryPath;
  final String defaultFileName;
  final bool enableWindowsDpapi;
  final Uint8List? Function(Uint8List plain)? _dpapiProtectOverride;
  final Uint8List Function(Uint8List cipher)? _dpapiUnprotectOverride;
  final Future<int> Function(String mode, String path)? _posixChmodRunner;

  Future<void> _writeChain = Future<void>.value();
  int _tmpSeq = 0;

  File _resolveFile(String key) {
    final trimmed = key.trim();
    if (trimmed.isEmpty ||
        trimmed == DesktopPeerIdentityStore.defaultSecretKey) {
      return File(p.join(directoryPath, defaultFileName));
    }
    final sanitized = trimmed.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return File(p.join(directoryPath, '$sanitized.key'));
  }

  @override
  Future<Uint8List?> readSecret(String key) async {
    final file = _resolveFile(key);
    if (!await file.exists()) return null;
    final raw = await file.readAsBytes();
    if (raw.isEmpty) return null;
    if (_hasDpapiHeader(raw)) {
      if (!Platform.isWindows && _dpapiUnprotectOverride == null) {
        throw const FormatException(
          'DPAPI-protected desktop secret cannot be decrypted on non-Windows OS.',
        );
      }
      final cipher = Uint8List.sublistView(raw, _dpapiHeader.length);
      final unprotect = _dpapiUnprotectOverride ?? _WindowsDpapi.unprotect;
      return unprotect(cipher);
    }
    return Uint8List.fromList(raw);
  }

  @override
  Future<void> writeSecret(String key, Uint8List bytes) => _enqueueWrite(() async {
    final dir = Directory(directoryPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
      if (!Platform.isWindows) {
        final dirCode = await _runChmod('700', dir.path);
        if (dirCode != 0) {
          throw FileSystemException(
            'chmod 700 failed with exit code $dirCode for secret directory.',
            dir.path,
          );
        }
      }
    }

    Uint8List payload = bytes;
    if (enableWindowsDpapi &&
        (Platform.isWindows || _dpapiProtectOverride != null)) {
      final protect = _dpapiProtectOverride ?? _WindowsDpapi.tryProtect;
      final protected = protect(bytes);
      if (protected == null) {
        throw StateError(
          'Windows DPAPI CryptProtectData failed; refusing to write unprotected Ed25519 private seed.',
        );
      }
      final wrapped = Uint8List(_dpapiHeader.length + protected.length)
        ..setRange(0, _dpapiHeader.length, _dpapiHeader)
        ..setRange(
          _dpapiHeader.length,
          _dpapiHeader.length + protected.length,
          protected,
        );
      payload = wrapped;
    }

    final file = _resolveFile(key);
    final tmpFile = File(
      '${file.path}.tmp.$pid.${DateTime.now().microsecondsSinceEpoch}.${++_tmpSeq}',
    );
    try {
      // On POSIX (macOS/Linux), lock permissions to 0600 on an empty temp file
      // and verify exitCode == 0 BEFORE writing secret seed bytes to disk.
      if (!Platform.isWindows || _posixChmodRunner != null) {
        await tmpFile.create(exclusive: true);
        final chmodExit = await _runChmod('600', tmpFile.path);
        if (chmodExit != 0) {
          throw FileSystemException(
            'chmod 600 failed with exit code $chmodExit; refusing to persist Ed25519 private seed.',
            tmpFile.path,
          );
        }
      }
      await tmpFile.writeAsBytes(payload, flush: true);
      if (await file.exists() && Platform.isWindows) {
        try {
          await tmpFile.rename(file.path);
        } on FileSystemException {
          await file.delete();
          await tmpFile.rename(file.path);
        }
      } else {
        await tmpFile.rename(file.path);
      }
    } catch (_) {
      try {
        if (await tmpFile.exists()) {
          await tmpFile.delete();
        }
      } catch (_) {
        // Best-effort temp file cleanup.
      }
      rethrow;
    }
  });

  @override
  Future<void> deleteSecret(String key) => _enqueueWrite(() async {
    final file = _resolveFile(key);
    if (await file.exists()) {
      await file.delete();
    }
  });

  Future<int> _runChmod(String mode, String path) async {
    final custom = _posixChmodRunner;
    if (custom != null) {
      return custom(mode, path);
    }
    final res = await Process.run('/bin/chmod', <String>[mode, path]);
    return res.exitCode;
  }

  Future<void> _enqueueWrite(Future<void> Function() action) {
    final next = _writeChain.then<void>(
      (_) => action(),
      onError: (Object _, StackTrace _) => action(),
    );
    _writeChain = next.catchError((Object _, StackTrace _) {});
    return next;
  }

  static bool _hasDpapiHeader(Uint8List bytes) {
    if (bytes.length <= _dpapiHeader.length) return false;
    for (var i = 0; i < _dpapiHeader.length; i++) {
      if (bytes[i] != _dpapiHeader[i]) return false;
    }
    return true;
  }
}

/// Persistent Ed25519 desktop peer identity (`PLG-41`).
///
/// The 32-byte private seed never leaves this process and is intentionally
/// omitted from [toString] and any serialized diagnostics.
final class DesktopPeerIdentity {
  DesktopPeerIdentity._({
    required this._seed,
    required this._publicKey,
    required this.publicKeyHex,
  });

  /// Derives a [DesktopPeerIdentity] deterministically from a 32-byte RFC 8032
  /// Ed25519 private seed.
  factory DesktopPeerIdentity.fromSeed(Uint8List seed) {
    if (seed.length != kEd25519SeedBytes) {
      throw ArgumentError.value(
        seed.length,
        'seed.length',
        'Ed25519 seed must be exactly $kEd25519SeedBytes bytes.',
      );
    }
    final seedCopy = Uint8List.fromList(seed);
    final pub = _Ed25519.publicKeyFromSeed(seedCopy);
    return DesktopPeerIdentity._(
      seed: seedCopy,
      publicKey: pub,
      publicKeyHex: _bytesToLowerHex(pub),
    );
  }

  final Uint8List _seed;
  final Uint8List _publicKey;
  bool _zeroized = false;

  /// Canonical 64-character lowercase hex Ed25519 public key matching
  /// `polyglot-server/internal/auth/peer_key.go`.
  final String publicKeyHex;

  /// Whether [zeroize] has wiped the private seed buffer.
  bool get isZeroized => _zeroized;

  /// Defensive copy of the 32-byte raw Ed25519 public key.
  Uint8List get publicKeyBytes => Uint8List.fromList(_publicKey);

  /// Exports the 32-byte private Ed25519 seed as 64 lowercase hex characters
  /// strictly for binding co-located in-process peer transports (such as the
  /// local `iroh` QUIC endpoint in `PLG-43`) so `irohEndpointId == peerPublicKey`.
  ///
  /// Throws [StateError] if [zeroize] has already wiped this identity.
  String exportSeedHexForTransport() {
    if (_zeroized) {
      throw StateError('DesktopPeerIdentity has been zeroized.');
    }
    return _bytesToLowerHex(_seed);
  }

  /// Overwrites the in-memory 32-byte private Ed25519 seed buffer with zeros
  /// and prevents any further signing calls on this instance (`PLG-41`).
  void zeroize() {
    if (_zeroized) return;
    _zeroized = true;
    _seed.fillRange(0, _seed.length, 0);
  }

  /// Signs [message] using deterministic RFC 8032 Ed25519 and returns the
  /// 64-byte raw signature.
  Uint8List sign(List<int> message) {
    if (_zeroized) {
      throw StateError('DesktopPeerIdentity has been zeroized.');
    }
    return _Ed25519.sign(_seed, _publicKey, message);
  }

  /// Signs [message] and returns the 128-character lowercase hex signature.
  String signHex(List<int> message) => _bytesToLowerHex(sign(message));

  /// Signs the canonical Proof-of-Possession message for
  /// `PUT /v1/devices/me/peer-key` (`"polyglot-peer-key-v1:<deviceId>:<pubHex>"`),
  /// aligned byte-for-byte with `polyglot-server/internal/auth/peer_key.go`.
  String signPeerKeyProof({required String deviceId}) {
    final msg = buildPeerKeyProofMessage(
      deviceId: deviceId,
      peerPublicKeyHex: publicKeyHex,
    );
    return signHex(utf8.encode(msg));
  }

  /// Signs the canonical Proof-of-Possession message for `POST /v1/pair`
  /// (`"polyglot-pair-key-v1:<pairingCode>:<pubHex>"`), aligned byte-for-byte
  /// with `polyglot-server/internal/auth/peer_key.go`.
  String signPairKeyProof({required String pairingCode}) {
    final msg = buildPairKeyProofMessage(
      pairingCode: pairingCode,
      peerPublicKeyHex: publicKeyHex,
    );
    return signHex(utf8.encode(msg));
  }

  /// Builds the exact PoP message signed for `PUT /v1/devices/me/peer-key`.
  static String buildPeerKeyProofMessage({
    required String deviceId,
    required String peerPublicKeyHex,
  }) => '$kPeerKeyProofPrefix${deviceId.trim()}:$peerPublicKeyHex';

  /// Builds the exact PoP message signed for `POST /v1/pair`.
  static String buildPairKeyProofMessage({
    required String pairingCode,
    required String peerPublicKeyHex,
  }) => '$kPairKeyProofPrefix${pairingCode.trim()}:$peerPublicKeyHex';

  /// Validates that [publicKeyHex] is strictly 64 lowercase hex characters and
  /// does not encode a small-order Ed25519 torsion point (matching
  /// `polyglot-server/internal/auth/peer_key.go`).
  static Uint8List? tryDecodeValidatedPublicKeyHex(String publicKeyHex) {
    if (publicKeyHex.length != kEd25519PublicKeyBytes * 2) return null;
    for (var i = 0; i < publicKeyHex.length; i++) {
      final c = publicKeyHex.codeUnitAt(i);
      final isDigit = c >= 0x30 && c <= 0x39;
      final isLowerHex = c >= 0x61 && c <= 0x66;
      if (!isDigit && !isLowerHex) return null;
    }
    final raw = _hexToBytes(publicKeyHex);
    if (raw == null || raw.length != kEd25519PublicKeyBytes) return null;
    if (_Ed25519.isSmallOrderPublicKey(raw)) return null;
    if (_Ed25519.decodePoint(raw) == null) return null;
    return raw;
  }

  /// Verifies a raw 64-byte RFC 8032 Ed25519 [signature] over [message]
  /// against a 32-byte [publicKey], rejecting small-order public keys and
  /// non-canonical scalars (`S >= L`).
  static bool verify({
    required Uint8List publicKey,
    required List<int> message,
    required Uint8List signature,
  }) => _Ed25519.verify(publicKey, message, signature);

  /// Verifies a hex-encoded PoP signature for `PUT /v1/devices/me/peer-key`.
  static bool verifyPeerKeyProof({
    required String peerPublicKeyHex,
    required String deviceId,
    required String proofHex,
  }) {
    final pubKey = tryDecodeValidatedPublicKeyHex(peerPublicKeyHex);
    final sig = _hexToBytes(proofHex.trim());
    if (pubKey == null || sig == null || sig.length != kEd25519SignatureBytes) {
      return false;
    }
    final msg = buildPeerKeyProofMessage(
      deviceId: deviceId,
      peerPublicKeyHex: peerPublicKeyHex,
    );
    return verify(
      publicKey: pubKey,
      message: utf8.encode(msg),
      signature: sig,
    );
  }

  /// Verifies a hex-encoded PoP signature for `POST /v1/pair`.
  static bool verifyPairKeyProof({
    required String peerPublicKeyHex,
    required String pairingCode,
    required String proofHex,
  }) {
    final pubKey = tryDecodeValidatedPublicKeyHex(peerPublicKeyHex);
    final sig = _hexToBytes(proofHex.trim());
    if (pubKey == null || sig == null || sig.length != kEd25519SignatureBytes) {
      return false;
    }
    final msg = buildPairKeyProofMessage(
      pairingCode: pairingCode,
      peerPublicKeyHex: peerPublicKeyHex,
    );
    return verify(
      publicKey: pubKey,
      message: utf8.encode(msg),
      signature: sig,
    );
  }

  @override
  String toString() =>
      'DesktopPeerIdentity(publicKey=${publicKeyHex.substring(0, 12)}...)';
}

/// Manages generation, secure local persistence, and single-flight loading of
/// the Desktop host's Ed25519 peer identity (`PLG-41`).
final class DesktopPeerIdentityStore {
  DesktopPeerIdentityStore({
    required this._protector,
    this.secretKey = defaultSecretKey,
    Random? random,
  }) : _random = random ?? Random.secure();

  static const String defaultSecretKey = 'desktop_peer_ed25519_seed_v1';

  final DesktopSecretProtector _protector;
  final String secretKey;
  final Random _random;

  DesktopPeerIdentity? _cached;
  Future<DesktopPeerIdentity>? _inflightLoad;
  int _generation = 0;
  final Set<void Function()> _listeners = <void Function()>{};

  /// Registers a listener invoked whenever the cached identity is loaded for
  /// the first time, rotated, or cleared (`PLG-43`).
  void addListener(void Function() listener) {
    _listeners.add(listener);
  }

  /// Unregisters a previously registered identity change listener.
  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void _notifyListeners() {
    if (_listeners.isEmpty) return;
    final snapshot = _listeners.toList(growable: false);
    for (final listener in snapshot) {
      listener();
    }
  }

  /// Synchronously returns the cached [DesktopPeerIdentity] once loaded, or
  /// `null` if [loadOrCreate] has not completed yet.
  DesktopPeerIdentity? get cachedIdentity => _cached;

  /// Loads the persisted 32-byte Ed25519 seed from [DesktopSecretProtector] or
  /// generates, persists, and caches a fresh identity on first run.
  ///
  /// Concurrent calls share a single in-flight operation so two racing callers
  /// never generate divergent keypairs. A generation counter prevents an
  /// in-flight [loadOrCreate] from overwriting a concurrent [clear] or [rotate].
  Future<DesktopPeerIdentity> loadOrCreate() {
    final existing = _cached;
    if (existing != null && !existing.isZeroized) {
      return Future<DesktopPeerIdentity>.value(existing);
    }
    final inflight = _inflightLoad;
    if (inflight != null) {
      return inflight;
    }
    final startGen = _generation;
    final future = _loadOrCreateInternal(startGen);
    _inflightLoad = future;
    return future.whenComplete(() {
      if (identical(_inflightLoad, future)) {
        _inflightLoad = null;
      }
    });
  }

  Future<DesktopPeerIdentity> _loadOrCreateInternal(int startGen) async {
    final stored = await _protector.readSecret(secretKey);
    if (stored != null) {
      DesktopPeerIdentity? identity;
      try {
        if (stored.length == kEd25519SeedBytes) {
          identity = DesktopPeerIdentity.fromSeed(stored);
        }
      } finally {
        stored.fillRange(0, stored.length, 0);
      }
      if (identity != null) {
        if (_generation != startGen) {
          identity.zeroize();
          final current = _cached;
          if (current != null && !current.isZeroized) {
            return current;
          }
          throw StateError(
            'DesktopPeerIdentityStore was cleared while loadOrCreate() was in flight.',
          );
        }
        _cached = identity;
        _notifyListeners();
        return identity;
      }
    }
    if (_generation != startGen) {
      final current = _cached;
      if (current != null && !current.isZeroized) {
        return current;
      }
      throw StateError(
        'DesktopPeerIdentityStore was cleared while loadOrCreate() was in flight.',
      );
    }
    return _rotateInternal(expectedStartGen: startGen);
  }

  /// Generates a brand-new 32-byte Ed25519 seed, persists it via
  /// [DesktopSecretProtector], zeroizes the prior cached seed, and replaces
  /// the cached identity.
  Future<DesktopPeerIdentity> rotate() => _rotateInternal();

  Future<DesktopPeerIdentity> _rotateInternal({int? expectedStartGen}) async {
    final gen = expectedStartGen ?? (++_generation);
    final seed = Uint8List(kEd25519SeedBytes);
    for (var i = 0; i < seed.length; i++) {
      seed[i] = _random.nextInt(256);
    }
    DesktopPeerIdentity? identity;
    try {
      await _protector.writeSecret(secretKey, seed);
      identity = DesktopPeerIdentity.fromSeed(seed);
    } finally {
      seed.fillRange(0, seed.length, 0);
    }
    if (_generation != gen) {
      identity.zeroize();
      final current = _cached;
      if (current != null && !current.isZeroized) {
        return current;
      }
      throw StateError(
        'DesktopPeerIdentityStore was cleared while key rotation was in flight.',
      );
    }
    final previous = _cached;
    _cached = identity;
    previous?.zeroize();
    _notifyListeners();
    return identity;
  }

  /// Deletes the persisted seed, increments the generation guard, zeroizes the
  /// in-memory seed buffer, and clears the cached identity.
  Future<void> clear() async {
    _generation += 1;
    _inflightLoad = null;
    final previous = _cached;
    _cached = null;
    previous?.zeroize();
    await _protector.deleteSecret(secretKey);
    _notifyListeners();
  }
}

// =============================================================================
// Windows DPAPI FFI wrapper (user-scoped encryption via crypt32.dll)
// =============================================================================

final class _DataBlob extends ffi.Struct {
  @ffi.Uint32()
  external int cbData;

  external ffi.Pointer<ffi.Uint8> pbData;
}

typedef _CryptProtectDataNative =
    ffi.Int32 Function(
      ffi.Pointer<_DataBlob> pDataIn,
      ffi.Pointer<ffi.Void> szDataDescr,
      ffi.Pointer<_DataBlob> pOptionalEntropy,
      ffi.Pointer<ffi.Void> pvReserved,
      ffi.Pointer<ffi.Void> pPromptStruct,
      ffi.Uint32 dwFlags,
      ffi.Pointer<_DataBlob> pDataOut,
    );
typedef _CryptProtectDataDart =
    int Function(
      ffi.Pointer<_DataBlob> pDataIn,
      ffi.Pointer<ffi.Void> szDataDescr,
      ffi.Pointer<_DataBlob> pOptionalEntropy,
      ffi.Pointer<ffi.Void> pvReserved,
      ffi.Pointer<ffi.Void> pPromptStruct,
      int dwFlags,
      ffi.Pointer<_DataBlob> pDataOut,
    );

typedef _CryptUnprotectDataNative =
    ffi.Int32 Function(
      ffi.Pointer<_DataBlob> pDataIn,
      ffi.Pointer<ffi.Pointer<ffi.Void>> ppszDataDescr,
      ffi.Pointer<_DataBlob> pOptionalEntropy,
      ffi.Pointer<ffi.Void> pvReserved,
      ffi.Pointer<ffi.Void> pPromptStruct,
      ffi.Uint32 dwFlags,
      ffi.Pointer<_DataBlob> pDataOut,
    );
typedef _CryptUnprotectDataDart =
    int Function(
      ffi.Pointer<_DataBlob> pDataIn,
      ffi.Pointer<ffi.Pointer<ffi.Void>> ppszDataDescr,
      ffi.Pointer<_DataBlob> pOptionalEntropy,
      ffi.Pointer<ffi.Void> pvReserved,
      ffi.Pointer<ffi.Void> pPromptStruct,
      int dwFlags,
      ffi.Pointer<_DataBlob> pDataOut,
    );

typedef _LocalAllocNative = ffi.Pointer<ffi.Void> Function(ffi.Uint32, ffi.IntPtr);
typedef _LocalAllocDart = ffi.Pointer<ffi.Void> Function(int, int);
typedef _LocalFreeNative = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>);
typedef _LocalFreeDart = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>);

abstract final class _WindowsDpapi {
  static const int _cryptprotectUiForbidden = 0x1;
  static const int _lmemFixed = 0x0000;
  static const int _lmemZeroinit = 0x0040;

  static ffi.DynamicLibrary? _crypt32;
  static ffi.DynamicLibrary? _kernel32;
  static _CryptProtectDataDart? _protect;
  static _CryptUnprotectDataDart? _unprotect;
  static _LocalAllocDart? _localAlloc;
  static _LocalFreeDart? _localFree;

  static bool _ensureLoaded() {
    if (!Platform.isWindows) return false;
    if (_protect != null) return true;
    try {
      _crypt32 = ffi.DynamicLibrary.open('crypt32.dll');
      _kernel32 = ffi.DynamicLibrary.open('kernel32.dll');
      _protect = _crypt32!
          .lookupFunction<_CryptProtectDataNative, _CryptProtectDataDart>(
            'CryptProtectData',
          );
      _unprotect = _crypt32!
          .lookupFunction<_CryptUnprotectDataNative, _CryptUnprotectDataDart>(
            'CryptUnprotectData',
          );
      _localAlloc = _kernel32!
          .lookupFunction<_LocalAllocNative, _LocalAllocDart>('LocalAlloc');
      _localFree = _kernel32!
          .lookupFunction<_LocalFreeNative, _LocalFreeDart>('LocalFree');
      return true;
    } catch (_) {
      return false;
    }
  }

  static Uint8List? tryProtect(Uint8List plain) {
    if (!_ensureLoaded()) return null;
    final alloc = _localAlloc!;
    final free = _localFree!;
    final inBlobPtr = alloc(_lmemFixed | _lmemZeroinit, ffi.sizeOf<_DataBlob>())
        .cast<_DataBlob>();
    final outBlobPtr = alloc(_lmemFixed | _lmemZeroinit, ffi.sizeOf<_DataBlob>())
        .cast<_DataBlob>();
    final inBuf = alloc(_lmemFixed, plain.length).cast<ffi.Uint8>();
    if (inBlobPtr == ffi.nullptr ||
        outBlobPtr == ffi.nullptr ||
        inBuf == ffi.nullptr) {
      if (inBuf != ffi.nullptr) free(inBuf.cast());
      if (inBlobPtr != ffi.nullptr) free(inBlobPtr.cast());
      if (outBlobPtr != ffi.nullptr) free(outBlobPtr.cast());
      return null;
    }
    try {
      inBuf.asTypedList(plain.length).setAll(0, plain);
      inBlobPtr.ref.cbData = plain.length;
      inBlobPtr.ref.pbData = inBuf;
      final ok = _protect!(
        inBlobPtr,
        ffi.nullptr,
        ffi.nullptr,
        ffi.nullptr,
        ffi.nullptr,
        _cryptprotectUiForbidden,
        outBlobPtr,
      );
      if (ok == 0 || outBlobPtr.ref.pbData == ffi.nullptr) {
        return null;
      }
      final outLen = outBlobPtr.ref.cbData;
      final result = Uint8List.fromList(
        outBlobPtr.ref.pbData.asTypedList(outLen),
      );
      free(outBlobPtr.ref.pbData.cast());
      return result;
    } finally {
      inBuf.asTypedList(plain.length).fillRange(0, plain.length, 0);
      free(inBuf.cast());
      free(inBlobPtr.cast());
      free(outBlobPtr.cast());
    }
  }

  static Uint8List unprotect(Uint8List cipher) {
    if (!_ensureLoaded()) {
      throw StateError('Windows DPAPI is unavailable on this platform.');
    }
    final alloc = _localAlloc!;
    final free = _localFree!;
    final inBlobPtr = alloc(_lmemFixed | _lmemZeroinit, ffi.sizeOf<_DataBlob>())
        .cast<_DataBlob>();
    final outBlobPtr = alloc(_lmemFixed | _lmemZeroinit, ffi.sizeOf<_DataBlob>())
        .cast<_DataBlob>();
    final inBuf = alloc(_lmemFixed, cipher.length).cast<ffi.Uint8>();
    if (inBlobPtr == ffi.nullptr ||
        outBlobPtr == ffi.nullptr ||
        inBuf == ffi.nullptr) {
      if (inBuf != ffi.nullptr) free(inBuf.cast());
      if (inBlobPtr != ffi.nullptr) free(inBlobPtr.cast());
      if (outBlobPtr != ffi.nullptr) free(outBlobPtr.cast());
      throw StateError('Failed to allocate DPAPI buffers.');
    }
    try {
      inBuf.asTypedList(cipher.length).setAll(0, cipher);
      inBlobPtr.ref.cbData = cipher.length;
      inBlobPtr.ref.pbData = inBuf;
      final ok = _unprotect!(
        inBlobPtr,
        ffi.nullptr,
        ffi.nullptr,
        ffi.nullptr,
        ffi.nullptr,
        _cryptprotectUiForbidden,
        outBlobPtr,
      );
      if (ok == 0 || outBlobPtr.ref.pbData == ffi.nullptr) {
        throw const FormatException(
          'Windows DPAPI CryptUnprotectData failed for stored peer identity.',
        );
      }
      final outLen = outBlobPtr.ref.cbData;
      final view = outBlobPtr.ref.pbData.asTypedList(outLen);
      final result = Uint8List.fromList(view);
      view.fillRange(0, outLen, 0);
      free(outBlobPtr.ref.pbData.cast());
      return result;
    } finally {
      free(inBuf.cast());
      free(inBlobPtr.cast());
      free(outBlobPtr.cast());
    }
  }
}

// =============================================================================
// Pure-Dart RFC 8032 Ed25519 + FIPS 180-4 SHA-512 (zero external pub deps)
// =============================================================================

String _bytesToLowerHex(List<int> bytes) {
  final buf = StringBuffer();
  for (final b in bytes) {
    buf.write((b & 0xff).toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

Uint8List? _hexToBytes(String hex) {
  if (hex.length.isOdd) return null;
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    final byte = int.tryParse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    if (byte == null) return null;
    out[i] = byte;
  }
  return out;
}

final class _EdPoint {
  const _EdPoint(this.x, this.y, this.z, this.t);

  final BigInt x;
  final BigInt y;
  final BigInt z;
  final BigInt t;
}

abstract final class _Ed25519 {
  static final BigInt _p = (BigInt.one << 255) - BigInt.from(19);
  static final BigInt _l =
      (BigInt.one << 252) +
      BigInt.parse('27742317777372353535851937790883648493');
  static final BigInt _d = BigInt.parse(
    '37095705934669439343138083508754565189542113879843219016388785533085940283555',
  );
  static final BigInt _twoD = (_d * BigInt.two) % _p;
  static final BigInt _sqrtM1 = BigInt.parse(
    '19681161376707505956807079304988542015446066515923890162744021073123829784752',
  );
  static final BigInt _bx = BigInt.parse(
    '15112221349535400772501151409588531511454012693041857206046113283949847762202',
  );
  static final BigInt _by = BigInt.parse(
    '46316835694926478169428394003475163141307993866256225615783033603165251855960',
  );
  static final _EdPoint _basePoint = _EdPoint(
    _bx,
    _by,
    BigInt.one,
    (_bx * _by) % _p,
  );
  static final _EdPoint _identity = _EdPoint(
    BigInt.zero,
    BigInt.one,
    BigInt.one,
    BigInt.zero,
  );

  // Exact 5 small-order y-coordinates matching `polyglot-server/internal/auth/peer_key.go`.
  static const List<List<int>> _smallOrderYCoords = <List<int>>[
    // Order 1: y = 1
    <int>[
      0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    ],
    // Order 2: y = p - 1
    <int>[
      0xec, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
      0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
      0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
      0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f,
    ],
    // Order 4: y = 0
    <int>[
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    ],
    // Order 8a
    <int>[
      0x26, 0xe8, 0x95, 0x8f, 0xc2, 0xb2, 0x27, 0xb0,
      0x45, 0xc3, 0xf4, 0x89, 0xf2, 0xef, 0x98, 0xf0,
      0xd5, 0xdf, 0xac, 0x05, 0xd3, 0xc6, 0x33, 0x39,
      0xb1, 0x38, 0x02, 0x88, 0x6d, 0x53, 0xfc, 0x05,
    ],
    // Order 8b
    <int>[
      0xc7, 0x17, 0x6a, 0x70, 0x3d, 0x4d, 0xd8, 0x4f,
      0xba, 0x3c, 0x0b, 0x76, 0x0d, 0x10, 0x67, 0x0f,
      0x2a, 0x20, 0x53, 0xfa, 0x2c, 0x39, 0xcc, 0xc6,
      0x4e, 0xc7, 0xfd, 0x77, 0x92, 0xac, 0x03, 0x7a,
    ],
  ];

  static bool isSmallOrderPublicKey(Uint8List pubKey) {
    if (pubKey.length != kEd25519PublicKeyBytes) return true;
    for (final candidate in _smallOrderYCoords) {
      var diff = 0;
      for (var i = 0; i < 31; i++) {
        diff |= pubKey[i] ^ candidate[i];
      }
      diff |= (pubKey[31] & 0x7f) ^ candidate[31];
      if (diff == 0) return true;
    }
    return false;
  }

  static Uint8List publicKeyFromSeed(Uint8List seed) {
    final digest = _Sha512.digest(seed);
    try {
      final scalar = _clampedScalarFromDigest(digest);
      return _encodePoint(_scalarMult(scalar, _basePoint));
    } finally {
      digest.fillRange(0, digest.length, 0);
    }
  }

  static Uint8List sign(Uint8List seed, Uint8List pubKey, List<int> message) {
    final digest = _Sha512.digest(seed);
    Uint8List? rInput;
    Uint8List? rDigest;
    try {
      final s = _clampedScalarFromDigest(digest);

      rInput = Uint8List(32 + message.length)
        ..setRange(0, 32, digest, 32)
        ..setRange(32, 32 + message.length, message);
      rDigest = _Sha512.digest(rInput);
      final r = _decodeLittleEndian(rDigest) % _l;
      final rBytes = _encodePoint(_scalarMult(r, _basePoint));

      final kInput = Uint8List(64 + message.length)
        ..setRange(0, 32, rBytes)
        ..setRange(32, 64, pubKey)
        ..setRange(64, 64 + message.length, message);
      final k = _decodeLittleEndian(_Sha512.digest(kInput)) % _l;
      final sScalar = (r + k * s) % _l;

      final sig = Uint8List(kEd25519SignatureBytes)
        ..setRange(0, 32, rBytes)
        ..setRange(32, 64, _encodeLittleEndian32(sScalar));
      return sig;
    } finally {
      digest.fillRange(0, digest.length, 0);
      if (rInput != null) rInput.fillRange(0, rInput.length, 0);
      if (rDigest != null) rDigest.fillRange(0, rDigest.length, 0);
    }
  }

  static bool verify(
    Uint8List pubKey,
    List<int> message,
    Uint8List signature,
  ) {
    if (pubKey.length != kEd25519PublicKeyBytes ||
        signature.length != kEd25519SignatureBytes) {
      return false;
    }
    if (isSmallOrderPublicKey(pubKey)) return false;
    final aPoint = decodePoint(pubKey);
    if (aPoint == null) return false;
    final rBytes = Uint8List.sublistView(signature, 0, 32);
    final rPoint = decodePoint(rBytes);
    if (rPoint == null) return false;
    final sScalar = _decodeLittleEndian(Uint8List.sublistView(signature, 32, 64));
    if (sScalar >= _l) return false;

    final kInput = Uint8List(64 + message.length)
      ..setRange(0, 32, rBytes)
      ..setRange(32, 64, pubKey)
      ..setRange(64, 64 + message.length, message);
    final k = _decodeLittleEndian(_Sha512.digest(kInput)) % _l;

    final lhs = _scalarMult(sScalar, _basePoint);
    final rhs = _pointAdd(rPoint, _scalarMult(k, aPoint));
    return _pointsEqual(lhs, rhs);
  }

  static BigInt _clampedScalarFromDigest(Uint8List digest) {
    final clamped = Uint8List.fromList(digest.sublist(0, 32));
    try {
      clamped[0] &= 248;
      clamped[31] &= 127;
      clamped[31] |= 64;
      return _decodeLittleEndian(clamped);
    } finally {
      clamped.fillRange(0, clamped.length, 0);
    }
  }

  static _EdPoint _pointAdd(_EdPoint p1, _EdPoint p2) {
    final a = _modP((p1.y - p1.x) * (p2.y - p2.x));
    final b = _modP((p1.y + p1.x) * (p2.y + p2.x));
    final c = _modP(_modP(p1.t * _twoD) * p2.t);
    final d = _modP(BigInt.two * _modP(p1.z * p2.z));
    final e = _modP(b - a);
    final f = _modP(d - c);
    final g = _modP(d + c);
    final h = _modP(b + a);
    return _EdPoint(
      _modP(e * f),
      _modP(g * h),
      _modP(f * g),
      _modP(e * h),
    );
  }

  static _EdPoint _scalarMult(BigInt k, _EdPoint point) {
    var acc = _identity;
    var addend = point;
    var scalar = k;
    while (scalar > BigInt.zero) {
      if (scalar.isOdd) {
        acc = _pointAdd(acc, addend);
      }
      addend = _pointAdd(addend, addend);
      scalar >>= 1;
    }
    return acc;
  }

  static bool _pointsEqual(_EdPoint a, _EdPoint b) {
    if (_modP(a.x * b.z - b.x * a.z) != BigInt.zero) return false;
    if (_modP(a.y * b.z - b.y * a.z) != BigInt.zero) return false;
    return true;
  }

  static Uint8List _encodePoint(_EdPoint point) {
    final zInv = point.z.modPow(_p - BigInt.two, _p);
    final x = _modP(point.x * zInv);
    final y = _modP(point.y * zInv);
    final out = _encodeLittleEndian32(y);
    if (x.isOdd) {
      out[31] |= 0x80;
    }
    return out;
  }

  static _EdPoint? decodePoint(Uint8List bytes) {
    if (bytes.length != 32) return null;
    final copy = Uint8List.fromList(bytes);
    final xSign = (copy[31] >> 7) & 1;
    copy[31] &= 0x7f;
    final y = _decodeLittleEndian(copy);
    if (y >= _p) return null;

    final y2 = _modP(y * y);
    final u = _modP(y2 - BigInt.one);
    final v = _modP(_modP(_d * y2) + BigInt.one);
    final v3 = _modP(_modP(v * v) * v);
    final v7 = _modP(_modP(v3 * v3) * v);
    var x = _modP(_modP(u * v3) * _modP(u * v7).modPow((_p - BigInt.from(5)) >> 3, _p));
    final vx2 = _modP(v * _modP(x * x));
    if (vx2 != u) {
      if (vx2 != _modP(-u)) return null;
      x = _modP(x * _sqrtM1);
    }
    if (x == BigInt.zero && xSign == 1) return null;
    if ((x.isOdd ? 1 : 0) != xSign) {
      x = _p - x;
    }
    return _EdPoint(x, y, BigInt.one, _modP(x * y));
  }

  static BigInt _modP(BigInt v) {
    final r = v % _p;
    return r.isNegative ? r + _p : r;
  }

  static BigInt _decodeLittleEndian(List<int> bytes) {
    var result = BigInt.zero;
    for (var i = bytes.length - 1; i >= 0; i--) {
      result = (result << 8) | BigInt.from(bytes[i] & 0xff);
    }
    return result;
  }

  static Uint8List _encodeLittleEndian32(BigInt value) {
    final out = Uint8List(32);
    var cur = value;
    for (var i = 0; i < 32; i++) {
      out[i] = (cur & BigInt.from(0xff)).toInt();
      cur >>= 8;
    }
    return out;
  }
}

/// Pure-Dart FIPS 180-4 SHA-512 over 64-bit native Dart VM integers.
abstract final class _Sha512 {
  static const List<int> _k = <int>[
    0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc,
    0x3956c25bf348b538, 0x59f111f1b605d019, 0x923f82a4af194f9b, 0xab1c5ed5da6d8118,
    0xd807aa98a3030242, 0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2,
    0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235, 0xc19bf174cf692694,
    0xe49b69c19ef14ad2, 0xefbe4786384f25e3, 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65,
    0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5,
    0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4,
    0xc6e00bf33da88fc2, 0xd5a79147930aa725, 0x06ca6351e003826f, 0x142929670a0e6e70,
    0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df,
    0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b,
    0xa2bfe8a14cf10364, 0xa81a664bbc423001, 0xc24b8b70d0f89791, 0xc76c51a30654be30,
    0xd192e819d6ef5218, 0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8,
    0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8,
    0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb, 0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3,
    0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec,
    0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b,
    0xca273eceea26619c, 0xd186b8c721c0c207, 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178,
    0x06f067aa72176fba, 0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b,
    0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c,
    0x4cc5d4becb3e42b6, 0x597f299cfc657e2a, 0x5fcb6fab3ad6faec, 0x6c44198c4a475817,
  ];

  static Uint8List digest(List<int> data) {
    final len = data.length;
    final rem = (len + 17) % 128;
    final padZeros = rem == 0 ? 0 : 128 - rem;
    final totalLen = len + 1 + padZeros + 16;
    final msg = Uint8List(totalLen);
    msg.setRange(0, len, data);
    msg[len] = 0x80;

    final bitLen = BigInt.from(len) * BigInt.from(8);
    for (var i = 0; i < 16; i++) {
      msg[totalLen - 1 - i] = ((bitLen >> (i * 8)) & BigInt.from(0xff)).toInt();
    }

    var h0 = 0x6a09e667f3bcc908;
    var h1 = 0xbb67ae8584caa73b;
    var h2 = 0x3c6ef372fe94f82b;
    var h3 = 0xa54ff53a5f1d36f1;
    var h4 = 0x510e527fade682d1;
    var h5 = 0x9b05688c2b3e6c1f;
    var h6 = 0x1f83d9abfb41bd6b;
    var h7 = 0x5be0cd19137e2179;

    final w = Int64List(80);
    final view = ByteData.sublistView(msg);

    for (var offset = 0; offset < totalLen; offset += 128) {
      for (var i = 0; i < 16; i++) {
        w[i] = view.getInt64(offset + i * 8, Endian.big);
      }
      for (var i = 16; i < 80; i++) {
        final w15 = w[i - 15];
        final s0 = _rotr64(w15, 1) ^ _rotr64(w15, 8) ^ (w15 >>> 7);
        final w2 = w[i - 2];
        final s1 = _rotr64(w2, 19) ^ _rotr64(w2, 61) ^ (w2 >>> 6);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
      }

      var a = h0;
      var b = h1;
      var c = h2;
      var d = h3;
      var e = h4;
      var f = h5;
      var g = h6;
      var h = h7;

      for (var i = 0; i < 80; i++) {
        final s1 = _rotr64(e, 14) ^ _rotr64(e, 18) ^ _rotr64(e, 41);
        final ch = (e & f) ^ ((~e) & g);
        final temp1 = h + s1 + ch + _k[i] + w[i];
        final s0 = _rotr64(a, 28) ^ _rotr64(a, 34) ^ _rotr64(a, 39);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = s0 + maj;

        h = g;
        g = f;
        f = e;
        e = d + temp1;
        d = c;
        c = b;
        b = a;
        a = temp1 + temp2;
      }

      h0 += a;
      h1 += b;
      h2 += c;
      h3 += d;
      h4 += e;
      h5 += f;
      h6 += g;
      h7 += h;
    }

    final out = Uint8List(64);
    final outView = ByteData.sublistView(out);
    outView.setInt64(0, h0, Endian.big);
    outView.setInt64(8, h1, Endian.big);
    outView.setInt64(16, h2, Endian.big);
    outView.setInt64(24, h3, Endian.big);
    outView.setInt64(32, h4, Endian.big);
    outView.setInt64(40, h5, Endian.big);
    outView.setInt64(48, h6, Endian.big);
    outView.setInt64(56, h7, Endian.big);
    return out;
  }

  static int _rotr64(int x, int n) => (x >>> n) | (x << (64 - n));
}
