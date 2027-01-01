# Desktop Knowledge Substrate (`app/lib/knowledge/`)

Decoupled Desktop host adapter for the unified knowledge & session taxonomy substrate ([ADR 0016](../../../docs/adr/0016-unified-knowledge-substrate-taxonomy-and-context-radar.md), Stage 1 + Stage 2 Wave B1).

## Boundary & Admission Gates

- **Owns:**
  - `knowledge_sqlite_store.dart`: Dedicated sibling `polyglot_knowledge.db` SQLite implementation of `polyglot_core`'s `KnowledgeStore` and `KnowledgeCardIndexPort` (FTS5 `kb_cards_fts`, `kb_card_anchors`, edge secondary indexes, nullable `embedding_model`/`embedding_blob`), tenant-partitioned by `(hubServerId, userId)`.
  - `knowledge_sqlite_schema.dart`: Base DDL, Stage 2 FTS5 + trigger definitions, and SQLite row codecs.
  - `knowledge_fts_query.dart`: Safe FTS5 query sanitizer (quotes/operators/punctuation/CJK) and CJK unigram/bigram index helpers.
  - `knowledge_service.dart` & `knowledge_kb_operations.dart`: Desktop Primary Knowledge Authority handling inbound Hub C2C WS frames, emitting `knowledge.changed`, running counter-triggered `autoWithUndo` compaction, and exposing headless Stage 2 KB APIs (`crystallizeCard`, `searchCards`, `readCardWithGraph`, `listCardsForSession`, `linkEdge`, `consolidate`, `undoPatch`, `distillSession`) with fail-closed `isolated` search filtering.
  - `knowledge_distillation_service.dart`: Injectable ADR 0007 §3.4 in-situ distillation orchestrator (Path A native `session/fork` ephemeral `curation` branch with guaranteed `finally` disposal + Path B bounded transcript excerpt fallback), piped through `GroundingValidator` + `KbConsolidator`.
  - `knowledge_mcp_handler.dart` & `knowledge_mcp_schemas.dart`: Opt-in `McpHostExtension` (`polyglot_core`) mounting `polyglot_taxonomy_*` (5 Stage 1 tools) and `polyglot_kb_*` (5 Stage 2 tools) onto Desktop's shared `PolyglotMcpRouter` (serving both local `/mcp*` and inbound Hub `node.mcp.call`) with exact `acpd-core` schema parity.
  - `knowledge_context_radar_hook.dart`: `ADR 0008` `before_prompt` hook injecting the policy-scoped `<= 1.5 KB` `ActiveContextRadar` with strict `isolated` zero-bleed.
- **Must never:**
  - Add lines to `app/lib/session/polyglot_db.dart` or mutate chat transcripts in `polyglot.db`.
  - Send `FolderScope.isolated` cards to any external cloud embedding provider (`canSendCardToCloudEmbedding`).
  - Introduce silent full scans, background polling, or periodic timers.
  - Import Flutter widget libraries (`package:flutter/material.dart`, `package:material_ui/*`, `app/lib/ui/*`).
