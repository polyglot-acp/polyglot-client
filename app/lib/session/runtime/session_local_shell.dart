import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../infra/process_output_decoder.dart';
import '../../infra/process_runner.dart';
import '../hub_session_mapper.dart';
import '../transcript_models.dart';
import 'session_runtime_host.dart';

/// Runs inline local shell commands (`!cmd` / `!!cmd`), buffers completed
/// `!cmd` outputs for next-prompt context injection, and probes touched-file
/// existence on the local filesystem.
///
/// Origin: ADR 0010 (Phase 2b) — extracted from `SessionController`.
final class SessionLocalShellRunner {
  SessionLocalShellRunner(this._host);

  /// Default per-command timeout for inline `!cmd` / `!!cmd` executions.
  static const Duration defaultShellTimeout = Duration(seconds: 60);

  /// Maximum wait for zsh shell-assistant initialization before falling back.
  static const Duration _zshAssistantReadyTimeout = Duration(seconds: 4);

  /// Coalescing window for live stdout/stderr streaming updates to the UI.
  static const Duration _liveOutputFlushInterval = Duration(milliseconds: 50);

  /// Grace period for stdout/stderr drain after a local shell process exits.
  static const Duration _streamDrainTimeout = Duration(milliseconds: 300);

  final SessionRuntimeHost _host;

  /// Completed `!cmd` local shell entries buffered to be injected automatically
  /// on the very next outgoing prompt (`!!cmd` entries never enter this list).
  final List<LocalShellEntry> _pendingShellContextEntries = <LocalShellEntry>[];
  final Map<String, ManagedProcess> _runningShellProcesses =
      <String, ManagedProcess>{};
  final Set<String> _cancelledShellEntryIds = <String>{};
  int _fileStatusRefreshSeq = 0;

  /// Whether any inline local shell command is currently running.
  bool get hasRunningProcesses => _runningShellProcesses.isNotEmpty;

  /// Number of completed `!cmd` shell executions queued for the next prompt.
  int get pendingShellContextCount => _pendingShellContextEntries.length;

  /// Atomically drains buffered `!cmd` entries so they can be attached to the
  /// next outgoing prompt. Call [restorePendingShellContext] on dispatch error.
  List<LocalShellEntry> takePendingShellContext() {
    if (_pendingShellContextEntries.isEmpty) return const <LocalShellEntry>[];
    final drained = List<LocalShellEntry>.of(_pendingShellContextEntries);
    _pendingShellContextEntries.clear();
    return drained;
  }

  /// Restores previously drained shell context entries after a failed prompt RPC.
  void restorePendingShellContext(List<LocalShellEntry> entries) {
    if (entries.isEmpty) return;
    _pendingShellContextEntries.insertAll(0, entries);
  }

  /// Requests termination of an in-flight inline `!cmd` / `!!cmd` process.
  bool cancelLocalShellCommand(String entryId) {
    final proc = _runningShellProcesses[entryId];
    if (proc == null) return false;
    _cancelledShellEntryIds.add(entryId);
    proc.kill();
    return true;
  }

  /// Probes the local filesystem for every unique file path referenced by
  /// [SessionSnapshot.touchedFiles] and [SessionSnapshot.allDiffs], updating
  /// [SessionSnapshot.deletedFilePaths] with canonical keys that no longer
  /// exist on disk.
  Future<void> refreshTouchedFileStatuses() async {
    if (_host.isDisposed) return;
    final seq = ++_fileStatusRefreshSeq;
    final snapshot = _host.state;
    final candidatePaths = <String>{
      for (final file in snapshot.touchedFiles) file.path,
      for (final diff in snapshot.allDiffs) diff.path,
    };
    if (candidatePaths.isEmpty) {
      if (snapshot.deletedFilePaths.isNotEmpty) {
        final next = HubSessionMapper.setDeletedFilePaths(
          _host.state,
          const <String>{},
        );
        if (!identical(next, _host.state)) {
          _host.updateState(next, persist: false);
        }
      }
      return;
    }

    final workspacePath = snapshot.workspacePath.trim();
    final workspaceExists =
        snapshot.hasWorkspace && Directory(workspacePath).existsSync();

    final deletedKeys = <String>{};
    for (final rawPath in candidatePaths) {
      if (_host.isDisposed || seq != _fileStatusRefreshSeq) return;
      final norm = normalizeAcpPath(rawPath);
      if (norm.isEmpty) continue;
      final isAbs =
          p.isAbsolute(norm) ||
          norm.startsWith('/') ||
          RegExp(r'^[A-Za-z]:/').hasMatch(norm);
      final String resolved;
      if (isAbs) {
        resolved = norm;
      } else if (snapshot.hasWorkspace) {
        resolved = p.normalize(p.join(workspacePath, norm));
      } else {
        continue;
      }

      final file = File(resolved);
      var canVerify = workspaceExists;
      if (!canVerify) {
        try {
          canVerify = await file.parent.exists();
        } catch (_) {
          canVerify = false;
        }
      }
      if (!canVerify) continue;

      try {
        final exists = await file.exists();
        if (!exists) {
          deletedKeys.add(canonicalFileKey(norm));
          deletedKeys.add(canonicalFileKey(resolved));
        }
      } catch (_) {
        // Ignore transient filesystem errors when probing existence.
      }
    }

    if (_host.isDisposed || seq != _fileStatusRefreshSeq) return;
    final next = HubSessionMapper.setDeletedFilePaths(_host.state, deletedKeys);
    if (!identical(next, _host.state)) {
      _host.updateState(next, persist: false);
    }
  }

  /// Runs a local shell command directly from the composer (`!cmd` or `!!cmd`)
  /// without triggering an immediate ACP agent turn.
  Future<LocalShellEntry?> runLocalShellCommand(
    String rawCommand, {
    required bool sharedWithAgent,
    Duration timeout = defaultShellTimeout,
  }) async {
    final command = rawCommand.trim();
    if (command.isEmpty || _host.isDisposed) return null;
    final remote = _host.remoteDelegate;
    if (remote != null) {
      await remote.onRunShellCommand?.call(
        command,
        sharedWithAgent: sharedWithAgent,
      );
      return null;
    }

    _host.ensureEntriesLoaded();
    final startedAt = _host.now();
    final rawWorkspace = _host.state.workspacePath.trim();
    final cwd =
        (rawWorkspace.isNotEmpty && Directory(rawWorkspace).existsSync())
        ? rawWorkspace
        : (Platform.environment['HOME'] ??
              Platform.environment['USERPROFILE'] ??
              Directory.current.path);

    final entryId = _host.nextEntryId();
    final runningEntry = LocalShellEntry(
      id: entryId,
      timestamp: startedAt,
      command: command,
      workingDirectory: cwd,
      isRunning: true,
      sharedWithAgent: sharedWithAgent,
    );

    final current = _host.state;
    final nextTitle = (current.title == null || current.title!.trim().isEmpty)
        ? (command.length > 48 ? '${command.substring(0, 48)}…' : command)
        : null;
    _host.setRawState(
      current.copyWith(
        title: nextTitle,
        entries: List<TranscriptEntry>.unmodifiable([
          ...current.entries,
          runningEntry,
        ]),
        updatedAt: startedAt,
      ),
    );
    _host.notifyStateChanged();
    _host.persistNow();
    if (_host.isRustEngineBacked && _host.isRustSessionRegistered) {
      unawaited(
        _host.acpdEngine!.appendHostEntry(
          sessionId: _host.state.id,
          entry: runningEntry,
          upsert: true,
        ),
      );
    }

    final String executable;
    final List<String> args;
    if (Platform.isWindows) {
      executable = Platform.environment['COMSPEC'] ?? 'cmd.exe';
      args = <String>['/c', command];
    } else {
      final envShell =
          (DesktopShellEnvironment.loadedShellEnv?['SHELL'] ??
                  Platform.environment['SHELL'])
              ?.trim();
      executable = (envShell != null && envShell.isNotEmpty)
          ? envShell
          : '/bin/sh';
      final isZsh = p.basename(executable).toLowerCase() == 'zsh';
      var useRc = false;
      final shellAssistant = _host.shellAssistant;
      if (isZsh && shellAssistant != null) {
        await shellAssistant.ensureReady().timeout(
          _zshAssistantReadyTimeout,
          onTimeout: () {},
        );
        useRc = shellAssistant.needsRcForCommand(command);
      }
      final effectiveCommand = useRc
          ? shellAssistant!.wrapZshRcCommand(command)
          : command;
      args = <String>['-c', effectiveCommand];
    }

    const nonInteractiveEnv = <String, String>{
      'PAGER': 'cat',
      'GIT_PAGER': 'cat',
      'GIT_TERMINAL_PROMPT': '0',
      'DEBIAN_FRONTEND': 'noninteractive',
    };

    String out = '';
    String err = '';
    int exitCode = -1;
    var timedOut = false;

    try {
      final proc = await _host.processRunner.start(
        executable,
        args,
        workingDirectory: cwd,
        environment: nonInteractiveEnv,
      );
      _runningShellProcesses[entryId] = proc;
      unawaited(proc.stdin.close().catchError((_) {}));

      final outDecoder = IncrementalProcessOutputDecoder();
      final errDecoder = IncrementalProcessOutputDecoder();
      Timer? streamFlushTimer;

      void flushLiveOutput() {
        streamFlushTimer?.cancel();
        streamFlushTimer = null;
        if (_host.isDisposed) return;
        final st = _host.state;
        _host.setRawState(
          st.copyWith(
            entries: List<TranscriptEntry>.unmodifiable(
              st.entries.map(
                (e) => e is LocalShellEntry && e.id == entryId
                    ? e.copyWith(
                        stdout: outDecoder.snapshot(),
                        stderr: errDecoder.snapshot(),
                      )
                    : e,
              ),
            ),
          ),
        );
        _host.notifyStateChanged();
      }

      void scheduleLiveFlush() {
        streamFlushTimer ??= Timer(_liveOutputFlushInterval, flushLiveOutput);
      }

      final outDone = Completer<void>();
      final errDone = Completer<void>();
      final outSub = proc.stdout.listen(
        (chunk) {
          outDecoder.add(chunk);
          scheduleLiveFlush();
        },
        onDone: () {
          if (!outDone.isCompleted) outDone.complete();
        },
        onError: (_) {
          if (!outDone.isCompleted) outDone.complete();
        },
      );
      final errSub = proc.stderr.listen(
        (chunk) {
          errDecoder.add(chunk);
          scheduleLiveFlush();
        },
        onDone: () {
          if (!errDone.isCompleted) errDone.complete();
        },
        onError: (_) {
          if (!errDone.isCompleted) errDone.complete();
        },
      );

      try {
        exitCode = await proc.exitCode.timeout(
          timeout,
          onTimeout: () {
            timedOut = true;
            proc.kill();
            return -1;
          },
        );
      } finally {
        streamFlushTimer?.cancel();
        _runningShellProcesses.remove(entryId);
      }

      final wasCancelled = _cancelledShellEntryIds.remove(entryId);
      if (wasCancelled || timedOut) {
        unawaited(outSub.cancel());
        unawaited(errSub.cancel());
      } else {
        await Future.wait(<Future<void>>[
          outDone.future.timeout(_streamDrainTimeout, onTimeout: () {}),
          errDone.future.timeout(_streamDrainTimeout, onTimeout: () {}),
        ]);
        await outSub.cancel();
        await errSub.cancel();
      }

      out = outDecoder.finish();
      err = errDecoder.finish();
      if (timedOut) {
        final note = '[Timed out after ${timeout.inSeconds}s]';
        err = err.trim().isEmpty ? note : '${err.trimRight()}\n$note';
      } else if (wasCancelled) {
        const note = '[Stopped by user]';
        err = err.trim().isEmpty ? note : '${err.trimRight()}\n$note';
      }
    } on UnimplementedError {
      try {
        final result = await _host.processRunner.run(
          executable,
          args,
          workingDirectory: cwd,
          environment: nonInteractiveEnv,
          timeout: timeout,
        );
        out = result.stdout;
        err = result.stderr;
        exitCode = result.exitCode;
      } catch (e) {
        err = e.toString();
        exitCode = -1;
      }
    } catch (e) {
      _runningShellProcesses.remove(entryId);
      _cancelledShellEntryIds.remove(entryId);
      err = e.toString();
      exitCode = -1;
    }

    if (_host.isDisposed) return null;
    final finishedAt = _host.now();
    final elapsedMs = finishedAt.difference(startedAt).inMilliseconds;
    final completedEntry = runningEntry.copyWith(
      stdout: out,
      stderr: err,
      exitCode: exitCode,
      isRunning: false,
      durationMs: elapsedMs < 0 ? 0 : elapsedMs,
    );

    final latest = _host.state;
    _host.setRawState(
      latest.copyWith(
        entries: List<TranscriptEntry>.unmodifiable(
          latest.entries.map((e) => e.id == entryId ? completedEntry : e),
        ),
        updatedAt: finishedAt,
      ),
    );
    if (sharedWithAgent) {
      _pendingShellContextEntries.add(completedEntry);
    }
    _host.notifyStateChanged();
    _host.persistNow();
    if (_host.isRustEngineBacked && _host.isRustSessionRegistered) {
      unawaited(
        _host.acpdEngine!.appendHostEntry(
          sessionId: _host.state.id,
          entry: completedEntry,
          upsert: true,
        ),
      );
    }
    return completedEntry;
  }

  /// Kills all in-flight inline local shell processes on session close.
  void dispose() {
    for (final proc in _runningShellProcesses.values) {
      proc.kill();
    }
    _runningShellProcesses.clear();
    _cancelledShellEntryIds.clear();
  }
}
