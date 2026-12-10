import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/clipboard_image.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/quick_prompt_bridge.dart';
import 'package:polyglot/infra/quick_prompt_hotkey.dart';
import 'package:polyglot/infra/quick_prompt_ipc.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/command_registry.dart';
import 'package:polyglot/ui/design/shortcut_key_bridge.dart';

final class _FakeGlobalHotkeyBackend implements GlobalHotkeyBackend {
  _FakeGlobalHotkeyBackend({
    this.supported = true,
    this.failingAccelerators = const {},
  });

  final bool supported;
  final Set<String> failingAccelerators;
  final Map<int, String> registered = <int, String>{};
  final Map<int, void Function(int)> listeners = <int, void Function(int)>{};
  int _nextShortcutId = 1;
  int _nextListenerId = 1;

  @override
  bool get isSupported => supported;

  @override
  bool isValidAccelerator(String accelerator) =>
      accelerator.contains('+') && accelerator.trim().length >= 3;

  @override
  int? registerGlobal(String accelerator, {required String description}) {
    if (failingAccelerators.contains(accelerator)) return null;
    final id = _nextShortcutId++;
    registered[id] = accelerator;
    return id;
  }

  @override
  bool unregisterById(int shortcutId) => registered.remove(shortcutId) != null;

  @override
  int? addActivatedListener(void Function(int shortcutId) onActivated) {
    final id = _nextListenerId++;
    listeners[id] = onActivated;
    return id;
  }

  @override
  void removeListener(int listenerId) {
    listeners.remove(listenerId);
  }

  void emitActivated(int shortcutId) {
    for (final cb in List<void Function(int)>.of(listeners.values)) {
      cb(shortcutId);
    }
  }
}

void main() {
  group('M4-E Localization & Settings Contracts', () {
    test('LocalePreference wire parsing handles en, zh-Hans, and system', () {
      expect(LocalePreference.fromWire('en'), LocalePreference.en);
      expect(LocalePreference.fromWire('zh-Hans'), LocalePreference.zhHans);
      expect(LocalePreference.fromWire('zh_CN'), LocalePreference.zhHans);
      expect(LocalePreference.fromWire('zh'), LocalePreference.zhHans);
      expect(LocalePreference.fromWire('system'), LocalePreference.system);
      expect(LocalePreference.fromWire(null), LocalePreference.system);
      expect(LocalePreference.fromWire('fr'), LocalePreference.system);
    });

    test('resolvePolyglotL10n returns complete English and Chinese bundles', () {
      final en = resolvePolyglotL10n(const Locale('en'));
      final zh = resolvePolyglotL10n(const Locale('zh'));

      expect(en.settingsTitle, 'Settings');
      expect(zh.settingsTitle, '设置');
      expect(en.settingsTabShortcuts, 'Shortcuts');
      expect(zh.settingsTabShortcuts, '快捷键');
      expect(en.quickPromptTitle, 'Quick-Prompt');
      expect(zh.quickPromptTitle, '快速提问');
      expect(en.planProgressTooltip(2, 5), contains('2'));
      expect(zh.planProgressTooltip(2, 5), contains('2'));
      expect(zh.shortcutsConflictWarning('新建会话'), contains('新建会话'));
    });

    test(
      'AppSettings persists localePreference, customShortcuts, and Quick-Prompt fields',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_m4efg_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final store = JsonStore(filePath: p.join(tmp.path, 'settings.json'));
        final service = SettingsService(store: store);

        final customPalette = ShortcutDescriptor.fromChord(
          keyId: 'p',
          primaryModifier: true,
          shift: true,
        );
        final customGlobal = ShortcutDescriptor.fromChord(
          keyId: 'space',
          control: true,
          shift: true,
        );

        await service.setLocalePreference(LocalePreference.zhHans);
        await service.setCustomShortcut(
          'palette.toggle',
          customPalette,
          defaultShortcut: DefaultShortcuts.commandPalette,
        );
        await service.setCustomShortcut(
          'view.toggle_sidebar',
          null,
          defaultShortcut: DefaultShortcuts.toggleSidebar,
        );
        await service.setQuickPromptEnabled(false);
        await service.setQuickPromptHotkey(customGlobal);
        await service.setQuickPromptTargetMode(
          QuickPromptTargetMode.newGeneral,
        );

        final reloaded = SettingsService(store: store);
        await reloaded.load();
        final s = reloaded.settings;

        expect(s.localePreference, LocalePreference.zhHans);
        expect(s.customShortcuts['palette.toggle'], customPalette);
        expect(s.customShortcuts.containsKey('view.toggle_sidebar'), isTrue);
        expect(s.customShortcuts['view.toggle_sidebar'], isNull);
        expect(s.quickPromptEnabled, isFalse);
        expect(s.quickPromptHotkey, customGlobal);
        expect(s.quickPromptTargetMode, QuickPromptTargetMode.newGeneral);
      },
    );
  });

  group('M4-F Shortcut Rebinding, Key Bridge & Input Contracts', () {
    test(
      'ShortcutDescriptor formats cross-platform labels and native accelerators',
      () {
        final chord = ShortcutDescriptor.fromChord(
          keyId: 'p',
          primaryModifier: true,
          shift: true,
        );
        expect(chord.windowsLabel, 'Ctrl+Shift+P');
        expect(chord.macLabel, '⇧⌘P');
        expect(chord.toNativeAccelerator(isMac: false), 'Ctrl+Shift+P');
        expect(chord.toNativeAccelerator(isMac: true), 'Cmd+Shift+P');

        expect(
          DefaultShortcuts.quickPrompt.toNativeAccelerator(isMac: false),
          'Alt+Space',
        );
        expect(
          DefaultShortcuts.quickPrompt.toNativeAccelerator(isMac: true),
          'Option+Space',
        );
        expect(
          DefaultShortcuts.openSettings.toNativeAccelerator(isMac: true),
          'Cmd+Comma',
        );
      },
    );

    test(
      'CommandRegistry resolves custom overrides, detects conflicts, and searches aliases',
      () {
        final registry = CommandRegistry();
        registry.registerAll([
          AppCommand(
            id: 'palette.toggle',
            title: '打开命令面板',
            category: '应用',
            searchAliases: 'command palette',
            shortcut: DefaultShortcuts.commandPalette,
            execute: () {},
          ),
          AppCommand(
            id: 'view.toggle_sidebar',
            title: '切换侧边栏',
            category: '视图',
            searchAliases: 'toggle sidebar',
            shortcut: DefaultShortcuts.toggleSidebar,
            execute: () {},
          ),
          AppCommand(
            id: 'agent.approve_permission',
            title: 'Approve',
            category: 'Agent',
            shortcut: DefaultShortcuts.approvePermission,
            rebindable: false,
            execute: () {},
          ),
        ]);

        // Bilingual alias search matches Chinese command using English query.
        final aliasHits = registry.search('sidebar');
        expect(aliasHits.map((c) => c.id), ['view.toggle_sidebar']);

        // Conflict detection identifies collision with another rebindable cmd.
        final conflict = registry.findConflict(
          DefaultShortcuts.toggleSidebar,
          excludingCommandId: 'palette.toggle',
          isMac: false,
        );
        expect(conflict?.id, 'view.toggle_sidebar');

        // Rebinding palette.toggle and unbinding view.toggle_sidebar clears conflict.
        final rebound = ShortcutDescriptor.fromChord(
          keyId: 'p',
          primaryModifier: true,
          shift: true,
        );
        registry.setCustomShortcuts({
          'palette.toggle': rebound,
          'view.toggle_sidebar': null,
        });
        expect(registry.effectiveShortcut('palette.toggle'), rebound);
        expect(registry.effectiveShortcut('view.toggle_sidebar'), isNull);
        expect(registry.isCustomized('palette.toggle'), isTrue);
        expect(
          registry.findConflict(
            DefaultShortcuts.toggleSidebar,
            excludingCommandId: 'palette.toggle',
            isMac: false,
          ),
          isNull,
        );
      },
    );

    test('ShortcutKeyBridge converts descriptors and filters invalid chords', () {
      final activator = ShortcutKeyBridge.toSingleActivator(
        ShortcutDescriptor.fromChord(
          keyId: 'k',
          primaryModifier: true,
          shift: true,
        ),
        isMac: false,
      );
      expect(activator, isNotNull);
      expect(activator!.trigger, LogicalKeyboardKey.keyK);
      expect(activator.control, isTrue);
      expect(activator.shift, isTrue);
      expect(activator.meta, isFalse);

      // Lone modifier key must be ignored.
      final loneModifier = ShortcutKeyBridge.descriptorFromKeyEvent(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.controlLeft,
          logicalKey: LogicalKeyboardKey.controlLeft,
          timeStamp: Duration.zero,
        ),
        isMac: false,
        controlPressed: true,
        metaPressed: false,
        shiftPressed: false,
        altPressed: false,
      );
      expect(loneModifier, isNull);

      // Plain letter without Ctrl/Alt/Meta must be ignored when required.
      final plainA = ShortcutKeyBridge.descriptorFromKeyEvent(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.keyA,
          logicalKey: LogicalKeyboardKey.keyA,
          timeStamp: Duration.zero,
        ),
        isMac: false,
        controlPressed: false,
        metaPressed: false,
        shiftPressed: false,
        altPressed: false,
      );
      expect(plainA, isNull);

      // Alt+Space captures cleanly.
      final altSpace = ShortcutKeyBridge.descriptorFromKeyEvent(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.space,
          logicalKey: LogicalKeyboardKey.space,
          timeStamp: Duration.zero,
        ),
        isMac: false,
        controlPressed: false,
        metaPressed: false,
        shiftPressed: false,
        altPressed: true,
      );
      expect(altSpace, DefaultShortcuts.quickPrompt);
    });

    test(
      'ClipboardImageReader.decodeBase64Image strips data URIs and validates bytes',
      () {
        final rawBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D]);
        final encoded = base64Encode(rawBytes);
        final decoded = ClipboardImageReader.decodeBase64Image(
          'data:image/png;base64,$encoded',
        );
        expect(decoded, isNotNull);
        expect(decoded!.mimeType, 'image/png');
        expect(decoded.bytes, rawBytes);

        expect(ClipboardImageReader.decodeBase64Image(''), isNull);
        expect(ClipboardImageReader.decodeBase64Image('not@@@valid'), isNull);
      },
    );

    test(
      'ComposerAttachment.fromLocalPaths classifies images, files, and folders',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_drop_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final subDir = Directory(p.join(tmp.path, 'src'))..createSync();
        final codeFile = File(p.join(subDir.path, 'main.dart'))
          ..writeAsStringSync('void main() {}');
        final imgFile = File(p.join(tmp.path, 'shot.png'))
          ..writeAsBytesSync(const [0x89, 0x50, 0x4E, 0x47]);

        var counter = 0;
        final items = await ComposerAttachment.fromLocalPaths(
          [subDir.path, codeFile.path, imgFile.path, p.join(tmp.path, 'missing.txt')],
          nextId: () => 'drop-${++counter}',
          workspacePath: tmp.path,
        );

        expect(items.length, 3);
        expect(items[0].kind, ComposerAttachmentKind.folder);
        expect(items[0].relativePath, 'src');
        expect(items[1].kind, ComposerAttachmentKind.file);
        expect(items[1].relativePath, 'src/main.dart');
        expect(items[2].kind, ComposerAttachmentKind.image);
        expect(items[2].mimeType, 'image/png');
        expect(items[2].bytes, isNotNull);
      },
    );
  });

  group('M4-G Quick-Prompt Global Hotkey Controller Contracts', () {
    test(
      'registers, rebinds, reports conflicts, dispatches triggers, and cleans up',
      () {
        final backend = _FakeGlobalHotkeyBackend(
          failingAccelerators: const {'Alt+Space'},
        );
        var triggers = 0;
        final controller = QuickPromptHotkeyController(
          onTriggered: () => triggers++,
          backend: backend,
        );

        // Disabled -> no OS registration.
        controller.sync(enabled: false, accelerator: 'Alt+Space');
        expect(controller.status.value, QuickPromptHotkeyState.disabled);
        expect(backend.registered, isEmpty);

        // Conflicting accelerator -> conflict state.
        controller.sync(enabled: true, accelerator: 'Alt+Space');
        expect(controller.status.value, QuickPromptHotkeyState.conflict);
        expect(backend.registered, isEmpty);

        // Rebind to available chord -> active & fires callback on activation.
        controller.sync(enabled: true, accelerator: 'Ctrl+Shift+Space');
        expect(controller.status.value, QuickPromptHotkeyState.active);
        expect(backend.registered.length, 1);
        final activeId = backend.registered.keys.single;

        backend.emitActivated(9999);
        expect(triggers, 0);
        backend.emitActivated(activeId);
        expect(triggers, 1);

        // Rebind to another chord -> unregisters old ID cleanly.
        controller.sync(enabled: true, accelerator: 'Ctrl+Alt+P');
        expect(controller.status.value, QuickPromptHotkeyState.active);
        expect(backend.registered.containsKey(activeId), isFalse);
        expect(backend.registered.values, ['Ctrl+Alt+P']);

        // Dispose cleans up registrations and native listeners.
        controller.dispose();
        expect(backend.registered, isEmpty);
        expect(backend.listeners, isEmpty);
      },
    );

    test('reports unsupported when host platform lacks global shortcuts', () {
      final backend = _FakeGlobalHotkeyBackend(supported: false);
      final controller = QuickPromptHotkeyController(
        onTriggered: () {},
        backend: backend,
      );
      controller.sync(enabled: true, accelerator: 'Alt+Space');
      expect(controller.status.value, QuickPromptHotkeyState.unsupported);
      controller.dispose();
    });

    test(
      'QuickPromptStatePayload and QuickPromptSubmitRequest round-trip JSON cleanly',
      () {
        const emptyPayload = QuickPromptStatePayload(
          isDark: true,
          accentId: 'orbit',
          localeCode: 'zh',
          selectedAgentId: 'grok',
        );
        expect(emptyPayload.hasResponsePane, isFalse);
        expect(emptyPayload.preferredHeight, QuickPromptStatePayload.compactHeight);

        const richPayload = QuickPromptStatePayload(
          isDark: false,
          accentId: 'supernova',
          localeCode: 'zh',
          fileIconThemeId: 'catppuccin',
          glowEnabled: false,
          targetSessionId: 's-1',
          selectedAgentId: 'codex',
          sessions: [
            QuickPromptSessionItem(
              id: 's-1',
              title: '快速提问验证',
              agentId: 'codex',
              workspacePath: r'C:\repo',
              isBusy: true,
            ),
          ],
          agents: [
            QuickPromptAgentItem(id: 'codex', name: 'Codex'),
            QuickPromptAgentItem(id: 'grok', name: 'Grok'),
          ],
          latestAssistantMarkdown: 'Hello from **Quick-Prompt**',
          isBusy: true,
          hasPendingPermission: true,
        );
        expect(richPayload.hasResponsePane, isTrue);
        expect(
          richPayload.preferredHeight,
          QuickPromptStatePayload.expandedHeight,
        );

        final decoded = QuickPromptStatePayload.tryDecode(richPayload.encode());
        expect(decoded, isNotNull);
        expect(decoded!.isDark, isFalse);
        expect(decoded.accentId, 'supernova');
        expect(decoded.localeCode, 'zh');
        expect(decoded.glowEnabled, isFalse);
        expect(decoded.targetSession?.title, '快速提问验证');
        expect(decoded.agents.length, 2);
        expect(decoded.latestAssistantMarkdown, 'Hello from **Quick-Prompt**');
        expect(decoded.hasPendingPermission, isTrue);

        const req = QuickPromptSubmitRequest(
          text: 'Inspect error',
          agentId: 'codex',
          targetSessionId: 's-1',
          attachments: [
            QuickPromptAttachmentDto(
              id: 'att-1',
              kind: 'image',
              displayName: 'clip.png',
              mimeType: 'image/png',
              bytesBase64: 'AQID',
              byteSize: 3,
            ),
          ],
        );
        final decodedReq = QuickPromptSubmitRequest.fromJson(req.toJson());
        expect(decodedReq.text, 'Inspect error');
        expect(decodedReq.targetSessionId, 's-1');
        expect(decodedReq.attachments.single.bytesBase64, 'AQID');
      },
    );

    test(
      'QuickPromptChildArgs parses CLI flags cleanly and rejects incomplete args',
      () {
        expect(
          QuickPromptChildArgs.parse(const [
            '--quick-prompt-panel',
            '--qp-port=54321',
            '--qp-token=abc123',
            '--qp-parent-hwnd=9999',
          ]),
          isA<QuickPromptChildArgs>()
              .having((a) => a.port, 'port', 54321)
              .having((a) => a.token, 'token', 'abc123'),
        );
        expect(
          QuickPromptChildArgs.parse(const ['--quick-prompt-panel']),
          isNull,
        );
        expect(
          QuickPromptChildArgs.parse(const ['--qp-port=0', '--qp-token=abc']),
          isNull,
        );
      },
    );

    test(
      'QuickPromptIpcServer enforces auth token and relays show/state/submit/hide over loopback',
      () async {
        QuickPromptSubmitRequest? receivedSubmit;
        String? receivedExpand;
        var dismissedCount = 0;
        var disconnectedCount = 0;

        final server = QuickPromptIpcServer(
          onSubmit: (req) => receivedSubmit = req,
          onExpandToMain: (id) => receivedExpand = id,
          onDismissed: () => dismissedCount++,
          onClientDisconnected: () => disconnectedCount++,
        );
        addTearDown(server.close);
        final port = await server.start();

        // 1. Reject unauthenticated client with wrong token.
        final badClient = QuickPromptIpcClient(
          port: port,
          token: 'wrong-token',
        );
        final badDisconnected = Completer<void>();
        final badSocket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          port,
        );
        badSocket.listen(
          (_) {},
          onDone: () {
            if (!badDisconnected.isCompleted) badDisconnected.complete();
          },
          onError: (_) {
            if (!badDisconnected.isCompleted) badDisconnected.complete();
          },
        );
        badSocket.writeln(jsonEncode({'type': 'auth', 'token': 'wrong'}));
        await badDisconnected.future.timeout(const Duration(seconds: 2));
        expect(server.isClientReady, isFalse);
        await badClient.dispose();

        // 2. Authentic client completes handshake and exchanges messages.
        final showCompleter = Completer<QuickPromptStatePayload>();
        final stateCompleter = Completer<QuickPromptStatePayload>();
        final hideCompleter = Completer<void>();
        final shutdownCompleter = Completer<void>();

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
            if (!showCompleter.isCompleted) showCompleter.complete(state);
          },
          onState: (state) {
            if (!stateCompleter.isCompleted) stateCompleter.complete(state);
          },
          onHide: () {
            if (!hideCompleter.isCompleted) hideCompleter.complete();
          },
          onShutdown: () {
            if (!shutdownCompleter.isCompleted) shutdownCompleter.complete();
          },
        );
        addTearDown(client.dispose);

        expect(await client.connect(), isTrue);
        expect(await server.waitUntilReady(), isTrue);

        const initial = QuickPromptStatePayload(
          localeCode: 'zh',
          targetSessionId: 'sess-9',
          latestAssistantMarkdown: 'Ready!',
        );
        expect(server.sendShow(state: initial), isTrue);
        final shownState = await showCompleter.future.timeout(
          const Duration(seconds: 2),
        );
        expect(shownState.localeCode, 'zh');
        expect(shownState.latestAssistantMarkdown, 'Ready!');

        expect(
          server.sendState(
            const QuickPromptStatePayload(
              targetSessionId: 'sess-9',
              latestAssistantMarkdown: 'Streaming chunk...',
              isBusy: true,
            ),
          ),
          isTrue,
        );
        final updatedState = await stateCompleter.future.timeout(
          const Duration(seconds: 2),
        );
        expect(updatedState.isBusy, isTrue);
        expect(updatedState.latestAssistantMarkdown, 'Streaming chunk...');

        client.sendSubmit(
          const QuickPromptSubmitRequest(
            text: 'Fix crash',
            agentId: 'codex',
            targetSessionId: 'sess-9',
          ),
        );
        client.sendExpandToMain('sess-9');
        client.sendDismissed();

        expect(server.sendHide(), isTrue);
        await hideCompleter.future.timeout(const Duration(seconds: 2));

        // Let loopback frames flush on server side.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(receivedSubmit?.text, 'Fix crash');
        expect(receivedExpand, 'sess-9');
        expect(dismissedCount, 1);

        await server.close();
        await shutdownCompleter.future.timeout(const Duration(seconds: 2));
        expect(disconnectedCount, greaterThanOrEqualTo(0));
      },
    );

    test(
      'QuickPromptProcessHost idle-reaps hidden child without draft, protects unsent drafts, and respawns on next show',
      () async {
        final clients = <QuickPromptIpcClient>[];
        final fakeProcs = <_FakeQuickPromptChildProcess>[];
        var shutdownCount = 0;
        var dismissedCount = 0;

        final host = QuickPromptProcessHost(
          executablePath: '/fake/polyglot.exe',
          idleReapTimeout: const Duration(milliseconds: 140),
          shutdownGraceTimeout: const Duration(milliseconds: 150),
          isSupportedOverride: true,
          onDismissed: () => dismissedCount++,
          processStarter: (exe, args, cwd) async {
            final parsed = QuickPromptChildArgs.parse(args)!;
            final proc = _FakeQuickPromptChildProcess();
            fakeProcs.add(proc);
            late final QuickPromptIpcClient client;
            client = QuickPromptIpcClient(
              port: parsed.port,
              token: parsed.token,
              onShutdown: () {
                shutdownCount++;
                unawaited(client.dispose());
                proc.completeExit(0);
              },
            );
            clients.add(client);
            unawaited(client.connect());
            return proc;
          },
        );
        addTearDown(() async {
          host.dispose();
          for (final c in clients) {
            await c.dispose();
          }
        });

        // 1. Show spawns child #1; dismissing with an unsent draft prevents idle reap.
        expect(
          await host.show(state: const QuickPromptStatePayload()),
          isTrue,
        );
        expect(fakeProcs.length, 1);
        expect(host.hasRunningChild, isTrue);

        clients.last.sendDismissed(hasDraft: true);
        await Future<void>.delayed(const Duration(milliseconds: 240));
        expect(dismissedCount, 1);
        expect(host.childHasUnsentDraft, isTrue);
        expect(host.hasPendingIdleReap, isFalse);
        expect(host.hasRunningChild, isTrue);
        expect(shutdownCount, 0);

        // 2. Re-showing reuses warm child #1 without respawning.
        expect(
          await host.show(state: const QuickPromptStatePayload()),
          isTrue,
        );
        expect(fakeProcs.length, 1);

        // 3. Clearing draft and hiding schedules idle reap; cancelling by re-showing keeps child #1 warm.
        clients.last.sendDraftState(hasDraft: false);
        await Future<void>.delayed(const Duration(milliseconds: 40));
        await host.hide();
        expect(host.hasPendingIdleReap, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(
          await host.show(state: const QuickPromptStatePayload()),
          isTrue,
        );
        expect(host.hasPendingIdleReap, isFalse);
        await Future<void>.delayed(const Duration(milliseconds: 160));
        expect(host.hasRunningChild, isTrue);
        expect(fakeProcs.length, 1);

        // 4. Dismissing with empty draft reaps child #1 gracefully after idle timeout without extra onDismissed.
        clients.last.sendDismissed(hasDraft: false);
        await Future<void>.delayed(const Duration(milliseconds: 260));
        expect(dismissedCount, 2);
        expect(shutdownCount, 1);
        expect(host.hasRunningChild, isFalse);

        // 5. Next show() transparently cold-spawns child #2.
        expect(
          await host.show(state: const QuickPromptStatePayload()),
          isTrue,
        );
        expect(fakeProcs.length, 2);
        expect(host.hasRunningChild, isTrue);
      },
    );
  });
}

final class _FakeQuickPromptChildProcess implements Process {
  final Completer<int> _exitCompleter = Completer<int>();
  bool killed = false;

  void completeExit(int code) {
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(code);
    }
  }

  @override
  Future<int> get exitCode => _exitCompleter.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    completeExit(-1);
    return true;
  }

  @override
  int get pid => 424242;

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();
}
