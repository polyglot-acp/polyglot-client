import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Asynchronous, size-capped rolling file log sink (`polyglot.log`,
/// `polyglot.1.log` … `polyglot.<N-1>.log`).
///
/// Defaults to **5 × 2 MB** rolling files under `<appDataDir>/logs/` with
/// fail-open error handling so disk errors never disrupt the UI or ACP stream.
final class RollingFileLogSink {
  RollingFileLogSink({
    required this.logsDirPath,
    this.baseFileName = 'polyglot.log',
    this.maxFileBytes = 2 * 1024 * 1024,
    this.maxFiles = 5,
  }) : assert(maxFileBytes > 0),
       assert(maxFiles >= 1);

  final String logsDirPath;
  final String baseFileName;
  final int maxFileBytes;
  final int maxFiles;

  final List<String> _pendingLines = <String>[];
  bool _draining = false;
  bool _closed = false;
  Completer<void>? _idleCompleter;

  /// Active (newest) log file path.
  String get activeFilePath => p.join(logsDirPath, baseFileName);

  /// Path for rotated index [index] (`0` is active file, `1..maxFiles-1` are older).
  String filePathForIndex(int index) {
    if (index <= 0) return activeFilePath;
    final ext = p.extension(baseFileName);
    final stem = p.basenameWithoutExtension(baseFileName);
    return p.join(logsDirPath, '$stem.$index$ext');
  }

  /// Enqueues [line] for non-blocking append to the rolling log file.
  void appendLine(String line) {
    if (_closed) return;
    _pendingLines.add(line);
    if (!_draining) {
      _draining = true;
      _idleCompleter ??= Completer<void>();
      unawaited(_drainLoop());
    }
  }

  /// Waits for all currently queued log lines to be flushed to disk.
  Future<void> flush() async {
    final waiter = _idleCompleter;
    if (waiter != null && !waiter.isCompleted) {
      await waiter.future;
    }
  }

  /// Lists existing log files from newest (`polyglot.log`) to oldest.
  List<File> listLogFilesSync() {
    final files = <File>[];
    for (var i = 0; i < maxFiles; i++) {
      final f = File(filePathForIndex(i));
      if (f.existsSync()) files.add(f);
    }
    return List<File>.unmodifiable(files);
  }

  /// Computes total bytes occupied across all rolling log files.
  int totalBytesSync() {
    var total = 0;
    for (final f in listLogFilesSync()) {
      try {
        total += f.lengthSync();
      } catch (_) {}
    }
    return total;
  }

  /// Reads the trailing [maxBytes] across the active (and optionally previous)
  /// rolling log files for diagnostics bundles.
  String readRecentTailSync({int maxBytes = 64 * 1024}) {
    try {
      final active = File(activeFilePath);
      if (!active.existsSync()) return '';
      final chunks = <String>[];
      var remaining = maxBytes;

      // Read active file first; if smaller than maxBytes, prepend tail of .1.log.
      final activeContent = active.readAsStringSync();
      if (activeContent.length >= remaining) {
        return activeContent.substring(activeContent.length - remaining);
      }
      chunks.add(activeContent);
      remaining -= activeContent.length;

      if (maxFiles > 1 && remaining > 0) {
        final prev = File(filePathForIndex(1));
        if (prev.existsSync()) {
          final prevContent = prev.readAsStringSync();
          final slice = prevContent.length > remaining
              ? prevContent.substring(prevContent.length - remaining)
              : prevContent;
          chunks.insert(0, slice);
        }
      }
      return chunks.join('');
    } catch (_) {
      return '';
    }
  }

  /// Flushes pending writes and stops accepting new lines.
  Future<void> close() async {
    _closed = true;
    await flush();
  }

  Future<void> _drainLoop() async {
    try {
      final dir = Directory(logsDirPath);
      if (!dir.existsSync()) {
        await dir.create(recursive: true);
      }
      while (_pendingLines.isNotEmpty) {
        final batch = List<String>.of(_pendingLines);
        _pendingLines.clear();
        final payload = '${batch.join('\n')}\n';
        await _writeWithRotation(payload);
      }
    } catch (_) {
      // Fail-open: never crash app or block UI on log I/O failures.
      _pendingLines.clear();
    } finally {
      _draining = false;
      final waiter = _idleCompleter;
      _idleCompleter = null;
      if (waiter != null && !waiter.isCompleted) {
        waiter.complete();
      }
    }
  }

  Future<void> _writeWithRotation(String payload) async {
    final active = File(activeFilePath);
    final payloadBytes = payload.length;
    var currentSize = 0;
    if (active.existsSync()) {
      try {
        currentSize = await active.length();
      } catch (_) {
        currentSize = 0;
      }
    }
    if (currentSize > 0 && currentSize + payloadBytes > maxFileBytes) {
      await _rotateFiles();
    }
    await active.writeAsString(payload, mode: FileMode.append, flush: true);
  }

  Future<void> _rotateFiles() async {
    if (maxFiles <= 1) {
      final active = File(activeFilePath);
      if (active.existsSync()) {
        try {
          await active.delete();
        } catch (_) {}
      }
      return;
    }

    // Delete oldest file if present.
    final oldest = File(filePathForIndex(maxFiles - 1));
    if (oldest.existsSync()) {
      try {
        await oldest.delete();
      } catch (_) {}
    }

    // Shift i -> i+1 from newest-but-one down to active (0).
    for (var i = maxFiles - 2; i >= 0; i--) {
      final src = File(filePathForIndex(i));
      if (!src.existsSync()) continue;
      final dstPath = filePathForIndex(i + 1);
      final dst = File(dstPath);
      if (dst.existsSync()) {
        try {
          await dst.delete();
        } catch (_) {}
      }
      try {
        await src.rename(dstPath);
      } catch (_) {
        // Fallback if Windows briefly holds a handle.
        try {
          await src.copy(dstPath);
          await src.delete();
        } catch (_) {}
      }
    }
  }
}
