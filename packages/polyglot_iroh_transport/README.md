# `packages/polyglot_iroh_transport` — Pluggable iroh QUIC P2P Transport Plugin

Standalone, pure-Dart transport plugin implementing Polyglot Hub Protocol v1 over `iroh` QUIC peer-to-peer connections (`PLG-43`). Shared by Desktop (`app/`) and Mobile (`polyglot-mobile`) without leaking native FFI toolchains into `polyglot_core` or networking into `polyglot-acpd`.

## Domain Scope & Module Index
- `lib/src/ed25519_key_validator.dart` — Strict RFC 8032 Ed25519 public key / iroh `EndpointId` validation (64 lowercase hex, rejects small-order torsion points and off-curve encodings).
- `lib/src/iroh_backend.dart` — 1:1 backend interfaces aligned with `iroh 1.5–1.7` (`IrohEndpointConfig`, `IrohPathSnapshot`, `IrohBiStream`, `IrohConnectionHandle`, `IrohEndpointHandle`, `IrohTransportBackend`), protocol constants, and non-fatal upgrade/framing exceptions.
- `lib/src/iroh_wire_framing.dart` — QUIC stream wire framing: big-endian 4-byte length-prefixed UTF-8 JSON frames for `HubEnvelope` control streams, plus 1-header-frame + raw-binary-stream framing for `file_raw_get` and `transfer_chunk_put` data streams with strict OOM ceilings.
- `lib/src/iroh_channels.dart` — `IrohHubFrameChannel` (serialized outbound control framing + active Direct-path degradation watchdog) and `IrohBinaryTransferChannel` (independent QUIC bi-streams per transfer, zero base64 inflation, zero HTTP framing).
- `lib/src/iroh_hub_connector.dart` — `IrohHubTransportConnector` implementing `polyglot_core`'s `HubTransportConnector` (`HubTransportKind.irohP2p`) with strict `PeerTrustRecord.peerPublicKey` ↔ `candidate.irohEndpointId` cryptographic binding and a hard `3.0 s` Direct UDP upgrade window (closes relay-only iroh connections on timeout to eliminate double-relaying).
- `lib/src/iroh_direct_peer_listener.dart` — Host-side inbound acceptor (`IrohDirectPeerListener`) verifying `conn.remoteEndpointId` against `PeerTrustCache` immediately post-handshake, wiring control channels to `HostPeerRouter`, dispatching concurrent binary data streams, and supporting real-time `revokePeer(endpointId)` eviction.

## Exclusion Boundaries (Zero Coupling Invariants)
- **Zero coupling to `polyglot-acpd`:** `polyglot-acpd` stays strictly local-only; all P2P networking stays inside this plugin and host composition roots.
- **Zero FFI / Flutter / native toolchain dependency in this package:** Keeps `polyglot_core` and `polyglot_iroh_transport` 100% pure Dart so `dart analyze` and `dart test` execute deterministically on Windows/Linux CI without Rust/Cargo/Android NDK toolchains.
- **No third-party public relays by default:** `IrohEndpointConfig.allowDefaultPublicRelays` defaults to `false`, confining hole-punching signaling to a self-hosted `iroh-relay` (for example `https://relay.example.com/`).

## Wire Protocol (`ALPN: polyglot/hub/1`)
1. **Control-plane bi-stream (first stream opened on a connection):**
   - Repeated frames of `[uint32 big-endian length][UTF-8 JSON HubEnvelope]`.
   - Enforces `length <= kMaxIrohControlFrameBytes` (12 MiB, aligned with `kDefaultHubMaxOutboundFrameBytes`) before allocating payload buffers.
2. **Binary data-plane bi-streams (one independent bi-stream per request):**
   - Request: `[1 length-prefixed UTF-8 JSON IrohBinaryRequestHeader]` followed immediately by raw payload bytes (for `transfer_chunk_put`) and QUIC `FIN`.
   - Response: `[1 length-prefixed UTF-8 JSON IrohBinaryResponseHeader]` (`statusCode`, `contentType`, `etag`, `contentLength`, `notModified`, `error`, plus optional `transferId`/`receivedOffset`) followed immediately by raw file bytes (for `file_raw_get`) and QUIC `FIN`.
   - Strict `maxBytes` enforcement stops reading immediately on oversize headers or payloads to prevent OOM.

## Adapting `iroh_flutter` / `iroh_quic` (`iroh 1.7.0`) in Host Apps
Desktop (`app/`) and Mobile (`polyglot-mobile`) hosts supply a concrete `IrohTransportBackend` backed by `iroh_flutter` / `iroh_quic` (1.7.0) at composition-root wiring time:

```dart
final class NativeIrohBackend implements IrohTransportBackend {
  @override
  Future<IrohEndpointHandle> bind(IrohEndpointConfig config) async {
    config.validate();
    // 1. Construct iroh Endpoint::builder() with:
    //    - secretKey from config.secretKeySeedHex (reusing Desktop/Mobile Ed25519 identity)
    //    - alpns: [utf8.encode(config.alpn)]  // 'polyglot/hub/1'
    //    - relayMode: config.allowDefaultPublicRelays
    //        ? RelayMode.defaultRelays()
    //        : RelayMode.custom(config.customRelayUrl!)
    //    - discovery: local mDNS disabled unless config.enableLocalMdns == true
    // 2. Wrap iroh Connection.paths() / pathsStream() into List<IrohPathSnapshot>.
    // 3. Wrap open_bi() / accept_bi() into IrohBiStream (readChunks / writeBytes / finish / close).
    // 4. Forward OS network change events into endpoint.notifyNetworkChanged() -> iroh network_change().
    throw UnimplementedError('Wire iroh_flutter / iroh_quic 1.7.0 binding in host composition root.');
  }
}
```
