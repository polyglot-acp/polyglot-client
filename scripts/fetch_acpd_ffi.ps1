param(
    [string]$Platform = "windows-x64",
    [switch]$AllowUnreleased
)

$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$clientRoot = Split-Path -Parent $scriptDir
$lockPath = Join-Path $clientRoot "acpd-ffi.lock.json"

if (-not (Test-Path $lockPath)) {
    throw "Missing lockfile: $lockPath"
}

$lock = Get-Content -Path $lockPath -Raw | ConvertFrom-Json
$repo = [string]$lock.repo
$version = ([string]$lock.version).Trim()

if ([string]::IsNullOrWhiteSpace($version) -or $version -eq "unreleased") {
    if ($AllowUnreleased) {
        Write-Host "acpd-ffi.lock.json is set to '$version'; skipping prebuilt download (--AllowUnreleased)."
        exit 0
    }
    throw "acpd-ffi.lock.json is not pinned to a published polyglot-acpd release (version='$version'). Publish polyglot-acpd first, replace acpd-ffi.lock.json from its release assets, or use scripts/build_acpd_ffi.ps1 for local dev."
}

$asset = $lock.assets.$Platform
if ($null -eq $asset) {
    throw "Platform '$Platform' not found in $lockPath"
}

$filename = [string]$asset.filename
$stageRel = [string]$asset.stagePath
$expectedSha = ([string]$asset.sha256).Trim().ToLowerInvariant()

if ([string]::IsNullOrWhiteSpace($expectedSha)) {
    throw "Missing sha256 for '$Platform' in $lockPath (version='$version')."
}

$dstPath = Join-Path $clientRoot ($stageRel -replace '/', '\')
$dstDir = Split-Path -Parent $dstPath
New-Item -ItemType Directory -Force -Path $dstDir | Out-Null

if (Test-Path $dstPath) {
    $currentSha = (Get-FileHash -Path $dstPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($currentSha -eq $expectedSha) {
        Write-Host "Verified cached $stageRel ($version, sha256=$currentSha)"
        exit 0
    }
    Write-Host "Cached $stageRel checksum mismatch ($currentSha != $expectedSha); re-downloading..."
}

$url = "https://github.com/$repo/releases/download/$version/$filename"
$tmpPath = "$dstPath.download"
$headers = @{ "User-Agent" = "polyglot-client-fetch-acpd-ffi" }
$token = if ($env:GH_TOKEN) { $env:GH_TOKEN } elseif ($env:GITHUB_TOKEN) { $env:GITHUB_TOKEN } else { "" }
if (-not [string]::IsNullOrWhiteSpace($token)) {
    $headers["Authorization"] = "Bearer $token"
}

Write-Host "Downloading $url ..."
Invoke-WebRequest -Uri $url -Headers $headers -OutFile $tmpPath -UseBasicParsing

$actualSha = (Get-FileHash -Path $tmpPath -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actualSha -ne $expectedSha) {
    Remove-Item -Force $tmpPath -ErrorAction SilentlyContinue
    throw "SHA256 mismatch for $filename (expected $expectedSha, got $actualSha)"
}

Move-Item -Force $tmpPath $dstPath
Write-Host "Staged $stageRel ($version, sha256=$actualSha)"
