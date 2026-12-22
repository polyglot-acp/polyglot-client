import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/relay/relay_mirror_store.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/hub_session_mapper.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';

final class _NoopProcessRunner implements ProcessRunner {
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
  }) async => const CommandOutput(exitCode: 0, stdout: '1.0.0', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnsupportedError('Not used');
}

void main() {
  group('Remote title generation & placeholder parity', () {
    test(
      'recognizes cross-client placeholder titles and derives clean first-prompt fallback',
      () {
        expect(SessionSnapshot.isPlaceholderTitle(null), isTrue);
        expect(SessionSnapshot.isPlaceholderTitle(''), isTrue);
        expect(SessionSnapshot.isPlaceholderTitle('Untitled session'), isTrue);
        expect(SessionSnapshot.isPlaceholderTitle('New Session'), isTrue);
        expect(
          SessionSnapshot.isPlaceholderTitle('New Desktop Session'),
          isTrue,
        );
        expect(SessionSnapshot.isPlaceholderTitle('新建会话'), isTrue);
        expect(
          SessionSnapshot.isPlaceholderTitle('Fix remote title sync'),
          isFalse,
        );

        expect(
          SessionSnapshot.deriveFallbackTitle(
            '\n  Inspect relay title sync  \nsecond line',
          ),
          'Inspect relay title sync',
        );
        expect(
          SessionSnapshot.deriveFallbackTitle(
            '<polyglot_handoff_context>\n## Previous Conversation Summary',
          ),
          isNull,
        );
      },
    );

    test(
      'distinguishes auto title_update (non-custom) from explicit user rename (custom)',
      () {
        final ctrl = SessionController(
          id: 'sess-title-1',
          profile: const AgentProfile(
            id: 'agy',
            name: 'Antigravity',
            command: 'agy',
            args: <String>['acp'],
            isBuiltIn: true,
            providerKind: AgentProviderKind.antigravity,
          ),
          workspacePath: '/workspace/demo',
          eventBus: AgentStateEventBus(),
          processRunner: _NoopProcessRunner(),
          initialTitle: 'Untitled session',
        );
        addTearDown(ctrl.dispose);

        // Placeholder initialTitle is sanitized so it never locks customTitle.
        expect(ctrl.state.title, isNull);
        expect(ctrl.state.isTitleCustom, isFalse);

        // Agent auto-title via title_update updates title without marking custom.
        final mapped = HubSessionMapper.applyDeltaOps(ctrl.state, const [
          <String, Object?>{
            'op': 'title_update',
            'title': 'Auto Generated Title',
          },
        ]);
        expect(mapped.state.title, 'Auto Generated Title');
        expect(mapped.state.isTitleCustom, isFalse);

        // Explicit user rename marks isTitleCustom = true.
        ctrl.rename('User Custom Title');
        expect(ctrl.state.title, 'User Custom Title');
        expect(ctrl.state.isTitleCustom, isTrue);

        // Clearing title resets isTitleCustom = false.
        ctrl.rename('   ');
        expect(ctrl.state.title, isNull);
        expect(ctrl.state.isTitleCustom, isFalse);
      },
    );

    test(
      'RelayMirrorStore derives fallback title on first user_prompt and upgrades on title_update',
      () {
        final registry = AgentRegistry(
          processRunner: _NoopProcessRunner(),
          settingsService: SettingsService(
            store: JsonStore(filePath: '/tmp/nonexistent_title_settings.json'),
          ),
        );
        final headerUpdates = <HubRemoteSession>[];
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
                forceInterrupt = false,
                clientMessageId,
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
          onControlQueue:
              ({
                required nodeId,
                required sessionId,
                required action,
                itemId,
                text,
                workflowModeName,
                pauseReason,
              }) async {},
          onRunShellCommand:
              ({
                required nodeId,
                required sessionId,
                required command,
                required sharedWithAgent,
                workspacePath,
              }) async {},
          onResubscribe: (_, _) {},
          onChanged: () {},
          onHeaderUpdated: (_, header) => headerUpdates.add(header),
          getLocalNodeId: () => 'client-demo',
          getLocalDeviceName: () => 'Client Demo',
        );
        addTearDown(store.dispose);

        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-demo',
            payload: <String, Object?>{
              'nodeId': 'node-demo',
              'sessionId': 'sess-remote-1',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-remote-1',
                'nodeId': 'node-demo',
                'title': 'Untitled session',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': const <Object?>[],
            },
          ),
        );

        expect(
          store.mirrorFor('node-demo', 'sess-remote-1')?.header?.title,
          'Untitled session',
        );

        // First user_prompt delta updates placeholder title immediately and notifies sidebar.
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'node-demo',
            payload: <String, Object?>{
              'nodeId': 'node-demo',
              'sessionId': 'sess-remote-1',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'u-1',
                    'type': 'user_prompt',
                    'text': 'Check remote title behavior',
                  },
                },
              ],
            },
          ),
        );

        expect(
          store.mirrorFor('node-demo', 'sess-remote-1')?.header?.title,
          'Check remote title behavior',
        );
        expect(headerUpdates.last.title, 'Check remote title behavior');

        // Subsequent Agent title_update replaces the fallback cleanly.
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'node-demo',
            payload: <String, Object?>{
              'nodeId': 'node-demo',
              'sessionId': 'sess-remote-1',
              'seq': 3,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'title_update',
                  'title': 'Remote Title Diagnostics',
                },
              ],
            },
          ),
        );

        expect(
          store.mirrorFor('node-demo', 'sess-remote-1')?.header?.title,
          'Remote Title Diagnostics',
        );
        expect(headerUpdates.last.title, 'Remote Title Diagnostics');
      },
    );
  });
}
