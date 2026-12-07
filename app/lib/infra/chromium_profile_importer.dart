import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// Supported Chromium-family desktop browsers for consented profile import.
enum ChromiumBrowserKind {
  edge('edge', 'Microsoft Edge'),
  chrome('chrome', 'Google Chrome');

  const ChromiumBrowserKind(this.id, this.displayName);

  final String id;
  final String displayName;
}

/// Metadata for a single discovered Microsoft Edge or Google Chrome profile.
@immutable
final class ChromiumProfileInfo {
  const ChromiumProfileInfo({
    required this.browser,
    required this.profileDirName,
    required this.profilePath,
    required this.displayName,
    this.userEmail,
    this.hasBookmarks = false,
    this.hasHistory = false,
    this.hasCookiesDb = false,
    this.appBoundEncryptionDetected = false,
  });

  final ChromiumBrowserKind browser;
  final String profileDirName;
  final String profilePath;
  final String displayName;
  final String? userEmail;
  final bool hasBookmarks;
  final bool hasHistory;
  final bool hasCookiesDb;

  /// True on Windows when Chromium `Local State` carries
  /// `os_crypt.app_bound_encrypted_key` (`v20` ABE), which intentionally
  /// blocks third-party processes from decrypting raw disk cookies.
  final bool appBoundEncryptionDetected;

  String get uniqueKey => '${browser.id}:$profileDirName';
}

/// Summary of an installed Edge or Chrome browser root and its user profiles.
@immutable
final class ChromiumBrowserInstallation {
  const ChromiumBrowserInstallation({
    required this.browser,
    required this.userDataDir,
    required this.executablePath,
    required this.profiles,
    required this.appBoundEncryptionDetected,
    this.accessDenied = false,
  });

  final ChromiumBrowserKind browser;
  final String userDataDir;
  final String? executablePath;
  final List<ChromiumProfileInfo> profiles;
  final bool appBoundEncryptionDetected;

  /// True when the OS (e.g. macOS TCC) denied reading `Local State` or profile
  /// files inside [userDataDir] (`EPERM` / `EACCES`).
  final bool accessDenied;

  bool get isAvailable =>
      profiles.isNotEmpty || executablePath != null || accessDenied;
}

/// Bookmark entry imported (read-only, with explicit user consent) from Edge or Chrome.
@immutable
final class ImportedBookmark {
  const ImportedBookmark({
    required this.title,
    required this.url,
    required this.folderPath,
    required this.sourceBrowser,
  });

  final String title;
  final String url;
  final String folderPath;
  final ChromiumBrowserKind sourceBrowser;
}

/// History entry imported (read-only snapshot, with explicit user consent) from Edge or Chrome.
@immutable
final class ImportedHistoryItem {
  const ImportedHistoryItem({
    required this.url,
    required this.title,
    required this.visitCount,
    required this.lastVisited,
    required this.sourceBrowser,
  });

  final String url;
  final String title;
  final int visitCount;
  final DateTime? lastVisited;
  final ChromiumBrowserKind sourceBrowser;
}

/// Result of a consented read-only import from an Edge or Chrome profile.
@immutable
final class ChromiumProfileImportResult {
  const ChromiumProfileImportResult({
    required this.profile,
    required this.bookmarks,
    required this.history,
    required this.importedAt,
    this.warnings = const [],
  });

  final ChromiumProfileInfo profile;
  final List<ImportedBookmark> bookmarks;
  final List<ImportedHistoryItem> history;
  final DateTime importedAt;
  final List<String> warnings;
}

/// Read-only, explicit-consent importer for Microsoft Edge & Google Chrome
/// profile metadata, bookmarks, and browsing history on Windows and macOS.
///
/// Security contract:
/// - **Never** decrypts raw `Cookies` or `Login Data` SQLite databases from
///   disk (modern Windows Chrome 127+ / Edge 130+ enforce App-Bound Encryption
///   `v20`, and macOS guards them via Keychain).
/// - Always copies `History` (+ optional `-wal` / `-shm`) to an isolated temp
///   file before opening with `SQLITE_OPEN_READONLY` so active browser locks
///   never interfere with the user's running browser.
final class ChromiumProfileImporter {
  ChromiumProfileImporter({
    Map<ChromiumBrowserKind, String>? customUserDataDirs,
    Map<ChromiumBrowserKind, String?>? customExecutablePaths,
  }) : _customUserDataDirs = customUserDataDirs == null
           ? null
           : Map<ChromiumBrowserKind, String>.unmodifiable(customUserDataDirs),
       _customExecutablePaths = customExecutablePaths == null
           ? null
           : Map<ChromiumBrowserKind, String?>.unmodifiable(
               customExecutablePaths,
             );

  final Map<ChromiumBrowserKind, String>? _customUserDataDirs;
  final Map<ChromiumBrowserKind, String?>? _customExecutablePaths;

  /// Chromium WebKit epoch offset between 1601-01-01 and Unix 1970-01-01 in µs.
  static const int _webkitEpochOffsetMicros = 11644473600000000;

  /// Resolves the platform-standard User Data directory for [browser].
  String? resolveUserDataDir(
    ChromiumBrowserKind browser, {
    Map<String, String>? environment,
  }) {
    final override = _customUserDataDirs?[browser];
    if (override != null && override.isNotEmpty) return override;
    final env = environment ?? Platform.environment;

    if (Platform.isWindows) {
      final localAppData = env['LOCALAPPDATA'];
      if (localAppData == null || localAppData.isEmpty) return null;
      return switch (browser) {
        ChromiumBrowserKind.edge => p.join(
          localAppData,
          'Microsoft',
          'Edge',
          'User Data',
        ),
        ChromiumBrowserKind.chrome => p.join(
          localAppData,
          'Google',
          'Chrome',
          'User Data',
        ),
      };
    }

    if (Platform.isMacOS) {
      final home = env['HOME'];
      if (home == null || home.isEmpty) return null;
      return switch (browser) {
        ChromiumBrowserKind.edge => p.join(
          home,
          'Library',
          'Application Support',
          'Microsoft Edge',
        ),
        ChromiumBrowserKind.chrome => p.join(
          home,
          'Library',
          'Application Support',
          'Google',
          'Chrome',
        ),
      };
    }

    final home = env['HOME'];
    if (home == null || home.isEmpty) return null;
    return switch (browser) {
      ChromiumBrowserKind.edge => p.join(home, '.config', 'microsoft-edge'),
      ChromiumBrowserKind.chrome => p.join(home, '.config', 'google-chrome'),
    };
  }

  /// Locates the native Edge or Chrome binary on disk, if installed.
  String? resolveExecutablePath(
    ChromiumBrowserKind browser, {
    Map<String, String>? environment,
  }) {
    if (_customExecutablePaths != null &&
        _customExecutablePaths.containsKey(browser)) {
      return _customExecutablePaths[browser];
    }
    final env = environment ?? Platform.environment;
    final candidates = <String>[];

    if (Platform.isWindows) {
      final pf = env['PROGRAMFILES'] ?? r'C:\Program Files';
      final pf86 = env['PROGRAMFILES(X86)'] ?? r'C:\Program Files (x86)';
      final local = env['LOCALAPPDATA'] ?? '';
      if (browser == ChromiumBrowserKind.edge) {
        candidates.addAll([
          p.join(pf86, 'Microsoft', 'Edge', 'Application', 'msedge.exe'),
          p.join(pf, 'Microsoft', 'Edge', 'Application', 'msedge.exe'),
          if (local.isNotEmpty)
            p.join(local, 'Microsoft', 'Edge', 'Application', 'msedge.exe'),
        ]);
      } else {
        candidates.addAll([
          p.join(pf, 'Google', 'Chrome', 'Application', 'chrome.exe'),
          p.join(pf86, 'Google', 'Chrome', 'Application', 'chrome.exe'),
          if (local.isNotEmpty)
            p.join(local, 'Google', 'Chrome', 'Application', 'chrome.exe'),
        ]);
      }
    } else if (Platform.isMacOS) {
      if (browser == ChromiumBrowserKind.edge) {
        candidates.add(
          '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
        );
      } else {
        candidates.add(
          '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
        );
      }
    }

    for (final candidate in candidates) {
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  /// Discovers installed Edge & Chrome user data directories and their profiles.
  Future<List<ChromiumBrowserInstallation>> discoverInstallations({
    Map<String, String>? environment,
  }) async {
    final results = <ChromiumBrowserInstallation>[];
    for (final browser in const [
      ChromiumBrowserKind.edge,
      ChromiumBrowserKind.chrome,
    ]) {
      final dirPath = resolveUserDataDir(browser, environment: environment);
      final execPath = resolveExecutablePath(browser, environment: environment);
      if (dirPath == null || !Directory(dirPath).existsSync()) {
        if (execPath != null) {
          results.add(
            ChromiumBrowserInstallation(
              browser: browser,
              userDataDir: dirPath ?? '',
              executablePath: execPath,
              profiles: const [],
              appBoundEncryptionDetected: false,
            ),
          );
        }
        continue;
      }

      final parsed = _scanProfiles(browser, dirPath);
      if (execPath == null && parsed.profiles.isEmpty && !parsed.accessDenied) {
        // Ignore stray empty data directories (e.g. a NativeMessagingHosts
        // folder created by third-party installers when the browser itself is
        // not installed).
        continue;
      }
      results.add(
        ChromiumBrowserInstallation(
          browser: browser,
          userDataDir: dirPath,
          executablePath: execPath,
          profiles: parsed.profiles,
          appBoundEncryptionDetected: parsed.appBoundEncryptionDetected,
          accessDenied: parsed.accessDenied,
        ),
      );
    }
    return List<ChromiumBrowserInstallation>.unmodifiable(results);
  }

  static bool _isPermissionDeniedError(Object error) {
    if (error is FileSystemException) {
      final code = error.osError?.errorCode;
      if (code == 1 || code == 13) return true;
      final lower =
          '${error.message} ${error.osError?.message ?? ''}'.toLowerCase();
      if (lower.contains('operation not permitted') ||
          lower.contains('permission denied')) {
        return true;
      }
    }
    return false;
  }

  ({
    List<ChromiumProfileInfo> profiles,
    bool appBoundEncryptionDetected,
    bool accessDenied,
  })
  _scanProfiles(ChromiumBrowserKind browser, String userDataDir) {
    var abeDetected = false;
    var accessDenied = false;
    final infoCache = <String, Map<String, Object?>>{};

    final localStateFile = File(p.join(userDataDir, 'Local State'));
    if (localStateFile.existsSync()) {
      try {
        final decoded = jsonDecode(localStateFile.readAsStringSync());
        if (decoded is Map<String, Object?>) {
          final osCrypt = decoded['os_crypt'];
          if (osCrypt is Map<String, Object?> &&
              osCrypt['app_bound_encrypted_key'] is String &&
              (osCrypt['app_bound_encrypted_key']! as String).isNotEmpty) {
            abeDetected = true;
          }
          final profileSection = decoded['profile'];
          if (profileSection is Map<String, Object?>) {
            final cache = profileSection['info_cache'];
            if (cache is Map<String, Object?>) {
              for (final MapEntry(:key, :value) in cache.entries) {
                if (value is Map<String, Object?>) {
                  infoCache[key] = value;
                }
              }
            }
          }
        }
      } catch (error) {
        if (_isPermissionDeniedError(error)) {
          accessDenied = true;
        }
        // Malformed or locked Local State; fall back to folder scanning below.
      }
    }

    final candidateDirs = <String>{...infoCache.keys};
    final rootDir = Directory(userDataDir);
    try {
      for (final entity in rootDir.listSync(followLinks: false)) {
        if (entity is! Directory) continue;
        final name = p.basename(entity.path);
        if (name == 'Default' ||
            name.startsWith('Profile ') ||
            infoCache.containsKey(name)) {
          candidateDirs.add(name);
        }
      }
    } catch (error) {
      if (_isPermissionDeniedError(error)) {
        accessDenied = true;
      }
      // Directory listing failure ignored safely.
    }

    final profiles = <ChromiumProfileInfo>[];
    final sortedNames = candidateDirs.toList()
      ..sort((a, b) {
        if (a == 'Default') return -1;
        if (b == 'Default') return 1;
        return a.compareTo(b);
      });

    for (final dirName in sortedNames) {
      final profilePath = p.join(userDataDir, dirName);
      if (!Directory(profilePath).existsSync()) continue;
      final meta = infoCache[dirName];
      final rawName =
          (meta?['name'] as String?) ??
          (meta?['shortcut_name'] as String?) ??
          dirName;
      final rawEmail =
          (meta?['user_name'] as String?) ?? (meta?['gaia_name'] as String?);
      final hasBookmarks = File(p.join(profilePath, 'Bookmarks')).existsSync();
      final hasHistory = File(p.join(profilePath, 'History')).existsSync();
      final hasCookies =
          File(p.join(profilePath, 'Network', 'Cookies')).existsSync() ||
          File(p.join(profilePath, 'Cookies')).existsSync();
      if (!hasBookmarks && !hasHistory && !hasCookies && meta == null) {
        continue;
      }
      profiles.add(
        ChromiumProfileInfo(
          browser: browser,
          profileDirName: dirName,
          profilePath: profilePath,
          displayName: rawName.trim().isEmpty ? dirName : rawName.trim(),
          userEmail: rawEmail != null && rawEmail.trim().isNotEmpty
              ? rawEmail.trim()
              : null,
          hasBookmarks: hasBookmarks,
          hasHistory: hasHistory,
          hasCookiesDb: hasCookies,
          appBoundEncryptionDetected: abeDetected,
        ),
      );
    }

    return (
      profiles: List<ChromiumProfileInfo>.unmodifiable(profiles),
      appBoundEncryptionDetected: abeDetected,
      accessDenied: accessDenied,
    );
  }

  /// Performs a read-only consented import of Bookmarks and History from [profile].
  Future<ChromiumProfileImportResult> importProfileData(
    ChromiumProfileInfo profile, {
    int maxHistoryItems = 300,
    int maxBookmarks = 500,
  }) async {
    final warnings = <String>[];
    final bookmarks = _readBookmarks(
      profile,
      maxBookmarks: maxBookmarks,
      warnings: warnings,
    );
    final history = _readHistorySnapshot(
      profile,
      maxItems: maxHistoryItems,
      warnings: warnings,
    );
    if (profile.appBoundEncryptionDetected) {
      warnings.add(
        '${profile.browser.displayName} uses Windows App-Bound Encryption (v20) '
        'for raw cookie files. Use Polyglot Built-in Browser sign-in, Chrome/Edge '
        'CDP attachment, or the Companion Extension for live authenticated sessions.',
      );
    }
    return ChromiumProfileImportResult(
      profile: profile,
      bookmarks: List<ImportedBookmark>.unmodifiable(bookmarks),
      history: List<ImportedHistoryItem>.unmodifiable(history),
      importedAt: DateTime.now(),
      warnings: List<String>.unmodifiable(warnings),
    );
  }

  List<ImportedBookmark> _readBookmarks(
    ChromiumProfileInfo profile, {
    required int maxBookmarks,
    required List<String> warnings,
  }) {
    final file = File(p.join(profile.profilePath, 'Bookmarks'));
    if (!file.existsSync()) return const [];
    final results = <ImportedBookmark>[];
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, Object?>) return const [];
      final roots = decoded['roots'];
      if (roots is! Map<String, Object?>) return const [];

      void walk(Object? node, String folderPath) {
        if (results.length >= maxBookmarks) return;
        if (node is! Map<String, Object?>) return;
        final type = (node['type'] as String?)?.toLowerCase();
        if (type == 'url') {
          final url = (node['url'] as String?)?.trim() ?? '';
          final uri = Uri.tryParse(url);
          if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
            final name = (node['name'] as String?)?.trim() ?? '';
            results.add(
              ImportedBookmark(
                title: name.isEmpty ? uri.host : name,
                url: url,
                folderPath: folderPath,
                sourceBrowser: profile.browser,
              ),
            );
          }
          return;
        }
        final children = node['children'];
        if (children is List<Object?>) {
          final nodeName = (node['name'] as String?)?.trim() ?? '';
          final nextFolder = folderPath.isEmpty
              ? nodeName
              : (nodeName.isEmpty ? folderPath : '$folderPath / $nodeName');
          for (final child in children) {
            walk(child, nextFolder);
            if (results.length >= maxBookmarks) break;
          }
        }
      }

      for (final rootKey in const ['bookmark_bar', 'other', 'synced']) {
        if (roots.containsKey(rootKey)) {
          walk(roots[rootKey], '');
        }
      }
    } catch (error) {
      warnings.add('Could not parse Bookmarks JSON: $error');
    }
    return results;
  }

  List<ImportedHistoryItem> _readHistorySnapshot(
    ChromiumProfileInfo profile, {
    required int maxItems,
    required List<String> warnings,
  }) {
    final sourceFile = File(p.join(profile.profilePath, 'History'));
    if (!sourceFile.existsSync()) return const [];

    Directory? tempDir;
    Database? db;
    try {
      tempDir = Directory.systemTemp.createTempSync('polyglot_hist_');
      final copiedDb = p.join(tempDir.path, 'History');
      sourceFile.copySync(copiedDb);

      // Copy WAL/SHM companions if present so recent uncommitted visits are included.
      for (final suffix in const ['-wal', '-shm']) {
        final companion = File('${sourceFile.path}$suffix');
        if (companion.existsSync()) {
          try {
            companion.copySync('$copiedDb$suffix');
          } catch (_) {
            // Optional companion file; primary DB snapshot still works.
          }
        }
      }

      db = sqlite3.open(copiedDb, mode: OpenMode.readOnly);
      final rows = db.select(
        '''
        SELECT url, title, visit_count, last_visit_time
        FROM urls
        WHERE url LIKE 'http://%' OR url LIKE 'https://%'
        ORDER BY last_visit_time DESC
        LIMIT ?
        ''',
        <Object?>[maxItems],
      );

      final items = <ImportedHistoryItem>[];
      for (final row in rows) {
        final url = (row['url'] as String?)?.trim() ?? '';
        if (url.isEmpty) continue;
        final rawTitle = (row['title'] as String?)?.trim() ?? '';
        final visitCount = (row['visit_count'] as num?)?.toInt() ?? 1;
        final rawTime = (row['last_visit_time'] as num?)?.toInt() ?? 0;
        DateTime? lastVisited;
        if (rawTime > _webkitEpochOffsetMicros) {
          final unixMicros = rawTime - _webkitEpochOffsetMicros;
          lastVisited = DateTime.fromMicrosecondsSinceEpoch(
            unixMicros,
            isUtc: true,
          ).toLocal();
        }
        items.add(
          ImportedHistoryItem(
            url: url,
            title: rawTitle.isEmpty ? (Uri.tryParse(url)?.host ?? url) : rawTitle,
            visitCount: visitCount,
            lastVisited: lastVisited,
            sourceBrowser: profile.browser,
          ),
        );
      }
      return items;
    } catch (error) {
      warnings.add('Could not snapshot History SQLite database: $error');
      return const [];
    } finally {
      try {
        db?.close();
      } catch (_) {}
      try {
        if (tempDir != null && tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    }
  }
}
