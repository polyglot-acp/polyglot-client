import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/infra/safe_uri.dart';

void main() {
  group('safe_uri (PLG-21)', () {
    test('preserves standard Uri decoding on valid UTF-8 URLs', () {
      final uri = Uri.parse(
        'https://linear.app/acme/project/%E6%A1%8C%E9%9D%A2-c7fc4202563b?q=%E4%B8%AD%E6%96%87&tag=a+b',
      );
      expect(safeUriPathSegments(uri), ['acme', 'project', '桌面-c7fc4202563b']);
      expect(safeUriQueryParameters(uri), {'q': '中文', 'tag': 'a b'});
      expect(safeUriDecodeComponent('%E6%A1%8C%E9%9D%A2'), '桌面');
    });

    test('never throws on mid-stream truncated UTF-8 percent escapes', () {
      const full =
          'https://linear.app/acme/project/%E6%A1%8C%E9%9D%A2%E7%AB%AF?q=%E4%B8%AD%E6%96%87';
      for (var i = 'https://linear.app/'.length; i <= full.length; i++) {
        final slice = full.substring(0, i);
        final uri = Uri.tryParse(slice);
        if (uri == null) continue;
        expect(() => safeUriPathSegments(uri), returnsNormally, reason: slice);
        expect(
          () => safeUriQueryParameters(uri),
          returnsNormally,
          reason: slice,
        );
      }

      // Confirm Dart's raw Uri.pathSegments would have thrown on %E6 and %E6%A1.
      final truncated = Uri.tryParse('https://linear.app/acme/project/%E6%A1');
      expect(truncated, isNotNull);
      expect(() => truncated!.pathSegments, throwsFormatException);
      expect(safeUriPathSegments(truncated!), ['acme', 'project', '%E6%A1']);
    });

    test('preserves valid sibling segments when one segment has bad escape', () {
      final uri = Uri.tryParse(
        'https://example.com/%E6%A1%8C%E9%9D%A2/%E6%A1?good=%E4%B8%AD&bad=%E6',
      )!;
      expect(safeUriPathSegments(uri), ['桌面', '%E6%A1']);
      expect(safeUriQueryParameters(uri), {'good': '中', 'bad': '%E6'});
    });
  });
}
