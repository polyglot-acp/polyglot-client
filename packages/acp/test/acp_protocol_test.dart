import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:test/test.dart';

void main() {
  group('Recorded agy ACP NDJSON fixture', () {
    late List<String> fixtureLines;

    setUpAll(() {
      final file = File('test/fixtures/agy_session.ndjson');
      fixtureLines = file
          .readAsLinesSync()
          .where((line) => line.trim().isNotEmpty)
          .toList(growable: false);
    });

    test(
      'parses full recorded initialize, session/new, updates, and prompt',
      () async {
        final incoming = StreamController<String>();
        final outgoing = <Map<String, Object?>>[];
        final peer = JsonRpcPeer(
          incomingLines: incoming.stream,
          writeLine: (line) => outgoing.add(
            (jsonDecode(line) as Map<Object?, Object?>).cast<String, Object?>(),
          ),
        );
        final client = AcpClient(peer: peer);
        final updates = <SessionUpdateEvent>[];
        final updateSub = client.updates.listen(updates.add);

        // Replay initialize (id 1)
        final initFuture = client.initialize(
          clientInfo: const ClientInfo(name: 'polyglot', version: '0.1.0'),
        );
        incoming.add(fixtureLines[0]);
        final init = await initFuture;

        expect(init.protocolVersion, equals(1));
        expect(init.agentInfo?.name, equals('Antigravity ACP Server'));
        expect(init.agentInfo?.version, equals('1.5.25'));
        expect(init.agentCapabilities.loadSession, isTrue);
        expect(init.agentCapabilities.promptCapabilities.image, isTrue);
        expect(init.agentCapabilities.sessionCapabilities.resume, isTrue);
        expect(init.authMethods.map((m) => m.id), contains('oauth-personal'));
        // Verify ADR 0002: no fs or terminal client capabilities advertised.
        final initParams = outgoing.first['params']! as Map<Object?, Object?>;
        expect(initParams['clientCapabilities'], equals(<String, Object?>{}));

        // Replay session/new (id 2)
        final sessionFuture = client.newSession(cwd: '/workspace/polyglot');
        incoming.add(fixtureLines[1]);
        final session = await sessionFuture;

        expect(
          session.sessionId,
          equals('e83da18e-1b03-4ce8-97bf-068da5415124'),
        );
        expect(session.models?.currentModelId, equals('gemini-4-neon-high'));
        expect(session.models?.availableModels, hasLength(2));
        expect(session.modes?.currentModeId, equals('default'));
        expect(session.configOptions, hasLength(3));
        expect(session.configOptions.first.category, equals('model'));
        expect(
          session.configOptions.first.currentLabel,
          equals('Gemini 4 Neon'),
        );

        // Replay session/prompt (id 3) with all streamed updates
        final promptFuture = client.prompt(
          sessionId: session.sessionId,
          prompt: const [TextContent('Read README.md')],
        );
        for (var i = 2; i <= 14; i++) {
          incoming.add(fixtureLines[i]);
        }
        final promptResult = await promptFuture;

        expect(promptResult.stopReason, equals(StopReason.endTurn));
        expect(promptResult.usage?.totalTokens, equals(30981));
        expect(promptResult.usage?.thoughtTokens, equals(79));

        // Give microtasks a tick to flush broadcast stream listeners.
        await Future<void>.delayed(Duration.zero);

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
          ((updates[3].update as AgentThoughtChunkUpdate).content
                  as TextContent)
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
            (updates[6].update as AgentMessageChunkUpdate).content
                as TextContent;
        final msg2 =
            (updates[7].update as AgentMessageChunkUpdate).content
                as TextContent;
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

        // Replay cancelled prompt (id 4)
        final cancelPromptFuture = client.prompt(
          sessionId: session.sessionId,
          prompt: const [TextContent('Count to 500')],
        );
        client.cancel(sessionId: session.sessionId);
        incoming.add(fixtureLines[15]);
        final cancelled = await cancelPromptFuture;
        expect(cancelled.stopReason, equals(StopReason.cancelled));
        expect(outgoing.last['method'], equals('session/cancel'));
        expect(outgoing.last.containsKey('id'), isFalse);

        await updateSub.cancel();
        await client.close();
        await incoming.close();
      },
    );
  });

  group('AcpClient bidirectional JSON-RPC contract', () {
    test('handles incoming session/request_permission and replies with selected option', () async {
      final incoming = StreamController<String>();
      final outgoing = <Map<String, Object?>>[];
      final client = AcpClient(
        peer: JsonRpcPeer(
          incomingLines: incoming.stream,
          writeLine: (line) => outgoing.add(
            (jsonDecode(line) as Map<Object?, Object?>).cast<String, Object?>(),
          ),
        ),
        onPermissionRequest: (request) async {
          expect(request.sessionId, equals('sess-1'));
          expect(request.title, equals('Edit app/lib/main.dart'));
          expect(request.options, hasLength(2));
          return PermissionSelected(request.options.first.optionId);
        },
      );

      incoming.add(
        jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': 'perm-42',
          'method': 'session/request_permission',
          'params': <String, Object?>{
            'sessionId': 'sess-1',
            'toolCall': <String, Object?>{
              'toolCallId': 'call_1',
              'title': 'Edit app/lib/main.dart',
              'kind': 'edit',
            },
            'options': <Object?>[
              <String, Object?>{
                'optionId': 'allow-once',
                'name': 'Allow once',
                'kind': 'allow_once',
              },
              <String, Object?>{
                'optionId': 'reject-once',
                'name': 'Reject',
                'kind': 'reject_once',
              },
            ],
          },
        }),
      );

      await Future<void>.delayed(Duration.zero);

      expect(outgoing, hasLength(1));
      expect(outgoing.single['id'], equals('perm-42'));
      expect(
        outgoing.single['result'],
        equals(<String, Object?>{
          'outcome': <String, Object?>{
            'outcome': 'selected',
            'optionId': 'allow-once',
          },
        }),
      );

      await client.close();
      await incoming.close();
    });

    test('propagates JSON-RPC auth error with isAuthRequired = true', () async {
      final incoming = StreamController<String>();
      final client = AcpClient(
        peer: JsonRpcPeer(incomingLines: incoming.stream, writeLine: (_) {}),
      );

      final future = client.newSession(cwd: '/tmp');
      incoming.add(
        jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': 1,
          'error': <String, Object?>{
            'code': AcpErrorCodes.authRequired,
            'message': 'Authentication required',
          },
        }),
      );

      await expectLater(
        future,
        throwsA(
          isA<AcpRpcException>()
              .having((e) => e.error.code, 'code', AcpErrorCodes.authRequired)
              .having((e) => e.isAuthRequired, 'isAuthRequired', isTrue),
        ),
      );

      await client.close();
      await incoming.close();
    });

    test('handles setConfigOption and logs raw wire frames', () async {
      final incoming = StreamController<String>();
      final client = AcpClient(
        peer: JsonRpcPeer(incomingLines: incoming.stream, writeLine: (_) {}),
      );
      final wireLogs = <AcpWireLogEntry>[];
      final logSub = client.wireLogs.listen(wireLogs.add);

      final future = client.setConfigOption(
        sessionId: 'sess-1',
        configId: 'model',
        value: 'gemini-4-carbon',
      );
      incoming.add(
        jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': 1,
          'result': <String, Object?>{
            'configOptions': <Object?>[
              <String, Object?>{
                'id': 'model',
                'name': 'Model',
                'category': 'model',
                'type': 'select',
                'currentValue': 'gemini-4-carbon',
                'options': <Object?>[
                  <String, Object?>{
                    'value': 'gemini-4-carbon',
                    'name': 'Gemini 4 Carbon',
                  },
                ],
              },
            ],
          },
        }),
      );

      final result = await future;
      expect(
        result.configOptions.single.currentValue,
        equals('gemini-4-carbon'),
      );
      expect(
        wireLogs.map((l) => l.direction),
        equals([AcpWireDirection.outgoing, AcpWireDirection.incoming]),
      );

      await logSub.cancel();
      await client.close();
      await incoming.close();
    });

    test(
      'fails pending requests cleanly when stream closes unexpectedly',
      () async {
        final incoming = StreamController<String>();
        final client = AcpClient(
          peer: JsonRpcPeer(incomingLines: incoming.stream, writeLine: (_) {}),
        );

        final future = client.initialize();
        await incoming.close();

        await expectLater(future, throwsA(isA<AcpTransportException>()));
        await client.close();
      },
    );

    test(
      'parses recorded edit_file permission request diff, options, and command preview',
      () {
        final editReq = PermissionRequest.fromJson(<String, Object?>{
          'sessionId': 'sess-m2',
          'toolCall': <String, Object?>{
            'toolCallId': 'call_1770231510496807735',
            'name': 'edit_file',
            'kind': 'edit',
            'title': 'File hello.txt',
            'locations': <Object?>[
              <String, Object?>{'path': 'C:/workspace/hello.txt'},
            ],
            'content': <Object?>[
              <String, Object?>{
                'type': 'diff',
                'path': r'C:\workspace\hello.txt',
                'oldText': 'world',
                'newText': 'polyglot',
              },
            ],
          },
          'options': <Object?>[
            <String, Object?>{
              'optionId': 'allow',
              'name': 'Allow',
              'kind': 'allow_once',
            },
            <String, Object?>{
              'optionId': 'allow_always',
              'name': 'Allow in workspace',
              'kind': 'allow_always',
            },
            <String, Object?>{
              'optionId': 'deny',
              'name': 'Deny',
              'kind': 'reject_once',
            },
          ],
        });

        expect(editReq.toolName, equals('edit_file'));
        expect(editReq.primaryAllowOption?.optionId, equals('allow'));
        expect(
          editReq.primaryAllowAlwaysOption?.optionId,
          equals('allow_always'),
        );
        expect(editReq.primaryRejectOption?.optionId, equals('deny'));
        expect(editReq.locations.single.path, equals('C:/workspace/hello.txt'));
        expect(editReq.primaryDiff?.oldText, equals('world'));
        expect(editReq.primaryDiff?.newText, equals('polyglot'));

        final cmdReq = PermissionRequest.fromJson(<String, Object?>{
          'sessionId': 'sess-m2',
          'toolCall': <String, Object?>{
            'toolCallId': 'call_cmd',
            'name': 'run_command',
            'kind': 'execute',
            'title': 'echo ok',
            'rawInput': <String, Object?>{'CommandLine': 'echo ok'},
          },
          'options': const <Object?>[],
        });
        expect(cmdReq.commandPreview, equals('echo ok'));
      },
    );

    test(
      'parses terminal tool content and dynamic thought_level config options',
      () async {
        final termMinimal = ToolCallContent.fromJson(<String, Object?>{
          'type': 'terminal',
          'terminalId': 'term-1',
        });
        expect(termMinimal, isA<ToolCallTerminalContent>());
        expect((termMinimal as ToolCallTerminalContent).terminalId, 'term-1');

        final termRich = ToolCallContent.fromJson(<String, Object?>{
          'type': 'terminal',
          'terminalId': 'term-2',
          'command': 'flutter test',
          'output': '\x1B[32mAll tests passed!\x1B[0m',
          'exitCode': 0,
        }) as ToolCallTerminalContent;
        expect(termRich.command, equals('flutter test'));
        expect(termRich.output, contains('All tests passed!'));
        expect(termRich.exitCode, equals(0));

        final incoming = StreamController<String>();
        final client = AcpClient(
          peer: JsonRpcPeer(incomingLines: incoming.stream, writeLine: (_) {}),
        );
        final fut = client.setConfigOption(
          sessionId: 'sess-1',
          configId: 'thought_level',
          value: 'xhigh',
        );
        incoming.add(
          jsonEncode(<String, Object?>{
            'jsonrpc': '2.0',
            'id': 1,
            'result': <String, Object?>{
              'configOptions': <Object?>[
                <String, Object?>{
                  'id': 'thought_level',
                  'name': 'Thinking Level',
                  'category': 'thought_level',
                  'type': 'select',
                  'currentValue': 'xhigh',
                  'options': <Object?>[
                    <String, Object?>{'value': 'low', 'name': 'Low'},
                    <String, Object?>{'value': 'medium', 'name': 'Medium'},
                    <String, Object?>{'value': 'high', 'name': 'High'},
                    <String, Object?>{'value': 'xhigh', 'name': 'Extra'},
                  ],
                },
              ],
            },
          }),
        );
        final res = await fut;
        expect(res.configOptions.single.currentLabel, equals('Extra'));

        // Recorded live agy acp `update_steps` tool_call payload (name + args/rawInput)
        final updateSteps =
            SessionUpdate.fromJson(<String, Object?>{
                  'sessionUpdate': 'tool_call',
                  'toolCallId': 'call_steps_1',
                  'name': 'update_steps',
                  'kind': 'other',
                  'status': 'completed',
                  'title': 'Run update_steps',
                  'args': <String, Object?>{
                    'steps': <Object?>[
                      <String, Object?>{
                        'status': 'done',
                        'title': 'Say hello',
                      },
                      <String, Object?>{
                        'status': 'in_progress',
                        'title': 'Edit hello.txt',
                      },
                    ],
                  },
                })
                as ToolCallStartUpdate;
        expect(updateSteps.name, equals('update_steps'));
        expect(updateSteps.rawInput, isA<Map<Object?, Object?>>());

        await client.close();
        await incoming.close();
      },
    );

    test(
      'parses recorded live Grok Build initialize payload with _meta.agentVersion',
      () {
        final init = InitializeResult.fromJson(<String, Object?>{
          'protocolVersion': 1,
          'agentCapabilities': <String, Object?>{
            'loadSession': true,
            'promptCapabilities': <String, Object?>{
              'image': true,
              'audio': false,
              'embeddedContext': true,
            },
            'mcpCapabilities': <String, Object?>{'http': true, 'sse': true},
            'sessionCapabilities': <String, Object?>{
              'list': <String, Object?>{},
              'resume': <String, Object?>{},
              'close': <String, Object?>{},
            },
            'auth': <String, Object?>{},
          },
          'authMethods': <Object?>[
            <String, Object?>{
              'id': 'grok.com',
              'name': 'Grok',
              'description': 'Sign in with Grok',
            },
          ],
          '_meta': <String, Object?>{
            'agentVersion': '1.0.104',
            'grokShell': true,
          },
        });

        expect(init.protocolVersion, equals(1));
        expect(init.agentInfo, isNull);
        expect(init.resolvedVersion, equals('1.0.104'));
        expect(init.agentCapabilities.loadSession, isTrue);
        expect(init.agentCapabilities.promptCapabilities.image, isTrue);
        expect(init.agentCapabilities.promptCapabilities.embeddedContext, isTrue);
        expect(init.agentCapabilities.mcpCapabilities.http, isTrue);
        expect(init.agentCapabilities.sessionCapabilities.resume, isTrue);
        expect(init.agentCapabilities.supportsLogout, isFalse);
        expect(init.authMethods.single.id, equals('grok.com'));
      },
    );

    test(
      'bridges Grok _x.ai/ask_user_question onto elicitation handler and replies with accepted/cancelled outcome',
      () async {
        final incoming = StreamController<String>();
        final outgoing = <Map<String, Object?>>[];
        var replyAction = ElicitationAction.accept;

        final client = AcpClient(
          peer: JsonRpcPeer(
            incomingLines: incoming.stream,
            writeLine: (line) =>
                outgoing.add(jsonDecode(line) as Map<String, Object?>),
          ),
          onElicitationRequest: (req) async {
            expect(req.isFormMode, isTrue);
            final props = req.requestedSchema?['properties'] as Map<Object?, Object?>;
            expect(props.keys, containsAll(['Favorite color?', 'Favorite fruits?']));
            if (replyAction != ElicitationAction.accept) {
              return const ElicitationResponse.cancel();
            }
            return const ElicitationResponse.accept(<String, Object?>{
              'Favorite color?': 'Red (Recommended)',
              'Favorite fruits?': ['Apple', 'Banana'],
            });
          },
        );

        incoming.add(
          jsonEncode(<String, Object?>{
            'jsonrpc': '2.0',
            'id': 7,
            'method': '_x.ai/ask_user_question',
            'params': <String, Object?>{
              'sessionId': 'grok-sess-1',
              'toolCallId': 'call-q-1',
              'questions': <Object?>[
                <String, Object?>{
                  'question': 'Favorite color?',
                  'options': <Object?>[
                    <String, Object?>{
                      'label': 'Red (Recommended)',
                      'description': 'Warm primary',
                    },
                    <String, Object?>{'label': 'Blue'},
                  ],
                  'multiSelect': false,
                },
                <String, Object?>{
                  'question': 'Favorite fruits?',
                  'options': <Object?>[
                    <String, Object?>{'label': 'Apple'},
                    <String, Object?>{'label': 'Banana'},
                  ],
                  'multiSelect': true,
                },
              ],
            },
          }),
        );

        await Future<void>.delayed(Duration.zero);
        expect(outgoing, hasLength(1));
        expect(outgoing.single['id'], equals(7));
        expect(
          outgoing.single['result'],
          equals(<String, Object?>{
            'outcome': 'accepted',
            'answers': <String, Object?>{
              'Favorite color?': 'Red (Recommended)',
              'Favorite fruits?': 'Apple, Banana',
            },
          }),
        );

        // Cancelled flow returns {outcome: "cancelled"}
        replyAction = ElicitationAction.cancel;
        incoming.add(
          jsonEncode(<String, Object?>{
            'jsonrpc': '2.0',
            'id': 8,
            'method': '_x.ai/ask_user_question',
            'params': <String, Object?>{
              'sessionId': 'grok-sess-1',
              'toolCallId': 'call-q-2',
              'questions': <Object?>[
                <String, Object?>{'question': 'Favorite color?'},
                <String, Object?>{'question': 'Favorite fruits?'},
              ],
            },
          }),
        );
        await Future<void>.delayed(Duration.zero);
        expect(outgoing, hasLength(2));
        expect(
          outgoing.last['result'],
          equals(<String, Object?>{'outcome': 'cancelled'}),
        );

        await client.close();
        await incoming.close();
      },
    );
  });
}
