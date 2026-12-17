# Turn graph and mobile Web bugs

Open findings from code review and user reports. Priorities are proposed.

## P1 · History outside the loaded window consumes graph lanes (Web and Flutter) — Fixed (Phase 1)

Open a long broadcast session with many completed branches older than the latest 50 entries. The database pages by entry sequence, so a page can split a fork from its landing. Web assigns missing anchors to one earlier-history row and allocates overlapping lanes. On narrow screens these can displace every label. Flutter creates synthetic anchors per missing ID. Verify its rendering independently.

Keep the existing cursor. Classify branches before allocating rows or lanes. Collapse completed, wholly older branches into a load-earlier count. Keep visible landings connected to a local continuation marker. Keep active, unmerged and explicitly focused branches reachable. Missing IDs alone do not prove age. Use sequence information where available and distinguish unresolved references when history is exhausted.

Implemented in Web (`turnGraphLayout.ts`, `TurnGraphD3.tsx`, `ContextPanel.tsx`) and Flutter (`turn_graph_layout.dart`, `turn_graph_tab.dart`): four-state off-window branch projection (collapsing completed wholly-older branches with zero lanes, local cross-page continuation markers on visible landed nodes, shared Lane 1 rail for active/focused off-window branches), `hasMoreBefore` guard for first-turn Reset checks, and compact `railWidth`/`laneSpacing` caps. Future Phase 2 follow-up: mainline-only (`branch_id IS NULL`) cursor pagination + persisted branch preview/turnCount metadata.

## P1 · Graph loses the mainline reading position (Web and Flutter) — Fixed

Open the graph near the tail, scroll the transcript into history, prepend a page and receive a new turn. Web has explicit branch focus scrolling. Check normal following separately on each client.

Implemented in Web (`App.tsx`, `ContextPanel.tsx`, `TurnGraphD3.tsx`) and Flutter (`transcript_view.dart`, `app_shell.dart`, `context_panel.dart`, `turn_graph_tab.dart`): `entryId`-based mainline reading-position scroll spy (mapping merged-group entries to their Lane 0 node), priority state machine (`focusedBranchId` > manual user Graph browse with `Follow` resume > mainline follow / tail follow), container-local scroll targeting, and prepend delta offset preservation.

## P1 · Entire transcript pans horizontally (mobile Web) — Fixed

At 360 px and 390 px, test long metadata, URLs, inline code, fenced code and tables. Inspect overflowing descendants before assigning a cause. The transcript currently sets only vertical overflow.

Implemented in `polyglot-web/src/styles/app.css`: added `min-width: 0; max-width: 100%` across the transcript flex chain (`.transcript-column`, `.transcript-entry-list-root`, `.turn-user`, `.turn-assistant`, `.markdown-body`, `.code-block-shell`, `.md-table-wrap`), wrapped `.turn-meta` cleanly, enabled `overflow-wrap: anywhere` on inline code while keeping fenced code/tables locally scrollable, and guarded `.transcript-scroll` with `overflow-x: clip`.

## P2 · Broadcast control is hard to discover (mobile Web) — Fixed

With long agent and model names, the control sits offscreen in a horizontally scrolling toolbar with hidden scrollbars. Swiping reveals it. Add an overflow cue when more actions are available. Verify discoverability and touch access in portrait mode.

Implemented in `Composer.tsx` and `app.css`: moved the Broadcast toggle to the always-visible `.composer-toolbar-right` cluster (compact icon + count badge on `<= 640px`), and added a right-edge fade mask cue to `.composer-toolbar-left` on mobile.

## P1/P2 · `agy` read-only side branch tool denial triggers empty auto-land (`polyglot-acpd`) — Fixed

When an `agy` read-only side branch invoked shell execution (`run_command`), permission denial aborted the turn with zero assistant prose, and `auto_land` still landed an empty summary onto `main` and disposed the branch.

Implemented in `polyglot-acpd` (`branch_landing.rs`, `dispatch.rs`, `host_policy.rs`): scoped `has_branch_assistant_reply` and `has_branch_failed_tool_call` to the latest branch turn, guarded `auto_land` to require non-empty assistant prose, distinguished explicit cancellation (`Idle`) from failed tool-only turns (`Error`) via `resolve_branch_turn_completion`, clarified `readonly_workspace_note`, and added Rust unit tests.

## CR Round-2 Hardening Applied (Web, Flutter, ACPD)

- Fixed prepend scroll-offset compensation on both Web and Flutter by locating the prior anchor entry ID (including `mergedEntryIds`) in the post-prepend layout instead of comparing against the new first row.
- Scoped mainline Scroll-Spy strictly to canonical mainline user/assistant entries (`data-mainline-entry-id` on Web, mainline ID set on Flutter) so tool/thought traces never break follow, and gated Web Scroll-Spy behind Graph panel visibility.
- Converted `focusedBranchId` navigation into a one-shot event so clicking `Follow` clears focus and reliably resumes continuous mainline following; added `scroll` listener coverage for scrollbar drag / keyboard paging.
- Hardened four-state off-window branch projection: preserved reopened branches with `hasUnlandedUpdates`, kept cross-page landings local during search, stopped collapsing unresolved anchors when `hasMoreBefore === false`, added true `railWidth` caps, rendered the cross-page badge in Flutter `_TurnGraphRow`, added desktop `.composer-broadcast-toggle-count` styling, and localized all new strings (`messages.ts`, `app_en.arb`, `app_zh.arb`).
