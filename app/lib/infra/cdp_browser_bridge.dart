import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'chromium_profile_importer.dart';
import 'http_client_factory.dart';

/// Scoped browser cookie held in memory for authenticated preview fetches.
@immutable
final class BrowserSessionCookie {
  const BrowserSessionCookie({
    required this.name,
    required this.value,
    required this.domain,
    this.path = '/',
    this.expires,
    this.secure = false,
    this.httpOnly = false,
    this.source = 'built_in_browser',
  });

  final String name;
  final String value;
  final String domain;
  final String path;
  final DateTime? expires;
  final bool secure;
  final bool httpOnly;
  final String source;

  /// Whether this cookie is still valid and matches [uri] per RFC 6265 rules.
  bool matchesUri(Uri uri, {DateTime? now}) {
    final ts = now ?? DateTime.now();
    if (expires != null && expires!.isBefore(ts)) return false;
    if (secure && uri.scheme.toLowerCase() != 'https') return false;

    final reqHost = uri.host.toLowerCase();
    final rawDom = domain.trim().toLowerCase();
    if (reqHost.isEmpty || rawDom.isEmpty) return false;
    final cleanDom = rawDom.startsWith('.') ? rawDom.substring(1) : rawDom;
    final hostMatches =
        reqHost == cleanDom ||
        (rawDom.startsWith('.') && reqHost.endsWith('.$cleanDom')) ||
        reqHost.endsWith('.$cleanDom');
    if (!hostMatches) return false;

    final reqPath = uri.path.isEmpty ? '/' : uri.path;
    final cookiePath = path.isEmpty ? '/' : path;
    if (cookiePath == '/') return true;
    return reqPath == cookiePath ||
        reqPath.startsWith(
          cookiePath.endsWith('/') ? cookiePath : '$cookiePath/',
        );
  }
}

/// Open page target discovered over a localhost Chrome/Edge CDP endpoint.
@immutable
final class CdpPageTarget {
  const CdpPageTarget({
    required this.id,
    required this.title,
    required this.url,
    this.webSocketDebuggerUrl,
  });

  final String id;
  final String title;
  final String url;
  final String? webSocketDebuggerUrl;
}

/// Diagnostic probe result for a localhost Chrome/Edge CDP endpoint.
@immutable
final class CdpProbeResult {
  const CdpProbeResult({
    required this.connected,
    required this.endpointUrl,
    this.browserVersion,
    this.webSocketDebuggerUrl,
    this.pages = const [],
    this.error,
  });

  final bool connected;
  final String endpointUrl;
  final String? browserVersion;
  final String? webSocketDebuggerUrl;
  final List<CdpPageTarget> pages;
  final String? error;
}

/// Sanctioned localhost Chrome DevTools Protocol (CDP) bridge for reusing
/// user-consented live Google Chrome (`chrome://inspect/#remote-debugging`)
/// or Microsoft Edge debug-profile sessions without touching encrypted cookie
/// files on disk.
final class CdpBrowserBridge {
  const CdpBrowserBridge();

  /// Validates that [endpointUrl] strictly targets loopback (`127.0.0.1`,
  /// `localhost`, or `::1`) so Polyglot never sends CDP traffic over a network.
  static Uri? parseLoopbackEndpoint(String endpointUrl) {
    final uri = Uri.tryParse(endpointUrl.trim());
    if (uri == null) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    final host = uri.host.toLowerCase();
    if (host != '127.0.0.1' && host != 'localhost' && host != '::1') {
      return null;
    }
    return uri;
  }

  /// Probes `/json/version` and `/json/list` on a localhost CDP endpoint.
  Future<CdpProbeResult> probe(
    String endpointUrl, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final base = parseLoopbackEndpoint(endpointUrl);
    if (base == null) {
      return CdpProbeResult(
        connected: false,
        endpointUrl: endpointUrl,
        error: 'CDP endpoint must use http://127.0.0.1:<port> or localhost.',
      );
    }

    final client = PolyglotHttpClient.create(connectionTimeout: timeout);
    try {
      final versionUri = base.replace(path: '/json/version');
      final versionReq = await client.getUrl(versionUri).timeout(timeout);
      final versionResp = await versionReq.close().timeout(timeout);
      if (versionResp.statusCode != 200) {
        return CdpProbeResult(
          connected: false,
          endpointUrl: endpointUrl,
          error: 'HTTP ${versionResp.statusCode} from /json/version',
        );
      }
      final versionText = await utf8.decodeStream(versionResp);
      final versionJson = jsonDecode(versionText);
      final browserVersion = versionJson is Map<String, Object?>
          ? versionJson['Browser'] as String?
          : null;
      final wsUrl = versionJson is Map<String, Object?>
          ? versionJson['webSocketDebuggerUrl'] as String?
          : null;

      final pages = <CdpPageTarget>[];
      try {
        final listUri = base.replace(path: '/json/list');
        final listReq = await client.getUrl(listUri).timeout(timeout);
        final listResp = await listReq.close().timeout(timeout);
        if (listResp.statusCode == 200) {
          final listJson = jsonDecode(await utf8.decodeStream(listResp));
          if (listJson is List<Object?>) {
            for (final item in listJson) {
              if (item is! Map<String, Object?>) continue;
              if ((item['type'] as String?) != 'page') continue;
              final url = (item['url'] as String?) ?? '';
              if (url.startsWith('devtools://')) continue;
              pages.add(
                CdpPageTarget(
                  id: (item['id'] as String?) ?? '',
                  title: (item['title'] as String?) ?? url,
                  url: url,
                  webSocketDebuggerUrl: item['webSocketDebuggerUrl'] as String?,
                ),
              );
            }
          }
        }
      } catch (_) {
        // Optional page listing; /json/version already succeeded.
      }

      return CdpProbeResult(
        connected: true,
        endpointUrl: endpointUrl,
        browserVersion: browserVersion,
        webSocketDebuggerUrl: wsUrl,
        pages: List<CdpPageTarget>.unmodifiable(pages),
      );
    } catch (error) {
      return CdpProbeResult(
        connected: false,
        endpointUrl: endpointUrl,
        error: 'No Edge/Chrome CDP listener found at $endpointUrl ($error)',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Queries scoped cookies from an active, user-consented localhost CDP browser
  /// using `Storage.getCookies` (browser-wide across all tabs) or
  /// `Network.getCookies` (URL-scoped page target).
  Future<List<BrowserSessionCookie>> fetchCookies(
    String endpointUrl, {
    Uri? targetUri,
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final probeResult = await probe(endpointUrl, timeout: timeout);
    if (!probeResult.connected) return const [];

    // Prefer an http(s) page target over `about:blank` / `chrome://newtab` when
    // falling back to page-level CDP commands.
    final pageTargetsWithWs = probeResult.pages
        .where((p) => (p.webSocketDebuggerUrl ?? '').isNotEmpty)
        .toList(growable: false);
    final preferredPageWs =
        pageTargetsWithWs
            .where(
              (p) =>
                  p.url.startsWith('http://') || p.url.startsWith('https://'),
            )
            .map((p) => p.webSocketDebuggerUrl!)
            .firstOrNull ??
        pageTargetsWithWs.map((p) => p.webSocketDebuggerUrl!).firstOrNull;
    final browserWs = probeResult.webSocketDebuggerUrl;

    if (targetUri != null && preferredPageWs != null) {
      final scoped = await _queryCookiesOverWebSocket(
        wsUrl: preferredPageWs,
        method: 'Network.getCookies',
        params: <String, Object?>{
          'urls': <String>[targetUri.toString()],
        },
        timeout: timeout,
      );
      if (scoped.isNotEmpty) return scoped;
    }

    // Browser-level `Storage.getCookies` returns cookies across all tabs/origins
    // in the user's browser profile, even when tab 0 is `about:blank` or newtab.
    if (browserWs != null && browserWs.isNotEmpty) {
      final all = await _queryCookiesOverWebSocket(
        wsUrl: browserWs,
        method: 'Storage.getCookies',
        params: const <String, Object?>{},
        timeout: timeout,
      );
      if (all.isNotEmpty) {
        return targetUri == null
            ? all
            : List<BrowserSessionCookie>.unmodifiable(
                all.where((c) => c.matchesUri(targetUri)),
              );
      }
    }

    if (preferredPageWs != null) {
      final pageAll = await _queryCookiesOverWebSocket(
        wsUrl: preferredPageWs,
        method: 'Storage.getCookies',
        params: const <String, Object?>{},
        timeout: timeout,
      );
      if (pageAll.isNotEmpty) {
        return targetUri == null
            ? pageAll
            : List<BrowserSessionCookie>.unmodifiable(
                pageAll.where((c) => c.matchesUri(targetUri)),
              );
      }
      final legacy = await _queryCookiesOverWebSocket(
        wsUrl: preferredPageWs,
        method: 'Network.getCookies',
        params: targetUri != null
            ? <String, Object?>{
                'urls': <String>[targetUri.toString()],
              }
            : const <String, Object?>{},
        timeout: timeout,
      );
      return legacy;
    }

    return const [];
  }

  Future<List<BrowserSessionCookie>> _queryCookiesOverWebSocket({
    required String wsUrl,
    required String method,
    required Map<String, Object?> params,
    required Duration timeout,
  }) async {
    WebSocket? socket;
    try {
      socket = await WebSocket.connect(wsUrl).timeout(timeout);
      final completer = Completer<Map<String, Object?>>();

      final sub = socket.listen(
        (dynamic raw) {
          if (completer.isCompleted || raw is! String) return;
          try {
            final decoded = jsonDecode(raw);
            if (decoded is Map<String, Object?> && decoded['id'] == 1) {
              completer.complete(decoded);
            }
          } catch (_) {}
        },
        onError: (Object err) {
          if (!completer.isCompleted) completer.completeError(err);
        },
      );

      socket.add(
        jsonEncode(<String, Object?>{
          'id': 1,
          'method': method,
          'params': params,
        }),
      );

      final response = await completer.future.timeout(timeout);
      await sub.cancel();

      final result = response['result'];
      final rawCookies = result is Map<String, Object?>
          ? result['cookies']
          : null;
      if (rawCookies is! List<Object?>) return const [];

      final cookies = <BrowserSessionCookie>[];
      for (final item in rawCookies) {
        if (item is! Map<String, Object?>) continue;
        final name = (item['name'] as String?) ?? '';
        final value = (item['value'] as String?) ?? '';
        final domain = (item['domain'] as String?) ?? '';
        if (name.isEmpty || domain.isEmpty) continue;
        final rawExpires = item['expires'];
        DateTime? expires;
        if (rawExpires is num && rawExpires > 0) {
          expires = DateTime.fromMillisecondsSinceEpoch(
            (rawExpires * 1000).round(),
            isUtc: true,
          ).toLocal();
        }
        cookies.add(
          BrowserSessionCookie(
            name: name,
            value: value,
            domain: domain,
            path: (item['path'] as String?) ?? '/',
            expires: expires,
            secure: item['secure'] == true,
            httpOnly: item['httpOnly'] == true,
            source: 'cdp',
          ),
        );
      }
      return List<BrowserSessionCookie>.unmodifiable(cookies);
    } catch (_) {
      return const [];
    } finally {
      try {
        await socket?.close();
      } catch (_) {}
    }
  }

  /// Launches Edge or Chrome with an isolated persistent Polyglot debug profile
  /// (`--remote-debugging-port=<port> --user-data-dir=<profileDir>`) so the
  /// user can sign in cleanly without modifying their daily-driver profile.
  Future<bool> launchDebugProfile({
    required ChromiumBrowserKind browser,
    required String userDataDir,
    int port = 9222,
    String? initialUrl,
    ChromiumProfileImporter? importer,
  }) async {
    final resolvedImporter = importer ?? ChromiumProfileImporter();
    final exe = resolvedImporter.resolveExecutablePath(browser);
    if (exe == null) return false;
    await Directory(userDataDir).create(recursive: true);

    final args = <String>[
      '--remote-debugging-port=$port',
      '--user-data-dir=$userDataDir',
      '--no-first-run',
      if (initialUrl != null && initialUrl.trim().isNotEmpty) initialUrl.trim(),
    ];
    try {
      await Process.start(exe, args, mode: ProcessStartMode.detached);
      return true;
    } catch (_) {
      return false;
    }
  }
}
