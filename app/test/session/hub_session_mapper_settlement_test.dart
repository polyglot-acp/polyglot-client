import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/agents/agent_error.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/hub_session_mapper.dart';
import 'package:polyglot/session/transcript_models.dart';

void main() {
  final baseTs = DateTime.utc(2026, 12, 14, 16, 50, 0);

  SessionSnapshot makeRunningSnapshot() => SessionSnapshot(
    id: 'sess-settle-1',
    agentProfileId: 'agy',
    workspacePath: '/tmp/ws',
    title: 'Settlement test',
    entries: <TranscriptEntry>[
      ThoughtEntry(
        id: 'th-1',
        timestamp: baseTs,
        startedAt: baseTs,
        text: 'Inspecting logs...',
      ),
      ToolCallEntry(
        id: 'tc-1',
        timestamp: baseTs,
        toolCallId: 'call_bg_1',
        title: 'hostname',
        kind: 'execute',
        status: ToolCallStatus.inProgress,
      ),
      AssistantMessageEntry(
        id: 'msg-1',
        timestamp: baseTs,
        text: 'Done :3',
        isStreaming: true,
        agentId: 'agy',
      ),
    ],
    entriesLoaded: true,
    status: SessionStatus.running,
    activityState: AgentActivityState.working,
    createdAt: baseTs,
    updatedAt: baseTs,
  );

  group('HubSessionMapper turn & tool settlement SoT alignment', () {
    test('settles stale streaming and in_progress tool calls on idle/error snapshot', () {
      final empty = SessionSnapshot(
        id: 'sess-snap-1',
        agentProfileId: 'agy',
        workspacePath: '/tmp/ws',
        title: 'Snap',
        createdAt: baseTs,
        updatedAt: baseTs,
      );

      final idleSnap = HubSessionMapper.applySnapshot(empty, <String, Object?>{
        'header': <String, Object?>{
          'id': 'sess-snap-1',
          'agentId': 'agy',
          'status': 'idle',
          'activityState': 'done',
        },
        'entries': <Map<String, Object?>>[
          <String, Object?>{
            'type': 'thought',
            'id': 'th-1',
            'text': 'Checking',
            'isStreaming': true,
          },
          <String, Object?>{
            'type': 'tool_call',
            'id': 'tc-1',
            'toolCallId': 'call_1',
            'title': 'ls logs',
            'status': 'in_progress',
          },
          <String, Object?>{
            'type': 'assistant_message',
            'id': 'a-1',
            'text': 'Finished',
            'isStreaming': true,
          },
        ],
      });

      expect((idleSnap.state.entries[0] as ThoughtEntry).isCompleted, isTrue);
      expect(
        (idleSnap.state.entries[1] as ToolCallEntry).status,
        ToolCallStatus.completed,
      );
      expect(
        (idleSnap.state.entries[2] as AssistantMessageEntry).isStreaming,
        isFalse,
      );

      final errSnap = HubSessionMapper.applySnapshot(empty, <String, Object?>{
        'header': <String, Object?>{
          'id': 'sess-snap-1',
          'agentId': 'agy',
          'status': 'error',
          'activityState': 'error',
        },
        'entries': <Map<String, Object?>>[
          <String, Object?>{
            'type': 'tool_call',
            'id': 'tc-err',
            'toolCallId': 'call_err',
            'title': 'run cmd',
            'status': 'in_progress',
          },
        ],
      });
      expect(
        (errSnap.state.entries[0] as ToolCallEntry).status,
        ToolCallStatus.failed,
      );

      final cancelledSnap = HubSessionMapper.applySnapshot(
        empty,
        <String, Object?>{
          'header': <String, Object?>{
            'id': 'sess-snap-1',
            'agentId': 'agy',
            'status': 'idle',
            'activityState': 'idle',
            'lastStopReason': 'cancelled',
          },
          'entries': <Map<String, Object?>>[
            <String, Object?>{
              'type': 'tool_call',
              'id': 'tc-cancel',
              'toolCallId': 'call_cancel',
              'title': 'run cmd',
              'status': 'in_progress',
            },
          ],
        },
      );
      expect(
        (cancelledSnap.state.entries[0] as ToolCallEntry).status,
        ToolCallStatus.failed,
      );

      final pendingApprovalSnap = HubSessionMapper.applySnapshot(
        empty,
        <String, Object?>{
          'header': <String, Object?>{
            'id': 'sess-snap-1',
            'agentId': 'agy',
            'status': 'idle',
            'activityState': 'idle',
          },
          'pendingApprovals': <Map<String, Object?>>[
            <String, Object?>{
              'approvalId': 'ap-1',
              'kind': 'permission',
              'permission': <String, Object?>{
                'toolCallId': 'call_ap',
                'title': 'rm -rf',
                'options': <Map<String, Object?>>[
                  <String, Object?>{
                    'optionId': 'allow_once',
                    'name': 'Allow',
                    'kind': 'allow_once',
                  },
                ],
              },
            },
          ],
          'entries': <Map<String, Object?>>[
            <String, Object?>{
              'type': 'tool_call',
              'id': 'tc-ap',
              'toolCallId': 'call_ap',
              'title': 'rm -rf',
              'status': 'in_progress',
            },
          ],
        },
      );
      expect(
        (pendingApprovalSnap.state.entries[0] as ToolCallEntry).status,
        ToolCallStatus.inProgress,
      );
    });

    test(
      'settles open entries on status_update (idle, cancelled, and error)',
      () {
        final running = makeRunningSnapshot();

        final endTurn = HubSessionMapper.applyDeltaOps(running, <Object?>[
          <String, Object?>{
            'op': 'status_update',
            'status': 'idle',
            'activityState': 'done',
            'lastStopReason': 'end_turn',
          },
        ], now: baseTs.add(const Duration(seconds: 5)));
        expect((endTurn.state.entries[0] as ThoughtEntry).isCompleted, isTrue);
        expect(
          (endTurn.state.entries[1] as ToolCallEntry).status,
          ToolCallStatus.completed,
        );
        expect(
          (endTurn.state.entries[2] as AssistantMessageEntry).isStreaming,
          isFalse,
        );

        final cancelled = HubSessionMapper.applyDeltaOps(running, <Object?>[
          <String, Object?>{
            'op': 'status_update',
            'status': 'idle',
            'activityState': 'idle',
            'lastStopReason': 'cancelled',
          },
        ], now: baseTs.add(const Duration(seconds: 5)));
        expect(
          (cancelled.state.entries[1] as ToolCallEntry).status,
          ToolCallStatus.failed,
        );
        expect(
          (cancelled.state.entries[2] as AssistantMessageEntry).isStreaming,
          isFalse,
        );
      },
    );

    test(
      'settles open tool calls on applyError and inventory status broadcasts',
      () {
        final running = makeRunningSnapshot();

        final errored = HubSessionMapper.applyError(
          running,
          error: const AgentError(message: 'connection lost'),
          now: baseTs.add(const Duration(seconds: 10)),
        );
        expect((errored.state.entries[0] as ThoughtEntry).isCompleted, isTrue);
        expect(
          (errored.state.entries[1] as ToolCallEntry).status,
          ToolCallStatus.failed,
        );
        expect(
          (errored.state.entries[2] as AssistantMessageEntry).isStreaming,
          isFalse,
        );

        final fromInventory = HubSessionMapper.settleEntriesForStatus(
          running,
          wireStatus: 'idle',
          now: baseTs.add(const Duration(seconds: 12)),
        );
        expect(fromInventory.status, SessionStatus.idle);
        expect(fromInventory.activityState, AgentActivityState.done);
        expect(
          (fromInventory.entries[1] as ToolCallEntry).status,
          ToolCallStatus.completed,
        );
        expect(
          (fromInventory.entries[2] as AssistantMessageEntry).isStreaming,
          isFalse,
        );

        final errFromInventory = HubSessionMapper.settleEntriesForStatus(
          running,
          wireStatus: 'error',
          now: baseTs.add(const Duration(seconds: 13)),
        );
        expect(errFromInventory.status, SessionStatus.error);
        expect(errFromInventory.activityState, AgentActivityState.error);
        expect(
          (errFromInventory.entries[1] as ToolCallEntry).status,
          ToolCallStatus.failed,
        );
      },
    );

    test(
      'maps tool_call_patch status aliases to canonical ToolCallStatus values',
      () {
        final running = makeRunningSnapshot();

        final cancelled = HubSessionMapper.applyDeltaOps(running, <Object?>[
          <String, Object?>{
            'op': 'tool_call_patch',
            'entryId': 'tc-1',
            'toolCallId': 'call_bg_1',
            'status': 'cancelled',
          },
        ]);
        expect(
          (cancelled.state.entries[1] as ToolCallEntry).status,
          ToolCallStatus.failed,
        );

        final done = HubSessionMapper.applyDeltaOps(running, <Object?>[
          <String, Object?>{
            'op': 'tool_call_patch',
            'entryId': 'tc-1',
            'toolCallId': 'call_bg_1',
            'status': 'done',
          },
        ]);
        expect(
          (done.state.entries[1] as ToolCallEntry).status,
          ToolCallStatus.completed,
        );
      },
    );

    test(
      'applies plan_replace and plan_update via shared parsePlanSteps across entries, steps, plan, and clears',
      () {
        final base = makeRunningSnapshot();

        final fromEntries = HubSessionMapper.applyDeltaOps(base, <Object?>[
          <String, Object?>{
            'op': 'plan_replace',
            'entries': <Object?>[
              <String, Object?>{'content': 'Step A', 'status': 'completed'},
            ],
          },
        ]);
        expect(fromEntries.state.plan, hasLength(1));
        expect(fromEntries.state.plan.single.content, 'Step A');
        expect(fromEntries.shouldSchedulePersist, isTrue);

        final fromSteps = HubSessionMapper.applyDeltaOps(
          fromEntries.state,
          <Object?>[
            <String, Object?>{
              'op': 'plan_update',
              'steps': <Object?>[
                <String, Object?>{'title': 'Step B', 'status': 'in_progress'},
              ],
            },
          ],
        );
        expect(fromSteps.state.plan, hasLength(1));
        expect(fromSteps.state.plan.single.content, 'Step B');
        expect(fromSteps.state.plan.single.status, 'in_progress');

        final fromPlanKey = HubSessionMapper.applyDeltaOps(
          fromSteps.state,
          <Object?>[
            <String, Object?>{
              'op': 'plan_update',
              'plan': <Object?>[
                <String, Object?>{'step': 'Step C', 'status': 'pending'},
              ],
            },
          ],
        );
        expect(fromPlanKey.state.plan, hasLength(1));
        expect(fromPlanKey.state.plan.single.content, 'Step C');

        // Non-list payload preserves existing plan state.
        final preserved = HubSessionMapper.applyDeltaOps(
          fromPlanKey.state,
          <Object?>[
            <String, Object?>{'op': 'plan_update', 'steps': 'invalid'},
          ],
        );
        expect(preserved.state.plan, hasLength(1));
        expect(preserved.state.plan.single.content, 'Step C');

        // Explicit empty list clears plan.
        final cleared = HubSessionMapper.applyDeltaOps(
          preserved.state,
          <Object?>[
            <String, Object?>{'op': 'plan_update', 'steps': <Object?>[]},
          ],
        );
        expect(cleared.state.plan, isEmpty);
        expect(cleared.shouldSchedulePersist, isTrue);
      },
    );
  });
}
