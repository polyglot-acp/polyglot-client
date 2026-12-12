import 'dart:io';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/cdp_browser_bridge.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/built_in_browser_service.dart';
import 'package:polyglot/services/web_chip_actions.dart';
import 'package:polyglot/services/web_chip_live_service.dart';
import 'package:polyglot/services/web_chip_yaml_plugin.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/design/web_chip_brand_icons.dart';
import 'package:polyglot/ui/design/web_chip_presets.dart';
import 'package:polyglot/ui/design/web_chip_site_theme.dart';
import 'package:polyglot/ui/features/settings/settings_primitives.dart';
import 'package:polyglot/ui/features/settings/web_chips_settings_tab.dart';
import 'package:polyglot/ui/features/transcript/markdown_view.dart';
import 'package:polyglot/ui/features/transcript/web_chip_interactive_card.dart';

void main() {
  tearDown(() {
    // Keep shared registries clean across tests.
    WebChipPresetRegistry.shared.syncYamlPlugins(const <WebChipYamlPlugin>[]);
    WebChipSiteThemeRegistry.shared.syncYamlPlugins(
      const <WebChipYamlPlugin>[],
    );
    syncYamlPluginsToActionsRegistry(
      WebChipSiteActionsRegistry.shared,
      const <WebChipYamlPlugin>[],
    );
  });

  group('WebChipYamlParser', () {
    test('parses pure colors, gradients, bounding, light/dark, and buttons', () {
      const yaml = '''
id: acme-docs
name: Acme Docs Theme
description: Styled docs links with custom actions
author: dev-team
version: 1.2.0
enabled: true
priority: 97
extends: none

match:
  domains:
    - docs.acme.io
    - "*.acme.dev"
  pathPrefix: /guides
  pathRegex: "^/guides/([^/]+)/([^/]+)"

chip:
  siteName: Acme Docs
  badge: GUIDE
  labelTemplate: "{site} · {g1}/{g2}"
  style: gradient
  gradient:
    colors: ["#F97316", "#EC4899", "#8B5CF6"]
    angle: 135
  textColor: "#FFFFFF"
  borderColor: "rgba(255, 255, 255, 0.5)"
  borderWidth: 1.5
  borderRadius: 999
  paddingX: 10
  paddingY: 3.5
  maxWidth: 360
  fontSize: 12
  fontWeight: semibold
  mono: false
  showArrow: true
  light:
    textColor: "#111827"
  dark:
    textColor: "#F8FAFC"

card:
  borderRadius: 16
  borderWidth: 2
  paddingX: 18
  paddingY: 14
  headerGradient:
    from: "#0EA5E9"
    to: "#6366F1"
    angle: 120
  accentShape: leftRail
  accentColors: ["#0EA5E9", "#6366F1"]
  accentThickness: 4
  serifTitle: true
  buttonStyle: outlined
  buttonRadius: 12
  buttonBorderWidth: 1.5
  buttonPaddingX: 12
  buttonPaddingY: 6
  openButtonLabel: Launch Docs
  openButtonIcon: docs

replaceBuiltInButtons: true
buttons:
  - id: explain_guide
    label: "Explain {g1}"
    tooltip: "Summarize {url}"
    icon: sparkle
    action: askAgent
    prompt: "Explain guide {g1}/{g2} from {url}"
    style: gradient
    gradient: sunset
    textColor: "#FFFFFF"
    borderRadius: 999
  - id: open_api
    label: API Ref
    icon: code
    action: openUrl
    url: "{origin}/api/{g1}"
    background: cobalt
  - id: copy_md
    label: Copy Ref
    icon: copy
    action: copyText
    text: "[{site}: {g2}]({url})"
''';

      final plugin = WebChipYamlParser.parse(yaml);
      expect(plugin.isValid, isTrue, reason: plugin.parseError);
      expect(plugin.isActive, isTrue);
      expect(plugin.id, 'acme-docs');
      expect(plugin.registryId, 'yaml:acme-docs');
      expect(plugin.priority, 97);
      expect(plugin.extendsPreset, 'none');
      expect(plugin.match.domains, ['docs.acme.io', '*.acme.dev']);

      // Chip bounding & gradient
      expect(plugin.chip.backgroundStyle, WebChipColorStyle.gradient);
      expect(plugin.chip.gradient?.colorArgbs, [0xFFF97316, 0xFFEC4899, 0xFF8B5CF6]);
      expect(plugin.chip.gradient?.angleDeg, 135);
      expect(plugin.chip.borderWidth, 1.5);
      expect(plugin.chip.borderRadius, 999);
      expect(plugin.chip.paddingX, 10);
      expect(plugin.chip.paddingY, 3.5);
      expect(plugin.chip.maxWidth, 360);
      expect(plugin.chip.fontSize, 12);
      expect(plugin.chip.fontWeight, WebChipYamlFontWeight.semibold);
      expect(plugin.chip.mono, isFalse);
      expect(
        plugin.chip.resolvedForBrightness(isDark: false).textArgb,
        0xFF111827,
      );
      expect(
        plugin.chip.resolvedForBrightness(isDark: true).textArgb,
        0xFFF8FAFC,
      );

      // Card bounding & button defaults
      expect(plugin.card.borderRadius, 16);
      expect(plugin.card.borderWidth, 2);
      expect(plugin.card.paddingX, 18);
      expect(plugin.card.paddingY, 14);
      expect(plugin.card.accentShape, WebChipYamlAccentShape.leftRail);
      expect(plugin.card.accentThickness, 4);
      expect(plugin.card.buttonStyle, WebChipButtonVisualStyle.outlined);
      expect(plugin.card.buttonRadius, 12);
      expect(plugin.card.buttonBorderWidth, 1.5);
      expect(plugin.card.openButtonLabel, 'Launch Docs');
      expect(plugin.card.openButtonIcon, WebChipActionIcon.docs);

      // Matching & button template instantiation
      final uri = Uri.parse('https://team.acme.dev/guides/auth/oauth-flow');
      final matched = plugin.match.matchUri(uri);
      expect(matched, isNotNull);
      expect(plugin.replaceBuiltInButtons, isTrue);
      expect(plugin.buttons, hasLength(3));

      final btn0 = plugin.buttons[0].instantiate(
        uri,
        siteName: plugin.chip.siteName,
        pathMatch: matched!.pathMatch,
      );
      expect(btn0.label, 'Explain auth');
      expect(btn0.kind, WebChipActionKind.askAgent);
      expect(
        btn0.payload,
        'Explain guide auth/oauth-flow from https://team.acme.dev/guides/auth/oauth-flow',
      );
      expect(btn0.gradientArgbs, [0xFFF97316, 0xFFEC4899, 0xFF8B5CF6]);
      expect(btn0.borderRadius, 999);

      final btn1 = plugin.buttons[1].instantiate(
        uri,
        siteName: plugin.chip.siteName,
        pathMatch: matched.pathMatch,
      );
      expect(btn1.kind, WebChipActionKind.openUrl);
      expect(btn1.payload, 'https://team.acme.dev/api/auth');
      expect(btn1.backgroundArgb, 0xFF2563EB);
    });

    test('reports clear parse errors without throwing on invalid YAML or regex', () {
      final badSyntax = WebChipYamlParser.parse('name: [unterminated');
      expect(badSyntax.isValid, isFalse);
      expect(badSyntax.parseError, contains('YAML syntax error'));

      final badRegex = WebChipYamlParser.parse('''
name: Bad Regex
match:
  domains: [example.com]
  pathRegex: "[unclosed"
''');
      expect(badRegex.isValid, isFalse);
      expect(badRegex.parseError, contains('Invalid match.pathRegex'));

      final missingMatch = WebChipYamlParser.parse('''
name: Missing Domains
chip:
  color: "#2563EB"
''');
      expect(missingMatch.isValid, isFalse);
      expect(missingMatch.parseError, contains('Missing target website matcher'));
    });

    test('all built-in starter presets and blank template parse cleanly', () {
      final blank = WebChipYamlParser.parse(WebChipYamlPresets.blankTemplateYaml);
      expect(blank.isValid, isTrue, reason: blank.parseError);

      for (final preset in WebChipYamlPresets.starterPresets) {
        final parsed = WebChipYamlParser.parse(
          preset.yaml,
          filePath: preset.fileName,
        );
        expect(parsed.isValid, isTrue, reason: '${preset.id}: ${parsed.parseError}');
        expect(parsed.isActive, isTrue);
        expect(parsed.id, preset.id);
      }
    });

    test('rewriteEnabledFlag preserves user comments and formatting', () {
      const src = '''
# My custom theme
id: demo
name: Demo
enabled: true # keep comment
match:
  domains: [example.com]
''';
      final disabled = WebChipYamlParser.rewriteEnabledFlag(src, false);
      expect(disabled, contains('# My custom theme'));
      expect(disabled, contains('enabled: false'));
      expect(WebChipYamlParser.parse(disabled).enabled, isFalse);

      final reenabled = WebChipYamlParser.rewriteEnabledFlag(disabled, true);
      expect(WebChipYamlParser.parse(reenabled).enabled, isTrue);
    });
  });

  group('WebChipYamlPluginManager hot-swap lifecycle', () {
    late Directory tmpDir;
    late WebChipYamlPluginManager manager;
    late WebChipPresetRegistry presetRegistry;
    late WebChipSiteThemeRegistry themeRegistry;
    late WebChipSiteActionsRegistry actionsRegistry;

    void syncAll() {
      presetRegistry.syncYamlPlugins(manager.plugins);
      themeRegistry.syncYamlPlugins(manager.plugins);
      syncYamlPluginsToActionsRegistry(actionsRegistry, manager.plugins);
    }

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('polyglot_yaml_chips_');
      manager = WebChipYamlPluginManager(pluginsDirPath: tmpDir.path);
      presetRegistry = WebChipPresetRegistry();
      themeRegistry = WebChipSiteThemeRegistry();
      actionsRegistry = WebChipSiteActionsRegistry();
      manager.addListener(syncAll);
    });

    tearDown(() {
      manager.removeListener(syncAll);
      manager.dispose();
      presetRegistry.dispose();
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test(
      'hot-loads, inherits built-in GitHub labels, hot-unloads, edits, imports, and deletes without restart',
      () async {
        final prUri = Uri.parse('https://github.com/eicc27/polyglot/pull/42');
        final colors = buildPolyglotTheme(
          brightness: Brightness.dark,
          accentId: 'blue',
        ).extension<PolyglotColors>()!;

        // Baseline: built-in GitHub preset
        final baselineDesc = presetRegistry.resolve(prUri);
        expect(baselineDesc?.pluginId, 'github');
        expect(baselineDesc?.label, 'eicc27/polyglot#42');
        expect(baselineDesc?.inlineStyle, isNull);
        final rev0 = presetRegistry.revision;

        // 1. Hot-install starter preset
        final sunsetPreset = WebChipYamlPresets.starterPresets.first;
        await manager.installStarterPreset(sunsetPreset);

        expect(presetRegistry.revision, greaterThan(rev0));
        final styledDesc = presetRegistry.resolve(prUri);
        expect(styledDesc?.pluginId, 'yaml:github-sunset-gradient');
        // Keeps smart built-in GitHub PR formatting & badge automatically!
        expect(styledDesc?.label, 'eicc27/polyglot#42');
        expect(styledDesc?.kindBadge, 'PR');
        expect(styledDesc?.brandIconId, 'github');
        expect(styledDesc?.inlineStyle?.backgroundStyle, WebChipColorStyle.gradient);
        expect(styledDesc?.inlineStyle?.borderRadius, 999);

        // Card theme & custom action buttons also hot-swapped!
        final styledCard = themeRegistry.resolve(
          uri: prUri,
          isDark: true,
          appColors: colors,
          pluginId: styledDesc?.basePresetId ?? styledDesc?.pluginId,
        );
        expect(styledCard.id, 'yaml:github-sunset-gradient');
        expect(styledCard.headerGradient, isNotNull);
        expect(styledCard.borderRadius, 14);
        expect(styledCard.buttonRadius, 999);

        final styledActions = actionsRegistry.resolve(
          prUri,
          presetId: styledDesc?.basePresetId,
        );
        expect(styledActions.first.id, 'review_with_agent');
        expect(styledActions.first.label, 'Review PR');
        // Built-in GitHub PR actions merged after the custom YAML button!
        expect(styledActions.any((a) => a.label == 'Files'), isTrue);

        // 2. Hot-unload (disable) immediately reverts back to built-in GitHub!
        final rev1 = presetRegistry.revision;
        await manager.setPluginEnabled('github-sunset-gradient', false);
        expect(presetRegistry.revision, greaterThan(rev1));
        expect(presetRegistry.resolve(prUri)?.pluginId, 'github');
        expect(presetRegistry.resolve(prUri)?.inlineStyle, isNull);
        expect(
          themeRegistry
              .resolve(uri: prUri, isDark: true, appColors: colors)
              .id,
          'github',
        );
        expect(
          actionsRegistry.resolve(prUri).any((a) => a.id == 'review_with_agent'),
          isFalse,
        );

        // 3. Hot-edit YAML directly and verify immediate reload
        await manager.savePluginYaml(
          fileName: sunsetPreset.fileName,
          yamlSource: '''
id: github-sunset-gradient
name: GitHub Pure Emerald
enabled: true
match:
  domains: [github.com]
chip:
  style: pure
  color: "#10B981"
  borderRadius: 4
card:
  hideOpenButton: true
replaceBuiltInButtons: true
buttons:
  - id: only_copy
    label: Copy PR URL
    action: copyText
    text: "{url}"
''',
        );
        final editedDesc = presetRegistry.resolve(prUri);
        expect(editedDesc?.inlineStyle?.backgroundStyle, WebChipColorStyle.pure);
        expect(editedDesc?.inlineStyle?.colorArgb, 0xFF10B981);
        expect(editedDesc?.inlineStyle?.borderRadius, 4);

        final editedCard = themeRegistry.resolve(
          uri: prUri,
          isDark: true,
          appColors: colors,
        );
        expect(editedCard.hideOpenButton, isTrue);

        final replacedActions = actionsRegistry.resolve(prUri);
        expect(replacedActions, hasLength(1));
        expect(replacedActions.single.label, 'Copy PR URL');

        // 4. Import from external file
        final externalFile = File(p.join(tmpDir.path, '..', 'imported_linear.yaml'));
        externalFile.writeAsStringSync('''
id: linear-pure
name: Linear Pure
enabled: true
match:
  domains: [linear.app]
chip:
  style: pure
  color: "#6366F1"
''');
        try {
          final imported = await manager.importFromFile(externalFile.path);
          expect(imported?.id, 'linear-pure');
          expect(
            presetRegistry
                .resolve(Uri.parse('https://linear.app/team/issue/ENG-1'))
                ?.pluginId,
            'yaml:linear-pure',
          );
        } finally {
          if (externalFile.existsSync()) externalFile.deleteSync();
        }

        // 5. Delete plugin removes file & unregisters
        await manager.deletePlugin('github-sunset-gradient');
        expect(
          File(p.join(tmpDir.path, sunsetPreset.fileName)).existsSync(),
          isFalse,
        );
        expect(presetRegistry.resolve(prUri)?.pluginId, 'github');
      },
    );
  });

  group('YAML Web Chip UI & Settings integration', () {
    testWidgets(
      'PolyglotMarkdownView renders YAML gradient chip and hot-reverts on unload',
      (tester) async {
        final registry = WebChipPresetRegistry();
        addTearDown(registry.dispose);

        final yamlPlugin = WebChipYamlParser.parse(
          WebChipYamlPresets.starterPresets.first.yaml,
        );
        registry.syncYamlPlugins(<WebChipYamlPlugin>[yamlPlugin]);

        await tester.pumpWidget(
          WebChipRegistryScope(
            registry: registry,
            child: MaterialApp(
              theme: buildPolyglotTheme(brightness: Brightness.dark, accentId: 'blue'),
              home: const Scaffold(
                body: PolyglotMarkdownView(
                  data: 'Check https://github.com/eicc27/polyglot/pull/42',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('eicc27/polyglot#42'), findsOneWidget);
        // Verify gradient decoration is painted on the inline chip
        final gradientBoxes = tester
            .widgetList<DecoratedBox>(find.byType(DecoratedBox))
            .where((box) {
              final dec = box.decoration;
              return dec is BoxDecoration && dec.gradient is LinearGradient;
            })
            .toList();
        expect(gradientBoxes, isNotEmpty);

        // Hot-unload YAML plugin -> gradient disappears immediately on rebuild!
        registry.syncYamlPlugins(const <WebChipYamlPlugin>[]);
        await tester.pumpAndSettle();

        final gradientBoxesAfter = tester
            .widgetList<DecoratedBox>(find.byType(DecoratedBox))
            .where((box) {
              final dec = box.decoration;
              return dec is BoxDecoration && dec.gradient is LinearGradient;
            })
            .toList();
        expect(gradientBoxesAfter, isEmpty);
      },
    );

    testWidgets(
      'WebChipInteractiveCard renders custom YAML card header, Open label, and executes custom Ask Agent button',
      (tester) async {
        final tmpDir = Directory.systemTemp.createTempSync('polyglot_card_yaml_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
        );
        await settingsService.setWebChipLiveFetchEnabled(false);
        final browserService = BuiltInBrowserService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmpDir.path),
        );
        final liveService = WebChipLiveService(
          browserService: browserService,
          settingsService: settingsService,
        );
        final registry = WebChipPresetRegistry();
        addTearDown(() {
          registry.dispose();
          liveService.dispose();
          browserService.dispose();
          settingsService.dispose();
        });

        final plugin = WebChipYamlParser.parse('''
id: custom-card-test
name: Custom Card Test
enabled: true
match:
  domains: [github.com]
card:
  borderRadius: 16
  borderWidth: 2
  headerGradient:
    colors: ["#F97316", "#EC4899"]
    angle: 90
  openButtonLabel: Launch PR
replaceBuiltInButtons: false
buttons:
  - id: ask_security
    label: Security Check
    icon: bolt
    action: askAgent
    prompt: "Audit security for {url}"
    style: gradient
    gradient: ["#2563EB", "#7C3AED"]
    borderRadius: 999
''');
        registry.syncYamlPlugins(<WebChipYamlPlugin>[plugin]);
        WebChipSiteThemeRegistry.shared.syncYamlPlugins(<WebChipYamlPlugin>[plugin]);
        syncYamlPluginsToActionsRegistry(
          WebChipSiteActionsRegistry.shared,
          <WebChipYamlPlugin>[plugin],
        );

        String? insertedPrompt;
        const url = 'https://github.com/eicc27/polyglot/pull/42';
        await tester.pumpWidget(
          WebChipRegistryScope(
            registry: registry,
            child: MaterialApp(
              theme: buildPolyglotTheme(brightness: Brightness.dark, accentId: 'blue'),
              home: Scaffold(
                body: WebChipInteractiveCard(
                  url: url,
                  descriptor: registry.resolve(Uri.parse(url)),
                  liveService: liveService,
                  browserService: browserService,
                  settingsService: settingsService,
                  onInsertIntoComposer: (prompt) => insertedPrompt = prompt,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Launch PR'), findsOneWidget);
        expect(find.text('Security Check'), findsOneWidget);

        await tester.tap(find.text('Security Check'));
        await tester.pumpAndSettle();
        expect(insertedPrompt, 'Audit security for $url');
      },
    );

    testWidgets(
      'WebChipsSettingsTab loads starter presets, hot-toggles plugins, and saves custom YAML',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tmpDir = Directory.systemTemp.createTempSync('polyglot_settings_yaml_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
        );
        final registry = WebChipPresetRegistry();
        final manager = WebChipYamlPluginManager(
          pluginsDirPath: p.join(tmpDir.path, 'web_chip_plugins'),
        );
        void syncAll() {
          registry.syncYamlPlugins(manager.plugins);
          WebChipSiteThemeRegistry.shared.syncYamlPlugins(manager.plugins);
          syncYamlPluginsToActionsRegistry(
            WebChipSiteActionsRegistry.shared,
            manager.plugins,
          );
        }

        manager.addListener(syncAll);
        addTearDown(() {
          manager.removeListener(syncAll);
          manager.dispose();
          registry.dispose();
          settingsService.dispose();
        });

        await tester.pumpWidget(
          WebChipRegistryScope(
            registry: registry,
            child: MaterialApp(
              theme: buildPolyglotTheme(brightness: Brightness.dark, accentId: 'blue'),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: ListenableBuilder(
                    listenable: Listenable.merge([settingsService, manager, registry]),
                    builder: (_, _) => WebChipsSettingsTab(
                      settingsService: settingsService,
                      registry: registry,
                      yamlPluginManager: manager,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        Future<void> pumpUntil(bool Function() condition) async {
          for (var i = 0; i < 40; i++) {
            if (condition()) break;
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 25)),
            );
            await tester.pump();
          }
          await tester.pumpAndSettle();
        }

        // 1. Click starter preset "GitHub Sunset"
        final sunsetChip = find.text('GitHub Sunset');
        expect(sunsetChip, findsOneWidget);
        await tester.ensureVisible(sunsetChip);
        await tester.tap(sunsetChip);
        await pumpUntil(() => manager.plugins.isNotEmpty);

        expect(find.text('GitHub Sunset Gradient'), findsOneWidget);
        expect(find.text('1 BUTTON'), findsOneWidget);
        expect(
          find.text('PLUGIN: YAML:GITHUB-SUNSET-GRADIENT'),
          findsOneWidget,
        );
        // Custom YAML button rendered in Live Card Preview!
        expect(find.text('Review PR'), findsOneWidget);

        // 2. Toggle plugin OFF (hot unload) -> reverts immediately to built-in GITHUB
        final pluginRowToggle = find.descendant(
          of: find.ancestor(
            of: find.text('GitHub Sunset Gradient'),
            matching: find.byType(Row),
          ).last,
          matching: find.byType(SettingsToggleSwitch),
        );
        await tester.ensureVisible(pluginRowToggle);
        await tester.tap(pluginRowToggle);
        await pumpUntil(
          () => manager.byId('github-sunset-gradient')?.enabled == false,
        );

        expect(
          tester.widget<SettingsToggleSwitch>(pluginRowToggle).value,
          isFalse,
        );
        expect(find.text('PLUGIN: GITHUB'), findsOneWidget);

        // 3. Create a brand new custom YAML plugin via the built-in editor
        final newYamlBtn = find.text('New YAML');
        await tester.ensureVisible(newYamlBtn);
        await tester.tap(newYamlBtn);
        await tester.pumpAndSettle();

        final editorFinder = find.byKey(
          const ValueKey<String>('yaml-plugin-source-editor'),
        );
        expect(editorFinder, findsOneWidget);
        await tester.ensureVisible(editorFinder);
        await tester.enterText(editorFinder, '''
id: docs-custom
name: Internal Wiki Pure
enabled: true
match:
  domains: [wiki.internal.dev]
chip:
  style: pure
  color: "#10B981"
  badge: WIKI
buttons:
  - id: ask_wiki
    label: Ask Wiki
    action: askAgent
    prompt: "Read {url}"
''');
        await tester.pumpAndSettle();
        expect(find.text('VALID YAML'), findsOneWidget);

        final saveBtn = find.text('Save & Hot-Load');
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await pumpUntil(() => manager.byId('docs-custom') != null);

        expect(find.text('Internal Wiki Pure'), findsOneWidget);
        expect(
          registry
              .resolve(Uri.parse('https://wiki.internal.dev/onboarding'))
              ?.pluginId,
          'yaml:docs-custom',
        );
      },
    );

    testWidgets(
      'WebChipsSettingsTab groups suite plugins into a collapsible card with batch toggle & delete',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tmpDir = Directory.systemTemp.createTempSync('polyglot_suite_ui_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
        );
        final registry = WebChipPresetRegistry();
        final manager = WebChipYamlPluginManager(
          pluginsDirPath: p.join(tmpDir.path, 'web_chip_plugins'),
        );
        void syncAll() {
          registry.syncYamlPlugins(manager.plugins);
          WebChipSiteThemeRegistry.shared.syncYamlPlugins(manager.plugins);
          syncYamlPluginsToActionsRegistry(
            WebChipSiteActionsRegistry.shared,
            manager.plugins,
          );
        }

        manager.addListener(syncAll);
        await tester.runAsync(() async {
          await manager.savePluginYaml(
            suiteDirName: 'aliyun',
            fileName: 'aliyun-sls.yaml',
            yamlSource: '''
id: aliyun-sls
name: Aliyun SLS
suite: aliyun
suiteName: Alibaba Cloud (Aliyun)
enabled: true
match:
  domains: [sls.console.aliyun.com]
chip:
  style: pure
  color: "#0284C7"
''',
          );
          await manager.savePluginYaml(
            suiteDirName: 'aliyun',
            fileName: 'aliyun-arms.yaml',
            yamlSource: '''
id: aliyun-arms
name: Aliyun ARMS
suite: aliyun
suiteName: Alibaba Cloud (Aliyun)
enabled: true
match:
  domains: [arms.console.aliyun.com]
chip:
  style: gradient
  gradient: ["#7C3AED", "#2563EB"]
''',
          );
        });
        addTearDown(() {
          manager.removeListener(syncAll);
          manager.dispose();
          registry.dispose();
          settingsService.dispose();
        });

        await tester.pumpWidget(
          WebChipRegistryScope(
            registry: registry,
            child: MaterialApp(
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'orbit',
              ),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: ListenableBuilder(
                    listenable: Listenable.merge([
                      settingsService,
                      manager,
                      registry,
                    ]),
                    builder: (_, _) => WebChipsSettingsTab(
                      settingsService: settingsService,
                      registry: registry,
                      yamlPluginManager: manager,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        Future<void> pumpUntil(bool Function() condition) async {
          for (var i = 0; i < 40; i++) {
            if (condition()) break;
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 25)),
            );
            await tester.pump();
          }
          await tester.pumpAndSettle();
        }

        // Suite renders collapsed by default (keeps UI compact at scale!)
        expect(find.text('Alibaba Cloud (Aliyun)'), findsOneWidget);
        expect(find.text('2/2 ACTIVE'), findsOneWidget);
        expect(find.text('Aliyun SLS'), findsNothing);

        // Batch toggle suite OFF in one click
        final suiteToggle = find.byKey(
          const ValueKey<String>('yaml-suite-toggle-aliyun'),
        );
        await tester.ensureVisible(suiteToggle);
        await tester.tap(suiteToggle);
        await pumpUntil(() => manager.activePlugins.isEmpty);
        expect(find.text('0/2 ACTIVE'), findsOneWidget);

        // Expand suite to inspect individual services
        await tester.tap(find.text('Alibaba Cloud (Aliyun)'));
        await tester.pumpAndSettle();
        expect(find.text('Aliyun SLS'), findsOneWidget);
        expect(find.text('Aliyun ARMS'), findsOneWidget);

        // Batch delete entire suite in one click
        final suiteDelete = find.byKey(
          const ValueKey<String>('yaml-suite-delete-aliyun'),
        );
        await tester.ensureVisible(suiteDelete);
        await tester.tap(suiteDelete);
        await pumpUntil(() => manager.plugins.isEmpty);
        expect(find.text('Alibaba Cloud (Aliyun)'), findsNothing);
      },
    );
  });

  group('Suite batching, SPA tokens, visual fixes & 500-plugin scaling', () {
    test(
      'expands SPA hash-route {fsegN}, {q:param}, and fragmentRegex accurately',
      () {
        final armsPlugin = WebChipYamlParser.parse('''
id: aliyun-arms
name: Aliyun ARMS
suite: aliyun
suiteName: Alibaba Cloud (Aliyun)
match:
  domains: [arms.console.aliyun.com]
  fragmentRegex: "^/tracing/app/([^/?]+)"
chip:
  siteName: ARMS
  badge: APM
  labelTemplate: "ARMS · {g1} · {q:region}"
buttons:
  - id: traces
    label: Traces
    action: openUrl
    url: "{origin}/#/tracing/app/{fseg3}/traces?region={q:region}"
''');
        expect(armsPlugin.isValid, isTrue, reason: armsPlugin.parseError);
        expect(armsPlugin.suiteId, 'aliyun');
        expect(armsPlugin.suiteName, 'Alibaba Cloud (Aliyun)');

        final uri = Uri.parse(
          'https://arms.console.aliyun.com/#/tracing/app/orders-svc/overview?region=cn-hangzhou',
        );
        final matched = armsPlugin.match.matchUri(uri);
        expect(matched, isNotNull);
        final label = WebChipYamlPlugin.expandTemplate(
          armsPlugin.chip.labelTemplate!,
          uri,
          fragmentMatch: matched!.fragmentMatch,
        );
        expect(label, 'ARMS · orders-svc · cn-hangzhou');

        final btn = armsPlugin.buttons.single.instantiate(
          uri,
          fragmentMatch: matched.fragmentMatch,
        );
        expect(
          btn.payload,
          'https://arms.console.aliyun.com/#/tracing/app/orders-svc/traces?region=cn-hangzhou',
        );
      },
    );

    test(
      'batch directory import, single-notify suite toggle, and incremental stat cache',
      () async {
        final root = Directory.systemTemp.createTempSync('polyglot_batch_');
        final srcSuite = Directory(p.join(root.path, 'src', 'aliyun'))
          ..createSync(recursive: true);
        final pluginsDir = p.join(root.path, 'web_chip_plugins');
        addTearDown(() {
          if (root.existsSync()) root.deleteSync(recursive: true);
        });

        for (var i = 0; i < 6; i++) {
          File(p.join(srcSuite.path, 'svc-$i.yaml')).writeAsStringSync('''
id: aliyun-svc-$i
name: Aliyun Service $i
suite: aliyun
suiteName: Alibaba Cloud (Aliyun)
enabled: true
match:
  domains: [svc$i.console.aliyun.com]
chip:
  style: pure
  color: "#FF6A00"
''');
        }

        final manager = WebChipYamlPluginManager(pluginsDirPath: pluginsDir);
        addTearDown(manager.dispose);
        var notifyCount = 0;
        manager.addListener(() => notifyCount++);

        // 1. Batch import folder triggers ONE notification
        final imported = await manager.importDirectory(srcSuite.path);
        expect(imported, hasLength(6));
        expect(manager.suites, hasLength(1));
        expect(manager.suites.single.id, 'aliyun');
        expect(manager.suites.single.activeCount, 6);
        expect(notifyCount, 1);

        // 2. Re-running loadAll with unchanged files hits 100% stat cache & emits 0 notifications
        await manager.loadAll();
        expect(manager.lastParsedFileCount, 0);
        expect(manager.lastCacheHitCount, 6);
        expect(notifyCount, 1);

        // 3. Batch disable entire suite in ONE notification
        await manager.setSuiteEnabled('aliyun', false);
        expect(manager.activePlugins, isEmpty);
        expect(manager.suites.single.activeCount, 0);
        expect(notifyCount, 2);

        // 4. Editing 1 plugin preserves its `aliyun/` subfolder and hits stat cache for the other 5!
        final svc0 = manager.byId('aliyun-svc-0')!;
        expect(p.basename(p.dirname(svc0.filePath!)), 'aliyun');
        await manager.savePluginYaml(
          fileName: svc0.fileName,
          previousFilePath: svc0.filePath,
          yamlSource: WebChipYamlParser.rewriteEnabledFlag(svc0.rawYaml, true),
        );
        expect(manager.lastParsedFileCount, 1);
        expect(manager.lastCacheHitCount, 5);
        expect(manager.activePlugins, hasLength(1));
        expect(
          p.basename(p.dirname(manager.byId('aliyun-svc-0')!.filePath!)),
          'aliyun',
        );

        // 5. Batch delete entire suite removes all files & empty subfolder
        await manager.deleteSuite('aliyun');
        expect(manager.plugins, isEmpty);
        expect(Directory(p.join(pluginsDir, 'aliyun')).existsSync(), isFalse);
      },
    );

    test(
      'scales to 500 YAML plugins with O(1) host index and fixes gradient angle + header badge contrast',
      () {
        final presetRegistry = WebChipPresetRegistry();
        final themeRegistry = WebChipSiteThemeRegistry();
        final actionsRegistry = WebChipSiteActionsRegistry();
        addTearDown(presetRegistry.dispose);

        final plugins = <WebChipYamlPlugin>[
          for (var i = 0; i < 500; i++)
            WebChipYamlParser.parse('''
id: svc-$i
name: Service $i
suite: cloud-${i % 10}
enabled: true
priority: ${80 + (i % 20)}
match:
  domains: [svc-$i.internal.example.com]
chip:
  style: gradient
  gradient:
    colors: ["#EA580C", "#DB2777", "#7C3AED"]
    angle: 135
card:
  headerGradient:
    colors: ["#EA580C", "#DB2777", "#7C3AED"]
    angle: 135
  headerText: "#FFFFFF"
buttons:
  - id: open_$i
    label: Inspect $i
    action: openUrl
    url: "{url}/details"
'''),
        ];

        presetRegistry.syncYamlPlugins(plugins);
        themeRegistry.syncYamlPlugins(plugins);
        syncYamlPluginsToActionsRegistry(actionsRegistry, plugins);

        final colors = buildPolyglotTheme(
          brightness: Brightness.dark,
          accentId: 'orbit',
        ).extension<PolyglotColors>()!;

        // Measure 100 cold-miss lookups across 500 plugins
        final sw = Stopwatch()..start();
        for (var i = 0; i < 100; i++) {
          final idx = i * 5;
          final uri = Uri.parse('https://svc-$idx.internal.example.com/item/1');
          final desc = presetRegistry.resolve(uri);
          expect(desc?.pluginId, 'yaml:svc-$idx');
          final theme = themeRegistry.resolve(
            uri: uri,
            isDark: true,
            appColors: colors,
          );
          expect(theme.id, 'yaml:svc-$idx');
          // Explicit white headerText must inherit onto badgeFg (not dark text!)
          expect(theme.badgeFg, const Color(0xFFFFFFFF));
          // CSS 135deg gradient must run top-left (-x, -y) -> bottom-right (+x, +y)
          final grad = theme.headerGradient!;
          final begin = grad.begin as Alignment;
          final end = grad.end as Alignment;
          expect(begin.x, lessThan(0));
          expect(begin.y, lessThan(0));
          expect(end.x, greaterThan(0));
          expect(end.y, greaterThan(0));

          final actions = actionsRegistry.resolve(uri);
          expect(actions.first.id, 'open_$idx');
        }
        sw.stop();
        // 100 cold misses across 500 plugins (preset + card theme + actions)
        // should complete well under 250ms even on slow CI runners.
        expect(sw.elapsedMilliseconds, lessThan(250));
      },
    );
  });

  group('Custom SVG icons (chip.iconSvg, chip.iconFile & no star fallback)', () {
    test(
      'normalizes <path> snippets, strips XML prolog/DOCTYPE, and blocks scripts',
      () {
        final fromPath = WebChipYamlParser.parse('''
id: aliyun-test
name: Aliyun Test
match:
  domains: [console.aliyun.com]
chip:
  iconSvg: '<path d="M2 2h20v20H2z"/>'
  iconColor: "#FF6A00"
''');
        expect(fromPath.isValid, isTrue, reason: fromPath.parseError);
        expect(fromPath.chip.iconSvg, contains('<svg xmlns='));
        expect(fromPath.chip.iconSvg, contains('M2 2h20v20H2z'));

        final fromProlog = WebChipYamlParser.parse('''
id: aliyun-iconfont
name: Aliyun Iconfont
match:
  domains: [sls.console.aliyun.com]
chip:
  iconSvg: '<?xml version="1.0"?><!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd"><svg viewBox="0 0 1024 1024"><path d="M0 0h1024v1024H0z"/></svg>'
''');
        expect(fromProlog.isValid, isTrue, reason: fromProlog.parseError);
        expect(fromProlog.chip.iconSvg, startsWith('<svg viewBox="0 0 1024 1024"'));
        expect(fromProlog.chip.iconSvg, isNot(contains('<?xml')));

        final unsafe = WebChipYamlParser.parse('''
id: unsafe-svg
name: Unsafe SVG
match:
  domains: [evil.example.com]
chip:
  iconSvg: '<svg><script>alert(1)</script></svg>'
''');
        expect(unsafe.isValid, isFalse);
        expect(unsafe.parseError, contains('iconSvg'));
      },
    );

    test(
      'resolves relative chip.iconFile, blocks path traversal, copies SVGs on importDirectory, and cleans them on deleteSuite',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_svg_suite_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final externalSuiteDir = Directory(p.join(tmp.path, 'external', 'aliyun'));
        final iconsDir = Directory(p.join(externalSuiteDir.path, 'icons'));
        iconsDir.createSync(recursive: true);
        File(p.join(iconsDir.path, 'sls.svg')).writeAsStringSync(
          '<svg viewBox="0 0 24 24"><path d="M4 4h16v16H4z"/></svg>',
        );
        File(p.join(externalSuiteDir.path, 'aliyun-sls.yaml')).writeAsStringSync('''
id: aliyun-sls
name: Aliyun SLS
suite: aliyun
suiteName: Alibaba Cloud (Aliyun)
enabled: true
match:
  domains: [sls.console.aliyun.com]
chip:
  iconFile: icons/sls.svg
  iconColor: "#FF6A00"
''');

        // Path traversal must be rejected cleanly
        final escapePlugin = WebChipYamlParser.parse(
          '''
id: bad-escape
name: Bad Escape
match:
  domains: [example.com]
chip:
  iconFile: ../../outside.svg
''',
          filePath: p.join(externalSuiteDir.path, 'bad.yaml'),
        );
        expect(escapePlugin.isValid, isFalse);
        expect(escapePlugin.parseError, contains('cannot escape'));

        // Import suite folder -> copies icons/sls.svg and resolves customIconSvg
        final pluginsDir = p.join(tmp.path, 'installed');
        final manager = WebChipYamlPluginManager(pluginsDirPath: pluginsDir);
        addTearDown(manager.dispose);

        final imported = await manager.importDirectory(externalSuiteDir.path);
        expect(imported, hasLength(1));
        expect(imported.single.isValid, isTrue, reason: imported.single.parseError);
        expect(imported.single.chip.iconSvg, contains('M4 4h16v16H4z'));
        expect(
          File(p.join(pluginsDir, 'aliyun', 'icons', 'sls.svg')).existsSync(),
          isTrue,
        );

        // Standalone YAML plugin WITHOUT icon/iconSvg must NOT force the 'custom' star icon
        final noIconPlugin = WebChipYamlParser.parse('''
id: plain-site
name: Plain Site
match:
  domains: [plain.example.com]
''');
        final registry = WebChipPresetRegistry();
        addTearDown(registry.dispose);
        registry.syncYamlPlugins([imported.single, noIconPlugin]);

        final slsDesc = registry.resolve(
          Uri.parse('https://sls.console.aliyun.com/lognext/project/p1'),
        );
        expect(slsDesc?.brandIconId, isNull);
        expect(slsDesc?.customIconSvg, contains('M4 4h16v16H4z'));

        final plainDesc = registry.resolve(
          Uri.parse('https://plain.example.com/docs'),
        );
        expect(plainDesc?.brandIconId, isNull);
        expect(plainDesc?.customIconSvg, isNull);

        // deleteSuite cleans up copied icons/sls.svg and empty suite folder
        await manager.deleteSuite('aliyun');
        expect(Directory(p.join(pluginsDir, 'aliyun')).existsSync(), isFalse);
      },
    );

    testWidgets(
      'WebChipIcon renders customIconSvg across inline chip and interactive card with tint & preserveColors',
      (tester) async {
        const svgMarkup =
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path fill="#FF6A00" d="M3 4h18v16H3z"/></svg>';

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'orbit',
            ),
            home: const Scaffold(
              body: Row(
                children: [
                  WebChipIcon(
                    urlOrHost: 'https://sls.console.aliyun.com',
                    customIconSvg: svgMarkup,
                    overrideColor: Color(0xFFFF6A00),
                    size: 16,
                  ),
                  WebChipIcon(
                    urlOrHost: 'https://sls.console.aliyun.com',
                    customIconSvg: svgMarkup,
                    preserveCustomIconColors: true,
                    size: 16,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final svgs = tester.widgetList<SvgPicture>(find.byType(SvgPicture)).toList();
        expect(svgs, hasLength(2));
        expect(
          svgs[0].colorFilter,
          const ColorFilter.mode(Color(0xFFFF6A00), BlendMode.srcIn),
        );
        expect(svgs[1].colorFilter, isNull);
      },
    );

    testWidgets(
      'WebChipInteractiveCard wraps footer actions without clipping on narrow widths and refreshes when domain cookies update',
      (tester) async {
        final tmpDir = Directory.systemTemp.createTempSync('polyglot_card_wrap_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
        );
        await settingsService.setWebChipLiveFetchEnabled(true);

        var fetchCount = 0;
        final browserService = BuiltInBrowserService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmpDir.path),
          httpFetcher: (uri, headers) async {
            fetchCount += 1;
            final cookie = headers['Cookie'] ?? '';
            if (!cookie.contains('login_session=valid')) {
              return BrowserFetchResult(
                requestedUri: uri,
                finalUri: uri,
                statusCode: 0,
                body: '',
                usedAuthCookies: cookie.isNotEmpty,
                authSourceLabel: cookie.isNotEmpty ? 'Built-in Browser' : null,
                error: 'Could not reach host',
              );
            }
            return BrowserFetchResult(
              requestedUri: uri,
              finalUri: uri,
              statusCode: 200,
              body: '<title>RocketMQ Dashboard</title>',
              usedAuthCookies: true,
              authSourceLabel: 'Built-in Browser',
            );
          },
        );
        // Seed an anonymous tracking cookie before login.
        browserService.mergeCookies(const [
          BrowserSessionCookie(
            name: 'cna',
            value: 'anon',
            domain: '.aliyun.com',
            source: 'docked_browser',
          ),
        ]);

        final liveService = WebChipLiveService(
          browserService: browserService,
          settingsService: settingsService,
        );
        final registry = WebChipPresetRegistry();
        addTearDown(() {
          registry.dispose();
          liveService.dispose();
          browserService.dispose();
          settingsService.dispose();
        });

        final plugin = WebChipYamlParser.parse('''
id: aliyun-wrap-test
name: ApsaraMQ for RocketMQ 5.0
enabled: true
match:
  domains: [ons.console.aliyun.com]
card:
  openButtonLabel: Open RocketMQ
replaceBuiltInButtons: true
buttons:
  - id: b1
    label: Dashboard
    icon: checks
    action: openUrl
    url: "{origin}/dashboard"
  - id: b2
    label: Topics
    icon: pipelines
    action: openUrl
    url: "{origin}/topics"
  - id: b3
    label: Groups
    icon: branch
    action: openUrl
    url: "{origin}/groups"
  - id: b4
    label: Triage Lag / DLQ
    icon: sparkle
    action: askAgent
    prompt: "Triage {url}"
''');
        registry.syncYamlPlugins(<WebChipYamlPlugin>[plugin]);
        WebChipSiteThemeRegistry.shared.syncYamlPlugins(<WebChipYamlPlugin>[plugin]);
        syncYamlPluginsToActionsRegistry(
          WebChipSiteActionsRegistry.shared,
          <WebChipYamlPlugin>[plugin],
        );

        const url = 'https://ons.console.aliyun.com/cn-shanghai/instances/rmq-1';
        await tester.pumpWidget(
          WebChipRegistryScope(
            registry: registry,
            child: MaterialApp(
              theme: buildPolyglotTheme(brightness: Brightness.light, accentId: 'blue'),
              home: Scaffold(
                body: SizedBox(
                  width: 300,
                  child: WebChipInteractiveCard(
                    url: url,
                    descriptor: registry.resolve(Uri.parse(url)),
                    liveService: liveService,
                    browserService: browserService,
                    settingsService: settingsService,
                    onInsertIntoComposer: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Offline error must never display a contradictory authenticated state,
        //    and all 5 buttons must wrap inside the 300px card with zero clipping.
        expect(find.text('Offline'), findsOneWidget);
        expect(find.text('Signed in'), findsNothing);
        expect(fetchCount, 1);

        final cardRect = tester.getRect(
          find.byKey(const ValueKey<String>('web-chip-interactive-card')),
        );
        final openRect = tester.getRect(find.text('Open RocketMQ'));
        final lastBtnRect = tester.getRect(find.text('Triage Lag / DLQ'));
        expect(lastBtnRect.right, lessThanOrEqualTo(cardRect.right));
        expect(lastBtnRect.top, greaterThan(openRect.top));

        // 2. Unchanged cookies do NOT trigger redundant retries.
        browserService.mergeCookies(const [
          BrowserSessionCookie(
            name: 'cna',
            value: 'anon',
            domain: '.aliyun.com',
            source: 'docked_browser',
          ),
        ]);
        await tester.pumpAndSettle();
        expect(fetchCount, 1);

        // 3. Real login cookie arriving on parent domain triggers auto-refresh
        //    and promotes the card to Signed in.
        browserService.mergeCookies(const [
          BrowserSessionCookie(
            name: 'login_session',
            value: 'valid',
            domain: '.aliyun.com',
            source: 'docked_browser',
          ),
        ]);
        await tester.pumpAndSettle();
        expect(fetchCount, 2);
        expect(find.text('Signed in'), findsOneWidget);
        expect(find.text('RocketMQ Dashboard'), findsOneWidget);
      },
    );

    test('parses optional chip.faviconHost and defaults to live website favicon when iconFile omitted', () {
      final plugin = WebChipYamlParser.parse('''
id: aliyun-ecs
name: Alibaba Cloud ECS
suite: aliyun
suiteName: Alibaba Cloud (Aliyun)
match:
  domains: [ecs.console.aliyun.com]
chip:
  siteName: Alibaba Cloud ECS
  badge: ECS
  faviconHost: aliyun.com
''');
      expect(plugin.isValid, isTrue, reason: plugin.parseError);
      expect(plugin.chip.iconFile, isNull);
      expect(plugin.chip.iconSvg, isNull);
      expect(plugin.chip.faviconHost, 'aliyun.com');

      final adapter = WebChipYamlPresetPlugin(plugin);
      final desc = adapter.match(
        Uri.parse('https://ecs.console.aliyun.com/server/i-123?regionId=cn-hangzhou'),
      );
      expect(desc, isNotNull);
      expect(desc!.customIconSvg, isNull);
      expect(desc.brandIconId, isNull);
      expect(desc.faviconHostForBrightness(isDark: false), 'aliyun.com');
    });
  });
}
