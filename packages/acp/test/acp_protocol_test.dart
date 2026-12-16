import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:test/test.dart';

Map<String, Object?> _decodeObj(String line) =>
    (jsonDecode(line) as Map<Object?, Object?>).cast<String, Object?>();

void main() {
  group('Recorded agy ACP NDJSON fixture — typed protocol models', () {
    late List<Map<String, Object?>> frames;

    setUpAll(() {
      final file = File('test/fixtures/agy_session.ndjson');
      frames = file
          .readAsLinesSync()
          .where((line) => line.trim().isNotEmpty)
          .map(_decodeObj)
          .toList(growable: false);
    });

    test('decodes InitializeResult, SessionNewResult, SessionUpdateEvents, and SessionPromptResult', () {
      final init = InitializeResult.fromJson(
        (frames[0]['result']! as Map<Object?, Object?>).cast<String, Object?>(),
      );
      expect(init.protocolVersion, equals(1));
      expect(init.agentInfo?.name, equals('Antigravity ACP Server'));
      expect(init.agentInfo?.version, equals('1.5.25'));
      expect(init.agentCapabilities.loadSession, isTrue);
      expect(init.agentCapabilities.promptCapabilities.image, isTrue);
      expect(init.agentCapabilities.sessionCapabilities.resume, isTrue);
      expect(init.agentCapabilities.sessionCapabilities.close, isTrue);
      expect(init.agentCapabilities.sessionCapabilities.fork, isTrue);
      expect(init.agentCapabilities.sessionCapabilities.delete, isFalse);

      final withDelete = SessionCapabilities.fromJson(const {
        'close': <String, Object?>{},
        'delete': <String, Object?>{},
        'fork': <String, Object?>{},
      });
      expect(withDelete.delete, isTrue);
      expect(withDelete.toJson(), contains('delete'));
      expect(init.authMethods.map((m) => m.id), contains('oauth-personal'));

      final session = SessionNewResult.fromJson(
        (frames[1]['result']! as Map<Object?, Object?>).cast<String, Object?>(),
      );
      expect(
        session.sessionId,
        equals('e83da18e-1b03-4ce8-97bf-068da5415124'),
      );
      expect(session.models?.currentModelId, equals('gemini-4-neon-high'));
      expect(session.models?.availableModels, hasLength(2));
      expect(session.modes?.currentModeId, equals('default'));
      expect(session.configOptions, hasLength(3));
      expect(session.configOptions.first.category, equals('model'));
      expect(session.configOptions.first.currentLabel, equals('Gemini 4 Neon'));

      final updates = <SessionUpdateEvent>[];
      for (var i = 2; i <= 13; i++) {
        final params =
            (frames[i]['params']! as Map<Object?, Object?>).cast<String, Object?>();
        updates.add(SessionUpdateEvent.fromJson(params));
      }

      expect(updates, hasLength(12));
      expect(updates[0].update, isA<AvailableCommandsUpdate>());
      expect(
        (updates[0].update as AvailableCommandsUpdate).commands.map(
          (c) => c.name,
        ),
        equals(['goal', 'compact', 'plan']),
      );
      expect(updates[1].update, isA<UsageUpdate>());
      expect(updates[2].update, isA<SessionInfoUpdate>());
      expect(
        (updates[2].update as SessionInfoUpdate).title,
        equals('Read README.md First Heading'),
      );
      expect(updates[3].update, isA<AgentThoughtChunkUpdate>());
      expect(
        ((updates[3].update as AgentThoughtChunkUpdate).content as TextContent)
            .text,
        equals('Let me read README.md first.'),
      );

      final toolStart = updates[4].update as ToolCallStartUpdate;
      expect(toolStart.toolCallId, equals('call_57770969653891953'));
      expect(toolStart.status, equals(ToolCallStatus.inProgress));
      expect(toolStart.kind, equals('read'));
      expect(
        toolStart.locations.single.path,
        equals('/workspace/polyglot/README.md'),
      );

      final toolPatch = updates[5].update as ToolCallPatchUpdate;
      expect(toolPatch.status, equals(ToolCallStatus.completed));
      expect(toolPatch.content, hasLength(1));
      final firstBlock =
          (toolPatch.content!.single as ToolCallBlockContent).block;
      expect((firstBlock as TextContent).text, equals('1: # Polyglot'));

      final msg1 =
          (updates[6].update as AgentMessageChunkUpdate).content as TextContent;
      final msg2 =
          (updates[7].update as AgentMessageChunkUpdate).content as TextContent;
      expect(
        '${msg1.text}${msg2.text}',
        equals('The heading is `# Polyglot`.'),
      );

      final cfgUpdate = updates[9].update as ConfigOptionUpdate;
      expect(
        cfgUpdate.configOptions.single.currentValue,
        equals('gemini-4-carbon'),
      );

      final planUpdate = updates[10].update as PlanUpdate;
      expect(planUpdate.entries, hasLength(2));
      expect(planUpdate.entries.first.status, equals('completed'));

      final unknown = updates[11].update as UnknownSessionUpdate;
      expect(unknown.kind, equals('future_agent_update'));

      final promptResult = SessionPromptResult.fromJson(
        (frames[14]['result']! as Map<Object?, Object?>).cast<String, Object?>(),
      );
      expect(promptResult.stopReason, equals(StopReason.endTurn));
      expect(promptResult.usage?.totalTokens, equals(30981));
      expect(promptResult.usage?.thoughtTokens, equals(79));

      final cancelled = SessionPromptResult.fromJson(
        (frames[15]['result']! as Map<Object?, Object?>).cast<String, Object?>(),
      );
      expect(cancelled.stopReason, equals(StopReason.cancelled));
    });
  });

  group('Protocol models roundtrip', () {
    test('PermissionRequest and ElicitationRequest parse cleanly', () {
      final perm = PermissionRequest.fromJson(const <String, Object?>{
        'sessionId': 's-1',
        'toolCall': <String, Object?>{
          'toolCallId': 'tc-1',
          'title': 'Run tests',
          'kind': 'execute',
          'rawInput': <String, Object?>{'command': 'flutter test'},
        },
        'options': <Object?>[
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
      });
      expect(perm.sessionId, equals('s-1'));
      expect(perm.toolCallId, equals('tc-1'));
      expect(perm.commandPreview, equals('flutter test'));
      expect(perm.options, hasLength(2));

      final elicit = ElicitationRequest.fromJson(const <String, Object?>{
        'sessionId': 's-1',
        'mode': 'url',
        'url': 'https://example.com/auth',
        'message': 'Sign in',
      });
      expect(elicit.isUrlMode, isTrue);
      expect(elicit.url, equals('https://example.com/auth'));
      expect(const ElicitationResponse.accept().action, equals(ElicitationAction.accept));
      expect(const ElicitationResponse.decline().action, equals(ElicitationAction.decline));
      expect(const ElicitationResponse.cancel().action, equals(ElicitationAction.cancel));
    });

    test('ContentBlock and ConfigOption serialize cleanly', () {
      const text = TextContent('hello');
      expect(text.toJson(), equals({'type': 'text', 'text': 'hello'}));

      const opt = ConfigOption(
        id: 'model',
        name: 'Model',
        category: 'model',
        type: 'select',
        currentValue: 'gemini-4-neon',
        options: [
          ConfigOptionChoice(value: 'gemini-4-neon', name: 'Gemini 4 Neon'),
        ],
      );
      final roundtrip = ConfigOption.fromJson(opt.toJson());
      expect(roundtrip.id, equals('model'));
      expect(roundtrip.currentLabel, equals('Gemini 4 Neon'));
    });
  });
}
