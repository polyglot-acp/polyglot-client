# Desktop Knowledge Substrate (`app/lib/knowledge/`)

Decoupled Desktop host adapter for the unified knowledge & session taxonomy substrate ([ADR 0016](../../../docs/adr/0016-unified-knowledge-substrate-taxonomy-and-context-radar.md)).

## Boundary & Admission Gates

- **Owns:**
  - `knowledge_sqlite_store.dart`: Dedicated sibling `polyglot_knowledge.db` SQLite implementation of `polyglot_core`'s `KnowledgeStore`, tenant-partitioned by `(hubServerId, userId)`.
  - `knowledge_service.dart`: Desktop Primary Knowledge Authority handling inbound Hub C2C WS frames (`knowledge.snapshot.req`, `knowledge.patches.req`, `knowledge.patch.commit.req`), emitting `knowledge.changed`, and running counter-triggered `autoWithUndo` compaction.
  - `knowledge_mcp_handler.dart`: Opt-in `polyglot_taxonomy_*` MCP extension handler mounted onto `PolyglotLocalApiServer` and Hub `node.mcp.call`.
  - `knowledge_context_radar_hook.dart`: `ADR 0008` `before_prompt` hook injecting the policy-scoped `<= 1.5 KB` `ActiveContextRadar` with strict `isolated` zero-bleed.
- **Must never:**
  - Add lines to `app/lib/session/polyglot_db.dart` or mutate chat transcripts in `polyglot.db`.
  - Introduce background polling or periodic timers (compaction is strictly counter/event-triggered).
  - Import Flutter widget libraries (`package:flutter/material.dart`, `package:material_ui/*`, `app/lib/ui/*`).
