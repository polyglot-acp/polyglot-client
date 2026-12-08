import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/built_in_browser_service.dart';
import 'package:polyglot/services/web_chip_actions.dart';
import 'package:polyglot/services/web_chip_live_service.dart';
import 'package:polyglot/services/web_chip_yaml_plugin.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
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
  });
}
