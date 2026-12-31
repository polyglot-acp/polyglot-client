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
  });
}
