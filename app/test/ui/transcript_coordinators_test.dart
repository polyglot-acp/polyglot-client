import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/features/transcript/controllers/transcript_scroll_coordinator.dart';
import 'package:polyglot/ui/features/transcript/controllers/transcript_search_coordinator.dart';

void main() {
  group('TranscriptSearchCoordinator', () {
    final entries = <TranscriptEntry>[
      UserPromptEntry(
        id: 'u1',
        text: 'Check Alpha gateway status',
        timestamp: DateTime.utc(2026, 12, 20, 10, 0),
      ),
      AssistantMessageEntry(
        id: 'a1',
        text: 'Alpha gateway healthy; checking Beta next',
        isStreaming: false,
        timestamp: DateTime.utc(2026, 12, 20, 10, 1),
      ),
      AssistantMessageEntry(
        id: 'a2',
        text: 'Alpha metrics confirmed',
        isStreaming: false,
        timestamp: DateTime.utc(2026, 12, 20, 10, 2),
      ),
    ];

    test('computes matches, focuses preferred entry, and wraps next/previous', () {
      final coordinator = TranscriptSearchCoordinator();
      addTearDown(coordinator.dispose);

      var notifications = 0;
      coordinator.addListener(() => notifications++);

      final initial = coordinator.recompute(
        entries: entries,
        query: 'alpha',
        preferredEntryId: 'a1',
      );
      expect(coordinator.matchCount, 3);
      expect(coordinator.activeMatchIndex, 1);
      expect(initial?.entryId, 'a1');
      expect(coordinator.activeMatchedEntryId, 'a1');
      expect(coordinator.matchedEntryIds, <String>{'u1', 'a1', 'a2'});

      expect(coordinator.next()?.entryId, 'a2');
      expect(coordinator.activeMatchIndex, 2);
      expect(coordinator.next()?.entryId, 'u1');
      expect(coordinator.activeMatchIndex, 0);

      expect(coordinator.previous()?.entryId, 'a2');
      expect(coordinator.activeMatchIndex, 2);

      // Reset index on new query and clear restores empty state.
      final reset = coordinator.recompute(
        entries: entries,
        query: 'beta',
        resetIndex: true,
      );
      expect(coordinator.matchCount, 1);
      expect(coordinator.activeMatchIndex, 0);
      expect(reset?.entryId, 'a1');

      coordinator.clear();
      expect(coordinator.hasMatches, isFalse);
      expect(coordinator.activeMatch, isNull);
      expect(coordinator.matchedEntryIds, isEmpty);
      expect(notifications, greaterThanOrEqualTo(5));
    });
  });

  group('TranscriptScrollCoordinator', () {
    test('switches to bottom-anchored mode above threshold or when hasMoreBefore', () {
      final coordinator = TranscriptScrollCoordinator(
        isMounted: () => true,
        selectionPausesAutoScroll: () => false,
      );
      addTearDown(coordinator.dispose);

      coordinator.resetAnchorFor(entryCount: 10, hasMoreBefore: false);
      expect(coordinator.bottomAnchored, isFalse);
      expect(coordinator.anchorIndex, 0);

      coordinator.resetAnchorFor(entryCount: 10, hasMoreBefore: true);
      expect(coordinator.bottomAnchored, isTrue);
      expect(coordinator.anchorIndex, 10);

      coordinator.shiftAnchorOnPrepend(5, 15);
      expect(coordinator.anchorIndex, 15);

      coordinator.clampAnchorTo(12);
      expect(coordinator.anchorIndex, 12);

      coordinator.anchorToRow(4, 12);
      expect(coordinator.bottomAnchored, isTrue);
      expect(coordinator.anchorIndex, 5);
    });

    test('unpins immediately on upward mouse wheel or trackpad pan-zoom', () {
      final coordinator = TranscriptScrollCoordinator(
        isMounted: () => true,
        selectionPausesAutoScroll: () => false,
      );
      addTearDown(coordinator.dispose);

      expect(coordinator.pinnedToBottom, isTrue);
      coordinator.onPointerSignal(
        const PointerScrollEvent(scrollDelta: Offset(0, -12)),
      );
      expect(coordinator.pinnedToBottom, isFalse);

      coordinator.pinnedToBottom = true;
      coordinator.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(panDelta: Offset(0, 8)),
      );
      expect(coordinator.pinnedToBottom, isFalse);
    });
  });
}
