<#
.SYNOPSIS
Zero-downtime Windows Desktop self-update and interactive relaunch script for Polyglot.

.DESCRIPTION
Builds a clean Release bundle in a detached Git worktree so running `polyglot.exe`
and `acpd_ffi.dll` handles are never locked during compilation, verifies the staged
`acpd_ffi.dll` SHA-256 against `acpd-ffi.lock.json`, optionally builds and stages the
sibling `polyglot-keyring.exe` sidecar, fast-forwards the main checkout, and hands off
the swap + relaunch to a one-shot interactive ScheduledTask (`PolyglotSelfUpdateOneShot`).

.EXAMPLE
.\scripts\self_update_desktop.ps1 -DryRun

.EXAMPLE
.\scripts\self_update_desktop.ps1 -WithKeyring

.EXAMPLE
.\scripts\self_update_desktop.ps1 -BuildOnly -Ref origin/main
#>
param(
    [string]$Ref = "origin/main",
    [string]$WorktreePath = "",
    [string]$TargetDir = "",
    [string]$KeyringRepoPath = "",
    [switch]$WithKeyring,
    [switch]$BuildOnly,
    [switch]$SkipMainPull,
    [int]$DelaySeconds = 3,
    [int]$ShutdownTimeoutSeconds = 15,
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Write-Step {
    param([string]$Message)
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] $Message"
}

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$clientRoot = Split-Path -Parent $scriptDir
$parentRoot = Split-Path -Parent $clientRoot

if ([string]::IsNullOrWhiteSpace($WorktreePath)) {
    $WorktreePath = Join-Path $parentRoot "polyglot-release-build"
}
if ([string]::IsNullOrWhiteSpace($KeyringRepoPath)) {
    $KeyringRepoPath = Join-Path $parentRoot "polyglot-keyring"
}

# ---------------------------------------------------------------------------
# Stage 1: Read-only probe of running polyglot.exe & repository state
# ---------------------------------------------------------------------------
$runningProcs = @(
    Get-CimInstance Win32_Process -Filter "Name='polyglot.exe'" -ErrorAction SilentlyContinue |
        Select-Object ProcessId, SessionId, ExecutablePath
)

$detectedTargetDir = ""
foreach ($proc in $runningProcs) {
    if (-not [string]::IsNullOrWhiteSpace($proc.ExecutablePath)) {
        $detectedTargetDir = Split-Path -Parent $proc.ExecutablePath
        break
    }
}

if ([string]::IsNullOrWhiteSpace($TargetDir)) {
    if (-not [string]::IsNullOrWhiteSpace($detectedTargetDir)) {
        $TargetDir = $detectedTargetDir
    } else {
        $TargetDir = Join-Path $clientRoot "app\build\windows\x64\runner\Release"
    }
}

$resolvedClientRoot = (Resolve-Path $clientRoot).Path
$resolvedWorktree = [System.IO.Path]::GetFullPath($WorktreePath)
$resolvedTargetDir = [System.IO.Path]::GetFullPath($TargetDir)

if ($resolvedWorktree.Equals($resolvedClientRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "WorktreePath cannot equal the main repository root ($resolvedClientRoot)."
}

Write-Step "ClientRoot : $resolvedClientRoot"
Write-Step "BuildRef   : $Ref"
Write-Step "Worktree   : $resolvedWorktree"
Write-Step "TargetDir  : $resolvedTargetDir"
Write-Step "WithKeyring: $([bool]$WithKeyring) (repo=$KeyringRepoPath)"
Write-Step "Running    : $($runningProcs.Count) polyglot.exe process(es)"
foreach ($proc in $runningProcs) {
    Write-Step "  PID=$($proc.ProcessId) Session=$($proc.SessionId) Path=$($proc.ExecutablePath)"
}

if ($DryRun) {
    Write-Step "DryRun complete. No files were modified and no processes were stopped."
    exit 0
}

# ---------------------------------------------------------------------------
# Stage 2: Fetch & build clean Release artifacts in detached worktree
# ---------------------------------------------------------------------------
Write-Step "Fetching origin (--prune) in $resolvedClientRoot..."
& git -C $resolvedClientRoot fetch origin --prune
if ($LASTEXITCODE -ne 0) {
    throw "git fetch origin --prune failed with exit code $LASTEXITCODE"
}

$resolvedCommit = (& git -C $resolvedClientRoot rev-parse --verify $Ref).Trim()
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($resolvedCommit)) {
    throw "Failed to resolve Git ref '$Ref'."
}
Write-Step "Resolved '$Ref' -> $resolvedCommit"

if (Test-Path $resolvedWorktree) {
    Write-Step "Cleaning existing build worktree at $resolvedWorktree..."
    & git -C $resolvedClientRoot worktree remove --force $resolvedWorktree 2>$null
    & git -C $resolvedClientRoot worktree prune
    if (Test-Path $resolvedWorktree) {
        Remove-Item -Recurse -Force $resolvedWorktree
    }
}

Write-Step "Creating detached worktree at $resolvedWorktree..."
& git -C $resolvedClientRoot worktree add --detach $resolvedWorktree $resolvedCommit
if ($LASTEXITCODE -ne 0) {
    throw "git worktree add failed with exit code $LASTEXITCODE"
}

$sourceDir = Join-Path $resolvedWorktree "app\build\windows\x64\runner\Release"

Write-Step "Fetching & verifying pinned acpd_ffi.dll..."
& (Join-Path $resolvedWorktree "scripts\fetch_acpd_ffi.ps1") -Platform "windows-x64"

$lockPath = Join-Path $resolvedWorktree "acpd-ffi.lock.json"
$lock = Get-Content -Path $lockPath -Raw | ConvertFrom-Json
$expectedAcpdSha = ([string]$lock.assets."windows-x64".sha256).Trim().ToLowerInvariant()
$acpdVersion = ([string]$lock.version).Trim()

Push-Location (Join-Path $resolvedWorktree "app")
try {
    Write-Step "Running flutter pub get..."
    & flutter pub get
    if ($LASTEXITCODE -ne 0) {
        throw "flutter pub get failed with exit code $LASTEXITCODE"
    }

    Write-Step "Building Windows Release bundle (flutter build windows --release)..."
    & flutter build windows --release
    if ($LASTEXITCODE -ne 0) {
        throw "flutter build windows --release failed with exit code $LASTEXITCODE"
    }
} finally {
    Pop-Location
}

$builtExe = Join-Path $sourceDir "polyglot.exe"
$builtDll = Join-Path $sourceDir "acpd_ffi.dll"
if (-not (Test-Path $builtExe)) {
    throw "Release build missing expected executable: $builtExe"
}
if (-not (Test-Path $builtDll)) {
    throw "Release build missing expected native runtime: $builtDll"
}

$actualAcpdSha = (Get-FileHash -Path $builtDll -Algorithm SHA256).Hash.ToLowerInvariant()
if (-not [string]::IsNullOrWhiteSpace($expectedAcpdSha) -and $actualAcpdSha -ne $expectedAcpdSha) {
    throw "Bundled acpd_ffi.dll SHA-256 mismatch (expected $expectedAcpdSha, got $actualAcpdSha)"
}
Write-Step "Verified Release artifacts: polyglot.exe + acpd_ffi.dll ($acpdVersion, sha256=$actualAcpdSha)"

if ($WithKeyring) {
    if (-not (Test-Path $KeyringRepoPath)) {
        throw "-WithKeyring requested, but keyring repository was not found at: $KeyringRepoPath"
    }
    Write-Step "Building sibling polyglot-keyring sidecar (cargo build --release -p keyring-daemon)..."
    Push-Location $KeyringRepoPath
    try {
        & cargo build --release -p keyring-daemon
        if ($LASTEXITCODE -ne 0) {
            throw "cargo build --release -p keyring-daemon failed with exit code $LASTEXITCODE"
        }
    } finally {
        Pop-Location
    }
    $keyringSrc = Join-Path $KeyringRepoPath "target\release\polyglot-keyring.exe"
    if (-not (Test-Path $keyringSrc)) {
        throw "Expected polyglot-keyring binary not found at: $keyringSrc"
    }
    $keyringDst = Join-Path $sourceDir "polyglot-keyring.exe"
    Copy-Item -Force $keyringSrc $keyringDst
    $keyringSha = (Get-FileHash -Path $keyringDst -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Step "Staged polyglot-keyring.exe beside polyglot.exe (sha256=$keyringSha)"
}

if (-not $SkipMainPull) {
    $currentBranch = (& git -C $resolvedClientRoot branch --show-current).Trim()
    if ($currentBranch -eq "main") {
        Write-Step "Fast-forwarding main checkout to origin/main..."
        & git -C $resolvedClientRoot pull --ff-only origin main
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "Main checkout could not fast-forward cleanly (exit $LASTEXITCODE); continuing with Release artifacts from $resolvedCommit."
        }
    } else {
        Write-Step "Main checkout is on '$currentBranch' (not 'main'); skipping ff-only pull."
    }
}

if ($BuildOnly) {
    Write-Step "BuildOnly requested. Verified Release output is ready at: $sourceDir"
    exit 0
}

# ---------------------------------------------------------------------------
# Stage 3: Detached interactive ScheduledTask swap & relaunch
# ---------------------------------------------------------------------------
$taskName = "PolyglotSelfUpdateOneShot"
$swapScriptPath = Join-Path $env:TEMP "polyglot_self_update_swap.ps1"
$logPath = Join-Path $env:TEMP "polyglot_self_update.log"

$swapTemplate = @'
$ErrorActionPreference = "Stop"

$sourceDir = '__SOURCE_DIR__'
$targetDir = '__TARGET_DIR__'
$clientRoot = '__CLIENT_ROOT__'
$worktreePath = '__WORKTREE_PATH__'
$taskName = '__TASK_NAME__'
$logPath = '__LOG_PATH__'
$delaySeconds = __DELAY_SECONDS__
$shutdownTimeoutSeconds = __SHUTDOWN_TIMEOUT__

function Write-Log {
    param([string]$Message)
    $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff K')] $Message"
    Add-Content -Path $logPath -Value $line -Encoding UTF8
}

Set-Content -Path $logPath -Value "" -Encoding UTF8
$mySessionId = (Get-Process -Id $PID).SessionId
Write-Log "Self-update started. ScriptPID=$PID, SessionId=$mySessionId"
Write-Log "SourceDir=$sourceDir"
Write-Log "TargetDir=$targetDir"

try {
    if ($delaySeconds -gt 0) {
        Write-Log "Sleeping $delaySeconds second(s) to let caller finish..."
        Start-Sleep -Seconds $delaySeconds
    }

    $procs = @(Get-Process -Name "polyglot" -ErrorAction SilentlyContinue)
    if ($procs.Count -gt 0) {
        $summary = ($procs | ForEach-Object { "$($_.Id)(Session=$($_.SessionId))" }) -join ", "
        Write-Log "Found $($procs.Count) running polyglot.exe process(es): $summary"
        foreach ($p in $procs) {
            try {
                $sent = $p.CloseMainWindow()
                Write-Log "Sent CloseMainWindow to PID=$($p.Id) -> $sent"
            } catch {
                Write-Log "CloseMainWindow failed for PID=$($p.Id): $($_.Exception.Message)"
            }
        }

        $deadline = (Get-Date).AddSeconds($shutdownTimeoutSeconds)
        while ((Get-Date) -lt $deadline) {
            $stillAlive = @(Get-Process -Name "polyglot" -ErrorAction SilentlyContinue)
            if ($stillAlive.Count -eq 0) {
                break
            }
            Start-Sleep -Milliseconds 250
        }

        $remaining = @(Get-Process -Name "polyglot" -ErrorAction SilentlyContinue)
        if ($remaining.Count -eq 0) {
            Write-Log "All polyglot.exe processes exited gracefully."
        } else {
            foreach ($p in $remaining) {
                Write-Log "Force-stopping unresponsive polyglot.exe PID=$($p.Id)..."
                Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
            }
            Start-Sleep -Seconds 1
        }
    } else {
        Write-Log "No running polyglot.exe processes found."
    }

    # Stop any polyglot-keyring.exe still running out of $targetDir so its image is unlocked.
    $keyringProcs = @(
        Get-CimInstance Win32_Process -Filter "Name='polyglot-keyring.exe'" -ErrorAction SilentlyContinue |
            Where-Object {
                $_.ExecutablePath -and
                $_.ExecutablePath.StartsWith($targetDir, [System.StringComparison]::OrdinalIgnoreCase)
            }
    )
    foreach ($kp in $keyringProcs) {
        Write-Log "Stopping locked polyglot-keyring.exe PID=$($kp.ProcessId) in TargetDir..."
        Stop-Process -Id $kp.ProcessId -Force -ErrorAction SilentlyContinue
    }
    if ($keyringProcs.Count -gt 0) {
        Start-Sleep -Milliseconds 500
    }

    New-Item -ItemType Directory -Force -Path $targetDir | Out-Null
    Write-Log "Mirroring Release bundle via robocopy..."
    $roboOut = & robocopy $sourceDir $targetDir /MIR /R:8 /W:1 /NFL /NDL /NJH /NJS /NP 2>&1
    $roboCode = $LASTEXITCODE
    Write-Log "robocopy exit code=$roboCode"
    if ($roboCode -ge 8) {
        Write-Log ("robocopy output: " + ($roboOut -join " | "))
        throw "robocopy failed with exit code $roboCode"
    }

    $targetExe = Join-Path $targetDir "polyglot.exe"
    if (-not (Test-Path $targetExe)) {
        throw "Target executable missing after mirror: $targetExe"
    }

    # Launch via explorer.exe (GUI parent, no console) so Flutter's
    # AttachConsole(ATTACH_PARENT_PROCESS) in main.cpp never binds polyglot.exe
    # to the swap script's console window.
    $explorerExe = Join-Path $env:SystemRoot "explorer.exe"
    $launchBefore = (Get-Date).AddSeconds(-2)
    Start-Process -FilePath $explorerExe -ArgumentList ('"' + $targetExe + '"')
    $launchedPid = $null
    $launchDeadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $launchDeadline) {
        $candidate = Get-CimInstance Win32_Process -Filter "Name='polyglot.exe'" -ErrorAction SilentlyContinue |
            Where-Object {
                $_.ExecutablePath -and
                $_.ExecutablePath.Equals($targetExe, [System.StringComparison]::OrdinalIgnoreCase) -and
                $_.CreationDate -ge $launchBefore
            } |
            Select-Object -First 1
        if ($candidate) {
            $launchedPid = $candidate.ProcessId
            break
        }
        Start-Sleep -Milliseconds 250
    }
    if ($launchedPid) {
        Write-Log "Launched updated polyglot.exe via explorer.exe PID=$launchedPid Path=$targetExe"
    } else {
        Write-Log "WARNING: explorer.exe launch dispatched for $targetExe, but new PID was not observed within 10s."
    }

    Write-Log "Cleaning detached build worktree $worktreePath..."
    & git -C $clientRoot worktree remove --force $worktreePath 2>&1 | Out-Null
    & git -C $clientRoot worktree prune 2>&1 | Out-Null
    if (Test-Path $worktreePath) {
        Remove-Item -Recurse -Force $worktreePath -ErrorAction SilentlyContinue
    }
    Write-Log "Self-update completed successfully."
} catch {
    Write-Log "ERROR: $($_.Exception.Message)"
    throw
} finally {
    try {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
        Write-Log "Unregistered ScheduledTask '$taskName'."
    } catch {
        Write-Log "Failed to unregister ScheduledTask '$taskName': $($_.Exception.Message)"
    }
}
'@

function Escape-PsSingleQuoted {
    param([string]$Value)
    return $Value.Replace("'", "''")
}

$swapContent = $swapTemplate.
    Replace('__SOURCE_DIR__', (Escape-PsSingleQuoted $sourceDir)).
    Replace('__TARGET_DIR__', (Escape-PsSingleQuoted $resolvedTargetDir)).
    Replace('__CLIENT_ROOT__', (Escape-PsSingleQuoted $resolvedClientRoot)).
    Replace('__WORKTREE_PATH__', (Escape-PsSingleQuoted $resolvedWorktree)).
    Replace('__TASK_NAME__', (Escape-PsSingleQuoted $taskName)).
    Replace('__LOG_PATH__', (Escape-PsSingleQuoted $logPath)).
    Replace('__DELAY_SECONDS__', "$DelaySeconds").
    Replace('__SHUTDOWN_TIMEOUT__', "$ShutdownTimeoutSeconds")

Set-Content -Path $swapScriptPath -Value $swapContent -Encoding UTF8

# Validate generated PowerShell script syntax before registering the task.
$tokens = $null
$parseErrors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($swapScriptPath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors -and $parseErrors.Count -gt 0) {
    $msg = ($parseErrors | ForEach-Object { $_.Message }) -join "; "
    throw "Generated swap script failed PowerShell syntax check: $msg"
}

$currentUser = "$env:USERDOMAIN\$env:USERNAME"
$conhostExe = Join-Path $env:SystemRoot "System32\conhost.exe"
$psExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
if (Test-Path $conhostExe) {
    # Run under headless conhost so Windows 11's default Windows Terminal host
    # never opens a visible console window for the swap task.
    $action = New-ScheduledTaskAction `
        -Execute $conhostExe `
        -Argument "--headless `"$psExe`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$swapScriptPath`""
} else {
    $action = New-ScheduledTaskAction `
        -Execute $psExe `
        -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$swapScriptPath`""
}
$principal = New-ScheduledTaskPrincipal `
    -UserId $currentUser `
    -LogonType Interactive `
    -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 10)

Register-ScheduledTask `
    -TaskName $taskName `
    -Action $action `
    -Principal $principal `
    -Settings $settings `
    -Force | Out-Null

Start-ScheduledTask -TaskName $taskName
$taskState = (Get-ScheduledTask -TaskName $taskName).State
Write-Step "Triggered interactive ScheduledTask '$taskName' (State=$taskState). Swap log: $logPath"
