import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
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

    testWidgets(
      'scheduleScrollToBottom resolves duration lazily and skips when unmounted, disposed, or non-smooth',
      (tester) async {
        var mounted = true;
        final coordinator = TranscriptScrollCoordinator(
          isMounted: () => mounted,
          selectionPausesAutoScroll: () => false,
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: SizedBox(
              height: 200,
              child: ListView.builder(
                controller: coordinator.controller,
                itemCount: 30,
                itemExtent: 40,
                itemBuilder: (_, i) => Text('row-$i'),
              ),
            ),
          ),
        );

        var resolveCalls = 0;
        Duration resolveDuration() {
          resolveCalls++;
          return const Duration(milliseconds: 120);
        }

        // 1. Unmounted before post-frame callback fires -> must NOT evaluate resolver.
        coordinator.scheduleScrollToBottom(
          smooth: true,
          resolveSmoothDuration: resolveDuration,
        );
        mounted = false;
        tester.binding.scheduleFrame();
        await tester.pump();
        expect(resolveCalls, 0);

        // 2. Mounted, attached, delta > 36, but smooth == false -> jumps without resolving duration.
        mounted = true;
        coordinator.scheduleScrollToBottom(
          smooth: false,
          resolveSmoothDuration: resolveDuration,
        );
        tester.binding.scheduleFrame();
        await tester.pump();
        expect(resolveCalls, 0);
        expect(
          coordinator.controller.offset,
          coordinator.controller.position.maxScrollExtent,
        );

        // 3. Mounted, attached, delta > 36, smooth == true -> evaluates resolver once and animates.
        coordinator.jumpToProgrammatic(0);
        coordinator.pinnedToBottom = true;
        coordinator.scheduleScrollToBottom(
          smooth: true,
          resolveSmoothDuration: resolveDuration,
        );
        tester.binding.scheduleFrame();
        await tester.pump();
        expect(resolveCalls, 1);
        await tester.pumpAndSettle();
        expect(
          coordinator.controller.offset,
          coordinator.controller.position.maxScrollExtent,
        );

        // 4. Disposed before post-frame callback fires -> must NOT evaluate resolver or throw.
        coordinator.jumpToProgrammatic(0);
        coordinator.scheduleScrollToBottom(
          smooth: true,
          resolveSmoothDuration: resolveDuration,
        );
        coordinator.dispose();
        tester.binding.scheduleFrame();
        await tester.pump();
        expect(resolveCalls, 1);
      },
    );

    testWidgets(
      'onScrollNotification handles upward unpin, near-bottom re-pin, and maybeAutoLoadOlderEntries',
      (tester) async {
        final coordinator = TranscriptScrollCoordinator(
          isMounted: () => true,
          selectionPausesAutoScroll: () => false,
        );
        addTearDown(coordinator.dispose);

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: NotificationListener<ScrollNotification>(
              onNotification: coordinator.onScrollNotification,
              child: SizedBox(
                height: 200,
                child: ListView.builder(
                  controller: coordinator.controller,
                  itemCount: 30,
                  itemExtent: 40,
                  itemBuilder: (_, i) => Text('row-$i'),
                ),
              ),
            ),
          ),
        );

        // Jump to bottom programmatically: stays pinned.
        coordinator.jumpToProgrammatic(
          coordinator.controller.position.maxScrollExtent,
        );
        await tester.pump();
        expect(coordinator.pinnedToBottom, isTrue);

        // Upward user scroll unpins.
        final ctx = tester.element(find.byType(ListView));
        coordinator.onScrollNotification(
          UserScrollNotification(
            metrics: coordinator.controller.position,
            context: ctx,
            direction: ScrollDirection.forward,
          ),
        );
        expect(coordinator.pinnedToBottom, isFalse);

        // Downward scroll ending within 24px of bottom re-pins.
        coordinator.onScrollNotification(
          ScrollUpdateNotification(
            metrics: FixedScrollMetrics(
              minScrollExtent: 0,
              maxScrollExtent: 1000,
              pixels: 985,
              viewportDimension: 200,
              axisDirection: AxisDirection.down,
              devicePixelRatio: 1.0,
            ),
            context: ctx,
            scrollDelta: 12,
          ),
        );
        expect(coordinator.pinnedToBottom, isTrue);

        // maybeAutoLoadOlderEntries skips when pinned with positive maxScrollExtent,
        // then triggers once unpinned near the top.
        var loadCalls = 0;
        final snap = SessionSnapshot(
          id: 's1',
          agentProfileId: 'mock',
          workspacePath: '/example/workspace',
          title: 'Test',
          status: SessionStatus.idle,
          createdAt: DateTime.utc(2026, 12, 20),
          hasMoreBefore: true,
        );
        coordinator.jumpToProgrammatic(0);
        coordinator.maybeAutoLoadOlderEntries(
          state: snap,
          onLoadOlder: () async => loadCalls++,
        );
        expect(loadCalls, 0);

        coordinator.pinnedToBottom = false;
        coordinator.maybeAutoLoadOlderEntries(
          state: snap,
          onLoadOlder: () async => loadCalls++,
        );
        expect(loadCalls, 1);
      },
    );
  });
}
