# Desktop Shell (`ui/shell/`)

Top-level desktop workbench framing, integrated title bar, collapsible left sidebar & right context panel, remote relay coordination, and floating Quick-Prompt lifecycle ([ADR 0010](../../../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md)).

## File Index

- `app_shell.dart`: Root `AppShell` widget coordinating lifecycle listeners, window events, service wiring, and top-level composition.
- `shell_layout_coordinator.dart`: `ShellLayoutCoordinator` (responsive docked/floating panel geometry, drag widths, context tabs, search/fork/review revisions, palette state) and `ShellComposerFocusPool`.
- `shell_command_registry.dart`: Command palette registration (`registerShellCommands`) and `CallbackShortcuts` map construction (`buildShellShortcuts`).
- `quick_prompt_coordinator.dart`: `ShellQuickPromptCoordinator` managing dedicated floating Quick-Prompt IPC / child process, fallback in-window mode, global hotkey registration, and `QuickPromptTurnView` extraction.
- `shell_chrome_widgets.dart`: `ShellWorkbenchStage`, `ShellQuickPromptFallbackView`, title bar builder (`buildShellTitleBar`), `SessionTitleBarBridge`, `ShellTelemetryFooter`, `ShellCrossSessionApprovalOverlay`, `ShellWindowDropOverlay`, and `ShellPanelResizeHandle`.
- `shell_session_actions.dart`: Session reference builders, file/image preview routing, permission resolution, provider/model switching, diagnostics/logs, modal launchers, empty-state session launch, and Fork & Review helpers.
- `shell_workspace_panes.dart`: Presentational pane builders (`buildShellCenterPane`, `buildShellSidebarPanel`, `buildShellContextPanel`).
- `remote_shell_coordinator.dart`: Remote Relay node session mirroring, draft uplink state, and remote file/shell proxy helpers.
- `sidebar_panel.dart`: Collapsible left sessions, project folders, worktrees, and search sidebar.
- `context_panel.dart`: Collapsible right context panel hosting Plan, Review, Turn Graph, Changes, Usage, Browser, and Log tabs.
- `title_bar.dart`: Integrated custom window title bar.
- `telemetry_status_bar.dart`: Bottom status bar displaying active session telemetry, compaction, and workspace git branch.
- `project_folder_dialog.dart`, `project_worktrees_dialog.dart`, `remote_nodes_dialog.dart`: Shell management modals.
