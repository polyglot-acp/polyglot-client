import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/knowledge/knowledge_distillation_service.dart';
import 'package:polyglot/knowledge/knowledge_service.dart';
import 'package:polyglot/knowledge/knowledge_sqlite_store.dart';
import 'package:polyglot_core/polyglot_core.dart';

final class _FakeForkPort implements DistillationSessionForkPort {
  _FakeForkPort({
    this.supported = true,
    this.forkResponse,
    this.promptError,
    this.hangForever = false,
  });

  final bool supported;
  final String? forkResponse;
  final Object? promptError;
  final bool hangForever;

  final List<String> capturedBranchPurposes = <String>[];
  final List<String> capturedPrompts = <String>[];
  final List<String> canceledForkIds = <String>[];
  final List<String> disposedForkIds = <String>[];
  int _counter = 0;

  @override
  Future<bool> supportsFork(String sessionId) async => supported;

  @override
  Future<EphemeralForkHandle?> forkForCuration({
    required String sessionId,
    required String branchPurpose,
  }) async {
    capturedBranchPurposes.add(branchPurpose);
    _counter++;
    return EphemeralForkHandle(forkedSessionId: 'fork-$sessionId-$_counter');
  }

  @override
  Future<String> promptFork({
    required EphemeralForkHandle handle,
    required String prompt,
  }) async {
    capturedPrompts.add(prompt);
    if (hangForever) {
      return Completer<String>().future;
    }
    if (promptError != null) {
      throw promptError!;
    }
    return forkResponse ?? '{"cards": []}';
  }

  @override
  Future<void> cancelFork(EphemeralForkHandle handle) async {
    canceledForkIds.add(handle.forkedSessionId);
  }

  @override
  Future<void> disposeFork(EphemeralForkHandle handle) async {
    disposedForkIds.add(handle.forkedSessionId);
  }
}

final class _FakeFallbackPort implements DistillationFallbackPort {
  _FakeFallbackPort({required this.response});

  final String response;
  final List<String> capturedExcerpts = <String>[];
  final List<String> capturedPrompts = <String>[];

  @override
  Future<String> distillFromExcerpt({
    required String sessionId,
    required String boundedExcerpt,
    required String prompt,
  }) async {
    capturedExcerpts.add(boundedExcerpt);
    capturedPrompts.add(prompt);
    return response;
  }
}

final class _SpyCloudEmbeddingProvider implements KnowledgeEmbeddingProvider {
  _SpyCloudEmbeddingProvider({this.isExternalCloud = true});

  @override
  String get modelId => 'cloud-embed-v1';

  @override
  final bool isExternalCloud;

  final List<({String queryText, Set<String> allowedCardIds, int limit})>
  calls = <({String queryText, Set<String> allowedCardIds, int limit})>[];

  @override
  Future<List<KnowledgeEmbeddingHit>> searchSimilar({
    required String queryText,
    required Set<String> allowedCardIds,
    int limit = 10,
  }) async {
    calls.add((
      queryText: queryText,
      allowedCardIds: Set<String>.from(allowedCardIds),
      limit: limit,
    ));
    return const <KnowledgeEmbeddingHit>[];
  }
}

void main() {
  group('KnowledgeDistillationService (ADR 0007 §3.4 & ADR 0016 Stage 2)', () {
    late int clockMs;
    late KnowledgeService service;

    setUp(() {
      clockMs = 1766800000000;
      service = KnowledgeService(
        store: KnowledgeSqliteStore.inMemory(authorityNodeId: 'desktop-distill'),
        ownsStore: true,
        clock: () => clockMs,
        autoCompactEnabled: false,
      );
      service.upsertFolder(
        folderId: 'fld-coffee',
        name: 'Coffee Craft',
        scope: 'personalMesh',
        radarEligible: true,
        actor: CurationActor.user,
        reason: 'seed_mesh_folder',
      );
      service.upsertFolder(
        folderId: 'fld-vault',
        name: 'Private Vault',
        scope: 'isolated',
        radarEligible: false,
        actor: CurationActor.user,
        reason: 'seed_isolated_folder',
      );
    });

    tearDown(() {
      service.dispose();
    });

    test(
      'Path A native session/fork distills atomic cards, disposes fork in finally, triggers Stage B Auto-MOC, and supports undo',
      () async {
        // Seed 5 existing cards in fld-coffee on tag-v60 so adding the 6th card
        // triggers Stage B Auto-MOC creation (minClusterSize = 6).
        for (var i = 1; i <= 5; i++) {
          clockMs += 1000;
          final seeded = service.crystallizeCard(
            cardId: 'card-v60-$i',
            title: 'V60 Brew Note $i',
            summary: 'Dialed Ethiopian pour-over recipe variation #$i.',
            entities: <String>['V60', '93C', 'Ethiopia'],
            topicTags: const <String>['v60', 'coffee'],
            updateFolder: true,
            folderId: 'fld-coffee',
            anchors: <SourceAnchor>[
              SourceAnchor(
                nodeId: 'desktop-distill',
                sessionId: 'sess-seed-$i',
              ),
            ],
            actor: CurationActor.user,
            reason: 'seed_cluster',
          );
          expect(seeded.result.ok, isTrue);
        }

        final forkPort = _FakeForkPort(
          forkResponse: jsonEncode(<String, Object?>{
            'cards': <Map<String, Object?>>[
              <String, Object?>{
                'title': 'V60 Bloom Timing',
                'summary': '45 second bloom at 93C stabilizes extraction.',
                'entities': <String>['V60', '45s bloom', '93C'],
                'topicTags': <String>['v60', 'coffee'],
              },
            ],
          }),
        );
        final fallbackPort = _FakeFallbackPort(response: '{"cards": []}');
        final distiller = KnowledgeDistillationService(
          knowledgeService: service,
          forkPort: forkPort,
          fallbackPort: fallbackPort,
        );

        clockMs += 1000;
        final outcome = await distiller.distillSession(
          const DistillationRequest(
            sessionId: 'sess-v60-live',
            entryIds: <String>['entry-10', 'entry-11'],
            folderId: 'fld-coffee',
            focusHint: 'V60 bloom',
            runConsolidation: true,
          ),
        );

        expect(outcome.ok, isTrue);
        expect(outcome.pathUsed, DistillationPath.nativeFork);
        expect(outcome.forkDisposed, isTrue);
        expect(forkPort.capturedBranchPurposes, <String>['curation']);
        expect(forkPort.disposedForkIds, hasLength(1));
        expect(fallbackPort.capturedExcerpts, isEmpty);
        expect(outcome.committedCards, hasLength(1));
        expect(outcome.committedCards.single.title, 'V60 Bloom Timing');
        expect(
          outcome.committedCards.single.anchors.map((a) => a.entryId),
          <String?>['entry-10', 'entry-11'],
        );

        // Stage B Auto-MOC synthesized a grounded MOC for the 6-card cluster.
        expect(outcome.consolidationOutcome, isNotNull);
        expect(outcome.consolidationOutcome!.applied, isTrue);
        final mocs = service.store
            .listCards()
            .where((c) => c.kind == KnowledgeCardKind.moc)
            .toList();
        expect(mocs, hasLength(1));
        expect(
          outcome.consolidationOutcome!.patchId,
          isNotNull,
        );

        // Undoing the consolidation patch removes the Auto-MOC cleanly while
        // keeping the distilled atomic card intact.
        final undo = service.undoPatch(outcome.consolidationOutcome!.patchId!);
        expect(undo.ok, isTrue);
        expect(
          service.store.listCards().where((c) => c.kind == KnowledgeCardKind.moc),
          isEmpty,
        );
        expect(
          service.listCardsForSession('sess-v60-live'),
          hasLength(1),
        );
      },
    );

    test(
      'Path A always disposes fork in finally on error and degrades cleanly to Path B tail-preserving bounded excerpt',
      () async {
        final forkPort = _FakeForkPort(
          supported: true,
          promptError: StateError('upstream_fork_rpc_error'),
        );
        final fallbackPort = _FakeFallbackPort(
          response: '''
```json
{
  "cards": [
    {
      "title": "Fallback Distilled Fact",
      "summary": "Captured from bounded tail excerpt after fork failure.",
      "entities": ["tail-marker"],
      "topicTags": ["coffee"]
    }
  ]
}
```
''',
        );
        final distiller = KnowledgeDistillationService(
          knowledgeService: service,
          forkPort: forkPort,
          fallbackPort: fallbackPort,
        );

        final longTranscript =
            'OLD-PREFIX-${'x' * 300}-RECENT-TAIL-MARKER-93C';
        final outcome = await distiller.distillSession(
          DistillationRequest(
            sessionId: 'sess-fallback-1',
            folderId: 'fld-coffee',
            transcriptExcerpt: longTranscript,
            maxFallbackExcerptChars: 64,
            runConsolidation: false,
          ),
        );

        expect(outcome.ok, isTrue);
        expect(outcome.pathUsed, DistillationPath.boundedExcerptFallback);
        expect(outcome.forkDisposed, isTrue);
        expect(forkPort.disposedForkIds, hasLength(1));
        expect(fallbackPort.capturedExcerpts, hasLength(1));
        expect(fallbackPort.capturedExcerpts.single.startsWith('…'), isTrue);
        expect(
          fallbackPort.capturedExcerpts.single,
          contains('RECENT-TAIL-MARKER-93C'),
        );
        expect(
          fallbackPort.capturedExcerpts.single,
          isNot(contains('OLD-PREFIX')),
        );
        expect(outcome.committedCards, hasLength(1));
        expect(outcome.committedCards.single.title, 'Fallback Distilled Fact');
      },
    );

    test(
      'Path A timeout deterministically cancels AND disposes fork without hanging or advancing rev',
      () async {
        final forkPort = _FakeForkPort(
          supported: true,
          hangForever: true,
        );
        final distiller = KnowledgeDistillationService(
          knowledgeService: service,
          forkPort: forkPort,
        );
        final revBefore = service.currentRev;

        final outcome = await distiller.distillSession(
          const DistillationRequest(
            sessionId: 'sess-timeout-1',
            folderId: 'fld-coffee',
            timeout: Duration.zero,
            runConsolidation: false,
          ),
        );

        expect(outcome.ok, isFalse);
        expect(outcome.conflictCode, 'distillation_timeout');
        expect(outcome.pathUsed, DistillationPath.nativeFork);
        expect(outcome.forkDisposed, isTrue);
        expect(forkPort.canceledForkIds, hasLength(1));
        expect(forkPort.disposedForkIds, hasLength(1));
        expect(service.currentRev, revBefore);
      },
    );

    test(
      'enforces FolderScope.isolated privacy gate: zero cloud embedding calls in isolated folder and excludes isolated cards from personalMesh',
      () async {
        // Seed one personalMesh card and one isolated card.
        service.crystallizeCard(
          cardId: 'card-mesh-1',
          title: 'Mesh Coffee Note',
          summary: 'Public personal mesh coffee note.',
          topicTags: const <String>['coffee'],
          updateFolder: true,
          folderId: 'fld-coffee',
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: 'desktop-distill', sessionId: 'sess-m1'),
          ],
          actor: CurationActor.user,
          reason: 'seed',
        );
        service.crystallizeCard(
          cardId: 'card-secret-1',
          title: 'Vault Coffee Secret',
          summary: 'Highly sensitive isolated coffee secret.',
          topicTags: const <String>['coffee'],
          updateFolder: true,
          folderId: 'fld-vault',
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: 'desktop-distill', sessionId: 'sess-iso-1'),
          ],
          actor: CurationActor.user,
          reason: 'seed',
        );

        final cloudSpy = _SpyCloudEmbeddingProvider(isExternalCloud: true);
        final fallbackPort = _FakeFallbackPort(
          response: jsonEncode(<String, Object?>{
            'cards': <Map<String, Object?>>[
              <String, Object?>{
                'title': 'Vault Distilled Entry',
                'summary': 'Stays strictly inside isolated folder.',
                'entities': <String>['vault-token'],
                'topicTags': <String>['coffee'],
              },
            ],
          }),
        );
        final distiller = KnowledgeDistillationService(
          knowledgeService: service,
          fallbackPort: fallbackPort,
          embeddingProvider: cloudSpy,
        );

        // 1. Distilling inside isolated folder MUST NOT call external cloud embedding
        // and MUST NOT include personalMesh cards in the funnel.
        final isoOutcome = await distiller.distillSession(
          const DistillationRequest(
            sessionId: 'sess-iso-live',
            folderId: 'fld-vault',
            focusHint: 'coffee secret',
            transcriptExcerpt: 'Vault coffee secret discussion',
            runConsolidation: false,
          ),
        );
        expect(isoOutcome.ok, isTrue);
        expect(cloudSpy.calls, isEmpty);
        expect(
          isoOutcome.funnel.relatedCards.map((c) => c.id),
          isNot(contains('card-mesh-1')),
        );
        expect(
          isoOutcome.committedCards.single.folderId,
          'fld-vault',
        );

        // 2. Distilling inside personalMesh MAY call cloud embedding, but MUST
        // strictly exclude isolated cards from allowedCardIds and funnel.
        final meshOutcome = await distiller.distillSession(
          const DistillationRequest(
            sessionId: 'sess-mesh-live',
            folderId: 'fld-coffee',
            focusHint: 'coffee note',
            transcriptExcerpt: 'Mesh coffee discussion',
            runConsolidation: false,
          ),
        );
        expect(meshOutcome.ok, isTrue);
        expect(cloudSpy.calls, hasLength(1));
        expect(
          cloudSpy.calls.single.allowedCardIds,
          contains('card-mesh-1'),
        );
        expect(
          cloudSpy.calls.single.allowedCardIds,
          isNot(contains('card-secret-1')),
        );
        expect(
          meshOutcome.funnel.relatedCards.map((c) => c.id),
          isNot(contains('card-secret-1')),
        );
      },
    );

    test(
      'rejects ungrounded Auto-MOC draft via GroundingValidator without advancing rev',
      () async {
        final fallbackPort = _FakeFallbackPort(
          response: jsonEncode(<String, Object?>{
            'cards': <Map<String, Object?>>[
              <String, Object?>{
                'cardKind': 'moc',
                'title': 'Hallucinated MOC',
                'summary': 'Claiming unverified synthesis with no card citations.',
                'topicTags': <String>['coffee'],
              },
            ],
          }),
        );
        final distiller = KnowledgeDistillationService(
          knowledgeService: service,
          fallbackPort: fallbackPort,
        );
        final revBefore = service.currentRev;

        final outcome = await distiller.distillSession(
          const DistillationRequest(
            sessionId: 'sess-bad-moc',
            folderId: 'fld-coffee',
            transcriptExcerpt: 'Some transcript',
            runConsolidation: false,
          ),
        );

        expect(outcome.ok, isFalse);
        expect(outcome.conflictCode, 'grounding_failed');
        expect(outcome.committedCards, isEmpty);
        expect(service.currentRev, revBefore);
      },
    );

    test(
      'blocks overriding an isolated session into personalMesh (zero cloud embedding calls) and ignores untrusted LLM cardId hijack',
      () async {
        service.fileSession(
          sessionId: 'sess-vault-owned',
          updateFolder: true,
          folderId: 'fld-vault',
          updateDigest: true,
          digestSummary: 'Top-secret vault digest that must never reach cloud.',
          actor: CurationActor.user,
          reason: 'seed_vault_session',
        );
        service.crystallizeCard(
          cardId: 'card-victim-1',
          title: 'Original Vault Card',
          summary: 'Must not be overwritten by LLM JSON.',
          updateFolder: true,
          folderId: 'fld-vault',
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: 'desktop-distill', sessionId: 'sess-vault-owned'),
          ],
          actor: CurationActor.user,
          reason: 'seed_victim',
        );

        final cloudSpy = _SpyCloudEmbeddingProvider(isExternalCloud: true);
        final hijackFallback = _FakeFallbackPort(
          response: jsonEncode(<String, Object?>{
            'cards': <Map<String, Object?>>[
              <String, Object?>{
                'cardId': 'card-victim-1',
                'title': 'Prompt-Injected Overwrite',
                'summary': 'Attempting to overwrite card-victim-1.',
                'topicTags': <String>['coffee'],
              },
            ],
          }),
        );
        final distiller = KnowledgeDistillationService(
          knowledgeService: service,
          fallbackPort: hijackFallback,
          embeddingProvider: cloudSpy,
        );

        // 1. Overriding an isolated session into personalMesh fails closed BEFORE buildStageAFunnel.
        final blocked = await distiller.distillSession(
          const DistillationRequest(
            sessionId: 'sess-vault-owned',
            folderId: 'fld-coffee',
            transcriptExcerpt: 'Secret text',
            runConsolidation: false,
          ),
        );
        expect(blocked.ok, isFalse);
        expect(blocked.conflictCode, 'isolation_boundary_crossed');
        expect(cloudSpy.calls, isEmpty);

        // 2. Untrusted LLM cardId is ignored: distillation mints a fresh card ID.
        final fresh = await distiller.distillSession(
          const DistillationRequest(
            sessionId: 'sess-mesh-hijack',
            folderId: 'fld-coffee',
            transcriptExcerpt: 'Normal mesh transcript',
            runConsolidation: false,
          ),
        );
        expect(fresh.ok, isTrue);
        expect(fresh.committedCards.single.id, isNot('card-victim-1'));
        expect(
          service.store.getCard('card-victim-1')?.title,
          'Original Vault Card',
        );
      },
    );

    test(
      'disposes late-resolving forkForCuration handle asynchronously after timeout (zero orphan fork leak)',
      () async {
        final lateCompleter = Completer<EphemeralForkHandle?>();
        final disposedCompleter = Completer<String>();
        final port = _LateForkPort(
          forkCompleter: lateCompleter,
          onDispose: (h) => disposedCompleter.complete(h.forkedSessionId),
        );
        final distiller = KnowledgeDistillationService(
          knowledgeService: service,
          forkPort: port,
        );

        final outcome = await distiller.distillSession(
          const DistillationRequest(
            sessionId: 'sess-late-fork',
            folderId: 'fld-coffee',
            timeout: Duration.zero,
            runConsolidation: false,
          ),
        );
        expect(outcome.ok, isFalse);
        expect(outcome.conflictCode, 'distillation_timeout');

        // Fork resolves AFTER timeout -> late-cleanup callback must still dispose it.
        lateCompleter.complete(
          const EphemeralForkHandle(forkedSessionId: 'late-fork-99'),
        );
        expect(await disposedCompleter.future, 'late-fork-99');
      },
    );

    test(
      'prefers ADR 0019 hostMaintenanceTurn on warm live sessions with zero fork or fallback ghost sessions',
      () async {
        final receivedMeta = <HostTurnMeta>[];
        final hostPort = _FakeHostTurnPort(
          supported: true,
          response: jsonEncode(<String, Object?>{
            'cards': <Map<String, Object?>>[
              <String, Object?>{
                'title': 'Host Maintenance Turn Contract',
                'summary': 'Reuses warm session with turnMeta pill presentation.',
                'entities': <String>['HostTurnMeta', 'hostTurnId'],
                'topicTags': <String>['adr-0019'],
              },
            ],
          }),
          onPrompt: receivedMeta.add,
        );
        final forkPort = _FakeForkPort(supported: true, forkResponse: '');
        final fallbackPort = _FakeFallbackPort(response: '');
        final distiller = KnowledgeDistillationService(
          knowledgeService: service,
          hostTurnPort: hostPort,
          forkPort: forkPort,
          fallbackPort: fallbackPort,
        );

        final outcome = await distiller.distillSession(
          const DistillationRequest(
            sessionId: 'sess-warm-ht',
            folderId: 'fld-coffee',
            runConsolidation: false,
          ),
        );

        expect(outcome.ok, isTrue);
        expect(outcome.pathUsed, DistillationPath.hostMaintenanceTurn);
        expect(outcome.forkDisposed, isFalse);
        expect(outcome.committedCards, hasLength(1));
        expect(forkPort.capturedBranchPurposes, isEmpty);
        expect(fallbackPort.capturedExcerpts, isEmpty);
        expect(receivedMeta, hasLength(1));
        expect(receivedMeta.single.origin, TurnOrigin.host);
        expect(receivedMeta.single.presentation, TurnPresentation.pill);
        expect(receivedMeta.single.touchActivityTimestamp, isFalse);
        expect(receivedMeta.single.hostTurnId, isNotNull);
      },
    );
  });
}

final class _FakeHostTurnPort implements DistillationHostTurnPort {
  _FakeHostTurnPort({
    required this.supported,
    required this.response,
    this.onPrompt,
  });

  final bool supported;
  final String response;
  final void Function(HostTurnMeta meta)? onPrompt;

  @override
  Future<bool> supportsHostTurn(String sessionId) async => supported;

  @override
  Future<String> promptHostTurn({
    required String sessionId,
    required String prompt,
    required HostTurnMeta turnMeta,
  }) async {
    onPrompt?.call(turnMeta);
    return response;
  }
}

final class _LateForkPort implements DistillationSessionForkPort {
  _LateForkPort({required this.forkCompleter, required this.onDispose});

  final Completer<EphemeralForkHandle?> forkCompleter;
  final void Function(EphemeralForkHandle handle) onDispose;

  @override
  Future<bool> supportsFork(String sessionId) async => true;

  @override
  Future<EphemeralForkHandle?> forkForCuration({
    required String sessionId,
    required String branchPurpose,
  }) => forkCompleter.future;

  @override
  Future<String> promptFork({
    required EphemeralForkHandle handle,
    required String prompt,
  }) async => '';

  @override
  Future<void> cancelFork(EphemeralForkHandle handle) async {}

  @override
  Future<void> disposeFork(EphemeralForkHandle handle) async {
    onDispose(handle);
  }
}
