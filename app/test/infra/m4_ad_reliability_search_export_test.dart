import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_connection.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/diagnostics_bundle.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/polyglot_db.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/infra/rolling_log_sink.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_exporter.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/features/transcript/transcript_search_bar.dart';

/// Controllable in-memory ACP process supporting simulated unexpected crashes.
final class _CrashableAcpProcess implements ManagedProcess {
  _CrashableAcpProcess({
    required this.recordedMethods,
    required this.recordedResumedIds,
    required this.sessionIdToIssue,
  }) {
    _stdinController.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          _handleLine,
          onDone: () {
            if (!_exitCompleter.isCompleted) _exitCompleter.complete(0);
          },
        );
  }

  final List<String> recordedMethods;
  final List<String> recordedResumedIds;
  final String sessionIdToIssue;

  final _stdoutController = StreamController<List<int>>();
  final _stderrController = StreamController<List<int>>();
  final _stdinController = StreamController<List<int>>();
  final _exitCompleter = Completer<int>();

  bool killed = false;

  @override
  int get pid => 9001;

  @override
  Stream<List<int>> get stdout => _stdoutController.stream;

  @override
  Stream<List<int>> get stderr => _stderrController.stream;

  @override
  StreamSink<List<int>> get stdin => _stdinController.sink;

  @override
  Future<int> get exitCode => _exitCompleter.future;

  void _send(Map<String, Object?> payload) {
    if (!_stdoutController.isClosed) {
      _stdoutController.add(utf8.encode('${jsonEncode(payload)}\n'));
    }
  }

  void _handleLine(String line) {
    if (line.trim().isEmpty) return;
    final msg = (jsonDecode(line) as Map).cast<String, Object?>();
    final id = msg['id'];
    final method = msg['method'] as String?;
    final params = (msg['params'] as Map?)?.cast<String, Object?>() ?? const {};
    if (method == null) return;
    recordedMethods.add(method);

    switch (method) {
      case 'initialize':
        _send({
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'protocolVersion': 1,
            'agentInfo': {'name': 'Antigravity', 'version': '2.0.0'},
            'agentCapabilities': {
              'loadSession': false,
              'sessionCapabilities': {
                'resume': <String, Object?>{},
              },
            },
          },
        });
      case 'session/new':
        _send({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'sessionId': sessionIdToIssue},
        });
      case 'session/resume':
        final reqId = params['sessionId'] as String?;
        if (reqId != null) recordedResumedIds.add(reqId);
        _send({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'sessionId': reqId ?? sessionIdToIssue},
        });
      case 'session/prompt':
        final sid = (params['sessionId'] as String?) ?? sessionIdToIssue;
        _send({
          'jsonrpc': '2.0',
          'method': 'session/update',
          'params': {
            'sessionId': sid,
            'update': {
              'sessionUpdate': 'agent_message_chunk',
              'content': {'type': 'text', 'text': 'Recovered turn response.'},
            },
          },
        });
        _send({
          'jsonrpc': '2.0',
          'id': id,
          'result': {'stopReason': 'end_turn'},
        });
    }
  }

  /// Simulates an unexpected native process crash with [code].
  Future<void> simulateCrash({int code = 137}) async {
    if (!_stderrController.isClosed) {
      _stderrController.add(utf8.encode('fatal: segmentation fault\n'));
      await _stderrController.close();
    }
    if (!_stdoutController.isClosed) {
      await _stdoutController.close();
    }
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(code);
    }
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    if (!_stdoutController.isClosed) unawaited(_stdoutController.close());
    if (!_stderrController.isClosed) unawaited(_stderrController.close());
    if (!_exitCompleter.isCompleted) _exitCompleter.complete(0);
    return true;
  }
}

final class _CrashTestProcessRunner implements ProcessRunner {
  final List<_CrashableAcpProcess> spawned = [];
  final List<String> recordedMethods = [];
  final List<String> recordedResumedIds = [];
  int _counter = 0;

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => '/mock/bin/$command';

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '2.0.0', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    _counter++;
    final proc = _CrashableAcpProcess(
      recordedMethods: recordedMethods,
      recordedResumedIds: recordedResumedIds,
      sessionIdToIssue: 'acp-crash-$_counter',
    );
    spawned.add(proc);
    return proc;
  }
}

AgentConnectionFactory _connectFactory(
  ProcessRunner runner,
  LogBuffer logBuffer,
) => ({
  required AgentProfile profile,
  required String workingDirectory,
  String? executableOverride,
  Future<PermissionOutcome> Function(PermissionRequest)? onPermissionRequest,
}) => AgentConnection.connect(
  profile: profile,
  workingDirectory: workingDirectory,
  processRunner: runner,
  logBuffer: logBuffer,
  executableOverride: executableOverride,
  onPermissionRequest: onPermissionRequest,
);

void main() {
  group('M4-A: RollingFileLogSink & LogBuffer', () {
    test('rotates across 5 files and caps total retained files', () async {
      final tempDir = await Directory.systemTemp.createTemp('polyglot_logs_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final sink = RollingFileLogSink(
        logsDirPath: tempDir.path,
        maxFileBytes: 120,
        maxFiles: 5,
      );
      final buffer = LogBuffer(fileSink: sink);

      for (var batch = 0; batch < 10; batch++) {
        for (var j = 0; j < 2; j++) {
          final i = batch * 2 + j;
          buffer.add(
            LogSource.acpIn,
            'log-entry-$i-${'x' * 36}',
            tag: 'agy',
            timestamp: DateTime.utc(2026, 12, 6, 10, 0, i % 60),
          );
        }
        await sink.flush();
      }

      final files = sink.listLogFilesSync();
      expect(files.length, 5);
      expect(p.basename(files.first.path), 'polyglot.log');
      expect(sink.totalBytesSync(), greaterThan(0));

      final tail = sink.readRecentTailSync(maxBytes: 200);
      expect(tail, contains('log-entry-19'));
      expect(tail.length, lessThanOrEqualTo(200));

      buffer.dispose();
    });
  });

  group('M4-A: DiagnosticsRedactor & DiagnosticsBundleBuilder', () {
    test('strips tokens, API keys, JSON secrets, emails, and user homes', () {
      const raw = '''
Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcDEF1234567890
OpenAI=sk-proj-abc1234567890XYZ987654321
XAI_API_KEY=xai-9876543210abcdefghijklmnop
Google=AIzaSyDummyKey1234567890abcdefgh
GitHub=ghp_1234567890abcdefghij1234567890
{"access_token":"super-secret-token","password":"pw123","ok":"visible"}
Contact: alice.dev@example.com
WinPath: C:\\Users\\alice\\Documents\\repo
MacPath: /Users/alice/projects/polyglot
LinuxPath: /home/bob/work
''';

      final sanitized = DiagnosticsRedactor.redact(
        raw,
        homeDirectory: r'C:\Users\alice',
      );

      expect(sanitized, isNot(contains('eyJhbGciOiJIUzI1Ni')));
      expect(sanitized, isNot(contains('sk-proj-abc1234567890')));
      expect(sanitized, isNot(contains('xai-9876543210')));
      expect(sanitized, isNot(contains('AIzaSyDummyKey')));
      expect(sanitized, isNot(contains('ghp_1234567890')));
      expect(sanitized, isNot(contains('super-secret-token')));
      expect(sanitized, isNot(contains('pw123')));
      expect(sanitized, isNot(contains('alice.dev@example.com')));
      expect(sanitized, isNot(contains('/Users/alice')));
      expect(sanitized, isNot(contains('/home/bob')));
      expect(sanitized, contains('"ok":"visible"'));
      expect(sanitized, contains('<redacted>'));
      expect(sanitized, contains('<redacted-email>'));
    });

    test('builds complete redacted Markdown diagnostics bundle', () async {
      final db = PolyglotDatabase.inMemory();
      addTearDown(db.close);

      final tempDir = await Directory.systemTemp.createTemp('polyglot_diag_');
      addTearDown(() => tempDir.delete(recursive: true));

      final settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tempDir.path, 'settings.json')),
      );
      final logBuffer = LogBuffer();
      logBuffer.add(
        LogSource.stderr,
        'auth failed with Bearer secret_token_abcdef123456 for user@corp.dev',
        tag: 'codex',
      );

      final runner = _CrashTestProcessRunner();
      final registry = AgentRegistry(
        processRunner: runner,
        settingsService: settingsService,
        database: db,
        logBuffer: logBuffer,
      );
      registry.recordLiveCapabilities(
        agentId: 'agy',
        initResult: const InitializeResult(
          protocolVersion: 1,
          agentCapabilities: AgentCapabilities(
            sessionCapabilities: SessionCapabilities(resume: true),
            promptCapabilities: PromptCapabilities(image: true),
          ),
        ),
        configOptions: const [
          ConfigOption(
            id: 'model',
            name: 'Model',
            category: 'model',
            type: 'select',
            currentValue: 'gemini-3',
            options: [
              ConfigOptionChoice(value: 'gemini-3', name: 'Gemini 3'),
            ],
          ),
        ],
      );

      final snapshot = SessionSnapshot(
        id: 'sess-diag-1',
        agentProfileId: 'agy',
        workspacePath: r'C:\Users\alice\Documents\Code\polyglot',
        title: 'Debug crash',
        status: SessionStatus.error,
        error: const AgentError(
          message: 'Antigravity exited unexpectedly (code 137).',
          isUnexpectedExit: true,
          exitCode: 137,
        ),
      );

      final bundle = DiagnosticsBundleBuilder.build(
        logBuffer: logBuffer,
        agentRegistry: registry,
        activeSession: snapshot,
        homeDirectory: r'C:\Users\alice',
      );

      expect(bundle, contains('# Polyglot Diagnostics Bundle'));
      expect(bundle, contains('## Registered Agents'));
      expect(bundle, contains('caps: resume, image'));
      expect(bundle, contains('## Active Session'));
      expect(bundle, contains('sess-diag-1'));
      expect(bundle, isNot(contains('secret_token_abcdef123456')));
      expect(bundle, isNot(contains('user@corp.dev')));
      expect(bundle, contains('<redacted>'));
      expect(bundle, contains('<redacted-email>'));

      registry.dispose();
      logBuffer.dispose();
      settingsService.dispose();
    });
  });

  group('M4-A: Crash recovery & 1-retry auto-reconnect', () {
    test(
      'auto-reconnects once via session/resume, stops on 2nd crash, re-arms on manual reconnect & clean turn',
      () async {
        final runner = _CrashTestProcessRunner();
        final eventBus = AgentStateEventBus();
        final logBuffer = LogBuffer();
        addTearDown(() async {
          await eventBus.dispose();
          logBuffer.dispose();
        });

        final controller = SessionController(
          id: 'sess-crash-test',
          profile: AgentPresets.agy(),
          workspacePath: '/workspace/demo',
          eventBus: eventBus,
          connectAgent: _connectFactory(runner, logBuffer),
        );
        addTearDown(controller.dispose);

        final notices = <String?>[];
        controller.addListener(() {
          notices.add(controller.state.recoveryNotice);
        });

        // Initial connect creates acp-crash-1
        await controller.connect();
        expect(controller.state.acpSessionId, 'acp-crash-1');
        expect(runner.spawned.length, 1);

        // 1st unexpected crash -> automatic silent 3-tier reconnect via session/resume
        await runner.spawned[0].simulateCrash(code: 137);
        await Future<void>.delayed(const Duration(milliseconds: 80));

        expect(runner.spawned.length, 2);
        expect(runner.recordedResumedIds, contains('acp-crash-1'));
        expect(controller.state.isConnected, isTrue);
        expect(controller.state.error, isNull);
        expect(controller.state.recoveryNotice, isNull);
        expect(
          notices.any(
            (n) => n != null && n.contains('exited unexpectedly (code 137)'),
          ),
          isTrue,
        );

        // 2nd consecutive crash without a clean turn -> surfaces actionable error banner
        await runner.spawned[1].simulateCrash(code: 139);
        await Future<void>.delayed(const Duration(milliseconds: 80));

        expect(runner.spawned.length, 2);
        expect(controller.state.status, SessionStatus.error);
        expect(controller.state.error?.isUnexpectedExit, isTrue);
        expect(controller.state.error?.exitCode, 139);
        expect(controller.state.isColdRestored, isTrue);

        // Manual Reconnect resets retry counter and resumes via 3-tier recovery
        await controller.connect(manualRetry: true);
        expect(runner.spawned.length, 3);
        expect(controller.state.isConnected, isTrue);
        expect(controller.state.error, isNull);

        // Clean prompt turn re-arms auto-reconnect as well
        await controller.sendPrompt('hello after reconnect');
        expect(
          controller.state.entries.whereType<AssistantMessageEntry>().last.text,
          contains('Recovered turn response'),
        );

        // Intentional close must NOT trigger crash recovery
        await controller.close();
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(runner.spawned.length, 3);
        expect(controller.state.error, isNull);
      },
    );
  });

  group('M4-D: SQLite FTS5 Search & SessionManager merge', () {
    test('indexes titles & messages, handles punctuation, backfills, and cleans up on delete', () {
      final db = PolyglotDatabase.inMemory();
      addTearDown(db.close);

      expect(db.isFts5Available, isTrue);

      final now = DateTime.utc(2026, 12, 6, 12, 0);
      db.saveSession(
        SessionSnapshot(
          id: 'sess-fts-1',
          agentProfileId: 'agy',
          workspacePath: '/repo/alpha',
          title: 'Fix SQLite WAL checkpoint deadlock',
          createdAt: now.subtract(const Duration(hours: 2)),
          updatedAt: now.subtract(const Duration(minutes: 5)),
          entries: [
            UserPromptEntry(
              id: 'e-u1',
              timestamp: now.subtract(const Duration(minutes: 10)),
              text: 'Investigate C++ memory allocator and sqlite wal contention',
            ),
            AssistantMessageEntry(
              id: 'e-a1',
              timestamp: now.subtract(const Duration(minutes: 9)),
              text: 'Found busy_timeout misconfiguration causing deadlock.',
              isStreaming: false,
            ),
          ],
        ),
      );
      db.saveSession(
        SessionSnapshot(
          id: 'sess-fts-2',
          agentProfileId: 'codex',
          workspacePath: '/repo/beta',
          title: 'Refactor favicon cache',
          createdAt: now.subtract(const Duration(hours: 1)),
          updatedAt: now,
          entries: [
            UserPromptEntry(
              id: 'e-u2',
              timestamp: now,
              text: 'Add LRU eviction for WebsiteFavicon bytes.',
            ),
          ],
        ),
      );

      final hits = db.searchTranscripts('deadlock');
      expect(hits, isNotEmpty);
      expect(hits.first.sessionId, 'sess-fts-1');
      expect(hits.first.snippet, contains(kSearchHighlightStart));
      expect(hits.first.snippet, contains(kSearchHighlightEnd));

      final msgHits = db.searchTranscripts('busy_timeout');
      expect(msgHits.length, 1);
      expect(msgHits.first.entryId, 'e-a1');
      expect(msgHits.first.entryKind, 'assistant');

      // Punctuation / FTS5 operators must never throw syntax errors
      expect(() => db.searchTranscripts('C++ "quoted" foo:bar *?'), returnsNormally);
      final cppHits = db.searchTranscripts('C++');
      expect(cppHits.map((h) => h.sessionId), contains('sess-fts-1'));

      // Delete removes rows from FTS5 index
      db.deleteSession('sess-fts-1');
      expect(db.searchTranscripts('busy_timeout'), isEmpty);
    });

    test('SessionManager.searchSessions combines SQLite FTS5 + unsaved live sessions', () {
      final db = PolyglotDatabase.inMemory();
      addTearDown(db.close);

      final runner = _CrashTestProcessRunner();
      final eventBus = AgentStateEventBus();
      final logBuffer = LogBuffer();
      addTearDown(() async {
        await eventBus.dispose();
        logBuffer.dispose();
      });

      db.saveSession(
        SessionSnapshot(
          id: 'persisted-1',
          agentProfileId: 'codex',
          workspacePath: '/repo/one',
          title: 'Persisted telemetry pipeline',
          updatedAt: DateTime.utc(2026, 12, 6, 9, 0),
          entries: [
            UserPromptEntry(
              id: 'p-1',
              timestamp: DateTime.utc(2026, 12, 6, 9, 0),
              text: 'Wire telemetry exporter to rolling sink.',
            ),
          ],
        ),
      );

      final manager = SessionManager(
        processRunner: runner,
        eventBus: eventBus,
        logBuffer: logBuffer,
        database: db,
      );
      addTearDown(manager.dispose);

      // Create an unsaved in-memory session
      final live = manager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: '/repo/live',
        initialTitle: 'Live unsaved telemetry note',
      );
      expect(live.state.id, isNotEmpty);

      final hits = manager.searchSessions('telemetry');
      expect(hits.map((h) => h.sessionId), containsAll(['persisted-1', live.state.id]));
    });
  });

  group('M4-D: TranscriptExporter Markdown export', () {
    test('formats clean GFM with <details>, respects toggles, and uses safe fences', () {
      final ts = DateTime.utc(2026, 12, 6, 14, 30);
      final snapshot = SessionSnapshot(
        id: 'sess-exp-1',
        agentProfileId: 'codex',
        workspacePath: '/repo/polyglot',
        title: 'Export Feature & Fence Safety!',
        createdAt: ts,
        updatedAt: ts,
        entries: [
          UserPromptEntry(
            id: 'u1',
            timestamp: ts,
            text: 'Show how code fences work.',
          ),
          ThoughtEntry(
            id: 't1',
            timestamp: ts,
            text: 'Thinking through dynamic fence length.',
            startedAt: ts,
            completedAt: ts.add(const Duration(seconds: 4)),
          ),
          ToolCallEntry(
            id: 'tc1',
            timestamp: ts,
            toolCallId: 'call-1',
            title: 'Edit README.md',
            kind: 'edit',
            status: ToolCallStatus.completed,
            locations: const [ToolCallLocation(path: '/repo/polyglot/README.md', line: 12)],
            content: const [
              ToolCallDiffContent(
                path: '/repo/polyglot/README.md',
                oldText: 'old line',
                newText: '```dart\nvoid main() {}\n```',
              ),
            ],
          ),
          AssistantMessageEntry(
            id: 'a1',
            timestamp: ts,
            text: 'Here is the updated README.',
            isStreaming: false,
            agentId: 'codex',
            modelLabel: 'GPT-5.4',
            turnUsage: const TokenUsage(
              inputTokens: 1200,
              outputTokens: 340,
            ),
            turnDurationMs: 2500,
          ),
        ],
      );

      final fileName = TranscriptExporter.suggestedFileName(snapshot, now: ts);
      expect(fileName, 'polyglot-export-feature-fence-safety-2026-12-06.md');

      final fullMd = TranscriptExporter.toMarkdown(
        snapshot,
        resolveAgentName: (id) => id == 'codex' ? 'Codex' : id,
      );
      expect(fullMd, contains('# Export Feature & Fence Safety!'));
      expect(fullMd, contains('<summary>Thought for 4s</summary>'));
      expect(fullMd, contains('<summary><code>EDIT</code> Edit README.md (completed)</summary>'));
      // Dynamic fence must use 4 backticks because diff content contains ```
      expect(fullMd, contains('````diff'));
      expect(fullMd, contains('### Codex (GPT-5.4)'));
      expect(fullMd, contains('2.5s'));

      final minimalMd = TranscriptExporter.toMarkdown(
        snapshot,
        options: const TranscriptExportOptions(
          includeThoughts: false,
          includeToolCallsAndDiffs: false,
          includeTurnMetrics: false,
          includeMetadataHeader: false,
        ),
        resolveAgentName: (id) => id == 'codex' ? 'Codex' : id,
      );
      expect(minimalMd, isNot(contains('<details>')));
      expect(minimalMd, isNot(contains('Thought for 4s')));
      expect(minimalMd, isNot(contains('Edit README.md')));
      expect(minimalMd, contains('Here is the updated README.'));
    });

    test('computeInThreadMatches locates ordered occurrences across entries', () {
      final now = DateTime.utc(2026, 12, 6, 15, 0);
      final matches = computeInThreadMatches([
        UserPromptEntry(
          id: 'e1',
          timestamp: now,
          text: 'Check Alpha sentinel here.',
        ),
        AssistantMessageEntry(
          id: 'e2',
          timestamp: now,
          text: 'First alpha and second ALPHA occurrence.',
          isStreaming: false,
        ),
      ], 'alpha');

      expect(matches, hasLength(3));
      expect(matches[0].entryId, 'e1');
      expect(matches[1].entryId, 'e2');
      expect(matches[2].entryId, 'e2');
      expect(matches[2].occurrenceIndexInEntry, 1);
    });
  });
}
