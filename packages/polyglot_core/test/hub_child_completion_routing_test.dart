import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

void main() {
  group('HubChildCompletionRouting', () {
    Map<String, Object?> samplePayload({
      String? parentNodeId,
      String parentSessionId = 'sess-parent-1',
      String childSessionId = 'sess-child-1',
      String? sourceNodeId = 'desktop-ffi',
      bool notifyParentOnComplete = true,
    }) => <String, Object?>{
      'parentNodeId': ?parentNodeId,
      'parentSessionId': parentSessionId,
      'childSessionId': childSessionId,
      'sourceNodeId': ?sourceNodeId,
      'sourceSessionId': childSessionId,
      'status': 'completed',
      'summary': 'Child turn finished.',
      'completedAt': '2026-12-27T17:00:00Z',
      'notifyParentOnComplete': notifyParentOnComplete,
    };

    test('isLocalNodeRef matches empty, localNodeId, and explicit localEngineNodeId only', () {
      expect(
        HubChildCompletionRouting.isLocalNodeRef(
          null,
          localNodeId: 'desktop-device-001',
          localEngineNodeId: 'desktop-ffi',
        ),
        isTrue,
      );
      expect(
        HubChildCompletionRouting.isLocalNodeRef(
          '   ',
          localNodeId: 'desktop-device-001',
          localEngineNodeId: 'desktop-ffi',
        ),
        isTrue,
      );
      expect(
        HubChildCompletionRouting.isLocalNodeRef(
          'desktop-device-001',
          localNodeId: 'desktop-device-001',
          localEngineNodeId: 'desktop-ffi',
        ),
        isTrue,
      );
      expect(
        HubChildCompletionRouting.isLocalNodeRef(
          'desktop-ffi',
          localNodeId: 'desktop-device-001',
          localEngineNodeId: 'desktop-ffi',
        ),
        isTrue,
      );
      // Old hardcoded aliases are no longer accepted implicitly.
      for (final foreign in const <String>[
        'acpd-local',
        'android-local',
        'local',
        '__local__',
        'phone-device-001',
      ]) {
        expect(
          HubChildCompletionRouting.isLocalNodeRef(
            foreign,
            localNodeId: 'desktop-device-001',
            localEngineNodeId: 'desktop-ffi',
          ),
          isFalse,
          reason: '$foreign must not match desktop-ffi',
        );
      }
    });

    test('prepareOutboundPayload rewrites Desktop & Mobile localEngineNodeId, falls back on empty sourceNodeId, and preserves remote parentNodeId', () {
      // Desktop child ('desktop-ffi') finishing for a remote Phone parent.
      final desktopToPhone = HubChildCompletionRouting.prepareOutboundPayload(
        payload: samplePayload(
          sourceNodeId: 'desktop-ffi',
          parentNodeId: 'phone-device-001',
        ),
        localNodeId: 'desktop-device-001',
        localEngineNodeId: 'desktop-ffi',
        isRegisteredAsNode: true,
      );
      expect(desktopToPhone, isNotNull);
      expect(desktopToPhone!['sourceNodeId'], 'desktop-device-001');
      expect(desktopToPhone['parentNodeId'], 'phone-device-001');

      // Mobile child ('android-local') finishing for a remote Desktop parent.
      final phoneToDesktop = HubChildCompletionRouting.prepareOutboundPayload(
        payload: samplePayload(
          sourceNodeId: 'android-local',
          parentNodeId: 'desktop-device-001',
        ),
        localNodeId: 'phone-device-001',
        localEngineNodeId: 'android-local',
        isRegisteredAsNode: true,
      );
      expect(phoneToDesktop, isNotNull);
      expect(phoneToDesktop!['sourceNodeId'], 'phone-device-001');
      expect(phoneToDesktop['parentNodeId'], 'desktop-device-001');

      // Same-node local child normalizes both sourceNodeId and parentNodeId.
      final sameNode = HubChildCompletionRouting.prepareOutboundPayload(
        payload: samplePayload(
          sourceNodeId: 'desktop-ffi',
          parentNodeId: 'desktop-ffi',
        ),
        localNodeId: 'desktop-device-001',
        localEngineNodeId: 'desktop-ffi',
        isRegisteredAsNode: true,
      );
      expect(sameNode, isNotNull);
      expect(sameNode!['sourceNodeId'], 'desktop-device-001');
      expect(sameNode['parentNodeId'], 'desktop-device-001');

      // Empty or omitted sourceNodeId falls back to localNodeId.
      final emptySource = HubChildCompletionRouting.prepareOutboundPayload(
        payload: samplePayload(
          sourceNodeId: '',
          parentNodeId: 'phone-device-001',
        ),
        localNodeId: 'desktop-device-001',
        localEngineNodeId: 'desktop-ffi',
        isRegisteredAsNode: true,
      );
      expect(emptySource, isNotNull);
      expect(emptySource!['sourceNodeId'], 'desktop-device-001');
      expect(emptySource['parentNodeId'], 'phone-device-001');

      final omittedSource = HubChildCompletionRouting.prepareOutboundPayload(
        payload: samplePayload(
          sourceNodeId: null,
          parentNodeId: 'phone-device-001',
        ),
        localNodeId: 'desktop-device-001',
        localEngineNodeId: 'desktop-ffi',
        isRegisteredAsNode: true,
      );
      expect(omittedSource, isNotNull);
      expect(omittedSource!['sourceNodeId'], 'desktop-device-001');
    });

    test('prepareOutboundPayload rejects unregistered nodes, empty localNodeId, remote echoes, and unmatched engine aliases', () {
      expect(
        HubChildCompletionRouting.prepareOutboundPayload(
          payload: samplePayload(sourceNodeId: 'desktop-ffi'),
          localNodeId: 'desktop-device-001',
          localEngineNodeId: 'desktop-ffi',
          isRegisteredAsNode: false,
        ),
        isNull,
      );
      expect(
        HubChildCompletionRouting.prepareOutboundPayload(
          payload: samplePayload(sourceNodeId: 'desktop-ffi'),
          localNodeId: '',
          localEngineNodeId: 'desktop-ffi',
          isRegisteredAsNode: true,
        ),
        isNull,
      );
      expect(
        HubChildCompletionRouting.prepareOutboundPayload(
          payload: samplePayload(
            sourceNodeId: 'phone-device-001',
            parentNodeId: 'desktop-device-001',
          ),
          localNodeId: 'desktop-device-001',
          localEngineNodeId: 'desktop-ffi',
          isRegisteredAsNode: true,
        ),
        isNull,
      );
      // Unmatched legacy aliases are rejected rather than guessed.
      expect(
        HubChildCompletionRouting.prepareOutboundPayload(
          payload: samplePayload(
            sourceNodeId: 'acpd-local',
            parentNodeId: 'phone-device-001',
          ),
          localNodeId: 'desktop-device-001',
          localEngineNodeId: 'desktop-ffi',
          isRegisteredAsNode: true,
        ),
        isNull,
      );
    });

    test('prepareInboundForLocalEngine accepts matching remote completions and rewrites parentNodeId to localEngineNodeId', () {
      // Desktop receiving completion from Phone: rewrites parentNodeId to 'desktop-ffi'.
      final desktopInbound =
          HubChildCompletionRouting.prepareInboundForLocalEngine(
            payload: samplePayload(
              sourceNodeId: 'phone-device-001',
              parentNodeId: 'desktop-device-001',
            ),
            localNodeId: 'desktop-device-001',
            localEngineNodeId: 'desktop-ffi',
          );
      expect(desktopInbound, isNotNull);
      expect(desktopInbound!['parentNodeId'], 'desktop-ffi');
      expect(desktopInbound['sourceNodeId'], 'phone-device-001');

      // Mobile receiving completion from Desktop: rewrites parentNodeId to 'android-local'.
      final mobileInbound =
          HubChildCompletionRouting.prepareInboundForLocalEngine(
            payload: samplePayload(
              sourceNodeId: 'desktop-device-001',
              parentNodeId: 'phone-device-001',
            ),
            localNodeId: 'phone-device-001',
            localEngineNodeId: 'android-local',
          );
      expect(mobileInbound, isNotNull);
      expect(mobileInbound!['parentNodeId'], 'android-local');
      expect(mobileInbound['sourceNodeId'], 'desktop-device-001');

      // Empty localEngineNodeId strips parentNodeId.
      final strippedInbound =
          HubChildCompletionRouting.prepareInboundForLocalEngine(
            payload: samplePayload(
              sourceNodeId: 'phone-device-001',
              parentNodeId: 'desktop-device-001',
            ),
            localNodeId: 'desktop-device-001',
            localEngineNodeId: '',
          );
      expect(strippedInbound, isNotNull);
      expect(strippedInbound!.containsKey('parentNodeId'), isFalse);

      // Omitted parentNodeId falls back to ownsLocalParentSession lookup.
      final inferredLocal =
          HubChildCompletionRouting.prepareInboundForLocalEngine(
            payload: samplePayload(
              sourceNodeId: 'desktop-device-001',
              parentSessionId: 'sess-phone-local',
            ),
            localNodeId: 'phone-device-001',
            localEngineNodeId: 'android-local',
            ownsLocalParentSession: (sid) => sid == 'sess-phone-local',
          );
      expect(inferredLocal, isNotNull);
      expect(inferredLocal!['parentNodeId'], 'android-local');
    });

    test('prepareInboundForLocalEngine rejects self-echoes, foreign targets, and unknown unaddressed parents', () {
      // Self-echo with paired deviceId.
      expect(
        HubChildCompletionRouting.prepareInboundForLocalEngine(
          payload: samplePayload(
            sourceNodeId: 'desktop-device-001',
            parentNodeId: 'desktop-device-001',
          ),
          localNodeId: 'desktop-device-001',
          localEngineNodeId: 'desktop-ffi',
        ),
        isNull,
      );

      // Self-echo with local engine nodeId.
      expect(
        HubChildCompletionRouting.prepareInboundForLocalEngine(
          payload: samplePayload(
            sourceNodeId: 'desktop-ffi',
            parentNodeId: 'desktop-device-001',
          ),
          localNodeId: 'desktop-device-001',
          localEngineNodeId: 'desktop-ffi',
        ),
        isNull,
      );

      // Targets a different peer node.
      expect(
        HubChildCompletionRouting.prepareInboundForLocalEngine(
          payload: samplePayload(
            sourceNodeId: 'phone-device-001',
            parentNodeId: 'cloud-node-999',
          ),
          localNodeId: 'desktop-device-001',
          localEngineNodeId: 'desktop-ffi',
        ),
        isNull,
      );

      // Omitted parentNodeId for an unknown session.
      expect(
        HubChildCompletionRouting.prepareInboundForLocalEngine(
          payload: samplePayload(
            sourceNodeId: 'phone-device-001',
            parentSessionId: 'sess-unknown',
          ),
          localNodeId: 'desktop-device-001',
          localEngineNodeId: 'desktop-ffi',
          ownsLocalParentSession: (_) => false,
        ),
        isNull,
      );
    });

    test('resolveDelegatedNotifyParentOnComplete enables async parent wakeup by default while respecting explicit overrides and waitForTurn', () {
      expect(
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          callerSessionId: 'sess-parent-1',
        ),
        isTrue,
      );
      expect(
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          callerSessionId: 'sess-parent-1',
          waitForTurn: true,
        ),
        isFalse,
      );
      expect(
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          explicitValue: false,
          callerSessionId: 'sess-parent-1',
        ),
        isFalse,
      );
      expect(
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          explicitValue: true,
          callerSessionId: 'sess-parent-1',
          waitForTurn: true,
        ),
        isFalse,
      );
      expect(
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          explicitValue: true,
          callerSessionId: 'sess-parent-1',
          waitForTurn: true,
          dispatchId: 'disp_first_wins',
        ),
        isTrue,
      );
      expect(
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          callerSessionId: null,
        ),
        isFalse,
      );
    });

    test('HubMessageType exposes canonical orchestration.child_completed', () {
      expect(
        HubMessageType.orchestrationChildCompleted,
        'orchestration.child_completed',
      );
    });

    test('preserves optional childTitle through outbound and inbound routing', () {
      final raw = <String, Object?>{
        ...samplePayload(
          sourceNodeId: 'desktop-ffi',
          parentNodeId: 'phone-device-001',
        ),
        'childTitle': 'Integration Audit Worker',
      };
      final outbound = HubChildCompletionRouting.prepareOutboundPayload(
        payload: raw,
        localNodeId: 'desktop-device-001',
        localEngineNodeId: 'desktop-ffi',
        isRegisteredAsNode: true,
      );
      expect(outbound, isNotNull);
      expect(outbound!['childTitle'], 'Integration Audit Worker');

      final inbound = HubChildCompletionRouting.prepareInboundForLocalEngine(
        payload: outbound,
        localNodeId: 'phone-device-001',
        localEngineNodeId: 'android-local',
      );
      expect(inbound, isNotNull);
      expect(inbound!['childTitle'], 'Integration Audit Worker');
    });
  });
}
