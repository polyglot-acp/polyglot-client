import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/hub_session_mapper.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/features/markdown/markdown_perf_cache.dart';

import 'helpers/fake_acpd_engine_bridge.dart';

final class _NoopRunner implements ProcessRunner {
  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => '/fake/$command';

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '', stderr: '');
}

void main() {
  group('HubSessionMapper.applySnapshot structural identity reuse', () {
    test(
      'reuses unchanged TranscriptEntry instances and avoids redundant persistence',
      () {
        final ts = DateTime.utc(2026, 12, 12, 1, 0, 0);
        final originalEntries = List<TranscriptEntry>.generate(
          200,
          (i) => i.isEven
              ? UserPromptEntry(id: 'u_$i', timestamp: ts, text: 'Prompt #$i')
              : AssistantMessageEntry(
                  id: 'a_$i',
                  timestamp: ts,
                  text: 'Answer #$i with markdown **bold**',
                  isStreaming: false,
                  agentId: 'agy',
                ),
          growable: false,
        );

        final current = SessionSnapshot(
          id: 'sess-ident-1',
          agentProfileId: 'agy',
          workspacePath: '/tmp/ws',
          title: 'Identity test',
          entries: originalEntries,
          entriesLoaded: true,
          status: SessionStatus.idle,
          createdAt: ts,
          updatedAt: ts,
        );

        final rawEntries = originalEntries
            .map(HubSessionMapper.entryToJson)
            .toList(growable: true);

        // Identical snapshot resync: reuses exact list & skips persistence.
        final identicalRes = HubSessionMapper.applySnapshot(
          current,
          <String, Object?>{
            'header': <String, Object?>{
              'id': 'sess-ident-1',
              'agentId': 'agy',
              'workspacePath': '/tmp/ws',
              'title': 'Identity test',
              'status': 'idle',
              'activityState': 'idle',
            },
            'entries': rawEntries,
          },
        );
        expect(identical(identicalRes.state.entries, current.entries), isTrue);
        expect(identicalRes.shouldPersistNow, isFalse);

        // Single modified entry at the tail: reuses 199/200 existing references.
        rawEntries[199] = <String, Object?>{
          ...rawEntries[199],
          'text': 'Updated tail answer',
        };
        final partialRes = HubSessionMapper.applySnapshot(
          current,
          <String, Object?>{
            'header': <String, Object?>{
              'id': 'sess-ident-1',
              'agentId': 'agy',
              'workspacePath': '/tmp/ws',
              'title': 'Identity test',
              'status': 'idle',
              'activityState': 'idle',
            },
            'entries': rawEntries,
          },
        );
        expect(partialRes.shouldPersistNow, isTrue);
        var reusedCount = 0;
        for (var i = 0; i < 199; i++) {
          if (identical(partialRes.state.entries[i], originalEntries[i])) {
            reusedCount += 1;
          }
        }
        expect(reusedCount, 199);
        expect(
          (partialRes.state.entries[199] as AssistantMessageEntry).text,
          'Updated tail answer',
        );
      },
    );
  });

  group('SessionManager idle background subprocess reaper', () {
    test(
      'reaps idle background sessions while keeping active session alive and history intact',
      () async {
        var now = DateTime.utc(2026, 12, 12, 2, 0, 0);
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final fakeEngine = FakeAcpdEngineBridge();
        addTearDown(fakeEngine.dispose);
        final mgr = SessionManager(
          processRunner: _NoopRunner(),
          eventBus: bus,
          acpdEngineBridge: fakeEngine.bridge,
          idleDisconnectTimeout: const Duration(minutes: 15),
          idleReapCheckInterval: Duration.zero,
          clock: () => now,
        );
        addTearDown(mgr.dispose);

        final profile = AgentPresets.agy();
        final s1 = mgr.createSession(profile: profile, workspacePath: '/tmp/ws');
        await s1.connect();
        expect(s1.isConnectedLocally, isTrue);

        final s2 = mgr.createSession(profile: profile, workspacePath: '/tmp/ws');
        await s2.connect();
        expect(s2.isConnectedLocally, isTrue);
        // s2 is active, s1 is background.
        expect(mgr.activeSessionId, s2.state.id);
        expect(fakeEngine.createdSessionIds, hasLength(2));

        // Before 15m timeout: neither session is reaped.
        now = now.add(const Duration(minutes: 10));
        expect(await mgr.reapIdleBackgroundSessions(), 0);
        expect(s1.isConnectedLocally, isTrue);
        expect(s2.isConnectedLocally, isTrue);

        // After 16m idle: background s1 is reaped, active s2 stays connected!
        now = now.add(const Duration(minutes: 6));
        expect(await mgr.reapIdleBackgroundSessions(), 1);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(s1.isConnectedLocally, isFalse);
        expect(s1.state.isColdRestored, isTrue);
        expect(fakeEngine.evictedSessionIds, contains(s1.state.id));
        expect(s2.isConnectedLocally, isTrue);
        expect(fakeEngine.evictedSessionIds, isNot(contains(s2.state.id)));
      },
    );
  });

  group('MarkdownDocumentCache & CodeHighlightSpanCache memory budgets', () {
    test(
      'enforces total character budget and prewarms AST in background isolate',
      () async {
        final docCache = MarkdownDocumentCache(
          maxEntries: 64,
          maxTotalSourceChars: 2048,
        );
        final docA = '# Doc A\n\n${'alpha ' * 180}';
        final docB = '# Doc B\n\n${'bravo ' * 180}';
        final docC = '# Doc C\n\n${'charlie ' * 150}';

        docCache.getOrParse(docA);
        docCache.getOrParse(docB);
        expect(docCache.totalSourceChars, lessThanOrEqualTo(2048));
        expect(docCache.evictions, greaterThanOrEqualTo(1));

        // Background isolate prewarm populates the cache without blocking UI.
        final prewarmed = await docCache.prewarmAsync(docC);
        expect(prewarmed.segments, isNotEmpty);
        expect(docCache.peek(docC), isNotNull);
        expect(docCache.totalSourceChars, lessThanOrEqualTo(2048));

        final spanCache = CodeHighlightSpanCache(
          maxEntries: 64,
          maxTotalCodeChars: 1500,
        );
        for (var i = 0; i < 4; i++) {
          final snippet = 'final x$i = "${'z' * 600}";';
          spanCache.getOrHighlight(
            code: snippet,
            languageId: 'dart',
            isDark: true,
            textPrimaryArgb: 0xFFFFFFFF,
            textSecondaryArgb: 0xFFCCCCCC,
            textMutedArgb: 0xFF888888,
            statusOkArgb: 0xFF00FF00,
            statusDangerArgb: 0xFFFF0000,
            fontSize: 12.5,
            height: 1.5,
            compute: () => TextSpan(text: snippet),
          );
        }
        expect(spanCache.totalCodeChars, lessThanOrEqualTo(1500));
        expect(spanCache.evictions, greaterThanOrEqualTo(1));
      },
    );
  });
}
