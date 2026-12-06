param(
  [switch]$Uninstall
)
# Polyglot M4-K — Guided Windows Tier-2 Elevated Computer Use Setup
# Installs a locally signed uiAccess="true" helper under %ProgramFiles%\Polyglot
# so Polyglot Computer Use can interact with elevated Administrator windows
# without needing a paid EV certificate or repeated UAC prompts.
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
using System.Runtime.InteropServices;
public static class Program {
  [DllImport("user32.dll")] static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
  public static int Main(string[] args) {
    if (args.Length >= 1 && args[0] == "--version") {
      Console.WriteLine("polyglot-cu-helper 1.0 (uiAccess=true)");
      return 0;
    }
    if (args.Length >= 3 && args[0] == "--click") {
      int x = int.Parse(args[1]), y = int.Parse(args[2]);
      SetCursorPos(x, y);
      mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
      mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
      return 0;
    }
    Console.WriteLine("Usage: polyglot-cu-helper --version | --click <x> <y>");
    return 0;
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
