import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../shell_assistant_service.dart';
import '../skills_registry.dart';

export 'package:polyglot_core/polyglot_core.dart'
    show
        HubRelayConnectionState,
        RemoteSessionEntriesPage,
        RemoteSessionMirror;

/// Cached lightweight skills & slash commands fetched on-demand from a peer
/// remote Node via `node.skills.list` (metadata only; skill files never leave
/// the remote host).
@immutable
final class RemoteNodeSkillsSnapshot {
  const RemoteNodeSkillsSnapshot({
    required this.nodeId,
    required this.skills,
    required this.commands,
    required this.fetchedAt,
    this.workspacePath,
    this.agentId,
  });

  final String nodeId;
  final List<PolyglotSkill> skills;
  final List<AvailableCommand> commands;
  final DateTime fetchedAt;
  final String? workspacePath;
  final String? agentId;
}

/// Response returned by `shell.highlight` (L2 remote shell syntax highlighting).
@immutable
final class RemoteShellHighlightResponse {
  const RemoteShellHighlightResponse({
    required this.spans,
    this.shellName,
    this.platform,
  });

  final List<ShellHighlightSpan> spans;
  final String? shellName;
  final String? platform;
}

/// Hub-backed [ShellAssistantProvider] proxying `!` / `!!` syntax highlighting
/// and `Tab` completion to a specific remote peer Node (L2).
///
/// Automatically tracks recent round-trip latency and skips background live
/// highlighting on high-RTT links (>450 ms) while keeping explicit `Tab`
/// completion active.
final class RemoteShellAssistantProvider extends ChangeNotifier
    implements ShellAssistantProvider {
  RemoteShellAssistantProvider({
    required this.nodeId,
    required bool Function() isConnected,
    required Future<RemoteShellHighlightResponse> Function({
      required String nodeId,
      required String command,
      String? workspacePath,
    })
    onHighlight,
    required Future<ShellCompletionResult> Function({
      required String nodeId,
      required String command,
      required int cursorOffset,
      String? workspacePath,
    })
    onComplete,
  }) : isConnectedFn = isConnected,
       onHighlightFn = onHighlight,
       onCompleteFn = onComplete;

  final String nodeId;
  final bool Function() isConnectedFn;
  final Future<RemoteShellHighlightResponse> Function({
    required String nodeId,
    required String command,
    String? workspacePath,
  })
  onHighlightFn;
  final Future<ShellCompletionResult> Function({
    required String nodeId,
    required String command,
    required int cursorOffset,
    String? workspacePath,
  })
  onCompleteFn;

  String? _shellName;
  String? _platform;
  int _lastHighlightRttMs = 0;
  DateTime? _highlightCooldownUntil;
  bool _disposed = false;

  String? get shellName => _shellName;
  String? get platform => _platform;

  @override
  Future<void> ensureReady() async {
    // Remote shell initializes lazily on first highlight/complete request.
  }

  @override
  Future<List<ShellHighlightSpan>> highlight(
    String text, {
    String? cwd,
  }) async {
    if (_disposed || text.trim().isEmpty || !isConnectedFn()) {
      return const <ShellHighlightSpan>[];
    }
    final cooldown = _highlightCooldownUntil;
    if (cooldown != null && DateTime.now().isBefore(cooldown)) {
      return const <ShellHighlightSpan>[];
    }
    final sw = Stopwatch()..start();
    try {
      final res = await onHighlightFn(
        nodeId: nodeId,
        command: text,
        workspacePath: cwd,
      );
      sw.stop();
      _lastHighlightRttMs = sw.elapsedMilliseconds;
      if (_lastHighlightRttMs > 450) {
        // High-RTT public network fallback: pause automatic highlight briefly
        // while keeping explicit Tab completion responsive.
        _highlightCooldownUntil = DateTime.now().add(
          const Duration(seconds: 8),
        );
      }
      final changedMeta =
          (res.shellName != null && res.shellName != _shellName) ||
          (res.platform != null && res.platform != _platform);
      if (res.shellName != null && res.shellName!.isNotEmpty) {
        _shellName = res.shellName;
      }
      if (res.platform != null && res.platform!.isNotEmpty) {
        _platform = res.platform;
      }
      if (changedMeta && !_disposed) {
        notifyListeners();
      }
      return res.spans;
    } catch (_) {
      return const <ShellHighlightSpan>[];
    }
  }

  @override
  Future<ShellCompletionResult> complete(
    String text, {
    required int cursorOffset,
    String? cwd,
  }) async {
    final empty = ShellCompletionResult(
      replaceStart: cursorOffset,
      replaceEnd: cursorOffset,
      prefix: '',
      commonPrefix: '',
      items: const <ShellCompletionItem>[],
    );
    if (_disposed || !isConnectedFn()) return empty;
    try {
      return await onCompleteFn(
        nodeId: nodeId,
        command: text,
        cursorOffset: cursorOffset,
        workspacePath: cwd,
      );
    } catch (_) {
      return empty;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
