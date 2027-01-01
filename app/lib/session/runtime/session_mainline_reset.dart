import '../transcript_models.dart';
import 'session_runtime_host.dart';

/// Summary returned by `SessionController.resetMainline` describing the
/// cascading tombstones applied and the newly advanced `mainlineEpoch`.
///
/// Origin: ADR 0007 (Multi-Branch & Mainline Reset).
final class MainlineResetOutcome {
  const MainlineResetOutcome({
    required this.anchorEntryId,
    required this.previousEpoch,
    required this.mainlineEpoch,
    required this.detachedEntryIds,
    required this.detachedBranchIds,
    this.unlandedBranchIds = const <String>[],
    this.noOp = false,
  });

  final String anchorEntryId;
  final int previousEpoch;
  final int mainlineEpoch;
  final List<String> detachedEntryIds;
  final List<String> detachedBranchIds;

  /// Surviving branches reverted from `landed` -> `active` because their
  /// mainline `summaryEntryId` was detached by this reset (`#14`).
  final List<String> unlandedBranchIds;

  /// `true` when no entries or branches were affected and epoch/undo state
  /// remained untouched (`#15`).
  final bool noOp;
}

typedef _BranchResetBackup = ({
  SideBranchStatus status,
  int? detachedAtEpoch,
  String? summaryEntryId,
  DateTime? landedAt,
  BranchLandedBy? landedBy,
  String? mergeGroupId,
});

final class _MainlineResetUndoRecord {
  const _MainlineResetUndoRecord({
    required this.previousEpoch,
    required this.resetEpoch,
    required this.detachedEntryIds,
    required this.previousBranchStates,
    required this.previousAffinities,
    required this.previousHandles,
    required this.previousAcpSessionId,
  });

  final int previousEpoch;
  final int resetEpoch;
  final Set<String> detachedEntryIds;
  final Map<String, _BranchResetBackup> previousBranchStates;
  final Map<String, ProviderSessionAffinity> previousAffinities;
  final List<BranchHandle> previousHandles;
  final String? previousAcpSessionId;
}

/// Orchestrates ADR 0007 mainline reset tombstone cascades and single-step undo
/// across remote, Rust `acpd-core`, and local offline sessions.
///
/// Origin: ADR 0007 / ADR 0010 (Phase 2b).
final class SessionMainlineResetHelper {
  SessionMainlineResetHelper(this._host);

  final SessionRuntimeHost _host;
  _MainlineResetUndoRecord? _lastMainlineResetUndo;
  bool _engineCanUndoMainlineReset = false;

  /// Whether a `resetMainline` operation can currently be undone.
  bool get canUndoMainlineReset =>
      _lastMainlineResetUndo != null || _engineCanUndoMainlineReset;

  /// Resets the session's linear mainline to [anchorEntryId] (ADR 0007).
  ///
  /// When [includeAnchor] is `false` (default), detaches every mainline entry
  /// strictly after [anchorEntryId]. When [includeAnchor] is `true` (`#16`),
  /// detaches the closed interval `[anchorEntryId, end]` and rejects resetting
  /// the first active mainline turn (`cannot_reset_first_turn`) so a session
  /// never becomes empty.
  ///
  /// Surviving landed branches whose `summaryEntryId` is detached revert to
  /// `SideBranchStatus.active` (`#14`), and tail no-op resets return cleanly
  /// with `noOp: true` without incrementing `mainlineEpoch` or clobbering the
  /// previous undo snapshot (`#15`).
  Future<MainlineResetOutcome?> resetMainline(
    String anchorEntryId, {
    bool includeAnchor = false,
    String? reason,
  }) async {
    if (_host.isDisposed) return null;
    final remote = _host.remoteDelegate;
    if (remote != null) {
      final outcome = await remote.onResetMainline?.call(
        anchorEntryId,
        includeAnchor: includeAnchor,
        reason: reason,
      );
      if (outcome != null && !outcome.noOp) {
        _engineCanUndoMainlineReset = true;
        _host.notifyStateChanged();
      }
      return outcome;
    }
    _host.ensureEntriesLoaded();

    if (_host.isRustEngineBacked) {
      await _host.ensureRustEngineHydrated();
      if (_host.isDisposed) return null;
      final state = _host.state;
      final res = await _host.acpdEngine!.resetMainline(
        sessionId: state.id,
        anchorEntryId: anchorEntryId,
        includeAnchor: includeAnchor,
        reason: reason,
      );
      if (res.isEmpty) return null;
      final noOp = res['noOp'] == true;
      if (!noOp) {
        _engineCanUndoMainlineReset = true;
        _host.notifyStateChanged();
      }
      final latestState = _host.state;
      return MainlineResetOutcome(
        anchorEntryId: (res['anchorEntryId'] as String?) ?? anchorEntryId,
        previousEpoch:
            (res['previousEpoch'] as num?)?.toInt() ??
            (noOp
                ? latestState.mainlineEpoch
                : (latestState.mainlineEpoch > 0
                      ? latestState.mainlineEpoch - 1
                      : 0)),
        mainlineEpoch:
            (res['mainlineEpoch'] as num?)?.toInt() ??
            latestState.mainlineEpoch,
        detachedEntryIds: res['detachedEntryIds'] is List
            ? List<String>.unmodifiable(
                (res['detachedEntryIds']! as List).whereType<String>(),
              )
            : const <String>[],
        detachedBranchIds: res['detachedBranchIds'] is List
            ? List<String>.unmodifiable(
                (res['detachedBranchIds']! as List).whereType<String>(),
              )
            : const <String>[],
        unlandedBranchIds: res['unlandedBranchIds'] is List
            ? List<String>.unmodifiable(
                (res['unlandedBranchIds']! as List).whereType<String>(),
              )
            : const <String>[],
        noOp: noOp,
      );
    }

    final state = _host.state;
    final anchorIdx = state.entries.indexWhere(
      (e) =>
          e.id == anchorEntryId &&
          e.branchId == null &&
          e.subagentId == null &&
          !e.detached,
    );
    if (anchorIdx < 0) return null;

    if (includeAnchor) {
      final hasPriorMainline = state.entries
          .take(anchorIdx)
          .any((e) => e.branchId == null && e.subagentId == null && !e.detached);
      if (!hasPriorMainline) {
        throw StateError(
          'cannot_reset_first_turn: cannot reset the first mainline turn inclusively.',
        );
      }
    }

    final previousEpoch = state.mainlineEpoch;
    final nextEpoch = previousEpoch + 1;

    final startIdx = includeAnchor ? anchorIdx : anchorIdx + 1;
    final detachedMainlineIds = <String>{};
    for (var i = startIdx; i < state.entries.length; i++) {
      final entry = state.entries[i];
      if (entry.branchId == null && !entry.detached) {
        detachedMainlineIds.add(entry.id);
      }
    }

    final detachedBranchIds = <String>{};
    for (final branch in state.sideBranches) {
      if (branch.status != SideBranchStatus.detached &&
          detachedMainlineIds.contains(branch.anchorEntryId)) {
        detachedBranchIds.add(branch.branchId);
      }
    }

    final detachedEntryIds = <String>[];
    final detachedEntrySet = <String>{};
    for (final entry in state.entries) {
      final shouldDetach =
          !entry.detached &&
          (detachedMainlineIds.contains(entry.id) ||
              (entry.branchId != null &&
                  detachedBranchIds.contains(entry.branchId)));
      if (shouldDetach) {
        detachedEntryIds.add(entry.id);
        detachedEntrySet.add(entry.id);
      }
    }

    // Surviving non-detached landed branches whose summary entry falls inside
    // `detachedEntrySet` must revert to `active` so no dangling pointers remain (#14).
    final unlandedBranchIds = <String>[];
    final unlandedBranchSet = <String>{};
    for (final branch in state.sideBranches) {
      if (!detachedBranchIds.contains(branch.branchId) &&
          branch.status == SideBranchStatus.landed &&
          branch.summaryEntryId != null &&
          detachedEntrySet.contains(branch.summaryEntryId)) {
        unlandedBranchIds.add(branch.branchId);
        unlandedBranchSet.add(branch.branchId);
      }
    }

    // No-op guard (#15): do not bump epoch, invalidate handles, or overwrite undo!
    if (detachedEntryIds.isEmpty &&
        detachedBranchIds.isEmpty &&
        unlandedBranchIds.isEmpty) {
      return MainlineResetOutcome(
        anchorEntryId: anchorEntryId,
        previousEpoch: previousEpoch,
        mainlineEpoch: previousEpoch,
        detachedEntryIds: const <String>[],
        detachedBranchIds: const <String>[],
        unlandedBranchIds: const <String>[],
        noOp: true,
      );
    }

    final previousBranchStates = <String, _BranchResetBackup>{};
    final updatedBranches = <SideBranch>[];
    for (final branch in state.sideBranches) {
      if (detachedBranchIds.contains(branch.branchId)) {
        previousBranchStates[branch.branchId] = (
          status: branch.status,
          detachedAtEpoch: branch.detachedAtEpoch,
          summaryEntryId: branch.summaryEntryId,
          landedAt: branch.landedAt,
          landedBy: branch.landedBy,
          mergeGroupId: branch.mergeGroupId,
        );
        updatedBranches.add(
          branch.copyWith(
            status: SideBranchStatus.detached,
            detachedAtEpoch: nextEpoch,
          ),
        );
      } else if (unlandedBranchSet.contains(branch.branchId)) {
        previousBranchStates[branch.branchId] = (
          status: branch.status,
          detachedAtEpoch: branch.detachedAtEpoch,
          summaryEntryId: branch.summaryEntryId,
          landedAt: branch.landedAt,
          landedBy: branch.landedBy,
          mergeGroupId: branch.mergeGroupId,
        );
        updatedBranches.add(
          branch.copyWith(
            status: SideBranchStatus.active,
            clearSummaryEntryId: true,
            clearLandedAt: true,
            clearLandedBy: true,
            clearMergeGroupId: true,
          ),
        );
      } else {
        updatedBranches.add(branch);
      }
    }

    final updatedEntries = <TranscriptEntry>[
      for (final entry in state.entries)
        if (detachedEntrySet.contains(entry.id))
          entry.withDetached(true, atEpoch: nextEpoch)
        else
          entry,
    ];

    final invalidatedAffinities = <String, ProviderSessionAffinity>{
      for (final kv in state.providerSessions.entries)
        kv.key: kv.value.mainlineEpoch <= previousEpoch
            ? kv.value.copyWith(invalidated: true)
            : kv.value,
    };
    final invalidatedHandles = state.branchHandles
        .map(
          (h) =>
              (h.mainlineEpoch <= previousEpoch &&
                  h.status == BranchHandleStatus.active)
              ? h.copyWith(status: BranchHandleStatus.invalidated)
              : h,
        )
        .toList(growable: false);

    _lastMainlineResetUndo = _MainlineResetUndoRecord(
      previousEpoch: previousEpoch,
      resetEpoch: nextEpoch,
      detachedEntryIds: detachedEntrySet,
      previousBranchStates: previousBranchStates,
      previousAffinities: Map<String, ProviderSessionAffinity>.of(
        state.providerSessions,
      ),
      previousHandles: List<BranchHandle>.of(state.branchHandles),
      previousAcpSessionId: state.acpSessionId,
    );

    _host.updateState(
      state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(updatedEntries),
        mainlineEpoch: nextEpoch,
        sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
        branchHandles: List<BranchHandle>.unmodifiable(invalidatedHandles),
        providerSessions: Map<String, ProviderSessionAffinity>.unmodifiable(
          invalidatedAffinities,
        ),
        clearAcpSessionId: true,
        updatedAt: _host.now(),
      ),
    );

    return MainlineResetOutcome(
      anchorEntryId: anchorEntryId,
      previousEpoch: previousEpoch,
      mainlineEpoch: nextEpoch,
      detachedEntryIds: List<String>.unmodifiable(detachedEntryIds),
      detachedBranchIds: List<String>.unmodifiable(detachedBranchIds),
      unlandedBranchIds: List<String>.unmodifiable(unlandedBranchIds),
      noOp: false,
    );
  }

  /// Reverts the most recent [resetMainline] tombstone cascade (ADR 0007).
  Future<bool> undoLastMainlineReset() async {
    if (_host.isDisposed) return false;
    final remote = _host.remoteDelegate;
    if (remote != null) {
      final ok = await remote.onUndoMainlineReset?.call() ?? false;
      if (ok) {
        _engineCanUndoMainlineReset = false;
        _host.notifyStateChanged();
      }
      return ok;
    }

    if (_host.isRustEngineBacked) {
      await _host.ensureRustEngineHydrated();
      if (_host.isDisposed) return false;
      await _host.acpdEngine!.undoMainlineReset(sessionId: _host.state.id);
      _engineCanUndoMainlineReset = false;
      _lastMainlineResetUndo = null;
      _host.notifyStateChanged();
      return true;
    }

    final state = _host.state;
    final undo = _lastMainlineResetUndo;
    if (undo == null || state.mainlineEpoch != undo.resetEpoch) return false;

    final restoredEntries = state.entries
        .map(
          (e) => (undo.detachedEntryIds.contains(e.id) && e.detached)
              ? e.withDetached(false)
              : e,
        )
        .toList(growable: false);
    final restoredBranches = state.sideBranches
        .map((b) {
          final prev = undo.previousBranchStates[b.branchId];
          if (prev == null) return b;
          return b.copyWith(
            status: prev.status,
            detachedAtEpoch: prev.detachedAtEpoch,
            clearDetachedAtEpoch: prev.detachedAtEpoch == null,
            summaryEntryId: prev.summaryEntryId,
            clearSummaryEntryId: prev.summaryEntryId == null,
            landedAt: prev.landedAt,
            clearLandedAt: prev.landedAt == null,
            landedBy: prev.landedBy,
            clearLandedBy: prev.landedBy == null,
            mergeGroupId: prev.mergeGroupId,
            clearMergeGroupId: prev.mergeGroupId == null,
          );
        })
        .toList(growable: false);

    _lastMainlineResetUndo = null;
    _host.updateState(
      state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(restoredEntries),
        mainlineEpoch: undo.previousEpoch,
        sideBranches: List<SideBranch>.unmodifiable(restoredBranches),
        branchHandles: List<BranchHandle>.unmodifiable(undo.previousHandles),
        providerSessions: Map<String, ProviderSessionAffinity>.unmodifiable(
          undo.previousAffinities,
        ),
        acpSessionId: undo.previousAcpSessionId,
        clearAcpSessionId: undo.previousAcpSessionId == null,
        updatedAt: _host.now(),
      ),
    );

    return true;
  }
}
