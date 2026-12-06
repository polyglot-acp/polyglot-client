import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../infra/app_paths.dart';
import '../infra/computer_use_engine.dart';
import '../infra/computer_use_safety.dart';
import '../infra/polyglot_cu_mcp_server.dart';
import '../infra/quick_prompt_hotkey.dart';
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
    ComputerUseOverlayBridge? overlayBridge,
    GlobalHotkeyBackend? killSwitchHotkeyBackend,
    bool? isMacOverride,
  }) : _engine = engine ?? ComputerUseEngine(),
       _overlay =
           overlayBridge ?? const MethodChannelComputerUseOverlayBridge() {
    _killSwitchHotkey = ComputerUseKillSwitchHotkey(
      onEmergencyStop: () => emergencyStop(
        reason: 'Triggered by global OS kill-switch hotkey',
      ),
      backend: killSwitchHotkeyBackend,
      isMacOverride: isMacOverride,
    );
  }

  final SettingsService settingsService;
  final AppPaths paths;
  final ComputerUseEngine _engine;
  final ComputerUseOverlayBridge _overlay;
  late final ComputerUseKillSwitchHotkey _killSwitchHotkey;

  ComputerUseReadinessReport? _readiness;
  bool _isChecking = false;
  bool _isRunningSelfTest = false;
  ComputerUseRunState _runState = ComputerUseRunState.idle;
  List<DesktopWindowInfo> _lastDiscoveredWindows = const [];
  final List<ComputerUseAuditEntry> _auditLog = [];
  ({int x, int y, DateTime at})? _lastProgrammaticCursor;
  int _activeGuardDepth = 0;

  static const int _takeoverDistancePx = 80;
  static const Duration _takeoverWindow = Duration(seconds: 5);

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
  bool get isKillSwitchHotkeyArmed => _killSwitchHotkey.isArmed;
  String get killSwitchHotkeyLabel => _killSwitchHotkey.displayLabel;
  bool get hasElevatedWindowsHelper => _engine.hasElevatedWindowsHelper;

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
    _lastProgrammaticCursor = null;
    _killSwitchHotkey.disarm();
    unawaited(_overlay.hide());
    _recordAudit('emergency_stop', reason, allowed: true);
    notifyListeners();
  }

  /// Pauses Computer Use (e.g. when physical user mouse movement is detected).
  void pauseForUserTakeover() {
    if (_runState == ComputerUseRunState.active ||
        _runState == ComputerUseRunState.idle) {
      _runState = ComputerUseRunState.pausedByUser;
      _lastProgrammaticCursor = null;
      _killSwitchHotkey.disarm();
      unawaited(_overlay.hide());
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
    _lastProgrammaticCursor = null;
    _recordAudit('resume', 'Computer Use safety lock cleared by user.', allowed: true);
    notifyListeners();
  }

  /// Checks whether the user physically moved the mouse far from Polyglot's
  /// previous pointer action within the active takeover window.
  Future<bool> _detectPhysicalMouseTakeover() async {
    if (!settingsService.settings.computerUsePauseOnMouseMove) return false;
    final prev = _lastProgrammaticCursor;
    if (prev == null) return false;
    if (DateTime.now().difference(prev.at) > _takeoverWindow) {
      _lastProgrammaticCursor = null;
      return false;
    }
    final cur = await _engine.getCursorPosition();
    if (cur == null) return false;
    final dx = (cur.x - prev.x).abs();
    final dy = (cur.y - prev.y).abs();
    if (dx > _takeoverDistancePx || dy > _takeoverDistancePx) {
      pauseForUserTakeover();
      return true;
    }
    return false;
  }

  Future<Map<String, Object?>> _runWithActiveGuardrails(
    Future<Map<String, Object?>> Function() action,
  ) async {
    _activeGuardDepth++;
    if (_activeGuardDepth == 1) {
      _runState = ComputerUseRunState.active;
      _killSwitchHotkey.arm();
      await _overlay.show();
      notifyListeners();
    }
    try {
      return await action();
    } finally {
      _activeGuardDepth = (_activeGuardDepth - 1).clamp(0, 1000);
      if (_activeGuardDepth == 0) {
        _killSwitchHotkey.disarm();
        await _overlay.hide();
        if (_runState == ComputerUseRunState.active) {
          _runState = ComputerUseRunState.idle;
        }
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _killSwitchHotkey.dispose();
    unawaited(_overlay.hide());
    super.dispose();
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
      'elevatedHelperInstalled': _engine.hasElevatedWindowsHelper,
      'killSwitchHotkey': _killSwitchHotkey.displayLabel,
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
    return _runWithActiveGuardrails(() async {
      final result = await _engine.inspectUiTree(
        windowTitleContains: windowTitle,
      );
      _recordAudit('cu_ui_tree', result.summary, allowed: result.ok);
      return result.toJson();
    });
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
    if (await _detectPhysicalMouseTakeover()) {
      return const <String, Object?>{
        'ok': false,
        'error':
            'Computer Use paused automatically: physical user mouse movement detected.',
      };
    }
    return _runWithActiveGuardrails(() async {
      final result = await _engine.clickAt(
        x,
        y,
        button: button,
        doubleClick: doubleClick,
      );
      if (result.ok) {
        _lastProgrammaticCursor = (x: x, y: y, at: DateTime.now());
      }
      _recordAudit('cu_click', result.summary, allowed: result.ok);
      return result.toJson();
    });
  }

  @override
  Future<Map<String, Object?>> mcpDrag({
    required int fromX,
    required int fromY,
    required int toX,
    required int toY,
  }) async {
    final blocked = _gateCheck();
    if (blocked != null) {
      return <String, Object?>{'ok': false, 'error': blocked};
    }
    if (await _detectPhysicalMouseTakeover()) {
      return const <String, Object?>{
        'ok': false,
        'error':
            'Computer Use paused automatically: physical user mouse movement detected.',
      };
    }
    return _runWithActiveGuardrails(() async {
      final result = await _engine.drag(
        fromX: fromX,
        fromY: fromY,
        toX: toX,
        toY: toY,
      );
      if (result.ok) {
        _lastProgrammaticCursor = (x: toX, y: toY, at: DateTime.now());
      }
      _recordAudit('cu_drag', result.summary, allowed: result.ok);
      return result.toJson();
    });
  }

  @override
  Future<Map<String, Object?>> mcpTypeText(String text) async {
    final blocked = _gateCheck();
    if (blocked != null) {
      return <String, Object?>{'ok': false, 'error': blocked};
    }
    return _runWithActiveGuardrails(() async {
      final result = await _engine.typeText(text);
      _recordAudit('cu_type', result.summary, allowed: result.ok);
      return result.toJson();
    });
  }
}
