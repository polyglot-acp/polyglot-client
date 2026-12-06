import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:acp/acp.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/design/website_favicon.dart';
import 'package:polyglot/ui/features/transcript/markdown_view.dart';
import 'package:polyglot/ui/features/transcript/tool_call_row.dart';

Widget _wrap(Widget child, {bool dark = false}) => MaterialApp(
  theme: buildPolyglotTheme(
    brightness: dark ? Brightness.dark : Brightness.light,
    accentId: 'orbit',
  ),
  home: Scaffold(body: child),
);

/// Builds a genuine, Flutter-decodable solid-color RGBA PNG of [width]x[height].
Uint8List _makeSolidPng(
  int width,
  int height, {
  int r = 0x25,
  int g = 0x63,
  int b = 0xEB,
  int a = 0xFF,
}) {
  int crc32(List<int> data) {
    var crc = 0xFFFFFFFF;
    for (final byte in data) {
      crc ^= byte;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
      }
    }
    return crc ^ 0xFFFFFFFF;
  }

  void writeU32Be(BytesBuilder out, int value) {
    out.add(<int>[
      (value >>> 24) & 0xFF,
      (value >>> 16) & 0xFF,
      (value >>> 8) & 0xFF,
      value & 0xFF,
    ]);
  }

  void writeChunk(BytesBuilder out, String type, List<int> data) {
    writeU32Be(out, data.length);
    final typeBytes = ascii.encode(type);
    out.add(typeBytes);
    out.add(data);
    writeU32Be(out, crc32(<int>[...typeBytes, ...data]));
  }

  final rawRows = BytesBuilder();
  for (var y = 0; y < height; y++) {
    rawRows.addByte(0); // filter type 0 (None)
    for (var x = 0; x < width; x++) {
      rawRows.add(<int>[r, g, b, a]);
    }
  }

  final ihdr = BytesBuilder();
  writeU32Be(ihdr, width);
  writeU32Be(ihdr, height);
  ihdr.add(<int>[8, 6, 0, 0, 0]); // 8-bit RGBA

  final png = BytesBuilder();
  png.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  writeChunk(png, 'IHDR', ihdr.toBytes());
  writeChunk(png, 'IDAT', zlib.encode(rawRows.toBytes()));
  writeChunk(png, 'IEND', const <int>[]);
  return png.toBytes();
}

/// Wraps one or more PNG frames inside a valid Windows `.ico` container.
Uint8List _makePngIco(List<Uint8List> pngFrames) {
  final headerSize = 6 + (16 * pngFrames.length);
  final out = BytesBuilder();
  // ICONDIR header: reserved=0, type=1 (ICO), count=N
  out.add(<int>[0, 0, 1, 0, pngFrames.length & 0xFF, 0]);

  var offset = headerSize;
  for (final frame in pngFrames) {
    final w =
        (frame[16] << 24) |
        (frame[17] << 16) |
        (frame[18] << 8) |
        frame[19];
    final h =
        (frame[20] << 24) |
        (frame[21] << 16) |
        (frame[22] << 8) |
        frame[23];
    final len = frame.length;
    out.add(<int>[
      w >= 256 ? 0 : w,
      h >= 256 ? 0 : h,
      0, // color count
      0, // reserved
      1, 0, // color planes
      32, 0, // bits per pixel
      len & 0xFF,
      (len >>> 8) & 0xFF,
      (len >>> 16) & 0xFF,
      (len >>> 24) & 0xFF,
      offset & 0xFF,
      (offset >>> 8) & 0xFF,
      (offset >>> 16) & 0xFF,
      (offset >>> 24) & 0xFF,
    ]);
    offset += len;
  }
  for (final frame in pngFrames) {
    out.add(frame);
  }
  return out.toBytes();
}

void main() {
  tearDown(WebsiteFaviconService.resetForTesting);

  group('WebsiteFaviconService', () {
    test('normalizes public hosts and blocks local/private/non-HTTP URLs', () {
      expect(
        WebsiteFaviconService.normalizePublicHost(
          'https://x.com/user/status/2122726005219737649',
        ),
        'x.com',
      );
      expect(
        WebsiteFaviconService.normalizePublicHost(
          'https://www.Reuters.com/world/us/',
        ),
        'reuters.com',
      );
      expect(
        WebsiteFaviconService.normalizePublicHost('docs.flutter.dev/ui'),
        'docs.flutter.dev',
      );
      expect(
        WebsiteFaviconService.normalizePublicHost('http://sub.example.org:8080/p'),
        'sub.example.org',
      );

      // Private, local, IP-literal, and non-HTTP inputs must never be fetched.
      for (final blocked in const <String>[
        '',
        'http://localhost:3000/app',
        'http://127.0.0.1:8080',
        'http://192.168.1.50/admin',
        'http://[::1]:8080/',
        'https://mybox.local/status',
        'https://service.internal/v1',
        'intranet',
        'file:///C:/Users/demo/notes.md',
        'mailto:user@example.com',
        'data:image/png;base64,AAAA',
      ]) {
        expect(
          WebsiteFaviconService.normalizePublicHost(blocked),
          isNull,
          reason: 'Expected "$blocked" to be rejected',
        );
      }
    });

    test('validates PNG, SVG, ICO-embedded PNG and rejects placeholders/HTML', () {
      final png16 = _makeSolidPng(16, 16);
      final parsedPng = WebsiteFaviconService.parseFaviconBytes(png16);
      expect(parsedPng, isNotNull);
      expect(parsedPng!.format, FaviconFormat.raster);

      // 1x1 transparent placeholder (e.g. Yandex unknown-domain stub) rejected.
      final png1x1 = _makeSolidPng(1, 1, a: 0);
      expect(WebsiteFaviconService.parseFaviconBytes(png1x1), isNull);

      // Multi-frame ICO extracts the largest embedded PNG frame.
      final png32 = _makeSolidPng(32, 32, r: 0xFF, g: 0x80, b: 0x00);
      final ico = _makePngIco(<Uint8List>[png16, png32]);
      final parsedIco = WebsiteFaviconService.parseFaviconBytes(ico);
      expect(parsedIco, isNotNull);
      expect(parsedIco!.format, FaviconFormat.raster);
      expect(parsedIco.bytes, equals(png32));

      // BMP-only ICO without embedded PNG is rejected cleanly.
      final bmpOnlyIco = Uint8List.fromList(<int>[
        0, 0, 1, 0, 1, 0, // header: 1 entry
        16, 16, 0, 0, 1, 0, 32, 0, // dir entry
        40, 0, 0, 0, // size=40
        22, 0, 0, 0, // offset=22
        ...List<int>.filled(40, 0x28), // BITMAPINFOHEADER, not PNG
      ]);
      expect(WebsiteFaviconService.parseFaviconBytes(bmpOnlyIco), isNull);

      // Valid SVG accepted; HTML error page rejected.
      final svgBytes = Uint8List.fromList(
        utf8.encode(
          '<?xml version="1.0"?><svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><circle cx="8" cy="8" r="6" fill="#ff6600"/></svg>',
        ),
      );
      final parsedSvg = WebsiteFaviconService.parseFaviconBytes(svgBytes);
      expect(parsedSvg, isNotNull);
      expect(parsedSvg!.format, FaviconFormat.svg);

      final html404 = Uint8List.fromList(
        utf8.encode('<!DOCTYPE html><html><body>404 Not Found</body></html>'),
      );
      expect(WebsiteFaviconService.parseFaviconBytes(html404), isNull);
    });

    test('deduplicates concurrent in-flight lookups and caches results', () async {
      final png16 = _makeSolidPng(16, 16);
      final completer = Completer<Uint8List?>();
      var calls = 0;

      WebsiteFaviconService.debugFetcher = (host) {
        calls++;
        return completer.future;
      };

      final f1 = WebsiteFaviconService.resolveForHost('x.com');
      final f2 = WebsiteFaviconService.resolveForHost('x.com');
      expect(calls, 1);

      completer.complete(png16);
      final results = await Future.wait(<Future<FaviconAsset?>>[f1, f2]);
      expect(results[0], isNotNull);
      expect(results[1], isNotNull);
      expect(WebsiteFaviconService.cachedForHost('x.com'), isNotNull);

      // Subsequent lookup serves from cache without hitting debugFetcher again.
      final f3 = await WebsiteFaviconService.resolveForHost('x.com');
      expect(f3, isNotNull);
      expect(calls, 1);
    });
  });

  group('WebsiteFavicon widgets', () {
    testWidgets(
      'replaces default globe icon in Markdown URL chips and domain badges with real fetched icons',
      (tester) async {
        final png16 = _makeSolidPng(16, 16);
        final svgBytes = Uint8List.fromList(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><rect width="16" height="16" fill="#D64000"/></svg>',
          ),
        );
        final fetchedHosts = <String>[];
        WebsiteFaviconService.debugFetcher = (host) async {
          fetchedHosts.add(host);
          return switch (host) {
            'x.com' => png16,
            'reuters.com' => svgBytes,
            _ => null,
          };
        };

        await tester.pumpWidget(
          _wrap(
            const SingleChildScrollView(
              padding: EdgeInsets.all(16),
              child: PolyglotMarkdownView(
                data:
                    'Post: https://x.com/user/status/2122726005219737649\n\n'
                    '[Reuters story](https://www.reuters.com/world/example)\n\n'
                    'Local: [http://localhost:3000/preview](http://localhost:3000/preview)',
              ),
            ),
            dark: true,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(WebsiteFavicon), findsNWidgets(3));
        // Localhost must never trigger a network lookup.
        expect(fetchedHosts, containsAll(<String>['x.com', 'reuters.com']));
        expect(fetchedHosts, isNot(contains('localhost')));
        // x.com renders real raster Image, reuters.com renders real SvgPicture,
        // and localhost falls back cleanly to Icons.language_rounded.
        expect(find.byType(Image), findsOneWidget);
        expect(find.byType(SvgPicture), findsOneWidget);
        expect(find.byIcon(Icons.language_rounded), findsOneWidget);
      },
    );

    testWidgets(
      'applies dark-mode contrast backing only for transparent dark monochrome favicons',
      (tester) async {
        final png16 = _makeSolidPng(16, 16, r: 0, g: 0, b: 0);
        WebsiteFaviconService.seedCacheForTesting(
          'apple.com',
          FaviconAsset(
            bytes: png16,
            format: FaviconFormat.raster,
            needsLightBacking: true,
          ),
        );

        await tester.pumpWidget(
          _wrap(
            const Center(
              child: WebsiteFavicon(urlOrHost: 'https://apple.com', size: 14),
            ),
            dark: true,
          ),
        );
        await tester.pump();

        expect(find.byType(Image), findsOneWidget);
        final backing = tester.widget<ColoredBox>(
          find.descendant(
            of: find.byType(WebsiteFavicon),
            matching: find.byType(ColoredBox),
          ),
        );
        expect(backing.color, const Color(0xFFF2F4F8));
      },
    );

    testWidgets(
      'ToolCallRow search SOURCES chips render real favicons and fall back gracefully',
      (tester) async {
        final png16 = _makeSolidPng(16, 16);
        WebsiteFaviconService.debugFetcher = (host) async =>
            host == 'x.com' ? png16 : null;

        final entry = ToolCallEntry(
          id: 'tc-search',
          timestamp: DateTime(2026, 12, 6, 18, 0),
          toolCallId: 'search-1',
          title: 'Web search:',
          kind: 'search',
          status: ToolCallStatus.completed,
          rawInput: const <String, dynamic>{
            'variant': 'WebSearch',
            'backend': true,
          },
          rawOutput: const <String, dynamic>{
            'action': <String, dynamic>{
              'type': 'search',
              'query': 'breaking news',
              'sources': <Map<String, String>>[
                <String, String>{
                  'type': 'url',
                  'url': 'https://x.com/i/status/123',
                },
                <String, String>{
                  'type': 'url',
                  'url': 'https://no-icon.example.org/story',
                },
              ],
            },
          },
        );

        await tester.pumpWidget(
          _wrap(
            SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: ToolCallRow(entry: entry, workspacePath: '/workspace'),
            ),
            dark: true,
          ),
        );
        await tester.pumpAndSettle();

        // Expand the search row to inspect SOURCES chips.
        await tester.tap(find.byType(ToolCallRow));
        await tester.pumpAndSettle();

        expect(find.byType(WebsiteFavicon), findsNWidgets(2));
        // x.com resolved to Image, no-icon.example.org fell back to globe icon.
        expect(find.byType(Image), findsOneWidget);
        expect(find.byIcon(Icons.language_rounded), findsOneWidget);
      },
    );
  });
}
