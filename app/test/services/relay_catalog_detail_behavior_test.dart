import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/relay/relay_file_stream_uploader.dart';
import 'package:polyglot/services/relay/relay_host_catalog_bridge.dart';
import 'package:polyglot/services/relay/relay_host_handler.dart';
import 'package:polyglot/services/relay/relay_mirror_store.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/features/transcript/widgets/remote_catalog_detail_widgets.dart';

import '../helpers/test_fakes.dart';

// Minimal valid 1x1 PNG bytes.
final Uint8List _kPng1x1 = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

int _wireBytes(HubEnvelope env) => utf8.encode(jsonEncode(env.toJson())).length;

Map<String, Object?> _makeCatalogSnapshotPayload({
  required String sessionId,
  required String nodeId,
  int seq = 1,
  List<Map<String, Object?>> entries = const <Map<String, Object?>>[],
  int? totalEntryCount,
  bool hasMoreBefore = false,
  Map<String, Object?>? nextBeforeCursor,
  List<String> pendingApprovalIds = const <String>[],
  List<Map<String, Object?>> touchedFiles = const <Map<String, Object?>>[],
}) => <String, Object?>{
  'sessionId': sessionId,
  'seq': seq,
  'totalEntryCount': totalEntryCount ?? entries.length,
  'hasMoreBefore': hasMoreBefore,
  'nextBeforeCursor': nextBeforeCursor,
  'pendingApprovalIds': pendingApprovalIds,
  'touchedFiles': touchedFiles,
  'header': <String, Object?>{
    'id': sessionId,
    'nodeId': nodeId,
    'title': 'Demo Remote Session',
    'workspacePath': '/workspace/acme/demo-app',
    'agentId': 'agy',
    'status': 'running',
  },
  'entries': entries,
};

Map<String, Object?> _runningToolCatalogJson({
  required String id,
  required int seq,
  required String detailTag,
  String status = 'in_progress',
  String title = 'Run test suite',
}) => <String, Object?>{
  'type': 'tool_call',
  'id': id,
  'seq': seq,
  'timestamp': '2026-12-30T10:00:00Z',
  'toolCallId': 'call-$id',
  'title': title,
  'kind': 'execute',
  'status': status,
  'durationMs': null,
  'changedFiles': const <Object?>[],
  'details': const <Map<String, Object?>>[
    <String, Object?>{
      'kind': 'tool_output',
      'byteSize': 256,
      'count': 1,
    },
  ],
  'detailTag': detailTag,
};

void main() {
  group('Desktop Host ADR 0007 catalog invariants', () {
    late Directory tmpDir;
    late PolyglotDatabase db;
    late SettingsService settings;
    late WorkspaceService workspace;
    late AgentRegistry registry;
    late AgentStateEventBus eventBus;
    late SessionManager sessionManager;
    late List<HubEnvelope> sent;
    late DateTime now;
    late RelayHostCatalogBridge bridge;
    late RelayHostHandler handler;

    setUp(() async {
      tmpDir = Directory.systemTemp.createTempSync('relay_host_beh_');
      db = PolyglotDatabase.inMemory();
      settings = SettingsService(
        store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
      );
      await settings.load();
      workspace = WorkspaceService(settingsService: settings);
      const runner = NoopProcessRunner(executablePrefix: '/fake/bin/');
      final logBuffer = LogBuffer();
      registry = AgentRegistry(
        processRunner: runner,
        settingsService: settings,
        database: db,
        logBuffer: logBuffer,
      );
      eventBus = AgentStateEventBus();
      sessionManager = SessionManager(
        processRunner: runner,
        eventBus: eventBus,
        logBuffer: logBuffer,
        agentRegistry: registry,
        database: db,
      );
      sent = <HubEnvelope>[];
      now = DateTime.utc(2026, 12, 30, 12, 0, 0);
      bridge = RelayHostCatalogBridge(
        getSessionManager: () => sessionManager,
        getLocalIdentity: () => LocalNodeIdentity(
          localEngineNodeId: 'desktop-ffi',
          pairedDeviceId: 'node-host-1',
        ),
        serializeSessionHeader: (c) => <String, Object?>{
          'id': c.state.id,
          'nodeId': 'node-host-1',
          'title': c.state.title ?? 'Demo Session',
          'workspacePath': c.state.workspacePath,
          'agentId': c.state.agentProfileId,
          'status': c.state.status.name,
        },
        sendEnvelope: sent.add,
        clock: () => now,
      );
      handler = RelayHostHandler(
        settingsService: settings,
        workspaceService: workspace,
        agentRegistry: registry,
        getSessionManager: () => sessionManager,
        appVersion: '0.1.0-test',
        isConnected: () => true,
        isRegisteredAsNode: () => true,
        getLocalNodeId: () => 'node-host-1',
        getLocalDeviceName: () => 'Demo Host',
        sendEnvelope: sent.add,
      );
    });

    tearDown(() {
      bridge.dispose();
      handler.dispose();
      sessionManager.dispose();
      eventBus.dispose();
      db.close();
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test(
      'emits snapshot before deltas, increments wire seq strictly +1, suppresses throttled/filtered updates with 0 seq consumed, and surfaces upstream drop/reorder as visible seq gap',
      () {
        final ctrl = sessionManager.createSession(
          profile: registry.profiles.first,
          workspacePath: tmpDir.path,
          initialTitle: 'Host Seq Invariants',
        );
        final sid = ctrl.state.id;

        // 1. Emit baseline snapshot at engineSeq=1.
        bridge.emitSnapshotFromRaw(
          rawSnapshot: <String, Object?>{
            'header': <String, Object?>{
              'id': sid,
              'nodeId': 'node-host-1',
              'title': 'Host Seq Invariants',
              'workspacePath': tmpDir.path,
              'agentId': 'agy',
              'status': 'running',
            },
            'seq': 1,
            'entries': const <Object?>[],
            'pendingApprovals': const <Object?>[],
          },
          correlationId: 'sub-init',
        );
        expect(sent, hasLength(1));
        expect(sent[0].type, HubMessageType.sessionSnapshot);
        final baseSeq = sent[0].payload['seq']! as int;
        expect(baseSeq, 1);
        expect(_wireBytes(sent[0]), lessThanOrEqualTo(kMaxWirePageBytes));

        // 2. Append a running tool_call (engineSeq=2) -> wire seq = 2.
        bridge.emitDeltaFromRaw(
          rawDelta: <String, Object?>{
            'sessionId': sid,
            'seq': 2,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'type': 'tool_call',
                  'id': 'tc-run',
                  'timestamp': now.toIso8601String(),
                  'toolCallId': 'call-run',
                  'title': 'cargo test',
                  'kind': 'execute',
                  'status': 'in_progress',
                  'rawOutput': 'line 1\n',
                },
              },
            ],
          },
        );
        expect(sent, hasLength(2));
        expect(sent[1].type, HubMessageType.sessionDelta);
        expect(sent[1].payload['seq'], 2);

        // 3. Suppressed running update within 250ms throttle window (engineSeq=3)
        // AND filtered legacy affinities_replace (engineSeq=4) -> 0 wire frames emitted, 0 seq consumed!
        now = now.add(const Duration(milliseconds: 50));
        bridge.emitDeltaFromRaw(
          rawDelta: <String, Object?>{
            'sessionId': sid,
            'seq': 3,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': 'tool_call_patch',
                'entryId': 'tc-run',
                'toolCallId': 'call-run',
                'status': 'in_progress',
                'terminalOutputDelta': 'line 2\n',
              },
            ],
          },
        );
        bridge.emitDeltaFromRaw(
          rawDelta: <String, Object?>{
            'sessionId': sid,
            'seq': 4,
            'ops': const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'affinities_replace',
                'affinities': <String, Object?>{},
              },
            ],
          },
        );
        expect(sent, hasLength(2), reason: 'suppressed updates must emit 0 frames');

        // 4. Next real prose delta (engineSeq=5, contiguous after 4) -> wire seq MUST be strictly 3 (+1 after 2)!
        bridge.emitDeltaFromRaw(
          rawDelta: <String, Object?>{
            'sessionId': sid,
            'seq': 5,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'type': 'assistant_message',
                  'id': 'a-1',
                  'timestamp': now.toIso8601String(),
                  'text': 'Running checks...',
                  'isStreaming': true,
                },
              },
            ],
          },
        );
        expect(sent, hasLength(3));
        expect(sent[2].type, HubMessageType.sessionDelta);
        expect(sent[2].payload['seq'], 3);

        // 5. Upstream engine seq DROP (jumps 5 -> 7, dropping 6) -> MUST manifest as
        // a receiver-visible wire seq gap (wire seq > prev + 1, NEVER renumbered to 4)!
        bridge.emitDeltaFromRaw(
          rawDelta: <String, Object?>{
            'sessionId': sid,
            'seq': 7,
            'ops': const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'a-1',
                'field': 'text',
                'delta': ' after drop',
                'isStreaming': true,
              },
            ],
          },
        );
        expect(sent, hasLength(4));
        final afterDropSeq = sent[3].payload['seq']! as int;
        expect(
          afterDropSeq,
          greaterThan(4),
          reason: 'upstream seq drop must appear as a visible wire seq gap',
        );

        // 6. Upstream out-of-order engine seq (6 arrives after 7) -> ALSO produces visible gap!
        bridge.emitDeltaFromRaw(
          rawDelta: <String, Object?>{
            'sessionId': sid,
            'seq': 6,
            'ops': const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'a-1',
                'field': 'text',
                'delta': ' out of order',
                'isStreaming': false,
              },
            ],
          },
        );
        expect(sent, hasLength(5));
        final afterReorderSeq = sent[4].payload['seq']! as int;
        expect(
          afterReorderSeq,
          greaterThan(afterDropSeq + 1),
          reason: 'upstream out-of-order seq must appear as a visible wire seq gap',
        );

        for (final env in sent) {
          expect(_wireBytes(env), lessThanOrEqualTo(kMaxWirePageBytes));
        }
      },
    );

    test(
      'keeps oversized diffs, oversized approvals, and entry_asset binary streams within ADR 0007 contracts',
      () async {
        final t0 = DateTime.utc(2026, 12, 30, 12, 10);
        final hugeText = List<String>.generate(
          4000,
          (i) => 'line-$i: ${'x' * 80}',
        ).join('\n');
        final b64Png = base64Encode(_kPng1x1);
        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'u-0', timestamp: t0, text: 'patch and render'),
          ToolCallEntry(
            id: 'tc-diff-img',
            timestamp: t0.add(const Duration(seconds: 1)),
            toolCallId: 'call-diff-img',
            title: 'apply_patch_and_preview',
            kind: 'edit',
            status: ToolCallStatus.completed,
            content: <ToolCallContent>[
              ToolCallDiffContent(
                path: 'lib/huge_file.dart',
                oldText: 'old\n',
                newText: hugeText,
              ),
              ToolCallBlockContent(
                ContentBlock.fromJson(<String, Object?>{
                  'type': 'image',
                  'data': b64Png,
                  'mimeType': 'image/png',
                }),
              ),
            ],
          ),
        ];
        db.saveSession(
          SessionSnapshot(
            id: 'sess-oversized',
            agentProfileId: 'agy',
            workspacePath: tmpDir.path,
            title: 'Oversized Session',
            status: SessionStatus.idle,
            entries: entries,
            createdAt: t0,
            updatedAt: t0.add(const Duration(seconds: 5)),
          ),
        );
        sessionManager.restoreFromDatabase(lazyLoadEntries: true);

        // 1. session.diffs.read stays <= 256 KiB even with huge file diffs.
        await handler.handleSessionDiffsRead(
          HubEnvelope(
            id: 'diffs-1',
            type: HubMessageType.sessionDiffsRead,
            payload: const <String, Object?>{
              'nodeId': 'node-host-1',
              'sessionId': 'sess-oversized',
              'includeContent': true,
            },
          ),
        );
        expect(sent, hasLength(1));
        expect(sent.single.type, HubMessageType.sessionDiffsResult);
        expect(_wireBytes(sent.single), lessThanOrEqualTo(kMaxWirePageBytes));
        final diffsRes = SessionDiffsResult.fromJson(sent.single.payload);
        expect(diffsRes.diffs, hasLength(1));
        expect(diffsRes.diffs.single.path, 'lib/huge_file.dart');

        // 2. Oversized approval.requested stays <= 256 KiB and sets hasMoreDetail=true.
        sent.clear();
        bridge.emitApprovalRequestedFromRaw(
          rawApproval: <String, Object?>{
            'approvalId': 'appr-huge-1',
            'nodeId': 'node-host-1',
            'sessionId': 'sess-oversized',
            'kind': 'permission',
            'receivedAt': t0.toIso8601String(),
            'permission': <String, Object?>{
              'toolCallId': 'call-huge-1',
              'title': 'Edit lib/huge_file.dart',
              'toolName': 'edit_file',
              'kind': 'edit',
              'options': const <Map<String, Object?>>[
                <String, Object?>{
                  'optionId': 'allow_once',
                  'name': 'Allow once',
                  'kind': 'allow_once',
                },
                <String, Object?>{
                  'optionId': 'reject_once',
                  'name': 'Reject',
                  'kind': 'reject_once',
                },
              ],
              'toolCall': <String, Object?>{
                'toolCallId': 'call-huge-1',
                'title': 'Edit lib/huge_file.dart',
                'kind': 'edit',
                'content': <Map<String, Object?>>[
                  <String, Object?>{
                    'type': 'diff',
                    'path': 'lib/huge_file.dart',
                    'oldText': 'old\n',
                    'newText': hugeText,
                  },
                ],
              },
            },
          },
        );
        expect(sent, hasLength(1));
        expect(sent.single.type, HubMessageType.approvalRequested);
        expect(_wireBytes(sent.single), lessThanOrEqualTo(kMaxWirePageBytes));
        final appr = PaginatedApprovalRequestedEvent.fromJson(
          sent.single.payload,
        );
        expect(appr.permission, isNotNull);
        expect(appr.permission!.hasMoreDetail, isTrue);
        expect(appr.permission!.nextDetailCursor, isNotNull);

        // 3. entry_asset pull streams raw PNG bytes from the cold SQLite entry.
        sent.clear();
        await handler.handleSessionEntryDetailGet(
          HubEnvelope(
            id: 'det-img',
            type: HubMessageType.sessionEntryDetailGet,
            payload: const <String, Object?>{
              'nodeId': 'node-host-1',
              'sessionId': 'sess-oversized',
              'target': <String, Object?>{
                'kind': 'entry',
                'entryId': 'tc-diff-img',
                'traceEntryId': null,
              },
              'kinds': <String>['image'],
              'cursor': null,
            },
          ),
        );
        final detRes = SessionEntryDetailResult.fromJson(sent.single.payload);
        final imgItem = detRes.items.whereType<ImageDetailItem>().single;

        final uploaded = <Uint8List>[];
        final pullErrors = <HubEnvelope>[];
        await RelayFileStreamUploader.handlePull(
          envelope: HubEnvelope(
            type: HubMessageType.nodeFileStreamPull,
            nodeId: 'node-host-1',
            payload: <String, Object?>{
              'nodeId': 'node-host-1',
              'streamId': 'fs-asset-1',
              'source': imgItem.source.toJson(),
            },
          ),
          localNodeId: 'node-host-1',
          allowedRoots: <String>[tmpDir.path],
          resolveEntry: bridge.resolveRawEntryForAsset,
          uploadStream: ({
            required nodeId,
            required streamId,
            required body,
            required contentType,
            contentLength,
            etag,
          }) async {
            expect(contentType, 'image/png');
            final bb = BytesBuilder(copy: false);
            await for (final chunk in body) {
              bb.add(chunk);
            }
            uploaded.add(bb.takeBytes());
          },
          sendEnvelope: pullErrors.add,
        );
        expect(pullErrors, isEmpty);
        expect(uploaded, hasLength(1));
        expect(uploaded.single, equals(_kPng1x1));
      },
    );
  });

  group('RelayMirrorStore on-demand detail slot, timeout, disconnect, cancel & late-response isolation', () {
    late AgentRegistry registry;

    setUp(() {
      registry = AgentRegistry(
        processRunner: const NoopProcessRunner(executablePrefix: '/fake/bin/'),
        settingsService: SettingsService(
          store: JsonStore(filePath: '/tmp/nonexistent_catalog_beh.json'),
        ),
      );
    });

    RelayMirrorStore createStore({
      required bool Function() isConnected,
      required Future<SessionEntryDetailResult> Function({
        required String nodeId,
        required String sessionId,
        required DetailTarget target,
        List<DetailKind>? kinds,
        DetailPageCursor? cursor,
        String? ifNoneMatchTag,
        HubRelayCancellationToken? cancelToken,
      })
      onFetchEntryDetail,
    }) => RelayMirrorStore(
      agentRegistry: registry,
      isConnected: isConnected,
      findKnownSessionHeader: (_, _) => null,
      onSendPrompt:
          ({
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
      onDecideApproval:
          ({
            required approvalId,
            required outcome,
            nodeId,
            sessionId,
          }) {},
      onSetSessionConfig:
          ({
            required nodeId,
            required sessionId,
            required configId,
            required value,
          }) async {},
      onRunShellCommand:
          ({
            required nodeId,
            required sessionId,
            required command,
            required sharedWithAgent,
            workspacePath,
          }) async {},
      onFetchEntryDetail: onFetchEntryDetail,
      onResubscribe: (_, _, {required trigger}) {},
      onChanged: () {},
    );

    test(
      'releases detail slot on success, error, timeout, cancel/collapse, and disconnect; late response never overwrites another request; no auto-retry after timeout',
      () async {
        var connected = true;
        final requests = <({
          String entryId,
          Completer<SessionEntryDetailResult> completer,
          HubRelayCancellationToken? cancelToken,
        })>[];

        final store = createStore(
          isConnected: () => connected,
          onFetchEntryDetail: ({
            required nodeId,
            required sessionId,
            required target,
            kinds,
            cursor,
            ifNoneMatchTag,
            cancelToken,
          }) {
            final entryId = target is EntryDetailTarget ? target.entryId : '';
            final c = Completer<SessionEntryDetailResult>();
            requests.add((
              entryId: entryId,
              completer: c,
              cancelToken: cancelToken,
            ));
            return c.future;
          },
        );
        addTearDown(store.dispose);

        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-1',
            payload: _makeCatalogSnapshotPayload(
              sessionId: 'sess-slot',
              nodeId: 'node-1',
              entries: <Map<String, Object?>>[
                _runningToolCatalogJson(
                  id: 'tc-1',
                  seq: 0,
                  detailTag: 'tag-1',
                ),
                _runningToolCatalogJson(
                  id: 'tc-2',
                  seq: 1,
                  detailTag: 'tag-2',
                ),
              ],
            ),
          ),
        );
        final ctrl = store.controllerFor('node-1', 'sess-slot');

        // 0 requests while unexpanded.
        expect(requests, isEmpty);

        // 1. Timeout releases slot and does NOT auto-retry.
        unawaited(ctrl.requestRemoteEntryDetail('tc-1'));
        expect(requests, hasLength(1));
        requests[0].completer.completeError(
          const HubPageTimeoutException(
            requestId: 'req-timeout-1',
            sessionId: 'sess-slot',
            deadline: kPerPageDeadline,
            message: '15s deadline exceeded',
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(requests, hasLength(1), reason: 'must never auto-retry on timeout');
        final metaAfterTimeout = ctrl.state.remoteCatalog!.entryMeta('tc-1')!;
        expect(metaAfterTimeout.isDetailLoading, isFalse);
        expect(metaAfterTimeout.detailTimedOut, isTrue);
        expect(metaAfterTimeout.detailError, isNotNull);

        // 2. Manual retry re-uses freed slot and succeeds.
        unawaited(ctrl.requestRemoteEntryDetail('tc-1', forceRetry: true));
        expect(requests, hasLength(2));
        requests[1].completer.complete(
          SessionEntryDetailResult(
            sessionId: 'sess-slot',
            target: const EntryDetailTarget(entryId: 'tc-1'),
            detailTag: 'tag-1',
            notModified: false,
            resetToStart: false,
            items: const <DetailPageItem>[
              ToolOutputDetailItem(
                partIndex: 0,
                partGeneration: 'g-1',
                replaced: false,
                origin: ToolOutputOrigin.rawOutput,
                encoding: DetailTextEncoding.text,
                data: 'RETRY_SUCCESS_BODY',
                slice: TextByteSlice(
                  offsetBytes: 0,
                  lengthBytes: 18,
                  totalBytes: 18,
                  isComplete: true,
                ),
              ),
            ],
            hasMore: false,
            nextCursor: null,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        final tc1 = ctrl.state.entries.whereType<ToolCallEntry>().firstWhere(
          (e) => e.id == 'tc-1',
        );
        expect(tc1.rawOutput, 'RETRY_SUCCESS_BODY');

        // 3. Error releases slot cleanly.
        unawaited(ctrl.requestRemoteEntryDetail('tc-2'));
        expect(requests, hasLength(3));
        requests[2].completer.completeError(StateError('boom'));
        await Future<void>.delayed(Duration.zero);
        expect(ctrl.state.remoteCatalog!.entryMeta('tc-2')!.isDetailLoading, isFalse);
        expect(ctrl.state.remoteCatalog!.entryMeta('tc-2')!.detailError, contains('boom'));

        // 4. Cancel/collapse cancels the active cancelToken (releasing the
        // connection-wide HubPageScheduler slot) + late response MUST NOT
        // overwrite a later request!
        unawaited(ctrl.requestRemoteEntryDetail('tc-2', forceRetry: true));
        expect(requests, hasLength(4));
        final staleCancelledCompleter = requests[3].completer;
        final cancelledToken = requests[3].cancelToken;
        expect(cancelledToken, isNotNull);
        expect(cancelledToken!.isCancelled, isFalse);
        ctrl.collapseRemoteEntryDetail('tc-2');
        expect(cancelledToken.isCancelled, isTrue);
        expect(ctrl.state.remoteCatalog!.entryMeta('tc-2')!.isDetailLoading, isFalse);

        // Re-expand tc-2 -> new request #5.
        unawaited(ctrl.requestRemoteEntryDetail('tc-2', forceRetry: true));
        expect(requests, hasLength(5));
        requests[4].completer.complete(
          SessionEntryDetailResult(
            sessionId: 'sess-slot',
            target: const EntryDetailTarget(entryId: 'tc-2'),
            detailTag: 'tag-2',
            notModified: false,
            resetToStart: false,
            items: const <DetailPageItem>[
              ToolOutputDetailItem(
                partIndex: 0,
                partGeneration: 'g-2',
                replaced: false,
                origin: ToolOutputOrigin.rawOutput,
                encoding: DetailTextEncoding.text,
                data: 'FRESH_RESULT_TC2',
                slice: TextByteSlice(
                  offsetBytes: 0,
                  lengthBytes: 16,
                  totalBytes: 16,
                  isComplete: true,
                ),
              ),
            ],
            hasMore: false,
            nextCursor: null,
          ),
        );
        await Future<void>.delayed(Duration.zero);

        // Now the stale cancelled request #4 resolves LATE with poison data.
        staleCancelledCompleter.complete(
          SessionEntryDetailResult(
            sessionId: 'sess-slot',
            target: const EntryDetailTarget(entryId: 'tc-2'),
            detailTag: 'tag-stale',
            notModified: false,
            resetToStart: false,
            items: const <DetailPageItem>[
              ToolOutputDetailItem(
                partIndex: 0,
                partGeneration: 'g-stale',
                replaced: false,
                origin: ToolOutputOrigin.rawOutput,
                encoding: DetailTextEncoding.text,
                data: 'STALE_POISON_DATA',
                slice: TextByteSlice(
                  offsetBytes: 0,
                  lengthBytes: 17,
                  totalBytes: 17,
                  isComplete: true,
                ),
              ),
            ],
            hasMore: false,
            nextCursor: null,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        final tc2 = ctrl.state.entries.whereType<ToolCallEntry>().firstWhere(
          (e) => e.id == 'tc-2',
        );
        expect(tc2.rawOutput, 'FRESH_RESULT_TC2');

        // 5. Disconnect clears active running pulls and never auto-resumes on reconnect.
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'node-1',
            payload: const <String, Object?>{
              'sessionId': 'sess-slot',
              'seq': 2,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'entryId': 'tc-2',
                  'toolCallId': 'call-tc-2',
                  'detailTag': 'tag-2-v2',
                },
              ],
            },
          ),
        );
        expect(requests, hasLength(6));
        connected = false;
        store.beginReconnectResyncAll();
        // Resolving request #6 after disconnect must not crash or corrupt state.
        requests[5].completer.completeError(
          const HubPageCancelledException('disconnected'),
        );
        await Future<void>.delayed(Duration.zero);

        // Reconnect: subsequent detailTag delta does NOT auto-resume without user re-expanding.
        connected = true;
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'node-1',
            payload: const <String, Object?>{
              'sessionId': 'sess-slot',
              'seq': 3,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'entryId': 'tc-2',
                  'toolCallId': 'call-tc-2',
                  'detailTag': 'tag-2-v3',
                },
              ],
            },
          ),
        );
        expect(requests, hasLength(6), reason: 'reconnect must never auto-resume detail pulls');
      },
    );

    test(
      'expanded card never goes silently blank or silently stale across connected resync or disconnect reconnect',
      () async {
        var connected = true;
        final requests = <({
          String entryId,
          DetailPageCursor? cursor,
          String? ifNoneMatchTag,
          Completer<SessionEntryDetailResult> completer,
        })>[];

        final store = createStore(
          isConnected: () => connected,
          onFetchEntryDetail: ({
            required nodeId,
            required sessionId,
            required target,
            kinds,
            cursor,
            ifNoneMatchTag,
            cancelToken,
          }) {
            final entryId = target is EntryDetailTarget ? target.entryId : '';
            final c = Completer<SessionEntryDetailResult>();
            requests.add((
              entryId: entryId,
              cursor: cursor,
              ifNoneMatchTag: ifNoneMatchTag,
              completer: c,
            ));
            return c.future;
          },
        );
        addTearDown(store.dispose);

        SessionEntryDetailResult detailPage(String tag, String body) =>
            SessionEntryDetailResult(
              sessionId: 'sess-resync',
              target: const EntryDetailTarget(entryId: 'tc-1'),
              detailTag: tag,
              notModified: false,
              resetToStart: false,
              items: <DetailPageItem>[
                ToolOutputDetailItem(
                  partIndex: 0,
                  partGeneration: 'gen-$tag',
                  replaced: false,
                  origin: ToolOutputOrigin.rawOutput,
                  encoding: DetailTextEncoding.text,
                  data: body,
                  slice: TextByteSlice(
                    offsetBytes: 0,
                    lengthBytes: body.length,
                    totalBytes: body.length,
                    isComplete: true,
                  ),
                ),
              ],
              hasMore: false,
              nextCursor: null,
            );

        // Initial snapshot and user expands tc-1 -> loads BODY_V1.
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-1',
            payload: _makeCatalogSnapshotPayload(
              sessionId: 'sess-resync',
              nodeId: 'node-1',
              seq: 1,
              entries: <Map<String, Object?>>[
                _runningToolCatalogJson(
                  id: 'tc-1',
                  seq: 0,
                  detailTag: 'tag-v1',
                ),
              ],
            ),
          ),
        );
        final ctrl = store.controllerFor('node-1', 'sess-resync');
        final loadedV1 = Completer<void>();
        void watchV1() {
          final meta = ctrl.state.remoteCatalog?.entryMeta('tc-1');
          if (meta != null &&
              !meta.isDetailLoading &&
              meta.isDetailLoaded &&
              !loadedV1.isCompleted) {
            loadedV1.complete();
          }
        }
        ctrl.addListener(watchV1);
        unawaited(ctrl.requestRemoteEntryDetail('tc-1'));
        expect(requests, hasLength(1));
        requests[0].completer.complete(detailPage('tag-v1', 'BODY_V1'));
        await loadedV1.future;
        ctrl.removeListener(watchV1);
        expect(
          ctrl.state.entries.whereType<ToolCallEntry>().single.rawOutput,
          'BODY_V1',
        );

        // 1. Connected resync snapshot advances detailTag to tag-v2 (completed):
        // keeps prior body while refreshing once for the still-expanded card.
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-1',
            payload: _makeCatalogSnapshotPayload(
              sessionId: 'sess-resync',
              nodeId: 'node-1',
              seq: 5,
              entries: <Map<String, Object?>>[
                _runningToolCatalogJson(
                  id: 'tc-1',
                  seq: 0,
                  detailTag: 'tag-v2',
                  status: 'completed',
                ),
              ],
            ),
          ),
        );
        expect(
          ctrl.state.entries.whereType<ToolCallEntry>().single.rawOutput,
          'BODY_V1',
          reason: 'resync snapshot must not blank expanded card body',
        );
        expect(
          requests,
          hasLength(2),
          reason: 'connected resync should refresh a still-expanded card once',
        );
        final loadedV2 = Completer<void>();
        void watchV2() {
          final meta = ctrl.state.remoteCatalog?.entryMeta('tc-1');
          final entry = ctrl.state.entries.whereType<ToolCallEntry>().single;
          if (meta != null &&
              !meta.isDetailLoading &&
              entry.rawOutput == 'BODY_V2' &&
              !loadedV2.isCompleted) {
            loadedV2.complete();
          }
        }
        ctrl.addListener(watchV2);
        requests[1].completer.complete(detailPage('tag-v2', 'BODY_V2'));
        await loadedV2.future;
        ctrl.removeListener(watchV2);
        expect(ctrl.state.remoteCatalog!.entryMeta('tc-1')!.isDetailIncomplete, isFalse);

        // 2. Disconnect, reconnect, and receive a snapshot with newer tag-v3:
        // must emit 0 automatic detail pulls, preserve BODY_V2, and surface
        // isDetailIncomplete=true so the expanded card shows Retry.
        connected = false;
        store.beginReconnectResyncAll();
        connected = true;
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-1',
            payload: _makeCatalogSnapshotPayload(
              sessionId: 'sess-resync',
              nodeId: 'node-1',
              seq: 8,
              entries: <Map<String, Object?>>[
                _runningToolCatalogJson(
                  id: 'tc-1',
                  seq: 0,
                  detailTag: 'tag-v3',
                  status: 'completed',
                ),
              ],
            ),
          ),
        );
        expect(
          requests,
          hasLength(2),
          reason: 'reconnect must never auto-resume detail pulls',
        );
        expect(
          ctrl.state.entries.whereType<ToolCallEntry>().single.rawOutput,
          'BODY_V2',
          reason: 'reconnect snapshot must keep prior body instead of going blank',
        );
        final staleMeta = ctrl.state.remoteCatalog!.entryMeta('tc-1')!;
        expect(
          staleMeta.isDetailIncomplete,
          isTrue,
          reason: 'stale expanded card must surface existing incomplete/Retry notice',
        );
        expect(staleMeta.isDetailLoaded, isFalse);

        // Manual Retry fetches tag-v3 and clears the incomplete notice.
        final loadedV3 = Completer<void>();
        void watchV3() {
          final meta = ctrl.state.remoteCatalog?.entryMeta('tc-1');
          final entry = ctrl.state.entries.whereType<ToolCallEntry>().single;
          if (meta != null &&
              !meta.isDetailLoading &&
              entry.rawOutput == 'BODY_V3' &&
              !loadedV3.isCompleted) {
            loadedV3.complete();
          }
        }
        ctrl.addListener(watchV3);
        unawaited(ctrl.requestRemoteEntryDetail('tc-1', forceRetry: true));
        expect(requests, hasLength(3));
        requests[2].completer.complete(detailPage('tag-v3', 'BODY_V3'));
        await loadedV3.future;
        ctrl.removeListener(watchV3);
        expect(ctrl.state.remoteCatalog!.entryMeta('tc-1')!.isDetailIncomplete, isFalse);
        expect(ctrl.state.remoteCatalog!.entryMeta('tc-1')!.isDetailLoaded, isTrue);

        // 3. Disconnect, reconnect with up-to-date snapshot, then delta advances
        // detailTag to tag-v4: 0 auto pulls, keeps BODY_V3, surfaces incomplete/Retry.
        connected = false;
        store.beginReconnectResyncAll();
        connected = true;
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'node-1',
            payload: const <String, Object?>{
              'sessionId': 'sess-resync',
              'seq': 9,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'entryId': 'tc-1',
                  'toolCallId': 'call-tc-1',
                  'detailTag': 'tag-v4',
                },
              ],
            },
          ),
        );
        expect(
          requests,
          hasLength(3),
          reason: 'reconnect delta must never auto-resume detail pulls',
        );
        expect(
          ctrl.state.entries.whereType<ToolCallEntry>().single.rawOutput,
          'BODY_V3',
        );
        expect(
          ctrl.state.remoteCatalog!.entryMeta('tc-1')!.isDetailIncomplete,
          isTrue,
        );
      },
    );

    test(
      'rejects legacy or malformed snapshot and delta payloads without fallback',
      () {
        final logs = <String>[];
        final store = RelayMirrorStore(
          agentRegistry: registry,
          isConnected: () => true,
          findKnownSessionHeader: (_, _) => null,
          onSendPrompt:
              ({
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
          onDecideApproval:
              ({
                required approvalId,
                required outcome,
                nodeId,
                sessionId,
              }) {},
          onSetSessionConfig:
              ({
                required nodeId,
                required sessionId,
                required configId,
                required value,
              }) async {},
          onRunShellCommand:
              ({
                required nodeId,
                required sessionId,
                required command,
                required sharedWithAgent,
                workspacePath,
              }) async {},
          onResubscribe: (_, _, {required trigger}) {},
          onChanged: () {},
          onLog: logs.add,
        );
        addTearDown(store.dispose);

        // Legacy snapshot missing required ADR 0007 pagination fields & carrying consolidatedDiffs.
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-1',
            payload: const <String, Object?>{
              'sessionId': 'sess-legacy',
              'seq': 1,
              'consolidatedDiffs': <Object?>[],
              'header': <String, Object?>{
                'id': 'sess-legacy',
                'nodeId': 'node-1',
                'title': 'Legacy',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': <Object?>[],
            },
          ),
        );
        expect(store.mirrorFor('node-1', 'sess-legacy'), isNull);
        expect(
          logs.any((l) => l.contains('Rejected invalid session.snapshot')),
          isTrue,
        );

        // Valid snapshot followed by legacy delta carrying forbidden `rawOutput`.
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-1',
            payload: _makeCatalogSnapshotPayload(
              sessionId: 'sess-strict',
              nodeId: 'node-1',
              entries: <Map<String, Object?>>[
                _runningToolCatalogJson(
                  id: 'tc-1',
                  seq: 0,
                  detailTag: 'tag-1',
                ),
              ],
            ),
          ),
        );
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'node-1',
            payload: const <String, Object?>{
              'sessionId': 'sess-strict',
              'seq': 2,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'entryId': 'tc-1',
                  'toolCallId': 'call-tc-1',
                  'detailTag': 'tag-2',
                  'rawOutput': 'forbidden legacy field',
                },
              ],
            },
          ),
        );
        expect(store.mirrorFor('node-1', 'sess-strict')!.lastSeq, 1);
        expect(
          logs.any((l) => l.contains('Rejected invalid session.delta')),
          isTrue,
        );
      },
    );
  });

  group('Catalog detailTag ownership, convergence & overlay identity regressions', () {
    late AgentRegistry registry;

    setUp(() {
      registry = AgentRegistry(
        processRunner: const NoopProcessRunner(executablePrefix: '/fake/bin/'),
        settingsService: SettingsService(
          store: JsonStore(filePath: '/tmp/nonexistent_tag_ownership.json'),
        ),
      );
    });

    ({
      RelayMirrorStore store,
      HubWireSessionBridge bridge,
      Map<String, Map<String, Object?>> hostEntries,
      int Function() fetchCount,
      List<String?> requestedIfNoneMatchTags,
      void Function(Completer<void>? gate) setNextFetchGate,
    })
    createRealBridgeHarness({
      String nodeId = 'node-reg',
      String sid = 'sess-reg',
    }) {
      final bridge = HubWireSessionBridge(throttleWindow: Duration.zero);
      final hostEntries = <String, Map<String, Object?>>{};
      var count = 0;
      final requestedTags = <String?>[];
      Completer<void>? pendingGate;

      final store = RelayMirrorStore(
        agentRegistry: registry,
        isConnected: () => true,
        findKnownSessionHeader: (_, _) => null,
        onSendPrompt:
            ({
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
        onDecideApproval:
            ({
              required approvalId,
              required outcome,
              nodeId,
              sessionId,
            }) {},
        onSetSessionConfig:
            ({
              required nodeId,
              required sessionId,
              required configId,
              required value,
            }) async {},
        onRunShellCommand:
            ({
              required nodeId,
              required sessionId,
              required command,
              required sharedWithAgent,
              workspacePath,
            }) async {},
        onFetchEntryDetail: ({
          required nodeId,
          required sessionId,
          required target,
          kinds,
          cursor,
          ifNoneMatchTag,
          cancelToken,
        }) async {
          count++;
          requestedTags.add(ifNoneMatchTag);
          final gate = pendingGate;
          pendingGate = null;
          if (gate != null) {
            await gate.future;
          }
          final req = SessionEntryDetailGetRequest(
            nodeId: nodeId,
            sessionId: sessionId,
            target: target,
            kinds: kinds,
            cursor: cursor,
            ifNoneMatchTag: ifNoneMatchTag,
          );
          final routed = bridge.handleEntryDetailGet(
            requestEnvelope: HubEnvelope(
              id: 'req-$count',
              type: HubMessageType.sessionEntryDetailGet,
              nodeId: nodeId,
              payload: req.toJson(),
            ),
            effectiveNodeId: nodeId,
            resolveSource: (r) {
              final t = r.target;
              if (t is! EntryDetailTarget) return null;
              final raw = hostEntries[t.entryId];
              if (raw == null) return null;
              return EntryDetailSource(entryId: t.entryId, rawEntry: raw);
            },
            sessionExists: (id) => id == sid,
          );
          return SessionEntryDetailResult.fromJson(
            routed.pageFrames.single.payload,
          );
        },
        onResubscribe: (_, _, {required trigger}) {},
        onChanged: () {},
      );
      addTearDown(store.dispose);

      return (
        store: store,
        bridge: bridge,
        hostEntries: hostEntries,
        fetchCount: () => count,
        requestedIfNoneMatchTags: requestedTags,
        setNextFetchGate: (gate) => pendingGate = gate,
      );
    }

    Future<void> runMidRefreshInterruptRegression({
      required bool useLeaveSession,
    }) async {
      const nodeId = 'node-reg';
      const sid = 'sess-reg';
      final h = createRealBridgeHarness(nodeId: nodeId, sid: sid);
      h.hostEntries['sh-1'] = <String, Object?>{
        'id': 'sh-1',
        'type': 'local_shell',
        'command': 'echo progress',
        'stdout': 'one',
        'stderr': '',
        'isRunning': true,
        'timestamp': '2026-12-30T00:00:00Z',
      };

      final snapFrames = h.bridge.translateSnapshot(
        rawSnapshot: <String, Object?>{
          'sessionId': sid,
          'seq': 1,
          'header': <String, Object?>{
            'id': sid,
            'nodeId': nodeId,
            'title': 'Demo Remote Session',
            'workspacePath': '/workspace/acme/demo-app',
            'agentId': 'agy',
            'status': 'running',
          },
          'entries': <Map<String, Object?>>[h.hostEntries['sh-1']!],
        },
        effectiveNodeId: nodeId,
      );
      h.store.handleSessionSnapshot(snapFrames.pageFrames.single);
      final ctrl = h.store.controllerFor(nodeId, sid);
      final initialCatalogTag = ctrl.state.remoteCatalog!
          .entryMeta('sh-1')!
          .detailTag!;

      // Step 1: Expand running local_shell -> loads "one".
      await ctrl.requestRemoteEntryDetail('sh-1');
      await pumpEventQueue();
      expect(h.fetchCount(), 1);
      expect(
        ctrl.state.entries.whereType<LocalShellEntry>().single.stdout,
        'one',
      );
      expect(ctrl.state.remoteCatalog!.entryMeta('sh-1')!.isDetailLoaded, isTrue);

      // Step 2: Host completes entry with "one two DONE" and emits final
      // entry_update; hold the triggered refresh RPC in flight.
      final refreshGate = Completer<void>();
      h.setNextFetchGate(refreshGate);

      h.hostEntries['sh-1'] = <String, Object?>{
        'id': 'sh-1',
        'type': 'local_shell',
        'command': 'echo progress',
        'stdout': 'one two DONE',
        'stderr': '',
        'isRunning': false,
        'exitCode': 0,
        'timestamp': '2026-12-30T00:00:00Z',
      };
      final deltaFrames = h.bridge.translateDelta(
        sessionId: sid,
        engineSeq: 2,
        effectiveNodeId: nodeId,
        rawOps: <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_update',
            'entryId': 'sh-1',
            'entry': h.hostEntries['sh-1']!,
          },
        ],
        lookupEntry: (id) => h.hostEntries[id] == null
            ? null
            : (entry: h.hostEntries[id]!, seq: 0),
      );
      for (final frame in deltaFrames.deltaFrames) {
        h.store.handleSessionDelta(frame);
      }
      await pumpEventQueue();
      expect(h.fetchCount(), 2);

      final finalCatalogTag = ctrl.state.remoteCatalog!
          .entryMeta('sh-1')!
          .detailTag!;
      expect(finalCatalogTag, isNot(initialCatalogTag));

      // Step 3: Collapse or leave session while refresh RPC #2 is in flight.
      if (useLeaveSession) {
        collapseAllRemoteExpandedEntries(ctrl, const <String>['sh-1']);
      } else {
        ctrl.collapseRemoteEntryDetail('sh-1');
      }

      final metaAfterInterrupt = ctrl.state.remoteCatalog!.entryMeta('sh-1')!;
      expect(
        metaAfterInterrupt.detailTag,
        finalCatalogTag,
        reason: 'catalog-owned detailTag must never be overwritten by older reassembler tag',
      );
      expect(metaAfterInterrupt.isDetailLoaded, isFalse);
      expect(metaAfterInterrupt.isDetailLoading, isFalse);
      expect(
        ctrl.state.entries.whereType<LocalShellEntry>().single.stdout,
        'one',
      );

      // Release stale in-flight future (epoch-guarded, must be ignored).
      refreshGate.complete();
      await pumpEventQueue();

      // Step 4: Re-expand -> must fetch final host content "one two DONE".
      await ctrl.requestRemoteEntryDetail('sh-1');
      await pumpEventQueue();

      expect(h.fetchCount(), 3);
      expect(
        ctrl.state.entries.whereType<LocalShellEntry>().single.stdout,
        'one two DONE',
      );
      final finalMeta = ctrl.state.remoteCatalog!.entryMeta('sh-1')!;
      expect(finalMeta.detailTag, finalCatalogTag);
      expect(finalMeta.isDetailLoaded, isTrue);
      expect(finalMeta.isDetailIncomplete, isFalse);
    }

    test(
      'collapse during in-flight refresh keeps newer catalog tag and re-fetches final content on re-expand',
      () => runMidRefreshInterruptRegression(useLeaveSession: false),
    );

    test(
      'leaving session during in-flight refresh keeps newer catalog tag and re-fetches final content on re-expand',
      () => runMidRefreshInterruptRegression(useLeaveSession: true),
    );

    test(
      'detail response ahead of catalog delta does not overwrite catalog tag, does not loop, and reconciles cleanly when delta catches up',
      () async {
        const nodeId = 'node-ahead';
        const sid = 'sess-ahead';
        final h = createRealBridgeHarness(nodeId: nodeId, sid: sid);
        h.hostEntries['sh-ahead'] = <String, Object?>{
          'id': 'sh-ahead',
          'type': 'local_shell',
          'command': 'build',
          'stdout': 'one',
          'stderr': 'warn',
          'isRunning': true,
          'timestamp': '2026-12-30T00:00:00Z',
        };

        final snapFrames = h.bridge.translateSnapshot(
          rawSnapshot: <String, Object?>{
            'sessionId': sid,
            'seq': 1,
            'header': <String, Object?>{
              'id': sid,
              'nodeId': nodeId,
              'title': 'Ahead Test',
              'workspacePath': '/workspace/acme/demo-app',
              'agentId': 'agy',
              'status': 'running',
            },
            'entries': <Map<String, Object?>>[h.hostEntries['sh-ahead']!],
          },
          effectiveNodeId: nodeId,
        );
        h.store.handleSessionSnapshot(snapFrames.pageFrames.single);
        final ctrl = h.store.controllerFor(nodeId, sid);
        final snapshotTag = ctrl.state.remoteCatalog!
            .entryMeta('sh-ahead')!
            .detailTag!;

        // Host advances before catalog delta reaches desktop client.
        h.hostEntries['sh-ahead'] = <String, Object?>{
          'id': 'sh-ahead',
          'type': 'local_shell',
          'command': 'build',
          'stdout': 'one two DONE',
          'stderr': 'warn',
          'isRunning': false,
          'exitCode': 0,
          'timestamp': '2026-12-30T00:00:00Z',
        };

        await ctrl.requestRemoteEntryDetail('sh-ahead');
        await pumpEventQueue();

        expect(h.fetchCount(), 1);
        expect(
          ctrl.state.entries.whereType<LocalShellEntry>().single.stdout,
          'one two DONE',
        );
        final metaAhead = ctrl.state.remoteCatalog!.entryMeta('sh-ahead')!;
        expect(metaAhead.detailTag, snapshotTag);
        expect(metaAhead.isDetailLoaded, isFalse);
        expect(metaAhead.isDetailIncomplete, isFalse);

        // Collapse and re-expand before catalog delta arrives: at most 1
        // conditional ifNoneMatchTag request, zero spin loop.
        ctrl.collapseRemoteEntryDetail('sh-ahead');
        await ctrl.requestRemoteEntryDetail('sh-ahead');
        await pumpEventQueue();

        expect(h.fetchCount(), 2);
        expect(h.requestedIfNoneMatchTags.last, isNotNull);
        expect(h.requestedIfNoneMatchTags.last, isNot(snapshotTag));

        // Once the matching catalog delta arrives while expanded, metadata
        // reconciles to loaded without extra wire calls and preserves body.
        final deltaFrames = h.bridge.translateDelta(
          sessionId: sid,
          engineSeq: 2,
          effectiveNodeId: nodeId,
          rawOps: <Map<String, Object?>>[
            <String, Object?>{
              'op': 'entry_update',
              'entryId': 'sh-ahead',
              'entry': h.hostEntries['sh-ahead']!,
            },
          ],
          lookupEntry: (id) => h.hostEntries[id] == null
              ? null
              : (entry: h.hostEntries[id]!, seq: 0),
        );
        for (final frame in deltaFrames.deltaFrames) {
          h.store.handleSessionDelta(frame);
        }
        await pumpEventQueue();

        expect(h.fetchCount(), 2);
        expect(
          ctrl.state.entries.whereType<LocalShellEntry>().single.stdout,
          'one two DONE',
        );
        final metaSynced = ctrl.state.remoteCatalog!.entryMeta('sh-ahead')!;
        expect(metaSynced.detailTag, isNot(snapshotTag));
        expect(metaSynced.isDetailLoaded, isTrue);
        expect(metaSynced.isDetailIncomplete, isFalse);
      },
    );

    test(
      'tool_call_patch, thought_patch, and local_shell_patch tag changes invalidate isDetailLoaded on loaded entries',
      () async {
        const nodeId = 'node-patches';
        const sid = 'sess-patches';
        final h = createRealBridgeHarness(nodeId: nodeId, sid: sid);
        h.hostEntries['tc-p'] = <String, Object?>{
          'id': 'tc-p',
          'type': 'tool_call',
          'toolCallId': 'call-p',
          'title': 'run',
          'kind': 'execute',
          'status': 'in_progress',
          'rawOutput': 'out-v1',
          'timestamp': '2026-12-30T00:00:00Z',
        };
        h.hostEntries['th-p'] = <String, Object?>{
          'id': 'th-p',
          'type': 'thought',
          'text': 'think-v1',
          'startedAt': '2026-12-30T00:00:00Z',
          'timestamp': '2026-12-30T00:00:00Z',
        };
        h.hostEntries['sh-p'] = <String, Object?>{
          'id': 'sh-p',
          'type': 'local_shell',
          'command': 'make',
          'stdout': 'sh-v1',
          'stderr': '',
          'isRunning': true,
          'timestamp': '2026-12-30T00:00:00Z',
        };

        final snapFrames = h.bridge.translateSnapshot(
          rawSnapshot: <String, Object?>{
            'sessionId': sid,
            'seq': 1,
            'header': <String, Object?>{
              'id': sid,
              'nodeId': nodeId,
              'title': 'Patch Invalidation',
              'workspacePath': '/workspace/acme/demo-app',
              'agentId': 'agy',
              'status': 'running',
            },
            'entries': <Map<String, Object?>>[
              h.hostEntries['tc-p']!,
              h.hostEntries['th-p']!,
              h.hostEntries['sh-p']!,
            ],
          },
          effectiveNodeId: nodeId,
        );
        h.store.handleSessionSnapshot(snapFrames.pageFrames.single);
        final ctrl = h.store.controllerFor(nodeId, sid);

        // Expand and load all three, then collapse all three.
        for (final id in const <String>['tc-p', 'th-p', 'sh-p']) {
          await ctrl.requestRemoteEntryDetail(id);
        }
        await pumpEventQueue();
        expect(h.fetchCount(), 3);
        for (final id in const <String>['tc-p', 'th-p', 'sh-p']) {
          expect(ctrl.state.remoteCatalog!.entryMeta(id)!.isDetailLoaded, isTrue);
          ctrl.collapseRemoteEntryDetail(id);
        }

        // Apply patch deltas updating detailTag on all three while collapsed.
        h.store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: nodeId,
            payload: const <String, Object?>{
              'sessionId': sid,
              'seq': 2,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'entryId': 'tc-p',
                  'toolCallId': 'call-p',
                  'status': 'completed',
                  'details': <Map<String, Object?>>[
                    <String, Object?>{
                      'kind': 'tool_output',
                      'byteSize': 12,
                      'count': 1,
                    },
                  ],
                  'detailTag': 'tc-tag-v2',
                },
                <String, Object?>{
                  'op': 'thought_patch',
                  'entryId': 'th-p',
                  'completedAt': '2026-12-30T00:00:05Z',
                  'details': <Map<String, Object?>>[
                    <String, Object?>{
                      'kind': 'thought',
                      'byteSize': 12,
                      'count': 1,
                    },
                  ],
                  'detailTag': 'th-tag-v2',
                },
                <String, Object?>{
                  'op': 'local_shell_patch',
                  'entryId': 'sh-p',
                  'isRunning': false,
                  'exitCode': 0,
                  'details': <Map<String, Object?>>[
                    <String, Object?>{
                      'kind': 'shell_stdout',
                      'byteSize': 12,
                      'count': 1,
                    },
                  ],
                  'detailTag': 'sh-tag-v2',
                },
              ],
            },
          ),
        );
        await pumpEventQueue();

        // Zero auto-pulls while collapsed, and every loaded entry is marked
        // unloaded with its updated catalog detailTag.
        expect(h.fetchCount(), 3);
        expect(ctrl.state.remoteCatalog!.entryMeta('tc-p')!.detailTag, 'tc-tag-v2');
        expect(ctrl.state.remoteCatalog!.entryMeta('tc-p')!.isDetailLoaded, isFalse);
        expect(ctrl.state.remoteCatalog!.entryMeta('th-p')!.detailTag, 'th-tag-v2');
        expect(ctrl.state.remoteCatalog!.entryMeta('th-p')!.isDetailLoaded, isFalse);
        expect(ctrl.state.remoteCatalog!.entryMeta('sh-p')!.detailTag, 'sh-tag-v2');
        expect(ctrl.state.remoteCatalog!.entryMeta('sh-p')!.isDetailLoaded, isFalse);
      },
    );

    test(
      'pure text_append preserves remoteCatalog overlay identity; metadata change replaces overlay',
      () {
        const nodeId = 'node-overlay-id';
        const sid = 'sess-overlay-id';
        final h = createRealBridgeHarness(nodeId: nodeId, sid: sid);
        final snapFrames = h.bridge.translateSnapshot(
          rawSnapshot: <String, Object?>{
            'sessionId': sid,
            'seq': 1,
            'header': <String, Object?>{
              'id': sid,
              'nodeId': nodeId,
              'title': 'Overlay Identity',
              'workspacePath': '/workspace/acme/demo-app',
              'agentId': 'agy',
              'status': 'running',
            },
            'entries': const <Map<String, Object?>>[
              <String, Object?>{
                'id': 'a-stream',
                'type': 'assistant_message',
                'text': 'Hello',
                'isStreaming': true,
                'timestamp': '2026-12-30T00:00:00Z',
              },
              <String, Object?>{
                'id': 'sh-meta',
                'type': 'local_shell',
                'command': 'ls',
                'stdout': 'file.txt',
                'stderr': '',
                'isRunning': true,
                'timestamp': '2026-12-30T00:00:00Z',
              },
            ],
          },
          effectiveNodeId: nodeId,
        );
        h.store.handleSessionSnapshot(snapFrames.pageFrames.single);
        final ctrl = h.store.controllerFor(nodeId, sid);
        final overlayBefore = ctrl.state.remoteCatalog;
        expect(overlayBefore, isNotNull);

        // Pure text_append must preserve remoteCatalog overlay identity.
        h.store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: nodeId,
            payload: const <String, Object?>{
              'sessionId': sid,
              'seq': 2,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'text_append',
                  'entryId': 'a-stream',
                  'field': 'text',
                  'delta': ' world',
                },
              ],
            },
          ),
        );
        h.store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: nodeId,
            payload: const <String, Object?>{
              'sessionId': sid,
              'seq': 3,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'text_append',
                  'entryId': 'a-stream',
                  'field': 'text',
                  'delta': '!',
                },
              ],
            },
          ),
        );

        expect(
          ctrl.state.entries.whereType<AssistantMessageEntry>().single.text,
          'Hello world!',
        );
        expect(
          identical(ctrl.state.remoteCatalog, overlayBefore),
          isTrue,
        );

        // Metadata-changing delta replaces overlay with updated entryMetaById.
        h.store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: nodeId,
            payload: const <String, Object?>{
              'sessionId': sid,
              'seq': 4,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'local_shell_patch',
                  'entryId': 'sh-meta',
                  'details': <Map<String, Object?>>[
                    <String, Object?>{
                      'kind': 'shell_stdout',
                      'byteSize': 42,
                      'count': 1,
                    },
                  ],
                  'detailTag': 'sh-v2',
                },
              ],
            },
          ),
        );

        final overlayAfter = ctrl.state.remoteCatalog;
        expect(identical(overlayAfter, overlayBefore), isFalse);
        expect(overlayAfter!.entryMeta('sh-meta')!.detailTag, 'sh-v2');
      },
    );
  });
}
