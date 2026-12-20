# Composer Feature (`ui/features/composer/`)

Prompt authoring, inline slash/mention/shell completion, attachment staging, and multi-agent broadcast/fork dispatch for Hero and Docked layouts ([ADR 0010](../../../../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md)).

## File Index

- `composer_bar.dart`: Public `ComposerBar` widget shell coordinating lifecycle, submission/broadcast dispatch, and focus dialog wiring.
- `composer_overlays.dart`: Inline popover widgets (`SlashCommandPopover`, `WorkspaceMentionPopover`, `ShellCompletionPopover`), attachment strip, quote comments, and status banners.
- `composer_focus_dialog.dart`: Full-screen distraction-free focus editor modal.
- `broadcast_config_tray.dart`: Multi-agent parallel broadcast / fork target configuration tray.
- `prompt_queue_tray.dart`: Pending prompt queue tray and pause/edit controls.
- `markdown_text_controller.dart`: Syntax-highlighted Markdown & shell-highlighted `TextEditingController` and editing actions.

### Controllers (`controllers/`)
- `composer_attachment_coordinator.dart`: Attachment deduplication, clipboard/drop ingestion, inbox draining, and chunked remote file upload lifecycle.
- `composer_draft_actions.dart`: Leading-slash command dispatch, `@` mention token splicing, and draft validation/consumption.
- `composer_history_coordinator.dart`: Terminal-style `↑` / `↓` prompt and shell history recall with unsent draft preservation.
- `composer_keyboard_handler.dart`: CJK IME guard, popover navigation, Markdown shortcuts, clipboard attachment paste, shell escapes, and Enter/Ctrl+Enter queue/steer/submit routing.
- `composer_popover_coordinator.dart`: `/` slash, `@` workspace/session mention, and `!`/`!!` shell mode/completion/syntax-highlight state.

### Widgets (`widgets/`)
- `composer_action_button.dart`: Primary right-hand submit/shell/broadcast/fork and busy queue/steer/stop cluster.
- `composer_input_surface.dart`: Hero/Docked bordered composer box, multiline editor vs Markdown preview, and stacked `ComposerStatusTrays`.
- `composer_menu_primitives.dart`: Shared dropdown/menu overlay primitives and deep-space uplink accent helpers.
- `composer_pickers.dart`: Attach, provider/model, lunar thought-level + fast-mode, and mode/collaboration pickers.
- `composer_popover_overlay.dart`: `CompositedTransformFollower` floating popover positioning and attachment lightbox preview helper.
- `composer_status_pills.dart`: Shell mode, remote uplink, workflow mode pills, focus button, and Markdown draft preview.
- `composer_toolbar.dart`: Responsive toolbar collapsing secondary controls cleanly on narrow widths.
- `composer_workspace_menu.dart`: Local workspace and remote Relay node target selector menu.
