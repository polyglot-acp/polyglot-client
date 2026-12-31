import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/relay/relay_mirror_store.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';

final class _FakeProcessRunner implements ProcessRunner {
  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => '/fake/bin/$command';

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}

void main() {
  group('Dynamic full-history pagination', () {
    test(
      'local session opens tail page instantaneously, preserves full SQLite history on metadata save, and paginates backward cleanly',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'polyglot_local_pagination_',
        );
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        final db = PolyglotDatabase.open(p.join(dir.path, 'polyglot.db'));
        addTearDown(db.close);

        final baseTime = DateTime.utc(2026, 12, 16, 10, 0, 0);
        final allEntries = List<TranscriptEntry>.generate(
          150,
          (i) => i.isEven
              ? UserPromptEntry(
                  id: 'e-$i',
                  timestamp: baseTime.add(Duration(seconds: i)),
                  text: 'User turn $i',
                )
              : AssistantMessageEntry(
                  id: 'e-$i',
                  timestamp: baseTime.add(Duration(seconds: i)),
                  text: 'Assistant reply $i',
                  isStreaming: false,
                  agentId: 'agy',
                ),
        );

        db.saveSession(
          SessionSnapshot(
            id: 'sess-long-1',
            agentProfileId: 'agy',
            workspacePath: '/workspace/demo',
            title: 'Long Session',
            entries: allEntries,
            entriesLoaded: true,
            persistedEntryCount: allEntries.length,
            createdAt: baseTime,
            updatedAt: baseTime.add(const Duration(seconds: 150)),
          ),
        );

        final headers = db.loadSessionHeaders();
        expect(headers, hasLength(1));
        expect(headers.single.entriesLoaded, isFalse);
        expect(headers.single.persistedEntryCount, 150);

        final bus = AgentStateEventBus();
        addTearDown(() => unawaited(bus.dispose()));
        final controller = SessionController.restored(
          snapshot: headers.single,
          profile: AgentPresets.agy(),
          eventBus: bus,
          database: db,
        );
        addTearDown(controller.dispose);

        // 1. Tail-only open loads only the last 80 entries (e-70..e-149).
        controller.ensureEntriesLoaded(tailOnly: true);
        expect(controller.state.entriesLoaded, isTrue);
        expect(controller.state.entries, hasLength(80));
        expect(controller.state.entries.first.id, 'e-70');
        expect(controller.state.entries.last.id, 'e-149');
        expect(controller.state.hasMoreBefore, isTrue);
        expect(controller.state.oldestLoadedSeq, 70);
        expect(controller.state.totalEntryCount, 150);

        // 2. Saving metadata while viewing a paginated tail window MUST NOT truncate SQLite.
        db.saveSession(controller.state.copyWith(title: 'Renamed Long Session'));
        expect(db.loadSessionEntries('sess-long-1'), hasLength(150));

        // 3. First backward page loads 60 more entries (e-10..e-69).
        await controller.loadOlderEntries();
        expect(controller.state.entries, hasLength(140));
        expect(controller.state.entries.first.id, 'e-10');
        expect(controller.state.entries.last.id, 'e-149');
        expect(controller.state.hasMoreBefore, isTrue);
        expect(controller.state.oldestLoadedSeq, 10);

        // 4. Final backward page loads remaining 10 entries (e-0..e-9).
        await controller.loadOlderEntries();
        expect(controller.state.entries, hasLength(150));
        expect(controller.state.entries.first.id, 'e-0');
        expect(controller.state.entries.last.id, 'e-149');
        expect(controller.state.hasMoreBefore, isFalse);

        // 5. No-op once complete.
        await controller.loadOlderEntries();
        expect(controller.state.entries, hasLength(150));
      },
    );

    test(
      'ensureAllEntriesLoaded hydrates remaining history immediately for search/export/mutation',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'polyglot_local_ensure_all_',
        );
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        final db = PolyglotDatabase.open(p.join(dir.path, 'polyglot.db'));
        addTearDown(db.close);

        final baseTime = DateTime.utc(2026, 12, 16, 11, 0, 0);
        final allEntries = List<TranscriptEntry>.generate(
          110,
          (i) => UserPromptEntry(
            id: 'u-$i',
            timestamp: baseTime.add(Duration(seconds: i)),
            text: 'Prompt $i',
          ),
        );
        db.saveSession(
          SessionSnapshot(
            id: 'sess-full-1',
            agentProfileId: 'agy',
            workspacePath: '/workspace/demo',
            entries: allEntries,
            entriesLoaded: true,
            persistedEntryCount: allEntries.length,
          ),
        );

        final bus = AgentStateEventBus();
        addTearDown(() => unawaited(bus.dispose()));
        final controller = SessionController.restored(
          snapshot: db.loadSessionHeaders().single,
          profile: AgentPresets.agy(),
          eventBus: bus,
          database: db,
        );
        addTearDown(controller.dispose);

        controller.ensureEntriesLoaded(tailOnly: true);
        expect(controller.state.entries, hasLength(80));
        expect(controller.state.hasMoreBefore, isTrue);

        controller.ensureAllEntriesLoaded();
        expect(controller.state.entries, hasLength(110));
        expect(controller.state.entries.first.id, 'u-0');
        expect(controller.state.hasMoreBefore, isFalse);
      },
    );

    test(
      'remote mirror parses snapshot pagination metadata, prepends older pages deduplicated, and recovers from page errors',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'polyglot_remote_pagination_',
        );
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
        final settings = SettingsService(
          store: JsonStore(filePath: p.join(dir.path, 'settings.json')),
        );
        final registry = AgentRegistry(
          processRunner: _FakeProcessRunner(),
          settingsService: settings,
        );
        addTearDown(registry.dispose);

        var fetchCount = 0;
        final requestedCursors = <CatalogPageCursor?>[];

        final store = RelayMirrorStore(
          agentRegistry: registry,
          isConnected: () => true,
          findKnownSessionHeader: (nodeId, sessionId) => HubRemoteSession(
            id: sessionId,
            nodeId: nodeId,
            title: 'Remote Long Chat',
            workspacePath: '/workspace/demo',
            agentId: 'agy',
            status: 'idle',
          ),
          onSendPrompt: ({
            required nodeId,
            required sessionId,
            required prompt,
            dispatchMode = 'normal',
            attachments = const [],
            workflowModeName,
            configOverrides,
            restoreConfigAfterTurn,
            forceInterrupt = false, Object? turnMeta,
          }) {},
          onCancelTurn: ({required nodeId, required sessionId}) {},
          onDecideApproval: ({
            required approvalId,
            required outcome,
            nodeId,
            sessionId,
          }) {},
          onSetSessionConfig: ({
            required nodeId,
            required sessionId,
            required configId,
            required value,
          }) async {},
          onRunShellCommand: ({
            required nodeId,
            required sessionId,
            required command,
            required sharedWithAgent,
            workspacePath,
          }) async {},
          onFetchEntriesPage: ({
            required nodeId,
            required sessionId,
            beforeCursor,
            maxEntries = 60,
          }) async {
            fetchCount += 1;
            requestedCursors.add(beforeCursor);
            if (fetchCount == 1) {
              throw StateError('transient relay timeout');
            }
            return const SessionEntriesPageResult(
              sessionId: 'sess-r-long',
              entries: <CatalogEntry>[
                UserPromptCatalogEntry(
                  id: 'r-1',
                  seq: 0,
                  timestamp: '2026-12-16T09:00:00Z',
                  text: 'Earlier prompt 1',
                  textSlice: TextByteSlice(
                    offsetBytes: 0,
                    lengthBytes: 16,
                    totalBytes: 16,
                    isComplete: true,
                  ),
                ),
                AssistantMessageCatalogEntry(
                  id: 'r-2',
                  seq: 1,
                  timestamp: '2026-12-16T09:00:05Z',
                  text: 'Earlier reply 2',
                  textSlice: TextByteSlice(
                    offsetBytes: 0,
                    lengthBytes: 15,
                    totalBytes: 15,
                    isComplete: true,
                  ),
                  isStreaming: false,
                ),
                // Overlapping entry already present in snapshot — must be deduplicated.
                UserPromptCatalogEntry(
                  id: 'r-3',
                  seq: 2,
                  timestamp: '2026-12-16T09:01:00Z',
                  text: 'Latest prompt 3',
                  textSlice: TextByteSlice(
                    offsetBytes: 0,
                    lengthBytes: 15,
                    totalBytes: 15,
                    isComplete: true,
                  ),
                ),
              ],
              hasMoreBefore: false,
              nextBeforeCursor: null,
              totalEntryCount: 4,
            );
          },
          onResubscribe: (_, _, {required trigger}) {},
          onChanged: () {},
        );
        addTearDown(store.dispose);

        final controller = store.controllerFor('node-win-1', 'sess-r-long');

        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-win-1',
            payload: <String, Object?>{
              'sessionId': 'sess-r-long',
              'seq': 10,
              'hasMoreBefore': true,
              'nextBeforeCursor': const <String, Object?>{
                'entrySeq': 2,
                'textEndByte': null,
              },
              'totalEntryCount': 4,
              'touchedFiles': const <Object?>[],
              'pendingApprovalIds': const <Object?>[],
              'header': <String, Object?>{
                'id': 'sess-r-long',
                'nodeId': 'node-win-1',
                'title': 'Remote Long Chat',
                'workspacePath': '/workspace/demo',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': <Map<String, Object?>>[
                {
                  'id': 'r-3',
                  'seq': 2,
                  'type': 'user_prompt',
                  'text': 'Latest prompt 3',
                  'textSlice': {
                    'offsetBytes': 0,
                    'lengthBytes': 15,
                    'totalBytes': 15,
                    'isComplete': true,
                  },
                  'timestamp': '2026-12-16T09:01:00Z',
                },
                {
                  'id': 'r-4',
                  'seq': 3,
                  'type': 'assistant_message',
                  'text': 'Latest reply 4',
                  'textSlice': {
                    'offsetBytes': 0,
                    'lengthBytes': 14,
                    'totalBytes': 14,
                    'isComplete': true,
                  },
                  'timestamp': '2026-12-16T09:01:05Z',
                  'isStreaming': false,
                },
              ],
            },
          ),
        );

        expect(controller.state.entries.map((e) => e.id), ['r-3', 'r-4']);
        expect(controller.state.hasMoreBefore, isTrue);
        expect(controller.state.totalEntryCount, 4);

        // First call fails transiently -> surfaces loadMoreError without losing state.
        await controller.loadOlderEntries();
        expect(controller.state.loadingMoreBefore, isFalse);
        expect(controller.state.loadMoreError, contains('transient relay timeout'));
        expect(controller.state.hasMoreBefore, isTrue);
        expect(controller.state.entries.map((e) => e.id), ['r-3', 'r-4']);

        // Retry succeeds -> prepends deduplicated entries and clears error.
        await controller.loadOlderEntries();
        expect(requestedCursors.map((c) => c?.entrySeq), [2, 2]);
        expect(controller.state.loadMoreError, isNull);
        expect(controller.state.hasMoreBefore, isFalse);
        expect(controller.state.entries.map((e) => e.id), [
          'r-1',
          'r-2',
          'r-3',
          'r-4',
        ]);
      },
    );
  });
}
