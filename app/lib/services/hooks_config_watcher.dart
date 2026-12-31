import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Debounce window coalescing rapid OS file-system event bursts emitted by
/// editors during atomic save-and-rename writes (`tmp -> rename -> modify`)
/// into a single `hooks.json` reload.
const Duration hooksConfigWatchDebounce = Duration(milliseconds: 180);

/// Normalized OS filesystem event kind observed by [HooksConfigFileWatcher].
enum HooksWatchEventKind { create, modify, delete, move }

/// Minimal value representation of an OS [FileSystemEvent] so watcher logic
/// and fault-injection tests remain decoupled from `dart:io`'s `final` event
/// subclasses (`PLG-5`).
final class HooksWatchEvent {
  const HooksWatchEvent({
    required this.kind,
    required this.path,
    this.destination,
  });

  factory HooksWatchEvent.fromFileSystemEvent(FileSystemEvent event) =>
      switch (event) {
        FileSystemCreateEvent(:final path) => HooksWatchEvent(
          kind: HooksWatchEventKind.create,
          path: path,
        ),
        FileSystemModifyEvent(:final path) => HooksWatchEvent(
          kind: HooksWatchEventKind.modify,
          path: path,
        ),
        FileSystemDeleteEvent(:final path) => HooksWatchEvent(
          kind: HooksWatchEventKind.delete,
          path: path,
        ),
        FileSystemMoveEvent(:final path, :final destination) => HooksWatchEvent(
          kind: HooksWatchEventKind.move,
          path: path,
          destination: destination,
        ),
      };

  final HooksWatchEventKind kind;
  final String path;
  final String? destination;
}

/// Factory returning a non-recursive filesystem event stream for [dirPath].
typedef DirectoryWatchStreamFactory =
    Stream<HooksWatchEvent> Function(String dirPath);

/// Callback invoked once when an OS directory watch stream latches into a
/// failed state (e.g., Win32 `errno 5` or inotify `ENOSPC`) so callers can
/// surface degradation diagnostics and rely on manual reload to re-arm.
typedef DirectoryWatchErrorCallback =
    void Function(String dirPath, Object error);

/// Three-state directory existence probe so watcher reconciliation can
/// distinguish a confirmed missing directory from a transient
/// [FileSystemException] (such as Win32 `STATUS_DELETE_PENDING` /
/// `OS Error: Access is denied, errno 5`).
enum _DirectoryProbeState { exists, missing, probeFailed }

/// Event-driven OS file-system watcher for a single declarative `hooks.json`
/// configuration file (`PLG-5`).
///
/// Architectural invariants:
/// - **Strictly event-driven (zero polling):** uses OS [Directory.watch]
///   streams only; never starts background periodic timers.
/// - **Atomic-save resilience:** watches the target's parent directory
///   (`recursive: false`) and filters events by target basename against both
///   [HooksWatchEvent.path] and [HooksWatchEvent.destination] so editor
///   temp-file rename replacements are observed reliably on Windows, macOS,
///   and Linux.
/// - **Directory lifecycle & Win32 `errno 5` safety:** when the target
///   directory is missing, deleted, replaced, or enters Win32
///   `STATUS_DELETE_PENDING` (`errno 5`), releases the child handle immediately
///   and monitors the immediate ancestor directory for creation/recreation of
///   the target directory.
/// - **Bounded failure latch:** if a directory watch stream fails or closes
///   while the directory still exists, latches failure, reports the reason
///   once via [onWatchError], and stops retrying until the directory is
///   confirmed absent, recreated, or explicitly reconciled by a user action.
final class HooksConfigFileWatcher {
  HooksConfigFileWatcher({
    required String filePath,
    required this.onChange,
    this.debounce = hooksConfigWatchDebounce,
    this.keepAncestorWatchWhenTargetExists = false,
    this.onWatchError,
    DirectoryWatchStreamFactory? watchDirectory,
    @visibleForTesting bool? caseInsensitiveMatch,
    @visibleForTesting bool Function(String dirPath)? directoryExistsSync,
  }) : _targetFileName = p.basename(p.normalize(filePath)),
       _targetDirPath = p.dirname(p.normalize(filePath)),
       _targetDirName = p.basename(p.dirname(p.normalize(filePath))),
       _ancestorDirPath = _resolveAncestorDirPath(
         p.dirname(p.normalize(filePath)),
       ),
       _watchDirectory = watchDirectory ?? _defaultWatchDirectory,
       _caseInsensitive = caseInsensitiveMatch ?? Platform.isWindows,
       _directoryExistsSync =
           directoryExistsSync ?? _defaultDirectoryExistsSync;

  final String _targetFileName;
  final String _targetDirPath;
  final String _targetDirName;
  final String? _ancestorDirPath;
  final VoidCallback onChange;
  final Duration debounce;
  final bool keepAncestorWatchWhenTargetExists;
  final DirectoryWatchErrorCallback? onWatchError;
  final DirectoryWatchStreamFactory _watchDirectory;
  final bool _caseInsensitive;
  final bool Function(String dirPath) _directoryExistsSync;

  StreamSubscription<HooksWatchEvent>? _targetDirSub;
  StreamSubscription<HooksWatchEvent>? _ancestorSub;
  int _targetEpoch = 0;
  int _ancestorEpoch = 0;

  /// Latched when watching [_targetDirPath] throws or terminates with
  /// error/done so reconciliation never spins in an unbounded attach/error
  /// loop while the directory remains unreadable.
  bool _targetDirWatchFailed = false;

  /// Latched when watching [_ancestorDirPath] throws or terminates with
  /// error/done.
  bool _ancestorWatchFailed = false;

  Timer? _debounceTimer;
  bool _disposed = false;

  /// True while at least one OS directory watch subscription is active.
  bool get isWatching => _targetDirSub != null || _ancestorSub != null;

  /// True while the immediate parent directory of the target file is actively
  /// watched.
  @visibleForTesting
  bool get isWatchingTargetDir => _targetDirSub != null;

  /// True while the ancestor directory is actively watched for target
  /// directory lifecycle events.
  @visibleForTesting
  bool get isWatchingAncestorDir => _ancestorSub != null;

  /// True after [dispose] has been called.
  @visibleForTesting
  bool get isDisposed => _disposed;

  /// Starts watching the target file (or its ancestor directory if the parent
  /// directory does not yet exist).
  void start() {
    reconcile(resetFailureLatch: true);
  }

  /// Reconciles active OS directory watch subscriptions against current disk
  /// state.
  ///
  /// Pass `resetFailureLatch: true` only on explicit user actions (e.g.
  /// initial load, manual reload, workspace switch, or creating the config
  /// directory) so persistent OS watcher faults stay latched during automatic
  /// reloads.
  void reconcile({bool resetFailureLatch = false}) {
    if (_disposed) return;
    if (resetFailureLatch) {
      _targetDirWatchFailed = false;
      _ancestorWatchFailed = false;
    }

    final probe = _probeDirectorySync(_targetDirPath);
    switch (probe) {
      case _DirectoryProbeState.exists:
        if (_targetDirSub == null && !_targetDirWatchFailed) {
          _attachTargetDirSub();
        }
        if (keepAncestorWatchWhenTargetExists || _targetDirSub == null) {
          _ensureAncestorSub();
        } else {
          _detachAncestorSub();
        }
      case _DirectoryProbeState.missing:
        // Directory is confirmed absent: release any child handle and clear a
        // prior failure latch so future directory creation attaches cleanly.
        _detachTargetDirSub();
        _targetDirWatchFailed = false;
        _ensureAncestorSub();
      case _DirectoryProbeState.probeFailed:
        // Release the child handle immediately so Windows can complete pending
        // directory deletion (STATUS_DELETE_PENDING / errno 5), while
        // preserving any failure latch.
        _detachTargetDirSub();
        _ensureAncestorSub();
    }
  }

  /// Synchronously cancels pending debounce timers and detaches all OS watch
  /// subscriptions. Safe to call multiple times.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _detachTargetDirSub();
    _detachAncestorSub();
  }

  void _attachTargetDirSub() {
    _detachTargetDirSub();
    if (_disposed || _targetDirWatchFailed) return;
    final epoch = ++_targetEpoch;
    try {
      _targetDirSub = _watchDirectory(_targetDirPath).listen(
        (event) {
          if (_disposed || _targetEpoch != epoch) return;
          if (_matchesEventTarget(event, _targetFileName)) {
            _scheduleChange();
          }
        },
        onError: (Object error) {
          if (_disposed || _targetEpoch != epoch) return;
          _failTargetDirWatch(error, scheduleChange: true);
        },
        onDone: () {
          if (_disposed || _targetEpoch != epoch) return;
          _failTargetDirWatch(
            StateError('Directory watch stream closed unexpectedly'),
            scheduleChange: true,
          );
        },
        cancelOnError: true,
      );
    } catch (error) {
      // TOCTOU race (e.g., Win32 STATUS_DELETE_PENDING errno 5 or ENOENT
      // between existsSync and watch) or persistent permission denial: latch
      // failure and fall back to ancestor watcher so no spin loop can occur.
      _failTargetDirWatch(error, scheduleChange: false);
    }
  }

  void _failTargetDirWatch(Object error, {required bool scheduleChange}) {
    final newlyLatched = !_targetDirWatchFailed;
    _targetDirWatchFailed = true;
    _detachTargetDirSub();
    _ensureAncestorSub();
    if (newlyLatched) {
      onWatchError?.call(_targetDirPath, error);
    }
    if (scheduleChange) {
      _scheduleChange();
    }
  }

  void _ensureAncestorSub() {
    final ancestor = _ancestorDirPath;
    if (_disposed ||
        ancestor == null ||
        _ancestorSub != null ||
        _ancestorWatchFailed) {
      return;
    }
    if (_probeDirectorySync(ancestor) != _DirectoryProbeState.exists) {
      return;
    }
    final epoch = ++_ancestorEpoch;
    try {
      _ancestorSub = _watchDirectory(ancestor).listen(
        (event) {
          if (_disposed || _ancestorEpoch != epoch) return;
          if (!_matchesEventTarget(event, _targetDirName)) return;

          final isRemoval =
              event.kind == HooksWatchEventKind.delete ||
              (event.kind == HooksWatchEventKind.move &&
                  _matchesFileName(event.path, _targetDirName) &&
                  (event.destination == null ||
                      !_matchesFileName(event.destination!, _targetDirName)));
          if (isRemoval) {
            _detachTargetDirSub();
            _targetDirWatchFailed = false;
            _scheduleChange();
            return;
          }

          if (event.kind == HooksWatchEventKind.modify) {
            // Ignore directory mtime noise when the child directory is
            // already watched directly or its watch failure is latched.
            if (_targetDirSub != null || _targetDirWatchFailed) {
              return;
            }
            reconcile();
            if (_targetDirSub != null) {
              _scheduleChange();
            }
            return;
          }

          // Create or move-into for _targetDirName: detach any stale child
          // handle (e.g. replaced inode or out-of-order stream close), clear
          // the failure latch, re-attach to the new directory, and schedule
          // reload so files written immediately after mkdir/rename are never
          // missed.
          _detachTargetDirSub();
          _targetDirWatchFailed = false;
          reconcile();
          _scheduleChange();
        },
        onError: (Object error) {
          if (_disposed || _ancestorEpoch != epoch) return;
          _failAncestorWatch(ancestor, error);
        },
        onDone: () {
          if (_disposed || _ancestorEpoch != epoch) return;
          _failAncestorWatch(
            ancestor,
            StateError('Ancestor directory watch stream closed unexpectedly'),
          );
        },
        cancelOnError: true,
      );
    } catch (error) {
      _failAncestorWatch(ancestor, error);
    }
  }

  void _failAncestorWatch(String ancestorDir, Object error) {
    final newlyLatched = !_ancestorWatchFailed;
    _ancestorWatchFailed = true;
    _detachAncestorSub();
    if (newlyLatched) {
      onWatchError?.call(ancestorDir, error);
    }
  }

  void _detachTargetDirSub() {
    _targetEpoch++;
    final sub = _targetDirSub;
    _targetDirSub = null;
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }
  }

  void _detachAncestorSub() {
    _ancestorEpoch++;
    final sub = _ancestorSub;
    _ancestorSub = null;
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }
  }

  void _scheduleChange() {
    if (_disposed) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounce, () {
      _debounceTimer = null;
      if (_disposed) return;
      onChange();
    });
  }

  bool _matchesEventTarget(HooksWatchEvent event, String expectedBaseName) {
    if (_matchesFileName(event.path, expectedBaseName)) {
      return true;
    }
    if (event.kind == HooksWatchEventKind.move) {
      final dest = event.destination;
      if (dest != null &&
          dest.isNotEmpty &&
          _matchesFileName(dest, expectedBaseName)) {
        return true;
      }
    }
    return false;
  }

  bool _matchesFileName(String candidatePath, String expectedBaseName) =>
      matchesFileName(
        candidatePath,
        expectedBaseName,
        caseInsensitive: _caseInsensitive,
      );

  /// Matches [candidatePath]'s basename against [expectedBaseName], honoring
  /// Windows case-insensitive filesystem semantics when [caseInsensitive] is
  /// true.
  @visibleForTesting
  static bool matchesFileName(
    String candidatePath,
    String expectedBaseName, {
    bool? caseInsensitive,
  }) {
    if (candidatePath.isEmpty || expectedBaseName.isEmpty) return false;
    final base = p.basename(candidatePath);
    if (caseInsensitive ?? Platform.isWindows) {
      return base.toLowerCase() == expectedBaseName.toLowerCase();
    }
    return base == expectedBaseName;
  }

  _DirectoryProbeState _probeDirectorySync(String dirPath) {
    try {
      return _directoryExistsSync(dirPath)
          ? _DirectoryProbeState.exists
          : _DirectoryProbeState.missing;
    } on FileSystemException {
      return _DirectoryProbeState.probeFailed;
    }
  }

  static bool _defaultDirectoryExistsSync(String dirPath) =>
      Directory(dirPath).existsSync();

  static Stream<HooksWatchEvent> _defaultWatchDirectory(String dirPath) =>
      Directory(
        dirPath,
      ).watch(recursive: false).map(HooksWatchEvent.fromFileSystemEvent);

  static String? _resolveAncestorDirPath(String dirPath) {
    final parent = p.dirname(dirPath);
    return p.equals(parent, dirPath) ? null : parent;
  }
}
