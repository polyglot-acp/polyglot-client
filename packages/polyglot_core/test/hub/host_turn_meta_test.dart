import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

void main() {
  group('HostTurnMeta', () {
    test('resolves defaults cleanly for host and user turns', () {
      const host = HostTurnMeta(origin: TurnOrigin.host);
      expect(host.isHost, isTrue);
      expect(host.effectivePresentation, TurnPresentation.pill);
      expect(host.shouldTouchActivityTimestamp, isFalse);

      const user = HostTurnMeta();
      expect(user.isHost, isFalse);
      expect(user.effectivePresentation, TurnPresentation.bubble);
      expect(user.shouldTouchActivityTimestamp, isTrue);
    });

    test('roundtrips wire JSON with pillMeta', () {
      final meta = HostTurnMeta.hostPill(
        label: 'Distilled knowledge',
        icon: 'sparkle',
        undoToken: 'undo-42',
        hostTurnId: 'user_7',
      );
      final encoded = meta.toJson();
      final decoded = HostTurnMeta.tryFromJson(encoded);
      expect(decoded, equals(meta));
      expect(encoded['origin'], 'host');
      expect(encoded['presentation'], 'pill');
      expect(encoded['touchActivityTimestamp'], isFalse);
      expect(encoded['hostTurnId'], 'user_7');
      expect((encoded['pillMeta'] as Map)['label'], 'Distilled knowledge');
    });

    test('CatalogEntry roundtrips turnMeta via CatalogProjectionState', () {
      final pager = CatalogProjectionState(bootId: 'test-ht');
      final raw = <String, Object?>{
        'type': 'assistant_message',
        'id': 'msg_2',
        'timestamp': '2026-12-31T17:30:00Z',
        'text': 'Crystallized 1 card.',
        'isStreaming': false,
        'turnMeta': <String, Object?>{
          'origin': 'host',
          'presentation': 'pill',
          'touchActivityTimestamp': false,
          'hostTurnId': 'user_1',
          'pillMeta': <String, Object?>{
            'label': 'Distilled knowledge',
            'icon': 'sparkle',
          },
        },
      };
      final projected = pager.projectEntry(
        sessionId: 'sess-1',
        rawEntry: raw,
        seq: 1,
      );
      expect(projected.turnMeta?.hostTurnId, 'user_1');
      expect(projected.turnMeta?.pillMeta?.label, 'Distilled knowledge');
      final reparsed = CatalogEntry.fromJson(projected.toJson());
      expect(reparsed.turnMeta, equals(projected.turnMeta));
    });
  });

  group('projectHostTurnTimeline', () {
    test(
      'groups contiguous pill entries by hostTurnId and filters hidden entries',
      () {
        final entries = <({String id, HostTurnMeta? meta})>[
          (id: 'u1', meta: null),
          (id: 'a1', meta: null),
          (
            id: 'u2',
            meta: HostTurnMeta.hostPill(
              label: 'Distilled knowledge',
              icon: 'sparkle',
              hostTurnId: 'u2',
            ),
          ),
          (
            id: 't2',
            meta: const HostTurnMeta(
              origin: TurnOrigin.host,
              presentation: TurnPresentation.pill,
              hostTurnId: 'u2',
            ),
          ),
          (
            id: 'a2',
            meta: const HostTurnMeta(
              origin: TurnOrigin.host,
              presentation: TurnPresentation.pill,
              hostTurnId: 'u2',
            ),
          ),
          (
            id: 'u3',
            meta: const HostTurnMeta(
              origin: TurnOrigin.host,
              presentation: TurnPresentation.hidden,
              hostTurnId: 'u3',
            ),
          ),
          (id: 'u4', meta: null),
        ];

        final projected = projectHostTurnTimeline(
          entries,
          turnMetaOf: (e) => e.meta,
          idOf: (e) => e.id,
        );

        expect(projected, hasLength(4));
        expect(projected[0], isA<SingleHostTurnItem<({String id, HostTurnMeta? meta})>>());
        expect(projected[1], isA<SingleHostTurnItem<({String id, HostTurnMeta? meta})>>());
        final pill =
            projected[2] as CollapsedHostTurnPillItem<({String id, HostTurnMeta? meta})>;
        expect(pill.hostTurnId, 'u2');
        expect(pill.firstIndex, 2);
        expect(pill.entries.map((e) => e.id).toList(), ['u2', 't2', 'a2']);
        expect(pill.turnMeta.pillMeta?.label, 'Distilled knowledge');
        expect(
          (projected[3] as SingleHostTurnItem<({String id, HostTurnMeta? meta})>)
              .entry
              .id,
          'u4',
        );

        final withHidden = projectHostTurnTimeline(
          entries,
          turnMetaOf: (e) => e.meta,
          idOf: (e) => e.id,
          includeHidden: true,
        );
        expect(withHidden, hasLength(5));
      },
    );
  });
}
