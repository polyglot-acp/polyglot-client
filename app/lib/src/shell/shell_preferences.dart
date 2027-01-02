import 'dart:convert';
import 'dart:typed_data';

import 'package:polyglot_core/polyglot_core.dart';
import 'package:yingzao_ui/models.dart';

typedef PreferenceWriteErrorCallback = void Function(String message);

/// Persisted local desktop UI preferences backed by `LedgerStore`'s `device_kv`
/// table plus in-memory per-session scroll offsets (`C04`, `S01`, `T02`).
///
/// Each unsent draft is stored in its own `device_kv` row under scope
/// `desktop_draft` (zero full-JSON rewrites on keystrokes, zero arbitrary cap).
final class ShellPreferences {
  static const String _kUiScope = 'desktop_ui';
  static const String _kDraftScope = 'desktop_draft';
  static const String _kThemeKey = 'theme_mode';
  static const String _kSidebarWidthKey = 'sidebar_width';
  static const String _kSidebarCollapsedKey = 'sidebar_collapsed';
  static const String _kDefaultProviderKey = 'default_provider';
  static const String _kRecentWorkspacesKey = 'recent_workspaces';

  static const double minSidebarWidth = 196.0;
  static const double maxSidebarWidth = 360.0;
  static const double defaultSidebarWidth = 256.0;
  static const int _kMaxRecentWorkspaces = 8;

  YingzaoThemeMode themeMode = YingzaoThemeMode.dark;
  double sidebarWidth = defaultSidebarWidth;
  bool sidebarCollapsed = false;
  String defaultProviderId = 'agy';
  final List<String> recentWorkspaces = <String>[];
  final Map<String, String> _draftCache = <String, String>{};
  final Map<String, String> _persistedDrafts = <String, String>{};
  final Map<String, double> _scrollOffsets = <String, double>{};

  void load(LedgerStore ledger) {
    final rawTheme = _readKv(ledger, _kUiScope, _kThemeKey);
    themeMode = rawTheme == 'light'
        ? YingzaoThemeMode.light
        : YingzaoThemeMode.dark;

    final rawWidth = double.tryParse(
      _readKv(ledger, _kUiScope, _kSidebarWidthKey) ?? '',
    );
    if (rawWidth != null && rawWidth.isFinite) {
      sidebarWidth = rawWidth.clamp(minSidebarWidth, maxSidebarWidth);
    }

    sidebarCollapsed = _readKv(ledger, _kUiScope, _kSidebarCollapsedKey) == '1';

    final savedProvider = _readKv(ledger, _kUiScope, _kDefaultProviderKey);
    if (savedProvider != null && savedProvider.trim().isNotEmpty) {
      defaultProviderId = savedProvider.trim();
    }

    recentWorkspaces.clear();
    final rawWorkspaces = _readKv(ledger, _kUiScope, _kRecentWorkspacesKey);
    if (rawWorkspaces != null && rawWorkspaces.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawWorkspaces);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is String && item.trim().isNotEmpty) {
              recentWorkspaces.add(item.trim());
            }
          }
        }
      } catch (_) {}
    }
    _draftCache.clear();
    _persistedDrafts.clear();
  }

  void setThemeMode(
    LedgerStore? ledger,
    YingzaoThemeMode mode, {
    PreferenceWriteErrorCallback? onError,
  }) {
    themeMode = mode;
    _writeKv(
      ledger,
      _kUiScope,
      _kThemeKey,
      mode == YingzaoThemeMode.light ? 'light' : 'dark',
      onError: onError,
    );
  }

  void setSidebarWidth(
    LedgerStore? ledger,
    double width, {
    required bool persist,
    PreferenceWriteErrorCallback? onError,
  }) {
    sidebarWidth = width.clamp(minSidebarWidth, maxSidebarWidth);
    if (persist) {
      _writeKv(
        ledger,
        _kUiScope,
        _kSidebarWidthKey,
        sidebarWidth.toStringAsFixed(1),
        onError: onError,
      );
    }
  }

  void setSidebarCollapsed(
    LedgerStore? ledger,
    bool collapsed, {
    PreferenceWriteErrorCallback? onError,
  }) {
    sidebarCollapsed = collapsed;
    _writeKv(
      ledger,
      _kUiScope,
      _kSidebarCollapsedKey,
      collapsed ? '1' : '0',
      onError: onError,
    );
  }

  void setDefaultProvider(
    LedgerStore? ledger,
    String providerId, {
    PreferenceWriteErrorCallback? onError,
  }) {
    defaultProviderId = providerId;
    _writeKv(
      ledger,
      _kUiScope,
      _kDefaultProviderKey,
      providerId,
      onError: onError,
    );
  }

  void recordRecentWorkspace(
    LedgerStore? ledger,
    String workspacePath, {
    PreferenceWriteErrorCallback? onError,
  }) {
    final normalized = workspacePath.trim();
    if (normalized.isEmpty) return;
    recentWorkspaces.removeWhere(
      (p) => p.toLowerCase() == normalized.toLowerCase(),
    );
    recentWorkspaces.insert(0, normalized);
    if (recentWorkspaces.length > _kMaxRecentWorkspaces) {
      recentWorkspaces.removeRange(
        _kMaxRecentWorkspaces,
        recentWorkspaces.length,
      );
    }
    _writeKv(
      ledger,
      _kUiScope,
      _kRecentWorkspacesKey,
      jsonEncode(recentWorkspaces),
      onError: onError,
    );
  }

  String draftKeyFor({String? sessionId, required String workspacePath}) {
    if (sessionId != null && sessionId.isNotEmpty) {
      return 's:$sessionId';
    }
    return 'w:${workspacePath.trim().toLowerCase()}';
  }

  String readDraft(LedgerStore? ledger, String key) {
    final cached = _draftCache[key];
    if (cached != null) return cached;
    if (ledger == null) return '';
    final persisted = _readKv(ledger, _kDraftScope, key) ?? '';
    _draftCache[key] = persisted;
    _persistedDrafts[key] = persisted;
    return persisted;
  }

  /// Persists [text] for [key], returning `true` only when SQLite confirms
  /// durability (or the exact value is already confirmed persisted).
  ///
  /// Failed writes leave `_persistedDrafts` unchanged so subsequent attempts
  /// with identical text retry persistence instead of short-circuiting.
  bool saveDraft(
    LedgerStore? ledger,
    String key,
    String text, {
    PreferenceWriteErrorCallback? onError,
  }) {
    _draftCache[key] = text;
    if (_persistedDrafts[key] == text) return true;
    final ok = _writeKv(ledger, _kDraftScope, key, text, onError: onError);
    if (ok) {
      _persistedDrafts[key] = text;
    }
    return ok;
  }

  bool clearDraft(
    LedgerStore? ledger,
    String key, {
    PreferenceWriteErrorCallback? onError,
  }) {
    _draftCache[key] = '';
    if (_persistedDrafts[key] == '') return true;
    final ok = _writeKv(ledger, _kDraftScope, key, '', onError: onError);
    if (ok) {
      _persistedDrafts[key] = '';
    }
    return ok;
  }

  double? readScrollOffset(String sessionId) => _scrollOffsets[sessionId];

  void saveScrollOffset(String sessionId, double offset) {
    _scrollOffsets[sessionId] = offset;
  }

  void removeScrollOffset(String sessionId) {
    _scrollOffsets.remove(sessionId);
  }

  String? _readKv(LedgerStore ledger, String scope, String key) {
    final raw = ledger.getDeviceKv(scope, key);
    if (raw == null || raw.isEmpty) return null;
    return utf8.decode(raw, allowMalformed: true);
  }

  bool _writeKv(
    LedgerStore? ledger,
    String scope,
    String key,
    String value, {
    PreferenceWriteErrorCallback? onError,
  }) {
    if (ledger == null) return false;
    try {
      ledger.setDeviceKv(
        scope,
        key,
        Uint8List.fromList(utf8.encode(value)),
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      return true;
    } catch (e) {
      onError?.call('Failed to save local preference ($scope/$key): $e');
      return false;
    }
  }
}
