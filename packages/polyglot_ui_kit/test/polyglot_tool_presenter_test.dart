import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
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
      'presents polyglot_create_session and polyglot_send_to_session across real MCP envelopes and agy execute/wrapper formats',
      () {
        final created = PolyglotToolPresenter.present(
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
        )!;
        expect(created.canonicalToolName, 'polyglot_create_session');
        expect(created.category, PolyglotToolCategory.sessionPortal);
        expect(created.title, 'Created session');
        expect(created.summary, 'Auth Cleanup · @Mac Studio');
        expect(created.hasNavigablePortal, isTrue);
        expect(
          created.portalTarget,
          const PolyglotSessionPortalTarget(
            sessionId: 'sess_demo0001abcdef',
            nodeId: 'node-studio-1',
            nodeLabel: 'Mac Studio',
            displayTitle: 'Auth Cleanup',
          ),
        );
        expect(created.metadataChips, containsAll(<String>['codex', '@Mac Studio']));

        // Real agy acp format: `kind: 'execute'` + `title: 'MCP Tool <name>'`
        final agyExecute = PolyglotToolPresenter.present(
          title: 'MCP Tool polyglot_send_to_session',
          kind: 'execute',
          rawInput: const <String, Object?>{
            'params': <String, Object?>{
              'sessionId': 'sess_worker_42',
              'waitForTurn': true,
            },
          },
          outputText: jsonEncode(const <String, Object?>{
            'ok': true,
            'queued': true,
            'session': <String, Object?>{
              'id': 'sess_worker_42',
              'title': 'Worker Auth Tests',
            },
          }),
        )!;
        expect(agyExecute.canonicalToolName, 'polyglot_send_to_session');
        expect(agyExecute.title, 'Sent to session');
        expect(agyExecute.summary, 'Worker Auth Tests');
        expect(agyExecute.portalTarget?.sessionId, 'sess_worker_42');
        expect(agyExecute.metadataChips, containsAll(<String>['queued', 'waited']));

        // PascalCase call_mcp_tool wrapper & lowercase `args` envelope
        final wrapped = PolyglotToolPresenter.present(
          title: 'call_mcp_tool',
          rawInput: const <String, Object?>{
            'ServerName': 'polyglot_app',
            'ToolName': 'polyglot_send_to_session',
            'args': <String, Object?>{'sessionId': 'sess_wrap_1'},
          },
        )!;
        expect(wrapped.canonicalToolName, 'polyglot_send_to_session');
        expect(wrapped.portalTarget?.sessionId, 'sess_wrap_1');
      },
    );

    test(
      'presents read, diffs, branch fan-out, and branch peek with canonical wire fields',
      () {
        final read = PolyglotToolPresenter.present(
          title: 'polyglot_app:polyglot_read_session',
          rawInput: const <String, Object?>{
            'id': 'sess_review_01',
            'branchId': 'br_codex_01',
          },
          rawOutput: const <String, Object?>{
            'ok': true,
            'session': <String, Object?>{
              'id': 'sess_review_01',
              'title': 'API Migration',
            },
            'entries': <Object?>[<String, Object?>{'id': 'e1'}],
          },
        )!;
        expect(read.title, 'Read session');
        expect(read.portalTarget?.branchId, 'br_codex_01');
        expect(read.metadataChips, containsAll(<String>['1 entry', 'br_codex_01']));

        final diffs = PolyglotToolPresenter.present(
          title: 'mcp_polyglot_app_polyglot_read_session_diffs',
          rawInput: const <String, Object?>{'id': 'sess_diff_99'},
          rawOutput: const <String, Object?>{
            'ok': true,
            'sessionId': 'sess_diff_99',
            'sessionTitle': 'Parser Refactor',
            'diffCount': 3,
          },
        )!;
        expect(diffs.title, 'Read session diffs');
        expect(diffs.summary, 'Parser Refactor');
        expect(diffs.metadataChips, contains('3 diffs'));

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
            'branches': <Object?>[
              <String, Object?>{'branchId': 'br_fan_001', 'agentProfileId': 'codex'},
            ],
          },
        )!;
        expect(fanout.badgeLabel, 'BRANCH');
        expect(fanout.summary, 'codex, agy');
        expect(fanout.portalTarget?.branchId, 'br_fan_001');

        final peek = PolyglotToolPresenter.present(
          title: 'polyglot_branch_peek',
          rawInput: const <String, Object?>{
            'params': <String, Object?>{
              'targetSessionId': 'sess_main_1',
              'read_branch_id': 'br_peer_007',
            },
          },
        )!;
        expect(peek.title, 'Peeked branch');
        expect(peek.portalTarget?.sessionId, 'sess_main_1');
        expect(peek.portalTarget?.branchId, 'br_peer_007');
      },
    );

    test(
      'extracts navigable portal from direct args and AGY call_mcp_tool wrapper when large output is saved to disk',
      () {
        const savedToDiskOutput =
            'The output was large and was saved to: file:///C:/Users/example/.gemini/antigravity-cli/brain/out.txt';

        final agyWrapped = PolyglotToolPresenter.present(
          title: 'call_mcp_tool',
          kind: 'execute',
          rawInput: const <String, Object?>{
            'ServerName': 'polyglot_app',
            'ToolName': 'polyglot_read_session',
            'Arguments': <String, Object?>{
              'id': 'session-abc123456789',
              'nodeId': 'dev_workstation_1',
              'tailTurns': 8,
            },
          },
          outputText: savedToDiskOutput,
        )!;
        expect(agyWrapped.canonicalToolName, 'polyglot_read_session');
        expect(agyWrapped.title, 'Read session');
        expect(agyWrapped.isError, isFalse);
        expect(agyWrapped.hasNavigablePortal, isTrue);
        expect(
          agyWrapped.portalTarget,
          const PolyglotSessionPortalTarget(
            sessionId: 'session-abc123456789',
            nodeId: 'dev_workstation_1',
          ),
        );
        expect(agyWrapped.summary, '…456789 · @…tion_1');
        expect(
          agyWrapped.metadataChips,
          containsAll(<String>['last 8 turns', '@…tion_1']),
        );

        // Live resolvers turn opaque session/node IDs into human-readable labels.
        final resolved = PolyglotToolPresenter.present(
          title: 'call_mcp_tool',
          kind: 'execute',
          rawInput: const <String, Object?>{
            'ServerName': 'polyglot_app',
            'ToolName': 'polyglot_read_session',
            'Arguments': <String, Object?>{
              'id': 'session-1798368944579-23',
              'nodeId': 'dev_b037f6bd8293772c',
              'tailTurns': 8,
            },
          },
          outputText: savedToDiskOutput,
          sessionTitleResolver: (id) =>
              id == 'session-1798368944579-23' ? 'Sprint Polish' : null,
          nodeNameResolver: (id) =>
              id == 'dev_b037f6bd8293772c' ? 'polyglot-server' : null,
        )!;
        expect(resolved.portalTarget?.shortLabel, 'Sprint Polish');
        expect(resolved.portalTarget?.effectiveNodeLabel, 'polyglot-server');
        expect(resolved.compactHeaderLine, 'Read · Sprint Polish');
        expect(resolved.summary, 'Sprint Polish · @polyglot-server');

        // Distinct tail suffixes prevent concurrent timestamp session collisions.
        expect(formatPolyglotShortId('session-1798368944579-23'), '…579-23');
        expect(formatPolyglotShortId('session-1798368944579-24'), '…579-24');
        expect(formatPolyglotShortId('session-1798377160110-1'), '…0110-1');

        final directArgs = PolyglotToolPresenter.present(
          title: 'MCP Tool polyglot_read_session',
          kind: 'execute',
          rawInput: const <String, Object?>{
            'id': 'session-direct-42',
            'nodeId': 'dev_workstation_2',
            'title': 'Mobile Portal Fix',
          },
          outputText: savedToDiskOutput,
        )!;
        expect(directArgs.canonicalToolName, 'polyglot_read_session');
        expect(directArgs.hasNavigablePortal, isTrue);
        expect(
          directArgs.portalTarget,
          const PolyglotSessionPortalTarget(
            sessionId: 'session-direct-42',
            nodeId: 'dev_workstation_2',
            displayTitle: 'Mobile Portal Fix',
          ),
        );
        expect(directArgs.summary, 'Mobile Portal Fix · @…tion_2');
      },
    );

    test(
      'surfaces MCP isError/denied session failures and suppresses dead portalTarget',
      () {
        final denied = PolyglotToolPresenter.present(
          title: 'polyglot_send_to_session',
          rawInput: const <String, Object?>{'sessionId': 'sess_blocked_1'},
          rawOutput: <String, Object?>{
            'isError': true,
            'content': <Object?>[
              <String, Object?>{
                'type': 'text',
                'text': jsonEncode(const <String, Object?>{
                  'ok': false,
                  'denied': true,
                  'error': 'cross_session_policy_denied',
                }),
              },
            ],
          },
        )!;
        expect(denied.isError, isTrue);
        expect(denied.title, 'Send to session · Denied');
        expect(denied.summary, 'cross_session_policy_denied');
        expect(denied.portalTarget, isNull);
        expect(denied.hasNavigablePortal, isFalse);

        final failedNoReason = PolyglotToolPresenter.present(
          title: 'polyglot_create_session',
          rawInput: const <String, Object?>{'title': 'Draft Task'},
          rawOutput: <String, Object?>{
            'isError': true,
            'content': <Object?>[
              <String, Object?>{'type': 'text', 'text': '{"ok":false}'},
            ],
          },
        )!;
        expect(failedNoReason.isError, isTrue);
        expect(failedNoReason.title, 'Create session · Failed');
        // Never leaks raw JSON text as error detail.
        expect(failedNoReason.summary, 'Draft Task');
        expect(failedNoReason.hasNavigablePortal, isFalse);

        // ACP transport-level failed status without JSON ok:false still suppresses dead portal.
        final acpFailed = PolyglotToolPresenter.present(
          title: 'MCP Tool polyglot_send_to_session',
          kind: 'execute',
          rawInput: const <String, Object?>{'sessionId': 'sess_missing_404'},
          rawOutput: 'Permission rejected',
          isFailed: true,
        )!;
        expect(acpFailed.isError, isTrue);
        expect(acpFailed.title, 'Send to session · Failed');
        expect(acpFailed.summary, 'Permission rejected');
        expect(acpFailed.portalTarget, isNull);
        expect(acpFailed.hasNavigablePortal, isFalse);
      },
    );
  });

  group('PolyglotToolPresenter — Family 2: UI & Reasoning Controls', () {
    test('presents ui_mode and cot_visibility success, unchanged, and error states', () {
      final studio = PolyglotToolPresenter.present(
        title: 'polyglot_app__polyglot_set_ui_mode',
        rawInput: const <String, Object?>{'mode': 'studio'},
        rawOutput: const <String, Object?>{
          'ok': true,
          'uiMode': 'studio',
          'previous': 'room',
          'changed': true,
        },
      )!;
      expect(studio.category, PolyglotToolCategory.uiControl);
      expect(studio.title, 'UI Mode · STUDIO');
      expect(studio.summary, 'from ROOM');
      expect(studio.isError, isFalse);

      final desktopRoom = PolyglotToolPresenter.present(
        title: 'polyglot_app__polyglot_set_ui_mode',
        rawInput: const <String, Object?>{'mode': 'room'},
        rawOutput: const <String, Object?>{
          'ok': true,
          'mode': 'room',
          'currentMode': 'room',
          'previousMode': 'studio',
          'applied': true,
          'changed': true,
          'visible': false,
          'showChainOfThought': false,
        },
      )!;
      expect(desktopRoom.category, PolyglotToolCategory.uiControl);
      expect(desktopRoom.title, 'UI Mode · ROOM');
      expect(desktopRoom.summary, 'from STUDIO');
      expect(desktopRoom.isError, isFalse);

      final unsupportedMode = PolyglotToolPresenter.present(
        title: 'polyglot_set_ui_mode',
        rawInput: const <String, Object?>{'mode': 'studio'},
        rawOutput: const <String, Object?>{'ok': false, 'reason': 'unsupported'},
      )!;
      expect(unsupportedMode.isError, isTrue);
      expect(unsupportedMode.title, 'UI Mode · Unsupported');

      final cotHidden = PolyglotToolPresenter.present(
        title: 'mcp__polyglot_app__polyglot_set_cot_visibility',
        rawInput: const <String, Object?>{'visible': false},
        rawOutput: const <String, Object?>{
          'ok': true,
          'showChainOfThought': false,
          'changed': true,
        },
      )!;
      expect(cotHidden.title, 'CoT · Hidden');
      expect(cotHidden.isError, isFalse);

      final cotMcpError = PolyglotToolPresenter.present(
        title: 'polyglot_set_cot_visibility',
        rawOutput: const <String, Object?>{
          'isError': true,
          'content': <Object?>[
            <String, Object?>{'type': 'text', 'text': 'CoT toggle rejected'},
          ],
        },
      )!;
      expect(cotMcpError.isError, isTrue);
      expect(cotMcpError.title, 'CoT · Failed');
      expect(cotMcpError.summary, 'CoT toggle rejected');
    });

    test(
      'aligns polyglot_set_reasoning_effort with TD-003 contract (changed, unchanged, lower_bound_rejected, unsupported, MCP isError)',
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
        )!;
        expect(changed.title, 'Effort · high');
        expect(changed.summary, 'from medium');
        expect(changed.isError, isFalse);

        final unchanged = PolyglotToolPresenter.present(
          title: 'polyglot_set_reasoning_effort',
          rawOutput: const <String, Object?>{
            'ok': true,
            'current': 'high',
            'changed': false,
          },
        )!;
        expect(unchanged.summary, 'unchanged');

        final rejected = PolyglotToolPresenter.present(
          title: 'polyglot_set_reasoning_effort',
          rawInput: const <String, Object?>{'effort': 'low'},
          rawOutput: const <String, Object?>{
            'ok': false,
            'code': 'lower_bound_rejected',
            'error': 'Cannot lower reasoning effort below medium',
            'current': 'medium',
          },
        )!;
        expect(rejected.isError, isTrue);
        expect(rejected.title, 'Effort · Lower-bound rejected');
        expect(rejected.summary, 'kept medium (requested low)');
        expect(
          rejected.metadataChips,
          containsAll(<String>['kept medium', 'requested low']),
        );

        final unsupported = PolyglotToolPresenter.present(
          title: 'polyglot_set_reasoning_effort',
          rawInput: const <String, Object?>{'effort': 'xhigh'},
          rawOutput: const <String, Object?>{'ok': false, 'error': 'unsupported'},
        )!;
        expect(unsupported.isError, isTrue);
        expect(unsupported.title, 'Effort · Unsupported');
        expect(unsupported.summary, 'requested xhigh');

        final mcpErr = PolyglotToolPresenter.present(
          title: 'polyglot_set_reasoning_effort',
          rawOutput: const <String, Object?>{
            'isError': true,
            'content': <Object?>[
              <String, Object?>{'type': 'text', 'text': 'Bridge timeout'},
            ],
          },
        )!;
        expect(mcpErr.isError, isTrue);
        expect(mcpErr.title, 'Effort · Rejected');
        expect(mcpErr.summary, 'Bridge timeout');
      },
    );
  });

  group('PolyglotToolPresenter — Family 3: Phone-Use Controls (pu_*)', () {
    test('presents all 10 pu_* actions and surfaces MCP errors without wrapper bleed', () {
      const cases = <String, ({
        Map<String, Object?> input,
        Map<String, Object?>? output,
        String title,
        String summary,
      })>{
        'pu_screenshot': (
          input: <String, Object?>{},
          output: <String, Object?>{'width': 1080, 'height': 2400},
          title: 'Screenshot',
          summary: '1080×2400',
        ),
        'pu_click': (
          input: <String, Object?>{'x': 540, 'y': 1220, 'label': 'Send'},
          output: null,
          title: 'Tap',
          summary: 'Send (540, 1220)',
        ),
        'pu_swipe': (
          input: <String, Object?>{'startX': 500, 'startY': 1800, 'endX': 500, 'endY': 600},
          output: null,
          title: 'Swipe',
          summary: '(500, 1800) → (500, 600)',
        ),
        'pu_type': (
          input: <String, Object?>{'text': 'hello polyglot'},
          output: null,
          title: 'Type text',
          summary: '"hello polyglot"',
        ),
        'pu_open_app': (
          input: <String, Object?>{'appName': 'Settings'},
          output: null,
          title: 'Open app',
          summary: 'Settings',
        ),
        'pu_batch': (
          input: <String, Object?>{
            'actions': <Object?>[
              <String, Object?>{'action': 'pu_open_app'},
              <String, Object?>{'action': 'pu_click'},
              <String, Object?>{'action': 'pu_type'},
            ],
          },
          output: null,
          title: 'Phone batch',
          summary: '3 actions · open_app, click, type',
        ),
        'pu_ui_tree': (
          input: <String, Object?>{},
          output: <String, Object?>{'nodeCount': 42},
          title: 'Inspect UI tree',
          summary: '42 nodes',
        ),
        'pu_key': (
          input: <String, Object?>{'key': 'home'},
          output: null,
          title: 'Press key',
          summary: 'HOME',
        ),
        'pu_list_apps': (
          input: <String, Object?>{'query': 'mail'},
          output: <String, Object?>{'count': 18},
          title: 'List apps',
          summary: '18 apps',
        ),
        'pu_status': (
          input: <String, Object?>{},
          output: <String, Object?>{'model': 'Pixel 9', 'state': 'ready'},
          title: 'Phone status',
          summary: 'Pixel 9 · ready',
        ),
      };

      for (final e in cases.entries) {
        final p = PolyglotToolPresenter.present(
          title: 'mcp__polyglot_phone__${e.key}',
          rawInput: e.value.input,
          rawOutput: e.value.output,
        )!;
        expect(p.canonicalToolName, e.key);
        expect(p.category, PolyglotToolCategory.deviceControl);
        expect(p.badgeLabel, 'PHONE');
        expect(p.title, e.value.title);
        expect(p.summary, e.value.summary);
        expect(p.hasNavigablePortal, isFalse);
      }

      // Wrapper `name` does not bleed into `pu_open_app` / `pu_key` summary.
      final wrappedOpen = PolyglotToolPresenter.present(
        title: 'call_mcp_tool',
        rawInput: const <String, Object?>{
          'name': 'pu_open_app',
          'arguments': <String, Object?>{},
        },
      )!;
      expect(wrappedOpen.summary, isNull);

      // Device error propagation (R2)
      final adbErr = PolyglotToolPresenter.present(
        title: 'pu_click',
        rawInput: const <String, Object?>{'x': 10, 'y': 20},
        rawOutput: const <String, Object?>{
          'isError': true,
          'content': <Object?>[
            <String, Object?>{'type': 'text', 'text': 'ADB device offline'},
          ],
        },
      )!;
      expect(adbErr.isError, isTrue);
      expect(adbErr.title, 'Tap · Failed');
      expect(adbErr.summary, 'ADB device offline');
    });
  });

  group('PolyglotToolPresenter — 3rd-party passthrough & anti-false-positive', () {
    test('returns null for 3rd-party tools, shell commands, paths, and lookalikes', () {
      const ignored = <String>[
        'github__create_issue',
        'chrome_devtools__take_screenshot',
        'gpu_click',
        'cpu_status',
        'my_polyglot_create_session_v2',
        'polyglot_list_nodes',
        'File /tmp/acme/mcp/polyglot_app/polyglot_create_session.json',
        '/usr/local/bin/pu_status',
        '~/bin/pu_click',
        './pu_screenshot',
        '../pu_status',
        r'C:\tools\pu_status',
        'C:pu_status',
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

      // Shell execute negative guards (R1)
      expect(
        PolyglotToolPresenter.present(
          title: 'pu_status',
          kind: 'execute',
          hasCommand: true,
        ),
        isNull,
      );
      expect(
        PolyglotToolPresenter.present(
          title: 'pu_status',
          kind: 'execute',
          rawInput: const <String, Object?>{'command': 'pu_status --json'},
        ),
        isNull,
      );

      // Wrapper & top-level arg anti-false-positive
      expect(
        PolyglotToolPresenter.present(
          title: 'call_mcp_tool',
          rawInput: const <String, Object?>{
            'ServerName': 'github',
            'ToolName': 'create_issue',
            'Arguments': <String, Object?>{'name': 'polyglot_create_session'},
          },
        ),
        isNull,
      );
      expect(
        PolyglotToolPresenter.present(
          title: 'github__create_label',
          rawInput: const <String, Object?>{'name': 'pu_status'},
        ),
        isNull,
      );
      expect(
        PolyglotToolPresenter.present(title: 'polyglot_create_session', kind: 'read'),
        isNull,
      );
      expect(
        PolyglotToolPresenter.present(title: 'polyglot_read_session', hasLocations: true),
        isNull,
      );
      expect(
        PolyglotToolPresenter.present(title: 'polyglot_read_session_diffs', hasDiffs: true),
        isNull,
      );

      // Positive: inline filename preview still classifies cleanly.
      expect(
        PolyglotToolPresenter.present(
          title: 'polyglot_send_to_session (Fix auth.dart)',
          rawInput: const <String, Object?>{'sessionId': 'sess_demo_file'},
        )?.canonicalToolName,
        'polyglot_send_to_session',
      );
    });
  });

  group('Shared UI widgets & 360x792 narrow-viewport geometry safety', () {
    testWidgets(
      'PolyglotToolPortalChip & PolyglotToolSummaryCard stay within 360x792 bounds across light/dark themes',
      (tester) async {
        PolyglotSessionPortalTarget? opened;
        final portal = PolyglotToolPresenter.present(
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
                  'Very Long Cross-Node Investigation Session Title That Must Ellipsize Cleanly On Narrow Mobile Screens',
              'agentId': 'codex',
            },
          },
        )!;
        final rejected = PolyglotToolPresenter.present(
          title: 'polyglot_set_reasoning_effort',
          rawInput: const <String, Object?>{'effort': 'low'},
          rawOutput: const <String, Object?>{
            'ok': false,
            'reason': 'lower_bound_rejected',
            'current': 'medium',
          },
        )!;
        final phone = PolyglotToolPresenter.present(
          title: 'pu_batch',
          rawInput: const <String, Object?>{
            'actions': <Object?>[
              <String, Object?>{'action': 'pu_open_app'},
              <String, Object?>{'action': 'pu_click'},
            ],
          },
        )!;

        await tester.binding.setSurfaceSize(const Size(360, 792));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        for (final brightness in Brightness.values) {
          await tester.pumpWidget(
            _wrap(
              brightness: brightness,
              surfaceSize: const Size(360, 792),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        PolyglotToolBadge(
                          key: const ValueKey<String>('narrow-badge'),
                          presentation: portal,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: PolyglotToolPortalChip(
                            key: const ValueKey<String>('narrow-portal-chip'),
                            presentation: portal,
                            onOpenPortal: (t) => opened = t,
                            compact: true,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    PolyglotToolSummaryCard(
                      presentation: portal,
                      onOpenPortal: (t) => opened = t,
                    ),
                    const SizedBox(height: 8),
                    PolyglotToolSummaryCard(presentation: rejected),
                    const SizedBox(height: 8),
                    PolyglotToolSummaryCard(presentation: phone),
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
              const ValueKey<String>('polyglot-tool-card-polyglot_create_session'),
            ),
          );
          final cardPortalRect = tester.getRect(
            find.byKey(
              const ValueKey<String>(
                'polyglot-tool-card-portal-polyglot_create_session',
              ),
            ),
          );
          expect(badgeRect.right, lessThanOrEqualTo(360.0));
          expect(chipRect.left, greaterThanOrEqualTo(badgeRect.right));
          expect(chipRect.right, lessThanOrEqualTo(360.0));
          expect(cardRect.right, lessThanOrEqualTo(360.0));
          expect(cardPortalRect.right, lessThanOrEqualTo(cardRect.right));
          expect(find.textContaining('Workstation Alpha'), findsAtLeast(1));
          expect(find.text('Workstation Alpha · codex'), findsOneWidget);
          expect(find.text('Open'), findsOneWidget);
          expect(find.text('Effort · Lower-bound rejected'), findsOneWidget);
          expect(find.text('Phone batch'), findsOneWidget);
        }

        await tester.tap(find.byKey(const ValueKey<String>('narrow-portal-chip')));
        await tester.pumpAndSettle();
        expect(opened?.sessionId, 'sess_example0001_very_long_identifier_9999');
        expect(opened?.nodeId, 'node-remote-workstation-alpha-001');
        expect(opened?.nodeLabel, 'Workstation Alpha');
      },
    );

    test(
      'presents catalog SessionPortalMeta and toolName without rawInput or rawOutput',
      () {
        final created = PolyglotToolPresenter.present(
          title: 'call_mcp_tool',
          toolName: 'polyglot_create_session',
          portal: const SessionPortalMeta(
            action: SessionPortalAction.createSession,
            outcome: SessionPortalOutcome.dispatched,
            targetSessionId: 'sess-portal-1',
            targetNodeId: 'node-alpha',
            targetNodeName: 'Alpha Node',
            targetTitle: 'Catalog Task',
          ),
        )!;
        expect(created.hasNavigablePortal, isTrue);
        expect(created.title, 'Created session');
        expect(created.summary, 'Catalog Task · @Alpha Node');
        expect(created.portalTarget?.sessionId, 'sess-portal-1');
        expect(created.portalTarget?.nodeId, 'node-alpha');
        expect(
          created.metadataChips,
          containsAll(<String>['dispatched', '@Alpha Node']),
        );

        final denied = PolyglotToolPresenter.present(
          title: 'call_mcp_tool',
          portal: const SessionPortalMeta(
            action: SessionPortalAction.sendToSession,
            outcome: SessionPortalOutcome.denied,
            targetSessionId: 'sess-portal-2',
            targetTitle: 'Protected Session',
          ),
        )!;
        expect(denied.isError, isTrue);
        expect(denied.hasNavigablePortal, isFalse);
        expect(denied.title, 'Send to session · Denied');

        final uiCtrl = PolyglotToolPresenter.present(
          title: 'call_mcp_tool',
          toolName: 'polyglot_set_ui_mode',
        )!;
        expect(uiCtrl.category, PolyglotToolCategory.uiControl);
        expect(uiCtrl.title, 'UI Mode');
      },
    );
  });
}
