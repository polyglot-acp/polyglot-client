import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

Widget _wrap({
  required Widget child,
  Brightness brightness = Brightness.dark,
  Size surfaceSize = const Size(800, 600),
}) => MaterialApp(
  theme: buildPolyglotTheme(brightness: brightness, accentId: 'supernova'),
  home: MediaQuery(
    data: MediaQueryData(size: surfaceSize),
    child: Scaffold(
      body: Align(alignment: Alignment.topLeft, child: child),
    ),
  ),
);

void main() {
  group('PolyglotToolPresenter — Family 1: Session Portals', () {
    test(
      'presents polyglot_create_session from real LocalApiService JSON result with friendly nodeLabel',
      () {
        final p = PolyglotToolPresenter.present(
          title: 'mcp__polyglot_app__polyglot_create_session',
          kind: 'other',
          rawInput: const <String, Object?>{
            'projectId': 'proj_demo',
            'agentId': 'codex',
            'title': 'Auth Cleanup',
            'nodeId': 'node-studio-1',
            'nodeName': 'Mac Studio',
          },
          rawOutput: <String, Object?>{
            'content': <Object?>[
              <String, Object?>{
                'type': 'text',
                'text': jsonEncode(<String, Object?>{
                  'ok': true,
                  'session': <String, Object?>{
                    'id': 'sess_demo0001abcdef',
                    'title': 'Auth Cleanup',
                    'agentId': 'codex',
                  },
                }),
              },
            ],
          },
        );

        expect(p, isNotNull);
        expect(p!.canonicalToolName, 'polyglot_create_session');
        expect(p.category, PolyglotToolCategory.sessionPortal);
        expect(p.badgeLabel, 'SESSION');
        expect(p.title, 'Created session');
        expect(p.summary, 'Auth Cleanup · @Mac Studio');
        expect(p.hasNavigablePortal, isTrue);
        expect(
          p.portalTarget,
          const PolyglotSessionPortalTarget(
            sessionId: 'sess_demo0001abcdef',
            nodeId: 'node-studio-1',
            nodeLabel: 'Mac Studio',
            displayTitle: 'Auth Cleanup',
          ),
        );
        expect(p.portalTarget!.effectiveNodeLabel, 'Mac Studio');
        expect(p.metadataChips, containsAll(<String>['codex', '@Mac Studio']));
      },
    );

    test(
      'presents polyglot_send_to_session across agy PascalCase wrapper and queued output',
      () {
        final p = PolyglotToolPresenter.present(
          title: 'call_mcp_tool',
          kind: 'other',
          rawInput: const <String, Object?>{
            'ServerName': 'polyglot_app',
            'ToolName': 'polyglot_send_to_session',
            'Arguments': <String, Object?>{
              'sessionId': 'sess_worker_42',
              'prompt': 'Run unit tests on auth module',
              'waitForTurn': true,
            },
          },
          outputText: jsonEncode(const <String, Object?>{
            'ok': true,
            'dispatched': true,
            'queued': true,
            'session': <String, Object?>{
              'id': 'sess_worker_42',
              'title': 'Worker Auth Tests',
            },
          }),
        );

        expect(p, isNotNull);
        expect(p!.canonicalToolName, 'polyglot_send_to_session');
        expect(p.category, PolyglotToolCategory.sessionPortal);
        expect(p.title, 'Sent to session');
        expect(p.summary, 'Worker Auth Tests');
        expect(p.portalTarget?.sessionId, 'sess_worker_42');
        expect(p.portalTarget?.displayTitle, 'Worker Auth Tests');
        expect(p.metadataChips, containsAll(<String>['queued', 'waited']));
      },
    );

    test('presents polyglot_read_session with branchId and entry count', () {
      final p = PolyglotToolPresenter.present(
        title: 'polyglot_app:polyglot_read_session',
        rawInput: const <String, Object?>{
          'id': 'sess_review_01',
          'scope': 'branch',
          'branchId': 'br_codex_01',
          'tailTurns': 8,
        },
        rawOutput: const <String, Object?>{
          'ok': true,
          'totalTurns': 12,
          'session': <String, Object?>{
            'id': 'sess_review_01',
            'title': 'API Migration',
          },
          'entries': <Object?>[
            <String, Object?>{'id': 'e1'},
            <String, Object?>{'id': 'e2'},
          ],
        },
      );

      expect(p, isNotNull);
      expect(p!.canonicalToolName, 'polyglot_read_session');
      expect(p.title, 'Read session');
      expect(p.summary, 'API Migration');
      expect(p.portalTarget?.sessionId, 'sess_review_01');
      expect(p.portalTarget?.branchId, 'br_codex_01');
      expect(p.metadataChips, containsAll(<String>['2 entries', 'br_codex_01']));
    });

    test(
      'presents polyglot_read_session_diffs with diffCount and sessionTitle',
      () {
        final p = PolyglotToolPresenter.present(
          title: 'mcp_polyglot_app_polyglot_read_session_diffs',
          rawInput: const <String, Object?>{'id': 'sess_diff_99'},
          rawOutput: const <String, Object?>{
            'ok': true,
            'sessionId': 'sess_diff_99',
            'sessionTitle': 'Parser Refactor',
            'diffCount': 3,
            'diffs': <Object?>[],
          },
        );

        expect(p, isNotNull);
        expect(p!.canonicalToolName, 'polyglot_read_session_diffs');
        expect(p.title, 'Read session diffs');
        expect(p.summary, 'Parser Refactor');
        expect(p.portalTarget?.sessionId, 'sess_diff_99');
        expect(p.metadataChips, contains('3 diffs'));
      },
    );

    test('presents polyglot_branch_fanout and polyglot_branch_peek portals', () {
      final fanout = PolyglotToolPresenter.present(
        title: 'polyglot_app__polyglot_branch_fanout',
        rawInput: const <String, Object?>{
          'sessionId': 'sess_main_1',
          'targets': <Object?>[
            <String, Object?>{'agentProfileId': 'codex'},
            'agy',
          ],
          'returnPolicy': 'manual',
        },
        rawOutput: const <String, Object?>{
          'ok': true,
          'sessionId': 'sess_main_1',
          'branches': <Object?>[
            <String, Object?>{
              'branchId': 'br_fan_001',
              'agentProfileId': 'codex',
            },
          ],
        },
      );
      expect(fanout, isNotNull);
      expect(fanout!.category, PolyglotToolCategory.sessionPortal);
      expect(fanout.badgeLabel, 'BRANCH');
      expect(fanout.summary, 'codex, agy');
      expect(fanout.portalTarget?.sessionId, 'sess_main_1');
      expect(fanout.portalTarget?.branchId, 'br_fan_001');

      final peek = PolyglotToolPresenter.present(
        title: 'polyglot_branch_peek',
        rawInput: const <String, Object?>{
          'Arguments': <String, Object?>{
            'sessionId': 'sess_main_1',
            'readBranchId': 'br_peer_007',
          },
        },
      );
      expect(peek, isNotNull);
      expect(peek!.category, PolyglotToolCategory.sessionPortal);
      expect(peek.title, 'Peeked branch');
      expect(peek.portalTarget?.sessionId, 'sess_main_1');
      expect(peek.portalTarget?.branchId, 'br_peer_007');
    });
  });

  group('PolyglotToolPresenter — Family 2: UI & Reasoning Controls', () {
    test('presents polyglot_set_ui_mode success, unchanged, and error states', () {
      final studio = PolyglotToolPresenter.present(
        title: 'polyglot_app__polyglot_set_ui_mode',
        rawInput: const <String, Object?>{'mode': 'studio'},
        rawOutput: const <String, Object?>{
          'ok': true,
          'uiMode': 'studio',
          'previous': 'room',
          'changed': true,
        },
      );
      expect(studio, isNotNull);
      expect(studio!.category, PolyglotToolCategory.uiControl);
      expect(studio.title, 'UI Mode · STUDIO');
      expect(studio.summary, 'from ROOM');
      expect(studio.isError, isFalse);
      expect(studio.hasNavigablePortal, isFalse);

      final room = PolyglotToolPresenter.present(
        title: 'polyglot_set_ui_mode',
        rawInput: const <String, Object?>{'mode': 'room'},
      );
      expect(room?.title, 'UI Mode · ROOM');

      final failed = PolyglotToolPresenter.present(
        title: 'polyglot_set_ui_mode',
        rawInput: const <String, Object?>{'mode': 'studio'},
        rawOutput: const <String, Object?>{
          'ok': false,
          'reason': 'unsupported',
        },
      );
      expect(failed?.isError, isTrue);
      expect(failed?.title, 'UI Mode · Unsupported');
      expect(failed?.summary, 'unsupported');
    });

    test(
      'presents polyglot_set_cot_visibility for hidden, visible, query, and error states',
      () {
        final hidden = PolyglotToolPresenter.present(
          title: 'mcp__polyglot_app__polyglot_set_cot_visibility',
          rawInput: const <String, Object?>{'visible': false},
          rawOutput: const <String, Object?>{
            'ok': true,
            'showChainOfThought': false,
            'previous': true,
            'changed': true,
          },
        );
        expect(hidden, isNotNull);
        expect(hidden!.category, PolyglotToolCategory.uiControl);
        expect(hidden.title, 'CoT · Hidden');
        expect(hidden.summary, isNull);
        expect(hidden.isError, isFalse);

        final visible = PolyglotToolPresenter.present(
          title: 'polyglot_set_cot_visibility',
          rawInput: const <String, Object?>{'visible': true},
        );
        expect(visible?.title, 'CoT · Visible');

        final query = PolyglotToolPresenter.present(
          title: 'polyglot_set_cot_visibility',
          rawOutput: const <String, Object?>{
            'ok': true,
            'showChainOfThought': true,
            'changed': false,
          },
        );
        expect(query?.title, 'CoT · Visible');
        expect(query?.summary, 'unchanged');

        final failed = PolyglotToolPresenter.present(
          title: 'polyglot_set_cot_visibility',
          rawOutput: const <String, Object?>{
            'ok': false,
            'error': 'session_not_ready',
          },
        );
        expect(failed?.isError, isTrue);
        expect(failed?.title, 'CoT · Failed');
        expect(failed?.summary, 'session_not_ready');
      },
    );

    test(
      'presents polyglot_set_reasoning_effort aligned with TD-003 contract (success, unchanged, lower_bound_rejected, unsupported)',
      () {
        final changed = PolyglotToolPresenter.present(
          title: 'polyglot_set_reasoning_effort',
          rawInput: const <String, Object?>{'effort': 'high'},
          rawOutput: const <String, Object?>{
            'ok': true,
            'nodeId': 'node-studio-1',
            'sessionId': 'sess_demo_1',
            'optionId': 'reasoning_effort',
            'previous': 'medium',
            'current': 'high',
            'changed': true,
            'available': <String>['low', 'medium', 'high'],
          },
        );
        expect(changed, isNotNull);
        expect(changed!.category, PolyglotToolCategory.uiControl);
        expect(changed.title, 'Effort · high');
        expect(changed.summary, 'from medium');
        expect(changed.isError, isFalse);

        final unchanged = PolyglotToolPresenter.present(
          title: 'polyglot_set_reasoning_effort',
          rawInput: const <String, Object?>{'effort': 'high'},
          rawOutput: const <String, Object?>{
            'ok': true,
            'nodeId': 'node-studio-1',
            'sessionId': 'sess_demo_1',
            'optionId': 'reasoning_effort',
            'previous': 'high',
            'current': 'high',
            'changed': false,
            'available': <String>['medium', 'high'],
          },
        );
        expect(unchanged?.title, 'Effort · high');
        expect(unchanged?.summary, 'unchanged');
        expect(unchanged?.isError, isFalse);

        final rejected = PolyglotToolPresenter.present(
          title: 'polyglot_set_reasoning_effort',
          rawInput: const <String, Object?>{'effort': 'low'},
          rawOutput: const <String, Object?>{
            'ok': false,
            'nodeId': 'node-studio-1',
            'sessionId': 'sess_demo_1',
            'optionId': 'reasoning_effort',
            'reason': 'lower_bound_rejected',
            'previous': 'medium',
            'current': 'medium',
            'available': <String>['medium', 'high'],
          },
        );
        expect(rejected, isNotNull);
        expect(rejected!.isError, isTrue);
        expect(rejected.title, 'Effort · Lower-bound rejected');
        expect(rejected.summary, 'kept medium (requested low)');
        expect(
          rejected.metadataChips,
          containsAll(<String>['kept medium', 'requested low']),
        );

        final unsupported = PolyglotToolPresenter.present(
          title: 'polyglot_set_reasoning_effort',
          rawInput: const <String, Object?>{'effort': 'xhigh'},
          rawOutput: const <String, Object?>{
            'ok': false,
            'error': 'unsupported',
            'available': <String>[],
          },
        );
        expect(unsupported, isNotNull);
        expect(unsupported!.isError, isTrue);
        expect(unsupported.title, 'Effort · Unsupported');
        expect(unsupported.summary, 'requested xhigh');

        // LocalApiService shape: human `error` message alongside machine `code`
        final codeWithHumanError = PolyglotToolPresenter.present(
          title: 'polyglot_set_reasoning_effort',
          rawInput: const <String, Object?>{'effort': 'low'},
          rawOutput: const <String, Object?>{
            'ok': false,
            'code': 'lower_bound_rejected',
            'error': 'Cannot lower reasoning effort below medium',
            'current': 'medium',
          },
        );
        expect(codeWithHumanError, isNotNull);
        expect(codeWithHumanError!.isError, isTrue);
        expect(codeWithHumanError.title, 'Effort · Lower-bound rejected');
        expect(codeWithHumanError.summary, 'kept medium (requested low)');

        // MCP plain-text error envelope (`isError: true`) without JSON `ok`
        final mcpTextError = PolyglotToolPresenter.present(
          title: 'polyglot_set_reasoning_effort',
          rawInput: const <String, Object?>{'effort': 'high'},
          rawOutput: const <String, Object?>{
            'isError': true,
            'content': <Object?>[
              <String, Object?>{
                'type': 'text',
                'text': 'Reasoning effort unsupported',
              },
            ],
          },
        );
        expect(mcpTextError, isNotNull);
        expect(mcpTextError!.isError, isTrue);
        expect(mcpTextError.title, 'Effort · Rejected');

        final mcpCotError = PolyglotToolPresenter.present(
          title: 'polyglot_set_cot_visibility',
          rawInput: const <String, Object?>{'visible': false},
          rawOutput: const <String, Object?>{
            'isError': true,
            'content': <Object?>[
              <String, Object?>{
                'type': 'text',
                'text': 'CoT toggle rejected by host',
              },
            ],
          },
        );
        expect(mcpCotError, isNotNull);
        expect(mcpCotError!.isError, isTrue);
        expect(mcpCotError.title, 'CoT · Failed');
        expect(mcpCotError.summary, 'CoT toggle rejected by host');
      },
    );
  });

  group('PolyglotToolPresenter — Family 3: Phone-Use Controls (pu_*)', () {
    test('presents all 10 pu_* phone control actions with concise summaries', () {
      final cases =
          <
            String,
            ({
              Map<String, Object?> input,
              Map<String, Object?>? output,
              String expectedTitle,
              String expectedSummary,
            })
          >{
            'pu_screenshot': (
              input: const <String, Object?>{},
              output: const <String, Object?>{'width': 1080, 'height': 2400},
              expectedTitle: 'Screenshot',
              expectedSummary: '1080×2400',
            ),
            'pu_click': (
              input: const <String, Object?>{
                'x': 540,
                'y': 1220,
                'label': 'Send',
              },
              output: null,
              expectedTitle: 'Tap',
              expectedSummary: 'Send (540, 1220)',
            ),
            'pu_swipe': (
              input: const <String, Object?>{
                'startX': 500,
                'startY': 1800,
                'endX': 500,
                'endY': 600,
              },
              output: null,
              expectedTitle: 'Swipe',
              expectedSummary: '(500, 1800) → (500, 600)',
            ),
            'pu_type': (
              input: const <String, Object?>{'text': 'hello polyglot'},
              output: null,
              expectedTitle: 'Type text',
              expectedSummary: '"hello polyglot"',
            ),
            'pu_open_app': (
              input: const <String, Object?>{'appName': 'Settings'},
              output: null,
              expectedTitle: 'Open app',
              expectedSummary: 'Settings',
            ),
            'pu_batch': (
              input: const <String, Object?>{
                'actions': <Object?>[
                  <String, Object?>{'action': 'pu_open_app'},
                  <String, Object?>{'action': 'pu_click'},
                  <String, Object?>{'action': 'pu_type'},
                ],
              },
              output: null,
              expectedTitle: 'Phone batch',
              expectedSummary: '3 actions · open_app, click, type',
            ),
            'pu_ui_tree': (
              input: const <String, Object?>{},
              output: const <String, Object?>{'nodeCount': 42},
              expectedTitle: 'Inspect UI tree',
              expectedSummary: '42 nodes',
            ),
            'pu_key': (
              input: const <String, Object?>{'key': 'home'},
              output: null,
              expectedTitle: 'Press key',
              expectedSummary: 'HOME',
            ),
            'pu_list_apps': (
              input: const <String, Object?>{'query': 'mail'},
              output: const <String, Object?>{'count': 18},
              expectedTitle: 'List apps',
              expectedSummary: '18 apps',
            ),
            'pu_status': (
              input: const <String, Object?>{},
              output: const <String, Object?>{
                'model': 'Pixel 9',
                'state': 'ready',
                'foregroundApp': 'com.example.demo',
              },
              expectedTitle: 'Phone status',
              expectedSummary: 'Pixel 9 · ready',
            ),
          };

      for (final entry in cases.entries) {
        final p = PolyglotToolPresenter.present(
          title: 'mcp__polyglot_phone__${entry.key}',
          rawInput: entry.value.input,
          rawOutput: entry.value.output,
        );
        expect(p, isNotNull, reason: 'Expected match for ${entry.key}');
        expect(p!.canonicalToolName, entry.key);
        expect(p.category, PolyglotToolCategory.deviceControl);
        expect(p.badgeLabel, 'PHONE');
        expect(p.title, entry.value.expectedTitle);
        expect(p.summary, entry.value.expectedSummary);
        expect(p.hasNavigablePortal, isFalse);
      }
    });
  });

  group(
    'PolyglotToolPresenter — 3rd-party passthrough & anti-false-positive',
    () {
      test(
        'returns null for 3rd-party MCP tools, nested arg names, and extensionless file paths',
        () {
          const ignored = <String>[
            'github__create_issue',
            'chrome_devtools__take_screenshot',
            'figma__get_design_context',
            'gpu_click',
            'cpu_status',
            'my_polyglot_create_session_v2',
            'polyglot_list_nodes',
            'polyglot_search_sessions',
            'File /tmp/acme/mcp/polyglot_app/polyglot_create_session.json',
            '/usr/local/bin/pu_status',
            '~/bin/pu_click',
            './pu_screenshot',
            '../pu_status',
            r'C:\tools\pu_status',
            'usr/local/pu_status',
            'bash: echo polyglot_create_session',
          ];
          for (final title in ignored) {
            expect(
              PolyglotToolPresenter.present(title: title),
              isNull,
              reason: 'Should not classify "$title"',
            );
          }

          // 3rd-party call_mcp_tool whose Arguments body contains `name: polyglot_create_session`
          expect(
            PolyglotToolPresenter.present(
              title: 'call_mcp_tool',
              rawInput: const <String, Object?>{
                'ServerName': 'github',
                'ToolName': 'create_issue',
                'Arguments': <String, Object?>{
                  'name': 'polyglot_create_session',
                  'tool': 'pu_status',
                },
              },
            ),
            isNull,
          );

          // Generic tool without outer toolName whose nested Arguments contain `name`
          expect(
            PolyglotToolPresenter.present(
              title: 'custom_runner',
              rawInput: const <String, Object?>{
                'Arguments': <String, Object?>{
                  'name': 'polyglot_create_session',
                },
              },
            ),
            isNull,
          );

          // Direct 3rd-party / unclassified Polyglot tools with top-level `name`/`tool` args
          expect(
            PolyglotToolPresenter.present(
              title: 'github__create_label',
              rawInput: const <String, Object?>{'name': 'pu_status'},
            ),
            isNull,
          );
          expect(
            PolyglotToolPresenter.present(
              title: 'polyglot_add_project',
              rawInput: const <String, Object?>{
                'path': '/tmp/acme',
                'name': 'pu_status',
              },
            ),
            isNull,
          );
          expect(
            PolyglotToolPresenter.present(
              title: 'custom_runner',
              rawInput: const <String, Object?>{
                'tool': 'polyglot_create_session',
              },
            ),
            isNull,
          );

          // Inline filename previews in title do NOT prevent classification
          final inlineFileTitle = PolyglotToolPresenter.present(
            title: 'polyglot_send_to_session (Fix auth.dart)',
            rawInput: const <String, Object?>{'sessionId': 'sess_demo_file'},
          );
          expect(inlineFileTitle?.canonicalToolName, 'polyglot_send_to_session');
          final inlinePhoneTitle = PolyglotToolPresenter.present(
            title: 'pu_type "notes.txt"',
            rawInput: const <String, Object?>{'text': 'notes.txt'},
          );
          expect(inlinePhoneTitle?.canonicalToolName, 'pu_type');

          // Top-level fields take precedence over nested `metadata`/`meta`.
          final notShadowed = PolyglotToolPresenter.present(
            title: 'polyglot_set_reasoning_effort',
            rawInput: const <String, Object?>{'effort': 'low'},
            rawOutput: const <String, Object?>{
              'ok': false,
              'reason': 'lower_bound_rejected',
              'current': 'medium',
              'metadata': <String, Object?>{
                'ok': true,
                'current': 'low',
              },
            },
          );
          expect(notShadowed?.isError, isTrue);
          expect(notShadowed?.title, 'Effort · Lower-bound rejected');
          expect(notShadowed?.summary, 'kept medium (requested low)');

          expect(
            PolyglotToolPresenter.present(
              title: 'polyglot_create_session',
              kind: 'read',
            ),
            isNull,
          );
          expect(
            PolyglotToolPresenter.present(
              title: 'polyglot_read_session',
              hasLocations: true,
            ),
            isNull,
          );
          expect(
            PolyglotToolPresenter.present(
              title: 'polyglot_read_session_diffs',
              hasDiffs: true,
            ),
            isNull,
          );
        },
      );
    },
  );

  group('Shared UI widgets & 360x792 narrow-viewport geometry safety', () {
    testWidgets(
      'PolyglotToolPortalChip invokes onOpenPortal, uses nodeLabel, and fits inside 360x792 geometry',
      (tester) async {
        PolyglotSessionPortalTarget? opened;
        final presentation = PolyglotToolPresenter.present(
          title: 'polyglot_create_session',
          rawInput: const <String, Object?>{
            'nodeId': 'node-remote-workstation-alpha-001',
            'nodeName': 'Workstation Alpha',
          },
          rawOutput: const <String, Object?>{
            'ok': true,
            'session': <String, Object?>{
              'id': 'sess_example0001_very_long_identifier_9999',
              'title':
                  'Very Long Cross-Node Investigation Session Title That Must Ellipsize Cleanly On Narrow Mobile Screens Without Ever Overflowing',
              'agentId': 'codex',
            },
          },
        )!;

        await tester.binding.setSurfaceSize(const Size(360, 792));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        for (final brightness in Brightness.values) {
          await tester.pumpWidget(
            _wrap(
              brightness: brightness,
              surfaceSize: const Size(360, 792),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        PolyglotToolBadge(
                          key: const ValueKey<String>('narrow-badge'),
                          presentation: presentation,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: PolyglotToolPortalChip(
                            key: const ValueKey<String>('narrow-portal-chip'),
                            presentation: presentation,
                            onOpenPortal: (t) => opened = t,
                            compact: true,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    PolyglotToolSummaryCard(
                      presentation: presentation,
                      onOpenPortal: (t) => opened = t,
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final badgeRect = tester.getRect(
            find.byKey(const ValueKey<String>('narrow-badge')),
          );
          final chipRect = tester.getRect(
            find.byKey(const ValueKey<String>('narrow-portal-chip')),
          );
          final cardRect = tester.getRect(
            find.byKey(
              const ValueKey<String>(
                'polyglot-tool-card-polyglot_create_session',
              ),
            ),
          );
          final cardPortalRect = tester.getRect(
            find.byKey(
              const ValueKey<String>(
                'polyglot-tool-card-portal-polyglot_create_session',
              ),
            ),
          );

          expect(badgeRect.width, greaterThan(0));
          expect(badgeRect.right, lessThanOrEqualTo(360.0));
          expect(chipRect.left, greaterThanOrEqualTo(badgeRect.right));
          expect(chipRect.right, lessThanOrEqualTo(360.0));
          expect(cardRect.right, lessThanOrEqualTo(360.0));
          expect(cardPortalRect.right, lessThanOrEqualTo(cardRect.right));
          expect(find.textContaining('@Workstation Alpha'), findsAtLeast(1));
        }

        await tester.tap(
          find.byKey(const ValueKey<String>('narrow-portal-chip')),
        );
        await tester.pumpAndSettle();
        expect(opened, isNotNull);
        expect(opened!.sessionId, 'sess_example0001_very_long_identifier_9999');
        expect(opened!.nodeId, 'node-remote-workstation-alpha-001');
        expect(opened!.nodeLabel, 'Workstation Alpha');
      },
    );

    testWidgets(
      'PolyglotToolSummaryCard renders uiControl, rejected effort, and deviceControl within 360x792 bounds',
      (tester) async {
        final uiCtrl = PolyglotToolPresenter.present(
          title: 'polyglot_set_cot_visibility',
          rawInput: const <String, Object?>{'visible': false},
        )!;
        final rejectedEffort = PolyglotToolPresenter.present(
          title: 'polyglot_set_reasoning_effort',
          rawInput: const <String, Object?>{'effort': 'low'},
          rawOutput: const <String, Object?>{
            'ok': false,
            'reason': 'lower_bound_rejected',
            'previous': 'medium',
            'current': 'medium',
          },
        )!;
        final phoneBatch = PolyglotToolPresenter.present(
          title: 'pu_batch',
          rawInput: const <String, Object?>{
            'actions': <Object?>[
              <String, Object?>{'action': 'pu_open_app'},
              <String, Object?>{'action': 'pu_click'},
              <String, Object?>{'action': 'pu_swipe'},
              <String, Object?>{'action': 'pu_type'},
            ],
          },
        )!;

        await tester.binding.setSurfaceSize(const Size(360, 792));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrap(
            surfaceSize: const Size(360, 792),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PolyglotToolSummaryCard(presentation: uiCtrl),
                  const SizedBox(height: 10),
                  PolyglotToolSummaryCard(presentation: rejectedEffort),
                  const SizedBox(height: 10),
                  PolyglotToolSummaryCard(presentation: phoneBatch),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('CoT · Hidden'), findsOneWidget);
        expect(find.text('Effort · Lower-bound rejected'), findsOneWidget);
        expect(find.text('Phone batch'), findsOneWidget);
        expect(find.textContaining('4 actions'), findsOneWidget);

        for (final key in const <String>[
          'polyglot-tool-card-polyglot_set_cot_visibility',
          'polyglot-tool-card-polyglot_set_reasoning_effort',
          'polyglot-tool-card-pu_batch',
        ]) {
          final rect = tester.getRect(find.byKey(ValueKey<String>(key)));
          expect(rect.left, greaterThanOrEqualTo(0.0));
          expect(rect.right, lessThanOrEqualTo(360.0));
          expect(rect.height, greaterThan(0.0));
        }
      },
    );
  });
}
