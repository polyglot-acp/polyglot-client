import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/quick_prompt_bridge.dart';
import 'package:polyglot/infra/quick_prompt_ipc.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/pet_runtime_service.dart';
import 'package:polyglot/services/pet_state_aggregator.dart';
import 'package:polyglot/session/agent_state_event.dart';

void main() {
  group('PetStateAggregator — multi-session priority & dwell', () {
    test('enforces needs_permission > error > transient done > focused > background > idle', () {
      final agg = PetStateAggregator(
        doneHoldDuration: const Duration(seconds: 5),
        equalTierDwellDuration: const Duration(milliseconds: 900),
      );
      final t0 = DateTime.utc(2026, 12, 9, 6, 0, 0);

      final sWork = PetSessionInput(
        sessionId: 's-work',
        title: 'fix/browser',
        agentId: 'codex',
        state: AgentActivityState.working,
        updatedAt: t0,
        summary: 'Running flutter test',
      );
      final sDone = PetSessionInput(
        sessionId: 's-done',
        title: 'polyglot-chips',
        agentId: 'antigravity',
        state: AgentActivityState.done,
        updatedAt: t0.add(const Duration(seconds: 1)),
        summary: 'Pushed RocketMQ 5.0',
      );
      final sErr = PetSessionInput(
        sessionId: 's-err',
        title: 'ma-patrol-bot',
        agentId: 'codex',
        state: AgentActivityState.error,
        updatedAt: t0.add(const Duration(seconds: 2)),
        summary: 'go test failed',
      );
      final sPerm = PetSessionInput(
        sessionId: 's-perm',
        title: 'polyglot-client',
        agentId: 'antigravity',
        state: AgentActivityState.needsPermission,
        updatedAt: t0.add(const Duration(seconds: 2)),
        summary: 'Approve run_command',
        needsApproval: true,
      );

      // 1. needs_permission beats everything even when s-work is focused
      final p1 = agg.compute(
        sessions: [sWork, sDone, sErr, sPerm],
        focusedSessionId: 's-work',
        now: t0.add(const Duration(seconds: 3)),
      );
      expect(p1.state, AgentActivityState.needsPermission);
      expect(p1.primary?.sessionId, 's-perm');
      expect(p1.primary?.needsApproval, isTrue);
      expect(p1.activeCount, 4);
      expect(p1.sessions.map((s) => s.sessionId), ['s-perm', 's-err', 's-done', 's-work']);

      // 2. Without needs_permission, error wins
      final p2 = agg.compute(
        sessions: [sWork, sDone, sErr],
        focusedSessionId: 's-work',
        now: t0.add(const Duration(seconds: 3)),
      );
      expect(p2.state, AgentActivityState.error);
      expect(p2.primary?.sessionId, 's-err');

      // 3. Fresh done (<5s) celebrates over running, with nextExpiry set
      final p3 = agg.compute(
        sessions: [sWork, sDone],
        focusedSessionId: 's-work',
        now: t0.add(const Duration(seconds: 3)),
      );
      expect(p3.state, AgentActivityState.done);
      expect(p3.primary?.sessionId, 's-done');
      expect(p3.nextExpiry, t0.add(const Duration(seconds: 6)));

      // 4. After done hold expires (>5s), falls back to active running session
      final p4 = agg.compute(
        sessions: [sWork, sDone],
        focusedSessionId: 's-work',
        now: t0.add(const Duration(seconds: 7)),
      );
      expect(p4.state, AgentActivityState.working);
      expect(p4.primary?.sessionId, 's-work');
      expect(p4.activeCount, 1);

      // 5. All idle -> idle with null primary
      final p5 = agg.compute(
        sessions: [sDone],
        focusedSessionId: 's-done',
        now: t0.add(const Duration(seconds: 10)),
      );
      expect(p5.state, AgentActivityState.idle);
      expect(p5.primary, isNull);
      expect(p5.activeCount, 0);
      expect(p5.toWireJson()['type'], 'status_hud');
      expect(p5.toWireJson()['state'], 'idle');
    });

    test('applies anti-flap dwell for equal-tier running switches while still allowing urgent preemption', () {
      final agg = PetStateAggregator(
        equalTierDwellDuration: const Duration(milliseconds: 900),
      );
      final t0 = DateTime.utc(2026, 12, 9, 6, 10, 0);

      final s1 = PetSessionInput(
        sessionId: 's-1',
        title: 'Alpha',
        agentId: 'codex',
        state: AgentActivityState.working,
        updatedAt: t0,
        summary: 'Building',
      );
      final s2 = PetSessionInput(
        sessionId: 's-2',
        title: 'Beta',
        agentId: 'antigravity',
        state: AgentActivityState.talking,
        updatedAt: t0.add(const Duration(milliseconds: 200)),
        summary: 'Streaming reply',
      );

      final first = agg.compute(
        sessions: [s1],
        focusedSessionId: null,
        now: t0,
      );
      expect(first.primary?.sessionId, 's-1');

      // 300ms later (<900ms dwell): holds s-1 instead of twitching to s-2
      final duringDwell = agg.compute(
        sessions: [s1, s2],
        focusedSessionId: 's-2',
        now: t0.add(const Duration(milliseconds: 300)),
      );
      expect(duringDwell.primary?.sessionId, 's-1');

      // 1000ms later (>900ms dwell): transitions cleanly to focused talking s-2
      final afterDwell = agg.compute(
        sessions: [s1, s2],
        focusedSessionId: 's-2',
        now: t0.add(const Duration(milliseconds: 1000)),
      );
      expect(afterDwell.primary?.sessionId, 's-2');
      expect(afterDwell.state, AgentActivityState.talking);

      // Urgent needs_permission preempts immediately even 100ms after transition
      final sUrgent = PetSessionInput(
        sessionId: 's-3',
        title: 'Gamma',
        agentId: 'codex',
        state: AgentActivityState.needsPermission,
        updatedAt: t0.add(const Duration(milliseconds: 1100)),
        summary: 'Approve shell command',
        needsApproval: true,
      );
      final urgent = agg.compute(
        sessions: [s1, s2, sUrgent],
        focusedSessionId: 's-2',
        now: t0.add(const Duration(milliseconds: 1100)),
      );
      expect(urgent.primary?.sessionId, 's-3');
      expect(urgent.state, AgentActivityState.needsPermission);
    });

    test('transitions idle -> sleep via single one-shot nextExpiry and wakes on activity', () {
      final agg = PetStateAggregator();
      final t0 = DateTime.utc(2026, 12, 10, 8, 0, 0);
      const sleepAfter = Duration(minutes: 10);

      // 1. All idle at t0 -> stays idle, schedules exact single one-shot expiry at t0 + 10m
      final p0 = agg.compute(
        sessions: const [],
        focusedSessionId: null,
        now: t0,
        sleepAfter: sleepAfter,
      );
      expect(p0.state, AgentActivityState.idle);
      expect(p0.isSleeping, isFalse);
      expect(p0.wireState, 'idle');
      expect(p0.nextExpiry, t0.add(sleepAfter));

      // 2. 9m59s later -> still awake with same expiry
      final pBefore = agg.compute(
        sessions: const [],
        focusedSessionId: null,
        now: t0.add(const Duration(minutes: 9, seconds: 59)),
        sleepAfter: sleepAfter,
      );
      expect(pBefore.isSleeping, isFalse);
      expect(pBefore.wireState, 'idle');
      expect(pBefore.nextExpiry, t0.add(sleepAfter));

      // 3. At t0 + 10m -> enters sleep cleanly with null nextExpiry (zero polling!)
      final pSleep = agg.compute(
        sessions: const [],
        focusedSessionId: null,
        now: t0.add(sleepAfter),
        sleepAfter: sleepAfter,
      );
      expect(pSleep.state, AgentActivityState.idle);
      expect(pSleep.isSleeping, isTrue);
      expect(pSleep.wireState, 'sleep');
      expect(pSleep.toWireJson()['state'], 'sleep');
      expect(pSleep.nextExpiry, isNull);

      // 4. User wakes pet -> immediately awake, countdown restarts from wake time
      final tWake = t0.add(const Duration(minutes: 12));
      agg.markActivity(tWake);
      final pAwake = agg.compute(
        sessions: const [],
        focusedSessionId: null,
        now: tWake,
        sleepAfter: sleepAfter,
      );
      expect(pAwake.isSleeping, isFalse);
      expect(pAwake.wireState, 'idle');
      expect(pAwake.nextExpiry, tWake.add(sleepAfter));

      // 5. Auto-sleep disabled (Duration.zero) -> never sleeps, no timer
      final pDisabled = agg.compute(
        sessions: const [],
        focusedSessionId: null,
        now: tWake.add(const Duration(hours: 2)),
        sleepAfter: Duration.zero,
      );
      expect(pDisabled.isSleeping, isFalse);
      expect(pDisabled.nextExpiry, isNull);
    });
  });

  group('PetRuntimeService — bidirectional NDJSON IPC & AppSettings', () {
    test('streams status_hud + config patches outbound and decodes inbound action events', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      final receivedByMockGodot = <Map<String, Object?>>[];
      final serverReady = Completer<Socket>();
      server.listen((client) {
        if (!serverReady.isCompleted) serverReady.complete(client);
        utf8.decoder
            .bind(client)
            .transform(const LineSplitter())
            .listen((line) {
              if (line.trim().isEmpty) return;
              final decoded = jsonDecode(line) as Map<String, dynamic>;
              receivedByMockGodot.add(decoded.cast<String, Object?>());
            });
      });

      final tmpDir = Directory.systemTemp.createTempSync('polyglot_pet_test_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      final settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
      );
      final bus = AgentStateEventBus();
      addTearDown(bus.dispose);

      final service = PetRuntimeService(
        settingsService: settingsService,
        eventBus: bus,
        getThemeMode: () => 'light',
      );
      addTearDown(service.dispose);

      final attached = await service.attachToPort(server.port);
      expect(attached, isTrue);
      expect(service.isConnected, isTrue);

      final mockGodotSock = await serverReady.future.timeout(
        const Duration(seconds: 3),
      );
      addTearDown(mockGodotSock.destroy);

      // Publish live agent state event -> service pushes status_hud NDJSON
      bus.publish(
        AgentStateEvent(
          sessionId: 'sess-7',
          agentId: 'codex',
          state: AgentActivityState.working,
          timestamp: DateTime.now(),
          detail: 'Running dagger check',
        ),
      );

      // Send live HUD anchor & custom script config patches
      expect(service.setHudAnchor('head_right', offsetPx: const [12, -8]), isTrue);
      expect(service.setHudScript('hud/custom_comic_hud.gd'), isTrue);

      // Send an outbound action from mock Godot -> Flutter
      final actionFuture = service.actions.first.timeout(
        const Duration(seconds: 3),
      );
      mockGodotSock.write(
        '${jsonEncode({
          'type': 'action',
          'action': 'open_chat',
          'payload': {'sessionId': 'sess-7'},
          'windowRect': [948, 402, 560, 580],
        })}\n',
      );
      await mockGodotSock.flush();

      final action = await actionFuture;
      expect(action.action, 'open_chat');
      expect(action.sessionId, 'sess-7');
      expect(action.windowRect, [948, 402, 560, 580]);

      // Send window_moved and drop_files actions from mock Godot
      final movedFuture = service.actions
          .firstWhere((e) => e.action == 'window_moved')
          .timeout(const Duration(seconds: 3));
      final dropFuture = service.actions
          .firstWhere((e) => e.action == 'drop_files')
          .timeout(const Duration(seconds: 3));
      mockGodotSock.write(
        '${jsonEncode({
          'type': 'action',
          'action': 'window_moved',
          'payload': <String, Object?>{},
          'windowRect': [120, 340, 560, 580],
        })}\n'
        '${jsonEncode({
          'type': 'action',
          'action': 'drop_files',
          'payload': {
            'sessionId': 'sess-7',
            'paths': ['/tmp/spec.md', '/tmp/diagram.png'],
          },
          'windowRect': [120, 340, 560, 580],
        })}\n',
      );
      await mockGodotSock.flush();

      final moved = await movedFuture;
      final drop = await dropFuture;
      expect(moved.windowRect, [120, 340, 560, 580]);
      expect(drop.sessionId, 'sess-7');
      expect(drop.droppedPaths, ['/tmp/spec.md', '/tmp/diagram.png']);

      // Wait briefly for async settings persistence & server socket drain
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(settingsService.settings.petWindowX, 120);
      expect(settingsService.settings.petWindowY, 340);

      // Resetting position clears AppSettings and emits reset_position patch
      await service.resetWindowPosition();
      expect(settingsService.settings.petWindowX, isNull);
      expect(settingsService.settings.petWindowY, isNull);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      final statusMsgs = receivedByMockGodot
          .where((m) => m['type'] == 'status_hud')
          .toList();
      expect(statusMsgs, isNotEmpty);
      expect(statusMsgs.last['state'], 'working');
      expect(statusMsgs.last['theme'], 'light');
      expect((statusMsgs.last['primary'] as Map)['sessionId'], 'sess-7');

      final configMsgs = receivedByMockGodot
          .where((m) => m['type'] == 'config')
          .toList();
      expect(configMsgs.length, 3);
      expect((configMsgs[0]['status_hud'] as Map)['anchor'], 'head_right');
      expect(
        (configMsgs[1]['status_hud'] as Map)['script'],
        'hud/custom_comic_hud.gd',
      );
      expect(configMsgs[2]['reset_position'], isTrue);
    });

    test('discoverGodotExecutable finds Windows WinGet packages and prefers GUI binary over console', () {
      final tmpDir = Directory.systemTemp.createTempSync('polyglot_winget_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      final pkgDir = Directory(
        p.join(
          tmpDir.path,
          'Microsoft',
          'WinGet',
          'Packages',
          'GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe',
        ),
      )..createSync(recursive: true);
      final guiExe = File(p.join(pkgDir.path, 'Godot_v4.7.2-stable_win64.exe'))
        ..writeAsStringSync('');
      File(
        p.join(pkgDir.path, 'Godot_v4.7.2-stable_win64_console.exe'),
      ).writeAsStringSync('');

      final discovered = PetRuntimeService.discoverGodotExecutable(
        '',
        tmpDir.path,
        tmpDir.path,
        true,
        false,
        '',
      );
      expect(discovered, guiExe.path);
    });

    test('AppSettings persists and reloads all pet runtime configuration fields', () async {
      final tmpDir = Directory.systemTemp.createTempSync('polyglot_pet_cfg_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      final path = p.join(tmpDir.path, 'settings.json');
      final s1 = SettingsService(store: JsonStore(filePath: path));
      await s1.setPetConfig(
        enabled: true,
        godotPath: '/Applications/Godot.app/Contents/MacOS/Godot',
        runtimePath: '/Users/dev/polyglot/pet_runtime',
        packPath: '/Users/dev/sample-pets/companion.pet.zip',
        preset: 'eco',
        hudAnchor: 'head_left',
        hudScriptPath: 'hud/custom_hud.gd',
        sleepMinutes: 15,
        windowX: 1180,
        windowY: 520,
      );

      final s2 = SettingsService(store: JsonStore(filePath: path));
      await s2.load();
      expect(s2.settings.petEnabled, isTrue);
      expect(
        s2.settings.petGodotPath,
        '/Applications/Godot.app/Contents/MacOS/Godot',
      );
      expect(s2.settings.petRuntimePath, '/Users/dev/polyglot/pet_runtime');
      expect(
        s2.settings.petPackPath,
        '/Users/dev/sample-pets/companion.pet.zip',
      );
      expect(s2.settings.petPreset, 'eco');
      expect(s2.settings.petHudAnchor, 'head_left');
      expect(s2.settings.petHudScriptPath, 'hud/custom_hud.gd');
      expect(s2.settings.petSleepMinutes, 15);
      expect(s2.settings.petWindowX, 1180);
      expect(s2.settings.petWindowY, 520);

      await s2.clearPetWindowPosition();
      expect(s2.settings.petWindowX, isNull);
      expect(s2.settings.petWindowY, isNull);
    });

    test('QuickPromptIpcServer relays spatial anchorRect and initialPaths on show', () async {
      final server = QuickPromptIpcServer();
      addTearDown(server.close);
      final port = await server.start();

      final showCompleter = Completer<({List<int>? anchorRect, List<String>? initialPaths})>();
      final client = QuickPromptIpcClient(
        port: port,
        token: server.authToken,
        onShow: ({
          required width,
          required height,
          required state,
          anchorRect,
          initialPaths,
        }) {
          if (!showCompleter.isCompleted) {
            showCompleter.complete((
              anchorRect: anchorRect,
              initialPaths: initialPaths,
            ));
          }
        },
      );
      addTearDown(client.dispose);

      expect(await client.connect(), isTrue);
      expect(await server.waitUntilReady(), isTrue);

      final sent = server.sendShow(
        state: const QuickPromptStatePayload(),
        anchorRect: const [1300, 420, 560, 580],
        initialPaths: const ['/tmp/report.pdf', '/tmp/chart.png'],
      );
      expect(sent, isTrue);

      final received = await showCompleter.future.timeout(
        const Duration(seconds: 3),
      );
      expect(received.anchorRect, [1300, 420, 560, 580]);
      expect(received.initialPaths, ['/tmp/report.pdf', '/tmp/chart.png']);
    });
  });
}
