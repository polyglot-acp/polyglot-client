import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../agents/agent_profile.dart';
import '../agents/agent_registry.dart';
import '../infra/log_buffer.dart';
import '../infra/polyglot_browser_mcp_server.dart';
import '../infra/polyglot_cu_mcp_server.dart';
import '../infra/polyglot_local_api_server.dart';
import '../infra/polyglot_plan_mcp_server.dart';
import '../infra/process_runner.dart';
import 'agent_state_event.dart';
import 'hooks/hook_models.dart';
import 'hooks/recent_session_digest_hook.dart';
import 'hooks/session_hook_pipeline.dart';
import 'polyglot_db.dart';
import 'session_controller.dart';
import 'session_ports.dart';
import 'skill_models.dart';
import 'transcript_models.dart';

/// Manages live and cold-restored [SessionController] instances across workspaces.
///
/// Origin: ADR 0003 / ADR 0010 (Phase 2b) — extracted from `session_controller.dart`
/// so multi-session lifecycle, search, and idle memory reaping live in their
/// own cohesive module.
final class SessionManager extends ChangeNotifier {
  SessionManager({
    required this.processRunner,
    required this.eventBus,
    this.logBuffer,
    this.database,
    this.agentRegistry,
    this.planMcpServer,
    this.browserMcpServer,
    this.shouldAttachBrowserMcp,
    this.extraBrowserMcpConfigs,
    this.computerUseMcpServer,
    this.shouldAttachComputerUseMcp,
    this.localApiServer,
    this.shouldAttachLocalApiMcp,
    this.shouldEnableAutonomousBranching,
    SessionHookPipeline? hookPipeline,
    this.executableOverrideFor,
    this.shouldPersistQueue,
    this.defaultSkillsRegistry,
    this.shellAssistant,
    this.acpdEngineBridge,
    this.idleDisconnectTimeout = defaultIdleDisconnectTimeout,
    this.idleReapCheckInterval = defaultIdleReapCheckInterval,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now,
       hookPipeline =
           hookPipeline ??
           _buildDefaultHookPipeline(
             database: database,
             agentRegistry: agentRegistry,
           );

  static SessionHookPipeline _buildDefaultHookPipeline({
    required PolyglotDatabase? database,
    required AgentRegistry? agentRegistry,
  }) {
    final runners = <LifecycleHookRunner>[];
    if (database != null) {
      runners.add(
        RecentSessionDigestHookPlugin.fromDatabase(
          database,
          isEnabled: () =>
              agentRegistry
                  ?.settingsService
                  .settings
                  .enableRecentSessionDigestHook ??
              true,
        ),
      );
    }
    return SessionHookPipeline(runners: runners);
  }

  /// Default idle duration before disconnecting a background local session.
  static const Duration defaultIdleDisconnectTimeout = Duration(minutes: 15);

  /// Default cadence for checking background idle sessions when `>= 2` are live.
  static const Duration defaultIdleReapCheckInterval = Duration(minutes: 1);

  final ProcessRunner processRunner;
  final AgentStateEventBus eventBus;
  final LogBuffer? logBuffer;
  final PolyglotDatabase? database;
  final AgentRegistry? agentRegistry;
  final PolyglotPlanMcpServer? planMcpServer;
  final PolyglotBrowserMcpServer? browserMcpServer;
  final bool Function()? shouldAttachBrowserMcp;
  final Future<List<Map<String, Object?>>> Function()? extraBrowserMcpConfigs;
  final PolyglotComputerUseMcpServer? computerUseMcpServer;
  final bool Function()? shouldAttachComputerUseMcp;
  final PolyglotLocalApiServer? localApiServer;
  final bool Function()? shouldAttachLocalApiMcp;
  final bool Function()? shouldEnableAutonomousBranching;

  /// Shared Host-side lifecycle hook pipeline injected into managed sessions
  /// (`ADR 0008`).
  final SessionHookPipeline hookPipeline;
  final String? Function(String agentId)? executableOverrideFor;
  final bool Function()? shouldPersistQueue;
  final SkillCatalogPort? defaultSkillsRegistry;
  final ShellAssistantPort? shellAssistant;
  final AcpdSessionBridgePort? acpdEngineBridge;

  /// Background non-active sessions idle longer than this duration have their
  /// child ACP process disconnected (and Rust RAM evicted) to reclaim 150–400 MB
  /// per idle background session while preserving instant Tier-1 resume.
  /// Set to [Duration.zero] to disable automatic idle reaping.
  final Duration idleDisconnectTimeout;
  final Duration idleReapCheckInterval;
  final DateTime Function() _clock;
  Timer? _idleReapTimer;

  final List<SessionController> _sessions = <SessionController>[];
  final List<VoidCallback> _metadataListeners = <VoidCallback>[];
  String? _activeSessionId;
  int _sessionCounter = 0;

  /// Registers a callback invoked strictly on discrete session metadata changes
  /// (model/effort/mode/pin/title) without firing on streaming text deltas.
  void addMetadataListener(VoidCallback listener) {
    if (!_metadataListeners.contains(listener)) {
      _metadataListeners.add(listener);
    }
  }

  /// Unregisters a previously added metadata listener.
  void removeMetadataListener(VoidCallback listener) {
    _metadataListeners.remove(listener);
  }

  void _notifyMetadataListeners() {
    if (_metadataListeners.isEmpty) return;
    for (final listener in List<VoidCallback>.of(_metadataListeners)) {
      listener();
    }
  }

  /// All open and cold-restored sessions (pinned first, newest first).
  List<SessionController> get sessions =>
      List<SessionController>.unmodifiable(_sessions);

  /// Currently selected session ID, or `null` in empty state.
  String? get activeSessionId => _activeSessionId;

  /// Currently active [SessionController], if any.
  SessionController? get activeSession {
    final id = _activeSessionId;
    if (id == null) return null;
    for (final session in _sessions) {
      if (session.state.id == id) return session;
    }
    return null;
  }

  /// Restores persisted sessions from SQLite into cold controllers (0% idle CPU).
  ///
  /// When [lazyLoadEntries] is `true`, only lightweight session headers are
  /// loaded at startup (skipping JSON decoding of historical transcripts until
  /// a session is opened via [selectSession] or [SessionController.connect]).
  void restoreFromDatabase({
    String? Function(String agentId)? executableOverrideFor,
    ValueChanged<PermissionRequest>? onPermissionRequested,
    bool lazyLoadEntries = false,
  }) {
    final db = database;
    if (db == null) return;
    final snapshots = lazyLoadEntries
        ? db.loadSessionHeaders()
        : db.loadAllSessions();
    if (snapshots.isEmpty) return;

    for (final snap in snapshots) {
      if (_sessions.any((s) => s.state.id == snap.id)) continue;
      final profile =
          agentRegistry?.adapterById(snap.agentProfileId)?.profile ??
          switch (snap.agentProfileId) {
            'codex' => AgentPresets.codex(),
            'grok' => AgentPresets.grok(),
            _ => AgentPresets.agy(),
          };
      final controller = SessionController.restored(
        snapshot: snap,
        profile: profile,
        eventBus: eventBus,
        acpdEngine: acpdEngineBridge,
        executableOverride: executableOverrideFor?.call(profile.id),
        onPermissionRequested: onPermissionRequested,
        onLiveCapabilities: agentRegistry?.recordLiveCapabilities,
        onMetadataChanged: _notifyMetadataListeners,
        database: db,
        planMcpServer: planMcpServer,
        browserMcpServer: browserMcpServer,
        shouldAttachBrowserMcp: shouldAttachBrowserMcp,
        extraBrowserMcpConfigs: extraBrowserMcpConfigs,
        computerUseMcpServer: computerUseMcpServer,
        shouldAttachComputerUseMcp: shouldAttachComputerUseMcp,
        localApiServer: localApiServer,
        shouldAttachLocalApiMcp: shouldAttachLocalApiMcp,
        shouldEnableAutonomousBranching:
            shouldEnableAutonomousBranching ??
            () =>
                agentRegistry
                    ?.settingsService
                    .settings
                    .agentAutonomousBranchingEnabled ??
                true,
        hookPipeline: hookPipeline,
        agentRegistry: agentRegistry,
        executableOverrideFor:
            executableOverrideFor ??
            this.executableOverrideFor ??
            (String agentId) => agentRegistry?.settingsService.settings
                .executableOverrideFor(agentId),
        shouldPersistQueue: shouldPersistQueue,
        defaultSkillsRegistry: defaultSkillsRegistry,
        shellAssistant: shellAssistant,
        processRunner: processRunner,
        clock: _clock,
      );
      controller.addListener(_ensureIdleReapTimer);
      _sessions.add(controller);
    }
    _sortSessions();
    notifyListeners();
  }

  /// Creates and optionally selects a new session for [profile] in [workspacePath].
  SessionController createSession({
    required AgentProfile profile,
    required String workspacePath,
    String? executableOverride,
    bool autoCancelPermissions = false,
    String? preferredModelId,
    String? preferredThoughtLevel,
    String? preferredModeId,
    String? initialTitle,
    String? parentSessionId,
    bool select = true,
    ValueChanged<PermissionRequest>? onPermissionRequested,
  }) {
    final nowMs = _clock().millisecondsSinceEpoch;
    final id = 'session-$nowMs-${++_sessionCounter}';
    final cachedCaps = agentRegistry?.capabilitiesFor(profile.id);
    final controller = SessionController(
      id: id,
      profile: profile,
      workspacePath: workspacePath,
      eventBus: eventBus,
      acpdEngine: acpdEngineBridge,
      executableOverride: executableOverride,
      autoCancelPermissions: autoCancelPermissions,
      preferredModelId: preferredModelId,
      preferredThoughtLevel: preferredThoughtLevel,
      preferredModeId: preferredModeId,
      initialTitle: initialTitle,
      parentSessionId: parentSessionId,
      cachedCapabilities: cachedCaps,
      onPermissionRequested: onPermissionRequested,
      onLiveCapabilities: agentRegistry?.recordLiveCapabilities,
      onMetadataChanged: _notifyMetadataListeners,
      database: database,
      planMcpServer: planMcpServer,
      browserMcpServer: browserMcpServer,
      shouldAttachBrowserMcp: shouldAttachBrowserMcp,
      extraBrowserMcpConfigs: extraBrowserMcpConfigs,
      computerUseMcpServer: computerUseMcpServer,
      shouldAttachComputerUseMcp: shouldAttachComputerUseMcp,
      localApiServer: localApiServer,
      shouldAttachLocalApiMcp: shouldAttachLocalApiMcp,
      shouldEnableAutonomousBranching:
          shouldEnableAutonomousBranching ??
          () =>
              agentRegistry
                  ?.settingsService
                  .settings
                  .agentAutonomousBranchingEnabled ??
              true,
      hookPipeline: hookPipeline,
      agentRegistry: agentRegistry,
      executableOverrideFor:
          executableOverrideFor ??
          (String agentId) => agentRegistry?.settingsService.settings
              .executableOverrideFor(agentId),
      shouldPersistQueue: shouldPersistQueue,
      defaultSkillsRegistry: defaultSkillsRegistry,
      shellAssistant: shellAssistant,
      processRunner: processRunner,
      clock: _clock,
    );
    controller.addListener(_ensureIdleReapTimer);
    _sessions.insert(0, controller);
    _sortSessions();
    if (select) {
      _activeSessionId = id;
    }
    database?.saveSession(controller.state);
    _ensureIdleReapTimer();
    notifyListeners();
    return controller;
  }

  /// Spawns a linked cross-provider review session pre-seeded with summary and
  /// diffs from [source], targeting the chosen [reviewerProfile] + specific model.
  Future<SessionController> forkForReview({
    required SessionController source,
    required AgentProfile reviewerProfile,
    String? executableOverride,
    String? modelId,
    String? thoughtLevel,
    String? modeId,
    String? customPrompt,
    bool includeSummary = true,
    bool includeDiffs = true,
    bool includeTerminalOutput = false,
    ValueChanged<PermissionRequest>? onPermissionRequested,
  }) async {
    source.ensureEntriesLoaded();
    final srcState = source.state;
    final baseTitle = (srcState.title != null && srcState.title!.isNotEmpty)
        ? srcState.title!
        : 'Session';
    final reviewController = createSession(
      profile: reviewerProfile,
      workspacePath: srcState.workspacePath,
      executableOverride: executableOverride,
      preferredModelId: modelId,
      preferredThoughtLevel: thoughtLevel,
      preferredModeId: modeId,
      initialTitle: 'Review: $baseTitle',
      parentSessionId: srcState.id,
      onPermissionRequested: onPermissionRequested,
    );

    final handoff = srcState.buildHandoffContext(
      includeSummary: includeSummary,
      includeDiffs: includeDiffs,
      includeTerminalOutput: includeTerminalOutput,
    );
    final trimmedPrompt = customPrompt?.trim();
    final userVisiblePrompt =
        (trimmedPrompt != null && trimmedPrompt.isNotEmpty)
        ? trimmedPrompt
        : 'Review the work from "$baseTitle" for correctness, edge cases, regressions, and architectural clarity.';

    unawaited(
      reviewController.sendPrompt(
        userVisiblePrompt,
        systemPrefix: handoff.isNotEmpty
            ? '<polyglot_review_handoff>\n$handoff\n</polyglot_review_handoff>'
            : null,
      ),
    );
    return reviewController;
  }

  /// Searches across persisted and live in-memory sessions using SQLite FTS5
  /// (falling back to live in-memory substring matching when no DB is attached).
  List<TranscriptSearchHit> searchSessions(
    String rawQuery, {
    int limit = 30,
    String scope = 'mainline',
    String? branchId,
  }) {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) return const [];
    final normalizedScope = scope.trim().toLowerCase();
    final cleanBranchId = branchId?.trim();

    final hits = <TranscriptSearchHit>[];
    final seenSessionIds = <String>{};

    final db = database;
    if (db != null) {
      for (final hit in db.searchTranscripts(
        trimmed,
        limit: limit,
        scope: normalizedScope,
        branchId: cleanBranchId,
      )) {
        if (seenSessionIds.add(hit.sessionId)) {
          hits.add(hit);
        }
      }
    }

    final needle = trimmed.toLowerCase();
    for (final controller in _sessions) {
      final st = controller.state;
      if (seenSessionIds.contains(st.id)) continue;
      final title = st.displayTitle;
      if (normalizedScope != 'branch' && title.toLowerCase().contains(needle)) {
        seenSessionIds.add(st.id);
        hits.add(
          TranscriptSearchHit(
            sessionId: st.id,
            sessionTitle: title,
            workspacePath: st.workspacePath,
            activeAgentId: st.agentProfileId,
            entryKind: 'title',
            snippet: _highlightExcerpt(title, trimmed),
            updatedAtMs: (st.updatedAt ?? st.createdAt ?? _clock())
                .millisecondsSinceEpoch,
          ),
        );
        continue;
      }
      for (final entry in st.entries) {
        if (entry.detached) continue;
        if (normalizedScope == 'mainline' && entry.branchId != null) {
          continue;
        }
        if (normalizedScope == 'branch') {
          if (cleanBranchId != null && cleanBranchId.isNotEmpty) {
            if (entry.branchId != cleanBranchId) continue;
          } else if (entry.branchId == null) {
            continue;
          }
        }
        final (String? text, String kind) = switch (entry) {
          final UserPromptEntry u => (u.text, 'user'),
          final AssistantMessageEntry a => (a.text, 'assistant'),
          final CompactionEntry c => (
            '${c.summary?.trim() ?? ''} ${c.error?.trim() ?? ''}'.trim(),
            'compaction',
          ),
          _ => (null, ''),
        };
        if (text == null || text.isEmpty) continue;
        final idx = text.toLowerCase().indexOf(needle);
        if (idx >= 0) {
          seenSessionIds.add(st.id);
          hits.add(
            TranscriptSearchHit(
              sessionId: st.id,
              sessionTitle: title,
              workspacePath: st.workspacePath,
              activeAgentId: st.agentProfileId,
              entryId: entry.id,
              entryKind: kind,
              snippet: _highlightExcerpt(text, trimmed),
              updatedAtMs: (st.updatedAt ?? st.createdAt ?? _clock())
                  .millisecondsSinceEpoch,
            ),
          );
          break;
        }
      }
      if (hits.length >= limit) break;
    }

    return List<TranscriptSearchHit>.unmodifiable(hits);
  }

  static String _highlightExcerpt(String text, String query) {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final idx = flat.toLowerCase().indexOf(query.toLowerCase());
    if (idx < 0) return flat.length > 90 ? '${flat.substring(0, 90)}…' : flat;
    final start = (idx - 32).clamp(0, flat.length);
    final end = (idx + query.length + 52).clamp(0, flat.length);
    final prefix = start > 0 ? '…' : '';
    final suffix = end < flat.length ? '…' : '';
    final before = flat.substring(start, idx);
    final matched = flat.substring(
      idx,
      (idx + query.length).clamp(0, flat.length),
    );
    final after = flat.substring(
      (idx + query.length).clamp(0, flat.length),
      end,
    );
    return '$prefix$before$kSearchHighlightStart$matched$kSearchHighlightEnd$after$suffix';
  }

  /// Finds an open or cold-restored [SessionController] by [sessionId].
  SessionController? sessionById(String sessionId) {
    for (final session in _sessions) {
      if (session.state.id == sessionId) return session;
    }
    return null;
  }

  /// Toggles the pinned status of [sessionId] and re-sorts the sidebar list.
  void togglePinSession(String sessionId) {
    final session = sessionById(sessionId);
    if (session == null) return;
    setSessionPinned(sessionId, !session.state.pinned);
  }

  /// Explicitly sets the pinned status of [sessionId] and re-sorts the sidebar.
  bool setSessionPinned(String sessionId, bool pinned) {
    final session = sessionById(sessionId);
    if (session == null) return false;
    session.setPinned(pinned);
    _sortSessions();
    notifyListeners();
    return true;
  }

  /// Updates the display title of [sessionId].
  bool renameSession(String sessionId, String title) {
    final session = sessionById(sessionId);
    if (session == null) return false;
    session.rename(title);
    _sortSessions();
    notifyListeners();
    return true;
  }

  /// Moves [sessionId] to [workspacePath] (empty string makes it folderless).
  bool moveSessionToWorkspace(String sessionId, String workspacePath) {
    final session = sessionById(sessionId);
    if (session == null) return false;
    session.setWorkspacePath(workspacePath);
    _sortSessions();
    notifyListeners();
    return true;
  }

  /// Switches the active session by [sessionId].
  bool selectSession(String? sessionId) {
    if (sessionId != null && !_sessions.any((s) => s.state.id == sessionId)) {
      return false;
    }
    if (_activeSessionId == sessionId) return true;
    _activeSessionId = sessionId;
    final selected = activeSession;
    if (selected != null) {
      selected.touchActivity();
      selected.ensureEntriesLoaded(tailOnly: true);
      unawaited(selected.syncActiveCompactionPolicy());
      if (selected.state.touchedFiles.isNotEmpty ||
          selected.state.allDiffs.isNotEmpty) {
        unawaited(selected.refreshTouchedFileStatuses());
      }
    }
    _ensureIdleReapTimer();
    notifyListeners();
    return true;
  }

  /// Broadcasts updated per-model compaction policies across all live local
  /// sessions so background tabs stay synchronized (`ADR 0009 v2`).
  void syncCompactionPoliciesForAllSessions() {
    for (final session in List<SessionController>.of(_sessions)) {
      unawaited(session.syncActiveCompactionPolicy());
    }
  }

  /// Broadcasts updated opt-in protocol `hookSubscriptions` across all live
  /// local sessions whenever `hooks.json` or workspace trust changes
  /// (`ADR 0008 M3`).
  void syncHookSubscriptionsForAllSessions() {
    for (final session in List<SessionController>.of(_sessions)) {
      unawaited(session.syncHookSubscriptions());
    }
  }

  /// Disconnects non-active background sessions that have remained idle longer
  /// than [idleDisconnectTimeout], reclaiming child ACP process RAM while
  /// keeping transcript history and provider affinities intact for Tier-1 resume.
  Future<int> reapIdleBackgroundSessions() async {
    if (idleDisconnectTimeout <= Duration.zero) return 0;
    final now = _clock();
    var reaped = 0;
    for (final session in List<SessionController>.of(_sessions)) {
      if (session.state.id == _activeSessionId) continue;
      if (!session.isEligibleForIdleReap) continue;
      if (now.difference(session.lastActivityAt) < idleDisconnectTimeout) {
        continue;
      }
      if (await session.disconnectIdleForMemory()) {
        reaped += 1;
      }
    }
    _ensureIdleReapTimer();
    return reaped;
  }

  void _ensureIdleReapTimer() {
    if (idleDisconnectTimeout <= Duration.zero ||
        idleReapCheckInterval <= Duration.zero) {
      _idleReapTimer?.cancel();
      _idleReapTimer = null;
      return;
    }
    var connectedCount = 0;
    for (final session in _sessions) {
      if (session.isConnectedLocally) {
        connectedCount += 1;
        if (connectedCount >= 2) break;
      }
    }
    if (connectedCount >= 2) {
      _idleReapTimer ??= Timer.periodic(
        idleReapCheckInterval,
        (_) => unawaited(reapIdleBackgroundSessions()),
      );
    } else if (_idleReapTimer != null) {
      _idleReapTimer!.cancel();
      _idleReapTimer = null;
    }
  }

  /// Closes and removes a session by [sessionId] (optionally deleting from SQLite).
  Future<void> closeSession(
    String sessionId, {
    bool deleteFromHistory = true,
  }) async {
    final index = _sessions.indexWhere((s) => s.state.id == sessionId);
    if (index < 0) return;
    final removed = _sessions.removeAt(index);
    removed.removeListener(_ensureIdleReapTimer);
    unawaited(
      hookPipeline.runSessionEnd(
        SessionEndHookContext(
          sessionId: removed.state.id,
          agentId: removed.profile.id,
          workspacePath: removed.state.workspacePath,
        ),
      ),
    );
    if (_activeSessionId == sessionId) {
      _activeSessionId = _sessions.isNotEmpty ? _sessions.first.state.id : null;
    }
    if (deleteFromHistory) {
      database?.deleteSession(sessionId);
      if (acpdEngineBridge != null && acpdEngineBridge!.isAvailable) {
        acpdEngineBridge!.deleteSession(sessionId);
      }
    }
    _ensureIdleReapTimer();
    notifyListeners();
    await removed.close();
  }

  /// Closes all open child agent processes cleanly on shutdown (preserving SQLite history).
  Future<void> closeAll() async {
    _idleReapTimer?.cancel();
    _idleReapTimer = null;
    final toClose = List<SessionController>.of(_sessions);
    _sessions.clear();
    _activeSessionId = null;
    notifyListeners();
    for (final session in toClose) {
      session.removeListener(_ensureIdleReapTimer);
      await session.close();
    }
  }

  void _sortSessions() {
    _sessions.sort((a, b) {
      final pinCmp = (b.state.pinned ? 1 : 0) - (a.state.pinned ? 1 : 0);
      if (pinCmp != 0) return pinCmp;
      final aMs = a.state.updatedAt?.millisecondsSinceEpoch ?? 0;
      final bMs = b.state.updatedAt?.millisecondsSinceEpoch ?? 0;
      return bMs.compareTo(aMs);
    });
  }

  @override
  void dispose() {
    unawaited(closeAll());
    super.dispose();
  }
}
