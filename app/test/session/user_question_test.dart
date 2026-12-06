import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_reducer.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/session/user_question.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/question/question_prompt_card.dart';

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

    testWidgets(
      'QuestionPromptCard upgrades smoothly when same toolCallId transitions from tool_call (q_0) to elicitation/create (q1)',
      (tester) async {
        final now = DateTime.utc(2026, 12, 6, 10, 50);
        final toolPrompt = PendingQuestionPrompt.tryFromAskQuestionTool(
          toolCallId: 'call_shared_id',
          name: 'ask_question',
          title: 'Run ask_question',
          rawInput: const {
            'questions': [
              {
                'question': 'Which morning drink do you prefer?',
                'options': ['(Recommended) Coffee', 'Tea'],
              },
            ],
          },
          now: now,
        )!;
        final elicitPrompt = PendingQuestionPrompt.fromElicitationRequest(
          ElicitationRequest.fromJson(const {
            'toolCallId': 'call_shared_id',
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
                'q1_other': {'type': 'string', 'title': 'Other'},
              },
            },
          }),
          now: now,
        );

        final notifier = ValueNotifier<PendingQuestionPrompt>(toolPrompt);
        addTearDown(notifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.light,
              accentId: 'supernova',
            ),
            home: Scaffold(
              body: ValueListenableBuilder<PendingQuestionPrompt>(
                valueListenable: notifier,
                builder: (context, prompt, _) => QuestionPromptCard(
                  prompt: prompt,
                  onSubmit: (_) {},
                  onDismiss: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Coffee'), findsOneWidget);

        // Live upgrade with SAME prompt.id but different question ID (`q_0` -> `q1`)
        notifier.value = elicitPrompt;
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Coffee'), findsOneWidget);
        expect(find.text('Other — type your own answer…'), findsOneWidget);
        expect(find.text('Decline'), findsOneWidget);
      },
    );

    test('extractFromGenUiText parses Codex inline ask_user_input_v2 multi_select and strips raw token', () {
      final now = DateTime.utc(2026, 12, 6, 11, 0);
      const raw =
          'Select all that apply:\n\n'
          'ṆgenuiÖ{"ask_user_input_v2":{"questions":[{"question":"Which of these animals are mammals?",'
          '"options":["Dolphin","Bat","Penguin","Shark"],"type":"multi_select",'
          '"free_text_placeholder":"Add a comment (optional)"}]}}Ộ';

      final extracted = PendingQuestionPrompt.extractFromGenUiText(
        raw,
        id: 'genui-1',
        now: now,
      );
      expect(extracted, isNotNull);
      expect(extracted!.cleanedText, 'Select all that apply:');

      final prompt = extracted.prompt;
      expect(prompt.mode, QuestionReplyMode.followUpPrompt);
      expect(prompt.questions, hasLength(1));

      final q = prompt.questions.first;
      expect(q.question, 'Which of these animals are mammals?');
      expect(q.isMultiSelect, isTrue);
      expect(q.allowOther, isTrue);
      expect(q.customPlaceholder, 'Add a comment (optional)');
      expect(q.options.map((o) => o.label).toList(), [
        'Dolphin',
        'Bat',
        'Penguin',
        'Shark',
      ]);

      expect(
        prompt.formatFollowUpPrompt({
          q.id: const UserQuestionAnswer(
            selectedValues: ['Dolphin', 'Bat'],
            customText: 'Also whales',
          ),
        }),
        'Dolphin, Bat, Also whales',
      );
    });

    test('SessionReducer.finishPrompt promotes inline genui multi_select into pendingQuestion', () {
      var seq = 0;
      String nextId() => 'e-${++seq}';
      final now = DateTime.utc(2026, 12, 6, 11, 2);
      var state = const SessionSnapshot(
        id: 's-codex',
        agentProfileId: 'codex',
        workspacePath: '',
      );

      state = SessionReducer.startPrompt(
        state,
        text: 'Give me 4 choices where I can choose more than 1',
        entryId: nextId(),
        now: now,
      ).state;

      state = SessionReducer.reduceUpdate(
        state,
        const AgentMessageChunkUpdate(
          content: TextContent(
            'Select all that apply:\n\n'
            'ṆgenuiÖ{"ask_user_input_v2":{"questions":[{"question":"Which of these animals are mammals?",'
            '"options":["Dolphin","Bat","Penguin","Shark"],"type":"multi_select",'
            '"free_text_placeholder":"Add a comment (optional)"}]}}Ộ',
          ),
        ),
        now: now,
        nextEntryId: nextId,
      ).state;

      state = SessionReducer.finishPrompt(
        state,
        result: const SessionPromptResult(stopReason: StopReason.endTurn),
        now: now,
      ).state;

      expect(state.pendingQuestion, isNotNull);
      expect(state.pendingQuestion!.questions.single.isMultiSelect, isTrue);
      expect(state.pendingQuestion!.questions.single.options, hasLength(4));
      expect(state.activityState, AgentActivityState.needsPermission);

      final assistantEntries = state.entries.whereType<AssistantMessageEntry>().toList();
      expect(assistantEntries, hasLength(1));
      expect(assistantEntries.single.text, 'Select all that apply:');
    });

    test('fromElicitationRequest enables allowOther even without Codex isOther/_note metadata', () {
      final now = DateTime.utc(2026, 12, 6, 11, 5);
      final req = ElicitationRequest.fromJson(const {
        'sessionId': 's-codex',
        'toolCallId': 'call-no-other',
        'mode': 'form',
        'message': 'Pick a framework',
        'requestedSchema': {
          'type': 'object',
          'required': ['fw'],
          'properties': {
            'fw': {
              'type': 'string',
              'title': 'Which framework do you prefer?',
              'oneOf': [
                {'const': 'flutter', 'title': 'Flutter'},
                {'const': 'react', 'title': 'React'},
              ],
            },
          },
        },
      });
      final prompt = PendingQuestionPrompt.fromElicitationRequest(
        req,
        now: now,
      );
      expect(prompt.questions.single.allowOther, isTrue);
      expect(
        prompt.buildElicitationContent({
          'fw': const UserQuestionAnswer(customText: 'Svelte'),
        }),
        {'fw': 'Svelte'},
      );
    });

    testWidgets('QuestionPromptCard distinguishes Decline from Cancel and displays custom Other placeholder', (tester) async {
      final now = DateTime.utc(2026, 12, 6, 11, 8);
      final extracted = PendingQuestionPrompt.extractFromGenUiText(
        'ṆgenuiÖ{"ask_user_input_v2":{"questions":[{"question":"Which of these animals are mammals?",'
        '"options":["Dolphin","Bat","Penguin","Shark"],"type":"multi_select",'
        '"free_text_placeholder":"Add a comment (optional)"}]}}Ộ',
        id: 'genui-ui',
        now: now,
      )!;

      var declined = false;
      var dismissed = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'orbit',
          ),
          home: Scaffold(
            body: QuestionPromptCard(
              prompt: extracted.prompt,
              onSubmit: (_) {},
              onDismiss: () => dismissed = true,
              onDecline: () => declined = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Other — Add a comment (optional)'), findsOneWidget);
      expect(find.text('Decline'), findsOneWidget);

      await tester.tap(find.text('Decline'));
      await tester.pumpAndSettle();
      expect(declined, isTrue);
      expect(dismissed, isFalse);

      await tester.tap(find.byTooltip('Cancel (Esc)'));
      await tester.pumpAndSettle();
      expect(dismissed, isTrue);
    });

    test('UserQuestionOption.fromRawLabel parses trailing (Recommended) while keeping raw wire value', () {
      final opt = UserQuestionOption.fromRawLabel(
        'Option A (Recommended)',
        value: 'Option A (Recommended)',
      );
      expect(opt.isRecommended, isTrue);
      expect(opt.label, 'Option A');
      expect(opt.value, 'Option A (Recommended)');
    });
  });
}
