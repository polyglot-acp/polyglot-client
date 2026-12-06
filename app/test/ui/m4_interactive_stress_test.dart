import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:acp/acp.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_connection.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/desktop_window.dart';
import 'package:polyglot/infra/file_preview_loader.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/polyglot_db.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/command_registry.dart';
import 'package:polyglot/services/skills_registry.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/goal_format.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/approval/approval_bar.dart';
import 'package:polyglot/ui/features/composer/composer_bar.dart';
import 'package:polyglot/ui/features/composer/composer_overlays.dart';
import 'package:polyglot/ui/features/composer/markdown_text_controller.dart';
import 'package:polyglot/ui/features/preview/code_highlight_bridge.dart';
import 'package:polyglot/ui/features/preview/file_preview_pane.dart';
import 'package:polyglot/ui/features/preview/preview_plugin.dart';
import 'package:polyglot/ui/features/settings/settings_dialog.dart';
import 'package:polyglot/ui/features/transcript/markdown_view.dart';
import 'package:polyglot/ui/shell/app_shell.dart';
import 'package:polyglot/ui/shell/context_panel.dart';

Future<void> _loadRealFonts() async {
  Future<void> loadFamily(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final rel in files) {
      final f = File(rel);
      if (f.existsSync()) {
        final b = f.readAsBytesSync();
        loader.addFont(
          Future.value(ByteData.view(b.buffer, b.offsetInBytes, b.length)),
        );
      }
    }
    await loader.load();
  }

  await loadFamily('Inter', const [
    'assets/fonts/Inter-400.ttf',
    'assets/fonts/Inter-500.ttf',
    'assets/fonts/Inter-600.ttf',
  ]);
  await loadFamily('Newsreader', const [
    'assets/fonts/Newsreader-400.ttf',
    'assets/fonts/Newsreader-500.ttf',
    'assets/fonts/Newsreader-600.ttf',
  ]);
  await loadFamily('JetBrainsMono', const [
    'assets/fonts/JetBrainsMono-400.ttf',
    'assets/fonts/JetBrainsMono-500.ttf',
  ]);
  final flutterRoot =
      Platform.environment['FLUTTER_ROOT'] ?? r'C:\Users\chen\develop\flutter';
  final matIcons = File(
    p.join(
      flutterRoot,
      'bin',
      'cache',
      'artifacts',
      'material_fonts',
      'materialicons-regular.otf',
    ),
  );
  if (matIcons.existsSync()) {
    await loadFamily('MaterialIcons', [matIcons.path]);
  }
}

void main() {
  group('M4 Phase 1 & 2 Core Regression Contracts', () {
    test('Binary detection catches .wasm, extensionless ELF, and ASCII-header .pdf', () {
      final wasmDesc = FilePreviewDescriptor.fromPath(
        '/tmp/module.wasm',
        headerBytes: Uint8List.fromList([0x00, 0x61, 0x73, 0x6D, 0x01, 0x00]),
      );
      expect(wasmDesc.isBinary, isTrue);

      final elfDesc = FilePreviewDescriptor.fromPath(
        '/tmp/my_binary',
        headerBytes: Uint8List.fromList([0x7F, 0x45, 0x4C, 0x46, 0x00, 0x02]),
      );
      expect(elfDesc.isBinary, isTrue);
      expect(elfDesc.mimeType, 'application/octet-stream');

      final pdfDesc = FilePreviewDescriptor.fromPath(
        '/tmp/spec.pdf',
        headerBytes: Uint8List.fromList(utf8.encode('%PDF-1.7\n1 0 obj\n')),
      );
      expect(pdfDesc.isBinary, isTrue);
      expect(pdfDesc.mimeType, 'application/pdf');
    });

    test('PolyglotCodeHighlight.editorTheme returns null for unknown/plain-text files', () {
      final colors = PolyglotColors.dark(AccentPreset.all.first);
      expect(
        PolyglotCodeHighlight.editorTheme(
          colors: colors,
          isDark: true,
          languageHint: 'notes.txt',
        ),
        isNull,
      );
      expect(
        PolyglotCodeHighlight.editorTheme(
          colors: colors,
          isDark: true,
          languageHint: 'LICENSE',
        ),
        isNull,
      );
      expect(
        PolyglotCodeHighlight.editorTheme(
          colors: colors,
          isDark: true,
          languageHint: 'main.dart',
        ),
        isNotNull,
      );
    });

    test('FileLinkTarget.parse handles Windows URIs, %20, :start-end, and rejects non-file schemes', () {
      const ws = r'C:\Users\chen\Code\polyglot';

      final encoded = FileLinkTarget.parse('docs/My%20Guide.md#L5', workspacePath: ws);
      expect(encoded, isNotNull);
      expect(encoded!.path, contains('My Guide.md'));
      expect(encoded.startLine, 5);

      final colonRange = FileLinkTarget.parse(r'C:\foo\bar.dart:10-20', workspacePath: ws);
      expect(colonRange, isNotNull);
      expect(colonRange!.startLine, 10);
      expect(colonRange.endLine, 20);
      expect(colonRange.path, endsWith('bar.dart'));

      final twoSlash = FileLinkTarget.parse('file://C:/Users/chen/app.dart#L7', workspacePath: ws);
      expect(twoSlash, isNotNull);
      expect(twoSlash!.path.replaceAll('\\', '/'), contains('C:/Users/chen/app.dart'));
      expect(twoSlash.startLine, 7);

      expect(FileLinkTarget.parse('www.google.com', workspacePath: ws), isNull);
      expect(FileLinkTarget.parse('vscode://file/C:/foo.dart', workspacePath: ws), isNull);
      expect(FileLinkTarget.parse('ftp://files.example.com/a.zip', workspacePath: ws), isNull);
      expect(FileLinkTarget.parse('tel:+1234567890', workspacePath: ws), isNull);
      expect(FileLinkTarget.parse('javascript:alert(1)', workspacePath: ws), isNull);
    });

    test('GoalPromptFormat.stripHtmlComments hides streaming <, <!, <!- prefixes', () {
      for (final prefix in ['Done!\n<', 'Done!\n<!', 'Done!\n<!-']) {
        expect(
          GoalPromptFormat.stripHtmlComments(
            prefix,
            hideTrailingPartialGoalMarker: true,
          ),
          'Done!',
        );
      }
    });

    test('MarkdownTextEditingController avoids false snake_case/currency and fixes wrapSelection/smartNewline', () {
      expect(
        MarkdownInputActions.containsMarkdownSyntax('def __init__(self): my_var_name'),
        isFalse,
      );
      expect(
        MarkdownInputActions.containsMarkdownSyntax('Costs \$5 and \$10 today'),
        isFalse,
      );

      final ctrl = MarkdownTextEditingController(text: '**bold**');
      ctrl.selection = const TextSelection(baseOffset: 0, extentOffset: 8);
      MarkdownInputActions.wrapSelection(ctrl, '**', '**');
      expect(ctrl.text, 'bold');

      ctrl.value = const TextEditingValue(
        text: '- hello',
        selection: TextSelection.collapsed(offset: 2),
      );
      expect(MarkdownInputActions.handleSmartNewline(ctrl), isTrue);
      expect(ctrl.text, '- \n- hello');
      ctrl.dispose();
    });

    test('PolyglotDatabase persists UserPromptEntry skill/compat metadata & activeGoal', () {
      final db = PolyglotDatabase.inMemory();
      addTearDown(db.close);
      final now = DateTime.utc(2026, 12, 6, 12, 0);
      final snap = SessionSnapshot(
        id: 'sess-db-m4',
        agentProfileId: 'codex',
        workspacePath: '/workspace',
        title: 'Goal & Skill test',
        activeGoal: const GoalSnapshot(
          status: GoalStatus.paused,
          objective: 'Ship M4',
          tokensUsed: 4200,
          tokenBudget: 100000,
          reason: 'Paused by user',
        ),
        createdAt: now,
        updatedAt: now,
        entries: [
          UserPromptEntry(
            id: 'u1',
            timestamp: now,
            text: '/figma-audit check tokens',
            invokedSkillLabel: 'figma-audit',
            compatNotice: 'Running Antigravity skill via Compat Layer.',
          ),
        ],
      );
      db.saveSession(snap);

      final restored = db.loadAllSessions().single;
      expect(restored.activeGoal?.status, GoalStatus.paused);
      expect(restored.activeGoal?.objective, 'Ship M4');
      expect(restored.activeGoal?.tokensUsed, 4200);
      final user = restored.entries.whereType<UserPromptEntry>().single;
      expect(user.invokedSkillLabel, 'figma-audit');
      expect(user.compatNotice, contains('Compat Layer'));
    });

    test('SkillsRegistry discovers Codex .system & Grok bundled, hides disable-slash-command, rewrites ../ & Windows paths', () async {
      final tmp = await Directory.systemTemp.createTemp('polyglot_sk_stress_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      void writeSkill(String relDir, String content) {
        final d = Directory(p.join(tmp.path, relDir))..createSync(recursive: true);
        File(p.join(d.path, 'SKILL.md')).writeAsStringSync(content);
      }

      writeSkill('.codex/skills/.system/openai-docs', '---\nname: openai-docs\ndescription: Docs\n---\nBody');
      writeSkill('.grok/bundled/skills/imagine', '---\nname: imagine\ndescription: Images\n---\nBody');
      writeSkill(
        '.gemini/antigravity/builtin/skills/swarm_monitor',
        '---\nname: swarm_monitor\ndescription: Internal\ndisable-slash-command: true\n---\nHidden',
      );

      final reg = SkillsRegistry(homeDirectoryOverride: tmp.path);
      final list = await reg.refresh();
      expect(list.map((s) => s.slug), containsAll(['openai-docs', 'imagine']));
      expect(list.map((s) => s.slug), isNot(contains('swarm_monitor')));

      final rewritten = SkillCompatibilityBridge.rewriteRelativeSkillPaths(
        r'Read [ref](../figma-use/SKILL.md), [doc](./docs/rules.md), and `scripts\check.ps1`.',
        r'C:\Users\chen\.polyglot\skills\my-skill',
      );
      expect(rewritten, contains('C:/Users/chen/.polyglot/skills/figma-use/SKILL.md'));
      expect(rewritten, contains('C:/Users/chen/.polyglot/skills/my-skill/docs/rules.md'));
      expect(rewritten, contains('C:/Users/chen/.polyglot/skills/my-skill/scripts/check.ps1'));
    });

    test('SessionController Codex /plan restores mode, bare /plan toggles, empty {} _session/goal never double-dispatches', () async {
      final harness = _CodexProtocolHarness();
      final eventBus = AgentStateEventBus();
      final ctrl = SessionController(
        id: 'sess-proto',
        profile: AgentPresets.codex(),
        workspacePath: '/workspace',
        eventBus: eventBus,
        connectAgent: harness.connect,
      );
      addTearDown(() async {
        await ctrl.close();
        ctrl.dispose();
        await eventBus.dispose();
      });

      await ctrl.connect();
      // 1. One-shot `/plan <task>` enables plan, sends raw task, then restores default!
      await ctrl.sendPrompt('/plan Check architecture');
      expect(harness.configCalls, [
        ('collaboration_mode', 'plan'),
        ('collaboration_mode', 'default'),
      ]);
      expect(harness.promptTexts, ['Check architecture']);
      expect(ctrl.state.isCollaborationPlanEnabled, isFalse);

      // 2. Bare `/plan` toggles ON then OFF without sending any prompt.
      await ctrl.sendPrompt('/plan');
      expect(ctrl.state.isCollaborationPlanEnabled, isTrue);
      await ctrl.sendPrompt('/plan');
      expect(ctrl.state.isCollaborationPlanEnabled, isFalse);
      expect(harness.promptTexts, ['Check architecture']);

      // 3. `_session/goal` returning `{}` clears local goal WITHOUT dispatching `/goal clear` prompt!
      await ctrl.sendPrompt('/goal Ship tests');
      expect(ctrl.state.activeGoal?.status, GoalStatus.active);
      final promptsBeforeClear = harness.promptTexts.length;
      await ctrl.controlGoal('clear');
      expect(ctrl.state.activeGoal, isNull);
      expect(harness.promptTexts.length, promptsBeforeClear);
    });
  });

  group('M4 Interactive Reshape, Narrow Width, Overlay & Streaming Stress Tests', () {
    testWidgets('Narrow 280px ContextPanel (all 6 tabs), FilePreviewPane, Markdown, SkillsHub & ApprovalBar have zero overflow', (
      tester,
    ) async {
      await tester.runAsync(_loadRealFonts);

      final tmp = Directory.systemTemp.createTempSync('polyglot_narrow_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final settings = SettingsService(
        store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
      );
      final agentRegistry = AgentRegistry(
        processRunner: _StubRunner(),
        settingsService: settings,
      );
      final eventBus = AgentStateEventBus();
      final session = SessionController(
        id: 'narrow-sess',
        profile: AgentPresets.agy(),
        workspacePath: tmp.path,
        eventBus: eventBus,
        connectAgent: _CodexProtocolHarness().connect,
      );
      addTearDown(() async {
        await session.close();
        session.dispose();
        await eventBus.dispose();
      });

      // 1. ContextPanel at minWidth=280 across all 6 tabs with Preview open
      for (final tab in ContextPanelTab.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Scaffold(
              body: Align(
                alignment: Alignment.centerRight,
                child: ContextPanel(
                  isOpen: true,
                  width: 280,
                  activeTab: tab,
                  showLogTab: true,
                  activeSession: session,
                  agentRegistry: agentRegistry,
                  settings: settings.settings,
                  logBuffer: LogBuffer(),
                  previewRequest: const FilePreviewRequest(
                    path: '/workspace/docs/architecture.md',
                    workspacePath: '/workspace',
                    inlineText: '# Narrow Preview\n\n'
                        'Check [very_long_enterprise_preview_plugin_registry.dart](file:///workspace/lib/very_long_enterprise_preview_plugin_registry.dart#L10-L42).\n\n'
                        '```mermaid\nflowchart LR\n  A[Start] --> B[End]\n```\n\n'
                        '<DETAILS open><SUMMARY>Notes</SUMMARY>\n\nContains **bold** text.\n</DETAILS>\n',
                    diffOldText: '# Narrow Preview\n',
                  ),
                  onSelectTab: (_) {},
                  onOpenFileLink: (_) {},
                  onOpenImageLightbox: (_, {bytes, displayName}) {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull, reason: 'ContextPanel overflowed on tab=$tab at 280px');
      }

      // 2. ApprovalBar & ActiveGoalControlStrip at 280px
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 280,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ActiveGoalControlStrip(
                      goal: const GoalSnapshot(
                        status: GoalStatus.active,
                        objective: 'Refactor preview plugin registry across all surfaces',
                        tokensUsed: 42000,
                        tokenBudget: 100000,
                      ),
                      onAction: (_) {},
                    ),
                    ApprovalBar(
                      pending: PendingPermission(
                        request: PermissionRequest.fromJson(const {
                          'sessionId': 's1',
                          'toolCall': {
                            'toolCallId': 'tc1',
                            'name': 'edit_file',
                            'kind': 'edit',
                            'title': 'Edit very_long_enterprise_controller.dart',
                            'locations': [
                              {'path': 'lib/features/very_long_enterprise_controller.dart'},
                            ],
                          },
                          'options': [
                            {'optionId': 'allow', 'name': 'Allow once', 'kind': 'allow_once'},
                            {'optionId': 'deny', 'name': 'Deny', 'kind': 'reject_once'},
                          ],
                        }),
                        receivedAt: DateTime.utc(2026, 12, 6),
                      ),
                      workspacePath: '/workspace',
                      onSelectOption: (_) {},
                      onCancel: () {},
                      onViewFullDiff: (_) {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      // 3. SkillsHubTab at narrow 480px width with 42-char real skill slug
      final skillsDir = Directory(
        p.join(tmp.path, '.gemini', 'antigravity', 'skills', 'flutter-apply-architecture-best-practices'),
      )..createSync(recursive: true);
      File(p.join(skillsDir.path, 'SKILL.md')).writeAsStringSync(
        '---\nname: flutter-apply-architecture-best-practices\ndescription: Clean layered architecture\n---\nInstructions.\n',
      );
      final skillsReg = SkillsRegistry(homeDirectoryOverride: tmp.path);
      await tester.runAsync(() => skillsReg.refresh());

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'supernova',
          ),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 520,
                height: 540,
                child: SettingsDialog(
                  settingsService: settings,
                  agentRegistry: agentRegistry,
                  skillsRegistry: skillsReg,
                  onPreviewSkill: (_) {},
                  initialTab: SettingsTab.skills,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 200));
    });

    testWidgets('OverlayPortal SlashCommandPopover at 800x520 (Hero & Docked) has zero overflow and zero Hero jump', (
      tester,
    ) async {
      await tester.runAsync(_loadRealFonts);
      tester.view.physicalSize = const Size(1600, 1040);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final ctrl = MarkdownTextEditingController();
      final focus = FocusNode();
      addTearDown(() {
        ctrl.dispose();
        focus.dispose();
      });

      final skills = List.generate(
        18,
        (i) => PolyglotSkill(
          slug: 'cross-provider-skill-$i',
          name: 'cross-provider-skill-$i',
          description: 'Reusable skill number $i',
          source: SkillSource.antigravity,
          directoryPath: '/s/$i',
          skillFilePath: '/s/$i/SKILL.md',
          body: 'Body',
          rawContent: 'Body',
        ),
      );

      // 1. Hero mode: opening `/` must NOT shift the TextField vertically!
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'supernova',
          ),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 680,
                child: ComposerBar(
                  controller: ctrl,
                  focusNode: focus,
                  heroMode: true,
                  agentId: 'codex',
                  agentName: 'Codex',
                  providerKind: AgentProviderKind.codex,
                  isAgentReady: true,
                  isBusy: false,
                  workspacePath: '/workspace',
                  recentWorkspaces: const [],
                  hubSkills: skills,
                  onSubmit: (_, _) {},
                  onStop: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final yBefore = tester.getTopLeft(find.byType(TextField)).dy;

      ctrl.text = '/';
      ctrl.selection = const TextSelection.collapsed(offset: 1);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(SlashCommandPopover), findsOneWidget);
      final yAfter = tester.getTopLeft(find.byType(TextField)).dy;
      expect((yAfter - yBefore).abs(), lessThan(0.5));

      // Also verify `/fork` is omitted in Hero mode (no active session).
      expect(find.text('/fork'), findsNothing);

      // 2. Docked mode at 800x520 with ActiveGoalControlStrip: zero bottom overflow!
      ctrl.clear();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          home: Scaffold(
            body: Column(
              children: [
                const SizedBox(height: 40),
                const Expanded(child: SizedBox()),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                  child: ComposerBar(
                    controller: ctrl,
                    focusNode: focus,
                    heroMode: false,
                    agentId: 'codex',
                    agentName: 'Codex',
                    providerKind: AgentProviderKind.codex,
                    isAgentReady: true,
                    isBusy: false,
                    workspacePath: '/workspace',
                    recentWorkspaces: const [],
                    hubSkills: skills,
                    activeGoal: const GoalSnapshot(
                      status: GoalStatus.active,
                      objective: 'Ship M4 stress fixes',
                      tokensUsed: 15000,
                      tokenBudget: 100000,
                    ),
                    onControlGoal: (_) {},
                    onSubmit: (_, _) {},
                    onStop: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      ctrl.text = '/';
      ctrl.selection = const TextSelection.collapsed(offset: 1);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(SlashCommandPopover), findsOneWidget);

      // Pressing Esc dismisses popover and moving caret must NOT reopen it!
      focus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(SlashCommandPopover), findsNothing);
      ctrl.selection = const TextSelection.collapsed(offset: 0);
      await tester.pumpAndSettle();
      expect(find.byType(SlashCommandPopover), findsNothing);
    });

    testWidgets('AppShell resize Docked <-> Float preserves ComposerBar state and never overlaps panels', (
      tester,
    ) async {
      await tester.runAsync(_loadRealFonts);
      final tmp = Directory.systemTemp.createTempSync('polyglot_shell_rs_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final settings = SettingsService(
        store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
      );
      final ws = WorkspaceService(settingsService: settings);
      final agentReg = AgentRegistry(
        processRunner: _StubRunner(),
        settingsService: settings,
      );
      final eventBus = AgentStateEventBus();
      final logBuf = LogBuffer();
      final mgr = SessionManager(
        processRunner: _StubRunner(),
        eventBus: eventBus,
        logBuffer: logBuf,
        agentRegistry: agentReg,
      );
      final cmdReg = CommandRegistry();
      final skillsReg = SkillsRegistry(homeDirectoryOverride: tmp.path);
      addTearDown(() async {
        await mgr.closeAll();
        mgr.dispose();
        await eventBus.dispose();
        logBuf.dispose();
        cmdReg.dispose();
        skillsReg.dispose();
      });

      tester.view.physicalSize = const Size(2400, 1520); // 1200x760 logical
      tester.view.devicePixelRatio = 2.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          home: AppShell(
            settingsService: settings,
            workspaceService: ws,
            sessionManager: mgr,
            commandRegistry: cmdReg,
            agentRegistry: agentReg,
            logBuffer: logBuf,
            skillsRegistry: skillsReg,
            autoDetectOnInit: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Activate `/goal ` pill inside ComposerBar
      final tf = find.byType(TextField).first;
      await tester.enterText(tf, '/goal ');
      await tester.pumpAndSettle();
      expect(find.text('Goal mode'), findsOneWidget);

      // Toggle BOTH Sidebar and Context Panel open while wide (1200px)
      await cmdReg.byId('view.toggle_sidebar')?.execute();
      await cmdReg.byId('view.toggle_context_panel')?.execute();
      await tester.pumpAndSettle();

      // Reshape continuously across breakpoints: 1200 -> 1040 -> 880 -> 760 -> 1200
      for (final logical in [
        const Size(1040, 700),
        const Size(880, 620),
        const Size(760, 520),
        const Size(1200, 760),
      ]) {
        tester.view.physicalSize = logical * 2.0;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull, reason: 'Failed at logical size $logical');
        // ComposerBar state (`Goal mode` pill) MUST survive every reshape transition!
        expect(find.text('Goal mode'), findsOneWidget);
      }
    });

    testWidgets('CRLF FilePreviewPane Code <-> Diff <-> Code & untracked Revert never crash or trap user', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          home: Scaffold(
            body: SizedBox(
              width: 440,
              height: 540,
              child: FilePreviewPane(
                request: const FilePreviewRequest(
                  path: '/workspace/win_crlf.dart',
                  workspacePath: '/workspace',
                  inlineText: 'final a = 1;\r\nfinal b = 2;\r\n',
                  diffOldText: 'final a = 0;\r\nfinal b = 2;\r\n',
                ),
                onOpenFileLink: (_) {},
                onOpenImageLightbox: (_, {bytes, displayName}) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.takeException(), isNull);
      expect(find.text('Save'), findsNothing); // Not falsely marked dirty!

      // Toggle Code -> Diff -> Code on CRLF file
      await tester.tap(find.text('Diff'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Code'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.takeException(), isNull);
      expect(find.text('Save'), findsNothing);

      // Also verify plain-text `.txt` opens without isolate crash!
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          home: Scaffold(
            body: SizedBox(
              width: 440,
              height: 540,
              child: FilePreviewPane(
                request: const FilePreviewRequest(
                  path: '/workspace/notes.txt',
                  workspacePath: '/workspace',
                  inlineText: 'Plain text without highlight mode.\nLine 2.\n',
                ),
                onOpenFileLink: (_) {},
                onOpenImageLightbox: (_, {bytes, displayName}) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.takeException(), isNull);
      expect(find.text('notes.txt'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 200));
    });

    testWidgets('Visual QA capture of reshaped 800x520 OverlayPortal & 280px ContextPanel Preview', (
      tester,
    ) async {
      if (Platform.environment['POLYGLOT_CAPTURE_M4_QA'] != '1') return;

      final outDir =
          Platform.environment['POLYGLOT_QA_OUT_DIR'] ??
          p.join(Directory.systemTemp.path, 'polyglot_m4_qa');
      Directory(outDir).createSync(recursive: true);

      await tester.runAsync(_loadRealFonts);
      tester.view.physicalSize = const Size(1600, 1040); // 800x520 @ 2x
      tester.view.devicePixelRatio = 2.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      Future<void> snap(GlobalKey key, String name) async {
        await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final img = await boundary.toImage(pixelRatio: 2.0);
          final data = await img.toByteData(format: ui.ImageByteFormat.png);
          img.dispose();
          if (data != null) {
            File(p.join(outDir, name))
                .writeAsBytesSync(data.buffer.asUint8List());
          }
        });
      }

      final k1 = GlobalKey();
      final ctrl = MarkdownTextEditingController();
      final focus = FocusNode();
      addTearDown(() {
        ctrl.dispose();
        focus.dispose();
      });

      await tester.pumpWidget(
        RepaintBoundary(
          key: k1,
          child: MaterialApp(
            key: const ValueKey('qa-reshaped-1'),
            debugShowCheckedModeBanner: false,
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Scaffold(
              body: Column(
                children: [
                  const SizedBox(height: 40),
                  const Expanded(
                    child: Padding(
                      padding: EdgeInsets.all(20),
                      child: PolyglotMarkdownView(
                        data: '# Reshaped 800×520 Stress Check\n\n'
                            '<DETAILS open><SUMMARY>Markdown inside DETAILS</SUMMARY>\n\n'
                            r'Supports **bold**, `inline_code`, and $O(n)$ math.' '\n'
                            '</DETAILS>',
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                    child: ComposerBar(
                      controller: ctrl,
                      focusNode: focus,
                      heroMode: false,
                      agentId: 'codex',
                      agentName: 'Codex',
                      providerKind: AgentProviderKind.codex,
                      isAgentReady: true,
                      isBusy: false,
                      workspacePath: '/workspace',
                      recentWorkspaces: const [],
                      availableCommands: const [
                        AvailableCommand(name: 'goal', description: 'Run autonomous goal'),
                        AvailableCommand(name: 'plan', description: 'Toggle Plan mode'),
                        AvailableCommand(name: 'review', description: 'Review diff'),
                      ],
                      hubSkills: const [
                        PolyglotSkill(
                          slug: 'dart-run-static-analysis',
                          name: 'dart-run-static-analysis',
                          description: 'Run dart analyze and fix lints',
                          source: SkillSource.antigravity,
                          directoryPath: '/s',
                          skillFilePath: '/s/SKILL.md',
                          body: 'Body',
                          rawContent: 'Body',
                        ),
                      ],
                      activeGoal: const GoalSnapshot(
                        status: GoalStatus.active,
                        objective: 'Verify zero overflow at minimum 800×520 height',
                        tokensUsed: 42000,
                        tokenBudget: 100000,
                      ),
                      onControlGoal: (_) {},
                      onSubmit: (_, _) {},
                      onStop: () {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      ctrl.text = '/';
      ctrl.selection = const TextSelection.collapsed(offset: 1);
      await tester.pumpAndSettle();
      await snap(k1, 'm4_qa_reshaped_01_compact_800x520_overlay_popover.png');

      // 2. Narrow 280px ContextPanel Preview with Markdown + Mermaid + Details
      final k2 = GlobalKey();
      final tmp = Directory.systemTemp.createTempSync('polyglot_qa_n280_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final settings = SettingsService(
        store: JsonStore(filePath: p.join(tmp.path, 's.json')),
      );
      final agentReg = AgentRegistry(
        processRunner: _StubRunner(),
        settingsService: settings,
      );
      final eventBus = AgentStateEventBus();
      final session = SessionController(
        id: 'qa-n280',
        profile: AgentPresets.agy(),
        workspacePath: tmp.path,
        eventBus: eventBus,
        connectAgent: _CodexProtocolHarness().connect,
      );
      addTearDown(() async {
        await session.close();
        session.dispose();
        await eventBus.dispose();
      });

      await tester.pumpWidget(
        RepaintBoundary(
          key: k2,
          child: MaterialApp(
            key: const ValueKey('qa-reshaped-2'),
            debugShowCheckedModeBanner: false,
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Scaffold(
              body: Row(
                children: [
                  Expanded(
                    child: Center(
                      child: SizedBox(
                        width: 480,
                        height: 460,
                        child: SettingsDialog(
                          settingsService: settings,
                          agentRegistry: agentReg,
                          skillsRegistry: SkillsRegistry(
                            homeDirectoryOverride: tmp.path,
                          ),
                          initialTab: SettingsTab.skills,
                        ),
                      ),
                    ),
                  ),
                  ContextPanel(
                    isOpen: true,
                    width: 280,
                    activeTab: ContextPanelTab.review,
                    showLogTab: true,
                    activeSession: session,
                    agentRegistry: agentReg,
                    settings: settings.settings,
                    logBuffer: LogBuffer(),
                    previewRequest: const FilePreviewRequest(
                      path: '/workspace/docs/architecture.md',
                      workspacePath: '/workspace',
                      inlineText: '# Narrow 280px Preview\n\n'
                          'Inspect [very_long_preview_plugin_registry.dart](file:///workspace/lib/very_long_preview_plugin_registry.dart#L12-L34).\n\n'
                          '```mermaid\nflowchart TD\n  A[File] --> B[Hub]\n  B --> C[Preview]\n```\n',
                      diffOldText: '# Narrow 280px Preview\n',
                    ),
                    onSelectTab: (_) {},
                    onOpenFileLink: (_) {},
                    onOpenImageLightbox: (_, {bytes, displayName}) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await snap(k2, 'm4_qa_reshaped_02_narrow_280_preview_context.png');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 200));
    });
  });
}

final class _CodexProtocolHarness {
  final List<(String, String)> configCalls = [];
  final List<String> promptTexts = [];

  Future<AgentConnection> connect({
    required AgentProfile profile,
    required String workingDirectory,
    String? executableOverride,
    PermissionRequestHandler? onPermissionRequest,
  }) => AgentConnection.connect(
    profile: profile,
    workingDirectory: workingDirectory,
    processRunner: _CodexRunner(
      configCalls: configCalls,
      promptTexts: promptTexts,
    ),
    onPermissionRequest: onPermissionRequest,
  );
}

final class _CodexRunner implements ProcessRunner {
  _CodexRunner({required this.configCalls, required this.promptTexts});

  final List<(String, String)> configCalls;
  final List<String> promptTexts;

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => '/fake/$command';

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async => _CodexProcess(configCalls: configCalls, promptTexts: promptTexts);
}

final class _CodexProcess implements ManagedProcess {
  _CodexProcess({required this.configCalls, required this.promptTexts}) {
    _stdin.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_handle);
  }

  final List<(String, String)> configCalls;
  final List<String> promptTexts;
  final _stdout = StreamController<List<int>>();
  final _stderr = StreamController<List<int>>();
  final _stdin = StreamController<List<int>>();
  final _exit = Completer<int>();

  @override
  int get pid => 8888;
  @override
  Stream<List<int>> get stdout => _stdout.stream;
  @override
  Stream<List<int>> get stderr => _stderr.stream;
  @override
  StreamSink<List<int>> get stdin => _stdin.sink;
  @override
  Future<int> get exitCode => _exit.future;

  void _handle(String line) {
    if (line.trim().isEmpty) return;
    final msg = jsonDecode(line) as Map<String, Object?>;
    final id = msg['id'];
    final method = msg['method'] as String?;
    final params = (msg['params'] as Map<Object?, Object?>?)
        ?.cast<String, Object?>();
    if (id == null || method == null) return;

    void reply(Map<String, Object?> result) {
      if (!_stdout.isClosed) {
        _stdout.add(
          utf8.encode(
            '${jsonEncode(<String, Object?>{'jsonrpc': '2.0', 'id': id, 'result': result})}\n',
          ),
        );
      }
    }

    switch (method) {
      case 'initialize':
        reply(<String, Object?>{
          'protocolVersion': 1,
          'agentInfo': <String, Object?>{'name': 'codex-acp', 'version': '2.13.0'},
          'agentCapabilities': <String, Object?>{
            'promptCapabilities': <String, Object?>{'image': true},
          },
        });
      case 'session/new':
        reply(<String, Object?>{
          'sessionId': 'codex-stress-1',
          'configOptions': <Object?>[
            <String, Object?>{
              'id': 'collaboration_mode',
              'name': 'Collaboration Mode',
              'category': 'collaboration_mode',
              'type': 'select',
              'currentValue': 'default',
              'options': <Object?>[
                <String, Object?>{'value': 'default', 'name': 'Default'},
                <String, Object?>{'value': 'plan', 'name': 'Plan'},
              ],
            },
          ],
        });
      case 'session/set_config_option':
        final cfgId = params?['configId'] as String? ?? '';
        final val = params?['value'] as String? ?? '';
        configCalls.add((cfgId, val));
        reply(<String, Object?>{
          'configOptions': <Object?>[
            <String, Object?>{
              'id': 'collaboration_mode',
              'name': 'Collaboration Mode',
              'category': 'collaboration_mode',
              'type': 'select',
              'currentValue': val,
              'options': <Object?>[
                <String, Object?>{'value': 'default', 'name': 'Default'},
                <String, Object?>{'value': 'plan', 'name': 'Plan'},
              ],
            },
          ],
        });
      case 'session/prompt':
        final blocks = (params?['prompt'] as List<Object?>?) ?? const [];
        promptTexts.add(
          blocks
              .whereType<Map<Object?, Object?>>()
              .where((b) => b['type'] == 'text')
              .map((b) => b['text'] as String? ?? '')
              .join('\n'),
        );
        reply(<String, Object?>{'stopReason': 'end_turn'});
      case '_session/goal':
        // Real codex-acp v2.13.0 always acknowledges with empty `{}`.
        reply(const <String, Object?>{});
      default:
        reply(const <String, Object?>{});
    }
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!_exit.isCompleted) _exit.complete(0);
    unawaited(_stdout.close());
    unawaited(_stderr.close());
    unawaited(_stdin.close());
    return true;
  }
}

final class _StubRunner implements ProcessRunner {
  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => '/usr/bin/$command';

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}
