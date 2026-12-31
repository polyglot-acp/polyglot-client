import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

void main() {
  group('CrossSessionWakeupGate (PLG-44)', () {
    Map<String, Object?> makeChildCompleted({
      String parentSessionId = 'parent-1',
      String childSessionId = 'child-1',
      String sourceNodeId = 'node-desktop',
      String? dispatchId,
      int? childTurnIndex,
      int? childMainlineEpoch,
      bool notifyParent = true,
    }) => <String, Object?>{
      'parentNodeId': 'node-phone',
      'parentSessionId': parentSessionId,
      'childSessionId': childSessionId,
      'sourceNodeId': sourceNodeId,
      'sourceSessionId': childSessionId,
      'status': 'completed',
      'summary': 'Done',
      'completedAt': '2027-01-01T00:00:00Z',
      'notifyParentOnComplete': notifyParent,
      'dispatchId': ?dispatchId,
      'childTurnIndex': ?childTurnIndex,
      'childMainlineEpoch': ?childMainlineEpoch,
    };

    test(
      'First-Wins: waitForTurn=true parks racing child_completed and suppresses on sync completion',
      () {
        final gate = CrossSessionWakeupGate();
        gate.registerDispatch(
          dispatchId: 'disp_1',
          parentSessionId: 'parent-1',
          childNodeId: 'node-desktop',
          childSessionId: 'child-1',
          waitForTurn: true,
        );

        // Racing async event arrives BEFORE sync HTTP/WS response returns.
        final parked = gate.evaluateIncomingChildCompleted(
          makeChildCompleted(dispatchId: 'disp_1', childTurnIndex: 2),
        );
        expect(parked.decision, WakeupGateDecision.park);
        expect(parked.shouldWakeParent, isFalse);
        expect(parked.payload['notifyParentOnComplete'], isFalse);

        // Sync response succeeds -> atomically consumes disp_1 and discards parked event.
        final released = gate.completeSyncDispatch(
          dispatchId: 'disp_1',
          completed: true,
          childNodeId: 'node-desktop',
          childSessionId: 'child-1',
          observedTurnIndex: 2,
        );
        expect(released, isNull);

        // Any duplicate async event with disp_1 is suppressed.
        final dup = gate.evaluateIncomingChildCompleted(
          makeChildCompleted(dispatchId: 'disp_1', childTurnIndex: 2),
        );
        expect(dup.decision, WakeupGateDecision.suppress);
        expect(dup.payload['notifyParentOnComplete'], isFalse);
      },
    );

    test(
      'waitForTurn=true timeout hands over to async delivery (including parked race event) exactly once',
      () {
        final gate = CrossSessionWakeupGate();
        gate.registerDispatch(
          dispatchId: 'disp_timeout',
          parentSessionId: 'parent-1',
          childNodeId: 'node-desktop',
          childSessionId: 'child-1',
          waitForTurn: true,
        );

        // Event arrives just as sync wait is timing out -> parked first.
        final parked = gate.evaluateIncomingChildCompleted(
          makeChildCompleted(dispatchId: 'disp_timeout', childTurnIndex: 3),
        );
        expect(parked.decision, WakeupGateDecision.park);

        // Sync call timed out -> hands over and releases parked event ONCE.
        final released = gate.completeSyncDispatch(
          dispatchId: 'disp_timeout',
          completed: false,
          childNodeId: 'node-desktop',
          childSessionId: 'child-1',
        );
        expect(released, isNotNull);
        expect(released!['notifyParentOnComplete'], isTrue);
        expect(released['dispatchId'], 'disp_timeout');

        // Re-delivery after handover is suppressed.
        final dup = gate.evaluateIncomingChildCompleted(
          makeChildCompleted(dispatchId: 'disp_timeout', childTurnIndex: 3),
        );
        expect(dup.decision, WakeupGateDecision.suppress);
      },
    );

    test(
      'backwards-compat fallback parks racing child_completed from pre-PLG-44 node omitting dispatchId',
      () {
        final gate = CrossSessionWakeupGate();
        gate.registerDispatch(
          dispatchId: 'disp_legacy_peer',
          parentSessionId: 'parent-1',
          childNodeId: 'node-legacy',
          childSessionId: 'child-9',
          waitForTurn: true,
        );

        final parked = gate.evaluateIncomingChildCompleted(
          makeChildCompleted(
            childSessionId: 'child-9',
            sourceNodeId: 'node-legacy',
          ),
        );
        expect(parked.decision, WakeupGateDecision.park);
        expect(parked.payload['notifyParentOnComplete'], isFalse);

        final released = gate.completeSyncDispatch(
          dispatchId: 'disp_legacy_peer',
          completed: true,
          childNodeId: 'node-legacy',
          childSessionId: 'child-9',
        );
        expect(released, isNull);
      },
    );

    test(
      'monotonic completed-turn watermark suppresses stale turn wakeups without blocking mid-turn peeks',
      () {
        final gate = CrossSessionWakeupGate();

        // Mid-turn read_session while child is running Turn 5 -> only 4 settled turns observed!
        final midTurnObserved = CrossSessionWakeupGate.computeObservedCompletedTurn(
          totalTurns: 5,
          status: 'running',
        );
        expect(midTurnObserved, 4);
        gate.recordObservation(
          parentSessionId: 'parent-1',
          childNodeId: 'node-desktop',
          childSessionId: 'child-1',
          observedTurnIndex: midTurnObserved,
        );

        // Stale Turn 4 completion is suppressed.
        final stale4 = gate.evaluateIncomingChildCompleted(
          makeChildCompleted(dispatchId: 'disp_4', childTurnIndex: 4),
        );
        expect(stale4.decision, WakeupGateDecision.suppress);

        // Active Turn 5 completion is NOT swallowed by the mid-turn peek!
        final fresh5 = gate.evaluateIncomingChildCompleted(
          makeChildCompleted(dispatchId: 'disp_5', childTurnIndex: 5),
        );
        expect(fresh5.decision, WakeupGateDecision.deliver);
        expect(fresh5.payload['notifyParentOnComplete'], isTrue);

        // Settled read_session at idle Turn 6 -> suppresses delayed Turn 6 wakeup.
        final settled6 = CrossSessionWakeupGate.computeObservedCompletedTurn(
          totalTurns: 6,
          status: 'idle',
        );
        expect(settled6, 6);
        gate.recordObservation(
          parentSessionId: 'parent-1',
          childNodeId: 'node-desktop',
          childSessionId: 'child-1',
          observedTurnIndex: settled6,
        );
        final stale6 = gate.evaluateIncomingChildCompleted(
          makeChildCompleted(dispatchId: 'disp_6', childTurnIndex: 6),
        );
        expect(stale6.decision, WakeupGateDecision.suppress);

        // Mainline reset advances epoch (0 -> 1): Turn 2 in epoch 1 is NOT
        // suppressed by epoch-0 Turn 6, while late epoch-0 Turn 7 IS suppressed.
        final postReset = gate.evaluateIncomingChildCompleted(
          makeChildCompleted(
            dispatchId: 'disp_e1_t2',
            childTurnIndex: 2,
            childMainlineEpoch: 1,
          ),
        );
        expect(postReset.decision, WakeupGateDecision.deliver);

        final lateOldEpoch = gate.evaluateIncomingChildCompleted(
          makeChildCompleted(
            dispatchId: 'disp_e0_t7',
            childTurnIndex: 7,
            childMainlineEpoch: 0,
          ),
        );
        expect(lateOldEpoch.decision, WakeupGateDecision.suppress);
      },
    );

    test(
      'cancelPendingDispatch clears rejected syncWaiting entries without blocking retries',
      () {
        final gate = CrossSessionWakeupGate();
        gate.registerDispatch(
          dispatchId: 'disp_busy',
          parentSessionId: 'parent-1',
          childNodeId: 'node-desktop',
          childSessionId: 'child-1',
          waitForTurn: true,
        );
        gate.cancelPendingDispatch('disp_busy');
        gate.registerDispatch(
          dispatchId: 'disp_busy',
          parentSessionId: 'parent-1',
          childNodeId: 'node-desktop',
          childSessionId: 'child-1',
          waitForTurn: false,
        );
        final res = gate.evaluateIncomingChildCompleted(
          makeChildCompleted(dispatchId: 'disp_busy', childTurnIndex: 1),
        );
        expect(res.decision, WakeupGateDecision.deliver);
      },
    );

    test(
      'legacy fallback does not wildcard-hijack unrelated child when syncWaiting childSessionId is null',
      () {
        final gate = CrossSessionWakeupGate();
        // Create-and-dispatch waitForTurn=true has no known childSessionId yet.
        gate.registerDispatch(
          dispatchId: 'disp_create_sync',
          parentSessionId: 'parent-1',
          childNodeId: 'node-legacy',
          childSessionId: null,
          waitForTurn: true,
        );
        // Unrelated existing child C1 finishes on the same legacy node without dispatchId.
        final unrelated = gate.evaluateIncomingChildCompleted(
          makeChildCompleted(
            childSessionId: 'child-existing',
            sourceNodeId: 'node-legacy',
          ),
        );
        expect(unrelated.decision, WakeupGateDecision.deliver);
        expect(unrelated.payload['notifyParentOnComplete'], isTrue);
      },
    );

    test(
      'LRU watermark refresh retains hot child and dispatch eviction preserves active syncWaiting over consumed entries',
      () {
        final gate = CrossSessionWakeupGate(
          maxTrackedDispatches: 3,
          maxTrackedWatermarks: 2,
        );
        // 1. Hot child-0 refreshed after child-1 -> adding child-2 evicts child-1, NOT child-0.
        gate.recordObservation(
          parentSessionId: 'parent-1',
          childNodeId: 'node-desktop',
          childSessionId: 'child-0',
          observedTurnIndex: 2,
        );
        gate.recordObservation(
          parentSessionId: 'parent-1',
          childNodeId: 'node-desktop',
          childSessionId: 'child-1',
          observedTurnIndex: 2,
        );
        gate.recordObservation(
          parentSessionId: 'parent-1',
          childNodeId: 'node-desktop',
          childSessionId: 'child-0',
          observedTurnIndex: 3,
        );
        gate.recordObservation(
          parentSessionId: 'parent-1',
          childNodeId: 'node-desktop',
          childSessionId: 'child-2',
          observedTurnIndex: 1,
        );
        // child-0 watermark (3) is still retained -> Turn 3 suppressed.
        expect(
          gate
              .evaluateIncomingChildCompleted(
                makeChildCompleted(childSessionId: 'child-0', childTurnIndex: 3),
              )
              .decision,
          WakeupGateDecision.suppress,
        );

        // 2. Active syncWaiting is preserved while consumed dispatches are evicted first.
        gate.registerDispatch(
          dispatchId: 'disp_active_sync',
          parentSessionId: 'parent-1',
          childNodeId: 'node-desktop',
          childSessionId: 'child-sync',
          waitForTurn: true,
        );
        for (var i = 0; i < 4; i++) {
          gate.registerDispatch(
            dispatchId: 'disp_done_$i',
            parentSessionId: 'parent-1',
            childNodeId: 'node-desktop',
            childSessionId: 'child-other',
            waitForTurn: false,
          );
          gate.completeSyncDispatch(
            dispatchId: 'disp_done_$i',
            completed: true,
            childNodeId: 'node-desktop',
          );
        }
        // disp_active_sync must still be syncWaiting -> parks racing completion.
        final parked = gate.evaluateIncomingChildCompleted(
          makeChildCompleted(
            dispatchId: 'disp_active_sync',
            childSessionId: 'child-sync',
            childTurnIndex: 1,
          ),
        );
        expect(parked.decision, WakeupGateDecision.park);
      },
    );

    test('evicts oldest dispatches and watermarks under configured bounds', () {
      final gate = CrossSessionWakeupGate(
        maxTrackedDispatches: 3,
        maxTrackedWatermarks: 2,
      );
      for (var i = 0; i < 5; i++) {
        gate.registerDispatch(
          dispatchId: 'disp_$i',
          parentSessionId: 'parent-1',
          childNodeId: 'node-1',
          childSessionId: 'child-$i',
          waitForTurn: false,
        );
        gate.recordObservation(
          parentSessionId: 'parent-1',
          childNodeId: 'node-1',
          childSessionId: 'child-$i',
          observedTurnIndex: i + 1,
        );
      }
      expect(gate.trackedDispatchCount, 3);
      expect(gate.trackedWatermarkCount, 2);
    });
  });

  group('HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete', () {
    test('enforces waitForTurn safety for legacy vs dispatchId callers', () {
      // Legacy waitForTurn=true without dispatchId ALWAYS disables async wakeup,
      // even if an agent forgot and passed explicit true.
      expect(
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          explicitValue: true,
          callerSessionId: 'parent-1',
          waitForTurn: true,
        ),
        isFalse,
      );
      // With dispatchId, waitForTurn=true defaults to true for timeout handover,
      // while still respecting explicit opt-out false.
      expect(
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          callerSessionId: 'parent-1',
          waitForTurn: true,
          dispatchId: 'disp_123',
        ),
        isTrue,
      );
      expect(
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          explicitValue: false,
          callerSessionId: 'parent-1',
          waitForTurn: true,
          dispatchId: 'disp_123',
        ),
        isFalse,
      );
      // Async waitForTurn=false defaults to true when parented.
      expect(
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          callerSessionId: 'parent-1',
          waitForTurn: false,
        ),
        isTrue,
      );
      // Unparented always false.
      expect(
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          explicitValue: true,
          callerSessionId: '',
          waitForTurn: false,
        ),
        isFalse,
      );
    });
  });
}
