import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
    this.staleAfterSignatureChange = false,
    this.adHocSignatureRisk = false,
  });

  final String id;
  final String title;
  final String detail;
  final ComputerUseCheckStatus status;
  final String? actionLabel;

  /// `true` on macOS when this permission was previously granted to an earlier
  /// binary `CDHash` and is now rejected after an app update/reinstall (even
  /// though System Settings may still display the toggle as ON).
  final bool staleAfterSignatureChange;

  /// `true` on macOS when the running bundle uses an ad-hoc signature and this
  /// permission is not currently granted, meaning a stale ON toggle from a
  /// previous install may be blocking re-granting.
  final bool adHocSignatureRisk;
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
    String? macTccStateFilePath,
  }) : _runner = processRunner ?? const IoProcessRunner(),
       _platformOverride = platformOverride?.trim(),
       _windowsHelperPathOverride = windowsHelperPathOverride?.trim(),
       _macTccStateFilePath = macTccStateFilePath?.trim();

  static const String defaultMacBundleIdentifier = 'io.github.eicc27.polyglot';

  /// Default maximum pixel edge (width or height) for downscaled Windows
  /// built-in screenshots, matching Peekaboo / Terminator (`1440px`) so LLM
  /// vision payloads stay compact while preserving UI legibility.
  static const int defaultScreenshotMaxDimension = 1440;

  /// Default JPEG encoder quality (`1..100`) when saving `.jpg`/`.jpeg`
  /// screenshots on Windows.
  static const int defaultScreenshotJpegQuality = 85;

  /// Shared Win32 C# methods enabling Per-Monitor V2 DPI awareness
  /// (`DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = (IntPtr)(-4)`) inside
  /// DPI-unaware `powershell.exe` child processes, with `SetProcessDPIAware()`
  /// fallback on older Windows builds.
  static const String _winDpiAwarenessMethodsCs = '''
            [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr value);
            [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
            public static void EnableDpiAwareness() {
              try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch {}
              try { SetProcessDPIAware(); } catch {}
            }''';

  final ProcessRunner _runner;
  final String? _platformOverride;
  final String? _windowsHelperPathOverride;
  final String? _macTccStateFilePath;
  String? _detectedMacBundleId;

  String get _platform =>
      _platformOverride ??
      (Platform.isWindows
          ? 'windows'
          : (Platform.isMacOS ? 'macos' : 'linux'));

  String get platform => _platform;
  ProcessRunner get processRunner => _runner;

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
  Future<({int x, int y})?> getCursorPosition({
    bool useElevatedHelper = true,
  }) async {
    if (_platform == 'windows') {
      CommandOutput? out;
      if (useElevatedHelper && hasElevatedWindowsHelper) {
        try {
          final helperOut = await _runner.run(
            windowsHelperExePath,
            const <String>['--cursor'],
            timeout: const Duration(seconds: 3),
          );
          if (helperOut.succeeded) {
            out = helperOut;
          }
        } catch (_) {
          // Fall back seamlessly to Tier-1 cursor read (e.g. Windows errno 740
          // ERROR_ELEVATION_REQUIRED when CreateProcess launches uiAccess exe).
        }
      }
      out ??= await _runner.run(
        'powershell.exe',
        const <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          '''
          Add-Type -TypeDefinition @"
          using System;
          using System.Runtime.InteropServices;
          public static class PolyglotWinCursor {
            [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
$_winDpiAwarenessMethodsCs
            [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT pt);
            public static string Read() {
              EnableDpiAwareness();
              POINT pt;
              return GetCursorPos(out pt) ? (pt.X + "," + pt.Y) : "";
            }
          }
"@
          [PolyglotWinCursor]::Read()
          ''',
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

  /// Inspects the currently focused foreground window so Polyglot's gateway
  /// can enforce the sensitive-app denylist and detect UIPI-elevated targets
  /// before executing any input or capture action.
  Future<DesktopWindowInfo?> getForegroundWindow() async {
    if (_platform == 'windows') {
      final out = await _runner.run(
        'powershell.exe',
        const <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r'''
          [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
          Add-Type -TypeDefinition @"
          using System;
          using System.Runtime.InteropServices;
          using System.Text;
          public static class PolyglotWinFg {
            [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
            [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
            [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
          }
"@
          $hwnd = [PolyglotWinFg]::GetForegroundWindow()
          if ($hwnd -eq [IntPtr]::Zero) { exit 1 }
          $sb = New-Object System.Text.StringBuilder 512
          [void][PolyglotWinFg]::GetWindowText($hwnd, $sb, $sb.Capacity)
          [uint32]$procId = 0
          [void][PolyglotWinFg]::GetWindowThreadProcessId($hwnd, [ref]$procId)
          $procName = ''
          $elev = $false
          try {
            $proc = Get-Process -Id $procId -ErrorAction Stop
            $procName = $proc.ProcessName
            try { $null = $proc.Handle } catch { $elev = $true }
          } catch {}
          @{ title = $sb.ToString(); processName = $procName; pid = [int]$procId; isElevated = $elev } | ConvertTo-Json -Compress
          ''',
        ],
        timeout: const Duration(seconds: 4),
      );
      if (!out.succeeded) return null;
      final trimmed = out.stdout.trim();
      if (!trimmed.startsWith('{')) return null;
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map<String, Object?>) {
          return DesktopWindowInfo(
            title: (decoded['title'] as String?) ?? '',
            processName: (decoded['processName'] as String?) ?? '',
            pid: (decoded['pid'] as num?)?.toInt() ?? 0,
            isElevated: decoded['isElevated'] == true,
          );
        }
      } catch (_) {}
      return null;
    }

    if (_platform == 'macos') {
      final out = await _runner.run(
        '/usr/bin/osascript',
        const <String>[
          '-e',
          'tell application "System Events" to set p to first application process whose frontmost is true\n'
              'set pn to name of p\n'
              'set pidVal to unix id of p\n'
              'set wt to ""\n'
              'try\n'
              '  set wt to name of front window of p\n'
              'end try\n'
              'return pn & "|" & pidVal & "|" & wt',
        ],
        timeout: const Duration(seconds: 4),
      );
      if (!out.succeeded) return null;
      final parts = out.stdout.trim().split('|');
      if (parts.isEmpty || parts[0].trim().isEmpty) return null;
      final procName = parts[0].trim();
      final pid = parts.length > 1 ? (int.tryParse(parts[1].trim()) ?? 0) : 0;
      final title = parts.length > 2 ? parts.sublist(2).join('|').trim() : '';
      return DesktopWindowInfo(
        title: title.isEmpty ? procName : title,
        processName: procName,
        pid: pid,
      );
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

  static const MethodChannel _macPermissionsChannel = MethodChannel(
    'polyglot/macos_permissions',
  );

  Future<ComputerUseReadinessReport> _checkMacOsReadiness(DateTime now) async {
    var axTrusted = false;
    var screenGranted = false;
    var adHocSigned = false;
    var checkedInProcess = false;

    if (Platform.isMacOS && !Platform.environment.containsKey('FLUTTER_TEST')) {
      try {
        final raw = await _macPermissionsChannel
            .invokeMethod<Map<Object?, Object?>>('checkPermissions');
        if (raw != null) {
          axTrusted = raw['accessibility'] == true;
          screenGranted = raw['screenRecording'] == true;
          checkedInProcess = true;
        }
      } catch (_) {}
    }

    if (!checkedInProcess) {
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
    }

    String? currentCdHash;
    try {
      final sig = await _runner.run(
        '/usr/bin/codesign',
        <String>['-dvv', Platform.resolvedExecutable],
        timeout: const Duration(seconds: 4),
      );
      final parsed = parseMacCodesignInfo('${sig.stdout}\n${sig.stderr}');
      adHocSigned = parsed.adHocSigned;
      currentCdHash = parsed.cdHash;
      if (parsed.bundleIdentifier != null) {
        _detectedMacBundleId = parsed.bundleIdentifier;
      }
    } catch (_) {}

    final storedTcc = _readMacTccGrantState();
    final prevAxCdHash = storedTcc['accessibilityCdHash'];
    final prevScreenCdHash = storedTcc['screenRecordingCdHash'];

    if (currentCdHash != null && currentCdHash.isNotEmpty) {
      var changed = false;
      if (axTrusted && prevAxCdHash != currentCdHash) {
        storedTcc['accessibilityCdHash'] = currentCdHash;
        changed = true;
      }
      if (screenGranted && prevScreenCdHash != currentCdHash) {
        storedTcc['screenRecordingCdHash'] = currentCdHash;
        changed = true;
      }
      if (changed) {
        _writeMacTccGrantState(storedTcc);
      }
    }

    final axStale =
        !axTrusted &&
        prevAxCdHash != null &&
        prevAxCdHash.isNotEmpty &&
        currentCdHash != null &&
        currentCdHash.isNotEmpty &&
        prevAxCdHash != currentCdHash;
    final screenStale =
        !screenGranted &&
        prevScreenCdHash != null &&
        prevScreenCdHash.isNotEmpty &&
        currentCdHash != null &&
        currentCdHash.isNotEmpty &&
        prevScreenCdHash != currentCdHash;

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
            : (axStale
                  ? 'Outdated after app update: System Settings may still show Polyglot enabled for a previous build signature. Reset the stale entry and re-enable it.'
                  : 'Required for reading UI hierarchies and sending clicks/keystrokes.'),
        status: axTrusted
            ? ComputerUseCheckStatus.granted
            : ComputerUseCheckStatus.needsAction,
        actionLabel: axTrusted
            ? null
            : (axStale ? 'Reset & Re-open' : 'Open Accessibility Settings'),
        staleAfterSignatureChange: axStale,
        adHocSignatureRisk: !axTrusted && adHocSigned,
      ),
      ComputerUseCheckItem(
        id: 'mac_screen',
        title: 'macOS Screen & System Audio Recording',
        detail: screenGranted
            ? 'Granted in System Settings → Privacy & Security → Screen Recording.'
            : (screenStale
                  ? 'Outdated after app update: System Settings may still show Polyglot enabled for a previous build signature. Reset the stale entry, re-enable it, and reopen Polyglot.'
                  : 'Required for visual screenshot fallback and window capture.'),
        status: screenGranted
            ? ComputerUseCheckStatus.granted
            : ComputerUseCheckStatus.needsAction,
        actionLabel: screenGranted
            ? null
            : (screenStale ? 'Reset & Re-open' : 'Open Screen Recording'),
        staleAfterSignatureChange: screenStale,
        adHocSignatureRisk: !screenGranted && adHocSigned,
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
          [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
          Add-Type -TypeDefinition @"
          using System;
          using System.Collections.Generic;
          using System.Runtime.InteropServices;
          using System.Text;
          public static class PolyglotWinEnum {
            public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
            [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc lpEnumFunc, IntPtr lParam);
            [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
            [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int max);
            [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
            public static List<Tuple<int, string>> List(int maxItems) {
              var res = new List<Tuple<int, string>>();
              EnumWindows((h, l) => {
                if (res.Count >= maxItems) return false;
                if (!IsWindowVisible(h)) return true;
                var sb = new StringBuilder(512);
                GetWindowText(h, sb, sb.Capacity);
                string title = sb.ToString().Trim();
                if (title.Length == 0) return true;
                uint pid;
                GetWindowThreadProcessId(h, out pid);
                res.Add(Tuple.Create((int)pid, title));
                return true;
              }, IntPtr.Zero);
              return res;
            }
          }
"@
          \$raw = [PolyglotWinEnum]::List($limit)
          \$items = foreach (\$entry in \$raw) {
            \$pidVal = \$entry.Item1
            \$procName = ''
            \$elev = \$false
            try {
              \$p = Get-Process -Id \$pidVal -ErrorAction Stop
              \$procName = \$p.ProcessName
              try { \$null = \$p.Handle } catch { \$elev = \$true }
            } catch { \$elev = \$true }
            [PSCustomObject]@{ title = \$entry.Item2; processName = \$procName; pid = \$pidVal; isElevated = \$elev }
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
          'tell application "System Events"\n'
              '  set out to ""\n'
              '  repeat with p in (every process whose background only is false)\n'
              '    set pn to name of p\n'
              '    set pidVal to unix id of p\n'
              '    set wt to ""\n'
              '    try\n'
              '      set wt to name of front window of p\n'
              '    end try\n'
              '    set out to out & pn & "|" & pidVal & "|" & wt & linefeed\n'
              '  end repeat\n'
              '  return out\n'
              'end tell',
        ],
        timeout: const Duration(seconds: 6),
      );
      if (!out.succeeded) return const [];
      final raw = out.stdout.trim();
      if (raw.isEmpty) return const [];
      if (raw.contains('|')) {
        final windows = <DesktopWindowInfo>[];
        for (final line in raw.split('\n')) {
          final trimmed = line.trim();
          if (trimmed.isEmpty) continue;
          final parts = trimmed.split('|');
          final procName = parts[0].trim();
          if (procName.isEmpty) continue;
          final pid = parts.length > 1
              ? (int.tryParse(parts[1].trim()) ?? 0)
              : 0;
          final title = parts.length > 2
              ? parts.sublist(2).join('|').trim()
              : '';
          windows.add(
            DesktopWindowInfo(
              title: title.isEmpty ? procName : title,
              processName: procName,
              pid: pid,
            ),
          );
          if (windows.length >= limit) break;
        }
        return windows;
      }
      // Legacy fallback for simple comma-separated test outputs.
      final names = raw
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty && int.tryParse(s) == null)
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
          [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
          Add-Type -TypeDefinition @"
          using System;
          using System.Runtime.InteropServices;
          public static class PolyglotWinDpi {
$_winDpiAwarenessMethodsCs
          }
"@
          [PolyglotWinDpi]::EnableDpiAwareness()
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

  static String _screenshotMimeTypeForPath(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) {
      return 'image/jpeg';
    }
    return 'image/png';
  }

  /// Parses stdout from the Windows built-in screenshot helper into structured
  /// coordinate-space metadata, with a backwards-compatible fallback for
  /// legacy `"WxH"` stdout strings.
  static Map<String, Object?> parseWindowsScreenshotMetadata(
    String rawStdout, {
    required String path,
    required String mimeType,
  }) {
    final trimmed = rawStdout.trim();
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map<Object?, Object?>) {
          final left = (decoded['left'] as num?)?.toInt() ?? 0;
          final top = (decoded['top'] as num?)?.toInt() ?? 0;
          final desktopW = (decoded['desktopWidth'] as num?)?.toInt();
          final desktopH = (decoded['desktopHeight'] as num?)?.toInt();
          final imageW = (decoded['imageWidth'] as num?)?.toInt() ?? desktopW;
          final imageH = (decoded['imageHeight'] as num?)?.toInt() ?? desktopH;
          if (desktopW != null &&
              desktopH != null &&
              desktopW > 0 &&
              desktopH > 0 &&
              imageW != null &&
              imageH != null &&
              imageW > 0 &&
              imageH > 0) {
            return <String, Object?>{
              'path': path,
              'mimeType': mimeType,
              'dimensions': '${imageW}x$imageH',
              'desktopDimensions': '${desktopW}x$desktopH',
              'desktopBounds': <String, int>{
                'left': left,
                'top': top,
                'width': desktopW,
                'height': desktopH,
              },
              'imageWidth': imageW,
              'imageHeight': imageH,
              'scaleX': desktopW / imageW,
              'scaleY': desktopH / imageH,
              'coordinateSpace': 'physical_desktop_px',
            };
          }
        }
      } catch (_) {}
    }

    final legacyMatch = RegExp(r'^(\d+)x(\d+)$').firstMatch(trimmed);
    if (legacyMatch != null) {
      final w = int.parse(legacyMatch.group(1)!);
      final h = int.parse(legacyMatch.group(2)!);
      if (w > 0 && h > 0) {
        return <String, Object?>{
          'path': path,
          'mimeType': mimeType,
          'dimensions': '${w}x$h',
          'desktopDimensions': '${w}x$h',
          'desktopBounds': <String, int>{
            'left': 0,
            'top': 0,
            'width': w,
            'height': h,
          },
          'imageWidth': w,
          'imageHeight': h,
          'scaleX': 1.0,
          'scaleY': 1.0,
          'coordinateSpace': 'physical_desktop_px',
        };
      }
    }

    return <String, Object?>{
      'path': path,
      'mimeType': mimeType,
      'dimensions': trimmed,
    };
  }

  /// Captures a desktop screenshot to [outputPath].
  ///
  /// On Windows, enables Per-Monitor V2 DPI awareness before reading virtual
  /// screen bounds (`GetSystemMetrics(76..79)`) so scaled HiDPI displays
  /// capture the entire physical desktop without cropping, downscales cleanly
  /// to at most [maxDimension] pixels along the longest edge (when positive),
  /// encodes JPEG (quality [jpegQuality]) for `.jpg`/`.jpeg` targets or PNG
  /// otherwise, and returns `desktopBounds` + `scaleX`/`scaleY` metadata.
  Future<ComputerUseActionResult> captureScreenshot(
    String outputPath, {
    int maxDimension = defaultScreenshotMaxDimension,
    int jpegQuality = defaultScreenshotJpegQuality,
  }) async {
    await Directory(p.dirname(outputPath)).create(recursive: true);
    if (_platform == 'windows') {
      final escaped = outputPath.replaceAll("'", "''");
      final safeMaxDim = maxDimension < 0 ? 0 : maxDimension;
      final clampedQuality = jpegQuality.clamp(1, 100);
      final mimeType = _screenshotMimeTypeForPath(outputPath);
      final out = await _runner.run(
        'powershell.exe',
        <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          '''
          [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
          Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @"
          using System;
          using System.Drawing;
          using System.Drawing.Drawing2D;
          using System.Drawing.Imaging;
          using System.Globalization;
          using System.Runtime.InteropServices;
          public static class PolyglotWinCapture {
$_winDpiAwarenessMethodsCs
            [DllImport("user32.dll")] static extern int GetSystemMetrics(int nIndex);
            public static string Capture(string path, int maxDim, long quality) {
              EnableDpiAwareness();
              int vx = GetSystemMetrics(76);
              int vy = GetSystemMetrics(77);
              int vw = Math.Max(1, GetSystemMetrics(78));
              int vh = Math.Max(1, GetSystemMetrics(79));
              int outW = vw;
              int outH = vh;
              if (maxDim > 0 && Math.Max(vw, vh) > maxDim) {
                double ratio = (double)maxDim / Math.Max(vw, vh);
                outW = Math.Max(1, (int)Math.Round(vw * ratio));
                outH = Math.Max(1, (int)Math.Round(vh * ratio));
              }
              using (var raw = new Bitmap(vw, vh)) {
                using (var gfx = Graphics.FromImage(raw)) {
                  gfx.CopyFromScreen(vx, vy, 0, 0, new Size(vw, vh), CopyPixelOperation.SourceCopy);
                }
                Bitmap target = raw;
                Bitmap resized = null;
                try {
                  if (outW != vw || outH != vh) {
                    resized = new Bitmap(outW, outH);
                    using (var rg = Graphics.FromImage(resized)) {
                      rg.CompositingQuality = CompositingQuality.HighQuality;
                      rg.InterpolationMode = InterpolationMode.HighQualityBicubic;
                      rg.SmoothingMode = SmoothingMode.HighQuality;
                      rg.PixelOffsetMode = PixelOffsetMode.HighQuality;
                      rg.DrawImage(raw, 0, 0, outW, outH);
                    }
                    target = resized;
                  }
                  bool isJpeg = path.EndsWith(".jpg", StringComparison.OrdinalIgnoreCase)
                    || path.EndsWith(".jpeg", StringComparison.OrdinalIgnoreCase);
                  if (isJpeg) {
                    ImageCodecInfo jpegCodec = null;
                    foreach (var codec in ImageCodecInfo.GetImageEncoders()) {
                      if (string.Equals(codec.MimeType, "image/jpeg", StringComparison.OrdinalIgnoreCase)) {
                        jpegCodec = codec;
                        break;
                      }
                    }
                    if (jpegCodec != null) {
                      using (var ep = new EncoderParameters(1)) {
                        ep.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, Math.Max(1L, Math.Min(100L, quality)));
                        target.Save(path, jpegCodec, ep);
                      }
                    } else {
                      target.Save(path, ImageFormat.Jpeg);
                    }
                  } else {
                    target.Save(path, ImageFormat.Png);
                  }
                } finally {
                  if (resized != null) resized.Dispose();
                }
              }
              return string.Format(
                CultureInfo.InvariantCulture,
                "{{\\"left\\":{0},\\"top\\":{1},\\"desktopWidth\\":{2},\\"desktopHeight\\":{3},\\"imageWidth\\":{4},\\"imageHeight\\":{5}}}",
                vx, vy, vw, vh, outW, outH
              );
            }
          }
"@
          [PolyglotWinCapture]::Capture('$escaped', $safeMaxDim, $clampedQuality)
          ''',
        ],
        timeout: const Duration(seconds: 10),
      );
      final meta = parseWindowsScreenshotMetadata(
        out.stdout,
        path: outputPath,
        mimeType: mimeType,
      );
      final imageDims = (meta['dimensions'] as String?) ?? '';
      final desktopDims = meta['desktopDimensions'] as String?;
      final summary = !out.succeeded
          ? 'Windows screenshot capture failed.'
          : (desktopDims != null &&
                    imageDims.isNotEmpty &&
                    desktopDims != imageDims
                ? 'Captured Windows desktop ($desktopDims physical, downscaled to $imageDims; map image coords via desktopBounds.left + x*scaleX, desktopBounds.top + y*scaleY)'
                : (imageDims.isNotEmpty
                      ? 'Captured Windows desktop ($imageDims)'
                      : 'Captured Windows desktop'));
      return ComputerUseActionResult(
        ok: out.succeeded && File(outputPath).existsSync(),
        summary: summary,
        data: meta,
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
        data: <String, Object?>{
          'path': outputPath,
          'mimeType': _screenshotMimeTypeForPath(outputPath),
        },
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
  /// Dispatches to the signed Tier-2 `uiAccess="true"` helper
  /// (`polyglot-cu-helper.exe`) on Windows when [useElevatedHelper] is true
  /// and the helper is installed.
  Future<ComputerUseActionResult> clickAt(
    int x,
    int y, {
    String button = 'left',
    bool doubleClick = false,
    bool useElevatedHelper = true,
  }) async {
    if (_platform == 'windows') {
      if (useElevatedHelper && hasElevatedWindowsHelper) {
        final args = <String>[
          '--click',
          '$x',
          '$y',
          if (button == 'right') '--right',
          if (doubleClick) '--double',
        ];
        try {
          final out = await _runner.run(
            windowsHelperExePath,
            args,
            timeout: const Duration(seconds: 6),
          );
          if (out.succeeded) {
            return ComputerUseActionResult(
              ok: true,
              summary: 'Clicked $button at ($x, $y) via uiAccess helper',
              data: const <String, Object?>{'dispatchedVia': 'uiAccess'},
            );
          }
        } catch (_) {
          // Gracefully fall back to Tier-1 Win32 input if helper cannot launch
          // directly via CreateProcess (e.g. Windows errno 740 elevation error).
        }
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
$_winDpiAwarenessMethodsCs
            [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
            [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, uint dx, uint dy, uint dwData, UIntPtr dwExtraInfo);
          }
"@
          [PolyglotWinInput]::EnableDpiAwareness()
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
  /// Dispatches to the signed Tier-2 `uiAccess` helper on Windows when
  /// [useElevatedHelper] is true and the helper is installed.
  Future<ComputerUseActionResult> drag({
    required int fromX,
    required int fromY,
    required int toX,
    required int toY,
    bool useElevatedHelper = true,
  }) async {
    if (_platform == 'windows') {
      if (useElevatedHelper && hasElevatedWindowsHelper) {
        try {
          final out = await _runner.run(
            windowsHelperExePath,
            <String>['--drag', '$fromX', '$fromY', '$toX', '$toY'],
            timeout: const Duration(seconds: 6),
          );
          if (out.succeeded) {
            return ComputerUseActionResult(
              ok: true,
              summary:
                  'Dragged ($fromX, $fromY) → ($toX, $toY) via uiAccess helper',
              data: const <String, Object?>{'dispatchedVia': 'uiAccess'},
            );
          }
        } catch (_) {
          // Fall back to Tier-1 Win32 drag if uiAccess helper fails to launch.
        }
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
$_winDpiAwarenessMethodsCs
            [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
            [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
          }
"@
          [PolyglotWinDrag]::EnableDpiAwareness()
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
  /// Uses `KEYEVENTF_UNICODE` via the signed `uiAccess` helper when
  /// [useElevatedHelper] is true and installed, or Win32 `SendInput`
  /// (`KEYEVENTF_UNICODE`) directly on Tier-1 Windows.
  Future<ComputerUseActionResult> typeText(
    String text, {
    bool useElevatedHelper = true,
  }) async {
    if (_platform == 'windows') {
      final b64 = base64Encode(utf8.encode(text));
      if (useElevatedHelper && hasElevatedWindowsHelper) {
        try {
          final out = await _runner.run(
            windowsHelperExePath,
            <String>['--type-b64', b64],
            timeout: const Duration(seconds: 6),
          );
          if (out.succeeded) {
            return ComputerUseActionResult(
              ok: true,
              summary: 'Typed ${text.length} characters via uiAccess helper',
              data: const <String, Object?>{'dispatchedVia': 'uiAccess'},
            );
          }
        } catch (_) {
          // Fall back to Tier-1 Win32 KEYEVENTF_UNICODE SendInput if helper
          // throws Windows errno 740 (ERROR_ELEVATION_REQUIRED).
        }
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
          using System.Collections.Generic;
          using System.Runtime.InteropServices;
          using System.Text;
          public static class PolyglotWinUnicodeType {
            const uint INPUT_KEYBOARD = 1;
            const uint KEYEVENTF_KEYUP = 0x0002;
            const uint KEYEVENTF_UNICODE = 0x0004;
            const ushort VK_RETURN = 0x0D;
            const ushort VK_TAB = 0x09;
            [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public UIntPtr dwExtraInfo; }
            [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public UIntPtr dwExtraInfo; }
            [StructLayout(LayoutKind.Sequential)] struct HARDWAREINPUT { public uint uMsg; public ushort wParamL, wParamH; }
            [StructLayout(LayoutKind.Explicit)] struct INPUTUNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; [FieldOffset(0)] public HARDWAREINPUT hi; }
            [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public INPUTUNION U; }
            [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] p, int cb);
            public static void TypeB64(string b64) {
              string s = Encoding.UTF8.GetString(Convert.FromBase64String(b64));
              var list = new List<INPUT>(s.Length * 2);
              foreach (char ch in s) {
                if (ch == '\\r') continue;
                if (ch == '\\n' || ch == '\\t') {
                  ushort vk = ch == '\\n' ? VK_RETURN : VK_TAB;
                  var d = new INPUT { type = INPUT_KEYBOARD }; d.U.ki = new KEYBDINPUT { wVk = vk };
                  var u = new INPUT { type = INPUT_KEYBOARD }; u.U.ki = new KEYBDINPUT { wVk = vk, dwFlags = KEYEVENTF_KEYUP };
                  list.Add(d); list.Add(u);
                } else {
                  var d = new INPUT { type = INPUT_KEYBOARD }; d.U.ki = new KEYBDINPUT { wScan = ch, dwFlags = KEYEVENTF_UNICODE };
                  var u = new INPUT { type = INPUT_KEYBOARD }; u.U.ki = new KEYBDINPUT { wScan = ch, dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP };
                  list.Add(d); list.Add(u);
                }
              }
              if (list.Count > 0) SendInput((uint)list.Count, list.ToArray(), Marshal.SizeOf(typeof(INPUT)));
            }
          }
"@
          [PolyglotWinUnicodeType]::TypeB64('$b64')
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
      final isPurePrintableAscii = RegExp(r'^[\x20-\x7E]+$').hasMatch(text);
      final script = isPurePrintableAscii
          ? '''
on run argv
  tell application "System Events" to keystroke (item 1 of argv)
end run
'''
          : '''
on run argv
  set txt to item 1 of argv
  set hadClip to false
  set prevClip to ""
  try
    set prevClip to (the clipboard as «class utf8»)
    set hadClip to true
  end try
  set the clipboard to txt
  delay 0.03
  tell application "System Events" to keystroke "v" using command down
  delay 0.12
  if hadClip then
    try
      set the clipboard to prevClip
    end try
  end if
end run
''';
      final out = await _runner.run(
        '/usr/bin/osascript',
        <String>['-e', script, '--', text],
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

  /// Sends a keyboard shortcut / key chord (e.g. `Ctrl+S`, `Alt+Tab`, `Enter`,
  /// `Cmd+Shift+P`) via native OS keyboard events.
  Future<ComputerUseActionResult> pressHotkey(String keys) async {
    final trimmed = keys.trim();
    if (trimmed.isEmpty) {
      return const ComputerUseActionResult(
        ok: false,
        summary: 'Hotkey expression is empty.',
        error: 'Missing keys expression',
      );
    }

    final tokens = trimmed
        .split('+')
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    if (tokens.isEmpty) {
      return const ComputerUseActionResult(
        ok: false,
        summary: 'Hotkey expression is empty.',
        error: 'Missing keys expression',
      );
    }

    if (_platform == 'windows') {
      final vks = <int>[];
      for (final token in tokens) {
        final vk = _winVirtualKey(token);
        if (vk == null) {
          return ComputerUseActionResult(
            ok: false,
            summary: 'Unsupported hotkey token "$token".',
            error: 'Unsupported hotkey token: $token',
          );
        }
        vks.add(vk);
      }
      final vkCsv = vks.join(',');
      final out = await _runner.run(
        'powershell.exe',
        <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          '''
          Add-Type -TypeDefinition @"
          using System;
          using System.Collections.Generic;
          using System.Runtime.InteropServices;
          public static class PolyglotWinHotkey {
            const uint INPUT_KEYBOARD = 1;
            const uint KEYEVENTF_KEYUP = 0x0002;
            [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public UIntPtr dwExtraInfo; }
            [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public UIntPtr dwExtraInfo; }
            [StructLayout(LayoutKind.Sequential)] struct HARDWAREINPUT { public uint uMsg; public ushort wParamL, wParamH; }
            [StructLayout(LayoutKind.Explicit)] struct INPUTUNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; [FieldOffset(0)] public HARDWAREINPUT hi; }
            [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public INPUTUNION U; }
            [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] p, int cb);
            public static void Press(ushort[] keys) {
              var list = new List<INPUT>(keys.Length * 2);
              for (int i = 0; i < keys.Length; i++) {
                var d = new INPUT { type = INPUT_KEYBOARD }; d.U.ki = new KEYBDINPUT { wVk = keys[i] }; list.Add(d);
              }
              for (int i = keys.Length - 1; i >= 0; i--) {
                var u = new INPUT { type = INPUT_KEYBOARD }; u.U.ki = new KEYBDINPUT { wVk = keys[i], dwFlags = KEYEVENTF_KEYUP }; list.Add(u);
              }
              if (list.Count > 0) SendInput((uint)list.Count, list.ToArray(), Marshal.SizeOf(typeof(INPUT)));
            }
          }
"@
          [PolyglotWinHotkey]::Press([uint16[]]@($vkCsv))
          ''',
        ],
        timeout: const Duration(seconds: 6),
      );
      return ComputerUseActionResult(
        ok: out.succeeded,
        summary: 'Pressed hotkey "$trimmed"',
        error: out.succeeded ? null : out.stderr.trim(),
      );
    }

    if (_platform == 'macos') {
      final modifiers = <String>[];
      String? primaryKey;
      for (final token in tokens) {
        switch (token.toLowerCase()) {
          case 'cmd':
          case 'command':
          case 'meta':
          case 'super':
            modifiers.add('.maskCommand');
          case 'ctrl':
          case 'control':
            modifiers.add('.maskControl');
          case 'alt':
          case 'option':
          case 'opt':
            modifiers.add('.maskAlternate');
          case 'shift':
            modifiers.add('.maskShift');
          default:
            primaryKey = token;
        }
      }
      final keyCode = primaryKey != null ? _macKeyCode(primaryKey) : null;
      if (keyCode == null) {
        return ComputerUseActionResult(
          ok: false,
          summary: 'Unsupported macOS hotkey "$trimmed".',
          error: 'Unsupported key: ${primaryKey ?? trimmed}',
        );
      }
      final flagsExpr = modifiers.isEmpty
          ? 'CGEventFlags()'
          : 'CGEventFlags([${modifiers.join(', ')}])';
      final out = await _runner.run(
        '/usr/bin/swift',
        <String>[
          '-e',
          'import CoreGraphics; '
              'let src = CGEventSource(stateID: .hidSystemState); '
              'let d = CGEvent(keyboardEventSource: src, virtualKey: $keyCode, keyDown: true); '
              'd?.flags = $flagsExpr; d?.post(tap: .cghidEventTap); '
              'let u = CGEvent(keyboardEventSource: src, virtualKey: $keyCode, keyDown: false); '
              'u?.flags = $flagsExpr; u?.post(tap: .cghidEventTap)',
        ],
        timeout: const Duration(seconds: 6),
      );
      return ComputerUseActionResult(
        ok: out.succeeded,
        summary: 'Pressed hotkey "$trimmed"',
        error: out.succeeded ? null : out.stderr.trim(),
      );
    }

    return const ComputerUseActionResult(
      ok: false,
      summary: 'Hotkey input unsupported on this platform.',
      error: 'Unsupported platform',
    );
  }

  /// Sends vertical ([deltaY], positive = down, negative = up) and/or
  /// horizontal ([deltaX], positive = right, negative = left) wheel scrolling,
  /// optionally positioning the cursor at ([x], [y]) first.
  Future<ComputerUseActionResult> scroll({
    required int deltaY,
    int deltaX = 0,
    int? x,
    int? y,
  }) async {
    if (_platform == 'windows') {
      final moveLine = (x != null && y != null)
          ? '[PolyglotWinScroll]::SetCursorPos($x, $y) | Out-Null'
          : '';
      // Win32 WHEEL_DELTA is +120 for scroll up, -120 for scroll down.
      final wheelY = -deltaY * 120;
      final wheelX = deltaX * 120;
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
          public static class PolyglotWinScroll {
$_winDpiAwarenessMethodsCs
            [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
            [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, int d, UIntPtr e);
          }
"@
          [PolyglotWinScroll]::EnableDpiAwareness()
          $moveLine
          if ($wheelY -ne 0) { [PolyglotWinScroll]::mouse_event(0x0800, 0, 0, $wheelY, [UIntPtr]::Zero) }
          if ($wheelX -ne 0) { [PolyglotWinScroll]::mouse_event(0x1000, 0, 0, $wheelX, [UIntPtr]::Zero) }
          ''',
        ],
        timeout: const Duration(seconds: 6),
      );
      return ComputerUseActionResult(
        ok: out.succeeded,
        summary: 'Scrolled (deltaX: $deltaX, deltaY: $deltaY)',
        error: out.succeeded ? null : out.stderr.trim(),
      );
    }

    if (_platform == 'macos') {
      final moveExpr = (x != null && y != null)
          ? 'CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: $x, y: $y), mouseButton: .left)?.post(tap: .cghidEventTap); '
          : '';
      final out = await _runner.run(
        '/usr/bin/swift',
        <String>[
          '-e',
          'import CoreGraphics; $moveExpr'
              'CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: ${-deltaY}, wheel2: ${-deltaX}, wheel3: 0)?.post(tap: .cghidEventTap)',
        ],
        timeout: const Duration(seconds: 6),
      );
      return ComputerUseActionResult(
        ok: out.succeeded,
        summary: 'Scrolled (deltaX: $deltaX, deltaY: $deltaY)',
        error: out.succeeded ? null : out.stderr.trim(),
      );
    }

    return const ComputerUseActionResult(
      ok: false,
      summary: 'Scroll unsupported on this platform.',
      error: 'Unsupported platform',
    );
  }

  /// Brings a visible desktop window matching [pid], [processName], or
  /// [windowTitleContains] to the foreground.
  Future<ComputerUseActionResult> focusWindow({
    String? windowTitleContains,
    String? processName,
    int? pid,
  }) async {
    final titleNeedle = (windowTitleContains ?? '').trim();
    final procNeedle = (processName ?? '').trim();
    if (titleNeedle.isEmpty && procNeedle.isEmpty && pid == null) {
      return const ComputerUseActionResult(
        ok: false,
        summary: 'Specify windowTitle, processName, or pid to focus a window.',
        error: 'Missing target window selector',
      );
    }

    if (_platform == 'windows') {
      final safeTitle = titleNeedle.replaceAll("'", "''");
      final safeProc = procNeedle.replaceAll("'", "''");
      final targetPid = pid ?? 0;
      final out = await _runner.run(
        'powershell.exe',
        <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          '''
          [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
          Add-Type -TypeDefinition @"
          using System;
          using System.Runtime.InteropServices;
          public static class PolyglotWinFocus {
            [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
            [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
            [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
          }
"@
          \$procs = Get-Process | Where-Object { \$_.MainWindowHandle -ne 0 }
          \$match = \$null
          foreach (\$p in \$procs) {
            if ($targetPid -gt 0 -and \$p.Id -eq $targetPid) { \$match = \$p; break }
            if ('$safeProc' -ne '' -and \$p.ProcessName.ToLower().Contains('$safeProc'.ToLower())) { \$match = \$p; break }
            if ('$safeTitle' -ne '' -and \$p.MainWindowTitle.ToLower().Contains('$safeTitle'.ToLower())) { \$match = \$p; break }
          }
          if (\$null -eq \$match) {
            @{ ok = \$false; error = 'No matching window found' } | ConvertTo-Json -Compress
            exit 0
          }
          \$h = \$match.MainWindowHandle
          if ([PolyglotWinFocus]::IsIconic(\$h)) { [void][PolyglotWinFocus]::ShowWindow(\$h, 9) }
          \$focused = [PolyglotWinFocus]::SetForegroundWindow(\$h)
          \$elev = \$false
          try { \$null = \$match.Handle } catch { \$elev = \$true }
          @{ ok = \$focused; title = \$match.MainWindowTitle; processName = \$match.ProcessName; pid = \$match.Id; isElevated = \$elev } | ConvertTo-Json -Compress
          ''',
        ],
        timeout: const Duration(seconds: 6),
      );
      if (!out.succeeded) {
        return ComputerUseActionResult(
          ok: false,
          summary: 'Focus window failed.',
          error: out.stderr.trim().isNotEmpty ? out.stderr.trim() : out.stdout,
        );
      }
      try {
        final decoded = jsonDecode(out.stdout.trim());
        if (decoded is Map<String, Object?>) {
          final ok = decoded['ok'] == true;
          return ComputerUseActionResult(
            ok: ok,
            summary: ok
                ? 'Focused window "${decoded['title'] ?? decoded['processName']}"'
                : 'Could not focus target window.',
            data: decoded,
            error: ok ? null : ((decoded['error'] as String?) ?? 'Focus rejected'),
          );
        }
      } catch (_) {}
      return ComputerUseActionResult(
        ok: false,
        summary: 'Unexpected focus response.',
        error: out.stdout.trim(),
      );
    }

    if (_platform == 'macos') {
      final needle = (procNeedle.isNotEmpty ? procNeedle : titleNeedle)
          .replaceAll(r'\', r'\\')
          .replaceAll('"', r'\"');
      final out = await _runner.run(
        '/usr/bin/osascript',
        <String>[
          '-e',
          'tell application "System Events" to set frontmost of first application process whose name contains "$needle" to true',
        ],
        timeout: const Duration(seconds: 6),
      );
      return ComputerUseActionResult(
        ok: out.succeeded,
        summary: out.succeeded
            ? 'Focused macOS app matching "$needle"'
            : 'Could not focus macOS app matching "$needle".',
        error: out.succeeded ? null : out.stderr.trim(),
      );
    }

    return const ComputerUseActionResult(
      ok: false,
      summary: 'Focus window unsupported on this platform.',
      error: 'Unsupported platform',
    );
  }

  static int? _winVirtualKey(String token) {
    final lower = token.trim().toLowerCase();
    if (lower.length == 1) {
      final code = lower.codeUnitAt(0);
      if (code >= 0x61 && code <= 0x7A) return code - 0x20; // A-Z
      if (code >= 0x30 && code <= 0x39) return code; // 0-9
    }
    return switch (lower) {
      'ctrl' || 'control' => 0x11,
      'alt' || 'option' || 'opt' => 0x12,
      'shift' => 0x10,
      'win' || 'meta' || 'cmd' || 'command' || 'super' => 0x5B,
      'enter' || 'return' => 0x0D,
      'esc' || 'escape' => 0x1B,
      'tab' => 0x09,
      'space' => 0x20,
      'backspace' || 'back' => 0x08,
      'delete' || 'del' => 0x2E,
      'home' => 0x24,
      'end' => 0x23,
      'pageup' || 'pgup' => 0x21,
      'pagedown' || 'pgdn' => 0x22,
      'left' => 0x25,
      'up' => 0x26,
      'right' => 0x27,
      'down' => 0x28,
      'f1' => 0x70,
      'f2' => 0x71,
      'f3' => 0x72,
      'f4' => 0x73,
      'f5' => 0x74,
      'f6' => 0x75,
      'f7' => 0x76,
      'f8' => 0x77,
      'f9' => 0x78,
      'f10' => 0x79,
      'f11' => 0x7A,
      'f12' => 0x7B,
      _ => null,
    };
  }

  static int? _macKeyCode(String token) {
    final lower = token.trim().toLowerCase();
    return switch (lower) {
      'a' => 0,
      's' => 1,
      'd' => 2,
      'f' => 3,
      'h' => 4,
      'g' => 5,
      'z' => 6,
      'x' => 7,
      'c' => 8,
      'v' => 9,
      'b' => 11,
      'q' => 12,
      'w' => 13,
      'e' => 14,
      'r' => 15,
      'y' => 16,
      't' => 17,
      '1' => 18,
      '2' => 19,
      '3' => 20,
      '4' => 21,
      '6' => 22,
      '5' => 23,
      '9' => 25,
      '7' => 26,
      '8' => 28,
      '0' => 29,
      'o' => 31,
      'u' => 32,
      'i' => 34,
      'p' => 35,
      'return' || 'enter' => 36,
      'l' => 37,
      'j' => 38,
      'k' => 40,
      'n' => 45,
      'm' => 46,
      'tab' => 48,
      'space' => 49,
      'backspace' || 'delete' => 51,
      'esc' || 'escape' => 53,
      'left' => 123,
      'right' => 124,
      'down' => 125,
      'up' => 126,
      _ => null,
    };
  }

  /// Parses `codesign -dvv` output for ad-hoc status, binary `CDHash`, and
  /// bundle `Identifier`.
  static ({bool adHocSigned, String? cdHash, String? bundleIdentifier})
  parseMacCodesignInfo(String rawOutput) {
    final lower = rawOutput.toLowerCase();
    final adHoc = lower.contains('signature=adhoc');
    final cdHashMatch = RegExp(
      r'^CDHash=([0-9a-fA-F]+)$',
      multiLine: true,
    ).firstMatch(rawOutput);
    final idMatch = RegExp(
      r'^Identifier=(.+)$',
      multiLine: true,
    ).firstMatch(rawOutput);
    final id = idMatch?.group(1)?.trim();
    return (
      adHocSigned: adHoc,
      cdHash: cdHashMatch?.group(1)?.trim().toLowerCase(),
      bundleIdentifier: (id != null && id.contains('.')) ? id : null,
    );
  }

  Map<String, String> _readMacTccGrantState() {
    final path = _macTccStateFilePath;
    if (path == null || path.isEmpty) return <String, String>{};
    try {
      final file = File(path);
      if (!file.existsSync()) return <String, String>{};
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, Object?>) return <String, String>{};
      final out = <String, String>{};
      for (final entry in decoded.entries) {
        if (entry.value is String && (entry.value! as String).isNotEmpty) {
          out[entry.key] = entry.value! as String;
        }
      }
      return out;
    } catch (_) {
      return <String, String>{};
    }
  }

  void _writeMacTccGrantState(Map<String, String> state) {
    final path = _macTccStateFilePath;
    if (path == null || path.isEmpty) return;
    try {
      final file = File(path);
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      file.writeAsStringSync(jsonEncode(state));
    } catch (_) {}
  }

  /// Clears a stale macOS TCC grant for [checkId] (`mac_accessibility` or
  /// `mac_screen`) via Apple's official `/usr/bin/tccutil reset` (no sudo
  /// required for the app's own bundle ID), then immediately re-registers and
  /// opens the matching macOS System Settings pane.
  Future<bool> resetAndOpenMacOsPermission(String checkId) async {
    if (_platform != 'macos') return false;
    final service = switch (checkId) {
      'mac_accessibility' => 'Accessibility',
      'mac_screen' => 'ScreenCapture',
      _ => null,
    };
    if (service == null) return openPermissionSettings(checkId);

    final bundleId = _detectedMacBundleId ?? defaultMacBundleIdentifier;
    try {
      await _runner.run(
        '/usr/bin/tccutil',
        <String>['reset', service, bundleId],
        timeout: const Duration(seconds: 5),
      );
    } catch (_) {
      // Best-effort reset: still open System Settings even if tccutil fails.
    }

    final stored = _readMacTccGrantState();
    final key = checkId == 'mac_accessibility'
        ? 'accessibilityCdHash'
        : 'screenRecordingCdHash';
    if (stored.remove(key) != null) {
      _writeMacTccGrantState(stored);
    }

    return openPermissionSettings(checkId);
  }

  /// Opens the relevant OS permission settings pane (macOS System Settings
  /// deep-links or Windows Settings). On macOS, first invokes native TCC
  /// registration (`AXIsProcessTrustedWithOptions` / `CGRequestScreenCaptureAccess`)
  /// so `polyglot.app` is registered in the System Settings list.
  Future<bool> openPermissionSettings(String checkId) async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return true;
    }
    try {
      if (_platform == 'macos') {
        if (checkId == 'mac_reveal_app') {
          try {
            await _macPermissionsChannel.invokeMethod<bool>(
              'revealAppInFinder',
            );
            return true;
          } catch (_) {
            final appBundle = _resolveMacAppBundlePath();
            if (appBundle != null) {
              await Process.start('/usr/bin/open', <String>[
                '-R',
                appBundle,
              ], mode: ProcessStartMode.detached);
              return true;
            }
            return false;
          }
        }

        if (Platform.isMacOS &&
            !Platform.environment.containsKey('FLUTTER_TEST')) {
          try {
            if (checkId == 'mac_accessibility') {
              await _macPermissionsChannel.invokeMethod<bool>(
                'requestAccessibility',
              );
            } else if (checkId == 'mac_screen') {
              await _macPermissionsChannel.invokeMethod<bool>(
                'requestScreenRecording',
              );
            }
          } catch (_) {}
        }

        final target = switch (checkId) {
          'mac_accessibility' =>
            'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility',
          'mac_screen' =>
            'x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture',
          'mac_full_disk' =>
            'x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles',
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

  static String? _resolveMacAppBundlePath() {
    var current = File(Platform.resolvedExecutable).parent;
    for (var i = 0; i < 6; i++) {
      if (current.path.endsWith('.app')) return current.path;
      final parent = current.parent;
      if (parent.path == current.path) break;
      current = parent;
    }
    return null;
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
  <application xmlns="urn:schemas-microsoft-com:asm.v3">
    <windowsSettings>
      <dpiAware xmlns="http://schemas.microsoft.com/SMI/2005/WindowsSettings">true/pm</dpiAware>
      <dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness>
    </windowsSettings>
  </application>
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
  [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr value);
  [DllImport("user32.dll")] static extern bool SetProcessDPIAware();

  static void EnablePerMonitorDpiAwareness() {
    try {
      if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return;
    } catch {}
    try { SetProcessDPIAware(); } catch {}
  }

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
    EnablePerMonitorDpiAwareness();
    if (args.Length == 0 || args[0] == "--version") {
      Console.WriteLine("polyglot-cu-helper 1.2 (uiAccess=true, perMonitorDpiV2)");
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
