import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_reducer.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/session/user_question.dart';

void main() {
  group('PendingQuestionPrompt parsing & formatting', () {
    test('parses live Antigravity ask_question payload and extracts (Recommended)', () {
      final now = DateTime.utc(2026, 12, 6, 9, 40);
      final prompt = PendingQuestionPrompt.tryFromAskQuestionTool(
        toolCallId: 'call_ask_1',
        name: 'ask_question',
        title: 'Run ask_question',
        rawInput: const {
          'questions': [
            {
              'question': 'Which one would you like me to install?',
              'is_multi_select': false,
              'options': [
                '(Recommended) Microsoft PowerToys — official Microsoft suite with Light Switch',
                'Auto Dark Mode — lightweight, dedicated app',
              ],
            },
          ],
        },
        now: now,
      );

      expect(prompt, isNotNull);
      expect(prompt!.mode, QuestionReplyMode.followUpPrompt);
      expect(prompt.questions, hasLength(1));

      final q = prompt.questions.first;
      expect(q.question, 'Which one would you like me to install?');
      expect(q.isMultiSelect, isFalse);
      expect(q.allowOther, isTrue);
      expect(q.options, hasLength(2));
      expect(q.options[0].isRecommended, isTrue);
      expect(
        q.options[0].label,
        'Microsoft PowerToys — official Microsoft suite with Light Switch',
      );
      expect(q.options[1].isRecommended, isFalse);

      // Single-question follow-up answer formatting
      final reply = prompt.formatFollowUpPrompt({
        q.id: UserQuestionAnswer(selectedValues: [q.options[0].value]),
      });
      expect(
        reply,
        'Microsoft PowerToys — official Microsoft suite with Light Switch',
      );
    });

    test('strips Antigravity duplicated fallback bullet block while preserving prose', () {
      final now = DateTime.utc(2026, 12, 6, 9, 40);
      final prompt = PendingQuestionPrompt.tryFromAskQuestionTool(
        toolCallId: 'call_ask_2',
        name: 'ask_question',
        title: 'Run ask_question',
        rawInput: const {
          'questions': [
            {
              'question': 'What is your favorite color?',
              'options': ['Red', 'Blue'],
              'is_multi_select': false,
            },
          ],
        },
        now: now,
      )!;

      // Pure duplicated fallback text strips to empty
      expect(
        prompt.stripDuplicateFallbackText(
          '\nWhat is your favorite color?\n- [1] Red\n- [2] Blue\n',
        ),
        isEmpty,
      );

      // Explanatory prose before the duplicated block is preserved intact
      expect(
        prompt.stripDuplicateFallbackText(
          'Before styling the theme, I need one quick preference.\n\n'
          'What is your favorite color?\n- [1] Red\n- [2] Blue\n',
        ),
        'Before styling the theme, I need one quick preference.',
      );
    });

    test('parses Codex ACP form elicitation with companion _note field and builds wire response', () {
      final now = DateTime.utc(2026, 12, 6, 9, 40);
      final req = ElicitationRequest.fromJson(const {
        'sessionId': 'sess-1',
        'toolCallId': 'item-42',
        'mode': 'form',
        'message': 'Codex needs your input to continue.',
        'requestedSchema': {
          'type': 'object',
          'required': ['pkg'],
          'properties': {
            'pkg': {
              'type': 'string',
              'title': 'Which package manager should I use?',
              'description': 'Package manager',
              'oneOf': [
                {
                  'const': 'pnpm',
                  'title': 'pnpm',
                  'description': 'Fast disk-efficient installs',
                },
                {'const': 'npm', 'title': 'npm'},
                {
                  'const': 'None of the above',
                  'title': 'None of the above',
                  'description': 'Provide a different answer in the note field.',
                },
              ],
              '_meta': {
                'codex': {'isOther': true, 'isSecret': false},
              },
            },
            'pkg_note': {
              'type': 'string',
              'title': 'Additional answer or note',
              '_meta': {
                'codex': {
                  'questionId': 'pkg',
                  'role': 'user_note',
                  'isSecret': false,
                },
              },
            },
          },
        },
      });

      final prompt = PendingQuestionPrompt.fromElicitationRequest(
        req,
        now: now,
      );
      expect(prompt.mode, QuestionReplyMode.elicitationForm);
      // Companion `_note` field folds into parent question instead of creating 2nd question
      expect(prompt.questions, hasLength(1));

      final q = prompt.questions.first;
      expect(q.id, 'pkg');
      expect(q.header, 'Package manager');
      expect(q.noteFieldId, 'pkg_note');
      expect(q.otherSentinelValue, 'None of the above');
      expect(q.allowOther, isTrue);
      // Synthetic "None of the above" folded into inline Other...
      expect(q.options.map((o) => o.value).toList(), ['pnpm', 'npm']);

      // Selecting a standard option
      expect(
        prompt.buildElicitationContent({
          'pkg': const UserQuestionAnswer(selectedValues: ['pnpm']),
        }),
        {'pkg': 'pnpm'},
      );

      // Typing a custom "Other" answer sets sentinel + companion note field
      expect(
        prompt.buildElicitationContent({
          'pkg': const UserQuestionAnswer(customText: 'bun'),
        }),
        {'pkg': 'None of the above', 'pkg_note': 'bun'},
      );
    });

    test('SessionReducer suppresses ask_question tool row & duplicated text and keeps card active after end_turn', () {
      var seq = 0;
      String nextId() => 'e-${++seq}';
      final now = DateTime.utc(2026, 12, 6, 9, 45);
      var state = const SessionSnapshot(
        id: 's1',
        agentProfileId: 'agy',
        workspacePath: '',
      );

      state = SessionReducer.startPrompt(
        state,
        text: 'Can you install this for me?',
        entryId: nextId(),
        now: now,
      ).state;

      state = SessionReducer.reduceUpdate(
        state,
        const ToolCallStartUpdate(
          toolCallId: 'call_ask_99',
          name: 'ask_question',
          title: 'Run ask_question',
          kind: 'other',
          status: ToolCallStatus.inProgress,
          rawInput: {
            'questions': [
              {
                'question': 'Which tool should I install?',
                'options': ['(Recommended) PowerToys', 'Auto Dark Mode'],
                'is_multi_select': false,
              },
            ],
          },
        ),
        now: now,
        nextEntryId: nextId,
      ).state;

      state = SessionReducer.reduceUpdate(
        state,
        const ToolCallPatchUpdate(
          toolCallId: 'call_ask_99',
          name: 'ask_question',
          status: ToolCallStatus.pending,
        ),
        now: now,
        nextEntryId: nextId,
      ).state;

      state = SessionReducer.reduceUpdate(
        state,
        const AgentMessageChunkUpdate(
          content: TextContent(
            '\nWhich tool should I install?\n'
            '- [1] (Recommended) PowerToys\n'
            '- [2] Auto Dark Mode\n',
          ),
        ),
        now: now,
        nextEntryId: nextId,
      ).state;

      final finished = SessionReducer.finishPrompt(
        state,
        result: const SessionPromptResult(stopReason: StopReason.endTurn),
        now: now,
      );
      state = finished.state;

      // Zero raw tool call rows and zero duplicated fallback text
      expect(state.entries.whereType<ToolCallEntry>(), isEmpty);
      expect(state.entries.whereType<AssistantMessageEntry>(), isEmpty);
      expect(state.pendingQuestion, isNotNull);
      expect(state.activityState, AgentActivityState.needsPermission);

      // Sending follow-up prompt clears pendingQuestion cleanly
      state = SessionReducer.startPrompt(
        state,
        text: 'PowerToys',
        entryId: nextId(),
        now: now.add(const Duration(seconds: 5)),
      ).state;
      expect(state.pendingQuestion, isNull);
    });

    test('AcpClient handles elicitation/create and elicitation/complete end-to-end', () async {
      final incoming = StreamController<String>();
      final outgoing = <String>[];
      final peer = JsonRpcPeer(
        incomingLines: incoming.stream,
        writeLine: outgoing.add,
      );
      final client = AcpClient(
        peer: peer,
        onElicitationRequest: (req) async {
          expect(req.isUrlMode, isTrue);
          expect(req.url, 'https://auth.openai.com/codex/device');
          return const ElicitationResponse.accept();
        },
      );
      addTearDown(() async {
        await client.close();
        await incoming.close();
      });

      final completed = <String>[];
      client.elicitationCompletions.listen((ev) => completed.add(ev.elicitationId));

      incoming.add(
        '{"jsonrpc":"2.0","id":7,"method":"elicitation/create","params":{'
        '"mode":"url","elicitationId":"el-1","url":"https://auth.openai.com/codex/device",'
        '"message":"Enter code: ABCD-1234"}}',
      );
      incoming.add(
        '{"jsonrpc":"2.0","method":"elicitation/complete","params":{"elicitationId":"el-1"}}',
      );

      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(outgoing, isNotEmpty);
      expect(outgoing.first, contains('"action":"accept"'));
      expect(completed, ['el-1']);
    });

    test('parses Antigravity elicitation/create q1 + q1_other (single & multi-select) without extra question step', () {
      final now = DateTime.utc(2026, 12, 6, 10, 50);

      // Single-select with q1_other
      final singleReq = ElicitationRequest.fromJson(const {
        'sessionId': 's-agy',
        'toolCallId': 'call_11896441715780893445',
        'mode': 'form',
        'message': 'The agent has a question.',
        'requestedSchema': {
          'type': 'object',
          'properties': {
            'q1': {
              'type': 'string',
              'title': 'Which morning drink do you prefer?',
              'oneOf': [
                {'const': '1', 'title': '(Recommended) Coffee'},
                {'const': '2', 'title': 'Tea'},
              ],
            },
            'q1_other': {
              'type': 'string',
              'title': 'Other',
              'description':
                  'Optional free-form answer to: Which morning drink do you prefer?',
            },
          },
        },
      });
      final singlePrompt = PendingQuestionPrompt.fromElicitationRequest(
        singleReq,
        now: now,
      );
      expect(singlePrompt.questions, hasLength(1));
      expect(singlePrompt.questions.first.id, 'q1');
      expect(singlePrompt.questions.first.noteFieldId, 'q1_other');
      expect(singlePrompt.questions.first.allowOther, isTrue);
      expect(singlePrompt.questions.first.options[0].isRecommended, isTrue);
      expect(singlePrompt.questions.first.options[0].label, 'Coffee');

      // Standard choice -> {"q1": "1"}
      expect(
        singlePrompt.buildElicitationContent({
          'q1': const UserQuestionAnswer(selectedValues: ['1']),
        }),
        {'q1': '1'},
      );
      // Custom Other -> {"q1_other": "Matcha"} (no bogus Codex sentinel!)
      expect(
        singlePrompt.buildElicitationContent({
          'q1': const UserQuestionAnswer(customText: 'Matcha'),
        }),
        {'q1_other': 'Matcha'},
      );

      // Multi-select array + q1_other
      final multiReq = ElicitationRequest.fromJson(const {
        'sessionId': 's-agy',
        'toolCallId': 'call_15037180477999376910',
        'mode': 'form',
        'message': 'The agent has a question.',
        'requestedSchema': {
          'type': 'object',
          'properties': {
            'q1': {
              'type': 'array',
              'title': 'Which 2 fruits do you like?',
              'items': {
                'anyOf': [
                  {'const': '1', 'title': 'Apple'},
                  {'const': '2', 'title': 'Banana'},
                  {'const': '3', 'title': 'Cherry'},
                ],
              },
            },
            'q1_other': {
              'type': 'string',
              'title': 'Other',
            },
          },
        },
      });
      final multiPrompt = PendingQuestionPrompt.fromElicitationRequest(
        multiReq,
        now: now,
      );
      expect(multiPrompt.questions, hasLength(1));
      expect(multiPrompt.questions.first.isMultiSelect, isTrue);
      expect(
        multiPrompt.buildElicitationContent({
          'q1': const UserQuestionAnswer(
            selectedValues: ['1', '3'],
            customText: 'Mango',
          ),
        }),
        {
          'q1': ['1', '3'],
          'q1_other': 'Mango',
        },
      );
    });

    test('completed tool_call_update does not reopen answered ask_question or downgrade live elicitation', () {
      var seq = 0;
      String nextId() => 'e-${++seq}';
      final now = DateTime.utc(2026, 12, 6, 10, 50);
      var state = const SessionSnapshot(
        id: 's1',
        agentProfileId: 'agy',
        workspacePath: '',
        status: SessionStatus.running,
      );

      // Live elicitation/create sets elicitationForm
      final livePrompt = PendingQuestionPrompt.fromElicitationRequest(
        ElicitationRequest.fromJson(const {
          'toolCallId': 'call_same',
          'mode': 'form',
          'message': 'The agent has a question.',
          'requestedSchema': {
            'type': 'object',
            'properties': {
              'q1': {
                'type': 'string',
                'title': 'Pick one',
                'oneOf': [
                  {'const': '1', 'title': 'A'},
                ],
              },
            },
          },
        }),
        now: now,
      );
      state = SessionReducer.setPendingQuestion(
        state,
        prompt: livePrompt,
        now: now,
      ).state;

      // Pending patch with same toolCallId must NOT downgrade elicitationForm -> followUpPrompt
      state = SessionReducer.reduceUpdate(
        state,
        const ToolCallPatchUpdate(
          toolCallId: 'call_same',
          name: 'ask_question',
          status: ToolCallStatus.pending,
          rawInput: {
            'questions': [
              {'question': 'Pick one', 'options': ['A']},
            ],
          },
        ),
        now: now,
        nextEntryId: nextId,
      ).state;
      expect(state.pendingQuestion?.mode, QuestionReplyMode.elicitationForm);

      // Completed patch clears / never reopens pendingQuestion
      state = SessionReducer.clearPendingQuestion(state).state;
      state = SessionReducer.reduceUpdate(
        state,
        const ToolCallPatchUpdate(
          toolCallId: 'call_same',
          name: 'ask_question',
          status: ToolCallStatus.completed,
          rawInput: {
            'questions': [
              {'question': 'Pick one', 'options': ['A']},
            ],
          },
        ),
        now: now,
        nextEntryId: nextId,
      ).state;
      expect(state.pendingQuestion, isNull);
    });

    test(
      'delayed tool_call(ask_question) arriving after elicitation/create never downgrades live elicitation',
      () {
        var seq = 0;
        String nextId() => 'e-${++seq}';
        final now = DateTime.utc(2026, 12, 8, 16, 19);
        var state = const SessionSnapshot(
          id: 's-agy',
          agentProfileId: 'agy',
          workspacePath: '',
          status: SessionStatus.running,
        );

        // 1. Live `elicitation/create` arrives and runs synchronously before
        // queued `session/update` stream events.
        final livePrompt = PendingQuestionPrompt.fromElicitationRequest(
          ElicitationRequest.fromJson(const {
            'elicitationId': 'elicit-4',
            'toolCallId': 'call_16980383484201086890',
            'mode': 'form',
            'message': 'The agent has 3 questions.',
            'requestedSchema': {
              'type': 'object',
              'properties': {
                'q1': {
                  'type': 'string',
                  'title': 'Which date cutoff?',
                  'oneOf': [
                    {'const': '1', 'title': '(Recommended) Before Monday'},
                    {'const': '2', 'title': 'Older than 7 days'},
                  ],
                },
                'q1_other': {'type': 'string', 'title': 'Other'},
                'q2': {
                  'type': 'string',
                  'title': 'What should be removed?',
                  'oneOf': [
                    {'const': '1', 'title': '(Recommended) Remove matching'},
                  ],
                },
                'q2_other': {'type': 'string', 'title': 'Other'},
                'q3': {
                  'type': 'array',
                  'title': 'Which exceptions?',
                  'items': {
                    'anyOf': [
                      {'const': '1', 'title': '(Recommended) Skip current'},
                      {'const': '2', 'title': 'Skip dirty'},
                    ],
                  },
                },
                'q3_other': {'type': 'string', 'title': 'Other'},
              },
            },
          }),
          now: now,
        );
        state = SessionReducer.setPendingQuestion(
          state,
          prompt: livePrompt,
          now: now,
        ).state;
        expect(state.pendingQuestion?.mode, QuestionReplyMode.elicitationForm);

        // 2. Queued `tool_call(ask_question)` arrives one microtask later.
        state = SessionReducer.reduceUpdate(
          state,
          const ToolCallStartUpdate(
            toolCallId: 'call_16980383484201086890',
            name: 'ask_question',
            title: 'Run ask_question',
            status: ToolCallStatus.inProgress,
            rawInput: {
              'questions': [
                {
                  'question': 'Which date cutoff?',
                  'options': ['(Recommended) Before Monday'],
                  'is_multi_select': false,
                },
              ],
            },
          ),
          now: now,
          nextEntryId: nextId,
        ).state;

        expect(state.pendingQuestion?.mode, QuestionReplyMode.elicitationForm);
        expect(state.pendingQuestion?.id, 'elicit-4');
        expect(state.pendingQuestion?.questions.map((q) => q.id), [
          'q1',
          'q2',
          'q3',
        ]);
        expect(state.entries.whereType<ToolCallEntry>(), isEmpty);

        // 3. Queued `tool_call_update(ask_question)` with different toolCallId
        // from `elicitationId` also must not downgrade the live elicitation.
        state = SessionReducer.reduceUpdate(
          state,
          const ToolCallPatchUpdate(
            toolCallId: 'call_16980383484201086890',
            name: 'ask_question',
            status: ToolCallStatus.pending,
            rawInput: {
              'questions': [
                {
                  'question': 'Which date cutoff?',
                  'options': ['(Recommended) Before Monday'],
                },
              ],
            },
          ),
          now: now,
          nextEntryId: nextId,
        ).state;

        expect(state.pendingQuestion?.mode, QuestionReplyMode.elicitationForm);
        expect(
          state.pendingQuestion!.buildElicitationContent(const {
            'q1': UserQuestionAnswer(selectedValues: ['1']),
            'q2': UserQuestionAnswer(selectedValues: ['1']),
            'q3': UserQuestionAnswer(selectedValues: ['1']),
          }),
          {
            'q1': '1',
            'q2': '1',
            'q3': ['1'],
          },
        );
      },
    );
  });
}
