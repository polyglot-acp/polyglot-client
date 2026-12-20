import 'dart:io';

/// Shared `dart:io` [HttpClient] factory that guards against unsupported
/// `socks://` / `socks4://` / `socks5://` / `socks5h://` proxy environment
/// variables.
///
/// Dart's [HttpClient.findProxyFromEnvironment] strips the `socks5h://` scheme
/// and emits `PROXY host:port`, causing `HttpClient` to send HTTP `CONNECT`
/// requests to a SOCKS5 port and fail. Filtering SOCKS schemes cleanly falls
/// back to `DIRECT` while preserving valid `http://` / `https://` proxies and
/// `NO_PROXY` rules.
///
/// Desktop hosts may override [defaultEnvironmentProvider] at startup (for
/// example, to supply a macOS login-shell environment) without coupling
/// `polyglot_core` to desktop process utilities (ADR 0011).
abstract final class PolyglotHttpClient {
  /// Optional process-wide default environment provider used when callers omit
  /// `environment` in [create] or [resolveProxy]. Defaults to
  /// [Platform.environment].
  static Map<String, String> Function() defaultEnvironmentProvider =
      _platformEnvironment;

  static Map<String, String> _platformEnvironment() => Platform.environment;

  static HttpClient create({
    Duration? connectionTimeout,
    Map<String, String>? environment,
    bool applyProxy = true,
    List<String> bypassDomains = const <String>[],
  }) {
    final client = HttpClient();
    if (connectionTimeout != null) {
      client.connectionTimeout = connectionTimeout;
    }
    client.findProxy = (Uri uri) => resolveProxy(
      uri,
      environment: environment,
      applyProxy: applyProxy,
      bypassDomains: bypassDomains,
    );
    return client;
  }

  /// Resolves a PAC-style proxy directive (`DIRECT` or `PROXY host:port`) for
  /// [uri] while respecting [applyProxy], [bypassDomains], and skipping SOCKS
  /// schemes that `dart:io` [HttpClient] cannot negotiate.
  static String resolveProxy(
    Uri uri, {
    Map<String, String>? environment,
    bool applyProxy = true,
    List<String> bypassDomains = const <String>[],
  }) {
    if (!applyProxy) return 'DIRECT';
    final host = uri.host.toLowerCase();
    if (host == '127.0.0.1' ||
        host == 'localhost' ||
        host == '::1' ||
        host.startsWith('127.')) {
      return 'DIRECT';
    }
    for (final rule in bypassDomains) {
      if (matchesBypassRule(host, rule)) {
        return 'DIRECT';
      }
    }
    final env = environment ?? defaultEnvironmentProvider();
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

  /// Matches [host] against a single bypass allowlist entry such as
  /// `192.0.2.10`, `*.internal.example`, `.internal.example`, or
  /// `internal.example`.
  static bool matchesBypassRule(String host, String rawRule) {
    final h = host.trim().toLowerCase();
    var r = rawRule.trim().toLowerCase();
    if (h.isEmpty || r.isEmpty) return false;
    if (r == '*') return true;
    // Strip optional scheme/path if user pasted a URL.
    final schemeIdx = r.indexOf('://');
    if (schemeIdx >= 0) {
      r = r.substring(schemeIdx + 3);
    }
    final slashIdx = r.indexOf('/');
    if (slashIdx >= 0) {
      r = r.substring(0, slashIdx);
    }
    if (r.startsWith('*.')) {
      final suffix = r.substring(2);
      return suffix.isNotEmpty && (h == suffix || h.endsWith('.$suffix'));
    }
    if (r.startsWith('.')) {
      final suffix = r.substring(1);
      return suffix.isNotEmpty && (h == suffix || h.endsWith('.$suffix'));
    }
    return h == r || h.endsWith('.$r');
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
