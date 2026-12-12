param(
    [string]$AcpdRepo = "",
    [switch]$DebugBuild
)

$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$clientRoot = Split-Path -Parent $scriptDir
$codeRoot = Split-Path -Parent $clientRoot

if ([string]::IsNullOrWhiteSpace($AcpdRepo)) {
    foreach ($candidate in @("polyglot-acpd-impl", "polyglot-acpd")) {
        $p = Join-Path $codeRoot $candidate
        if (Test-Path (Join-Path $p "Cargo.toml")) {
            $AcpdRepo = $p
            break
        }
    }
}

if ([string]::IsNullOrWhiteSpace($AcpdRepo) -or -not (Test-Path (Join-Path $AcpdRepo "Cargo.toml"))) {
    throw "Could not locate polyglot-acpd Cargo workspace. Pass -AcpdRepo <path>."
}

$cargoDir = Join-Path $env:USERPROFILE ".cargo\bin"
if (Test-Path $cargoDir) {
    $env:PATH = "$cargoDir;$env:PATH"
}

Push-Location $AcpdRepo
try {
    $profileArgs = @("build", "-p", "acpd-ffi")
    $profileDir = "debug"
    if (-not $DebugBuild) {
        $profileArgs += "--release"
        $profileDir = "release"
    }
    Write-Host "Building acpd-ffi ($profileDir) from $AcpdRepo..."
    & cargo @profileArgs
    if ($LASTEXITCODE -ne 0) {
        throw "cargo build -p acpd-ffi failed with exit code $LASTEXITCODE"
    }
} finally {
    Pop-Location
}

$srcDll = Join-Path $AcpdRepo "target\$profileDir\acpd_ffi.dll"
$dstDir = Join-Path $clientRoot "app\windows\acpd"
New-Item -ItemType Directory -Force -Path $dstDir | Out-Null
Copy-Item -Force $srcDll (Join-Path $dstDir "acpd_ffi.dll")
Write-Host "Staged $(Join-Path $dstDir 'acpd_ffi.dll')"
