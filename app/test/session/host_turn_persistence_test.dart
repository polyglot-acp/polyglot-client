import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/session/hub_catalog_mapper.dart';
import 'package:polyglot/session/hub_session_mapper.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/transcript_models.dart';

void main() {
  group('ADR 0019 host maintenance turn persistence & mapper invariants', () {
    test(
      'PolyglotDatabase roundtrips turnMeta on all 4 entry types, queued prompts, and legacy null rows',
      () {
        final db = PolyglotDatabase.inMemory();
        addTearDown(db.close);

        final ts = DateTime.utc(2026, 12, 31, 12, 0, 0);
        const hostMeta = HostTurnMeta(
          origin: TurnOrigin.host,
          presentation: TurnPresentation.pill,
          touchActivityTimestamp: false,
          hostTurnId: 'ht_sqlite_01',
          pillMeta: HostTurnPillMeta(
            label: 'Distilled 2 knowledge cards',
            icon: 'sparkle',
            undoToken: 'undo_01',
          ),
        );
        const hiddenMeta = HostTurnMeta(
          origin: TurnOrigin.host,
          presentation: TurnPresentation.hidden,
          touchActivityTimestamp: false,
          hostTurnId: 'ht_hidden_01',
        );

        final snapshot = SessionSnapshot(
          id: 'sess-host-db-1',
          agentProfileId: 'agy',
          workspacePath: '/workspace/demo-app',
          createdAt: ts,
          updatedAt: ts,
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u-legacy',
              timestamp: ts,
              text: 'Human prompt without turnMeta',
            ),
            UserPromptEntry(
              id: 'u-host',
              timestamp: ts.add(const Duration(seconds: 1)),
              text: 'Internal distillation prompt',
              turnMeta: hostMeta,
            ),
            ThoughtEntry(
              id: 't-host',
              timestamp: ts.add(const Duration(seconds: 2)),
              text: 'Reviewing session facts',
              startedAt: ts.add(const Duration(seconds: 2)),
              completedAt: ts.add(const Duration(seconds: 3)),
              turnMeta: hostMeta,
            ),
            ToolCallEntry(
              id: 'tc-host',
              timestamp: ts.add(const Duration(seconds: 3)),
              toolCallId: 'call-1',
              title: 'Inspect knowledge',
              kind: 'read',
              status: ToolCallStatus.completed,
              turnMeta: hostMeta,
            ),
            AssistantMessageEntry(
              id: 'a-host',
              timestamp: ts.add(const Duration(seconds: 4)),
              text: '{"cards":[]}',
              isStreaming: false,
              turnMeta: hiddenMeta,
            ),
          ],
          queuedPrompts: <QueuedPromptItem>[
            QueuedPromptItem(
              id: 'q-host-1',
              text: 'Queued maintenance check',
              createdAt: ts.add(const Duration(seconds: 5)),
              turnMeta: hostMeta,
            ),
          ],
        );

        db.saveSession(snapshot, persistQueue: true);

        final reloaded = db
            .loadAllSessions()
            .firstWhere((s) => s.id == 'sess-host-db-1');
        expect(reloaded.entries, hasLength(5));
        expect(reloaded.entries[0].turnMeta, isNull);
        expect(reloaded.entries[1].turnMeta, hostMeta);
        expect(reloaded.entries[2].turnMeta, hostMeta);
        expect(reloaded.entries[3].turnMeta, hostMeta);
        expect(reloaded.entries[4].turnMeta, hiddenMeta);
        expect(reloaded.queuedPrompts, hasLength(1));
        expect(reloaded.queuedPrompts.single.turnMeta, hostMeta);

        // Host prompt must never hijack displayTitle fallback.
        final hostOnlySession = SessionSnapshot(
          id: 'sess-host-only',
          agentProfileId: 'agy',
          workspacePath: '/workspace/demo-app',
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u-host-first',
              timestamp: ts,
              text: 'Internal maintenance instruction',
              turnMeta: hostMeta,
            ),
            UserPromptEntry(
              id: 'u-human-second',
              timestamp: ts.add(const Duration(seconds: 2)),
              text: 'Real human question',
            ),
          ],
        );
        expect(hostOnlySession.displayTitle, 'Real human question');
      },
    );

    test(
      'HubSessionMapper freezes updatedAt on touchActivityTimestamp=false deltas and detects turnMeta change in applySnapshot',
      () {
        final t0 = DateTime.utc(2026, 12, 31, 10, 0, 0);
        final t1 = DateTime.utc(2026, 12, 31, 10, 5, 0);
        final t2 = DateTime.utc(2026, 12, 31, 10, 10, 0);
        const hostMeta = HostTurnMeta(
          origin: TurnOrigin.host,
          presentation: TurnPresentation.pill,
          touchActivityTimestamp: false,
          hostTurnId: 'ht_freeze_01',
          pillMeta: HostTurnPillMeta(label: 'Distilled knowledge'),
        );

        final initial = SessionSnapshot(
          id: 'sess-freeze-1',
          agentProfileId: 'agy',
          workspacePath: '/workspace/demo-app',
          createdAt: t0,
          updatedAt: t0,
        );

        final afterHostAppend = HubSessionMapper.applyDeltaOps(
          initial,
          <Object?>[
            <String, Object?>{
              'op': 'entry_append',
              'entry': <String, Object?>{
                'id': 'a-host-1',
                'type': 'assistant_message',
                'timestamp': t1.toIso8601String(),
                'text': 'Draft',
                'isStreaming': true,
                'turnMeta': hostMeta.toJson(),
              },
            },
          ],
          now: t1,
        );
        expect(afterHostAppend.state.updatedAt, t0);
        expect(afterHostAppend.state.entries.single.turnMeta, hostMeta);

        final afterHostStream = HubSessionMapper.applyDeltaOps(
          afterHostAppend.state,
          <Object?>[
            <String, Object?>{
              'op': 'text_append',
              'entryId': 'a-host-1',
              'delta': ' complete',
              'isStreaming': false,
            },
            <String, Object?>{
              'op': 'entry_finalize',
              'entryId': 'a-host-1',
            },
          ],
          now: t1.add(const Duration(seconds: 30)),
        );
        expect(afterHostStream.state.updatedAt, t0);

        final afterHumanAppend = HubSessionMapper.applyDeltaOps(
          afterHostStream.state,
          <Object?>[
            <String, Object?>{
              'op': 'entry_append',
              'entry': <String, Object?>{
                'id': 'u-human-1',
                'type': 'user_prompt',
                'timestamp': t2.toIso8601String(),
                'text': 'Hello!',
              },
            },
          ],
          now: t2,
        );
        expect(afterHumanAppend.state.updatedAt, t2);

        // applySnapshot must replace cached entry when turnMeta changes.
        final withoutMeta = SessionSnapshot(
          id: 'sess-snap-1',
          agentProfileId: 'agy',
          workspacePath: '/workspace/demo-app',
          entries: <TranscriptEntry>[
            AssistantMessageEntry(
              id: 'a-1',
              timestamp: t0,
              text: 'Same text',
              isStreaming: false,
            ),
          ],
        );
        final updated = HubSessionMapper.applySnapshot(
          withoutMeta,
          <String, Object?>{
            'header': <String, Object?>{
              'id': 'sess-snap-1',
              'agentId': 'agy',
              'workspacePath': '/workspace/demo-app',
            },
            'entries': <Object?>[
              <String, Object?>{
                'id': 'a-1',
                'type': 'assistant_message',
                'timestamp': t0.toIso8601String(),
                'text': 'Same text',
                'isStreaming': false,
                'turnMeta': hostMeta.toJson(),
              },
            ],
          },
        );
        expect(updated.state.entries.single.turnMeta, hostMeta);
      },
    );

    test(
      'HubCatalogMapper preserves turnMeta across tool_call_patch and detail hydration',
      () {
        final ts = DateTime.utc(2026, 12, 31, 12, 0, 0);
        const hostMeta = HostTurnMeta(
          origin: TurnOrigin.host,
          presentation: TurnPresentation.pill,
          touchActivityTimestamp: false,
          hostTurnId: 'ht_catalog_01',
          pillMeta: HostTurnPillMeta(label: 'Distilled knowledge'),
        );
        final profile = AgentPresets.agy();
        final proseReassemblers = <String, TextSliceReassembler>{};

        final initialSnap = HubCatalogMapper.applyCatalogSnapshot(
          SessionSnapshot(
            id: 'sess-cat-1',
            agentProfileId: profile.id,
            workspacePath: '/workspace/demo-app',
          ),
          CatalogSessionSnapshot(
            header: <String, Object?>{
              'id': 'sess-cat-1',
              'agentId': profile.id,
              'workspacePath': '/workspace/demo-app',
            },
            seq: 1,
            totalEntryCount: 1,
            hasMoreBefore: false,
            nextBeforeCursor: null,
            pendingApprovalIds: const <String>[],
            entries: <CatalogEntry>[
              ToolCallCatalogEntry(
                id: 'tc-1',
                seq: 1,
                timestamp: ts.toIso8601String(),
                toolCallId: 'call-1',
                title: 'Read notes',
                kind: ToolCallKind.read,
                status: 'in_progress',
                durationMs: null,
                changedFiles: const <ToolFileChangeSummary>[],
                details: const <DetailPartSummary>[],
                detailTag: 'tag-0',
                turnMeta: hostMeta,
              ),
            ],
          ),
          profile: profile,
          proseReassemblers: proseReassemblers,
          isConnected: true,
        );
        expect(initialSnap.entries.single.turnMeta, hostMeta);

        final patched = HubCatalogMapper.applyCatalogDelta(
          initialSnap,
          const CatalogSessionDelta(
            sessionId: 'sess-cat-1',
            seq: 2,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'tool_call_patch',
                'entryId': 'tc-1',
                'status': 'completed',
                'title': 'Read notes (done)',
                'detailTag': 'tag-1',
              },
            ],
          ),
          profile: profile,
          proseReassemblers: proseReassemblers,
          isConnected: true,
        );
        expect(patched.state.entries.single.turnMeta, hostMeta);

        const rawJson = '{"ok":true}';
        final reassembler = EntryDetailReassembler()
          ..applyPage(
            const SessionEntryDetailResult(
              sessionId: 'sess-cat-1',
              target: EntryDetailTarget(entryId: 'tc-1'),
              detailTag: 'tag-1',
              notModified: false,
              resetToStart: false,
              hasMore: false,
              nextCursor: null,
              items: <DetailPageItem>[
                ToolOutputDetailItem(
                  partIndex: 0,
                  partGeneration: 'gen-1',
                  replaced: false,
                  origin: ToolOutputOrigin.rawOutput,
                  encoding: DetailTextEncoding.json,
                  data: rawJson,
                  slice: TextByteSlice(
                    offsetBytes: 0,
                    lengthBytes: 11,
                    totalBytes: 11,
                    isComplete: true,
                  ),
                ),
              ],
            ),
            fromStart: true,
          );
        final hydrated = HubCatalogMapper.applyReassembledEntryDetail(
          patched.state,
          entryId: 'tc-1',
          reassembler: reassembler,
          isLoading: false,
        );
        expect(hydrated.entries.single.turnMeta, hostMeta);
        expect(
          (hydrated.entries.single as ToolCallEntry).rawOutput,
          <String, Object?>{'ok': true},
        );
      },
    );
  });
}
