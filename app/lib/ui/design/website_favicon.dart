import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../../infra/http_client_factory.dart';
import 'polyglot_theme.dart';

/// Image format detected for a fetched website favicon.
enum FaviconFormat { raster, svg }

/// Validated, in-memory website favicon payload ready for rendering.
@immutable
final class FaviconAsset {
  const FaviconAsset({
    required this.bytes,
    required this.format,
    this.needsLightBacking = false,
    this.needsDarkBacking = false,
  });

  final Uint8List bytes;
  final FaviconFormat format;

  /// True when the icon is predominantly dark on a transparent background and
  /// needs a light pill backing to stay legible in dark mode.
  final bool needsLightBacking;

  /// True when the icon is predominantly light on a transparent background and
  /// needs a dark pill backing to stay legible in light mode.
  final bool needsDarkBacking;
}

final class _FaviconCacheEntry {
  const _FaviconCacheEntry({required this.asset, required this.cachedAt});

  final FaviconAsset? asset;
  final DateTime cachedAt;
}

/// Fetches, validates, and caches real website favicons by normalized public
/// host, with multi-provider fallback and strict private-host & test-mode
/// guards.
final class WebsiteFaviconService {
  WebsiteFaviconService._();

  static const int _maxCacheEntries = 256;
  static const int _maxPayloadBytes = 512 * 1024;
  static const Duration _negativeCacheTtl = Duration(minutes: 10);
  static const Duration _requestTimeout = Duration(seconds: 4);

  static final LinkedHashMap<String, _FaviconCacheEntry> _cache =
      LinkedHashMap<String, _FaviconCacheEntry>();
  static final Map<String, Future<FaviconAsset?>> _inFlight =
      <String, Future<FaviconAsset?>>{};
  static HttpClient? _httpClient;

  /// Optional test hook overriding network retrieval for a normalized host.
  @visibleForTesting
  static Future<Uint8List?> Function(String host)? debugFetcher;

  /// Clears caches and test overrides (intended for unit/widget tests).
  @visibleForTesting
  static void resetForTesting() {
    _cache.clear();
    _inFlight.clear();
    debugFetcher = null;
  }

  /// Directly inserts a resolved asset into the in-memory cache for tests.
  @visibleForTesting
  static void seedCacheForTesting(String host, FaviconAsset? asset) {
    final normalized = normalizePublicHost(host);
    if (normalized == null) return;
    _putCache(normalized, asset);
  }

  static bool get _isFlutterTest =>
      !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

  static final RegExp _hostCharsPattern = RegExp(r'^[a-z0-9.-]+$');
  static final RegExp _ipv4Pattern = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');
  static final RegExp _validTldPattern = RegExp(r'^([a-z]{2,}|xn--[a-z0-9-]+)$');
  static const Set<String> _blockedSuffixes = <String>{
    '.local',
    '.localhost',
    '.internal',
    '.lan',
    '.home',
    '.arpa',
    '.example',
    '.invalid',
    '.test',
  };
  static const Set<String> _multiPartPublicSuffixes = <String>{
    'ac.cn',
    'ac.jp',
    'ac.uk',
    'co.id',
    'co.il',
    'co.in',
    'co.jp',
    'co.kr',
    'co.nz',
    'co.th',
    'co.uk',
    'co.za',
    'com.au',
    'com.br',
    'com.cn',
    'com.hk',
    'com.mx',
    'com.my',
    'com.sg',
    'com.tr',
    'com.tw',
    'edu.au',
    'edu.cn',
    'edu.hk',
    'edu.tw',
    'gov.au',
    'gov.cn',
    'gov.hk',
    'gov.tw',
    'gov.uk',
    'ne.jp',
    'net.au',
    'net.cn',
    'or.jp',
    'org.au',
    'org.cn',
    'org.hk',
    'org.tw',
    'org.uk',
  };

  /// Returns the next parent public host for subdomain fallback (for example
  /// `ecs.console.aliyun.com` -> `console.aliyun.com` -> `aliyun.com`), or
  /// `null` when [host] is already at a registrable apex domain.
  static String? parentPublicHost(String host) {
    final labels = host.split('.');
    if (labels.length <= 2) return null;
    final parent = labels.sublist(1).join('.');
    if (_multiPartPublicSuffixes.contains(parent)) return null;
    if (!isPublicFaviconHost(parent)) return null;
    return parent;
  }

  /// Extracts and normalizes a public hostname suitable for favicon lookup, or
  /// returns `null` for private, local, IP-literal, or non-HTTP(S) inputs.
  static String? normalizePublicHost(String urlOrHost) {
    final trimmed = urlOrHost.trim();
    if (trimmed.isEmpty) return null;

    Uri? uri;
    if (trimmed.contains('://')) {
      uri = Uri.tryParse(trimmed);
      if (uri == null) return null;
      final scheme = uri.scheme.toLowerCase();
      if (scheme != 'http' && scheme != 'https') return null;
    } else if (trimmed.contains(':')) {
      // Reject non-http schemes like `mailto:foo@bar.com` or raw IPv6 literals,
      // while allowing `host:port/path`.
      final colonIdx = trimmed.indexOf(':');
      final beforeColon = trimmed.substring(0, colonIdx);
      final afterColon = trimmed.substring(colonIdx + 1);
      final looksLikeHostPort =
          beforeColon.contains('.') &&
          RegExp(r'^\d+(/|$)').hasMatch(afterColon);
      if (!looksLikeHostPort) return null;
      uri = Uri.tryParse('https://$trimmed');
    } else {
      uri = Uri.tryParse('https://$trimmed');
    }

    var host = (uri?.host ?? '').trim().toLowerCase();
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    if (host.startsWith('www.') && host.split('.').length >= 3) {
      host = host.substring(4);
    }
    if (!isPublicFaviconHost(host)) return null;
    return host;
  }

  /// Returns whether [host] is a valid, public DNS hostname (not localhost,
  /// raw IP, single-label intranet host, or reserved local suffix).
  static bool isPublicFaviconHost(String host) {
    if (host.isEmpty || host.length > 253) return false;
    if (!_hostCharsPattern.hasMatch(host)) return false;
    if (host.startsWith('.') || host.endsWith('.') || host.contains('..')) {
      return false;
    }
    if (!host.contains('.')) return false;
    if (host == 'localhost' || _ipv4Pattern.hasMatch(host)) return false;
    for (final suffix in _blockedSuffixes) {
      if (host.endsWith(suffix)) return false;
    }
    final labels = host.split('.');
    if (labels.length < 2) return false;
    for (final label in labels) {
      if (label.isEmpty ||
          label.length > 63 ||
          label.startsWith('-') ||
          label.endsWith('-')) {
        return false;
      }
    }
    final tld = labels.last;
    return _validTldPattern.hasMatch(tld);
  }

  /// Synchronous cache read so already-resolved favicons paint on frame 0 with
  /// zero flicker or loading flash.
  static FaviconAsset? cachedForHost(String host) {
    final entry = _readCacheEntry(host);
    return entry?.asset;
  }

  /// Resolves the favicon for a normalized public [host], reusing cache entries
  /// and deduplicating concurrent in-flight requests for the same host.
  static Future<FaviconAsset?> resolveForHost(String host) {
    if (!isPublicFaviconHost(host)) return Future<FaviconAsset?>.value(null);

    final cached = _readCacheEntry(host);
    if (cached != null) {
      return Future<FaviconAsset?>.value(cached.asset);
    }

    final existing = _inFlight[host];
    if (existing != null) return existing;

    final fetcher = debugFetcher;
    if (fetcher != null) {
      final future = _resolveWithCustomFetcher(host, fetcher);
      _inFlight[host] = future;
      return future;
    }

    if (_isFlutterTest || kIsWeb) {
      return Future<FaviconAsset?>.value(null);
    }

    final future = _resolveFromNetwork(host);
    _inFlight[host] = future;
    return future;
  }

  static Future<FaviconAsset?> _resolveWithCustomFetcher(
    String host,
    Future<Uint8List?> Function(String host) fetcher,
  ) async {
    try {
      final raw = await fetcher(host);
      var asset = raw == null ? null : parseFaviconBytes(raw);
      if (asset == null) {
        final parent = parentPublicHost(host);
        if (parent != null) {
          asset = await resolveForHost(parent);
        }
      }
      _putCache(host, asset);
      return asset;
    } catch (_) {
      _putCache(host, null);
      return null;
    } finally {
      unawaited(_inFlight.remove(host));
    }
  }

  static Future<FaviconAsset?> _resolveFromNetwork(String host) async {
    try {
      var asset = await _fetchAcrossProviders(host);
      if (asset == null) {
        final parent = parentPublicHost(host);
        if (parent != null) {
          asset = await resolveForHost(parent);
        }
      }
      _putCache(host, asset);
      return asset;
    } catch (_) {
      _putCache(host, null);
      return null;
    } finally {
      unawaited(_inFlight.remove(host));
    }
  }

  static _FaviconCacheEntry? _readCacheEntry(String host) {
    final entry = _cache.remove(host);
    if (entry == null) return null;
    if (entry.asset == null &&
        DateTime.now().difference(entry.cachedAt) > _negativeCacheTtl) {
      return null;
    }
    // Refresh LRU recency.
    _cache[host] = entry;
    return entry;
  }

  static void _putCache(String host, FaviconAsset? asset) {
    _cache.remove(host);
    _cache[host] = _FaviconCacheEntry(asset: asset, cachedAt: DateTime.now());
    while (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  static HttpClient _sharedClient() {
    final existing = _httpClient;
    if (existing != null) return existing;
    final client = PolyglotHttpClient.create(connectionTimeout: _requestTimeout)
      ..idleTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 6
      ..userAgent = 'Polyglot/1.0';
    _httpClient = client;
    return client;
  }

  static List<Uri> _candidateUris(String host) {
    final queryHost = Uri.encodeQueryComponent(host);
    final pathHost = Uri.encodeComponent(host);
    return <Uri>[
      // 1. Google S2: fast, crisp 64px PNGs; returns HTTP 404 when unavailable.
      Uri.parse(
        'https://www.google.com/s2/favicons?domain=$queryHost&sz=64',
      ),
      // 2. Icon Horse: crisp vector/high-DPI PNGs; exposes X-Icon-Fallback.
      Uri.parse('https://icon.horse/icon/$pathHost'),
      // 3. Yandex Favicon v2: resilient secondary mirror; tiny 1x1 placeholders
      //    are rejected automatically by PNG IHDR dimension validation.
      Uri.parse('https://favicon.yandex.net/favicon/v2/https://$pathHost?size=32'),
      // 4. Direct origin fallbacks.
      Uri.parse('https://$host/apple-touch-icon.png'),
      Uri.parse('https://$host/favicon.svg'),
      Uri.parse('https://$host/favicon.ico'),
    ];
  }

  static Future<FaviconAsset?> _fetchAcrossProviders(String host) async {
    final client = _sharedClient();
    for (final uri in _candidateUris(host)) {
      final candidate = await _tryFetchSingle(client, uri);
      if (candidate != null) return candidate;
    }
    return null;
  }

  static Future<FaviconAsset?> _tryFetchSingle(
    HttpClient client,
    Uri uri,
  ) async {
    HttpClientRequest? request;
    try {
      request = await client.getUrl(uri).timeout(_requestTimeout);
      request.followRedirects = true;
      request.maxRedirects = 4;
      request.headers.set(
        HttpHeaders.acceptHeader,
        'image/png,image/svg+xml,image/webp,image/jpeg,image/gif,image/x-icon,*/*;q=0.5',
      );
      final response = await request.close().timeout(_requestTimeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().timeout(
          const Duration(milliseconds: 300),
          onTimeout: () {},
        );
        return null;
      }

      // Reject synthetic letter-monogram fallbacks from icon.horse so we fall
      // through to real site icons or our clean Aerospace globe fallback.
      final fallbackHeader = response.headers.value('x-icon-fallback');
      if (fallbackHeader != null && fallbackHeader.toLowerCase() == 'true') {
        await response.drain<void>().timeout(
          const Duration(milliseconds: 300),
          onTimeout: () {},
        );
        return null;
      }

      final bytes = await _readBoundedBytes(response);
      if (bytes == null) return null;

      final parsed = parseFaviconBytes(bytes);
      if (parsed == null) return null;

      if (parsed.format == FaviconFormat.raster) {
        return await _validateAndMeasureRaster(parsed);
      }
      return parsed;
    } catch (_) {
      try {
        request?.abort();
      } catch (_) {}
      return null;
    }
  }

  static Future<Uint8List?> _readBoundedBytes(
    HttpClientResponse response,
  ) async {
    final contentLength = response.contentLength;
    if (contentLength > _maxPayloadBytes) {
      await response.drain<void>().timeout(
        const Duration(milliseconds: 300),
        onTimeout: () {},
      );
      return null;
    }
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in response.timeout(_requestTimeout)) {
      total += chunk.length;
      if (total > _maxPayloadBytes) return null;
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// Validates image magic bytes, filters tiny 1x1 placeholders, and extracts
  /// embedded PNG frames from `.ico` containers so Flutter's decoder never sees
  /// HTML error pages or unsupported ICO/BMP wrappers.
  static FaviconAsset? parseFaviconBytes(
    Uint8List bytes, {
    bool rejectTinyPlaceholders = true,
  }) {
    if (bytes.isEmpty || bytes.length > _maxPayloadBytes) return null;

    // 1. PNG
    if (_isPng(bytes)) {
      if (rejectTinyPlaceholders && !_hasMinPngDimensions(bytes, 8)) {
        return null;
      }
      return FaviconAsset(bytes: bytes, format: FaviconFormat.raster);
    }

    // 2. ICO container — extract highest-resolution embedded PNG, or decode
    //    uncompressed 32-bit/24-bit DIB frames into lossless RGBA PNG.
    if (_isIco(bytes)) {
      final minDim = rejectTinyPlaceholders ? 8 : 1;
      final extractedPng =
          _extractLargestPngFromIco(bytes, minDimension: minDim) ??
          _decodeLargestBmpFromIco(bytes, minDimension: minDim);
      if (extractedPng == null) return null;
      return FaviconAsset(bytes: extractedPng, format: FaviconFormat.raster);
    }

    // 3. JPEG
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return FaviconAsset(bytes: bytes, format: FaviconFormat.raster);
    }

    // 4. WebP (`RIFF....WEBP`)
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return FaviconAsset(bytes: bytes, format: FaviconFormat.raster);
    }

    // 5. GIF (`GIF87a` / `GIF89a`)
    if (bytes.length >= 10 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38 &&
        (bytes[4] == 0x37 || bytes[4] == 0x39) &&
        bytes[5] == 0x61) {
      if (rejectTinyPlaceholders) {
        final w = bytes[6] | (bytes[7] << 8);
        final h = bytes[8] | (bytes[9] << 8);
        if (w < 8 || h < 8) return null;
      }
      return FaviconAsset(bytes: bytes, format: FaviconFormat.raster);
    }

    // 6. BMP (`BM`)
    if (bytes.length >= 26 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
      return FaviconAsset(bytes: bytes, format: FaviconFormat.raster);
    }

    // 7. SVG
    if (_looksLikeSvg(bytes)) {
      return FaviconAsset(bytes: bytes, format: FaviconFormat.svg);
    }

    return null;
  }

  static bool _isPng(Uint8List bytes) =>
      bytes.length >= 24 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A;

  static bool _hasMinPngDimensions(Uint8List bytes, int minDim) {
    if (bytes.length < 24) return false;
    final width =
        (bytes[16] << 24) | (bytes[17] << 16) | (bytes[18] << 8) | bytes[19];
    final height =
        (bytes[20] << 24) | (bytes[21] << 16) | (bytes[22] << 8) | bytes[23];
    return width >= minDim && height >= minDim;
  }

  static bool _isIco(Uint8List bytes) =>
      bytes.length >= 22 &&
      bytes[0] == 0x00 &&
      bytes[1] == 0x00 &&
      bytes[2] == 0x01 &&
      bytes[3] == 0x00;

  static Uint8List? _extractLargestPngFromIco(
    Uint8List bytes, {
    required int minDimension,
  }) {
    final count = bytes[4] | (bytes[5] << 8);
    if (count <= 0 || count > 64) return null;

    Uint8List? bestPng;
    var bestArea = -1;

    for (var i = 0; i < count; i++) {
      final entryOffset = 6 + (i * 16);
      if (entryOffset + 16 > bytes.length) break;

      final sizeInBytes =
          bytes[entryOffset + 8] |
          (bytes[entryOffset + 9] << 8) |
          (bytes[entryOffset + 10] << 16) |
          (bytes[entryOffset + 11] << 24);
      final imageOffset =
          bytes[entryOffset + 12] |
          (bytes[entryOffset + 13] << 8) |
          (bytes[entryOffset + 14] << 16) |
          (bytes[entryOffset + 15] << 24);

      if (sizeInBytes < 24 ||
          imageOffset < 6 ||
          imageOffset + sizeInBytes > bytes.length) {
        continue;
      }

      final slice = Uint8List.sublistView(
        bytes,
        imageOffset,
        imageOffset + sizeInBytes,
      );
      if (!_isPng(slice)) continue;
      if (!_hasMinPngDimensions(slice, minDimension)) continue;

      final w =
          (slice[16] << 24) | (slice[17] << 16) | (slice[18] << 8) | slice[19];
      final h =
          (slice[20] << 24) | (slice[21] << 16) | (slice[22] << 8) | slice[23];
      final area = w * h;
      if (area > bestArea) {
        bestArea = area;
        bestPng = Uint8List.fromList(slice);
      }
    }
    return bestPng;
  }

  static int _readU16Le(Uint8List b, int offset) =>
      b[offset] | (b[offset + 1] << 8);

  static int _readU32Le(Uint8List b, int offset) =>
      b[offset] |
      (b[offset + 1] << 8) |
      (b[offset + 2] << 16) |
      (b[offset + 3] << 24);

  static int _readI32Le(Uint8List b, int offset) {
    final v = _readU32Le(b, offset);
    return v >= 0x80000000 ? v - 0x100000000 : v;
  }

  /// Decodes the largest valid uncompressed 32-bit BGRA or 24-bit BGR DIB frame
  /// inside an `.ico` container into a standard RGBA PNG byte buffer so Flutter
  /// decodes classic Windows favicons (such as `aliyun.com/favicon.ico`).
  static Uint8List? _decodeLargestBmpFromIco(
    Uint8List bytes, {
    required int minDimension,
  }) {
    final count = _readU16Le(bytes, 4);
    if (count <= 0 || count > 64) return null;

    Uint8List? bestPng;
    var bestArea = -1;

    for (var i = 0; i < count; i++) {
      final entryOffset = 6 + (i * 16);
      if (entryOffset + 16 > bytes.length) break;

      final sizeInBytes = _readU32Le(bytes, entryOffset + 8);
      final imageOffset = _readU32Le(bytes, entryOffset + 12);
      if (sizeInBytes <= 40 ||
          imageOffset < 6 ||
          imageOffset + sizeInBytes > bytes.length) {
        continue;
      }

      final slice = Uint8List.sublistView(
        bytes,
        imageOffset,
        imageOffset + sizeInBytes,
      );
      if (_isPng(slice)) continue;

      final biSize = _readU32Le(slice, 0);
      if (biSize != 40) continue;

      final rawWidth = _readI32Le(slice, 4);
      final rawHeight = _readI32Le(slice, 8);
      final planes = _readU16Le(slice, 12);
      final bpp = _readU16Le(slice, 14);
      final compression = _readU32Le(slice, 16);

      if (planes != 1 || compression != 0 || (bpp != 32 && bpp != 24)) {
        continue;
      }
      final width = rawWidth;
      final topDown = rawHeight < 0;
      final height = rawHeight.abs() ~/ 2;
      if (width < minDimension ||
          height < minDimension ||
          width > 256 ||
          height > 256) {
        continue;
      }

      final xorRowStride = ((width * bpp + 31) ~/ 32) * 4;
      final xorSize = xorRowStride * height;
      final pixelOffset = biSize;
      if (pixelOffset + xorSize > slice.length) continue;

      final andRowStride = ((width + 31) ~/ 32) * 4;
      final andOffset = pixelOffset + xorSize;
      final hasAndMask = andOffset + (andRowStride * height) <= slice.length;

      final rgba = Uint8List(width * height * 4);
      var anyNonZeroAlpha = false;
      for (var y = 0; y < height; y++) {
        final srcY = topDown ? y : (height - 1 - y);
        final srcRow = pixelOffset + (srcY * xorRowStride);
        final dstRow = y * width * 4;
        for (var x = 0; x < width; x++) {
          final dstIdx = dstRow + (x * 4);
          if (bpp == 32) {
            final srcIdx = srcRow + (x * 4);
            final a = slice[srcIdx + 3];
            if (a != 0) anyNonZeroAlpha = true;
            rgba[dstIdx] = slice[srcIdx + 2];
            rgba[dstIdx + 1] = slice[srcIdx + 1];
            rgba[dstIdx + 2] = slice[srcIdx];
            rgba[dstIdx + 3] = a;
          } else {
            final srcIdx = srcRow + (x * 3);
            rgba[dstIdx] = slice[srcIdx + 2];
            rgba[dstIdx + 1] = slice[srcIdx + 1];
            rgba[dstIdx + 2] = slice[srcIdx];
            rgba[dstIdx + 3] = 0xFF;
          }
        }
      }

      // Apply 1-bit AND transparency mask for 24-bit DIBs or legacy 32-bit DIBs
      // that leave the alpha channel zeroed.
      if (bpp == 24 || !anyNonZeroAlpha) {
        for (var y = 0; y < height; y++) {
          final srcY = topDown ? y : (height - 1 - y);
          final maskRow = andOffset + (srcY * andRowStride);
          final dstRow = y * width * 4;
          for (var x = 0; x < width; x++) {
            final transparent =
                hasAndMask &&
                ((slice[maskRow + (x >> 3)] >> (7 - (x & 7))) & 1) != 0;
            rgba[dstRow + (x * 4) + 3] = transparent ? 0x00 : 0xFF;
          }
        }
      }

      final area = width * height;
      if (area > bestArea) {
        bestArea = area;
        bestPng = _encodeRgbaPng(width, height, rgba);
      }
    }
    return bestPng;
  }

  static Uint8List _encodeRgbaPng(int width, int height, Uint8List rgba) {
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

    final rawRows = BytesBuilder(copy: false);
    final rowLen = width * 4;
    for (var y = 0; y < height; y++) {
      rawRows.addByte(0); // PNG filter type 0 (None)
      rawRows.add(Uint8List.sublistView(rgba, y * rowLen, (y + 1) * rowLen));
    }

    final ihdr = BytesBuilder();
    writeU32Be(ihdr, width);
    writeU32Be(ihdr, height);
    ihdr.add(const <int>[8, 6, 0, 0, 0]); // 8-bit RGBA

    final png = BytesBuilder(copy: false);
    png.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    writeChunk(png, 'IHDR', ihdr.toBytes());
    writeChunk(png, 'IDAT', zlib.encode(rawRows.toBytes()));
    writeChunk(png, 'IEND', const <int>[]);
    return png.toBytes();
  }

  static bool _looksLikeSvg(Uint8List bytes) {
    final previewLen = bytes.length < 512 ? bytes.length : 512;
    final head = utf8
        .decode(bytes.sublist(0, previewLen), allowMalformed: true)
        .replaceFirst('\uFEFF', '')
        .trimLeft()
        .toLowerCase();
    if (head.isEmpty) return false;
    if (head.startsWith('<!doctype html') || head.startsWith('<html')) {
      return false;
    }
    if (head.startsWith('<svg')) return true;
    if (head.startsWith('<?xml') || head.startsWith('<!--')) {
      return head.contains('<svg');
    }
    return false;
  }

  /// Decodes raster bytes once through Flutter's native codec to guarantee
  /// valid image data, reject tiny placeholders, and detect transparent
  /// dark/light monochrome icons that benefit from a contrast backing pill.
  static Future<FaviconAsset?> _validateAndMeasureRaster(
    FaviconAsset asset,
  ) async {
    ui.Codec? codec;
    ui.Image? image;
    try {
      codec = await ui
          .instantiateImageCodec(asset.bytes)
          .timeout(const Duration(seconds: 2));
      final frame = await codec.getNextFrame().timeout(
        const Duration(seconds: 2),
      );
      image = frame.image;
      if (image.width < 8 || image.height < 8) {
        return null;
      }
      final byteData = await image
          .toByteData(format: ui.ImageByteFormat.rawRgba)
          .timeout(const Duration(seconds: 1));
      if (byteData == null) return asset;

      final rgba = byteData.buffer.asUint8List();
      final totalPixels = rgba.length ~/ 4;
      if (totalPixels == 0) return asset;

      final stride = totalPixels > 1024 ? (totalPixels ~/ 512) : 1;
      var sampled = 0;
      var transparentCount = 0;
      var opaqueCount = 0;
      var lumSum = 0.0;

      for (var p = 0; p < totalPixels; p += stride) {
        final i = p * 4;
        final a = rgba[i + 3];
        sampled++;
        if (a < 32) {
          transparentCount++;
        } else if (a >= 128) {
          opaqueCount++;
          final r = rgba[i] / 255.0;
          final g = rgba[i + 1] / 255.0;
          final b = rgba[i + 2] / 255.0;
          lumSum += 0.299 * r + 0.587 * g + 0.114 * b;
        }
      }

      if (sampled == 0 || opaqueCount == 0) return null;
      final transparentRatio = transparentCount / sampled;
      final avgLum = lumSum / opaqueCount;
      final needsLightBacking = transparentRatio > 0.12 && avgLum < 0.22;
      final needsDarkBacking = transparentRatio > 0.12 && avgLum > 0.85;

      return FaviconAsset(
        bytes: asset.bytes,
        format: asset.format,
        needsLightBacking: needsLightBacking,
        needsDarkBacking: needsDarkBacking,
      );
    } catch (_) {
      return null;
    } finally {
      image?.dispose();
      codec?.dispose();
    }
  }
}

/// Renders a real website favicon for [urlOrHost] whenever available, falling
/// back seamlessly to [fallbackIcon] while loading, offline, or for local/
/// private URLs.
final class WebsiteFavicon extends StatefulWidget {
  const WebsiteFavicon({
    super.key,
    required this.urlOrHost,
    this.size = 13,
    this.borderRadius = 3,
    this.fallbackIcon = Icons.language_rounded,
    this.fallbackColor,
    this.fallbackWidget,
  });

  final String urlOrHost;
  final double size;
  final double borderRadius;
  final IconData fallbackIcon;
  final Color? fallbackColor;
  final Widget? fallbackWidget;

  @override
  State<WebsiteFavicon> createState() => _WebsiteFaviconState();
}

final class _WebsiteFaviconState extends State<WebsiteFavicon> {
  String? _host;
  FaviconAsset? _asset;
  bool _decodeFailed = false;

  @override
  void initState() {
    super.initState();
    _syncHost();
  }

  @override
  void didUpdateWidget(covariant WebsiteFavicon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.urlOrHost != widget.urlOrHost) {
      _syncHost();
    }
  }

  void _syncHost() {
    final host = WebsiteFaviconService.normalizePublicHost(widget.urlOrHost);
    _host = host;
    _decodeFailed = false;

    if (host == null) {
      _asset = null;
      return;
    }

    final cached = WebsiteFaviconService.cachedForHost(host);
    _asset = cached;
    if (cached != null) return;

    unawaited(_loadHost(host));
  }

  Future<void> _loadHost(String host) async {
    final resolved = await WebsiteFaviconService.resolveForHost(host);
    if (!mounted || _host != host) return;
    if (resolved != null) {
      setState(() {
        _asset = resolved;
        _decodeFailed = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final resolvedFallbackColor = widget.fallbackColor ?? colors.textMuted;
    final fallback =
        widget.fallbackWidget ??
        Icon(
          widget.fallbackIcon,
          size: widget.size,
          color: resolvedFallbackColor,
        );

    final asset = _asset;
    if (asset == null || _decodeFailed) {
      return fallback;
    }

    final isDark = context.isDark;
    final showLightBacking = isDark && asset.needsLightBacking;
    final showDarkBacking = !isDark && asset.needsDarkBacking;
    final hasBacking = showLightBacking || showDarkBacking;
    final iconSize = hasBacking
        ? (widget.size - 2.0).clamp(6.0, widget.size)
        : widget.size;

    Widget imageWidget;
    if (asset.format == FaviconFormat.svg) {
      imageWidget = SvgPicture.memory(
        asset.bytes,
        width: iconSize,
        height: iconSize,
        fit: BoxFit.contain,
        placeholderBuilder: (_) => fallback,
        errorBuilder: (_, _, _) {
          if (!_decodeFailed) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && !_decodeFailed) {
                setState(() => _decodeFailed = true);
              }
            });
          }
          return fallback;
        },
      );
    } else {
      imageWidget = Image.memory(
        asset.bytes,
        width: iconSize,
        height: iconSize,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) {
          if (!_decodeFailed) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && !_decodeFailed) {
                setState(() => _decodeFailed = true);
              }
            });
          }
          return fallback;
        },
      );
    }

    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: hasBacking
            ? ColoredBox(
                color: showLightBacking
                    ? const Color(0xFFF2F4F8)
                    : const Color(0xFF1A1E29),
                child: Center(child: imageWidget),
              )
            : Center(child: imageWidget),
      ),
    );
  }
}
