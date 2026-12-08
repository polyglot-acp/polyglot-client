param(
  [switch]$Uninstall
)
# Polyglot M4-K — Guided Windows Tier-2 Elevated Computer Use Setup
# Installs a locally signed uiAccess="true" helper under %ProgramFiles%\Polyglot
# supporting Win32 SendInput (--click, --drag, --type-b64, --cursor) so Polyglot
# Computer Use can interact with elevated Administrator windows without needing
# a paid EV certificate or repeated UAC prompts.
# Pass -Uninstall to remove both the helper and personal certificate cleanly.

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

Write-Host "3/4 Building SendInput uiAccess='true' helper into $InstallDir..."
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
