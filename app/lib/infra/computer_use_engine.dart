import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'process_runner.dart';

/// Readiness level for a single OS Computer Use prerequisite check.
enum ComputerUseCheckStatus { granted, needsAction, optionalUpgrade, unavailable }

/// Single item in the guided Windows / macOS Computer Use permission wizard.
@immutable
final class ComputerUseCheckItem {
  const ComputerUseCheckItem({
    required this.id,
    required this.title,
    required this.detail,
    required this.status,
    this.actionLabel,
  });

  final String id;
  final String title;
  final String detail;
  final ComputerUseCheckStatus status;
  final String? actionLabel;
}

/// Complete live OS readiness report for Computer Use (`M4-K`).
@immutable
final class ComputerUseReadinessReport {
  const ComputerUseReadinessReport({
    required this.platformLabel,
    required this.isStandardReady,
    required this.isElevatedReady,
    required this.checks,
    required this.summary,
    required this.checkedAt,
  });

  final String platformLabel;
  final bool isStandardReady;
  final bool isElevatedReady;
  final List<ComputerUseCheckItem> checks;
  final String summary;
  final DateTime checkedAt;
}

/// Summary of an open desktop window returned by [ComputerUseEngine.listWindows].
@immutable
final class DesktopWindowInfo {
  const DesktopWindowInfo({
    required this.title,
    required this.processName,
    required this.pid,
    this.isElevated = false,
  });

  final String title;
  final String processName;
  final int pid;
  final bool isElevated;

  Map<String, Object?> toJson() => <String, Object?>{
    'title': title,
    'processName': processName,
    'pid': pid,
    'isElevated': isElevated,
  };
}

/// Generic result returned by a Computer Use engine operation.
@immutable
final class ComputerUseActionResult {
  const ComputerUseActionResult({
    required this.ok,
    required this.summary,
    this.data,
    this.error,
    this.blockedByUipi = false,
  });

  final bool ok;
  final String summary;
  final Map<String, Object?>? data;
  final String? error;
  final bool blockedByUipi;

  Map<String, Object?> toJson() => <String, Object?>{
    'ok': ok,
    'summary': summary,
    if (data != null) 'data': data,
    if (error != null) 'error': error,
    if (blockedByUipi) 'blockedByUipi': true,
  };
}

/// Cross-platform OS Computer Use engine (`M4-K`) using native OS primitives:
/// - **Windows:** .NET UI Automation (`System.Windows.Automation`), Win32
///   `SendInput` (`KEYEVENTF_UNICODE`), `System.Drawing` multi-monitor screen
///   capture, and UIPI elevation probing (`TokenElevation`) + guided signed
///   `uiAccess="true"` helper setup (`%ProgramFiles%\Polyglot`).
/// - **macOS:** `AXUIElement` / `System Events`, `screencapture`, live TCC
///   probes (`AXIsProcessTrusted`, `CGPreflightScreenCaptureAccess`), System
///   Settings deep-links, and code-signature stability detection.
final class ComputerUseEngine {
  ComputerUseEngine({
    ProcessRunner? processRunner,
    String? platformOverride,
    String? windowsHelperPathOverride,
  }) : _runner = processRunner ?? const IoProcessRunner(),
       _platformOverride = platformOverride?.trim(),
       _windowsHelperPathOverride = windowsHelperPathOverride?.trim();

  final ProcessRunner _runner;
  final String? _platformOverride;
  final String? _windowsHelperPathOverride;

  String get _platform =>
      _platformOverride ??
      (Platform.isWindows
          ? 'windows'
          : (Platform.isMacOS ? 'macos' : 'linux'));

  String get windowsHelperInstallDir {
    final pf = Platform.environment['PROGRAMFILES'] ?? r'C:\Program Files';
    return p.join(pf, 'Polyglot');
  }

  String get windowsHelperExePath =>
      _windowsHelperPathOverride ??
      p.join(windowsHelperInstallDir, 'polyglot-cu-helper.exe');

  /// True when the signed Windows Tier-2 `uiAccess="true"` helper binary is
  /// installed and ready to handle elevated `SendInput` dispatch.
  bool get hasElevatedWindowsHelper =>
      _platform == 'windows' && File(windowsHelperExePath).existsSync();

  /// Reads the current virtual-screen cursor position (`{x, y}`), returning
  /// `null` on unsupported platforms or errors. Called on-demand right before
  /// pointer actions to detect physical user mouse takeover (0% idle CPU).
  Future<({int x, int y})?> getCursorPosition() async {
    if (_platform == 'windows') {
      final CommandOutput out;
      if (hasElevatedWindowsHelper) {
        out = await _runner.run(
          windowsHelperExePath,
          const <String>['--cursor'],
          timeout: const Duration(seconds: 3),
        );
      } else {
        out = await _runner.run(
          'powershell.exe',
          const <String>[
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            r'Add-Type -AssemblyName System.Windows.Forms; $p = [System.Windows.Forms.Cursor]::Position; Write-Output "$($p.X),$($p.Y)"',
          ],
          timeout: const Duration(seconds: 4),
        );
      }
      if (!out.succeeded) return null;
      final parts = out.stdout.trim().split(',');
      if (parts.length != 2) return null;
      final x = int.tryParse(parts[0].trim());
      final y = int.tryParse(parts[1].trim());
      return (x != null && y != null) ? (x: x, y: y) : null;
    }
    if (_platform == 'macos') {
      final out = await _runner.run(
        '/usr/bin/swift',
        const <String>[
          '-e',
          'import CoreGraphics; if let ev = CGEvent(source: nil) { let p = ev.location; print("\\(Int(p.x)),\\(Int(p.y))") }',
        ],
        timeout: const Duration(seconds: 4),
      );
      if (!out.succeeded) return null;
      final parts = out.stdout.trim().split(',');
      if (parts.length != 2) return null;
      final x = int.tryParse(parts[0].trim());
      final y = int.tryParse(parts[1].trim());
      return (x != null && y != null) ? (x: x, y: y) : null;
    }
    return null;
  }

  /// Runs real OS readiness & elevated-access checks for Windows or macOS.
  Future<ComputerUseReadinessReport> checkReadiness() async {
    final now = DateTime.now();
    if (_platform == 'windows') {
      return _checkWindowsReadiness(now);
    }
    if (_platform == 'macos') {
      return _checkMacOsReadiness(now);
    }
    return ComputerUseReadinessReport(
      platformLabel: 'Linux',
      isStandardReady: false,
      isElevatedReady: false,
      checks: const [
        ComputerUseCheckItem(
          id: 'linux_unsupported',
          title: 'Platform support',
          detail: 'Tier-1 Computer Use targets Windows 10/11 and macOS.',
          status: ComputerUseCheckStatus.unavailable,
        ),
      ],
      summary: 'Computer Use is currently supported on Windows and macOS.',
      checkedAt: now,
    );
  }

  Future<ComputerUseReadinessReport> _checkWindowsReadiness(DateTime now) async {
    var uiaAvailable = false;
    var certTrusted = false;
    final helperInstalled = File(windowsHelperExePath).existsSync();

    try {
      final probe = await _runner.run(
        'powershell.exe',
        const <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r'''
          $uia = $false
          try {
            Add-Type -AssemblyName UIAutomationClient -ErrorAction Stop
            $uia = $null -ne [System.Windows.Automation.AutomationElement]::RootElement
          } catch {}
          $cert = $false
          try {
            $c = Get-ChildItem Cert:\LocalMachine\TrustedPublisher -ErrorAction SilentlyContinue | Where-Object { $_.Subject -like '*Polyglot Personal UIAccess*' }
            $cert = $null -ne $c
          } catch {}
          @{ uia = $uia; cert = $cert } | ConvertTo-Json -Compress
          ''',
        ],
        timeout: const Duration(seconds: 8),
      );
      if (probe.succeeded && probe.stdout.trim().startsWith('{')) {
        final decoded = jsonDecode(probe.stdout.trim());
        if (decoded is Map<String, Object?>) {
          uiaAvailable = decoded['uia'] == true;
          certTrusted = decoded['cert'] == true;
        }
      }
    } catch (_) {}

    final elevatedReady = helperInstalled && certTrusted;
    final checks = <ComputerUseCheckItem>[
      ComputerUseCheckItem(
        id: 'win_uia',
        title: 'Windows UI Automation (UIA)',
        detail: uiaAvailable
            ? 'Ready out of the box — zero OS privacy popups required for standard user apps.'
            : 'UI Automation assembly could not be verified via PowerShell.',
        status: uiaAvailable
            ? ComputerUseCheckStatus.granted
            : ComputerUseCheckStatus.needsAction,
      ),
      const ComputerUseCheckItem(
        id: 'win_dpi',
        title: 'Per-Monitor V2 DPI Awareness',
        detail:
            'Enabled in Polyglot manifest — multi-monitor click coordinates stay accurate.',
        status: ComputerUseCheckStatus.granted,
      ),
      const ComputerUseCheckItem(
        id: 'win_capture_input',
        title: 'Screen Capture & Unicode SendInput',
        detail:
            'Available immediately for all non-elevated windows (VS Code, browsers, Explorer, Office, Figma).',
        status: ComputerUseCheckStatus.granted,
      ),
      ComputerUseCheckItem(
        id: 'win_uiaccess',
        title: 'Elevated Admin-Window Parity (UIPI / uiAccess)',
        detail: elevatedReady
            ? 'Signed helper installed under %ProgramFiles%\\Polyglot with trusted personal cert.'
            : 'Optional Tier 2: install a locally signed helper in %ProgramFiles%\\Polyglot '
                  '(uiAccess="true") so Computer Use can also control Admin windows.',
        status: elevatedReady
            ? ComputerUseCheckStatus.granted
            : ComputerUseCheckStatus.optionalUpgrade,
        actionLabel: elevatedReady ? 'Re-verify' : 'Run Elevated Setup',
      ),
    ];

    return ComputerUseReadinessReport(
      platformLabel: 'Windows 10 / 11',
      isStandardReady: uiaAvailable,
      isElevatedReady: elevatedReady,
      checks: List<ComputerUseCheckItem>.unmodifiable(checks),
      summary: elevatedReady
          ? 'Windows Computer Use is ready at full Tier-2 Elevated parity (standard + Admin windows).'
          : (uiaAvailable
                ? 'Windows Computer Use is ready now for all standard apps (zero UAC). Optional Tier-2 setup unlocks Admin windows.'
                : 'Windows UI Automation probe did not succeed; verify PowerShell/.NET availability.'),
      checkedAt: now,
    );
  }

  Future<ComputerUseReadinessReport> _checkMacOsReadiness(DateTime now) async {
    var axTrusted = false;
    var screenGranted = false;
    var adHocSigned = false;

    try {
      final probe = await _runner.run(
        '/usr/bin/swift',
        const <String>[
          '-e',
          'import ApplicationServices; import CoreGraphics; '
              'print("\\(AXIsProcessTrusted()),\\(CGPreflightScreenCaptureAccess())")',
        ],
        timeout: const Duration(seconds: 6),
      );
      if (probe.succeeded) {
        final parts = probe.stdout.trim().split(',');
        if (parts.length >= 2) {
          axTrusted = parts[0].trim() == 'true';
          screenGranted = parts[1].trim() == 'true';
        }
      }
    } catch (_) {}

    try {
      final sig = await _runner.run(
        '/usr/bin/codesign',
        <String>['-dvv', Platform.resolvedExecutable],
        timeout: const Duration(seconds: 4),
      );
      final combined = '${sig.stdout}\n${sig.stderr}'.toLowerCase();
      adHocSigned = combined.contains('signature=adhoc');
    } catch (_) {}

    final checks = <ComputerUseCheckItem>[
      const ComputerUseCheckItem(
        id: 'mac_sandbox',
        title: 'App Sandbox Disabled',
        detail:
            'Polyglot macOS entitlements disable App Sandbox so AXUIElement and ScreenCaptureKit are permitted.',
        status: ComputerUseCheckStatus.granted,
      ),
      ComputerUseCheckItem(
        id: 'mac_accessibility',
        title: 'macOS Accessibility (AXAPI)',
        detail: axTrusted
            ? 'Granted in System Settings → Privacy & Security → Accessibility.'
            : 'Required for reading UI hierarchies and sending clicks/keystrokes.',
        status: axTrusted
            ? ComputerUseCheckStatus.granted
            : ComputerUseCheckStatus.needsAction,
        actionLabel: axTrusted ? null : 'Open Accessibility Settings',
      ),
      ComputerUseCheckItem(
        id: 'mac_screen',
        title: 'macOS Screen & System Audio Recording',
        detail: screenGranted
            ? 'Granted in System Settings → Privacy & Security → Screen Recording.'
            : 'Required for visual screenshot fallback and window capture.',
        status: screenGranted
            ? ComputerUseCheckStatus.granted
            : ComputerUseCheckStatus.needsAction,
        actionLabel: screenGranted ? null : 'Open Screen Recording',
      ),
      ComputerUseCheckItem(
        id: 'mac_signing',
        title: 'Stable Code Signature (TCC Persistence)',
        detail: adHocSigned
            ? 'Ad-hoc signature detected: macOS resets TCC grants after rebuilds. '
                  'Sign personal builds with a local Keychain certificate to keep permissions stable.'
            : 'Named signing identity detected; TCC grants persist cleanly across updates.',
        status: adHocSigned
            ? ComputerUseCheckStatus.optionalUpgrade
            : ComputerUseCheckStatus.granted,
        actionLabel: adHocSigned ? 'Copy Signing Guide' : null,
      ),
    ];

    final standardReady = axTrusted && screenGranted;
    return ComputerUseReadinessReport(
      platformLabel: 'macOS',
      isStandardReady: standardReady,
      isElevatedReady: standardReady && !adHocSigned,
      checks: List<ComputerUseCheckItem>.unmodifiable(checks),
      summary: standardReady
          ? 'macOS Accessibility and Screen Recording permissions are granted.'
          : 'Grant Accessibility and Screen Recording in macOS System Settings to enable Computer Use.',
      checkedAt: now,
    );
  }

  /// Lists visible top-level desktop windows (read-only self-test & MCP tool).
  Future<List<DesktopWindowInfo>> listWindows({int limit = 25}) async {
    if (_platform == 'windows') {
      final out = await _runner.run(
        'powershell.exe',
        <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          '''
          \$procs = Get-Process | Where-Object { \$_.MainWindowHandle -ne 0 -and \$_.MainWindowTitle -ne '' } | Select-Object -First $limit
          \$items = foreach (\$p in \$procs) {
            \$elev = \$false
            try { \$null = \$p.Handle } catch { \$elev = \$true }
            [PSCustomObject]@{ title = \$p.MainWindowTitle; processName = \$p.ProcessName; pid = \$p.Id; isElevated = \$elev }
          }
          @(\$items) | ConvertTo-Json -Compress
          ''',
        ],
        timeout: const Duration(seconds: 6),
      );
      if (!out.succeeded) return const [];
      final trimmed = out.stdout.trim();
      if (trimmed.isEmpty) return const [];
      final decoded = jsonDecode(trimmed);
      final rawList = decoded is List<Object?>
          ? decoded
          : (decoded is Map<String, Object?> ? <Object?>[decoded] : const <Object?>[]);
      return rawList
          .whereType<Map<Object?, Object?>>()
          .map(
            (m) => DesktopWindowInfo(
              title: (m['title'] as String?) ?? '',
              processName: (m['processName'] as String?) ?? '',
              pid: (m['pid'] as num?)?.toInt() ?? 0,
              isElevated: m['isElevated'] == true,
            ),
          )
          .toList(growable: false);
    }

    if (_platform == 'macos') {
      final out = await _runner.run(
        '/usr/bin/osascript',
        const <String>[
          '-e',
          'tell application "System Events" to get {name, unix id} of (every process whose background only is false)',
        ],
        timeout: const Duration(seconds: 6),
      );
      if (!out.succeeded) return const [];
      final names = out.stdout
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .take(limit)
          .toList();
      return [
        for (final name in names)
          DesktopWindowInfo(title: name, processName: name, pid: 0),
      ];
    }

    return const [];
  }

  /// Extracts a compact structured UI Accessibility tree for the active window
  /// or a window whose title contains [windowTitleContains].
  Future<ComputerUseActionResult> inspectUiTree({
    String? windowTitleContains,
    int maxNodes = 40,
  }) async {
    if (_platform == 'windows') {
      final filter = (windowTitleContains ?? '')
          .replaceAll("'", "''")
          .trim();
      final out = await _runner.run(
        'powershell.exe',
        <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          '''
          Add-Type -AssemblyName UIAutomationClient
          \$root = [System.Windows.Automation.AutomationElement]::RootElement
          \$cond = [System.Windows.Automation.Condition]::TrueCondition
          \$wins = \$root.FindAll([System.Windows.Automation.TreeScope]::Children, \$cond)
          \$target = \$null
          for (\$i = 0; \$i -lt \$wins.Count; \$i++) {
            \$w = \$wins.Item(\$i)
            \$n = \$w.Current.Name
            if ([string]::IsNullOrWhiteSpace(\$n)) { continue }
            if ('$filter' -eq '' -or \$n.ToLower().Contains('$filter'.ToLower())) {
              \$target = \$w; break
            }
          }
          if (\$null -eq \$target) {
            @{ ok = \$false; error = 'No matching window found' } | ConvertTo-Json -Compress
            exit 0
          }
          \$nodes = New-Object System.Collections.ArrayList
          \$children = \$target.FindAll([System.Windows.Automation.TreeScope]::Descendants, \$cond)
          \$count = [Math]::Min(\$children.Count, $maxNodes)
          for (\$j = 0; \$j -lt \$count; \$j++) {
            \$el = \$children.Item(\$j)
            \$name = \$el.Current.Name
            if ([string]::IsNullOrWhiteSpace(\$name)) { continue }
            \$r = \$el.Current.BoundingRectangle
            [void]\$nodes.Add([PSCustomObject]@{
              name = \$name
              type = \$el.Current.ControlType.ProgrammaticName
              x = [int]\$r.X
              y = [int]\$r.Y
              w = [int]\$r.Width
              h = [int]\$r.Height
            })
          }
          @{ ok = \$true; window = \$target.Current.Name; nodes = \$nodes } | ConvertTo-Json -Depth 4 -Compress
          ''',
        ],
        timeout: const Duration(seconds: 8),
      );
      if (!out.succeeded) {
        return ComputerUseActionResult(
          ok: false,
          summary: 'UI Automation inspection failed.',
          error: out.stderr.trim().isNotEmpty ? out.stderr.trim() : out.stdout,
        );
      }
      try {
        final decoded = jsonDecode(out.stdout.trim());
        if (decoded is Map<String, Object?>) {
          return ComputerUseActionResult(
            ok: decoded['ok'] == true,
            summary:
                'Inspected UI tree for "${decoded['window'] ?? 'window'}"',
            data: decoded,
            error: decoded['error'] as String?,
          );
        }
      } catch (_) {}
    }

    if (_platform == 'macos') {
      final out = await _runner.run(
        '/usr/bin/osascript',
        const <String>[
          '-e',
          'tell application "System Events" to get name of every UI element of front window of first application process whose frontmost is true',
        ],
        timeout: const Duration(seconds: 6),
      );
      return ComputerUseActionResult(
        ok: out.succeeded,
        summary: out.succeeded
            ? 'Inspected frontmost macOS AX window elements.'
            : 'macOS Accessibility inspection failed (grant Accessibility in System Settings).',
        data: <String, Object?>{'elements': out.stdout.trim()},
        error: out.succeeded ? null : out.stderr.trim(),
      );
    }

    return const ComputerUseActionResult(
      ok: false,
      summary: 'UI tree inspection unavailable on this platform.',
      error: 'Unsupported platform',
    );
  }

  /// Captures a desktop screenshot to [outputPath].
  Future<ComputerUseActionResult> captureScreenshot(String outputPath) async {
    await Directory(p.dirname(outputPath)).create(recursive: true);
    if (_platform == 'windows') {
      final escaped = outputPath.replaceAll("'", "''");
      final out = await _runner.run(
        'powershell.exe',
        <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          '''
          Add-Type -AssemblyName System.Windows.Forms
          Add-Type -AssemblyName System.Drawing
          \$bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
          \$bmp = New-Object System.Drawing.Bitmap \$bounds.Width, \$bounds.Height
          \$gfx = [System.Drawing.Graphics]::FromImage(\$bmp)
          \$gfx.CopyFromScreen(\$bounds.Location, [System.Drawing.Point]::Empty, \$bounds.Size)
          \$bmp.Save('$escaped', [System.Drawing.Imaging.ImageFormat]::Png)
          \$gfx.Dispose()
          \$bmp.Dispose()
          Write-Output "\$(\$bounds.Width)x\$(\$bounds.Height)"
          ''',
        ],
        timeout: const Duration(seconds: 8),
      );
      return ComputerUseActionResult(
        ok: out.succeeded && File(outputPath).existsSync(),
        summary: out.succeeded
            ? 'Captured Windows desktop (${out.stdout.trim()})'
            : 'Windows screenshot capture failed.',
        data: <String, Object?>{
          'path': outputPath,
          'dimensions': out.stdout.trim(),
        },
        error: out.succeeded ? null : out.stderr.trim(),
      );
    }

    if (_platform == 'macos') {
      final out = await _runner.run(
        '/usr/sbin/screencapture',
        <String>['-x', outputPath],
        timeout: const Duration(seconds: 6),
      );
      return ComputerUseActionResult(
        ok: out.succeeded && File(outputPath).existsSync(),
        summary: out.succeeded
            ? 'Captured macOS desktop screenshot.'
            : 'macOS screencapture failed (check Screen Recording permission).',
        data: <String, Object?>{'path': outputPath},
        error: out.succeeded ? null : out.stderr.trim(),
      );
    }

    return const ComputerUseActionResult(
      ok: false,
      summary: 'Screenshot unavailable on this platform.',
      error: 'Unsupported platform',
    );
  }

  /// Sends a mouse click at absolute virtual screen coordinates ([x], [y]).
  /// Dispatches automatically to the signed Tier-2 `uiAccess="true"` helper
  /// (`polyglot-cu-helper.exe`) on Windows when installed.
  Future<ComputerUseActionResult> clickAt(
    int x,
    int y, {
    String button = 'left',
    bool doubleClick = false,
  }) async {
    if (_platform == 'windows') {
      if (hasElevatedWindowsHelper) {
        final args = <String>[
          '--click',
          '$x',
          '$y',
          if (button == 'right') '--right',
          if (doubleClick) '--double',
        ];
        final out = await _runner.run(
          windowsHelperExePath,
          args,
          timeout: const Duration(seconds: 6),
        );
        return ComputerUseActionResult(
          ok: out.succeeded,
          summary: 'Clicked $button at ($x, $y) via uiAccess helper',
          data: const <String, Object?>{'dispatchedVia': 'uiAccess'},
          error: out.succeeded ? null : out.stderr.trim(),
        );
      }
      final downFlag = button == 'right' ? '0x0008' : '0x0002';
      final upFlag = button == 'right' ? '0x0010' : '0x0004';
      final reps = doubleClick ? 2 : 1;
      final out = await _runner.run(
        'powershell.exe',
        <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          '''
          Add-Type -TypeDefinition @"
          using System;
          using System.Runtime.InteropServices;
          public static class PolyglotWinInput {
            [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
            [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, uint dx, uint dy, uint dwData, UIntPtr dwExtraInfo);
          }
"@
          [PolyglotWinInput]::SetCursorPos($x, $y) | Out-Null
          for (\$i = 0; \$i -lt $reps; \$i++) {
            [PolyglotWinInput]::mouse_event($downFlag, 0, 0, 0, [UIntPtr]::Zero)
            [PolyglotWinInput]::mouse_event($upFlag, 0, 0, 0, [UIntPtr]::Zero)
          }
          ''',
        ],
        timeout: const Duration(seconds: 6),
      );
      return ComputerUseActionResult(
        ok: out.succeeded,
        summary: 'Clicked $button at ($x, $y)',
        error: out.succeeded ? null : out.stderr.trim(),
      );
    }

    if (_platform == 'macos') {
      final isRight = button == 'right';
      final downType = isRight ? '.rightMouseDown' : '.leftMouseDown';
      final upType = isRight ? '.rightMouseUp' : '.leftMouseUp';
      final mouseBtn = isRight ? '.right' : '.left';
      final reps = doubleClick ? 2 : 1;
      final out = await _runner.run(
        '/usr/bin/swift',
        <String>[
          '-e',
          'import CoreGraphics; let pt = CGPoint(x: $x, y: $y); '
              'for i in 1...$reps { '
              'let d = CGEvent(mouseEventSource: nil, mouseType: $downType, mouseCursorPosition: pt, mouseButton: $mouseBtn); '
              'd?.setIntegerValueField(.mouseEventClickState, value: Int64(i)); d?.post(tap: .cghidEventTap); '
              'let u = CGEvent(mouseEventSource: nil, mouseType: $upType, mouseCursorPosition: pt, mouseButton: $mouseBtn); '
              'u?.setIntegerValueField(.mouseEventClickState, value: Int64(i)); u?.post(tap: .cghidEventTap) }',
        ],
        timeout: const Duration(seconds: 6),
      );
      return ComputerUseActionResult(
        ok: out.succeeded,
        summary: 'Clicked $button at ($x, $y)',
        error: out.succeeded ? null : out.stderr.trim(),
      );
    }

    return const ComputerUseActionResult(
      ok: false,
      summary: 'Mouse click unsupported on this platform.',
      error: 'Unsupported platform',
    );
  }

  /// Performs a smooth left-button drag from ([fromX], [fromY]) to ([toX], [toY]).
  /// Dispatches to the signed Tier-2 `uiAccess` helper on Windows when installed.
  Future<ComputerUseActionResult> drag({
    required int fromX,
    required int fromY,
    required int toX,
    required int toY,
  }) async {
    if (_platform == 'windows') {
      if (hasElevatedWindowsHelper) {
        final out = await _runner.run(
          windowsHelperExePath,
          <String>['--drag', '$fromX', '$fromY', '$toX', '$toY'],
          timeout: const Duration(seconds: 6),
        );
        return ComputerUseActionResult(
          ok: out.succeeded,
          summary: 'Dragged ($fromX, $fromY) → ($toX, $toY) via uiAccess helper',
          data: const <String, Object?>{'dispatchedVia': 'uiAccess'},
          error: out.succeeded ? null : out.stderr.trim(),
        );
      }
      final out = await _runner.run(
        'powershell.exe',
        <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          '''
          Add-Type -TypeDefinition @"
          using System;
          using System.Runtime.InteropServices;
          public static class PolyglotWinDrag {
            [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
            [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
          }
"@
          [PolyglotWinDrag]::SetCursorPos($fromX, $fromY) | Out-Null
          [PolyglotWinDrag]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
          for (\$i = 1; \$i -le 10; \$i++) {
            \$cx = [int]($fromX + ($toX - $fromX) * \$i / 10)
            \$cy = [int]($fromY + ($toY - $fromY) * \$i / 10)
            [PolyglotWinDrag]::SetCursorPos(\$cx, \$cy) | Out-Null
            Start-Sleep -Milliseconds 12
          }
          [PolyglotWinDrag]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
          ''',
        ],
        timeout: const Duration(seconds: 6),
      );
      return ComputerUseActionResult(
        ok: out.succeeded,
        summary: 'Dragged ($fromX, $fromY) → ($toX, $toY)',
        error: out.succeeded ? null : out.stderr.trim(),
      );
    }

    if (_platform == 'macos') {
      final out = await _runner.run(
        '/usr/bin/swift',
        <String>[
          '-e',
          'import CoreGraphics; import Foundation; '
              'let p1 = CGPoint(x: $fromX, y: $fromY); let p2 = CGPoint(x: $toX, y: $toY); '
              'CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p1, mouseButton: .left)?.post(tap: .cghidEventTap); '
              'for i in 1...10 { let t = Double(i)/10.0; let pt = CGPoint(x: p1.x + (p2.x - p1.x)*t, y: p1.y + (p2.y - p1.y)*t); '
              'CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap); usleep(12000) }; '
              'CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p2, mouseButton: .left)?.post(tap: .cghidEventTap)',
        ],
        timeout: const Duration(seconds: 6),
      );
      return ComputerUseActionResult(
        ok: out.succeeded,
        summary: 'Dragged ($fromX, $fromY) → ($toX, $toY)',
        error: out.succeeded ? null : out.stderr.trim(),
      );
    }

    return const ComputerUseActionResult(
      ok: false,
      summary: 'Mouse drag unsupported on this platform.',
      error: 'Unsupported platform',
    );
  }

  /// Sends Unicode text into the currently focused desktop control.
  /// Uses `KEYEVENTF_UNICODE` via the signed `uiAccess` helper when installed.
  Future<ComputerUseActionResult> typeText(String text) async {
    if (_platform == 'windows') {
      final b64 = base64Encode(utf8.encode(text));
      if (hasElevatedWindowsHelper) {
        final out = await _runner.run(
          windowsHelperExePath,
          <String>['--type-b64', b64],
          timeout: const Duration(seconds: 6),
        );
        return ComputerUseActionResult(
          ok: out.succeeded,
          summary: 'Typed ${text.length} characters via uiAccess helper',
          data: const <String, Object?>{'dispatchedVia': 'uiAccess'},
          error: out.succeeded ? null : out.stderr.trim(),
        );
      }
      final out = await _runner.run(
        'powershell.exe',
        <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          '''
          Add-Type -AssemblyName System.Windows.Forms
          \$txt = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String('$b64'))
          \$escaped = [System.Text.RegularExpressions.Regex]::Replace(\$txt, '([+^%~(){}\\[\\]])', '{\$1}')
          [System.Windows.Forms.SendKeys]::SendWait(\$escaped)
          ''',
        ],
        timeout: const Duration(seconds: 6),
      );
      return ComputerUseActionResult(
        ok: out.succeeded,
        summary: 'Typed ${text.length} characters',
        error: out.succeeded ? null : out.stderr.trim(),
      );
    }

    if (_platform == 'macos') {
      final escaped = text.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
      final out = await _runner.run(
        '/usr/bin/osascript',
        <String>[
          '-e',
          'tell application "System Events" to keystroke "$escaped"',
        ],
        timeout: const Duration(seconds: 6),
      );
      return ComputerUseActionResult(
        ok: out.succeeded,
        summary: 'Typed ${text.length} characters',
        error: out.succeeded ? null : out.stderr.trim(),
      );
    }

    return const ComputerUseActionResult(
      ok: false,
      summary: 'Text input unsupported on this platform.',
      error: 'Unsupported platform',
    );
  }

  /// Opens the relevant OS permission settings pane (macOS System Settings
  /// deep-links or Windows Settings).
  Future<bool> openPermissionSettings(String checkId) async {
    try {
      if (_platform == 'macos') {
        final target = switch (checkId) {
          'mac_accessibility' =>
            'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility',
          'mac_screen' =>
            'x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture',
          _ => 'x-apple.systempreferences:com.apple.preference.security',
        };
        await Process.start('/usr/bin/open', <String>[
          target,
        ], mode: ProcessStartMode.detached);
        return true;
      }
      if (_platform == 'windows') {
        await Process.start('cmd.exe', const <String>[
          '/c',
          'start',
          'ms-settings:privacy',
        ], mode: ProcessStartMode.detached);
        return true;
      }
    } catch (_) {}
    return false;
  }

  /// Writes and launches the transparent, auditable PowerShell setup script for
  /// Windows Tier-2 `uiAccess="true"` elevated parity (prompts UAC explicitly).
  Future<String> writeWindowsElevatedSetupScript(String directoryPath) async {
    await Directory(directoryPath).create(recursive: true);
    final scriptPath = p.join(directoryPath, 'setup_windows_uiaccess.ps1');
    await File(scriptPath).writeAsString(windowsElevatedSetupScriptSource);
    return scriptPath;
  }

  /// Auditable, self-contained Windows Tier-2 `uiAccess="true"` setup script
  /// (supports `-Uninstall` for complete cleanup).
  static const String windowsElevatedSetupScriptSource = r'''
param(
  [switch]$Uninstall
)
$ErrorActionPreference = 'Stop'
$CertSubject = 'CN=Polyglot Personal UIAccess'
$InstallDir = Join-Path $env:ProgramFiles 'Polyglot'
$HelperExe = Join-Path $InstallDir 'polyglot-cu-helper.exe'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
  [Security.Principal.WindowsBuiltInRole]::Administrator
)
if (-not $isAdmin) {
  Write-Host 'Re-launching elevated PowerShell (UAC approval required)...'
  $argList = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
  if ($Uninstall) { $argList += ' -Uninstall' }
  Start-Process powershell.exe -Verb RunAs -ArgumentList $argList
  exit 0
}

if ($Uninstall) {
  if (Test-Path $InstallDir) { Remove-Item -Recurse -Force $InstallDir }
  foreach ($store in @('Cert:\LocalMachine\My','Cert:\LocalMachine\Root','Cert:\LocalMachine\TrustedPublisher')) {
    Get-ChildItem $store -ErrorAction SilentlyContinue |
      Where-Object { $_.Subject -eq $CertSubject } |
      Remove-Item -Force -ErrorAction SilentlyContinue
  }
  Write-Host 'Removed Polyglot UIAccess helper and personal signing certificate.'
  exit 0
}

Write-Host '1/4 Creating personal local Code Signing certificate...'
$cert = Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Subject -eq $CertSubject } | Select-Object -First 1
if (-not $cert) {
  $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject $CertSubject -CertStoreLocation Cert:\LocalMachine\My -NotAfter (Get-Date).AddYears(5)
}

Write-Host '2/4 Trusting personal certificate in LocalMachine Root & TrustedPublisher...'
$cerFile = Join-Path $env:TEMP 'polyglot-uiaccess.cer'
Export-Certificate -Cert $cert -FilePath $cerFile -Force | Out-Null
Import-Certificate -FilePath $cerFile -CertStoreLocation Cert:\LocalMachine\Root | Out-Null
Import-Certificate -FilePath $cerFile -CertStoreLocation Cert:\LocalMachine\TrustedPublisher | Out-Null
Remove-Item -Force $cerFile -ErrorAction SilentlyContinue

Write-Host "3/4 Building minimal uiAccess='true' helper into $InstallDir..."
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
$csPath = Join-Path $env:TEMP 'polyglot_cu_helper.cs'
$manifestPath = Join-Path $env:TEMP 'polyglot_cu_helper.manifest'

@'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v3">
    <security>
      <requestedPrivileges>
        <requestedExecutionLevel level="asInvoker" uiAccess="true" />
      </requestedPrivileges>
    </security>
  </trustInfo>
</assembly>
'@ | Set-Content -Path $manifestPath -Encoding UTF8

@'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class Program {
  const uint INPUT_MOUSE = 0;
  const uint INPUT_KEYBOARD = 1;
  const uint MOUSEEVENTF_MOVE = 0x0001;
  const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
  const uint MOUSEEVENTF_LEFTUP = 0x0004;
  const uint MOUSEEVENTF_RIGHTDOWN = 0x0008;
  const uint MOUSEEVENTF_RIGHTUP = 0x0010;
  const uint MOUSEEVENTF_VIRTUALDESK = 0x4000;
  const uint MOUSEEVENTF_ABSOLUTE = 0x8000;
  const uint KEYEVENTF_KEYUP = 0x0002;
  const uint KEYEVENTF_UNICODE = 0x0004;
  const ushort VK_RETURN = 0x0D;
  const ushort VK_TAB = 0x09;

  [StructLayout(LayoutKind.Sequential)] struct POINT { public int X; public int Y; }
  [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT {
    public int dx, dy;
    public uint mouseData, dwFlags, time;
    public UIntPtr dwExtraInfo;
  }
  [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT {
    public ushort wVk, wScan;
    public uint dwFlags, time;
    public UIntPtr dwExtraInfo;
  }
  [StructLayout(LayoutKind.Sequential)] struct HARDWAREINPUT {
    public uint uMsg;
    public ushort wParamL, wParamH;
  }
  [StructLayout(LayoutKind.Explicit)] struct INPUTUNION {
    [FieldOffset(0)] public MOUSEINPUT mi;
    [FieldOffset(0)] public KEYBDINPUT ki;
    [FieldOffset(0)] public HARDWAREINPUT hi;
  }
  [StructLayout(LayoutKind.Sequential)] struct INPUT {
    public uint type;
    public INPUTUNION U;
  }

  [DllImport("user32.dll", SetLastError = true)]
  static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);
  [DllImport("user32.dll")] static extern int GetSystemMetrics(int nIndex);
  [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT pt);

  static INPUT MouseAbs(int x, int y, uint flags) {
    int vx = GetSystemMetrics(76);
    int vy = GetSystemMetrics(77);
    int vw = Math.Max(1, GetSystemMetrics(78));
    int vh = Math.Max(1, GetSystemMetrics(79));
    int nx = (int)Math.Round((x - vx) * 65535.0 / Math.Max(1, vw - 1));
    int ny = (int)Math.Round((y - vy) * 65535.0 / Math.Max(1, vh - 1));
    var inp = new INPUT { type = INPUT_MOUSE };
    inp.U.mi = new MOUSEINPUT {
      dx = nx,
      dy = ny,
      dwFlags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK | flags
    };
    return inp;
  }

  static void Send(params INPUT[] inputs) {
    if (inputs.Length > 0) SendInput((uint)inputs.Length, inputs, Marshal.SizeOf(typeof(INPUT)));
  }

  public static int Main(string[] args) {
    if (args.Length == 0 || args[0] == "--version") {
      Console.WriteLine("polyglot-cu-helper 1.1 (uiAccess=true)");
      return 0;
    }
    if (args[0] == "--cursor") {
      POINT pt;
      if (GetCursorPos(out pt)) {
        Console.WriteLine(pt.X + "," + pt.Y);
        return 0;
      }
      return 1;
    }
    if (args[0] == "--click" && args.Length >= 3) {
      int x = int.Parse(args[1]), y = int.Parse(args[2]);
      bool right = Array.IndexOf(args, "--right") >= 0;
      bool dbl = Array.IndexOf(args, "--double") >= 0;
      uint down = right ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_LEFTDOWN;
      uint up = right ? MOUSEEVENTF_RIGHTUP : MOUSEEVENTF_LEFTUP;
      int reps = dbl ? 2 : 1;
      for (int i = 0; i < reps; i++) {
        Send(MouseAbs(x, y, 0), MouseAbs(x, y, down), MouseAbs(x, y, up));
        if (dbl && i == 0) Thread.Sleep(40);
      }
      return 0;
    }
    if (args[0] == "--drag" && args.Length >= 5) {
      int x1 = int.Parse(args[1]), y1 = int.Parse(args[2]);
      int x2 = int.Parse(args[3]), y2 = int.Parse(args[4]);
      Send(MouseAbs(x1, y1, 0), MouseAbs(x1, y1, MOUSEEVENTF_LEFTDOWN));
      const int steps = 10;
      for (int i = 1; i <= steps; i++) {
        int cx = x1 + (x2 - x1) * i / steps;
        int cy = y1 + (y2 - y1) * i / steps;
        Send(MouseAbs(cx, cy, 0));
        Thread.Sleep(12);
      }
      Send(MouseAbs(x2, y2, MOUSEEVENTF_LEFTUP));
      return 0;
    }
    if (args[0] == "--type-b64" && args.Length >= 2) {
      string text = Encoding.UTF8.GetString(Convert.FromBase64String(args[1]));
      var batch = new List<INPUT>(text.Length * 2);
      foreach (char ch in text) {
        if (ch == '\r') continue;
        if (ch == '\n' || ch == '\t') {
          ushort vk = ch == '\n' ? VK_RETURN : VK_TAB;
          var kd = new INPUT { type = INPUT_KEYBOARD };
          kd.U.ki = new KEYBDINPUT { wVk = vk };
          var ku = new INPUT { type = INPUT_KEYBOARD };
          ku.U.ki = new KEYBDINPUT { wVk = vk, dwFlags = KEYEVENTF_KEYUP };
          batch.Add(kd);
          batch.Add(ku);
        } else {
          var kd = new INPUT { type = INPUT_KEYBOARD };
          kd.U.ki = new KEYBDINPUT { wScan = ch, dwFlags = KEYEVENTF_UNICODE };
          var ku = new INPUT { type = INPUT_KEYBOARD };
          ku.U.ki = new KEYBDINPUT { wScan = ch, dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP };
          batch.Add(kd);
          batch.Add(ku);
        }
      }
      if (batch.Count > 0) Send(batch.ToArray());
      return 0;
    }
    Console.Error.WriteLine("Usage: polyglot-cu-helper --version | --cursor | --click <x> <y> [--right] [--double] | --drag <x1> <y1> <x2> <y2> | --type-b64 <b64>");
    return 2;
  }
}
'@ | Set-Content -Path $csPath -Encoding UTF8

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { throw "C# compiler not found at $csc" }
& $csc /nologo /target:exe /win32manifest:$manifestPath /out:$HelperExe $csPath
if ($LASTEXITCODE -ne 0) { throw "Compilation failed with exit code $LASTEXITCODE" }

Write-Host '4/4 Signing helper with personal local certificate...'
Set-AuthenticodeSignature -FilePath $HelperExe -Certificate $cert -HashAlgorithm SHA256 | Out-Null
Remove-Item -Force $csPath, $manifestPath -ErrorAction SilentlyContinue
Write-Host "Done! Installed signed uiAccess helper at $HelperExe."
''';
}
