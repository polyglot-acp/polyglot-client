import 'dart:convert';
import 'dart:typed_data';

import 'package:polyglot_core/polyglot_core.dart';
import 'package:yingzao_ui/models.dart';

/// Persisted local desktop UI preferences backed by `LedgerStore`'s `device_kv`
/// table plus in-memory per-session scroll offsets (`C04`, `S01`, `T02`).
final class ShellPreferences {
  static const String _kScope = 'desktop_ui';
  static const String _kThemeKey = 'theme_mode';
  static const String _kSidebarWidthKey = 'sidebar_width';
  static const String _kSidebarCollapsedKey = 'sidebar_collapsed';
  static const String _kDefaultProviderKey = 'default_provider';
  static const String _kRecentWorkspacesKey = 'recent_workspaces';
  static const String _kDraftsKey = 'drafts_v1';

  static const double minSidebarWidth = 196.0;
  static const double maxSidebarWidth = 360.0;
  static const double defaultSidebarWidth = 256.0;
  static const int _kMaxRecentWorkspaces = 8;
  static const int _kMaxPersistedDrafts = 64;

  YingzaoThemeMode themeMode = YingzaoThemeMode.dark;
  double sidebarWidth = defaultSidebarWidth;
  bool sidebarCollapsed = false;
  String defaultProviderId = 'agy';
  final List<String> recentWorkspaces = <String>[];
  final Map<String, String> _drafts = <String, String>{};
  final Map<String, double> _scrollOffsets = <String, double>{};

  void load(LedgerStore ledger) {
    final rawTheme = _readKv(ledger, _kThemeKey);
    themeMode = rawTheme == 'light'
        ? YingzaoThemeMode.light
        : YingzaoThemeMode.dark;

    final rawWidth = double.tryParse(_readKv(ledger, _kSidebarWidthKey) ?? '');
    if (rawWidth != null && rawWidth.isFinite) {
      sidebarWidth = rawWidth.clamp(minSidebarWidth, maxSidebarWidth);
    }

    sidebarCollapsed = _readKv(ledger, _kSidebarCollapsedKey) == '1';

    final savedProvider = _readKv(ledger, _kDefaultProviderKey);
    if (savedProvider != null && savedProvider.trim().isNotEmpty) {
      defaultProviderId = savedProvider.trim();
    }

    recentWorkspaces.clear();
    final rawWorkspaces = _readKv(ledger, _kRecentWorkspacesKey);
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

    _drafts.clear();
    final rawDrafts = _readKv(ledger, _kDraftsKey);
    if (rawDrafts != null && rawDrafts.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawDrafts);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            if (entry.key is String && entry.value is String) {
              final text = entry.value as String;
              if (text.isNotEmpty) {
                _drafts[entry.key as String] = text;
              }
            }
          }
        }
      } catch (_) {}
    }
  }

  void setThemeMode(LedgerStore? ledger, YingzaoThemeMode mode) {
    themeMode = mode;
    _writeKv(
      ledger,
      _kThemeKey,
      mode == YingzaoThemeMode.light ? 'light' : 'dark',
    );
  }

  void setSidebarWidth(LedgerStore? ledger, double width, {required bool persist}) {
    sidebarWidth = width.clamp(minSidebarWidth, maxSidebarWidth);
    if (persist) {
      _writeKv(ledger, _kSidebarWidthKey, sidebarWidth.toStringAsFixed(1));
    }
  }

  void setSidebarCollapsed(LedgerStore? ledger, bool collapsed) {
    sidebarCollapsed = collapsed;
    _writeKv(ledger, _kSidebarCollapsedKey, collapsed ? '1' : '0');
  }

  void setDefaultProvider(LedgerStore? ledger, String providerId) {
    defaultProviderId = providerId;
    _writeKv(ledger, _kDefaultProviderKey, providerId);
  }

  void recordRecentWorkspace(LedgerStore? ledger, String workspacePath) {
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
    _writeKv(ledger, _kRecentWorkspacesKey, jsonEncode(recentWorkspaces));
  }

  String draftKeyFor({String? sessionId, required String workspacePath}) {
    if (sessionId != null && sessionId.isNotEmpty) {
      return 's:$sessionId';
    }
    return 'w:${workspacePath.trim().toLowerCase()}';
  }

  String readDraft(String key) => _drafts[key] ?? '';

  void saveDraft(LedgerStore? ledger, String key, String text) {
    if (text.isEmpty) {
      if (_drafts.remove(key) != null) {
        _persistDrafts(ledger);
      }
      return;
    }
    if (_drafts[key] == text) return;
    _drafts.remove(key);
    _drafts[key] = text;
    while (_drafts.length > _kMaxPersistedDrafts) {
      _drafts.remove(_drafts.keys.first);
    }
    _persistDrafts(ledger);
  }

  void clearDraft(LedgerStore? ledger, String key) {
    if (_drafts.remove(key) != null) {
      _persistDrafts(ledger);
    }
  }

  double? readScrollOffset(String sessionId) => _scrollOffsets[sessionId];

  void saveScrollOffset(String sessionId, double offset) {
    _scrollOffsets[sessionId] = offset;
  }

  void removeScrollOffset(String sessionId) {
    _scrollOffsets.remove(sessionId);
  }

  void _persistDrafts(LedgerStore? ledger) {
    _writeKv(ledger, _kDraftsKey, jsonEncode(_drafts));
  }

  String? _readKv(LedgerStore ledger, String key) {
    final raw = ledger.getDeviceKv(_kScope, key);
    if (raw == null || raw.isEmpty) return null;
    return utf8.decode(raw, allowMalformed: true);
  }

  void _writeKv(LedgerStore? ledger, String key, String value) {
    if (ledger == null) return;
    try {
      ledger.setDeviceKv(
        _kScope,
        key,
        Uint8List.fromList(utf8.encode(value)),
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {}
  }
}
