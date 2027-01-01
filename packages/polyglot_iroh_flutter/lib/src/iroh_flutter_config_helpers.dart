import 'dart:io' show InternetAddress, InternetAddressType;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:polyglot_iroh_transport/polyglot_iroh_transport.dart';

/// Maximum bytes requested per native FFI `RecvStream.read(...)` call (64 KiB,
/// aligned with QUIC flow-control stream read chunks).
const int kIrohFlutterReadChunkBytes = 64 * 1024;

/// Maximum unsigned 32-bit QUIC application error code accepted by
/// `iroh_flutter`'s `Connection.close` (`VarInt::from_u32`).
const int kMaxQuicU32ErrorCode = 0xFFFFFFFF;

/// Validated, fail-closed relay and address-lookup plan derived from an
/// [IrohEndpointConfig] before initializing native `iroh_flutter` (`PLG-43`).
@immutable
final class IrohRelayModePlan {
  const IrohRelayModePlan({
    required this.useCustomRelayOnly,
    required this.customRelayUrls,
    required this.disablePublicAddressLookup,
    required this.alpn,
  });

  /// Whether the native endpoint MUST bind with `RelayMode.custom(...)` rather
  /// than `RelayMode.n0Default`.
  final bool useCustomRelayOnly;

  /// Normalized self-hosted `iroh-relay` URL(s) when [useCustomRelayOnly] is
  /// `true`, or empty when default public relays are explicitly permitted.
  final List<String> customRelayUrls;

  /// Whether to strip n0's default DNS/pkarr address lookup via
  /// `Endpoint.bindWithAddressLookup(resolve: (_) => null)` so zero discovery
  /// metadata leaks to third-party public relays (`allowDefaultPublicRelays == false`).
  final bool disablePublicAddressLookup;

  /// Validated QUIC ALPN identifier.
  final String alpn;

  /// Primary custom relay URL if configured, or `null`.
  String? get primaryRelayUrl =>
      customRelayUrls.isNotEmpty ? customRelayUrls.first : null;
}

/// Validates [config] fail-closed (`requireRelayWhenPublicDisabled: true`) and
/// produces the exact native relay & address-lookup plan (`PLG-43`).
///
/// Throws [ArgumentError] if [config] is invalid or attempts to disable public
/// relays without configuring a valid self-hosted `customRelayUrl`.
IrohRelayModePlan resolveIrohRelayModePlan(IrohEndpointConfig config) {
  config.validate(requireRelayWhenPublicDisabled: true);
  final customUri = config.parsedCustomRelayUri;
  final alpn = config.alpn.trim();
  if (!config.allowDefaultPublicRelays) {
    if (customUri == null) {
      throw ArgumentError(
        'customRelayUrl must be configured when allowDefaultPublicRelays is false.',
      );
    }
    return IrohRelayModePlan(
      useCustomRelayOnly: true,
      customRelayUrls: List<String>.unmodifiable(<String>[
        customUri.toString(),
      ]),
      disablePublicAddressLookup: true,
      alpn: alpn,
    );
  }
  if (customUri != null) {
    return IrohRelayModePlan(
      useCustomRelayOnly: true,
      customRelayUrls: List<String>.unmodifiable(<String>[
        customUri.toString(),
      ]),
      disablePublicAddressLookup: false,
      alpn: alpn,
    );
  }
  return IrohRelayModePlan(
    useCustomRelayOnly: false,
    customRelayUrls: const <String>[],
    disablePublicAddressLookup: false,
    alpn: alpn,
  );
}

/// Decodes a validated 64-character lowercase hex string into a freshly
/// allocated 32-byte Ed25519 seed buffer (`PLG-43`).
///
/// Callers MUST wipe the returned [Uint8List] with [zeroizeBytes] in a
/// `try/finally` block immediately after passing it to `SecretKey.fromBytes`.
Uint8List decodeEd25519SeedHex(String seedHex) {
  if (!isValidEd25519SeedHex(seedHex)) {
    throw ArgumentError.value(
      '<redacted>',
      'secretKeySeedHex',
      'Must be strictly 64 lowercase hex characters (32-byte Ed25519 seed).',
    );
  }
  final out = Uint8List(kEd25519KeyBytes);
  for (var i = 0; i < kEd25519KeyBytes; i++) {
    out[i] = int.parse(seedHex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

/// Overwrites every byte of [bytes] with zero in place.
void zeroizeBytes(Uint8List bytes) {
  if (bytes.isEmpty) return;
  bytes.fillRange(0, bytes.length, 0);
}

/// Decodes [seedHex] into a temporary 32-byte buffer, invokes [action], and
/// unconditionally zeroizes the buffer in `finally` — even if [action] throws.
T withZeroizedEd25519Seed<T>(
  String seedHex,
  T Function(Uint8List seedBytes) action,
) {
  final seedBytes = decodeEd25519SeedHex(seedHex);
  try {
    return action(seedBytes);
  } finally {
    zeroizeBytes(seedBytes);
  }
}

/// Filters and normalizes candidate direct address hints into Rust
/// `SocketAddr::from_str`-compatible numeric `ip:port` / `[ipv6]:port` strings.
///
/// Strips optional `http://` / `https://` scheme prefixes and discards invalid
/// entries or non-numeric hostnames so a malformed hint never causes
/// `Endpoint.connect` to fail.
List<String> normalizeIrohDirectSocketAddrs(Iterable<String> rawAddrs) {
  final out = <String>[];
  final seen = <String>{};
  for (final raw in rawAddrs) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) continue;
    final candidate = _tryNormalizeSocketAddr(trimmed);
    if (candidate != null && seen.add(candidate)) {
      out.add(candidate);
    }
  }
  return List<String>.unmodifiable(out);
}

String? _tryNormalizeSocketAddr(String raw) {
  final authority = raw;
  if (authority.contains('://')) {
    final uri = Uri.tryParse(authority);
    if (uri == null || uri.host.isEmpty || !uri.hasPort) return null;
    final ip = InternetAddress.tryParse(uri.host);
    if (ip == null) return null;
    final port = uri.port;
    if (port <= 0 || port > 65535) return null;
    return ip.type == InternetAddressType.IPv6
        ? '[${ip.address}]:$port'
        : '${ip.address}:$port';
  }

  // Handle bracketed IPv6 `[::1]:4433` or IPv4 `192.0.2.1:4433`.
  if (authority.startsWith('[')) {
    final closeIdx = authority.indexOf(']');
    if (closeIdx <= 1 || closeIdx + 2 >= authority.length) return null;
    if (authority[closeIdx + 1] != ':') return null;
    final host = authority.substring(1, closeIdx);
    final port = int.tryParse(authority.substring(closeIdx + 2));
    if (port == null || port <= 0 || port > 65535) return null;
    final ip = InternetAddress.tryParse(host);
    if (ip == null || ip.type != InternetAddressType.IPv6) return null;
    return '[${ip.address}]:$port';
  }

  final colonIdx = authority.lastIndexOf(':');
  if (colonIdx <= 0 || colonIdx + 1 >= authority.length) return null;
  final host = authority.substring(0, colonIdx);
  final port = int.tryParse(authority.substring(colonIdx + 1));
  if (port == null || port <= 0 || port > 65535) return null;
  final ip = InternetAddress.tryParse(host);
  if (ip == null || ip.type != InternetAddressType.IPv4) return null;
  return '${ip.address}:$port';
}

/// Unwraps Rust `Debug` transport-address wrappers returned by `iroh_quic`'s
/// `PathInfo.remoteAddr` (such as `Ip(198.51.100.42:4433)` or
/// `Relay(RelayUrl("https://relay.example.com/"))`) into a clean display value.
String unwrapIrohRemoteAddrDebugText(String raw) {
  var current = raw.trim();
  if (current.isEmpty) return '';
  for (var depth = 0; depth < 3; depth++) {
    final unwrapped = _unwrapSingleDebugLayer(current);
    if (unwrapped == null || unwrapped == current) break;
    current = unwrapped;
  }
  return current;
}

String? _unwrapSingleDebugLayer(String value) {
  if (value.startsWith('"') && value.endsWith('"') && value.length >= 2) {
    return value.substring(1, value.length - 1).trim();
  }
  for (final prefix in const <String>['Ip(', 'Relay(', 'RelayUrl(']) {
    if (value.startsWith(prefix) && value.endsWith(')')) {
      return value.substring(prefix.length, value.length - 1).trim();
    }
  }
  return null;
}

/// Maps `iroh_flutter`'s `PathInfo` fields into a transport-agnostic
/// [IrohPathSnapshot] (`PLG-43`).
IrohPathSnapshot mapIrohPathSnapshot({
  required bool isIp,
  required bool isRelay,
  required String remoteAddr,
  required Duration rtt,
  required DateTime observedAt,
}) {
  final isDirect = isIp && !isRelay;
  final cleaned = unwrapIrohRemoteAddrDebugText(remoteAddr);
  final rttMs = rtt.isNegative ? null : rtt.inMilliseconds;
  return IrohPathSnapshot(
    isDirect: isDirect,
    rttMs: rttMs,
    remoteAddr: isDirect && cleaned.isNotEmpty ? cleaned : null,
    relayUrl: isRelay && cleaned.isNotEmpty ? cleaned : null,
    observedAt: observedAt,
  );
}

/// Clamps a Dart integer close code into the unsigned 32-bit range accepted by
/// `iroh_flutter`'s `Connection.close`.
int clampQuicErrorCode(int code) {
  if (code < 0) return 0;
  if (code > kMaxQuicU32ErrorCode) return kMaxQuicU32ErrorCode;
  return code;
}
