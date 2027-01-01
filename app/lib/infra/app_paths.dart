import 'dart:io';

import 'package:path/path.dart' as p;

/// Resolves platform-standard storage directories for Polyglot.
final class AppPaths {
  const AppPaths({required this.appDataDir});

  /// Resolves the default user-scoped app data directory for the current OS.
  factory AppPaths.resolve({Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    final baseDir = _resolveBaseDir(env);
    return AppPaths(appDataDir: p.normalize(baseDir));
  }

  /// Root directory for Polyglot settings and local logs.
  final String appDataDir;

  /// Path to the persisted JSON settings file.
  String get settingsFilePath => p.join(appDataDir, 'settings.json');

  /// Path to the local SQLite database (`polyglot.db`, WAL mode).
  String get databaseFilePath => p.join(appDataDir, 'polyglot.db');

  /// Path to the directory for local diagnostic log files.
  String get logsDirPath => p.join(appDataDir, 'logs');

  /// Dedicated empty scratch directory passed as ACP `cwd` for folderless
  /// general-chat sessions (so agents never accidentally inspect `$HOME` or
  /// the app installation folder).
  String get scratchWorkspaceDirPath => p.join(appDataDir, 'scratch_workspace');

  /// Persistent user data directory for Polyglot's built-in desktop browser
  /// (`WebView2` on Windows / managed Chromium fallback).
  String get browserProfileDirPath => p.join(appDataDir, 'browser_profile');

  /// Dedicated persistent root cache directory for Polyglot's embedded CEF 149
  /// runtime (`root_cache_path`), kept separate from [browserProfileDirPath] to
  /// prevent `SingletonLock` contention and cross-major-version Chromium
  /// profile conflicts.
  String get cefBrowserProfileDirPath => p.join(appDataDir, 'cef_profile');

  /// Dedicated persistent user-data folder when launching Edge/Chrome with
  /// remote debugging (`--user-data-dir`) for consented CDP auth attachment.
  String get cdpBrowserProfileDirPath => p.join(appDataDir, 'cdp_browser_profile');

  /// Directory storing locally generated Computer Use helper setup scripts &
  /// diagnostic exports.
  String get computerUseDirPath => p.join(appDataDir, 'computer_use');

  /// Discovery metadata file (`0600` on POSIX) written while the loopback
  /// Local Control API server is running (`{host, port, baseUrl, mcpUrl, token}`).
  String get localApiDiscoveryFilePath => p.join(appDataDir, 'api.json');

  /// Persisted JSON history of recent composer prompts and inline `!`/`!!`
  /// shell commands for terminal-style `↑` / `↓` recall across restarts.
  String get composerHistoryFilePath => p.join(appDataDir, 'input_history.json');

  /// Directory storing user-authored hot-swappable YAML Web Chip plugins
  /// (`*.yaml` / `*.yml`) that customize per-site colors, gradients, bounding,
  /// and interactive card buttons.
  String get webChipPluginsDirPath => p.join(appDataDir, 'web_chip_plugins');

  /// User-level declarative lifecycle hook configuration (`ADR 0008 M3`).
  String get hooksConfigFilePath => p.join(appDataDir, 'hooks.json');

  /// Persisted trust approvals (normalized workspace path -> SHA-256 content
  /// digest) for repository-local `.polyglot/hooks.json` workspace hooks
  /// (`ADR 0008 §4`).
  String get hookTrustStoreFilePath => p.join(appDataDir, 'hook_trust.json');

  /// Persisted Desktop Ed25519 private identity seed (`0600` on POSIX,
  /// user-scoped protected storage on Windows) (`PLG-41`).
  String get peerIdentityFilePath => p.join(appDataDir, 'peer_identity.key');

  /// Persisted offline-verifiable [PeerTrustCache] JSON file synced from
  /// `GET /v1/devices/trusted-peers` (`PLG-41`).
  String get peerTrustCacheFilePath =>
      p.join(appDataDir, 'peer_trust_cache.json');

  /// Dedicated vault and runtime directory passed to the local
  /// `polyglot-keyring` sidecar (`--data-dir`) storing encrypted credentials,
  /// `.daemon.lock`, UDS sockets, and owner-only `loopback.token` (`PLG-9`).
  String get keyringDataDirPath => p.join(appDataDir, 'keyring');

  /// Ensures [appDataDir] exists on disk.
  Future<Directory> ensureAppDataDir() =>
      Directory(appDataDir).create(recursive: true);

  /// Resolves the current user's home directory, if available.
  static String? userHomeDir({Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    if (Platform.isWindows) {
      final profile = env['USERPROFILE'];
      if (profile != null && profile.isNotEmpty) return profile;
      final drive = env['HOMEDRIVE'];
      final path = env['HOMEPATH'];
      if (drive != null &&
          path != null &&
          drive.isNotEmpty &&
          path.isNotEmpty) {
        return p.join(drive, path);
      }
      return null;
    }
    final home = env['HOME'];
    return (home != null && home.isNotEmpty) ? home : null;
  }

  static String _resolveBaseDir(Map<String, String> env) {
    final override = env['POLYGLOT_APP_DATA_DIR']?.trim();
    if (override != null && override.isNotEmpty) {
      return override;
    }
    if (Platform.isWindows) {
      final appData = env['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        return p.join(appData, 'Polyglot');
      }
      final home = userHomeDir(environment: env) ?? Directory.current.path;
      return p.join(home, 'AppData', 'Roaming', 'Polyglot');
    }
    if (Platform.isMacOS) {
      final home = userHomeDir(environment: env) ?? Directory.current.path;
      return p.join(home, 'Library', 'Application Support', 'Polyglot');
    }
    final xdgConfig = env['XDG_CONFIG_HOME'];
    if (xdgConfig != null && xdgConfig.isNotEmpty) {
      return p.join(xdgConfig, 'polyglot');
    }
    final home = userHomeDir(environment: env) ?? Directory.current.path;
    return p.join(home, '.config', 'polyglot');
  }
}
