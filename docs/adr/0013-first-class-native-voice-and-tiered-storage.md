# ADR 0013: First-Class Native Voice Messaging, Context-Aware BYOK Streaming STT, and Tiered S3 Lazy Storage

- **Status:** Accepted
- **Date:** 2026-12-23
- **Repositories:** `polyglot-mobile`, `polyglot` (`packages/polyglot_core`), `polyglot-client`
- **Related:** [ADR 0002](./0002-acp-only.md), [ADR 0005](./0005-polyglot-server-and-rust-acpd.md), [ADR 0006](./0006-flutter-thin-ui-and-pluggable-rust-cores.md), [ADR 0011](./0011-polyglot-pda-android-architecture.md), [ADR 0012](./0012-polyglot-mobile-ux-and-governance.md)

---

## Context

High-throughput mobile interaction increasingly relies on voice input rather than thumb typing. Relying solely on third-party IME speech-to-text (ASR) creates three structural gaps for Polyglot:

1. **Lossy multimodal bottleneck:** IME ASR flattens acoustic nuance (prosody, hesitation, tone, emphasis, and domain terms) into plain UTF-8 before it ever reaches native multimodal agents capable of direct audio comprehension.
2. **User confidence vs. client bloat:** Users want the real-time reassurance of watching live, semantically self-correcting text appear while speaking (matching flagship cloud IME baselines), yet embedding a heavy offline ASR model capable of mixed Chinese/English technical transcription would bloat APK size, spike mobile RAM/thermals, and violate `polyglot-mobile`'s lightweight performance budget.
3. **Unbounded media growth vs. node purity:** Once voice becomes effortless and persistent, audio files accumulate continuously. Offloading mobile recordings onto a paired desktop node (e.g. `polyglot-server`) as an implicit cold archive would break Polyglot's core principle of equal, autonomous, local-first nodes communicating through a thin, stateless Relay Hub.

---

## Decisions

### 1. Native Audio as a First-Class Persistent Message Asset

Voice recordings are treated as first-class, persistent session media rather than throwaway temporary buffers:

- **Audio as Source of Truth:** Raw recordings are encoded on-device as mono voice-grade **Opus** (`24–32 kbps`, ~`180–240 KB/min`) or **M4A (AAC-LC)** and stored outside SQLite under node-local content-addressed paths (`media/voice/YYYY-MM/<sha256_prefix>.opus`).
- **Lightweight Structured Metadata:** Session stores persist only compact metadata pointers—never raw audio blobs:
  - `voiceId`, `codec`, `durationMs`, `byteSize`
  - `localPath` (nullable once evicted from the hot window)
  - `remoteObjectKey` (nullable S3-compatible object key)
  - `storageState`: `hot` | `cold` | `pinned`
  - `waveformPeaks`: compact 32–48 byte normalized amplitude array so cold bubbles render their original acoustic silhouette without downloading audio
  - `transcript` and `transcriptSource`: `live_stt` | `agent_backfill` | `user_edited`
  - `createdAt`, `lastPlayedAt`
- **Mobile-Native Gesture Ergonomics:** Primary composer interaction follows established muscle memory: press-and-hold to speak, slide up to cancel or lock for hands-free long-form dictation, release to dispatch.

### 2. Single-Mic Fan-Out Pipeline and Dual-Track Agent Delivery

To avoid Android microphone contention (where `SpeechRecognizer` and `MediaRecorder` cannot share the mic reliably) and avoid GMS dependencies on domestic Android ROMs, the client owns a **single PCM audio capture source** (`16 kHz` mono) that fans out cleanly into two independent tracks:

- **Track A — Persistent Audio & Native Multimodal Delivery:**
  - Encodes and persists the local audio asset.
  - **Adaptive Agent Dispatch:**
    - When the target ACP agent advertises `promptCapabilities.audio == true`, send a standard ACP `ContentBlock::Audio`.
    - When the target agent does not yet accept inline ACP audio blocks (e.g., current `agy` CLI), deliver the audio path via the existing local-disk / remote-chunked attachment pipeline (`pda_attachments`) so the agent reads the raw audio natively through multimodal file-read tooling (`read_file` with `AudioOptions`), preserving 100% acoustic fidelity without ASR loss.
- **Track B — Real-Time Visual Transcript:**
  - Streams `80–100 ms` PCM frames over a pre-warmed WebSocket to an optional BYOK streaming STT provider for sub-second first-word latency and live semantic revision.
  - **Anti-Flicker UI Rendering:** Finalized segments (`is_final: true`) render in solid ink; active interim hypotheses undergoing semantic revision render in a soft, lower-opacity tint so corrections settle smoothly without visual jitter.

### 3. Pluggable BYOK Streaming STT (Zero Heavy Offline Models)

- **No Embedded Heavy ASR Models:** `polyglot-mobile` will not bundle large offline ASR weights into the APK.
- **Thin `SttProvider` Interface (BYOK):** API credentials are stored locally in OS secure storage (`Android Keystore` / `flutter_secure_storage`) and connect directly from the device to the user's chosen endpoint—never proxied through a third-party server.
  - **Initial Reference Adapter:** Alibaba Cloud DashScope (`qwen3-asr-flash-realtime` for LLM-backed semantic revision and mixed Chinese/English technical speech; `paraformer-realtime-v2` for ultra-low-latency streaming), billed purely per audio second.
  - **Extensible Adapter Slots:** Compatible interface for Volcengine/Doubao streaming ASR, OpenAI Realtime Transcription, or custom self-hosted WebSocket endpoints.
- **Zero-Key Fallback:** When no STT key is configured (or when the user toggles **Direct Voice Only** for maximum privacy), recording still works seamlessly: audio ships directly to the agent, and the UI displays the waveform immediately with optional transcript backfill once processed.

### 4. Gentle Context-Aware Biasing (Deterministic Sidecar + Privacy Isolation)

To give streaming STT domain awareness without burdening the main agent with per-turn tool calls or leaking private vocabulary:

- **No Per-Turn Agent MCP Polling:** The primary agent is never required to invoke an MCP tool on every turn to update STT context.
- **Three-Tier Lightweight Context Funnel:**
  1. **L0 — Workspace Lexical Cache:** Auto-populated with bound repository names and top-level module identifiers when switching workspaces.
  2. **L1 — Deterministic Rolling Window (`< 1 ms`, zero LLM calls):** At press-to-talk start, local client heuristics scan the latest 4–6 turns to extract deduplicated backtick tokens, camelCase/snake_case/kebab-case identifiers, and uppercase acronyms (Top 30), paired with a compact (~120-char) trailing snippet of the latest turn.
  3. **L2 — Correction-Driven Personal Glossary (LRU Decay):** When a user manually edits a misrecognized word in a voice transcript, the client quietly records the correction pair; repeated corrections auto-promote into a bounded personal glossary with LRU decay so stale terms naturally fade out.
- **Strict Privacy Split:** Only `scope: technical` vocabulary (L0/L1 and explicitly allowed technical terms) is sent to external cloud STT `context/prompt` fields. Personal slang or private nicknames remain strictly `local-only` (optional client-side display normalization) and are never uploaded to external STT APIs. Users can also toggle **Pure Native Audio (Bypass External STT)** at any time.

### 5. Node Autonomy and Sliding-Window + Optional BYOK S3 Lazy Storage

- **Preserve Node & Hub Purity:** Paired desktop nodes (e.g., `polyglot-server`) and the Relay Hub must **never** act as an implicit cold-storage backend for another node's local voice archive. Each node strictly owns the lifecycle of its own sessions' media (`android-local` manages local recordings; remote sessions receive attachments once via existing chunked upload).
- **Local Sliding Window + Optional S3-Compatible BYOK Archive (`OSS` / `R2` / `MinIO` / `S3`):**
  - **Hot Window:** Each node enforces a configurable local audio budget (default e.g. `500 MB` or `90 days`). Recordings within the window play locally with `0 ms` latency.
  - **Background Archive & Zero-Loss Eviction Invariant:** When an S3-compatible BYOK bucket is configured, new recordings upload silently in the background to obtain `remoteObjectKey`. **A local audio file may only be evicted for cold tiering after `remoteObjectKey` upload is confirmed.** (If S3 is not configured, LRU eviction applies only to unpinned files once the user's configured local cap is exceeded.)
  - **Cold State & Lazy Hydration:** Evicting a cold `.opus` file removes only the local audio bytes while preserving `transcript`, `durationMs`, and `waveformPeaks` forever—keeping chat history visually and textually intact at zero bandwidth cost. Tapping play on a cold bubble (or requesting agent replay) lazily fetches the compact `.opus` from S3 (~100–200 KB) and promotes it back to the head of the hot sliding window.
  - **Pinning & Local GC:** User-starred (`pinned`) voice messages are permanently exempt from automatic eviction. Deleting a session runs local reference-count GC to immediately reclaim orphaned audio files.

### 6. Deliberate Deferral of Agent TTS Output

This ADR intentionally scopes **only user-to-agent native voice input** and defers agent voice output (TTS):

- Cascaded generic TTS models strip conversational "director context" (subtle irony, laughter, pacing) and risk breaking persona distinctiveness with generic stock voices.
- Dedicated real-time voice-only model endpoints currently diverge from flagship reasoning + full MCP tool-calling pipelines.
- Agent speech output will be revisited once flagship multimodal models natively unify full agentic reasoning/tooling with high-naturalness end-to-end audio generation.

---

## Consequences

### Positive

- **Zero acoustic loss for multimodal agents** while maintaining flagship IME-level live text reassurance.
- **Tiny client footprint:** Zero bundled ML weights, predictable local disk ceiling via sliding-window eviction, and sub-megabyte per-minute Opus payloads.
- **Architectural cleanliness:** Node symmetry and thin Relay Hub guarantees remain completely intact; cross-device long-term voice durability is delegated cleanly to standard BYOK S3 object storage.
- **Privacy by default:** Sensitive vocabulary never leaves the device as cloud STT hotwords, and external STT can be bypassed entirely with one tap.

### Trade-Offs and Constraints

- Live streaming transcripts require the user to supply a BYOK STT API key (though zero-key direct-audio fallback works out of the box without real-time interim text).
- Cross-device cold replay requires configuring an optional BYOK S3 bucket; without it, evicted old recordings retain full text transcripts and waveforms but no longer play audio locally.
- Requires small platform-native audio capture glue on Android/iOS to guarantee conflict-free single-mic PCM fan-out.

---

## Alternatives Considered

1. **Bundle an offline on-device ASR model (e.g. `sherpa-onnx` / Whisper):** Rejected as the primary path due to APK bloat (50–500+ MB), RAM/thermal pressure, and noticeably lower accuracy on mixed Chinese/English engineering terminology compared to cloud LLM-backed streaming ASR. May remain an optional future plugin strictly for offline flight-mode capture.
2. **Use `polyglot-server` (desktop node) as an implicit cold archive for mobile audio:** Rejected because it breaks node autonomy, couples mobile playback availability to desktop uptime, and introduces distributed garbage-collection state machines across the Hub.
3. **Have the primary agent call an MCP tool every turn to push STT context:** Rejected due to unnecessary tool-call latency, token overhead, and prompt pollution when `< 1 ms` deterministic local extraction covers ~85–90% of technical terms.
4. **Attach generic third-party stock TTS to agent text replies immediately:** Rejected to avoid stock-voice persona mismatch and blind-reading prosody artifacts lacking conversational context.

---

## Phased Rollout

1. **Phase 1 — First-Class Voice Asset & Direct Native Delivery:** Single-mic Opus/M4A recording, press-and-hold/lock composer gesture, persistent `media/voice/` storage with `waveformPeaks`, local sliding-window cap + pinning + session GC, and direct delivery to native multimodal agents via existing attachment/ACP pathways.
2. **Phase 2 — BYOK Streaming STT & Deterministic Context Sidecar:** Pre-warmed WebSocket `SttProvider` (DashScope `qwen3-asr-flash-realtime` / `paraformer-realtime-v2`), anti-flicker `final`/`interim` UI, L0/L1 local lexical sidecar, L2 privacy-scoped correction glossary, and one-tap **Pure Native Audio** bypass.
3. **Phase 3 — Optional BYOK S3 Tiered Cold Archive & Lazy Hydration:** Background S3-compatible uploader, confirmed-upload eviction invariant, cold-bubble lazy download & hot-window re-promotion, and OpenTofu reference bucket policy snippet.
