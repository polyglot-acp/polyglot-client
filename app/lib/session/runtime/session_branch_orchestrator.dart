import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../agents/agent_adapter.dart';
import '../../agents/agent_profile.dart';
import '../../agents/composer_attachment.dart';
import '../../infra/process_runner.dart';
import '../transcript_models.dart';
import 'session_runtime_host.dart';

/// Orchestrates ADR 0007 side-branch creation and landing (`broadcastPrompt`,
/// `forkBranch`, `landBranch`, `landBranches`), branch-safe MCP override
/// collection, target profile registration, and mainline branch-protocol
/// instructions.
///
/// Origin: ADR 0007 / ADR 0010 (Phase 2b) — extracted from `SessionController`.
final class SessionBranchOrchestrator {
  SessionBranchOrchestrator(this._host);

  final SessionRuntimeHost _host;

  /// Resolves the direct-insert character threshold per ADR 0007 §3.2
  /// (`POLYGLOT_BRANCH_INLINE_MAX_CHARS`, default 2000, compatibility fallback
  /// `POLYGLOT_BRANCH_DIRECT_INSERT_MAX_CHARS`).
  static int resolveDirectInsertMaxChars(int? override) {
    final envPrimary = int.tryParse(
      Platform.environment['POLYGLOT_BRANCH_INLINE_MAX_CHARS'] ?? '',
    );
    final envCompat = int.tryParse(
      Platform.environment['POLYGLOT_BRANCH_DIRECT_INSERT_MAX_CHARS'] ?? '',
    );
    return (override ?? envPrimary ?? envCompat ?? 2000).clamp(1, 100000);
  }

  /// Builds the `<polyglot_branch_protocol>` system instruction appended to
  /// mainline prompts when autonomous branching is enabled.
  String buildMainlineBranchSystemInstruction() {
    final availableIds = <String>[];
    final reg = _host.agentRegistry;
    if (reg != null) {
      for (final adapter in reg.adapters) {
        final id = adapter.profile.id.trim();
        if (id.isNotEmpty && !availableIds.contains(id)) {
          availableIds.add(id);
        }
      }
    }
    if (availableIds.isEmpty) {
      availableIds.add(_host.profile.id);
    }
    final agentsList = availableIds.join(', ');
    return '''<polyglot_branch_protocol>
You can orchestrate isolated side branches on this session using the Polyglot MCP tools:
- `polyglot_branch_fanout`: spawn 1–$kMaxBroadcastTargets parallel read-only side branches (available agent IDs: $agentsList). Set `returnPolicy` to `"direct"` for single-turn direct return onto `main`, or `"manual"` to keep side branches open where users can compare/adopt and branch agents can call `polyglot_branch_return` when ready. Nested fan-out depth is capped at `max_fanout_depth = 1`.
- `polyglot_branch_peek`: inspect mainline updates since fork and sibling branch summary previews without polluting context.
- `polyglot_branch_return`: land a branch conclusion onto canonical `main` (inside a side branch, `branchId` defaults to your own branch).
</polyglot_branch_protocol>''';
  }

  /// Collects branch-safe MCP server configs and proxy env overrides for side
  /// branches (`session.branch.broadcast`, `session.branch.fork`, `session.branch.send`).
  ///
  /// Side branches ALWAYS receive `polyglot_app` when local API MCP is enabled
  /// (so `acpd-core` can rewrite its URL to `/branches/<branchId>` and filter
  /// per target provider capabilities), NEVER receive `polyglot_plan`, and
  /// omit browser/computer-use MCP servers whenever [readOnly] is `true`.
  Future<BranchRuntimeOverrides> collectBranchRuntimeOverrides({
    bool readOnly = true,
  }) async {
    final servers = <Map<String, Object?>>[];
    final appApiMcp = _host.localApiServer;
    if (appApiMcp != null && (_host.shouldAttachLocalApiMcp?.call() ?? true)) {
      try {
        await appApiMcp.ensureStarted();
        final cfg = appApiMcp.mcpServerConfigForSession(_host.state.id);
        if (cfg != null) servers.add(cfg);
      } catch (error) {
        debugPrint('PolyglotLocalApiServer branch MCP setup skipped: $error');
      }
    }
    if (!readOnly) {
      final browserMcp = _host.browserMcpServer;
      final attachBrowser = _host.shouldAttachBrowserMcp?.call() ?? false;
      if (browserMcp != null && attachBrowser) {
        try {
          await browserMcp.ensureStarted();
          final cfg = browserMcp.mcpServerConfig();
          if (cfg != null) servers.add(cfg);
        } catch (error) {
          debugPrint('PolyglotBrowserMcpServer branch setup skipped: $error');
        }
      }
      if (attachBrowser && _host.extraBrowserMcpConfigs != null) {
        try {
          final extra = await _host.extraBrowserMcpConfigs!();
          if (extra.isNotEmpty) servers.addAll(extra);
        } catch (error) {
          debugPrint('Third-party Browser MCP branch setup skipped: $error');
        }
      }
      final cuMcp = _host.computerUseMcpServer;
      if (cuMcp != null && (_host.shouldAttachComputerUseMcp?.call() ?? false)) {
        try {
          await cuMcp.ensureStarted();
          final cfg = cuMcp.mcpServerConfig();
          if (cfg != null) servers.add(cfg);
        } catch (error) {
          debugPrint(
            'PolyglotComputerUseMcpServer branch setup skipped: $error',
          );
        }
      }
    }
    final envOverrides = <String, String>{};
    final proxy = DesktopShellEnvironment.activeProxyOverrideUrl?.trim();
    if (proxy != null && proxy.isNotEmpty) {
      envOverrides['HTTP_PROXY'] = proxy;
      envOverrides['HTTPS_PROXY'] = proxy;
      envOverrides['ALL_PROXY'] = proxy;
      envOverrides['http_proxy'] = proxy;
      envOverrides['https_proxy'] = proxy;
      envOverrides['all_proxy'] = proxy;
    }
    return (mcpServers: servers, envOverrides: envOverrides);
  }

  /// Registers every unique target agent profile referenced by a branch fan-out
  /// or follow-up into embedded Rust `acpd-core`.
  Future<void> ensureTargetProfilesRegistered(
    Iterable<String> agentProfileIds,
  ) async {
    final engine = _host.acpdEngine;
    if (engine == null || !engine.isAvailable) return;
    final seen = <String>{};
    for (final rawId in agentProfileIds) {
      final id = rawId.trim();
      if (id.isEmpty || !seen.add(id)) continue;
      final profile = id == _host.profile.id
          ? _host.profile
          : (_host.agentRegistry?.adapterById(id)?.profile ??
                switch (id) {
                  'agy' => AgentPresets.agy(),
                  'codex' => AgentPresets.codex(),
                  'grok' => AgentPresets.grok(),
                  _ => null,
                });
      if (profile == null) continue;
      final execOverride = id == _host.profile.id
          ? (_host.executableOverride ?? _host.executableOverrideFor?.call(id))
          : _host.executableOverrideFor?.call(id);
      try {
        await engine.ensureProviderProfile(
          profile,
          executableOverride: execOverride,
        );
      } catch (error) {
        debugPrint(
          'SessionController._ensureTargetProfilesRegistered($id) failed: $error',
        );
      }
    }
  }

  /// Fans out a single prompt across one or more target models in parallel as
  /// isolated attached side branches (`session.branch.broadcast`, ADR 0007 M2).
  ///
  /// Enforces `max_fanout_depth = 1`, `1 <= targets.length <= 10`, and requires
  /// `bypassPermissions == true` when any target binds a `worktreePath`.
  Future<List<SideBranch>> broadcastPrompt({
    required String prompt,
    required List<BranchTargetSpec> targets,
    String? anchorEntryId,
    bool autoLand = false,
    BranchReturnPolicy? returnPolicy,
    int? maxRounds,
    int fanoutDepth = 0,
    int? directInsertMaxChars,
    List<ComposerAttachment> attachments = const <ComposerAttachment>[],
  }) async {
    if (_host.isDisposed) return const <SideBranch>[];
    if (fanoutDepth >= 1) {
      throw StateError(
        'max_fanout_depth_exceeded: nested fan-out beyond depth 1 is disallowed.',
      );
    }
    if (targets.isEmpty) {
      throw ArgumentError('broadcastPrompt requires at least one target.');
    }
    if (targets.length > kMaxBroadcastTargets) {
      throw StateError(
        'max_fanout_targets_exceeded: at most $kMaxBroadcastTargets targets may be broadcast per turn.',
      );
    }
    for (final target in targets) {
      if (target.worktreePath != null &&
          target.worktreePath!.trim().isNotEmpty &&
          !target.bypassPermissions) {
        throw StateError(
          'bypass_permissions_required: worktree-bound side branch for "${target.agentProfileId}" requires bypassPermissions=true.',
        );
      }
    }

    final effectivePolicy =
        returnPolicy ??
        (autoLand ? BranchReturnPolicy.direct : BranchReturnPolicy.manual);
    final effectiveAutoLand =
        autoLand || effectivePolicy == BranchReturnPolicy.direct;

    final remote = _host.remoteDelegate;
    if (remote != null) {
      return await remote.onBroadcastPrompt?.call(
            prompt: prompt,
            targets: targets,
            anchorEntryId: anchorEntryId,
            autoLand: effectiveAutoLand,
            returnPolicy: effectivePolicy,
            maxRounds: maxRounds,
            fanoutDepth: fanoutDepth,
            directInsertMaxChars: directInsertMaxChars,
            attachments: attachments,
          ) ??
          const <SideBranch>[];
    }

    _host.ensureEntriesLoaded();
    final attSummaries = attachments
        .map(PromptAttachmentSummary.fromAttachment)
        .toList(growable: false);

    if (_host.isRustEngineBacked) {
      return _host.runGuardedOperation(() async {
        await _host.ensureRustEngineHydrated();
        if (_host.isDisposed) return const <SideBranch>[];
        await ensureTargetProfilesRegistered(
          targets.map((t) => t.agentProfileId),
        );
        final allReadOnly = targets.every(
          (t) =>
              !(t.worktreePath != null &&
                  t.worktreePath!.trim().isNotEmpty &&
                  t.bypassPermissions),
        );
        final runtime = await collectBranchRuntimeOverrides(
          readOnly: allReadOnly,
        );
        if (_host.isDisposed) return const <SideBranch>[];
        List<Map<String, Object?>>? encodedBlocks;
        if (attachments.isNotEmpty) {
          final adapter = AgentAdapterFactory.forProfile(_host.profile);
          final built = await adapter.buildPromptBlocks(
            text: prompt.trim(),
            attachments: attachments,
            capabilities: const PromptCapabilities(
              image: true,
              audio: true,
              embeddedContext: true,
            ),
          );
          encodedBlocks = built.map((b) => b.toJson()).toList(growable: false);
        }
        final res = await _host.acpdEngine!.broadcastBranches(
          sessionId: _host.state.id,
          prompt: prompt,
          targets: targets,
          anchorEntryId: anchorEntryId,
          autoLand: effectiveAutoLand,
          returnPolicy: effectivePolicy,
          maxRounds: maxRounds,
          fanoutDepth: fanoutDepth,
          directInsertMaxChars: directInsertMaxChars,
          blocks: encodedBlocks,
          attachments: attSummaries.isNotEmpty
              ? attSummaries.map((a) => a.toJson()).toList(growable: false)
              : null,
          mcpServers: runtime.mcpServers,
          envOverrides: runtime.envOverrides,
        );
        final rawBranches = res['branches'];
        if (rawBranches is List) {
          return rawBranches
              .whereType<Map<Object?, Object?>>()
              .map(SideBranch.fromJson)
              .toList(growable: false);
        }
        return const <SideBranch>[];
      });
    }

    // Local / offline fallback (also exercised by contract tests without FFI):
    final state = _host.state;
    final now = _host.now();
    final nextEntries = List<TranscriptEntry>.of(state.entries);
    String resolvedAnchor;
    if (anchorEntryId != null && anchorEntryId.trim().isNotEmpty) {
      final exists = nextEntries.any(
        (e) =>
            e.id == anchorEntryId &&
            e.branchId == null &&
            e.subagentId == null &&
            !e.detached,
      );
      if (!exists) {
        throw StateError(
          'Anchor entry "$anchorEntryId" not found on mainline.',
        );
      }
      resolvedAnchor = anchorEntryId;
    } else {
      final promptEntry = UserPromptEntry(
        id: _host.nextEntryId(),
        timestamp: now,
        text: prompt,
        attachments: attSummaries,
      );
      nextEntries.add(promptEntry);
      resolvedAnchor = promptEntry.id;
    }

    final created = <SideBranch>[];
    for (var i = 0; i < targets.length; i++) {
      final target = targets[i];
      final branchId =
          'br_${target.agentProfileId}_${now.microsecondsSinceEpoch}_$i';
      created.add(
        SideBranch(
          branchId: branchId,
          anchorEntryId: resolvedAnchor,
          agentProfileId: target.agentProfileId,
          status: SideBranchStatus.active,
          mainlineEpoch: state.mainlineEpoch,
          title: target.title,
          worktreePath: target.worktreePath,
          returnPolicy: effectivePolicy,
          createdAt: now,
          updatedAt: now,
        ),
      );
    }

    _host.updateState(
      state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(nextEntries),
        sideBranches: List<SideBranch>.unmodifiable([
          ...state.sideBranches,
          ...created,
        ]),
        updatedAt: now,
      ),
    );
    return List<SideBranch>.unmodifiable(created);
  }

  /// Forks a single attached side branch from [anchorEntryId] (`session.branch.fork`).
  Future<SideBranch?> forkBranch({
    required String anchorEntryId,
    required String agentProfileId,
    String? prompt,
    String? title,
    String? worktreePath,
    bool bypassPermissions = false,
    bool autoLand = false,
    BranchReturnPolicy? returnPolicy,
    Map<String, String>? configOverrides,
    int fanoutDepth = 0,
  }) async {
    if (_host.isDisposed) return null;
    if (fanoutDepth >= 1) {
      throw StateError(
        'max_fanout_depth_exceeded: nested fan-out beyond depth 1 is disallowed.',
      );
    }
    if (worktreePath != null &&
        worktreePath.trim().isNotEmpty &&
        !bypassPermissions) {
      throw StateError(
        'bypass_permissions_required: worktree-bound side branch for "$agentProfileId" requires bypassPermissions=true.',
      );
    }
    final trimmedPrompt = prompt?.trim();
    final effectivePrompt = (trimmedPrompt != null && trimmedPrompt.isNotEmpty)
        ? trimmedPrompt
        : null;
    final effectivePolicy =
        returnPolicy ??
        (autoLand ? BranchReturnPolicy.direct : BranchReturnPolicy.manual);
    final effectiveAutoLand =
        autoLand || effectivePolicy == BranchReturnPolicy.direct;

    final remote = _host.remoteDelegate;
    if (remote != null) {
      return remote.onForkBranch?.call(
        anchorEntryId: anchorEntryId,
        agentProfileId: agentProfileId,
        prompt: effectivePrompt,
        title: title,
        worktreePath: worktreePath,
        bypassPermissions: bypassPermissions,
        autoLand: effectiveAutoLand,
        returnPolicy: effectivePolicy,
        configOverrides: configOverrides,
        fanoutDepth: fanoutDepth,
      );
    }

    _host.ensureEntriesLoaded();
    if (_host.isRustEngineBacked) {
      return _host.runGuardedOperation(() async {
        await _host.ensureRustEngineHydrated();
        if (_host.isDisposed) return null;
        await ensureTargetProfilesRegistered(<String>[agentProfileId]);
        final isReadOnly =
            !(worktreePath != null &&
                worktreePath.trim().isNotEmpty &&
                bypassPermissions);
        final runtime = await collectBranchRuntimeOverrides(
          readOnly: isReadOnly,
        );
        if (_host.isDisposed) return null;
        final res = await _host.acpdEngine!.forkBranch(
          sessionId: _host.state.id,
          anchorEntryId: anchorEntryId,
          agentProfileId: agentProfileId,
          prompt: effectivePrompt,
          title: title,
          worktreePath: worktreePath,
          bypassPermissions: bypassPermissions,
          autoLand: effectiveAutoLand,
          returnPolicy: effectivePolicy,
          configOverrides: configOverrides,
          fanoutDepth: fanoutDepth,
          mcpServers: runtime.mcpServers,
          envOverrides: runtime.envOverrides,
        );
        final rawBranch = res['branch'];
        if (rawBranch is Map<Object?, Object?>) {
          return SideBranch.fromJson(rawBranch);
        }
        final rawBranches = res['branches'];
        if (rawBranches is List && rawBranches.isNotEmpty) {
          final first = rawBranches.first;
          if (first is Map<Object?, Object?>) return SideBranch.fromJson(first);
        }
        return null;
      });
    }

    // Local / offline fallback:
    final state = _host.state;
    final anchorExists = state.entries.any(
      (e) =>
          e.id == anchorEntryId &&
          e.branchId == null &&
          e.subagentId == null &&
          !e.detached,
    );
    if (!anchorExists) {
      throw StateError('Anchor entry "$anchorEntryId" not found on mainline.');
    }
    final now = _host.now();
    final branchId = 'br_${agentProfileId}_${now.microsecondsSinceEpoch}_0';
    final branch = SideBranch(
      branchId: branchId,
      anchorEntryId: anchorEntryId,
      agentProfileId: agentProfileId,
      status: SideBranchStatus.active,
      mainlineEpoch: state.mainlineEpoch,
      title: title,
      worktreePath: worktreePath,
      returnPolicy: effectivePolicy,
      createdAt: now,
      updatedAt: now,
    );
    final nextEntries = List<TranscriptEntry>.of(state.entries);
    if (effectivePrompt != null) {
      nextEntries.add(
        UserPromptEntry(
          id: _host.nextEntryId(),
          timestamp: now,
          text: effectivePrompt,
          branchId: branchId,
        ),
      );
    }
    _host.updateState(
      state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(nextEntries),
        sideBranches: List<SideBranch>.unmodifiable([
          ...state.sideBranches,
          branch,
        ]),
        updatedAt: now,
      ),
    );
    return branch;
  }

  /// Lands an active side branch back onto canonical `main` (`session.branch.land`).
  ///
  /// Uses direct insertion when a single-turn branch reply is within
  /// [directInsertMaxChars] (or `POLYGLOT_BRANCH_INLINE_MAX_CHARS`, default
  /// 2000 chars); otherwise lands the concise return summary linked via
  /// `summaryOfBranchId`. Defaults to additive landing (`switchAdopted: false`).
  Future<BranchLandOutcome?> landBranch({
    required String branchId,
    String? summaryText,
    int? directInsertMaxChars,
    bool disposeUpstream = true,
    bool switchAdopted = false,
    String? replaceSummaryEntryId,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization = false,
  }) async {
    if (_host.isDisposed) return null;
    final remote = _host.remoteDelegate;
    if (remote != null) {
      return remote.onLandBranch?.call(
        branchId: branchId,
        summaryText: summaryText,
        directInsertMaxChars: directInsertMaxChars,
        disposeUpstream: disposeUpstream,
        switchAdopted: switchAdopted,
        replaceSummaryEntryId: replaceSummaryEntryId,
        landedBy: landedBy,
        mergeGroupId: mergeGroupId,
        skipSummarization: skipSummarization,
      );
    }
    _host.ensureEntriesLoaded();

    if (_host.isRustEngineBacked) {
      await _host.ensureRustEngineHydrated();
      if (_host.isDisposed) return null;
      final res = await _host.acpdEngine!.landBranch(
        sessionId: _host.state.id,
        branchId: branchId,
        summaryText: summaryText,
        directInsertMaxChars: directInsertMaxChars,
        disposeUpstream: disposeUpstream,
        switchAdopted: switchAdopted,
        replaceSummaryEntryId: replaceSummaryEntryId,
        landedBy: landedBy,
        mergeGroupId: mergeGroupId,
        skipSummarization: skipSummarization,
      );
      final rawMg = (res['mergeGroupId'] as String?)?.trim();
      return BranchLandOutcome(
        branchId: (res['branchId'] as String?) ?? branchId,
        summaryEntryId: (res['summaryEntryId'] as String?) ?? '',
        directInserted: res['directInserted'] == true,
        disposedUpstream: res['disposedUpstream'] == true,
        disposalDeferred: res['disposalDeferred'] == true,
        replacedExisting: res['replacedExisting'] == true,
        mainlineEpoch: (res['mainlineEpoch'] as num?)?.toInt(),
        mergeGroupId: rawMg != null && rawMg.isNotEmpty ? rawMg : null,
        summarized: res['summarized'] == true,
      );
    }

    final state = _host.state;
    final idx = state.sideBranches.indexWhere(
      (b) => b.branchId == branchId && b.status != SideBranchStatus.detached,
    );
    if (idx < 0) return null;
    final branch = state.sideBranches[idx];

    final branchReplies = state.entries
        .whereType<AssistantMessageEntry>()
        .where((e) => e.branchId == branchId && !e.detached)
        .toList(growable: false);
    final threshold = resolveDirectInsertMaxChars(directInsertMaxChars);

    final trimmedExplicit = summaryText?.trim();
    late final String landedText;
    late final bool directInserted;
    if (trimmedExplicit != null && trimmedExplicit.isNotEmpty) {
      landedText = trimmedExplicit;
      directInserted = false;
    } else {
      final latest = branchReplies.isNotEmpty
          ? branchReplies.last.text.trim()
          : '';
      if (latest.isEmpty) {
        return null;
      }
      if (branchReplies.length <= 1 && latest.length <= threshold) {
        landedText = latest;
        directInserted = true;
      } else {
        landedText = latest.length > threshold
            ? '${latest.substring(0, threshold)}…'
            : latest;
        directInserted = false;
      }
    }

    final effectiveLandedBy = landedBy ?? BranchLandedBy.user;
    final landedSiblings = state.sideBranches
        .where(
          (b) =>
              b.branchId != branchId &&
              b.anchorEntryId == branch.anchorEntryId &&
              b.status == SideBranchStatus.landed,
        )
        .toList(growable: false);
    final supersededSiblingSummaryIds = <String>[];
    if (switchAdopted) {
      for (final b in landedSiblings) {
        if (b.summaryEntryId != null && b.summaryEntryId!.isNotEmpty) {
          supersededSiblingSummaryIds.add(b.summaryEntryId!);
        }
      }
    }
    final now = _host.now();
    final explicitMergeGroup = mergeGroupId?.trim();
    String? resolvedMergeGroupId;
    if (explicitMergeGroup != null && explicitMergeGroup.isNotEmpty) {
      resolvedMergeGroupId = explicitMergeGroup;
    } else if (!switchAdopted && landedSiblings.isNotEmpty) {
      String? existingGroup;
      for (final sibling in landedSiblings) {
        if (sibling.mergeGroupId != null &&
            sibling.mergeGroupId!.trim().isNotEmpty) {
          existingGroup = sibling.mergeGroupId!.trim();
          break;
        }
      }
      resolvedMergeGroupId =
          existingGroup ?? 'mg_${now.microsecondsSinceEpoch}';
    } else if (!switchAdopted &&
        branch.mergeGroupId != null &&
        branch.mergeGroupId!.trim().isNotEmpty) {
      resolvedMergeGroupId = branch.mergeGroupId!.trim();
    }

    final firstSiblingReplaceId = supersededSiblingSummaryIds.isNotEmpty
        ? supersededSiblingSummaryIds.first
        : null;
    final targetReplaceId =
        replaceSummaryEntryId ?? branch.summaryEntryId ?? firstSiblingReplaceId;
    final existingIdx = targetReplaceId != null
        ? state.entries.indexWhere(
            (e) => e.id == targetReplaceId && !e.detached,
          )
        : -1;

    final updatedEntries = List<TranscriptEntry>.of(state.entries);
    late final AssistantMessageEntry summaryEntry;
    late final bool replacedExisting;
    if (existingIdx >= 0) {
      summaryEntry = AssistantMessageEntry(
        id: updatedEntries[existingIdx].id,
        timestamp: now,
        text: landedText,
        isStreaming: false,
        agentId: branch.agentProfileId,
        summaryOfBranchId: branchId,
        landedBy: effectiveLandedBy,
        mergeGroupId: resolvedMergeGroupId,
      );
      updatedEntries[existingIdx] = summaryEntry;
      replacedExisting = true;
    } else {
      summaryEntry = AssistantMessageEntry(
        id: _host.nextEntryId(),
        timestamp: now,
        text: landedText,
        isStreaming: false,
        agentId: branch.agentProfileId,
        summaryOfBranchId: branchId,
        landedBy: effectiveLandedBy,
        mergeGroupId: resolvedMergeGroupId,
      );
      updatedEntries.add(summaryEntry);
      replacedExisting = false;
    }

    // Backfill shared `mergeGroupId` onto already-landed sibling mainline
    // entries when additive landing converges 2+ siblings at the same anchor (#1).
    if (!switchAdopted &&
        resolvedMergeGroupId != null &&
        landedSiblings.isNotEmpty) {
      final siblingSummaryIds = <String>{
        for (final s in landedSiblings)
          if (s.summaryEntryId != null && s.summaryEntryId!.isNotEmpty)
            s.summaryEntryId!,
      };
      for (var i = 0; i < updatedEntries.length; i++) {
        final e = updatedEntries[i];
        if (e is AssistantMessageEntry &&
            !e.detached &&
            e.branchId == null &&
            siblingSummaryIds.contains(e.id) &&
            e.mergeGroupId != resolvedMergeGroupId) {
          updatedEntries[i] = e.copyWith(mergeGroupId: resolvedMergeGroupId);
        }
      }
    }

    // Detach any remaining superseded sibling summary entries so multi-sibling
    // `switchAdopted: true` never leaves orphaned ghost messages on `main`.
    final extraDetachSummaryIds = <String>{
      for (final sid in supersededSiblingSummaryIds)
        if (sid != summaryEntry.id) sid,
    };
    final shouldBumpEpoch =
        replacedExisting || extraDetachSummaryIds.isNotEmpty;
    final nextEpoch = shouldBumpEpoch
        ? state.mainlineEpoch + 1
        : state.mainlineEpoch;
    if (extraDetachSummaryIds.isNotEmpty) {
      for (var i = 0; i < updatedEntries.length; i++) {
        final e = updatedEntries[i];
        if (extraDetachSummaryIds.contains(e.id) && !e.detached) {
          updatedEntries[i] = e.withDetached(true, atEpoch: nextEpoch);
        }
      }
    }

    final updatedBranches = List<SideBranch>.of(state.sideBranches);
    if (switchAdopted) {
      for (var i = 0; i < updatedBranches.length; i++) {
        final sibling = updatedBranches[i];
        if (sibling.branchId != branchId &&
            sibling.anchorEntryId == branch.anchorEntryId &&
            sibling.status == SideBranchStatus.landed) {
          updatedBranches[i] = sibling.copyWith(
            status: SideBranchStatus.active,
            clearSummaryEntryId: true,
            clearLandedAt: true,
            clearLandedBy: true,
            clearMergeGroupId: true,
            updatedAt: now,
          );
        }
      }
    } else if (resolvedMergeGroupId != null && landedSiblings.isNotEmpty) {
      for (var i = 0; i < updatedBranches.length; i++) {
        final sibling = updatedBranches[i];
        if (sibling.branchId != branchId &&
            sibling.anchorEntryId == branch.anchorEntryId &&
            sibling.status == SideBranchStatus.landed &&
            sibling.mergeGroupId != resolvedMergeGroupId) {
          updatedBranches[i] = sibling.copyWith(
            mergeGroupId: resolvedMergeGroupId,
            updatedAt: now,
          );
        }
      }
    }
    updatedBranches[idx] = branch.copyWith(
      status: SideBranchStatus.landed,
      summaryEntryId: summaryEntry.id,
      mergeGroupId: resolvedMergeGroupId,
      clearMergeGroupId: resolvedMergeGroupId == null,
      landedAt: now,
      landedBy: effectiveLandedBy,
      hasUnlandedUpdates: false,
      updatedAt: now,
    );

    final nextAffinities = shouldBumpEpoch
        ? Map<String, ProviderSessionAffinity>.unmodifiable(
            <String, ProviderSessionAffinity>{
              for (final kv in state.providerSessions.entries)
                kv.key: kv.value.mainlineEpoch < nextEpoch
                    ? kv.value.copyWith(invalidated: true)
                    : kv.value,
            },
          )
        : state.providerSessions;
    final nextHandles = shouldBumpEpoch
        ? List<BranchHandle>.unmodifiable(
            state.branchHandles.map(
              (h) =>
                  h.branchId == 'main' &&
                      h.mainlineEpoch < nextEpoch &&
                      h.status == BranchHandleStatus.active
                  ? h.copyWith(status: BranchHandleStatus.invalidated)
                  : h,
            ),
          )
        : state.branchHandles;

    _host.updateState(
      state.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(updatedEntries),
        mainlineEpoch: nextEpoch,
        sideBranches: List<SideBranch>.unmodifiable(updatedBranches),
        providerSessions: nextAffinities,
        branchHandles: nextHandles,
        clearAcpSessionId: shouldBumpEpoch,
        updatedAt: now,
      ),
    );

    if (disposeUpstream) {
      await _host.disposeBranch(
        branchId: branchId,
        agentProfileId: branch.agentProfileId,
        reason: BranchDisposalReason.landed,
      );
    }

    return BranchLandOutcome(
      branchId: branchId,
      summaryEntryId: summaryEntry.id,
      directInserted: directInserted,
      disposedUpstream: disposeUpstream,
      replacedExisting: replacedExisting,
      mainlineEpoch: nextEpoch,
      mergeGroupId: resolvedMergeGroupId,
    );
  }

  /// Atomically lands multiple side branches onto `main` in exact caller order
  /// via `session.branch.land_batch`, with graceful sequential fallback.
  Future<BranchLandBatchOutcome?> landBranches({
    required List<String> branchIds,
    bool switchAdopted = false,
    Map<String, String>? summaryTexts,
    int? directInsertMaxChars,
    bool disposeUpstream = true,
    BranchLandedBy? landedBy,
    String? mergeGroupId,
    bool skipSummarization = false,
  }) async {
    if (_host.isDisposed) return null;
    final orderedIds = <String>[];
    final seen = <String>{};
    for (final raw in branchIds) {
      final clean = raw.trim();
      if (clean.isNotEmpty && seen.add(clean)) {
        orderedIds.add(clean);
      }
    }
    if (orderedIds.isEmpty) return null;

    final remote = _host.remoteDelegate;
    if (remote != null) {
      if (remote.onLandBranches != null) {
        return remote.onLandBranches!(
          branchIds: orderedIds,
          switchAdopted: switchAdopted,
          summaryTexts: summaryTexts,
          directInsertMaxChars: directInsertMaxChars,
          disposeUpstream: disposeUpstream,
          landedBy: landedBy,
          mergeGroupId: mergeGroupId,
          skipSummarization: skipSummarization,
        );
      }
      final items = <BranchLandOutcome>[];
      for (var i = 0; i < orderedIds.length; i++) {
        final bid = orderedIds[i];
        final outcome = await landBranch(
          branchId: bid,
          summaryText: summaryTexts?[bid],
          directInsertMaxChars: directInsertMaxChars,
          disposeUpstream: disposeUpstream,
          switchAdopted: switchAdopted && i == 0,
          landedBy: landedBy,
          mergeGroupId: mergeGroupId,
          skipSummarization: skipSummarization,
        );
        if (outcome != null) items.add(outcome);
      }
      final resolvedGroup =
          mergeGroupId ??
          items.where((i) => i.mergeGroupId != null).firstOrNull?.mergeGroupId;
      return BranchLandBatchOutcome(
        mainlineEpoch: _host.state.mainlineEpoch,
        items: List<BranchLandOutcome>.unmodifiable(items),
        mergeGroupId: resolvedGroup,
      );
    }

    _host.ensureEntriesLoaded();
    if (_host.isRustEngineBacked) {
      await _host.ensureRustEngineHydrated();
      if (_host.isDisposed) return null;
      try {
        final res = await _host.acpdEngine!.landBranchesBatch(
          sessionId: _host.state.id,
          branchIds: orderedIds,
          switchAdopted: switchAdopted,
          summaryTexts: summaryTexts,
          directInsertMaxChars: directInsertMaxChars,
          disposeUpstream: disposeUpstream,
          landedBy: landedBy,
          mergeGroupId: mergeGroupId,
          skipSummarization: skipSummarization,
        );
        final rawBatchMg = (res['mergeGroupId'] as String?)?.trim();
        final batchMg = rawBatchMg != null && rawBatchMg.isNotEmpty
            ? rawBatchMg
            : null;
        final rawItems = res['items'];
        final items = rawItems is List
            ? rawItems
                  .whereType<Map<Object?, Object?>>()
                  .map((m) {
                    final itemMg = (m['mergeGroupId'] as String?)?.trim();
                    return BranchLandOutcome(
                      branchId: (m['branchId'] as String?) ?? '',
                      summaryEntryId: (m['summaryEntryId'] as String?) ?? '',
                      directInserted: m['directInserted'] == true,
                      disposedUpstream: m['disposedUpstream'] == true,
                      disposalDeferred: m['disposalDeferred'] == true,
                      replacedExisting: m['replacedExisting'] == true,
                      mainlineEpoch: (res['mainlineEpoch'] as num?)?.toInt(),
                      mergeGroupId: itemMg != null && itemMg.isNotEmpty
                          ? itemMg
                          : batchMg,
                      summarized: m['summarized'] == true,
                    );
                  })
                  .toList(growable: false)
            : const <BranchLandOutcome>[];
        return BranchLandBatchOutcome(
          mainlineEpoch:
              (res['mainlineEpoch'] as num?)?.toInt() ??
              _host.state.mainlineEpoch,
          items: List<BranchLandOutcome>.unmodifiable(items),
          mergeGroupId: batchMg,
        );
      } on UnsupportedError {
        // Older engine implementation without `session.branch.land_batch`: fall back cleanly.
      } on HubRelayException catch (err) {
        if (!_isUnsupportedLandBatchErrorCode(err.code)) {
          rethrow;
        }
        // Older `acpd` binary without `session.branch.land_batch`: fall back cleanly.
      }
    }

    final explicitMg = mergeGroupId?.trim();
    final batchMg = (explicitMg != null && explicitMg.isNotEmpty)
        ? explicitMg
        : (orderedIds.length >= 2
              ? 'mg_${_host.now().microsecondsSinceEpoch}'
              : null);
    final items = <BranchLandOutcome>[];
    for (var i = 0; i < orderedIds.length; i++) {
      final bid = orderedIds[i];
      final outcome = await landBranch(
        branchId: bid,
        summaryText: summaryTexts?[bid],
        directInsertMaxChars: directInsertMaxChars,
        disposeUpstream: disposeUpstream,
        switchAdopted: switchAdopted && i == 0,
        landedBy: landedBy,
        mergeGroupId: batchMg,
        skipSummarization: skipSummarization,
      );
      if (outcome != null) items.add(outcome);
    }
    final resolvedGroup =
        batchMg ??
        items.where((i) => i.mergeGroupId != null).firstOrNull?.mergeGroupId;
    return BranchLandBatchOutcome(
      mainlineEpoch: _host.state.mainlineEpoch,
      items: List<BranchLandOutcome>.unmodifiable(items),
      mergeGroupId: resolvedGroup,
    );
  }

  static bool _isUnsupportedLandBatchErrorCode(String? code) =>
      switch (code?.trim().toLowerCase()) {
        'unsupported_type' ||
        'unsupported_in_headless_acpd' ||
        'unsupported_method' ||
        'unknown_method' ||
        'method_not_found' => true,
        _ => false,
      };
}
