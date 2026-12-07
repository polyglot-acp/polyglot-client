import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_connection.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/composer_attachment.dart';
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
import 'package:polyglot/ui/features/composer/composer_bar.dart';
import 'package:polyglot/ui/features/composer/markdown_text_controller.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';

/// In-memory fake ACP process exercising the full AgentConnection + AcpClient +
/// SessionController pipeline with manual control over turn completion.
final class _FakeAcpProcess implements ManagedProcess {
  _FakeAcpProcess({
    this.advertiseNativeSteer = false,
    this.advertiseResume = false,
    this.initialConfigOptions = const <Map<String, Object?>>[],
  }) {
    _stdin.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_handleLine);
  }

  final bool advertiseNativeSteer;
  final bool advertiseResume;
  final List<Map<String, Object?>> initialConfigOptions;
  final _stdout = StreamController<List<int>>();
  final _stderr = StreamController<List<int>>();
  final _stdin = StreamController<List<int>>();
  final _exit = Completer<int>();

  final List<({Object id, String promptText})> pendingPrompts = [];
  final List<({Object id, String steerText})> steeredPrompts = [];
  final List<({String configId, String value})> configChanges = [];
  final List<List<Map<String, Object?>>> newSessionMcpCalls = [];
  final List<List<Map<String, Object?>>> resumeSessionMcpCalls = [];
  final Map<Object, Map<String, Object?>> clientResponses = {};
  int cancelCount = 0;

  @override
  int get pid => 4242;
  @override
  Stream<List<int>> get stdout => _stdout.stream;
  @override
  Stream<List<int>> get stderr => _stderr.stream;
  @override
  StreamSink<List<int>> get stdin => _stdin.sink;
  @override
  Future<int> get exitCode => _exit.future;

  void _emit(Map<String, Object?> payload) {
    if (_stdout.isClosed) return;
    _stdout.add(utf8.encode('${jsonEncode(payload)}\n'));
  }

  void _handleLine(String line) {
    if (line.trim().isEmpty) return;
    final msg = (jsonDecode(line) as Map<Object?, Object?>)
        .cast<String, Object?>();
    final method = msg['method'] as String?;
    final id = msg['id'];
    final params = (msg['params'] as Map<Object?, Object?>?)
        ?.cast<String, Object?>();

    if (method == 'session/cancel') {
      cancelCount++;
      return;
    }
    if (method == null && id != null && msg['result'] is Map<Object?, Object?>) {
      clientResponses[id] = (msg['result']! as Map<Object?, Object?>)
          .cast<String, Object?>();
      return;
    }
    if (id == null || method == null) return;

    switch (method) {
      case 'initialize':
        _emit(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'protocolVersion': 1,
            'agentInfo': <String, Object?>{'name': 'fake-acp', 'version': '1.0.0'},
            'agentCapabilities': <String, Object?>{
              'sessionCapabilities': <String, Object?>{
                if (advertiseNativeSteer) 'steer': <String, Object?>{},
                if (advertiseResume) 'resume': <String, Object?>{},
              },
            },
          },
        });
      case 'session/new':
        final mcpList = ((params?['mcpServers'] as List<Object?>?) ?? const [])
            .whereType<Map<Object?, Object?>>()
            .map((m) => m.cast<String, Object?>())
            .toList(growable: false);
        newSessionMcpCalls.add(mcpList);
        _emit(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'sessionId': 'acp-test-1',
            if (initialConfigOptions.isNotEmpty)
              'configOptions': initialConfigOptions,
          },
        });
      case 'session/resume':
        final mcpList = ((params?['mcpServers'] as List<Object?>?) ?? const [])
            .whereType<Map<Object?, Object?>>()
            .map((m) => m.cast<String, Object?>())
            .toList(growable: false);
        resumeSessionMcpCalls.add(mcpList);
        _emit(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'sessionId': (params?['sessionId'] as String?) ?? 'acp-test-1',
            if (initialConfigOptions.isNotEmpty)
              'configOptions': initialConfigOptions,
          },
        });
      case 'session/set_config_option':
        final configId = (params?['configId'] as String?) ?? '';
        final value = (params?['value'] as String?) ?? '';
        configChanges.add((configId: configId, value: value));
        final updatedConfigs = initialConfigOptions
            .map(
              (c) => c['id'] == configId
                  ? <String, Object?>{...c, 'currentValue': value}
                  : c,
            )
            .toList(growable: false);
        _emit(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            if (updatedConfigs.isNotEmpty) 'configOptions': updatedConfigs,
          },
        });
      case 'session/prompt':
        final blocks = (params?['prompt'] as List<Object?>?) ?? const [];
        final text = blocks
            .whereType<Map<Object?, Object?>>()
            .where((b) => b['type'] == 'text')
            .map((b) => b['text'] as String? ?? '')
            .join('\n');
        pendingPrompts.add((id: id, promptText: text));
      case 'session/steer':
        final blocks = (params?['prompt'] as List<Object?>?) ?? const [];
        final text = blocks
            .whereType<Map<Object?, Object?>>()
            .where((b) => b['type'] == 'text')
            .map((b) => b['text'] as String? ?? '')
            .join('\n');
        steeredPrompts.add((id: id, steerText: text));
        _emit(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{'accepted': true},
        });
      default:
        _emit(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{},
        });
    }
  }

  void sendAssistantChunk(String text) {
    _emit(<String, Object?>{
      'jsonrpc': '2.0',
      'method': 'session/update',
      'params': <String, Object?>{
        'sessionId': 'acp-test-1',
        'update': <String, Object?>{
          'sessionUpdate': 'agent_message_chunk',
          'content': <String, Object?>{'type': 'text', 'text': text},
        },
      },
    });
  }

  void sendPermissionRequest(Object reqId) {
    _emit(<String, Object?>{
      'jsonrpc': '2.0',
      'id': reqId,
      'method': 'session/request_permission',
      'params': <String, Object?>{
        'sessionId': 'acp-test-1',
        'toolCall': <String, Object?>{
          'toolCallId': 'tc-perm-1',
          'title': 'Run tests',
        },
        'options': <Object?>[
          <String, Object?>{
            'optionId': 'allow_once',
            'name': 'Allow once',
            'kind': 'allow_once',
          },
        ],
      },
    });
  }

  void completeLatestPrompt({String stopReason = 'end_turn'}) {
    final latest = pendingPrompts.removeLast();
    _emit(<String, Object?>{
      'jsonrpc': '2.0',
      'id': latest.id,
      'result': <String, Object?>{'stopReason': stopReason},
    });
  }

  void failLatestPrompt(String message) {
    final latest = pendingPrompts.removeLast();
    _emit(<String, Object?>{
      'jsonrpc': '2.0',
      'id': latest.id,
      'error': <String, Object?>{'code': -32000, 'message': message},
    });
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!_exit.isCompleted) _exit.complete(0);
    unawaited(_stdout.close());
    unawaited(_stderr.close());
    unawaited(_stdin.close());
    return true;
  }
}

final class _FakeProcessRunner implements ProcessRunner {
  _FakeProcessRunner(this.process);

  final _FakeAcpProcess process;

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

SessionController _makeController(
  _FakeAcpProcess process, {
  PolyglotDatabase? db,
  bool persistQueue = false,
  bool Function()? shouldAttachBrowserMcp,
  Future<List<Map<String, Object?>>> Function()? extraBrowserMcpConfigs,
}) {
  final runner = _FakeProcessRunner(process);
  return SessionController(
    id: 'sess-queue-1',
    profile: AgentPresets.agy(),
    workspacePath: '/workspace/polyglot',
    eventBus: AgentStateEventBus(),
    database: db,
    shouldAttachBrowserMcp: shouldAttachBrowserMcp,
    extraBrowserMcpConfigs: extraBrowserMcpConfigs,
    shouldPersistQueue: () => persistQueue,
    connectAgent: ({
      required profile,
      required workingDirectory,
      executableOverride,
      onPermissionRequest,
    }) => AgentConnection.connect(
      profile: profile,
      processRunner: runner,
      workingDirectory: workingDirectory,
      onPermissionRequest: onPermissionRequest,
    ),
  );
}

Widget _wrapComposer(Widget child) => MaterialApp(
  theme: buildPolyglotTheme(brightness: Brightness.dark, accentId: 'orbit'),
  home: Scaffold(
    body: Center(
      child: SizedBox(width: 720, child: child),
    ),
  ),
);

void main() {
  group('SessionReducer — pure FIFO queue transitions', () {
    test('enqueue, edit, reorder, remove, pop, pause, resume, clear', () {
      var snap = const SessionSnapshot(
        id: 's1',
        agentProfileId: 'agy',
        workspacePath: '/repo',
      );
      final t = DateTime(2026, 12, 6);
      snap = SessionReducer.enqueuePrompt(
        snap,
        QueuedPromptItem(id: 'q1', text: 'First', createdAt: t),
      );
      snap = SessionReducer.enqueuePrompt(
        snap,
        QueuedPromptItem(id: 'q2', text: 'Second', createdAt: t),
      );
      snap = SessionReducer.enqueuePrompt(
        snap,
        QueuedPromptItem(id: 'q3', text: 'Third', createdAt: t),
      );
      expect(snap.queuedPrompts.map((e) => e.id).toList(), ['q1', 'q2', 'q3']);

      snap = SessionReducer.reorderQueuedPrompt(snap, oldIndex: 2, newIndex: 0);
      expect(snap.queuedPrompts.map((e) => e.id).toList(), ['q3', 'q1', 'q2']);

      snap = SessionReducer.updateQueuedPrompt(
        snap,
        id: 'q1',
        text: 'First edited',
        workflowModeName: 'plan',
      );
      expect(snap.queuedPrompts[1].effectiveWireText, '/plan First edited');

      snap = SessionReducer.pauseQueue(snap, PromptQueuePauseReason.manual);
      expect(snap.isQueuePaused, isTrue);
      snap = SessionReducer.resumeQueue(snap);
      expect(snap.isQueuePaused, isFalse);

      final popped = SessionReducer.popNextQueuedPrompt(snap);
      expect(popped.next?.id, 'q3');
      expect(popped.state.queuedPrompts.map((e) => e.id).toList(), ['q1', 'q2']);

      snap = SessionReducer.clearQueuedPrompts(popped.state);
      expect(snap.queuedPrompts, isEmpty);
    });
  });

  group('SessionController — Prompt Queue, Safe Auto-Drain & Instant Send', () {
    test('auto-drains FIFO queue strictly on clean StopReason.endTurn', () async {
      final proc = _FakeAcpProcess();
      final controller = _makeController(proc);

      final firstTurn = controller.sendPrompt('Turn 1');
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(controller.state.isBusy, isTrue);
      expect(proc.pendingPrompts.single.promptText, 'Turn 1');

      // Queue two follow-up prompts while Turn 1 is active.
      controller.enqueuePrompt('Turn 2');
      controller.enqueuePrompt('Turn 3');
      expect(controller.state.queuedPromptCount, 2);

      // Finish Turn 1 cleanly -> Turn 2 auto-dispatches.
      proc.sendAssistantChunk('Reply 1');
      proc.completeLatestPrompt(stopReason: 'end_turn');
      await firstTurn;
      await Future<void>.delayed(const Duration(milliseconds: 35));

      expect(controller.state.queuedPromptCount, 1);
      expect(proc.pendingPrompts.single.promptText, 'Turn 2');

      // Finish Turn 2 cleanly -> Turn 3 auto-dispatches.
      proc.sendAssistantChunk('Reply 2');
      proc.completeLatestPrompt(stopReason: 'end_turn');
      await Future<void>.delayed(const Duration(milliseconds: 35));

      expect(controller.state.queuedPromptCount, 0);
      expect(proc.pendingPrompts.single.promptText, 'Turn 3');

      proc.completeLatestPrompt(stopReason: 'end_turn');
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(controller.state.isBusy, isFalse);

      await controller.close();
    });

    test('pauses queue on cancel, error & pending approval, then resumes on 1 click', () async {
      final proc = _FakeAcpProcess();
      final controller = _makeController(proc);

      final turn1 = controller.sendPrompt('Long task');
      await Future<void>.delayed(const Duration(milliseconds: 25));
      controller.enqueuePrompt('Queued after cancel');

      // Incoming permission request pauses the queue safely.
      proc.sendPermissionRequest(99);
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(controller.state.pendingPermission, isNotNull);
      expect(controller.state.isQueuePaused, isTrue);
      expect(
        controller.state.queuePauseReason,
        PromptQueuePauseReason.pendingPermission,
      );

      // User cancels turn -> queue stays paused (never fires blindly).
      controller.cancelTurn();
      proc.completeLatestPrompt(stopReason: 'cancelled');
      await turn1;
      await Future<void>.delayed(const Duration(milliseconds: 35));

      expect(controller.state.isQueuePaused, isTrue);
      expect(
        controller.state.queuePauseReason,
        PromptQueuePauseReason.cancelled,
      );
      expect(controller.state.queuedPromptCount, 1);
      expect(proc.pendingPrompts, isEmpty);

      // 1-click Resume dispatches the queued prompt immediately.
      final resumed = controller.resumeQueue();
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(controller.state.isQueuePaused, isFalse);
      expect(proc.pendingPrompts.single.promptText, 'Queued after cancel');

      // Simulate error -> pauses any subsequent queued item.
      controller.enqueuePrompt('After error');
      proc.failLatestPrompt('Upstream failure');
      await resumed;
      await Future<void>.delayed(const Duration(milliseconds: 25));

      expect(controller.state.isQueuePaused, isTrue);
      expect(controller.state.queuePauseReason, PromptQueuePauseReason.error);
      expect(controller.state.queuedPromptCount, 1);

      await controller.close();
    });

    test('instantSendPrompt uses universal ACP cancel -> settle -> prompt preserving partial context', () async {
      final proc = _FakeAcpProcess(advertiseNativeSteer: false);
      final controller = _makeController(proc);

      final turn1 = controller.sendPrompt('Initial analysis');
      await Future<void>.delayed(const Duration(milliseconds: 25));
      proc.sendAssistantChunk('Partial insight before interrupt');
      await Future<void>.delayed(const Duration(milliseconds: 25));

      // Keep a queued item too to verify instant send preserves queue cleanly.
      controller.enqueuePrompt('Later queued follow-up');

      final steerFuture = controller.instantSendPrompt(
        'Pivot to performance benchmarks now',
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(proc.cancelCount, 1);

      // Server acknowledges cancellation of turn 1.
      proc.completeLatestPrompt(stopReason: 'cancelled');
      await turn1;
      await Future<void>.delayed(const Duration(milliseconds: 35));

      // Instant prompt dispatched immediately; partial reply preserved in transcript.
      expect(
        proc.pendingPrompts.single.promptText,
        'Pivot to performance benchmarks now',
      );
      final assistantTexts = controller.state.entries
          .whereType<AssistantMessageEntry>()
          .map((e) => e.text)
          .toList();
      expect(assistantTexts, contains('Partial insight before interrupt'));
      expect(
        controller.state.entries.whereType<UserPromptEntry>().last.isSteered,
        isTrue,
      );

      proc.completeLatestPrompt(stopReason: 'end_turn');
      await steerFuture;
      await Future<void>.delayed(const Duration(milliseconds: 35));

      // Queued item drains cleanly once the steered turn finishes with endTurn!
      expect(proc.pendingPrompts.single.promptText, 'Later queued follow-up');
      proc.completeLatestPrompt(stopReason: 'end_turn');
      await Future<void>.delayed(const Duration(milliseconds: 25));

      await controller.close();
    });

    test('instantSendPrompt timeout guard recovers cleanly if server ignores cancel', () async {
      final proc = _FakeAcpProcess(advertiseNativeSteer: false);
      final controller = _makeController(proc);

      final turn1 = controller.sendPrompt('Hung turn');
      await Future<void>.delayed(const Duration(milliseconds: 25));

      // Server never replies to turn 1; bounded timeout fires and dispatches turn 2.
      final turn2 = controller.instantSendPrompt(
        'Fresh prompt after timeout',
        cancelSettleTimeout: const Duration(milliseconds: 40),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(proc.cancelCount, 1);
      expect(proc.pendingPrompts.length, 2);
      expect(proc.pendingPrompts.last.promptText, 'Fresh prompt after timeout');

      // Complete turn 2 cleanly, then let stale turn 1 resolve late without clobbering state.
      proc.completeLatestPrompt(stopReason: 'end_turn');
      await turn2;
      proc.completeLatestPrompt(stopReason: 'cancelled');
      await turn1;

      expect(controller.state.isBusy, isFalse);
      expect(controller.state.lastStopReason, StopReason.endTurn);
      await controller.close();
    });

    test('instantSendPrompt invokes native session/steer RPC when capability is advertised', () async {
      final proc = _FakeAcpProcess(advertiseNativeSteer: true);
      final controller = _makeController(proc);

      final turn1 = controller.sendPrompt('Start refactor');
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(controller.supportsNativeSteer, isTrue);

      await controller.instantSendPrompt('Also preserve public API');
      expect(proc.cancelCount, 0);
      expect(proc.steeredPrompts.single.steerText, 'Also preserve public API');
      expect(
        controller.state.entries.whereType<UserPromptEntry>().last.isSteered,
        isTrue,
      );

      proc.completeLatestPrompt(stopReason: 'end_turn');
      await turn1;
      await controller.close();
    });

    test('PolyglotDatabase respects opt-in prompt queue persistence (restored paused)', () {
      final db = PolyglotDatabase.inMemory();
      final snap = SessionSnapshot(
        id: 'sess-db-q',
        agentProfileId: 'agy',
        workspacePath: '/repo',
        queuedPrompts: [
          QueuedPromptItem(
            id: 'q1',
            text: 'Saved follow-up',
            workflowModeName: 'plan',
            attachments: [
              ComposerAttachment.file(
                id: 'att-1',
                absolutePath: '/repo/README.md',
                relativePath: 'README.md',
              ),
            ],
            createdAt: DateTime(2026, 12, 6),
          ),
        ],
      );

      // Ephemeral (default): nothing persisted in queued_prompts_json.
      db.saveSession(snap, persistQueue: false);
      final ephemeralRestored = db.loadAllSessions().single;
      expect(ephemeralRestored.queuedPrompts, isEmpty);
      expect(ephemeralRestored.isQueuePaused, isFalse);

      // Opt-in persist: restores queued items safely paused.
      db.saveSession(snap, persistQueue: true);
      final persistedRestored = db.loadAllSessions().single;
      expect(persistedRestored.queuedPrompts, hasLength(1));
      expect(persistedRestored.queuedPrompts.single.text, 'Saved follow-up');
      expect(persistedRestored.queuedPrompts.single.workflowModeName, 'plan');
      expect(
        persistedRestored.queuedPrompts.single.attachments.single.displayName,
        'README.md',
      );
      expect(persistedRestored.isQueuePaused, isTrue);
      expect(
        persistedRestored.queuePauseReason,
        PromptQueuePauseReason.restored,
      );

      db.close();
    });
  });

  group('ComposerBar & PromptQueueTray — busy editing, shortcuts & tray controls', () {
    testWidgets(
      'Enter queues while busy, swap setting reverses behavior, and tray supports edit/reorder/resume',
      (tester) async {
        final textController = MarkdownTextEditingController();
        final focusNode = FocusNode();
        addTearDown(() {
          textController.dispose();
          focusNode.dispose();
        });

        final queued = <QueuedPromptItem>[];
        final instantSent = <String>[];
        var resumed = false;
        final reordered = <(int, int)>[];
        var behavior = BusySubmitBehavior.enterQueuesCtrlEnterSteers;

        late StateSetter setHostState;
        var paused = true;

        await tester.pumpWidget(
          _wrapComposer(
            StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return ComposerBar(
                  controller: textController,
                  focusNode: focusNode,
                  heroMode: false,
                  agentId: 'agy',
                  agentName: 'Antigravity',
                  providerKind: AgentProviderKind.antigravity,
                  isAgentReady: true,
                  isBusy: true,
                  workspacePath: '/repo',
                  recentWorkspaces: const [],
                  onSubmit: (_, _) {},
                  onStop: () {},
                  busySubmitBehavior: behavior,
                  queuedPrompts: List<QueuedPromptItem>.unmodifiable(queued),
                  isQueuePaused: paused,
                  queuePauseReason: paused
                      ? PromptQueuePauseReason.cancelled
                      : PromptQueuePauseReason.none,
                  onQueuePrompt: (text, atts, wf) {
                    setState(() {
                      queued.add(
                        QueuedPromptItem(
                          id: 'q-${queued.length + 1}',
                          text: text,
                          attachments: atts,
                          workflowModeName: wf,
                          createdAt: DateTime(2026, 12, 6),
                        ),
                      );
                    });
                  },
                  onInstantSend: (text, _) => instantSent.add(text),
                  onRemoveQueuedPrompt: (id) {
                    setState(() => queued.removeWhere((q) => q.id == id));
                  },
                  onReorderQueuedPrompt: (o, n) {
                    reordered.add((o, n));
                    setState(() {
                      final moved = queued.removeAt(o);
                      queued.insert(n, moved);
                    });
                  },
                  onPromoteQueuedPrompt: (id) {
                    final item = queued.firstWhere((q) => q.id == id);
                    setState(() => queued.removeWhere((q) => q.id == id));
                    instantSent.add(item.effectiveWireText);
                  },
                  onClearQueuedPrompts: () => setState(queued.clear),
                  onPauseQueue: () => setState(() => paused = true),
                  onResumeQueue: () {
                    resumed = true;
                    setState(() => paused = false);
                  },
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Composer remains editable while busy; Enter queues by default.
        await tester.tap(find.byType(TextField));
        await tester.enterText(find.byType(TextField), 'First queued prompt');
        await tester.pump();
        expect(find.byKey(const ValueKey('composer-queue-button')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('composer-instant-send-button')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(queued.map((q) => q.text), ['First queued prompt']);
        expect(find.text('Queued (1)'), findsOneWidget);

        // Queue a second item via button click.
        await tester.enterText(find.byType(TextField), 'Second queued prompt');
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('composer-queue-button')));
        await tester.pumpAndSettle();
        expect(queued.map((q) => q.text), [
          'First queued prompt',
          'Second queued prompt',
        ]);
        expect(find.text('Queued (2)'), findsOneWidget);

        // Reorder second item up.
        await tester.tap(find.byTooltip('Move up in queue').last);
        await tester.pumpAndSettle();
        expect(reordered, [(1, 0)]);
        expect(queued.map((q) => q.text), [
          'Second queued prompt',
          'First queued prompt',
        ]);

        // Click Resume queue on paused tray.
        await tester.tap(find.byKey(const ValueKey('queue-resume-button')));
        await tester.pumpAndSettle();
        expect(resumed, isTrue);

        // Swap busySubmitBehavior -> Enter now triggers Instant Send directly!
        setHostState(() {
          behavior = BusySubmitBehavior.enterSteersCtrlEnterQueues;
        });
        await tester.pump();
        await tester.enterText(find.byType(TextField), 'Urgent steer via Enter');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(instantSent, ['Urgent steer via Enter']);

        // Edit loads head item back into composer.
        await tester.tap(find.byTooltip('Edit in composer').first);
        await tester.pumpAndSettle();
        expect(textController.text, 'Second queued prompt');
        expect(queued.map((q) => q.text), ['First queued prompt']);
      },
    );

    test(
      'SessionController Bypass permissions auto-approves pending & subsequent permission requests and restores prompting on exit',
      () async {
        final fakeProc = _FakeAcpProcess();
        final session = _makeController(fakeProc);
        addTearDown(session.dispose);

        await session.connect();

        // 1. In default mode, permission request pauses and waits for user.
        fakeProc.sendPermissionRequest('perm-1');
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(session.state.pendingPermission, isNotNull);
        expect(fakeProc.clientResponses.containsKey('perm-1'), isFalse);

        // 2. Switching to Bypass permissions immediately approves pending prompt!
        await session.selectMode(SessionSnapshot.bypassPermissionsModeId);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(session.state.bypassPermissions, isTrue);
        expect(
          session.state.currentModeId,
          SessionSnapshot.bypassPermissionsModeId,
        );
        expect(
          session.state.currentModeLabel,
          SessionSnapshot.bypassPermissionsModeLabel,
        );
        expect(session.state.pendingPermission, isNull);
        expect(fakeProc.clientResponses.containsKey('perm-1'), isTrue);

        // 3. Subsequent permission requests auto-approve immediately without prompting!
        fakeProc.sendPermissionRequest('perm-2');
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(session.state.pendingPermission, isNull);
        expect(fakeProc.clientResponses.containsKey('perm-2'), isTrue);

        // 4. Switching back to default restores interactive permission prompting.
        await session.selectMode('default');
        expect(session.state.bypassPermissions, isFalse);
        fakeProc.sendPermissionRequest('perm-3');
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(session.state.pendingPermission, isNotNull);
        expect(fakeProc.clientResponses.containsKey('perm-3'), isFalse);
      },
    );

    testWidgets(
      'ComposerBar shows Bypass permissions in Approval Level menu and lets users switch even while waiting on a permission prompt',
      (tester) async {
        final textController = MarkdownTextEditingController();
        final focusNode = FocusNode();
        addTearDown(() {
          textController.dispose();
          focusNode.dispose();
        });

        String? selectedMode;
        await tester.pumpWidget(
          _wrapComposer(
            ComposerBar(
              controller: textController,
              focusNode: focusNode,
              heroMode: false,
              agentId: 'agy',
              agentName: 'Antigravity',
              providerKind: AgentProviderKind.antigravity,
              isAgentReady: true,
              isBusy: true,
              hasPendingPermission: true,
              workspacePath: '/repo',
              recentWorkspaces: const [],
              currentModeId: 'accept-edits',
              modeLabel: 'Accept edits',
              availableModes: const [
                ModeInfo(id: 'default', name: 'Default'),
                ModeInfo(id: 'accept-edits', name: 'Accept edits'),
                ModeInfo(id: 'auto', name: 'Auto'),
                ModeInfo(id: 'plan', name: 'Plan'),
              ],
              onSelectMode: (m) => selectedMode = m,
              onSubmit: (_, _) {},
              onStop: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Trigger stays interactive while waiting on a pending permission!
        await tester.tap(find.text('Accept edits'));
        await tester.pumpAndSettle();

        expect(find.text('APPROVAL LEVEL'), findsOneWidget);
        expect(find.text('Bypass permissions'), findsOneWidget);

        await tester.tap(find.text('Bypass permissions'));
        await tester.pumpAndSettle();
        expect(selectedMode, SessionSnapshot.bypassPermissionsModeId);
      },
    );

    test(
      're-syncs MCP servers automatically via session/resume before the next turn when settings change',
      () async {
        final proc = _FakeAcpProcess(advertiseResume: true);
        var attachBrowser = false;
        final controller = _makeController(
          proc,
          shouldAttachBrowserMcp: () => attachBrowser,
          extraBrowserMcpConfigs: () async => const <Map<String, Object?>>[
            <String, Object?>{
              'name': 'playwright',
              'command': 'npx',
              'args': <String>['@playwright/mcp'],
            },
          ],
        );
        addTearDown(controller.dispose);

        final turn1 = controller.sendPrompt('turn 1');
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(proc.newSessionMcpCalls, hasLength(1));
        expect(proc.newSessionMcpCalls.first, isEmpty);
        expect(proc.resumeSessionMcpCalls, isEmpty);
        proc.completeLatestPrompt();
        await turn1;

        // Enable MCP between turns without starting a new session.
        attachBrowser = true;
        final turn2 = controller.sendPrompt('turn 2');
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(proc.resumeSessionMcpCalls, hasLength(1));
        expect(
          proc.resumeSessionMcpCalls.first.map((m) => m['name']),
          contains('playwright'),
        );
        expect(controller.state.acpSessionId, 'acp-test-1');
        expect(proc.pendingPrompts.single.promptText, 'turn 2');
        proc.completeLatestPrompt();
        await turn2;
      },
    );

    test(
      'queues mid-turn model and thought-level switches and flushes them after turn completion',
      () async {
        final proc = _FakeAcpProcess(
          initialConfigOptions: const <Map<String, Object?>>[
            <String, Object?>{
              'id': 'model',
              'name': 'Model',
              'category': 'model',
              'type': 'select',
              'currentValue': 'gemini-4-neon',
              'options': <Map<String, Object?>>[
                <String, Object?>{
                  'value': 'gemini-4-neon',
                  'name': 'Gemini 4 Neon',
                },
                <String, Object?>{
                  'value': 'gemini-4-carbon',
                  'name': 'Gemini 4 Carbon',
                },
              ],
            },
            <String, Object?>{
              'id': 'thought_level',
              'name': 'Thinking Level',
              'category': 'thought_level',
              'type': 'select',
              'currentValue': 'high',
              'options': <Map<String, Object?>>[
                <String, Object?>{'value': 'low', 'name': 'Low'},
                <String, Object?>{'value': 'high', 'name': 'High'},
              ],
            },
          ],
        );
        final controller = _makeController(proc);
        addTearDown(controller.dispose);

        final turn1 = controller.sendPrompt('working turn');
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(controller.state.isBusy, isTrue);

        // Switch model and reasoning mid-turn: UI updates immediately, RPCs defer.
        await controller.selectModel('gemini-4-carbon');
        await controller.selectThoughtLevel('low');
        expect(
          controller.state.modelConfigOption?.currentValue,
          'gemini-4-carbon',
        );
        expect(controller.state.thoughtLevelConfigOption?.currentValue, 'low');
        expect(proc.configChanges, isEmpty);

        // Turn completes -> pending model then thought_level flush automatically.
        proc.completeLatestPrompt();
        await turn1;
        expect(proc.configChanges, hasLength(2));
        expect(proc.configChanges[0], (
          configId: 'model',
          value: 'gemini-4-carbon',
        ));
        expect(proc.configChanges[1], (
          configId: 'thought_level',
          value: 'low',
        ));
      },
    );

    test(
      'mid-turn switch to Bypass permissions takes effect immediately on the next permission request',
      () async {
        final proc = _FakeAcpProcess();
        final controller = _makeController(proc);
        addTearDown(controller.dispose);

        final turn1 = controller.sendPrompt('run sensitive task');
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(controller.state.isBusy, isTrue);
        expect(controller.state.pendingPermission, isNull);

        await controller.selectMode(SessionSnapshot.bypassPermissionsModeId);
        expect(controller.state.bypassPermissions, isTrue);

        proc.sendPermissionRequest(99);
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(controller.state.pendingPermission, isNull);
        expect(proc.clientResponses[99], isNotNull);

        proc.completeLatestPrompt();
        await turn1;
      },
    );

    testWidgets(
      'ComposerBar keeps model, reasoning, and approval controls interactive while agent is busy',
      (tester) async {
        final textController = MarkdownTextEditingController();
        final focusNode = FocusNode();
        addTearDown(() {
          textController.dispose();
          focusNode.dispose();
        });

        String? pickedModel;
        String? pickedThought;
        String? pickedMode;

        await tester.pumpWidget(
          _wrapComposer(
            ComposerBar(
              controller: textController,
              focusNode: focusNode,
              heroMode: false,
              agentId: 'agy',
              agentName: 'Antigravity',
              providerKind: AgentProviderKind.antigravity,
              isAgentReady: true,
              isBusy: true,
              hasPendingPermission: false,
              workspacePath: '/repo',
              recentWorkspaces: const [],
              modelLabel: 'Gemini 4 Neon',
              modelConfigOption: const ConfigOption(
                id: 'model',
                name: 'Model',
                category: 'model',
                type: 'select',
                currentValue: 'gemini-4-neon',
                options: [
                  ConfigOptionChoice(
                    value: 'gemini-4-neon',
                    name: 'Gemini 4 Neon',
                  ),
                  ConfigOptionChoice(
                    value: 'gemini-4-carbon',
                    name: 'Gemini 4 Carbon',
                  ),
                ],
              ),
              thoughtLevelConfigOption: const ConfigOption(
                id: 'thought_level',
                name: 'Thinking Level',
                category: 'thought_level',
                type: 'select',
                currentValue: 'high',
                options: [
                  ConfigOptionChoice(value: 'low', name: 'Low'),
                  ConfigOptionChoice(value: 'high', name: 'High'),
                ],
              ),
              currentModeId: 'default',
              modeLabel: 'Default',
              availableModes: const [
                ModeInfo(id: 'default', name: 'Default'),
                ModeInfo(id: 'auto', name: 'Auto'),
              ],
              onSelectModel: (m) => pickedModel = m,
              onSelectThoughtLevel: (t) => pickedThought = t,
              onSelectMode: (m) => pickedMode = m,
              onSubmit: (_, _) {},
              onStop: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Gemini 4 Neon'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Gemini 4 Carbon'));
        await tester.pumpAndSettle();
        expect(pickedModel, 'gemini-4-carbon');

        await tester.tap(find.text('High'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Low'));
        await tester.pumpAndSettle();
        expect(pickedThought, 'low');

        await tester.tap(find.text('Default'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Bypass permissions'));
        await tester.pumpAndSettle();
        expect(pickedMode, SessionSnapshot.bypassPermissionsModeId);
      },
    );

    testWidgets(
      'TranscriptView immediately unpins on small upward wheel scroll during streaming and stays unpinned after completion',
      (tester) async {
        final proc = _FakeAcpProcess();
        final controller = _makeController(proc);
        final composerController = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(() async {
          composerController.dispose();
          focusNode.dispose();
          await controller.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'orbit',
            ),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: PolyglotWindowScope(
                isWindowFocused: true,
                glowEnabled: false,
                fileIconThemeId: 'catppuccin',
                accentId: 'orbit',
                child: TranscriptView(
                  controller: controller,
                  composerController: composerController,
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
        await tester.pump(const Duration(milliseconds: 50));

        // Start a streaming turn and emit enough lines to overflow the viewport.
        final turnFuture = controller.sendPrompt('Generate a long response');
        await tester.pump(const Duration(milliseconds: 80));
        final longBlock = List<String>.generate(
          40,
          (i) => 'Line $i: Detailed streaming paragraph content for scrolling.',
        ).join('\n\n');
        proc.sendAssistantChunk(longBlock);
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 80));

        final scrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          ),
        );
        final pos = scrollable.position;
        expect(pos.maxScrollExtent, greaterThan(200));
        // Must sit cleanly at the real maxScrollExtent with zero phantom
        // SliverList overshoot past the bottom.
        expect((pos.maxScrollExtent - pos.pixels).abs(), lessThanOrEqualTo(2.0));

        // Small upward wheel scroll (24px — inside the old 48px snap-back band)
        // must immediately unpin from bottom even while streaming continues.
        final scrollCenter = tester.getCenter(find.byType(CustomScrollView));
        final pixelsBeforeUp = pos.pixels;
        final maxBeforeUp = pos.maxScrollExtent;
        final wheelPointer = TestPointer(1, PointerDeviceKind.mouse);
        wheelPointer.hover(scrollCenter);
        await tester.sendEventToBinding(
          wheelPointer.scroll(const Offset(0, -24)),
        );
        final pixelsRightAfterUp = pos.pixels;
        await tester.pump(const Duration(milliseconds: 60));
        final offsetAfterUp = pos.pixels;
        expect(
          offsetAfterUp,
          lessThan(pos.maxScrollExtent - 10),
          reason:
              'before=($pixelsBeforeUp/$maxBeforeUp), '
              'rightAfter=$pixelsRightAfterUp, '
              'afterPump=($offsetAfterUp/${pos.maxScrollExtent})',
        );

        // Additional streaming chunks grow maxScrollExtent, yet must NOT pull
        // the user back down to the bottom.
        proc.sendAssistantChunk(
          '\n\nMore streamed output line A\n\nMore streamed output line B\n\nMore streamed output line C',
        );
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 80));
        expect(pos.pixels, closeTo(offsetAfterUp, 2.0));
        expect(pos.maxScrollExtent - pos.pixels, greaterThan(40));

        // Finish generation and scroll upward another 30px — stays scrolled up.
        proc.completeLatestPrompt();
        await tester.pump(const Duration(milliseconds: 80));
        await turnFuture;
        await tester.pump(const Duration(milliseconds: 80));

        await tester.sendEventToBinding(
          wheelPointer.scroll(const Offset(0, -30)),
        );
        await tester.pump(const Duration(milliseconds: 60));
        expect(pos.pixels, lessThan(offsetAfterUp - 10));
      },
    );
  });
}
