# `packages/polyglot_iroh_flutter` — Shared `iroh_flutter 1.7` Adapter

Thin, reusable Flutter adapter bridging the pure-Dart `packages/polyglot_iroh_transport` contracts (`IrohTransportBackend`, `IrohEndpointHandle`, `IrohConnectionHandle`, `IrohBiStream`) to the native [`iroh_flutter`](https://pub.dev/packages/iroh_flutter) `^1.7.0` QUIC P2P plugin (`PLG-43`).

Shared by both Polyglot Desktop (`app/`) and Polyglot Mobile (`polyglot-mobile`).

## Boundary & Exclusion Invariants
- **Pure-Dart core stays pure:** Neither `packages/polyglot_core` nor `packages/polyglot_iroh_transport` depends on this package, Flutter, or `dart:ffi`.
- **Lazy FFI initialization:** `Iroh.init()` is invoked lazily and single-flight **only** when `IrohFlutterTransportBackend.bind(...)` is actually called. Importing this package or constructing `IrohFlutterTransportBackend()` never touches native FFI, keeping unit tests fast and deterministic.
- **Fail-closed relay & discovery privacy:** `bind(...)` enforces `IrohEndpointConfig.validate(requireRelayWhenPublicDisabled: true)`. When `allowDefaultPublicRelays == false`, the adapter binds with `RelayMode.custom(...)` pointed strictly at `customRelayUrl` **and** uses `Endpoint.bindWithAddressLookup(resolve: (_) => null)` so `iroh` strips the default n0 DNS/pkarr publishers (`clear_address_lookup()`).
- **Zeroized Ed25519 seed handoff:** The 32-byte Ed25519 seed decoded from `IrohEndpointConfig.secretKeySeedHex` is zeroized in a `try/finally` block immediately after constructing `SecretKey.fromBytes(...)`.

## Native Build & CI Behavior (`iroh_flutter 1.7.0`)
- **Windows / Linux / Android:** `iroh_flutter 1.7.0` bundles `cargokit`, compiling the `irohdart_ffi` Rust crate (`rust/rust-toolchain.toml` pins Rust `1.96.0`, MSRV `1.91`) into a bundled `cdylib` (`irohdart_ffi.dll` / `libirohdart_ffi.so`) during native app builds (`flutter build windows` / `linux` / `apk`).
- **macOS / iOS:** Under Swift Package Manager (Flutter default), `iroh_flutter` downloads the signed prebuilt `irohdart_ffi.xcframework` from the plugin release (no Rust toolchain required); under CocoaPods, `cargokit` builds a static library.
- **`flutter test`:** Host widget and service unit tests do **not** run `cargokit` or load `irohdart_ffi`; tests inject a fake `IrohTransportBackend` or `IrohFlutterDriver`.

## Module Index
- `lib/polyglot_iroh_flutter.dart` — Public barrel export.
- `lib/src/iroh_flutter_config_helpers.dart` — Fail-closed relay mode planning, strict 32-byte Ed25519 seed decoding & zeroization, `SocketAddr` normalization, and `PathInfo -> IrohPathSnapshot` mapping.
- `lib/src/iroh_flutter_backend.dart` — `IrohFlutterTransportBackend` and resource-safe `Endpoint` / `Connection` / `BiStream` lifecycle bridges.
