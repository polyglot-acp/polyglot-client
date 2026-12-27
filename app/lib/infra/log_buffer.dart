import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import 'host_memory_governance.dart';
import 'rolling_log_sink.dart';

/// Origin category for an entry in [LogBuffer].
enum LogSource { app, stderr, acpIn, acpOut }

/// Single timestamped diagnostic log record.
final class LogEntry {
  const LogEntry({
    required this.timestamp,
    required this.source,
    required this.message,
    this.tag,
  });

  final DateTime timestamp;
  final LogSource source;
  final String message;
  final String? tag;

  /// Formats this entry as a single readable diagnostic line.
  String formatLine() {
    final ts = timestamp.toIso8601String();
    final label = switch (source) {
      LogSource.app => 'APP',
      LogSource.stderr => 'STDERR',
      LogSource.acpIn => 'ACP<<<',
      LogSource.acpOut => 'ACP>>>',
    };
    final prefix = tag != null ? '[$ts] [$label:$tag]' : '[$ts] [$label]';
    return '$prefix $message';
  }
}

/// Bounded in-memory log buffer backing the Log tab, rolling disk logs, and
/// redacted diagnostics export.
final class LogBuffer extends ChangeNotifier implements HostMemoryParticipant {
  LogBuffer({
    this.maxEntries = 2000,
    DateTime Function()? clock,
    this.fileSink,
  }) : _clock = clock ?? DateTime.now;

  final int maxEntries;
  final DateTime Function() _clock;

  /// Optional rolling disk sink receiving every appended log line.
  final RollingFileLogSink? fileSink;
  final ListQueue<LogEntry> _entries = ListQueue<LogEntry>();

  /// Snapshot of stored log entries in chronological order.
  List<LogEntry> get entries => List<LogEntry>.unmodifiable(_entries);

  /// Appends a log entry, evicting the oldest entry if over [maxEntries].
  void add(
    LogSource source,
    String message, {
    String? tag,
    DateTime? timestamp,
  }) {
    if (_entries.length >= maxEntries) {
      _entries.removeFirst();
    }
    final entry = LogEntry(
      timestamp: timestamp ?? _clock(),
      source: source,
      message: message,
      tag: tag,
    );
    _entries.addLast(entry);
    fileSink?.appendLine(entry.formatLine());
    notifyListeners();
  }

  /// Clears all buffered in-memory entries.
  void clear() {
    if (_entries.isEmpty) return;
    _entries.clear();
    notifyListeners();
  }

  /// Renders all entries as plain text for diagnostics copy/export.
  String formatDiagnostics({int? maxLines}) {
    if (maxLines != null && maxLines > 0 && _entries.length > maxLines) {
      return _entries
          .skip(_entries.length - maxLines)
          .map((entry) => entry.formatLine())
          .join('\n');
    }
    return _entries.map((entry) => entry.formatLine()).join('\n');
  }

  @override
  String get memoryParticipantId => 'log_buffer';

  @override
  List<HostMemoryBudget> collectMemoryBudgets() => <HostMemoryBudget>[
    HostMemoryBudget(
      metric: 'entries',
      current: _entries.length,
      maxAllowed: maxEntries,
    ),
  ];

  @override
  void dispose() {
    final sink = fileSink;
    if (sink != null) {
      unawaited(sink.close());
    }
    super.dispose();
  }
}
