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
    test('presents polyglot_create_session from real LocalApiService JSON result', () {
      final p = PolyglotToolPresenter.present(
        title: 'mcp__polyglot_app__polyglot_create_session',
        kind: 'other',
        rawInput: const <String, Object?>{
          'projectId': 'proj_demo',
          'agentId': 'codex',
          'title': 'Auth Cleanup',
          'nodeId': 'node-studio-1',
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
      expect(p.summary, 'Auth Cleanup · @node-studio-1');
      expect(p.hasNavigablePortal, isTrue);
      expect(
        p.portalTarget,
        const PolyglotSessionPortalTarget(
          sessionId: 'sess_demo0001abcdef',
          nodeId: 'node-studio-1',
          displayTitle: 'Auth Cleanup',
        ),
      );
      expect(p.metadataChips, containsAll(<String>['codex', '@node-studio-1']));
    });

    test('presents polyglot_send_to_session across agy PascalCase wrapper and queued output', () {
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
    });

    test('presents polyglot_read_session with branchId and turn count', () {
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

    test('presents polyglot_read_session_diffs with diffCount and sessionTitle', () {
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
    });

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
            <String, Object?>{'branchId': 'br_fan_001', 'agentProfileId': 'codex'},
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
    test('presents polyglot_set_ui_mode cleanly without JSON noise', () {
      final studio = PolyglotToolPresenter.present(
        title: 'polyglot_app__polyglot_set_ui_mode',
        rawInput: const <String, Object?>{'mode': 'studio'},
        rawOutput: const <String, Object?>{
          'ok': true,
          'uiMode': 'studio',
          'previous': 'room',
        },
      );
      expect(studio, isNotNull);
      expect(studio!.category, PolyglotToolCategory.uiControl);
      expect(studio.title, 'UI Mode · STUDIO');
      expect(studio.summary, 'from ROOM');
      expect(studio.hasNavigablePortal, isFalse);

      final room = PolyglotToolPresenter.present(
        title: 'polyglot_set_ui_mode',
        rawInput: const <String, Object?>{'mode': 'room'},
      );
      expect(room?.title, 'UI Mode · ROOM');
    });

    test('presents polyglot_set_cot_visibility for hidden, visible, and query states', () {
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
    });

    test('presents polyglot_set_reasoning_effort', () {
      final high = PolyglotToolPresenter.present(
        title: 'polyglot_set_reasoning_effort',
        rawInput: const <String, Object?>{'effort': 'high'},
        rawOutput: const <String, Object?>{
          'ok': true,
          'effort': 'high',
          'previous': 'low',
        },
      );
      expect(high, isNotNull);
      expect(high!.category, PolyglotToolCategory.uiControl);
      expect(high.title, 'Effort · high');
      expect(high.summary, 'from low');
    });
  });

  group('PolyglotToolPresenter — Family 3: Phone-Use Controls (pu_*)', () {
    test('presents all 10 pu_* phone control actions with concise summaries', () {
      final cases = <String, ({
        Map<String, Object?> input,
        Map<String, Object?>? output,
        String expectedTitle,
        String expectedSummary,
      })>{
        'pu_screenshot': (
          input: const <String, Object?>{},
          output: const <String, Object?>{'width': 1080, 'height': 2400},
          expectedTitle: 'Screenshot',
          expectedSummary: '1080×2400',
        ),
        'pu_click': (
          input: const <String, Object?>{'x': 540, 'y': 1220, 'label': 'Send'},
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

  group('PolyglotToolPresenter — 3rd-party passthrough & anti-false-positive', () {
    test('returns null for generic 3rd-party MCP tools and similar-looking names', () {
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
        'bash: echo polyglot_create_session',
      ];
      for (final title in ignored) {
        expect(
          PolyglotToolPresenter.present(title: title),
          isNull,
          reason: 'Should not classify "$title"',
        );
      }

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
    });
  });

  group('Shared UI widgets & 360x792 narrow-viewport overflow safety', () {
    testWidgets(
      'PolyglotToolPortalChip invokes onOpenPortal with target and never overflows at 360x792',
      (tester) async {
        PolyglotSessionPortalTarget? opened;
        final presentation = PolyglotToolPresenter.present(
          title: 'polyglot_create_session',
          rawInput: const <String, Object?>{
            'nodeId': 'node-remote-workstation-alpha-001',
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
                        PolyglotToolBadge(presentation: presentation),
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
        }

        await tester.tap(find.byKey(const ValueKey<String>('narrow-portal-chip')));
        await tester.pumpAndSettle();
        expect(opened, isNotNull);
        expect(opened!.sessionId, 'sess_example0001_very_long_identifier_9999');
        expect(opened!.nodeId, 'node-remote-workstation-alpha-001');
      },
    );

    testWidgets(
      'PolyglotToolSummaryCard renders uiControl and deviceControl cleanly at 360x792',
      (tester) async {
        final uiCtrl = PolyglotToolPresenter.present(
          title: 'polyglot_set_cot_visibility',
          rawInput: const <String, Object?>{'visible': false},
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
                  PolyglotToolSummaryCard(presentation: phoneBatch),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('CoT · Hidden'), findsOneWidget);
        expect(find.text('Phone batch'), findsOneWidget);
        expect(find.textContaining('4 actions'), findsOneWidget);
      },
    );
  });
}
