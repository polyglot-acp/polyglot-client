import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

void main() {
  group('TextSliceReassembler & EntryDetailReassembler', () {
    test('enforces contiguous [0, total) coverage and marks gaps incomplete', () {
      // 1. Missing leading prefix [5, 10) of 10 bytes -> incomplete.
      final missingPrefix = TextSliceReassembler();
      missingPrefix.addSlice(
        'world',
        const TextByteSlice(
          offsetBytes: 5,
          lengthBytes: 5,
          totalBytes: 10,
          isComplete: false,
        ),
      );
      expect(missingPrefix.isComplete, isFalse);
      expect(missingPrefix.isIncomplete, isTrue);

      // 2. Interior gap [0, 3) + [6, 10) -> incomplete.
      final interiorGap = TextSliceReassembler();
      interiorGap.addSlice(
        'abc',
        const TextByteSlice(
          offsetBytes: 0,
          lengthBytes: 3,
          totalBytes: 10,
          isComplete: false,
        ),
      );
      interiorGap.addSlice(
        'ghij',
        const TextByteSlice(
          offsetBytes: 6,
          lengthBytes: 4,
          totalBytes: 10,
          isComplete: false,
        ),
      );
      expect(interiorGap.isComplete, isFalse);
      expect(interiorGap.isIncomplete, isTrue);

      // Filling the missing interior slice [3, 6) completes [0, 10).
      interiorGap.addSlice(
        'def',
        const TextByteSlice(
          offsetBytes: 3,
          lengthBytes: 3,
          totalBytes: 10,
          isComplete: false,
        ),
      );
      expect(interiorGap.isComplete, isTrue);
      expect(interiorGap.isIncomplete, isFalse);
      expect(interiorGap.buildText(), 'abcdefghij');
    });

    test(
      'EntryDetailReassembler marks hasMore without nextCursor incomplete and handles replaced & resetToStart',
      () {
        final reassembler = EntryDetailReassembler();
        const target = EntryDetailTarget(entryId: 'tc-1');

        // Page claims hasMore=true but nextCursor=null -> explicitly incomplete!
        reassembler.applyPage(
          const SessionEntryDetailResult(
            sessionId: 'sess-1',
            target: target,
            detailTag: 'tag-1',
            notModified: false,
            resetToStart: false,
            items: <DetailPageItem>[
              ToolOutputDetailItem(
                partIndex: 0,
                partGeneration: 'gen-1',
                replaced: false,
                origin: ToolOutputOrigin.rawOutput,
                encoding: DetailTextEncoding.text,
                data: 'abc',
                slice: TextByteSlice(
                  offsetBytes: 0,
                  lengthBytes: 3,
                  totalBytes: 6,
                  isComplete: false,
                ),
              ),
            ],
            hasMore: true,
            nextCursor: null,
          ),
        );
        expect(reassembler.isIncomplete, isTrue);

        // In-place replacement (`replaced: true`) clears prior partial slice.
        reassembler.applyPage(
          const SessionEntryDetailResult(
            sessionId: 'sess-1',
            target: target,
            detailTag: 'tag-2',
            notModified: false,
            resetToStart: false,
            items: <DetailPageItem>[
              ToolOutputDetailItem(
                partIndex: 0,
                partGeneration: 'gen-2',
                replaced: true,
                origin: ToolOutputOrigin.rawOutput,
                encoding: DetailTextEncoding.text,
                data: 'replaced-ok',
                slice: TextByteSlice(
                  offsetBytes: 0,
                  lengthBytes: 11,
                  totalBytes: 11,
                  isComplete: true,
                ),
              ),
            ],
            hasMore: false,
            nextCursor: null,
          ),
        );
        expect(reassembler.isIncomplete, isFalse);
        expect(reassembler.parts.single.text, 'replaced-ok');

        // resetToStart clears all parts cleanly.
        reassembler.applyPage(
          const SessionEntryDetailResult(
            sessionId: 'sess-1',
            target: target,
            detailTag: 'tag-3',
            notModified: false,
            resetToStart: true,
            items: <DetailPageItem>[
              ThoughtDetailItem(
                partIndex: 0,
                partGeneration: 'gen-3',
                replaced: false,
                text: 'fresh-start',
                slice: TextByteSlice(
                  offsetBytes: 0,
                  lengthBytes: 11,
                  totalBytes: 11,
                  isComplete: true,
                ),
              ),
            ],
            hasMore: false,
            nextCursor: null,
          ),
        );
        expect(reassembler.isIncomplete, isFalse);
        expect(reassembler.parts.length, 1);
        expect(reassembler.parts.single.kind, DetailKind.thought);
        expect(reassembler.parts.single.text, 'fresh-start');
      },
    );
  });

  group('RunningDetailPullController', () {
    test(
      'emits 0 pulls when collapsed, coalesces bursts while in flight, stops on collapse/disconnect without auto-resume',
      () async {
        final reassembler = EntryDetailReassembler();
        var fetchCalls = 0;
        final pendingFetches = <Completer<SessionEntryDetailResult>>[];
        const target = EntryDetailTarget(entryId: 'tc-run-1');

        final controller = RunningDetailPullController(
          target: target,
          reassembler: reassembler,
          fetcher: ({
            required DetailTarget target,
            required DetailPageCursor? cursor,
            required String? ifNoneMatchTag,
          }) {
            fetchCalls++;
            final c = Completer<SessionEntryDetailResult>();
            pendingFetches.add(c);
            return c.future;
          },
        );

        // 1. Collapsed: detailTag updates produce 0 pulls.
        controller.onCatalogDetailTagChanged('live:1');
        controller.onCatalogDetailTagChanged('live:2');
        await Future<void>.delayed(Duration.zero);
        expect(fetchCalls, 0);

        // 2. Expand triggers 1 pull; 5 tag updates during flight coalesce to 1 follow-up.
        controller.expand(currentDetailTag: 'live:2');
        await Future<void>.delayed(Duration.zero);
        expect(fetchCalls, 1);

        controller.onCatalogDetailTagChanged('live:3');
        controller.onCatalogDetailTagChanged('live:4');
        controller.onCatalogDetailTagChanged('live:5');
        controller.onCatalogDetailTagChanged('live:6');
        expect(fetchCalls, 1);

        pendingFetches.removeAt(0).complete(
          const SessionEntryDetailResult(
            sessionId: 'sess-1',
            target: target,
            detailTag: 'live:2',
            notModified: false,
            resetToStart: false,
            items: <DetailPageItem>[
              ToolOutputDetailItem(
                partIndex: 0,
                partGeneration: 'g1',
                replaced: false,
                origin: ToolOutputOrigin.rawOutput,
                encoding: DetailTextEncoding.text,
                data: 'part-1',
                slice: TextByteSlice(
                  offsetBytes: 0,
                  lengthBytes: 6,
                  totalBytes: 6,
                  isComplete: true,
                ),
              ),
            ],
            hasMore: false,
            nextCursor: null,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        // Exactly 1 coalesced follow-up pull started for live:6!
        expect(fetchCalls, 2);

        // 3. Collapse while follow-up is in flight -> ignores late result and stops pulling.
        controller.collapse();
        pendingFetches.removeAt(0).complete(
          const SessionEntryDetailResult(
            sessionId: 'sess-1',
            target: target,
            detailTag: 'live:6',
            notModified: false,
            resetToStart: false,
            items: <DetailPageItem>[],
            hasMore: false,
            nextCursor: null,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        controller.onCatalogDetailTagChanged('live:7');
        await Future<void>.delayed(Duration.zero);
        expect(fetchCalls, 2);

        // 4. Re-expand, then disconnect -> stops and does NOT auto-resume on tag update.
        controller.expand(currentDetailTag: 'live:7');
        await Future<void>.delayed(Duration.zero);
        expect(fetchCalls, 3);
        controller.onDisconnected();
        controller.onCatalogDetailTagChanged('live:8');
        await Future<void>.delayed(Duration.zero);
        expect(fetchCalls, 3);
      },
    );

    test(
      'syncs authoritative detailTag from host response when ahead of last delta (no spin loop)',
      () async {
        const target = EntryDetailTarget(entryId: 'tc-ahead');
        final reassembler = EntryDetailReassembler();
        var fetchCalls = 0;

        final controller = RunningDetailPullController(
          target: target,
          reassembler: reassembler,
          fetcher: ({required target, cursor, ifNoneMatchTag}) async {
            fetchCalls++;
            return SessionEntryDetailResult(
              sessionId: 'sess-1',
              target: target,
              detailTag: 'live:9',
              notModified: false,
              resetToStart: false,
              items: const <DetailPageItem>[],
              hasMore: false,
              nextCursor: null,
            );
          },
        );

        controller.expand(currentDetailTag: 'live:7');
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        expect(fetchCalls, 1);

        // Delayed delta carrying the tag we already fetched triggers 0 requests.
        controller.onCatalogDetailTagChanged('live:9');
        await Future<void>.delayed(Duration.zero);
        expect(fetchCalls, 1);
      },
    );

    test(
      'TextSliceReassembler never silently concatenates disjoint slices across interior gaps',
      () {
        final reasm = TextSliceReassembler();
        reasm.addSlice(
          'abc',
          const TextByteSlice(
            offsetBytes: 0,
            lengthBytes: 3,
            totalBytes: 10,
            isComplete: false,
          ),
        );
        reasm.addSlice(
          'ghij',
          const TextByteSlice(
            offsetBytes: 6,
            lengthBytes: 4,
            totalBytes: 10,
            isComplete: true,
          ),
        );
        expect(reasm.isIncomplete, isTrue);
        expect(reasm.buildText(), 'abc');
      },
    );

    test(
      'multi-part running detail catches up earlier-part growth without blanking while preserving single-part tail resume',
      () async {
        const shell = HubEnvelopeShell(
          id: 'env-1',
          type: HubMessageType.sessionEntryDetailResult,
          timestamp: '2026-12-30T10:00:00Z',
          nodeId: 'node-1',
          correlationId: 'corr-1',
        );
        final projection = CatalogProjectionState(bootId: 'testboot');
        const target = EntryDetailTarget(entryId: 'sh-multi');
        final rawShell = <String, Object?>{
          'type': 'local_shell',
          'id': 'sh-multi',
          'timestamp': '2026-12-30T10:00:00Z',
          'command': 'make check',
          'workingDirectory': '/workspace/acme/demo-app',
          'isRunning': true,
          'stdout': 'out1 ',
          'stderr': 'warn ',
        };

        String projectTag(Map<String, Object?> raw) {
          final cat = projection.projectEntry(
            sessionId: 'sess-1',
            rawEntry: raw,
            seq: 0,
          );
          return (cat as LocalShellCatalogEntry).detailTag;
        }

        final reassembler = EntryDetailReassembler();
        var observedBlankAfterLoad = false;
        var hasLoadedOnce = false;
        Completer<void>? idleWaiter;

        late final RunningDetailPullController controller;
        controller = RunningDetailPullController(
          target: target,
          reassembler: reassembler,
          fetcher: ({required target, cursor, ifNoneMatchTag}) {
            final page = projection.buildEntryDetailPage(
              sessionId: 'sess-1',
              target: target,
              source: EntryDetailSource(rawEntry: rawShell, entryId: 'sh-multi'),
              kindsFilter: null,
              cursor: cursor,
              ifNoneMatchTag: ifNoneMatchTag,
              shell: shell,
            );
            return Future<SessionEntryDetailResult>.value(page);
          },
          onUpdated: () {
            final stdoutPart = reassembler.parts
                .where((p) => p.kind == DetailKind.shellStdout)
                .firstOrNull;
            if (hasLoadedOnce && (stdoutPart == null || (stdoutPart.text ?? '').isEmpty)) {
              observedBlankAfterLoad = true;
            }
            if (!controller.isLoading &&
                !reassembler.hasMore &&
                idleWaiter != null &&
                !idleWaiter!.isCompleted) {
              idleWaiter!.complete();
            }
          },
        );

        Future<void> waitIdle(void Function() trigger) {
          idleWaiter = Completer<void>();
          trigger();
          return idleWaiter!.future;
        }

        final tag1 = projectTag(rawShell);
        await waitIdle(() => controller.expand(currentDetailTag: tag1));
        hasLoadedOnce = true;
        expect(reassembler.isIncomplete, isFalse);
        expect(
          reassembler.parts
              .firstWhere((p) => p.kind == DetailKind.shellStdout)
              .text,
          'out1 ',
        );
        expect(
          reassembler.parts
              .firstWhere((p) => p.kind == DetailKind.shellStderr)
              .text,
          'warn ',
        );

        // Earlier part (stdout) grows while stderr stays unchanged.
        rawShell['stdout'] = 'out1 out2 ';
        final tag2 = projectTag(rawShell);
        await waitIdle(() => controller.onCatalogDetailTagChanged(tag2));
        expect(reassembler.isIncomplete, isFalse);
        expect(reassembler.detailTag, tag2);
        expect(
          reassembler.parts
              .firstWhere((p) => p.kind == DetailKind.shellStdout)
              .text,
          'out1 out2 ',
        );
        expect(
          reassembler.parts
              .firstWhere((p) => p.kind == DetailKind.shellStderr)
              .text,
          'warn ',
        );

        // Earlier part grows again and command completes.
        rawShell['stdout'] = 'out1 out2 FINAL';
        rawShell['isRunning'] = false;
        rawShell['exitCode'] = 0;
        final tag3 = projectTag(rawShell);
        await waitIdle(() => controller.onCatalogDetailTagChanged(tag3));
        expect(reassembler.isIncomplete, isFalse);
        expect(reassembler.detailTag, tag3);
        expect(
          reassembler.parts
              .firstWhere((p) => p.kind == DetailKind.shellStdout)
              .text,
          'out1 out2 FINAL',
        );
        expect(
          reassembler.parts
              .firstWhere((p) => p.kind == DetailKind.shellStderr)
              .text,
          'warn ',
        );
        expect(
          observedBlankAfterLoad,
          isFalse,
          reason: 'reloading from start must not blank already-displayed body',
        );

        // Control: single-part running entry preserves tail-resume bandwidth savings.
        const singleTarget = EntryDetailTarget(entryId: 'sh-single');
        final rawSingle = <String, Object?>{
          'type': 'local_shell',
          'id': 'sh-single',
          'timestamp': '2026-12-30T10:00:00Z',
          'command': 'echo hi',
          'workingDirectory': '/workspace/acme/demo-app',
          'isRunning': true,
          'stdout': 'out1 ',
          'stderr': '',
        };
        final singleReasm = EntryDetailReassembler();
        final singleCursors = <DetailPageCursor?>[];
        final singleSlices = <TextByteSlice>[];
        Completer<void>? singleIdle;
        late final RunningDetailPullController singleCtrl;
        singleCtrl = RunningDetailPullController(
          target: singleTarget,
          reassembler: singleReasm,
          fetcher: ({required target, cursor, ifNoneMatchTag}) {
            singleCursors.add(cursor);
            final page = projection.buildEntryDetailPage(
              sessionId: 'sess-1',
              target: target,
              source: EntryDetailSource(
                rawEntry: rawSingle,
                entryId: 'sh-single',
              ),
              kindsFilter: null,
              cursor: cursor,
              ifNoneMatchTag: ifNoneMatchTag,
              shell: shell,
            );
            for (final item in page.items) {
              if (item is ShellStdoutDetailItem) {
                singleSlices.add(item.slice);
              }
            }
            return Future<SessionEntryDetailResult>.value(page);
          },
          onUpdated: () {
            final waiter = singleIdle;
            if (!singleCtrl.isLoading &&
                !singleReasm.hasMore &&
                waiter != null &&
                !waiter.isCompleted) {
              waiter.complete();
            }
          },
        );

        final sTag1 = projectTag(rawSingle);
        singleIdle = Completer<void>();
        singleCtrl.expand(currentDetailTag: sTag1);
        await singleIdle.future;

        rawSingle['stdout'] = 'out1 out2 ';
        final sTag2 = projectTag(rawSingle);
        singleIdle = Completer<void>();
        singleCtrl.onCatalogDetailTagChanged(sTag2);
        await singleIdle.future;

        expect(singleCursors, hasLength(2));
        expect(singleCursors[0], isNull);
        expect(singleCursors[1], isNotNull);
        expect(singleCursors[1]!.partIndex, 0);
        expect(singleCursors[1]!.byteOffset, 5);
        expect(singleSlices.last.offsetBytes, 5);
        expect(singleSlices.last.lengthBytes, 5);
        expect(singleReasm.isIncomplete, isFalse);
        expect(singleReasm.parts.single.text, 'out1 out2 ');
      },
    );

    test(
      'accepts monotonic totalBytes growth mid-pagination while still rejecting shrink, overflow, and gaps',
      () async {
        const shell = HubEnvelopeShell(
          id: 'env-2',
          type: HubMessageType.sessionEntryDetailResult,
          timestamp: '2026-12-30T10:00:00Z',
          nodeId: 'node-1',
          correlationId: 'corr-2',
        );
        final projection = CatalogProjectionState(bootId: 'testboot2');
        const target = EntryDetailTarget(entryId: 'tc-big');
        final initialOutput = 'a' * 600000;
        final rawTool = <String, Object?>{
          'type': 'tool_call',
          'id': 'tc-big',
          'timestamp': '2026-12-30T10:00:00Z',
          'toolCallId': 'call-big',
          'title': 'Dump logs',
          'kind': 'execute',
          'status': 'in_progress',
          'rawOutput': initialOutput,
        };

        final initialTag =
            (projection.projectEntry(
                  sessionId: 'sess-1',
                  rawEntry: rawTool,
                  seq: 0,
                )
                as ToolCallCatalogEntry)
                .detailTag;

        final reassembler = EntryDetailReassembler();
        var pageCalls = 0;
        final done = Completer<void>();
        late final RunningDetailPullController controller;
        controller = RunningDetailPullController(
          target: target,
          reassembler: reassembler,
          fetcher: ({required target, cursor, ifNoneMatchTag}) {
            pageCalls++;
            if (pageCalls == 2) {
              // Append 4 bytes between page 1 and page 2 while still running.
              rawTool['rawOutput'] = '${initialOutput}MORE';
            }
            final page = projection.buildEntryDetailPage(
              sessionId: 'sess-1',
              target: target,
              source: EntryDetailSource(rawEntry: rawTool, entryId: 'tc-big'),
              kindsFilter: null,
              cursor: cursor,
              ifNoneMatchTag: ifNoneMatchTag,
              shell: shell,
            );
            return Future<SessionEntryDetailResult>.value(page);
          },
          onUpdated: () {
            if (!controller.isLoading &&
                !reassembler.hasMore &&
                !done.isCompleted) {
              done.complete();
            }
          },
        );

        controller.expand(currentDetailTag: initialTag);
        await done.future;

        expect(pageCalls, greaterThanOrEqualTo(3));
        expect(reassembler.isIncomplete, isFalse);
        expect(reassembler.parts.single.isComplete, isTrue);
        expect(reassembler.parts.single.text, '${initialOutput}MORE');

        // Shrinking totalBytes within the same generation must still fail integrity.
        final shrink = TextSliceReassembler();
        shrink.addSlice(
          'abcde',
          const TextByteSlice(
            offsetBytes: 0,
            lengthBytes: 5,
            totalBytes: 10,
            isComplete: false,
          ),
        );
        shrink.addSlice(
          'fgh',
          const TextByteSlice(
            offsetBytes: 5,
            lengthBytes: 3,
            totalBytes: 8,
            isComplete: true,
          ),
        );
        expect(shrink.hasIntegrityError, isTrue);
        expect(shrink.isIncomplete, isTrue);

        // Out-of-bounds slice must still fail integrity.
        final overflow = TextSliceReassembler();
        overflow.addSlice(
          'abcdef',
          const TextByteSlice(
            offsetBytes: 4,
            lengthBytes: 6,
            totalBytes: 8,
            isComplete: true,
          ),
        );
        expect(overflow.hasIntegrityError, isTrue);
        expect(overflow.isIncomplete, isTrue);
      },
    );

    test(
      'multi-part paginated pull catches earlier-part growth mid-pagination while running and when finishing',
      () async {
        const shell = HubEnvelopeShell(
          id: 'env-mid-1',
          type: HubMessageType.sessionEntryDetailResult,
          timestamp: '2026-12-30T10:00:00Z',
          nodeId: 'node-1',
          correlationId: 'corr-mid-1',
        );

        Future<void> runScenario({required bool finishOnGrowth}) async {
          final projection = CatalogProjectionState(
            bootId: finishOnGrowth ? 'midfin' : 'midrun',
          );
          final entryId = finishOnGrowth ? 'sh-mid-finish' : 'sh-mid-running';
          final target = EntryDetailTarget(entryId: entryId);
          final initialStdout = 'o' * 100000;
          final initialStderr = 'e' * 600000;
          final rawShell = <String, Object?>{
            'type': 'local_shell',
            'id': entryId,
            'timestamp': '2026-12-30T10:00:00Z',
            'command': 'build',
            'workingDirectory': '/workspace/acme/demo-app',
            'isRunning': true,
            'stdout': initialStdout,
            'stderr': initialStderr,
          };

          String projectTag() =>
              (projection.projectEntry(
                        sessionId: 'sess-1',
                        rawEntry: rawShell,
                        seq: 0,
                      )
                      as LocalShellCatalogEntry)
                  .detailTag;

          final reassembler = EntryDetailReassembler();
          var fetchCount = 0;
          var mutated = false;
          var hasLoadedOnce = false;
          var observedBlankAfterLoad = false;
          final done = Completer<void>();

          late final RunningDetailPullController controller;
          controller = RunningDetailPullController(
            target: target,
            reassembler: reassembler,
            fetcher: ({required target, cursor, ifNoneMatchTag}) {
              fetchCount++;
              if (fetchCount == 2 && !mutated) {
                mutated = true;
                rawShell['stdout'] = '${initialStdout}LATE';
                if (finishOnGrowth) {
                  rawShell['isRunning'] = false;
                  rawShell['exitCode'] = 0;
                }
              }
              final page = projection.buildEntryDetailPage(
                sessionId: 'sess-1',
                target: target,
                source: EntryDetailSource(rawEntry: rawShell, entryId: entryId),
                kindsFilter: null,
                cursor: cursor,
                ifNoneMatchTag: ifNoneMatchTag,
                shell: shell,
              );
              return Future<SessionEntryDetailResult>.value(page);
            },
            onUpdated: () {
              final stdoutPart = reassembler.parts
                  .where((p) => p.kind == DetailKind.shellStdout)
                  .firstOrNull;
              if (stdoutPart != null && (stdoutPart.text ?? '').isNotEmpty) {
                hasLoadedOnce = true;
              } else if (hasLoadedOnce) {
                observedBlankAfterLoad = true;
              }
              if (!controller.isLoading &&
                  !reassembler.hasMore &&
                  !done.isCompleted) {
                done.complete();
              }
            },
          );

          final initialTag = projectTag();
          controller.expand(currentDetailTag: initialTag);
          await done.future;

          final finalHostTag = projectTag();
          expect(reassembler.isIncomplete, isFalse);
          expect(reassembler.detailTag, finalHostTag);
          expect(
            reassembler.parts
                .firstWhere((p) => p.kind == DetailKind.shellStdout)
                .text,
            '${initialStdout}LATE',
          );
          expect(
            reassembler.parts
                .firstWhere((p) => p.kind == DetailKind.shellStderr)
                .text,
            initialStderr,
          );
          expect(
            observedBlankAfterLoad,
            isFalse,
            reason: 'automatic catch-up reload must not blank displayed body',
          );
        }

        await runScenario(finishOnGrowth: false);
        await runScenario(finishOnGrowth: true);
      },
    );

    test(
      'multi-part continuous growth caps automatic reload to one extra round, preserves body as incomplete, and recovers on next tag after growth stops',
      () async {
        const shell = HubEnvelopeShell(
          id: 'env-mid-2',
          type: HubMessageType.sessionEntryDetailResult,
          timestamp: '2026-12-30T10:00:00Z',
          nodeId: 'node-1',
          correlationId: 'corr-mid-2',
        );
        final projection = CatalogProjectionState(bootId: 'midcap');
        const target = EntryDetailTarget(entryId: 'sh-mid-grow');
        final baseStdout = 'o' * 100000;
        final baseStderr = 'e' * 600000;
        final rawShell = <String, Object?>{
          'type': 'local_shell',
          'id': 'sh-mid-grow',
          'timestamp': '2026-12-30T10:00:00Z',
          'command': 'stream',
          'workingDirectory': '/workspace/acme/demo-app',
          'isRunning': true,
          'stdout': baseStdout,
          'stderr': baseStderr,
        };

        String projectTag() =>
            (projection.projectEntry(
                      sessionId: 'sess-1',
                      rawEntry: rawShell,
                      seq: 0,
                    )
                    as LocalShellCatalogEntry)
                .detailTag;

        final reassembler = EntryDetailReassembler();
        var keepGrowing = true;
        var fetchCalls = 0;
        var firstRoundPages = 0;
        var sawFirstRoundEnd = false;
        Completer<void>? idleWaiter;

        late final RunningDetailPullController controller;
        controller = RunningDetailPullController(
          target: target,
          reassembler: reassembler,
          fetcher: ({required target, cursor, ifNoneMatchTag}) {
            fetchCalls++;
            final page = projection.buildEntryDetailPage(
              sessionId: 'sess-1',
              target: target,
              source: EntryDetailSource(
                rawEntry: rawShell,
                entryId: 'sh-mid-grow',
              ),
              kindsFilter: null,
              cursor: cursor,
              ifNoneMatchTag: ifNoneMatchTag,
              shell: shell,
            );
            if (!sawFirstRoundEnd) {
              firstRoundPages++;
              if (!page.hasMore) {
                sawFirstRoundEnd = true;
              }
            }
            if (keepGrowing) {
              rawShell['stdout'] = '${rawShell['stdout']! as String}x';
            }
            return Future<SessionEntryDetailResult>.value(page);
          },
          onUpdated: () {
            final waiter = idleWaiter;
            if (!controller.isLoading &&
                !reassembler.hasMore &&
                waiter != null &&
                !waiter.isCompleted) {
              waiter.complete();
            }
          },
        );

        final tag0 = projectTag();
        idleWaiter = Completer<void>();
        controller.expand(currentDetailTag: tag0);
        await idleWaiter.future;

        // Initial paginated round + at most one extra catch-up round.
        expect(firstRoundPages, greaterThanOrEqualTo(3));
        expect(fetchCalls, firstRoundPages * 2);
        expect(reassembler.isIncomplete, isTrue);
        expect(
          reassembler.parts
              .firstWhere((p) => p.kind == DetailKind.shellStdout)
              .text,
          isNotEmpty,
        );
        expect(
          reassembler.parts
              .firstWhere((p) => p.kind == DetailKind.shellStderr)
              .text,
          baseStderr,
        );

        // Once growth stops and a new detailTag arrives, content converges cleanly.
        keepGrowing = false;
        rawShell['stdout'] = '${rawShell['stdout']! as String}DONE';
        final finalTag = projectTag();
        idleWaiter = Completer<void>();
        controller.onCatalogDetailTagChanged(finalTag);
        await idleWaiter.future;

        expect(reassembler.isIncomplete, isFalse);
        expect(reassembler.detailTag, finalTag);
        expect(
          reassembler.parts
              .firstWhere((p) => p.kind == DetailKind.shellStdout)
              .text,
          rawShell['stdout'],
        );
        expect(
          reassembler.parts
              .firstWhere((p) => p.kind == DetailKind.shellStderr)
              .text,
          baseStderr,
        );
      },
    );
  });

  group('HubPageScheduler (connection-wide single-flight & 15s deadline)', () {
    test(
      'enforces maxConcurrent == 1 across 5 sessions with priority ordering and 15s deadline with zero auto-retry',
      () {
        fakeAsync((async) {
          final scheduler = HubPageScheduler();
          expect(scheduler.defaultDeadline, const Duration(seconds: 15));

          final dispatched = <String>[];
          var maxObservedInFlight = 0;

          Future<String> enqueue(
            String reqId,
            String sid,
            HubPagePriority priority,
          ) => scheduler.schedule<String>(
            requestId: reqId,
            sessionId: sid,
            priority: priority,
            onDispatch: (id) {
              dispatched.add(id);
              if (scheduler.stats.inFlightCount > maxObservedInFlight) {
                maxObservedInFlight = scheduler.stats.inFlightCount;
              }
            },
          );

          // S1 starts immediately (slot occupied).
          final f1 = enqueue('req-s1', 's1', HubPagePriority.backgroundResync);
          // S2..S5 queue up with mixed priorities.
          final f2 = enqueue('req-s2', 's2', HubPagePriority.backgroundResync);
          final f3 = enqueue('req-s3', 's3', HubPagePriority.activeHistoryPage);
          final f4 = enqueue('req-s4', 's4', HubPagePriority.activeEntryDetail);
          final f5 = enqueue('req-s5', 's5', HubPagePriority.activeSnapshot);

          expect(dispatched, equals(<String>['req-s1']));
          expect(maxObservedInFlight, 1);

          // Drop req-s1 response -> after 15s, req-s1 times out (no auto-retry)
          // and highest-priority req-s5 starts immediately!
          Object? err1;
          unawaited(f1.catchError((Object e) {
            err1 = e;
            return '';
          }));
          async.elapse(const Duration(seconds: 14, milliseconds: 999));
          expect(err1, isNull);
          expect(dispatched, equals(<String>['req-s1']));

          async.elapse(const Duration(milliseconds: 1));
          expect(err1, isA<HubPageTimeoutException>());
          expect(dispatched, equals(<String>['req-s1', 'req-s5']));

          // Late response for timed-out req-s1 MUST be ignored and MUST NOT
          // release req-s5's slot!
          expect(scheduler.completeByRequestId('req-s1', 'late-s1'), isFalse);
          expect(scheduler.stats.activeRequestId, 'req-s5');
          expect(scheduler.stats.ignoredLateResponseCount, 1);

          // Complete req-s5 -> req-s4 (activeEntryDetail) starts next.
          expect(scheduler.completeByRequestId('req-s5', 'ok-s5'), isTrue);
          expect(dispatched, equals(<String>['req-s1', 'req-s5', 'req-s4']));

          // Fail req-s4 -> req-s3 (activeHistoryPage) starts next.
          Object? err4;
          unawaited(f4.catchError((Object e) {
            err4 = e;
            return '';
          }));
          expect(
            scheduler.failByRequestId('req-s4', StateError('boom')),
            isTrue,
          );
          async.flushMicrotasks();
          expect(err4, isA<StateError>());
          expect(
            dispatched,
            equals(<String>['req-s1', 'req-s5', 'req-s4', 'req-s3']),
          );

          // Cancel session s3 while in flight -> req-s2 starts next.
          Object? err3;
          unawaited(f3.catchError((Object e) {
            err3 = e;
            return '';
          }));
          expect(scheduler.cancelSession('s3'), 1);
          async.flushMicrotasks();
          expect(err3, isA<HubPageCancelledException>());
          expect(
            dispatched,
            equals(<String>['req-s1', 'req-s5', 'req-s4', 'req-s3', 'req-s2']),
          );

          // Disconnect releases req-s2 cleanly.
          Object? err2;
          unawaited(f2.catchError((Object e) {
            err2 = e;
            return '';
          }));
          expect(scheduler.onDisconnected(), 1);
          async.flushMicrotasks();
          expect(err2, isA<HubPageCancelledException>());
          expect(scheduler.hasInFlight, isFalse);
          expect(scheduler.queuedCount, 0);
          expect(maxObservedInFlight, 1);

          // Verify f5 resolved with its exact value (never corrupted by late req-s1).
          String? val5;
          unawaited(f5.then((v) => val5 = v));
          async.flushMicrotasks();
          expect(val5, 'ok-s5');
        });
      },
    );
  });

  group('HubClientTransport ADR 0007 RPC & Entry Asset Integration', () {
    test(
      'executes scheduled subscribe, detail get, diffs read, dropped-response recovery, and HTTP entry asset streaming',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final observedAssetQueries = <Map<String, String>>[];
        final observedIfNoneMatch = <String?>[];
        final receivedWsTypes = <String>[];
        String? droppedSubscribeReqId;
        WebSocket? serverWs;

        server.listen((HttpRequest req) async {
          if (req.uri.path == '/v1/nodes') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(const <String, Object?>{'nodes': <Object?>[]}));
            await req.response.close();
            return;
          }
          if (req.uri.path == '/v1/nodes/node-1/files/raw') {
            observedAssetQueries.add(Map<String, String>.from(req.uri.queryParameters));
            final inm = req.headers.value(HttpHeaders.ifNoneMatchHeader);
            observedIfNoneMatch.add(inm);
            if (inm == '"sha256:abc"') {
              req.response
                ..statusCode = HttpStatus.notModified
                ..headers.set(HttpHeaders.etagHeader, '"sha256:abc"');
              await req.response.close();
              return;
            }
            final body = Uint8List.fromList(<int>[0x89, 0x50, 0x4E, 0x47]);
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType('image', 'png')
              ..headers.set(HttpHeaders.etagHeader, '"sha256:abc"')
              ..contentLength = body.length
              ..add(body);
            await req.response.close();
            return;
          }
          if (req.uri.path == '/v1/ws') {
            final ws = await WebSocketTransformer.upgrade(req);
            serverWs = ws;
            ws.listen((dynamic raw) {
              if (raw is! String) return;
              final env = HubEnvelope.fromJson(
                (jsonDecode(raw) as Map).map((k, v) => MapEntry(k.toString(), v)),
              );
              receivedWsTypes.add(env.type);
              if (env.type == HubMessageType.sessionSubscribe) {
                final sid = env.payload['sessionId'] as String?;
                if (sid == 'sess-drop') {
                  // Intentionally drop first subscribe response to test deadline release!
                  droppedSubscribeReqId = env.id;
                  return;
                }
                ws.add(
                  jsonEncode(
                    HubEnvelope(
                      type: HubMessageType.sessionSnapshot,
                      correlationId: env.id,
                      nodeId: 'node-1',
                      payload: <String, Object?>{
                        'header': <String, Object?>{
                          'id': sid,
                          'nodeId': 'node-1',
                          'title': 'OK',
                          'status': 'idle',
                        },
                        'seq': 1,
                        'entries': const <Object?>[],
                        'hasMoreBefore': false,
                        'nextBeforeCursor': null,
                        'totalEntryCount': 0,
                        'configOptions': const <Object?>[],
                        'pendingApprovalIds': const <Object?>[],
                      },
                    ).toJson(),
                  ),
                );
              } else if (env.type == HubMessageType.sessionEntryDetailGet) {
                ws.add(
                  jsonEncode(
                    HubEnvelope(
                      type: HubMessageType.sessionEntryDetailResult,
                      correlationId: env.id,
                      nodeId: 'node-1',
                      payload: <String, Object?>{
                        'sessionId': env.payload['sessionId'],
                        'target': env.payload['target'],
                        'detailTag': 'sha256:det1',
                        'notModified': false,
                        'resetToStart': false,
                        'items': <Map<String, Object?>>[
                          <String, Object?>{
                            'kind': 'thought',
                            'partIndex': 0,
                            'partGeneration': 'g0',
                            'replaced': false,
                            'text': 'deep thought',
                            'slice': <String, Object?>{
                              'offsetBytes': 0,
                              'lengthBytes': 12,
                              'totalBytes': 12,
                              'isComplete': true,
                            },
                          },
                        ],
                        'hasMore': false,
                        'nextCursor': null,
                      },
                    ).toJson(),
                  ),
                );
              } else if (env.type == HubMessageType.sessionDiffsRead) {
                ws.add(
                  jsonEncode(
                    HubEnvelope(
                      type: HubMessageType.sessionDiffsResult,
                      correlationId: env.id,
                      nodeId: 'node-1',
                      payload: <String, Object?>{
                        'sessionId': env.payload['sessionId'],
                        'sessionTitle': 'Demo',
                        'workspacePath': '/repo',
                        'diffCount': 1,
                        'diffs': <Map<String, Object?>>[
                          <String, Object?>{
                            'id': 'diff-1',
                            'toolCallId': 'call-edit-1',
                            'path': 'lib/a.dart',
                            'displayPath': 'lib/a.dart',
                            'status': 'modified',
                            'addedLines': 2,
                            'removedLines': 1,
                            'oldText': 'a\n',
                            'newText': 'a\nb\n',
                            'truncated': false,
                          },
                        ],
                      },
                    ).toJson(),
                  ),
                );
              }
            });
            return;
          }
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        });

        final snapshotsSeen = <String>[];
        final transport = HubClientTransport(
          autoReconnect: false,
          pageScheduler: HubPageScheduler(
            defaultDeadline: const Duration(milliseconds: 120),
          ),
          onUnhandledEnvelope: (env) {
            if (env.type == HubMessageType.sessionSnapshot) {
              snapshotsSeen.add(
                ((env.payload['header'] as Map?)?['id'] as String?) ?? '',
              );
            }
          },
        );

        try {
          await transport.connect(
            config: HubClientConnectionConfig(
              serverUrl: 'http://127.0.0.1:${server.port}',
              token: 'tok-test',
            ),
          );

          // 1. Dropped subscribe response times out and unblocks sess-ok cleanly!
          final fDrop = transport.subscribeRemoteSessionScheduled(
            'node-1',
            'sess-drop',
            trigger: HubSubscribeTrigger.manual,
          );
          final fOk = transport.subscribeRemoteSessionScheduled(
            'node-1',
            'sess-ok',
            trigger: HubSubscribeTrigger.manual,
          );

          await expectLater(fDrop, throwsA(isA<HubPageTimeoutException>()));
          final okSnap = await fOk;
          expect(okSnap.type, HubMessageType.sessionSnapshot);
          expect(snapshotsSeen, equals(<String>['sess-ok']));

          // Send a LATE snapshot for the timed-out sess-drop -> MUST be dropped!
          // Follow immediately with an ordered RPC on the same WS stream so
          // the late frame is guaranteed processed before asserting stats (no
          // wall-clock delay).
          serverWs!.add(
            jsonEncode(
              HubEnvelope(
                type: HubMessageType.sessionSnapshot,
                correlationId: droppedSubscribeReqId,
                nodeId: 'node-1',
                payload: <String, Object?>{
                  'header': <String, Object?>{'id': 'sess-drop'},
                  'seq': 1,
                },
              ).toJson(),
            ),
          );

          // 2. Fetch entry detail via scheduled single-flight RPC.
          final detail = await transport.fetchRemoteSessionEntryDetail(
            nodeId: 'node-1',
            sessionId: 'sess-ok',
            target: const EntryDetailTarget(entryId: 'th-1'),
          );
          expect(detail.items.single, isA<ThoughtDetailItem>());
          expect((detail.items.single as ThoughtDetailItem).text, 'deep thought');
          expect(snapshotsSeen, equals(<String>['sess-ok']));
          expect(transport.pageScheduler.stats.ignoredLateResponseCount, 1);

          // 2b. Cancelling a detail fetch via cancelToken immediately releases
          // the single-flight HubPageScheduler slot without waiting 15s.
          final cancelTok = HubRelayCancellationToken();
          final cancelledFuture = transport.fetchRemoteSessionEntryDetail(
            nodeId: 'node-1',
            sessionId: 'sess-ok',
            target: const EntryDetailTarget(entryId: 'th-cancelled'),
            cancelToken: cancelTok,
          );
          cancelTok.cancel();
          await expectLater(
            cancelledFuture,
            throwsA(isA<HubPageCancelledException>()),
          );
          expect(transport.pageScheduler.stats.inFlightCount, 0);

          // 3. Fetch session diffs via session.diffs.read -> session.diffs.result.
          final diffs = await transport.fetchRemoteSessionDiffs(
            nodeId: 'node-1',
            sessionId: 'sess-ok',
            includeContent: true,
          );
          expect(diffs.diffCount, 1);
          expect(diffs.diffs.single.path, 'lib/a.dart');

          // 4. Fetch entry asset bytes over HTTP with exact mutually-exclusive query params + 304.
          final assetRes = await transport.fetchRemoteEntryAssetBytes(
            nodeId: 'node-1',
            sessionId: 'sess-ok',
            entryId: 'tc-img-1',
            assetId: 'img-0',
            traceEntryId: 'tr-1',
            maxWidth: 1024,
          );
          expect(assetRes.bytes, equals(<int>[0x89, 0x50, 0x4E, 0x47]));
          expect(assetRes.etag, '"sha256:abc"');
          expect(
            observedAssetQueries.first,
            equals(<String, String>{
              'sessionId': 'sess-ok',
              'entryId': 'tc-img-1',
              'assetId': 'img-0',
              'traceEntryId': 'tr-1',
              'maxWidth': '1024',
            }),
          );
          expect(observedAssetQueries.first.containsKey('path'), isFalse);

          final notModRes = await transport.fetchRemoteEntryAssetBytes(
            nodeId: 'node-1',
            sessionId: 'sess-ok',
            entryId: 'tc-img-1',
            assetId: 'img-0',
            ifNoneMatch: '"sha256:abc"',
          );
          expect(notModRes.notModified, isTrue);
          expect(observedIfNoneMatch.last, '"sha256:abc"');
        } finally {
          transport.dispose();
          await server.close(force: true);
        }
      },
    );
  });
}
