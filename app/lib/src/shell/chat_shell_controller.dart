import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:yingzao_ui/models.dart';

import 'external_url_opener.dart';
import 'provider_catalog.dart';
import 'shell_preferences.dart';
import 'sidebar_projector.dart';

/// 16 ms (~60 fps) coalescing window for ephemeral `evt.live` deltas so
/// high-frequency token bursts do not flood widget rebuilds.
const Duration _kLiveCoalesceWindow = Duration(milliseconds: 16);

const String _kLocalNodeId = 'desktop-local';

/// Page size for sidebar session list pagination (`loadMoreSessions`).
const int _kSessionPageSize = 50;

/// Desktop shell controller owning `LedgerStore`, `LocalEngineClient`, and
/// incremental read-only projection into [ChatViewState].
final class ChatShellController extends ChangeNotifier {
  ChatShellController({
    required Directory dataDir,
    this.acpdExecutablePath,
  }) : _dataDir = dataDir,
       _providers = builtInProviders()
           .map(
             (p) => ProviderOptionView(
               id: p.id,
               displayName: p.displayName,
             ),
           )
           .toList(growable: false),
       _state = ChatViewState(
         providers: builtInProviders()
             .map(
               (p) => ProviderOptionView(
                 id: p.id,
                 displayName: p.displayName,
               ),
             )
             .toList(growable: false),
         workspacePath: resolveDefaultWorkspacePath(dataDir),
         workspaceShortName: workspaceShortName(
           resolveDefaultWorkspacePath(dataDir),
         ),
       );

  final Directory _dataDir;
  final String? acpdExecutablePath;
  final List<ProviderOptionView> _providers;
  final ShellPreferences _prefs = ShellPreferences();

  RandomAccessFile? _instanceLockFile;
  LedgerStore? _ledger;
  LocalEngineClient? _client;
  StreamSubscription<Envelope>? _liveSub;
  StreamSubscription<Envelope>? _factSub;
  StreamSubscription<Object>? _errSub;

  ChatViewState _state;
  ChatViewState get state => _state;

  String get activeDraftKey => _prefs.draftKeyFor(
    sessionId: _state.activeSessionId,
    workspacePath: _state.workspacePath,
  );

  int _sessionListLimit = _kSessionPageSize;

  // Incremental active-session projection cache (avoids O(n^2) full-history replay).
  String? _projectedSessionId;
  String? _projectedLedgerGen;
  String? _projectedProviderId;
  int _projectedLastSeq = 0;
  int _projectedEngineBootEpoch = 0;
  int _projectedMaxEngineSeq = 0;
  final Map<String, int> _projectedTurnStartMs = <String, int>{};
  final List<ChatBlockView> _projectedBlocks = <ChatBlockView>[];
  final Map<String, PendingHookView> _projectedOpenHooks =
      <String, PendingHookView>{};
  String? _projectedActiveExecId;

  // Ephemeral streaming tail & in-flight request tracking.
  final StringBuffer _liveBuffer = StringBuffer();
  Timer? _liveFlushTimer;
  String? _openedSessionId;
  String? _openingSessionId;
  String? _pendingOpenReqId;
  Completer<bool>? _openCompleter;
  String? _pendingPromptReqId;
  String? _pendingPromptSessionId;
  bool _sendInFlight = false;

  Future<void>? _shutdownFuture;
  bool _shuttingDown = false;
  bool _disposed = false;

  Future<void> initialize() async {
    if (_disposed ||
        _shuttingDown ||
        _ledger != null ||
        _instanceLockFile != null) {
      return;
    }

    // Acquire an OS-level exclusive lock on `dataDir` BEFORE opening SQLite or
    // running startup reconciliation so a second Desktop instance sharing the
    // same `YINGZAO_DATA_DIR` can never flip live sessions to `unknown` or spawn
    // a competing `yingzao-acpd` process.
    final lockError = _acquireInstanceLock();
    if (lockError != null) {
      _emit(
        _copyState(
          status: ChatSessionStatus.error,
          statusNotice: lockError,
        ),
      );
      return;
    }

    final dbPath = '${_dataDir.path}${Platform.pathSeparator}ledger.db';
    final LedgerStore ledger;
    try {
      ledger = LedgerStore.open(dbPath);
    } catch (e) {
      _releaseInstanceLock();
      _emit(
        _copyState(
          status: ChatSessionStatus.error,
          statusNotice: 'Failed to open ledger database at $dbPath: $e',
        ),
      );
      return;
    }
    _ledger = ledger;
    _prefs.load(ledger);
    final initialWorkspace = _prefs.recentWorkspaces.isNotEmpty &&
            Directory(_prefs.recentWorkspaces.first).existsSync()
        ? _prefs.recentWorkspaces.first
        : resolveDefaultWorkspacePath(_dataDir);
    _emit(
      _copyState(
        activeProviderId: _prefs.defaultProviderId,
        workspacePath: initialWorkspace,
        themeMode: _prefs.themeMode,
        sidebarWidth: _prefs.sidebarWidth,
        sidebarCollapsed: _prefs.sidebarCollapsed,
      ),
    );

    final acpdPath = acpdExecutablePath ?? resolveAcpdExecutablePath();
    if (acpdPath == null) {
      _refreshFromLedger(
        statusNotice:
            'yingzao-acpd binary not found. Set YINGZAO_ACPD_PATH or place '
            'yingzao-acpd.exe next to the app.',
      );
      return;
    }

    final client = LocalEngineClient(
      ledger: ledger,
      acpdExecutablePath: acpdPath,
      localAuthorityNodeId: _kLocalNodeId,
    );
    _client = client;

    _liveSub = client.liveEvents.listen(_onLiveEvent);
    _factSub = client.factEvents.listen(_onFactEvent);
    _errSub = client.errors.listen(_onEngineError);

    try {
      await client.start();
      if (_disposed || _shuttingDown) {
        await shutdown();
        return;
      }
      final sessions = ledger.listActiveSessions(limit: _sessionListLimit);
      final initialId = sessions.isNotEmpty ? sessions.first.sessionId : null;
      _refreshFromLedger(
        selectSessionId: initialId,
        engineConnected: true,
      );
    } catch (e) {
      if (_disposed || _shuttingDown) return;
      _refreshFromLedger(
        engineConnected: false,
        statusNotice: 'Failed to start yingzao-acpd: $e',
      );
    }
  }

  void setDraftProvider(String providerId) {
    if (_state.activeSessionId != null) return;
    _prefs.setDefaultProvider(_ledger, providerId);
    _emit(_copyState(activeProviderId: providerId));
  }

  void setDraftWorkspace(String path) {
    if (_state.activeSessionId != null) return;
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    _emit(_copyState(workspacePath: trimmed));
  }

  void toggleThemeMode() {
    final next = _prefs.themeMode == YingzaoThemeMode.dark
        ? YingzaoThemeMode.light
        : YingzaoThemeMode.dark;
    _prefs.setThemeMode(_ledger, next);
    _emit(_copyState(themeMode: next));
  }

  void toggleSidebarCollapsed() {
    final next = !_prefs.sidebarCollapsed;
    _prefs.setSidebarCollapsed(_ledger, next);
    _emit(_copyState(sidebarCollapsed: next));
  }

  void setSidebarWidth(double width, {bool persist = false}) {
    _prefs.setSidebarWidth(_ledger, width, persist: persist);
    if ((_state.sidebarWidth - _prefs.sidebarWidth).abs() > 0.2) {
      _emit(_copyState(sidebarWidth: _prefs.sidebarWidth));
    }
  }

  String readDraft(String key) => _prefs.readDraft(key);

  void saveDraft(String key, String text) {
    _prefs.saveDraft(_ledger, key, text);
  }

  void clearDraft(String key) {
    _prefs.clearDraft(_ledger, key);
  }

  double? readScrollOffset(String sessionId) => _prefs.readScrollOffset(sessionId);

  void saveScrollOffset(String sessionId, double offset) {
    _prefs.saveScrollOffset(sessionId, offset);
  }

  Future<void> openExternalUrl(Uri uri) async {
    final ok = await openExternalHttpUrl(uri);
    if (!ok && !_disposed && !_shuttingDown) {
      _emit(_copyState(statusNotice: 'Unable to open URL: $uri'));
    }
  }

  void loadMoreSessions() {
    if (!_state.hasMoreSessions || _shuttingDown) return;
    _sessionListLimit += _kSessionPageSize;
    _refreshFromLedger(
      statusNotice: _state.engineConnected ? null : _state.statusNotice,
    );
  }

  /// Explicitly transitions into a clean blank draft chat bound to
  /// [workspacePath] (inheriting the current workspace when omitted).
  ///
  /// No SQLite row is created until the user sends the first message (`S02`/`S05`).
  bool enterBlankDraft({String? workspacePath, String? providerId}) {
    if (_shuttingDown) return false;
    if (_isTurnOrHandshakeBusy) {
      _emit(
        _copyState(
          statusNotice: 'Stop or finish the active turn before starting a new chat.',
        ),
      );
      return false;
    }

    final resolvedPath = (workspacePath == null || workspacePath.trim().isEmpty)
        ? (_state.workspacePath.trim().isEmpty
              ? resolveDefaultWorkspacePath(_dataDir)
              : _state.workspacePath.trim())
        : workspacePath.trim();

    if (!Directory(resolvedPath).existsSync()) {
      _emit(
        _copyState(
          statusNotice: 'Workspace directory does not exist: $resolvedPath',
        ),
      );
      return false;
    }

    _prefs.recordRecentWorkspace(_ledger, resolvedPath);
    final resolvedProvider = providerId ?? _prefs.defaultProviderId;
    _clearLiveTail();
    _refreshFromLedger(
      clearActiveSession: true,
      blankWorkspacePath: resolvedPath,
      blankProviderId: resolvedProvider,
      statusNotice: _state.engineConnected ? null : _state.statusNotice,
    );
    return true;
  }

  /// Renames a local session via `LedgerStore.renameSession` without altering
  /// `last_active_ms` or ledger watermarks.
  bool renameSession(String sessionId, String newTitle) {
    final ledger = _ledger;
    if (ledger == null || _shuttingDown) return false;
    try {
      ledger.renameSession(
        sessionId: sessionId,
        localAuthorityNodeId: _kLocalNodeId,
        title: newTitle,
      );
      _refreshFromLedger(
        statusNotice: _state.engineConnected ? null : _state.statusNotice,
      );
      return true;
    } catch (e) {
      _emit(_copyState(statusNotice: 'Failed to rename session: $e'));
      return false;
    }
  }

  /// Soft-deletes a non-active local session via `LedgerStore.softDeleteSession`.
  ///
  /// Guards both the live controller busy window (`_isTurnOrHandshakeBusy`,
  /// covering handshake and pre-`turn.started` gap) and durable SQLite state.
  bool deleteSession(String sessionId) {
    final ledger = _ledger;
    if (ledger == null || _shuttingDown) return false;
    if (sessionId == _state.activeSessionId && _isTurnOrHandshakeBusy) {
      _emit(
        _copyState(
          statusNotice: 'Stop or finish the active turn before deleting this chat.',
        ),
      );
      return false;
    }

    final deletingActive = sessionId == _state.activeSessionId;
    try {
      ledger.softDeleteSession(
        sessionId: sessionId,
        localAuthorityNodeId: _kLocalNodeId,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (e) {
      _emit(_copyState(statusNotice: 'Failed to delete session: $e'));
      return false;
    }

    if (_openedSessionId == sessionId) {
      _openedSessionId = null;
    }
    _prefs.clearDraft(ledger, _prefs.draftKeyFor(sessionId: sessionId, workspacePath: ''));
    _prefs.removeScrollOffset(sessionId);

    if (deletingActive) {
      _clearLiveTail();
      final remaining = ledger.listActiveSessions(limit: 1);
      if (remaining.isNotEmpty) {
        _refreshFromLedger(
          selectSessionId: remaining.first.sessionId,
          statusNotice: _state.engineConnected ? null : _state.statusNotice,
        );
      } else {
        _refreshFromLedger(
          clearActiveSession: true,
          statusNotice: _state.engineConnected ? null : _state.statusNotice,
        );
      }
    } else {
      _refreshFromLedger(
        statusNotice: _state.engineConnected ? null : _state.statusNotice,
      );
    }
    return true;
  }

  bool get _isTurnOrHandshakeBusy =>
      _sendInFlight ||
      _openingSessionId != null ||
      _pendingPromptReqId != null ||
      _state.status == ChatSessionStatus.opening ||
      _state.status == ChatSessionStatus.running ||
      _state.status == ChatSessionStatus.awaitingHook;

  Future<void> createNewSession({
    required String providerId,
    required String workspacePath,
  }) async {
    final ledger = _ledger;
    if (ledger == null || _shuttingDown) return;
    if (_isTurnOrHandshakeBusy) {
      _emit(
        _copyState(
          statusNotice: 'Stop or finish the active turn before starting a new chat.',
        ),
      );
      return;
    }
    final trimmedPath = workspacePath.trim().isEmpty
        ? resolveDefaultWorkspacePath(_dataDir)
        : workspacePath.trim();
    if (!Directory(trimmedPath).existsSync()) {
      _emit(
        _copyState(
          statusNotice: 'Workspace directory does not exist: $trimmedPath',
        ),
      );
      return;
    }

    final ProviderLaunchConfig provider;
    try {
      provider = resolveProvider(providerId);
    } catch (e) {
      _emit(_copyState(statusNotice: '$e'));
      return;
    }

    final SessionRecord session;
    try {
      session = ledger.createSession(
        authorityNodeId: _kLocalNodeId,
        workspacePath: trimmedPath,
        title: '${provider.id} chat',
        providerId: provider.id,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (e) {
      _emit(_copyState(statusNotice: 'Failed to create session: $e'));
      return;
    }

    _clearLiveTail();
    _refreshFromLedger(selectSessionId: session.sessionId, statusNotice: null);
    await _ensureSessionOpen(session.sessionId);
  }

  Future<void> selectSession(String sessionId) async {
    if (_state.activeSessionId == sessionId) return;
    if (_isTurnOrHandshakeBusy) {
      _emit(
        _copyState(
          statusNotice: 'Stop or finish the active turn before switching chats.',
        ),
      );
      return;
    }
    _clearLiveTail();
    _refreshFromLedger(
      selectSessionId: sessionId,
      statusNotice: _state.engineConnected ? null : _state.statusNotice,
    );
  }

  /// Sends [rawText] to the active (or newly created) session.
  ///
  /// Uses `rawText.trim().isEmpty` only for emptiness validation while
  /// preserving leading indentation (`C02`) on actual dispatch.
  Future<bool> sendPrompt(String rawText) async {
    if (rawText.trim().isEmpty || _isTurnOrHandshakeBusy || _shuttingDown) {
      return false;
    }
    final text = rawText.replaceFirst(RegExp(r'[\r\n]+$'), '');

    final ledger = _ledger;
    final client = _client;
    if (ledger == null || client == null || !_state.engineConnected) {
      _emit(_copyState(statusNotice: 'Engine is not connected.'));
      return false;
    }

    // Reserve send ownership synchronously BEFORE the first `await`.
    _sendInFlight = true;
    try {
      var sessionId = _state.activeSessionId;
      if (sessionId == null) {
        final path = _state.workspacePath.trim().isEmpty
            ? resolveDefaultWorkspacePath(_dataDir)
            : _state.workspacePath.trim();
        if (!Directory(path).existsSync()) {
          _emit(_copyState(statusNotice: 'Workspace directory does not exist: $path'));
          return false;
        }
        final ProviderLaunchConfig provider;
        try {
          provider = resolveProvider(_state.activeProviderId);
        } catch (e) {
          _emit(_copyState(statusNotice: '$e'));
          return false;
        }
        final SessionRecord created;
        try {
          created = ledger.createSession(
            authorityNodeId: _kLocalNodeId,
            workspacePath: path,
            title: _titleFromPrompt(text),
            providerId: provider.id,
            nowMs: DateTime.now().millisecondsSinceEpoch,
          );
        } catch (e) {
          _emit(_copyState(statusNotice: 'Failed to create session: $e'));
          return false;
        }
        _prefs.recordRecentWorkspace(ledger, path);
        sessionId = created.sessionId;
        _refreshFromLedger(selectSessionId: sessionId, statusNotice: null);
      }

      final opened = await _ensureSessionOpen(sessionId);
      if (!opened || _disposed || _shuttingDown) return false;

      final reqId = generateUuidV4();
      _pendingPromptReqId = reqId;
      _pendingPromptSessionId = sessionId;
      try {
        await client.sendPrompt(
          sessionId: sessionId,
          text: text,
          reqId: reqId,
        );
        _refreshFromLedger(statusNotice: null);
        return true;
      } catch (e) {
        if (_pendingPromptReqId == reqId) {
          _pendingPromptReqId = null;
          _pendingPromptSessionId = null;
        }
        _emit(_copyState(statusNotice: 'Failed to send prompt: $e'));
        return false;
      }
    } finally {
      _sendInFlight = false;
    }
  }

  Future<void> resolveHook(PendingHookView hook, String optionId) async {
    final client = _client;
    final sessionId = _state.activeSessionId;
    if (client == null || sessionId == null || _shuttingDown) return;

    try {
      final res = await client.resolveHook(
        sessionId: sessionId,
        execId: hook.execId,
        hookId: hook.hookId,
        hookKind: HookKind.approval,
        response: <String, Object?>{
          'outcome': <String, Object?>{
            'outcome': 'selected',
            'optionId': optionId,
          },
        },
      );
      if (res.outcome == LedgerAppendOutcome.hookAlreadyHandled) {
        _refreshFromLedger();
      } else {
        _refreshFromLedger(statusNotice: null);
      }
    } catch (e) {
      _emit(_copyState(statusNotice: 'Approval failed: $e'));
    }
  }

  Future<void> cancelActiveTurn() async {
    final client = _client;
    final sessionId = _state.activeSessionId;
    final execId = _projectedActiveExecId;
    if (client == null || sessionId == null || execId == null || _shuttingDown) {
      return;
    }

    try {
      await client.cancelTurn(sessionId: sessionId, execId: execId);
    } catch (e) {
      _emit(_copyState(statusNotice: 'Cancel failed: $e'));
    }
  }

  /// Idempotent shutdown shared by window close (`onExitRequested`) and `dispose()`.
  Future<void> shutdown() {
    _shuttingDown = true;
    return _shutdownFuture ??= _shutdownInternal();
  }

  Future<void> _shutdownInternal() async {
    _clearLiveTail();
    _completePendingOpen(false);
    _pendingPromptReqId = null;
    _pendingPromptSessionId = null;
    await _liveSub?.cancel();
    await _factSub?.cancel();
    await _errSub?.cancel();
    _liveSub = null;
    _factSub = null;
    _errSub = null;
    final client = _client;
    _client = null;
    await client?.stop();
    final ledger = _ledger;
    _ledger = null;
    ledger?.close();
    _releaseInstanceLock();
  }

  String? _acquireInstanceLock() {
    if (_instanceLockFile != null) return null;
    final lockPath = '${_dataDir.path}${Platform.pathSeparator}yingzao.lock';
    final RandomAccessFile raf;
    try {
      _dataDir.createSync(recursive: true);
      // Open in append mode so opening never truncates the lock file before
      // `lockSync(FileLock.exclusive)` succeeds on POSIX/Windows.
      raf = File(lockPath).openSync(mode: FileMode.append);
    } on FileSystemException catch (e) {
      return 'Failed to open lock file at $lockPath: $e';
    }
    try {
      raf.lockSync(FileLock.exclusive);
      _instanceLockFile = raf;
      return null;
    } on FileSystemException catch (e) {
      try {
        raf.closeSync();
      } catch (_) {}
      return 'Another Polyglot Yingzao instance is already using ${_dataDir.path} ($e). '
          'Close the other window or set a separate YINGZAO_DATA_DIR.';
    }
  }

  void _releaseInstanceLock() {
    final raf = _instanceLockFile;
    _instanceLockFile = null;
    if (raf == null) return;
    try {
      raf.unlockSync();
    } catch (_) {}
    try {
      raf.closeSync();
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(shutdown());
    super.dispose();
  }

  Future<bool> _ensureSessionOpen(String sessionId) async {
    if (_openedSessionId == sessionId) return true;
    final ledger = _ledger;
    final client = _client;
    if (ledger == null || client == null || _shuttingDown) return false;

    if (_openingSessionId == sessionId && _openCompleter != null) {
      return _openCompleter!.future;
    }

    final session = ledger.getSession(sessionId);
    if (session == null) return false;

    final ProviderLaunchConfig provider;
    try {
      provider = resolveProvider(session.providerId);
    } catch (e) {
      _emit(_copyState(status: ChatSessionStatus.error, statusNotice: '$e'));
      return false;
    }

    final reqId = generateUuidV4();
    final completer = Completer<bool>();
    _openedSessionId = null;
    _openingSessionId = sessionId;
    _pendingOpenReqId = reqId;
    _openCompleter = completer;
    _emit(_copyState(status: ChatSessionStatus.opening, statusNotice: null));

    try {
      await client.openSession(
        sessionId: sessionId,
        command: provider.command,
        args: provider.args,
        cwd: session.workspacePath,
        useStoredResume: true,
        reqId: reqId,
      );
    } catch (e) {
      if (_pendingOpenReqId == reqId) {
        _completePendingOpen(false);
      }
      _emit(
        _copyState(
          status: ChatSessionStatus.error,
          statusNotice: 'Failed to open session: $e',
        ),
      );
      return false;
    }

    return completer.future;
  }

  void _completePendingOpen(bool ok) {
    final completer = _openCompleter;
    _openingSessionId = null;
    _pendingOpenReqId = null;
    _openCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(ok);
    }
  }

  void _clearLiveTail() {
    _liveFlushTimer?.cancel();
    _liveFlushTimer = null;
    _liveBuffer.clear();
  }

  void _onLiveEvent(Envelope env) {
    if (_disposed || _shuttingDown) return;
    if (env.header.sessionId != _state.activeSessionId) return;
    if (env.header.type != 'text.delta') return;

    // Guard against late `evt.live` frames arriving from the separate live
    // channel AFTER either `turn.ended` OR an earlier `text.final` (e.g.
    // `messageId=A` live deltas arriving after `messageId=A`'s `text.final`
    // has already advanced `_projectedMaxEngineSeq`).
    final activeExec = _projectedActiveExecId;
    if (activeExec == null || env.header.execId != activeExec) return;
    if (_state.status != ChatSessionStatus.running &&
        _state.status != ChatSessionStatus.awaitingHook) {
      return;
    }
    final liveEpoch = env.header.bootEpoch;
    final liveAnchorSeq = env.header.seq;
    if (liveEpoch == null ||
        liveAnchorSeq == null ||
        liveEpoch != _projectedEngineBootEpoch ||
        liveAnchorSeq != _projectedMaxEngineSeq) {
      return;
    }

    final delta = utf8.decode(env.body, allowMalformed: true);
    if (delta.isEmpty) return;
    _liveBuffer.write(delta);
    _liveFlushTimer ??= Timer(_kLiveCoalesceWindow, () {
      _liveFlushTimer = null;
      if (_disposed || _shuttingDown) return;
      if (_projectedActiveExecId != activeExec) return;
      _emit(_copyState(liveTailText: _liveBuffer.toString()));
    });
  }

  void _onFactEvent(Envelope env) {
    if (_disposed || _shuttingDown) return;
    final sid = env.header.sessionId;
    final kind = env.header.kind;
    final type = env.header.type;
    final reqId = env.header.reqId;

    if (kind == EnvelopeKind.evtFact && type == 'session.ready') {
      _openedSessionId = sid;
      if (_openingSessionId == sid &&
          (_pendingOpenReqId == null || reqId == _pendingOpenReqId)) {
        _completePendingOpen(true);
      }
    } else if (kind == EnvelopeKind.evtFact && type == 'session.open_failed') {
      if (_openedSessionId == sid) _openedSessionId = null;
      if (_openingSessionId == sid &&
          (_pendingOpenReqId == null || reqId == _pendingOpenReqId)) {
        _completePendingOpen(false);
      }
    } else if (kind == EnvelopeKind.evtFact && type == 'cmd.rejected') {
      if (_pendingOpenReqId != null && reqId == _pendingOpenReqId) {
        if (_openedSessionId == sid) _openedSessionId = null;
        _completePendingOpen(false);
      }
      if (_pendingPromptReqId != null && reqId == _pendingPromptReqId) {
        _pendingPromptReqId = null;
        _pendingPromptSessionId = null;
        // If ACPd rejected the prompt (e.g., idle child died -> "session is not
        // open"), invalidate `_openedSessionId` so the next user prompt re-opens
        // cleanly via `session/load` without replaying the rejected command.
        if (_openedSessionId == sid) {
          _openedSessionId = null;
        }
      }
    } else if (kind == EnvelopeKind.turnStarted) {
      if (_pendingPromptSessionId == sid &&
          (_pendingPromptReqId == null || reqId == _pendingPromptReqId)) {
        _pendingPromptReqId = null;
        _pendingPromptSessionId = null;
      }
    } else if (kind == EnvelopeKind.turnEnded &&
        env.header.terminal == TerminalStatus.unknown) {
      // Child ACP process died mid-turn; clear opened marker so next prompt auto-resumes.
      if (_openedSessionId == sid) _openedSessionId = null;
    }

    if (sid == _state.activeSessionId) {
      if ((kind == EnvelopeKind.evtFact && type == 'text.final') ||
          kind == EnvelopeKind.gap ||
          kind == EnvelopeKind.turnEnded) {
        _clearLiveTail();
      }
    }

    String? notice;
    if (kind == EnvelopeKind.evtFact &&
        (type == 'session.open_failed' || type == 'cmd.rejected')) {
      notice = _extractErrorText(env.body);
    }

    _refreshFromLedger(statusNotice: notice);
  }

  void _onEngineError(Object error) {
    if (_disposed || _shuttingDown) return;
    _openedSessionId = null;
    _completePendingOpen(false);
    _pendingPromptReqId = null;
    _pendingPromptSessionId = null;
    _clearLiveTail();
    _refreshFromLedger(
      engineConnected: false,
      statusNotice: 'Engine disconnected: $error',
    );
  }

  void _resetProjectionCache() {
    _projectedSessionId = null;
    _projectedLedgerGen = null;
    _projectedProviderId = null;
    _projectedLastSeq = 0;
    _projectedEngineBootEpoch = 0;
    _projectedMaxEngineSeq = 0;
    _projectedTurnStartMs.clear();
    _projectedBlocks.clear();
    _projectedOpenHooks.clear();
    _projectedActiveExecId = null;
  }

  void _syncIncrementalProjection(LedgerStore ledger, SessionRecord? session) {
    if (session == null) {
      _resetProjectionCache();
      return;
    }
    if (_projectedSessionId != session.sessionId ||
        _projectedLedgerGen != session.ledgerGen) {
      _resetProjectionCache();
      _projectedSessionId = session.sessionId;
      _projectedLedgerGen = session.ledgerGen;
      _projectedProviderId = session.providerId;
    }

    while (true) {
      final slice = ledger.readEvents(
        session.sessionId,
        afterLedgerSeq: _projectedLastSeq,
        limit: 500,
      );
      if (slice.ledgerGen != _projectedLedgerGen) {
        _resetProjectionCache();
        _projectedSessionId = session.sessionId;
        _projectedLedgerGen = slice.ledgerGen;
        continue;
      }
      if (slice.events.isEmpty) break;
      for (final ev in slice.events) {
        _applyProjectedEvent(ev);
        _projectedLastSeq = ev.ledgerSeq;
      }
      if (slice.events.length < 500) break;
    }
  }

  void _applyProjectedEvent(LedgerEventRecord ev) {
    if (ev.engineSeq > 0) {
      if (ev.bootEpoch > _projectedEngineBootEpoch) {
        _projectedEngineBootEpoch = ev.bootEpoch;
        _projectedMaxEngineSeq = ev.engineSeq;
      } else if (ev.bootEpoch == _projectedEngineBootEpoch &&
          ev.engineSeq > _projectedMaxEngineSeq) {
        _projectedMaxEngineSeq = ev.engineSeq;
      }
    }

    switch (ev.kind) {
      case EnvelopeKind.cmd:
        if (ev.type == 'prompt.send') {
          final text = _extractPromptText(ev.payload);
          if (text.isNotEmpty) {
            _projectedBlocks.add(
              ChatBlockView(
                id: 'ev_${ev.id}',
                role: ChatRole.user,
                text: text,
                timestampMs: ev.createdAtMs,
              ),
            );
          }
        } else if (ev.hookId != null) {
          // Once a hook.resolve command is committed in SQLite, stop offering
          // clickable buttons for that hook immediately.
          _projectedOpenHooks.remove(ev.hookId);
        }
      case EnvelopeKind.turnStarted:
        _projectedActiveExecId = ev.execId;
        if (ev.execId != null) {
          _projectedTurnStartMs[ev.execId!] = ev.createdAtMs;
        }
        // Wipe any unclosed hooks from an earlier crashed execution.
        _projectedOpenHooks.clear();
      case EnvelopeKind.turnEnded:
        _projectedActiveExecId = null;
        _projectedOpenHooks.clear();
      case EnvelopeKind.hookOpened:
        final hookId = ev.hookId;
        final execId = ev.execId;
        if (hookId != null && execId != null) {
          _projectedOpenHooks[hookId] = _parseHookPayload(
            hookId,
            execId,
            ev.payload,
          );
        }
      case EnvelopeKind.hookClosed:
        if (ev.hookId != null) {
          _projectedOpenHooks.remove(ev.hookId);
        }
      case EnvelopeKind.evtFact:
        if (ev.type == 'text.final') {
          final startMs =
              ev.execId == null ? null : _projectedTurnStartMs[ev.execId!];
          final durationMs =
              startMs != null && ev.createdAtMs >= startMs
                  ? ev.createdAtMs - startMs
                  : null;
          _projectedBlocks.add(
            ChatBlockView(
              id: 'ev_${ev.id}',
              role: ChatRole.assistant,
              text: utf8.decode(ev.payload, allowMalformed: true),
              timestampMs: ev.createdAtMs,
              durationMs: durationMs,
              providerId: _projectedProviderId,
            ),
          );
        } else if (ev.type == 'session.open_failed' ||
            ev.type == 'cmd.rejected') {
          _projectedBlocks.add(
            ChatBlockView(
              id: 'ev_${ev.id}',
              role: ChatRole.system,
              text: _extractErrorText(ev.payload),
              timestampMs: ev.createdAtMs,
            ),
          );
        }
      case EnvelopeKind.gap:
        _projectedBlocks.add(
          ChatBlockView(
            id: 'ev_${ev.id}',
            role: ChatRole.system,
            text: '[Output gap recorded during streaming]',
            timestampMs: ev.createdAtMs,
          ),
        );
      case EnvelopeKind.bgDrained:
      case EnvelopeKind.resumeUpdated:
      case EnvelopeKind.evtLive:
      case EnvelopeKind.engineAck:
      case EnvelopeKind.ledgerAck:
        break;
    }
  }

  void _refreshFromLedger({
    String? selectSessionId,
    bool clearActiveSession = false,
    String? blankWorkspacePath,
    String? blankProviderId,
    bool? engineConnected,
    String? statusNotice,
  }) {
    final ledger = _ledger;
    if (ledger == null || _disposed || _shuttingDown) return;

    final resolvedConnected = engineConnected ?? _state.engineConnected;

    final fetched = ledger.listActiveSessions(limit: _sessionListLimit + 1);
    final hasMoreSessions = fetched.length > _sessionListLimit;
    final rawSessions = hasMoreSessions
        ? fetched.sublist(0, _sessionListLimit)
        : fetched;
    final summaries = rawSessions
        .map(
          (s) => ChatSessionSummary(
            sessionId: s.sessionId,
            title: s.title.isEmpty ? '${s.providerId} chat' : s.title,
            providerId: s.providerId,
            workspacePath: s.workspacePath,
            workspaceShortName: workspaceShortName(s.workspacePath),
            status: _projectStatus(s.status, engineConnected: resolvedConnected),
            lastActiveMs: s.lastActiveMs,
          ),
        )
        .toList(growable: false);

    final String? activeId = clearActiveSession
        ? null
        : (selectSessionId ?? _state.activeSessionId);
    final rawActive = activeId == null ? null : ledger.getSession(activeId);
    final activeSession =
        (rawActive != null && rawActive.deletedAtMs == null) ? rawActive : null;

    _syncIncrementalProjection(ledger, activeSession);

    // Only expose actionable approval cards when the engine is connected AND
    // the session is actively `awaiting_hook` for the current execution.
    final visibleHooks =
        (resolvedConnected &&
            activeSession != null &&
            activeSession.status == SessionStatus.awaitingHook &&
            _projectedActiveExecId != null)
        ? _projectedOpenHooks.values
              .where((h) => h.execId == _projectedActiveExecId)
              .toList(growable: false)
        : const <PendingHookView>[];

    final isOpeningActive =
        resolvedConnected &&
        _openingSessionId != null &&
        _openingSessionId == activeSession?.sessionId;
    final isPromptPendingActive =
        resolvedConnected &&
        _pendingPromptReqId != null &&
        _pendingPromptSessionId == activeSession?.sessionId;

    final ChatSessionStatus resolvedStatus;
    if (isOpeningActive) {
      resolvedStatus = ChatSessionStatus.opening;
    } else if (isPromptPendingActive) {
      resolvedStatus = ChatSessionStatus.running;
    } else if (activeSession == null) {
      resolvedStatus = ChatSessionStatus.idle;
    } else {
      resolvedStatus = _projectStatus(
        activeSession.status,
        engineConnected: resolvedConnected,
      );
    }

    final canCancel =
        resolvedConnected &&
        _projectedActiveExecId != null &&
        (resolvedStatus == ChatSessionStatus.running ||
            resolvedStatus == ChatSessionStatus.awaitingHook);

    final resolvedWorkspace = activeSession?.workspacePath ??
        blankWorkspacePath ??
        _state.workspacePath;
    final resolvedProvider = activeSession?.providerId ??
        blankProviderId ??
        _state.activeProviderId;
    final sidebar = projectSidebarSections(
      sessions: summaries,
      mruWorkspaces: _prefs.recentWorkspaces,
    );

    _emit(
      ChatViewState(
        providers: _providers,
        sessions: summaries,
        sidebar: sidebar,
        hasMoreSessions: hasMoreSessions,
        activeSessionId: activeSession?.sessionId,
        activeTitle: activeSession == null
            ? 'Polyglot Yingzao'
            : (activeSession.title.isEmpty
                  ? '${activeSession.providerId} chat'
                  : activeSession.title),
        activeProviderId: resolvedProvider,
        workspacePath: resolvedWorkspace,
        workspaceShortName: workspaceShortName(resolvedWorkspace),
        status: resolvedStatus,
        completedBlocks: List<ChatBlockView>.unmodifiable(_projectedBlocks),
        liveTailText: _liveBuffer.toString(),
        pendingHooks: visibleHooks,
        statusNotice: statusNotice,
        engineConnected: resolvedConnected,
        canCancel: canCancel,
        themeMode: _prefs.themeMode,
        sidebarWidth: _prefs.sidebarWidth,
        sidebarCollapsed: _prefs.sidebarCollapsed,
      ),
    );
  }

  ChatSessionStatus _projectStatus(
    SessionStatus status, {
    required bool engineConnected,
  }) {
    if (!engineConnected &&
        (status == SessionStatus.running ||
            status == SessionStatus.awaitingHook)) {
      // View-only projection when the engine link is dead: keep the ledger
      // untouched while letting the user browse history without being trapped
      // in an unreachable active turn.
      return ChatSessionStatus.unknown;
    }
    return _mapStatus(status);
  }

  ChatSessionStatus _mapStatus(SessionStatus s) => switch (s) {
    SessionStatus.idle => ChatSessionStatus.idle,
    SessionStatus.running => ChatSessionStatus.running,
    SessionStatus.awaitingHook => ChatSessionStatus.awaitingHook,
    SessionStatus.interrupted => ChatSessionStatus.interrupted,
    SessionStatus.unknown => ChatSessionStatus.unknown,
  };

  String _extractPromptText(Uint8List payload) {
    try {
      final decoded = jsonDecode(utf8.decode(payload));
      if (decoded is Map && decoded['text'] is String) {
        return decoded['text'] as String;
      }
    } catch (_) {}
    return utf8.decode(payload, allowMalformed: true);
  }

  String _extractErrorText(Uint8List payload) {
    try {
      final decoded = jsonDecode(utf8.decode(payload));
      if (decoded is Map) {
        final msg = decoded['error'] ?? decoded['reason'];
        if (msg is String && msg.isNotEmpty) return msg;
      }
    } catch (_) {}
    return utf8.decode(payload, allowMalformed: true);
  }

  PendingHookView _parseHookPayload(
    String hookId,
    String execId,
    Uint8List payload,
  ) {
    var title = 'Tool permission';
    var detail = '';
    final options = <HookOptionView>[];

    try {
      final decoded = jsonDecode(utf8.decode(payload));
      if (decoded is Map) {
        final toolCall = decoded['toolCall'];
        if (toolCall is Map) {
          final name = toolCall['name']?.toString();
          final rawTitle = toolCall['title']?.toString();
          if (name != null && name.isNotEmpty) {
            title = name;
          }
          if (rawTitle != null && rawTitle.isNotEmpty) {
            detail = rawTitle;
          } else if (toolCall['rawInput'] != null) {
            detail = jsonEncode(toolCall['rawInput']);
          }
        }
        final rawOptions = decoded['options'];
        if (rawOptions is List) {
          for (final item in rawOptions) {
            if (item is Map) {
              final optId = item['optionId']?.toString();
              if (optId == null || optId.isEmpty) continue;
              options.add(
                HookOptionView(
                  optionId: optId,
                  label: item['name']?.toString() ?? optId,
                  kind: item['kind']?.toString() ?? '',
                ),
              );
            }
          }
        }
      }
    } catch (_) {
      detail = utf8.decode(payload, allowMalformed: true);
    }

    return PendingHookView(
      hookId: hookId,
      execId: execId,
      title: title,
      detail: detail,
      options: List<HookOptionView>.unmodifiable(options),
    );
  }

  String _titleFromPrompt(String text) {
    final oneLine = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    // Truncate by Unicode scalar values (`runes`) so multi-unit Emoji
    // surrogate pairs are never split in half into lone surrogates / U+FFFD.
    final runes = oneLine.runes;
    if (runes.length <= 28) return oneLine;
    return '${String.fromCharCodes(runes.take(28))}…';
  }

  ChatViewState _copyState({
    String? activeProviderId,
    String? workspacePath,
    ChatSessionStatus? status,
    String? liveTailText,
    String? statusNotice,
    YingzaoThemeMode? themeMode,
    double? sidebarWidth,
    bool? sidebarCollapsed,
  }) {
    final resolvedWs = workspacePath ?? _state.workspacePath;
    return ChatViewState(
      providers: _providers,
      sessions: _state.sessions,
      sidebar: _state.sidebar,
      hasMoreSessions: _state.hasMoreSessions,
      activeSessionId: _state.activeSessionId,
      activeTitle: _state.activeTitle,
      activeProviderId: activeProviderId ?? _state.activeProviderId,
      workspacePath: resolvedWs,
      workspaceShortName: workspaceShortName(resolvedWs),
      status: status ?? _state.status,
      completedBlocks: _state.completedBlocks,
      liveTailText: liveTailText ?? _state.liveTailText,
      pendingHooks: _state.pendingHooks,
      statusNotice: statusNotice,
      engineConnected: _state.engineConnected,
      canCancel: _state.canCancel,
      themeMode: themeMode ?? _state.themeMode,
      sidebarWidth: sidebarWidth ?? _state.sidebarWidth,
      sidebarCollapsed: sidebarCollapsed ?? _state.sidebarCollapsed,
    );
  }

  void _emit(ChatViewState next) {
    if (_disposed || _shuttingDown) return;
    _state = next;
    notifyListeners();
  }
}
