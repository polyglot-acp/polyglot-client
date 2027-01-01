import 'dart:typed_data';

/// Byte length of an RFC 8032 Ed25519 public key and private seed.
const int kEd25519KeyBytes = 32;

/// Hex character length of an RFC 8032 Ed25519 public key or iroh `EndpointId`.
const int kEd25519KeyHexLength = kEd25519KeyBytes * 2;

final BigInt _ed25519PrimeP = (BigInt.one << 255) - BigInt.from(19);
final BigInt _ed25519CurveD = BigInt.parse(
  '37095705934669439343138083508754565189542113879843219016388785533085940283555',
);
final BigInt _ed25519SqrtM1 = BigInt.parse(
  '19681161376707505956807079304988542015446066515923890162744021073123829784752',
);

/// Exact 5 RFC 8032 small-order torsion y-coordinates matching
/// `polyglot-server/internal/auth/peer_key.go` and Desktop
/// `DesktopPeerIdentity.tryDecodeValidatedPublicKeyHex`.
const List<List<int>> _ed25519SmallOrderYCoords = <List<int>>[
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

bool _isStrictLowerHex64(String value) {
  if (value.length != kEd25519KeyHexLength) return false;
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    final isDigit = c >= 0x30 && c <= 0x39;
    final isLowerHex = c >= 0x61 && c <= 0x66;
    if (!isDigit && !isLowerHex) return false;
  }
  return true;
}

Uint8List? _decodeLowerHex32(String hex) {
  if (!_isStrictLowerHex64(hex)) return null;
  final out = Uint8List(kEd25519KeyBytes);
  for (var i = 0; i < out.length; i++) {
    final parsed = int.tryParse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    if (parsed == null) return null;
    out[i] = parsed;
  }
  return out;
}

BigInt _modP(BigInt value) {
  final remainder = value % _ed25519PrimeP;
  return remainder.isNegative ? remainder + _ed25519PrimeP : remainder;
}

BigInt _decodeLittleEndian(List<int> bytes) {
  var result = BigInt.zero;
  for (var i = bytes.length - 1; i >= 0; i--) {
    result = (result << 8) | BigInt.from(bytes[i] & 0xff);
  }
  return result;
}

/// Returns `true` iff [raw] is a strictly 64-character lowercase hex string
/// suitable for a 32-byte Ed25519 secret key seed.
bool isValidEd25519SeedHex(String? raw) {
  if (raw == null) return false;
  return _isStrictLowerHex64(raw);
}

/// Returns `true` iff [publicKey] is malformed or encodes one of the 8
/// small-order Ed25519 torsion points (orders 1, 2, 4, or 8).
bool isSmallOrderEd25519PublicKey(Uint8List publicKey) {
  if (publicKey.length != kEd25519KeyBytes) return true;
  for (final candidate in _ed25519SmallOrderYCoords) {
    var diff = 0;
    for (var i = 0; i < 31; i++) {
      diff |= publicKey[i] ^ candidate[i];
    }
    diff |= (publicKey[31] & 0x7f) ^ candidate[31];
    if (diff == 0) return true;
  }
  return false;
}

/// Returns `true` iff [bytes] is a canonical compressed point on the Ed25519
/// twisted Edwards curve (`y < p`, valid quadratic residue for `x`, and
/// non-negative encoding of `x = 0`).
bool isValidEd25519CurvePoint(Uint8List bytes) {
  if (bytes.length != kEd25519KeyBytes) return false;
  final copy = Uint8List.fromList(bytes);
  final xSign = (copy[31] >> 7) & 1;
  copy[31] &= 0x7f;
  final y = _decodeLittleEndian(copy);
  if (y >= _ed25519PrimeP) return false;

  final y2 = _modP(y * y);
  final u = _modP(y2 - BigInt.one);
  final v = _modP(_modP(_ed25519CurveD * y2) + BigInt.one);
  final v3 = _modP(_modP(v * v) * v);
  final v7 = _modP(_modP(v3 * v3) * v);
  var x = _modP(
    _modP(u * v3) * _modP(u * v7).modPow((_ed25519PrimeP - BigInt.from(5)) >> 3, _ed25519PrimeP),
  );
  final vx2 = _modP(v * _modP(x * x));
  if (vx2 != u) {
    if (vx2 != _modP(-u)) return false;
    x = _modP(x * _ed25519SqrtM1);
  }
  if (x == BigInt.zero && xSign == 1) return false;
  return true;
}

/// Decodes and validates a canonical 64-character lowercase hex Ed25519 public
/// key (which is identical to an iroh `EndpointId` / `NodeId`).
///
/// Returns `null` if [publicKeyHex] is null, not 64 lowercase hex characters,
/// encodes a small-order Ed25519 torsion point, or is not a canonical point on
/// the Ed25519 curve.
Uint8List? tryDecodeValidatedEd25519PublicKeyHex(String? publicKeyHex) {
  if (publicKeyHex == null) return null;
  final raw = _decodeLowerHex32(publicKeyHex);
  if (raw == null) return null;
  if (isSmallOrderEd25519PublicKey(raw)) return null;
  if (!isValidEd25519CurvePoint(raw)) return null;
  return raw;
}

/// Returns `true` iff [publicKeyHex] is a validated, non-small-order, on-curve
/// 64-character lowercase hex Ed25519 public key / iroh `EndpointId`.
bool isValidEd25519PublicKeyHex(String? publicKeyHex) =>
    tryDecodeValidatedEd25519PublicKeyHex(publicKeyHex) != null;
