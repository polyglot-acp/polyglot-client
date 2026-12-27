import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

void main() {
  group('HubChildCompletionRouting', () {
    Map<String, Object?> samplePayload({
      String? parentNodeId,
      String parentSessionId = 'sess-parent-1',
      String childSessionId = 'sess-child-1',
      String sourceNodeId = 'acpd-local',
      bool notifyParentOnComplete = true,
    }) => <String, Object?>{
      'parentNodeId': ?parentNodeId,
      'parentSessionId': parentSessionId,
      'childSessionId': childSessionId,
      'sourceNodeId': sourceNodeId,
      'sourceSessionId': childSessionId,
      'status': 'completed',
      'summary': 'Child turn finished.',
      'completedAt': '2026-12-27T17:00:00Z',
      'notifyParentOnComplete': notifyParentOnComplete,
    };

    test('prepareOutboundPayload rewrites Desktop & Mobile local engine aliases and preserves remote parentNodeId', () {
      // Desktop child finishing for a remote Phone parent.
      final desktopToPhone = HubChildCompletionRouting.prepareOutboundPayload(
        payload: samplePayload(
          sourceNodeId: 'acpd-local',
          parentNodeId: 'phone-device-001',
        ),
        localNodeId: 'desktop-device-001',
        isRegisteredAsNode: true,
      );
      expect(desktopToPhone, isNotNull);
      expect(desktopToPhone!['sourceNodeId'], 'desktop-device-001');
      expect(desktopToPhone['parentNodeId'], 'phone-device-001');

      // Mobile child finishing for a remote Desktop parent.
      final phoneToDesktop = HubChildCompletionRouting.prepareOutboundPayload(
        payload: samplePayload(
          sourceNodeId: 'android-local',
          parentNodeId: 'desktop-device-001',
        ),
        localNodeId: 'phone-device-001',
        isRegisteredAsNode: true,
      );
      expect(phoneToDesktop, isNotNull);
      expect(phoneToDesktop!['sourceNodeId'], 'phone-device-001');
      expect(phoneToDesktop['parentNodeId'], 'desktop-device-001');

      // Same-node local child normalizes both sourceNodeId and parentNodeId.
      final sameNode = HubChildCompletionRouting.prepareOutboundPayload(
        payload: samplePayload(
          sourceNodeId: 'android-local',
          parentNodeId: 'android-local',
        ),
        localNodeId: 'phone-device-001',
        isRegisteredAsNode: true,
      );
      expect(sameNode, isNotNull);
      expect(sameNode!['sourceNodeId'], 'phone-device-001');
      expect(sameNode['parentNodeId'], 'phone-device-001');
    });

    test('prepareOutboundPayload rejects unregistered nodes, empty nodeId, and remote-originated echoes', () {
      expect(
        HubChildCompletionRouting.prepareOutboundPayload(
          payload: samplePayload(sourceNodeId: 'acpd-local'),
          localNodeId: 'desktop-device-001',
          isRegisteredAsNode: false,
        ),
        isNull,
      );
      expect(
        HubChildCompletionRouting.prepareOutboundPayload(
          payload: samplePayload(sourceNodeId: 'acpd-local'),
          localNodeId: '',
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
          isRegisteredAsNode: true,
        ),
        isNull,
      );
    });

    test('prepareInboundForLocalEngine accepts matching remote completions and normalizes parentNodeId for acpd-core', () {
      // Desktop receiving completion from Phone: strips parentNodeId when localEngineNodeId omitted.
      final desktopInbound =
          HubChildCompletionRouting.prepareInboundForLocalEngine(
            payload: samplePayload(
              sourceNodeId: 'phone-device-001',
              parentNodeId: 'desktop-device-001',
            ),
            localNodeId: 'desktop-device-001',
          );
      expect(desktopInbound, isNotNull);
      expect(desktopInbound!.containsKey('parentNodeId'), isFalse);
      expect(desktopInbound['sourceNodeId'], 'phone-device-001');

      // Mobile receiving completion from Desktop: rewrites parentNodeId to `android-local` for acpd-ffi.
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
        ),
        isNull,
      );

      // Self-echo with local engine alias.
      expect(
        HubChildCompletionRouting.prepareInboundForLocalEngine(
          payload: samplePayload(
            sourceNodeId: 'acpd-local',
            parentNodeId: 'desktop-device-001',
          ),
          localNodeId: 'desktop-device-001',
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
  });
}
