import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/markdown/markdown_perf_cache.dart';
import 'package:polyglot/ui/features/transcript/markdown_view.dart';

void main() {
  group('MarkdownPreprocessing.stylizeCjkEmphasis', () {
    test('wraps closed CJK *emphasis* spans in <cjk-em>', () {
      const input = '*炫彩猫耳唰地竖起来，尾巴尖轻轻甩了两下*\n\n哼哼，*凑近半步对 Gemini 微笑*，我们走吧！';
      final output = MarkdownPreprocessing.stylizeCjkEmphasis(input);
      expect(
        output,
        '<cjk-em>炫彩猫耳唰地竖起来，尾巴尖轻轻甩了两下</cjk-em>\n\n'
        '哼哼，<cjk-em>凑近半步对 Gemini 微笑</cjk-em>，我们走吧！',
      );
    });

    test('leaves pure-Latin emphasis, bold, bullets, inline code, fences, and LaTeX untouched', () {
      const input = '''
This is *Aerospace Engineering* and **第 3 个** bold.

* 这是一个列表项
- 另一个包含 `*行内代码里的星号*` 和 `echo "hello 哈基米"` 的句子

```dart
// *代码块中的中文注释*
final x = 2 * 3;
```

公式 \$a * b + c * d\$ 与中文共存。
''';
      final output = MarkdownPreprocessing.stylizeCjkEmphasis(input);
      expect(output, input);
    });

    test('does not emit broken tags for unclosed streaming asterisk', () {
      const streaming = '*正在输入动作描写还没闭合';
      expect(MarkdownPreprocessing.stylizeCjkEmphasis(streaming), streaming);
    });
  });

  group('PolyglotTypography & PolyglotMarkdownView', () {
    test('uses IBMPlexSans UI family and JetBrainsMono code family', () {
      expect(PolyglotTypography.uiFamily, 'IBMPlexSans');
      expect(PolyglotTypography.displayFamily, 'Newsreader');
      expect(PolyglotTypography.monoFamily, 'JetBrainsMono');
      expect(PolyglotTypography.cjkFallback.first, isNot('Microsoft YaHei UI'));
      expect(PolyglotTypography.cjkSerifFallback, isNotEmpty);
      expect(PolyglotTypography.cjkEmphasisFallback, isNotEmpty);
    });

    testWidgets('renders CJK emphasis upright without faux oblique and pads inline code', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'supernova',
          ),
          home: const Scaffold(
            body: PolyglotMarkdownView(
              data: '*炫彩猫耳唰地竖起来* 刚才执行了 `echo "hello 哈基米"`。',
              selectable: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PolyglotMarkdownView), findsOneWidget);
      final richTexts = tester.widgetList<RichText>(
        find.byWidgetPredicate((w) => w is RichText),
      );
      final allSpans = <TextSpan>[];
      void collect(InlineSpan span) {
        if (span is TextSpan) {
          allSpans.add(span);
          final children = span.children;
          if (children != null) {
            for (final c in children) {
              collect(c);
            }
          }
        }
      }

      for (final rt in richTexts) {
        collect(rt.text);
      }

      final cjkSpan = allSpans.firstWhere(
        (s) => (s.text ?? '').contains('炫彩猫耳唰地竖起来'),
      );
      expect(cjkSpan.style?.fontStyle, FontStyle.normal);
      expect(cjkSpan.style?.fontFamily, PolyglotTypography.cjkEmphasisFamily);
      expect(
        allSpans.any((s) => (s.text ?? '').contains('echo "hello 哈基米"')),
        isTrue,
      );
    });
  });
}
