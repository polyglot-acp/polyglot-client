# `app/lib/session/runtime` — Headless Session Execution Collaborators

File responsibility index for runtime collaborators composed by `SessionController` (see [ADR 0010](../../../../docs/adr/0010-dart-client-governance-and-ui-decomposition.md)).

## Files
- `session_runtime_host.dart` — Narrow internal `SessionRuntimeHost` contract and runtime override typedefs decoupling collaborators from `SessionController`.
- `remote_session_delegate.dart` — `RemoteSessionDelegate` Hub Relay RPC callback table and `LiveCapabilitiesCallback` typedef.
- `session_rust_bridge.dart` — `SessionRustRuntimeBridge`: `acpd-ffi` Surface 2 hydration/creation, Desktop MCP collection, sequence-tracked event reduction, resync, and idle disconnect.
- `session_prompt_dispatcher.dart` — `SessionPromptDispatcher`: prompt/slash/skill dispatch, FIFO queue controls, Tier-1/Tier-2 mid-turn steering, goal control, provider switching, unified compaction, and permission/question replies.
- `session_config_coordinator.dart` — `SessionConfigCoordinator`: config option projection, model/thought/fast/plan/mode selection, bypass/auto-approve rules, and per-model compaction policy sync.
- `session_branch_orchestrator.dart` — `SessionBranchOrchestrator`: ADR 0007 side-branch fan-out (`broadcastPrompt`), `forkBranch`, additive/switch `landBranch`, `landBranches`, and branch-safe MCP override collection.
- `session_branch_lifecycle.dart` — `SessionBranchLifecycle`: ADR 0007 post-creation branch operations (`disposeBranch`, `cancelBranch`, `pruneBranch`, `peekBranch`, `sendBranchPrompt`, `updateBranch`, `restoreBranch`).
- `session_mainline_reset.dart` — `MainlineResetOutcome` and `SessionMainlineResetHelper`: ADR 0007 cascading tombstone reset (`resetMainline`) and single-step undo (`undoLastMainlineReset`).
- `session_local_shell.dart` — `SessionLocalShellRunner`: inline `!cmd` / `!!cmd` local shell execution, next-prompt context buffering, and local touched-file existence probing.
