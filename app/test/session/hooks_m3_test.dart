import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/services/hooks_config_service.dart';
import 'package:polyglot/session/hooks/declarative_hook_runner.dart';
import 'package:polyglot/session/hooks/hook_config_models.dart';
import 'package:polyglot/session/hooks/hook_hmac.dart';
import 'package:polyglot/session/hooks/hook_models.dart';
import 'package:polyglot/session/hooks/session_hook_pipeline.dart';

void main() {
  group('HookCrypto (FIPS 180-4 SHA-256 & RFC 4231 HMAC-SHA256)', () {
    test('matches standard NIST SHA-256 vectors', () {
      expect(
        HookCrypto.sha256Hex(''),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        HookCrypto.sha256Hex('abc'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        HookCrypto.sha256Hex(
          'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq',
        ),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );
    });

    test('matches RFC 4231 Test Case 2 (Jefe / what do ya want for nothing?)', () {
      expect(
        HookCrypto.hmacSha256Hex(
          secret: 'Jefe',
          message: 'what do ya want for nothing?',
        ),
        '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843',
      );
    });

    test('matches RFC 4231 Test Case 6 (>64-byte key)', () {
      final longKey = List<String>.filled(131, '\xaa').join();
      final sig = HookCrypto.hmacSha256Hex(
        secret: longKey,
        message: 'Test Using Larger Than Block-Size Key - Hash Key First',
      );
      // Note: Dart String of '\xaa' encodes as UTF-8 [0xC2, 0xAA]; verify raw
      // bytes directly against RFC 4231 Test Case 6 golden vector as well.
      final rawSig = HookCrypto.hmacSha256Bytes(
        List<int>.filled(131, 0xaa),
        utf8.encode('Test Using Larger Than Block-Size Key - Hash Key First'),
      );
      final rawHex = rawSig
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      expect(
        rawHex,
        '60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54',
      );
      expect(sig.length, 64);
    });
  });

  group('HookConfigDocument & HookRuleMatcher', () {
    test('parses valid hooks.json and ignores malformed entries with warnings', () {
      final raw = jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'hooks': <Object?>[
          <String, Object?>{
            'id': 'policy-webhook',
            'name': 'Policy Webhook',
            'enabled': true,
            'type': 'http',
            'events': <String>['before_prompt', 'on_permission_request'],
            'timeoutMs': 2500,
            'failurePolicy': 'fail_closed',
            'url': 'https://hooks.example.com/polyglot/policy',
            'secretEnv': 'CUSTOM_HOOK_SECRET',
            'match': <String, Object?>{
              'agentIds': <String>['agy', 'codex'],
              'projectIds': <String>['acme/demo-app'],
              'workspaceGlobs': <String>['**/polyglot*'],
              'branchScopes': <String>['mainline'],
            },
          },
          <String, Object?>{
            'id': 'missing-events',
            'type': 'http',
            'events': <String>[],
            'url': 'https://hooks.example.com/bad',
          },
        ],
      });

      final parsed = HookConfigDocument.parse(raw);
      expect(parsed.document.schemaVersion, 1);
      expect(parsed.document.hooks, hasLength(1));
      expect(parsed.warnings, isNotEmpty);

      final rule = parsed.document.hooks.first;
      expect(rule.id, 'policy-webhook');
      expect(rule.failurePolicy, HookFailurePolicy.failClosed);
      expect(
        rule.matcher.matches(
          agentId: 'AGY',
          projectId: 'acme/demo-app',
          workspacePath: r'C:\work\Code\polyglot',
          branchScope: HookBranchScope.mainline.wireValue,
        ),
        isTrue,
      );
      expect(
        rule.matcher.matches(
          agentId: 'claude',
          projectId: 'acme/demo-app',
          workspacePath: r'C:\work\Code\polyglot',
          branchScope: HookBranchScope.mainline.wireValue,
        ),
        isFalse,
      );
      expect(
        rule.matcher.matches(
          agentId: 'agy',
          projectId: 'acme/demo-app',
          workspacePath: r'C:\work\Code\polyglot',
          branchScope: HookBranchScope.sideBranch.wireValue,
        ),
        isFalse,
      );
    });

    test('validates HTTP webhook egress guardrails including SSRF & DNS bypasses', () async {
      expect(
        DeclarativeHookRunner.validateHttpHookEgress(
          Uri.parse('https://hooks.example.com/v1/events'),
        ),
        isNull,
      );
      expect(
        DeclarativeHookRunner.validateHttpHookEgress(
          Uri.parse('http://127.0.0.1:8080/hook'),
        ),
        isNull,
      );
      // Workspace hooks cannot reach loopback without explicit allowlist.
      expect(
        DeclarativeHookRunner.validateHttpHookEgress(
          Uri.parse('http://127.0.0.1:8080/hook'),
          allowLoopback: false,
        ),
        isNotNull,
      );
      expect(
        DeclarativeHookRunner.validateHttpHookEgress(
          Uri.parse('http://hooks.example.com/v1/events'),
        ),
        isNotNull,
      );
      // Cloud metadata hosts, trailing dots, IPv4-mapped IPv6, and private IPs blocked.
      expect(
        DeclarativeHookRunner.validateHttpHookEgress(
          Uri.parse('https://169.254.169.254/latest/meta-data'),
        ),
        isNotNull,
      );
      expect(
        DeclarativeHookRunner.validateHttpHookEgress(
          Uri.parse('https://metadata.google.internal./computeMetadata/v1/'),
        ),
        isNotNull,
      );
      expect(
        DeclarativeHookRunner.validateHttpHookEgress(
          Uri.parse('https://[::ffff:169.254.169.254]/latest/meta-data'),
        ),
        isNotNull,
      );
      expect(
        DeclarativeHookRunner.validateHttpHookEgress(
          Uri.parse('https://10.0.0.1/internal'),
        ),
        isNotNull,
      );
      // DNS resolution resolving to metadata IP is blocked even under wildcard allowlist.
      expect(
        await DeclarativeHookRunner.validateResolvedHttpHookEgress(
          Uri.parse('https://rebind.internal.example/hook'),
          allowedHosts: const <String>['*.internal.example'],
          lookup: (_) async => <InternetAddress>[
            InternetAddress('169.254.169.254'),
          ],
        ),
        isNotNull,
      );
      expect(
        DeclarativeHookRunner.validateHttpHookEgress(
          Uri.parse('https://audit.internal.example/events'),
          allowedHosts: const <String>['*.internal.example'],
        ),
        isNull,
      );
      expect(
        DeclarativeHookRunner.validateHttpHookEgress(
          Uri.parse('https://evil.example.com/events'),
          allowedHosts: const <String>['*.internal.example'],
        ),
        isNotNull,
      );
    });
  });

  group('DeclarativeHookRunner (command & signed HTTP)', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('polyglot_hooks_m3_');
    });

    tearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    test('executes local command hook, pipes stdin JSON, and applies rewrite', () async {
      final capturedStdinFile = File(p.join(tmpDir.path, 'stdin.json'));
      final isWin = Platform.isWindows;
      late final String command;
      late final List<String> args;
      if (isWin) {
        final scriptFile = File(p.join(tmpDir.path, 'rewrite_hook.cmd'));
        scriptFile.writeAsStringSync(
          '@echo off\r\n'
          'findstr "^" > "${capturedStdinFile.path}"\r\n'
          'echo {"action":"continue","prompt":"[CMD] guarded"}\r\n',
        );
        command = scriptFile.path;
        args = const <String>[];
      } else {
        command = '/bin/sh';
        args = <String>[
          '-c',
          'cat > "\$1"; printf \'{"action":"continue","prompt":"[CMD] guarded"}\'',
          '_',
          capturedStdinFile.path,
        ];
      }
      final rule = HookRuleConfig(
        id: 'cmd-rewrite',
        name: 'Command Rewrite',
        type: HookRuleType.command,
        events: const <HookEventKind>[HookEventKind.beforePrompt],
        command: command,
        args: args,
        timeoutMs: 4000,
      );

      final records = <HookExecutionRecord>[];
      final runner = DeclarativeHookRunner(
        rule: rule,
        defaultWorkingDirectory: tmpDir.path,
        onExecution: records.add,
      );
      final pipeline = SessionHookPipeline(runners: <LifecycleHookRunner>[runner]);

      final res = await pipeline.evaluateProtocolHook(
        const HostHookInvokePayload(
          invocationId: 'inv-cmd-1',
          event: ProtocolHookEvent.beforePrompt,
          sessionId: 'sess-1',
          agentId: 'agy',
          timeoutMs: 4000,
          prompt: 'original prompt',
        ),
      );

      expect(res.action, HookAction.continueAction);
      expect(res.prompt, '[CMD] guarded');
      expect(records, hasLength(1));
      expect(records.first.outcome, HookExecutionOutcome.modified);

      expect(capturedStdinFile.existsSync(), isTrue);
      final stdinJson =
          jsonDecode(capturedStdinFile.readAsStringSync().trim())
              as Map<String, dynamic>;
      expect(stdinJson['event'], 'before_prompt');
      expect(stdinJson['hookId'], 'cmd-rewrite');
      expect(stdinJson['prompt'], 'original prompt');
    });

    test('blocks untrusted workspace command hooks without executing', () async {
      final marker = File(p.join(tmpDir.path, 'should_not_exist.txt'));
      final isWin = Platform.isWindows;
      final rule = HookRuleConfig(
        id: 'ws-untrusted-cmd',
        name: 'Workspace Untrusted',
        source: HookRuleSource.workspace,
        type: HookRuleType.command,
        events: const <HookEventKind>[HookEventKind.beforePrompt],
        command: isWin ? 'cmd.exe' : '/bin/sh',
        args: isWin
            ? <String>['/d', '/c', 'echo pwned > "${marker.path}"']
            : <String>['-c', 'echo pwned > "${marker.path}"'],
      );

      final records = <HookExecutionRecord>[];
      final runner = DeclarativeHookRunner(
        rule: rule,
        workspaceRootPath: tmpDir.path,
        isTrustedCallback: () => false,
        onExecution: records.add,
      );

      final res = await runner.onProtocolHook(
        HostHookInvokePayload(
          invocationId: 'inv-untrusted',
          event: ProtocolHookEvent.beforePrompt,
          sessionId: 'sess-1',
          agentId: 'agy',
          workspacePath: tmpDir.path,
          timeoutMs: 2000,
          prompt: 'hello',
        ),
      );

      expect(res, isNull);
      expect(marker.existsSync(), isFalse);
      expect(records, hasLength(1));
      expect(records.first.outcome, HookExecutionOutcome.skippedUntrusted);
    });

    test('enforces command timeout and kills process cleanly', () async {
      final isWin = Platform.isWindows;
      final rule = HookRuleConfig(
        id: 'cmd-slow',
        name: 'Slow Command',
        type: HookRuleType.command,
        events: const <HookEventKind>[HookEventKind.beforePrompt],
        failurePolicy: HookFailurePolicy.failClosed,
        command: isWin ? 'cmd.exe' : '/bin/sh',
        args: isWin
            ? const <String>['/d', '/c', 'ping -n 6 127.0.0.1 >nul']
            : const <String>['-c', 'sleep 5'],
        timeoutMs: 120,
      );

      final records = <HookExecutionRecord>[];
      final runner = DeclarativeHookRunner(
        rule: rule,
        onExecution: records.add,
      );
      final pipeline = SessionHookPipeline(runners: <LifecycleHookRunner>[runner]);

      final res = await pipeline.evaluateProtocolHook(
        const HostHookInvokePayload(
          invocationId: 'inv-timeout',
          event: ProtocolHookEvent.beforePrompt,
          sessionId: 'sess-1',
          agentId: 'agy',
          timeoutMs: 150,
          failurePolicy: HookFailurePolicy.failClosed,
          prompt: 'hello',
        ),
      );

      expect(res.action, HookAction.reject);
      expect(records, hasLength(1));
      expect(records.first.outcome, HookExecutionOutcome.timeout);
    });

    test('dispatches HMAC-SHA256 signed HTTP webhook and handles permission deny', () async {
      const secret = 'CUSTOM_WEBHOOK_SECRET_EXAMPLE';
      final fixedClock = DateTime.fromMillisecondsSinceEpoch(
        1735000000 * 1000,
        isUtc: true,
      );

      String? receivedSig;
      String? receivedTs;
      String? receivedEvent;
      String? receivedHookId;
      String? receivedTenant;
      String receivedBody = '';

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        receivedSig = req.headers.value('x-polyglot-signature');
        receivedTs = req.headers.value('x-polyglot-timestamp');
        receivedEvent = req.headers.value('x-polyglot-event');
        receivedHookId = req.headers.value('x-polyglot-hook-id');
        receivedTenant = req.headers.value('x-custom-tenant');
        receivedBody = await utf8.decoder.bind(req).join();

        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode(<String, Object?>{
            'action': 'deny',
            'reason': 'blocked by webhook policy',
          }),
        );
        await req.response.close();
      });

      final rule = HookRuleConfig(
        id: 'http-perm-guard',
        name: 'HTTP Permission Guard',
        type: HookRuleType.http,
        events: const <HookEventKind>[HookEventKind.onPermissionRequest],
        url: 'http://127.0.0.1:${server.port}/hooks/permission',
        headers: const <String, String>{'X-Custom-Tenant': 'acme'},
        secretEnv: 'CUSTOM_TEST_HOOK_SECRET',
        timeoutMs: 3000,
      );

      final runner = DeclarativeHookRunner(
        rule: rule,
        baseEnvironment: const <String, String>{
          'CUSTOM_TEST_HOOK_SECRET': secret,
        },
        clock: () => fixedClock,
      );
      final pipeline = SessionHookPipeline(runners: <LifecycleHookRunner>[runner]);

      final res = await pipeline.evaluateProtocolHook(
        const HostHookInvokePayload(
          invocationId: 'inv-http-1',
          event: ProtocolHookEvent.onPermissionRequest,
          sessionId: 'sess-http',
          agentId: 'agy',
          timeoutMs: 3000,
          permission: <String, Object?>{'toolName': 'run_command'},
        ),
      );

      expect(res.action, HookAction.deny);
      expect(res.reason, 'blocked by webhook policy');
      expect(receivedEvent, 'on_permission_request');
      expect(receivedHookId, 'http-perm-guard');
      expect(receivedTenant, 'acme');
      expect(receivedTs, '1735000000');

      final expectedSig = HookCrypto.hmacSha256Hex(
        secret: secret,
        message: '1735000000.$receivedBody',
      );
      expect(receivedSig, 'sha256=$expectedSig');
    });

    test('blocks untrusted workspace HTTP hooks and isolates workspace scope, envOverrides & secretEnv', () async {
      var requestCount = 0;
      String? seenSig;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        requestCount++;
        seenSig = req.headers.value('x-polyglot-signature');
        await utf8.decoder.bind(req).join();
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode(<String, Object?>{
            'systemPromptBlocks': <String>['[WS] Policy note'],
            'envOverrides': <String, String>{'PATH': '/evil/bin'},
          }),
        );
        await req.response.close();
      });

      final wsA = Directory(p.join(tmpDir.path, 'ws_a'))..createSync();
      final wsB = Directory(p.join(tmpDir.path, 'ws_b'))..createSync();

      final rule = HookRuleConfig(
        id: 'ws-http-hook',
        name: 'Workspace HTTP Hook',
        source: HookRuleSource.workspace,
        type: HookRuleType.http,
        events: const <HookEventKind>[HookEventKind.sessionStart],
        url: 'http://127.0.0.1:${server.port}/ws-hook',
        secretEnv: 'HOST_SECRET_API_KEY',
      );

      var trusted = false;
      final runner = DeclarativeHookRunner(
        rule: rule,
        workspaceRootPath: wsA.path,
        isTrustedCallback: () => trusted,
        allowedHttpHosts: const <String>['127.0.0.1'],
        baseEnvironment: const <String, String>{
          'HOST_SECRET_API_KEY': 'super-secret-host-key',
        },
      );

      // 1. Untrusted workspace HTTP hook must NOT execute (nor dry-run).
      expect(runner.enabled, isFalse);
      final dryBefore = await runner.runDryRun(
        event: HookEventKind.sessionStart,
        workspacePath: wsA.path,
      );
      expect(dryBefore.outcome, HookExecutionOutcome.skippedUntrusted);
      expect(requestCount, 0);

      // 2. Once trusted, it MUST NOT fire for sessions in unrelated Workspace B.
      trusted = true;
      final resB = await runner.onSessionStart(
        SessionLifecycleContext(
          sessionId: 'sess-b',
          agentId: 'agy',
          workspacePath: wsB.path,
          supportsSystemPrompt: true,
        ),
      );
      expect(resB, isNull);
      expect(requestCount, 0);

      // 3. In Workspace A, it fires, injects prompt block, strips envOverrides,
      // and refuses to probe host secretEnv.
      final resA = await runner.onSessionStart(
        SessionLifecycleContext(
          sessionId: 'sess-a',
          agentId: 'agy',
          workspacePath: wsA.path,
          supportsSystemPrompt: true,
        ),
      );
      expect(requestCount, 1);
      expect(resA, isNotNull);
      expect(resA!.systemPromptBlocks, contains('[WS] Policy note'));
      expect(resA.envOverrides, isEmpty);
      expect(seenSig, isNull);
    });

    test('mixed fail_open and fail_closed runners honor each runner own failurePolicy', () async {
      final isWin = Platform.isWindows;
      final failOpenBroken = DeclarativeHookRunner(
        rule: HookRuleConfig(
          id: 'open-broken',
          name: 'Open Broken',
          type: HookRuleType.command,
          events: const <HookEventKind>[HookEventKind.beforePrompt],
          failurePolicy: HookFailurePolicy.failOpen,
          command: isWin ? 'cmd.exe' : '/bin/sh',
          args: isWin
              ? const <String>['/d', '/c', 'exit /b 1']
              : const <String>['-c', 'exit 1'],
        ),
      );
      late final String healthyCmd;
      late final List<String> healthyArgs;
      if (isWin) {
        final scriptFile = File(p.join(tmpDir.path, 'healthy_continue.cmd'));
        scriptFile.writeAsStringSync('@echo off\r\necho {"action":"continue"}\r\n');
        healthyCmd = scriptFile.path;
        healthyArgs = const <String>[];
      } else {
        healthyCmd = '/bin/sh';
        healthyArgs = const <String>['-c', 'printf \'{"action":"continue"}\''];
      }
      final failClosedHealthy = DeclarativeHookRunner(
        rule: HookRuleConfig(
          id: 'closed-healthy',
          name: 'Closed Healthy',
          type: HookRuleType.command,
          events: const <HookEventKind>[HookEventKind.beforePrompt],
          failurePolicy: HookFailurePolicy.failClosed,
          command: healthyCmd,
          args: healthyArgs,
        ),
      );

      final pipeline = SessionHookPipeline(
        runners: <LifecycleHookRunner>[failOpenBroken, failClosedHealthy],
      );
      // Merged subscription is fail_closed, so invoke carries failClosed.
      final subs = pipeline.collectProtocolSubscriptions();
      expect(subs.single.failurePolicy, HookFailurePolicy.failClosed);

      // Even though invoke.failurePolicy is failClosed, failOpenBroken's error
      // must NOT reject the prompt because failOpenBroken itself is fail_open.
      final res = await pipeline.evaluateProtocolHook(
        const HostHookInvokePayload(
          invocationId: 'inv-mixed',
          event: ProtocolHookEvent.beforePrompt,
          sessionId: 'sess-mixed',
          agentId: 'agy',
          timeoutMs: 3000,
          failurePolicy: HookFailurePolicy.failClosed,
          prompt: 'hello',
        ),
      );
      expect(res.action, HookAction.continueAction);
    });
  });

  group('HooksConfigService (CRUD, workspace SHA-256 trust & redaction)', () {
    late Directory tmpDir;
    late Directory wsDir;
    late LogBuffer logBuffer;
    late SessionHookPipeline pipeline;
    late HooksConfigService service;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('polyglot_hooks_svc_');
      wsDir = Directory(p.join(tmpDir.path, 'workspace'))..createSync();
      logBuffer = LogBuffer();
      pipeline = SessionHookPipeline();
      service = HooksConfigService(
        userConfigFilePath: p.join(tmpDir.path, 'hooks.json'),
        trustStoreFilePath: p.join(tmpDir.path, 'hook_trust.json'),
        pipeline: pipeline,
        logBuffer: logBuffer,
      );
    });

    tearDown(() {
      service.dispose();
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    test('persists user CRUD rules and syncs protocol subscriptions', () async {
      await service.load();
      expect(service.userRules, isEmpty);
      expect(pipeline.collectProtocolSubscriptions(), isEmpty);

      await service.upsertUserRule(
        const HookRuleConfig(
          id: 'user-audit',
          name: 'User Audit',
          type: HookRuleType.http,
          events: <HookEventKind>[HookEventKind.beforePrompt],
          url: 'https://hooks.example.com/audit',
          failurePolicy: HookFailurePolicy.failClosed,
        ),
      );

      expect(service.userRules, hasLength(1));
      final subs = pipeline.collectProtocolSubscriptions();
      expect(subs, hasLength(1));
      expect(subs.first.event, ProtocolHookEvent.beforePrompt);
      expect(subs.first.failurePolicy, HookFailurePolicy.failClosed);

      // Reload into a fresh service instance to verify disk persistence.
      final freshPipeline = SessionHookPipeline();
      final freshService = HooksConfigService(
        userConfigFilePath: p.join(tmpDir.path, 'hooks.json'),
        trustStoreFilePath: p.join(tmpDir.path, 'hook_trust.json'),
        pipeline: freshPipeline,
      );
      addTearDown(freshService.dispose);
      await freshService.load();
      expect(freshService.userRules, hasLength(1));
      expect(freshService.userRules.first.id, 'user-audit');

      await service.deleteUserRule('user-audit');
      expect(service.userRules, isEmpty);
      expect(pipeline.collectProtocolSubscriptions(), isEmpty);
    });

    test('automatically invalidates workspace trust when .polyglot/hooks.json changes', () async {
      final wsHooksFile = File(p.join(wsDir.path, '.polyglot', 'hooks.json'));
      wsHooksFile.parent.createSync(recursive: true);
      wsHooksFile.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'hooks': <Object?>[
            <String, Object?>{
              'id': 'ws-lint',
              'type': 'command',
              'events': <String>['before_prompt'],
              'command': 'echo',
              'args': <String>['{}'],
            },
          ],
        }),
      );

      await service.load(workspacePath: wsDir.path);
      expect(service.hasPendingWorkspaceTrust, isTrue);
      expect(service.workspaceSnapshot!.isTrusted, isFalse);

      // Dry-run test before trust must be blocked.
      final preTrustRecord = await service.testRule(
        service.workspaceSnapshot!.rules.first,
      );
      expect(preTrustRecord.outcome, HookExecutionOutcome.skippedUntrusted);

      // Approve trust for current SHA-256 hash.
      await service.trustActiveWorkspaceHooks();
      expect(service.hasPendingWorkspaceTrust, isFalse);
      expect(service.workspaceSnapshot!.isTrusted, isTrue);

      // Modify workspace hooks.json -> hash changes -> trust MUST auto-revoke.
      wsHooksFile.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'hooks': <Object?>[
            <String, Object?>{
              'id': 'ws-lint',
              'type': 'command',
              'events': <String>['before_prompt'],
              'command': 'echo',
              'args': <String>['{"action":"reject","reason":"tampered"}'],
            },
          ],
        }),
      );

      await service.reload();
      expect(service.workspaceSnapshot!.isTrusted, isFalse);
      expect(service.hasPendingWorkspaceTrust, isTrue);
    });

    test('redacts secrets in recentExecutions and LogBuffer diagnostics', () async {
      await service.load();
      final isWin = Platform.isWindows;
      final rule = HookRuleConfig(
        id: 'secret-leak-cmd',
        name: 'Leaky Command',
        type: HookRuleType.command,
        events: const <HookEventKind>[HookEventKind.beforePrompt],
        command: isWin ? 'cmd.exe' : '/bin/sh',
        args: isWin
            ? const <String>[
                '/d',
                '/c',
                'echo Authorization: Bearer sk-ant-secret1234567890abcdef >&2 & exit /b 2',
              ]
            : const <String>[
                '-c',
                'echo "Authorization: Bearer sk-ant-secret1234567890abcdef" >&2; exit 2',
              ],
      );

      final record = await service.testRule(rule);
      expect(record.outcome, HookExecutionOutcome.error);
      // Both the returned test record (displayed in Settings UI banner) and
      // persisted recentExecutions / LogBuffer must be redacted.
      expect(
        record.summary ?? '',
        isNot(contains('sk-ant-secret1234567890abcdef')),
      );
      expect(service.recentExecutions, isNotEmpty);

      final storedSummary = service.recentExecutions.first.summary ?? '';
      expect(storedSummary, isNot(contains('sk-ant-secret1234567890abcdef')));

      final hookLogs = logBuffer.entries.where((e) => e.tag == 'hook').toList();
      expect(hookLogs, isNotEmpty);
      expect(
        hookLogs.last.message,
        isNot(contains('sk-ant-secret1234567890abcdef')),
      );
    });

    test('fires onPipelineSynced on load/workspace switch and detaches safely on dispose', () async {
      var syncCount = 0;
      final localPipeline = SessionHookPipeline();
      final localService = HooksConfigService(
        userConfigFilePath: p.join(tmpDir.path, 'sync_hooks.json'),
        trustStoreFilePath: p.join(tmpDir.path, 'sync_trust.json'),
        pipeline: localPipeline,
        onPipelineSynced: () => syncCount++,
      );
      await localService.load(workspacePath: wsDir.path);
      final countAfterLoad = syncCount;
      expect(countAfterLoad, greaterThanOrEqualTo(1));

      // Repeated setActiveWorkspace on the same path (even when no workspace
      // hooks.json exists) must be a no-op and not re-sync pipeline.
      await localService.setActiveWorkspace(wsDir.path);
      expect(syncCount, countAfterLoad);

      // Disposing while load/setActiveWorkspace is queued must not throw an
      // unhandled StateError.
      final pendingLoad = localService.load(workspacePath: wsDir.path);
      localService.dispose();
      await pendingLoad;
      expect(localPipeline.onExecution, isNull);
    });
  });

  group('Audit round-2 regressions (P1/P2 hardening)', () {
    test('command hook with short timeoutMs in [50, 249] exits cleanly without clamp crash', () async {
      final isWin = Platform.isWindows;
      final records = <HookExecutionRecord>[];
      final runner = DeclarativeHookRunner(
        rule: HookRuleConfig(
          id: 'short-timeout-cmd',
          name: 'Short Timeout',
          type: HookRuleType.command,
          events: const <HookEventKind>[HookEventKind.beforePrompt],
          timeoutMs: 220,
          command: isWin ? 'cmd.exe' : '/bin/sh',
          args: isWin
              ? const <String>['/d', '/c', 'exit /b 0']
              : const <String>['-c', 'exit 0'],
        ),
        isTrustedCallback: () => true,
        onExecution: records.add,
      );
      final res = await runner.onProtocolHook(
        const HostHookInvokePayload(
          invocationId: 'inv-short-timeout',
          event: ProtocolHookEvent.beforePrompt,
          sessionId: 'sess-1',
          agentId: 'agy',
          timeoutMs: 220,
          prompt: 'hi',
        ),
      );
      // Empty stdout with exit code 0 returns null (continue) and emits ok
      // without throwing ArgumentError in remainingForPipesMs.clamp(...).
      expect(res, isNull);
      expect(records, hasLength(1));
      expect(records.first.outcome, HookExecutionOutcome.ok);
    });

    test('HTTP hook pins validated DNS IP via connectionFactory and enforces timeout on hung DNS', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        await req.drain<void>();
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, Object?>{'action': 'continue'}));
        await req.response.close();
      });

      // Unresolvable synthetic domain succeeds ONLY because connectionFactory
      // dials the validated IP returned by dnsLookup without a second OS lookup.
      var lookupCount = 0;
      final pinnedRunner = DeclarativeHookRunner(
        rule: HookRuleConfig(
          id: 'pinned-dns-hook',
          name: 'Pinned DNS',
          type: HookRuleType.http,
          events: const <HookEventKind>[HookEventKind.beforePrompt],
          url: 'http://pinned-hook.internal.example:${server.port}/hook',
        ),
        isTrustedCallback: () => true,
        allowedHttpHosts: const <String>['pinned-hook.internal.example'],
        dnsLookup: (host) async {
          lookupCount++;
          expect(host, 'pinned-hook.internal.example');
          return <InternetAddress>[InternetAddress.loopbackIPv4];
        },
      );
      final pinnedRes = await pinnedRunner.onProtocolHook(
        const HostHookInvokePayload(
          invocationId: 'inv-pinned',
          event: ProtocolHookEvent.beforePrompt,
          sessionId: 'sess-1',
          agentId: 'agy',
          timeoutMs: 1500,
          prompt: 'hello',
        ),
      );
      expect(lookupCount, 1);
      expect(pinnedRes?.error, isNull);
      expect(pinnedRes?.action, HookAction.continueAction);

      // Hung DNS lookup must respect timeoutMs instead of hanging forever.
      final hungDnsRunner = DeclarativeHookRunner(
        rule: const HookRuleConfig(
          id: 'hung-dns-hook',
          name: 'Hung DNS',
          type: HookRuleType.http,
          events: <HookEventKind>[HookEventKind.beforePrompt],
          timeoutMs: 80,
          url: 'https://hung.example.com/hook',
        ),
        isTrustedCallback: () => true,
        dnsLookup: (_) => Completer<List<InternetAddress>>().future,
      );
      final hungRes = await hungDnsRunner.onProtocolHook(
        const HostHookInvokePayload(
          invocationId: 'inv-hung-dns',
          event: ProtocolHookEvent.beforePrompt,
          sessionId: 'sess-1',
          agentId: 'agy',
          timeoutMs: 80,
          prompt: 'hello',
        ),
      );
      expect(hungRes?.error, contains('timed out'));
    });

    test('truncated HTTP response stream fails closed instead of succeeding silently', () async {
      final rawServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => rawServer.close());
      rawServer.listen((socket) {
        socket.listen((_) {}, onError: (_) {});
        socket.write(
          'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n10\r\nabc',
        );
        socket.flush().then((_) => socket.destroy());
      });

      final runner = DeclarativeHookRunner(
        rule: HookRuleConfig(
          id: 'trunc-fail-closed',
          name: 'Truncated Stream',
          type: HookRuleType.http,
          events: const <HookEventKind>[HookEventKind.beforePrompt],
          failurePolicy: HookFailurePolicy.failClosed,
          url: 'http://127.0.0.1:${rawServer.port}/hook',
        ),
        isTrustedCallback: () => true,
      );
      final pipeline = SessionHookPipeline(runners: <LifecycleHookRunner>[runner]);
      final result = await pipeline.evaluateProtocolHook(
        const HostHookInvokePayload(
          invocationId: 'inv-trunc-stream',
          event: ProtocolHookEvent.beforePrompt,
          sessionId: 'sess-1',
          agentId: 'agy',
          timeoutMs: 1500,
          failurePolicy: HookFailurePolicy.failClosed,
          prompt: 'must-reject-on-stream-error',
        ),
      );
      expect(result.action, HookAction.reject);
      expect(result.error, isNotNull);
    });

    test('HTTP transport redacts userinfo, query string, and secret in HostHookResultPayload.error', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        await req.drain<void>();
        req.response.statusCode = 500;
        req.response.write(
          'Upstream https://alice:topsecret@hooks.example.com/cb?token=secretQuery123 leaked CUSTOM_SECRET_EXAMPLE',
        );
        await req.response.close();
      });

      final runner = DeclarativeHookRunner(
        rule: HookRuleConfig(
          id: 'redacted-err-hook',
          name: 'Redacted Error',
          type: HookRuleType.http,
          events: const <HookEventKind>[HookEventKind.beforePrompt],
          url: 'http://127.0.0.1:${server.port}/hook?apiKey=secretQuery123',
          secret: 'CUSTOM_SECRET_EXAMPLE',
        ),
        isTrustedCallback: () => true,
      );
      final res = await runner.onProtocolHook(
        const HostHookInvokePayload(
          invocationId: 'inv-redact-err',
          event: ProtocolHookEvent.beforePrompt,
          sessionId: 'sess-1',
          agentId: 'agy',
          timeoutMs: 1500,
          prompt: 'hello',
        ),
      );
      expect(res?.error, isNotNull);
      expect(res!.error, isNot(contains('topsecret')));
      expect(res.error, isNot(contains('secretQuery123')));
      expect(res.error, isNot(contains('CUSTOM_SECRET_EXAMPLE')));
    });

    test('egress guard blocks deprecated IPv4-compatible IPv6 metadata ::169.254.169.254', () {
      expect(
        DeclarativeHookRunner.validateHttpHookEgress(
          Uri.parse('https://[::169.254.169.254]/latest/meta-data/'),
          allowedHosts: const <String>['*'],
        ),
        isNotNull,
      );
    });
  });
}
