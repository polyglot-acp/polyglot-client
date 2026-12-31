# `app/lib/ui/features/transcript` — Streaming Transcript Feature

Document-style streaming transcript viewport, search bar, unified cross-entry text selection, inline side-branch strips, and docked approval/composer chrome (see [ADR 0010](../../../../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md)).

## File Responsibility Index
- `transcript_view.dart` — External entry shell (`TranscriptView`) wiring session updates, selection/quote dispatch, inline fork actions, and viewport layout.
- `controllers/transcript_scroll_coordinator.dart` — UI-local scroll anchoring (`anchor: 1.0` for long threads), auto-follow pin lock, phantom-overshoot clamping, and top-of-list pagination trigger.
- `controllers/transcript_search_coordinator.dart` — Pure-Dart in-thread search match computation and active-match cursor cycling (`ChangeNotifier`).
- `widgets/transcript_entry_primitives.dart` — Display-row models (`TranscriptDisplayRow`), `EntryReveal`, `MemoizedMarkdownBody`, `ProviderHandoffDivider`, `GoalOutcomePill`, `StreamingIndicator`, and image/clock helpers.
- `widgets/user_prompt_card.dart` — User prompt card with attachments, quotes, session references, and inline actions.
- `widgets/transcript_user_turn_block.dart` — Pairs `UserPromptCard` with attached ADR 0007 `AnchorSideBranchesStrip` and multi-device origin badges.
- `widgets/assistant_message_card.dart` — Assistant response block with multi-model header, landed-branch provenance chip, landed trace, markdown body, goal outcome pill, and stats footer.
- `widgets/merged_branch_group_card.dart` — Converged multi-model merge group container (`MergedBranchGroupCard`) with side-by-side / stacked toggle.
- `widgets/local_shell_card.dart` — Local `!` shell execution output card with ANSI rendering and cancel/quote actions.
- `widgets/compaction_divider.dart` — Compaction boundary divider with expandable summary and token delta badge.
- `widgets/host_turn_capsule.dart` — Single-line expandable capsule projecting grouped `ADR 0019` host-maintenance turns (`presentation == pill`).
- `widgets/error_banner.dart` — Provider/connection error banner with proxy probe diagnostics and recovery actions.
- `widgets/transcript_history_pagination_pill.dart` — Top-of-thread older-history loader pill.
- `widgets/transcript_bottom_dock.dart` — Docked `ApprovalBar` / `QuestionPromptCard` / `ComposerBar` container and pending-permission keyboard shortcuts.
- `markdown_view.dart`, `tool_call_row.dart`, `thought_row.dart`, `branch_entries_view.dart`, `anchor_side_branches_strip.dart`, `turn_stats_footer.dart`, `transcript_search_bar.dart`, `transcript_selection.dart`, `transcript_export_dialog.dart`, `web_chip_interactive_card.dart`, `ansi_text.dart` — Shared transcript renderers, overlays, and export/selection helpers.
