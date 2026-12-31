import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

void main() {
  const monoStyle = TextStyle(fontSize: 12, fontFamily: 'monospace');

  group('fitMiddleEllipsisPath', () {
    test('returns full path unchanged when width is sufficient', () {
      const path = 'crates/acpd-core/src/state/turn_store.rs';
      final fitted = fitMiddleEllipsisPath(
        path,
        maxWidth: 600,
        style: monoStyle,
        textDirection: TextDirection.ltr,
      );
      expect(fitted, equals(path));
    });

    test('preserves trailing filename and collapses middle directories under narrow width', () {
      const path =
          'crates/acpd-core/src/runtime/state/handlers/turn_lifecycle_store.rs';
      // Wide enough for `…/turn_lifecycle_store.rs` under Flutter's 12px Ahem
      // test glyphs, but narrower than the full 67-char path.
      final fitted = fitMiddleEllipsisPath(
        path,
        maxWidth: 360,
        style: monoStyle,
        textDirection: TextDirection.ltr,
      );
      expect(fitted, contains('…/'));
      expect(fitted, endsWith('turn_lifecycle_store.rs'));
      expect(fitted.length, lessThan(path.length));
    });

    test('preserves ~/ prefix for home-relative paths when collapsing segments', () {
      const path = '~/.config/acme-cli/brain/abd9…9638/artifacts/summary.md';
      final fitted = fitMiddleEllipsisPath(
        path,
        maxWidth: 210,
        style: monoStyle,
        textDirection: TextDirection.ltr,
      );
      expect(fitted, startsWith('~/'));
      expect(fitted, contains('…'));
      expect(fitted, endsWith('summary.md'));
    });

    test('middle-truncates extreme single-segment filename without double ellipsis while keeping extension', () {
      const path =
          'crates/core/extremely_long_service_implementation_turn_coordinator.dart';
      final fitted = fitMiddleEllipsisPath(
        path,
        maxWidth: 160,
        style: monoStyle,
        textDirection: TextDirection.ltr,
      );
      expect(fitted, contains('…'));
      expect(fitted, isNot(contains('…/…')));
      expect(fitted, endsWith('.dart'));
    });
  });

  group('MiddleEllipsisPathText widget', () {
    testWidgets('renders without overflow on 360dp narrow viewport', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(360, 792));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const deepPath =
          'crates/acpd-core/src/state/session/turn_store.rs';
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 240,
              child: MiddleEllipsisPathText(path: deepPath, style: monoStyle),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      final text = tester.widget<Text>(find.byType(Text));
      expect(text.data, isNotNull);
      expect(text.data!, endsWith('turn_store.rs'));
      expect(text.data!, contains('…'));
    });

    testWidgets('invalidates instance memo when width or path changes', (
      tester,
    ) async {
      const pathA = 'crates/acpd-core/src/state/session/turn_store.rs';
      const pathB = 'crates/acpd-core/src/runtime/engine_bridge.rs';

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 240,
              child: MiddleEllipsisPathText(path: pathA, style: monoStyle),
            ),
          ),
        ),
      );
      final narrowA = tester.widget<Text>(find.byType(Text)).data!;
      expect(narrowA, contains('…'));
      expect(narrowA, endsWith('turn_store.rs'));

      // Widening container must recompute and show the full path.
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 720,
              child: MiddleEllipsisPathText(path: pathA, style: monoStyle),
            ),
          ),
        ),
      );
      expect(tester.widget<Text>(find.byType(Text)).data, equals(pathA));

      // Changing path at same width must recompute to the new path.
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 720,
              child: MiddleEllipsisPathText(path: pathB, style: monoStyle),
            ),
          ),
        ),
      );
      expect(tester.widget<Text>(find.byType(Text)).data, equals(pathB));
    });

    testWidgets(
      'merges DefaultTextStyle letterSpacing and invalidates memo on DefaultTextStyle/textScaler/Locale changes',
      (tester) async {
        // 32 chars * 12px Ahem = 384px with letterSpacing 0,
        // but with letterSpacing 4.0 it expands by ~124px (> 420px) and must
        // middle-elide instead of right-clipping the filename.
        const path = 'crates/core/src/state/store.rs';
        const inheritStyle = TextStyle(fontSize: 12, fontFamily: 'monospace');

        Widget buildTree({
          required double letterSpacing,
          TextScaler textScaler = TextScaler.noScaling,
          Locale locale = const Locale('en'),
        }) => MaterialApp(
          locale: locale,
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(textScaler: textScaler),
              child: DefaultTextStyle(
                style: TextStyle(letterSpacing: letterSpacing),
                child: const SizedBox(
                  width: 400,
                  child: MiddleEllipsisPathText(
                    path: path,
                    style: inheritStyle,
                  ),
                ),
              ),
            ),
          ),
        );

        // At letterSpacing 0, 30 chars * 12px = 360px <= 400px -> full path.
        await tester.pumpWidget(buildTree(letterSpacing: 0));
        expect(tester.widget<Text>(find.byType(Text)).data, equals(path));

        // Increasing DefaultTextStyle.letterSpacing pushes width past 400px ->
        // memo must invalidate and middle-elide while preserving `store.rs`.
        await tester.pumpWidget(buildTree(letterSpacing: 4.0));
        final spaced = tester.widget<Text>(find.byType(Text)).data!;
        expect(spaced, contains('…'));
        expect(spaced, endsWith('store.rs'));

        // Restoring letterSpacing=0 but bumping textScaler must also invalidate.
        await tester.pumpWidget(
          buildTree(
            letterSpacing: 0,
            textScaler: const TextScaler.linear(1.5),
            locale: const Locale('zh'),
          ),
        );
        final scaled = tester.widget<Text>(find.byType(Text)).data!;
        expect(scaled, contains('…'));
        expect(scaled, endsWith('store.rs'));
      },
    );
  });
}
