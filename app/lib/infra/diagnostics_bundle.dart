import 'dart:io';

import 'package:acp/acp.dart';

import '../agents/agent_detector.dart';
import '../agents/agent_registry.dart';
import 'app_paths.dart';
import 'log_buffer.dart';

/// Deterministic redactor stripping API keys, tokens, JWTs, auth headers,
/// emails, and user home-directory usernames from diagnostic reports.
abstract final class DiagnosticsRedactor {
  static final RegExp _bearerPattern = RegExp(
    r'(Bearer\s+)[A-Za-z0-9._~+/=-]{8,}',
    caseSensitive: false,
  );
  static final RegExp _jwtPattern = RegExp(
    r'\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b',
  );
  static final RegExp _knownKeyPattern = RegExp(
    r'\b(?:sk-(?:proj-|ant-|live-|test-)?[A-Za-z0-9_-]{16,}|xai-[A-Za-z0-9_-]{16,}|AIza[0-9A-Za-z_-]{20,}|gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,})\b',
  );
  static final RegExp _jsonSecretFieldPattern = RegExp(
    r'("(?:api[_-]?key|access[_-]?token|refresh[_-]?token|id[_-]?token|auth[_-]?token|token|authorization|password|secret|cookie|set-cookie|client[_-]?secret|x-api-key)"\s*:\s*")([^"]*)(")',
    caseSensitive: false,
  );
  static final RegExp _kvSecretPattern = RegExp(
    r'\b((?:OPENAI|ANTHROPIC|GEMINI|GOOGLE|XAI|GROK|GITHUB|API|AUTH|ACCESS|REFRESH|SECRET)_[A-Z0-9_]*(?:KEY|TOKEN|SECRET|PASSWORD)\s*=\s*)([^\s,;"]+)',
    caseSensitive: false,
  );
  static final RegExp _emailPattern = RegExp(
    r'\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b',
  );
  static final RegExp _winUserHomePattern = RegExp(
    r'([A-Za-z]:\\Users\\)[^\\/\s"]+',
    caseSensitive: false,
  );
  static final RegExp _winUserHomeSlashPattern = RegExp(
    r'([A-Za-z]:/Users/)[^\\/\s"]+',
    caseSensitive: false,
  );
  static final RegExp _macHomePattern = RegExp(r'(/Users/)[^/\s"]+');
  static final RegExp _linuxHomePattern = RegExp(r'(/home/)[^/\s"]+');

  /// Sanitizes [input] so it is safe to paste into bug reports or GitHub issues.
  static String redact(String input, {String? homeDirectory}) {
    var out = input;
    if (homeDirectory != null && homeDirectory.trim().isNotEmpty) {
      final home = homeDirectory.trim();
      out = out.replaceAll(home, '~');
      final altSlash = home.replaceAll('\\', '/');
      if (altSlash != home) {
        out = out.replaceAll(altSlash, '~');
      }
    }
    out = out.replaceAllMapped(_bearerPattern, (m) => '${m.group(1)}<redacted>');
    out = out.replaceAll(_jwtPattern, '<redacted-jwt>');
    out = out.replaceAll(_knownKeyPattern, '<redacted-key>');
    out = out.replaceAllMapped(
      _jsonSecretFieldPattern,
      (m) => '${m.group(1)}<redacted>${m.group(3)}',
    );
    out = out.replaceAllMapped(
      _kvSecretPattern,
      (m) => '${m.group(1)}<redacted>',
    );
    out = out.replaceAll(_emailPattern, '<redacted-email>');
    out = out.replaceAllMapped(
      _winUserHomePattern,
      (m) => '${m.group(1)}<user>',
    );
    out = out.replaceAllMapped(
      _winUserHomeSlashPattern,
      (m) => '${m.group(1)}<user>',
    );
    out = out.replaceAllMapped(_macHomePattern, (m) => '${m.group(1)}<user>');
    out = out.replaceAllMapped(_linuxHomePattern, (m) => '${m.group(1)}<user>');
    return out;
  }
}

/// Minimal session snapshot projection accepted by [DiagnosticsBundleBuilder].
///
/// Origin: ADR 0010 (Phase 1) — decouples `infra/diagnostics_bundle.dart` from
/// `session/transcript_models.dart`.
final class DiagnosticsSessionSummary {
  const DiagnosticsSessionSummary({
    required this.id,
    required this.agentProfileId,
    required this.statusName,
    required this.hasWorkspace,
    required this.workspacePath,
    required this.entryCount,
    required this.diffCount,
    required this.planStepCount,
    this.modelLabel,
    this.activeGoal,
    this.lastErrorMessage,
  });

  final String id;
  final String agentProfileId;
  final String? modelLabel;
  final String statusName;
  final bool hasWorkspace;
  final String workspacePath;
  final int entryCount;
  final int diffCount;
  final int planStepCount;
  final GoalSnapshot? activeGoal;
  final String? lastErrorMessage;
}

/// Builds a redacted, Markdown-formatted diagnostics bundle covering app
/// environment, registered ACP agents, capabilities, storage/log files, active
/// session summary, and recent sanitized stderr/ACP logs.
abstract final class DiagnosticsBundleBuilder {
  static const String appVersion = '1.0.0-rc.7+7';

  static String build({
    required LogBuffer logBuffer,
    AgentRegistry? agentRegistry,
    DiagnosticsSessionSummary? activeSession,
    int maxLogLines = 200,
    DateTime? now,
    String? homeDirectory,
  }) {
    final timestamp = (now ?? DateTime.now()).toUtc().toIso8601String();
    final home = homeDirectory ?? AppPaths.userHomeDir();
    final buf = StringBuffer()
      ..writeln('# Polyglot Diagnostics Bundle')
      ..writeln()
      ..writeln('- **Generated (UTC):** $timestamp')
      ..writeln('- **App version:** $appVersion')
      ..writeln(
        '- **Platform:** ${Platform.operatingSystem} '
        '(${Platform.operatingSystemVersion})',
      )
      ..writeln('- **Dart runtime:** ${Platform.version.split(' ').first}')
      ..writeln('- **CPU cores:** ${Platform.numberOfProcessors}');

    final stats = agentRegistry?.readStorageStats();
    final sink = logBuffer.fileSink;
    buf
      ..writeln()
      ..writeln('## Storage & Logs');
    if (stats != null) {
      buf
        ..writeln('- **Database:** `${stats.databasePath}` (${_fmtBytes(stats.fileSizeBytes)})')
        ..writeln(
          '- **Counts:** ${stats.sessionCount} sessions · '
          '${stats.agentCount} agents · ${stats.cachedModelCount} cached models',
        );
    }
    if (sink != null) {
      final files = sink.listLogFilesSync();
      final totalBytes = sink.totalBytesSync();
      buf.writeln(
        '- **Rolling logs:** `${sink.logsDirPath}` '
        '(${files.length} files, ${_fmtBytes(totalBytes)})',
      );
    } else {
      buf.writeln('- **In-memory log buffer:** ${logBuffer.entries.length} entries');
    }

    if (agentRegistry != null) {
      buf
        ..writeln()
        ..writeln('## Registered Agents');
      for (final profile in agentRegistry.profiles) {
        final det = agentRegistry.detectionFor(profile.id);
        final cached = agentRegistry.capabilitiesFor(profile.id);
        final installed = det?.installed == true ? 'installed' : 'not found';
        final ver = det?.version ?? 'unknown';
        final auth = switch (det?.authStatus) {
          AgentAuthStatus.signedIn => 'signed in',
          AgentAuthStatus.notSignedIn => 'signed out',
          _ => 'unknown',
        };
        final models = cached?.modelCount ?? 0;
        final cmds = cached?.commands.length ?? 0;
        final caps = <String>[
          if (cached?.capabilities.sessionCapabilities.resume == true) 'resume',
          if (cached?.capabilities.loadSession == true ||
              cached?.capabilities.sessionCapabilities.load == true)
            'load',
          if (cached?.capabilities.promptCapabilities.image == true) 'image',
        ];
        buf.writeln(
          '- **${profile.name}** (`${profile.id}`, `${profile.commandSummary}`): '
          '$installed · version `$ver` · auth: $auth · '
          '$models models · $cmds commands'
          '${caps.isNotEmpty ? ' · caps: ${caps.join(', ')}' : ''}',
        );
      }
    }

    if (activeSession != null) {
      buf
        ..writeln()
        ..writeln('## Active Session')
        ..writeln('- **Session ID:** `${activeSession.id}`')
        ..writeln('- **Agent:** `${activeSession.agentProfileId}`')
        ..writeln(
          '- **Model:** `${activeSession.modelLabel ?? 'default'}`',
        )
        ..writeln('- **Status:** `${activeSession.statusName}`')
        ..writeln(
          '- **Workspace:** `${activeSession.hasWorkspace ? activeSession.workspacePath : '(none)'}`',
        )
        ..writeln(
          '- **Entries / Diffs / Plan:** '
          '${activeSession.entryCount} entries · '
          '${activeSession.diffCount} files · '
          '${activeSession.planStepCount} plan steps',
        );
      if (activeSession.activeGoal != null) {
        final g = activeSession.activeGoal!;
        buf.writeln(
          '- **Goal:** `${g.status.wireValue}`'
          '${g.phase != null ? ' (phase: ${g.phase})' : ''}'
          '${g.tokensUsed != null ? ' · ${g.tokensUsed} tok' : ''}'
          '${g.timeUsedSeconds != null ? ' · ${g.timeUsedSeconds}s' : ''}',
        );
      }
      if (activeSession.lastErrorMessage != null) {
        buf.writeln('- **Last error:** ${activeSession.lastErrorMessage}');
      }
    }

    var recentLogs = logBuffer.formatDiagnostics(maxLines: maxLogLines).trim();
    if (recentLogs.isEmpty && sink != null) {
      recentLogs = sink.readRecentTailSync(maxBytes: 32 * 1024).trim();
    }
    buf
      ..writeln()
      ..writeln('## Recent Logs (Redacted)')
      ..writeln('```text')
      ..writeln(recentLogs.isEmpty ? '(no log entries recorded)' : recentLogs)
      ..writeln('```');

    return DiagnosticsRedactor.redact(buf.toString(), homeDirectory: home);
  }

  static String _fmtBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '$bytes B';
  }
}
