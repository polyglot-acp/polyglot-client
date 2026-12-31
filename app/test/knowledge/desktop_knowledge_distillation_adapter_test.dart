import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/knowledge/knowledge_distillation_service.dart';
import 'package:polyglot/knowledge/knowledge_service.dart';
import 'package:polyglot/knowledge/knowledge_sqlite_store.dart';
import 'package:polyglot/services/acpd_engine_bridge.dart';
import 'package:polyglot/services/desktop_knowledge_distillation_adapter.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../helpers/test_fakes.dart';

void main() {
  group('DesktopKnowledgeDistillationAdapter', () {
    late StreamController<Map<String, Object?>> engineEvents;
    late List<Map<String, Object?>> sentEnvelopes;
    late AcpdEngineBridge bridge;
    late PolyglotDatabase db;
    late AgentStateEventBus eventBus;
    late SessionManager sessionManager;
    late KnowledgeService knowledgeService;
    late DesktopKnowledgeDistillationAdapter adapter;
    late KnowledgeDistillationService distillationService;
    late Directory tempScratchRoot;

    void emitEngine(Map<String, Object?> env) {
      engineEvents.add(<String, Object?>{
        'version': kHubProtocolVersion,
        'id': env['id'] ?? generateHubMessageId(),
        'timestamp': DateTime.now().toUtc().toIso8601String(),
        ...env,
      });
    }

    late void Function(Map<String, Object?> envelope) onOutgoingEnvelope;

    setUp(() {
      engineEvents = StreamController<Map<String, Object?>>.broadcast();
      sentEnvelopes = <Map<String, Object?>>[];
      onOutgoingEnvelope = (env) {
        final type = env['type'] as String? ?? '';
        final id = env['id'] as String? ?? '';
        emitEngine(<String, Object?>{
          'type': HubMessageType.ack,
          'correlationId': id,
          'payload': <String, Object?>{'ok': true, 'detail': type},
        });
      };

      bridge = AcpdEngineBridge.custom(
        events: engineEvents.stream,
        sendEnvelope: (env) {
          sentEnvelopes.add(env);
          scheduleMicrotask(() => onOutgoingEnvelope(env));
          return true;
        },
      );
      db = PolyglotDatabase.inMemory();
      eventBus = AgentStateEventBus();
      sessionManager = SessionManager(
        processRunner: const NoopProcessRunner(),
        eventBus: eventBus,
        database: db,
        acpdEngineBridge: bridge,
      );
      knowledgeService = KnowledgeService(
        store: KnowledgeSqliteStore.inMemory(authorityNodeId: 'desktop-test'),
        ownsStore: true,
        clock: () => 1766800000000,
      );
      tempScratchRoot = Directory.systemTemp.createTempSync(
        'polyglot_distill_test_',
      );
      adapter = DesktopKnowledgeDistillationAdapter(
        acpdEngineBridge: bridge,
        getSessionManager: () => sessionManager,
        database: db,
        scratchWorkspacePath: '${tempScratchRoot.path}/scratch_workspace',
      );
      distillationService = KnowledgeDistillationService(
        knowledgeService: knowledgeService,
        forkPort: adapter,
        fallbackPort: adapter,
        transcriptExcerptLoader: adapter.loadBoundedTranscriptExcerpt,
      );
      knowledgeService.attachDistillationService(distillationService);
    });

    tearDown(() async {
      knowledgeService.dispose();
      await sessionManager.closeAll();
      sessionManager.dispose();
      await eventBus.dispose();
      bridge.dispose();
      await engineEvents.close();
      db.close();
      if (tempScratchRoot.existsSync()) {
        tempScratchRoot.deleteSync(recursive: true);
      }
    });

    test(
      'Path A: forks live hydrated Rust session, distills cards, and guarantees pruneBranch disposal',
      () async {
        final cannedJson = jsonEncode(<String, Object?>{
          'cards': <Object?>[
            <String, Object?>{
              'title': 'SQLite WAL Checkpoint Strategy',
              'summary': 'Use PASSIVE checkpoints on idle windows to avoid write lock stalls.',
              'entities': <String>['SQLITE_BUSY', 'PRAGMA wal_checkpoint'],
              'topicTags': <String>['sqlite', 'performance'],
              'cardKind': 'atomic',
            },
          ],
        });

        onOutgoingEnvelope = (env) {
          final type = env['type'] as String? ?? '';
          final id = env['id'] as String? ?? '';
          final payload = (env['payload'] as Map<Object?, Object?>?)
                  ?.cast<String, Object?>() ??
              const <String, Object?>{};
          switch (type) {
            case 'session.hydrate':
            case HubMessageType.sessionCreate:
              emitEngine(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': <String, Object?>{
                  'detail': 'ok',
                  'sessionId': payload['sessionId'],
                },
              });
            case HubMessageType.sessionBranchFork:
              emitEngine(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': <String, Object?>{
                  'branch': <String, Object?>{
                    'branchId': 'br-curation-1',
                    'anchorEntryId': payload['anchorEntryId'],
                    'agentProfileId': payload['agentProfileId'],
                    'status': 'active',
                    'turnStatus': 'idle',
                  },
                },
              });
            case HubMessageType.sessionBranchSend:
              final sid = payload['sessionId'] as String;
              final bid = payload['branchId'] as String;
              emitEngine(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': const <String, Object?>{'detail': 'accepted'},
              });
              scheduleMicrotask(() {
                emitEngine(<String, Object?>{
                  'type': HubMessageType.sessionDelta,
                  'payload': <String, Object?>{
                    'sessionId': sid,
                    'seq': 10,
                    'ops': <Object?>[
                      <String, Object?>{
                        'op': 'side_branches_replace',
                        'sideBranches': <Object?>[
                          <String, Object?>{
                            'branchId': bid,
                            'status': 'active',
                            'turnStatus': 'running',
                          },
                        ],
                      },
                      <String, Object?>{
                        'op': 'entry_append',
                        'entry': <String, Object?>{
                          'id': 'br-msg-1',
                          'type': 'assistant_message',
                          'branchId': bid,
                          'text': '```json\n',
                          'isStreaming': true,
                        },
                      },
                      <String, Object?>{
                        'op': 'text_append',
                        'entryId': 'br-msg-1',
                        'delta': '$cannedJson\n```',
                      },
                      <String, Object?>{
                        'op': 'side_branches_replace',
                        'sideBranches': <Object?>[
                          <String, Object?>{
                            'branchId': bid,
                            'status': 'active',
                            'turnStatus': 'idle',
                          },
                        ],
                      },
                    ],
                  },
                });
              });
            default:
              emitEngine(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': <String, Object?>{'detail': type},
              });
          }
        };

        // Seed a live locally connected session via SQLite restore + Rust hydration.
        final now = DateTime.utc(2026, 12, 31, 12, 0, 0);
        db.saveSession(
          SessionSnapshot(
            id: 'sess-warm-1',
            agentProfileId: AgentPresets.agy().id,
            workspacePath: '/scratch_workspace',
            title: 'SQLite Tuning',
            entries: <TranscriptEntry>[
              UserPromptEntry(
                id: 'entry-u-1',
                timestamp: now,
                text: 'How do we prevent SQLITE_BUSY during WAL checkpoints?',
              ),
            ],
            entriesLoaded: true,
            persistedEntryCount: 1,
            totalEntryCount: 1,
            createdAt: now,
            updatedAt: now,
          ),
        );
        sessionManager.restoreFromDatabase(lazyLoadEntries: false);
        final controller = sessionManager.sessionById('sess-warm-1')!;
        await controller.ensureRustEngineHydrated();
        expect(controller.isConnectedLocally, isTrue);

        final outcome = await knowledgeService.distillSession(
          const DistillationRequest(
            sessionId: 'sess-warm-1',
            actor: CurationActor.user,
          ),
        );

        expect(outcome.ok, isTrue);
        expect(outcome.pathUsed, DistillationPath.nativeFork);
        expect(outcome.forkDisposed, isTrue);
        expect(outcome.committedCards, hasLength(1));
        expect(
          outcome.committedCards.single.title,
          'SQLite WAL Checkpoint Strategy',
        );
        expect(
          outcome.committedCards.single.entities,
          containsAll(<String>['SQLITE_BUSY', 'PRAGMA wal_checkpoint']),
        );

        // Verify pruneBranch was called with reason='pruned'.
        final pruneEnvelopes = sentEnvelopes
            .where((e) => e['type'] == HubMessageType.sessionBranchPrune)
            .toList();
        expect(pruneEnvelopes, hasLength(1));
        final prunePayload =
            (pruneEnvelopes.single['payload']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(prunePayload['sessionId'], 'sess-warm-1');
        expect(prunePayload['branchId'], 'br-curation-1');
        expect(prunePayload['reason'], BranchDisposalReason.pruned.wireValue);
      },
    );

    test(
      'Path B: cold session stays unhydrated in controller RAM, cold-reads SQLite excerpt, and tears down ephemeral session',
      () async {
        final now = DateTime.utc(2026, 12, 31, 13, 0, 0);
        // Persist a cold session directly in SQLite.
        db.saveSession(
          SessionSnapshot(
            id: 'sess-cold-1',
            agentProfileId: AgentPresets.agy().id,
            workspacePath: '/scratch_workspace',
            title: 'Fan A Setup',
            entries: <TranscriptEntry>[
              UserPromptEntry(
                id: 'cold-u-1',
                timestamp: now,
                text: 'Bought an 87.7g Fan A blade with D09C forehand.',
              ),
              AssistantMessageEntry(
                id: 'cold-a-1',
                timestamp: now.add(const Duration(seconds: 2)),
                text: 'Great weight! Clean D09C with Butterfly 75810 foam.',
                isStreaming: false,
              ),
            ],
            entriesLoaded: true,
            persistedEntryCount: 2,
            totalEntryCount: 2,
            createdAt: now,
            updatedAt: now,
          ),
        );
        db.releaseSessionTrack('sess-cold-1');
        expect(db.hasPersistedTrack('sess-cold-1'), isFalse);

        // Restore via production ADR 0015 lazy-load path so controller stays cold.
        sessionManager.restoreFromDatabase(lazyLoadEntries: true);
        final coldController = sessionManager.sessionById('sess-cold-1')!;
        expect(coldController.isConnectedLocally, isFalse);
        expect(coldController.state.entriesLoaded, isFalse);

        String? capturedPrompt;
        String? createdEphemeralId;
        final cannedJson = jsonEncode(<String, Object?>{
          'cards': <Object?>[
            <String, Object?>{
              'title': 'Fan A Racket Care',
              'summary': '87.7g Fan A paired with D09C; clean with Butterfly 75810.',
              'entities': <String>['Fan A', '87.7g', 'D09C', '75810'],
              'topicTags': <String>['table-tennis'],
              'cardKind': 'atomic',
            },
          ],
        });

        onOutgoingEnvelope = (env) {
          final type = env['type'] as String? ?? '';
          final id = env['id'] as String? ?? '';
          final payload = (env['payload'] as Map<Object?, Object?>?)
                  ?.cast<String, Object?>() ??
              const <String, Object?>{};
          switch (type) {
            case HubMessageType.sessionCreate:
              createdEphemeralId = payload['sessionId'] as String?;
              emitEngine(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': <String, Object?>{
                  'detail': 'session_created',
                  'sessionId': createdEphemeralId,
                },
              });
            case HubMessageType.promptSend:
              final sid = payload['sessionId'] as String;
              capturedPrompt = payload['prompt'] as String?;
              emitEngine(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': const <String, Object?>{'detail': 'accepted'},
              });
              scheduleMicrotask(() {
                emitEngine(<String, Object?>{
                  'type': HubMessageType.sessionDelta,
                  'payload': <String, Object?>{
                    'sessionId': sid,
                    'seq': 1,
                    'ops': <Object?>[
                      <String, Object?>{
                        'op': 'status_update',
                        'status': 'running',
                      },
                      <String, Object?>{
                        'op': 'entry_append',
                        'entry': <String, Object?>{
                          'id': 'eph-a-1',
                          'type': 'assistant_message',
                          'text': cannedJson,
                          'isStreaming': false,
                        },
                      },
                      <String, Object?>{
                        'op': 'status_update',
                        'status': 'idle',
                      },
                    ],
                  },
                });
              });
            default:
              emitEngine(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': <String, Object?>{'detail': type},
              });
          }
        };

        // Call distillSession WITHOUT passing transcriptExcerpt — adapter must
        // cold-read SQLite automatically!
        final outcome = await knowledgeService.distillSession(
          const DistillationRequest(
            sessionId: 'sess-cold-1',
            actor: CurationActor.user,
          ),
        );

        expect(outcome.ok, isTrue);
        expect(outcome.pathUsed, DistillationPath.boundedExcerptFallback);
        expect(outcome.committedCards, hasLength(1));
        expect(outcome.committedCards.single.title, 'Fan A Racket Care');

        // Prompt contained cold-read transcript excerpt.
        expect(capturedPrompt, contains('87.7g Fan A blade'));
        expect(capturedPrompt, contains('Butterfly 75810'));

        // ADR 0015 invariant: cold controller remained unhydrated and DB track stayed released!
        expect(coldController.state.entriesLoaded, isFalse);
        expect(db.hasPersistedTrack('sess-cold-1'), isFalse);

        // Guaranteed ephemeral session teardown (`disconnect(evict: true)` + `delete`).
        expect(createdEphemeralId, isNotNull);
        expect(
          sentEnvelopes.any(
            (e) =>
                e['type'] == 'session.disconnect' &&
                (e['payload'] as Map)['sessionId'] == createdEphemeralId &&
                (e['payload'] as Map)['evict'] == true,
          ),
          isTrue,
        );
        expect(
          sentEnvelopes.any(
            (e) =>
                e['type'] == 'session.delete' &&
                (e['payload'] as Map)['sessionId'] == createdEphemeralId,
          ),
          isTrue,
        );
      },
    );

    test(
      'Path A branch error disposes fork cleanly and falls back to Path B bounded excerpt',
      () async {
        final now = DateTime.utc(2026, 12, 31, 14, 0, 0);
        db.saveSession(
          SessionSnapshot(
            id: 'sess-degrade-1',
            agentProfileId: AgentPresets.agy().id,
            workspacePath: '/scratch_workspace',
            title: 'Degrade Test',
            entries: <TranscriptEntry>[
              UserPromptEntry(
                id: 'deg-u-1',
                timestamp: now,
                text: 'Decided to keep polyglot_knowledge.db decoupled from polyglot.db.',
              ),
            ],
            entriesLoaded: true,
            persistedEntryCount: 1,
            totalEntryCount: 1,
            createdAt: now,
            updatedAt: now,
          ),
        );
        sessionManager.restoreFromDatabase(lazyLoadEntries: false);
        final controller = sessionManager.sessionById('sess-degrade-1')!;
        await controller.ensureRustEngineHydrated();

        final fallbackJson = jsonEncode(<String, Object?>{
          'cards': <Object?>[
            <String, Object?>{
              'title': 'Decoupled Knowledge DB',
              'summary': 'Keep polyglot_knowledge.db separate from polyglot.db.',
              'entities': <String>['polyglot_knowledge.db', 'polyglot.db'],
              'topicTags': <String>['architecture'],
              'cardKind': 'atomic',
            },
          ],
        });

        onOutgoingEnvelope = (env) {
          final type = env['type'] as String? ?? '';
          final id = env['id'] as String? ?? '';
          final payload = (env['payload'] as Map<Object?, Object?>?)
                  ?.cast<String, Object?>() ??
              const <String, Object?>{};
          switch (type) {
            case HubMessageType.sessionBranchFork:
              emitEngine(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': <String, Object?>{
                  'branch': <String, Object?>{
                    'branchId': 'br-err-1',
                    'status': 'active',
                    'turnStatus': 'idle',
                  },
                },
              });
            case HubMessageType.sessionBranchSend:
              final sid = payload['sessionId'] as String;
              final bid = payload['branchId'] as String;
              emitEngine(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': const <String, Object?>{'detail': 'accepted'},
              });
              scheduleMicrotask(() {
                emitEngine(<String, Object?>{
                  'type': HubMessageType.sessionDelta,
                  'payload': <String, Object?>{
                    'sessionId': sid,
                    'seq': 11,
                    'ops': <Object?>[
                      <String, Object?>{
                        'op': 'side_branches_replace',
                        'sideBranches': <Object?>[
                          <String, Object?>{
                            'branchId': bid,
                            'status': 'active',
                            'turnStatus': 'error',
                          },
                        ],
                      },
                    ],
                  },
                });
              });
            case HubMessageType.promptSend:
              final sid = payload['sessionId'] as String;
              emitEngine(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': const <String, Object?>{'detail': 'accepted'},
              });
              scheduleMicrotask(() {
                emitEngine(<String, Object?>{
                  'type': HubMessageType.sessionDelta,
                  'payload': <String, Object?>{
                    'sessionId': sid,
                    'seq': 1,
                    'ops': <Object?>[
                      <String, Object?>{
                        'op': 'entry_append',
                        'entry': <String, Object?>{
                          'id': 'fb-a-1',
                          'type': 'assistant_message',
                          'text': fallbackJson,
                          'isStreaming': false,
                        },
                      },
                      <String, Object?>{
                        'op': 'status_update',
                        'status': 'idle',
                      },
                    ],
                  },
                });
              });
            default:
              emitEngine(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': <String, Object?>{'detail': type},
              });
          }
        };

        final outcome = await knowledgeService.distillSession(
          const DistillationRequest(
            sessionId: 'sess-degrade-1',
            actor: CurationActor.user,
          ),
        );

        expect(outcome.ok, isTrue);
        expect(outcome.pathUsed, DistillationPath.boundedExcerptFallback);
        expect(outcome.forkDisposed, isTrue);
        expect(outcome.committedCards.single.title, 'Decoupled Knowledge DB');
        expect(
          sentEnvelopes.any(
            (e) =>
                e['type'] == HubMessageType.sessionBranchPrune &&
                (e['payload'] as Map)['branchId'] == 'br-err-1',
          ),
          isTrue,
        );
      },
    );

    test(
      'Path B: coalesced ops process trailing text_append before finish and needsPermission fails fast with teardown',
      () async {
        final now = DateTime.utc(2026, 12, 31, 15, 0, 0);
        db.saveSession(
          SessionSnapshot(
            id: 'sess-coalesced-1',
            agentProfileId: AgentPresets.agy().id,
            workspacePath: tempScratchRoot.path,
            title: 'Coalesced Batch',
            entries: <TranscriptEntry>[
              UserPromptEntry(
                id: 'co-u-1',
                timestamp: now,
                text: 'Remember to batch delta ops before completing.',
              ),
            ],
            entriesLoaded: true,
            persistedEntryCount: 1,
            totalEntryCount: 1,
            createdAt: now,
            updatedAt: now,
          ),
        );
        sessionManager.restoreFromDatabase(lazyLoadEntries: true);

        final part1 = '{"cards":[{"title":"Batch Order","summary":"';
        final part2 = 'Process all ops in delta batch.","topicTags":["sync"]}]}';
        var failWithPermission = false;
        String? lastEphemeralId;

        onOutgoingEnvelope = (env) {
          final type = env['type'] as String? ?? '';
          final id = env['id'] as String? ?? '';
          final payload = (env['payload'] as Map<Object?, Object?>?)
                  ?.cast<String, Object?>() ??
              const <String, Object?>{};
          switch (type) {
            case HubMessageType.sessionCreate:
              lastEphemeralId = payload['sessionId'] as String?;
              emitEngine(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': <String, Object?>{
                  'detail': 'session_created',
                  'sessionId': lastEphemeralId,
                },
              });
            case HubMessageType.promptSend:
              final sid = payload['sessionId'] as String;
              emitEngine(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': const <String, Object?>{'detail': 'accepted'},
              });
              scheduleMicrotask(() {
                if (failWithPermission) {
                  emitEngine(<String, Object?>{
                    'type': HubMessageType.sessionDelta,
                    'payload': <String, Object?>{
                      'sessionId': sid,
                      'seq': 1,
                      'ops': <Object?>[
                        <String, Object?>{
                          'op': 'status_update',
                          'status': 'needsPermission',
                        },
                      ],
                    },
                  });
                } else {
                  // Intentionally emit status_update('idle') BEFORE trailing text_append
                  // in the same delta batch to verify batch-complete deferral.
                  emitEngine(<String, Object?>{
                    'type': HubMessageType.sessionDelta,
                    'payload': <String, Object?>{
                      'sessionId': sid,
                      'seq': 1,
                      'ops': <Object?>[
                        <String, Object?>{
                          'op': 'entry_append',
                          'entry': <String, Object?>{
                            'id': 'co-a-1',
                            'type': 'assistant_message',
                            'text': part1,
                            'isStreaming': true,
                          },
                        },
                        <String, Object?>{
                          'op': 'status_update',
                          'status': 'idle',
                        },
                        <String, Object?>{
                          'op': 'text_append',
                          'entryId': 'co-a-1',
                          'delta': part2,
                        },
                      ],
                    },
                  });
                }
              });
            default:
              emitEngine(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': <String, Object?>{'detail': type},
              });
          }
        };

        // 1. Coalesced delta batch succeeds and creates missing scratch dir automatically.
        final okRes = await knowledgeService.distillSession(
          const DistillationRequest(
            sessionId: 'sess-coalesced-1',
            actor: CurationActor.user,
          ),
        );
        expect(okRes.ok, isTrue);
        expect(okRes.committedCards.single.title, 'Batch Order');
        expect(
          Directory('${tempScratchRoot.path}/scratch_workspace').existsSync(),
          isTrue,
        );

        // 2. needsPermission fails fast and tears down ephemeral session immediately.
        failWithPermission = true;
        sentEnvelopes.clear();
        final permRes = await knowledgeService.distillSession(
          const DistillationRequest(
            sessionId: 'sess-coalesced-1',
            actor: CurationActor.user,
          ),
        );
        expect(permRes.ok, isFalse);
        expect(
          permRes.conflictCode,
          KnowledgeConflictCode.distillationFailed.wireName,
        );
        expect(
          sentEnvelopes.any(
            (e) =>
                e['type'] == 'session.delete' &&
                (e['payload'] as Map)['sessionId'] == lastEphemeralId,
          ),
          isTrue,
        );
      },
    );

    test(
      'ADR 0019 promptHostTurn cleans up queued TOCTOU race without cancelling user turn, and cancels own turn on needsPermission',
      () async {
        const meta = HostTurnMeta(
          origin: TurnOrigin.host,
          presentation: TurnPresentation.pill,
          touchActivityTimestamp: false,
          hostTurnId: 'ht_guard_race_1',
          pillMeta: HostTurnPillMeta(label: 'Distilled knowledge'),
        );

        // Case 1: prompt.send returns detail='queued' -> remove queued item, never cancelTurn.
        onOutgoingEnvelope = (env) {
          final type = env['type'] as String? ?? '';
          final id = env['id'] as String? ?? '';
          if (type == HubMessageType.promptSend) {
            emitEngine(<String, Object?>{
              'type': HubMessageType.ack,
              'correlationId': id,
              'payload': const <String, Object?>{
                'detail': 'queued',
                'itemId': 'q-stale-distill',
              },
            });
          } else {
            emitEngine(<String, Object?>{
              'type': HubMessageType.ack,
              'correlationId': id,
              'payload': const <String, Object?>{'detail': 'ok'},
            });
          }
        };

        await expectLater(
          () => adapter.promptHostTurn(
            sessionId: 'sess-race-1',
            prompt: 'Distill',
            turnMeta: meta,
          ),
          throwsStateError,
        );
        expect(
          sentEnvelopes.any(
            (e) =>
                e['type'] == 'prompt.queue.control' &&
                (e['payload'] as Map)['action'] == 'remove' &&
                (e['payload'] as Map)['itemId'] == 'q-stale-distill',
          ),
          isTrue,
        );
        expect(
          sentEnvelopes.any((e) => e['type'] == 'prompt.cancel'),
          isFalse,
        );

        // Case 2: prompt.send returns detail='accepted' and wedges on needsPermission -> cancelTurn called.
        sentEnvelopes.clear();
        onOutgoingEnvelope = (env) {
          final type = env['type'] as String? ?? '';
          final id = env['id'] as String? ?? '';
          if (type == HubMessageType.promptSend) {
            emitEngine(<String, Object?>{
              'type': HubMessageType.ack,
              'correlationId': id,
              'payload': const <String, Object?>{'detail': 'accepted'},
            });
            scheduleMicrotask(() {
              emitEngine(<String, Object?>{
                'type': HubMessageType.sessionDelta,
                'payload': <String, Object?>{
                  'sessionId': 'sess-race-1',
                  'seq': 1,
                  'ops': <Object?>[
                    <String, Object?>{
                      'op': 'entry_append',
                      'entry': <String, Object?>{
                        'id': 'ht-u-1',
                        'type': 'user_prompt',
                        'text': 'Distill',
                        'turnMeta': meta.toJson(),
                      },
                    },
                    <String, Object?>{
                      'op': 'status_update',
                      'status': 'needsPermission',
                    },
                  ],
                },
              });
            });
          } else {
            emitEngine(<String, Object?>{
              'type': HubMessageType.ack,
              'correlationId': id,
              'payload': const <String, Object?>{'detail': 'ok'},
            });
          }
        };

        await expectLater(
          () => adapter.promptHostTurn(
            sessionId: 'sess-race-1',
            prompt: 'Distill',
            turnMeta: meta,
          ),
          throwsStateError,
        );
        expect(
          sentEnvelopes.any(
            (e) =>
                e['type'] == 'prompt.cancel' &&
                (e['payload'] as Map)['sessionId'] == 'sess-race-1',
          ),
          isTrue,
        );
      },
    );
  });
}
