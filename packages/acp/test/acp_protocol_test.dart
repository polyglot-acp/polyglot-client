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

    test(
      'parses goal_update notifications and routes controlGoal with legacy fallback',
      () async {
        final goalUpdate =
            SessionUpdate.fromJson(<String, Object?>{
                  'sessionUpdate': 'goal_update',
                  'goal': <String, Object?>{
                    'status': 'active',
                    'objective': 'Ship M4 preview hub',
                    'tokenBudget': 100000,
                    'tokensUsed': 25000,
                    'timeUsedSeconds': 42,
                  },
                })
                as GoalUpdate;
        expect(goalUpdate.goal.status, equals(GoalStatus.active));
        expect(goalUpdate.goal.objective, equals('Ship M4 preview hub'));
        expect(goalUpdate.goal.tokenProgress, closeTo(0.25, 0.001));

        final incoming = StreamController<String>();
        final outgoing = <Map<String, Object?>>[];
        final client = AcpClient(
          peer: JsonRpcPeer(
            incomingLines: incoming.stream,
            writeLine: (line) {
              final msg = jsonDecode(line) as Map<String, Object?>;
              outgoing.add(msg);
              final id = msg['id'];
              final method = msg['method'];
              if (method == '_session/goal') {
                // Simulate older Codex server only implementing legacy alias.
                incoming.add(
                  jsonEncode(<String, Object?>{
                    'jsonrpc': '2.0',
                    'id': id,
                    'error': <String, Object?>{
                      'code': AcpErrorCodes.methodNotFound,
                      'message': 'Method not found',
                    },
                  }),
                );
              } else if (method == '_codex/session/goal_control') {
                incoming.add(
                  jsonEncode(<String, Object?>{
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': <String, Object?>{
                      'goal': <String, Object?>{
                        'status': 'paused',
                        'objective': 'Ship M4 preview hub',
                        'tokens_used': 30000,
                        'token_budget': 100000,
                      },
                    },
                  }),
                );
              }
            },
          ),
        );

        final result = await client.controlGoal(
          sessionId: 'sess-goal',
          action: 'pause',
        );
        expect(outgoing.map((m) => m['method']), [
          '_session/goal',
          '_codex/session/goal_control',
        ]);
        expect(result.accepted, isTrue);
        expect(result.snapshot?.status, equals(GoalStatus.paused));
        expect(result.snapshot?.tokensUsed, equals(30000));
        expect(result.snapshot?.tokenProgress, closeTo(0.30, 0.001));

        await client.close();
        await incoming.close();
      },
    );

    test(
      'returns accepted=true with null snapshot when _session/goal replies with empty {} (codex-acp)',
      () async {
        final incoming = StreamController<String>();
        final outgoing = <Map<String, Object?>>[];
        final client = AcpClient(
          peer: JsonRpcPeer(
            incomingLines: incoming.stream,
            writeLine: (line) {
              final msg = jsonDecode(line) as Map<String, Object?>;
              outgoing.add(msg);
              incoming.add(
                jsonEncode(<String, Object?>{
                  'jsonrpc': '2.0',
                  'id': msg['id'],
                  'result': const <String, Object?>{},
                }),
              );
            },
          ),
        );

        final res = await client.controlGoal(
          sessionId: 'sess-codex-empty',
          action: 'clear',
        );
        expect(outgoing.single['method'], equals('_session/goal'));
        expect(res.accepted, isTrue);
        expect(res.snapshot, isNull);

        await client.close();
        await incoming.close();
      },
    );

    test(
      'forwards Grok _x.ai/session_notification goal_updated with infra_paused, elapsed_ms, and pause_message',
      () async {
        final incoming = StreamController<String>();
        final client = AcpClient(
          peer: JsonRpcPeer(incomingLines: incoming.stream, writeLine: (_) {}),
        );
        final updates = <SessionUpdateEvent>[];
        final sub = client.updates.listen(updates.add);

        incoming.add(
          jsonEncode(<String, Object?>{
            'jsonrpc': '2.0',
            'method': '_x.ai/session_notification',
            'params': <String, Object?>{
              'sessionId': 'grok-sess-42',
              'update': <String, Object?>{
                'sessionUpdate': 'goal_updated',
                'status': 'infra_paused',
                'tokens_used': 18450,
                'token_budget': 200000,
                'elapsed_ms': 42600,
                'pause_message': 'Waiting for backend capacity',
              },
            },
          }),
        );
        await Future<void>.delayed(Duration.zero);

        expect(updates, hasLength(1));
        expect(updates.single.sessionId, equals('grok-sess-42'));
        final goalUpdate = updates.single.update as GoalUpdate;
        expect(goalUpdate.goal.status, equals(GoalStatus.paused));
        expect(goalUpdate.goal.tokensUsed, equals(18450));
        expect(goalUpdate.goal.tokenBudget, equals(200000));
        expect(goalUpdate.goal.timeUsedSeconds, equals(43));
        expect(
          goalUpdate.goal.reason,
          equals('Waiting for backend capacity'),
        );

        await sub.cancel();
        await client.close();
        await incoming.close();
      },
    );

    test(
      'parses SessionInfoUpdate _meta.jetbrains.air.goal (set & explicit null clear) and AvailableCommand _meta',
      () {
        final activeInfo =
            SessionUpdate.fromJson(<String, Object?>{
                  'sessionUpdate': 'session_info_update',
                  'title': 'Autonomous refactor',
                  '_meta': <String, Object?>{
                    'jetbrains': <String, Object?>{
                      'air': <String, Object?>{
                        'goal': <String, Object?>{
                          'status': 'active',
                          'objective': 'Refactor auth pipeline',
                          'tokensUsed': 4000,
                          'tokenBudget': 80000,
                        },
                      },
                    },
                  },
                })
                as SessionInfoUpdate;
        expect(activeInfo.title, equals('Autonomous refactor'));
        expect(activeInfo.hasGoalMeta, isTrue);
        expect(activeInfo.goal?.status, equals(GoalStatus.active));
        expect(activeInfo.goal?.objective, equals('Refactor auth pipeline'));

        final clearInfo =
            SessionUpdate.fromJson(<String, Object?>{
                  'sessionUpdate': 'session_info_update',
                  '_meta': <String, Object?>{
                    'jetbrains': <String, Object?>{
                      'air': <String, Object?>{'goal': null},
                    },
                  },
                })
                as SessionInfoUpdate;
        expect(clearInfo.hasGoalMeta, isTrue);
        expect(clearInfo.goal, isNull);

        final plainInfo =
            SessionUpdate.fromJson(<String, Object?>{
                  'sessionUpdate': 'session_info_update',
                  'title': 'Plain title',
                })
                as SessionInfoUpdate;
        expect(plainInfo.hasGoalMeta, isFalse);
        expect(plainInfo.goal, isNull);

        final cmd = AvailableCommand.fromJson(<String, Object?>{
          'name': 'bundled:imagine',
          'description': 'Generate images',
          '_meta': <String, Object?>{
            'scope': 'bundled',
            'path': '/home/.grok/bundled/skills/imagine/SKILL.md',
          },
        });
        expect(cmd.meta?['scope'], equals('bundled'));
        expect(cmd.toJson()['_meta'], equals(cmd.meta));
      },
    );

    test(
      'parses Codex _meta.terminal_output_delta, _meta.terminal_output, and _meta.terminal_exit on tool_call_update',
      () {
        final deltaPatch =
            SessionUpdate.fromJson(<String, Object?>{
                  'sessionUpdate': 'tool_call_update',
                  'toolCallId': 'call_exec_1',
                  'status': 'in_progress',
                  '_meta': <String, Object?>{
                    'terminal_output_delta': <String, Object?>{
                      'terminal_id': 'term-exec-1',
                      'data': 'Running tests...\n',
                    },
                  },
                })
                as ToolCallPatchUpdate;
        expect(deltaPatch.terminalMetaId, equals('term-exec-1'));
        expect(deltaPatch.terminalOutputDelta, equals('Running tests...\n'));
        expect(deltaPatch.terminalExitCode, isNull);

        final outputPatch =
            SessionUpdate.fromJson(<String, Object?>{
                  'sessionUpdate': 'tool_call_update',
                  'toolCallId': 'call_exec_1',
                  '_meta': <String, Object?>{
                    'terminal_output': <String, Object?>{
                      'terminal_id': 'term-exec-1',
                      'data': 'All passed!\n',
                    },
                  },
                })
                as ToolCallPatchUpdate;
        expect(outputPatch.terminalMetaId, equals('term-exec-1'));
        expect(outputPatch.terminalOutputDelta, equals('All passed!\n'));

        final exitPatch =
            SessionUpdate.fromJson(<String, Object?>{
                  'sessionUpdate': 'tool_call_update',
                  'toolCallId': 'call_exec_1',
                  'status': 'completed',
                  '_meta': <String, Object?>{
                    'terminal_exit': <String, Object?>{
                      'terminal_id': 'term-exec-1',
                      'exit_code': 0,
                    },
                  },
                })
                as ToolCallPatchUpdate;
        expect(exitPatch.terminalMetaId, equals('term-exec-1'));
        expect(exitPatch.terminalExitCode, equals(0));
      },
    );

    test(
      'forwards Grok _x.ai/session/update goal_updated (planning/budget_limited), subagent lifecycle, turn_completed usage, and AIR message phase',
      () async {
        final incoming = StreamController<String>();
        final client = AcpClient(
          peer: JsonRpcPeer(incomingLines: incoming.stream, writeLine: (_) {}),
        );
        final updates = <SessionUpdateEvent>[];
        final sub = client.updates.listen(updates.add);

        void push(String method, Map<String, Object?> update) {
          incoming.add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'method': method,
              'params': <String, Object?>{
                'sessionId': 'grok-sess-live',
                'update': update,
              },
            }),
          );
        }

        push('_x.ai/session/update', <String, Object?>{
          'sessionUpdate': 'goal_updated',
          'objective': 'Smoke test goal',
          'status': 'active',
          'phase': 'executing',
          'planning': true,
          'tokens_used': 51311,
          'elapsed_ms': 57864,
          'total_worker_rounds': 1,
          'total_verify_rounds': 0,
          'last_event': 'goal_created',
        });
        push('_x.ai/session/update', <String, Object?>{
          'sessionUpdate': 'subagent_spawned',
          'subagent_id': 'sub-1',
          'description': 'goal plan writer',
        });
        push('_x.ai/session/update', <String, Object?>{
          'sessionUpdate': 'subagent_finished',
          'subagent_id': 'sub-1',
          'status': 'completed',
          'tokens_used': 51311,
        });
        push('_x.ai/session/update', <String, Object?>{
          'sessionUpdate': 'turn_completed',
          'prompt_id': 'p-1',
          'stop_reason': 'end_turn',
          'elapsed_ms': 108089,
          'usage': <String, Object?>{
            'inputTokens': 327602,
            'outputTokens': 2072,
            'totalTokens': 329674,
            'cachedReadTokens': 280832,
            'cacheCreationTokens': 128,
            'reasoningTokens': 1264,
          },
        });
        push('session/update', <String, Object?>{
          'sessionUpdate': 'agent_message_chunk',
          'messageId': 'msg-final',
          'content': <String, Object?>{'type': 'text', 'text': 'Done.'},
          '_meta': <String, Object?>{
            'jetbrains': <String, Object?>{
              'air': <String, Object?>{'phase': 'final_answer'},
            },
          },
        });
        push('_x.ai/session/update', <String, Object?>{
          'sessionUpdate': 'goal_updated',
          'status': 'budget_limited',
        });
        await Future<void>.delayed(Duration.zero);

        expect(updates, hasLength(6));
        final g1 = (updates[0].update as GoalUpdate).goal;
        expect(g1.status, equals(GoalStatus.active));
        expect(g1.phase, equals('planning'));
        expect(g1.tokensUsed, equals(51311));
        expect(g1.timeUsedSeconds, equals(58));
        expect(g1.workerRounds, equals(1));

        final subStart = updates[1].update as SubagentActivityUpdate;
        expect(subStart.isActive, isTrue);
        expect(subStart.description, equals('goal plan writer'));

        final subEnd = updates[2].update as SubagentActivityUpdate;
        expect(subEnd.isActive, isFalse);
        expect(subEnd.tokensUsed, equals(51311));

        final turnDone = updates[3].update as TurnCompletedUpdate;
        expect(turnDone.stopReason, equals(StopReason.endTurn));
        expect(turnDone.elapsedMs, equals(108089));
        expect(turnDone.usage?.inputTokens, equals(327602));
        expect(turnDone.usage?.outputTokens, equals(2072));
        expect(turnDone.usage?.cachedReadTokens, equals(280832));
        expect(turnDone.usage?.cachedWriteTokens, equals(128));
        expect(turnDone.usage?.thoughtTokens, equals(1264));

        final chunk = updates[4].update as AgentMessageChunkUpdate;
        expect(chunk.phase, equals('final_answer'));

        final gLimited = (updates[5].update as GoalUpdate).goal;
        expect(gLimited.status, equals(GoalStatus.limited));

        final activeStatus =
            SessionUpdate.fromJson(<String, Object?>{
                  'sessionUpdate': 'session_info_update',
                  '_meta': <String, Object?>{
                    'codex': <String, Object?>{
                      'threadStatus': <String, Object?>{'type': 'active'},
                    },
                  },
                })
                as SessionInfoUpdate;
        expect(activeStatus.threadStatus, equals('active'));
        final idleStatus =
            SessionUpdate.fromJson(<String, Object?>{
                  'sessionUpdate': 'session_info_update',
                  '_meta': <String, Object?>{
                    'codex': <String, Object?>{
                      'threadStatus': <String, Object?>{'type': 'idle'},
                    },
                  },
                })
                as SessionInfoUpdate;
        expect(idleStatus.threadStatus, equals('idle'));

        await sub.cancel();
        await client.close();
        await incoming.close();
      },
    );

    test(
      'parses sessionCapabilities.steer and routes steerPrompt with method-not-found fallback',
      () async {
        final capsDefault = SessionCapabilities.fromJson(const <String, Object?>{
          'steer': <String, Object?>{},
        });
        expect(capsDefault.steer, isTrue);
        expect(capsDefault.steerMethod, isNull);

        final capsCustom = SessionCapabilities.fromJson(const <String, Object?>{
          'steer': <String, Object?>{'method': '_custom/steer'},
        });
        expect(capsCustom.steer, isTrue);
        expect(capsCustom.steerMethod, equals('_custom/steer'));

        final capsMeta = SessionCapabilities.fromJson(const <String, Object?>{
          '_meta': <String, Object?>{'midTurnSteer': true},
        });
        expect(capsMeta.steer, isTrue);

        final incoming = StreamController<String>();
        final outgoing = <Map<String, Object?>>[];
        final peer = JsonRpcPeer(
          incomingLines: incoming.stream,
          writeLine: (line) => outgoing.add(
            (jsonDecode(line) as Map<Object?, Object?>).cast<String, Object?>(),
          ),
        );
        final client = AcpClient(peer: peer);

        // 1. Accepted steer RPC returns true.
        final okFuture = client.steerPrompt(
          sessionId: 'sess-1',
          prompt: const [TextContent('Focus on unit tests instead')],
        );
        await Future<void>.delayed(Duration.zero);
        expect(outgoing.last['method'], equals('session/steer'));
        final reqId1 = outgoing.last['id'];
        incoming.add(
          jsonEncode(<String, Object?>{
            'jsonrpc': '2.0',
            'id': reqId1,
            'result': <String, Object?>{'accepted': true},
          }),
        );
        expect(await okFuture, isTrue);

        // 2. Method-not-found (-32601) returns false cleanly so callers fall back.
        final missFuture = client.steerPrompt(
          sessionId: 'sess-1',
          prompt: const [TextContent('Fallback test')],
          method: '_custom/steer',
        );
        await Future<void>.delayed(Duration.zero);
        expect(outgoing.last['method'], equals('_custom/steer'));
        final reqId2 = outgoing.last['id'];
        incoming.add(
          jsonEncode(<String, Object?>{
            'jsonrpc': '2.0',
            'id': reqId2,
            'error': <String, Object?>{
              'code': AcpErrorCodes.methodNotFound,
              'message': 'Method not found',
            },
          }),
        );
        expect(await missFuture, isFalse);

        await client.close();
        await incoming.close();
      },
    );

    test(
      'preserves strict FIFO wire order across notifications, incoming requests, and RPC responses in the same burst',
      () async {
        final incoming = StreamController<String>();
        final outgoing = <Map<String, Object?>>[];
        final timeline = <String>[];
        final elicitationGate = Completer<ElicitationResponse>();

        final peer = JsonRpcPeer(
          incomingLines: incoming.stream,
          writeLine: (line) => outgoing.add(
            (jsonDecode(line) as Map<Object?, Object?>).cast<String, Object?>(),
          ),
        );
        final client = AcpClient(
          peer: peer,
          onElicitationRequest: (req) {
            timeline.add('elicitation/create:${req.toolCallId}');
            return elicitationGate.future;
          },
        );
        final updateSub = client.updates.listen((ev) {
          switch (ev.update) {
            case ToolCallStartUpdate(:final toolCallId):
              timeline.add('tool_call:$toolCallId');
            case ToolCallPatchUpdate(:final toolCallId):
              timeline.add('tool_call_update:$toolCallId');
            case AgentMessageChunkUpdate():
              timeline.add('agent_message_chunk');
            default:
              timeline.add(ev.update.runtimeType.toString());
          }
        });

        final promptFuture = client
            .prompt(
              sessionId: 'sess-fifo',
              prompt: const [TextContent('Clean old worktrees')],
            )
            .then((res) {
              timeline.add('prompt:${res.stopReason.name}');
              return res;
            });
        await Future<void>.delayed(Duration.zero);
        final promptId = outgoing.last['id'];

        // Emit all 5 frames in one synchronous burst (same chunk as stdout).
        incoming
          ..add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'method': 'session/update',
              'params': <String, Object?>{
                'sessionId': 'sess-fifo',
                'update': <String, Object?>{
                  'sessionUpdate': 'tool_call',
                  'toolCallId': 'call_1',
                  'name': 'ask_question',
                  'status': 'in_progress',
                  'title': 'Run ask_question',
                },
              },
            }),
          )
          ..add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'method': 'session/update',
              'params': <String, Object?>{
                'sessionId': 'sess-fifo',
                'update': <String, Object?>{
                  'sessionUpdate': 'tool_call_update',
                  'toolCallId': 'call_1',
                  'name': 'ask_question',
                  'status': 'pending',
                },
              },
            }),
          )
          ..add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'id': 'elicit-4',
              'method': 'elicitation/create',
              'params': <String, Object?>{
                'sessionId': 'sess-fifo',
                'toolCallId': 'call_1',
                'mode': 'form',
                'message': 'Pick cutoff',
                'requestedSchema': <String, Object?>{
                  'type': 'object',
                  'properties': <String, Object?>{
                    'q1': <String, Object?>{'type': 'string', 'title': 'Q1'},
                  },
                },
              },
            }),
          )
          ..add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'method': 'session/update',
              'params': <String, Object?>{
                'sessionId': 'sess-fifo',
                'update': <String, Object?>{
                  'sessionUpdate': 'agent_message_chunk',
                  'content': <String, Object?>{'type': 'text', 'text': 'Done.'},
                },
              },
            }),
          )
          ..add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'id': promptId,
              'result': <String, Object?>{'stopReason': 'end_turn'},
            }),
          );

        final res = await promptFuture;
        expect(res.stopReason, equals(StopReason.endTurn));
        expect(timeline, equals([
          'tool_call:call_1',
          'tool_call_update:call_1',
          'elicitation/create:call_1',
          'agent_message_chunk',
          'prompt:endTurn',
        ]));

        elicitationGate.complete(const ElicitationResponse.cancel());
        await Future<void>.delayed(Duration.zero);
        await updateSub.cancel();
        await client.close();
        await incoming.close();
      },
    );

    test(
      'never blocks subsequent frames while waiting on interactive or non-standard vendor requests',
      () async {
        final incoming = StreamController<String>();
        final outgoing = <Map<String, Object?>>[];
        final standardWait = Completer<ElicitationResponse>();
        final customVendorWait = Completer<Map<String, Object?>>();
        final seenEvents = <String>[];

        final peer = JsonRpcPeer(
          incomingLines: incoming.stream,
          writeLine: (line) => outgoing.add(
            (jsonDecode(line) as Map<Object?, Object?>).cast<String, Object?>(),
          ),
        );
        // Non-standard vendor interactive RPC that is not on any whitelist.
        peer.registerRequestHandler('_vendor/custom_user_prompt', (req) {
          seenEvents.add('vendor_request_started:${req.id}');
          return customVendorWait.future;
        });

        final client = AcpClient(
          peer: peer,
          onElicitationRequest: (req) {
            seenEvents.add('elicitation_started:${req.elicitationId}');
            return standardWait.future;
          },
        );
        final updateSub = client.updates.listen((ev) {
          if (ev.update is AgentMessageChunkUpdate) {
            seenEvents.add('update_after_waits');
          }
        });
        final completeSub = client.elicitationCompletions.listen((ev) {
          seenEvents.add('elicitation_complete:${ev.elicitationId}');
        });

        incoming
          ..add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'id': 'req-std',
              'method': 'elicitation/create',
              'params': <String, Object?>{
                'sessionId': 'sess-wait',
                'elicitationId': 'e-1',
                'mode': 'form',
                'message': 'Wait for human',
              },
            }),
          )
          ..add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'id': 'req-vendor',
              'method': '_vendor/custom_user_prompt',
              'params': <String, Object?>{'prompt': 'Non-standard prompt'},
            }),
          )
          ..add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'method': 'session/update',
              'params': <String, Object?>{
                'sessionId': 'sess-wait',
                'update': <String, Object?>{
                  'sessionUpdate': 'agent_message_chunk',
                  'content': <String, Object?>{'type': 'text', 'text': 'Still flowing'},
                },
              },
            }),
          )
          ..add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'method': 'elicitation/complete',
              'params': <String, Object?>{'elicitationId': 'e-1'},
            }),
          );

        await Future<void>.delayed(Duration.zero);

        // Both waiting requests started in FIFO order, and later notifications
        // flowed right through without deadlocking.
        expect(seenEvents, equals([
          'elicitation_started:e-1',
          'vendor_request_started:req-vendor',
          'update_after_waits',
          'elicitation_complete:e-1',
        ]));

        // Completing both long-running handlers later still replies cleanly.
        standardWait.complete(
          const ElicitationResponse.accept(<String, Object?>{'q1': '1'}),
        );
        customVendorWait.complete(const <String, Object?>{'ok': true});
        await Future<void>.delayed(Duration.zero);

        expect(
          outgoing.where((m) => m['id'] == 'req-std').single['result'],
          isNotNull,
        );
        expect(
          outgoing.where((m) => m['id'] == 'req-vendor').single['result'],
          equals(const <String, Object?>{'ok': true}),
        );

        await updateSub.cancel();
        await completeSub.cancel();
        await client.close();
        await incoming.close();
      },
    );

    test(
      'drains trailing notifications before EOF resolves done and drops queued frames on explicit close',
      () async {
        final incoming = StreamController<String>();
        final client = AcpClient(
          peer: JsonRpcPeer(incomingLines: incoming.stream, writeLine: (_) {}),
        );
        final timeline = <String>[];
        final sub = client.updates.listen((ev) {
          if (ev.update is AgentMessageChunkUpdate) {
            final text =
                ((ev.update as AgentMessageChunkUpdate).content as TextContent)
                    .text;
            timeline.add('chunk:$text');
          }
        });
        final doneFuture = client.done.then((_) => timeline.add('done'));

        incoming
          ..add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'method': 'session/update',
              'params': <String, Object?>{
                'sessionId': 'sess-eof',
                'update': <String, Object?>{
                  'sessionUpdate': 'agent_message_chunk',
                  'content': <String, Object?>{'type': 'text', 'text': 'tail-1'},
                },
              },
            }),
          )
          ..add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'method': 'session/update',
              'params': <String, Object?>{
                'sessionId': 'sess-eof',
                'update': <String, Object?>{
                  'sessionUpdate': 'agent_message_chunk',
                  'content': <String, Object?>{'type': 'text', 'text': 'tail-2'},
                },
              },
            }),
          );
        unawaited(incoming.close());

        await doneFuture;
        expect(timeline, equals(['chunk:tail-1', 'chunk:tail-2', 'done']));
        await sub.cancel();

        // Explicit close immediately discards unread queued frames without throwing.
        final incoming2 = StreamController<String>();
        final client2 = AcpClient(
          peer: JsonRpcPeer(incomingLines: incoming2.stream, writeLine: (_) {}),
        );
        final dropped = <SessionUpdateEvent>[];
        final sub2 = client2.updates.listen(dropped.add);
        incoming2.add(
          jsonEncode(<String, Object?>{
            'jsonrpc': '2.0',
            'method': 'session/update',
            'params': <String, Object?>{
              'sessionId': 'sess-close',
              'update': <String, Object?>{
                'sessionUpdate': 'agent_message_chunk',
                'content': <String, Object?>{'type': 'text', 'text': 'stale'},
              },
            },
          }),
        );
        await client2.close();
        await Future<void>.delayed(Duration.zero);
        expect(dropped, isEmpty);
        await sub2.cancel();
        await incoming2.close();
      },
    );
  });
}
