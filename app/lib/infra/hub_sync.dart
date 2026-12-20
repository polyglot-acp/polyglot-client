/// Compatibility re-export for Hub Sync primitives hosted in
/// `package:polyglot_core` (ADR 0011).
library;

export 'package:polyglot_core/polyglot_core.dart'
    show
        DeltaIngestKind,
        DeltaIngestResult,
        DeltaReplayBuffer,
        DeltaReplayDecision,
        DeltaReplayKind,
        PendingIdempotentPrompt,
        PromptIdempotencyGuard,
        PromptIdempotencyTracker,
        SessionSyncTracker;
