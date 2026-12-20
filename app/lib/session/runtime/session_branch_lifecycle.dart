import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../hub_session_mapper.dart';
import '../transcript_models.dart';
import 'session_runtime_host.dart';

/// Handles ADR 0007 side-branch lifecycle operations after creation:
/// disposal, cancellation, pruning, peeking, multi-turn follow-up prompts,
/// metadata curation, and prune restoration.
///
/// Origin: ADR 0007 / ADR 0010 (Phase 2b) — extracted from `SessionController`.
final class SessionBranchLifecycle {
  SessionBranchLifecycle(this._host);

  final SessionRuntimeHost _host;

  /// Triggers terminal upstream disposal (`session/close` + capability-gated
  /// `session/delete`) for a side branch via `acpd-core` and marks matching
  /// [BranchHandle] records as [BranchHandleStatus.disposed] (ADR 0007).
  Future<void> disposeBranch({
    required String branchId,
    String? agentProfileId,
    required BranchDisposalReason reason,
  }) async {
    if (_host.isDisposed) return;
    final remote = _host.remoteDelegate;
    if (remote != null) {
      await remote.onDisposeBranch?.call(
        branchId: branchId,
        agentProfileId: agentProfileId,
        reason: reason,
      );
      return;
    }
    if (_host.isRustEngineBacked) {
      try {
        await _host.ensureRustEngineHydrated();
        if (_host.isDisposed) return;
        await _host.acpdEngine!.disposeBranch(
          sessionId: _host.state.id,
          branchId: branchId,
          agentProfileId: agentProfileId,
          reason: reason,
        );
      } catch (error) {
        debugPrint(
          'SessionController(Rust).disposeBranch($branchId) failed: $error',
        );
      }
    }

    final state = _host.state;
    var changed = false;
    final updatedHandles = state.branchHandles
        .map((h) {
          final matches =
              h.branchId == branchId &&
              (agentProfileId == null || h.agentProfileId == agentProfileId);
          if (matches && h.status != BranchHandleStatus.disposed) {
            changed = true;
            return h.copyWith(status: BranchHandleStatus.disposed);
          }
          return h;
        })
        .toList(growable: false);
    if (changed) {
      _host.updateState(
        state.copyWith(
          branchHandles: List<BranchHandle>.unmodifiable(updatedHandles),
          updatedAt: _host.now(),
        ),
      );
    }
  }

  /// Cancels an in-flight turn on a single side branch without interrupting `main`
  /// (`session.branch.cancel`).
  Future<bool> cancelBranch({required String branchId}) async {
    if (_host.isDisposed) return false;
    final remote = _host.remoteDelegate;
    if (remote != null) {
      return await remote.onCancelBranch?.call(branchId: branchId) ?? false;
    }
    _host.ensureEntriesLoaded();
    if (_host.isRustEngineBacked) {
      await _host.ensureRustEngineHydrated();
      if (_host.isDisposed) return false;
      await _host.acpdEngine!.cancelBranch(
        sessionId: _host.state.id,
        branchId: branchId,
      );
      return true;
    }

    final state = _host.state;
    final idx = state.sideBranches.indexWhere((b) => b.branchId == branchId);
    if (idx < 0) return false;
    final now = _host.now();
    final updatedEntries = state.entries
        .map((entry) {
          if (entry.branchId != branchId) return entry;
          if (entry is AssistantMessageEntry && entry.isStreaming) {
            return entry.copyWith(isStreaming: false);
          }
          if (entry is ThoughtEntry && !entry.isCompleted) {
            return entry.copyWith(completedAt: now);
          }
          if (entry is ToolCallEntry &&
              (entry.status == ToolCallStatus.pending ||
                  entry.status == ToolCallStatus.inProgress)) {
            return entry.copyWith(status: ToolCallStatus.failed);
          }
          return entry;
        })
        .toList(growable: false);
    final updatedBranches = List<SideBranch>.of(state.sideBranches);
    updatedBranches[idx] = updatedBranches[idx].copyWith(
      turnStatus: BranchTurnStatus.idle,
      updatedAt: now,
    );
    _host.updateState(
      state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(updatedEntries),
        sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
        updatedAt: now,
      ),
    );
    return true;
  }

  /// Soft-prunes a side branch (`status = detached` + entry tombstones) and
  /// triggers terminal upstream disposal (`session.branch.prune`).
  Future<bool> pruneBranch({
    required String branchId,
    BranchDisposalReason reason = BranchDisposalReason.pruned,
  }) async {
    if (_host.isDisposed) return false;
    final remote = _host.remoteDelegate;
    if (remote != null) {
      return await remote.onPruneBranch?.call(
            branchId: branchId,
            reason: reason,
          ) ??
          false;
    }
    _host.ensureEntriesLoaded();

    if (_host.isRustEngineBacked) {
      await _host.ensureRustEngineHydrated();
      if (_host.isDisposed) return false;
      await _host.acpdEngine!.pruneBranch(
        sessionId: _host.state.id,
        branchId: branchId,
        reason: reason,
      );
      return true;
    }

    final state = _host.state;
    final idx = state.sideBranches.indexWhere((b) => b.branchId == branchId);
    if (idx < 0) return false;
    final branch = state.sideBranches[idx];
    final now = _host.now();
    final epoch = state.mainlineEpoch;

    final updatedBranches = List<SideBranch>.of(state.sideBranches);
    updatedBranches[idx] = branch.copyWith(
      status: SideBranchStatus.detached,
      detachedAtEpoch: epoch,
      updatedAt: now,
    );
    final updatedEntries = state.entries
        .map(
          (e) => (e.branchId == branchId && !e.detached)
              ? e.withDetached(true, atEpoch: epoch)
              : e,
        )
        .toList(growable: false);

    _host.updateState(
      state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(updatedEntries),
        sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
        updatedAt: now,
      ),
    );

    await disposeBranch(
      branchId: branchId,
      agentProfileId: branch.agentProfileId,
      reason: reason,
    );
    return true;
  }

  /// Pull-on-demand mainline delta, sibling summary index, and optional sibling
  /// peer-awareness transcript read (`session.branch.peek`, ADR 0007 M2/M3).
  Future<BranchPeekResult> peekBranch({
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  }) async {
    final remote = _host.remoteDelegate;
    if (remote != null && remote.onPeekBranch != null) {
      return remote.onPeekBranch!(
        branchId: branchId,
        sinceEntryId: sinceEntryId,
        includeSiblingSummaries: includeSiblingSummaries,
        readBranchId: readBranchId,
      );
    }
    _host.ensureEntriesLoaded();
    if (_host.isRustEngineBacked) {
      await _host.ensureRustEngineHydrated();
      if (_host.isDisposed) {
        return BranchPeekResult(
          mainlineEpoch: _host.state.mainlineEpoch,
          mainlineDelta: const <TranscriptEntry>[],
          siblingSummaries: const <SideBranchSummaryIndex>[],
        );
      }
      final res = await _host.acpdEngine!.peekBranch(
        sessionId: _host.state.id,
        branchId: branchId,
        sinceEntryId: sinceEntryId,
        includeSiblingSummaries: includeSiblingSummaries,
        readBranchId: readBranchId,
      );
      final rawDelta = res['mainlineDelta'];
      final rawSiblings = res['siblingSummaries'];
      final rawPeers = res['peerEntries'];
      return BranchPeekResult(
        mainlineEpoch:
            (res['mainlineEpoch'] as num?)?.toInt() ??
            _host.state.mainlineEpoch,
        mainlineDelta: rawDelta is List
            ? rawDelta
                  .whereType<Map<Object?, Object?>>()
                  .map(
                    (m) => HubSessionMapper.entryFromJson(
                      m.map((k, v) => MapEntry(k.toString(), v)),
                    ),
                  )
                  .toList(growable: false)
            : const <TranscriptEntry>[],
        siblingSummaries: rawSiblings is List
            ? rawSiblings
                  .whereType<Map<Object?, Object?>>()
                  .map(SideBranchSummaryIndex.fromJson)
                  .toList(growable: false)
            : const <SideBranchSummaryIndex>[],
        peerEntries: rawPeers is List
            ? rawPeers
                  .whereType<Map<Object?, Object?>>()
                  .map(
                    (m) => HubSessionMapper.entryFromJson(
                      m.map((k, v) => MapEntry(k.toString(), v)),
                    ),
                  )
                  .toList(growable: false)
            : const <TranscriptEntry>[],
      );
    }

    final state = _host.state;
    final effectiveSince =
        sinceEntryId ??
        (branchId != null
            ? state.sideBranches
                  .where((b) => b.branchId == branchId)
                  .map((b) => b.anchorEntryId)
                  .firstOrNull
            : null);

    final activeMain = state.activeMainlineEntries;
    List<TranscriptEntry> delta;
    if (effectiveSince != null) {
      final pos = activeMain.indexWhere((e) => e.id == effectiveSince);
      delta = pos >= 0
          ? activeMain.sublist(pos + 1)
          : List<TranscriptEntry>.of(activeMain);
    } else {
      delta = List<TranscriptEntry>.of(activeMain);
    }

    final siblings = <SideBranchSummaryIndex>[];
    if (includeSiblingSummaries) {
      for (final b in state.sideBranches) {
        if (b.status == SideBranchStatus.detached) continue;
        if (branchId != null && b.branchId == branchId) continue;
        final branchEntries = state.entries
            .where((e) => !e.detached && e.branchId == b.branchId)
            .toList(growable: false);
        String? preview;
        if (b.summaryEntryId != null) {
          final summaryEntry = state.entries
              .where((e) => e.id == b.summaryEntryId)
              .firstOrNull;
          if (summaryEntry is AssistantMessageEntry) {
            final t = summaryEntry.text.trim();
            if (t.isNotEmpty) {
              preview = t.length > 240 ? '${t.substring(0, 240)}…' : t;
            }
          }
        }
        if (preview == null) {
          for (var i = branchEntries.length - 1; i >= 0; i--) {
            final e = branchEntries[i];
            if (e is AssistantMessageEntry && e.text.trim().isNotEmpty) {
              final t = e.text.trim();
              preview = t.length > 240 ? '${t.substring(0, 240)}…' : t;
              break;
            }
          }
        }
        final isStreaming = branchEntries.any(
          (e) =>
              (e is AssistantMessageEntry && e.isStreaming) ||
              (e is ThoughtEntry && !e.isCompleted),
        );
        final effectiveTurnStatus =
            b.turnStatus ??
            (isStreaming ? BranchTurnStatus.running : BranchTurnStatus.idle);
        siblings.add(
          SideBranchSummaryIndex(
            branchId: b.branchId,
            agentProfileId: b.agentProfileId,
            status: b.status,
            anchorEntryId: b.anchorEntryId,
            summaryEntryId: b.summaryEntryId,
            summaryPreview: preview,
            turnStatus: effectiveTurnStatus,
            messageCount: branchEntries.length,
          ),
        );
      }
    }

    final peerEntries = (readBranchId != null && readBranchId.trim().isNotEmpty)
        ? state.entries
              .where((e) => !e.detached && e.branchId == readBranchId)
              .toList(growable: false)
        : const <TranscriptEntry>[];

    return BranchPeekResult(
      mainlineEpoch: state.mainlineEpoch,
      mainlineDelta: List<TranscriptEntry>.unmodifiable(delta),
      siblingSummaries: List<SideBranchSummaryIndex>.unmodifiable(siblings),
      peerEntries: List<TranscriptEntry>.unmodifiable(peerEntries),
    );
  }

  /// Sends an interactive multi-turn follow-up prompt inside an existing side
  /// branch (`session.branch.send`, ADR 0007 M3).
  Future<bool> sendBranchPrompt({
    required String branchId,
    required String prompt,
    bool bypassPermissions = false,
  }) async {
    if (_host.isDisposed) return false;
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return false;
    final remote = _host.remoteDelegate;
    if (remote != null) {
      return await remote.onSendBranchPrompt?.call(
            branchId: branchId,
            prompt: trimmed,
            bypassPermissions: bypassPermissions,
          ) ??
          false;
    }
    _host.ensureEntriesLoaded();

    if (_host.isRustEngineBacked) {
      await _host.ensureRustEngineHydrated();
      if (_host.isDisposed) return false;
      final existingBranch = _host.state.sideBranches
          .where((b) => b.branchId == branchId)
          .firstOrNull;
      if (existingBranch != null) {
        await _host.ensureTargetProfilesRegistered(<String>[
          existingBranch.agentProfileId,
        ]);
      }
      final isReadOnly =
          !(existingBranch?.worktreePath != null &&
              existingBranch!.worktreePath!.trim().isNotEmpty &&
              bypassPermissions);
      final runtime = await _host.collectBranchRuntimeOverrides(
        readOnly: isReadOnly,
      );
      if (_host.isDisposed) return false;
      await _host.acpdEngine!.sendBranchPrompt(
        sessionId: _host.state.id,
        branchId: branchId,
        prompt: trimmed,
        bypassPermissions: bypassPermissions,
        mcpServers: runtime.mcpServers,
        envOverrides: runtime.envOverrides,
      );
      return true;
    }

    final state = _host.state;
    final idx = state.sideBranches.indexWhere(
      (b) => b.branchId == branchId && b.status != SideBranchStatus.detached,
    );
    if (idx < 0) return false;

    final now = _host.now();
    final followupEntry = UserPromptEntry(
      id: _host.nextEntryId(),
      timestamp: now,
      text: trimmed,
      branchId: branchId,
    );
    final updatedBranches = List<SideBranch>.of(state.sideBranches);
    if (updatedBranches[idx].status == SideBranchStatus.landed) {
      updatedBranches[idx] = updatedBranches[idx].copyWith(
        status: SideBranchStatus.active,
        hasUnlandedUpdates: true,
        updatedAt: now,
      );
    }

    _host.updateState(
      state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable([
          ...state.entries,
          followupEntry,
        ]),
        sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
        updatedAt: now,
      ),
    );
    return true;
  }

  /// Updates Turn Graph curation metadata (title, pinned, tags) on a side branch
  /// (`session.branch.update`, ADR 0007 M3).
  Future<bool> updateBranch({
    required String branchId,
    String? title,
    bool? pinned,
    List<String>? tags,
  }) async {
    if (_host.isDisposed) return false;
    final remote = _host.remoteDelegate;
    if (remote != null) {
      return await remote.onUpdateBranch?.call(
            branchId: branchId,
            title: title,
            pinned: pinned,
            tags: tags,
          ) ??
          false;
    }
    _host.ensureEntriesLoaded();

    if (_host.isRustEngineBacked) {
      await _host.ensureRustEngineHydrated();
      if (_host.isDisposed) return false;
      await _host.acpdEngine!.updateBranch(
        sessionId: _host.state.id,
        branchId: branchId,
        title: title,
        pinned: pinned,
        tags: tags,
      );
      return true;
    }

    final state = _host.state;
    final idx = state.sideBranches.indexWhere((b) => b.branchId == branchId);
    if (idx < 0) return false;
    final current = state.sideBranches[idx];
    final cleanTags = tags
        ?.map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toSet()
        .toList(growable: false);
    final trimmedTitle = title?.trim();
    final updatedBranches = List<SideBranch>.of(state.sideBranches);
    updatedBranches[idx] = current.copyWith(
      title: trimmedTitle != null && trimmedTitle.isNotEmpty
          ? trimmedTitle
          : null,
      clearTitle: trimmedTitle != null && trimmedTitle.isEmpty,
      pinned: pinned,
      tags: cleanTags,
      updatedAt: _host.now(),
    );

    _host.updateState(
      state.copyWith(
        sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
        updatedAt: _host.now(),
      ),
    );
    return true;
  }

  /// Restores a previously pruned (`detached`) side branch and its entries
  /// (`session.branch.restore`, Undo prune, ADR 0007 M3).
  Future<bool> restoreBranch({required String branchId}) async {
    if (_host.isDisposed) return false;
    final remote = _host.remoteDelegate;
    if (remote != null) {
      return await remote.onRestoreBranch?.call(branchId: branchId) ?? false;
    }
    _host.ensureEntriesLoaded();

    if (_host.isRustEngineBacked) {
      await _host.ensureRustEngineHydrated();
      if (_host.isDisposed) return false;
      await _host.acpdEngine!.restoreBranch(
        sessionId: _host.state.id,
        branchId: branchId,
      );
      return true;
    }

    final state = _host.state;
    final idx = state.sideBranches.indexWhere(
      (b) => b.branchId == branchId && b.status == SideBranchStatus.detached,
    );
    if (idx < 0) return false;
    final now = _host.now();
    final updatedBranches = List<SideBranch>.of(state.sideBranches);
    final wasLanded =
        updatedBranches[idx].summaryEntryId != null &&
        updatedBranches[idx].summaryEntryId!.isNotEmpty;
    updatedBranches[idx] = updatedBranches[idx].copyWith(
      status: wasLanded ? SideBranchStatus.landed : SideBranchStatus.active,
      clearDetachedAtEpoch: true,
      updatedAt: now,
    );
    final updatedEntries = state.entries
        .map(
          (e) => (e.branchId == branchId && e.detached)
              ? e.withDetached(false)
              : e,
        )
        .toList(growable: false);

    _host.updateState(
      state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(updatedEntries),
        sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
        updatedAt: now,
      ),
    );
    return true;
  }
}
