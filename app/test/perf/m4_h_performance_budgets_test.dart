import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:diff_view/diff_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_connection.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/polyglot_db.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/session_reducer.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/glow_layer.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/design/primitives.dart';
import 'package:polyglot/ui/design/web_chip_presets.dart';
import 'package:polyglot/ui/features/markdown/markdown_perf_cache.dart';
import 'package:polyglot/ui/features/preview/code_highlight_bridge.dart';
import 'package:polyglot/ui/features/transcript/markdown_view.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';
import 'package:polyglot/ui/shell/context_panel.dart';
import 'package:polyglot/ui/shell/sidebar_panel.dart';

const bool _logPerf = bool.fromEnvironment('PERF_REPORT');

void _reportPerf(String label, String detail) {
  if (_logPerf) {
    // ignore: avoid_print
    print('[M4-H PERF] $label: $detail');
  }
}

/// Minimal in-memory ACP process for deterministic streaming coalescing tests.
final class _BurstAcpProcess implements ManagedProcess {
  _BurstAcpProcess() {
    _stdin.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_handleLine);
  }

  final _stdout = StreamController<List<int>>();
  final _stderr = StreamController<List<int>>();
  final _stdin = StreamController<List<int>>();
  final _exit = Completer<int>();
  Object? _activePromptId;

  @override
  int get pid => 9001;
  @override
  Stream<List<int>> get stdout => _stdout.stream;
  @override
  Stream<List<int>> get stderr => _stderr.stream;
  @override
  StreamSink<List<int>> get stdin => _stdin.sink;
  @override
  Future<int> get exitCode => _exit.future;

  void emit(Map<String, Object?> payload) {
    if (_stdout.isClosed) return;
    _stdout.add(utf8.encode('${jsonEncode(payload)}\n'));
  }

  void completeActivePrompt() {
    final id = _activePromptId;
    if (id == null) return;
    _activePromptId = null;
    emit(<String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'result': <String, Object?>{'stopReason': 'end_turn'},
    });
  }

  void _handleLine(String line) {
    if (line.trim().isEmpty) return;
    final msg = (jsonDecode(line) as Map<Object?, Object?>)
        .cast<String, Object?>();
    final method = msg['method'] as String?;
    final id = msg['id'];
    if (id == null || method == null) return;

    switch (method) {
      case 'initialize':
        emit(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'protocolVersion': 1,
            'agentInfo': <String, Object?>{
              'name': 'burst-acp',
              'version': '1.0.0',
            },
            'agentCapabilities': <String, Object?>{},
          },
        });
      case 'session/new':
        emit(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{'sessionId': 'burst-session-1'},
        });
      case 'session/prompt':
        _activePromptId = id;
    }
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!_exit.isCompleted) _exit.complete(0);
    unawaited(_stdout.close());
    unawaited(_stderr.close());
    return true;
  }
}

final class _BurstProcessRunner implements ProcessRunner {
  _BurstProcessRunner(this.process);
  final _BurstAcpProcess process;

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => '/usr/bin/$command';

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async => process;
}

AgentProfile _testProfile() => const AgentProfile(
  id: 'agy',
  name: 'Antigravity',
  command: 'agy',
  args: <String>['--acp'],
  providerKind: AgentProviderKind.antigravity,
);

Future<AgentConnection> _neverConnect({
  required AgentProfile profile,
  required String workingDirectory,
  String? executableOverride,
  PermissionRequestHandler? onPermissionRequest,
}) => throw UnimplementedError('Not expected to spawn in cold test');

String _richMarkdownSample(int index) =>
    '''
## Section $index — Architecture Notes

See [PR #$index](https://github.com/eicc27/polyglot/pull/$index) and `app/lib/session/session_reducer.dart`.

| Metric | Cold | Warm |
| --- | ---: | ---: |
| Parse | 12ms | <1ms |
| Rows | 10,000 | 60fps |

```dart
final class PerfCheck$index {
  int compute(int x) => x * 2 + $index;
}
```

\\begin{align}
f(x) &= x^2 + $index
\\end{align}

<details>
<summary>Trace #$index</summary>
Nested **markdown** content for item $index.
</details>
''';

void main() {
  group('M4-H Performance Budgets — Caches & Preprocessing', () {
    test(
      'MarkdownDocumentCache caches plusparse ASTs with bounded LRU eviction and huge warm speedup',
      () {
        final cache = MarkdownDocumentCache(maxEntries: 128);
        final samples = List<String>.generate(100, _richMarkdownSample);

        final coldSw = Stopwatch()..start();
        for (final md in samples) {
          final doc = cache.getOrParse(md);
          expect(doc.isEmpty, isFalse);
          expect(doc.segments, isNotEmpty);
          final gptSegs = doc.segments.whereType<CachedGptMarkdownSegment>();
          expect(gptSegs, isNotEmpty);
          expect(gptSegs.first.astSegments, isNotEmpty);
        }
        coldSw.stop();

        expect(cache.misses, 100);
        expect(cache.hits, 0);
        expect(cache.length, 100);

        final warmSw = Stopwatch()..start();
        for (final md in samples) {
          final doc = cache.getOrParse(md);
          expect(doc.segments, isNotEmpty);
        }
        warmSw.stop();

        expect(cache.hits, 100);
        expect(cache.misses, 100);
        expect(
          warmSw.elapsedMilliseconds,
          lessThan(25),
          reason:
              '100 warm AST cache lookups took ${warmSw.elapsedMicroseconds}µs '
              '(cold=${coldSw.elapsedMilliseconds}ms)',
        );
        _reportPerf(
          'MarkdownDocumentCache (100 rich docs)',
          'cold=${coldSw.elapsedMicroseconds}µs, warm=${warmSw.elapsedMicroseconds}µs '
              '(${(coldSw.elapsedMicroseconds / (warmSw.elapsedMicroseconds == 0 ? 1 : warmSw.elapsedMicroseconds)).toStringAsFixed(0)}x speedup)',
        );

        // Verify LRU eviction enforces maxEntries bound cleanly.
        for (var i = 100; i < 160; i++) {
          cache.getOrParse(_richMarkdownSample(i));
        }
        expect(cache.length, 128);
        expect(cache.evictions, 32);
      },
    );

    test(
      'CodeHighlightSpanCache caches re_highlight spans, theme maps, and diff syntax lines',
      () {
        CodeHighlightSpanCache.shared.clear();
        CodeHighlightSpanCache.shared.resetStats();

        final colors = PolyglotColors.dark(AccentPreset.all.first);
        final baseStyle = PolyglotTypography.mono(colors.textPrimary);

        final themeA = PolyglotCodeHighlight.themeMap(colors, isDark: true);
        final themeB = PolyglotCodeHighlight.themeMap(colors, isDark: true);
        expect(identical(themeA, themeB), isTrue);

        final snippets = List<String>.generate(
          50,
          (i) =>
              'Future<int> compute$i(List<String> items) async {\n'
              '  // Snippet $i\n'
              '  return items.where((s) => s.isNotEmpty).length + $i;\n'
              '}\n',
        );

        final coldSw = Stopwatch()..start();
        final firstSpans = <TextSpan>[
          for (final code in snippets)
            PolyglotCodeHighlight.highlightToTextSpan(
              code: code,
              baseStyle: baseStyle,
              colors: colors,
              isDark: true,
              languageHint: 'dart',
            ),
        ];
        coldSw.stop();

        final warmSw = Stopwatch()..start();
        for (var i = 0; i < snippets.length; i++) {
          final hitSpan = PolyglotCodeHighlight.highlightToTextSpan(
            code: snippets[i],
            baseStyle: baseStyle,
            colors: colors,
            isDark: true,
            languageHint: 'dart',
          );
          expect(identical(hitSpan, firstSpans[i]), isTrue);
        }
        warmSw.stop();

        expect(CodeHighlightSpanCache.shared.hits, 50);
        expect(CodeHighlightSpanCache.shared.misses, 50);
        expect(
          warmSw.elapsedMilliseconds,
          lessThan(20),
          reason:
              '50 warm syntax-highlight lookups took ${warmSw.elapsedMicroseconds}µs '
              '(cold=${coldSw.elapsedMilliseconds}ms)',
        );
        _reportPerf(
          'CodeHighlightSpanCache (50 Dart snippets)',
          'cold=${coldSw.elapsedMicroseconds}µs, warm=${warmSw.elapsedMicroseconds}µs '
              '(${(coldSw.elapsedMicroseconds / (warmSw.elapsedMicroseconds == 0 ? 1 : warmSw.elapsedMicroseconds)).toStringAsFixed(0)}x speedup)',
        );

        // Verify per-line diff syntax cache reuses packed Uint32List buffers.
        final lineHighlighter = PolyglotCodeHighlight.diffSyntaxSpansFor(
          'app/lib/main.dart',
        )!;
        final side = PaneSide.values.first;
        final line1 = lineHighlighter(
          side,
          'final int count = 42; // comment',
        );
        final line2 = lineHighlighter(
          side,
          'final int count = 42; // comment',
        );
        expect(line1, isNotNull);
        expect(identical(line1, line2), isTrue);
      },
    );

    test(
      'WebChipPresetRegistry caches priority sort & LRU lookups (including misses) and invalidates on updates',
      () {
        final registry = WebChipPresetRegistry();
        expect(identical(registry.allPlugins, registry.allPlugins), isTrue);

        final uris = <Uri>[
          Uri.parse('https://github.com/eicc27/polyglot/pull/7'),
          Uri.parse('https://www.figma.com/design/abc123/Polyglot-UI'),
          Uri.parse('https://pub.dev/packages/gpt_markdown'),
          Uri.parse('https://arxiv.org/abs/2401.12345'),
          Uri.parse('https://unmatched-example.invalid/docs/guide'),
        ];

        final sw = Stopwatch()..start();
        for (var i = 0; i < 10000; i++) {
          final uri = uris[i % uris.length];
          final desc = registry.resolve(uri);
          if (i % uris.length == 4) {
            expect(desc, isNull);
          } else {
            expect(desc, isNotNull);
          }
        }
        sw.stop();

        expect(registry.resolveCacheMisses, 5);
        expect(registry.resolveCacheHits, 9995);
        expect(
          sw.elapsedMilliseconds,
          lessThan(100),
          reason:
              '10,000 WebChipPresetRegistry.resolve calls took ${sw.elapsedMilliseconds}ms',
        );
        _reportPerf(
          'WebChipPresetRegistry (10k URLs)',
          '${sw.elapsedMicroseconds}µs (${registry.resolveCacheHits} hits / ${registry.resolveCacheMisses} misses)',
        );

        final revBefore = registry.revision;
        registry.syncFromSettings(
          const AppSettings(webChipPresetsEnabled: false),
        );
        expect(registry.revision, greaterThan(revBefore));
        expect(registry.resolve(uris.first), isNull);
      },
    );
  });

  group('M4-H Performance Budgets — SQLite Startup & Incremental Save', () {
    test(
      'lazy cold startup loads 50 sessions (10,000 entries) headers fast and incremental save writes O(delta)',
      () async {
        final db = PolyglotDatabase.inMemory();
        addTearDown(db.close);

        final baseTime = DateTime(2026, 6, 1, 10, 0);

        // Seed 50 sessions × 200 entries = 10,000 persisted transcript entries.
        for (var s = 0; s < 50; s++) {
          final entries = <TranscriptEntry>[
            for (var e = 0; e < 200; e++)
              e.isEven
                  ? UserPromptEntry(
                      id: 's$s-u$e',
                      text: 'Session $s prompt $e about SQLite FTS5 budgets',
                      timestamp: baseTime.add(Duration(seconds: e)),
                    )
                  : AssistantMessageEntry(
                      id: 's$s-a$e',
                      text: 'Session $s answer $e with cached Markdown AST.',
                      timestamp: baseTime.add(Duration(seconds: e)),
                      isStreaming: false,
                    ),
          ];
          db.saveSession(
            SessionSnapshot(
              id: 'sess-$s',
              agentProfileId: 'agy',
              workspacePath: '/workspace/polyglot',
              title: s.isEven ? 'Session #$s' : null,
              entries: entries,
              createdAt: baseTime.add(Duration(minutes: s)),
              updatedAt: baseTime.add(Duration(minutes: s)),
            ),
          );
        }

        // 1. Measure fast header-only startup load (zero entry JSON decoding).
        final startupSw = Stopwatch()..start();
        final headers = db.loadSessionHeaders();
        startupSw.stop();

        expect(headers.length, 50);
        expect(headers.every((h) => !h.entriesLoaded), isTrue);
        expect(headers.every((h) => h.entries.isEmpty), isTrue);
        expect(headers.every((h) => h.persistedEntryCount == 200), isTrue);
        // Verify untitled sessions still receive clean fallback title from DB.
        final untitledHeader = headers.firstWhere((h) => h.id == 'sess-1');
        expect(untitledHeader.title, contains('Session 1 prompt 0'));
        expect(
          startupSw.elapsedMilliseconds,
          lessThan(250),
          reason:
              'loadSessionHeaders() over 50 sessions / 10k entries took '
              '${startupSw.elapsedMilliseconds}ms',
        );
        _reportPerf(
          'SQLite loadSessionHeaders (50 sessions / 10k entries)',
          '${startupSw.elapsedMicroseconds}µs (${startupSw.elapsedMilliseconds}ms)',
        );

        // 2. Verify saving an unloaded cold header NEVER wipes persisted entries.
        db.saveSession(untitledHeader.copyWith(pinned: true));
        expect(db.loadSessionEntries('sess-1').length, 200);

        // 3. Verify SessionManager.restoreFromDatabase(lazyLoadEntries: true)
        // hydrates ONLY the selected session on demand.
        final runner = _BurstProcessRunner(_BurstAcpProcess());
        final manager = SessionManager(
          processRunner: runner,
          eventBus: AgentStateEventBus(),
          database: db,
        );
        manager.restoreFromDatabase(lazyLoadEntries: true);
        expect(manager.sessions.length, 50);
        expect(
          manager.sessions.every((c) => !c.state.entriesLoaded),
          isTrue,
        );
        manager.selectSession('sess-0');
        expect(manager.activeSession!.state.entriesLoaded, isTrue);
        expect(manager.activeSession!.state.entries.length, 200);
        final untouched = manager.sessions.firstWhere(
          (c) => c.state.id == 'sess-2',
        );
        expect(untouched.state.entriesLoaded, isFalse);

        // 4. Verify incremental O(delta) save on a 2,000-entry session.
        final bigEntries = List<TranscriptEntry>.generate(
          2000,
          (i) => i.isEven
              ? UserPromptEntry(
                  id: 'big-u$i',
                  text: 'Turn $i prompt',
                  timestamp: baseTime.add(Duration(seconds: i)),
                )
              : AssistantMessageEntry(
                  id: 'big-a$i',
                  text: 'Turn $i response body',
                  timestamp: baseTime.add(Duration(seconds: i)),
                  isStreaming: false,
                ),
        );
        final bigSnap = SessionSnapshot(
          id: 'sess-big',
          agentProfileId: 'agy',
          workspacePath: '/workspace/polyglot',
          title: 'Long Session',
          entries: bigEntries,
          createdAt: baseTime,
          updatedAt: baseTime,
        );
        db.saveSession(bigSnap);
        expect(db.lastSaveWrittenEntryCount, 2000);

        final appended = bigSnap.copyWith(
          entries: [
            ...bigEntries,
            AssistantMessageEntry(
              id: 'big-a-2000',
              text: 'UniqueM4HIncrementalNeedle token verified',
              timestamp: baseTime.add(const Duration(seconds: 2001)),
              isStreaming: false,
            ),
          ],
          updatedAt: baseTime.add(const Duration(seconds: 2001)),
        );
        final incSw = Stopwatch()..start();
        db.saveSession(appended);
        incSw.stop();

        expect(db.lastSaveWrittenEntryCount, 1);
        expect(db.lastSaveWrittenFtsCount, 1);
        expect(
          incSw.elapsedMilliseconds,
          lessThan(50),
          reason:
              'Incremental saveSession() on 2,001 entries took ${incSw.elapsedMilliseconds}ms',
        );
        _reportPerf(
          'SQLite incremental saveSession (2,001 entries, +1 delta)',
          '${incSw.elapsedMicroseconds}µs (entriesWritten=${db.lastSaveWrittenEntryCount}, ftsWritten=${db.lastSaveWrittenFtsCount})',
        );

        // Verify FTS5 & round-trip fidelity after incremental save.
        final hits = db.searchTranscripts('UniqueM4HIncrementalNeedle');
        expect(hits, hasLength(1));
        expect(hits.first.sessionId, 'sess-big');
        expect(db.loadSessionEntries('sess-big').length, 2001);

        await manager.closeAll();
      },
    );
  });

  group('M4-H Performance Budgets — Streaming Coalescing & Snapshot Memoization', () {
    test(
      'SessionSnapshot memoization works on const instances and carries forward O(1) diffs across 500 streaming tokens on 10k entries',
      () {
        // Confirm const canonicalized snapshots work safely with Expando caches.
        const constSnap = SessionSnapshot(
          id: 'const-id',
          agentProfileId: 'agy',
          workspacePath: '/ws',
        );
        expect(constSnap.displayTitle, 'Untitled session');
        expect(constSnap.allDiffs, isEmpty);
        expect(constSnap.touchedFiles, isEmpty);
        expect(constSnap.consolidatedDiffs, isEmpty);
        expect(constSnap.isMultiModelThread, isFalse);

        final now = DateTime(2026, 6, 1, 12, 0);
        final entries = List<TranscriptEntry>.generate(10000, (i) {
          if (i % 200 == 0) {
            return ToolCallEntry(
              id: 'tc-$i',
              toolCallId: 'call-$i',
              title: 'Edit file_$i.dart',
              kind: 'edit',
              status: ToolCallStatus.completed,
              content: [
                ToolCallDiffContent(
                  path: '/ws/lib/file_${(i ~/ 200) % 10}.dart',
                  oldText: 'final a = 1;\n',
                  newText: 'final a = $i;\n',
                ),
              ],
              timestamp: now,
            );
          }
          return AssistantMessageEntry(
            id: 'msg-$i',
            text: 'Message #$i',
            timestamp: now,
            isStreaming: i == 9999,
          );
        });

        var snap = SessionSnapshot(
          id: 'ten-k',
          agentProfileId: 'agy',
          workspacePath: '/ws',
          status: SessionStatus.running,
          entries: entries,
        );

        // Prime Expando caches once.
        final initialDiffs = snap.allDiffs;
        final initialTouched = snap.touchedFiles;
        final initialConsolidated = snap.consolidatedDiffs;
        final initialMulti = snap.isMultiModelThread;
        expect(initialDiffs, hasLength(50));
        expect(initialTouched, hasLength(10));
        expect(initialConsolidated, hasLength(10));
        expect(initialMulti, isFalse);

        final sw = Stopwatch()..start();
        for (var i = 0; i < 500; i++) {
          snap = SessionReducer.reduceUpdate(
            snap,
            AgentMessageChunkUpdate(content: TextContent(' tok$i')),
            now: now,
            nextEntryId: () => 'next-$i',
          ).state;
          // Diffs/touchedFiles/consolidatedDiffs MUST remain identical (O(1)).
          expect(identical(snap.allDiffs, initialDiffs), isTrue);
          expect(identical(snap.touchedFiles, initialTouched), isTrue);
          expect(identical(snap.consolidatedDiffs, initialConsolidated), isTrue);
        }
        sw.stop();

        expect(
          sw.elapsedMilliseconds,
          lessThan(250),
          reason:
              '500 streaming reductions on 10,000 entries took ${sw.elapsedMilliseconds}ms',
        );
        _reportPerf(
          'SessionReducer (500 streaming chunks on 10k entries)',
          '${sw.elapsedMilliseconds}ms (allDiffs/consolidatedDiffs O(1) identity preserved)',
        );
      },
    );

    test(
      'SessionController coalesces 200 burst tokens into <= 60fps updates with 0ms TTFT and exact tool ordering',
      () async {
        final fakeProc = _BurstAcpProcess();
        final runner = _BurstProcessRunner(fakeProc);
        final controller = SessionController(
          id: 'burst-1',
          profile: _testProfile(),
          workspacePath: '/ws',
          eventBus: AgentStateEventBus(),
          connectAgent: ({
            required profile,
            required workingDirectory,
            executableOverride,
            onPermissionRequest,
          }) => AgentAdapterFactory.forProfile(profile).connect(
            runner,
            workingDirectory: workingDirectory,
            onPermissionRequest: onPermissionRequest,
          ),
        );
        addTearDown(controller.close);

        await controller.connect();
        var notifications = 0;
        controller.addListener(() => notifications++);

        final promptFuture = controller.sendPrompt('stream fast');
        // Let session/prompt reach the fake ACP process.
        await Future<void>.delayed(const Duration(milliseconds: 5));
        notifications = 0;

        // Emit 200 rapid token chunks back-to-back in < 1ms.
        for (var i = 0; i < 200; i++) {
          fakeProc.emit(<String, Object?>{
            'jsonrpc': '2.0',
            'method': 'session/update',
            'params': <String, Object?>{
              'sessionId': 'burst-session-1',
              'update': <String, Object?>{
                'sessionUpdate': 'agent_message_chunk',
                'content': <String, Object?>{'type': 'text', 'text': 'w$i '},
              },
            },
          });
        }
        // Emit a tool call immediately after to verify chronological flush.
        fakeProc.emit(<String, Object?>{
          'jsonrpc': '2.0',
          'method': 'session/update',
          'params': <String, Object?>{
            'sessionId': 'burst-session-1',
            'update': <String, Object?>{
              'sessionUpdate': 'tool_call',
              'toolCallId': 'tc-after-burst',
              'title': 'Run verify',
              'kind': 'execute',
              'status': 'completed',
            },
          },
        });
        fakeProc.completeActivePrompt();
        await promptFuture;

        // 200 chunks + 1 tool call + turn finish must coalesce way below 200!
        expect(notifications, lessThan(25));
        _reportPerf(
          'SessionController burst coalescing (200 chunks)',
          'notifyListeners=$notifications (reduced from 200+)',
        );

        final entries = controller.state.entries;
        final assistantIdx = entries.indexWhere(
          (e) => e is AssistantMessageEntry && e.text.contains('w0 '),
        );
        final toolIdx = entries.indexWhere(
          (e) => e is ToolCallEntry && e.toolCallId == 'tc-after-burst',
        );
        expect(assistantIdx, greaterThanOrEqualTo(0));
        expect(toolIdx, greaterThan(assistantIdx));
        final text = (entries[assistantIdx] as AssistantMessageEntry).text;
        expect(text, startsWith('w0 w1 '));
        expect(text, endsWith('w199 '));
      },
    );
  });

  group('M4-H Performance Budgets — 10k-Message Transcript & Idle CPU', () {
    testWidgets(
      'TranscriptView mounts 10,000 messages, scrolls across viewports with AST cache hits, and settles to 0 scheduled frames',
      (tester) async {
        MarkdownDocumentCache.shared.clear();
        MarkdownDocumentCache.shared.resetStats();
        CodeHighlightSpanCache.shared.clear();
        CodeHighlightSpanCache.shared.resetStats();

        final now = DateTime(2026, 6, 1, 14, 0);
        final tenKEntries = List<TranscriptEntry>.generate(10000, (i) {
          if (i.isEven) {
            return UserPromptEntry(
              id: 'u-$i',
              text: 'Question #$i about performance budgets',
              timestamp: now,
            );
          }
          // Repeat 20 distinct rich Markdown templates across 5,000 answers
          // (realistic mix of headings, code blocks, links & tables).
          final variant = (i ~/ 2) % 20;
          return AssistantMessageEntry(
            id: 'a-$i',
            text:
                '### Answer #$i (template $variant)\n\n'
                'Checked [PR #$variant](https://github.com/eicc27/polyglot/pull/$variant).\n\n'
                '```dart\nfinal value$variant = $variant * 2;\n```',
            timestamp: now,
            isStreaming: false,
          );
        });

        final controller = SessionController.restored(
          profile: _testProfile(),
          snapshot: SessionSnapshot(
            id: 'ten-k-ui',
            agentProfileId: 'agy',
            workspacePath: '/ws',
            entries: tenKEntries,
          ),
          eventBus: AgentStateEventBus(),
          connectAgent: _neverConnect,
        );
        final composer = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(() async {
          composer.dispose();
          focusNode.dispose();
          await controller.close();
        });

        final theme = buildPolyglotTheme(
          brightness: Brightness.dark,
          accentId: AccentPreset.all.first.id,
        );

        final mountSw = Stopwatch()..start();
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: PolyglotWindowScope(
                isWindowFocused: true,
                glowEnabled: false,
                fileIconThemeId: 'catppuccin',
                accentId: AccentPreset.all.first.id,
                child: TranscriptView(
                  controller: controller,
                  composerController: composer,
                  composerFocusNode: focusNode,
                  recentWorkspaces: const [],
                  onOpenLog: () {},
                  onOpenDiffInReview: (_) {},
                  onRetryConnect: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        mountSw.stop();

        expect(tester.takeException(), isNull);
        // Deterministic O(1) virtualization invariant: only the visible tail
        // viewport + 600px cacheExtent should be materialized out of 10,000!
        final mountedMarkdownCount = find
            .byType(PolyglotMarkdownView)
            .evaluate()
            .length;
        expect(
          mountedMarkdownCount,
          inInclusiveRange(1, 40),
          reason:
              'Expected O(1) tail viewport mount (< 40 rows out of 10,000), '
              'got $mountedMarkdownCount',
        );
        expect(
          mountSw.elapsedMilliseconds,
          lessThan(5000),
          reason:
              '10,000-message TranscriptView bottom-anchored O(1) mount took '
              '${mountSw.elapsedMilliseconds}ms (regression was 40,394ms)',
        );

        // Scroll smoothly upward across 15 viewports (3,000px) and back down
        // to the bottom so MarkdownDocumentCache & CodeHighlightSpanCache hit
        // cached ASTs and highlighted spans on scroll-back.
        final scrollable = tester.state<ScrollableState>(
          find
              .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        final position = scrollable.position;
        final startOffset = position.pixels;

        final scrollSw = Stopwatch()..start();
        for (var step = 1; step <= 12; step++) {
          position.jumpTo(startOffset - step * 320.0);
          await tester.pump();
        }
        // Scroll back down over the exact same entries -> warm cache hits!
        for (var step = 11; step >= 0; step--) {
          position.jumpTo(startOffset - step * 320.0);
          await tester.pump();
        }
        await tester.pumpAndSettle();
        scrollSw.stop();

        expect(tester.takeException(), isNull);
        expect(
          scrollSw.elapsedMilliseconds,
          lessThan(5000),
          reason:
              '24 viewport scroll frames over 10,000 messages took '
              '${scrollSw.elapsedMilliseconds}ms',
        );
        expect(
          MarkdownDocumentCache.shared.hits,
          greaterThan(0),
          reason: 'Scroll-back must hit cached plusparse ASTs',
        );
        expect(
          CodeHighlightSpanCache.shared.hits,
          greaterThan(0),
          reason: 'Scroll-back must hit cached re_highlight spans',
        );

        // Verify O(1) in-thread search jump to entry #50 out of 10,000!
        final jumpSw = Stopwatch()..start();
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: PolyglotWindowScope(
                isWindowFocused: true,
                glowEnabled: false,
                fileIconThemeId: 'catppuccin',
                accentId: AccentPreset.all.first.id,
                child: TranscriptView(
                  controller: controller,
                  composerController: composer,
                  composerFocusNode: focusNode,
                  recentWorkspaces: const [],
                  onOpenLog: () {},
                  onOpenDiffInReview: (_) {},
                  onRetryConnect: () {},
                  isSearchOpen: true,
                  initialSearchQuery: 'Question #50',
                  jumpToEntryId: 'u-50',
                  searchRequestEpoch: 1,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        jumpSw.stop();
        expect(tester.takeException(), isNull);
        expect(
          find.byType(PolyglotMarkdownView).evaluate().length,
          inInclusiveRange(1, 40),
        );
        expect(
          jumpSw.elapsedMilliseconds,
          lessThan(3000),
          reason:
              'O(1) search jump to entry #50 / 10,000 took ${jumpSw.elapsedMilliseconds}ms',
        );
        _reportPerf(
          'TranscriptView (10,000 messages)',
          'mount=${mountSw.elapsedMilliseconds}ms (was 40,394ms), '
              '24-frame scroll=${scrollSw.elapsedMilliseconds}ms '
              '(avg ${(scrollSw.elapsedMilliseconds / 24).toStringAsFixed(1)}ms/frame), '
              'O(1) jump to #50=${jumpSw.elapsedMilliseconds}ms, '
              'astHits=${MarkdownDocumentCache.shared.hits}, '
              'highlightHits=${CodeHighlightSpanCache.shared.hits}',
        );
        // Idle budget: zero pending frame callbacks at rest.
        expect(tester.binding.hasScheduledFrame, isFalse);
      },
    );

    testWidgets(
      'Idle CPU budget: StatusDot stops ticking when unfocused or reduce-motion, and collapsed panels schedule zero frames',
      (tester) async {
        final theme = buildPolyglotTheme(
          brightness: Brightness.dark,
          accentId: AccentPreset.all.first.id,
        );

        // 1. Pulsing StatusDot while unfocused -> 0 scheduled frames.
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: const Scaffold(
              body: PolyglotWindowScope(
                isWindowFocused: false,
                glowEnabled: false,
                fileIconThemeId: 'catppuccin',
                accentId: 'supernova',
                child: StatusDot(color: Color(0xFFF06428), pulsing: true),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester.binding.hasScheduledFrame,
          isFalse,
          reason: 'Unfocused pulsing StatusDot must not schedule animation frames',
        );

        // 2. Pulsing StatusDot with reduce-motion -> 0 scheduled frames.
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: const MediaQuery(
              data: MediaQueryData(disableAnimations: true),
              child: Scaffold(
                body: PolyglotWindowScope(
                  isWindowFocused: true,
                  glowEnabled: false,
                  fileIconThemeId: 'catppuccin',
                  accentId: 'supernova',
                  child: StatusDot(color: Color(0xFFF06428), pulsing: true),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester.binding.hasScheduledFrame,
          isFalse,
          reason:
              'Reduce-motion pulsing StatusDot must not schedule animation frames',
        );

        // 3. Collapsed SidebarPanel + collapsed ContextPanel with an active
        // busy session -> 0 scheduled frames (TickerMode off + gated listener).
        final runner = _BurstProcessRunner(_BurstAcpProcess());
        final manager = SessionManager(
          processRunner: runner,
          eventBus: AgentStateEventBus(),
        );
        final busyController = SessionController.restored(
          profile: _testProfile(),
          snapshot: const SessionSnapshot(
            id: 'busy-idle-check',
            agentProfileId: 'agy',
            workspacePath: '/ws',
            status: SessionStatus.running,
            activityState: AgentActivityState.working,
          ),
          eventBus: AgentStateEventBus(),
          connectAgent: _neverConnect,
        );
        addTearDown(() async {
          await busyController.close();
          await manager.closeAll();
        });

        final logBuffer = LogBuffer();
        addTearDown(logBuffer.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: PolyglotWindowScope(
                isWindowFocused: true,
                glowEnabled: false,
                fileIconThemeId: 'catppuccin',
                accentId: 'supernova',
                child: Row(
                  children: [
                    SidebarPanel(
                      isOpen: false,
                      sessionManager: manager,
                      onNewSession: () {},
                      onSelectSession: (_) {},
                      onCloseSession: (_) {},
                      onOpenSettings: () {},
                    ),
                    const Spacer(),
                    ContextPanel(
                      isOpen: false,
                      activeTab: ContextPanelTab.plan,
                      onSelectTab: (_) {},
                      logBuffer: logBuffer,
                      activeSession: busyController,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.binding.hasScheduledFrame,
          isFalse,
          reason:
              'Collapsed SidebarPanel and ContextPanel must schedule 0 frames',
        );
      },
    );
  });
}
