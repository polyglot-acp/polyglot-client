import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../infra/host_memory_governance.dart';
import 'knowledge_distillation_service.dart';
import 'knowledge_kb_operations.dart';
import 'knowledge_sqlite_store.dart';

export 'knowledge_kb_operations.dart' show KnowledgeConsolidationOutcome;

/// Structured outcome returned by [KnowledgeService.runCompaction].
final class KnowledgeCompactionOutcome {
  const KnowledgeCompactionOutcome({
    required this.report,
    required this.dryRun,
    this.commitResult,
    this.patchId,
  });

  final CompactionEvalReport report;
  final bool dryRun;
  final KnowledgeCommitResult? commitResult;
  final String? patchId;

  bool get applied =>
      !dryRun && commitResult != null && commitResult!.ok && !commitResult!.duplicate;
}

/// Desktop Primary Knowledge Authority coordinating [KnowledgeSqliteStore],
/// [KnowledgeEngine], [CompactionPlanner], and [ContextRadarBuilder] (`ADR 0016`).
///
/// Architectural guarantees:
/// - Single linear `rev` authority serving inbound Hub C2C WS frames
///   (`knowledge.snapshot.req`, `knowledge.patches.req`,
///   `knowledge.patch.commit.req`) and emitting `knowledge.changed` whenever
///   `rev` advances.
/// - Zero background polling or periodic timers: batch taxonomy compaction
///   defaults to explicit on-demand invocation (`autoCompactEnabled = false`),
///   with optional opt-in milestone triggers when `autoCompactEnabled = true`.
/// - Participates in `ADR 0015` [HostMemoryParticipant] diagnostics and
///   releases its owned [KnowledgeSqliteStore] cleanly on [dispose].
final class KnowledgeService extends ChangeNotifier
    implements HostMemoryParticipant, KnowledgeDistillationAuthorityPort {
  KnowledgeService({
    required KnowledgeStore store,
    this.ownsStore = true,
    KnowledgeClock? clock,
    this.planner = const CompactionPlanner(),
    this.radarBuilder = const ContextRadarBuilder(),
    this.kbConsolidator = const KbConsolidator(),
    this.groundingValidator = const GroundingValidator(),
    KnowledgeEmbeddingProvider? embeddingProvider,
    KnowledgeDistillationService? distillationService,
    String Function()? getLocalNodeId,
    void Function(HubEnvelope envelope)? sendHubEnvelope,
    bool Function()? isHubConnected,
    this.autoCompactEnabled = false,
    this.compactionSessionThreshold = defaultCompactionSessionThreshold,
    this.compactionTagThreshold = defaultCompactionTagThreshold,
    this.activeTagSoftThreshold = defaultActiveTagSoftThreshold,
    String? tenantBaseDir,
    String? tenantHubServerId,
    String? tenantUserId,
  }) : _store = store,
       _clock = clock ?? systemKnowledgeClockMs,
       _engine = KnowledgeEngine(
         store,
         clock: clock ?? systemKnowledgeClockMs,
         groundingValidator: groundingValidator,
       ),
       _tenantBaseDir = tenantBaseDir?.trim().isEmpty == true
           ? null
           : tenantBaseDir?.trim(),
       _tenantHubServerId =
           tenantHubServerId ??
           (store is KnowledgeSqliteStore ? store.hubServerId : 'local'),
       _tenantUserId =
           tenantUserId ?? (store is KnowledgeSqliteStore ? store.userId : '') {
    _embeddingProvider = embeddingProvider;
    _distillationService = distillationService;
    _getLocalNodeId = getLocalNodeId;
    _sendHubEnvelope = sendHubEnvelope;
    _isHubConnected = isHubConnected;
    _loadCompactionCountersFromStore();
  }

  /// Opens a persistent tenant-partitioned `polyglot_knowledge.db` and returns
  /// a ready-to-use Desktop Primary Knowledge Authority.
  factory KnowledgeService.openForTenant({
    required String baseDir,
    String hubServerId = 'local',
    String userId = '',
    String authorityNodeId = 'local-primary',
    KnowledgeClock? clock,
    String Function()? getLocalNodeId,
    void Function(HubEnvelope envelope)? sendHubEnvelope,
    bool Function()? isHubConnected,
    bool autoCompactEnabled = false,
  }) {
    final sqliteStore = KnowledgeSqliteStore.openForTenant(
      baseDir: baseDir,
      hubServerId: hubServerId,
      userId: userId,
      authorityNodeId: authorityNodeId,
    );
    return KnowledgeService(
      store: sqliteStore,
      ownsStore: true,
      clock: clock,
      getLocalNodeId: getLocalNodeId,
      sendHubEnvelope: sendHubEnvelope,
      isHubConnected: isHubConnected,
      autoCompactEnabled: autoCompactEnabled,
      tenantBaseDir: baseDir,
      tenantHubServerId: sqliteStore.hubServerId,
      tenantUserId: sqliteStore.userId,
    );
  }

  /// Derives a deterministic, non-reversible tenant account partition key so
  /// distinct accounts paired to the same Hub URL never share one
  /// `polyglot_knowledge.db` file and no raw credential ever enters a path.
  static String deriveTenantUserPartitionKey({
    String userId = '',
    String hubToken = '',
  }) {
    final explicitUser = userId.trim();
    if (explicitUser.isNotEmpty) return explicitUser;
    final token = hubToken.trim();
    if (token.isEmpty) return '';
    // Deterministic 64-bit dual-lane FNV-1a hex fingerprint (pure Dart, non-secret).
    final bytes = utf8.encode(token);
    var h1 = 0x811c9dc5;
    var h2 = 0x9e3779b9;
    for (final b in bytes) {
      h1 ^= b;
      h1 = (h1 * 0x01000193) & 0xffffffff;
      h2 ^= (b + 0x5a) & 0xff;
      h2 = (h2 * 0x01000193) & 0xffffffff;
    }
    return 'acct_${h1.toRadixString(16).padLeft(8, '0')}'
        '${h2.toRadixString(16).padLeft(8, '0')}';
  }

  /// Opt-in session milestone threshold used only when
  /// [autoCompactEnabled] is explicitly enabled.
  static const int defaultCompactionSessionThreshold = 15;

  /// Opt-in new canonical tag milestone threshold used only when
  /// [autoCompactEnabled] is explicitly enabled.
  static const int defaultCompactionTagThreshold = 10;

  /// Opt-in active canonical tag soft ceiling used only when
  /// [autoCompactEnabled] is explicitly enabled.
  static const int defaultActiveTagSoftThreshold = 48;

  /// Maximum patch gap served incrementally over `knowledge.patches.req` before
  /// requesting a full `knowledge.snapshot.req` catch-up (`ADR 0016 §5.2`).
  static const int maxDeltaPatchesPerCatchUp = 500;

  static final Random _idRandom = Random.secure();

  KnowledgeStore _store;
  final bool ownsStore;
  KnowledgeEngine _engine;
  final KnowledgeClock _clock;
  final CompactionPlanner planner;
  final ContextRadarBuilder radarBuilder;
  final KbConsolidator kbConsolidator;
  final GroundingValidator groundingValidator;

  KnowledgeEmbeddingProvider? _embeddingProvider;
  KnowledgeDistillationService? _distillationService;

  final String? _tenantBaseDir;
  String _tenantHubServerId;
  String _tenantUserId;
  int _storeGeneration = 0;

  Map<String, TagEntry>? _tagsByIdCache;
  int _tagsByIdCacheRev = -1;
  int _tagsByIdCacheGen = -1;

  @override
  KnowledgeStore get store => _store;
  KnowledgeEngine get engine => _engine;

  /// Optional Stage 2 semantic embedding provider (defaults to `null` for pure
  /// local-first FTS5 + verbatim `entities[]` + canonical tag retrieval).
  KnowledgeEmbeddingProvider? get embeddingProvider => _embeddingProvider;

  /// Attaches or clears the optional Stage 2 [KnowledgeEmbeddingProvider].
  void attachEmbeddingProvider(KnowledgeEmbeddingProvider? provider) {
    _embeddingProvider = provider;
  }

  /// Attaches or replaces the Stage 2 in-situ [KnowledgeDistillationService].
  void attachDistillationService(KnowledgeDistillationService? service) {
    _distillationService = service;
  }

  /// Current UTC epoch milliseconds from the service's deterministic clock.
  @override
  int nowMs() => _clock();

  /// Active Hub server partition key (`'local'` when unpaired).
  String get tenantHubServerId => _tenantHubServerId;

  /// Active tenant user partition key (`''` for unpaired local profile).
  String get tenantUserId => _tenantUserId;

  /// `rev`- and store-generation-memoized tag lookup table (`includePruned: true`)
  /// so UI builds do not re-query `kb_tags` on every rebuild.
  Map<String, TagEntry> get tagsById {
    _ensureAlive();
    final rev = _store.currentRev;
    if (_tagsByIdCache != null &&
        _tagsByIdCacheRev == rev &&
        _tagsByIdCacheGen == _storeGeneration) {
      return _tagsByIdCache!;
    }
    final built = Map<String, TagEntry>.unmodifiable(<String, TagEntry>{
      for (final t in _store.listTags(includePruned: true)) t.id: t,
    });
    _tagsByIdCache = built;
    _tagsByIdCacheRev = rev;
    _tagsByIdCacheGen = _storeGeneration;
    return built;
  }

  /// Rebinds the mounted `polyglot_knowledge.db` in-place when Hub server or
  /// account identity changes at runtime (`ADR 0016 §Storage §3.2`).
  ///
  /// Returns `true` if the backing store was rebound to a different partition.
  bool rebindTenant({
    required String hubServerId,
    String userId = '',
    String? authorityNodeId,
  }) {
    _ensureAlive();
    final nextHub = hubServerId.trim().isEmpty ? 'local' : hubServerId.trim();
    final nextUser = userId.trim();
    final nextAuth =
        (authorityNodeId != null && authorityNodeId.trim().isNotEmpty)
        ? authorityNodeId.trim()
        : this.authorityNodeId;

    final currentPartitionPath = KnowledgeSqliteStore.resolveTenantDatabasePath(
      baseDir: _tenantBaseDir ?? '',
      hubServerId: _tenantHubServerId,
      userId: _tenantUserId,
    );
    final targetPartitionPath = KnowledgeSqliteStore.resolveTenantDatabasePath(
      baseDir: _tenantBaseDir ?? '',
      hubServerId: nextHub,
      userId: nextUser,
    );

    final samePartition = currentPartitionPath == targetPartitionPath;
    if (samePartition) {
      if (_store is KnowledgeSqliteStore &&
          !(_store as KnowledgeSqliteStore).isClosed &&
          nextAuth.isNotEmpty) {
        (_store as KnowledgeSqliteStore).setAuthorityNodeId(nextAuth);
      }
      return false;
    }

    final KnowledgeSqliteStore nextStore = _tenantBaseDir != null
        ? KnowledgeSqliteStore.openForTenant(
            baseDir: _tenantBaseDir,
            hubServerId: nextHub,
            userId: nextUser,
            authorityNodeId: nextAuth,
          )
        : KnowledgeSqliteStore.inMemory(
            hubServerId: nextHub,
            userId: nextUser,
            authorityNodeId: nextAuth,
          );

    final oldStore = _store;
    _store = nextStore;
    _engine = KnowledgeEngine(
      nextStore,
      clock: _clock,
      groundingValidator: groundingValidator,
    );
    _tenantHubServerId = nextStore.hubServerId;
    _tenantUserId = nextStore.userId;
    _storeGeneration++;
    _tagsByIdCache = null;
    _lastAutoCompactionPatchId = null;
    _loadCompactionCountersFromStore();

    if (ownsStore && oldStore is KnowledgeSqliteStore) {
      oldStore.dispose();
    }
    _notifyIfAlive();
    return true;
  }

  void _loadCompactionCountersFromStore() {
    if (_store is KnowledgeSqliteStore &&
        !(_store as KnowledgeSqliteStore).isClosed) {
      final saved = (_store as KnowledgeSqliteStore).readCompactionCounters();
      _newlyTaggedSessionsSinceCompaction = saved.newlyTaggedSessions;
      _newTagsSinceCompaction = saved.newTags;
    } else {
      _newlyTaggedSessionsSinceCompaction = 0;
      _newTagsSinceCompaction = 0;
    }
  }

  String Function()? _getLocalNodeId;
  void Function(HubEnvelope envelope)? _sendHubEnvelope;
  bool Function()? _isHubConnected;

  final bool autoCompactEnabled;
  final int compactionSessionThreshold;
  final int compactionTagThreshold;
  final int activeTagSoftThreshold;

  int _newlyTaggedSessionsSinceCompaction = 0;
  int _newTagsSinceCompaction = 0;
  int _emittedChangedCount = 0;
  String? _lastAutoCompactionPatchId;
  bool _compactionInProgress = false;
  bool _disposed = false;

  /// Number of newly filed/tagged sessions accumulated since the last compaction.
  int get newlyTaggedSessionsSinceCompaction =>
      _newlyTaggedSessionsSinceCompaction;

  /// Number of newly introduced canonical tags accumulated since the last compaction.
  int get newTagsSinceCompaction => _newTagsSinceCompaction;

  /// Total `knowledge.changed` invalidations emitted by this authority.
  int get emittedChangedCount => _emittedChangedCount;

  /// Patch ID of the most recent counter-triggered `autoWithUndo` compaction.
  String? get lastAutoCompactionPatchId => _lastAutoCompactionPatchId;

  /// Current linear authoritative revision.
  @override
  int get currentRev => store.currentRev;

  /// Effective Primary Knowledge Authority node ID (prefers live Hub node ID
  /// once paired/registered, falling back to persisted `store.authorityNodeId`).
  @override
  String get authorityNodeId {
    final live = _getLocalNodeId?.call().trim() ?? '';
    if (live.isNotEmpty) {
      if (store is KnowledgeSqliteStore &&
          !(store as KnowledgeSqliteStore).isClosed &&
          live != store.authorityNodeId) {
        (store as KnowledgeSqliteStore).setAuthorityNodeId(live);
      }
      return live;
    }
    return store.authorityNodeId;
  }

  /// Attaches or replaces the Hub WS transport callbacks after Composition Root
  /// initialization.
  void attachHubRelayBridge({
    String Function()? getLocalNodeId,
    void Function(HubEnvelope envelope)? sendHubEnvelope,
    bool Function()? isHubConnected,
  }) {
    _getLocalNodeId = getLocalNodeId;
    _sendHubEnvelope = sendHubEnvelope;
    _isHubConnected = isHubConnected;
  }

  @override
  String get memoryParticipantId => 'knowledge';

  @override
  List<HostMemoryBudget> collectMemoryBudgets() {
    if (_disposed ||
        (_store is KnowledgeSqliteStore &&
            (_store as KnowledgeSqliteStore).isClosed)) {
      return const <HostMemoryBudget>[];
    }
    if (_store is KnowledgeSqliteStore) {
      final sqlite = _store as KnowledgeSqliteStore;
      return <HostMemoryBudget>[
        HostMemoryBudget(
          metric: 'activeFolders',
          current: sqlite.countActiveFolders(),
        ),
        HostMemoryBudget(
          metric: 'activeTags',
          current: sqlite.countActiveTags(),
        ),
        HostMemoryBudget(
          metric: 'sessionOverlays',
          current: sqlite.tableRowCount('kb_session_overlays'),
        ),
        HostMemoryBudget(
          metric: 'activeCards',
          current: sqlite.countActiveCards(),
        ),
        HostMemoryBudget(
          metric: 'outboxPending',
          current: sqlite.tableRowCount('kb_sync_outbox'),
        ),
      ];
    }
    return <HostMemoryBudget>[
      HostMemoryBudget(
        metric: 'activeFolders',
        current: _store.listFolders(includeArchived: false).length,
      ),
      HostMemoryBudget(
        metric: 'activeTags',
        current: _store.listTags(includePruned: false).length,
      ),
      HostMemoryBudget(
        metric: 'sessionOverlays',
        current: _store.listOverlays().length,
      ),
      HostMemoryBudget(
        metric: 'activeCards',
        current: _store.listCards(includeDeleted: false).length,
      ),
      HostMemoryBudget(
        metric: 'outboxPending',
        current: _store.peekOutbox().length,
      ),
    ];
  }

  /// Generates a collision-resistant identifier with [prefix].
  @override
  String generateId(String prefix) {
    final ts = _clock().toRadixString(36);
    final rand = _idRandom.nextInt(1 << 30).toRadixString(36).padLeft(6, '0');
    return '$prefix-$ts-$rand';
  }

  /// Commits [patch] through [KnowledgeEngine], emits `knowledge.changed` when
  /// `rev` advances, and evaluates counter-triggered `autoWithUndo` compaction
  /// for non-compaction mutations.
  @override
  KnowledgeCommitResult commitPatch(
    CurationPatch patch, {
    bool triggerAutoCompaction = true,
  }) {
    _ensureAlive();
    final activeTagsBefore = store.listTags(includePruned: false).length;
    final existingOverlayKeys = _countNewOverlayTargets(patch);

    final result = engine.commitPatch(patch);
    if (!result.ok || result.duplicate) {
      return result;
    }

    _emitKnowledgeChanged(result.rev);
    _notifyIfAlive();

    if (triggerAutoCompaction &&
        autoCompactEnabled &&
        !_compactionInProgress &&
        patch.revertsPatchId == null &&
        patch.reason != 'counter_triggered_compaction' &&
        patch.reason != 'on_demand_compaction') {
      final activeTagsAfter = store.listTags(includePruned: false).length;
      final addedTags = activeTagsAfter > activeTagsBefore
          ? activeTagsAfter - activeTagsBefore
          : 0;
      _newlyTaggedSessionsSinceCompaction += existingOverlayKeys;
      _newTagsSinceCompaction += addedTags;
      _persistCompactionCounters();

      final shouldCompact =
          activeTagsAfter > activeTagSoftThreshold ||
          planner.shouldTrigger(
            newSessionsSinceCompaction: _newlyTaggedSessionsSinceCompaction,
            newTagsSinceCompaction: _newTagsSinceCompaction,
            sessionThreshold: compactionSessionThreshold,
            tagThreshold: compactionTagThreshold,
          );
      if (shouldCompact) {
        _runAutoCompactionIfNeeded();
      }
    }

    return result;
  }

  /// Reverts a previously committed [targetPatchId] using its stored undo
  /// snapshot, advancing `rev` monotonically and emitting `knowledge.changed`.
  KnowledgeCommitResult undoPatch(
    String targetPatchId, {
    CurationActor actor = CurationActor.user,
    String? deviceId,
    String? clientOpId,
    String? newPatchId,
  }) {
    _ensureAlive();
    final result = engine.undoPatch(
      targetPatchId: targetPatchId,
      newPatchId: newPatchId ?? generateId('patch-undo'),
      clientOpId: clientOpId ?? generateId('op-undo'),
      deviceId: (deviceId != null && deviceId.trim().isNotEmpty)
          ? deviceId.trim()
          : authorityNodeId,
      actor: actor,
    );
    if (result.ok && !result.duplicate) {
      _emitKnowledgeChanged(result.rev);
      _notifyIfAlive();
    }
    return result;
  }

  /// Evaluates compaction proposals without mutating state (`dryRun`).
  CompactionEvalReport evaluateCompaction({
    List<TagAlias> proposedSynonymMerges = const <TagAlias>[],
  }) {
    _ensureAlive();
    return planner.evaluate(
      store,
      nowMs: _clock(),
      proposedSynonymMerges: proposedSynonymMerges,
    );
  }

  /// Runs compaction in either `dryRun` evaluation mode or `autoWithUndo` apply
  /// mode guarded by optimistic CAS (`expectedRev`).
  KnowledgeCompactionOutcome runCompaction({
    bool dryRun = false,
    int? expectedRev,
    List<TagAlias> proposedSynonymMerges = const <TagAlias>[],
    CurationActor actor = CurationActor.agent,
    String? deviceId,
    String reason = 'on_demand_compaction',
  }) {
    _ensureAlive();
    final now = _clock();
    final report = planner.evaluate(
      store,
      nowMs: now,
      proposedSynonymMerges: proposedSynonymMerges,
    );
    if (dryRun) {
      return KnowledgeCompactionOutcome(report: report, dryRun: true);
    }
    if (expectedRev != null && expectedRev != store.currentRev) {
      return KnowledgeCompactionOutcome(
        report: report,
        dryRun: false,
        commitResult: KnowledgeCommitResult(
          ok: false,
          rev: store.currentRev,
          conflictCode: KnowledgeConflictCode.compactionStale.wireName,
          error:
              'expectedRev $expectedRev does not match currentRev ${store.currentRev}',
        ),
      );
    }
    if (!report.hasChanges) {
      _resetCompactionCounters();
      return KnowledgeCompactionOutcome(
        report: report,
        dryRun: false,
        commitResult: KnowledgeCommitResult(
          ok: true,
          rev: store.currentRev,
          appliedOpCount: 0,
        ),
      );
    }

    final patchId = generateId('patch-compact');
    final patch = planner.buildCompactionPatch(
      report: report,
      patchId: patchId,
      clientOpId: generateId('op-compact'),
      deviceId: (deviceId != null && deviceId.trim().isNotEmpty)
          ? deviceId.trim()
          : authorityNodeId,
      createdAtMs: now,
      actor: actor,
      reason: reason,
    );

    _compactionInProgress = true;
    try {
      final result = commitPatch(patch, triggerAutoCompaction: false);
      if (result.ok && !result.duplicate) {
        _resetCompactionCounters();
      }
      return KnowledgeCompactionOutcome(
        report: report,
        dryRun: false,
        commitResult: result,
        patchId: patchId,
      );
    } finally {
      _compactionInProgress = false;
    }
  }

  /// Builds the compact `< 500` token taxonomy catalog for MCP & UI consumers.
  Map<String, Object?> buildCatalog({
    bool includeArchived = false,
    bool includePruned = false,
  }) {
    _ensureAlive();
    final folders = store.listFolders(includeArchived: includeArchived);
    final tags = store.listTags(includePruned: includePruned);
    final aliases = store.listAliases();
    final sortedTags = List<TagEntry>.of(tags)
      ..sort((a, b) {
        final usageCmp = b.usageCount.compareTo(a.usageCount);
        return usageCmp != 0
            ? usageCmp
            : a.canonicalName.compareTo(b.canonicalName);
      });
    return <String, Object?>{
      'ok': true,
      'authorityNodeId': authorityNodeId,
      'rev': store.currentRev,
      'folders': folders.map((f) => f.toJson()).toList(growable: false),
      'tags': sortedTags.map((t) => t.toJson()).toList(growable: false),
      'aliases': aliases.map((a) => a.toJson()).toList(growable: false),
      'stats': <String, Object?>{
        'activeFolders': store.listFolders(includeArchived: false).length,
        'activeTags': store.listTags(includePruned: false).length,
        'aliasCount': aliases.length,
        'activeFolderSoftCap': KnowledgeGuardrails.activeFolderSoftCap,
      },
    };
  }

  /// Queries session overlays filtered by logical folder, canonical tag/alias,
  /// retention tier, or `sinceMs`.
  List<SessionOverlay> listSessions({
    String? folderId,
    String? tagOrAlias,
    RetentionState? retention,
    int? sinceMs,
    int limit = 50,
  }) {
    _ensureAlive();
    return engine.queryOverlays(
      folderId: folderId,
      tagOrAlias: tagOrAlias,
      retention: retention,
      sinceMs: sinceMs,
      limit: limit.clamp(1, 200),
    );
  }

  /// Unified command builder for filing/tagging a session overlay used by both
  /// MCP handlers (`actor: agent`) and Desktop UI (`actor: user`).
  ({KnowledgeCommitResult result, String patchId, SessionOverlay? overlay})
  fileSession({
    required String sessionId,
    String? nodeId,
    bool updateFolder = false,
    String? folderId,
    List<Object?>? tags,
    List<Object?>? proposeNewTags,
    bool replaceTags = false,
    bool updateDigest = false,
    String? digestSummary,
    bool? userPinned,
    required CurationActor actor,
    required String reason,
  }) {
    _ensureAlive();
    final trimmedSessionId = sessionId.trim();
    final resolvedNodeId = (nodeId != null && nodeId.trim().isNotEmpty)
        ? nodeId.trim()
        : authorityNodeId;
    final anchor = SourceAnchor(
      nodeId: resolvedNodeId,
      sessionId: trimmedSessionId,
    );
    final opFields = <String, Object?>{
      'anchor': anchor.toJson(),
      if (updateFolder) 'folderId': folderId,
      'tags': ?tags,
      'proposeNewTags': ?proposeNewTags,
      if (replaceTags) 'replaceTags': true,
      if (updateDigest) 'digestSummary': digestSummary,
      'userPinned': ?userPinned,
    };

    final patchId = generateId('patch-file');
    final patch = CurationPatch(
      patchId: patchId,
      clientOpId: generateId('op-file'),
      baseRev: currentRev,
      actor: actor,
      deviceId: authorityNodeId,
      ops: <CurationOp>[CurationOp(op: 'file_session', fields: opFields)],
      reason: reason,
      createdAtMs: _clock(),
    );
    final result = commitPatch(patch);
    return (
      result: result,
      patchId: patchId,
      overlay: _store.getOverlay(anchor.sessionKey),
    );
  }

  /// Unified command builder for creating, updating, or archiving a
  /// [TopicFolder] used by both MCP handlers and Desktop UI.
  ({KnowledgeCommitResult result, String patchId, TopicFolder? folder})
  upsertFolder({
    String? folderId,
    String? name,
    bool updateIcon = false,
    Object? icon,
    bool updateColorToken = false,
    Object? colorToken,
    String? scope,
    String? retention,
    bool? autoFile,
    bool? radarEligible,
    bool? userPinned,
    List<Object?>? anchorTags,
    bool archive = false,
    required CurationActor actor,
    required String reason,
  }) {
    _ensureAlive();
    final resolvedFolderId = (folderId != null && folderId.trim().isNotEmpty)
        ? folderId.trim()
        : generateId('fld');
    final trimmedName = name?.trim() ?? '';

    final ops = <CurationOp>[];
    if (trimmedName.isNotEmpty || !archive) {
      ops.add(
        CurationOp(
          op: 'upsert_folder',
          fields: <String, Object?>{
            'folderId': resolvedFolderId,
            if (trimmedName.isNotEmpty) 'name': trimmedName,
            if (updateIcon) 'icon': icon,
            if (updateColorToken) 'colorToken': colorToken,
            'scope': ?scope,
            'retention': ?retention,
            'autoFile': ?autoFile,
            'radarEligible': ?radarEligible,
            'userPinned': ?userPinned,
            'anchorTags': ?anchorTags,
          },
        ),
      );
    }
    if (archive) {
      ops.add(
        CurationOp(
          op: 'archive_folder',
          fields: <String, Object?>{'folderId': resolvedFolderId},
        ),
      );
    }

    final patchId = generateId('patch-folder');
    final patch = CurationPatch(
      patchId: patchId,
      clientOpId: generateId('op-folder'),
      baseRev: currentRev,
      actor: actor,
      deviceId: authorityNodeId,
      ops: ops,
      reason: reason,
      createdAtMs: _clock(),
    );
    final result = commitPatch(patch);
    return (
      result: result,
      patchId: patchId,
      folder: _store.getFolder(resolvedFolderId),
    );
  }

  /// Looks up a [SessionOverlay] for [sessionId] (checking exact local
  /// `authorityNodeId` first, then empty-nodeId fallback, then indexed
  /// `session_id` lookup across any nodeId).
  @override
  SessionOverlay? findOverlayForSession(String sessionId, {String? nodeId}) {
    _ensureAlive();
    final trimmedSessionId = sessionId.trim();
    if (trimmedSessionId.isEmpty) return null;

    final preferredNodeId = (nodeId ?? authorityNodeId).trim();
    final exact = _store.getOverlay(
      SourceAnchor(nodeId: preferredNodeId, sessionId: trimmedSessionId)
          .sessionKey,
    );
    if (exact != null) return exact;

    if (preferredNodeId.isNotEmpty) {
      final unanchored = _store.getOverlay(
        SourceAnchor(nodeId: '', sessionId: trimmedSessionId).sessionKey,
      );
      if (unanchored != null) return unanchored;
    }

    return _store.getOverlayBySessionId(trimmedSessionId);
  }

  /// Builds a policy-scoped, `<= 1.5 KB` [ActiveContextRadar] for the given
  /// session context (`ADR 0016 §4`).
  ActiveContextRadar buildContextRadar({
    required String sessionId,
    String? nodeId,
    TopicFolder? activeFolderOverride,
    bool forceIsolatedIfUnfiled = false,
    int maxUtf8Bytes = KnowledgeGuardrails.maxRadarUtf8Bytes,
  }) {
    _ensureAlive();
    final overlay = findOverlayForSession(sessionId, nodeId: nodeId);
    TopicFolder? activeFolder = activeFolderOverride;
    final hasExplicitOverlayFolder =
        overlay != null && !isInboxFolderId(overlay.folderId);
    if (activeFolder == null && hasExplicitOverlayFolder) {
      activeFolder = store.getFolder(overlay.folderId!.trim());
      if (activeFolder == null) {
        // Fail closed when a session references an unknown/unresolvable folder.
        return ActiveContextRadar(
          rev: store.currentRev,
          isolated: true,
          promptText: '',
          utf8ByteLength: 0,
        );
      }
    }

    if (activeFolder == null && forceIsolatedIfUnfiled) {
      return ActiveContextRadar(
        rev: store.currentRev,
        isolated: true,
        promptText: '',
        utf8ByteLength: 0,
      );
    }

    final excludeKey =
        overlay?.anchor.sessionKey ??
        SourceAnchor(
          nodeId: (nodeId ?? authorityNodeId).trim(),
          sessionId: sessionId.trim(),
        ).sessionKey;

    return radarBuilder.build(
      store,
      activeFolder: activeFolder,
      excludeSessionKey: excludeKey,
      maxUtf8Bytes: maxUtf8Bytes,
    );
  }

  // ---------------------------------------------------------------------------
  // Stage 2 Headless Knowledge Base APIs (for MCP & Wave C2 UI)
  // ---------------------------------------------------------------------------

  /// Captures or updates an atomic [KnowledgeCard] or grounded Auto-MOC card
  /// atomically via [KnowledgeEngine] (`ADR 0016 Stage 2`).
  ///
  /// When crystallizing a non-pinned `atomic` card that matches an existing
  /// compatible active non-tombstoned MOC in the same folder & tag namespace,
  /// attaches the deterministic `belongs_to_moc` edge inside the same atomic
  /// [CurationPatch] so topic hubs update immediately and undo cleanly.
  ({KnowledgeCommitResult result, String patchId, KnowledgeCard? card})
  crystallizeCard({
    String? cardId,
    required String title,
    required String summary,
    List<String>? entities,
    List<String> topicTags = const <String>[],
    bool updateFolder = false,
    String? folderId,
    List<SourceAnchor>? anchors,
    String? scope,
    bool? userPinned,
    KnowledgeCardKind kind = KnowledgeCardKind.atomic,
    bool replaceTags = false,
    String? clientOpId,
    required CurationActor actor,
    required String reason,
  }) {
    _ensureAlive();
    final now = _clock();
    final resolvedCardId = (cardId != null && cardId.trim().isNotEmpty)
        ? cardId.trim()
        : generateId(kind == KnowledgeCardKind.moc ? 'moc' : 'card');
    final normalizedFolderId = KnowledgeKbOperations.normalizeWriteFolderId(
      folderId,
    );
    final existingCard = _store.getCard(resolvedCardId);
    final isLockedByUser = (existingCard?.userPinned ?? false) && !actor.isHuman;
    final effectiveFolderId = (!isLockedByUser && updateFolder)
        ? normalizedFolderId
        : existingCard?.folderId;
    final effectivePinned = actor.isHuman
        ? (userPinned ?? existingCard?.userPinned ?? false)
        : (existingCard?.userPinned ?? false);
    final effectiveScope = (scope != null && scope.trim().isNotEmpty)
        ? scope.trim()
        : (existingCard?.scope ?? defaultKnowledgeScope);
    final effectiveTags = (actor.isHuman && replaceTags)
        ? topicTags
        : <String>[...?existingCard?.topicTags, ...topicTags];

    final fields = <String, Object?>{
      'id': resolvedCardId,
      'kind': kind.wireValue,
      'title': title.trim(),
      'summary': summary.trim(),
      'entities': ?entities,
      'topicTags': topicTags,
      if (updateFolder) 'folderId': normalizedFolderId,
      if (anchors != null)
        'anchors': anchors.map((a) => a.toJson()).toList(growable: false),
      if (scope != null && scope.trim().isNotEmpty) 'scope': scope.trim(),
      'userPinned': ?userPinned,
      if (replaceTags) 'replaceTags': true,
    };

    final effectiveAnchors = <SourceAnchor>[
      ...?existingCard?.anchors,
      ...?anchors,
    ];
    final canUpsertAtomicCard =
        kind == KnowledgeCardKind.atomic &&
        title.trim().isNotEmpty &&
        effectiveAnchors.isNotEmpty &&
        !(existingCard != null && existingCard.isDeleted && !actor.isHuman) &&
        !(existingCard != null && existingCard.kind != kind && !actor.isHuman);

    final ops = <CurationOp>[CurationOp(op: 'upsert_card', fields: fields)];
    if (canUpsertAtomicCard && !effectivePinned) {
      final candidateCard = KnowledgeCard(
        id: resolvedCardId,
        folderId: effectiveFolderId,
        kind: KnowledgeCardKind.atomic,
        title: title.trim(),
        summary: summary.trim(),
        entities: entities ?? existingCard?.entities ?? const <String>[],
        topicTags: effectiveTags,
        anchors: effectiveAnchors,
        scope: effectiveScope,
        userPinned: false,
        createdAtMs: existingCard?.createdAtMs ?? now,
        updatedAtMs: now,
      );
      final compatibleMoc = kbConsolidator.findCompatibleExistingMoc(
        _store,
        candidateCard,
      );
      if (compatibleMoc != null) {
        ops.add(
          kbConsolidator.buildBelongsToMocEdgeOp(
            candidateCard,
            compatibleMoc.id,
            now,
          ),
        );
      }
    }

    final patchId = generateId('patch-card');
    final patch = CurationPatch(
      patchId: patchId,
      clientOpId: (clientOpId != null && clientOpId.trim().isNotEmpty)
          ? clientOpId.trim()
          : generateId('op-card'),
      baseRev: currentRev,
      actor: actor,
      deviceId: authorityNodeId,
      ops: ops,
      reason: reason,
      createdAtMs: now,
    );
    final result = commitPatch(patch);
    return (
      result: result,
      patchId: patchId,
      card: _store.getCard(resolvedCardId),
    );
  }

  /// Searches Knowledge Cards via local FTS5 + canonical tag alias folding
  /// while enforcing `FolderScope.isolated` boundaries (`ADR 0016 Stage 2`).
  List<KnowledgeCard> searchCards({
    String query = '',
    String? folderId,
    List<String>? tags,
    KnowledgeCardKind? kind,
    String? scope,
    bool includeArchived = false,
    String? callerFolderId,
    bool enforceCallerIsolation = false,
    int limit = 20,
  }) {
    _ensureAlive();
    return KnowledgeKbOperations.searchCards(
      store: _store,
      engine: _engine,
      query: query,
      folderId: folderId,
      tags: tags,
      kind: kind,
      scope: scope,
      includeArchived: includeArchived,
      callerFolderId: callerFolderId,
      enforceCallerIsolation: enforceCallerIsolation,
      limit: limit,
    );
  }

  /// Reads a single [KnowledgeCard] alongside its incident typed graph edges.
  ({KnowledgeCard card, List<KnowledgeEdge> edges, bool blockedByIsolation})?
  readCardWithGraph(
    String cardId, {
    bool includeEdges = true,
    bool includeDeletedEdges = false,
    String? callerFolderId,
    bool enforceCallerIsolation = false,
  }) {
    _ensureAlive();
    return KnowledgeKbOperations.readCardWithGraph(
      store: _store,
      cardId: cardId,
      includeEdges: includeEdges,
      includeDeletedEdges: includeDeletedEdges,
      callerFolderId: callerFolderId,
      enforceCallerIsolation: enforceCallerIsolation,
    );
  }

  /// Lists active [KnowledgeCard]s anchored to [sessionId] via the
  /// `kb_card_anchors` secondary index.
  List<KnowledgeCard> listCardsForSession(String sessionId, {String? nodeId}) {
    _ensureAlive();
    return _store.listCardsBySessionAnchor(sessionId, nodeId: nodeId);
  }

  /// Creates or reversibly soft-deletes a typed directional [KnowledgeEdge]
  /// between [fromCardId] and [toCardId] (`ADR 0016 Stage 2`).
  ({KnowledgeCommitResult result, String patchId, KnowledgeEdge? edge})
  linkEdge({
    required String fromCardId,
    required String toCardId,
    required KnowledgeEdgeKind edgeType,
    String? scope,
    String? reason,
    bool remove = false,
    String? clientOpId,
    required CurationActor actor,
  }) {
    _ensureAlive();
    final fromId = fromCardId.trim();
    final toId = toCardId.trim();

    final existingMatches = _store
        .listEdgesForCard(fromId, kind: edgeType, includeDeleted: true)
        .where((e) => e.fromId == fromId && e.toId == toId)
        .toList(growable: false);
    final activeMatch = existingMatches.where((e) => !e.isDeleted).firstOrNull;
    final anyMatch = activeMatch ?? existingMatches.firstOrNull;

    final patchId = generateId('patch-edge');
    final resolvedOpId = (clientOpId != null && clientOpId.trim().isNotEmpty)
        ? clientOpId.trim()
        : generateId('op-edge');

    if (remove) {
      if (activeMatch == null) {
        return (
          result: KnowledgeCommitResult(
            ok: false,
            rev: currentRev,
            conflictCode: KnowledgeConflictCode.edgeNotFound.wireName,
            error:
                'No active ${edgeType.wireValue} edge from "$fromId" to "$toId".',
          ),
          patchId: patchId,
          edge: null,
        );
      }
      final patch = CurationPatch(
        patchId: patchId,
        clientOpId: resolvedOpId,
        baseRev: currentRev,
        actor: actor,
        deviceId: authorityNodeId,
        ops: <CurationOp>[
          CurationOp(
            op: 'delete_edge',
            fields: <String, Object?>{'edgeId': activeMatch.id},
          ),
        ],
        reason: (reason != null && reason.trim().isNotEmpty)
            ? reason.trim()
            : 'stage2_unlink_edge',
        createdAtMs: _clock(),
      );
      final result = commitPatch(patch);
      return (
        result: result,
        patchId: patchId,
        edge: _store.getEdge(activeMatch.id),
      );
    }

    final edgeId = anyMatch?.id ?? 'edge-${edgeType.wireValue}-$fromId--$toId';
    final patch = CurationPatch(
      patchId: patchId,
      clientOpId: resolvedOpId,
      baseRev: currentRev,
      actor: actor,
      deviceId: authorityNodeId,
      ops: <CurationOp>[
        CurationOp(
          op: 'upsert_edge',
          fields: <String, Object?>{
            'id': edgeId,
            'fromId': fromId,
            'toId': toId,
            'kind': edgeType.wireValue,
            if (scope != null && scope.trim().isNotEmpty) 'scope': scope.trim(),
            'createdAtMs': _clock(),
          },
        ),
      ],
      reason: (reason != null && reason.trim().isNotEmpty)
          ? reason.trim()
          : 'stage2_link_edge',
      createdAtMs: _clock(),
    );
    final result = commitPatch(patch);
    return (result: result, patchId: patchId, edge: _store.getEdge(edgeId));
  }

  /// Builds an $O(1)$ Stage A retrieval funnel (`<= 5` related cards + `<= 3`
  /// candidate MOCs) with privacy-gated optional semantic embeddings.
  @override
  Future<StageAFunnelPackage> buildStageAFunnel({
    KnowledgeCard? targetCard,
    String? folderId,
    String? queryText,
    KnowledgeEmbeddingProvider? embeddingProvider,
    int maxRelatedCards = KnowledgeGuardrails.maxStageARelatedCards,
    int maxCandidateMocs = KnowledgeGuardrails.maxStageACandidateMocs,
  }) {
    _ensureAlive();
    return kbConsolidator.buildFunnel(
      _store,
      targetCard: targetCard,
      folderId: folderId,
      queryText: queryText,
      embeddingProvider: embeddingProvider ?? _embeddingProvider,
      maxRelatedCards: maxRelatedCards,
      maxCandidateMocs: maxCandidateMocs,
    );
  }

  /// Runs $O(1)$ two-stage KB consolidation & grounded Auto-MOC synthesis in
  /// `dryRun` or CAS-guarded reversible `apply` mode (`ADR 0016 Stage 2`).
  @override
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
  }) {
    _ensureAlive();
    final now = _clock();
    final boundedMax = (maxCandidates ?? 8).clamp(1, 25);
    final allowedAtomicIds =
        (candidateCardIds != null && candidateCardIds.isNotEmpty)
        ? candidateCardIds
              .map((id) => id.trim())
              .where((id) => id.isNotEmpty)
              .toSet()
        : null;
    final evalStore = (allowedAtomicIds != null || excludeIsolatedFolders)
        ? KnowledgeKbOperations.scopedCandidateView(
            _store,
            allowedAtomicIds: allowedAtomicIds,
            excludeIsolatedFolders: excludeIsolatedFolders,
          )
        : _store;
    final targetCard = (allowedAtomicIds != null && allowedAtomicIds.isNotEmpty)
        ? evalStore.getCard(allowedAtomicIds.first)
        : null;
    final funnel = kbConsolidator.buildLocalFunnel(
      evalStore,
      targetCard: targetCard,
      folderId: folderId,
      maxRelatedCards: boundedMax.clamp(
        0,
        KnowledgeGuardrails.maxStageARelatedCards,
      ),
      maxCandidateMocs: boundedMax.clamp(
        0,
        KnowledgeGuardrails.maxStageACandidateMocs,
      ),
    );

    final report = kbConsolidator.evaluate(
      evalStore,
      folderId: folderId,
      nowMs: now,
    );

    if (dryRun) {
      return KnowledgeConsolidationOutcome(
        report: report,
        dryRun: true,
        funnel: funnel,
      );
    }

    if (expectedRev != null && expectedRev != _store.currentRev) {
      return KnowledgeConsolidationOutcome(
        report: report,
        dryRun: false,
        funnel: funnel,
        commitResult: KnowledgeCommitResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: KnowledgeConflictCode.compactionStale.wireName,
          error:
              'expectedRev $expectedRev does not match currentRev ${_store.currentRev}',
        ),
      );
    }

    if (!report.hasChanges) {
      return KnowledgeConsolidationOutcome(
        report: report,
        dryRun: false,
        funnel: funnel,
        commitResult: KnowledgeCommitResult(
          ok: true,
          rev: _store.currentRev,
          appliedOpCount: 0,
        ),
      );
    }

    final patchId = generateId('patch-kb-consolidate');
    final patch = kbConsolidator.buildConsolidationPatch(
      report: report,
      patchId: patchId,
      clientOpId: (clientOpId != null && clientOpId.trim().isNotEmpty)
          ? clientOpId.trim()
          : generateId('op-kb-consolidate'),
      deviceId: (deviceId != null && deviceId.trim().isNotEmpty)
          ? deviceId.trim()
          : authorityNodeId,
      createdAtMs: now,
      actor: actor,
    );
    final commitResult = commitPatch(patch, triggerAutoCompaction: false);
    return KnowledgeConsolidationOutcome(
      report: report,
      dryRun: false,
      funnel: funnel,
      commitResult: commitResult,
      patchId: patchId,
    );
  }

  /// Headless entrypoint for in-situ session distillation (Path A native
  /// `session/fork` with Path B bounded excerpt fallback).
  Future<DistillationOutcome> distillSession(
    DistillationRequest request, {
    KnowledgeDistillationService? distillationService,
  }) {
    _ensureAlive();
    final active = distillationService ?? _distillationService;
    if (active == null) {
      throw StateError(
        'No KnowledgeDistillationService is attached to KnowledgeService.',
      );
    }
    return active.distillSession(request);
  }

  /// Handles inbound Hub C2C WS `knowledge.*` frames as the Primary Knowledge
  /// Authority, returning `true` if [env] was handled.
  bool handleHubEnvelope(HubEnvelope env) {
    if (_disposed) return false;
    switch (env.type) {
      case KnowledgeMessageType.snapshotReq:
        _handleSnapshotRequest(env);
        return true;
      case KnowledgeMessageType.patchesReq:
        _handlePatchesRequest(env);
        return true;
      case KnowledgeMessageType.patchCommitReq:
        _handlePatchCommitRequest(env);
        return true;
      default:
        return false;
    }
  }

  void _handleSnapshotRequest(HubEnvelope env) {
    final corr = env.correlationId ?? env.id;
    try {
      final includePruned = env.payload['includePruned'] == true;
      final includeArchived = env.payload['includeArchived'] == true;
      final snapshot = KnowledgeSnapshot(
        rev: _store.currentRev,
        authorityNodeId: authorityNodeId,
        folders: _store.listFolders(includeArchived: includeArchived),
        tags: _store.listTags(includePruned: includePruned),
        aliases: _store.listAliases(),
        overlays: _store.listOverlays(),
        cards: _store.listCards(includeDeleted: includeArchived),
        edges: _store.listEdges(includeDeleted: includeArchived),
        generatedAtMs: _clock(),
      );

      _sendResponse(
        HubEnvelope(
          type: KnowledgeMessageType.snapshotRes,
          nodeId: authorityNodeId,
          correlationId: corr,
          payload: <String, Object?>{
            'ok': true,
            'snapshot': snapshot.toJson(),
          },
        ),
      );
    } catch (error) {
      _sendResponse(
        HubEnvelope(
          type: KnowledgeMessageType.snapshotRes,
          nodeId: authorityNodeId,
          correlationId: corr,
          payload: <String, Object?>{
            'ok': false,
            'error': 'Failed to build knowledge snapshot: $error',
          },
        ),
      );
    }
  }

  void _handlePatchesRequest(HubEnvelope env) {
    final corr = env.correlationId ?? env.id;
    try {
      final rawAfterRev = env.payload['afterRev'];
      final afterRev = rawAfterRev is num ? rawAfterRev.toInt() : -1;
      final rawLimit = env.payload['limit'];
      final limit = (rawLimit is num ? rawLimit.toInt() : 200).clamp(
        1,
        maxDeltaPatchesPerCatchUp,
      );
      final current = _store.currentRev;

      var requiresSnapshot = false;
      List<CurationPatch> patches = const <CurationPatch>[];

      if (afterRev < 0 || afterRev > current) {
        requiresSnapshot = true;
      } else if (afterRev < current) {
        if ((current - afterRev) > maxDeltaPatchesPerCatchUp) {
          requiresSnapshot = true;
        } else {
          final fetched = _store.listPatchesAfter(afterRev, limit: limit);
          final containsUndoOrEmptyOps = fetched.any(
            (p) =>
                (p.revertsPatchId != null && p.revertsPatchId!.isNotEmpty) ||
                p.ops.isEmpty,
          );
          if (fetched.isEmpty ||
              (fetched.first.rev ?? 0) > afterRev + 1 ||
              containsUndoOrEmptyOps) {
            // Undo records have empty ops (violating knowledge-v1 ops.minItems=1)
            // and require full snapshot convergence on followers.
            requiresSnapshot = true;
          } else {
            patches = fetched;
          }
        }
      }

      _sendResponse(
        HubEnvelope(
          type: KnowledgeMessageType.patchesRes,
          nodeId: authorityNodeId,
          correlationId: corr,
          payload: <String, Object?>{
            'ok': true,
            'currentRev': current,
            'patches': patches.map((p) => p.toJson()).toList(growable: false),
            'requiresSnapshot': requiresSnapshot,
          },
        ),
      );
    } catch (error) {
      _sendResponse(
        HubEnvelope(
          type: KnowledgeMessageType.patchesRes,
          nodeId: authorityNodeId,
          correlationId: corr,
          payload: <String, Object?>{
            'ok': false,
            'currentRev': _store.currentRev,
            'patches': const <Object?>[],
            'requiresSnapshot': true,
            'error': 'Failed to fetch knowledge patches: $error',
          },
        ),
      );
    }
  }

  void _handlePatchCommitRequest(HubEnvelope env) {
    final corr = env.correlationId ?? env.id;
    final rawPatch = env.payload['patch'];
    KnowledgeCommitResult result;
    if (rawPatch is! Map<Object?, Object?>) {
      result = KnowledgeCommitResult(
        ok: false,
        rev: _store.currentRev,
        conflictCode: KnowledgeConflictCode.invalidPatch.wireName,
        error: 'knowledge.patch.commit.req requires a patch object.',
      );
    } else {
      try {
        final patch = CurationPatch.fromJson(rawPatch.cast<String, Object?>());
        result = commitPatch(patch);
      } catch (error) {
        result = KnowledgeCommitResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: KnowledgeConflictCode.invalidPatch.wireName,
          error: 'Invalid knowledge patch payload: $error',
        );
      }
    }

    _sendResponse(
      HubEnvelope(
        type: KnowledgeMessageType.patchCommitRes,
        nodeId: authorityNodeId,
        correlationId: corr,
        payload: result.toJson(),
      ),
    );
  }

  int _countNewOverlayTargets(CurationPatch patch) {
    var count = 0;
    for (final op in patch.ops) {
      if (op.op == 'file_session' || op.op == 'add_session_tags') {
        count++;
      }
    }
    return count;
  }

  void _runAutoCompactionIfNeeded() {
    final outcome = runCompaction(
      dryRun: false,
      expectedRev: store.currentRev,
      actor: CurationActor.agent,
      deviceId: authorityNodeId,
      reason: 'counter_triggered_compaction',
    );
    if (outcome.applied) {
      _lastAutoCompactionPatchId = outcome.patchId;
    }
  }

  void _resetCompactionCounters() {
    _newlyTaggedSessionsSinceCompaction = 0;
    _newTagsSinceCompaction = 0;
    _persistCompactionCounters();
  }

  void _persistCompactionCounters() {
    if (store is KnowledgeSqliteStore &&
        !(store as KnowledgeSqliteStore).isClosed) {
      (store as KnowledgeSqliteStore).writeCompactionCounters(
        CompactionCounters(
          newlyTaggedSessions: _newlyTaggedSessionsSinceCompaction,
          newTags: _newTagsSinceCompaction,
        ),
      );
    }
  }

  void _emitKnowledgeChanged(int rev) {
    final sender = _sendHubEnvelope;
    if (sender == null) return;
    if (_isHubConnected != null && !_isHubConnected!()) return;
    final authId = authorityNodeId;
    if (authId.isEmpty) return;
    _emittedChangedCount++;
    sender(
      HubEnvelope(
        type: KnowledgeMessageType.changed,
        nodeId: authId,
        payload: <String, Object?>{
          'authorityNodeId': authId,
          'rev': rev,
        },
      ),
    );
  }

  void _sendResponse(HubEnvelope envelope) {
    final sender = _sendHubEnvelope;
    if (sender == null) return;
    if (_isHubConnected != null && !_isHubConnected!()) return;
    sender(envelope);
  }

  void _ensureAlive() {
    if (_disposed) {
      throw StateError('KnowledgeService has already been disposed.');
    }
  }

  void _notifyIfAlive() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _sendHubEnvelope = null;
    _isHubConnected = null;
    _getLocalNodeId = null;
    _distillationService = null;
    if (ownsStore && store is KnowledgeSqliteStore) {
      (store as KnowledgeSqliteStore).dispose();
    }
    super.dispose();
  }
}
