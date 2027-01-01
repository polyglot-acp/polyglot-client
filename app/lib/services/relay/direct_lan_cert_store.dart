import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart' show HookCrypto;

import '../../infra/desktop_peer_identity_store.dart';

/// Persisted or in-memory self-signed ECDSA P-256 TLS leaf certificate bundle
/// served by `DirectLanServer` (`PLG-42`).
///
/// The private key PEM is intentionally omitted from [toString].
final class DirectLanTlsBundle {
  DirectLanTlsBundle({
    required this.certificatePem,
    required this.privateKeyPem,
    required Uint8List certificateDer,
    required this.certFingerprint,
    this.notAfterUtc,
  }) : _certificateDer = Uint8List.fromList(certificateDer);

  /// X.509 v3 leaf certificate in PEM format (`-----BEGIN CERTIFICATE-----`).
  final String certificatePem;

  /// PKCS#8 ECDSA P-256 private key in PEM format (`-----BEGIN PRIVATE KEY-----`).
  final String privateKeyPem;

  final Uint8List _certificateDer;

  /// Canonical 64-character lowercase hex SHA-256 digest of [certificateDer]
  /// (`sha256(cert.der)`), pinned by dialing LAN peers (`PLG-42`).
  final String certFingerprint;

  /// Certificate expiration timestamp in UTC if parsed/known.
  final DateTime? notAfterUtc;

  /// Defensive copy of the raw DER-encoded X.509 v3 leaf certificate.
  Uint8List get certificateDer => Uint8List.fromList(_certificateDer);

  /// Builds a fresh [SecurityContext] configured with this certificate chain
  /// and PKCS#8 private key for `HttpServer.bindSecure`, zeroizing the
  /// temporary private key byte buffer immediately after loading.
  SecurityContext buildSecurityContext() {
    final context = SecurityContext(withTrustedRoots: false);
    final certBytes = Uint8List.fromList(utf8.encode(certificatePem));
    final keyBytes = Uint8List.fromList(utf8.encode(privateKeyPem));
    try {
      context.useCertificateChainBytes(certBytes);
      context.usePrivateKeyBytes(keyBytes);
    } finally {
      keyBytes.fillRange(0, keyBytes.length, 0);
    }
    return context;
  }

  @override
  String toString() =>
      'DirectLanTlsBundle(fingerprint=${certFingerprint.substring(0, 12)}..., '
      'notAfterUtc=$notAfterUtc)';
}

/// Abstract persistence port for the Desktop Host's self-signed Direct LAN TLS
/// certificate and private key (`PLG-42`).
abstract interface class DirectLanCertStore {
  /// Synchronously returns the cached [DirectLanTlsBundle] if already loaded.
  DirectLanTlsBundle? get cachedBundle;

  /// Loads an existing valid certificate bundle or generates, validates, and
  /// persists a new ECDSA P-256 self-signed X.509 v3 certificate bundle.
  Future<DirectLanTlsBundle> loadOrCreate();

  /// Generates and persists a brand-new certificate bundle, replacing any
  /// existing keypair.
  Future<DirectLanTlsBundle> rotate();

  /// Clears cached and persisted certificate/key material.
  Future<void> clear();
}

/// Pure in-memory [DirectLanCertStore] for deterministic unit tests.
final class MemoryDirectLanCertStore implements DirectLanCertStore {
  MemoryDirectLanCertStore({
    Random? random,
    DateTime Function()? clock,
    this.commonName = DirectLanSelfSignedCertGenerator.defaultCommonName,
  }) : _random = random ?? Random.secure(),
       _clock = clock ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();

  final Random _random;
  final DateTime Function() _clock;
  final String commonName;

  DirectLanTlsBundle? _cached;

  @override
  DirectLanTlsBundle? get cachedBundle => _cached;

  @override
  Future<DirectLanTlsBundle> loadOrCreate() async {
    final existing = _cached;
    if (existing != null && !_isExpired(existing, _clock())) {
      return existing;
    }
    return rotate();
  }

  @override
  Future<DirectLanTlsBundle> rotate() async {
    final generated = DirectLanSelfSignedCertGenerator.generate(
      random: _random,
      nowUtc: _clock(),
      commonName: commonName,
    );
    _cached = generated;
    return generated;
  }

  @override
  Future<void> clear() async {
    _cached = null;
  }
}

/// File-backed [DirectLanCertStore] persisting the public leaf certificate PEM
/// atomically while protecting the PKCS#8 private key through
/// [DesktopSecretProtector] (Windows DPAPI fail-closed + POSIX pre-`chmod 600`
/// fail-closed) (`PLG-42`).
final class FileDirectLanCertStore implements DirectLanCertStore {
  FileDirectLanCertStore({
    required this.directoryPath,
    this.certFileName = defaultCertFileName,
    this.keyFileName = defaultKeyFileName,
    this.commonName = DirectLanSelfSignedCertGenerator.defaultCommonName,
    DesktopSecretProtector? keyProtector,
    String? privateKeySecretKey,
    this.enableWindowsDpapi = true,
    Random? random,
    DateTime Function()? clock,
    this._posixChmodRunner,
  }) : _random = random ?? Random.secure(),
       _clock = clock ?? _utcNow,
       _keyProtector =
           keyProtector ??
           FileDesktopSecretProtector(
             directoryPath: directoryPath,
             defaultFileName: keyFileName,
             enableWindowsDpapi: enableWindowsDpapi,
             posixChmodRunner: _posixChmodRunner,
           ),
       _privateKeySecretKey =
           privateKeySecretKey ??
           (keyProtector == null
               ? DesktopPeerIdentityStore.defaultSecretKey
               : defaultPrivateKeySecretName);

  static DateTime _utcNow() => DateTime.now().toUtc();

  static const String defaultCertFileName = 'direct_lan_cert.pem';
  static const String defaultKeyFileName = 'direct_lan_key.pem';
  static const String defaultPrivateKeySecretName = 'direct_lan_tls_key_v1';

  /// Regenerate persisted self-signed certificates when within 30 days of
  /// expiry so long-lived hosts never present an expired leaf cert.
  static const Duration renewalLeadTime = Duration(days: 30);

  final String directoryPath;
  final String certFileName;
  final String keyFileName;
  final String commonName;
  final bool enableWindowsDpapi;
  final Random _random;
  final DateTime Function() _clock;
  final DesktopSecretProtector _keyProtector;
  final String _privateKeySecretKey;
  final Future<int> Function(String mode, String path)? _posixChmodRunner;

  DirectLanTlsBundle? _cached;
  Future<DirectLanTlsBundle>? _inflightLoad;
  Future<void> _writeChain = Future<void>.value();
  int _generation = 0;
  int _tmpSeq = 0;

  String get certFilePath => p.join(directoryPath, certFileName);
  String get keyFilePath => p.join(directoryPath, keyFileName);

  @override
  DirectLanTlsBundle? get cachedBundle => _cached;

  @override
  Future<DirectLanTlsBundle> loadOrCreate() {
    final existing = _cached;
    if (existing != null && !_isExpired(existing, _clock())) {
      return Future<DirectLanTlsBundle>.value(existing);
    }
    final inflight = _inflightLoad;
    if (inflight != null) return inflight;
    final startGen = _generation;
    final future = _loadOrCreateInternal(startGen);
    _inflightLoad = future;
    return future.whenComplete(() {
      if (identical(_inflightLoad, future)) {
        _inflightLoad = null;
      }
    });
  }

  Future<DirectLanTlsBundle> _loadOrCreateInternal(int startGen) async {
    final loaded = await _tryLoadPersisted();
    if (_generation != startGen) {
      final current = _cached;
      if (current != null && !_isExpired(current, _clock())) return current;
      throw StateError(
        'FileDirectLanCertStore was cleared while loadOrCreate() was in flight.',
      );
    }
    if (loaded != null && !_isExpired(loaded, _clock())) {
      _cached = loaded;
      return loaded;
    }
    return _rotateInternal(expectedStartGen: startGen);
  }

  Future<DirectLanTlsBundle?> _tryLoadPersisted() async {
    final certFile = File(certFilePath);
    if (!await certFile.exists()) {
      return null;
    }
    Uint8List? rawKeyBytes;
    try {
      rawKeyBytes = await _keyProtector.readSecret(_privateKeySecretKey);
      if (rawKeyBytes == null || rawKeyBytes.isEmpty) {
        return null;
      }
      final certPem = await certFile.readAsString();
      final keyPem = utf8.decode(rawKeyBytes);
      final der = DirectLanSelfSignedCertGenerator.tryDecodeCertificatePem(
        certPem,
      );
      if (der == null || der.isEmpty) return null;
      final notAfter = DirectLanSelfSignedCertGenerator.tryReadNotAfterUtc(der);
      final fingerprint = DirectLanSelfSignedCertGenerator.computeFingerprint(
        der,
      );
      final bundle = DirectLanTlsBundle(
        certificatePem: certPem,
        privateKeyPem: keyPem,
        certificateDer: der,
        certFingerprint: fingerprint,
        notAfterUtc: notAfter,
      );
      // Validate BoringSSL accepts both the leaf cert and matching private key.
      bundle.buildSecurityContext();
      return bundle;
    } catch (_) {
      return null;
    } finally {
      if (rawKeyBytes != null) {
        rawKeyBytes.fillRange(0, rawKeyBytes.length, 0);
      }
    }
  }

  @override
  Future<DirectLanTlsBundle> rotate() => _rotateInternal();

  Future<DirectLanTlsBundle> _rotateInternal({int? expectedStartGen}) async {
    final gen = expectedStartGen ?? (++_generation);
    final generated = DirectLanSelfSignedCertGenerator.generate(
      random: _random,
      nowUtc: _clock(),
      commonName: commonName,
    );
    await _persistBundle(generated);
    if (_generation != gen) {
      final current = _cached;
      if (current != null) return current;
      throw StateError(
        'FileDirectLanCertStore was cleared while certificate rotation was in flight.',
      );
    }
    _cached = generated;
    return generated;
  }

  @override
  Future<void> clear() async {
    _generation += 1;
    _inflightLoad = null;
    _cached = null;
    await _enqueueWrite(() async {
      await _keyProtector.deleteSecret(_privateKeySecretKey);
      for (final path in <String>[certFilePath, keyFilePath]) {
        final f = File(path);
        if (await f.exists()) {
          await f.delete();
        }
      }
    });
  }

  Future<void> _persistBundle(DirectLanTlsBundle bundle) =>
      _enqueueWrite(() async {
        final dir = Directory(directoryPath);
        if (!await dir.exists()) {
          await dir.create(recursive: true);
          if (!Platform.isWindows || _posixChmodRunner != null) {
            final dirCode = await _runChmod('700', dir.path);
            if (dirCode != 0) {
              throw FileSystemException(
                'chmod 700 failed with exit code $dirCode for TLS cert directory.',
                dir.path,
              );
            }
          }
        }
        final keyBytes = Uint8List.fromList(utf8.encode(bundle.privateKeyPem));
        try {
          await _keyProtector.writeSecret(_privateKeySecretKey, keyBytes);
        } finally {
          keyBytes.fillRange(0, keyBytes.length, 0);
        }
        await _writeAtomicFile(
          path: certFilePath,
          bytes: Uint8List.fromList(utf8.encode(bundle.certificatePem)),
          mode: '600',
        );
      });

  Future<void> _writeAtomicFile({
    required String path,
    required Uint8List bytes,
    required String mode,
  }) async {
    final target = File(path);
    final tmp = File(
      '${target.path}.tmp.$pid.${DateTime.now().microsecondsSinceEpoch}.${++_tmpSeq}',
    );
    try {
      if (!Platform.isWindows || _posixChmodRunner != null) {
        await tmp.create(exclusive: true);
        final chmodExit = await _runChmod(mode, tmp.path);
        if (chmodExit != 0) {
          throw FileSystemException(
            'chmod $mode failed with exit code $chmodExit; refusing to persist TLS material.',
            tmp.path,
          );
        }
      }
      await tmp.writeAsBytes(bytes, flush: true);
      if (Platform.isWindows && await target.exists()) {
        try {
          await tmp.rename(target.path);
        } on FileSystemException {
          await target.delete();
          await tmp.rename(target.path);
        }
      } else {
        await tmp.rename(target.path);
      }
    } catch (_) {
      try {
        if (await tmp.exists()) {
          await tmp.delete();
        }
      } catch (_) {
        // Best-effort temp file cleanup.
      }
      rethrow;
    }
  }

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
}

bool _isExpired(DirectLanTlsBundle bundle, DateTime nowUtc) {
  final notAfter = bundle.notAfterUtc;
  if (notAfter == null) return false;
  return !notAfter.isAfter(
    nowUtc.toUtc().add(FileDirectLanCertStore.renewalLeadTime),
  );
}

// =============================================================================
// Pure-Dart ECDSA P-256 + ASN.1 DER X.509 v3 Self-Signed Certificate Generator
// =============================================================================

/// Generates pure-Dart ECDSA P-256 (`prime256v1`) self-signed X.509 v3
/// certificates and PKCS#8 private keys without external CLI or pub
/// dependencies (`PLG-42`).
abstract final class DirectLanSelfSignedCertGenerator {
  static const String defaultCommonName = 'polyglot-lan.internal.example';
  static const String defaultOrganization = 'Polyglot';

  /// Validity window for locally pinned LAN leaf certificates (10 years).
  static const Duration defaultValidity = Duration(days: 3650);

  /// Backdate `notBefore` by 1 day to tolerate minor LAN clock skew.
  static const Duration clockSkewBackdate = Duration(days: 1);

  /// Generates a self-signed ECDSA P-256 X.509 v3 certificate and matching
  /// PKCS#8 private key PEM bundle.
  static DirectLanTlsBundle generate({
    Random? random,
    DateTime? nowUtc,
    String commonName = defaultCommonName,
    String organization = defaultOrganization,
    Duration validity = defaultValidity,
  }) {
    final rng = random ?? Random.secure();
    final now = (nowUtc ?? DateTime.now()).toUtc();
    final notBefore = now.subtract(clockSkewBackdate);
    final notAfter = now.add(validity);

    final keyPair = _P256.generateKeyPair(rng);
    final pubKeyUncompressed = _P256.encodeUncompressedPoint(keyPair.publicKey);
    final serialBytes = _generatePositiveSerialNumber(rng);

    final tbsCertDer = _buildTbsCertificateDer(
      serialNumberBytes: serialBytes,
      commonName: commonName,
      organization: organization,
      notBeforeUtc: notBefore,
      notAfterUtc: notAfter,
      uncompressedPublicKey: pubKeyUncompressed,
    );

    final tbsDigest = HookCrypto.sha256Bytes(tbsCertDer);
    final sig = _P256.signDigest(
      privateScalar: keyPair.privateScalar,
      digest: tbsDigest,
      random: rng,
    );
    if (!_P256.verifyDigest(
      publicKey: keyPair.publicKey,
      digest: tbsDigest,
      r: sig.r,
      s: sig.s,
    )) {
      throw StateError(
        'Generated ECDSA P-256 self-signed certificate signature failed self-verification.',
      );
    }

    final ecdsaSigDer = _Der.sequence(<Uint8List>[
      _Der.integerBigInt(sig.r),
      _Der.integerBigInt(sig.s),
    ]);

    final certDer = _Der.sequence(<Uint8List>[
      tbsCertDer,
      _ecdsaWithSha256AlgorithmId(),
      _Der.bitString(ecdsaSigDer),
    ]);

    final pkcs8Der = _buildPkcs8PrivateKeyDer(
      privateScalar: keyPair.privateScalar,
      uncompressedPublicKey: pubKeyUncompressed,
    );

    final certPem = _encodePem('CERTIFICATE', certDer);
    late final String keyPem;
    try {
      keyPem = _encodePem('PRIVATE KEY', pkcs8Der);
    } finally {
      pkcs8Der.fillRange(0, pkcs8Der.length, 0);
    }
    final fingerprint = computeFingerprint(certDer);

    final bundle = DirectLanTlsBundle(
      certificatePem: certPem,
      privateKeyPem: keyPem,
      certificateDer: certDer,
      certFingerprint: fingerprint,
      notAfterUtc: notAfter,
    );
    // Sanity-check that BoringSSL accepts the generated cert + key pair.
    bundle.buildSecurityContext();
    return bundle;
  }

  /// Computes the canonical 64-character lowercase hex SHA-256 fingerprint of
  /// a DER-encoded X.509 certificate (`sha256(cert.der)`).
  static String computeFingerprint(List<int> certificateDer) {
    final digest = HookCrypto.sha256Bytes(certificateDer);
    final buf = StringBuffer();
    for (final b in digest) {
      buf.write((b & 0xff).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  /// Extracts the DER bytes of the first `CERTIFICATE` PEM block, or `null`.
  static Uint8List? tryDecodeCertificatePem(String pem) {
    const begin = '-----BEGIN CERTIFICATE-----';
    const end = '-----END CERTIFICATE-----';
    final startIdx = pem.indexOf(begin);
    if (startIdx < 0) return null;
    final bodyStart = startIdx + begin.length;
    final endIdx = pem.indexOf(end, bodyStart);
    if (endIdx < 0) return null;
    final cleaned = pem
        .substring(bodyStart, endIdx)
        .replaceAll(RegExp(r'\s+'), '');
    if (cleaned.isEmpty) return null;
    try {
      return Uint8List.fromList(base64Decode(cleaned));
    } on FormatException {
      return null;
    }
  }

  /// Parses the `notAfter` UTC timestamp from a DER-encoded X.509 certificate,
  /// returning `null` if the DER structure cannot be parsed.
  static DateTime? tryReadNotAfterUtc(Uint8List certDer) {
    try {
      final root = _DerReader(certDer).readTlv(expectedTag: 0x30);
      final certReader = _DerReader(root.value);
      final tbs = certReader.readTlv(expectedTag: 0x30);
      final tbsReader = _DerReader(tbs.value);
      final first = tbsReader.readTlv();
      if (first.tag == 0xa0) {
        // Explicit v3 version present -> read serialNumber next.
        tbsReader.readTlv(expectedTag: 0x02);
      } else if (first.tag != 0x02) {
        return null;
      }
      tbsReader.readTlv(expectedTag: 0x30); // signature algorithm
      tbsReader.readTlv(expectedTag: 0x30); // issuer
      final validity = tbsReader.readTlv(expectedTag: 0x30);
      final valReader = _DerReader(validity.value);
      valReader.readTlv(); // notBefore
      final notAfterTlv = valReader.readTlv();
      return _parseAsn1TimeUtc(notAfterTlv.tag, notAfterTlv.value);
    } catch (_) {
      return null;
    }
  }

  static DateTime? _parseAsn1TimeUtc(int tag, Uint8List bytes) {
    final text = ascii.decode(bytes);
    if (tag == 0x17 && text.length == 13 && text.endsWith('Z')) {
      final yy = int.tryParse(text.substring(0, 2));
      final mm = int.tryParse(text.substring(2, 4));
      final dd = int.tryParse(text.substring(4, 6));
      final hh = int.tryParse(text.substring(6, 8));
      final mi = int.tryParse(text.substring(8, 10));
      final ss = int.tryParse(text.substring(10, 12));
      if (yy == null ||
          mm == null ||
          dd == null ||
          hh == null ||
          mi == null ||
          ss == null) {
        return null;
      }
      final year = yy >= 50 ? 1900 + yy : 2000 + yy;
      return DateTime.utc(year, mm, dd, hh, mi, ss);
    }
    if (tag == 0x18 && text.length == 15 && text.endsWith('Z')) {
      final yyyy = int.tryParse(text.substring(0, 4));
      final mm = int.tryParse(text.substring(4, 6));
      final dd = int.tryParse(text.substring(6, 8));
      final hh = int.tryParse(text.substring(8, 10));
      final mi = int.tryParse(text.substring(10, 12));
      final ss = int.tryParse(text.substring(12, 14));
      if (yyyy == null ||
          mm == null ||
          dd == null ||
          hh == null ||
          mi == null ||
          ss == null) {
        return null;
      }
      return DateTime.utc(yyyy, mm, dd, hh, mi, ss);
    }
    return null;
  }

  // Standard OIDs (encoded DER body bytes).
  static const List<int> _oidEcPublicKey = <int>[
    0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, // 1.2.840.10045.2.1
  ];
  static const List<int> _oidPrime256v1 = <int>[
    0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, // 1.2.840.10045.3.1.7
  ];
  static const List<int> _oidEcdsaWithSha256 = <int>[
    0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02, // 1.2.840.10045.4.3.2
  ];
  static const List<int> _oidCommonName = <int>[0x55, 0x04, 0x03]; // 2.5.4.3
  static const List<int> _oidOrganization = <int>[0x55, 0x04, 0x0a]; // 2.5.4.10
  static const List<int> _oidKeyUsage = <int>[0x55, 0x1d, 0x0f]; // 2.5.29.15
  static const List<int> _oidSubjectAltName = <int>[
    0x55, 0x1d, 0x11, // 2.5.29.17
  ];
  static const List<int> _oidBasicConstraints = <int>[
    0x55, 0x1d, 0x13, // 2.5.29.19
  ];
  static const List<int> _oidExtKeyUsage = <int>[
    0x55, 0x1d, 0x25, // 2.5.29.37
  ];
  static const List<int> _oidServerAuth = <int>[
    0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01, // 1.3.6.1.5.5.7.3.1
  ];

  static Uint8List _ecdsaWithSha256AlgorithmId() =>
      _Der.sequence(<Uint8List>[_Der.oid(_oidEcdsaWithSha256)]);

  static Uint8List _ecPublicKeyAlgorithmId() => _Der.sequence(<Uint8List>[
    _Der.oid(_oidEcPublicKey),
    _Der.oid(_oidPrime256v1),
  ]);

  static Uint8List _buildNameDer({
    required String organization,
    required String commonName,
  }) {
    final orgRdn = _Der.set(<Uint8List>[
      _Der.sequence(<Uint8List>[
        _Der.oid(_oidOrganization),
        _Der.utf8String(organization),
      ]),
    ]);
    final cnRdn = _Der.set(<Uint8List>[
      _Der.sequence(<Uint8List>[
        _Der.oid(_oidCommonName),
        _Der.utf8String(commonName),
      ]),
    ]);
    return _Der.sequence(<Uint8List>[orgRdn, cnRdn]);
  }

  static Uint8List _buildTbsCertificateDer({
    required Uint8List serialNumberBytes,
    required String commonName,
    required String organization,
    required DateTime notBeforeUtc,
    required DateTime notAfterUtc,
    required Uint8List uncompressedPublicKey,
  }) {
    final version = _Der.explicitTag(0, _Der.integerInt(2)); // X.509 v3
    final serial = _Der.integerUnsignedBytes(serialNumberBytes);
    final sigAlg = _ecdsaWithSha256AlgorithmId();
    final name = _buildNameDer(
      organization: organization,
      commonName: commonName,
    );
    final validity = _Der.sequence(<Uint8List>[
      _Der.asn1Time(notBeforeUtc),
      _Der.asn1Time(notAfterUtc),
    ]);
    final spki = _Der.sequence(<Uint8List>[
      _ecPublicKeyAlgorithmId(),
      _Der.bitString(uncompressedPublicKey),
    ]);

    // BasicConstraints: critical=TRUE, cA=FALSE (omitted per DER default rule).
    final basicConstraintsExt = _Der.sequence(<Uint8List>[
      _Der.oid(_oidBasicConstraints),
      _Der.boolean(true),
      _Der.octetString(_Der.sequence(const <Uint8List>[])),
    ]);

    // KeyUsage: critical=TRUE, digitalSignature (bit 0 => 0x80, 7 unused bits).
    final keyUsageExt = _Der.sequence(<Uint8List>[
      _Der.oid(_oidKeyUsage),
      _Der.boolean(true),
      _Der.octetString(
        _Der.tlv(0x03, Uint8List.fromList(const <int>[0x07, 0x80])),
      ),
    ]);

    // ExtKeyUsage: id-kp-serverAuth.
    final extKeyUsageExt = _Der.sequence(<Uint8List>[
      _Der.oid(_oidExtKeyUsage),
      _Der.octetString(_Der.sequence(<Uint8List>[_Der.oid(_oidServerAuth)])),
    ]);

    // SubjectAltName: DNS:localhost, DNS:<commonName>, IP:127.0.0.1.
    final sanEntries = <Uint8List>[
      _Der.tlv(0x82, Uint8List.fromList(ascii.encode('localhost'))),
      if (commonName != 'localhost')
        _Der.tlv(0x82, Uint8List.fromList(utf8.encode(commonName))),
      _Der.tlv(0x87, Uint8List.fromList(const <int>[127, 0, 0, 1])),
    ];
    final sanExt = _Der.sequence(<Uint8List>[
      _Der.oid(_oidSubjectAltName),
      _Der.octetString(_Der.sequence(sanEntries)),
    ]);

    final extensions = _Der.explicitTag(
      3,
      _Der.sequence(<Uint8List>[
        basicConstraintsExt,
        keyUsageExt,
        extKeyUsageExt,
        sanExt,
      ]),
    );

    return _Der.sequence(<Uint8List>[
      version,
      serial,
      sigAlg,
      name,
      validity,
      name,
      spki,
      extensions,
    ]);
  }

  static Uint8List _buildPkcs8PrivateKeyDer({
    required BigInt privateScalar,
    required Uint8List uncompressedPublicKey,
  }) {
    final dBytes = _P256.encodeBigEndian32(privateScalar);
    Uint8List? ecPrivateKey;
    try {
      ecPrivateKey = _Der.sequence(<Uint8List>[
        _Der.integerInt(1),
        _Der.octetString(dBytes),
        _Der.explicitTag(1, _Der.bitString(uncompressedPublicKey)),
      ]);
      return _Der.sequence(<Uint8List>[
        _Der.integerInt(0),
        _ecPublicKeyAlgorithmId(),
        _Der.octetString(ecPrivateKey),
      ]);
    } finally {
      dBytes.fillRange(0, dBytes.length, 0);
      if (ecPrivateKey != null) {
        ecPrivateKey.fillRange(0, ecPrivateKey.length, 0);
      }
    }
  }

  static Uint8List _generatePositiveSerialNumber(Random rng) {
    final bytes = Uint8List(16);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = rng.nextInt(256);
    }
    bytes[0] &= 0x7f; // Ensure positive ASN.1 integer without extra sign byte.
    if (bytes[0] == 0) {
      bytes[0] = 0x01;
    }
    return bytes;
  }

  static String _encodePem(String label, Uint8List der) {
    final b64 = base64Encode(der);
    final buf = StringBuffer('-----BEGIN $label-----\n');
    for (var i = 0; i < b64.length; i += 64) {
      final end = (i + 64 < b64.length) ? i + 64 : b64.length;
      buf.writeln(b64.substring(i, end));
    }
    buf.writeln('-----END $label-----');
    return buf.toString();
  }
}

// =============================================================================
// Minimal ASN.1 DER Encoder & Reader
// =============================================================================

abstract final class _Der {
  static Uint8List tlv(int tag, List<int> value) {
    final lenBytes = _encodeLength(value.length);
    final out = Uint8List(1 + lenBytes.length + value.length);
    out[0] = tag;
    out.setRange(1, 1 + lenBytes.length, lenBytes);
    out.setRange(1 + lenBytes.length, out.length, value);
    return out;
  }

  static Uint8List _encodeLength(int length) {
    if (length < 0x80) {
      return Uint8List.fromList(<int>[length]);
    }
    final bytes = <int>[];
    var v = length;
    while (v > 0) {
      bytes.add(v & 0xff);
      v >>= 8;
    }
    final reversed = bytes.reversed.toList(growable: false);
    return Uint8List.fromList(<int>[0x80 | reversed.length, ...reversed]);
  }

  static Uint8List concat(List<Uint8List> items) {
    var total = 0;
    for (final item in items) {
      total += item.length;
    }
    final out = Uint8List(total);
    var offset = 0;
    for (final item in items) {
      out.setRange(offset, offset + item.length, item);
      offset += item.length;
    }
    return out;
  }

  static Uint8List sequence(List<Uint8List> items) => tlv(0x30, concat(items));

  static Uint8List set(List<Uint8List> items) => tlv(0x31, concat(items));

  static Uint8List explicitTag(int tagNumber, Uint8List inner) =>
      tlv(0xa0 | (tagNumber & 0x1f), inner);

  static Uint8List boolean(bool value) =>
      tlv(0x01, <int>[value ? 0xff : 0x00]);

  static Uint8List oid(List<int> encodedOidBody) => tlv(0x06, encodedOidBody);

  static Uint8List octetString(List<int> bytes) => tlv(0x04, bytes);

  static Uint8List bitString(List<int> bytes) {
    final out = Uint8List(1 + bytes.length);
    out[0] = 0x00; // zero unused bits
    out.setRange(1, out.length, bytes);
    return tlv(0x03, out);
  }

  static Uint8List utf8String(String value) => tlv(0x0c, utf8.encode(value));

  static Uint8List integerInt(int value) => integerBigInt(BigInt.from(value));

  static Uint8List integerBigInt(BigInt value) {
    if (value.isNegative) {
      throw ArgumentError.value(value, 'value', 'Expected non-negative BigInt');
    }
    if (value == BigInt.zero) {
      return tlv(0x02, const <int>[0x00]);
    }
    final bytes = <int>[];
    var v = value;
    while (v > BigInt.zero) {
      bytes.add((v & BigInt.from(0xff)).toInt());
      v >>= 8;
    }
    final bigEndian = bytes.reversed.toList(growable: true);
    if ((bigEndian.first & 0x80) != 0) {
      bigEndian.insert(0, 0x00);
    }
    return tlv(0x02, bigEndian);
  }

  static Uint8List integerUnsignedBytes(Uint8List raw) {
    var start = 0;
    while (start < raw.length - 1 && raw[start] == 0) {
      start += 1;
    }
    final trimmed = raw.sublist(start);
    if ((trimmed.first & 0x80) != 0) {
      final padded = Uint8List(trimmed.length + 1);
      padded[0] = 0x00;
      padded.setRange(1, padded.length, trimmed);
      return tlv(0x02, padded);
    }
    return tlv(0x02, trimmed);
  }

  /// Encodes UTC time as UTCTime (`year < 2050`) or GeneralizedTime
  /// (`year >= 2050`) per RFC 5280 §4.1.2.5.
  static Uint8List asn1Time(DateTime dt) {
    final u = dt.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    if (u.year >= 1950 && u.year <= 2049) {
      final yy = two(u.year % 100);
      final s =
          '$yy${two(u.month)}${two(u.day)}${two(u.hour)}${two(u.minute)}${two(u.second)}Z';
      return tlv(0x17, ascii.encode(s));
    }
    final yyyy = u.year.toString().padLeft(4, '0');
    final s =
        '$yyyy${two(u.month)}${two(u.day)}${two(u.hour)}${two(u.minute)}${two(u.second)}Z';
    return tlv(0x18, ascii.encode(s));
  }
}

final class _DerTlv {
  const _DerTlv(this.tag, this.value);
  final int tag;
  final Uint8List value;
}

final class _DerReader {
  _DerReader(this._bytes);
  final Uint8List _bytes;
  int _offset = 0;

  _DerTlv readTlv({int? expectedTag}) {
    if (_offset >= _bytes.length) {
      throw const FormatException('Unexpected end of DER input.');
    }
    final tag = _bytes[_offset++];
    if (expectedTag != null && tag != expectedTag) {
      throw FormatException(
        'Unexpected DER tag 0x${tag.toRadixString(16)}; expected 0x${expectedTag.toRadixString(16)}.',
      );
    }
    if (_offset >= _bytes.length) {
      throw const FormatException('Truncated DER length.');
    }
    final firstLen = _bytes[_offset++];
    int length;
    if ((firstLen & 0x80) == 0) {
      length = firstLen;
    } else {
      final count = firstLen & 0x7f;
      if (count == 0 || count > 4 || _offset + count > _bytes.length) {
        throw const FormatException('Invalid DER multi-byte length.');
      }
      length = 0;
      for (var i = 0; i < count; i++) {
        length = (length << 8) | _bytes[_offset++];
      }
    }
    if (_offset + length > _bytes.length) {
      throw const FormatException('Truncated DER value.');
    }
    final value = Uint8List.sublistView(_bytes, _offset, _offset + length);
    _offset += length;
    return _DerTlv(tag, value);
  }
}

// =============================================================================
// Pure-Dart NIST P-256 (secp256r1 / prime256v1) ECDSA Sign & Verify
// =============================================================================

final class _P256Point {
  const _P256Point(this.x, this.y, {this.isInfinity = false});
  static final _P256Point infinity = _P256Point(
    BigInt.zero,
    BigInt.zero,
    isInfinity: true,
  );

  final BigInt x;
  final BigInt y;
  final bool isInfinity;
}

abstract final class _P256 {
  static final BigInt _p = BigInt.parse(
    'ffffffff00000001000000000000000000000000ffffffffffffffffffffffff',
    radix: 16,
  );
  static final BigInt _a = _p - BigInt.from(3);
  static final BigInt _b = BigInt.parse(
    '5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b',
    radix: 16,
  );
  static final BigInt _n = BigInt.parse(
    'ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551',
    radix: 16,
  );
  static final BigInt _halfN = _n >> 1;
  static final _P256Point _g = _P256Point(
    BigInt.parse(
      '6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296',
      radix: 16,
    ),
    BigInt.parse(
      '4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5',
      radix: 16,
    ),
  );

  static ({BigInt privateScalar, _P256Point publicKey}) generateKeyPair(
    Random rng,
  ) {
    final d = _randomScalar(rng);
    final q = _scalarMult(d, _g);
    if (q.isInfinity || !_isOnCurve(q)) {
      throw StateError('Generated P-256 public key is not on curve.');
    }
    return (privateScalar: d, publicKey: q);
  }

  static ({BigInt r, BigInt s}) signDigest({
    required BigInt privateScalar,
    required Uint8List digest,
    required Random random,
  }) {
    final z = _decodeBigEndian(digest);
    while (true) {
      final k = _randomScalar(random);
      final pt = _scalarMult(k, _g);
      if (pt.isInfinity) continue;
      final r = pt.x % _n;
      if (r == BigInt.zero) continue;
      final kInv = k.modInverse(_n);
      var s = (kInv * (z + r * privateScalar)) % _n;
      if (s == BigInt.zero) continue;
      // Canonical low-S normalization.
      if (s > _halfN) {
        s = _n - s;
      }
      return (r: r, s: s);
    }
  }

  static bool verifyDigest({
    required _P256Point publicKey,
    required Uint8List digest,
    required BigInt r,
    required BigInt s,
  }) {
    if (publicKey.isInfinity || !_isOnCurve(publicKey)) return false;
    if (r <= BigInt.zero || r >= _n || s <= BigInt.zero || s >= _n) {
      return false;
    }
    final z = _decodeBigEndian(digest);
    final w = s.modInverse(_n);
    final u1 = (z * w) % _n;
    final u2 = (r * w) % _n;
    final pt = _pointAdd(_scalarMult(u1, _g), _scalarMult(u2, publicKey));
    if (pt.isInfinity) return false;
    return (pt.x % _n) == r;
  }

  static Uint8List encodeUncompressedPoint(_P256Point pt) {
    final out = Uint8List(65);
    out[0] = 0x04;
    out.setRange(1, 33, encodeBigEndian32(pt.x));
    out.setRange(33, 65, encodeBigEndian32(pt.y));
    return out;
  }

  static Uint8List encodeBigEndian32(BigInt value) {
    final out = Uint8List(32);
    var cur = value;
    for (var i = 31; i >= 0; i--) {
      out[i] = (cur & BigInt.from(0xff)).toInt();
      cur >>= 8;
    }
    return out;
  }

  static BigInt _randomScalar(Random rng) {
    final bytes = Uint8List(32);
    while (true) {
      for (var i = 0; i < 32; i++) {
        bytes[i] = rng.nextInt(256);
      }
      final candidate = _decodeBigEndian(bytes);
      if (candidate >= BigInt.one && candidate < _n) {
        return candidate;
      }
    }
  }

  static BigInt _decodeBigEndian(List<int> bytes) {
    var result = BigInt.zero;
    for (final b in bytes) {
      result = (result << 8) | BigInt.from(b & 0xff);
    }
    return result;
  }

  static bool _isOnCurve(_P256Point pt) {
    if (pt.isInfinity) return false;
    final lhs = _modP(pt.y * pt.y);
    final rhs = _modP(pt.x * pt.x * pt.x + _a * pt.x + _b);
    return lhs == rhs;
  }

  static BigInt _modP(BigInt v) {
    final r = v % _p;
    return r.isNegative ? r + _p : r;
  }

  static _P256Point _pointDouble(_P256Point pt) {
    if (pt.isInfinity || pt.y == BigInt.zero) return _P256Point.infinity;
    final num = _modP(BigInt.from(3) * pt.x * pt.x + _a);
    final den = _modP(BigInt.two * pt.y).modInverse(_p);
    final lambda = _modP(num * den);
    final x3 = _modP(lambda * lambda - BigInt.two * pt.x);
    final y3 = _modP(lambda * (pt.x - x3) - pt.y);
    return _P256Point(x3, y3);
  }

  static _P256Point _pointAdd(_P256Point p1, _P256Point p2) {
    if (p1.isInfinity) return p2;
    if (p2.isInfinity) return p1;
    if (p1.x == p2.x) {
      if (_modP(p1.y + p2.y) == BigInt.zero) {
        return _P256Point.infinity;
      }
      return _pointDouble(p1);
    }
    final num = _modP(p2.y - p1.y);
    final den = _modP(p2.x - p1.x).modInverse(_p);
    final lambda = _modP(num * den);
    final x3 = _modP(lambda * lambda - p1.x - p2.x);
    final y3 = _modP(lambda * (p1.x - x3) - p1.y);
    return _P256Point(x3, y3);
  }

  static _P256Point _scalarMult(BigInt k, _P256Point pt) {
    var acc = _P256Point.infinity;
    var addend = pt;
    var scalar = k;
    while (scalar > BigInt.zero) {
      if (scalar.isOdd) {
        acc = _pointAdd(acc, addend);
      }
      addend = _pointDouble(addend);
      scalar >>= 1;
    }
    return acc;
  }
}
