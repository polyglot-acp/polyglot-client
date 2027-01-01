import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/chromium_profile_importer.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/polyglot_browser_mcp_server.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/built_in_browser_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/session_manager.dart';
import 'package:polyglot/session/transcript_models.dart';

/// Live End-to-End Browser Use test (opt-in via `POLYGLOT_LIVE_BROWSER_E2E=1`):
/// 1. Starts a real local interactive JS SPA on `127.0.0.1` (setting a cookie
///    and dynamically computing a verification token only on real DOM input +
///    button click).
/// 2. Launches a real isolated Microsoft Edge / Google Chrome CDP instance.
/// 3. Verifies `BuiltInBrowserService.probeCdpEndpoint()` + third-party
///    `@playwright/mcp` stdio config built from real `npx`.
/// 4. Starts a real live `SessionController` with the local `agy` ACP agent
///    attached to `PolyglotBrowserMcpServer` + `@playwright/mcp` and asks the
///    agent to open the page, fill the form, click the button, and read back
///    the dynamically rendered verification code.
Future<void> _runLiveBrowserE2E({
  required BrowserMcpProvider provider,
  required String tokenInput,
  required String expectedCode,
  required String promptToolHint,
}) async {
  final tmp = await Directory.systemTemp.createTemp('polyglot_browser_e2e_');
  HttpServer? spaServer;
  Process? browserProcess;
  PolyglotBrowserMcpServer? browserMcp;
  SessionController? session;

  addTearDown(() async {
    try {
      await session?.close();
    } catch (_) {}
    try {
      await browserMcp?.close();
    } catch (_) {}
    try {
      browserProcess?.kill(ProcessSignal.sigkill);
    } catch (_) {}
    try {
      await spaServer?.close(force: true);
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 300));
    try {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  // 1. Start a real interactive SPA on localhost.
  var spaRequests = 0;
  spaServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final spaUrl = 'http://127.0.0.1:${spaServer.port}/';
  spaServer.listen((HttpRequest req) async {
    spaRequests += 1;
    req.response.headers.contentType = ContentType.html;
    req.response.cookies.add(
      Cookie('polyglot_e2e', 'verified_cookie_42')..path = '/',
    );
    req.response.write('''<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>Polyglot Browser Use E2E</title></head>
<body style="font-family: sans-serif; padding: 32px;">
  <h1>Polyglot Browser Use Verification</h1>
  <label for="token-input">Workspace Token</label>
  <input id="token-input" name="token" placeholder="Enter token" />
  <button id="verify-btn" type="button">Verify Browser Use</button>
  <p id="result" aria-live="polite">Waiting for browser interaction...</p>
  <script>
    document.getElementById('verify-btn').addEventListener('click', function () {
      const raw = (document.getElementById('token-input').value || '').trim().toUpperCase();
      document.getElementById('result').textContent = raw
        ? 'VERIFICATION_CODE: POLYGLOT-LIVE-E2E-' + raw + '-OK'
        : 'ERROR: EMPTY_TOKEN';
    });
  </script>
</body>
</html>''');
    await req.response.close();
  });

  // 2. Pick a free ephemeral CDP port and launch an isolated Edge/Chrome.
  final probeSocket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final cdpPort = probeSocket.port;
  await probeSocket.close();

  final importer = ChromiumProfileImporter();
  final browserExe =
      importer.resolveExecutablePath(ChromiumBrowserKind.edge) ??
      importer.resolveExecutablePath(ChromiumBrowserKind.chrome);
  expect(
    browserExe,
    isNotNull,
    reason: 'Microsoft Edge or Google Chrome is required for live E2E.',
  );

  final cdpProfileDir = p.join(tmp.path, 'cdp_profile');
  await Directory(cdpProfileDir).create(recursive: true);
  browserProcess = await Process.start(browserExe!, <String>[
    '--remote-debugging-port=$cdpPort',
    '--user-data-dir=$cdpProfileDir',
    '--no-first-run',
    '--no-default-browser-check',
    '--headless=new',
    'about:blank',
  ]);

  // 3. Configure Polyglot services pointing at the live CDP browser + chosen MCP provider.
  const runner = IoProcessRunner();
  final paths = AppPaths(appDataDir: tmp.path);
  final settingsService = SettingsService(
    store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
  );
  await settingsService.setBuiltInBrowserEnabled(true);
  await settingsService.setBrowserMcpEnabled(true);
  await settingsService.setBrowserMcpProvider(provider);
  await settingsService.setCdpAttachEnabled(true);
  await settingsService.setCdpEndpointUrl('http://127.0.0.1:$cdpPort');

  final browserService = BuiltInBrowserService(
    settingsService: settingsService,
    paths: paths,
    processRunner: runner,
  );
  addTearDown(browserService.dispose);

  var connected = false;
  for (var i = 0; i < 20; i++) {
    final probe = await browserService.probeCdpEndpoint();
    if (probe.connected) {
      connected = true;
      stdout.writeln(
        'LIVE_E2E[${provider.wireValue}] CDP_CONNECTED: ${probe.browserVersion} on port $cdpPort',
      );
      break;
    }
    await Future<void>.delayed(const Duration(milliseconds: 400));
  }
  expect(connected, isTrue, reason: 'Live Edge/Chrome CDP failed to bind.');

  final mcpConfigs = await browserService.buildThirdPartyMcpConfigs();
  expect(mcpConfigs, hasLength(1));
  stdout.writeln('LIVE_E2E[${provider.wireValue}] THIRD_PARTY_MCP: $mcpConfigs');

  browserMcp = PolyglotBrowserMcpServer(delegate: browserService);
  await browserMcp.ensureStarted();

  // 4. Launch a real live ACP agent (Antigravity `agy`) with Browser MCP attached.
  final eventBus = AgentStateEventBus();
  addTearDown(() => eventBus.dispose());
  final logBuffer = LogBuffer();
  final registry = AgentRegistry(
    processRunner: runner,
    settingsService: settingsService,
    logBuffer: logBuffer,
  );
  addTearDown(registry.dispose);

  final agyProfile = AgentPresets.defaults().firstWhere((a) => a.id == 'agy');
  final sessionManager = SessionManager(
    processRunner: runner,
    eventBus: eventBus,
    logBuffer: logBuffer,
    agentRegistry: registry,
    browserMcpServer: browserMcp,
    shouldAttachBrowserMcp: () => true,
    extraBrowserMcpConfigs: browserService.buildThirdPartyMcpConfigs,
  );
  addTearDown(() async {
    await sessionManager.closeAll();
    sessionManager.dispose();
  });

  final liveSession = sessionManager.createSession(
    profile: agyProfile,
    workspacePath: tmp.path,
  );
  session = liveSession;

  liveSession.addListener(() {
    final pending = liveSession.state.pendingPermission;
    if (pending != null && pending.request.options.isNotEmpty) {
      final allowOption = pending.request.options.firstWhere(
        (o) => o.kind.toLowerCase().contains('allow'),
        orElse: () => pending.request.options.first,
      );
      stdout.writeln(
        'LIVE_E2E[${provider.wireValue}] AUTO_APPROVE: ${pending.request.toolCall['title'] ?? pending.request.toolCall['toolCallId']} -> ${allowOption.optionId}',
      );
      liveSession.respondToPermission(PermissionSelected(allowOption.optionId));
    }
  });

  final prompt =
      'Use the connected $promptToolHint MCP tools (NOT shell/curl) to '
      'open $spaUrl, type "$tokenInput" into the Workspace Token input, click '
      'the "Verify Browser Use" button, and reply with the exact '
      'VERIFICATION_CODE shown on the page.';

  await liveSession.sendPrompt(prompt);

  final toolCalls = liveSession.state.entries
      .whereType<ToolCallEntry>()
      .toList(growable: false);
  final replies = liveSession.state.entries
      .whereType<AssistantMessageEntry>()
      .map((e) => e.text)
      .join('\n');

  stdout.writeln('LIVE_E2E[${provider.wireValue}] SPA_HITS: $spaRequests');
  stdout.writeln(
    'LIVE_E2E[${provider.wireValue}] TOOL_CALLS (${toolCalls.length}): '
    '${toolCalls.map((t) => '${t.title}[${t.status.name}]').join(', ')}',
  );
  stdout.writeln('LIVE_E2E[${provider.wireValue}] REPLY: ${replies.trim()}');

  expect(spaRequests, greaterThan(0));
  expect(replies, contains(expectedCode));

  // 5. Confirm real CDP cookie sync picks up the SPA cookie from live Edge.
  await browserService.probeCdpEndpoint();
  stdout.writeln(
    'LIVE_E2E[${provider.wireValue}] SYNCED_DOMAINS: ${browserService.authenticatedDomains}',
  );
  expect(browserService.authenticatedDomains, contains('127.0.0.1'));
}

void main() {
  test(
    'live E2E: real ACP agent drives real Edge CDP via @playwright/mcp + PolyglotBrowserMcpServer',
    () => _runLiveBrowserE2E(
      provider: BrowserMcpProvider.playwrightMcp,
      tokenInput: 'alpha-99',
      expectedCode: 'POLYGLOT-LIVE-E2E-ALPHA-99-OK',
      promptToolHint: 'Playwright browser',
    ),
    skip: Platform.environment['POLYGLOT_LIVE_BROWSER_E2E'] != '1',
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'live E2E: real ACP agent drives real Edge CDP via chrome-devtools-mcp + PolyglotBrowserMcpServer',
    () => _runLiveBrowserE2E(
      provider: BrowserMcpProvider.chromeDevToolsMcp,
      tokenInput: 'beta-77',
      expectedCode: 'POLYGLOT-LIVE-E2E-BETA-77-OK',
      promptToolHint: 'Chrome DevTools browser',
    ),
    skip: Platform.environment['POLYGLOT_LIVE_BROWSER_E2E'] != '1',
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'live E2E: unified ManagedCdpBrowserEngine + multi-tab Playwright MCP + live screencast',
    () async {
      final tmp = await Directory.systemTemp.createTemp(
        'polyglot_managed_cdp_e2e_',
      );
      HttpServer? spaServer;
      PolyglotBrowserMcpServer? browserMcp;
      SessionController? session;

      addTearDown(() async {
        try {
          await session?.close();
        } catch (_) {}
        try {
          await browserMcp?.close();
        } catch (_) {}
        try {
          await spaServer?.close(force: true);
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 300));
        try {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        } catch (_) {}
      });

      spaServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final tab1Url = 'http://127.0.0.1:${spaServer.port}/tab1';
      final tab2Url = 'http://127.0.0.1:${spaServer.port}/tab2';
      spaServer.listen((HttpRequest req) async {
        req.response.headers.contentType = ContentType.html;
        if (req.uri.path == '/tab2') {
          req.response.write(
            '<!DOCTYPE html><html><head><title>Tab Two Secret</title></head>'
            '<body><h1>TAB_TWO_TOKEN: MULTI-TAB-GAMMA-42</h1></body></html>',
          );
        } else {
          req.response.write(
            '<!DOCTYPE html><html><head><title>Tab One Secret</title></head>'
            '<body><h1>TAB_ONE_TOKEN: MULTI-TAB-ALPHA-11</h1></body></html>',
          );
        }
        await req.response.close();
      });

      const runner = IoProcessRunner();
      final paths = AppPaths(appDataDir: tmp.path);
      final settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
      );
      await settingsService.setBuiltInBrowserEnabled(true);
      await settingsService.setBrowserMcpEnabled(true);
      await settingsService.setBrowserMcpProvider(
        BrowserMcpProvider.playwrightMcp,
      );
      // Notice: external cdpAttachEnabled is FALSE — BuiltInBrowserService
      // automatically launches our unified headless ManagedCdpBrowserEngine!
      await settingsService.setCdpAttachEnabled(false);

      final revealedUrls = <String>[];
      final browserService = BuiltInBrowserService(
        settingsService: settingsService,
        paths: paths,
        processRunner: runner,
      );
      addTearDown(browserService.dispose);
      browserService.registerDockedHost((u) => revealedUrls.add(u ?? 'reveal'));
      browserService.cdpEngine.setViewportVisible(true);

      // Build Playwright MCP config -> automatically launches ManagedCdpBrowserEngine
      // with a real loopback --cdp-endpoint (zero standalone Chrome popup!).
      final configs = await browserService.buildThirdPartyMcpConfigs();
      expect(configs, hasLength(1));
      final args = configs.first['args']! as List<Object?>;
      expect(
        args.any((a) => '$a'.startsWith('--cdp-endpoint=http://127.0.0.1:')),
        isTrue,
        reason: 'Playwright MCP must attach to ManagedCdpBrowserEngine CDP.',
      );
      stdout.writeln('LIVE_MULTITAB_E2E MCP: $configs');

      // Open two real tabs in ManagedCdpBrowserEngine so the agent can read across tabs!
      await browserService.openUrl(tab1Url);
      await browserService.cdpEngine.newTab(url: tab2Url);
      await Future<void>.delayed(const Duration(milliseconds: 900));

      expect(browserService.openTabs.length, greaterThanOrEqualTo(2));
      expect(
        browserService.cdpEngine.frameNotifier.value,
        isNotNull,
        reason: 'ManagedCdpBrowserEngine must stream live JPEG frames.',
      );
      expect(
        browserService.cdpEngine.frameNotifier.value!.bytes.length,
        greaterThan(500),
      );
      stdout.writeln(
        'LIVE_MULTITAB_E2E TABS (${browserService.openTabs.length}): '
        '${browserService.openTabs.map((t) => '${t.title}@${t.url}').join(' | ')} '
        'FRAME=${browserService.cdpEngine.frameNotifier.value!.bytes.length}B',
      );

      browserMcp = PolyglotBrowserMcpServer(delegate: browserService);
      await browserMcp.ensureStarted();

      final eventBus = AgentStateEventBus();
      addTearDown(() => eventBus.dispose());
      final logBuffer = LogBuffer();
      final registry = AgentRegistry(
        processRunner: runner,
        settingsService: settingsService,
        logBuffer: logBuffer,
      );
      addTearDown(registry.dispose);
      final agyProfile = AgentPresets.defaults().firstWhere(
        (a) => a.id == 'agy',
      );
      final sessionManager = SessionManager(
        processRunner: runner,
        eventBus: eventBus,
        logBuffer: logBuffer,
        agentRegistry: registry,
        browserMcpServer: browserMcp,
        shouldAttachBrowserMcp: () => true,
        extraBrowserMcpConfigs: browserService.buildThirdPartyMcpConfigs,
      );
      addTearDown(() async {
        await sessionManager.closeAll();
        sessionManager.dispose();
      });

      final liveSession = sessionManager.createSession(
        profile: agyProfile,
        workspacePath: tmp.path,
      );
      session = liveSession;
      liveSession.addListener(() {
        final pending = liveSession.state.pendingPermission;
        if (pending != null && pending.request.options.isNotEmpty) {
          final allowOption = pending.request.options.firstWhere(
            (o) => o.kind.toLowerCase().contains('allow'),
            orElse: () => pending.request.options.first,
          );
          liveSession.respondToPermission(
            PermissionSelected(allowOption.optionId),
          );
        }
      });

      await liveSession.sendPrompt(
        'Use the connected Playwright browser MCP tools (NOT shell/curl) to '
        'list the already-open tabs, read BOTH open tabs (tab1 and tab2), '
        'and reply with BOTH tokens: TAB_ONE_TOKEN and TAB_TWO_TOKEN.',
      );

      final replies = liveSession.state.entries
          .whereType<AssistantMessageEntry>()
          .map((e) => e.text)
          .join('\n');
      stdout.writeln('LIVE_MULTITAB_E2E REPLY: ${replies.trim()}');

      expect(replies, contains('MULTI-TAB-ALPHA-11'));
      expect(replies, contains('MULTI-TAB-GAMMA-42'));
      expect(revealedUrls, isNotEmpty);
    },
    skip: Platform.environment['POLYGLOT_LIVE_BROWSER_E2E'] != '1',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
