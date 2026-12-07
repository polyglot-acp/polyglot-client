import 'dart:io';

import 'process_runner.dart';

/// Shared `dart:io` [HttpClient] factory that guards against unsupported
/// `socks://` / `socks4://` / `socks5://` / `socks5h://` proxy environment
/// variables.
///
/// Dart's [HttpClient.findProxyFromEnvironment] strips the `socks5h://` scheme
/// and emits `PROXY host:port`, causing `HttpClient` to send HTTP `CONNECT`
/// requests to a SOCKS5 port and fail. Filtering SOCKS schemes cleanly falls
/// back to `DIRECT` while preserving valid `http://` / `https://` proxies and
/// `NO_PROXY` rules.
abstract final class PolyglotHttpClient {
  static HttpClient create({
    Duration? connectionTimeout,
    Map<String, String>? environment,
  }) {
    final client = HttpClient();
    if (connectionTimeout != null) {
      client.connectionTimeout = connectionTimeout;
    }
    client.findProxy = (Uri uri) => resolveProxy(uri, environment: environment);
    return client;
  }

  /// Resolves a PAC-style proxy directive (`DIRECT` or `PROXY host:port`) for
  /// [uri] while skipping SOCKS schemes that `dart:io` [HttpClient] cannot
  /// negotiate.
  static String resolveProxy(Uri uri, {Map<String, String>? environment}) {
    final host = uri.host.toLowerCase();
    if (host == '127.0.0.1' || host == 'localhost' || host == '::1') {
      return 'DIRECT';
    }
    final env = environment ?? DesktopShellEnvironment.effectiveEnvironment;
    final sanitized = <String, String>{};
    for (final MapEntry(:key, :value) in env.entries) {
      final upper = key.toUpperCase();
      if (upper == 'HTTP_PROXY' ||
          upper == 'HTTPS_PROXY' ||
          upper == 'ALL_PROXY') {
        if (_isUnsupportedProxyScheme(value)) continue;
      }
      sanitized[key] = value;
    }
    return HttpClient.findProxyFromEnvironment(uri, environment: sanitized);
  }

  static bool _isUnsupportedProxyScheme(String raw) {
    final lower = raw.trim().toLowerCase();
    return lower.startsWith('socks://') ||
        lower.startsWith('socks4://') ||
        lower.startsWith('socks4a://') ||
        lower.startsWith('socks5://') ||
        lower.startsWith('socks5h://');
  }
}
