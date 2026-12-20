import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../infra/diagnostics_bundle.dart';
import '../infra/log_buffer.dart';
import '../session/hooks/declarative_hook_runner.dart';
import '../session/hooks/hook_config_models.dart';
import '../session/hooks/hook_hmac.dart';
import '../session/hooks/hook_models.dart';
import '../session/hooks/session_hook_pipeline.dart';

/// Maximum number of recent redacted hook execution traces retained in memory
/// for the Settings Hooks diagnostics viewer.
const int maxRetainedHookDiagnostics = 100;

/// Maximum `hooks.json` file size read from disk (`1 MiB`) to prevent OOM when
/// opening an untrusted repository containing an oversized `.polyglot/hooks.json`.
const int maxHooksConfigFileBytes = 1024 * 1024;

/// Snapshot of a discovered workspace-local `.polyglot/hooks.json` file and
/// its SHA-256 trust state (`ADR 0008 §4`).
final class WorkspaceHooksSnapshot {
  const WorkspaceHooksSnapshot({
    required this.workspacePath,
    required this.filePath,
    required this.contentSha256,
    required this.rules,
    required this.isTrusted,
    this.warnings = const <String>[],
  });

  final String workspacePath;
  final String filePath;
  final String contentSha256;
  final List<HookRuleConfig> rules;
  final bool isTrusted;
  final List<String> warnings;

  /// True when this workspace declares at least one enabled hook (`command` or
  /// `http`) that is currently blocked awaiting explicit SHA-256 user approval.
  bool get hasUntrustedHooks => !isTrusted && rules.any((r) => r.enabled);

  /// Compatibility alias for [hasUntrustedHooks].
  bool get hasUntrustedCommandHooks => hasUntrustedHooks;
}

/// Manages declarative user-level (`<appDataDir>/hooks.json`) and workspace-level
/// (`<workspace>/.polyglot/hooks.json`) lifecycle hooks, persisted workspace
/// SHA-256 trust approvals (`hook_trust.json`), hot synchronization into
/// [SessionHookPipeline], and redacted execution diagnostics (`ADR 0008 M3`).
final class HooksConfigService extends ChangeNotifier {
  HooksConfigService({
    required this.userConfigFilePath,
    required this.trustStoreFilePath,
    required this.pipeline,
    this.builtinRunners = const <LifecycleHookRunner>[],
    this.logBuffer,
    this.baseEnvironment,
    this.allowedHttpHosts = const <String>[],
    this.httpClientFactory,
    this.onPipelineSynced,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    pipeline.onExecution = _handleExecutionRecord;
  }

  final String userConfigFilePath;
  final String trustStoreFilePath;
  final SessionHookPipeline pipeline;
  final List<LifecycleHookRunner> builtinRunners;
  final LogBuffer? logBuffer;
  final Map<String, String>? baseEnvironment;
  final List<String> allowedHttpHosts;
  final HttpClient Function()? httpClientFactory;

  /// Invoked whenever the effective [pipeline] runner list is rebuilt (startup
  /// load, workspace switch, rule edit, trust change) so live Rust sessions
  /// immediately receive updated `hookSubscriptions` (`ADR 0008 M3`).
  final VoidCallback? onPipelineSynced;

  final DateTime Function() _clock;

  HookConfigDocument _userDocument = HookConfigDocument.empty;
  List<String> _userWarnings = const <String>[];
  final Map<String, WorkspaceHookTrustEntry> _trustByNormalizedPath =
      <String, WorkspaceHookTrustEntry>{};
  String? _activeWorkspacePath;
  bool _workspaceLoaded = false;
  WorkspaceHooksSnapshot? _workspaceSnapshot;
  final ListQueue<HookExecutionRecord> _recentExecutions =
      ListQueue<HookExecutionRecord>();
  Future<void> _ioChain = Future<void>.value();
  int _tempWriteCounter = 0;
  bool _disposed = false;

  List<HookRuleConfig> get userRules => _userDocument.hooks;
  List<String> get userWarnings => _userWarnings;
  String? get activeWorkspacePath => _activeWorkspacePath;
  WorkspaceHooksSnapshot? get workspaceSnapshot => _workspaceSnapshot;

  /// All declarative rules currently known (user rules followed by active
  /// workspace rules).
  List<HookRuleConfig> get allDeclarativeRules => List<HookRuleConfig>.unmodifiable(
    <HookRuleConfig>[
      ..._userDocument.hooks,
      ...?_workspaceSnapshot?.rules,
    ],
  );

  /// Recent redacted hook execution records (newest first).
  List<HookExecutionRecord> get recentExecutions =>
      List<HookExecutionRecord>.unmodifiable(
        _recentExecutions.toList(growable: false).reversed,
      );

  /// True when the active workspace contains `.polyglot/hooks.json` hooks
  /// waiting for explicit user SHA-256 trust approval.
  bool get hasPendingWorkspaceTrust =>
      _workspaceSnapshot?.hasUntrustedHooks ?? false;

  @override
  void dispose() {
    _disposed = true;
    if (pipeline.onExecution == _handleExecutionRecord) {
      pipeline.onExecution = null;
    }
    super.dispose();
  }

  void _safeNotifyListeners() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// Serializes disk read/write and workspace-switch operations so overlapping
  /// async calls never interleave trust-map clears or `.tmp` file writes.
  Future<T> _enqueueIo<T>(
    Future<T> Function() action, {
    T? disposedFallback,
    bool ignoreIfDisposed = false,
  }) {
    final completer = Completer<T>();
    _ioChain = _ioChain.then((_) async {
      if (_disposed) {
        if (ignoreIfDisposed) {
          completer.complete(disposedFallback as T);
        } else {
          completer.completeError(StateError('HooksConfigService disposed'));
        }
        return;
      }
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  /// Loads user `hooks.json`, persisted trust entries, and optional active
  /// workspace hooks, then synchronizes [pipeline].
  Future<void> load({String? workspacePath}) => _enqueueIo<void>(
    () async {
      if (workspacePath != null) {
        _activeWorkspacePath = _normalizeWorkspacePath(workspacePath);
      }
      await _loadTrustStore();
      await _loadUserConfig();
      await _loadActiveWorkspaceConfig();
      _workspaceLoaded = true;
      _syncPipeline();
      _safeNotifyListeners();
    },
    ignoreIfDisposed: true,
  );

  /// Updates the active workspace inspected for `.polyglot/hooks.json`.
  Future<void> setActiveWorkspace(String? workspacePath) =>
      _enqueueIo<void>(
        () async {
          final normalized = _normalizeWorkspacePath(workspacePath);
          if (_workspaceLoaded && normalized == _activeWorkspacePath) {
            return;
          }
          _activeWorkspacePath = normalized;
          await _loadActiveWorkspaceConfig();
          _workspaceLoaded = true;
          _syncPipeline();
          _safeNotifyListeners();
        },
        ignoreIfDisposed: true,
      );

  /// Reloads both user and active workspace `hooks.json` from disk.
  Future<void> reload() => load();

  /// Adds or replaces a user-level hook rule and persists `hooks.json`.
  Future<void> upsertUserRule(HookRuleConfig rule) =>
      _enqueueIo(() => _upsertUserRuleLocked(rule));

  Future<void> _upsertUserRuleLocked(HookRuleConfig rule) async {
    final error = rule.validate();
    if (error != null) {
      throw ArgumentError(error);
    }
    final normalizedRule = rule.copyWith(source: HookRuleSource.user);
    final next = List<HookRuleConfig>.of(_userDocument.hooks);
    final idx = next.indexWhere((r) => r.id == normalizedRule.id);
    if (idx >= 0) {
      next[idx] = normalizedRule;
    } else {
      next.add(normalizedRule);
    }
    _userDocument = HookConfigDocument(
      schemaVersion: hookConfigSchemaVersion,
      hooks: List<HookRuleConfig>.unmodifiable(next),
    );
    _userWarnings = const <String>[];
    await _saveUserConfig();
    _syncPipeline();
    _safeNotifyListeners();
  }

  /// Toggles a user-level hook rule on/off and persists `hooks.json`.
  Future<void> setUserRuleEnabled(String ruleId, bool enabled) =>
      _enqueueIo(() async {
        final idx = _userDocument.hooks.indexWhere((r) => r.id == ruleId);
        if (idx < 0) return;
        await _upsertUserRuleLocked(
          _userDocument.hooks[idx].copyWith(enabled: enabled),
        );
      });

  /// Deletes a user-level hook rule by [ruleId] and persists `hooks.json`.
  Future<void> deleteUserRule(String ruleId) => _enqueueIo(() async {
    final next = _userDocument.hooks
        .where((r) => r.id != ruleId)
        .toList(growable: false);
    if (next.length == _userDocument.hooks.length) return;
    _userDocument = HookConfigDocument(
      schemaVersion: hookConfigSchemaVersion,
      hooks: List<HookRuleConfig>.unmodifiable(next),
    );
    await _saveUserConfig();
    _syncPipeline();
    _safeNotifyListeners();
  });

  /// Ensures the user `hooks.json` file exists on disk so users can open and
  /// edit it directly in an external editor.
  Future<File> ensureUserConfigFileExists() => _enqueueIo(() async {
    final file = File(userConfigFilePath);
    if (!await file.exists()) {
      await file.parent.create(recursive: true);
      await file.writeAsString('${_userDocument.toPrettyJson()}\n');
    }
    return file;
  });

  /// Explicitly approves the current SHA-256 content digest of the active
  /// workspace's `.polyglot/hooks.json` file (`ADR 0008 §4`).
  Future<void> trustActiveWorkspaceHooks() => _enqueueIo(() async {
    final snap = _workspaceSnapshot;
    if (snap == null) return;
    final key = _trustMapKey(snap.workspacePath);
    _trustByNormalizedPath[key] = WorkspaceHookTrustEntry(
      workspacePath: snap.workspacePath,
      contentSha256: snap.contentSha256,
      trustedAtIso: _clock().toUtc().toIso8601String(),
    );
    await _saveTrustStore();
    _workspaceSnapshot = WorkspaceHooksSnapshot(
      workspacePath: snap.workspacePath,
      filePath: snap.filePath,
      contentSha256: snap.contentSha256,
      rules: snap.rules,
      isTrusted: true,
      warnings: snap.warnings,
    );
    _syncPipeline();
    _safeNotifyListeners();
  });

  /// Revokes previously granted trust for the active workspace's hooks.
  Future<void> revokeActiveWorkspaceTrust() => _enqueueIo(() async {
    final snap = _workspaceSnapshot;
    if (snap == null) return;
    _trustByNormalizedPath.remove(_trustMapKey(snap.workspacePath));
    await _saveTrustStore();
    _workspaceSnapshot = WorkspaceHooksSnapshot(
      workspacePath: snap.workspacePath,
      filePath: snap.filePath,
      contentSha256: snap.contentSha256,
      rules: snap.rules,
      isTrusted: false,
      warnings: snap.warnings,
    );
    _syncPipeline();
    _safeNotifyListeners();
  });

  /// Executes a single dry-run invocation against [rule] for Settings UI
  /// testing and returns the **redacted** [HookExecutionRecord].
  Future<HookExecutionRecord> testRule(HookRuleConfig rule) async {
    final event = rule.events.isNotEmpty
        ? rule.events.first
        : HookEventKind.beforePrompt;
    final snap = _workspaceSnapshot;
    final trusted =
        rule.source != HookRuleSource.workspace || (snap?.isTrusted ?? false);
    if (rule.source == HookRuleSource.workspace && !trusted) {
      final skipped = HookExecutionRecord(
        timestamp: _clock(),
        hookId: rule.id,
        source: rule.source,
        event: '${event.wireValue} (test)',
        outcome: HookExecutionOutcome.skippedUntrusted,
        durationMs: 0,
        summary: 'Trust workspace hooks before testing repository hooks.',
      );
      return _recordRedactedExecution(skipped, extraRule: rule);
    }

    HookExecutionRecord? capturedRedacted;
    final runner = DeclarativeHookRunner(
      rule: rule,
      isTrustedCallback: () => trusted,
      workspaceRootPath:
          rule.source == HookRuleSource.workspace ? snap?.workspacePath : null,
      defaultWorkingDirectory: _activeWorkspacePath,
      baseEnvironment: baseEnvironment,
      allowedHttpHosts: allowedHttpHosts,
      httpClientFactory: httpClientFactory,
      onExecution: (raw) {
        capturedRedacted = _recordRedactedExecution(raw, extraRule: rule);
      },
      clock: _clock,
    );
    final rawRecord = await runner.runDryRun(
      event: event,
      workspacePath: _activeWorkspacePath,
    );
    return capturedRedacted ?? _redactRecord(rawRecord, extraRule: rule);
  }

  /// Clears the in-memory recent executions list shown in Settings.
  void clearRecentExecutions() {
    if (_recentExecutions.isEmpty) return;
    _recentExecutions.clear();
    _safeNotifyListeners();
  }

  void _syncPipeline() {
    if (_disposed) return;
    final nextRunners = <LifecycleHookRunner>[...builtinRunners];
    for (final rule in _userDocument.hooks) {
      nextRunners.add(
        DeclarativeHookRunner(
          rule: rule,
          isTrustedCallback: () => true,
          defaultWorkingDirectory: _activeWorkspacePath,
          baseEnvironment: baseEnvironment,
          allowedHttpHosts: allowedHttpHosts,
          httpClientFactory: httpClientFactory,
          onExecution: _handleExecutionRecord,
          clock: _clock,
        ),
      );
    }
    final wsSnap = _workspaceSnapshot;
    if (wsSnap != null) {
      final pinnedWorkspacePath = wsSnap.workspacePath;
      final pinnedDigest = wsSnap.contentSha256;
      for (final rule in wsSnap.rules) {
        nextRunners.add(
          DeclarativeHookRunner(
            rule: rule,
            workspaceRootPath: pinnedWorkspacePath,
            isTrustedCallback: () {
              final current = _workspaceSnapshot;
              return current != null &&
                  current.workspacePath == pinnedWorkspacePath &&
                  current.contentSha256 == pinnedDigest &&
                  current.isTrusted;
            },
            defaultWorkingDirectory: pinnedWorkspacePath,
            baseEnvironment: baseEnvironment,
            allowedHttpHosts: allowedHttpHosts,
            httpClientFactory: httpClientFactory,
            onExecution: _handleExecutionRecord,
            clock: _clock,
          ),
        );
      }
    }
    pipeline.replaceRunners(nextRunners);
    onPipelineSynced?.call();
  }

  void _handleExecutionRecord(HookExecutionRecord raw) {
    if (_disposed) return;
    _recordRedactedExecution(raw);
  }

  HookExecutionRecord _recordRedactedExecution(
    HookExecutionRecord raw, {
    HookRuleConfig? extraRule,
  }) {
    final record = _redactRecord(raw, extraRule: extraRule);
    if (_recentExecutions.length >= maxRetainedHookDiagnostics) {
      _recentExecutions.removeFirst();
    }
    _recentExecutions.addLast(record);
    logBuffer?.add(
      LogSource.app,
      record.formatDiagnosticLine(),
      tag: 'hook',
      timestamp: record.timestamp,
    );
    _safeNotifyListeners();
    return record;
  }

  HookExecutionRecord _redactRecord(
    HookExecutionRecord raw, {
    HookRuleConfig? extraRule,
  }) {
    final summary = raw.summary != null
        ? _redactHookSummary(raw.summary!, extraRule: extraRule)
        : null;
    return HookExecutionRecord(
      timestamp: raw.timestamp,
      hookId: raw.hookId,
      source: raw.source,
      event: raw.event,
      outcome: raw.outcome,
      durationMs: raw.durationMs,
      summary: summary,
    );
  }

  String _redactHookSummary(String raw, {HookRuleConfig? extraRule}) {
    var out = DiagnosticsRedactor.redact(raw);
    // Strip URL userinfo (`https://user:pass@host`) and query strings (`?token=...`).
    out = out.replaceAllMapped(
      RegExp(r'(https?://)([^/\s@]+)@', caseSensitive: false),
      (m) => '${m.group(1)}[REDACTED]@',
    );
    out = out.replaceAllMapped(
      RegExp(r'(https?://[^\s?]+)\?[^\s"<>]+', caseSensitive: false),
      (m) => '${m.group(1)}?[REDACTED]',
    );
    // Scrub configured rule webhook secrets (direct or resolved via secretEnv).
    final envMap = baseEnvironment ?? Platform.environment;
    final rulesToScrub = <HookRuleConfig>[
      ..._userDocument.hooks,
      ...?_workspaceSnapshot?.rules,
      ?extraRule,
    ];
    for (final rule in rulesToScrub) {
      final directSecret = rule.secret?.trim();
      if (directSecret != null && directSecret.length >= 4) {
        out = out.replaceAll(directSecret, '[REDACTED]');
      }
      if (rule.source != HookRuleSource.workspace) {
        final envName = rule.secretEnv?.trim();
        if (envName != null && envName.isNotEmpty) {
          final envSecret = envMap[envName]?.trim();
          if (envSecret != null && envSecret.length >= 4) {
            out = out.replaceAll(envSecret, '[REDACTED]');
          }
        }
      }
    }
    return out;
  }

  Future<void> _loadUserConfig() async {
    final file = File(userConfigFilePath);
    if (!await file.exists()) {
      _userDocument = HookConfigDocument.empty;
      _userWarnings = const <String>[];
      return;
    }
    try {
      if (await file.length() > maxHooksConfigFileBytes) {
        _userDocument = HookConfigDocument.empty;
        _userWarnings = const <String>[
          'hooks.json exceeds 1 MiB safety limit and was not loaded.',
        ];
        return;
      }
      final raw = await file.readAsString();
      final parsed = HookConfigDocument.parse(raw, source: HookRuleSource.user);
      _userDocument = parsed.document;
      _userWarnings = parsed.warnings;
    } catch (error) {
      _userDocument = HookConfigDocument.empty;
      _userWarnings = <String>['Failed to read hooks.json: $error'];
    }
  }

  Future<void> _saveUserConfig() async {
    final file = File(userConfigFilePath);
    await file.parent.create(recursive: true);
    final tmp = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}.${++_tempWriteCounter}.tmp',
    );
    await tmp.writeAsString('${_userDocument.toPrettyJson()}\n');
    await tmp.rename(file.path);
  }

  Future<void> _loadActiveWorkspaceConfig() async {
    final ws = _activeWorkspacePath;
    if (ws == null || ws.isEmpty) {
      _workspaceSnapshot = null;
      return;
    }
    final wsFilePath = p.join(ws, '.polyglot', 'hooks.json');
    final file = File(wsFilePath);
    if (!await file.exists()) {
      _workspaceSnapshot = null;
      return;
    }
    try {
      if (await file.length() > maxHooksConfigFileBytes) {
        _workspaceSnapshot = WorkspaceHooksSnapshot(
          workspacePath: ws,
          filePath: wsFilePath,
          contentSha256: '',
          rules: const <HookRuleConfig>[],
          isTrusted: false,
          warnings: const <String>[
            'Workspace .polyglot/hooks.json exceeds 1 MiB safety limit and was skipped.',
          ],
        );
        return;
      }
      final raw = await file.readAsString();
      final digest = HookCrypto.sha256Hex(raw);
      final parsed = HookConfigDocument.parse(
        raw,
        source: HookRuleSource.workspace,
      );
      final existingTrust = _trustByNormalizedPath[_trustMapKey(ws)];
      final isTrusted =
          existingTrust != null && existingTrust.contentSha256 == digest;
      _workspaceSnapshot = WorkspaceHooksSnapshot(
        workspacePath: ws,
        filePath: wsFilePath,
        contentSha256: digest,
        rules: parsed.document.hooks,
        isTrusted: isTrusted,
        warnings: parsed.warnings,
      );
    } catch (error) {
      _workspaceSnapshot = WorkspaceHooksSnapshot(
        workspacePath: ws,
        filePath: wsFilePath,
        contentSha256: '',
        rules: const <HookRuleConfig>[],
        isTrusted: false,
        warnings: <String>['Failed to read workspace hooks.json: $error'],
      );
    }
  }

  Future<void> _loadTrustStore() async {
    final loaded = <String, WorkspaceHookTrustEntry>{};
    final file = File(trustStoreFilePath);
    if (await file.exists()) {
      try {
        if (await file.length() <= maxHooksConfigFileBytes) {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is Map) {
            final entries = decoded['trustedWorkspaces'];
            if (entries is List) {
              for (final raw in entries) {
                if (raw is! Map) continue;
                final entry = WorkspaceHookTrustEntry.tryFromJson(
                  raw.cast<String, Object?>(),
                );
                if (entry != null) {
                  loaded[_trustMapKey(entry.workspacePath)] = entry;
                }
              }
            }
          }
        }
      } catch (error) {
        debugPrint('HooksConfigService trust store load failed: $error');
      }
    }
    _trustByNormalizedPath
      ..clear()
      ..addAll(loaded);
  }

  Future<void> _saveTrustStore() async {
    final file = File(trustStoreFilePath);
    await file.parent.create(recursive: true);
    final payload = <String, Object?>{
      'schemaVersion': 1,
      'trustedWorkspaces': _trustByNormalizedPath.values
          .map((e) => e.toJson())
          .toList(growable: false),
    };
    final tmp = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}.${++_tempWriteCounter}.tmp',
    );
    await tmp.writeAsString(
      '${const JsonEncoder.withIndent('  ').convert(payload)}\n',
    );
    await tmp.rename(file.path);
  }

  static String? _normalizeWorkspacePath(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return p.normalize(trimmed);
  }

  static String _trustMapKey(String workspacePath) {
    final normalized = p.normalize(workspacePath.trim());
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }
}
