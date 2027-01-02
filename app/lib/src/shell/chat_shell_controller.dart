import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:yingzao_ui/models.dart';

import 'provider_catalog.dart';

/// 16 ms (~60 fps) coalescing window for ephemeral `evt.live` deltas so
/// high-frequency token bursts do not flood widget rebuilds.
const Duration _kLiveCoalesceWindow = Duration(milliseconds: 16);

const String _kLocalNodeId = 'desktop-local';

/// Desktop shell controller owning `LedgerStore`, `LocalEngineClient`, and
/// deterministic read-only projection into [ChatViewState].
final class ChatShellController extends ChangeNotifier {
  ChatShellController({
    required Directory dataDir,
    this.acpdExecutablePath,
  }) : _dataDir = dataDir,
       _state = ChatViewState(
         workspacePath: resolveDefaultWorkspacePath(dataDir),
       );

  final Directory _dataDir;
  final String? acpdExecutablePath;

  LedgerStore? _ledger;
  LocalEngineClient? _client;
  StreamSubscription<Envelope>? _liveSub;
  StreamSubscription<Envelope>? _factSub;
  StreamSubscription<Object>? _errSub;

  ChatViewState _state;
  ChatViewState get state => _state;

  final StringBuffer _liveBuffer = StringBuffer();
  Timer? _liveFlushTimer;
  String? _openedSessionId;
  String? _openingSessionId;
  String? _activeExecId;
  Completer<bool>? _openCompleter;
  bool _disposed = false;

  Future<void> initialize() async {
    final dbPath = '${_dataDir.path}${Platform.pathSeparator}ledger.db';
    final ledger = LedgerStore.open(dbPath);
    _ledger = ledger;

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
      final sessions = ledger.listActiveSessions(limit: 50);
      final initialId = sessions.isNotEmpty ? sessions.first.sessionId : null;
      _refreshFromLedger(
        selectSessionId: initialId,
        engineConnected: true,
      );
    } catch (e) {
      _refreshFromLedger(
        engineConnected: false,
        statusNotice: 'Failed to start yingzao-acpd: $e',
      );
    }
  }

  void setDraftProvider(String providerId) {
    if (_state.activeSessionId != null) return;
    _emit(_copyState(activeProviderId: providerId));
  }

  void setDraftWorkspace(String path) {
    if (_state.activeSessionId != null) return;
    _emit(_copyState(workspacePath: path));
  }

  bool get _isTurnOrHandshakeBusy =>
      _openingSessionId != null ||
      _state.status == ChatSessionStatus.opening ||
      _state.status == ChatSessionStatus.running ||
      _state.status == ChatSessionStatus.awaitingHook;

  Future<void> createNewSession({
    required String providerId,
    required String workspacePath,
  }) async {
    final ledger = _ledger;
    if (ledger == null) return;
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

    final provider = resolveProvider(providerId);
    final session = ledger.createSession(
      authorityNodeId: _kLocalNodeId,
      workspacePath: trimmedPath,
      title: '${provider.id} chat',
      providerId: provider.id,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );

    _liveBuffer.clear();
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
    _liveBuffer.clear();
    _refreshFromLedger(selectSessionId: sessionId, statusNotice: null);
  }

  Future<void> sendPrompt(String rawText) async {
    final text = rawText.trim();
    if (text.isEmpty || _isTurnOrHandshakeBusy) return;

    final ledger = _ledger;
    final client = _client;
    if (ledger == null || client == null || !_state.engineConnected) {
      _emit(_copyState(statusNotice: 'Engine is not connected.'));
      return;
    }

    var sessionId = _state.activeSessionId;
    if (sessionId == null) {
      final path = _state.workspacePath.trim().isEmpty
          ? resolveDefaultWorkspacePath(_dataDir)
          : _state.workspacePath.trim();
      if (!Directory(path).existsSync()) {
        _emit(_copyState(statusNotice: 'Workspace directory does not exist: $path'));
        return;
      }
      final provider = resolveProvider(_state.activeProviderId);
      final created = ledger.createSession(
        authorityNodeId: _kLocalNodeId,
        workspacePath: path,
        title: _titleFromPrompt(text),
        providerId: provider.id,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      sessionId = created.sessionId;
      _refreshFromLedger(selectSessionId: sessionId, statusNotice: null);
    }

    final opened = await _ensureSessionOpen(sessionId);
    if (!opened) return;

    try {
      await client.sendPrompt(sessionId: sessionId, text: text);
      _refreshFromLedger(statusNotice: null);
    } catch (e) {
      _emit(_copyState(statusNotice: 'Failed to send prompt: $e'));
    }
  }

  Future<void> resolveHook(PendingHookView hook, String optionId) async {
    final client = _client;
    final sessionId = _state.activeSessionId;
    if (client == null || sessionId == null) return;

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
    final execId = _activeExecId;
    if (client == null || sessionId == null || execId == null) return;

    try {
      await client.cancelTurn(sessionId: sessionId, execId: execId);
    } catch (e) {
      _emit(_copyState(statusNotice: 'Cancel failed: $e'));
    }
  }

  Future<void> shutdown() async {
    _liveFlushTimer?.cancel();
    _liveFlushTimer = null;
    await _liveSub?.cancel();
    await _factSub?.cancel();
    await _errSub?.cancel();
    _liveSub = null;
    _factSub = null;
    _errSub = null;
    if (_openCompleter != null && !_openCompleter!.isCompleted) {
      _openCompleter!.complete(false);
    }
    await _client?.stop();
    _client = null;
    _ledger?.close();
    _ledger = null;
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
    if (ledger == null || client == null) return false;

    if (_openingSessionId == sessionId && _openCompleter != null) {
      return _openCompleter!.future;
    }

    final session = ledger.getSession(sessionId);
    if (session == null) return false;

    final provider = resolveProvider(session.providerId);
    final completer = Completer<bool>();
    _openedSessionId = null;
    _openingSessionId = sessionId;
    _openCompleter = completer;
    _emit(_copyState(status: ChatSessionStatus.opening, statusNotice: null));

    try {
      await client.openSession(
        sessionId: sessionId,
        command: provider.command,
        args: provider.args,
        cwd: session.workspacePath,
        useStoredResume: true,
      );
    } catch (e) {
      _openingSessionId = null;
      _openCompleter = null;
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

  void _onLiveEvent(Envelope env) {
    if (env.header.sessionId != _state.activeSessionId) return;
    if (env.header.type != 'text.delta') return;
    final delta = utf8.decode(env.body, allowMalformed: true);
    if (delta.isEmpty) return;
    _liveBuffer.write(delta);
    _liveFlushTimer ??= Timer(_kLiveCoalesceWindow, () {
      _liveFlushTimer = null;
      if (_disposed) return;
      _emit(_copyState(liveTailText: _liveBuffer.toString()));
    });
  }

  void _onFactEvent(Envelope env) {
    final sid = env.header.sessionId;
    final kind = env.header.kind;
    final type = env.header.type;

    if (kind == EnvelopeKind.evtFact && type == 'session.ready') {
      _openedSessionId = sid;
      if (_openingSessionId == sid) {
        _openingSessionId = null;
        if (_openCompleter != null && !_openCompleter!.isCompleted) {
          _openCompleter!.complete(true);
        }
        _openCompleter = null;
      }
    } else if (kind == EnvelopeKind.evtFact && type == 'session.open_failed') {
      if (_openedSessionId == sid) _openedSessionId = null;
      if (_openingSessionId == sid) {
        _openingSessionId = null;
        if (_openCompleter != null && !_openCompleter!.isCompleted) {
          _openCompleter!.complete(false);
        }
        _openCompleter = null;
      }
    } else if (kind == EnvelopeKind.turnEnded &&
        env.header.terminal == TerminalStatus.unknown) {
      // Child ACP process died; clear opened marker so next prompt auto-resumes.
      if (_openedSessionId == sid) _openedSessionId = null;
    }

    if (sid == _state.activeSessionId) {
      if ((kind == EnvelopeKind.evtFact && type == 'text.final') ||
          kind == EnvelopeKind.turnEnded) {
        _liveFlushTimer?.cancel();
        _liveFlushTimer = null;
        _liveBuffer.clear();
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
    _openedSessionId = null;
    if (_openCompleter != null && !_openCompleter!.isCompleted) {
      _openCompleter!.complete(false);
    }
    _openingSessionId = null;
    _openCompleter = null;
    _liveFlushTimer?.cancel();
    _liveFlushTimer = null;
    _liveBuffer.clear();
    _refreshFromLedger(
      engineConnected: false,
      statusNotice: 'Engine disconnected: $error',
    );
  }

  void _refreshFromLedger({
    String? selectSessionId,
    bool? engineConnected,
    String? statusNotice,
  }) {
    final ledger = _ledger;
    if (ledger == null) return;

    final rawSessions = ledger.listActiveSessions(limit: 50);
    final summaries = rawSessions
        .map(
          (s) => ChatSessionSummary(
            sessionId: s.sessionId,
            title: s.title.isEmpty ? '${s.providerId} chat' : s.title,
            providerId: s.providerId,
            status: _mapStatus(s.status),
            lastActiveMs: s.lastActiveMs,
          ),
        )
        .toList(growable: false);

    final activeId = selectSessionId ?? _state.activeSessionId;
    final activeSession = activeId == null ? null : ledger.getSession(activeId);

    final blocks = <ChatBlockView>[];
    final openHooks = <String, PendingHookView>{};
    String? activeExecId;

    if (activeSession != null) {
      final allEvents = _readAllEvents(ledger, activeSession.sessionId);
      for (final ev in allEvents) {
        switch (ev.kind) {
          case EnvelopeKind.cmd:
            if (ev.type == 'prompt.send') {
              final text = _extractPromptText(ev.payload);
              if (text.isNotEmpty) {
                blocks.add(
                  ChatBlockView(
                    id: 'ev_${ev.id}',
                    role: ChatRole.user,
                    text: text,
                    timestampMs: ev.createdAtMs,
                  ),
                );
              }
            }
          case EnvelopeKind.turnStarted:
            activeExecId = ev.execId;
          case EnvelopeKind.turnEnded:
            activeExecId = null;
            openHooks.clear();
          case EnvelopeKind.hookOpened:
            final hookId = ev.hookId;
            final execId = ev.execId;
            if (hookId != null && execId != null) {
              openHooks[hookId] = _parseHookPayload(hookId, execId, ev.payload);
            }
          case EnvelopeKind.hookClosed:
            if (ev.hookId != null) {
              openHooks.remove(ev.hookId);
            }
          case EnvelopeKind.evtFact:
            if (ev.type == 'text.final') {
              blocks.add(
                ChatBlockView(
                  id: 'ev_${ev.id}',
                  role: ChatRole.assistant,
                  text: utf8.decode(ev.payload, allowMalformed: true),
                  timestampMs: ev.createdAtMs,
                ),
              );
            } else if (ev.type == 'session.open_failed' ||
                ev.type == 'cmd.rejected') {
              blocks.add(
                ChatBlockView(
                  id: 'ev_${ev.id}',
                  role: ChatRole.system,
                  text: _extractErrorText(ev.payload),
                  timestampMs: ev.createdAtMs,
                ),
              );
            }
          case EnvelopeKind.gap:
            blocks.add(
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
    }

    _activeExecId = activeExecId;

    final resolvedStatus = _openingSessionId != null &&
            _openingSessionId == activeSession?.sessionId
        ? ChatSessionStatus.opening
        : (activeSession == null
              ? ChatSessionStatus.idle
              : _mapStatus(activeSession.status));

    final canCancel =
        activeExecId != null &&
        (resolvedStatus == ChatSessionStatus.running ||
            resolvedStatus == ChatSessionStatus.awaitingHook);

    _emit(
      ChatViewState(
        sessions: summaries,
        activeSessionId: activeSession?.sessionId,
        activeTitle: activeSession == null
            ? 'Polyglot Yingzao'
            : (activeSession.title.isEmpty
                  ? '${activeSession.providerId} chat'
                  : activeSession.title),
        activeProviderId: activeSession?.providerId ?? _state.activeProviderId,
        workspacePath: activeSession?.workspacePath ?? _state.workspacePath,
        status: resolvedStatus,
        completedBlocks: List<ChatBlockView>.unmodifiable(blocks),
        liveTailText: _liveBuffer.toString(),
        pendingHooks: List<PendingHookView>.unmodifiable(openHooks.values),
        statusNotice: statusNotice,
        engineConnected: engineConnected ?? _state.engineConnected,
        canCancel: canCancel,
      ),
    );
  }

  List<LedgerEventRecord> _readAllEvents(LedgerStore ledger, String sessionId) {
    final out = <LedgerEventRecord>[];
    var cursor = 0;
    while (true) {
      final slice = ledger.readEvents(
        sessionId,
        afterLedgerSeq: cursor,
        limit: 500,
      );
      if (slice.events.isEmpty) break;
      out.addAll(slice.events);
      cursor = slice.events.last.ledgerSeq;
      if (slice.events.length < 500) break;
    }
    return out;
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
    return oneLine.length <= 28 ? oneLine : '${oneLine.substring(0, 28)}…';
  }

  ChatViewState _copyState({
    String? activeProviderId,
    String? workspacePath,
    ChatSessionStatus? status,
    String? liveTailText,
    String? statusNotice,
  }) {
    return ChatViewState(
      sessions: _state.sessions,
      activeSessionId: _state.activeSessionId,
      activeTitle: _state.activeTitle,
      activeProviderId: activeProviderId ?? _state.activeProviderId,
      workspacePath: workspacePath ?? _state.workspacePath,
      status: status ?? _state.status,
      completedBlocks: _state.completedBlocks,
      liveTailText: liveTailText ?? _state.liveTailText,
      pendingHooks: _state.pendingHooks,
      statusNotice: statusNotice,
      engineConnected: _state.engineConnected,
      canCancel: _state.canCancel,
    );
  }

  void _emit(ChatViewState next) {
    if (_disposed) return;
    _state = next;
    notifyListeners();
  }
}
