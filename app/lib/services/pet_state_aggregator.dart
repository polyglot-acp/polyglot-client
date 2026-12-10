import 'package:flutter/foundation.dart';

import '../session/agent_state_event.dart';
import '../session/transcript_models.dart';

/// Lightweight approval preview attached to a session awaiting permission so
/// both the built-in HUD and custom pack HUD plugins can optionally render
/// one-click Approve / Deny controls without knowing ACP internals.
@immutable
final class PetPermissionPreview {
  const PetPermissionPreview({
    required this.title,
    this.commandPreview,
    this.allowOptionId,
    this.allowLabel,
    this.allowAlwaysOptionId,
    this.allowAlwaysLabel,
    this.rejectOptionId,
    this.rejectLabel,
  });

  final String title;
  final String? commandPreview;
  final String? allowOptionId;
  final String? allowLabel;
  final String? allowAlwaysOptionId;
  final String? allowAlwaysLabel;
  final String? rejectOptionId;
  final String? rejectLabel;

  Map<String, Object?> toJson() => <String, Object?>{
    'title': title,
    if (commandPreview != null && commandPreview!.isNotEmpty)
      'commandPreview': commandPreview,
    if (allowOptionId != null && allowOptionId!.isNotEmpty)
      'allowOptionId': allowOptionId,
    if (allowLabel != null && allowLabel!.isNotEmpty) 'allowLabel': allowLabel,
    if (allowAlwaysOptionId != null && allowAlwaysOptionId!.isNotEmpty)
      'allowAlwaysOptionId': allowAlwaysOptionId,
    if (allowAlwaysLabel != null && allowAlwaysLabel!.isNotEmpty)
      'allowAlwaysLabel': allowAlwaysLabel,
    if (rejectOptionId != null && rejectOptionId!.isNotEmpty)
      'rejectOptionId': rejectOptionId,
    if (rejectLabel != null && rejectLabel!.isNotEmpty)
      'rejectLabel': rejectLabel,
  };

  @override
  bool operator ==(Object other) =>
      other is PetPermissionPreview &&
      other.title == title &&
      other.commandPreview == commandPreview &&
      other.allowOptionId == allowOptionId &&
      other.allowLabel == allowLabel &&
      other.allowAlwaysOptionId == allowAlwaysOptionId &&
      other.allowAlwaysLabel == allowAlwaysLabel &&
      other.rejectOptionId == rejectOptionId &&
      other.rejectLabel == rejectLabel;

  @override
  int get hashCode => Object.hash(
    title,
    commandPreview,
    allowOptionId,
    allowLabel,
    allowAlwaysOptionId,
    allowAlwaysLabel,
    rejectOptionId,
    rejectLabel,
  );
}

/// Per-session input snapshot fed into [PetStateAggregator].
@immutable
final class PetSessionInput {
  const PetSessionInput({
    required this.sessionId,
    required this.title,
    required this.agentId,
    required this.state,
    required this.updatedAt,
    this.summary = '',
    this.needsApproval = false,
    this.workspacePath = '',
    this.permission,
  });

  final String sessionId;
  final String title;
  final String agentId;
  final AgentActivityState state;
  final DateTime updatedAt;
  final String summary;
  final bool needsApproval;
  final String workspacePath;
  final PetPermissionPreview? permission;
}

/// Wire-ready compact summary of a single session exposed to Godot and custom
/// `.gd` Status HUD scripts.
@immutable
final class PetSessionStatusSummary {
  const PetSessionStatusSummary({
    required this.sessionId,
    required this.title,
    required this.agentId,
    required this.state,
    required this.summary,
    this.needsApproval = false,
    this.workspacePath = '',
    this.permission,
  });

  final String sessionId;
  final String title;
  final String agentId;
  final AgentActivityState state;
  final String summary;
  final bool needsApproval;
  final String workspacePath;
  final PetPermissionPreview? permission;

  Map<String, Object?> toJson() => <String, Object?>{
    'sessionId': sessionId,
    'title': title,
    'agentId': agentId,
    'state': state.wireName,
    'summary': summary,
    'needsApproval': needsApproval,
    'workspacePath': workspacePath,
    if (permission != null) 'permission': permission!.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is PetSessionStatusSummary &&
      other.sessionId == sessionId &&
      other.title == title &&
      other.agentId == agentId &&
      other.state == state &&
      other.summary == summary &&
      other.needsApproval == needsApproval &&
      other.workspacePath == workspacePath &&
      other.permission == permission;

  @override
  int get hashCode => Object.hash(
    sessionId,
    title,
    agentId,
    state,
    summary,
    needsApproval,
    workspacePath,
    permission,
  );
}

/// Aggregated multi-session payload pushed over localhost NDJSON to Godot's
/// `PetStatusHud` (`{"type":"status_hud", ...}`).
@immutable
final class PetStatusPayload {
  const PetStatusPayload({
    required this.state,
    required this.primary,
    required this.sessions,
    required this.activeCount,
    this.runningCount = 0,
    this.lastTaskDurationSec,
    this.mainWindowFocused = false,
    this.isSleeping = false,
    this.theme = 'dark',
    this.nextExpiry,
  });

  final AgentActivityState state;
  final PetSessionStatusSummary? primary;
  final List<PetSessionStatusSummary> sessions;
  final int activeCount;

  /// Count of actively running sessions (`thinking` / `working` / `talking`)
  /// so packs can trigger parallel-crunch stances via `when.min_running`.
  final int runningCount;

  /// Elapsed duration in seconds of the most recently completed task when
  /// celebrating `done` (used for effort-scaled celebrations via `when`).
  final int? lastTaskDurationSec;

  /// Whether the main Polyglot window is currently focused (used to keep
  /// opt-in notification audio quiet while the user is already looking at the app).
  final bool mainWindowFocused;

  /// True when all sessions have been idle for at least the configured
  /// auto-sleep timeout so Godot transitions gently into its resting `sleep`
  /// pose while keeping [state] as [AgentActivityState.idle].
  final bool isSleeping;

  final String theme;

  /// Optional timestamp when a transient `done` hold or auto-sleep idle window
  /// expires so the caller can schedule a single one-shot recompute without
  /// polling.
  final DateTime? nextExpiry;

  /// Canonical state string sent over the Godot IPC wire (`sleep` when resting,
  /// otherwise `state.wireName`).
  String get wireState => isSleeping ? 'sleep' : state.wireName;

  Map<String, Object?> toWireJson() => <String, Object?>{
    'type': 'status_hud',
    'state': wireState,
    'primary': primary?.toJson(),
    'sessions': sessions.map((s) => s.toJson()).toList(growable: false),
    'activeCount': activeCount,
    'runningCount': runningCount,
    if (lastTaskDurationSec != null) 'lastTaskDurationSec': lastTaskDurationSec,
    'mainWindowFocused': mainWindowFocused,
    'theme': theme,
  };

  @override
  bool operator ==(Object other) =>
      other is PetStatusPayload &&
      other.state == state &&
      other.isSleeping == isSleeping &&
      other.primary == primary &&
      other.activeCount == activeCount &&
      other.runningCount == runningCount &&
      other.lastTaskDurationSec == lastTaskDurationSec &&
      other.mainWindowFocused == mainWindowFocused &&
      other.theme == theme &&
      listEquals(other.sessions, sessions);

  @override
  int get hashCode => Object.hash(
    state,
    isSleeping,
    primary,
    activeCount,
    runningCount,
    lastTaskDurationSec,
    mainWindowFocused,
    theme,
    Object.hashAll(sessions),
  );
}

/// Multi-session priority aggregator & anti-flap dwell filter for the 3D pet.
///
/// Priority order:
///   1. `needs_permission` (highest — interrupts immediately from any session)
///   2. `error` (preempts immediately)
///   3. Transient `done` (held briefly for [doneHoldDuration] to celebrate)
///   4. Active focused session (`talking > working > thinking`)
///   5. Active background sessions (`talking > working > thinking`)
///   6. `idle`
final class PetStateAggregator {
  PetStateAggregator({
    this.doneHoldDuration = const Duration(seconds: 5),
    this.equalTierDwellDuration = const Duration(milliseconds: 900),
    this.maxSessions = 6,
  });

  final Duration doneHoldDuration;
  final Duration equalTierDwellDuration;
  final int maxSessions;

  String? _lastPrimarySessionId;
  AgentActivityState _lastPrimaryState = AgentActivityState.idle;
  DateTime? _lastTransitionAt;
  DateTime? _idleSince;
  final Map<String, DateTime> _busyStartedAtBySession = <String, DateTime>{};
  final Map<String, int> _completedDurationBySession = <String, int>{};

  void reset() {
    _lastPrimarySessionId = null;
    _lastPrimaryState = AgentActivityState.idle;
    _lastTransitionAt = null;
    _idleSince = null;
    _busyStartedAtBySession.clear();
    _completedDurationBySession.clear();
  }

  /// Marks fresh user or companion interaction (e.g. clicking/dragging the pet,
  /// dropping files, or connecting) so an idle/sleeping pet wakes cleanly and
  /// restarts its auto-sleep countdown from [now].
  void markActivity(DateTime now) {
    _idleSince = now;
  }

  /// Extracts a concise single-line human summary from [snapshot] for HUD display.
  static String extractSummary(
    SessionSnapshot snapshot,
    AgentActivityState state, {
    String? eventDetail,
  }) {
    String clean(String raw) {
      final line = raw
          .replaceAll('\r', '\n')
          .split('\n')
          .map((l) => l.trim())
          .firstWhere((l) => l.isNotEmpty, orElse: () => '');
      if (line.length <= 64) return line;
      return '${line.substring(0, 63)}…';
    }

    if (snapshot.pendingPermission != null) {
      final rawTitle = snapshot.pendingPermission!.request.toolCall['title'];
      final title = rawTitle is String ? rawTitle.trim() : '';
      return clean(title.isNotEmpty ? 'Approve: $title' : 'Waiting for approval');
    }
    if (snapshot.pendingQuestion != null) {
      final q = snapshot.pendingQuestion!.questions.firstOrNull;
      final header = (q?.header ?? '').trim();
      final text = header.isNotEmpty
          ? header
          : (q?.question ?? 'Waiting for input');
      return clean(text);
    }
    if (state == AgentActivityState.error && snapshot.error != null) {
      return clean(snapshot.error!.message);
    }
    if (state == AgentActivityState.working) {
      for (var i = snapshot.entries.length - 1; i >= 0; i--) {
        final e = snapshot.entries[i];
        if (e is ToolCallEntry) {
          final t = e.title.trim();
          if (t.isNotEmpty) return clean(t);
        }
      }
    }
    if (eventDetail != null && eventDetail.trim().isNotEmpty) {
      return clean(eventDetail);
    }
    if (state == AgentActivityState.talking || state == AgentActivityState.done) {
      for (var i = snapshot.entries.length - 1; i >= 0; i--) {
        final e = snapshot.entries[i];
        if (e is AssistantMessageEntry && e.text.trim().isNotEmpty) {
          return clean(e.text);
        }
      }
    }
    return switch (state) {
      AgentActivityState.thinking => 'Thinking…',
      AgentActivityState.talking => 'Responding…',
      AgentActivityState.working => 'Working…',
      AgentActivityState.needsPermission => 'Needs your input',
      AgentActivityState.done => 'Completed',
      AgentActivityState.error => 'Task failed',
      AgentActivityState.idle => 'Idle',
    };
  }

  static int _rank(
    PetSessionInput item, {
    required bool isFocused,
    required bool isDoneFresh,
  }) {
    return switch (item.state) {
      AgentActivityState.needsPermission => 100,
      AgentActivityState.error => 90,
      AgentActivityState.done => isDoneFresh ? 80 : 0,
      AgentActivityState.talking => isFocused ? 63 : 53,
      AgentActivityState.working => isFocused ? 62 : 52,
      AgentActivityState.thinking => isFocused ? 61 : 51,
      AgentActivityState.idle => 0,
    };
  }

  static bool _isRunningTier(AgentActivityState s) =>
      s == AgentActivityState.talking ||
      s == AgentActivityState.working ||
      s == AgentActivityState.thinking;

  /// Aggregates [sessions] into a single [PetStatusPayload].
  ///
  /// When all sessions are idle and [sleepAfter] is positive, returns an
  /// `idle` payload with [PetStatusPayload.nextExpiry] set to the exact
  /// wake-to-sleep transition timestamp, then emits `isSleeping: true` once
  /// [now] reaches that timestamp (strictly zero polling).
  PetStatusPayload compute({
    required List<PetSessionInput> sessions,
    required String? focusedSessionId,
    required DateTime now,
    String theme = 'dark',
    Duration sleepAfter = Duration.zero,
    bool mainWindowFocused = false,
  }) {
    DateTime? earliestDoneExpiry;
    final ranked = <({PetSessionInput input, int rank})>[];
    var runningCount = 0;

    for (final s in sessions) {
      if (_isRunningTier(s.state)) {
        runningCount++;
        _busyStartedAtBySession.putIfAbsent(s.sessionId, () => s.updatedAt);
        _completedDurationBySession.remove(s.sessionId);
      } else if (s.state == AgentActivityState.done) {
        final started = _busyStartedAtBySession.remove(s.sessionId);
        if (started != null) {
          final elapsed = s.updatedAt.difference(started).inSeconds;
          _completedDurationBySession[s.sessionId] = elapsed < 0
              ? 0
              : (elapsed > 86400 ? 86400 : elapsed);
        }
      } else if (s.state == AgentActivityState.idle ||
          s.state == AgentActivityState.error) {
        _busyStartedAtBySession.remove(s.sessionId);
      }

      var isDoneFresh = false;
      if (s.state == AgentActivityState.done) {
        final expiry = s.updatedAt.add(doneHoldDuration);
        if (expiry.isAfter(now)) {
          isDoneFresh = true;
          if (earliestDoneExpiry == null ||
              expiry.isBefore(earliestDoneExpiry)) {
            earliestDoneExpiry = expiry;
          }
        }
      }
      final r = _rank(
        s,
        isFocused: focusedSessionId != null && s.sessionId == focusedSessionId,
        isDoneFresh: isDoneFresh,
      );
      if (r > 0) {
        ranked.add((input: s, rank: r));
      }
    }

    if (ranked.isEmpty) {
      _lastPrimarySessionId = null;
      _lastPrimaryState = AgentActivityState.idle;
      _lastTransitionAt = now;
      _idleSince ??= now;

      if (sleepAfter > Duration.zero) {
        final sleepAt = _idleSince!.add(sleepAfter);
        if (!now.isBefore(sleepAt)) {
          return PetStatusPayload(
            state: AgentActivityState.idle,
            isSleeping: true,
            primary: null,
            sessions: const <PetSessionStatusSummary>[],
            activeCount: 0,
            runningCount: 0,
            mainWindowFocused: mainWindowFocused,
            theme: theme,
          );
        }
        return PetStatusPayload(
          state: AgentActivityState.idle,
          isSleeping: false,
          primary: null,
          sessions: const <PetSessionStatusSummary>[],
          activeCount: 0,
          runningCount: 0,
          mainWindowFocused: mainWindowFocused,
          theme: theme,
          nextExpiry: sleepAt,
        );
      }

      return PetStatusPayload(
        state: AgentActivityState.idle,
        primary: null,
        sessions: const <PetSessionStatusSummary>[],
        activeCount: 0,
        runningCount: 0,
        mainWindowFocused: mainWindowFocused,
        theme: theme,
      );
    }

    _idleSince = null;

    ranked.sort((a, b) {
      final rc = b.rank.compareTo(a.rank);
      if (rc != 0) return rc;
      return b.input.updatedAt.compareTo(a.input.updatedAt);
    });

    var winner = ranked.first.input;

    // Equal-tier dwell guard: avoid rapid twitching between talking/working/thinking
    // across parallel sessions unless a high-priority state preempts.
    if (_lastPrimarySessionId != null &&
        _lastTransitionAt != null &&
        _isRunningTier(_lastPrimaryState) &&
        _isRunningTier(winner.state) &&
        (winner.sessionId != _lastPrimarySessionId ||
            winner.state != _lastPrimaryState) &&
        now.difference(_lastTransitionAt!) < equalTierDwellDuration) {
      final stillActive = ranked
          .where((e) => e.input.sessionId == _lastPrimarySessionId)
          .firstOrNull;
      if (stillActive != null && _isRunningTier(stillActive.input.state)) {
        winner = stillActive.input;
      }
    }

    if (winner.sessionId != _lastPrimarySessionId ||
        winner.state != _lastPrimaryState) {
      _lastPrimarySessionId = winner.sessionId;
      _lastPrimaryState = winner.state;
      _lastTransitionAt = now;
    }

    final summaries = <PetSessionStatusSummary>[
      PetSessionStatusSummary(
        sessionId: winner.sessionId,
        title: winner.title,
        agentId: winner.agentId,
        state: winner.state,
        summary: winner.summary,
        needsApproval:
            winner.needsApproval ||
            winner.state == AgentActivityState.needsPermission,
        workspacePath: winner.workspacePath,
        permission: winner.permission,
      ),
    ];

    for (final entry in ranked) {
      if (summaries.length >= maxSessions) break;
      if (entry.input.sessionId == winner.sessionId) continue;
      final item = entry.input;
      summaries.add(
        PetSessionStatusSummary(
          sessionId: item.sessionId,
          title: item.title,
          agentId: item.agentId,
          state: item.state,
          summary: item.summary,
          needsApproval:
              item.needsApproval ||
              item.state == AgentActivityState.needsPermission,
          workspacePath: item.workspacePath,
          permission: item.permission,
        ),
      );
    }

    final doneDur = winner.state == AgentActivityState.done
        ? _completedDurationBySession[winner.sessionId]
        : null;

    return PetStatusPayload(
      state: winner.state,
      primary: summaries.first,
      sessions: List<PetSessionStatusSummary>.unmodifiable(summaries),
      activeCount: ranked.length,
      runningCount: runningCount,
      lastTaskDurationSec: doneDur,
      mainWindowFocused: mainWindowFocused,
      theme: theme,
      nextExpiry: earliestDoneExpiry,
    );
  }
}
