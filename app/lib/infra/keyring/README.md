# `app/lib/infra/keyring` — Local `polyglot-keyring` Sidecar Runtime

Host infrastructure adapter managing the local Desktop `polyglot-keyring` sidecar process (`PLG-9`, [ADR 0003](../../../../docs/adr/0003-layering-and-state.md)).

## File Responsibility Index
- `keyring_sidecar_service.dart` — Discovers the `polyglot-keyring` binary (`POLYGLOT_KEYRING_BIN`, executable sibling directory, or `PATH`), launches `polyglot-keyring serve --data-dir <dir> --listen-loopback 127.0.0.1:0 --exit-on-stdin-eof`, parses the bound loopback URI, reads owner-only `<data-dir>/loopback.token` without ever logging secrets, constructs strictly plane-separated Control and Data `LoopbackHttpKeyringClient` instances, and degrades gracefully to `unavailable` when the binary is absent.
