import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../infra/app_paths.dart';
import '../infra/computer_use_engine.dart';
import '../infra/polyglot_cu_mcp_server.dart';
import 'app_settings.dart';

/// Safety & execution state of Polyglot's Computer Use controller (`M4-K`).
enum ComputerUseRunState { idle, active, pausedByUser, emergencyStopped }

/// Immutable audit log entry for every Computer Use inspection or action.
@immutable
final class ComputerUseAuditEntry {
  const ComputerUseAuditEntry({
    required this.timestamp,
    required this.action,
    required this.summary,
    required this.allowed,
  });

  final DateTime timestamp;
  final String action;
  final String summary;
  final bool allowed;
}

/// Centralized service owning Cross-Platform Computer Use readiness probes,
/// Windows/macOS guided elevated-access setup, sensitive-app denylist guards,
/// emergency kill-switch, and [ComputerUseMcpDelegate] (`M4-K`).
final class ComputerUseService extends ChangeNotifier
    implements ComputerUseMcpDelegate {
  ComputerUseService({
    required this.settingsService,
    required this.paths,
    ComputerUseEngine? engine,
  }) : _engine = engine ?? ComputerUseEngine();

  final SettingsService settingsService;
  final AppPaths paths;
  final ComputerUseEngine _engine;

  ComputerUseReadinessReport? _readiness;
  bool _isChecking = false;
  bool _isRunningSelfTest = false;
  ComputerUseRunState _runState = ComputerUseRunState.idle;
  List<DesktopWindowInfo> _lastDiscoveredWindows = const [];
  final List<ComputerUseAuditEntry> _auditLog = [];

  ComputerUseReadinessReport? get readiness => _readiness;
  bool get isChecking => _isChecking;
  bool get isRunningSelfTest => _isRunningSelfTest;
  ComputerUseRunState get runState => _runState;
  List<DesktopWindowInfo> get lastDiscoveredWindows => _lastDiscoveredWindows;
  List<ComputerUseAuditEntry> get auditLog =>
      List<ComputerUseAuditEntry>.unmodifiable(_auditLog);

  bool get isEnabled => settingsService.settings.computerUseEnabled;
  bool get isEmergencyStopped =>
      _runState == ComputerUseRunState.emergencyStopped;

  /// Checks whether [processOrTitle] matches any blocked sensitive application
  /// (e.g. password managers, Keychain Access, Credential Manager).
  bool isAppBlocked(String processOrTitle) {
    final lower = processOrTitle.trim().toLowerCase();
    if (lower.isEmpty) return false;
    for (final blocked in settingsService.settings.computerUseBlockedApps) {
      final needle = blocked.trim().toLowerCase();
      if (needle.isNotEmpty && lower.contains(needle)) return true;
    }
    return false;
  }

  /// Runs live OS readiness checks (Windows UIA/DPI/UIPI or macOS TCC/codesign).
  Future<ComputerUseReadinessReport> refreshReadiness() async {
    _isChecking = true;
    notifyListeners();
    try {
      final report = await _engine.checkReadiness();
      _readiness = report;
      return report;
    } finally {
      _isChecking = false;
      notifyListeners();
    }
  }

  /// Runs a safe read-only self-test listing visible non-blocked desktop windows.
  Future<List<DesktopWindowInfo>> runSelfTestListWindows() async {
    _isRunningSelfTest = true;
    notifyListeners();
    try {
      final all = await _engine.listWindows(limit: 20);
      final filtered = all
          .where((w) => !isAppBlocked(w.processName) && !isAppBlocked(w.title))
          .toList(growable: false);
      _lastDiscoveredWindows = filtered;
      _recordAudit(
        'self_test_list_windows',
        'Found ${filtered.length} visible windows (${all.length - filtered.length} sensitive filtered)',
        allowed: true,
      );
      return filtered;
    } finally {
      _isRunningSelfTest = false;
      notifyListeners();
    }
  }

  /// Opens OS-specific permission settings (macOS Privacy panes or Windows Settings).
  Future<bool> openPermissionSettings(String checkId) =>
      _engine.openPermissionSettings(checkId);

  /// Generates the transparent Windows Tier-2 `uiAccess="true"` setup script on disk.
  Future<String> generateWindowsElevatedSetupScript() =>
      _engine.writeWindowsElevatedSetupScript(paths.computerUseDirPath);

  /// Immediately halts all Computer Use input/inspection actions (kill-switch).
  void emergencyStop({String reason = 'Triggered by user kill-switch'}) {
    _runState = ComputerUseRunState.emergencyStopped;
    _recordAudit('emergency_stop', reason, allowed: true);
    notifyListeners();
  }

  /// Pauses Computer Use (e.g. when physical user mouse movement is detected).
  void pauseForUserTakeover() {
    if (_runState == ComputerUseRunState.active) {
      _runState = ComputerUseRunState.pausedByUser;
      _recordAudit(
        'pause',
        'Paused automatically for physical user input takeover.',
        allowed: true,
      );
      notifyListeners();
    }
  }

  /// Resets paused / emergency-stopped state back to idle.
  void clearStopAndResume() {
    _runState = ComputerUseRunState.idle;
    _recordAudit('resume', 'Computer Use safety lock cleared by user.', allowed: true);
    notifyListeners();
  }

  void _recordAudit(String action, String summary, {required bool allowed}) {
    _auditLog.insert(
      0,
      ComputerUseAuditEntry(
        timestamp: DateTime.now(),
        action: action,
        summary: summary,
        allowed: allowed,
      ),
    );
    if (_auditLog.length > 50) {
      _auditLog.removeRange(50, _auditLog.length);
    }
  }

  String? _gateCheck({String? targetApp}) {
    if (!settingsService.settings.computerUseEnabled) {
      return 'Computer Use is disabled in Settings → Computer Use.';
    }
    if (_runState == ComputerUseRunState.emergencyStopped) {
      return 'Computer Use is halted by the emergency kill-switch. Resume in Settings → Computer Use.';
    }
    if (_runState == ComputerUseRunState.pausedByUser) {
      return 'Computer Use is paused after user takeover.';
    }
    if (targetApp != null && isAppBlocked(targetApp)) {
      _recordAudit(
        'blocked_app',
        'Blocked attempt to target sensitive app "$targetApp".',
        allowed: false,
      );
      notifyListeners();
      return 'Blocked: "$targetApp" is on the sensitive application denylist.';
    }
    return null;
  }

  // --------------------------------------------------------------------------
  // ComputerUseMcpDelegate implementation
  // --------------------------------------------------------------------------

  @override
  Future<Map<String, Object?>> mcpStatus() async {
    final report = _readiness ?? await refreshReadiness();
    return <String, Object?>{
      'ok': true,
      'enabled': settingsService.settings.computerUseEnabled,
      'runState': _runState.name,
      'tier': settingsService.settings.computerUseTier.wireValue,
      'platform': report.platformLabel,
      'isStandardReady': report.isStandardReady,
      'isElevatedReady': report.isElevatedReady,
      'summary': report.summary,
      'blockedApps': settingsService.settings.computerUseBlockedApps,
    };
  }

  @override
  Future<Map<String, Object?>> mcpListWindows({int limit = 25}) async {
    final blocked = _gateCheck();
    if (blocked != null) {
      return <String, Object?>{'ok': false, 'error': blocked};
    }
    final windows = await _engine.listWindows(limit: limit);
    final safe = windows
        .where((w) => !isAppBlocked(w.processName) && !isAppBlocked(w.title))
        .toList(growable: false);
    _recordAudit(
      'cu_list_windows',
      'Listed ${safe.length} visible windows',
      allowed: true,
    );
    notifyListeners();
    return <String, Object?>{
      'ok': true,
      'count': safe.length,
      'windows': safe.map((w) => w.toJson()).toList(growable: false),
    };
  }

  @override
  Future<Map<String, Object?>> mcpInspectUiTree({String? windowTitle}) async {
    final blocked = _gateCheck(targetApp: windowTitle);
    if (blocked != null) {
      return <String, Object?>{'ok': false, 'error': blocked};
    }
    _runState = ComputerUseRunState.active;
    notifyListeners();
    try {
      final result = await _engine.inspectUiTree(
        windowTitleContains: windowTitle,
      );
      _recordAudit('cu_ui_tree', result.summary, allowed: result.ok);
      return result.toJson();
    } finally {
      if (_runState == ComputerUseRunState.active) {
        _runState = ComputerUseRunState.idle;
      }
      notifyListeners();
    }
  }

  @override
  Future<Map<String, Object?>> mcpScreenshot() async {
    final blocked = _gateCheck();
    if (blocked != null) {
      return <String, Object?>{'ok': false, 'error': blocked};
    }
    final path = p.join(
      paths.computerUseDirPath,
      'cu_capture_${DateTime.now().millisecondsSinceEpoch}.png',
    );
    final result = await _engine.captureScreenshot(path);
    _recordAudit('cu_screenshot', result.summary, allowed: result.ok);
    notifyListeners();
    return result.toJson();
  }

  @override
  Future<Map<String, Object?>> mcpClick({
    required int x,
    required int y,
    String button = 'left',
    bool doubleClick = false,
  }) async {
    final blocked = _gateCheck();
    if (blocked != null) {
      return <String, Object?>{'ok': false, 'error': blocked};
    }
    _runState = ComputerUseRunState.active;
    notifyListeners();
    try {
      final result = await _engine.clickAt(
        x,
        y,
        button: button,
        doubleClick: doubleClick,
      );
      _recordAudit('cu_click', result.summary, allowed: result.ok);
      return result.toJson();
    } finally {
      if (_runState == ComputerUseRunState.active) {
        _runState = ComputerUseRunState.idle;
      }
      notifyListeners();
    }
  }

  @override
  Future<Map<String, Object?>> mcpTypeText(String text) async {
    final blocked = _gateCheck();
    if (blocked != null) {
      return <String, Object?>{'ok': false, 'error': blocked};
    }
    _runState = ComputerUseRunState.active;
    notifyListeners();
    try {
      final result = await _engine.typeText(text);
      _recordAudit('cu_type', result.summary, allowed: result.ok);
      return result.toJson();
    } finally {
      if (_runState == ComputerUseRunState.active) {
        _runState = ComputerUseRunState.idle;
      }
      notifyListeners();
    }
  }
}
