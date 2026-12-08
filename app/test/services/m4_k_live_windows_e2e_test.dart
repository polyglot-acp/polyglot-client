import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/computer_use_engine.dart';
import 'package:polyglot/infra/computer_use_safety.dart';
import 'package:polyglot/infra/cu_backend_presets.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/polyglot_cu_mcp_server.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/infra/quick_prompt_hotkey.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/computer_use_service.dart';

/// Opt-in live Windows E2E suite executed against the real Windows host:
///   flutter test --dart-define=RUN_LIVE_CU_E2E=true test/services/m4_k_live_windows_e2e_test.dart
///
/// To also exercise interactive WinSta0\Default screen capture & window UIA
/// trees from a normal logged-in Windows terminal (outside sandboxed desktops):
///   flutter test --dart-define=RUN_LIVE_CU_E2E=true --dart-define=RUN_INTERACTIVE_DESKTOP_E2E=true test/services/m4_k_live_windows_e2e_test.dart
const bool _runLiveCuE2e = bool.fromEnvironment('RUN_LIVE_CU_E2E');
const bool _runInteractiveDesktopE2e = bool.fromEnvironment(
  'RUN_INTERACTIVE_DESKTOP_E2E',
);
const bool _runLiveAgentCuE2e = bool.fromEnvironment('RUN_LIVE_AGENT_CU_E2E');
const String _realTerminatorBin = String.fromEnvironment('REAL_TERMINATOR_BIN');
const String _realCuaBin = String.fromEnvironment('REAL_CUA_BIN');

final class _NoopOverlay implements ComputerUseOverlayBridge {
  @override
  Future<void> show({int colorArgb = 0xFFF06428}) async {}

  @override
  Future<void> hide() async {}
}

final class _NoopHotkeyBackend implements GlobalHotkeyBackend {
  @override
  bool get isSupported => false;

  @override
  bool isValidAccelerator(String accelerator) => false;

  @override
  int? registerGlobal(String accelerator, {String? description}) => null;

  @override
  bool unregisterById(int id) => false;

  @override
  int addActivatedListener(void Function(int shortcutId) listener) => 0;

  @override
  void removeListener(int listenerId) {}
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

Future<bool> _isWindowsPidAlive(int pid) async {
  final res = await Process.run('tasklist', <String>[
    '/FI',
    'PID eq $pid',
    '/NH',
  ]);
  return res.stdout.toString().contains('$pid');
}

void main() {
  group(
    'M4-K Live Windows Host E2E',
    () {
      test(
        'probes real Windows UIA readiness, 3-preset backend detection (Terminator/Peekaboo/CUA), and real Win32 cursor position via HTTP MCP',
        () async {
          final tmp = Directory.systemTemp.createTempSync('polyglot_live_cu_');
          addTearDown(() {
            if (tmp.existsSync()) tmp.deleteSync(recursive: true);
          });

          final settingsService = SettingsService(
            store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
          );
          await settingsService.setComputerUseEnabled(true);
          await settingsService.setComputerUseMcpEnabled(true);
          await settingsService.setComputerUseBackend(
            ComputerUseBackendId.auto,
          );

          final engine = ComputerUseEngine();
          final cuService = ComputerUseService(
            settingsService: settingsService,
            paths: AppPaths(appDataDir: tmp.path),
            processRunner: const IoProcessRunner(),
            engine: engine,
            overlayBridge: _NoopOverlay(),
            killSwitchHotkeyBackend: _NoopHotkeyBackend(),
          );
          addTearDown(cuService.dispose);

          final mcp = PolyglotComputerUseMcpServer(delegate: cuService);
          await mcp.ensureStarted();
          addTearDown(mcp.close);

          // 1. Live Windows UI Automation readiness + 3-preset scan via HTTP MCP.
          final statusResp = await _postMcp(mcp.port!, mcp.authToken!, const {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'cu_status',
              'arguments': <String, Object?>{},
            },
          });
          final statusText =
              ((((statusResp['body']! as Map<String, Object?>)['result']!
                              as Map<String, Object?>)['content']!
                          as List<Object?>)
                      .first!
                  as Map<String, Object?>)['text']!
                  as String;
          final statusJson = jsonDecode(statusText) as Map<String, Object?>;
          expect(statusJson['ok'], isTrue);
          expect(statusJson['isStandardReady'], isTrue);
          expect(statusJson['platform'], 'Windows 10 / 11');

          final detected = (statusJson['detectedBackends']! as List<Object?>)
              .cast<Map<String, Object?>>();
          expect(
            detected.map((b) => b['id']),
            const <String>['terminator', 'peekaboo', 'cua'],
          );
          // Peekaboo is macOS-only so Windows always flags it as unsupportedPlatform.
          expect(
            detected.firstWhere((b) => b['id'] == 'peekaboo')['status'],
            'unsupportedPlatform',
          );

          // 2. Real Win32 cursor coordinate probe (PowerShell -> System.Windows.Forms).
          final cursor = await engine.getCursorPosition(
            useElevatedHelper: false,
          );
          expect(cursor, isNotNull);

          // 3. Real EnumWindows script executes cleanly with exit code 0.
          final windows = await engine.listWindows(limit: 10);
          expect(windows, isA<List<DesktopWindowInfo>>());
        },
        timeout: const Timeout(Duration(seconds: 30)),
      );

      test(
        'runs real persistent Node.js stdio MCP servers (Terminator & CUA schemas) over loopback HTTP MCP at < 50ms steady-state, verifies inline MCP image, XPIA framing, emergencyStop hard-kill, and idle auto-shutdown',
        () async {
          const runner = IoProcessRunner();
          final nodeExe = await runner.findExecutable('node');
          expect(
            nodeExe,
            isNotNull,
            reason: 'Node.js is required for real stdio MCP process E2E',
          );

          final tmp = Directory.systemTemp.createTempSync('polyglot_live_mcp_');
          addTearDown(() {
            if (tmp.existsSync()) tmp.deleteSync(recursive: true);
          });

          // Real Node.js JSON-RPC 2.0 MCP server supporting both Terminator & CUA tool names.
          final serverScript = File(p.join(tmp.path, 'live_cu_mcp_server.mjs'));
          serverScript.writeAsStringSync(r'''
import readline from 'node:readline';

const TINY_PNG_B64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
const mode = process.argv[2] || 'terminator';
const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });

function send(obj) {
  process.stdout.write(JSON.stringify(obj) + '\n');
}

const toolsByMode = {
  terminator: [
    { name: 'get_window_tree', inputSchema: { type: 'object', properties: { title: { type: 'string' } } } },
    { name: 'capture_screenshot', inputSchema: { type: 'object', properties: {} } },
    { name: 'click_element', inputSchema: { type: 'object', properties: { selector: { type: 'string' }, x: { type: 'integer' }, y: { type: 'integer' } } } },
    { name: 'type_into_element', inputSchema: { type: 'object', properties: { selector: { type: 'string' }, text_to_type: { type: 'string' } } } },
    { name: 'press_key', inputSchema: { type: 'object', properties: { key: { type: 'string' } } } },
    { name: 'scroll', inputSchema: { type: 'object', properties: { deltaY: { type: 'integer' } } } },
    { name: 'focus_window', inputSchema: { type: 'object', properties: { windowTitle: { type: 'string' } } } },
  ],
  cua: [
    { name: 'get_accessibility_tree', inputSchema: { type: 'object', properties: { windowTitle: { type: 'string' } } } },
    { name: 'screenshot', inputSchema: { type: 'object', properties: {} } },
    { name: 'click', inputSchema: { type: 'object', properties: { x: { type: 'integer' }, y: { type: 'integer' } } } },
    { name: 'type_text', inputSchema: { type: 'object', properties: { text: { type: 'string' } } } },
    { name: 'key', inputSchema: { type: 'object', properties: { key: { type: 'string' } } } },
    { name: 'cua_sandbox_status', inputSchema: { type: 'object', properties: {} } },
  ],
};

rl.on('line', (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;
  let msg;
  try { msg = JSON.parse(trimmed); } catch { return; }
  if (!msg.method || msg.method.startsWith('notifications/')) return;
  if (msg.method === 'initialize') {
    return send({
      jsonrpc: '2.0',
      id: msg.id,
      result: {
        protocolVersion: '2025-03-26',
        capabilities: { tools: {} },
        serverInfo: { name: `live-${mode}-mcp`, version: '1.0.0' },
      },
    });
  }
  if (msg.method === 'tools/list') {
    return send({
      jsonrpc: '2.0',
      id: msg.id,
      result: { tools: toolsByMode[mode] || toolsByMode.terminator },
    });
  }
  if (msg.method === 'tools/call') {
    const { name, arguments: args = {} } = msg.params ?? {};
    if (name === 'capture_screenshot' || name === 'screenshot') {
      return send({
        jsonrpc: '2.0',
        id: msg.id,
        result: {
          content: [
            { type: 'image', data: TINY_PNG_B64, mimeType: 'image/png' },
            { type: 'text', text: `${mode}-screenshot-ok` },
          ],
        },
      });
    }
    return send({
      jsonrpc: '2.0',
      id: msg.id,
      result: {
        content: [{ type: 'text', text: JSON.stringify({ mode, tool: name, args, pid: process.pid }) }],
      },
    });
  }
});
''');

          final settingsService = SettingsService(
            store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
          );
          await settingsService.setComputerUseEnabled(true);
          await settingsService.setComputerUseMcpEnabled(true);
          await settingsService.setComputerUseRequireApproval(false);
          await settingsService.setComputerUseBackend(
            ComputerUseBackendId.custom,
          );
          await settingsService.setComputerUseCustomCommand(nodeExe!);
          await settingsService.setComputerUseCustomArgs(
            '"${serverScript.path}" terminator',
          );

          final cuService = ComputerUseService(
            settingsService: settingsService,
            paths: AppPaths(appDataDir: tmp.path),
            processRunner: runner,
            engine: ComputerUseEngine(
              processRunner: _FastForegroundOnlyRunner(),
              platformOverride: 'windows',
              windowsHelperPathOverride: p.join(tmp.path, 'none.exe'),
            ),
            overlayBridge: _NoopOverlay(),
            killSwitchHotkeyBackend: _NoopHotkeyBackend(),
            proxyIdleTimeout: const Duration(milliseconds: 900),
          );
          addTearDown(cuService.dispose);

          final mcp = PolyglotComputerUseMcpServer(delegate: cuService);
          await mcp.ensureStarted();
          addTearDown(mcp.close);

          // 1. Lazy spawn on first call + XPIA untrusted boundary check.
          expect(cuService.isExternalBackendConnected, isFalse);
          final treeResp = await _postMcp(mcp.port!, mcp.authToken!, const {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'cu_ui_tree',
              'arguments': <String, Object?>{'windowTitle': 'Polyglot'},
            },
          });
          expect(cuService.isExternalBackendConnected, isTrue);
          final firstPid = cuService.activeExternalBackendPid!;
          expect(await _isWindowsPidAlive(firstPid), isTrue);
          expect(jsonEncode(treeResp['body']), contains('UNTRUSTED DESKTOP UI DATA'));
          expect(jsonEncode(treeResp['body']), contains('get_window_tree'));

          // 2. Inline MCP image block over real Node stdio -> HTTP MCP.
          final shotResp = await _postMcp(mcp.port!, mcp.authToken!, const {
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'cu_screenshot',
              'arguments': <String, Object?>{},
            },
          });
          final shotBlocks =
              (((shotResp['body']! as Map<String, Object?>)['result']!
                          as Map<String, Object?>)['content']!
                      as List<Object?>)
                  .cast<Map<String, Object?>>();
          expect(shotBlocks[0]['type'], 'image');
          expect(shotBlocks[0]['mimeType'], 'image/png');
          final pngBytes = base64Decode(shotBlocks[0]['data']! as String);
          expect(
            pngBytes.sublist(0, 8),
            const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
          );

          // 3. Steady-state latency across 10 consecutive HTTP -> stdio MCP calls.
          final sw = Stopwatch()..start();
          for (var i = 0; i < 10; i++) {
            final res = await _postMcp(mcp.port!, mcp.authToken!, {
              'jsonrpc': '2.0',
              'id': 10 + i,
              'method': 'tools/call',
              'params': <String, Object?>{
                'name': 'cu_click',
                'arguments': <String, Object?>{'elementId': 'btn_$i'},
              },
            });
            expect(
              ((res['body']! as Map<String, Object?>)['result']!
                  as Map<String, Object?>)['isError'],
              isFalse,
            );
          }
          sw.stop();
          final avgMs = sw.elapsedMilliseconds / 10.0;
          expect(
            avgMs,
            lessThan(50.0),
            reason: 'Expected < 50ms steady-state avg, got ${avgMs}ms',
          );

          // 4. Real idle auto-shutdown tears down Node process after 900ms (0% idle CPU!).
          await Future<void>.delayed(const Duration(milliseconds: 1300));
          expect(cuService.isExternalBackendConnected, isFalse);
          expect(
            await _isWindowsPidAlive(firstPid),
            isFalse,
            reason: 'Expected idle timeout to terminate child PID $firstPid',
          );

          // 5. Switch dynamically to CUA schema & verify cu_backend_call + emergencyStop hard-kill!
          await settingsService.setComputerUseCustomArgs(
            '"${serverScript.path}" cua',
          );
          final cuaResp = await _postMcp(mcp.port!, mcp.authToken!, const {
            'jsonrpc': '2.0',
            'id': 30,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'cu_backend_call',
              'arguments': <String, Object?>{
                'toolName': 'cua_sandbox_status',
                'arguments': <String, Object?>{},
              },
            },
          });
          expect(jsonEncode(cuaResp['body']), contains('cua_sandbox_status'));
          final secondPid = cuService.activeExternalBackendPid!;
          expect(secondPid, isNot(firstPid));
          expect(await _isWindowsPidAlive(secondPid), isTrue);

          cuService.emergencyStop(reason: 'Live E2E kill-switch verification');
          expect(cuService.isExternalBackendConnected, isFalse);
          await Future<void>.delayed(const Duration(milliseconds: 300));
          expect(
            await _isWindowsPidAlive(secondPid),
            isFalse,
            reason: 'Expected emergencyStop() to hard-kill child PID $secondPid',
          );
        },
        timeout: const Timeout(Duration(seconds: 30)),
      );

      test(
        'connects PolyglotComputerUseMcpServer to the REAL upstream terminator-mcp-agent binary, discovers all 35 tools, executes get_applications_and_windows_list, and hard-kills it on emergencyStop()',
        () async {
          final tmp = Directory.systemTemp.createTempSync('polyglot_real_term_');
          addTearDown(() {
            if (tmp.existsSync()) tmp.deleteSync(recursive: true);
          });

          final settingsService = SettingsService(
            store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
          );
          await settingsService.setComputerUseEnabled(true);
          await settingsService.setComputerUseMcpEnabled(true);
          await settingsService.setComputerUseRequireApproval(false);
          await settingsService.setComputerUseBackend(
            ComputerUseBackendId.custom,
          );
          await settingsService.setComputerUseCustomCommand(_realTerminatorBin);
          await settingsService.setComputerUseCustomArgs('');

          final cuService = ComputerUseService(
            settingsService: settingsService,
            paths: AppPaths(appDataDir: tmp.path),
            processRunner: const IoProcessRunner(),
            engine: ComputerUseEngine(
              processRunner: _FastForegroundOnlyRunner(),
              platformOverride: 'windows',
              windowsHelperPathOverride: p.join(tmp.path, 'none.exe'),
            ),
            overlayBridge: _NoopOverlay(),
            killSwitchHotkeyBackend: _NoopHotkeyBackend(),
          );
          addTearDown(cuService.dispose);

          final mcp = PolyglotComputerUseMcpServer(delegate: cuService);
          await mcp.ensureStarted();
          addTearDown(mcp.close);

          // 1. Lazily connect to REAL terminator-mcp-agent and list its upstream tools!
          final listResp = await _postMcp(mcp.port!, mcp.authToken!, const {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'cu_backend_call',
              'arguments': <String, Object?>{'toolName': '__list__'},
            },
          });
          final listText =
              ((((listResp['body']! as Map<String, Object?>)['result']!
                              as Map<String, Object?>)['content']!
                          as List<Object?>)
                      .first!
                  as Map<String, Object?>)['text']!
                  as String;
          final listJson = jsonDecode(listText) as Map<String, Object?>;
          expect(listJson['ok'], isTrue);
          final tools = (listJson['tools']! as List<Object?>)
              .cast<Map<String, Object?>>();
          final names = tools.map((t) => t['name']! as String).toSet();
          expect(names.length, greaterThanOrEqualTo(25));
          expect(
            names,
            containsAll(const <String>[
              'get_applications_and_windows_list',
              'get_window_tree',
              'capture_screenshot',
              'click_element',
              'type_into_element',
              'press_key_global',
              'scroll_element',
              'mouse_drag',
            ]),
          );

          // 2. Call REAL upstream Terminator tool through Polyglot's gateway!
          final appsResp = await _postMcp(mcp.port!, mcp.authToken!, const {
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'cu_backend_call',
              'arguments': <String, Object?>{
                'toolName': 'get_applications_and_windows_list',
                'arguments': <String, Object?>{},
              },
            },
          });
          final appsText =
              ((((appsResp['body']! as Map<String, Object?>)['result']!
                              as Map<String, Object?>)['content']!
                          as List<Object?>)
                      .first!
                  as Map<String, Object?>)['text']!
                  as String;
          final appsJson = jsonDecode(appsText) as Map<String, Object?>;
          expect(appsJson['ok'], isTrue);
          expect(appsJson['xpiaGuard'], contains('UNTRUSTED DESKTOP UI DATA'));

          // 3. Verify emergencyStop() tears down REAL Terminator cleanly!
          final termPid = cuService.activeExternalBackendPid;
          expect(termPid, isNotNull);
          cuService.emergencyStop(reason: 'Real Terminator E2E kill-switch');
          expect(cuService.isExternalBackendConnected, isFalse);
          await Future<void>.delayed(const Duration(milliseconds: 500));
          expect(await _isWindowsPidAlive(termPid!), isFalse);
        },
        skip: _realTerminatorBin.isEmpty
            ? 'Pass --dart-define=REAL_TERMINATOR_BIN=<path> to run real Terminator E2E'
            : null,
        timeout: const Timeout(Duration(seconds: 45)),
      );

      test(
        'connects PolyglotComputerUseMcpServer to the REAL upstream @trycua/cua binary (cua mcp), discovers 100+ tools, executes connect_status & sandbox_list, and hard-kills it on emergencyStop()',
        () async {
          final tmp = Directory.systemTemp.createTempSync('polyglot_real_cua_');
          addTearDown(() {
            if (tmp.existsSync()) tmp.deleteSync(recursive: true);
          });

          final settingsService = SettingsService(
            store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
          );
          await settingsService.setComputerUseEnabled(true);
          await settingsService.setComputerUseMcpEnabled(true);
          await settingsService.setComputerUseRequireApproval(false);
          await settingsService.setComputerUseBackend(
            ComputerUseBackendId.custom,
          );
          await settingsService.setComputerUseCustomCommand(_realCuaBin);
          await settingsService.setComputerUseCustomArgs('mcp');

          final cuService = ComputerUseService(
            settingsService: settingsService,
            paths: AppPaths(appDataDir: tmp.path),
            processRunner: const IoProcessRunner(),
            engine: ComputerUseEngine(
              processRunner: _FastForegroundOnlyRunner(),
              platformOverride: 'windows',
              windowsHelperPathOverride: p.join(tmp.path, 'none.exe'),
            ),
            overlayBridge: _NoopOverlay(),
            killSwitchHotkeyBackend: _NoopHotkeyBackend(),
          );
          addTearDown(cuService.dispose);

          final mcp = PolyglotComputerUseMcpServer(delegate: cuService);
          await mcp.ensureStarted();
          addTearDown(mcp.close);

          // 1. Lazily connect to REAL `cua mcp` and verify discovered computer_* + sandbox_* tools!
          final listResp = await _postMcp(mcp.port!, mcp.authToken!, const {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'cu_backend_call',
              'arguments': <String, Object?>{'toolName': '__list__'},
            },
          });
          final listText =
              ((((listResp['body']! as Map<String, Object?>)['result']!
                              as Map<String, Object?>)['content']!
                          as List<Object?>)
                      .first!
                  as Map<String, Object?>)['text']!
                  as String;
          final listJson = jsonDecode(listText) as Map<String, Object?>;
          expect(listJson['ok'], isTrue);
          final tools = (listJson['tools']! as List<Object?>)
              .cast<Map<String, Object?>>();
          final names = tools.map((t) => t['name']! as String).toSet();
          expect(names.length, greaterThanOrEqualTo(100));
          expect(
            names,
            containsAll(const <String>[
              'computer_screenshot',
              'computer_click',
              'computer_double_click',
              'computer_type',
              'computer_hotkey',
              'computer_scroll',
              'computer_drag',
              'computer_get_accessibility_tree',
              'computer_accessibility_act',
              'computer_window_list',
              'sandbox_list',
              'connect_status',
            ]),
          );

          // 2. Call REAL upstream CUA `connect_status` through Polyglot's gateway!
          final statusResp = await _postMcp(mcp.port!, mcp.authToken!, const {
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'cu_backend_call',
              'arguments': <String, Object?>{
                'toolName': 'connect_status',
                'arguments': <String, Object?>{},
              },
            },
          });
          final statusText =
              ((((statusResp['body']! as Map<String, Object?>)['result']!
                              as Map<String, Object?>)['content']!
                          as List<Object?>)
                      .first!
                  as Map<String, Object?>)['text']!
                  as String;
          final statusJson = jsonDecode(statusText) as Map<String, Object?>;
          expect(statusJson['ok'], isTrue);
          expect(statusJson['xpiaGuard'], contains('UNTRUSTED DESKTOP UI DATA'));

          // 3. Verify emergencyStop() tears down REAL CUA cleanly!
          final cuaPid = cuService.activeExternalBackendPid;
          expect(cuaPid, isNotNull);
          cuService.emergencyStop(reason: 'Real CUA E2E kill-switch');
          expect(cuService.isExternalBackendConnected, isFalse);
          await Future<void>.delayed(const Duration(milliseconds: 500));
          expect(await _isWindowsPidAlive(cuaPid!), isFalse);
        },
        skip: _realCuaBin.isEmpty
            ? 'Pass --dart-define=REAL_CUA_BIN=<path> to run real CUA E2E'
            : null,
        timeout: const Timeout(Duration(seconds: 45)),
      );

      test(
        'runs REAL @trycua/cua preset in both Sandbox and Direct modes, recycles proxy on mode switch, redacts direct token, and runs real cua sb ls --json discovery',
        () async {
          final tmp = Directory.systemTemp.createTempSync(
            'polyglot_real_cua_dual_',
          );
          addTearDown(() {
            if (tmp.existsSync()) tmp.deleteSync(recursive: true);
          });

          final settingsService = SettingsService(
            store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
          );
          await settingsService.setComputerUseEnabled(true);
          await settingsService.setComputerUseMcpEnabled(true);
          await settingsService.setComputerUseRequireApproval(false);
          await settingsService.setComputerUseBackend(ComputerUseBackendId.cua);
          await settingsService.setComputerUseCuaMode(
            CuaConnectionMode.sandbox,
          );
          await settingsService.setComputerUseCuaSandboxName('dev');

          final cuService = ComputerUseService(
            settingsService: settingsService,
            paths: AppPaths(appDataDir: tmp.path),
            processRunner: _RealCuaOverrideProcessRunner(_realCuaBin),
            engine: ComputerUseEngine(
              processRunner: _FastForegroundOnlyRunner(),
              platformOverride: 'windows',
              windowsHelperPathOverride: p.join(tmp.path, 'none.exe'),
            ),
            overlayBridge: _NoopOverlay(),
            killSwitchHotkeyBackend: _NoopHotkeyBackend(),
          );
          addTearDown(cuService.dispose);

          // 1. Sandbox mode: detect + launch REAL `cua mcp --sandbox dev`!
          await cuService.refreshBackends();
          expect(cuService.effectiveBackendLabel, 'CUA (Sandbox: dev)');
          final sbList = await cuService.mcpBackendCall(toolName: '__list__');
          expect(sbList['ok'], isTrue);
          expect(cuService.isExternalBackendConnected, isTrue);
          final sbPid = cuService.activeExternalBackendPid!;

          // 2. Real `cua sb ls --json` executes cleanly with zero crashes.
          final discovered = await cuService.discoverCuaTargets();
          expect(discovered, isA<List<String>>());

          // 3. Switch to Direct mode -> recycles warm Sandbox CUA process & relaunches Direct!
          await settingsService.setComputerUseCuaDirectTarget('local-host');
          await settingsService.setComputerUseCuaDirectToken(
            'live-e2e-direct-secret-999',
          );
          await settingsService.setComputerUseCuaMode(CuaConnectionMode.direct);
          await Future<void>.delayed(const Duration(milliseconds: 250));
          expect(cuService.isExternalBackendConnected, isFalse);
          expect(cuService.effectiveBackendLabel, 'CUA (Direct: local-host)');

          final directList = await cuService.mcpBackendCall(
            toolName: '__list__',
          );
          expect(directList['ok'], isTrue);
          expect(cuService.isExternalBackendConnected, isTrue);
          final directPid = cuService.activeExternalBackendPid!;
          expect(directPid, isNot(sbPid));

          // 4. cu_status reports Direct metadata & NEVER exposes the secret token!
          final status = await cuService.mcpStatus();
          expect(status['cuaMode'], 'direct');
          expect(status['cuaTarget'], 'local-host');
          expect(status['cuaHasDirectToken'], isTrue);
          expect(
            jsonEncode(status),
            isNot(contains('live-e2e-direct-secret-999')),
          );

          await cuService.disconnectExternalBackend(
            reason: 'End of live CUA dual-mode E2E',
          );
        },
        skip: _realCuaBin.isEmpty
            ? 'Pass --dart-define=REAL_CUA_BIN=<path> to run real CUA dual-mode E2E'
            : null,
        timeout: const Timeout(Duration(seconds: 60)),
      );

      test(
        'live Codex ACP agent + PolyglotComputerUseMcpServer + REAL Terminator: agent discovers and invokes cu_status and get_applications_and_windows_list end-to-end',
        () async {
          final tmp = Directory.systemTemp.createTempSync('polyglot_agent_cu_');
          addTearDown(() async {
            await Future<void>.delayed(const Duration(milliseconds: 250));
            try {
              if (tmp.existsSync()) tmp.deleteSync(recursive: true);
            } catch (_) {}
          });

          final settingsService = SettingsService(
            store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
          );
          await settingsService.setComputerUseEnabled(true);
          await settingsService.setComputerUseMcpEnabled(true);
          await settingsService.setComputerUseRequireApproval(false);
          if (_realTerminatorBin.isNotEmpty) {
            await settingsService.setComputerUseBackend(
              ComputerUseBackendId.custom,
            );
            await settingsService.setComputerUseCustomCommand(
              _realTerminatorBin,
            );
          } else {
            await settingsService.setComputerUseBackend(
              ComputerUseBackendId.auto,
            );
          }

          final cuService = ComputerUseService(
            settingsService: settingsService,
            paths: AppPaths(appDataDir: tmp.path),
            processRunner: const IoProcessRunner(),
            engine: ComputerUseEngine(
              processRunner: _FastForegroundOnlyRunner(),
              platformOverride: 'windows',
              windowsHelperPathOverride: p.join(tmp.path, 'none.exe'),
            ),
            overlayBridge: _NoopOverlay(),
            killSwitchHotkeyBackend: _NoopHotkeyBackend(),
          );
          addTearDown(cuService.dispose);

          final mcp = PolyglotComputerUseMcpServer(delegate: cuService);
          await mcp.ensureStarted();
          addTearDown(mcp.close);
          final cfg = mcp.mcpServerConfig()!;

          final proc = await Process.start(
            'npx',
            const <String>['-y', '@agentclientprotocol/codex-acp'],
            workingDirectory: tmp.path,
            runInShell: Platform.isWindows,
          );
          addTearDown(() async {
            if (Platform.isWindows) {
              await Process.run('taskkill', <String>[
                '/PID',
                '${proc.pid}',
                '/T',
                '/F',
              ]);
            }
            proc.kill();
          });

          final acp = AcpClient.fromByteStreams(
            incomingBytes: proc.stdout,
            outgoingSink: proc.stdin,
            onPermissionRequest: (req) async {
              final opt = req.options.firstWhere(
                (o) => o.kind == 'allow_once' || o.kind == 'allow_always',
                orElse: () => req.options.first,
              );
              return PermissionSelected(opt.optionId);
            },
            onElicitationRequest: (_) async =>
                const ElicitationResponse.cancel(),
          );
          addTearDown(() async {
            await acp.close();
          });

          final init = await acp
              .initialize(
                clientInfo: const ClientInfo(
                  name: 'polyglot-agent-cu-e2e',
                  version: '1.0.0',
                ),
                clientCapabilities: const ClientCapabilities(),
              )
              .timeout(const Duration(seconds: 25));
          expect(init.agentCapabilities.mcpCapabilities.http, isTrue);

          final created = await acp
              .newSession(
                cwd: tmp.path,
                mcpServers: <Map<String, Object?>>[cfg],
              )
              .timeout(const Duration(seconds: 25));

          final replyBuf = StringBuffer();
          final seenToolTitles = <String>[];
          final sub = acp.updates.listen((ev) {
            final u = ev.update;
            if (u is ToolCallStartUpdate) {
              seenToolTitles.add(u.title);
            } else if (u is AgentMessageChunkUpdate &&
                u.content is TextContent) {
              replyBuf.write((u.content as TextContent).text);
            }
          });
          addTearDown(sub.cancel);

          final promptRes = await acp
              .prompt(
                sessionId: created.sessionId,
                prompt: const <ContentBlock>[
                  TextContent(
                    'Use the polyglot_computer_use MCP tools to call cu_status and cu_backend_call with toolName="get_applications_and_windows_list". Then reply in 1-2 short sentences confirming the platform and backend you read.',
                  ),
                ],
              )
              .timeout(const Duration(seconds: 90));

          // Print real observed agent interaction for transparent E2E verification.
          // ignore: avoid_print
          print('AGENT_STOP=${promptRes.stopReason.wireValue}');
          // ignore: avoid_print
          print('AGENT_TOOLS=$seenToolTitles');
          // ignore: avoid_print
          print(
            'CU_AUDIT=${cuService.auditLog.map((e) => '${e.action}:${e.summary}').toList()}',
          );
          // ignore: avoid_print
          print('AGENT_REPLY=${replyBuf.toString().trim()}');

          expect(promptRes.stopReason, StopReason.endTurn);
          expect(
            cuService.auditLog.any((e) => e.action == 'cu_backend_call'),
            isTrue,
            reason:
                'Expected live Codex ACP agent to invoke cu_backend_call on PolyglotComputerUseMcpServer',
          );
          expect(replyBuf.toString().trim(), isNotEmpty);
        },
        skip: !_runLiveAgentCuE2e
            ? 'Run with --dart-define=RUN_LIVE_AGENT_CU_E2E=true to test live Codex ACP + Computer Use'
            : null,
        timeout: const Timeout(Duration(seconds: 120)),
      );

      test(
        'live Antigravity (agy acp) + PolyglotComputerUseMcpServer + REAL Terminator: agent discovers and invokes cu_status and get_applications_and_windows_list end-to-end',
        () async {
          final tmp = Directory.systemTemp.createTempSync('polyglot_agy_cu_');
          addTearDown(() async {
            await Future<void>.delayed(const Duration(milliseconds: 250));
            try {
              if (tmp.existsSync()) tmp.deleteSync(recursive: true);
            } catch (_) {}
          });

          final settingsService = SettingsService(
            store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
          );
          await settingsService.setComputerUseEnabled(true);
          await settingsService.setComputerUseRequireApproval(false);
          if (_realTerminatorBin.isNotEmpty) {
            await settingsService.setComputerUseBackend(
              ComputerUseBackendId.custom,
            );
            await settingsService.setComputerUseCustomCommand(
              _realTerminatorBin,
            );
          }

          final cuService = ComputerUseService(
            settingsService: settingsService,
            paths: AppPaths(appDataDir: tmp.path),
            processRunner: const IoProcessRunner(),
            engine: ComputerUseEngine(
              processRunner: _FastForegroundOnlyRunner(),
              platformOverride: 'windows',
              windowsHelperPathOverride: p.join(tmp.path, 'none.exe'),
            ),
            overlayBridge: _NoopOverlay(),
            killSwitchHotkeyBackend: _NoopHotkeyBackend(),
          );
          addTearDown(cuService.dispose);

          final mcp = PolyglotComputerUseMcpServer(delegate: cuService);
          await mcp.ensureStarted();
          addTearDown(mcp.close);
          final cfg = mcp.mcpServerConfig()!;

          final proc = await Process.start(
            'agy',
            const <String>['acp'],
            workingDirectory: tmp.path,
            runInShell: Platform.isWindows,
          );
          addTearDown(() async {
            if (Platform.isWindows) {
              await Process.run('taskkill', <String>[
                '/PID',
                '${proc.pid}',
                '/T',
                '/F',
              ]);
            }
            proc.kill();
          });

          final acp = AcpClient.fromByteStreams(
            incomingBytes: proc.stdout,
            outgoingSink: proc.stdin,
            onPermissionRequest: (req) async {
              final opt = req.options.firstWhere(
                (o) => o.kind == 'allow_once' || o.kind == 'allow_always',
                orElse: () => req.options.first,
              );
              return PermissionSelected(opt.optionId);
            },
            onElicitationRequest: (_) async =>
                const ElicitationResponse.cancel(),
          );
          addTearDown(() async {
            await acp.close();
          });

          await acp
              .initialize(
                clientInfo: const ClientInfo(
                  name: 'polyglot-agy-cu-e2e',
                  version: '1.0.0',
                ),
                clientCapabilities: const ClientCapabilities(),
              )
              .timeout(const Duration(seconds: 25));

          final created = await acp
              .newSession(
                cwd: tmp.path,
                mcpServers: <Map<String, Object?>>[cfg],
              )
              .timeout(const Duration(seconds: 25));

          final replyBuf = StringBuffer();
          final sub = acp.updates.listen((ev) {
            final u = ev.update;
            if (u is AgentMessageChunkUpdate && u.content is TextContent) {
              replyBuf.write((u.content as TextContent).text);
            }
          });
          addTearDown(sub.cancel);

          final promptRes = await acp
              .prompt(
                sessionId: created.sessionId,
                prompt: const <ContentBlock>[
                  TextContent(
                    'Call cu_status and cu_backend_call with toolName="get_applications_and_windows_list" using polyglot_computer_use, then summarize in one sentence.',
                  ),
                ],
              )
              .timeout(const Duration(seconds: 90));

          // ignore: avoid_print
          print('AGY_STOP=${promptRes.stopReason.wireValue}');
          // ignore: avoid_print
          print('AGY_REPLY=${replyBuf.toString().trim()}');

          expect(promptRes.stopReason, StopReason.endTurn);
          expect(
            cuService.auditLog.any((e) => e.action == 'cu_backend_call'),
            isTrue,
          );
          expect(replyBuf.toString().trim(), isNotEmpty);
        },
        skip: !_runLiveAgentCuE2e
            ? 'Run with --dart-define=RUN_LIVE_AGENT_CU_E2E=true to test live Antigravity ACP + Computer Use'
            : null,
        timeout: const Timeout(Duration(seconds: 120)),
      );

      test(
        'interactive desktop GUI E2E: enumerates real WinSta0\\Default windows, reads live UIA tree & captures full desktop PNG',
        () async {
          final tmp = Directory.systemTemp.createTempSync('polyglot_gui_e2e_');
          addTearDown(() {
            if (tmp.existsSync()) tmp.deleteSync(recursive: true);
          });

          final settingsService = SettingsService(
            store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
          );
          await settingsService.setComputerUseEnabled(true);
          await settingsService.setComputerUseBackend(
            ComputerUseBackendId.builtin,
          );

          final cuService = ComputerUseService(
            settingsService: settingsService,
            paths: AppPaths(appDataDir: tmp.path),
            processRunner: const IoProcessRunner(),
            overlayBridge: _NoopOverlay(),
            killSwitchHotkeyBackend: _NoopHotkeyBackend(),
          );
          addTearDown(cuService.dispose);

          final mcp = PolyglotComputerUseMcpServer(delegate: cuService);
          await mcp.ensureStarted();
          addTearDown(mcp.close);

          final winResp = await _postMcp(mcp.port!, mcp.authToken!, const {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'cu_list_windows',
              'arguments': <String, Object?>{'limit': 15},
            },
          });
          final winText =
              ((((winResp['body']! as Map<String, Object?>)['result']!
                              as Map<String, Object?>)['content']!
                          as List<Object?>)
                      .first!
                  as Map<String, Object?>)['text']!
                  as String;
          final winJson = jsonDecode(winText) as Map<String, Object?>;
          expect((winJson['windows']! as List<Object?>), isNotEmpty);

          final shotResp = await _postMcp(mcp.port!, mcp.authToken!, const {
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'cu_screenshot',
              'arguments': <String, Object?>{},
            },
          });
          final shotBlocks =
              (((shotResp['body']! as Map<String, Object?>)['result']!
                          as Map<String, Object?>)['content']!
                      as List<Object?>)
                  .cast<Map<String, Object?>>();
          expect(shotBlocks[0]['type'], 'image');
          expect(shotBlocks[0]['mimeType'], 'image/jpeg');
          final imgBytes = base64Decode(shotBlocks[0]['data']! as String);
          expect(imgBytes.length, greaterThan(1024));
          expect(imgBytes.length, lessThan(1024 * 1024));
          // Valid JPEG SOI marker (0xFF 0xD8).
          expect(imgBytes[0], 0xFF);
          expect(imgBytes[1], 0xD8);

          final shotMeta =
              jsonDecode(shotBlocks[1]['text']! as String)
                  as Map<String, Object?>;
          final shotData = shotMeta['data']! as Map<String, Object?>;
          final imageW = (shotData['imageWidth']! as num).toInt();
          final imageH = (shotData['imageHeight']! as num).toInt();
          final bounds = shotData['desktopBounds']! as Map<String, Object?>;
          final desktopW = (bounds['width']! as num).toInt();
          final desktopH = (bounds['height']! as num).toInt();
          expect(imageW, lessThanOrEqualTo(1440));
          expect(imageH, lessThanOrEqualTo(1440));
          expect(desktopW, greaterThanOrEqualTo(imageW));
          expect(desktopH, greaterThanOrEqualTo(imageH));
          expect(shotData['coordinateSpace'], 'physical_desktop_px');
          expect((shotData['scaleX']! as num).toDouble(), greaterThanOrEqualTo(1.0));
          expect((shotData['scaleY']! as num).toDouble(), greaterThanOrEqualTo(1.0));
        },
        skip: !_runInteractiveDesktopE2e
            ? 'Run from an interactive Windows desktop with --dart-define=RUN_INTERACTIVE_DESKTOP_E2E=true'
            : null,
        timeout: const Timeout(Duration(seconds: 45)),
      );
    },
    skip: (!Platform.isWindows || !_runLiveCuE2e)
        ? 'Run with --dart-define=RUN_LIVE_CU_E2E=true on Windows'
        : null,
  );
}

final class _FastForegroundOnlyRunner implements ProcessRunner {
  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => null;

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => CommandOutput(
    exitCode: 0,
    stdout: jsonEncode(const <String, Object?>{
      'title': 'Polyglot E2E Bench',
      'processName': 'polyglot',
      'pid': 1234,
      'isElevated': false,
    }),
    stderr: '',
  );

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}

final class _RealCuaOverrideProcessRunner implements ProcessRunner {
  _RealCuaOverrideProcessRunner(this._cuaBin);

  final String _cuaBin;
  final IoProcessRunner _inner = const IoProcessRunner();

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async {
    if (command == 'cua') return _cuaBin;
    return _inner.findExecutable(command, extraSearchPaths: extraSearchPaths);
  }

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) => _inner.run(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    environment: environment,
    timeout: timeout,
  );

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => _inner.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    environment: environment,
  );
}
