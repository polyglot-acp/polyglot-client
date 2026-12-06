import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/desktop_window.dart';
import 'package:polyglot/infra/file_preview_loader.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/composer/composer_bar.dart';
import 'package:polyglot/ui/features/composer/markdown_text_controller.dart';
import 'package:polyglot/ui/features/preview/default_preview_plugins.dart';
import 'package:polyglot/ui/features/preview/file_preview_pane.dart';
import 'package:polyglot/ui/features/preview/plugins/code_diff_preview_plugin.dart';
import 'package:polyglot/ui/features/preview/plugins/image_media_preview_plugin.dart';
import 'package:polyglot/ui/features/preview/plugins/markdown_preview_plugin.dart';
import 'package:polyglot/ui/features/preview/preview_plugin.dart';
import 'package:polyglot/ui/features/review/diff_view.dart';
import 'package:polyglot/ui/features/settings/settings_dialog.dart';
import 'package:polyglot/ui/features/transcript/markdown_view.dart';

final class _DummyPdfPlugin extends FilePreviewPlugin {
  const _DummyPdfPlugin();

  @override
  String get id => 'pdf-test';

  @override
  String get displayName => 'PDF';

  @override
  IconData get icon => Icons.picture_as_pdf_outlined;

  @override
  int matchPriority(FilePreviewDescriptor file) =>
      file.mimeType == 'application/pdf' ? 100 : 0;

  @override
  Widget buildView(BuildContext context, PreviewPluginContext pluginContext) =>
      const Text('PDF Plugin');
}

Widget _wrap(Widget child, {bool dark = true}) => MaterialApp(
  theme: buildPolyglotTheme(
    brightness: dark ? Brightness.dark : Brightness.light,
    accentId: 'supernova',
  ),
  home: Scaffold(body: child),
);

void main() {
  group('PreviewPluginRegistry & FilePreviewDescriptor', () {
    test('routes Markdown, Code, SVG, Image and custom plugins by priority', () {
      final registry = PreviewPluginRegistry([
        ...DefaultPreviewPlugins.instance.plugins,
        const _DummyPdfPlugin(),
      ]);

      final mdDesc = FilePreviewDescriptor.fromPath('/repo/README.md');
      final mdPlugins = registry.resolvePlugins(mdDesc);
      expect(mdPlugins.map((e) => e.id).toList(), [
        MarkdownPreviewPlugin.pluginId,
        CodeDiffPreviewPlugin.pluginId,
      ]);

      // Respects user preferredPluginId override
      final mdRawFirst = registry.resolvePlugins(
        mdDesc,
        preferredPluginId: CodeDiffPreviewPlugin.pluginId,
      );
      expect(mdRawFirst.first.id, CodeDiffPreviewPlugin.pluginId);

      // SVG resolves to Visual first, Code & Diff second
      final svgDesc = FilePreviewDescriptor.fromPath('/repo/logo.svg');
      final svgPlugins = registry.resolvePlugins(svgDesc);
      expect(svgPlugins.map((e) => e.id).toList(), [
        ImageMediaPreviewPlugin.pluginId,
        CodeDiffPreviewPlugin.pluginId,
      ]);

      // Raster image resolves to ImageMediaPreviewPlugin only
      final pngDesc = FilePreviewDescriptor.fromPath('/repo/shot.png');
      expect(
        registry.resolvePlugins(pngDesc).map((e) => e.id).toList(),
        [ImageMediaPreviewPlugin.pluginId],
      );

      // Dart code resolves to CodeDiffPreviewPlugin
      final dartDesc = FilePreviewDescriptor.fromPath('/repo/main.dart');
      expect(
        registry.resolvePlugins(dartDesc).map((e) => e.id).toList(),
        [CodeDiffPreviewPlugin.pluginId],
      );

      // Custom plugin plugs in cleanly by MIME type
      final pdfDesc = FilePreviewDescriptor.fromPath('/repo/spec.pdf');
      expect(registry.primaryPlugin(pdfDesc)?.id, 'pdf-test');
    });

    test('FileLinkTarget parses file:// ranges, line colons, and skips http', () {
      expect(FileLinkTarget.parse('https://example.com'), isNull);
      expect(FileLinkTarget.parse('http://localhost:8080'), isNull);

      final range = FileLinkTarget.parse(
        'file:///repo/app/lib/main.dart#L234-L246',
      );
      expect(range, isNotNull);
      expect(range!.startLine, 234);
      expect(range.endLine, 246);
      expect(range.lineRangeLabel, 'L234–246');

      final single = FileLinkTarget.parse('src/app.dart:42');
      expect(single, isNotNull);
      expect(single!.startLine, 42);
      expect(single.lineRangeLabel, 'L42');
    });

    test('AppSettings serializes and restores M4-B preview & editor settings', () {
      const settings = AppSettings(
        openFileLinksInPreview: false,
        defaultMarkdownPreviewPluginId: 'code-editor',
        externalEditorPreset: ExternalEditorPreset.cursor,
        externalEditorCustomCommand: 'my-ed "{file}"',
        showImageThumbnails: false,
      );
      final restored = AppSettings.fromJson(settings.toJson());
      expect(restored.openFileLinksInPreview, isFalse);
      expect(restored.defaultMarkdownPreviewPluginId, 'code-editor');
      expect(restored.externalEditorPreset, ExternalEditorPreset.cursor);
      expect(restored.externalEditorCustomCommand, 'my-ed "{file}"');
      expect(restored.showImageThumbnails, isFalse);
      expect(
        restored.effectiveExternalEditorCommand,
        'cursor --goto "{file}:{line}"',
      );
    });
  });

  group('MarkdownTextEditingController & MarkdownInputActions', () {
    testWidgets('preserves exact 1:1 UTF-16 character offsets for all syntax', (
      tester,
    ) async {
      const sample =
          '/goal Fix **bold**, *italic*, ~~strike~~, `code`, \$x^2\$, [doc](file:///a.md), @lib/app.dart\n'
          '## 标题 Heading\n'
          '> Quoted note\n'
          '- [ ] Task item\n'
          '```dart\n'
          'void main() {}\n'
          '```';
      final ctrl = MarkdownTextEditingController(text: sample);
      addTearDown(ctrl.dispose);

      late TextSpan built;
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (ctx) {
              built = ctrl.buildTextSpan(context: ctx, withComposing: false);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(built.toPlainText(), sample);
      expect(built.toPlainText().length, sample.length);
    });

    test('wrapSelection toggles bold/code and handleSmartNewline continues lists', () {
      final ctrl = TextEditingController(text: 'hello world');
      addTearDown(ctrl.dispose);
      ctrl.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
      MarkdownInputActions.wrapSelection(ctrl, '**', '**');
      expect(ctrl.text, '**hello** world');
      // Calling again toggles markers off
      MarkdownInputActions.wrapSelection(ctrl, '**', '**');
      expect(ctrl.text, 'hello world');

      ctrl.value = const TextEditingValue(
        text: '1. First step',
        selection: TextSelection.collapsed(offset: 13),
      );
      expect(MarkdownInputActions.handleSmartNewline(ctrl), isTrue);
      expect(ctrl.text, '1. First step\n2. ');

      // Pressing Shift+Enter on empty list item exits cleanly
      expect(MarkdownInputActions.handleSmartNewline(ctrl), isTrue);
      expect(ctrl.text, '1. First step\n');
    });
  });

  group('PolyglotMarkdownView & FilePreviewPane & PolyglotDiffView widgets', () {
    testWidgets(
      'PolyglotMarkdownView renders GFM, LaTeX, Mermaid, HTML, code and fires file link tap',
      (tester) async {
        FileLinkTarget? tappedTarget;
        const md = '''
# Architecture Check

See [main.dart](file:///workspace/lib/main.dart#L10-L20) and inline \$E = mc^2\$.

```mermaid
flowchart LR
  A[Link] --> B[Plugin Hub]
```

```dart
final x = 42;
```

<details><summary>Details</summary><p>Rendered HTML block</p></details>
''';
        await tester.pumpWidget(
          _wrap(
            SingleChildScrollView(
              child: PolyglotMarkdownView(
                data: md,
                onOpenFileLink: (t) => tappedTarget = t,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('MERMAID DIAGRAM'), findsOneWidget);
        expect(find.text('dart'), findsOneWidget);
        expect(find.text('main.dart'), findsOneWidget);
        expect(find.text('L10–20'), findsOneWidget);

        await tester.tap(find.text('main.dart'));
        await tester.pump();
        expect(tappedTarget, isNotNull);
        expect(tappedTarget!.startLine, 10);
        expect(tappedTarget!.endLine, 20);
      },
    );

    test('FilePreviewLoader loads and saves real Markdown files on disk', () async {
      final tempDir = await Directory.systemTemp.createTemp('polyglot_m4_io_');
      try {
        final mdFile = File(p.join(tempDir.path, 'notes.md'));
        await mdFile.writeAsString('# Hello Hub\n\nBody text.\n');

        final loaded = await FilePreviewLoader.load(
          mdFile.path,
          workspacePath: tempDir.path,
        );
        expect(loaded.error, isNull);
        expect(loaded.descriptor.displayName, 'notes.md');
        expect(loaded.descriptor.isMarkdown, isTrue);
        expect(loaded.text, contains('# Hello Hub'));

        await FilePreviewLoader.saveText(mdFile.path, '# Updated Hub\n');
        expect(await mdFile.readAsString(), '# Updated Hub\n');
      } finally {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      }
    });

    testWidgets(
      'FilePreviewPane loads Markdown and switches between Rendered and Code & Diff plugins',
      (tester) async {
        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 480,
              height: 600,
              child: FilePreviewPane(
                request: const FilePreviewRequest(
                  path: '/workspace/docs/notes.md',
                  workspacePath: '/workspace',
                  inlineText: '# Hello Hub\n\nBody text.\n',
                  diffOldText: '# Hello Hub\n\nOld text.\n',
                ),
                onOpenFileLink: (_) {},
                onOpenImageLightbox: (_, {bytes, displayName}) {},
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));

        expect(find.text('notes.md'), findsOneWidget);
        expect(find.text('Rendered'), findsOneWidget);
        expect(find.text('Code & Diff'), findsOneWidget);

        // Switch plugin from Rendered -> Code & Diff (re_editor cursor timer
        // ticks continuously when editable, so pump fixed frames, not settle).
        await tester.tap(find.text('Code & Diff'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('Editable'), findsOneWidget);

        // Unmount CodeEditor cleanly and drain re_editor's 100ms blink timer.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 200));
      },
    );

    testWidgets(
      'PolyglotDiffView uses diff_view 0.4.0 with Unified and Split switching',
      (tester) async {
        await tester.pumpWidget(
          _wrap(
            const SizedBox(
              width: 720,
              height: 400,
              child: PolyglotDiffView(
                displayPath: 'lib/app.dart',
                oldText: 'final a = 1;\nfinal b = 2;\n',
                newText: 'final a = 1;\nfinal b = 3;\nfinal c = 4;\n',
                expandViewport: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Unified'), findsOneWidget);
        expect(find.text('Split'), findsOneWidget);
        await tester.tap(find.text('Split'));
        await tester.pumpAndSettle();
        expect(find.text('lib/app.dart'), findsOneWidget);
      },
    );

    testWidgets(
      'Phase 1 Visual QA capture: Preview Hub, Rich Markdown, Diff, Settings & Composer',
      (tester) async {
        if (Platform.environment['POLYGLOT_CAPTURE_M4_QA'] != '1') return;

        final outDir =
            Platform.environment['POLYGLOT_QA_OUT_DIR'] ??
            p.join(Directory.systemTemp.path, 'polyglot_m4_qa');
        Directory(outDir).createSync(recursive: true);

        Future<void> loadFonts() async {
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
          // Load MaterialIcons from the Flutter SDK so icons render crisply in
          // 2x DPI visual QA screenshots instead of test-mode box glyphs.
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

        await tester.runAsync(loadFonts);
        tester.view.physicalSize = const Size(2400, 1520);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        Future<void> snap(GlobalKey key, String name) async {
          await tester.runAsync(() async {
            final boundary =
                key.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final img = await boundary.toImage(pixelRatio: 2.0);
            final data = await img.toByteData(format: ui.ImageByteFormat.png);
            img.dispose();
            if (data != null) {
              File(p.join(outDir, name))
                  .writeAsBytesSync(data.buffer.asUint8List());
            }
          });
        }

        // 1. Dark Workbench: Rich Markdown + Live Markdown Composer + Side-pane Preview (Code & Diff)
        final k1 = GlobalKey();
        final compCtrl = MarkdownTextEditingController(
          text:
              '/goal Review **PreviewPluginRegistry** and verify `file://#L` jump + \$O(n \\log n)\$',
        );
        final compFocus = FocusNode();
        addTearDown(() {
          compCtrl.dispose();
          compFocus.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('qa-dark'),
            debugShowCheckedModeBanner: false,
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: RepaintBoundary(
              key: k1,
              child: Scaffold(
                body: Row(
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: SingleChildScrollView(
                                child: PolyglotMarkdownView(
                                  data: '''
# Preview Plugin Hub & Rich Markdown

Inspect [preview_plugin.dart](file:///workspace/lib/preview_plugin.dart#L12-L24) with inline math \$score(q, s) = \\sum_i w_i \\cdot m_i\$.

```mermaid
flowchart LR
  A[File / Link] --> B[Plugin Hub]
  B --> C[Code & Diff]
  B --> D[Markdown+]
  B --> E[Image / SVG]
```

```dart
final plugins = registry.resolvePlugins(descriptor);
```
''',
                                  onOpenFileLink: (_) {},
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            ComposerBar(
                              controller: compCtrl,
                              focusNode: compFocus,
                              heroMode: false,
                              agentId: 'agy',
                              agentName: 'Antigravity',
                              providerKind: AgentProviderKind.antigravity,
                              isAgentReady: true,
                              isBusy: false,
                              workspacePath: '/workspace',
                              recentWorkspaces: const [],
                              onSubmit: (_, _) {},
                              onStop: () {},
                            ),
                          ],
                        ),
                      ),
                    ),
                    const VerticalDivider(width: 1),
                    SizedBox(
                      width: 500,
                      child: FilePreviewPane(
                        request: const FilePreviewRequest(
                          path: '/workspace/lib/preview_plugin.dart',
                          workspacePath: '/workspace',
                          startLine: 2,
                          endLine: 5,
                          inlineText:
                              '/// Preview Plugin Hub\n'
                              'final class PreviewPluginRegistry {\n'
                              '  List<FilePreviewPlugin> resolvePlugins(FilePreviewDescriptor file) {\n'
                              '    return _plugins.where((p) => p.matchPriority(file) > 0).toList();\n'
                              '  }\n'
                              '}\n',
                          diffOldText:
                              '/// Preview Plugin Hub\n'
                              'final class PreviewPluginRegistry {\n'
                              '  FilePreviewPlugin? resolve(FilePreviewDescriptor file) => null;\n'
                              '}\n',
                        ),
                        onOpenFileLink: (_) {},
                        onOpenImageLightbox: (_, {bytes, displayName}) {},
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        await snap(k1, 'm4_phase1_01_preview_markdown_composer_dark.png');

        // 2. Light Settings -> Workspace (File Previews & External Editor)
        final k2 = GlobalKey();
        final settings = SettingsService(
          store: JsonStore(filePath: p.join(outDir, 'qa_settings.json')),
        );
        final registry = AgentRegistry(
          processRunner: _StubRunner(),
          settingsService: settings,
        );
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('qa-light'),
            debugShowCheckedModeBanner: false,
            theme: buildPolyglotTheme(
              brightness: Brightness.light,
              accentId: 'supernova',
            ),
            home: RepaintBoundary(
              key: k2,
              child: Scaffold(
                body: Center(
                  child: SettingsDialog(
                    settingsService: settings,
                    agentRegistry: registry,
                    initialTab: SettingsTab.workspace,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await snap(k2, 'm4_phase1_02_settings_workspace_light.png');

        // 3. Dark Diff View (diff_view 0.4.0 Side-by-Side Split)
        final k3 = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('qa-diff'),
            debugShowCheckedModeBanner: false,
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: RepaintBoundary(
              key: k3,
              child: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.all(20),
                  child: PolyglotDiffView(
                    displayPath: 'app/lib/ui/features/preview/preview_plugin.dart',
                    oldText:
                        'final class PreviewPluginRegistry {\n'
                        '  FilePreviewPlugin? resolve(FilePreviewDescriptor file) {\n'
                        '    return null;\n'
                        '  }\n'
                        '}\n',
                    newText:
                        'final class PreviewPluginRegistry {\n'
                        '  List<FilePreviewPlugin> resolvePlugins(FilePreviewDescriptor file) {\n'
                        '    final matched = _plugins.where((p) => p.matchPriority(file) > 0).toList();\n'
                        '    matched.sort((a, b) => b.matchPriority(file).compareTo(a.matchPriority(file)));\n'
                        '    return matched;\n'
                        '  }\n'
                        '}\n',
                    expandViewport: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.tap(find.text('Split'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        await snap(k3, 'm4_phase1_03_diff_split_dark.png');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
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
