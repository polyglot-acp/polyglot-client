import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/hub_relay_service.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_manager.dart';
import 'package:polyglot/session/transcript_models.dart' hide SessionDiffEntry;
import 'package:polyglot_core/polyglot_core.dart' show SessionDiffEntry;

import '../helpers/test_fakes.dart';

final class _NoopProcessRunner implements ProcessRunner {
  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => null;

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
  }) => throw UnsupportedError('Not used in RPC contract tests');
}

typedef _WsRpcResponder = HubEnvelope? Function(HubEnvelope request);
typedef _RawAssetHandler = Future<void> Function(HttpRequest request);

/// Minimal deterministic loopback Hub server that records outbound RPC
/// envelopes and replies immediately with caller-supplied wire envelopes.
final class _StubRpcHubServer {
  _StubRpcHubServer._(this._server);

  final HttpServer _server;
  final List<HubEnvelope> received = <HubEnvelope>[];
  final List<Uri> rawFileRequests = <Uri>[];
  final List<String?> rawIfNoneMatchHeaders = <String?>[];
  final List<WebSocket> _sockets = <WebSocket>[];

  _WsRpcResponder? onWsRpc;
  _RawAssetHandler? onRawAssetGet;

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  static Future<_StubRpcHubServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final stub = _StubRpcHubServer._(server);
    unawaited(stub._serve());
    return stub;
  }

  Future<void> _serve() async {
    await for (final req in _server) {
      if (req.uri.path == '/v1/health') {
        _writeJson(req.response, HttpStatus.ok, const <String, Object?>{
          'ok': true,
          'service': 'polyglot-server',
          'version': '0.1.0-test',
          'protocolVersion': 1,
          'onlineNodes': 1,
        });
        continue;
      }
      if (req.uri.path == '/v1/pair' && req.method == 'POST') {
        final rawBody = await utf8.decoder.bind(req).join();
        final body = (jsonDecode(rawBody) as Map<Object?, Object?>)
            .cast<String, Object?>();
        _writeJson(req.response, HttpStatus.created, <String, Object?>{
          'ok': true,
          'deviceId': 'dev_client',
          'deviceName': body['deviceName'] ?? 'Client Device',
          'role': 'client',
          'token': 'tok_client',
          'issuedAt': DateTime.utc(2026, 1, 1).toIso8601String(),
        });
        continue;
      }
      if (req.uri.path == '/v1/nodes') {
        _writeJson(req.response, HttpStatus.ok, const <String, Object?>{
          'ok': true,
          'protocolVersion': 1,
          'nodes': <Map<String, Object?>>[],
        });
        continue;
      }
      final segs = req.uri.pathSegments;
      if (segs.length == 5 &&
          segs[0] == 'v1' &&
          segs[1] == 'nodes' &&
          segs[3] == 'files' &&
          segs[4] == 'raw' &&
          req.method == 'GET') {
        rawFileRequests.add(req.uri);
        rawIfNoneMatchHeaders.add(
          req.headers.value(HttpHeaders.ifNoneMatchHeader),
        );
        final handler = onRawAssetGet;
        if (handler != null) {
          await handler(req);
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
        continue;
      }
      if (req.uri.path == '/v1/ws') {
        final ws = await WebSocketTransformer.upgrade(req);
        _sockets.add(ws);
        ws.listen((raw) {
          final json = (jsonDecode(raw as String) as Map<Object?, Object?>)
              .cast<String, Object?>();
          final env = HubEnvelope.fromJson(json);
          received.add(env);
          if (env.type == HubMessageType.nodeRegister) {
            if (ws.readyState == WebSocket.open) {
              ws.add(
                jsonEncode(
                  HubEnvelope(
                    type: HubMessageType.ack,
                    nodeId: env.nodeId,
                    correlationId: env.id,
                    payload: const <String, Object?>{'ok': true},
                  ).toJson(),
                ),
              );
            }
            return;
          }
          final reply = onWsRpc?.call(env);
          if (reply != null && ws.readyState == WebSocket.open) {
            ws.add(jsonEncode(reply.toJson()));
          }
        });
        continue;
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    }
  }

  void _writeJson(HttpResponse resp, int status, Map<String, Object?> body) {
    resp.statusCode = status;
    resp.headers.contentType = ContentType.json;
    resp.write(jsonEncode(body));
    unawaited(resp.close());
  }

  Future<void> close() async {
    for (final ws in _sockets.toList()) {
      await ws.close();
    }
    await _server.close(force: true);
  }
}

final class _RelayHarness {
  _RelayHarness._({
    required this.tmpDir,
    required this.settingsService,
    required this.database,
    required this.workspaceService,
    required this.agentRegistry,
    required this.eventBus,
    required this.logBuffer,
    required this.sessionManager,
    required this.relayService,
  });

  static Future<_RelayHarness> connectTo(_StubRpcHubServer hub) async {
    final tmpDir = Directory.systemTemp.createTempSync('polyglot_rpc_test_');
    final settingsService = SettingsService(
      store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
    );
    final db = PolyglotDatabase.inMemory();
    final workspaceService = WorkspaceService(settingsService: settingsService);
    final logBuffer = LogBuffer();
    final runner = _NoopProcessRunner();
    final registry = AgentRegistry(
      processRunner: runner,
      settingsService: settingsService,
      database: db,
      logBuffer: logBuffer,
    );
    final eventBus = AgentStateEventBus();
    final sessionManager = SessionManager(
      processRunner: runner,
      eventBus: eventBus,
      logBuffer: logBuffer,
      database: db,
      agentRegistry: registry,
    );
    final relayService = HubRelayService(
      settingsService: settingsService,
      workspaceService: workspaceService,
      agentRegistry: registry,
      getSessionManager: () => sessionManager,
      logBuffer: logBuffer,
      autoReconnect: false,
    );
    await relayService.pairWithCode(
      serverUrl: hub.baseUrl,
      pairingCode: 'TEST-PAIR-1234',
      deviceName: 'Contract Client',
      role: 'client',
    );
    return _RelayHarness._(
      tmpDir: tmpDir,
      settingsService: settingsService,
      database: db,
      workspaceService: workspaceService,
      agentRegistry: registry,
      eventBus: eventBus,
      logBuffer: logBuffer,
      sessionManager: sessionManager,
      relayService: relayService,
    );
  }

  final Directory tmpDir;
  final SettingsService settingsService;
  final PolyglotDatabase database;
  final WorkspaceService workspaceService;
  final AgentRegistry agentRegistry;
  final AgentStateEventBus eventBus;
  final LogBuffer logBuffer;
  final SessionManager sessionManager;
  final HubRelayService relayService;

  Future<void> dispose() async {
    await relayService.disconnect();
    relayService.dispose();
    await sessionManager.closeAll();
    sessionManager.dispose();
    await eventBus.dispose();
    agentRegistry.dispose();
    workspaceService.dispose();
    logBuffer.dispose();
    settingsService.dispose();
    database.close();
    if (tmpDir.existsSync()) {
      tmpDir.deleteSync(recursive: true);
    }
  }
}

void main() {
  group('HubRelayService Catalog RPC forwarding contract', () {
    test(
      'forwards entries page, entry detail, diffs, and entry asset bytes cleanly',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final hub = await _StubRpcHubServer.start();
        final harness = await _RelayHarness.connectTo(hub);
        addTearDown(() async {
          await harness.dispose();
          await hub.close();
        });

        final sampleEntry = UserPromptCatalogEntry(
          id: 'e-1',
          seq: 1,
          timestamp: DateTime.utc(2026, 1, 1, 12).toIso8601String(),
          text: 'hello remote',
          textSlice: TextByteSlice.fullByteLength(12),
        );
        final pageResultFixture = SessionEntriesPageResult(
          sessionId: 'sess-1',
          entries: <CatalogEntry>[sampleEntry],
          totalEntryCount: 5,
          hasMoreBefore: true,
          nextBeforeCursor: const CatalogPageCursor(entrySeq: 1),
        );
        final detailResultFixture = SessionEntryDetailResult(
          sessionId: 'sess-1',
          target: const EntryDetailTarget(entryId: 'e-1'),
          detailTag: 'etag-v1',
          notModified: false,
          resetToStart: false,
          items: <DetailPageItem>[
            ThoughtDetailItem(
              partIndex: 0,
              partGeneration: 'gen-1',
              replaced: false,
              text: 'reasoning',
              slice: TextByteSlice.fullByteLength(9),
            ),
          ],
          hasMore: false,
          nextCursor: null,
        );
        final diffsResultFixture = SessionDiffsResult(
          sessionId: 'sess-1',
          sessionTitle: 'Demo Session',
          workspacePath: '/workspace/demo',
          diffCount: 1,
          diffs: const <SessionDiffEntry>[
            SessionDiffEntry(
              id: 'diff-1',
              toolCallId: 'tc-1',
              path: 'lib/a.dart',
              displayPath: 'lib/a.dart',
              oldText: 'old',
              newText: 'new',
              status: 'modified',
              addedLines: 1,
              removedLines: 1,
            ),
          ],
        );

        hub.onWsRpc = (req) => switch (req.type) {
          HubMessageType.sessionEntriesPage => HubEnvelope(
            type: HubMessageType.sessionEntriesPageResult,
            nodeId: req.nodeId,
            correlationId: req.id,
            payload: pageResultFixture.toJson(),
          ),
          HubMessageType.sessionEntryDetailGet => HubEnvelope(
            type: HubMessageType.sessionEntryDetailResult,
            nodeId: req.nodeId,
            correlationId: req.id,
            payload: detailResultFixture.toJson(),
          ),
          HubMessageType.sessionDiffsRead => HubEnvelope(
            type: HubMessageType.sessionDiffsResult,
            nodeId: req.nodeId,
            correlationId: req.id,
            payload: diffsResultFixture.toJson(),
          ),
          _ => null,
        };

        final pngBytes = Uint8List.fromList(<int>[0x89, 0x50, 0x4E, 0x47]);
        hub.onRawAssetGet = (req) async {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'image/png');
          req.response.headers.set(HttpHeaders.etagHeader, '"asset-etag-1"');
          req.response.add(pngBytes);
          await req.response.close();
        };

        // 1. fetchRemoteSessionEntriesPage
        final page = await harness.relayService.fetchRemoteSessionEntriesPage(
          nodeId: 'node-a',
          sessionId: 'sess-1',
          beforeCursor: const CatalogPageCursor(entrySeq: 10),
          maxEntries: 25,
          priority: HubPagePriority.activeHistoryPage,
        );
        expect(page.sessionId, 'sess-1');
        expect(page.entries, hasLength(1));
        expect(page.totalEntryCount, 5);
        expect(page.hasMoreBefore, isTrue);
        expect(page.nextBeforeCursor?.entrySeq, 1);
        final pageReq = hub.received.lastWhere(
          (e) => e.type == HubMessageType.sessionEntriesPage,
        );
        expect(pageReq.nodeId, 'node-a');
        expect(pageReq.payload['sessionId'], 'sess-1');
        expect(pageReq.payload['maxEntries'], 25);

        // 2. fetchRemoteSessionEntryDetail
        final detail = await harness.relayService.fetchRemoteSessionEntryDetail(
          nodeId: 'node-a',
          sessionId: 'sess-1',
          target: const EntryDetailTarget(entryId: 'e-1'),
          kinds: const <DetailKind>[DetailKind.thought],
          cursor: const DetailPageCursor(
            partIndex: 0,
            partGeneration: 'gen-1',
            byteOffset: 0,
          ),
          ifNoneMatchTag: 'etag-v0',
        );
        expect(detail.detailTag, 'etag-v1');
        expect(detail.items, hasLength(1));
        final detailReq = hub.received.lastWhere(
          (e) => e.type == HubMessageType.sessionEntryDetailGet,
        );
        expect(detailReq.payload['ifNoneMatchTag'], 'etag-v0');
        expect(detailReq.payload['kinds'], <String>['thought']);

        // 3. fetchRemoteSessionDiffs
        final diffs = await harness.relayService.fetchRemoteSessionDiffs(
          nodeId: 'node-a',
          sessionId: 'sess-1',
          includeContent: false,
          maxCharsPerDiff: 4096,
        );
        expect(diffs.diffCount, 1);
        expect(diffs.diffs.single.path, 'lib/a.dart');
        final diffsReq = hub.received.lastWhere(
          (e) => e.type == HubMessageType.sessionDiffsRead,
        );
        expect(diffsReq.payload['includeContent'], isFalse);
        expect(diffsReq.payload['maxCharsPerDiff'], 4096);

        // 4. fetchRemoteEntryAssetBytes
        final asset = await harness.relayService.fetchRemoteEntryAssetBytes(
          nodeId: 'node-a',
          sessionId: 'sess-1',
          entryId: 'e-1',
          assetId: 'img-1',
          traceEntryId: 'tr-1',
          maxWidth: 640,
          ifNoneMatch: '"old-etag"',
        );
        expect(asset.bytes, equals(pngBytes));
        expect(asset.mimeType, 'image/png');
        expect(asset.etag, '"asset-etag-1"');
        expect(hub.rawFileRequests.single.queryParameters, <String, String>{
          'sessionId': 'sess-1',
          'entryId': 'e-1',
          'assetId': 'img-1',
          'traceEntryId': 'tr-1',
          'maxWidth': '640',
        });
        expect(hub.rawIfNoneMatchHeaders.single, '"old-etag"');
      }, PassthroughHttpOverrides()),
    );
  });

  group('HubRelayService Turn Graph RPC forwarding contract', () {
    test(
      'serializes requests and parses responses for all 13 mainline & branch RPCs',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final hub = await _StubRpcHubServer.start();
        final harness = await _RelayHarness.connectTo(hub);
        addTearDown(() async {
          await harness.dispose();
          await hub.close();
        });

        final branchJson = <String, Object?>{
          'branchId': 'br-1',
          'anchorEntryId': 'e-anchor',
          'agentProfileId': 'codex',
          'status': 'active',
          'mainlineEpoch': 2,
          'title': 'Side Investigation',
          'mergeGroupId': ' mg-1 ',
          'pinned': true,
          'tags': <String>['perf'],
          'createdAt': DateTime.utc(2026, 1, 1, 12).toIso8601String(),
        };
        final peekPayload = CatalogSessionBranchPeekResult(
          sessionId: 'sess-1',
          mainlineEpoch: 3,
          mainlineDelta: <CatalogEntry>[
            UserPromptCatalogEntry(
              id: 'e-delta',
              seq: 4,
              timestamp: DateTime.utc(2026, 1, 1, 13).toIso8601String(),
              text: 'mainline update',
              textSlice: TextByteSlice.fullByteLength(15),
            ),
          ],
          siblingSummaries: const <Map<String, Object?>>[
            <String, Object?>{
              'branchId': 'br-2',
              'agentProfileId': 'claude',
              'status': 'active',
              'anchorEntryId': 'e-anchor',
              'summaryPreview': 'sibling preview',
            },
          ],
          peerEntries: <CatalogEntry>[
            UserPromptCatalogEntry(
              id: 'e-peer',
              seq: 1,
              timestamp: DateTime.utc(2026, 1, 1, 13, 5).toIso8601String(),
              text: 'peer note',
              textSlice: TextByteSlice.fullByteLength(9),
            ),
          ],
        ).toJson();

        var forkCallIndex = 0;
        hub.onWsRpc = (req) => switch (req.type) {
          HubMessageType.sessionMainlineReset => HubEnvelope(
            type: HubMessageType.sessionMainlineResetResult,
            nodeId: req.nodeId,
            correlationId: req.id,
            payload: const <String, Object?>{
              'anchorEntryId': 'e-anchor',
              'previousEpoch': 1,
              'mainlineEpoch': 2,
              'detachedEntryIds': <String>['e-2', 'e-3'],
              'detachedBranchIds': <String>['br-old'],
              'unlandedBranchIds': <String>['br-unlanded'],
              'noOp': false,
            },
          ),
          HubMessageType.sessionMainlineUndoReset ||
          HubMessageType.sessionBranchDispose ||
          HubMessageType.sessionBranchPrune ||
          HubMessageType.sessionBranchSend ||
          HubMessageType.sessionBranchCancel ||
          HubMessageType.sessionBranchUpdate ||
          HubMessageType.sessionBranchRestore => HubEnvelope(
            type: HubMessageType.ack,
            nodeId: req.nodeId,
            correlationId: req.id,
            payload: const <String, Object?>{'ok': true},
          ),
          HubMessageType.sessionBranchBroadcast => HubEnvelope(
            type: HubMessageType.sessionBranchBroadcastResult,
            nodeId: req.nodeId,
            correlationId: req.id,
            payload: <String, Object?>{
              'branches': <Map<String, Object?>>[branchJson],
            },
          ),
          HubMessageType.sessionBranchFork => () {
            forkCallIndex++;
            final payload = switch (forkCallIndex) {
              1 => <String, Object?>{'branch': branchJson},
              2 => <String, Object?>{
                'branches': <Map<String, Object?>>[branchJson],
              },
              _ => const <String, Object?>{},
            };
            return HubEnvelope(
              type: HubMessageType.ack,
              nodeId: req.nodeId,
              correlationId: req.id,
              payload: payload,
            );
          }(),
          HubMessageType.sessionBranchLand => HubEnvelope(
            type: HubMessageType.sessionBranchLandResult,
            nodeId: req.nodeId,
            correlationId: req.id,
            payload: const <String, Object?>{
              'branchId': 'br-1',
              'summaryEntryId': 'e-sum-1',
              'directInserted': true,
              'disposedUpstream': true,
              'disposalDeferred': false,
              'replacedExisting': true,
              'mainlineEpoch': 3,
              'mergeGroupId': '  mg-land  ',
              'summarized': false,
            },
          ),
          HubMessageType.sessionBranchLandBatch => HubEnvelope(
            type: HubMessageType.sessionBranchLandBatchResult,
            nodeId: req.nodeId,
            correlationId: req.id,
            payload: const <String, Object?>{
              'mainlineEpoch': 4,
              'mergeGroupId': ' mg-batch ',
              'items': <Map<String, Object?>>[
                <String, Object?>{
                  'branchId': 'br-1',
                  'summaryEntryId': 'e-sum-1',
                  'directInserted': false,
                  'disposedUpstream': true,
                  'disposalDeferred': false,
                  'replacedExisting': false,
                  'summarized': true,
                },
                <String, Object?>{
                  'branchId': 'br-2',
                  'summaryEntryId': 'e-sum-2',
                  'directInserted': true,
                  'disposedUpstream': false,
                  'disposalDeferred': true,
                  'replacedExisting': false,
                  'mergeGroupId': 'mg-override',
                  'summarized': false,
                },
              ],
            },
          ),
          HubMessageType.sessionBranchPeek => HubEnvelope(
            type: HubMessageType.sessionBranchPeekResult,
            nodeId: req.nodeId,
            correlationId: req.id,
            payload: peekPayload,
          ),
          _ => null,
        };

        // 1. resetRemoteMainline
        final resetOutcome = await harness.relayService.resetRemoteMainline(
          nodeId: 'node-a',
          sessionId: 'sess-1',
          anchorEntryId: 'e-anchor',
          includeAnchor: true,
          reason: 'retry from anchor',
        );
        expect(resetOutcome, isNotNull);
        expect(resetOutcome!.previousEpoch, 1);
        expect(resetOutcome.mainlineEpoch, 2);
        expect(resetOutcome.detachedEntryIds, <String>['e-2', 'e-3']);
        expect(resetOutcome.detachedBranchIds, <String>['br-old']);
        expect(resetOutcome.unlandedBranchIds, <String>['br-unlanded']);
        expect(resetOutcome.noOp, isFalse);
        final resetReq = hub.received.lastWhere(
          (e) => e.type == HubMessageType.sessionMainlineReset,
        );
        expect(resetReq.payload['includeAnchor'], isTrue);
        expect(resetReq.payload['reason'], 'retry from anchor');

        // 2. undoRemoteMainlineReset
        expect(
          await harness.relayService.undoRemoteMainlineReset(
            nodeId: 'node-a',
            sessionId: 'sess-1',
          ),
          isTrue,
        );

        // 3. disposeRemoteBranch
        await harness.relayService.disposeRemoteBranch(
          nodeId: 'node-a',
          sessionId: 'sess-1',
          branchId: 'br-1',
          agentProfileId: 'codex',
          reason: BranchDisposalReason.pruned,
        );
        final disposeReq = hub.received.lastWhere(
          (e) => e.type == HubMessageType.sessionBranchDispose,
        );
        expect(disposeReq.payload['agentProfileId'], 'codex');
        expect(disposeReq.payload['reason'], BranchDisposalReason.pruned.wireValue);

        // 4. broadcastRemoteBranches
        final broadcasted = await harness.relayService.broadcastRemoteBranches(
          nodeId: 'node-a',
          sessionId: 'sess-1',
          prompt: 'compare approaches',
          targets: const <BranchTargetSpec>[
            BranchTargetSpec(agentProfileId: 'codex', title: 'Codex'),
          ],
          anchorEntryId: 'e-anchor',
          autoLand: true,
          returnPolicy: BranchReturnPolicy.agentDecided,
          maxRounds: 2,
          fanoutDepth: 1,
          directInsertMaxChars: 512,
          attachments: const <ComposerAttachment>[
            ComposerAttachment(
              id: 'att-1',
              displayName: 'spec.md',
              kind: ComposerAttachmentKind.file,
              path: '/tmp/spec.md',
              mimeType: 'text/markdown',
            ),
          ],
        );
        expect(broadcasted, hasLength(1));
        expect(broadcasted.single.branchId, 'br-1');
        expect(broadcasted.single.mergeGroupId, 'mg-1');
        final broadcastReq = hub.received.lastWhere(
          (e) => e.type == HubMessageType.sessionBranchBroadcast,
        );
        expect(broadcastReq.payload['autoLand'], isTrue);
        expect(broadcastReq.payload['maxRounds'], 2);
        expect(broadcastReq.payload['fanoutDepth'], 1);
        expect(broadcastReq.payload['attachments'], hasLength(1));

        // 5. forkRemoteBranch (branch object, branches list fallback, and empty -> null)
        final forkedDirect = await harness.relayService.forkRemoteBranch(
          nodeId: 'node-a',
          sessionId: 'sess-1',
          anchorEntryId: 'e-anchor',
          agentProfileId: 'codex',
          prompt: 'explore',
          title: 'Fork 1',
          bypassPermissions: true,
          configOverrides: const <String, String>{'model': 'gpt-5'},
          fanoutDepth: 2,
        );
        expect(forkedDirect?.branchId, 'br-1');
        final forkedFromList = await harness.relayService.forkRemoteBranch(
          nodeId: 'node-a',
          sessionId: 'sess-1',
          anchorEntryId: 'e-anchor',
          agentProfileId: 'codex',
        );
        expect(forkedFromList?.branchId, 'br-1');
        final forkedEmpty = await harness.relayService.forkRemoteBranch(
          nodeId: 'node-a',
          sessionId: 'sess-1',
          anchorEntryId: 'e-anchor',
          agentProfileId: 'codex',
        );
        expect(forkedEmpty, isNull);

        // 6. landRemoteBranch
        final landOutcome = await harness.relayService.landRemoteBranch(
          nodeId: 'node-a',
          sessionId: 'sess-1',
          branchId: 'br-1',
          summaryText: 'concise summary',
          directInsertMaxChars: 1024,
          disposeUpstream: true,
          switchAdopted: true,
          replaceSummaryEntryId: 'e-prev',
          landedBy: BranchLandedBy.user,
          mergeGroupId: 'mg-land',
          skipSummarization: true,
        );
        expect(landOutcome, isNotNull);
        expect(landOutcome!.summaryEntryId, 'e-sum-1');
        expect(landOutcome.directInserted, isTrue);
        expect(landOutcome.replacedExisting, isTrue);
        expect(landOutcome.mainlineEpoch, 3);
        expect(landOutcome.mergeGroupId, 'mg-land');

        // 7. landRemoteBranchesBatch
        final batchOutcome = await harness.relayService.landRemoteBranchesBatch(
          nodeId: 'node-a',
          sessionId: 'sess-1',
          branchIds: const <String>['br-1', 'br-2'],
          switchAdopted: true,
          summaryTexts: const <String, String>{'br-1': 's1'},
          landedBy: BranchLandedBy.user,
          mergeGroupId: 'mg-batch',
        );
        expect(batchOutcome, isNotNull);
        expect(batchOutcome!.mainlineEpoch, 4);
        expect(batchOutcome.mergeGroupId, 'mg-batch');
        expect(batchOutcome.items, hasLength(2));
        expect(batchOutcome.items[0].mergeGroupId, 'mg-batch');
        expect(batchOutcome.items[0].summarized, isTrue);
        expect(batchOutcome.items[1].mergeGroupId, 'mg-override');
        expect(batchOutcome.items[1].disposalDeferred, isTrue);

        // 8. pruneRemoteBranch
        expect(
          await harness.relayService.pruneRemoteBranch(
            nodeId: 'node-a',
            sessionId: 'sess-1',
            branchId: 'br-1',
          ),
          isTrue,
        );

        // 9. peekRemoteBranch
        final peek = await harness.relayService.peekRemoteBranch(
          nodeId: 'node-a',
          sessionId: 'sess-1',
          branchId: 'br-1',
          sinceEntryId: 'e-anchor',
          includeSiblingSummaries: true,
          readBranchId: 'br-2',
        );
        expect(peek.mainlineEpoch, 3);
        expect(peek.mainlineDelta, hasLength(1));
        expect(peek.mainlineDelta.single.id, 'e-delta');
        expect(peek.siblingSummaries, hasLength(1));
        expect(peek.siblingSummaries.single.branchId, 'br-2');
        expect(peek.peerEntries, hasLength(1));
        expect(peek.peerEntries.single.id, 'e-peer');

        // 10. sendRemoteBranchPrompt
        expect(
          await harness.relayService.sendRemoteBranchPrompt(
            nodeId: 'node-a',
            sessionId: 'sess-1',
            branchId: 'br-1',
            prompt: 'follow up',
            bypassPermissions: true,
          ),
          isTrue,
        );
        final sendReq = hub.received.lastWhere(
          (e) => e.type == HubMessageType.sessionBranchSend,
        );
        expect(sendReq.payload['bypassPermissions'], isTrue);

        // 11. cancelRemoteBranch
        expect(
          await harness.relayService.cancelRemoteBranch(
            nodeId: 'node-a',
            sessionId: 'sess-1',
            branchId: 'br-1',
          ),
          isTrue,
        );

        // 12. updateRemoteBranch
        expect(
          await harness.relayService.updateRemoteBranch(
            nodeId: 'node-a',
            sessionId: 'sess-1',
            branchId: 'br-1',
            title: 'Renamed',
            pinned: true,
            tags: const <String>['keep'],
          ),
          isTrue,
        );
        final updateReq = hub.received.lastWhere(
          (e) => e.type == HubMessageType.sessionBranchUpdate,
        );
        expect(updateReq.payload['title'], 'Renamed');
        expect(updateReq.payload['pinned'], isTrue);
        expect(updateReq.payload['tags'], <String>['keep']);

        // 13. restoreRemoteBranch
        expect(
          await harness.relayService.restoreRemoteBranch(
            nodeId: 'node-a',
            sessionId: 'sess-1',
            branchId: 'br-1',
          ),
          isTrue,
        );
      }, PassthroughHttpOverrides()),
    );

    test(
      'propagates remote Hub error envelopes as HubRelayException',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final hub = await _StubRpcHubServer.start();
        final harness = await _RelayHarness.connectTo(hub);
        addTearDown(() async {
          await harness.dispose();
          await hub.close();
        });

        hub.onWsRpc = (req) => HubEnvelope(
          type: HubMessageType.error,
          nodeId: req.nodeId,
          correlationId: req.id,
          payload: const <String, Object?>{
            'code': 'branch_not_found',
            'message': 'Side branch does not exist.',
          },
        );

        await expectLater(
          () => harness.relayService.pruneRemoteBranch(
            nodeId: 'node-a',
            sessionId: 'sess-1',
            branchId: 'missing',
          ),
          throwsA(
            isA<HubRelayException>()
                .having((e) => e.code, 'code', 'branch_not_found')
                .having(
                  (e) => e.message,
                  'message',
                  'Side branch does not exist.',
                ),
          ),
        );
      }, PassthroughHttpOverrides()),
    );
  });
}
