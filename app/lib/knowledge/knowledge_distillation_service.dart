import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show immutable;
import 'package:polyglot_core/polyglot_core.dart';

import 'knowledge_kb_operations.dart';
import 'knowledge_mcp_schemas.dart';

/// Narrow Knowledge Authority port required by [KnowledgeDistillationService].
///
/// Origin: ADR 0016 Stage 2 / PLG-3 — breaks the `knowledge_service.dart <->`
/// `knowledge_distillation_service.dart` import cycle while preserving full
/// API compatibility for callers passing a `KnowledgeService`.
/// Callers: `knowledge/knowledge_distillation_service.dart`.
/// Callees (implementations): `KnowledgeService` in `knowledge/knowledge_service.dart`.
abstract interface class KnowledgeDistillationAuthorityPort {
  KnowledgeStore get store;
  String get authorityNodeId;
  int get currentRev;
  int nowMs();
  String generateId(String prefix);

  SessionOverlay? findOverlayForSession(String sessionId, {String? nodeId});

  Future<StageAFunnelPackage> buildStageAFunnel({
    KnowledgeCard? targetCard,
    String? folderId,
    String? queryText,
    KnowledgeEmbeddingProvider? embeddingProvider,
    int maxRelatedCards = KnowledgeGuardrails.maxStageARelatedCards,
    int maxCandidateMocs = KnowledgeGuardrails.maxStageACandidateMocs,
  });

  KnowledgeCommitResult commitPatch(
    CurationPatch patch, {
    bool triggerAutoCompaction = true,
  });

  KnowledgeConsolidationOutcome consolidate({
    bool dryRun = false,
    String? folderId,
    List<String>? candidateCardIds,
    int? expectedRev,
    int? maxCandidates,
    bool excludeIsolatedFolders = false,
    CurationActor actor = CurationActor.librarian,
    String? deviceId,
    String? clientOpId,
  });
}

/// Execution path selected by [KnowledgeDistillationService] following
/// `ADR 0007 §3.4` (`summarize.rs`) and `ADR 0016 Stage 2 §1`.
enum DistillationPath {
  /// Preferred zero-ghost-session path (`ADR 0019`): reuses the warm live
  /// session via a non-preemptive `HostTurnMeta` (`origin: host`,
  /// `presentation: pill`, `touchActivityTimestamp: false`) turn without
  /// spawning an upstream `session/fork` or orphan provider session.
  hostMaintenanceTurn('host_maintenance_turn'),

  /// Fallback Path A: native `session/fork` ephemeral `curation` branch
  /// reusing the originating session's warm KV cache and immediately
  /// closing + deleting the fork in `finally`.
  nativeFork('native_fork'),

  /// Fallback Path B: bounded transcript excerpt distillation when native
  /// `session/fork` is unsupported, unavailable, or fails before producing
  /// output.
  boundedExcerptFallback('bounded_excerpt_fallback');

  const DistillationPath(this.wireValue);
  final String wireValue;
}

/// Injectable zero-ghost-session transport (`ADR 0019`) that executes one
/// bounded maintenance turn directly on a warm, idle live session using
/// [HostTurnMeta] (`origin: host`, `presentation: pill`,
/// `touchActivityTimestamp: false`).
abstract interface class DistillationHostTurnPort {
  Future<bool> supportsHostTurn(String sessionId);

  Future<String> promptHostTurn({
    required String sessionId,
    required String prompt,
    required HostTurnMeta turnMeta,
  });
}

/// Ephemeral fork session handle returned by [DistillationSessionForkPort].
@immutable
final class EphemeralForkHandle {
  const EphemeralForkHandle({required this.forkedSessionId});

  final String forkedSessionId;
}

/// Injectable Path A transport (`ADR 0007 §3.4`) that opens an ephemeral
/// `curation` fork on the originating session, executes one bounded
/// distillation prompt, and guarantees close + delete disposal so the
/// mainline session stays 100% unpolluted.
abstract interface class DistillationSessionForkPort {
  Future<bool> supportsFork(String sessionId);

  Future<EphemeralForkHandle?> forkForCuration({
    required String sessionId,
    required String branchPurpose,
  });

  Future<String> promptFork({
    required EphemeralForkHandle handle,
    required String prompt,
  });

  Future<void> cancelFork(EphemeralForkHandle handle);

  Future<void> disposeFork(EphemeralForkHandle handle);
}

/// Injectable Path B fallback transport when native `session/fork` is
/// unsupported or unavailable.
abstract interface class DistillationFallbackPort {
  Future<String> distillFromExcerpt({
    required String sessionId,
    required String boundedExcerpt,
    required String prompt,
  });
}

/// Input request for in-situ session distillation (`ADR 0016 Stage 2`).
@immutable
final class DistillationRequest {
  const DistillationRequest({
    required this.sessionId,
    this.nodeId,
    this.entryIds = const <String>[],
    this.folderId,
    this.scope,
    this.transcriptExcerpt = '',
    this.focusHint,
    this.runConsolidation = true,
    this.actor = CurationActor.agent,
    this.timeout = defaultTimeout,
    this.maxFallbackExcerptChars = defaultMaxFallbackExcerptChars,
  });

  /// Default timeout for a single distillation turn (`ADR 0007 §3.4`).
  static const Duration defaultTimeout = Duration(seconds: 25);

  /// Tail-preserving bounded character limit for Path B fallback excerpts.
  static const int defaultMaxFallbackExcerptChars = 12000;

  final String sessionId;
  final String? nodeId;
  final List<String> entryIds;
  final String? folderId;
  final String? scope;
  final String transcriptExcerpt;
  final String? focusHint;
  final bool runConsolidation;
  final CurationActor actor;
  final Duration timeout;
  final int maxFallbackExcerptChars;
}

/// Candidate card extracted from a distillation LLM response prior to
/// grounding validation and atomic commit.
@immutable
final class DistilledCardDraft {
  const DistilledCardDraft({
    required this.title,
    required this.summary,
    this.entities = const <String>[],
    this.topicTags = const <String>[],
    this.kind = KnowledgeCardKind.atomic,
    this.scope,
  });

  final String title;
  final String summary;
  final List<String> entities;
  final List<String> topicTags;
  final KnowledgeCardKind kind;
  final String? scope;
}

/// Structured result returned by [KnowledgeDistillationService.distillSession].
@immutable
final class DistillationOutcome {
  const DistillationOutcome({
    required this.ok,
    required this.pathUsed,
    required this.forkDisposed,
    required this.funnel,
    this.committedCards = const <KnowledgeCard>[],
    this.commitResult,
    this.patchId,
    this.consolidationOutcome,
    this.conflictCode,
    this.error,
  });

  final bool ok;
  final DistillationPath pathUsed;
  final bool forkDisposed;
  final StageAFunnelPackage funnel;
  final List<KnowledgeCard> committedCards;
  final KnowledgeCommitResult? commitResult;
  final String? patchId;
  final KnowledgeConsolidationOutcome? consolidationOutcome;
  final String? conflictCode;
  final String? error;
}

/// Optional cold-read loader supplying a bounded transcript excerpt when a
/// caller omits [DistillationRequest.transcriptExcerpt] and Path A degrades
/// to Path B (`ADR 0016 Stage 2` + `ADR 0015` cold-read isolation).
typedef DistillationTranscriptExcerptLoader =
    Future<String> Function(String sessionId, {required int maxChars});

/// Injectable in-situ distillation & consolidation orchestrator (`ADR 0016 Stage 2`,
/// `ADR 0007 §3.4`).
///
/// Orchestration pipeline:
/// 1. Validates `FolderScope.isolated` compatibility before any retrieval or
///    external cloud embedding call, then builds an $O(1)$ bounded Stage A
///    funnel (`<= 5` related cards + `<= 3` candidate MOCs, `<= 2,500` tokens).
/// 2. Runs Path A (native `session/fork` ephemeral `curation` branch with
///    guaranteed `finally` + late-resolution disposal) when supported; degrades
///    cleanly to Path B (bounded transcript excerpt fallback) when unavailable
///    or on pre-timeout fork failure.
/// 3. Parses canonical candidate cards, mints fresh card IDs (never trusting
///    LLM-supplied IDs to overwrite unrelated cards), and commits atomically
///    via [KnowledgeDistillationAuthorityPort] / [KnowledgeEngine] (which
///    enforces [GroundingValidator] transactionally).
/// 4. Optionally triggers Stage B high-hysteresis [KbConsolidator] Auto-MOC
///    consolidation scoped strictly to the target folder or `'__inbox__'`.
final class KnowledgeDistillationService {
  KnowledgeDistillationService({
    required this.knowledgeService,
    this.hostTurnPort,
    this.forkPort,
    this.fallbackPort,
    this.embeddingProvider,
    this.transcriptExcerptLoader,
  });

  final KnowledgeDistillationAuthorityPort knowledgeService;
  final DistillationHostTurnPort? hostTurnPort;
  final DistillationSessionForkPort? forkPort;
  final DistillationFallbackPort? fallbackPort;
  final KnowledgeEmbeddingProvider? embeddingProvider;
  final DistillationTranscriptExcerptLoader? transcriptExcerptLoader;

  static const String _curationBranchPurpose = 'curation';

  /// Truncates [excerpt] cleanly to [maxChars] keeping the most recent tail
  /// turns (mirroring `acpd-core/src/runtime/branch/summarize.rs`).
  static String boundTranscriptExcerpt(String excerpt, {int maxChars = 12000}) {
    final trimmed = excerpt.trim();
    if (trimmed.isEmpty || maxChars <= 0) return '';
    final runes = trimmed.runes.toList(growable: false);
    if (runes.length <= maxChars) return trimmed;
    final tail = String.fromCharCodes(runes.sublist(runes.length - maxChars));
    return '…$tail';
  }

  /// Distills high-signal atomic knowledge cards from [request.sessionId],
  /// validates grounding, commits atomically, and optionally runs Stage B
  /// consolidation.
  Future<DistillationOutcome> distillSession(
    DistillationRequest request,
  ) async {
    final sessionId = request.sessionId.trim();
    if (sessionId.isEmpty) {
      return DistillationOutcome(
        ok: false,
        pathUsed: DistillationPath.boundedExcerptFallback,
        forkDisposed: false,
        funnel: const StageAFunnelPackage(
          isolatedContext: false,
          promptContext: '',
          estimatedTokens: 0,
          utf8ByteLength: 0,
        ),
        conflictCode: KnowledgeConflictCode.invalidRequest.wireName,
        error: 'sessionId must be non-empty.',
      );
    }

    final overlay = knowledgeService.findOverlayForSession(
      sessionId,
      nodeId: request.nodeId,
    );
    final overlayFolderId = KnowledgeKbOperations.normalizeWriteFolderId(
      overlay?.folderId,
    );
    final requestedFolderId = request.folderId != null
        ? KnowledgeKbOperations.normalizeWriteFolderId(request.folderId)
        : null;
    final effectiveFolderId = request.folderId != null
        ? requestedFolderId
        : overlayFolderId;

    // Fail-closed isolation check BEFORE Step 1 (prevents overriding an isolated
    // session's folder into personalMesh and leaking overlay.digestSummary to
    // cloud embeddings or committing secrets outside the isolated folder).
    if (request.folderId != null && overlay != null) {
      final foldersById = KnowledgeKbOperations.foldersByIdMap(
        knowledgeService.store,
      );
      if (!areFolderIsolationScopesCompatible(
        sourceFolderId: overlayFolderId,
        targetFolderId: effectiveFolderId,
        foldersById: foldersById,
      )) {
      return DistillationOutcome(
        ok: false,
        pathUsed: DistillationPath.boundedExcerptFallback,
        forkDisposed: false,
        funnel: const StageAFunnelPackage(
          isolatedContext: true,
          promptContext: '',
          estimatedTokens: 0,
          utf8ByteLength: 0,
        ),
        conflictCode: KnowledgeConflictCode.isolationBoundaryCrossed.wireName,
        error:
            'Distillation target folder crosses a FolderScope.isolated boundary for this session.',
      );
      }
    }

    final resolvedNodeId =
        (request.nodeId != null && request.nodeId!.trim().isNotEmpty)
        ? request.nodeId!.trim()
        : knowledgeService.authorityNodeId;
    final queryHint = <String>[
      if (request.focusHint != null && request.focusHint!.trim().isNotEmpty)
        request.focusHint!.trim(),
      if (overlay?.digestSummary != null &&
          overlay!.digestSummary!.trim().isNotEmpty)
        overlay.digestSummary!.trim(),
    ].join(' ');

    // Step 1: Build O(1) Stage A funnel via KnowledgeService with strict
    // FolderScope.isolated privacy gate (`canSendCardToCloudEmbedding`).
    final funnel = await knowledgeService.buildStageAFunnel(
      folderId: effectiveFolderId,
      queryText: queryHint.isEmpty ? null : queryHint,
      embeddingProvider: embeddingProvider,
    );

    final prompt = _buildDistillationPrompt(
      funnel: funnel,
      focusHint: request.focusHint,
      existingTags: knowledgeService.store
          .listTags(includePruned: false)
          .take(30)
          .map((t) => t.canonicalName)
          .toList(growable: false),
    );

    // Step 2: Preferred Host Maintenance Turn (ADR 0019, zero ghost sessions)
    // -> Path A (native session/fork) -> Path B (bounded excerpt fallback).
    String? rawResponse;
    var pathUsed = DistillationPath.boundedExcerptFallback;
    var forkDisposed = false;
    var timedOutOnFork = false;
    var timedOutOnHostTurn = false;
    Object? lastError;

    final activeHostTurnPort = hostTurnPort;
    if (activeHostTurnPort != null) {
      var canHostTurn = false;
      try {
        canHostTurn = await activeHostTurnPort
            .supportsHostTurn(sessionId)
            .timeout(request.timeout);
      } catch (err) {
        lastError = err;
        canHostTurn = false;
      }
      if (canHostTurn) {
        final hostTurnId = knowledgeService.generateId('ht-distill');
        final turnMeta = HostTurnMeta.hostPill(
          label: 'Distilled knowledge',
          icon: 'sparkle',
          hostTurnId: hostTurnId,
          touchActivityTimestamp: false,
        );
        try {
          final output = await activeHostTurnPort
              .promptHostTurn(
                sessionId: sessionId,
                prompt: prompt,
                turnMeta: turnMeta,
              )
              .timeout(request.timeout);
          final trimmed = output.trim();
          if (trimmed.isNotEmpty) {
            rawResponse = trimmed;
            pathUsed = DistillationPath.hostMaintenanceTurn;
          }
        } on TimeoutException catch (err) {
          timedOutOnHostTurn = true;
          lastError = err;
        } catch (err) {
          lastError = err;
        }
      }
    }

    if (rawResponse == null && timedOutOnHostTurn) {
      return DistillationOutcome(
        ok: false,
        pathUsed: DistillationPath.hostMaintenanceTurn,
        forkDisposed: false,
        funnel: funnel,
        conflictCode: KnowledgeConflictCode.distillationTimeout.wireName,
        error: 'Host maintenance turn distillation timed out: $lastError',
      );
    }

    final activeForkPort = forkPort;
    if (rawResponse == null && activeForkPort != null) {
      var canFork = false;
      try {
        canFork = await activeForkPort
            .supportsFork(sessionId)
            .timeout(request.timeout);
      } catch (err) {
        lastError = err;
        canFork = false;
      }

      if (canFork) {
        EphemeralForkHandle? handle;
        final forkFuture = activeForkPort.forkForCuration(
          sessionId: sessionId,
          branchPurpose: _curationBranchPurpose,
        );
        try {
          handle = await forkFuture.timeout(request.timeout);
        } on TimeoutException catch (err) {
          timedOutOnFork = true;
          lastError = err;
          // Guard against late-resolving forkForCuration leaking an orphan fork.
          unawaited(
            forkFuture.then(
              (lateHandle) async {
                if (lateHandle == null) return;
                try {
                  await activeForkPort.disposeFork(lateHandle);
                } catch (_) {
                  // Best-effort late fork cleanup.
                }
              },
              onError: (_) {},
            ),
          );
        } catch (err) {
          lastError = err;
        }

        if (handle != null) {
          try {
            final output = await activeForkPort
                .promptFork(handle: handle, prompt: prompt)
                .timeout(request.timeout);
            final trimmed = output.trim();
            if (trimmed.isNotEmpty) {
              rawResponse = trimmed;
              pathUsed = DistillationPath.nativeFork;
            }
          } on TimeoutException catch (err) {
            timedOutOnFork = true;
            lastError = err;
            try {
              await activeForkPort.cancelFork(handle);
            } catch (_) {
              // Best-effort cancel before guaranteed disposal.
            }
          } catch (err) {
            lastError = err;
          } finally {
            try {
              await activeForkPort.disposeFork(handle);
              forkDisposed = true;
            } catch (disposeErr) {
              lastError ??= disposeErr;
            }
          }
        }
      }
    }

    if (rawResponse == null && timedOutOnFork) {
      return DistillationOutcome(
        ok: false,
        pathUsed: DistillationPath.nativeFork,
        forkDisposed: forkDisposed,
        funnel: funnel,
        conflictCode: KnowledgeConflictCode.distillationTimeout.wireName,
        error: 'Native session/fork distillation timed out: $lastError',
      );
    }

    if (rawResponse == null) {
      final activeFallback = fallbackPort;
      if (activeFallback == null) {
        return DistillationOutcome(
          ok: false,
          pathUsed: forkDisposed
              ? DistillationPath.nativeFork
              : DistillationPath.boundedExcerptFallback,
          forkDisposed: forkDisposed,
          funnel: funnel,
          conflictCode: KnowledgeConflictCode.distillationUnavailable.wireName,
          error: lastError != null
              ? 'Distillation failed without fallback: $lastError'
              : 'Neither native session/fork nor bounded excerpt fallback is available.',
        );
      }
      var rawExcerpt = request.transcriptExcerpt;
      if (rawExcerpt.trim().isEmpty && transcriptExcerptLoader != null) {
        try {
          rawExcerpt = await transcriptExcerptLoader!(
            sessionId,
            maxChars: request.maxFallbackExcerptChars,
          ).timeout(request.timeout);
        } catch (err) {
          lastError ??= err;
        }
      }
      final boundedExcerpt = boundTranscriptExcerpt(
        rawExcerpt,
        maxChars: request.maxFallbackExcerptChars,
      );
      if (boundedExcerpt.isEmpty) {
        return DistillationOutcome(
          ok: false,
          pathUsed: DistillationPath.boundedExcerptFallback,
          forkDisposed: forkDisposed,
          funnel: funnel,
          conflictCode: KnowledgeConflictCode.emptyExcerpt.wireName,
          error:
              'Bounded excerpt fallback requires non-empty transcriptExcerpt.',
        );
      }
      try {
        final fallbackOutput = await activeFallback
            .distillFromExcerpt(
              sessionId: sessionId,
              boundedExcerpt: boundedExcerpt,
              prompt: prompt,
            )
            .timeout(request.timeout);
        rawResponse = fallbackOutput.trim();
        pathUsed = DistillationPath.boundedExcerptFallback;
      } on TimeoutException catch (err) {
        return DistillationOutcome(
          ok: false,
          pathUsed: DistillationPath.boundedExcerptFallback,
          forkDisposed: forkDisposed,
          funnel: funnel,
          conflictCode: KnowledgeConflictCode.distillationTimeout.wireName,
          error: 'Fallback excerpt distillation timed out: $err',
        );
      } catch (err) {
        return DistillationOutcome(
          ok: false,
          pathUsed: DistillationPath.boundedExcerptFallback,
          forkDisposed: forkDisposed,
          funnel: funnel,
          conflictCode: KnowledgeConflictCode.distillationFailed.wireName,
          error: 'Fallback excerpt distillation failed: $err',
        );
      }
    }

    // Step 3: Parse canonical candidate cards cleanly.
    final drafts = parseDistilledCardDrafts(rawResponse);
    if (drafts.isEmpty) {
      return DistillationOutcome(
        ok: false,
        pathUsed: pathUsed,
        forkDisposed: forkDisposed,
        funnel: funnel,
        conflictCode: KnowledgeConflictCode.invalidDistillationOutput.wireName,
        error: 'Distillation produced no valid candidate KnowledgeCards.',
      );
    }

    // Build exact SourceAnchors for atomic cards.
    final defaultAnchors = request.entryIds.isNotEmpty
        ? request.entryIds
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .take(kKbMaxAnchorsPerCard)
              .map(
                (entryId) => SourceAnchor(
                  nodeId: resolvedNodeId,
                  sessionId: sessionId,
                  entryId: entryId,
                ),
              )
              .toList(growable: false)
        : <SourceAnchor>[
            SourceAnchor(nodeId: resolvedNodeId, sessionId: sessionId),
          ];

    // Order atomic cards before MOC cards so any MOC citing newly distilled
    // atomic cards passes GroundingValidator inside the same atomic patch.
    final orderedDrafts = <DistilledCardDraft>[
      ...drafts.where((d) => d.kind == KnowledgeCardKind.atomic),
      ...drafts.where((d) => d.kind == KnowledgeCardKind.moc),
    ];

    final ops = <CurationOp>[];
    final assignedIds = <String>[];
    final effectiveScope = normalizeKnowledgeScope(request.scope);
    for (final draft in orderedDrafts) {
      // Always mint fresh card IDs for distillation so untrusted LLM output
      // can never overwrite or move unrelated/isolated cards.
      final cardId = knowledgeService.generateId(
        draft.kind == KnowledgeCardKind.moc ? 'moc' : 'card',
      );
      assignedIds.add(cardId);
      final cardScope = draft.scope != null && draft.scope!.trim().isNotEmpty
          ? normalizeKnowledgeScope(draft.scope)
          : effectiveScope;
      ops.add(
        CurationOp(
          op: 'upsert_card',
          fields: <String, Object?>{
            'id': cardId,
            if (effectiveFolderId != null && effectiveFolderId.isNotEmpty)
              'folderId': effectiveFolderId,
            'kind': draft.kind.wireValue,
            'title': _capString(draft.title, kKbMaxTitleLen),
            'summary': _capString(draft.summary, kKbMaxSummaryLen),
            'entities': draft.entities
                .map((e) => _capString(e, kKbMaxEntityLen))
                .where((e) => e.isNotEmpty)
                .take(kKbMaxEntities)
                .toList(growable: false),
            'topicTags': draft.topicTags
                .map((t) => _capString(t, kKbMaxTagLen))
                .where((t) => t.isNotEmpty)
                .take(kKbMaxTagsPerCard)
                .toList(growable: false),
            'anchors': draft.kind == KnowledgeCardKind.atomic
                ? defaultAnchors.map((a) => a.toJson()).toList(growable: false)
                : const <Object?>[],
            'scope': cardScope,
          },
        ),
      );
    }

    // Step 4: Commit atomically via KnowledgeService / KnowledgeEngine
    // (GroundingValidator runs transactionally inside KnowledgeEngine).
    final patchId = knowledgeService.generateId('patch-distill');
    final patch = CurationPatch(
      patchId: patchId,
      clientOpId: knowledgeService.generateId('op-distill'),
      baseRev: knowledgeService.currentRev,
      actor: request.actor,
      deviceId: knowledgeService.authorityNodeId,
      ops: ops,
      reason: 'stage2_insitu_distill:${pathUsed.wireValue}',
      createdAtMs: knowledgeService.nowMs(),
    );

    final commitResult = knowledgeService.commitPatch(patch);
    if (!commitResult.ok) {
      return DistillationOutcome(
        ok: false,
        pathUsed: pathUsed,
        forkDisposed: forkDisposed,
        funnel: funnel,
        commitResult: commitResult,
        patchId: patchId,
        conflictCode: commitResult.conflictCode,
        error: commitResult.error,
      );
    }

    final committedCards = assignedIds
        .map(knowledgeService.store.getCard)
        .whereType<KnowledgeCard>()
        .toList(growable: false);

    // Step 5: Optional Stage B high-hysteresis consolidation pass scoped
    // strictly to the target folder or '__inbox__' (never sweeping unrelated
    // or isolated folders).
    KnowledgeConsolidationOutcome? consolidationOutcome;
    if (request.runConsolidation && committedCards.isNotEmpty) {
      consolidationOutcome = knowledgeService.consolidate(
        dryRun: false,
        folderId: effectiveFolderId ?? '__inbox__',
        actor: CurationActor.librarian,
      );
    }

    return DistillationOutcome(
      ok: true,
      pathUsed: pathUsed,
      forkDisposed: forkDisposed,
      funnel: funnel,
      committedCards: List<KnowledgeCard>.unmodifiable(committedCards),
      commitResult: commitResult,
      patchId: patchId,
      consolidationOutcome: consolidationOutcome,
    );
  }

  /// Parses canonical JSON candidate cards returned by a distillation prompt:
  /// `{"cards":[{"title":"...","summary":"...","entities":[...],"topicTags":[...],"cardKind":"atomic"}]}`.
  static List<DistilledCardDraft> parseDistilledCardDrafts(String rawOutput) {
    final jsonText = _unwrapJsonBlock(rawOutput);
    if (jsonText.isEmpty) return const <DistilledCardDraft>[];

    Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } catch (_) {
      return const <DistilledCardDraft>[];
    }

    final rawItems = <Map<String, Object?>>[];
    if (decoded is Map<Object?, Object?>) {
      final cardsField = decoded['cards'];
      if (cardsField is List<Object?>) {
        for (final item in cardsField) {
          if (item is Map<Object?, Object?>) {
            rawItems.add(item.cast<String, Object?>());
          }
        }
      }
    } else if (decoded is List<Object?>) {
      for (final item in decoded) {
        if (item is Map<Object?, Object?>) {
          rawItems.add(item.cast<String, Object?>());
        }
      }
    }

    final out = <DistilledCardDraft>[];
    for (final item in rawItems) {
      final rawTitle = item['title'];
      final rawSummary = item['summary'];
      if (rawTitle is! String || rawSummary is! String) continue;
      final title = rawTitle.trim();
      final summary = rawSummary.trim();
      if (title.isEmpty || summary.isEmpty) continue;
      final rawKind = item['cardKind'];
      final kindRaw = rawKind is String ? rawKind : null;
      final rawEntities = item['entities'];
      final entities = rawEntities is List<Object?>
          ? rawEntities
                .whereType<String>()
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty)
                .toList(growable: false)
          : const <String>[];
      final rawTags = item['topicTags'];
      final tags = rawTags is List<Object?>
          ? rawTags
                .whereType<String>()
                .map((t) => t.trim())
                .where((t) => t.isNotEmpty)
                .toList(growable: false)
          : const <String>[];
      final rawScope = item['scope'];
      final scope = rawScope is String ? rawScope.trim() : null;
      out.add(
        DistilledCardDraft(
          title: title,
          summary: summary,
          entities: entities,
          topicTags: tags,
          kind: KnowledgeCardKind.fromWire(kindRaw),
          scope: (scope == null || scope.isEmpty) ? null : scope,
        ),
      );
    }
    return List<DistilledCardDraft>.unmodifiable(out);
  }

  static String _unwrapJsonBlock(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final fenceMatch = RegExp(
      r'```(?:json)?\s*([\s\S]*?)```',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (fenceMatch != null) {
      return fenceMatch.group(1)!.trim();
    }
    return trimmed;
  }

  static String _buildDistillationPrompt({
    required StageAFunnelPackage funnel,
    required String? focusHint,
    required List<String> existingTags,
  }) {
    final buf = StringBuffer()
      ..writeln(
        'Distill durable technical conclusions, decisions, or verified root causes from this session into JSON.',
      )
      ..writeln(
        'Preserve exact technical symbols, error codes, flags, and file paths verbatim inside "entities".',
      )
      ..writeln(
        'Return strictly valid JSON: {"cards":[{"title":"...","summary":"...","entities":["..."],"topicTags":["..."],"cardKind":"atomic"}]}',
      );
    if (focusHint != null && focusHint.trim().isNotEmpty) {
      buf.writeln('Focus hint: ${focusHint.trim()}');
    }
    if (existingTags.isNotEmpty) {
      buf.writeln(
        'Reuse canonical tags when possible: ${existingTags.join(', ')}',
      );
    }
    if (funnel.promptContext.isNotEmpty) {
      buf
        ..writeln()
        ..writeln(funnel.promptContext);
    }
    return buf.toString().trim();
  }

  static String _capString(String raw, int maxLen) {
    final trimmed = raw.trim();
    if (trimmed.length <= maxLen) return trimmed;
    return trimmed.substring(0, maxLen);
  }
}
