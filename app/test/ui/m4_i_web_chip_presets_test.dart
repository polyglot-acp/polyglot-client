import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/web_chip_yaml_plugin.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/design/web_chip_brand_icons.dart';
import 'package:polyglot/ui/design/web_chip_presets.dart';
import 'package:polyglot/ui/design/website_favicon.dart';
import 'package:polyglot/ui/features/settings/web_chips_settings_tab.dart';
import 'package:polyglot/ui/features/transcript/markdown_view.dart';
import 'package:polyglot/ui/features/transcript/tool_call_row.dart';

Widget _wrap(
  Widget child, {
  WebChipPresetRegistry? registry,
  bool dark = false,
}) {
  final app = MaterialApp(
    theme: buildPolyglotTheme(
      brightness: dark ? Brightness.dark : Brightness.light,
      accentId: 'orbit',
    ),
    home: Scaffold(body: child),
  );
  if (registry == null) return app;
  return WebChipRegistryScope(registry: registry, child: app);
}

final class _CustomPlugin extends WebChipPresetPlugin {
  const _CustomPlugin({required this.pluginId, this.pluginPriority = 80});

  final String pluginId;
  final int pluginPriority;

  @override
  String get id => pluginId;
  @override
  String get displayName => 'Runtime Plugin';
  @override
  String get description => 'Injected at runtime';
  @override
  WebChipCategory get category => WebChipCategory.custom;
  @override
  int get priority => pluginPriority;
  @override
  String get brandIconId => 'custom';

  @override
  WebChipDescriptor? match(Uri uri) {
    if (uri.host != 'github.com') return null;
    return WebChipDescriptor(
      pluginId: id,
      siteName: 'CustomGH',
      label: 'override:${uri.path}',
      compactBadge: 'CustomGH',
      kindBadge: 'OVR',
      category: category,
      brandIconId: brandIconId,
    );
  }
}

void main() {
  tearDown(WebsiteFaviconService.resetForTesting);

  group('WebChipPresetRegistry — built-in semantic URI presets', () {
    late WebChipPresetRegistry registry;

    setUp(() {
      registry = WebChipPresetRegistry();
    });

    test('resolves Code Hosting URLs (GitHub, GitLab, Bitbucket, Codeberg, HF)', () {
      final ghPr = registry.resolveUrl(
        'https://github.com/eicc27/polyglot/pull/3',
      );
      expect(ghPr?.pluginId, 'github');
      expect(ghPr?.kindBadge, 'PR');
      expect(ghPr?.label, 'eicc27/polyglot#3');
      expect(ghPr?.effectiveCompactBadge, 'GitHub PR #3');
      expect(ghPr?.brandIconId, 'github');

      final ghBlob = registry.resolveUrl(
        'https://github.com/eicc27/polyglot/blob/main/app/lib/app.dart#L10-L24',
      );
      expect(ghBlob?.kindBadge, 'Blob');
      expect(ghBlob?.label, 'polyglot/app.dart#L10-L24');

      final ghCommit = registry.resolveUrl(
        'https://github.com/eicc27/polyglot/commit/8a10224dccf91f4c2f9ab8ea6bdddc801e725e02',
      );
      expect(ghCommit?.kindBadge, 'Commit');
      expect(ghCommit?.label, 'eicc27/polyglot@8a10224');

      final glMr = registry.resolveUrl(
        'https://gitlab.com/org/team/repo/-/merge_requests/42',
      );
      expect(glMr?.pluginId, 'gitlab');
      expect(glMr?.kindBadge, 'MR');
      expect(glMr?.label, 'org/team/repo!42');

      final bbPr = registry.resolveUrl(
        'https://bitbucket.org/acme/service/pull-requests/19',
      );
      expect(bbPr?.pluginId, 'bitbucket');
      expect(bbPr?.kindBadge, 'PR');

      final cbIssue = registry.resolveUrl(
        'https://codeberg.org/forgejo/forgejo/issues/101',
      );
      expect(cbIssue?.pluginId, 'codeberg');
      expect(cbIssue?.kindBadge, 'Issue');

      final hfDataset = registry.resolveUrl(
        'https://huggingface.co/datasets/openai/gsm8k',
      );
      expect(hfDataset?.pluginId, 'huggingface');
      expect(hfDataset?.kindBadge, 'Dataset');
      expect(hfDataset?.label, 'openai/gsm8k');

      final hfModel = registry.resolveUrl(
        'https://huggingface.co/google/gemma-3-27b',
      );
      expect(hfModel?.kindBadge, 'Model');
      expect(hfModel?.label, 'google/gemma-3-27b');
    });

    test('resolves Package Registries & Docs (pub, npm, PyPI, crates, Go, MDN, Flutter, RFC)', () {
      expect(
        registry.resolveUrl('https://pub.dev/packages/gpt_markdown/versions/1.4.1')?.label,
        'gpt_markdown 1.4.1',
      );
      expect(
        registry.resolveUrl('https://www.npmjs.com/package/@modelcontextprotocol/sdk')?.label,
        '@modelcontextprotocol/sdk',
      );
      expect(
        registry.resolveUrl('https://pypi.org/project/httpx/0.28.1/')?.label,
        'httpx 0.28.1',
      );
      expect(
        registry.resolveUrl('https://crates.io/crates/tokio')?.kindBadge,
        'crate',
      );
      expect(
        registry.resolveUrl('https://pkg.go.dev/net/http#Client')?.label,
        'net/http#Client',
      );
      expect(
        registry.resolveUrl(
          'https://developer.mozilla.org/en-US/docs/Web/API/Fetch_API',
        )?.kindBadge,
        'MDN',
      );
      expect(
        registry.resolveUrl(
          'https://api.flutter.dev/flutter/widgets/ListView-class.html',
        )?.label,
        'ListView',
      );
      expect(
        registry.resolveUrl(
          'https://datatracker.ietf.org/doc/html/rfc9110#section-9.3',
        )?.label,
        'RFC 9110 §9.3',
      );
    });

    test('resolves Research, Q&A, Social, Design, PM & Major News URLs', () {
      final arxiv = registry.resolveUrl('https://arxiv.org/pdf/2401.12345.pdf');
      expect(arxiv?.label, 'arXiv:2401.12345');
      expect(arxiv?.kindBadge, 'PDF');

      final so = registry.resolveUrl(
        'https://stackoverflow.com/questions/123456/how-to-center-a-div',
      );
      expect(so?.kindBadge, 'Q&A');
      expect(so?.effectiveCompactBadge, 'SO #123456');

      final wiki = registry.resolveUrl(
        'https://en.wikipedia.org/wiki/Agent_Client_Protocol',
      );
      expect(wiki?.label, 'Agent Client Protocol');
      expect(wiki?.kindBadge, 'EN');

      final hn = registry.resolveUrl(
        'https://news.ycombinator.com/item?id=42000000',
      );
      expect(hn?.label, 'HN #42000000');

      final xPost = registry.resolveUrl(
        'https://x.com/eicc27/status/1899999999999999999',
      );
      expect(xPost?.kindBadge, 'Post');
      expect(xPost?.label, '@eicc27');

      final reddit = registry.resolveUrl(
        'https://www.reddit.com/r/FlutterDev/comments/abc123/desktop_architecture_guide/',
      );
      expect(reddit?.label, startsWith('r/FlutterDev · Desktop architecture'));

      final yt = registry.resolveUrl(
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=125s',
      );
      expect(yt?.effectiveCompactBadge, 'YouTube @2:05');
      expect(yt?.kindBadge, '@2:05');
      expect(yt?.label, 'YouTube · dQw4w9WgXcQ');

      final figma = registry.resolveUrl(
        'https://www.figma.com/board/abc123/System-Flow?node-id=10-20',
      );
      expect(figma?.kindBadge, 'FigJam');
      expect(figma?.label, 'System Flow');

      final linear = registry.resolveUrl(
        'https://linear.app/polyglot/issue/ENG-412/prompt-queue-design',
      );
      expect(linear?.kindBadge, 'ENG-412');
      expect(linear?.label, 'Prompt queue design');

      final jira = registry.resolveUrl(
        'https://acme.atlassian.net/browse/PLAT-88',
      );
      expect(jira?.label, 'PLAT-88');

      final notion = registry.resolveUrl(
        'https://www.notion.so/Polyglot-M4-Spec-0123456789abcdef0123456789abcdef',
      );
      expect(notion?.label, 'Polyglot M4 Spec');

      final gsheet = registry.resolveUrl(
        'https://docs.google.com/spreadsheets/d/12345/edit',
      );
      expect(gsheet?.kindBadge, 'Sheets');

      final news = registry.resolveUrl(
        'https://www.reuters.com/technology/ai-agents-transform-desktop-workflows-2026-12-06/',
      );
      expect(news?.siteName, 'Reuters');
      expect(news?.label, contains('Reuters · Ai agents transform'));
    });

    test('supports plugin-like extensibility: register, priority override, disable & custom rules', () {
      // Custom rule overrides built-in priority (90 > 65).
      final settings = const AppSettings(
        customWebChipRules: [
          WebChipCustomRuleConfig(
            id: 'corp-rfc',
            name: 'Corp RFC',
            hostPattern: '*.corp.dev',
            pathPattern: r'^/rfc/(\d+)/([^/]+)',
            siteLabel: 'CorpRFC',
            kindBadge: 'RFC',
            labelTemplate: '{site} #{g1} · {slug}',
          ),
        ],
      );
      registry.syncFromSettings(settings);
      final customHit = registry.resolveUrl(
        'https://docs.corp.dev/rfc/42/plugin-architecture',
      );
      expect(customHit?.pluginId, 'custom:corp-rfc');
      expect(customHit?.kindBadge, 'RFC');
      expect(customHit?.label, 'CorpRFC #42 · Plugin architecture');

      // Disabling a built-in plugin falls back cleanly to null.
      registry.syncFromSettings(
        settings.copyWith(disabledWebChipPlugins: const ['github']),
      );
      expect(
        registry.resolveUrl('https://github.com/eicc27/polyglot/pull/3'),
        isNull,
      );

      // Registering a runtime plugin takes precedence by priority.
      registry.register(const _CustomPlugin(pluginId: 'ext-gh', pluginPriority: 95));
      final extHit = registry.resolveUrl(
        'https://github.com/eicc27/polyglot/pull/3',
      );
      expect(extHit?.pluginId, 'ext-gh');
      expect(extHit?.kindBadge, 'OVR');

      // Master switch disables all resolution cleanly.
      registry.syncFromSettings(
        settings.copyWith(webChipPresetsEnabled: false),
      );
      expect(
        registry.resolveUrl('https://github.com/eicc27/polyglot/pull/3'),
        isNull,
      );
      expect(registry.activePluginCount, 0);
    });

    test('AppSettings round-trips all M4-I customization fields in JSON', () {
      const original = AppSettings(
        busySubmitBehavior: BusySubmitBehavior.enterSteersCtrlEnterQueues,
        persistPromptQueue: true,
        webChipPresetsEnabled: false,
        webChipIconPreference: WebChipIconPreference.minimalMonochrome,
        disabledWebChipPlugins: ['reddit', 'x-twitter'],
        customWebChipRules: [
          WebChipCustomRuleConfig(
            id: 'r1',
            name: 'Wiki',
            hostPattern: 'wiki.internal.dev',
            pathPattern: r'^/doc/(\d+)',
            siteLabel: 'Wiki',
            kindBadge: 'Doc',
            labelTemplate: '{site} #{g1}',
          ),
          WebChipCustomRuleConfig(
            id: 'r2',
            name: 'Acme GitLab',
            hostPattern: 'git.acme.internal:8443',
            presetId: 'gitlab',
            siteLabel: 'Acme GitLab',
          ),
        ],
      );
      final restored = AppSettings.fromJson(original.toJson());
      expect(
        restored.busySubmitBehavior,
        BusySubmitBehavior.enterSteersCtrlEnterQueues,
      );
      expect(restored.persistPromptQueue, isTrue);
      expect(restored.webChipPresetsEnabled, isFalse);
      expect(
        restored.webChipIconPreference,
        WebChipIconPreference.minimalMonochrome,
      );
      expect(restored.disabledWebChipPlugins, equals(['reddit', 'x-twitter']));
      expect(restored.customWebChipRules, equals(original.customWebChipRules));
      expect(restored.customWebChipRules[1].presetId, 'gitlab');
      expect(restored.customWebChipRules[1].isPresetAlias, isTrue);
    });

    test(
      'aliases self-hosted GitLab, GitHub Enterprise, Bitbucket Server, Forgejo & Jira domains to built-in presets',
      () {
        expect(
          WebChipCustomRuleConfig.normalizeHostPattern(
            'https://git.acme.internal/org/repo/-/merge_requests/1',
          ),
          'git.acme.internal',
        );
        expect(
          WebChipCustomRuleConfig.normalizeHostPattern(
            'https://git.acme.internal:8443/team/app',
          ),
          'git.acme.internal:8443',
        );
        expect(
          WebChipCustomRuleConfig.normalizeHostPattern(
            'https://git.acme.internal:443/',
          ),
          'git.acme.internal',
        );

        final settings = const AppSettings(
          customWebChipRules: [
            WebChipCustomRuleConfig(
              id: 'gl-self',
              name: 'Acme GitLab',
              hostPattern: 'git.acme.internal',
              presetId: 'gitlab',
              siteLabel: 'Acme GitLab',
            ),
            WebChipCustomRuleConfig(
              id: 'gl-port',
              name: 'Local GitLab',
              hostPattern: 'localhost:8080',
              presetId: 'gitlab',
            ),
            WebChipCustomRuleConfig(
              id: 'ghe-self',
              name: 'Corp GitHub',
              hostPattern: '*.ghe.corp.dev',
              presetId: 'github',
            ),
            WebChipCustomRuleConfig(
              id: 'bb-server',
              name: 'Corp Stash',
              hostPattern: 'stash.corp.dev',
              presetId: 'bitbucket',
            ),
            WebChipCustomRuleConfig(
              id: 'forge-self',
              name: 'Forgejo',
              hostPattern: 'forge.corp.dev',
              presetId: 'codeberg',
              siteLabel: 'Forgejo',
            ),
            WebChipCustomRuleConfig(
              id: 'jira-self',
              name: 'Corp Jira',
              hostPattern: 'issues.corp.dev',
              presetId: 'jira',
            ),
            WebChipCustomRuleConfig(
              id: 'gl-rfc-override',
              name: 'GitLab RFC',
              hostPattern: 'git.acme.internal',
              pathPattern: r'^/rfcs/(\d+)',
              siteLabel: 'RFC',
              kindBadge: 'RFC',
              labelTemplate: 'RFC #{g1}',
            ),
          ],
        );
        registry.syncFromSettings(settings);

        // Self-hosted GitLab MR, Issue, Blob, Pipeline, nested subgroup repo & root.
        final glMr = registry.resolveUrl(
          'https://git.acme.internal/platform/core/api/-/merge_requests/42',
        );
        expect(glMr?.pluginId, 'gitlab');
        expect(glMr?.brandIconId, 'gitlab');
        expect(glMr?.siteName, 'Acme GitLab');
        expect(glMr?.kindBadge, 'MR');
        expect(glMr?.label, 'platform/core/api!42');

        final glLegacyIssue = registry.resolveUrl(
          'https://git.acme.internal/platform/api/issues/18',
        );
        expect(glLegacyIssue?.pluginId, 'gitlab');
        expect(glLegacyIssue?.kindBadge, 'Issue');
        expect(glLegacyIssue?.label, 'platform/api#18');

        final glPipeline = registry.resolveUrl(
          'https://git.acme.internal/platform/api/-/pipelines/9001',
        );
        expect(glPipeline?.pluginId, 'gitlab');
        expect(glPipeline?.kindBadge, 'CI');
        expect(glPipeline?.label, 'api · Pipeline #9001');

        final glRoot = registry.resolveUrl('https://git.acme.internal/');
        expect(glRoot?.pluginId, 'gitlab');
        expect(glRoot?.brandIconId, 'gitlab');
        expect(glRoot?.label, 'git.acme.internal');

        // Explicit custom port rule matches only that port.
        final glLocalPort = registry.resolveUrl(
          'http://localhost:8080/team/web/-/merge_requests/7',
        );
        expect(glLocalPort?.pluginId, 'gitlab');
        expect(glLocalPort?.label, 'team/web!7');
        expect(
          registry.resolveUrl(
            'http://localhost:3000/team/web/-/merge_requests/7',
          ),
          isNull,
        );

        // Specific custom path pattern (priority 90) overrides preset alias (85).
        final rfcOverride = registry.resolveUrl(
          'https://git.acme.internal/rfcs/12',
        );
        expect(rfcOverride?.pluginId, 'custom:gl-rfc-override');
        expect(rfcOverride?.label, 'RFC #12');

        // GitHub Enterprise wildcard alias.
        final ghePr = registry.resolveUrl(
          'https://code.ghe.corp.dev/eng/desktop/pull/104',
        );
        expect(ghePr?.pluginId, 'github');
        expect(ghePr?.brandIconId, 'github');
        expect(ghePr?.kindBadge, 'PR');
        expect(ghePr?.label, 'eng/desktop#104');

        // Bitbucket Server / Data Center path layout.
        final bbPr = registry.resolveUrl(
          'https://stash.corp.dev/projects/ENG/repos/backend/pull-requests/15',
        );
        expect(bbPr?.pluginId, 'bitbucket');
        expect(bbPr?.kindBadge, 'PR');
        expect(bbPr?.label, 'ENG/backend#15');

        // Self-hosted Forgejo/Gitea via Codeberg preset.
        final forgePr = registry.resolveUrl(
          'https://forge.corp.dev/infra/runner/pulls/9',
        );
        expect(forgePr?.pluginId, 'codeberg');
        expect(forgePr?.siteName, 'Forgejo');
        expect(forgePr?.kindBadge, 'PR');
        expect(forgePr?.label, 'infra/runner#9');

        // Self-hosted Jira.
        final jiraTicket = registry.resolveUrl(
          'https://issues.corp.dev/browse/OPS-321',
        );
        expect(jiraTicket?.pluginId, 'jira');
        expect(jiraTicket?.brandIconId, 'jira');
        expect(jiraTicket?.label, 'OPS-321');

        // Disabling the built-in GitLab plugin disables self-hosted GitLab aliases too.
        registry.syncFromSettings(
          settings.copyWith(disabledWebChipPlugins: const ['gitlab']),
        );
        expect(
          registry.resolveUrl(
            'https://git.acme.internal/platform/core/api/-/merge_requests/42',
          ),
          isNull,
        );
        expect(
          registry.resolveUrl('https://code.ghe.corp.dev/eng/desktop/pull/104'),
          isNotNull,
        );
      },
    );
  });

  group('Website chips widget integration (Markdown, ToolCallRow, Settings)', () {
    testWidgets(
      'PolyglotMarkdownView renders frame-0 bundled SVG + semantic PR badge for bare and titled links',
      (tester) async {
        final registry = WebChipPresetRegistry();
        await tester.pumpWidget(
          _wrap(
            const PolyglotMarkdownView(
              data:
                  'See https://github.com/eicc27/polyglot/pull/3 and [Design Spec](https://www.figma.com/design/abc/Polyglot-UI?node-id=1-2).',
            ),
            registry: registry,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('PR'), findsOneWidget);
        expect(find.text('eicc27/polyglot#3'), findsOneWidget);
        expect(find.text('Figma Design'), findsOneWidget);
        expect(find.byType(SvgPicture), findsNWidgets(2));
        expect(WebChipBrandIcons.ids.length, greaterThanOrEqualTo(25));
      },
    );

    testWidgets(
      'PolyglotMarkdownView promotes backtick-wrapped matched URLs to Web Chips while keeping normal/template/unmatched inline code',
      (tester) async {
        final plugin = WebChipYamlParser.parse('''
id: aliyun-rocketmq-next
name: Alibaba Cloud RocketMQ 5.0 (rmqnext)
suite: aliyun
enabled: true
priority: 96
extends: none
match:
  domains:
    - rmqnext.console.aliyun.com
chip:
  siteName: ApsaraMQ for RocketMQ 5.0
  badge: RocketMQ
  labelTemplate: "{seg3} · {seg1}"
''');
        final registry = WebChipPresetRegistry()
          ..syncYamlPlugins(<WebChipYamlPlugin>[plugin]);

        const sampleMarkdown = '''
- **Instance dashboard**: `https://rmqnext.console.aliyun.com/cn-shanghai/instances/rmq-cn-example0001/dashboard`
- **Instance overview**: `https://rmqnext.console.aliyun.com/cn-shanghai/instances/rmq-cn-example0001`
- **PR**: `https://github.com/eicc27/polyglot-client/pull/38`
- **Code**: `git status`, `https://github.com/{org}/{repo}`, `http://127.0.0.1:8080/api`
''';

        for (final streaming in const <bool>[false, true]) {
          await tester.pumpWidget(
            _wrap(
              PolyglotMarkdownView(
                data: sampleMarkdown,
                isStreaming: streaming,
              ),
              registry: registry,
            ),
          );
          await tester.pumpAndSettle();

          expect(
            find.text('rmq-cn-example0001 · cn-shanghai'),
            findsNWidgets(2),
          );
          expect(find.text('RocketMQ'), findsNWidgets(2));
          expect(find.text('eicc27/polyglot-client#38'), findsOneWidget);
          expect(find.text('PR'), findsOneWidget);

          // Non-URL code, template URLs, and unmatched localhost URLs stay
          // inline code text inside RenderParagraph (not promoted to Web Chips).
          final allText = tester.allRenderObjects
              .whereType<RenderParagraph>()
              .map((rp) => rp.text.toPlainText())
              .join('\n');
          expect(allText, contains('git status'));
          expect(allText, contains('https://github.com/{org}/{repo}'));
          expect(allText, contains('http://127.0.0.1:8080/api'));
        }
      },
    );

    testWidgets(
      'ToolCallRow renders semantic preset labels & badges on search SOURCES chips',
      (tester) async {
        final registry = WebChipPresetRegistry();
        final entry = ToolCallEntry(
          id: 'tc-1',
          timestamp: DateTime(2026, 12, 6),
          toolCallId: 'call-1',
          title: 'Web search',
          kind: 'search',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{'query': 'polyglot acp'},
          rawOutput: const <String, Object?>{
            'sources': <String>[
              'https://arxiv.org/abs/2401.12345',
              'https://github.com/eicc27/polyglot/pull/3',
            ],
          },
        );

        await tester.pumpWidget(
          _wrap(
            ToolCallRow(
              entry: entry,
              workspacePath: '/workspace',
              onOpenDiffInReview: (_) {},
            ),
            registry: registry,
          ),
        );
        await tester.pumpAndSettle();

        // Expand the tool call row to reveal the search details card & SOURCES.
        await tester.tap(find.textContaining('Web search'));
        await tester.pumpAndSettle();

        expect(find.text('arXiv:2401.12345'), findsOneWidget);
        expect(find.text('Paper'), findsOneWidget);
        expect(find.text('eicc27/polyglot#3'), findsOneWidget);
        expect(find.text('PR'), findsOneWidget);
      },
    );

    testWidgets(
      'WebChipsSettingsTab previews live URLs and adds a custom rule plugin',
      (tester) async {
        final tmpDir = Directory.systemTemp.createTempSync('polyglot_chips_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final store = JsonStore(filePath: p.join(tmpDir.path, 'settings.json'));
        final settingsService = SettingsService(store: store);
        final registry = WebChipPresetRegistry();
        settingsService.addListener(
          () => registry.syncFromSettings(settingsService.settings),
        );

        await tester.pumpWidget(
          _wrap(
            SingleChildScrollView(
              child: ListenableBuilder(
                listenable: settingsService,
                builder: (_, _) => WebChipsSettingsTab(
                  settingsService: settingsService,
                  registry: registry,
                ),
              ),
            ),
            registry: registry,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('eicc27/polyglot#3'), findsOneWidget);
        expect(find.text('PLUGIN: GITHUB'), findsOneWidget);

        // Add a custom rule via UI and confirm it registers & persists.
        await tester.ensureVisible(find.text('Add Rule'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Add Rule'));
        await tester.pumpAndSettle();

        final fields = find.byType(TextField);
        // fields[0] is live tester; fields[1..5] are custom rule form fields.
        await tester.enterText(fields.at(1), 'Internal Portal');
        await tester.enterText(fields.at(2), 'portal.acme.dev');
        await tester.enterText(fields.at(4), 'Portal');
        await tester.ensureVisible(find.text('Save Custom Rule'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save Custom Rule'));
        await tester.pumpAndSettle();

        expect(settingsService.settings.customWebChipRules, hasLength(1));
        expect(
          registry.resolveUrl('https://portal.acme.dev/docs/onboarding')?.kindBadge,
          'Portal',
        );

        // Add a self-hosted GitLab domain via Custom URL Rules -> Self-Hosted Preset.
        await tester.ensureVisible(find.text('Add Rule'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Add Rule'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Self-Hosted Preset'));
        await tester.pumpAndSettle();

        final aliasFields = find.byType(TextField);
        // aliasFields[0] is live sandbox; [1] is Host or URL, [2] is Display name.
        await tester.enterText(
          aliasFields.at(1),
          'https://git.acme.internal/platform/api',
        );
        await tester.enterText(aliasFields.at(2), 'Acme GitLab');
        await tester.ensureVisible(find.text('Save Custom Rule'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save Custom Rule'));
        await tester.pumpAndSettle();

        expect(settingsService.settings.customWebChipRules, hasLength(2));
        final savedAlias = settingsService.settings.customWebChipRules.last;
        expect(savedAlias.presetId, 'gitlab');
        expect(savedAlias.hostPattern, 'git.acme.internal');
        expect(find.text('GITLAB STYLE'), findsOneWidget);

        // Verify live sandbox resolves self-hosted GitLab URLs in GitLab style.
        await tester.ensureVisible(find.byType(TextField).first);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byType(TextField).first,
          'https://git.acme.internal/platform/api/-/merge_requests/42',
        );
        await tester.pumpAndSettle();
        expect(find.text('platform/api!42'), findsOneWidget);
        expect(find.text('PLUGIN: GITLAB'), findsOneWidget);

        // Also add a self-hosted Jira domain directly from the Jira plugin row.
        final jiraHostButton = find.byTooltip('Add self-hosted Jira domain');
        await tester.ensureVisible(jiraHostButton);
        await tester.pumpAndSettle();
        await tester.tap(jiraHostButton);
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField).last, 'issues.acme.internal');
        await tester.tap(find.text('Add'));
        await tester.pumpAndSettle();

        expect(
          registry.resolveUrl('https://issues.acme.internal/browse/OPS-77')?.pluginId,
          'jira',
        );
      },
    );

    testWidgets(
      'PolyglotMarkdownView renders mid-stream and static malformed UTF-8 URLs without throwing or showing ErrorWidget (PLG-21)',
      (tester) async {
        final registry = WebChipPresetRegistry();
        const streamingUrl =
            'https://linear.app/acme/project/%E6%A1%8C%E9%9D%A2-c7fc4202563b';

        // 1. Streaming every single byte prefix through a multi-byte UTF-8 escape.
        for (var i = 'https://linear.app/acme/project/%'.length;
            i <= streamingUrl.length;
            i++) {
          final md =
              '- [Project](${streamingUrl.substring(0, i)}) and `${streamingUrl.substring(0, i)}`';
          await tester.pumpWidget(
            _wrap(
              PolyglotMarkdownView(
                data: md,
                isStreaming: true,
                preferIncrementalView: true,
              ),
              registry: registry,
            ),
          );
          expect(tester.takeException(), isNull, reason: 'prefix len=$i');
          expect(find.byType(ErrorWidget), findsNothing, reason: 'prefix len=$i');
        }

        // 2. Settled message permanently containing malformed percent-encoded
        //    URLs in inline code, bare links, and titled links (all site presets).
        const staticMalformed = '''
- Inline code: `https://linear.app/acme/project/%E6` and `https://en.wikipedia.org/wiki/%E6%A1`
- Bare link: https://www.notion.so/page-%E6%A1
- Titled link: [Broken query](https://news.ycombinator.com/item?id=%E6)
- News slug: [Story](https://www.reuters.com/world/story-%E6%A1-2026)
''';
        await tester.pumpWidget(
          _wrap(
            const PolyglotMarkdownView(
              data: staticMalformed,
              isStreaming: false,
            ),
            registry: registry,
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(ErrorWidget), findsNothing);
      },
    );
  });
}
