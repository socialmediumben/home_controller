# ==============================================================================
# The Wizard's Grimoire - Updater Script
# Pure ASCII - No Unicode / Emojis to guarantee compatibility with all PowerShell encodings.
# ==============================================================================

param(
    [switch]$ForceZip,
    [switch]$NoRestartPrompt
)

$ErrorActionPreference = "Continue"
$AppDir = $PSScriptRoot
if (-not $AppDir) { $AppDir = Get-Location }
Set-Location $AppDir

function Get-ServerAppVersion([string]$dir) {
    $serverFile = Join-Path $dir "server.py"
    if (Test-Path $serverFile) {
        $match = Select-String -Path $serverFile -Pattern 'APP_VERSION\s*=\s*"([^"]+)"' | Select-Object -First 1
        if ($match -and $match.Matches.Count -gt 0) {
            return $match.Matches[0].Groups[1].Value
        }
    }
    return "unknown"
}

Write-Host "=================================================================" -ForegroundColor Cyan
Write-Host "  THE WIZARD'S GRIMOIRE - PULL LATEST UPDATES" -ForegroundColor Cyan
Write-Host "=================================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "[+] Working Directory: $AppDir" -ForegroundColor White

$OldVersion = Get-ServerAppVersion $AppDir
Write-Host "[+] Current Installed Version: v$OldVersion" -ForegroundColor White

# 1. Locate Git executable if available
function Get-GitPath {
    $gitCmd = Get-Command git -ErrorAction SilentlyContinue
    if ($gitCmd) { return $gitCmd.Source }

    $commonGitPaths = @(
        "C:\Program Files\Git\cmd\git.exe",
        "C:\Program Files\Git\bin\git.exe",
        "${env:ProgramFiles(x86)}\Git\cmd\git.exe",
        "$env:LOCALAPPDATA\Programs\Git\cmd\git.exe",
        "$env:APPDATA\Git\cmd\git.exe",
        "$env:LOCALAPPDATA\GitHubDesktop\app-*\resources\app\git\cmd\git.exe"
    )
    foreach ($p in $commonGitPaths) {
        $found = Get-Item $p -ErrorAction SilentlyContinue | Select-Object -Last 1
        if ($found -and (Test-Path $found.FullName)) { return $found.FullName }
    }
    return $null
}

$GitExe = Get-GitPath
$HasGitRepo = Test-Path (Join-Path $AppDir ".git")
$RepoUrl = "https://github.com/socialmediumben/home_controller.git"
$CacheBust = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$ZipUrl = "https://github.com/socialmediumben/home_controller/archive/refs/heads/main.zip?t=$CacheBust"

$UpdatedViaGit = $false
$OldCommit = ""
$NewCommit = ""
$NewCommitSubject = ""

if ($GitExe -and $HasGitRepo -and (-not $ForceZip)) {
    Write-Host "[+] Git executable found at: $GitExe" -ForegroundColor Cyan
    Write-Host "[+] Git repository detected. Fetching latest 'main' from GitHub..." -ForegroundColor Yellow

    try {
        # Ensure remote uses public HTTPS URL to prevent SSH / credential prompts
        & $GitExe remote set-url origin $RepoUrl 2>$null

        $OldCommit = (& $GitExe rev-parse --short HEAD 2>$null | Out-String).Trim()

        $fetchOutput = & $GitExe fetch origin main 2>&1
        if ($LASTEXITCODE -eq 0) {
            # Reset tracked files to origin/main so runtime edits to config.json never block updates.
            # Untracked user files (secrets.json, custom_presets.json, cert.pem, key.pem, uploads) are preserved.
            $resetOutput = & $GitExe reset --hard origin/main 2>&1
            if ($LASTEXITCODE -eq 0) {
                $UpdatedViaGit = $true
                $NewCommit = (& $GitExe rev-parse --short HEAD 2>$null | Out-String).Trim()
                $NewCommitSubject = (& $GitExe log -1 --pretty=%s 2>$null | Out-String).Trim()

                if ($OldCommit -and $NewCommit -and ($OldCommit -ne $NewCommit)) {
                    Write-Host "    [OK] Updated via Git ($OldCommit -> $NewCommit)!" -ForegroundColor Green
                    Write-Host ""
                    Write-Host "[+] Changes pulled:" -ForegroundColor Cyan
                    & $GitExe log --oneline "$OldCommit..$NewCommit" | ForEach-Object {
                        Write-Host "    $_" -ForegroundColor Gray
                    }
                } else {
                    Write-Host "    [OK] Already up to date with GitHub (commit $NewCommit)!" -ForegroundColor Green
                }
            } else {
                Write-Warning "Git reset returned exit code ($LASTEXITCODE): $resetOutput"
                Write-Warning "Falling back to direct GitHub download..."
            }
        } else {
            Write-Warning "Git fetch returned exit code ($LASTEXITCODE): $fetchOutput"
            Write-Warning "Falling back to direct GitHub download..."
        }
    } catch {
        Write-Warning "Git update encountered an exception: $_. Falling back to direct GitHub download..."
    }
}

# Fallback: Direct GitHub ZIP archive download (only if Git is unavailable or offline/failed)
if (-not $UpdatedViaGit) {
    Write-Host "[+] Fetching latest release directly from GitHub: $ZipUrl" -ForegroundColor Yellow
    $tempZip = Join-Path $env:TEMP "grimoire_update_$([System.Guid]::NewGuid().ToString('N')).zip"
    $tempExtract = Join-Path $env:TEMP "grimoire_extract_$([System.Guid]::NewGuid().ToString('N'))"

    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
        $headers = @{ "Cache-Control" = "no-cache"; "Pragma" = "no-cache" }
        Invoke-WebRequest -Uri $ZipUrl -OutFile $tempZip -Headers $headers -UseBasicParsing
        Write-Host "    [OK] Downloaded latest repository archive." -ForegroundColor Green

        Write-Host "[+] Extracting update package..." -ForegroundColor White
        Expand-Archive -Path $tempZip -DestinationPath $tempExtract -Force

        $extractedRoot = Join-Path $tempExtract "home_controller-main"
        if (-not (Test-Path $extractedRoot)) {
            $extractedRoot = Get-ChildItem -Path $tempExtract -Directory | Select-Object -First 1 | Select-Object -ExpandProperty FullName
        }

        Write-Host "[+] Applying updated files to $AppDir..." -ForegroundColor White
        $items = Get-ChildItem -Path $extractedRoot -Recurse
        foreach ($item in $items) {
            $relative = $item.FullName.Substring($extractedRoot.Length).TrimStart("\", "/")
            $targetPath = Join-Path $AppDir $relative

            # Never overwrite secrets.json, custom_presets.json, or existing config.json
            if ($relative -ieq "secrets.json" -or $relative -ieq "custom_presets.json") { continue }
            if ($relative -ieq "config.json" -and (Test-Path $targetPath)) { continue }

            if ($item.PSIsContainer) {
                if (-not (Test-Path $targetPath)) { New-Item -ItemType Directory -Path $targetPath -Force | Out-Null }
            } else {
                Copy-Item -Path $item.FullName -Destination $targetPath -Force
            }
        }

        Write-Host "    [OK] Repository updated to latest version directly from GitHub!" -ForegroundColor Green
    } catch {
        Write-Error "Failed to download update: $_"
    } finally {
        Remove-Item -Path $tempZip -Force -ErrorAction SilentlyContinue
        Remove-Item -Path $tempExtract -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# 2. Locate Python executable and update dependencies
function Get-PythonPath {
    if (Get-Command py -ErrorAction SilentlyContinue) {
        try {
            $resolved = & py -c "import sys; print(sys.executable)" 2>$null
            if ($resolved -and (Test-Path $resolved.Trim())) { return $resolved.Trim() }
        } catch {}
    }
    $pyCmd = Get-Command python -ErrorAction SilentlyContinue
    if ($pyCmd) {
        $src = $pyCmd.Source
        try {
            $ver = & $src -c "import sys; print(sys.version)" 2>$null
            if ($ver) { return $src }
        } catch {}
    }
    $searchPaths = @(
        "$env:LOCALAPPDATA\Programs\Python\Python3*\python.exe",
        "$env:ProgramFiles\Python3*\python.exe",
        "${env:ProgramFiles(x86)}\Python3*\python.exe",
        "C:\Python3*\python.exe",
        "C:\Users\*\AppData\Local\Programs\Python\Python3*\python.exe"
    )
    foreach ($pattern in $searchPaths) {
        $found = Get-Item $pattern -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1
        if ($found -and (Test-Path $found.FullName)) {
            try {
                $ver = & $found.FullName -c "import sys; print(sys.version)" 2>$null
                if ($ver) { return $found.FullName }
            } catch {}
        }
    }
    return "python"
}

$PythonExe = Get-PythonPath
Write-Host ""
Write-Host "[+] Python Interpreter: $PythonExe" -ForegroundColor Cyan
Write-Host "[+] Updating Python dependencies from requirements.txt..." -ForegroundColor White

try {
    & $PythonExe -m pip install -r (Join-Path $AppDir "requirements.txt") --quiet
    Write-Host "    [OK] Python dependencies verified!" -ForegroundColor Green
} catch {
    Write-Warning "Could not run pip automatically: $_"
}

# 3. Verify and display installed version
$NewVersion = Get-ServerAppVersion $AppDir
Write-Host ""
Write-Host "=================================================================" -ForegroundColor Cyan
if ($OldVersion -ne $NewVersion) {
    Write-Host "  Update Complete!  v$OldVersion -> v$NewVersion" -ForegroundColor Green
} else {
    Write-Host "  Update Complete!  Installed Version: v$NewVersion" -ForegroundColor Green
}
if ($NewCommit) {
    Write-Host "  Latest Commit:    $NewCommit - $NewCommitSubject" -ForegroundColor White
}
Write-Host "=================================================================" -ForegroundColor Cyan

# 4. Offer automatic server restart if Grimoire is currently running on port 8088
$sockets = Get-NetTCPConnection -LocalPort 8088 -State Listen -ErrorAction SilentlyContinue
if ($sockets) {
    $pids = ($sockets | Select-Object -ExpandProperty OwningProcess -Unique) -join ", "
    Write-Host ""
    Write-Host "[i] Grimoire server is currently running (PID: $pids)." -ForegroundColor Yellow

    if (-not $NoRestartPrompt) {
        $choice = Read-Host "Restart Grimoire server now so v$NewVersion takes effect? (Y/N)"
        if ($choice -match "^[Yy]") {
            Write-Host "[+] Stopping running server..." -ForegroundColor Yellow
            foreach ($s in $sockets) {
                Stop-Process -Id $s.OwningProcess -Force -ErrorAction SilentlyContinue
            }
            Start-Sleep -Milliseconds 1200

            Write-Host "[+] Starting updated Grimoire server (v$NewVersion)..." -ForegroundColor Cyan
            $serverLog = Join-Path $AppDir "server_log.txt"
            $cmdArgs = "/c `"`"$PythonExe`" server.py >> `"$serverLog`" 2>&1`""
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = "cmd.exe"
            $psi.Arguments = $cmdArgs
            $psi.WorkingDirectory = $AppDir
            $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
            $psi.CreateNoWindow = $true
            $psi.UseShellExecute = $false
            [System.Diagnostics.Process]::Start($psi) | Out-Null

            Start-Sleep -Milliseconds 2000
            $check = Get-NetTCPConnection -LocalPort 8088 -State Listen -ErrorAction SilentlyContinue
            if ($check) {
                Write-Host "    [OK] Server restarted and listening on port 8088 (v$NewVersion)!" -ForegroundColor Green
                Write-Host "    [i] Refresh any open display windows (F5) to load the latest UI." -ForegroundColor Cyan
            } else {
                Write-Warning "Server did not bind port 8088 yet. You can start it manually with run.bat."
            }
        } else {
            Write-Host "    Right-click the tray icon -> 'Restart Server' (or re-run run.bat) when ready." -ForegroundColor Yellow
        }
    }
} else {
    Write-Host ""
    Write-Host "[i] Server is not running yet. Run 'run.bat' to launch v$NewVersion." -ForegroundColor Cyan
}
Write-Host ""
