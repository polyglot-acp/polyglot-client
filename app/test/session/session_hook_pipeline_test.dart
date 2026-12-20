import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/session/hooks/hook_models.dart';
import 'package:polyglot/session/hooks/recent_session_digest_hook.dart';
import 'package:polyglot/session/hooks/session_hook_pipeline.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/transcript_models.dart';

final class _TestRunner extends BaseLifecycleHookRunner {
  _TestRunner({
    required this.id,
    this.enabled = true,
    this.protocolSubscriptions = const <HookSubscription>[],
    this.onStart,
    this.onProtocol,
  });

  @override
  final String id;

  @override
  final bool enabled;

  @override
  final List<HookSubscription> protocolSubscriptions;

  final Future<SessionLifecycleHookResult?> Function(
    SessionLifecycleContext ctx,
  )?
  onStart;
  final Future<HostHookResultPayload?> Function(HostHookInvokePayload invoke)?
  onProtocol;

  @override
  Future<SessionLifecycleHookResult?> onSessionStart(
    SessionLifecycleContext context,
  ) => onStart?.call(context) ?? Future<SessionLifecycleHookResult?>.value();

  @override
  Future<HostHookResultPayload?> onProtocolHook(HostHookInvokePayload invoke) =>
      onProtocol?.call(invoke) ?? Future<HostHookResultPayload?>.value();
}

void main() {
  group('SessionHookPipeline', () {
    test(
      'collectProtocolSubscriptions returns empty when unsubscribed and merges strictest policy',
      () {
        final emptyPipeline = SessionHookPipeline(
          runners: [_TestRunner(id: 'start-only')],
        );
        expect(emptyPipeline.collectProtocolSubscriptions(), isEmpty);

        final pipeline = SessionHookPipeline(
          runners: [
            _TestRunner(
              id: 'r1',
              protocolSubscriptions: const [
                HookSubscription(
                  event: ProtocolHookEvent.beforePrompt,
                  timeoutMs: 1200,
                  failurePolicy: HookFailurePolicy.failOpen,
                ),
              ],
            ),
            _TestRunner(
              id: 'r2',
              protocolSubscriptions: const [
                HookSubscription(
                  event: ProtocolHookEvent.beforePrompt,
                  timeoutMs: 3500,
                  failurePolicy: HookFailurePolicy.failClosed,
                ),
                HookSubscription(
                  event: ProtocolHookEvent.onPermissionRequest,
                  timeoutMs: 10,
                ),
              ],
            ),
            _TestRunner(
              id: 'disabled',
              enabled: false,
              protocolSubscriptions: const [
                HookSubscription(
                  event: ProtocolHookEvent.onPermissionRequest,
                  timeoutMs: 9000,
                  failurePolicy: HookFailurePolicy.failClosed,
                ),
              ],
            ),
          ],
        );

        final subs = pipeline.collectProtocolSubscriptions();
        expect(subs, hasLength(2));

        final bp = subs.firstWhere(
          (s) => s.event == ProtocolHookEvent.beforePrompt,
        );
        expect(bp.resolvedTimeoutMs, 3500);
        expect(bp.failurePolicy, HookFailurePolicy.failClosed);

        final perm = subs.firstWhere(
          (s) => s.event == ProtocolHookEvent.onPermissionRequest,
        );
        expect(perm.resolvedTimeoutMs, minHookTimeoutMs);
        expect(perm.failurePolicy, HookFailurePolicy.failOpen);
      },
    );

    test(
      'runSessionStart enforces character ceiling and isolates throwing runners',
      () async {
        final pipeline = SessionHookPipeline(
          maxInjectedChars: 80,
          runners: [
            _TestRunner(
              id: 'bad',
              onStart: (_) async => throw StateError('boom'),
            ),
            _TestRunner(
              id: 'env-and-text',
              onStart: (_) async => SessionLifecycleHookResult(
                systemPromptBlocks: <String>['A' * 60, 'B' * 60],
                envOverrides: const <String, String>{'FOO': 'bar'},
              ),
            ),
          ],
        );

        final res = await pipeline.runSessionStart(
          const SessionLifecycleContext(
            sessionId: 'sess-1',
            agentId: 'agy',
            workspacePath: '/repo/demo',
          ),
        );

        expect(res.envOverrides, const <String, String>{'FOO': 'bar'});
        final totalLen = res.systemPromptBlocks.fold<int>(
          0,
          (sum, b) => sum + b.length,
        );
        expect(totalLen, lessThanOrEqualTo(80));
        expect(res.systemPromptBlocks.last, contains('B'));
      },
    );

    test(
      'evaluateProtocolHook chains before_prompt mutations and honors reject / fail_closed',
      () async {
        final pipeline = SessionHookPipeline(
          runners: [
            _TestRunner(
              id: 'prefix',
              protocolSubscriptions: const [
                HookSubscription(event: ProtocolHookEvent.beforePrompt),
              ],
              onProtocol: (invoke) async => HostHookResultPayload(
                invocationId: invoke.invocationId,
                sessionId: invoke.sessionId,
                action: HookAction.continueAction,
                prompt: '[ctx] ${invoke.prompt}',
              ),
            ),
            _TestRunner(
              id: 'guard',
              protocolSubscriptions: const [
                HookSubscription(event: ProtocolHookEvent.beforePrompt),
              ],
              onProtocol: (invoke) async {
                if ((invoke.prompt ?? '').contains('DROP TABLE')) {
                  return HostHookResultPayload(
                    invocationId: invoke.invocationId,
                    sessionId: invoke.sessionId,
                    action: HookAction.reject,
                    reason: 'Blocked destructive SQL',
                  );
                }
                return null;
              },
            ),
          ],
        );

        final okRes = await pipeline.evaluateProtocolHook(
          const HostHookInvokePayload(
            invocationId: 'hk_1',
            event: ProtocolHookEvent.beforePrompt,
            sessionId: 's1',
            agentId: 'agy',
            timeoutMs: 2000,
            prompt: 'explain query',
          ),
        );
        expect(okRes.action, HookAction.continueAction);
        expect(okRes.prompt, '[ctx] explain query');

        final blockedRes = await pipeline.evaluateProtocolHook(
          const HostHookInvokePayload(
            invocationId: 'hk_2',
            event: ProtocolHookEvent.beforePrompt,
            sessionId: 's1',
            agentId: 'agy',
            timeoutMs: 2000,
            prompt: 'DROP TABLE users',
          ),
        );
        expect(blockedRes.action, HookAction.reject);
        expect(blockedRes.reason, 'Blocked destructive SQL');

        final throwingPipeline = SessionHookPipeline(
          runners: [
            _TestRunner(
              id: 'thrower',
              protocolSubscriptions: const [
                HookSubscription(
                  event: ProtocolHookEvent.onPermissionRequest,
                  failurePolicy: HookFailurePolicy.failClosed,
                ),
              ],
              onProtocol: (_) async => throw StateError('policy db offline'),
            ),
          ],
        );
        final permRes = await throwingPipeline.evaluateProtocolHook(
          const HostHookInvokePayload(
            invocationId: 'hk_3',
            event: ProtocolHookEvent.onPermissionRequest,
            sessionId: 's1',
            agentId: 'agy',
            timeoutMs: 5000,
            failurePolicy: HookFailurePolicy.failClosed,
          ),
        );
        expect(permRes.action, HookAction.deny);
        expect(permRes.error, contains('policy db offline'));
      },
    );

    test(
      'formatFirstPromptFallbackPrefix wraps non-empty blocks deterministically',
      () {
        final formatted = SessionHookPipeline.formatFirstPromptFallbackPrefix(
          const ['Recent summary A', '   ', 'Recent summary B'],
        );
        expect(formatted, startsWith('<polyglot_session_context>\n'));
        expect(formatted, contains('Recent summary A\n\nRecent summary B'));
        expect(formatted, endsWith('\n</polyglot_session_context>'));
      },
    );
  });

  group('RecentSessionDigestHookPlugin', () {
    test(
      'reads workspace-scoped recent sessions from PolyglotDatabase and isolates other workspaces',
      () async {
        final db = PolyglotDatabase.inMemory();
        addTearDown(db.close);

        final now = DateTime.utc(2026, 12, 20, 10, 0);
        db.saveSession(
          SessionSnapshot(
            id: 'sess-same-ws',
            agentProfileId: 'agy',
            workspacePath: '/repos/acme/demo-app',
            title: 'Refactor auth middleware',
            createdAt: now.subtract(const Duration(hours: 2)),
            updatedAt: now.subtract(const Duration(minutes: 10)),
            entries: [
              UserPromptEntry(
                id: 'e1',
                timestamp: now.subtract(const Duration(minutes: 12)),
                text: 'Fix token refresh race condition',
              ),
              AssistantMessageEntry(
                id: 'e2',
                timestamp: now.subtract(const Duration(minutes: 10)),
                text: 'Added mutex around refresh and regression tests.',
                isStreaming: false,
              ),
              UserPromptEntry(
                id: 'e2_br_u',
                timestamp: now.subtract(const Duration(minutes: 9)),
                text: 'Unlanded side-branch experiment prompt',
                branchId: 'br-exp-1',
              ),
              AssistantMessageEntry(
                id: 'e2_br_a',
                timestamp: now.subtract(const Duration(minutes: 8)),
                text: 'Unlanded side-branch secret reply',
                isStreaming: false,
                branchId: 'br-exp-1',
              ),
            ],
          ),
        );
        db.saveSession(
          SessionSnapshot(
            id: 'sess-other-ws',
            agentProfileId: 'codex',
            workspacePath: '/repos/other/secret-project',
            title: 'Confidential roadmap',
            createdAt: now.subtract(const Duration(hours: 1)),
            updatedAt: now.subtract(const Duration(minutes: 5)),
            entries: [
              UserPromptEntry(
                id: 'e3',
                timestamp: now.subtract(const Duration(minutes: 6)),
                text: 'Never leak this across workspaces',
              ),
            ],
          ),
        );

        var enabled = true;
        final plugin = RecentSessionDigestHookPlugin.fromDatabase(
          db,
          isEnabled: () => enabled,
        );

        final result = await plugin.onSessionStart(
          const SessionLifecycleContext(
            sessionId: 'sess-new',
            agentId: 'codex',
            workspacePath: '/repos/acme/demo-app/',
          ),
        );
        expect(result, isNotNull);
        expect(result!.systemPromptBlocks, hasLength(1));
        final digest = result.systemPromptBlocks.single;
        expect(digest, contains('Refactor auth middleware'));
        expect(digest, contains('Fix token refresh race condition'));
        expect(digest, contains('Added mutex around refresh'));
        expect(digest, isNot(contains('Unlanded side-branch')));
        expect(digest, isNot(contains('Confidential roadmap')));
        expect(digest, isNot(contains('Never leak this')));

        // Side-branch scope is skipped by default (`ADR 0008 §4`).
        final sideBranchRes = await plugin.onSessionStart(
          const SessionLifecycleContext(
            sessionId: 'sess-new',
            agentId: 'codex',
            workspacePath: '/repos/acme/demo-app',
            branchScope: HookBranchScope.sideBranch,
          ),
        );
        expect(sideBranchRes, isNull);

        // Disabling dynamically turns off injection cleanly.
        enabled = false;
        final disabledRes = await plugin.onSessionStart(
          const SessionLifecycleContext(
            sessionId: 'sess-new',
            agentId: 'codex',
            workspacePath: '/repos/acme/demo-app',
          ),
        );
        expect(disabledRes, isNull);
      },
    );

    test('HostHookInvokePayload decodes typed ContentBlock list cleanly', () {
      final parsed = HostHookInvokePayload.tryFromJson(<String, Object?>{
        'invocationId': 'hk_99',
        'event': 'before_prompt',
        'sessionId': 'sess-99',
        'agentId': 'agy',
        'timeoutMs': 2000,
        'failurePolicy': 'fail_closed',
        'prompt': 'hi',
        'blocks': <Object?>[
          const TextContent('hi').toJson(),
        ],
      });
      expect(parsed, isNotNull);
      expect(parsed!.event, ProtocolHookEvent.beforePrompt);
      expect(parsed.failurePolicy, HookFailurePolicy.failClosed);
      expect(parsed.blocks, hasLength(1));
    });
  });
}
