import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/computer_use_engine.dart';
import 'package:polyglot/infra/computer_use_safety.dart';
import 'package:polyglot/infra/cu_backend_presets.dart';
import 'package:polyglot/infra/cu_stdio_mcp_proxy.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/polyglot_cu_mcp_server.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/infra/quick_prompt_hotkey.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/computer_use_service.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/settings/computer_use_settings_tab.dart';

/// Tiny valid 1x1 PNG encoded as base64 for inline MCP image assertions.
const String _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

final class _FakeProcessRunner implements ProcessRunner {
  _FakeProcessRunner(
    this._onRun, {
    this.executables = const <String, String>{},
    this.onStart,
  });

  final Future<CommandOutput> Function(String exe, List<String> args) _onRun;
  final Map<String, String> executables;
  final Future<ManagedProcess> Function(String exe, List<String> args)? onStart;
  final List<(String exe, List<String> args, Map<String, String>? env)>
  recordedRuns = <(String, List<String>, Map<String, String>?)>[];
  final List<(String exe, List<String> args, Map<String, String>? env)>
  recordedStarts = <(String, List<String>, Map<String, String>?)>[];

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => executables[command];

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) {
    recordedRuns.add((executable, List<String>.of(arguments), environment));
    return _onRun(executable, arguments);
  }

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    recordedStarts.add((executable, List<String>.of(arguments), environment));
    final handler = onStart;
    if (handler != null) {
      return handler(executable, arguments);
    }
    throw UnimplementedError('start() not configured in _FakeProcessRunner');
  }
}

/// In-memory fake MCP-over-stdio child process simulating Terminator, Peekaboo,
/// or CUA without needing external runtimes on CI.
final class _FakeStdioMcpProcess implements ManagedProcess {
  _FakeStdioMcpProcess({
    required this.serverName,
    required this.tools,
    required this.onToolCall,
  }) {
    _stdinController.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_handleLine);
  }

  final String serverName;
  final List<Map<String, Object?>> tools;
  final Future<Map<String, Object?>> Function(
    String name,
    Map<String, Object?> args,
  )
  onToolCall;

  @override
  int get pid => 42424;

  final StreamController<List<int>> _stdoutController =
      StreamController<List<int>>();
  final StreamController<List<int>> _stderrController =
      StreamController<List<int>>();
  final StreamController<List<int>> _stdinController =
      StreamController<List<int>>();
  final Completer<int> _exitCompleter = Completer<int>();

  bool killed = false;
  ProcessSignal? killedSignal;
  final List<(String name, Map<String, Object?> args)> recordedToolCalls =
      <(String, Map<String, Object?>)>[];

  @override
  Stream<List<int>> get stdout => _stdoutController.stream;

  @override
  Stream<List<int>> get stderr => _stderrController.stream;

  @override
  StreamSink<List<int>> get stdin => _stdinController.sink;

  @override
  Future<int> get exitCode => _exitCompleter.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    killedSignal = signal;
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(signal == ProcessSignal.sigkill ? -9 : 0);
    }
    if (!_stdoutController.isClosed) {
      unawaited(_stdoutController.close());
    }
    if (!_stderrController.isClosed) {
      unawaited(_stderrController.close());
    }
    return true;
  }

  void _send(Map<String, Object?> msg) {
    if (_stdoutController.isClosed) return;
    _stdoutController.add(utf8.encode('${jsonEncode(msg)}\n'));
  }

  Future<void> _handleLine(String line) async {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;
    final decoded = jsonDecode(trimmed) as Map<String, Object?>;
    final id = decoded['id'];
    final method = decoded['method'] as String?;
    final params = decoded['params'] is Map<String, Object?>
        ? decoded['params']! as Map<String, Object?>
        : const <String, Object?>{};
    if (method == null || method.startsWith('notifications/')) return;

    switch (method) {
      case 'initialize':
        _send(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'protocolVersion': '2025-03-26',
            'capabilities': <String, Object?>{'tools': const <String, Object?>{}},
            'serverInfo': <String, Object?>{
              'name': serverName,
              'version': '1.0.0',
            },
          },
        });
      case 'tools/list':
        _send(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{'tools': tools},
        });
      case 'tools/call':
        final name = params['name'] as String;
        final args = params['arguments'] is Map<String, Object?>
            ? params['arguments']! as Map<String, Object?>
            : const <String, Object?>{};
        recordedToolCalls.add((name, args));
        final result = await onToolCall(name, args);
        _send(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': result,
        });
    }
  }
}

final class _FakeOverlayBridge implements ComputerUseOverlayBridge {
  bool visible = false;
  int showCount = 0;
  int hideCount = 0;

  @override
  Future<void> show({int colorArgb = 0xFFF06428}) async {
    visible = true;
    showCount++;
  }

  @override
  Future<void> hide() async {
    visible = false;
    hideCount++;
  }
}

final class _FakeGlobalHotkeyBackend implements GlobalHotkeyBackend {
  final Map<int, String> active = <int, String>{};
  final Map<int, void Function(int)> listeners = <int, void Function(int)>{};
  int _nextId = 1;
  int _nextListener = 1;

  @override
  bool get isSupported => true;

  @override
  bool isValidAccelerator(String accelerator) => accelerator.isNotEmpty;

  @override
  int? registerGlobal(String accelerator, {String? description}) {
    final id = _nextId++;
    active[id] = accelerator;
    return id;
  }

  @override
  bool unregisterById(int id) => active.remove(id) != null;

  @override
  int addActivatedListener(void Function(int shortcutId) listener) {
    final id = _nextListener++;
    listeners[id] = listener;
    return id;
  }

  @override
  void removeListener(int listenerId) {
    listeners.remove(listenerId);
  }
}

final class _PassthroughHttpOverrides extends HttpOverrides {}

Future<Map<String, Object?>> _postMcp(
  int port,
  String token,
  Map<String, Object?> body,
) => HttpOverrides.runWithHttpOverrides(() async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse('http://127.0.0.1:$port/mcp'));
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final resp = await req.close();
    final raw = await utf8.decoder.bind(resp).join();
    return <String, Object?>{
      'statusCode': resp.statusCode,
      'body': jsonDecode(raw),
    };
  } finally {
    client.close(force: true);
  }
}, _PassthroughHttpOverrides());

void main() {
  group('M4-K Follow-Up PR C — 3 First-Class Presets & Detection', () {
    test(
      'detects Terminator/CUA on Windows and Peekaboo/CUA on macOS with safe Auto resolution',
      () async {
        // Windows: Terminator available only via npx, CUA installed natively.
        final winReg = ComputerUseBackendRegistry(
          platformOverride: 'windows',
          processRunner: _FakeProcessRunner(
            (_, _) async => const CommandOutput(exitCode: 0, stdout: '', stderr: ''),
            executables: const <String, String>{
              'npx': r'C:\Program Files\nodejs\npx.cmd',
              'cua-driver': r'C:\Users\dev\.cua\bin\cua-driver.exe',
            },
          ),
        );
        final winDets = await winReg.detectAll();
        final winTerm = winDets.firstWhere(
          (d) => d.preset.id == ComputerUseBackendId.terminator,
        );
        final winPeek = winDets.firstWhere(
          (d) => d.preset.id == ComputerUseBackendId.peekaboo,
        );
        final winCua = winDets.firstWhere(
          (d) => d.preset.id == ComputerUseBackendId.cua,
        );

        expect(winTerm.status, ComputerUseBackendStatus.runnableViaNpx);
        expect(winPeek.status, ComputerUseBackendStatus.unsupportedPlatform);
        expect(winCua.status, ComputerUseBackendStatus.installed);
        expect(winCua.resolvedArguments, const <String>['mcp']);

        // Auto skips npx-only Terminator and selects natively installed CUA!
        final autoWin = winReg.resolveLaunchSpec(
          selected: ComputerUseBackendId.auto,
          detections: winDets,
        );
        expect(autoWin?.backendId, ComputerUseBackendId.cua);

        // Explicit Terminator selection uses npx fallback cleanly.
        final explicitTerm = winReg.resolveLaunchSpec(
          selected: ComputerUseBackendId.terminator,
          detections: winDets,
        );
        expect(explicitTerm?.backendId, ComputerUseBackendId.terminator);
        expect(explicitTerm?.arguments, contains('terminator-mcp-agent@latest'));

        // macOS: Peekaboo natively installed -> Auto picks Peekaboo first!
        final macReg = ComputerUseBackendRegistry(
          platformOverride: 'macos',
          processRunner: _FakeProcessRunner(
            (_, _) async => const CommandOutput(exitCode: 0, stdout: '', stderr: ''),
            executables: const <String, String>{
              'peekaboo': '/opt/homebrew/bin/peekaboo',
              'cua-driver': '/usr/local/bin/cua-driver',
            },
          ),
        );
        final macDets = await macReg.detectAll();
        expect(
          macDets
              .firstWhere((d) => d.preset.id == ComputerUseBackendId.terminator)
              .status,
          ComputerUseBackendStatus.unsupportedPlatform,
        );
        final autoMac = macReg.resolveLaunchSpec(
          selected: ComputerUseBackendId.auto,
          detections: macDets,
        );
        expect(autoMac?.backendId, ComputerUseBackendId.peekaboo);
        expect(autoMac?.arguments, const <String>['mcp']);

        // Custom command parses quoted args; Built-in returns null.
        final customSpec = macReg.resolveLaunchSpec(
          selected: ComputerUseBackendId.custom,
          detections: macDets,
          customCommand: 'uvx',
          customArgs: 'windows-mcp --profile "my desktop"',
        );
        expect(customSpec?.backendId, ComputerUseBackendId.custom);
        expect(customSpec?.arguments, const <String>[
          'windows-mcp',
          '--profile',
          'my desktop',
        ]);
        expect(
          macReg.resolveLaunchSpec(
            selected: ComputerUseBackendId.builtin,
            detections: macDets,
          ),
          isNull,
        );
      },
    );

    test(
      'ComputerUseToolMapper maps normalized calls across Terminator, Peekaboo & CUA schemas',
      () {
        const peekabooTools = <McpToolDescriptor>[
          McpToolDescriptor(
            name: 'see',
            inputSchema: <String, Object?>{
              'properties': <String, Object?>{'app': <String, Object?>{}},
            },
          ),
          McpToolDescriptor(
            name: 'click',
            inputSchema: <String, Object?>{
              'properties': <String, Object?>{
                'on': <String, Object?>{},
                'double': <String, Object?>{},
              },
            },
          ),
          McpToolDescriptor(
            name: 'scroll',
            inputSchema: <String, Object?>{
              'properties': <String, Object?>{
                'direction': <String, Object?>{},
                'ticks': <String, Object?>{},
              },
            },
          ),
          McpToolDescriptor(name: 'hotkey'),
        ];
        final pTree = ComputerUseToolMapper.mapInspectUiTree(
          backendId: ComputerUseBackendId.peekaboo,
          tools: peekabooTools,
          windowTitle: 'Safari',
        );
        expect(pTree?.toolName, 'see');
        expect(pTree?.arguments, const <String, Object?>{'app': 'Safari'});

        final pClick = ComputerUseToolMapper.mapClick(
          backendId: ComputerUseBackendId.peekaboo,
          tools: peekabooTools,
          elementId: 'B1',
          doubleClick: true,
        );
        expect(pClick?.toolName, 'click');
        expect(pClick?.arguments, const <String, Object?>{
          'on': 'B1',
          'double': true,
        });

        final pScroll = ComputerUseToolMapper.mapScroll(
          backendId: ComputerUseBackendId.peekaboo,
          tools: peekabooTools,
          deltaY: 4,
        );
        expect(pScroll?.toolName, 'scroll');
        expect(pScroll?.arguments, const <String, Object?>{
          'direction': 'down',
          'ticks': 4,
        });

        const cuaTools = <McpToolDescriptor>[
          McpToolDescriptor(name: 'computer_get_accessibility_tree'),
          McpToolDescriptor(name: 'computer_screenshot'),
          McpToolDescriptor(
            name: 'computer_click',
            inputSchema: <String, Object?>{
              'required': <String>['x', 'y'],
              'properties': <String, Object?>{
                'x': <String, Object?>{'type': 'integer'},
                'y': <String, Object?>{'type': 'integer'},
                'button': <String, Object?>{'type': 'string'},
              },
            },
          ),
          McpToolDescriptor(
            name: 'computer_double_click',
            inputSchema: <String, Object?>{
              'required': <String>['x', 'y'],
              'properties': <String, Object?>{
                'x': <String, Object?>{'type': 'integer'},
                'y': <String, Object?>{'type': 'integer'},
              },
            },
          ),
          McpToolDescriptor(
            name: 'computer_accessibility_act',
            inputSchema: <String, Object?>{
              'required': <String>['element_id'],
              'properties': <String, Object?>{
                'element_id': <String, Object?>{'type': 'string'},
                'action': <String, Object?>{'type': 'string'},
                'value': <String, Object?>{'type': 'string'},
              },
            },
          ),
          McpToolDescriptor(
            name: 'computer_hotkey',
            inputSchema: <String, Object?>{
              'required': <String>['keys'],
              'properties': <String, Object?>{'keys': <String, Object?>{}},
            },
          ),
        ];
        final cKey = ComputerUseToolMapper.mapHotkey(
          backendId: ComputerUseBackendId.cua,
          tools: cuaTools,
          keys: 'Ctrl+S',
        );
        expect(cKey?.toolName, 'computer_hotkey');
        expect(cKey?.arguments, const <String, Object?>{'keys': 'Ctrl+S'});

        final cElemClick = ComputerUseToolMapper.mapClick(
          backendId: ComputerUseBackendId.cua,
          tools: cuaTools,
          elementId: 'ax_42',
          doubleClick: true,
        );
        expect(cElemClick?.toolName, 'computer_accessibility_act');
        expect(cElemClick?.arguments, const <String, Object?>{
          'element_id': 'ax_42',
          'action': 'double_click',
        });

        final cDblClick = ComputerUseToolMapper.mapClick(
          backendId: ComputerUseBackendId.cua,
          tools: cuaTools,
          x: 120,
          y: 240,
          doubleClick: true,
        );
        expect(cDblClick?.toolName, 'computer_double_click');
        expect(cDblClick?.arguments, const <String, Object?>{'x': 120, 'y': 240});

        // Verified real terminator-mcp-agent@0.24.28 required schema defaults!
        const terminatorTools = <McpToolDescriptor>[
          McpToolDescriptor(
            name: 'click_element',
            inputSchema: <String, Object?>{
              'required': <String>[
                'verify_element_exists',
                'verify_element_not_exists',
                'highlight_before_action',
                'ui_diff_before_after',
              ],
              'properties': <String, Object?>{
                'process': <String, Object?>{'type': 'string'},
                'selector': <String, Object?>{'type': 'string'},
                'x': <String, Object?>{'type': 'number'},
                'y': <String, Object?>{'type': 'number'},
                'click_type': <String, Object?>{'default': 'left'},
                'verify_element_exists': <String, Object?>{'type': 'string'},
                'verify_element_not_exists': <String, Object?>{'type': 'string'},
                'highlight_before_action': <String, Object?>{'type': 'boolean'},
                'ui_diff_before_after': <String, Object?>{'type': 'boolean'},
              },
            },
          ),
          McpToolDescriptor(
            name: 'scroll_element',
            inputSchema: <String, Object?>{
              'required': <String>[
                'process',
                'verify_element_exists',
                'verify_element_not_exists',
                'highlight_before_action',
                'ui_diff_before_after',
              ],
              'properties': <String, Object?>{
                'direction': <String, Object?>{'type': 'string'},
                'amount': <String, Object?>{'type': 'number'},
                'process': <String, Object?>{'type': 'string'},
              },
            },
          ),
        ];
        final tClick = ComputerUseToolMapper.mapClick(
          backendId: ComputerUseBackendId.terminator,
          tools: terminatorTools,
          x: 50,
          y: 80,
          button: 'right',
          processName: 'notepad',
        );
        expect(tClick?.toolName, 'click_element');
        expect(tClick?.arguments['click_type'], 'right');
        expect(tClick?.arguments['verify_element_exists'], '');
        expect(tClick?.arguments['verify_element_not_exists'], '');
        expect(tClick?.arguments['highlight_before_action'], isFalse);
        expect(tClick?.arguments['ui_diff_before_after'], isFalse);

        final tScroll = ComputerUseToolMapper.mapScroll(
          backendId: ComputerUseBackendId.terminator,
          tools: terminatorTools,
          deltaY: 4,
          processName: 'notepad',
        );
        expect(tScroll?.toolName, 'scroll_element');
        expect(tScroll?.arguments['direction'], 'down');
        expect(tScroll?.arguments['amount'], 4);
        expect(tScroll?.arguments['process'], 'notepad');
      },
    );
  });

  group('M4-K Follow-Up PR C — Lazy Stdio Proxy & Control-Plane Gateway', () {
    test(
      'lazily spawns Terminator MCP proxy on first call, serves inline MCP image screenshots, wraps XPIA, supports hotkey/scroll/focus/backend_call & hard-kills on emergencyStop',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_cu_proxy_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        await settingsService.setComputerUseEnabled(true);
        await settingsService.setComputerUseRequireApproval(false);
        await settingsService.setComputerUseBackend(ComputerUseBackendId.auto);

        var startCount = 0;
        _FakeStdioMcpProcess? spawnedProc;

        final runner = _FakeProcessRunner(
          (exe, args) async {
            final joined = args.join(' ');
            if (joined.contains('PolyglotWinFg')) {
              return CommandOutput(
                exitCode: 0,
                stdout: jsonEncode(const <String, Object?>{
                  'title': 'Untitled - Notepad',
                  'processName': 'notepad',
                  'pid': 777,
                  'isElevated': false,
                }),
                stderr: '',
              );
            }
            if (joined.contains('UIAutomationClient')) {
              return const CommandOutput(
                exitCode: 0,
                stdout: '{"uia":true,"cert":false}',
                stderr: '',
              );
            }
            return const CommandOutput(exitCode: 0, stdout: '100,200', stderr: '');
          },
          executables: const <String, String>{
            'terminator-mcp-agent': r'C:\tools\terminator-mcp-agent.exe',
          },
          onStart: (exe, args) async {
            startCount++;
            spawnedProc = _FakeStdioMcpProcess(
              serverName: 'terminator-mcp-agent',
              tools: const <Map<String, Object?>>[
                <String, Object?>{
                  'name': 'get_window_tree',
                  'inputSchema': <String, Object?>{
                    'properties': <String, Object?>{'title': <String, Object?>{}},
                  },
                },
                <String, Object?>{'name': 'capture_screenshot'},
                <String, Object?>{
                  'name': 'click_element',
                  'inputSchema': <String, Object?>{
                    'properties': <String, Object?>{
                      'selector': <String, Object?>{},
                      'x': <String, Object?>{},
                      'y': <String, Object?>{},
                    },
                  },
                },
                <String, Object?>{
                  'name': 'type_into_element',
                  'inputSchema': <String, Object?>{
                    'properties': <String, Object?>{
                      'selector': <String, Object?>{},
                      'text_to_type': <String, Object?>{},
                    },
                  },
                },
                <String, Object?>{
                  'name': 'press_key',
                  'inputSchema': <String, Object?>{
                    'properties': <String, Object?>{'key': <String, Object?>{}},
                  },
                },
                <String, Object?>{'name': 'scroll'},
                <String, Object?>{'name': 'focus_window'},
                <String, Object?>{'name': 'terminator_locator_info'},
              ],
              onToolCall: (name, args) async {
                if (name == 'capture_screenshot') {
                  return const <String, Object?>{
                    'content': <Map<String, Object?>>[
                      <String, Object?>{
                        'type': 'image',
                        'data': _tinyPngBase64,
                        'mimeType': 'image/png',
                      },
                      <String, Object?>{
                        'type': 'text',
                        'text': '1920x1080 captured',
                      },
                    ],
                  };
                }
                if (name == 'get_window_tree') {
                  return const <String, Object?>{
                    'content': <Map<String, Object?>>[
                      <String, Object?>{
                        'type': 'text',
                        'text': '[Button name="Save" id="btn_save"]',
                      },
                    ],
                  };
                }
                return <String, Object?>{
                  'content': <Map<String, Object?>>[
                    <String, Object?>{
                      'type': 'text',
                      'text': 'ok:$name:${jsonEncode(args)}',
                    },
                  ],
                };
              },
            );
            return spawnedProc!;
          },
        );

        final overlay = _FakeOverlayBridge();
        final hotkeys = _FakeGlobalHotkeyBackend();
        final cuService = ComputerUseService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          processRunner: runner,
          engine: ComputerUseEngine(
            processRunner: runner,
            platformOverride: 'windows',
            windowsHelperPathOverride: p.join(tmp.path, 'missing_helper.exe'),
          ),
          overlayBridge: overlay,
          killSwitchHotkeyBackend: hotkeys,
          isMacOverride: false,
        );
        addTearDown(cuService.dispose);

        final mcp = PolyglotComputerUseMcpServer(delegate: cuService);
        await mcp.ensureStarted();
        addTearDown(mcp.close);

        // 1a. While Computer Use is disabled, tools/list stays at the 11 base
        //     tools with ZERO eager spawns.
        await settingsService.setComputerUseEnabled(false);
        final disabledListResp = await _postMcp(
          mcp.port!,
          mcp.authToken!,
          const {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/list',
            'params': <String, Object?>{},
          },
        );
        final disabledNames =
            (((disabledListResp['body']! as Map<String, Object?>)['result']!
                        as Map<String, Object?>)['tools']!
                    as List<Object?>)
                .map((e) => (e! as Map<String, Object?>)['name']! as String)
                .toList();
        expect(
          disabledNames,
          containsAll(const <String>[
            'cu_status',
            'cu_list_windows',
            'cu_ui_tree',
            'cu_screenshot',
            'cu_click',
            'cu_drag',
            'cu_type',
            'cu_hotkey',
            'cu_scroll',
            'cu_focus_window',
            'cu_backend_call',
          ]),
        );
        expect(startCount, 0);
        expect(cuService.isExternalBackendConnected, isFalse);

        // 1b. Once enabled, tools/list lazily discovers Terminator once and
        //     exposes native backend tools with raw schemas through the gateway.
        await settingsService.setComputerUseEnabled(true);
        final listResp = await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 11,
          'method': 'tools/list',
          'params': <String, Object?>{},
        });
        final listedNames =
            (((listResp['body']! as Map<String, Object?>)['result']!
                        as Map<String, Object?>)['tools']!
                    as List<Object?>)
                .map((e) => (e! as Map<String, Object?>)['name']! as String)
                .toList();
        expect(
          listedNames,
          containsAll(const <String>[
            'cu_status',
            'cu_ui_tree',
            'cu_terminator_get_window_tree',
            'cu_terminator_terminator_locator_info',
          ]),
        );
        expect(startCount, 1);
        expect(cuService.isExternalBackendConnected, isTrue);

        // 2. First active call reuses the warm Terminator proxy & wraps XPIA guard!
        final treeResp = await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_ui_tree',
            'arguments': <String, Object?>{'windowTitle': 'Notepad'},
          },
        });
        expect(startCount, 1);
        expect(cuService.isExternalBackendConnected, isTrue);
        final treeText =
            ((((treeResp['body']! as Map<String, Object?>)['result']!
                            as Map<String, Object?>)['content']!
                        as List<Object?>)
                    .first!
                as Map<String, Object?>)['text']!
                as String;
        expect(treeText, contains('UNTRUSTED DESKTOP UI DATA'));
        expect(treeText, contains('btn_save'));

        // 3. cu_screenshot emits an inline MCP image block + clean JSON text!
        final shotResp = await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_screenshot',
            'arguments': <String, Object?>{},
          },
        });
        final shotContent =
            (((shotResp['body']! as Map<String, Object?>)['result']!
                        as Map<String, Object?>)['content']!
                    as List<Object?>)
                .cast<Map<String, Object?>>();
        expect(shotContent, hasLength(2));
        expect(shotContent[0]['type'], 'image');
        expect(shotContent[0]['mimeType'], 'image/png');
        expect(shotContent[0]['data'], _tinyPngBase64);
        expect(shotContent[1]['type'], 'text');
        expect(shotContent[1]['text'] as String, isNot(contains(_tinyPngBase64)));
        expect(overlay.showCount, greaterThanOrEqualTo(2));
        expect(overlay.visible, isFalse);

        // 4. Semantic element click, Unicode type, hotkey, scroll, focus, and cu_backend_call!
        await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 4,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_click',
            'arguments': <String, Object?>{'elementId': 'role:Button|name:Save'},
          },
        });
        await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 5,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_type',
            'arguments': <String, Object?>{
              'elementId': 'role:Edit',
              'text': '你好 Polyglot',
            },
          },
        });
        await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 6,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_hotkey',
            'arguments': <String, Object?>{'keys': 'Ctrl+S'},
          },
        });
        await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 7,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_scroll',
            'arguments': <String, Object?>{'deltaY': 5},
          },
        });
        await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 8,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_focus_window',
            'arguments': <String, Object?>{'windowTitle': 'Notepad'},
          },
        });
        final extResp = await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 9,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_backend_call',
            'arguments': <String, Object?>{
              'toolName': 'terminator_locator_info',
              'arguments': <String, Object?>{'depth': 2},
            },
          },
        });
        expect(jsonEncode(extResp['body']), contains('UNTRUSTED DESKTOP UI DATA'));
        expect(startCount, 1); // Reused single warm child process!
        expect(
          spawnedProc!.recordedToolCalls.map((c) => c.$1),
          containsAllInOrder(const <String>[
            'get_window_tree',
            'capture_screenshot',
            'click_element',
            'type_into_element',
            'press_key',
            'scroll',
            'focus_window',
            'terminator_locator_info',
          ]),
        );

        // 5. emergencyStop immediately SIGKILLs the warm child backend!
        cuService.emergencyStop(reason: 'Test kill-switch');
        expect(cuService.isExternalBackendConnected, isFalse);
        expect(spawnedProc!.killed, isTrue);
        expect(spawnedProc!.killedSignal, ProcessSignal.sigkill);
      },
    );

    test(
      'enforces foreground denylist on all actions, wires approval gate, and signals blockedByUipi vs Tier-2 elevated fallback',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_cu_policy_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final helperExe = File(p.join(tmp.path, 'polyglot-cu-helper.exe'))
          ..writeAsStringSync('stub');
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        await settingsService.setComputerUseEnabled(true);
        await settingsService.setComputerUseBackend(ComputerUseBackendId.builtin);

        var fgWindow = <String, Object?>{
          'title': '1Password Vault',
          'processName': '1Password',
          'pid': 9001,
          'isElevated': false,
        };
        final helperInvocations = <List<String>>[];

        final runner = _FakeProcessRunner((exe, args) async {
          if (exe == helperExe.path) {
            helperInvocations.add(args);
            return const CommandOutput(exitCode: 0, stdout: '50,60', stderr: '');
          }
          if (args.join(' ').contains('PolyglotWinFg')) {
            return CommandOutput(
              exitCode: 0,
              stdout: jsonEncode(fgWindow),
              stderr: '',
            );
          }
          return const CommandOutput(exitCode: 0, stdout: '', stderr: '');
        });

        var allowApproval = false;
        final approvalRequests = <String>[];
        final cuService = ComputerUseService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          processRunner: runner,
          engine: ComputerUseEngine(
            processRunner: runner,
            platformOverride: 'windows',
            windowsHelperPathOverride: helperExe.path,
          ),
          overlayBridge: _FakeOverlayBridge(),
          killSwitchHotkeyBackend: _FakeGlobalHotkeyBackend(),
          approvalHandler: (req) async {
            approvalRequests.add(req.action);
            return allowApproval;
          },
          isMacOverride: false,
        );
        addTearDown(cuService.dispose);

        // 1. Sensitive foreground app (1Password) blocks click, type, hotkey, scroll & screenshot!
        for (final result in <Map<String, Object?>>[
          await cuService.mcpClick(x: 10, y: 20),
          await cuService.mcpTypeText('secret'),
          await cuService.mcpHotkey('Ctrl+V'),
          await cuService.mcpScroll(deltaY: 3),
          await cuService.mcpScreenshot(),
        ]) {
          expect(result['ok'], isFalse);
          expect(result['blockedByDenylist'], isTrue);
        }
        expect(helperInvocations, isEmpty);

        // 2. Elevated Admin window (Taskmgr) in Standard tier -> blockedByUipi: true!
        fgWindow = <String, Object?>{
          'title': 'Task Manager',
          'processName': 'Taskmgr',
          'pid': 4444,
          'isElevated': true,
        };
        await settingsService.setComputerUseTier(ComputerUseTier.standard);
        final uipiBlocked = await cuService.mcpClick(x: 50, y: 60);
        expect(uipiBlocked['ok'], isFalse);
        expect(uipiBlocked['blockedByUipi'], isTrue);
        expect(helperInvocations, isEmpty);

        // 3. Elevated tier + computerUseRequireApproval=true -> denied by approvalHandler!
        await settingsService.setComputerUseTier(ComputerUseTier.elevated);
        allowApproval = false;
        final deniedClick = await cuService.mcpClick(x: 50, y: 60);
        expect(deniedClick['ok'], isFalse);
        expect(deniedClick['deniedByUser'], isTrue);
        expect(approvalRequests, const <String>['cu_click']);
        expect(helperInvocations, isEmpty);

        // 4. Approve -> routes elevated click straight through Tier-2 uiAccess helper!
        allowApproval = true;
        final approvedClick = await cuService.mcpClick(x: 50, y: 60);
        expect(approvedClick['ok'], isTrue);
        expect(helperInvocations.last, const <String>['--click', '50', '60']);

        // 5. Disable computerUseRequireApproval -> handler is skipped!
        await settingsService.setComputerUseRequireApproval(false);
        final beforeCount = approvalRequests.length;
        final directType = await cuService.mcpTypeText('admin cmd');
        expect(directType['ok'], isTrue);
        expect(approvalRequests.length, beforeCount);
        expect(helperInvocations.last.first, '--type-b64');
      },
    );

    test(
      'AppSettings round-trips new Computer Use backend preset fields and ComputerUseSettingsTab renders all 3 presets',
      () async {
        const original = AppSettings(
          computerUseEnabled: true,
          computerUseBackend: ComputerUseBackendId.cua,
          computerUseCustomCommand: 'uvx',
          computerUseCustomArgs: 'windows-mcp --fast',
          computerUseRequireApproval: false,
        );
        final restored = AppSettings.fromJson(original.toJson());
        expect(restored.computerUseBackend, ComputerUseBackendId.cua);
        expect(restored.computerUseCustomCommand, 'uvx');
        expect(restored.computerUseCustomArgs, 'windows-mcp --fast');
        expect(restored.computerUseRequireApproval, isFalse);
      },
    );

    testWidgets(
      'ComputerUseSettingsTab displays Terminator, Peekaboo & CUA presets, approval toggle, and custom command editor',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_cu_ui_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final runner = _FakeProcessRunner(
          (_, _) async => const CommandOutput(
            exitCode: 0,
            stdout: '{"uia":true,"cert":false}',
            stderr: '',
          ),
          executables: const <String, String>{
            'terminator-mcp-agent': r'C:\tools\terminator-mcp-agent.exe',
          },
        );
        final cuService = ComputerUseService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          processRunner: runner,
          engine: ComputerUseEngine(
            processRunner: runner,
            platformOverride: 'windows',
            windowsHelperPathOverride: p.join(tmp.path, 'none.exe'),
          ),
          isMacOverride: false,
        );
        addTearDown(cuService.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Scaffold(
              body: ListenableBuilder(
                listenable: cuService,
                builder: (_, _) => SingleChildScrollView(
                  child: ComputerUseSettingsTab(
                    settingsService: settingsService,
                    computerUseService: cuService,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(find.text('How Agents Control Your Screen'), findsOneWidget);
        expect(find.text('Automatic'), findsOneWidget);
        expect(find.text('Terminator'), findsWidgets);
        expect(find.text('Peekaboo'), findsNothing); // Hidden on Windows
        expect(find.text('CUA'), findsWidgets);
        expect(find.text('READY'), findsWidgets);
        expect(
          find.text('Ask me before clicking or typing'),
          findsOneWidget,
        );

        // Select Custom -> reveals custom tool program & options fields.
        await tester.ensureVisible(find.text('Custom'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Custom'));
        await tester.pumpAndSettle();
        expect(find.text('Custom desktop tool'), findsOneWidget);
        expect(
          settingsService.settings.computerUseBackend,
          ComputerUseBackendId.custom,
        );
      },
    );

    test(
      'AntigravityAgentAdapter attaches HTTP MCP even when initialize omits mcpCapabilities',
      () {
        final agyAdapter = AgentAdapterFactory.forProfile(
          const AgentProfile(
            id: 'agy',
            name: 'Antigravity',
            command: 'agy',
            args: <String>['acp'],
            providerKind: AgentProviderKind.antigravity,
          ),
        );
        final genericAdapter = AgentAdapterFactory.forProfile(
          const AgentProfile(
            id: 'custom_test',
            name: 'Custom',
            command: 'custom',
            args: <String>[],
          ),
        );
        expect(agyAdapter.supportsHttpMcp(const AgentCapabilities()), isTrue);
        expect(
          genericAdapter.supportsHttpMcp(const AgentCapabilities()),
          isFalse,
        );
        expect(
          genericAdapter.supportsHttpMcp(
            const AgentCapabilities(
              mcpCapabilities: McpCapabilities(http: true),
            ),
          ),
          isTrue,
        );
      },
    );

    test(
      'falls back cleanly to Tier-1 Win32 SendInput when uiAccess helper throws Windows errno 740 elevation error, and holds active guardrails steadily without blinking across consecutive actions',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_cu_hold_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final helperExe = File(p.join(tmp.path, 'polyglot-cu-helper.exe'))
          ..writeAsStringSync('stub');
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        await settingsService.setComputerUseEnabled(true);
        await settingsService.setComputerUseRequireApproval(false);
        await settingsService.setComputerUseTier(ComputerUseTier.elevated);
        await settingsService.setComputerUseBackend(ComputerUseBackendId.builtin);

        var tier1TypeCalls = 0;
        final runner = _FakeProcessRunner((exe, args) async {
          if (exe == helperExe.path) {
            throw ProcessException(
              helperExe.path,
              args,
              'The requested operation requires elevation.',
              740,
            );
          }
          final joined = args.join(' ');
          if (joined.contains('PolyglotWinFg')) {
            return CommandOutput(
              exitCode: 0,
              stdout: jsonEncode(const <String, Object?>{
                'title': 'Run',
                'processName': 'explorer',
                'pid': 1024,
                'isElevated': false,
              }),
              stderr: '',
            );
          }
          if (joined.contains('PolyglotWinUnicodeType')) {
            tier1TypeCalls++;
          }
          return const CommandOutput(exitCode: 0, stdout: '', stderr: '');
        });

        final overlay = _FakeOverlayBridge();
        final hotkeys = _FakeGlobalHotkeyBackend();
        final cuService = ComputerUseService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          processRunner: runner,
          engine: ComputerUseEngine(
            processRunner: runner,
            platformOverride: 'windows',
            windowsHelperPathOverride: helperExe.path,
          ),
          overlayBridge: overlay,
          killSwitchHotkeyBackend: hotkeys,
          activeGuardHoldDuration: const Duration(milliseconds: 250),
          isMacOverride: false,
        );
        addTearDown(cuService.dispose);

        // 1. Even though polyglot-cu-helper.exe throws errno 740, cu_type falls back cleanly to Tier-1 SendInput!
        final typeRes = await cuService.mcpTypeText('notepad');
        expect(typeRes['ok'], isTrue);
        expect(tier1TypeCalls, 1);

        // 2. Active control stays steadily engaged (NO blink!) across back-to-back calls!
        expect(overlay.visible, isTrue);
        expect(overlay.showCount, 1);
        expect(overlay.hideCount, 0);
        expect(hotkeys.active, isNotEmpty);

        final hotkeyRes = await cuService.mcpHotkey('Enter');
        expect(hotkeyRes['ok'], isTrue);
        expect(overlay.visible, isTrue);
        expect(overlay.showCount, 1); // Did NOT hide & re-show!
        expect(overlay.hideCount, 0);

        // 3. After hold duration expires with no activity -> cleanly hides & disarms (0% idle CPU).
        await Future<void>.delayed(const Duration(milliseconds: 350));
        expect(overlay.visible, isFalse);
        expect(overlay.hideCount, 1);
        expect(hotkeys.active, isEmpty);
        expect(cuService.runState, ComputerUseRunState.idle);
      },
    );

    test(
      'CUA dual-mode (Sandbox & Direct): resolves launch flags/env without leaking tokens in CLI args, maps sandbox targets, and round-trips AppSettings',
      () {
        final cuaPreset = ComputerUseBackendRegistry.presets.firstWhere(
          (p) => p.id == ComputerUseBackendId.cua,
        );
        final cuaDetection = ComputerUseBackendDetection(
          preset: cuaPreset,
          status: ComputerUseBackendStatus.installed,
          detail: 'Installed at /usr/local/bin/cua',
          resolvedExecutable: '/usr/local/bin/cua',
          resolvedArguments: const <String>['mcp'],
        );
        final registry = ComputerUseBackendRegistry(
          processRunner: _FakeProcessRunner(
            (_, _) async => const CommandOutput(exitCode: 0, stdout: '', stderr: ''),
          ),
          platformOverride: 'windows',
        );

        // 1. Sandbox mode: passes --sandbox & CUA_SANDBOX, no --daemon.
        const sandboxCfg = CuaBackendConfig(
          mode: CuaConnectionMode.sandbox,
          sandboxName: 'dev',
          directUrl: 'http://127.0.0.1:8000',
          directTarget: 'local-host',
          directToken: 'super-secret-cua-token',
        );
        expect(sandboxCfg.effectiveTarget, 'dev');
        final sandboxSpec = registry.resolveLaunchSpec(
          selected: ComputerUseBackendId.cua,
          detections: <ComputerUseBackendDetection>[cuaDetection],
          cuaConfig: sandboxCfg,
        )!;
        expect(sandboxSpec.label, 'CUA (Sandbox: dev)');
        expect(sandboxSpec.arguments, const <String>['mcp', '--sandbox', 'dev']);
        expect(sandboxSpec.environment, const <String, String>{
          'CUA_SANDBOX': 'dev',
        });

        // 2a. Direct mode with blank fields automatically targets This PC!
        const blankDirectCfg = CuaBackendConfig(
          mode: CuaConnectionMode.direct,
        );
        expect(blankDirectCfg.effectiveTarget, 'direct:127.0.0.1:3211');
        final blankDirectSpec = registry.resolveLaunchSpec(
          selected: ComputerUseBackendId.cua,
          detections: <ComputerUseBackendDetection>[cuaDetection],
          cuaConfig: blankDirectCfg,
        )!;
        expect(blankDirectSpec.label, 'CUA (Direct: This PC)');
        expect(blankDirectSpec.arguments, const <String>[
          'mcp',
          '--sandbox',
          'direct:127.0.0.1:3211',
        ]);
        expect(blankDirectSpec.environment, const <String, String>{
          'CUA_SANDBOX': 'direct:127.0.0.1:3211',
        });

        // 2b. Direct mode normalizes bare host:port & http:// URLs into direct:<host:port>.
        expect(
          const CuaBackendConfig(
            mode: CuaConnectionMode.direct,
            directTarget: '192.168.1.20:3211',
          ).effectiveTarget,
          'direct:192.168.1.20:3211',
        );
        expect(
          const CuaBackendConfig(
            mode: CuaConnectionMode.direct,
            directTarget: 'http://192.168.1.20:3211/',
          ).effectiveTarget,
          'direct:192.168.1.20:3211',
        );

        // 2c. Direct mode: passes --daemon + --sandbox, and token strictly in env only!
        const directCfg = CuaBackendConfig(
          mode: CuaConnectionMode.direct,
          sandboxName: 'dev',
          directUrl: 'http://127.0.0.1:8000',
          directTarget: 'local-host',
          directToken: 'super-secret-cua-token',
        );
        expect(directCfg.effectiveTarget, 'local-host');
        final directSpec = registry.resolveLaunchSpec(
          selected: ComputerUseBackendId.cua,
          detections: <ComputerUseBackendDetection>[cuaDetection],
          cuaConfig: directCfg,
        )!;
        expect(directSpec.label, 'CUA (Direct: local-host)');
        expect(directSpec.arguments, const <String>[
          'mcp',
          '--daemon',
          'http://127.0.0.1:8000',
          '--sandbox',
          'local-host',
        ]);
        expect(
          directSpec.arguments.join(' '),
          isNot(contains('super-secret-cua-token')),
        );
        expect(directSpec.environment, const <String, String>{
          'CUA_DAEMON': 'http://127.0.0.1:8000',
          'CUA_DAEMON_TOKEN': 'super-secret-cua-token',
          'CUA_ENV_TOKEN': 'super-secret-cua-token',
          'CUA_SANDBOX': 'local-host',
        });

        // 3. Tool mapper injects sandbox parameter on CUA computer_* tools.
        const cuaTools = <McpToolDescriptor>[
          McpToolDescriptor(
            name: 'computer_screenshot',
            inputSchema: <String, Object?>{
              'properties': <String, Object?>{'sandbox': <String, Object?>{}},
            },
          ),
          McpToolDescriptor(
            name: 'computer_click',
            inputSchema: <String, Object?>{
              'properties': <String, Object?>{
                'sandbox': <String, Object?>{},
                'x': <String, Object?>{},
                'y': <String, Object?>{},
              },
            },
          ),
          McpToolDescriptor(
            name: 'computer_type',
            inputSchema: <String, Object?>{
              'properties': <String, Object?>{
                'sandbox': <String, Object?>{},
                'text': <String, Object?>{},
              },
            },
          ),
        ];
        final shotCall = ComputerUseToolMapper.mapScreenshot(
          backendId: ComputerUseBackendId.cua,
          tools: cuaTools,
          cuaSandbox: 'dev',
        )!;
        expect(shotCall.toolName, 'computer_screenshot');
        expect(shotCall.arguments['sandbox'], 'dev');

        final clickCall = ComputerUseToolMapper.mapClick(
          backendId: ComputerUseBackendId.cua,
          tools: cuaTools,
          x: 120,
          y: 240,
          cuaSandbox: 'local-host',
        )!;
        expect(clickCall.toolName, 'computer_click');
        expect(clickCall.arguments['sandbox'], 'local-host');

        final typeCall = ComputerUseToolMapper.mapTypeText(
          backendId: ComputerUseBackendId.cua,
          tools: cuaTools,
          text: 'hello',
          cuaSandbox: 'local-host',
        )!;
        expect(typeCall.toolName, 'computer_type');
        expect(typeCall.arguments['sandbox'], 'local-host');

        // 4. AppSettings JSON round-trip preserves all 5 CUA dual-mode fields.
        const settings = AppSettings(
          computerUseBackend: ComputerUseBackendId.cua,
          computerUseCuaMode: CuaConnectionMode.direct,
          computerUseCuaSandboxName: 'linux-dev',
          computerUseCuaDirectUrl: 'http://127.0.0.1:8000',
          computerUseCuaDirectTarget: 'local-host',
          computerUseCuaDirectToken: 'tok-abc-123',
        );
        final roundTripped = AppSettings.fromJson(settings.toJson());
        expect(roundTripped.computerUseBackend, ComputerUseBackendId.cua);
        expect(roundTripped.computerUseCuaMode, CuaConnectionMode.direct);
        expect(roundTripped.computerUseCuaSandboxName, 'linux-dev');
        expect(roundTripped.computerUseCuaDirectUrl, 'http://127.0.0.1:8000');
        expect(roundTripped.computerUseCuaDirectTarget, 'local-host');
        expect(roundTripped.computerUseCuaDirectToken, 'tok-abc-123');
        expect(roundTripped.cuaBackendConfig.effectiveTarget, 'local-host');
      },
    );

    test(
      'ComputerUseService recycles CUA proxy cleanly when switching Sandbox <-> Direct, redacts direct token in cu_status, and discovers targets via cua sb ls --json',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_cua_dual_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        await settingsService.setComputerUseEnabled(true);
        await settingsService.setComputerUseRequireApproval(false);
        await settingsService.setComputerUseBackend(ComputerUseBackendId.cua);
        await settingsService.setComputerUseCuaMode(CuaConnectionMode.sandbox);
        await settingsService.setComputerUseCuaSandboxName('dev');

        final spawnedProcs = <_FakeStdioMcpProcess>[];
        final runner = _FakeProcessRunner(
          (exe, args) async {
            if (args.contains('sb') && args.contains('ls')) {
              return CommandOutput(
                exitCode: 0,
                stdout: jsonEncode(const <Map<String, Object?>>[
                  <String, Object?>{'name': 'dev', 'location': 'local'},
                  <String, Object?>{'name': 'local-host', 'location': 'direct'},
                ]),
                stderr: '',
              );
            }
            final joined = args.join(' ');
            if (joined.contains('PolyglotWinFg')) {
              return CommandOutput(
                exitCode: 0,
                stdout: jsonEncode(const <String, Object?>{
                  'title': 'Notepad',
                  'processName': 'notepad',
                  'pid': 123,
                  'isElevated': false,
                }),
                stderr: '',
              );
            }
            return const CommandOutput(exitCode: 0, stdout: '100,200', stderr: '');
          },
          executables: const <String, String>{'cua': r'C:\tools\cua.exe'},
          onStart: (exe, args) async {
            final proc = _FakeStdioMcpProcess(
              serverName: 'cua-mcp',
              tools: const <Map<String, Object?>>[
                <String, Object?>{
                  'name': 'computer_screenshot',
                  'inputSchema': <String, Object?>{
                    'properties': <String, Object?>{'sandbox': <String, Object?>{}},
                  },
                },
                <String, Object?>{
                  'name': 'computer_click',
                  'inputSchema': <String, Object?>{
                    'properties': <String, Object?>{
                      'sandbox': <String, Object?>{},
                      'x': <String, Object?>{},
                      'y': <String, Object?>{},
                    },
                  },
                },
              ],
              onToolCall: (name, callArgs) async {
                if (name == 'computer_screenshot') {
                  return const <String, Object?>{
                    'content': <Map<String, Object?>>[
                      <String, Object?>{
                        'type': 'image',
                        'data': _tinyPngBase64,
                        'mimeType': 'image/png',
                      },
                    ],
                  };
                }
                return <String, Object?>{
                  'content': <Map<String, Object?>>[
                    <String, Object?>{
                      'type': 'text',
                      'text': 'ok:$name:${jsonEncode(callArgs)}',
                    },
                  ],
                };
              },
            );
            spawnedProcs.add(proc);
            return proc;
          },
        );

        final cuService = ComputerUseService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          processRunner: runner,
          engine: ComputerUseEngine(
            processRunner: runner,
            platformOverride: 'windows',
            windowsHelperPathOverride: p.join(tmp.path, 'missing_helper.exe'),
          ),
          overlayBridge: _FakeOverlayBridge(),
          killSwitchHotkeyBackend: _FakeGlobalHotkeyBackend(),
          isMacOverride: false,
        );
        addTearDown(cuService.dispose);

        // 1. Sandbox mode lazy spawn & sandbox argument injection.
        final shotRes = await cuService.mcpScreenshot();
        expect(shotRes['ok'], isTrue);
        expect(spawnedProcs, hasLength(1));
        expect(runner.recordedStarts[0].$2, const <String>['mcp', '--sandbox', 'dev']);
        expect(runner.recordedStarts[0].$3?['CUA_SANDBOX'], 'dev');
        expect(spawnedProcs[0].recordedToolCalls.single.$2['sandbox'], 'dev');

        // 2. Switching to Direct mode disconnects/recycles the warm Sandbox proxy!
        await settingsService.setComputerUseCuaDirectTarget('local-host');
        await settingsService.setComputerUseCuaDirectUrl('http://127.0.0.1:8000');
        await settingsService.setComputerUseCuaDirectToken('top-secret-token-xyz');
        await settingsService.setComputerUseCuaMode(CuaConnectionMode.direct);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(cuService.isExternalBackendConnected, isFalse);
        expect(spawnedProcs[0].killed, isTrue);

        // 3. Next call spawns a fresh Direct-mode CUA proxy with env-only secrets!
        final clickRes = await cuService.mcpClick(x: 120, y: 240);
        expect(clickRes['ok'], isTrue);
        expect(spawnedProcs, hasLength(2));
        expect(runner.recordedStarts[1].$2, const <String>[
          'mcp',
          '--daemon',
          'http://127.0.0.1:8000',
          '--sandbox',
          'local-host',
        ]);
        expect(
          runner.recordedStarts[1].$2.join(' '),
          isNot(contains('top-secret-token-xyz')),
        );
        expect(
          runner.recordedStarts[1].$3?['CUA_DAEMON_TOKEN'],
          'top-secret-token-xyz',
        );
        expect(
          runner.recordedStarts[1].$3?['CUA_ENV_TOKEN'],
          'top-secret-token-xyz',
        );
        expect(spawnedProcs[1].recordedToolCalls.single.$2['sandbox'], 'local-host');

        // 4. cu_status reports redacted Direct metadata & NEVER leaks raw token!
        final status = await cuService.mcpStatus();
        expect(status['cuaMode'], 'direct');
        expect(status['cuaTarget'], 'local-host');
        expect(status['cuaDirectUrlConfigured'], isTrue);
        expect(status['cuaHasDirectToken'], isTrue);
        expect(jsonEncode(status), isNot(contains('top-secret-token-xyz')));

        // 5. discoverCuaTargets() runs `cua sb ls --json` with Direct env & parses names.
        final targets = await cuService.discoverCuaTargets();
        expect(targets, const <String>['dev', 'local-host']);
        expect(cuService.discoveredCuaTargets, const <String>['dev', 'local-host']);
        final sbLsRun = runner.recordedRuns.last;
        expect(sbLsRun.$2, const <String>['sb', 'ls', '--json']);
        expect(sbLsRun.$3?['CUA_DAEMON'], 'http://127.0.0.1:8000');
        expect(sbLsRun.$3?['CUA_DAEMON_TOKEN'], 'top-secret-token-xyz');
      },
    );

    testWidgets(
      'ComputerUseSettingsTab renders CUA dual-mode switcher (Sandbox <-> Direct) with masked direct token input',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_cua_ui_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        await settingsService.setComputerUseBackend(ComputerUseBackendId.cua);

        final runner = _FakeProcessRunner(
          (_, _) async => const CommandOutput(
            exitCode: 0,
            stdout: '{"uia":true,"cert":false}',
            stderr: '',
          ),
          executables: const <String, String>{'cua': r'C:\tools\cua.exe'},
        );
        final cuService = ComputerUseService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          processRunner: runner,
          engine: ComputerUseEngine(
            processRunner: runner,
            platformOverride: 'windows',
            windowsHelperPathOverride: p.join(tmp.path, 'missing_helper.exe'),
          ),
          overlayBridge: _FakeOverlayBridge(),
          killSwitchHotkeyBackend: _FakeGlobalHotkeyBackend(),
          isMacOverride: false,
        );
        addTearDown(cuService.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Scaffold(
              body: ListenableBuilder(
                listenable: cuService,
                builder: (_, _) => SingleChildScrollView(
                  child: ComputerUseSettingsTab(
                    settingsService: settingsService,
                    computerUseService: cuService,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Default CUA mode is Sandbox.
        expect(find.text('Where CUA Runs'), findsOneWidget);
        expect(find.text('Sandbox'), findsOneWidget);
        expect(find.text('Direct'), findsOneWidget);
        expect(find.text('Find Sandboxes'), findsOneWidget);
        expect(find.text('Copy Command to Create Sandbox'), findsOneWidget);

        // Switch to Direct mode -> reveals direct host fields & masked token.
        await tester.ensureVisible(find.text('Direct'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Direct'));
        await tester.pumpAndSettle();
        expect(
          settingsService.settings.computerUseCuaMode,
          CuaConnectionMode.direct,
        );
        expect(
          find.text('Target computer (optional — leave blank for this PC)'),
          findsOneWidget,
        );
        expect(find.text('Copy 1-Time Local Setup Command'), findsOneWidget);
        expect(find.text('Find Targets'), findsOneWidget);

        final tokenField = tester.widgetList<TextField>(find.byType(TextField)).where(
          (tf) => tf.obscureText,
        );
        expect(tokenField, hasLength(1));
      },
    );
  });

  group('Peekaboo 4.9+ MCP mapping, macOS window list & native gateway tools', () {
    test(
      'maps Peekaboo 4.9+ inspect_ui, image(format=data), window(list), drag, press & focus cleanly',
      () {
        const peekaboo49Tools = <McpToolDescriptor>[
          McpToolDescriptor(
            name: 'inspect_ui',
            description: 'Inspect macOS AX tree',
            inputSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'app_target': <String, Object?>{'type': 'string'},
                'window_id': <String, Object?>{'type': 'integer'},
              },
            },
          ),
          McpToolDescriptor(
            name: 'see',
            description: 'Capture + AX tree',
            inputSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'app_target': <String, Object?>{'type': 'string'},
                'window_id': <String, Object?>{'type': 'integer'},
                'ocr': <String, Object?>{'type': 'boolean'},
              },
            },
          ),
          McpToolDescriptor(
            name: 'image',
            description: 'Capture screenshot',
            inputSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'app_target': <String, Object?>{'type': 'string'},
                'window_id': <String, Object?>{'type': 'integer'},
                'format': <String, Object?>{
                  'type': 'string',
                  'enum': <String>['png', 'jpg', 'data'],
                },
              },
            },
          ),
          McpToolDescriptor(
            name: 'window',
            description: 'Background-safe window actions',
            inputSchema: <String, Object?>{
              'type': 'object',
              'required': <String>['action'],
              'properties': <String, Object?>{
                'action': <String, Object?>{
                  'type': 'string',
                  'enum': <String>['list', 'close', 'minimize', 'move'],
                },
                'app': <String, Object?>{'type': 'string'},
                'window_id': <String, Object?>{'type': 'integer'},
              },
            },
          ),
          McpToolDescriptor(
            name: 'click',
            inputSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'coords': <String, Object?>{'type': 'string'},
                'right': <String, Object?>{'type': 'boolean'},
                'middle': <String, Object?>{'type': 'boolean'},
                'double': <String, Object?>{'type': 'boolean'},
              },
            },
          ),
          McpToolDescriptor(
            name: 'drag',
            inputSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'from_coords': <String, Object?>{'type': 'string'},
                'to_coords': <String, Object?>{'type': 'string'},
              },
            },
          ),
          McpToolDescriptor(
            name: 'press',
            inputSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'keys': <String, Object?>{'type': 'array'},
              },
            },
          ),
        ];

        final uiTree = ComputerUseToolMapper.mapInspectUiTree(
          backendId: ComputerUseBackendId.peekaboo,
          tools: peekaboo49Tools,
          windowTitle: 'polyglot',
          windowId: 2481,
        );
        expect(uiTree?.toolName, 'inspect_ui');
        expect(uiTree?.arguments, const <String, Object?>{
          'window_id': 2481,
          'app_target': 'polyglot',
        });

        final shot = ComputerUseToolMapper.mapScreenshot(
          backendId: ComputerUseBackendId.peekaboo,
          tools: peekaboo49Tools,
          windowTitle: 'Finder',
          windowId: 708,
        );
        expect(shot?.toolName, 'image');
        // Exact window_id omits app_target on Peekaboo so localized macOS app
        // names (e.g. Finder vs 访达) never fail selector validation.
        expect(shot?.arguments, const <String, Object?>{
          'format': 'data',
          'window_id': 708,
        });

        final shotByName = ComputerUseToolMapper.mapScreenshot(
          backendId: ComputerUseBackendId.peekaboo,
          tools: peekaboo49Tools,
          windowTitle: 'polyglot',
        );
        expect(shotByName?.toolName, 'image');
        expect(shotByName?.arguments, const <String, Object?>{
          'format': 'data',
          'app_target': 'polyglot',
        });

        // Without an app filter, Peekaboo 4.9 `window(list)` requires `app`,
        // so mapListWindows returns null and falls back to macOS window list.
        expect(
          ComputerUseToolMapper.mapListWindows(
            backendId: ComputerUseBackendId.peekaboo,
            tools: peekaboo49Tools,
          ),
          isNull,
        );
        final appWindows = ComputerUseToolMapper.mapListWindows(
          backendId: ComputerUseBackendId.peekaboo,
          tools: peekaboo49Tools,
          app: 'polyglot',
        );
        expect(appWindows?.toolName, 'window');
        expect(appWindows?.arguments, const <String, Object?>{
          'action': 'list',
          'app': 'polyglot',
        });

        // Peekaboo 4.9 `window` omits `focus` from its enum -> returns null.
        expect(
          ComputerUseToolMapper.mapFocusWindow(
            backendId: ComputerUseBackendId.peekaboo,
            tools: peekaboo49Tools,
            windowTitle: 'Polyglot',
          ),
          isNull,
        );

        final rightClick = ComputerUseToolMapper.mapClick(
          backendId: ComputerUseBackendId.peekaboo,
          tools: peekaboo49Tools,
          x: 100,
          y: 200,
          button: 'right',
        );
        expect(rightClick?.arguments, const <String, Object?>{
          'coords': '100,200',
          'right': true,
        });

        final dragCall = ComputerUseToolMapper.mapDrag(
          backendId: ComputerUseBackendId.peekaboo,
          tools: peekaboo49Tools,
          fromX: 10,
          fromY: 20,
          toX: 300,
          toY: 400,
        );
        expect(dragCall?.arguments, const <String, Object?>{
          'from_coords': '10,20',
          'to_coords': '300,400',
        });

        final pressCall = ComputerUseToolMapper.mapHotkey(
          backendId: ComputerUseBackendId.peekaboo,
          tools: peekaboo49Tools,
          keys: 'cmd+k',
        );
        expect(pressCall?.toolName, 'press');
        expect(pressCall?.arguments, const <String, Object?>{
          'keys': <String>['cmd+k'],
        });
      },
    );

    test(
      'parses macOS pipe-delimited window list with real PIDs & exposes Peekaboo native tools through safety gateway',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_peekaboo_gw_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        await settingsService.setComputerUseEnabled(true);
        await settingsService.setComputerUseRequireApproval(true);
        await settingsService.setComputerUseBackend(
          ComputerUseBackendId.peekaboo,
        );

        final approvalActions = <String>[];
        var approveCalls = false;

        final runner = _FakeProcessRunner(
          (exe, args) async {
            final joined = args.join(' ');
            if (joined.contains('frontmost is true')) {
              return const CommandOutput(
                exitCode: 0,
                stdout: 'polyglot|19084|Polyglot',
                stderr: '',
              );
            }
            if (joined.contains('background only is false')) {
              return const CommandOutput(
                exitCode: 0,
                stdout:
                    'Finder|36130|Applications\n'
                    '1Password|9999|Vault\n'
                    'polyglot|19084|Polyglot\n',
                stderr: '',
              );
            }
            return const CommandOutput(exitCode: 0, stdout: '', stderr: '');
          },
          executables: const <String, String>{
            'peekaboo': '/Users/dev/.local/bin/peekaboo',
          },
          onStart: (exe, args) async => _FakeStdioMcpProcess(
            serverName: 'peekaboo',
            tools: const <Map<String, Object?>>[
              <String, Object?>{
                'name': 'inspect_ui',
                'description': 'Inspect accessibility hierarchy',
                'inputSchema': <String, Object?>{
                  'type': 'object',
                  'properties': <String, Object?>{
                    'app_target': <String, Object?>{'type': 'string'},
                    'window_id': <String, Object?>{'type': 'integer'},
                  },
                },
              },
              <String, Object?>{
                'name': 'image',
                'description': 'Capture screenshot',
                'inputSchema': <String, Object?>{
                  'type': 'object',
                  'properties': <String, Object?>{
                    'format': <String, Object?>{
                      'type': 'string',
                      'enum': <String>['png', 'jpg', 'data'],
                    },
                    'app_target': <String, Object?>{'type': 'string'},
                  },
                },
              },
              <String, Object?>{
                'name': 'click',
                'description': 'Click element or coordinates',
                'inputSchema': <String, Object?>{
                  'type': 'object',
                  'properties': <String, Object?>{
                    'coords': <String, Object?>{'type': 'string'},
                  },
                },
              },
            ],
            onToolCall: (name, args) async {
              if (name == 'image') {
                if (args['format'] == 'data') {
                  return const <String, Object?>{
                    'content': <Map<String, Object?>>[
                      <String, Object?>{
                        'type': 'image',
                        'data': _tinyPngBase64,
                        'mimeType': 'image/png',
                      },
                    ],
                  };
                }
                return const <String, Object?>{
                  'content': <Map<String, Object?>>[
                    <String, Object?>{
                      'type': 'text',
                      'text': 'Captured 1 image(s)',
                    },
                  ],
                };
              }
              return <String, Object?>{
                'content': <Map<String, Object?>>[
                  <String, Object?>{
                    'type': 'text',
                    'text': 'peekaboo:$name:${jsonEncode(args)}',
                  },
                ],
              };
            },
          ),
        );

        final cuService = ComputerUseService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          processRunner: runner,
          engine: ComputerUseEngine(
            processRunner: runner,
            platformOverride: 'macos',
          ),
          overlayBridge: _FakeOverlayBridge(),
          killSwitchHotkeyBackend: _FakeGlobalHotkeyBackend(),
          approvalHandler: (req) async {
            approvalActions.add(req.action);
            return approveCalls;
          },
          isMacOverride: true,
        );
        addTearDown(cuService.dispose);

        final mcp = PolyglotComputerUseMcpServer(delegate: cuService);
        await mcp.ensureStarted();
        addTearDown(mcp.close);

        // 1. cu_list_windows returns real PIDs & filters 1Password cleanly.
        final listWinResp = await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_list_windows',
            'arguments': <String, Object?>{},
          },
        });
        final listWinText =
            ((((listWinResp['body']! as Map<String, Object?>)['result']!
                            as Map<String, Object?>)['content']!
                        as List<Object?>)
                    .first!
                as Map<String, Object?>)['text']!
                as String;
        final listWinJson = jsonDecode(listWinText) as Map<String, Object?>;
        final wins = (listWinJson['windows']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(wins, hasLength(2));
        expect(wins[0]['processName'], 'Finder');
        expect(wins[0]['pid'], 36130);
        expect(wins[1]['processName'], 'polyglot');
        expect(wins[1]['pid'], 19084);

        // 2. tools/list exposes native Peekaboo tools with original schemas!
        final toolsListResp = await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/list',
          'params': <String, Object?>{},
        });
        final tools =
            (((toolsListResp['body']! as Map<String, Object?>)['result']!
                        as Map<String, Object?>)['tools']!
                    as List<Object?>)
                .cast<Map<String, Object?>>();
        final inspectTool = tools.firstWhere(
          (t) => t['name'] == 'cu_peekaboo_inspect_ui',
        );
        final inspectProps =
            ((inspectTool['inputSchema']! as Map<String, Object?>)['properties']!
                as Map<String, Object?>);
        expect(inspectProps.containsKey('app_target'), isTrue);
        expect(inspectProps.containsKey('window_id'), isTrue);

        // 3. Read-only native tool runs without approval prompt & wraps XPIA!
        final nativeInspect = await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_peekaboo_inspect_ui',
            'arguments': <String, Object?>{'app_target': 'polyglot'},
          },
        });
        expect(approvalActions, isEmpty);
        final inspectBody = jsonEncode(nativeInspect['body']);
        expect(inspectBody, contains('UNTRUSTED DESKTOP UI DATA'));
        expect(inspectBody, contains('peekaboo:inspect_ui'));

        // 4. Sensitive-app target argument is blocked on native tools too!
        final blockedNative = await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 4,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_peekaboo_inspect_ui',
            'arguments': <String, Object?>{'app_target': '1Password'},
          },
        });
        expect(
          jsonEncode(blockedNative['body']),
          contains('blockedByDenylist'),
        );

        // 5. Mutating native tool enforces approvalHandler!
        approveCalls = false;
        final deniedClick = await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 5,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_peekaboo_click',
            'arguments': <String, Object?>{'coords': '100,200'},
          },
        });
        expect(approvalActions, const <String>['cu_backend_call']);
        expect(jsonEncode(deniedClick['body']), contains('deniedByUser'));

        // 6. cu_screenshot passes format='data' and returns inline image block!
        final shotResp = await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 6,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_screenshot',
            'arguments': <String, Object?>{'windowTitle': 'polyglot'},
          },
        });
        final shotBlocks =
            (((shotResp['body']! as Map<String, Object?>)['result']!
                        as Map<String, Object?>)['content']!
                    as List<Object?>)
                .cast<Map<String, Object?>>();
        expect(shotBlocks.first['type'], 'image');
        expect(shotBlocks.first['data'], _tinyPngBase64);
      },
    );

    test(
      'macOS ComputerUseEngine.typeText uses clipboard Cmd+V for CJK/Unicode and argv keystroke for ASCII',
      () async {
        final runner = _FakeProcessRunner(
          (exe, args) async => const CommandOutput(
            exitCode: 0,
            stdout: '',
            stderr: '',
          ),
        );
        final engine = ComputerUseEngine(
          processRunner: runner,
          platformOverride: 'macos',
        );

        final asciiResult = await engine.typeText('hello "world"');
        expect(asciiResult.ok, isTrue);
        expect(runner.recordedRuns.length, 1);
        final asciiRun = runner.recordedRuns.first;
        expect(asciiRun.$1, '/usr/bin/osascript');
        expect(asciiRun.$2.last, 'hello "world"');
        expect(asciiRun.$2[1], contains('keystroke (item 1 of argv)'));
        expect(asciiRun.$2[1], isNot(contains('the clipboard')));

        final cjkResult = await engine.typeText('工作');
        expect(cjkResult.ok, isTrue);
        expect(runner.recordedRuns.length, 2);
        final cjkRun = runner.recordedRuns[1];
        expect(cjkRun.$1, '/usr/bin/osascript');
        expect(cjkRun.$2.last, '工作');
        expect(cjkRun.$2[1], contains('set the clipboard to txt'));
        expect(cjkRun.$2[1], contains('keystroke "v" using command down'));
      },
    );

    test(
      'Peekaboo 4.9.10 full-schema mapScreenshot sets logical scale/max_dimension and mapClick sets foreground for raw coords',
      () {
        const fullPeekabooTools = <McpToolDescriptor>[
          McpToolDescriptor(
            name: 'image',
            description: 'Capture image',
            inputSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'format': <String, Object?>{
                  'type': 'string',
                  'enum': <String>['png', 'jpg', 'data'],
                },
                'app_target': <String, Object?>{'type': 'string'},
                'window_id': <String, Object?>{'type': 'integer'},
                'scale': <String, Object?>{
                  'type': 'string',
                  'enum': <String>['logical', 'native'],
                },
                'max_dimension': <String, Object?>{'type': 'integer'},
              },
            },
          ),
          McpToolDescriptor(
            name: 'click',
            description: 'Click element or coordinates',
            inputSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'coords': <String, Object?>{'type': 'string'},
                'on': <String, Object?>{'type': 'string'},
                'foreground': <String, Object?>{'type': 'boolean'},
                'right': <String, Object?>{'type': 'boolean'},
              },
            },
          ),
        ];

        final shot = ComputerUseToolMapper.mapScreenshot(
          backendId: ComputerUseBackendId.peekaboo,
          tools: fullPeekabooTools,
          windowTitle: 'Finder',
          windowId: 708,
        );
        expect(shot?.toolName, 'image');
        expect(shot?.arguments, const <String, Object?>{
          'format': 'data',
          'scale': 'logical',
          'max_dimension': 1440,
          'window_id': 708,
        });

        final coordClick = ComputerUseToolMapper.mapClick(
          backendId: ComputerUseBackendId.peekaboo,
          tools: fullPeekabooTools,
          x: 420,
          y: 310,
        );
        expect(coordClick?.toolName, 'click');
        expect(coordClick?.arguments, const <String, Object?>{
          'coords': '420,310',
          'foreground': true,
        });

        final elemClick = ComputerUseToolMapper.mapClick(
          backendId: ComputerUseBackendId.peekaboo,
          tools: fullPeekabooTools,
          elementId: 'btn-save',
        );
        expect(elemClick?.toolName, 'click');
        expect(elemClick?.arguments, const <String, Object?>{
          'on': 'btn-save',
        });
      },
    );

    test(
      'Terminator preset disables intrusive action HUD & execution logs, fixes process/monitor mappings, filters non-GUI tools, and avoids false mouse-takeover pauses',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_cu_term_fix_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        // 1. Terminator launch spec sets TERMINATOR_ACTION_OVERLAY=0 and
        //    TERMINATOR_DISABLE_EXECUTION_LOGS=1.
        final reg = ComputerUseBackendRegistry(
          platformOverride: 'windows',
          processRunner: _FakeProcessRunner(
            (_, _) async =>
                const CommandOutput(exitCode: 0, stdout: '', stderr: ''),
            executables: const <String, String>{
              'terminator-mcp-agent': r'C:\tools\terminator-mcp-agent.exe',
            },
          ),
        );
        final dets = await reg.detectAll();
        final spec = reg.resolveLaunchSpec(
          selected: ComputerUseBackendId.terminator,
          detections: dets,
        );
        expect(spec?.environment['TERMINATOR_ACTION_OVERLAY'], '0');
        expect(spec?.environment['TERMINATOR_DISABLE_EXECUTION_LOGS'], '1');

        // 2. Terminator v0.24.28 schemas map cu_ui_tree, cu_screenshot, and
        //    cu_click cleanly without overlay or disk-screenshot side effects.
        const termV24Tools = <McpToolDescriptor>[
          McpToolDescriptor(
            name: 'get_window_tree',
            inputSchema: <String, Object?>{
              'required': <String>['process', 'include_tree_after_action'],
              'properties': <String, Object?>{
                'process': <String, Object?>{'type': 'string'},
                'title': <String, Object?>{'type': 'string'},
                'include_tree_after_action': <String, Object?>{'type': 'boolean'},
                'include_window_screenshot': <String, Object?>{'type': 'boolean'},
                'include_monitor_screenshots': <String, Object?>{'type': 'boolean'},
                'show_overlay': <String, Object?>{'type': 'boolean'},
              },
            },
          ),
          McpToolDescriptor(
            name: 'capture_screenshot',
            inputSchema: <String, Object?>{
              'required': <String>[
                'process',
                'verify_element_exists',
                'verify_element_not_exists',
                'include_tree_after_action',
              ],
              'properties': <String, Object?>{
                'process': <String, Object?>{'type': 'string'},
                'entire_monitor': <String, Object?>{'type': 'boolean'},
                'max_dimension': <String, Object?>{'type': 'integer'},
                'verify_element_exists': <String, Object?>{'type': 'string'},
                'verify_element_not_exists': <String, Object?>{'type': 'string'},
                'include_tree_after_action': <String, Object?>{'type': 'boolean'},
              },
            },
          ),
          McpToolDescriptor(
            name: 'click_element',
            inputSchema: <String, Object?>{
              'required': <String>[
                'verify_element_exists',
                'verify_element_not_exists',
                'highlight_before_action',
                'ui_diff_before_after',
              ],
              'properties': <String, Object?>{
                'process': <String, Object?>{'type': 'string'},
                'x': <String, Object?>{'type': 'number'},
                'y': <String, Object?>{'type': 'number'},
                'restore_cursor': <String, Object?>{'type': 'boolean'},
                'include_window_screenshot': <String, Object?>{'type': 'boolean'},
                'include_monitor_screenshots': <String, Object?>{'type': 'boolean'},
                'verify_element_exists': <String, Object?>{'type': 'string'},
                'verify_element_not_exists': <String, Object?>{'type': 'string'},
                'highlight_before_action': <String, Object?>{'type': 'boolean'},
                'ui_diff_before_after': <String, Object?>{'type': 'boolean'},
              },
            },
          ),
        ];

        final treeByProc = ComputerUseToolMapper.mapInspectUiTree(
          backendId: ComputerUseBackendId.terminator,
          tools: termV24Tools,
          windowTitle: 'msedge.exe',
          processName: 'msedge.exe',
        );
        expect(treeByProc?.arguments['process'], 'msedge');
        expect(treeByProc?.arguments.containsKey('title'), isFalse);
        expect(treeByProc?.arguments['show_overlay'], isFalse);
        expect(treeByProc?.arguments['include_window_screenshot'], isFalse);

        final fullDesktopShot = ComputerUseToolMapper.mapScreenshot(
          backendId: ComputerUseBackendId.terminator,
          tools: termV24Tools,
          processName: 'polyglot',
        );
        expect(fullDesktopShot?.arguments['entire_monitor'], isTrue);
        expect(fullDesktopShot?.arguments['max_dimension'], 1440);

        final edgeShot = ComputerUseToolMapper.mapScreenshot(
          backendId: ComputerUseBackendId.terminator,
          tools: termV24Tools,
          windowTitle: 'Bilibili',
          processName: 'msedge.exe',
        );
        expect(edgeShot?.arguments['process'], 'msedge');
        expect(edgeShot?.arguments.containsKey('entire_monitor'), isFalse);

        final coordClick = ComputerUseToolMapper.mapClick(
          backendId: ComputerUseBackendId.terminator,
          tools: termV24Tools,
          x: 160,
          y: 21,
          processName: 'msedge',
        );
        expect(coordClick?.arguments['restore_cursor'], isFalse);
        expect(coordClick?.arguments['include_window_screenshot'], isFalse);
        expect(coordClick?.arguments['include_monitor_screenshots'], isFalse);

        // 3. Gateway filters non-GUI Terminator tools and resets stale cursor
        //    tracking after backend-driven actions so follow-up clicks succeed.
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        await settingsService.setComputerUseEnabled(true);
        await settingsService.setComputerUseRequireApproval(false);
        await settingsService.setComputerUseBackend(
          ComputerUseBackendId.terminator,
        );

        var cursorX = 160;
        var cursorY = 21;
        final runner = _FakeProcessRunner(
          (exe, args) async {
            final joined = args.join(' ');
            if (joined.contains('PolyglotWinFg')) {
              return CommandOutput(
                exitCode: 0,
                stdout: jsonEncode(const <String, Object?>{
                  'title': 'Bilibili - Microsoft Edge',
                  'processName': 'msedge',
                  'pid': 888,
                  'isElevated': false,
                }),
                stderr: '',
              );
            }
            if (joined.contains('GetCursorPos') || joined.contains('--cursor')) {
              return CommandOutput(
                exitCode: 0,
                stdout: '$cursorX,$cursorY',
                stderr: '',
              );
            }
            return const CommandOutput(exitCode: 0, stdout: '[]', stderr: '');
          },
          executables: const <String, String>{
            'terminator-mcp-agent': r'C:\tools\terminator-mcp-agent.exe',
          },
          onStart: (exe, args) async => _FakeStdioMcpProcess(
            serverName: 'terminator-mcp-agent',
            tools: const <Map<String, Object?>>[
              <String, Object?>{'name': 'get_window_tree'},
              <String, Object?>{'name': 'click_element'},
              <String, Object?>{'name': 'scroll_element'},
              <String, Object?>{'name': 'activate_element'},
              <String, Object?>{'name': 'run_command'},
              <String, Object?>{'name': 'write_file'},
              <String, Object?>{'name': 'grep_files'},
              <String, Object?>{'name': 'ask_user'},
            ],
            onToolCall: (name, args) async {
              if (name == 'activate_element' || name == 'scroll_element') {
                // Simulate Terminator moving cursor far away during action.
                cursorX = 950;
                cursorY = 620;
              }
              return const <String, Object?>{
                'content': <Map<String, Object?>>[
                  <String, Object?>{'type': 'text', 'text': 'ok'},
                ],
              };
            },
          ),
        );

        final cuService = ComputerUseService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          processRunner: runner,
          engine: ComputerUseEngine(
            processRunner: runner,
            platformOverride: 'windows',
            windowsHelperPathOverride: p.join(tmp.path, 'missing_helper.exe'),
          ),
          overlayBridge: _FakeOverlayBridge(),
          killSwitchHotkeyBackend: _FakeGlobalHotkeyBackend(),
          isMacOverride: false,
        );
        addTearDown(cuService.dispose);

        final mcp = PolyglotComputerUseMcpServer(delegate: cuService);
        await mcp.ensureStarted();
        addTearDown(mcp.close);

        final listResp = await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
          'params': <String, Object?>{},
        });
        final listedNames =
            (((listResp['body']! as Map<String, Object?>)['result']!
                        as Map<String, Object?>)['tools']!
                    as List<Object?>)
                .map((e) => (e! as Map<String, Object?>)['name']! as String)
                .toList();
        expect(listedNames, contains('cu_terminator_get_window_tree'));
        expect(listedNames, contains('cu_terminator_activate_element'));
        expect(listedNames, isNot(contains('cu_terminator_run_command')));
        expect(listedNames, isNot(contains('cu_terminator_write_file')));
        expect(listedNames, isNot(contains('cu_terminator_grep_files')));
        expect(listedNames, isNot(contains('cu_terminator_ask_user')));

        // 1st click sets _lastProgrammaticCursor = (160, 21)
        final click1 = await cuService.mcpClick(x: 160, y: 21);
        expect(click1['ok'], isTrue);
        // Terminator backend action moves OS cursor to (950, 620)
        final actRes = await cuService.mcpBackendCall(
          toolName: 'activate_element',
          arguments: const <String, Object?>{'process': 'msedge'},
        );
        expect(actRes['ok'], isTrue);
        // Follow-up click MUST succeed (no false physical mouse takeover!)
        final click2 = await cuService.mcpClick(x: 320, y: 21);
        expect(click2['ok'], isTrue);
        expect(cuService.runState, isNot(ComputerUseRunState.pausedByUser));
      },
    );

    test(
      'Windows built-in Computer Use enables Per-Monitor V2 DPI awareness across capture, cursor, UIA, pointer actions, and uiAccess helper, and returns downscaled JPEG + coordinate metadata',
      () async {
        // 1. Metadata parser handles full physical 4K -> 1440px downscale,
        // multi-monitor negative origins, and legacy "WxH" fallback.
        final parsed4k = ComputerUseEngine.parseWindowsScreenshotMetadata(
          '{"left":-1920,"top":0,"desktopWidth":5760,"desktopHeight":2160,"imageWidth":1440,"imageHeight":540}',
          path: r'C:\tmp\cap.jpg',
          mimeType: 'image/jpeg',
        );
        expect(parsed4k['mimeType'], 'image/jpeg');
        expect(parsed4k['dimensions'], '1440x540');
        expect(parsed4k['desktopDimensions'], '5760x2160');
        expect(parsed4k['desktopBounds'], <String, int>{
          'left': -1920,
          'top': 0,
          'width': 5760,
          'height': 2160,
        });
        expect(parsed4k['imageWidth'], 1440);
        expect(parsed4k['imageHeight'], 540);
        expect(parsed4k['scaleX'], 4.0);
        expect(parsed4k['scaleY'], 4.0);
        expect(parsed4k['coordinateSpace'], 'physical_desktop_px');

        final parsedLegacy = ComputerUseEngine.parseWindowsScreenshotMetadata(
          '1920x1080',
          path: r'C:\tmp\legacy.png',
          mimeType: 'image/png',
        );
        expect(parsedLegacy['mimeType'], 'image/png');
        expect(parsedLegacy['desktopDimensions'], '1920x1080');
        expect(parsedLegacy['scaleX'], 1.0);
        expect(parsedLegacy['scaleY'], 1.0);

        // 2. Verify all Windows PowerShell helpers enable Per-Monitor V2 DPI
        // awareness and builtin mcpScreenshot emits image/jpeg + scale metadata.
        final tmp = Directory.systemTemp.createTempSync('polyglot_cu_dpi_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final commands = <String>[];
        final fakeJpegBytes = <int>[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xFF, 0xD9];
        final runner = _FakeProcessRunner((exe, args) async {
          final script = args.isNotEmpty ? args.last : '';
          commands.add(script);
          if (script.contains('PolyglotWinFg')) {
            return CommandOutput(
              exitCode: 0,
              stdout: jsonEncode(const <String, Object?>{
                'title': 'Polyglot',
                'processName': 'polyglot',
                'pid': 100,
                'isElevated': false,
              }),
              stderr: '',
            );
          }
          if (script.contains('PolyglotWinCapture')) {
            final match = RegExp(
              r"Capture\('([^']+)'",
            ).firstMatch(script);
            if (match != null) {
              final targetPath = match.group(1)!.replaceAll("''", "'");
              File(targetPath).writeAsBytesSync(fakeJpegBytes);
            }
            return const CommandOutput(
              exitCode: 0,
              stdout:
                  '{"left":0,"top":0,"desktopWidth":3840,"desktopHeight":2160,"imageWidth":1440,"imageHeight":810}',
              stderr: '',
            );
          }
          if (script.contains('PolyglotWinCursor')) {
            return const CommandOutput(
              exitCode: 0,
              stdout: '2400,1350',
              stderr: '',
            );
          }
          if (script.contains('UIAutomationClient')) {
            return const CommandOutput(
              exitCode: 0,
              stdout: '{"ok":true,"window":"Polyglot","nodes":[]}',
              stderr: '',
            );
          }
          return const CommandOutput(exitCode: 0, stdout: '', stderr: '');
        });

        final engine = ComputerUseEngine(
          processRunner: runner,
          platformOverride: 'windows',
          windowsHelperPathOverride: p.join(tmp.path, 'missing_helper.exe'),
        );

        final cursor = await engine.getCursorPosition(useElevatedHelper: false);
        expect(cursor, (x: 2400, y: 1350));
        expect(commands.last, contains('SetProcessDpiAwarenessContext'));
        expect(commands.last, contains('SetProcessDPIAware'));

        await engine.inspectUiTree(windowTitleContains: 'Polyglot');
        expect(commands.last, contains('SetProcessDpiAwarenessContext'));

        await engine.clickAt(3000, 1800, useElevatedHelper: false);
        expect(commands.last, contains('SetProcessDpiAwarenessContext'));
        expect(commands.last, contains('EnableDpiAwareness()'));

        await engine.drag(
          fromX: 100,
          fromY: 200,
          toX: 3000,
          toY: 1800,
          useElevatedHelper: false,
        );
        expect(commands.last, contains('SetProcessDpiAwarenessContext'));
        expect(commands.last, contains('EnableDpiAwareness()'));

        await engine.scroll(deltaY: 3, x: 2500, y: 1400);
        expect(commands.last, contains('SetProcessDpiAwarenessContext'));
        expect(commands.last, contains('EnableDpiAwareness()'));

        // Built-in Windows mcpScreenshot -> .jpg, image/jpeg, 1440px downscale metadata.
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        await settingsService.setComputerUseEnabled(true);
        await settingsService.setComputerUseMcpEnabled(true);
        await settingsService.setComputerUseBackend(
          ComputerUseBackendId.builtin,
        );

        final cuService = ComputerUseService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          processRunner: runner,
          engine: engine,
          overlayBridge: _FakeOverlayBridge(),
          killSwitchHotkeyBackend: _FakeGlobalHotkeyBackend(),
          isMacOverride: false,
        );
        addTearDown(cuService.dispose);

        final mcp = PolyglotComputerUseMcpServer(delegate: cuService);
        await mcp.ensureStarted();
        addTearDown(mcp.close);

        final shotResp = await _postMcp(mcp.port!, mcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 42,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_screenshot',
            'arguments': <String, Object?>{},
          },
        });
        final blocks =
            (((shotResp['body']! as Map<String, Object?>)['result']!
                        as Map<String, Object?>)['content']!
                    as List<Object?>)
                .cast<Map<String, Object?>>();
        expect(blocks.length, 2);
        expect(blocks[0]['type'], 'image');
        expect(blocks[0]['mimeType'], 'image/jpeg');
        expect(base64Decode(blocks[0]['data']! as String), fakeJpegBytes);

        final metaJson =
            jsonDecode(blocks[1]['text']! as String) as Map<String, Object?>;
        expect(metaJson['ok'], isTrue);
        expect(metaJson['backend'], 'builtin');
        final data = metaJson['data']! as Map<String, Object?>;
        expect((data['path']! as String).endsWith('.jpg'), isTrue);
        expect(data['mimeType'], 'image/jpeg');
        expect(data['dimensions'], '1440x810');
        expect(data['desktopDimensions'], '3840x2160');
        expect(data['desktopBounds'], <String, Object?>{
          'left': 0,
          'top': 0,
          'width': 3840,
          'height': 2160,
        });
        expect((data['scaleX']! as num).toDouble(), closeTo(3840 / 1440, 1e-6));
        expect((data['scaleY']! as num).toDouble(), closeTo(2160 / 810, 1e-6));
        expect(data['coordinateSpace'], 'physical_desktop_px');

        final captureScript = commands.lastWhere(
          (c) => c.contains('PolyglotWinCapture'),
        );
        expect(captureScript, contains('SetProcessDpiAwarenessContext'));
        expect(captureScript, contains('GetSystemMetrics(76)'));
        expect(captureScript, contains('HighQualityBicubic'));
        expect(captureScript, contains('1440, 85'));

        // 3. Embedded & repository Windows uiAccess setup scripts stay in sync
        // with PerMonitorV2 DPI manifest + runtime enablement.
        const embeddedScript = ComputerUseEngine.windowsElevatedSetupScriptSource;
        expect(embeddedScript, contains('<dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness>'));
        expect(embeddedScript, contains('SetProcessDpiAwarenessContext'));
        expect(embeddedScript, contains('EnablePerMonitorDpiAwareness();'));

        final repoScriptFile = File(
          p.normalize(p.join('..', 'scripts', 'setup_windows_uiaccess.ps1')),
        );
        if (repoScriptFile.existsSync()) {
          final repoScript = repoScriptFile.readAsStringSync();
          expect(repoScript, contains('<dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness>'));
          expect(repoScript, contains('SetProcessDpiAwarenessContext'));
          expect(repoScript, contains('EnablePerMonitorDpiAwareness();'));
        }
      },
    );
  });
}
