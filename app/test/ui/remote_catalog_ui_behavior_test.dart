import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/relay/relay_mirror_store.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/preview/image_lightbox_dialog.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';
import 'package:polyglot/ui/shell/context_panel.dart';
import 'package:polyglot_core/polyglot_core.dart' as core;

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

Widget _wrapApp(Widget child) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: buildPolyglotTheme(
    brightness: Brightness.dark,
    accentId: 'supernova',
  ),
  home: Scaffold(body: child),
);

Map<String, Object?> _snapshotPayload({
  required String sessionId,
  required List<Map<String, Object?>> entries,
  int seq = 1,
  bool hasMoreBefore = false,
  Map<String, Object?>? nextBeforeCursor,
  List<String> pendingApprovalIds = const <String>[],
  List<Map<String, Object?>> touchedFiles = const <Map<String, Object?>>[],
}) => <String, Object?>{
  'sessionId': sessionId,
  'seq': seq,
  'totalEntryCount': entries.length,
  'hasMoreBefore': hasMoreBefore,
  'nextBeforeCursor': nextBeforeCursor,
  'pendingApprovalIds': pendingApprovalIds,
  'touchedFiles': touchedFiles,
  'header': <String, Object?>{
    'id': sessionId,
    'nodeId': 'node-demo-1',
    'title': 'Remote UI Session',
    'workspacePath': '/workspace/acme/demo-app',
    'agentId': 'agy',
    'status': 'running',
  },
  'entries': entries,
};

void main() {
  late AgentRegistry registry;

  setUp(() {
    registry = AgentRegistry(
      processRunner: const NoopProcessRunner(executablePrefix: '/fake/bin/'),
      settingsService: SettingsService(
        store: JsonStore(filePath: '/tmp/nonexistent_remote_ui_beh.json'),
      ),
    );
  });

  group('Remote catalog UI on-demand detail, incomplete banners, oversized approval, Review diffs & images', () {
    testWidgets(
      'emits 0 detail/file requests while collapsed, pulls running updates on detailTag change when expanded, stops on collapse, and retries manually after timeout',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final detailCalls = <String>[];
        final assetCalls = <String>[];
        var toolFetchCount = 0;
        var failNextThoughtWithTimeout = true;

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
            final entryId = (target as EntryDetailTarget).entryId;
            detailCalls.add(entryId);
            if (entryId == 'tc-run') {
              toolFetchCount++;
              final text = toolFetchCount == 1
                  ? 'TOOL_BODY_V1'
                  : 'TOOL_BODY_V2_UPDATED';
              final tag = toolFetchCount == 1 ? 'tag-tc-1-collapsed' : 'tag-tc-2';
              return SessionEntryDetailResult(
                sessionId: sessionId,
                target: target,
                detailTag: tag,
                notModified: false,
                resetToStart: false,
                items: <DetailPageItem>[
                  ToolOutputDetailItem(
                    partIndex: 0,
                    partGeneration: 'g-out-$toolFetchCount',
                    replaced: false,
                    origin: ToolOutputOrigin.rawOutput,
                    encoding: DetailTextEncoding.text,
                    data: text,
                    slice: TextByteSlice.fullByteLength(text.length),
                  ),
                ],
                hasMore: false,
                nextCursor: null,
              );
            }
            if (entryId == 'th-1') {
              if (failNextThoughtWithTimeout) {
                failNextThoughtWithTimeout = false;
                throw HubPageTimeoutException(
                  requestId: 'req-th-timeout',
                  sessionId: sessionId,
                  deadline: const Duration(seconds: 15),
                  message: '15s detail timeout',
                );
              }
              const body = 'THOUGHT_RECOVERED_AFTER_MANUAL_RETRY';
              return SessionEntryDetailResult(
                sessionId: sessionId,
                target: target,
                detailTag: 'tag-th-1',
                notModified: false,
                resetToStart: false,
                items: <DetailPageItem>[
                  ThoughtDetailItem(
                    partIndex: 0,
                    partGeneration: 'g-th-1',
                    replaced: false,
                    text: body,
                    slice: TextByteSlice.fullByteLength(body.length),
                  ),
                ],
                hasMore: false,
                nextCursor: null,
              );
            }
            if (entryId == 'sh-1') {
              const out = 'SHELL_DETAIL_STDOUT_42';
              return SessionEntryDetailResult(
                sessionId: sessionId,
                target: target,
                detailTag: 'tag-sh-1',
                notModified: false,
                resetToStart: false,
                items: <DetailPageItem>[
                  ShellStdoutDetailItem(
                    partIndex: 0,
                    partGeneration: 'g-sh-1',
                    replaced: false,
                    data: out,
                    slice: TextByteSlice.fullByteLength(out.length),
                  ),
                ],
                hasMore: false,
                nextCursor: null,
              );
            }
            throw StateError('Unexpected entryId $entryId');
          },
          onFetchEntryAssetBytes: ({
            required nodeId,
            required sessionId,
            required entryId,
            required assetId,
            traceEntryId,
            maxWidth,
            ifNoneMatch,
          }) async {
            assetCalls.add('$entryId/$assetId');
            return HubRemoteFileBytesResult(
              bytes: _kPng1x1,
              mimeType: 'image/png',
            );
          },
          onResubscribe: (_, _, {required trigger}) {},
          onChanged: () {},
        );
        addTearDown(store.dispose);

        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-demo-1',
            payload: _snapshotPayload(
              sessionId: 'sess-ui-1',
              entries: <Map<String, Object?>>[
                <String, Object?>{
                  'type': 'thought',
                  'id': 'th-1',
                  'seq': 0,
                  'timestamp': '2026-12-30T10:00:00Z',
                  'startedAt': '2026-12-30T10:00:00Z',
                  'completedAt': '2026-12-30T10:00:02Z',
                  'durationMs': 2000,
                  'details': const <Map<String, Object?>>[
                    <String, Object?>{
                      'kind': 'thought',
                      'byteSize': 48,
                      'count': 1,
                    },
                  ],
                  'detailTag': 'tag-th-1',
                },
                <String, Object?>{
                  'type': 'tool_call',
                  'id': 'tc-run',
                  'seq': 1,
                  'timestamp': '2026-12-30T10:00:03Z',
                  'toolCallId': 'call-tc-run',
                  'title': 'Run Integration Build',
                  'kind': 'execute',
                  'status': 'in_progress',
                  'durationMs': null,
                  'changedFiles': const <Object?>[],
                  'details': const <Map<String, Object?>>[
                    <String, Object?>{
                      'kind': 'tool_output',
                      'byteSize': 64,
                      'count': 1,
                    },
                  ],
                  'detailTag': 'tag-tc-1',
                },
                <String, Object?>{
                  'type': 'local_shell',
                  'id': 'sh-1',
                  'seq': 2,
                  'timestamp': '2026-12-30T10:00:04Z',
                  'command': 'echo hello-shell',
                  'workingDirectory': '/workspace/acme/demo-app',
                  'exitCode': 0,
                  'isRunning': false,
                  'durationMs': 12,
                  'sharedWithAgent': false,
                  'contextDelivered': false,
                  'details': const <Map<String, Object?>>[
                    <String, Object?>{
                      'kind': 'shell_stdout',
                      'byteSize': 24,
                      'count': 1,
                    },
                  ],
                  'detailTag': 'tag-sh-1',
                },
              ],
            ),
          ),
        );

        final ctrl = store.controllerFor('node-demo-1', 'sess-ui-1');
        final composerCtrl = TextEditingController();
        final composerFocus = FocusNode();
        addTearDown(() {
          composerCtrl.dispose();
          composerFocus.dispose();
        });

        await tester.pumpWidget(
          _wrapApp(
            TranscriptView(
              controller: ctrl,
              composerController: composerCtrl,
              composerFocusNode: composerFocus,
              recentWorkspaces: const <WorkspaceEntry>[],
              onOpenLog: () {},
              onOpenDiffInReview: (_) {},
              onRetryConnect: () {},
            ),
          ),
        );
        await tester.pump();

        // 1. All cards start collapsed -> strictly 0 detail and 0 file requests!
        expect(detailCalls, isEmpty);
        expect(assetCalls, isEmpty);
        expect(find.textContaining('TOOL_BODY_V1'), findsNothing);
        expect(find.textContaining('SHELL_DETAIL_STDOUT_42'), findsNothing);

        // Even when a running detailTag delta arrives while collapsed -> still 0 requests!
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'node-demo-1',
            payload: const <String, Object?>{
              'sessionId': 'sess-ui-1',
              'seq': 2,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'entryId': 'tc-run',
                  'toolCallId': 'call-tc-run',
                  'detailTag': 'tag-tc-1-collapsed',
                },
              ],
            },
          ),
        );
        await tester.pump();
        expect(detailCalls, isEmpty);

        // 2. Tap running ToolCallRow to expand -> fetches V1 body on demand.
        await tester.tap(find.text('Run Integration Build'));
        await tester.pump();
        await tester.pump();
        expect(detailCalls, equals(<String>['tc-run']));
        expect(find.textContaining('TOOL_BODY_V1'), findsOneWidget);

        // 3. Running detailTag delta while expanded -> triggers follow-up fetch & updates UI!
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'node-demo-1',
            payload: const <String, Object?>{
              'sessionId': 'sess-ui-1',
              'seq': 3,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'entryId': 'tc-run',
                  'toolCallId': 'call-tc-run',
                  'detailTag': 'tag-tc-2',
                },
              ],
            },
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(detailCalls, equals(<String>['tc-run', 'tc-run']));
        expect(find.textContaining('TOOL_BODY_V2_UPDATED'), findsOneWidget);

        // 4. Collapse ToolCallRow -> subsequent detailTag delta emits 0 further requests!
        await tester.tap(find.text('Run Integration Build'));
        await tester.pump();
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'node-demo-1',
            payload: const <String, Object?>{
              'sessionId': 'sess-ui-1',
              'seq': 4,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'entryId': 'tc-run',
                  'toolCallId': 'call-tc-run',
                  'detailTag': 'tag-tc-3',
                },
              ],
            },
          ),
        );
        await tester.pump();
        expect(detailCalls, equals(<String>['tc-run', 'tc-run']));

        // 5. Expand ThoughtRow -> first attempt times out (0 auto-retries); clicking Retry recovers!
        await tester.tap(find.textContaining('Thought'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(detailCalls, equals(<String>['tc-run', 'tc-run', 'th-1']));
        final retryBtn = find.byKey(const ValueKey<String>('remote-detail-retry-th-1'));
        expect(retryBtn, findsOneWidget);
        expect(find.textContaining('THOUGHT_RECOVERED_AFTER_MANUAL_RETRY'), findsNothing);

        await tester.tap(retryBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(detailCalls, equals(<String>['tc-run', 'tc-run', 'th-1', 'th-1']));
        expect(find.textContaining('THOUGHT_RECOVERED_AFTER_MANUAL_RETRY'), findsOneWidget);

        // 6. Expand LocalShellCard -> loads stdout on demand.
        await tester.tap(
          find.byKey(const ValueKey<String>('local-shell-toggle-sh-1')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(detailCalls.last, 'sh-1');
        expect(find.textContaining('SHELL_DETAIL_STDOUT_42'), findsOneWidget);
      },
    );

    testWidgets(
      'explicitly renders incomplete banners on prose byte-range gap, missing cursor, and detail slice gap (never silently concatenates)',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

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
            // Return detail with hasMore=true and nextCursor=null -> missing cursor fault!
            return SessionEntryDetailResult(
              sessionId: sessionId,
              target: target,
              detailTag: 'tag-gap',
              notModified: false,
              resetToStart: false,
              items: const <DetailPageItem>[
                ToolOutputDetailItem(
                  partIndex: 0,
                  partGeneration: 'g-gap',
                  replaced: false,
                  origin: ToolOutputOrigin.rawOutput,
                  encoding: DetailTextEncoding.text,
                  data: 'TAIL_SLICE_WITH_GAP',
                  slice: TextByteSlice(
                    offsetBytes: 100,
                    lengthBytes: 19,
                    totalBytes: 200,
                    isComplete: false,
                  ),
                ),
              ],
              hasMore: true,
              nextCursor: null,
            );
          },
          onResubscribe: (_, _, {required trigger}) {},
          onChanged: () {},
        );
        addTearDown(store.dispose);

        // Snapshot contains an assistant message with a leading byte gap
        // (offsetBytes=50 out of 100) and hasMoreBefore=false -> incomplete!
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-demo-1',
            payload: _snapshotPayload(
              sessionId: 'sess-incomplete',
              hasMoreBefore: false,
              nextBeforeCursor: null,
              entries: <Map<String, Object?>>[
                <String, Object?>{
                  'type': 'assistant_message',
                  'id': 'a-gap',
                  'seq': 0,
                  'timestamp': '2026-12-30T10:00:00Z',
                  'text': 'PARTIAL_PROSE_ONLY',
                  'textSlice': const <String, Object?>{
                    'offsetBytes': 50,
                    'lengthBytes': 18,
                    'totalBytes': 100,
                    'isComplete': false,
                  },
                  'isStreaming': false,
                },
                <String, Object?>{
                  'type': 'tool_call',
                  'id': 'tc-gap',
                  'seq': 1,
                  'timestamp': '2026-12-30T10:00:01Z',
                  'toolCallId': 'call-gap',
                  'title': 'Gapped Tool Output',
                  'kind': 'execute',
                  'status': 'completed',
                  'durationMs': 50,
                  'changedFiles': const <Object?>[],
                  'details': const <Map<String, Object?>>[
                    <String, Object?>{
                      'kind': 'tool_output',
                      'byteSize': 200,
                      'count': 1,
                    },
                  ],
                  'detailTag': 'tag-gap',
                },
              ],
            ),
          ),
        );

        final ctrl = store.controllerFor('node-demo-1', 'sess-incomplete');
        final composerCtrl = TextEditingController();
        final composerFocus = FocusNode();
        addTearDown(() {
          composerCtrl.dispose();
          composerFocus.dispose();
        });

        await tester.pumpWidget(
          _wrapApp(
            TranscriptView(
              controller: ctrl,
              composerController: composerCtrl,
              composerFocusNode: composerFocus,
              recentWorkspaces: const <WorkspaceEntry>[],
              onOpenLog: () {},
              onOpenDiffInReview: (_) {},
              onRetryConnect: () {},
            ),
          ),
        );
        await tester.pump();

        // Prose gap banner is explicitly visible.
        expect(
          find.byKey(const ValueKey<String>('remote-incomplete-a-gap')),
          findsOneWidget,
        );

        // Expand gapped tool -> missing cursor / byte-range gap banner is visible.
        await tester.tap(find.text('Gapped Tool Output'));
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('remote-incomplete-tc-gap')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'keeps oversized approval Approve/Reject immediately usable, supports Load more, renders Review diffs on demand, and loads expanded tool images on demand into lightbox',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final decisions = <({String approvalId, HubApprovalOutcome outcome})>[];
        final approvalDetailPagesRequested = <DetailPageCursor?>[];
        final assetFetches = <String>[];
        var diffsReadCalls = 0;
        List<LightboxImageItem>? openedLightboxItems;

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
          onDecideApproval: ({
            required approvalId,
            required outcome,
            nodeId,
            sessionId,
          }) {
            decisions.add((approvalId: approvalId, outcome: outcome));
          },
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
            if (target is ApprovalDetailTarget) {
              approvalDetailPagesRequested.add(cursor);
              return SessionEntryDetailResult(
                sessionId: sessionId,
                target: target,
                detailTag: 'appr-tag-1',
                notModified: false,
                resetToStart: false,
                items: const <DetailPageItem>[
                  DiffDetailItem(
                    partIndex: 0,
                    partGeneration: 'g-appr-diff',
                    replaced: false,
                    path: 'lib/app.dart',
                    isDeleted: false,
                    addedLines: 5,
                    removedLines: 1,
                    oldText: null,
                    newText: 'PAGE_2_CONTINUATION\n',
                    slice: DiffTextSlice(
                      section: DiffTextSection.newSection,
                      offsetBytes: 12,
                      lengthBytes: 20,
                      totalOldBytes: 4,
                      totalNewBytes: 32,
                      isComplete: true,
                    ),
                  ),
                ],
                hasMore: false,
                nextCursor: null,
              );
            }
            // Tool image detail
            return SessionEntryDetailResult(
              sessionId: sessionId,
              target: target,
              detailTag: 'tag-img-1',
              notModified: false,
              resetToStart: false,
              items: const <DetailPageItem>[
                ImageDetailItem(
                  partIndex: 0,
                  partGeneration: 'g-img-1',
                  replaced: false,
                  assetId: 'asset-0',
                  mimeType: 'image/png',
                  byteSize: 67,
                  source: EntryAssetSource(
                    sessionId: 'sess-full',
                    entryId: 'tc-img',
                    traceEntryId: null,
                    assetId: 'asset-0',
                  ),
                ),
              ],
              hasMore: false,
              nextCursor: null,
            );
          },
          onFetchSessionDiffs: ({
            required nodeId,
            required sessionId,
            includeContent = true,
            maxCharsPerDiff,
          }) async {
            diffsReadCalls++;
            return const SessionDiffsResult(
              sessionId: 'sess-full',
              sessionTitle: 'Remote UI Session',
              workspacePath: '/workspace/acme/demo-app',
              diffCount: 1,
              diffs: <core.SessionDiffEntry>[
                core.SessionDiffEntry(
                  id: 'diff-1',
                  toolCallId: 'call-diff-1',
                  path: 'lib/review_target.dart',
                  displayPath: 'lib/review_target.dart',
                  status: 'modified',
                  addedLines: 12,
                  removedLines: 3,
                  oldText: 'old line\n',
                  newText: 'new line\n',
                  truncated: false,
                ),
              ],
            );
          },
          onFetchEntryAssetBytes: ({
            required nodeId,
            required sessionId,
            required entryId,
            required assetId,
            traceEntryId,
            maxWidth,
            ifNoneMatch,
          }) async {
            assetFetches.add('$entryId/$assetId');
            return HubRemoteFileBytesResult(
              bytes: _kPng1x1,
              mimeType: 'image/png',
            );
          },
          onResubscribe: (_, _, {required trigger}) {},
          onChanged: () {},
        );
        addTearDown(store.dispose);

        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-demo-1',
            payload: _snapshotPayload(
              sessionId: 'sess-full',
              pendingApprovalIds: const <String>['appr-big-1'],
              touchedFiles: const <Map<String, Object?>>[
                <String, Object?>{
                  'path': 'lib/review_target.dart',
                  'addedLines': 12,
                  'removedLines': 3,
                  'isDeleted': false,
                },
              ],
              entries: <Map<String, Object?>>[
                <String, Object?>{
                  'type': 'tool_call',
                  'id': 'tc-img',
                  'seq': 0,
                  'timestamp': '2026-12-30T10:00:00Z',
                  'toolCallId': 'call-img',
                  'title': 'Render Preview Chart',
                  'kind': 'other',
                  'status': 'completed',
                  'durationMs': 120,
                  'changedFiles': const <Object?>[],
                  'details': const <Map<String, Object?>>[
                    <String, Object?>{
                      'kind': 'image',
                      'byteSize': 67,
                      'count': 1,
                    },
                  ],
                  'detailTag': 'tag-img-1',
                },
              ],
            ),
          ),
        );

        // Deliver oversized paginated permission approval (hasMoreDetail=true).
        store.handleApprovalRequested(
          HubEnvelope(
            type: HubMessageType.approvalRequested,
            nodeId: 'node-demo-1',
            payload: const <String, Object?>{
              'approvalId': 'appr-big-1',
              'nodeId': 'node-demo-1',
              'sessionId': 'sess-full',
              'kind': 'permission',
              'receivedAt': '2026-12-30T10:00:02Z',
              'permission': <String, Object?>{
                'toolCallId': 'call-big-1',
                'title': 'Apply massive refactor',
                'toolName': 'edit_file',
                'kind': 'edit',
                'options': <Map<String, Object?>>[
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
                'changedFiles': <Map<String, Object?>>[
                  <String, Object?>{
                    'path': 'lib/app.dart',
                    'addedLines': 5,
                    'removedLines': 1,
                    'isDeleted': false,
                  },
                ],
                'details': <Map<String, Object?>>[
                  <String, Object?>{
                    'kind': 'diff',
                    'byteSize': 36,
                    'count': 1,
                  },
                ],
                'inlineDetail': <Map<String, Object?>>[
                  <String, Object?>{
                    'kind': 'diff',
                    'partIndex': 0,
                    'partGeneration': 'g-appr-diff',
                    'replaced': false,
                    'path': 'lib/app.dart',
                    'isDeleted': false,
                    'addedLines': 5,
                    'removedLines': 1,
                    'oldText': 'old\n',
                    'newText': 'PAGE_1_DIFF\n',
                    'slice': <String, Object?>{
                      'section': 'new',
                      'offsetBytes': 0,
                      'lengthBytes': 12,
                      'totalOldBytes': 4,
                      'totalNewBytes': 32,
                      'isComplete': false,
                    },
                  },
                ],
                'hasMoreDetail': true,
                'nextDetailCursor': <String, Object?>{
                  'partIndex': 0,
                  'partGeneration': 'g-appr-diff',
                  'byteOffset': 12,
                },
                'totalDetailBytes': 36,
              },
            },
          ),
        );

        final ctrl = store.controllerFor('node-demo-1', 'sess-full');
        final composerCtrl = TextEditingController();
        final composerFocus = FocusNode();
        addTearDown(() {
          composerCtrl.dispose();
          composerFocus.dispose();
        });

        await tester.pumpWidget(
          _wrapApp(
            Row(
              children: [
                Expanded(
                  child: TranscriptView(
                    controller: ctrl,
                    composerController: composerCtrl,
                    composerFocusNode: composerFocus,
                    recentWorkspaces: const <WorkspaceEntry>[],
                    onOpenLog: () {},
                    onOpenDiffInReview: (_) {},
                    onRetryConnect: () {},
                    onOpenImageLightbox: (items, {initialIndex = 0}) {
                      openedLightboxItems = items;
                    },
                  ),
                ),
                ContextPanel(
                  isOpen: true,
                  activeTab: ContextPanelTab.review,
                  onSelectTab: (_) {},
                  logBuffer: LogBuffer(),
                  activeSession: ctrl,
                ),
              ],
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        // 1. Oversized approval Approve/Reject buttons are IMMEDIATELY usable before loading more!
        expect(
          find.byKey(const ValueKey<String>('remote-approval-load-more-appr-big-1')),
          findsOneWidget,
        );
        expect(find.text('Allow once'), findsOneWidget);
        expect(find.text('Reject'), findsOneWidget);
        expect(approvalDetailPagesRequested, isEmpty);
        await tester.tap(find.text('Allow once'));
        await tester.pump();
        expect(decisions, hasLength(1));
        expect(decisions.single.approvalId, 'appr-big-1');
        expect(decisions.single.outcome.kind, 'permission_selected');
        expect(decisions.single.outcome.optionId, 'allow_once');

        // Load more fetches page 2 cleanly with the cursor.
        await tester.tap(
          find.byKey(const ValueKey<String>('remote-approval-load-more-appr-big-1')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(approvalDetailPagesRequested, hasLength(1));
        expect(approvalDetailPagesRequested.single?.byteOffset, 12);

        // 2. Review tab fetched session.diffs.read on demand and renders the file diff!
        expect(diffsReadCalls, greaterThanOrEqualTo(1));
        expect(find.textContaining('review_target.dart'), findsAtLeastNWidgets(1));

        // 3. Tool image had 0 asset fetches while collapsed -> expand fetches image & tap opens lightbox!
        expect(assetFetches, isEmpty);
        await tester.tap(find.text('Render Preview Chart'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(assetFetches, equals(<String>['tc-img/asset-0']));
        final imgTile = find.byKey(const ValueKey<String>('remote-image-asset-asset-0'));
        expect(imgTile, findsOneWidget);
        await tester.tap(imgTile);
        await tester.pump();
        expect(openedLightboxItems, isNotNull);
        expect(openedLightboxItems!.single.bytes, equals(_kPng1x1));
      },
    );
  });
}
