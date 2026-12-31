import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/hub_session_mapper.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/glow_layer.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/composer/composer_bar.dart';
import 'package:polyglot/ui/features/composer/markdown_text_controller.dart';
import 'package:polyglot/ui/features/composer/prompt_queue_tray.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';

import '../helpers/fake_acpd_engine_bridge.dart';
import '../helpers/test_fakes.dart';

/// Manual Hub Protocol v1 engine harness giving tests step-by-step control
/// over turn completion, streaming chunks, permissions, steering, and MCP args.
final class _ManualRustHarness {
  _ManualRustHarness({
    this.initialConfigOptions = const <ConfigOption>[],
  }) {
    engine = FakeAcpdEngineBridge(
      autoEchoPrompt: false,
      onPrompt: (eng, sess, payload, corrId) async {
        final text = (payload['prompt'] as String?) ?? '';
        final dispatchMode = (payload['dispatchMode'] as String?) ?? 'normal';
        final rawMcp = (payload['mcpServers'] as List?) ?? const [];
        promptMcpCalls.add(
          rawMcp
              .whereType<Map<Object?, Object?>>()
              .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
              .toList(growable: false),
        );

        final uEntry = <String, Object?>{
          'id': 'u-${++_entrySeq}',
          'type': 'user_prompt',
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'text': text,
          if (dispatchMode == 'steer') 'isSteered': true,
        };
        sess.entries.add(uEntry);

        if (dispatchMode == 'steer' && sess.status == 'running') {
          steeredPrompts.add(text);
          eng.emitDelta(sess.id, [
            {'op': 'entry_append', 'entry': uEntry},
          ]);
          eng.emitAck(corrId, {'detail': 'steered', 'sessionId': sess.id});
          return;
        }

        sess.status = 'running';
        sess.activityState = 'thinking';
        _activeAssistantEntryId = null;
        pendingPrompts.add(text);
        eng.emitAck(corrId, {'detail': 'accepted', 'sessionId': sess.id});
        eng.emitDelta(sess.id, [
          {'op': 'entry_append', 'entry': uEntry},
          {
            'op': 'status_update',
            'status': 'running',
            'activityState': 'thinking',
          },
        ]);
      },
      onPromptCancel: (eng, sess) {
        cancelCount++;
      },
      onConfigSet: (eng, sess, configId, value) async {
        if (configId == 'mode' && value == 'bypass-permissions') {
          sess.bypassPermissions = true;
        } else {
          if (configId == 'mode') sess.bypassPermissions = false;
          configChanges.add((configId: configId, value: value));
        }
        return null;
      },
    );
  }

  final List<ConfigOption> initialConfigOptions;
  late final FakeAcpdEngineBridge engine;
  final List<String> pendingPrompts = <String>[];
  final List<String> steeredPrompts = <String>[];
  final List<({String configId, String value})> configChanges = [];
  final List<List<Map<String, Object?>>> promptMcpCalls = [];
  final Map<Object, Map<String, Object?>> approvalOutcomes = {};
  int cancelCount = 0;
  int _entrySeq = 0;
  String? _activeAssistantEntryId;

  FakeRustSession get _sess => engine.sessions['sess-queue-1']!;

  void sendAssistantChunk(String text) {
    const sid = 'sess-queue-1';
    if (_activeAssistantEntryId == null) {
      final id = 'a-${++_entrySeq}';
      _activeAssistantEntryId = id;
      final entry = <String, Object?>{
        'id': id,
        'type': 'assistant_message',
        'timestamp': DateTime.now().toUtc().toIso8601String(),
        'text': text,
        'isStreaming': true,
      };
      _sess.entries.add(entry);
      engine.emitDelta(sid, [
        {'op': 'entry_append', 'entry': entry},
      ]);
    } else {
      engine.emitDelta(sid, [
        {
          'op': 'text_append',
          'entryId': _activeAssistantEntryId!,
          'field': 'text',
          'delta': text,
          'isStreaming': true,
        },
      ]);
    }
  }

  void sendPermissionRequest(Object key) {
    final sess = _sess;
    if (sess.queuedPrompts.isNotEmpty) {
      sess.isQueuePaused = true;
      sess.queuePauseReason = 'pendingPermission';
      engine.emitDelta(sess.id, [
        {
          'op': 'queue_replace',
          'queuedPrompts': List<Map<String, Object?>>.of(sess.queuedPrompts),
          'isPaused': true,
          'pauseReason': 'pendingPermission',
        },
      ]);
    }
    unawaited(
      engine
          .requestApproval(
            sessionId: sess.id,
            kind: 'permission',
            permission: const <String, Object?>{
              'toolCallId': 'tc-perm-1',
              'title': 'Run tests',
              'options': <Object?>[
                <String, Object?>{
                  'optionId': 'allow_once',
                  'name': 'Allow once',
                  'kind': 'allow_once',
                },
              ],
            },
          )
          .then((outcome) {
            approvalOutcomes[key] = outcome;
          }),
    );
  }

  void completeLatestPrompt({String stopReason = 'end_turn'}) {
    if (pendingPrompts.isNotEmpty) {
      pendingPrompts.removeLast();
    }
    final sess = _sess;
    final ops = <Map<String, Object?>>[];
    if (_activeAssistantEntryId != null) {
      ops.add({
        'op': 'entry_finalize',
        'entryId': _activeAssistantEntryId!,
        'isStreaming': false,
      });
      _activeAssistantEntryId = null;
    }
    sess.status = 'idle';
    sess.activityState = stopReason == 'end_turn' ? 'done' : 'idle';
    ops.add({
      'op': 'status_update',
      'status': 'idle',
      'activityState': sess.activityState,
      'lastStopReason': stopReason,
    });
    engine.emitDelta(sess.id, ops);
    if (stopReason == 'end_turn' &&
        !sess.isQueuePaused &&
        sess.queuedPrompts.isNotEmpty) {
      final next = sess.queuedPrompts.removeAt(0);
      engine.emitDelta(sess.id, [
        {
          'op': 'queue_replace',
          'queuedPrompts': List<Map<String, Object?>>.of(sess.queuedPrompts),
          'isPaused': sess.isQueuePaused,
        },
      ]);
      scheduleMicrotask(() {
        engine.onPrompt!(engine, sess, {
          'sessionId': sess.id,
          'prompt': next['text'] ?? '',
          'dispatchMode': 'normal',
        }, 'auto-drain');
      });
    }
  }

  void failLatestPrompt(String message) {
    if (pendingPrompts.isNotEmpty) {
      pendingPrompts.removeLast();
    }
    final sess = _sess;
    _activeAssistantEntryId = null;
    sess.status = 'error';
    sess.activityState = 'error';
    final ops = <Map<String, Object?>>[
      {
        'op': 'status_update',
        'status': 'error',
        'activityState': 'error',
        'detail': message,
      },
    ];
    if (sess.queuedPrompts.isNotEmpty) {
      sess.isQueuePaused = true;
      sess.queuePauseReason = 'error';
      ops.add({
        'op': 'queue_replace',
        'queuedPrompts': List<Map<String, Object?>>.of(sess.queuedPrompts),
        'isPaused': true,
        'pauseReason': 'error',
      });
    }
    engine.emitDelta(sess.id, ops);
  }

  void dispose() => engine.dispose();
}

SessionController _makeController(
  _ManualRustHarness harness, {
  PolyglotDatabase? db,
  bool persistQueue = false,
  bool Function()? shouldAttachBrowserMcp,
  Future<List<Map<String, Object?>>> Function()? extraBrowserMcpConfigs,
}) {
  return SessionController(
    id: 'sess-queue-1',
    profile: AgentPresets.agy(),
    workspacePath: '/workspace/polyglot',
    eventBus: AgentStateEventBus(),
    acpdEngine: harness.engine.bridge,
    cachedCapabilities: harness.initialConfigOptions.isNotEmpty
        ? AgentCapabilityProfile(
            agentId: 'agy',
            configOptions: harness.initialConfigOptions,
          )
        : null,
    database: db,
    shouldAttachBrowserMcp: shouldAttachBrowserMcp,
    extraBrowserMcpConfigs: extraBrowserMcpConfigs,
    shouldPersistQueue: () => persistQueue,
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
  group('SessionController — Prompt Queue, Safe Auto-Drain & Instant Send', () {
    test('auto-drains FIFO queue strictly on clean StopReason.endTurn', () async {
      final harness = _ManualRustHarness();
      final controller = _makeController(harness);
      addTearDown(harness.dispose);

      final firstTurn = controller.sendPrompt('Turn 1');
      await waitUntilCondition(
        () => controller.state.isBusy && harness.pendingPrompts.isNotEmpty,
      );
      expect(controller.state.isBusy, isTrue);
      expect(harness.pendingPrompts.single, 'Turn 1');

      controller.enqueuePrompt('Turn 2');
      controller.enqueuePrompt('Turn 3');
      await waitUntilCondition(() => controller.state.queuedPromptCount == 2);
      expect(controller.state.queuedPromptCount, 2);

      harness.sendAssistantChunk('Reply 1');
      harness.completeLatestPrompt(stopReason: 'end_turn');
      await firstTurn;
      await waitUntilCondition(
        () =>
            controller.state.queuedPromptCount == 1 &&
            harness.pendingPrompts.length == 1 &&
            harness.pendingPrompts.single == 'Turn 2',
      );

      expect(controller.state.queuedPromptCount, 1);
      expect(harness.pendingPrompts.single, 'Turn 2');

      harness.sendAssistantChunk('Reply 2');
      harness.completeLatestPrompt(stopReason: 'end_turn');
      await waitUntilCondition(
        () =>
            controller.state.queuedPromptCount == 0 &&
            harness.pendingPrompts.length == 1 &&
            harness.pendingPrompts.single == 'Turn 3',
      );

      expect(controller.state.queuedPromptCount, 0);
      expect(harness.pendingPrompts.single, 'Turn 3');

      harness.completeLatestPrompt(stopReason: 'end_turn');
      await waitUntilCondition(() => !controller.state.isBusy);
      expect(controller.state.isBusy, isFalse);

      await controller.close();
    });

    test('pauses queue on cancel, error & pending approval, then resumes on 1 click', () async {
      final harness = _ManualRustHarness();
      final controller = _makeController(harness);
      addTearDown(harness.dispose);

      final turn1 = controller.sendPrompt('Long task');
      await waitUntilCondition(() => controller.state.isBusy);
      controller.enqueuePrompt('Queued after cancel');
      await waitUntilCondition(() => controller.state.queuedPromptCount == 1);

      harness.sendPermissionRequest(99);
      await waitUntilCondition(
        () =>
            controller.state.pendingPermission != null &&
            controller.state.isQueuePaused,
      );
      expect(controller.state.pendingPermission, isNotNull);
      expect(controller.state.isQueuePaused, isTrue);
      expect(
        controller.state.queuePauseReason,
        PromptQueuePauseReason.pendingPermission,
      );

      controller.cancelTurn();
      harness.completeLatestPrompt(stopReason: 'cancelled');
      await turn1;
      await waitUntilCondition(
        () =>
            controller.state.queuePauseReason ==
            PromptQueuePauseReason.cancelled,
      );

      expect(controller.state.isQueuePaused, isTrue);
      expect(
        controller.state.queuePauseReason,
        PromptQueuePauseReason.cancelled,
      );
      expect(controller.state.queuedPromptCount, 1);
      expect(harness.pendingPrompts, isEmpty);

      final resumed = controller.resumeQueue();
      await waitUntilCondition(
        () =>
            !controller.state.isQueuePaused &&
            harness.pendingPrompts.isNotEmpty,
      );
      expect(controller.state.isQueuePaused, isFalse);
      expect(harness.pendingPrompts.single, 'Queued after cancel');

      controller.enqueuePrompt('After error');
      await waitUntilCondition(() => controller.state.queuedPromptCount == 1);
      harness.failLatestPrompt('Upstream failure');
      await resumed;
      await waitUntilCondition(
        () =>
            controller.state.isQueuePaused &&
            controller.state.queuePauseReason == PromptQueuePauseReason.error,
      );

      expect(controller.state.isQueuePaused, isTrue);
      expect(controller.state.queuePauseReason, PromptQueuePauseReason.error);
      expect(controller.state.queuedPromptCount, 1);

      await controller.close();
    });

    test('instantSendPrompt forwards steer dispatchMode cleanly while busy', () async {
      final harness = _ManualRustHarness();
      final controller = _makeController(harness);
      addTearDown(harness.dispose);

      final turn1 = controller.sendPrompt('Start refactor');
      await waitUntilCondition(() => controller.state.isBusy);
      expect(controller.supportsNativeSteer, isFalse);
      controller.setObservedSupportsNativeSteer(true);
      expect(controller.supportsNativeSteer, isTrue);

      await controller.instantSendPrompt('Also preserve public API');
      await waitUntilCondition(
        () =>
            harness.steeredPrompts.isNotEmpty &&
            controller.state.entries.whereType<UserPromptEntry>().last.isSteered,
      );
      expect(harness.cancelCount, 0);
      expect(harness.steeredPrompts.single, 'Also preserve public API');
      expect(
        controller.state.entries.whereType<UserPromptEntry>().last.isSteered,
        isTrue,
      );

      harness.completeLatestPrompt(stopReason: 'end_turn');
      await turn1;
      await controller.close();
    });

    test(
      'HubSessionMapper parses queued attachments/configOverrides, steer_state_update, and protects running background tasks on turn settlement',
      () {
        final now = DateTime(2026, 12, 15, 22);
        final base = SessionSnapshot(
          id: 'sess-adr2',
          agentProfileId: 'agy',
          workspacePath: '/repo',
          status: SessionStatus.running,
          activityState: AgentActivityState.working,
          entries: <TranscriptEntry>[
            ToolCallEntry(
              id: 'entry-fg',
              toolCallId: 'tc-fg',
              timestamp: now,
              title: 'Run tests',
              status: ToolCallStatus.inProgress,
            ),
            ToolCallEntry(
              id: 'entry-bg',
              toolCallId: 'tc-bg',
              timestamp: now,
              title: 'schedule',
              status: ToolCallStatus.inProgress,
            ),
          ],
        );

        final res1 = HubSessionMapper.applyDeltaOps(
          base,
          const <Map<String, Object?>>[
            {
              'op': 'queue_replace',
              'isPaused': false,
              'queuedPrompts': [
                {
                  'id': 'q-1',
                  'text': 'Review diff',
                  'createdAt': '2026-12-15T22:00:00Z',
                  'attachments': [
                    {
                      'id': 'att-1',
                      'kind': 'file',
                      'displayName': 'main.dart',
                      'path': '/repo/lib/main.dart',
                      'relativePath': 'lib/main.dart',
                    },
                  ],
                  'configOverrides': {'model': 'gemini-4-carbon'},
                  'restoreConfigAfterTurn': {'mode': 'default'},
                },
              ],
            },
            {
              'op': 'steer_state_update',
              'phase': 'awaiting_tool_boundary',
              'bufferedPrompts': [
                {
                  'id': 'st-1',
                  'text': 'Stop and check edge case',
                  'createdAt': '2026-12-15T22:00:01Z',
                },
              ],
            },
            {
              'op': 'background_tasks_replace',
              'tasks': [
                {
                  'id': 'bg-1',
                  'kind': 'timer',
                  'title': 'schedule',
                  'status': 'running',
                  'toolCallId': 'tc-bg',
                  'startedAt': '2026-12-15T22:00:00Z',
                },
              ],
            },
          ],
          now: now,
        );

        final q = res1.state.queuedPrompts.single;
        expect(q.attachments, hasLength(1));
        expect(q.attachments.single.displayName, 'main.dart');
        expect(q.configOverrides, {'model': 'gemini-4-carbon'});
        expect(q.restoreConfigAfterTurn, {'mode': 'default'});
        expect(res1.state.steerPhase, SteerPhase.awaitingToolBoundary);
        expect(res1.state.steerBuffer.single.text, 'Stop and check edge case');
        expect(res1.state.activeBackgroundTasks, hasLength(1));

        // Turn completes cleanly -> foreground tool settles to completed,
        // running background tool stays inProgress!
        final res2 = HubSessionMapper.applyDeltaOps(
          res1.state,
          const <Map<String, Object?>>[
            {
              'op': 'status_update',
              'status': 'idle',
              'activityState': 'done',
              'lastStopReason': 'end_turn',
            },
          ],
          now: now,
        );
        final fg = res2.state.entries
            .whereType<ToolCallEntry>()
            .firstWhere((e) => e.toolCallId == 'tc-fg');
        final bg = res2.state.entries
            .whereType<ToolCallEntry>()
            .firstWhere((e) => e.toolCallId == 'tc-bg');
        expect(fg.status, ToolCallStatus.completed);
        expect(bg.status, ToolCallStatus.inProgress);
      },
    );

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

  group('ComposerBar & PromptQueueTray — strict FIFO, steer buffer & tray controls', () {
    testWidgets(
      'Enter queues while busy, swap setting reverses behavior, tray is strict FIFO, and SteerBufferStrip escalates force interrupt',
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
        var forceInterruptCount = 0;
        var behavior = BusySubmitBehavior.enterQueuesCtrlEnterSteers;

        late StateSetter setHostState;
        var paused = true;
        var steerPhase = SteerPhase.idle;
        var steerBuffer = const <QueuedPromptItem>[];
        final backgroundTasks = <BackgroundTaskItem>[
          BackgroundTaskItem(
            id: 'bg-1',
            kind: BackgroundTaskKind.timer,
            title: 'schedule',
            status: 'running',
            startedAt: DateTime(2026, 12, 15),
          ),
        ];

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
                  steerPhase: steerPhase,
                  steerBuffer: steerBuffer,
                  backgroundTasks: backgroundTasks,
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
                  onForceInterruptSteer: () => forceInterruptCount++,
                  onRemoveQueuedPrompt: (id) {
                    setState(() => queued.removeWhere((q) => q.id == id));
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

        // Background task strip renders non-blocking running background task.
        expect(find.byKey(const ValueKey('background-tasks-strip')), findsOneWidget);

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

        // Strict FIFO: no reorder or promote buttons exist.
        expect(find.byTooltip('Move up in queue'), findsNothing);
        expect(find.byTooltip('Move down in queue'), findsNothing);
        expect(find.byTooltip('Send now (interrupt & send)'), findsNothing);

        // Click Resume queue on paused tray.
        await tester.tap(find.byKey(const ValueKey('queue-resume-button')));
        await tester.pumpAndSettle();
        expect(resumed, isTrue);

        // SteerBufferStrip appears during AwaitingToolBoundary and escalates force interrupt.
        setHostState(() {
          steerPhase = SteerPhase.awaitingToolBoundary;
          steerBuffer = [
            QueuedPromptItem(
              id: 'st-1',
              text: 'Wait, change approach',
              createdAt: DateTime(2026, 12, 15),
            ),
          ];
        });
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('steer-buffer-strip')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('steer-force-interrupt-button')));
        await tester.pumpAndSettle();
        expect(forceInterruptCount, 1);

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
        expect(textController.text, 'First queued prompt');
        expect(queued.map((q) => q.text), ['Second queued prompt']);
      },
    );

    test(
      'SessionController Bypass permissions auto-approves pending & subsequent permission requests and restores prompting on exit',
      () async {
        final harness = _ManualRustHarness();
        final session = _makeController(harness);
        addTearDown(() async {
          await session.close();
          session.dispose();
          harness.dispose();
        });

        await session.connect();

        harness.sendPermissionRequest('perm-1');
        await waitUntilCondition(() => session.state.pendingPermission != null);
        expect(session.state.pendingPermission, isNotNull);
        expect(harness.approvalOutcomes.containsKey('perm-1'), isFalse);

        await session.selectMode(SessionSnapshot.bypassPermissionsModeId);
        await waitUntilCondition(
          () =>
              session.state.pendingPermission == null &&
              harness.approvalOutcomes.containsKey('perm-1'),
        );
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
        expect(harness.approvalOutcomes.containsKey('perm-1'), isTrue);

        harness.sendPermissionRequest('perm-2');
        await waitUntilCondition(
          () => harness.approvalOutcomes.containsKey('perm-2'),
        );
        expect(session.state.pendingPermission, isNull);
        expect(harness.approvalOutcomes.containsKey('perm-2'), isTrue);

        await session.selectMode('default');
        expect(session.state.bypassPermissions, isFalse);
        harness.sendPermissionRequest('perm-3');
        await waitUntilCondition(() => session.state.pendingPermission != null);
        expect(session.state.pendingPermission, isNotNull);
        expect(harness.approvalOutcomes.containsKey('perm-3'), isFalse);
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
      'forwards updated MCP servers to Rust acpd-core before the next turn when settings change',
      () async {
        final harness = _ManualRustHarness();
        var attachBrowser = false;
        final controller = _makeController(
          harness,
          shouldAttachBrowserMcp: () => attachBrowser,
          extraBrowserMcpConfigs: () async => const <Map<String, Object?>>[
            <String, Object?>{
              'name': 'playwright',
              'command': 'npx',
              'args': <String>['@playwright/mcp'],
            },
          ],
        );
        addTearDown(() async {
          await controller.close();
          controller.dispose();
          harness.dispose();
        });

        final turn1 = controller.sendPrompt('turn 1');
        await waitUntilCondition(() => harness.promptMcpCalls.length == 1);
        expect(harness.promptMcpCalls, hasLength(1));
        expect(harness.promptMcpCalls.first, isEmpty);
        harness.completeLatestPrompt();
        await turn1;

        attachBrowser = true;
        final turn2 = controller.sendPrompt('turn 2');
        await waitUntilCondition(() => harness.promptMcpCalls.length == 2);
        expect(harness.promptMcpCalls, hasLength(2));
        expect(
          harness.promptMcpCalls.last.map((m) => m['name']),
          contains('playwright'),
        );
        expect(harness.pendingPrompts.single, 'turn 2');
        harness.completeLatestPrompt();
        await turn2;
      },
    );

    test(
      'forwards mid-turn model and thought-level switches directly to Rust acpd-core for deferred staging and per-prompt snapshots',
      () async {
        final harness = _ManualRustHarness(
          initialConfigOptions: const <ConfigOption>[
            ConfigOption(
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
            ConfigOption(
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
          ],
        );
        final controller = _makeController(harness);
        addTearDown(() async {
          await controller.close();
          controller.dispose();
          harness.dispose();
        });

        final turn1 = controller.sendPrompt('working turn');
        await waitUntilCondition(() => controller.state.isBusy);
        expect(controller.state.isBusy, isTrue);

        await controller.selectModel('gemini-4-carbon');
        await controller.selectThoughtLevel('low');
        expect(
          controller.state.modelConfigOption?.currentValue,
          'gemini-4-carbon',
        );
        expect(controller.state.thoughtLevelConfigOption?.currentValue, 'low');
        expect(harness.configChanges, hasLength(2));
        expect(harness.configChanges[0], (
          configId: 'model',
          value: 'gemini-4-carbon',
        ));
        expect(harness.configChanges[1], (
          configId: 'thought_level',
          value: 'low',
        ));

        harness.completeLatestPrompt();
        await turn1;
      },
    );

    test(
      'mid-turn switch to Bypass permissions takes effect immediately on the next permission request',
      () async {
        final harness = _ManualRustHarness();
        final controller = _makeController(harness);
        addTearDown(() async {
          await controller.close();
          controller.dispose();
          harness.dispose();
        });

        final turn1 = controller.sendPrompt('run sensitive task');
        await waitUntilCondition(() => controller.state.isBusy);
        expect(controller.state.isBusy, isTrue);
        expect(controller.state.pendingPermission, isNull);

        await controller.selectMode(SessionSnapshot.bypassPermissionsModeId);
        expect(controller.state.bypassPermissions, isTrue);

        harness.sendPermissionRequest(99);
        await waitUntilCondition(() => harness.approvalOutcomes[99] != null);
        expect(controller.state.pendingPermission, isNull);
        expect(harness.approvalOutcomes[99], isNotNull);

        harness.completeLatestPrompt();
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
        final harness = _ManualRustHarness();
        final controller = _makeController(harness);
        final composerController = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(() async {
          composerController.dispose();
          focusNode.dispose();
          await controller.close();
          harness.dispose();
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
        harness.sendAssistantChunk(longBlock);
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
        harness.sendAssistantChunk(
          '\n\nMore streamed output line A\n\nMore streamed output line B\n\nMore streamed output line C',
        );
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 80));
        expect(pos.pixels, closeTo(offsetAfterUp, 2.0));
        expect(pos.maxScrollExtent - pos.pixels, greaterThan(40));

        // Finish generation and scroll upward another 30px — stays scrolled up.
        harness.completeLatestPrompt();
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

    testWidgets(
      'BackgroundTasksStrip ellipsizes long command labels within narrow width without overflowing',
      (tester) async {
        const longCmd =
            r'$isoDir = Join-Path $env:TEMP "example-preview"; '
            r'New-Item -ItemType Directory -Force -Path $isoDir | Out-Null; '
            r'Start-Process -FilePath "C:\example\demo\app.exe" -Wait --verbose';
        await tester.pumpWidget(
          _wrapComposer(
            const Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 340,
                child: BackgroundTasksStrip(
                  tasks: [
                    BackgroundTaskItem(
                      id: 'bg-long-1',
                      title: longCmd,
                      kind: BackgroundTaskKind.daemon,
                      status: 'running',
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final pillRect = tester.getRect(
          find.byKey(const ValueKey<String>('bg-task-bg-long-1')),
        );
        expect(pillRect.width, lessThanOrEqualTo(340.0));
        final textWidget = tester.widget<Text>(find.textContaining(r'$isoDir'));
        expect(textWidget.maxLines, 1);
        expect(textWidget.overflow, TextOverflow.ellipsis);
        expect(find.byType(Tooltip), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('bg-task-cancel-bg-long-1')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'BackgroundTasksStrip renders per-task cancel button and dispatches taskId without overflowing',
      (tester) async {
        final cancelledIds = <String>[];
        await tester.pumpWidget(
          _wrapComposer(
            Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 340,
                child: BackgroundTasksStrip(
                  tasks: const [
                    BackgroundTaskItem(
                      id: 'bg-listen-1',
                      title: 'gh event listen --resource https://example.com/pr/1',
                      kind: BackgroundTaskKind.monitor,
                      status: 'running',
                    ),
                    BackgroundTaskItem(
                      id: 'bg-timer-2',
                      title: 'schedule check',
                      kind: BackgroundTaskKind.timer,
                      status: 'running',
                    ),
                  ],
                  onCancelTask: cancelledIds.add,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final cancelBtn1 = find.byKey(
          const ValueKey<String>('bg-task-cancel-bg-listen-1'),
        );
        final cancelBtn2 = find.byKey(
          const ValueKey<String>('bg-task-cancel-bg-timer-2'),
        );
        expect(cancelBtn1, findsOneWidget);
        expect(cancelBtn2, findsOneWidget);

        await tester.tap(cancelBtn1);
        await tester.pump();
        expect(cancelledIds, <String>['bg-listen-1']);

        await tester.tap(cancelBtn2);
        await tester.pump();
        expect(cancelledIds, <String>['bg-listen-1', 'bg-timer-2']);
      },
    );

    test(
      'SessionController.cancelBackgroundTask routes locally to acpdEngine and remotely to RemoteSessionDelegate without calling cancelTurn',
      () async {
        final harness = _ManualRustHarness();
        final localCtrl = _makeController(harness);
        addTearDown(() {
          localCtrl.dispose();
          harness.dispose();
        });

        await localCtrl.cancelBackgroundTask('bg-local-9');
        expect(harness.cancelCount, 0);
        final bgCancelEnvs = harness.engine.sentEnvelopes
            .where((e) => e['type'] == 'session.background_task.cancel')
            .toList(growable: false);
        expect(bgCancelEnvs, hasLength(1));
        final bgPayload = bgCancelEnvs.single['payload']! as Map;
        expect(bgPayload['sessionId'], 'sess-queue-1');
        expect(bgPayload['taskId'], 'bg-local-9');

        final remoteCancelledTasks = <String>[];
        var remoteCancelTurnCalls = 0;
        final remoteCtrl = SessionController.remote(
          snapshot: SessionSnapshot(
            id: 'remote-mirror-1',
            agentProfileId: AgentPresets.agy().id,
            workspacePath: '',
          ),
          profile: AgentPresets.agy(),
          eventBus: AgentStateEventBus(),
          remoteDelegate: RemoteSessionDelegate(
            nodeId: 'node-remote-1',
            remoteSessionId: 'sess-remote-1',
            onSendPrompt:
                (
                  _, {
                  dispatchMode = 'normal',
                  attachments = const [],
                  workflowModeName,
                  configOverrides,
                  restoreConfigAfterTurn,
                  forceInterrupt = false,
                  Object? turnMeta,
                }) async {},
            onCancelTurn: () => remoteCancelTurnCalls++,
            onCancelBackgroundTask: (taskId) async {
              remoteCancelledTasks.add(taskId);
            },
            onRespondToPermission: (_) {},
            onSetConfigOption:
                ({configId, value, modelId, modeId}) async => true,
          ),
        );
        addTearDown(remoteCtrl.dispose);

        await remoteCtrl.cancelBackgroundTask('bg-remote-7');
        expect(remoteCancelTurnCalls, 0);
        expect(remoteCancelledTasks, <String>['bg-remote-7']);
      },
    );
  });
}
