import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

void main() {
  group('Aerospace theme & typography', () {
    test('builds dark and light themes for every AccentPreset', () {
      for (final preset in AccentPreset.all) {
        final dark = buildPolyglotTheme(
          brightness: Brightness.dark,
          accentId: preset.id,
        );
        final light = buildPolyglotTheme(
          brightness: Brightness.light,
          accentId: preset.id,
        );
        final darkColors = dark.extension<PolyglotColors>()!;
        final lightColors = light.extension<PolyglotColors>()!;
        expect(darkColors.accentPrimary, preset.darkColor);
        expect(lightColors.accentPrimary, preset.lightColor);
      }
      expect(PolyglotTypography.uiFamily, 'IBMPlexSans');
      expect(PolyglotTypography.displayFamily, 'Newsreader');
      expect(PolyglotTypography.monoFamily, 'JetBrainsMono');
      expect(
        PolyglotTypography.packagedUiFamily,
        'packages/polyglot_ui_kit/IBMPlexSans',
      );
      final bodyStyle = PolyglotTypography.body(Colors.white);
      expect(bodyStyle.fontFamily, PolyglotTypography.packagedUiFamily);
      expect(
        bodyStyle.fontFamilyFallback!.every(
          (f) => !f.startsWith('packages/'),
        ),
        isTrue,
      );
      expect(
        bodyStyle
            .copyWith(fontFamily: PolyglotTypography.cjkEmphasisFamily)
            .fontFamily,
        PolyglotTypography.cjkEmphasisFamily,
      );
    });

    test('buildPolyglotTheme defaults to NoSplash and honors custom splashFactory and highlightColor', () {
      final defaultDark = buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'supernova',
      );
      final defaultLight = buildPolyglotTheme(
        brightness: Brightness.light,
        accentId: 'supernova',
      );
      expect(defaultDark.splashFactory, NoSplash.splashFactory);
      expect(defaultDark.highlightColor, Colors.transparent);
      expect(defaultLight.splashFactory, NoSplash.splashFactory);
      expect(defaultLight.highlightColor, Colors.transparent);

      const customHighlight = Color(0x22F06428);
      final mobileDark = buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'supernova',
        splashFactory: InkRipple.splashFactory,
        highlightColor: customHighlight,
      );
      final mobileLight = buildPolyglotTheme(
        brightness: Brightness.light,
        accentId: 'orbit',
        splashFactory: InkRipple.splashFactory,
        highlightColor: customHighlight,
      );
      expect(mobileDark.splashFactory, InkRipple.splashFactory);
      expect(mobileDark.highlightColor, customHighlight);
      expect(mobileLight.splashFactory, InkRipple.splashFactory);
      expect(mobileLight.highlightColor, customHighlight);
    });

    test('CatppuccinFileIconResolver maps filenames and extensions', () {
      expect(CatppuccinFileIconResolver.resolveIconName('pubspec.yaml'), 'dart');
      expect(CatppuccinFileIconResolver.resolveIconName('main.rs'), 'rust');
      expect(
        CatppuccinFileIconResolver.assetPathFor('lib/app.dart', isDark: true),
        'assets/icons/catppuccin/mocha/dart.svg',
      );
      expect(
        CatppuccinFileIconResolver.assetPathFor('lib/app.dart', isDark: false),
        'assets/icons/catppuccin/latte/dart.svg',
      );
      expect(CatppuccinFileIconResolver.assetPackage, 'polyglot_ui_kit');
    });
  });

  group('Shared UI widgets', () {
    testWidgets(
      'PolyglotSimpleMarkdown renders CJK emphasis, LaTeX, code fence, and unclosed streaming HTML safely',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: const Scaffold(
              body: SingleChildScrollView(
                child: PolyglotSimpleMarkdown(
                  data:
                      '# Heading\n\n*星夜测试* `inline_code` \$x^2\$\n\n```dart\nfinal x = 42;\n```\n\n```html\n<div>streaming',
                  isStreaming: true,
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(PolyglotSimpleMarkdown), findsOneWidget);
        // Both the closed dart fence and the unclosed streaming html fence
        // render via MarkdownCodeCard without prematurely mounting HTML.
        expect(find.byType(MarkdownCodeCard), findsNWidgets(2));
        expect(find.byType(MarkdownHtmlBlock), findsNothing);
        expect(find.textContaining('Heading'), findsOneWidget);
        expect(find.textContaining('<cjk-em>'), findsNothing);

        final spans = <TextSpan>[];
        void collect(InlineSpan span) {
          if (span is TextSpan) {
            spans.add(span);
            span.children?.forEach(collect);
          }
        }

        for (final rt in tester.widgetList<RichText>(
          find.byWidgetPredicate((w) => w is RichText),
        )) {
          collect(rt.text);
        }
        final cjkSpan = spans.firstWhere(
          (s) => (s.text ?? '').contains('星夜测试'),
        );
        expect(cjkSpan.style?.fontStyle, FontStyle.normal);
        expect(cjkSpan.style?.fontFamily, PolyglotTypography.cjkEmphasisFamily);
      },
    );

    testWidgets('MarkdownHtmlBlock resolves quoted packaged mono font family', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          home: const Scaffold(
            body: MarkdownHtmlBlock(html: '<p>Run <code>dart test</code></p>'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final spans = <TextSpan>[];
      void collect(InlineSpan span) {
        if (span is TextSpan) {
          spans.add(span);
          span.children?.forEach(collect);
        }
      }

      for (final rt in tester.widgetList<RichText>(find.byType(RichText))) {
        collect(rt.text);
      }
      final codeSpan = spans.firstWhere(
        (s) => (s.text ?? '').contains('dart test'),
      );
      expect(codeSpan.style?.fontFamily, PolyglotTypography.packagedMonoFamily);
    });

    testWidgets('AnsiText parses SGR escape sequences cleanly', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'orbit',
          ),
          home: const Scaffold(
            body: AnsiText(data: '\x1B[32mPASS\x1B[0m build complete'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('PASS build complete', findRichText: true), findsOneWidget);
    });

    testWidgets('PolyglotFileIcon renders in minimal and catppuccin modes', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'kapton',
          ),
          home: const Scaffold(
            body: Row(
              children: [
                PolyglotFileIcon(filePath: 'main.dart', themeIdOverride: 'minimal'),
                PolyglotFileIcon(filePath: 'main.dart'),
                PolyglotFolderIcon(themeIdOverride: 'minimal'),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PolyglotFileIcon), findsNWidgets(2));
      expect(find.byType(PolyglotFolderIcon), findsOneWidget);
    });

    test('registerPolyglotUiKitLicenses registers OFL fonts and Catppuccin icons', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      registerPolyglotUiKitLicenses();

      final packages = <String>{};
      await for (final entry in LicenseRegistry.licenses) {
        packages.addAll(entry.packages);
      }

      expect(packages, contains('Newsreader (Font)'));
      expect(packages, contains('IBM Plex Sans (Font)'));
      expect(packages, contains('JetBrains Mono (Font)'));
      expect(packages, contains('Catppuccin Icons for VSCode'));
    });

    testWidgets(
      'mobile narrow viewport gate (360x792) renders shared Markdown, code cards, ANSI logs, and icons with zero overflow',
      (tester) async {
        tester.view.physicalSize = const Size(360, 792);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
              splashFactory: InkRipple.splashFactory,
            ),
            home: const Scaffold(
              body: SafeArea(
                child: SingleChildScrollView(
                  padding: EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          PolyglotFileIcon(filePath: 'lib/src/hub_client_transport.dart'),
                          SizedBox(width: 8),
                          PolyglotFolderIcon(themeIdOverride: 'minimal'),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'packages/polyglot_core/lib/src/hub/streaming_delta_coalescer.dart',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: 12),
                      PolyglotSimpleMarkdown(
                        data:
                            '## Mobile Geometry Gate\n\n'
                            '*窄屏布局检查* with long identifier `streaming_delta_coalescer_with_extended_name`\n\n'
                            '```dart\n'
                            'final extremelyLongCodeLineForHorizontalScrollVerification = "https://gateway.example/v1/sessions/example0001/stream";\n'
                            '```',
                        selectable: false,
                      ),
                      SizedBox(height: 12),
                      AnsiText(
                        data: '\x1B[32mPASS\x1B[0m narrow-viewport smoke check complete',
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final mdRect = tester.getRect(find.byType(PolyglotSimpleMarkdown));
        final codeRect = tester.getRect(find.byType(MarkdownCodeCard));
        final ansiRect = tester.getRect(find.byType(AnsiText));
        expect(mdRect.left, greaterThanOrEqualTo(0));
        expect(mdRect.right, lessThanOrEqualTo(360));
        expect(codeRect.right, lessThanOrEqualTo(360));
        expect(ansiRect.right, lessThanOrEqualTo(360));
        expect(ansiRect.bottom, lessThanOrEqualTo(792));
      },
    );
  });
}
