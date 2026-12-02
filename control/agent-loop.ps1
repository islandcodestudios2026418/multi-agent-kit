# agent-loop.ps1 — Universal autonomous agent loop with auto-restart + FileSystemWatcher
# Works for ANY worker/reviewer pair across all projects.
#
# Usage:
#   agent-loop.ps1 -agent my-worker -watchPath ~/my-project/review-queue/rejected
#   agent-loop.ps1 -agent my-reviewer -watchPath ~/my-project/review-queue/pending
#   agent-loop.ps1 -agent other-worker -watchPath ~/other-project/review-queue/rejected
#
# Features:
#   - Auto-restarts when agent session ends (context full or crash)
#   - FileSystemWatcher: wakes instantly when new file arrives in watch path
#   - Exponential backoff on quick crashes (prevents tight restart loops)
#   - Passes "continue" message on restart so agent picks up where it left off

param(
    [Parameter(Mandatory)][string]$agent,
    [string]$workDir = "",
    [string]$watchPath = "",
    [string]$startMsg = "",
    [string]$continueMsg = ""
)

# Defaults
if (-not $workDir) {
    # Infer from agent config
    $config = Get-Content "$HOME/.kiro/agents/$agent.json" -Raw | ConvertFrom-Json
    if ($config.workingDir) {
        $workDir = $config.workingDir -replace '~', $HOME
    } else {
        $workDir = $HOME
    }
}

if (-not $startMsg) {
    $startMsg = "START. You are an AUTONOMOUS agent. Work continuously: do your task, submit to review queue, poll for feedback, iterate, research when idle. NEVER stop to ask questions. NEVER end your turn waiting for input. If you finish one task, immediately start the next. Keep working until your context window is full."
}

if (-not $continueMsg) {
    $continueMsg = "CONTINUE your autonomous work loop. CRITICAL: You MUST keep working until your context window is full. Use shell polling loops (Start-Sleep 60 between checks) to stay alive. Check review queues for new feedback, pick up where you left off, keep iterating. When idle, do research via web search. NEVER stop. NEVER end your turn. NEVER present options and wait. Your session must run indefinitely."
}

Set-Location $workDir

$maxBackoff = 120
$minBackoff = 2         # Healthy exit: restart almost immediately (just enough to not spam)
$backoff = $minBackoff
$first = $true
$sessionCount = 0

# FileSystemWatcher: wake early when new work arrives
$watcher = $null
if ($watchPath -and (Test-Path $watchPath)) {
    $watcher = [System.IO.FileSystemWatcher]::new($watchPath)
    $watcher.EnableRaisingEvents = $true
    Write-Host "[watcher] Monitoring $watchPath" -ForegroundColor DarkGray
} elseif ($watchPath -and -not (Test-Path $watchPath)) {
    New-Item -Path $watchPath -ItemType Directory -Force | Out-Null
    $watcher = [System.IO.FileSystemWatcher]::new($watchPath)
    $watcher.EnableRaisingEvents = $true
    Write-Host "[watcher] Created + monitoring $watchPath" -ForegroundColor DarkGray
}

Write-Host "═══════════════════════════════════════════════════" -ForegroundColor Cyan
Write-Host " Agent Loop: $agent" -ForegroundColor Cyan
Write-Host " Work Dir:   $workDir" -ForegroundColor Cyan
Write-Host " Watch Path: $(if ($watchPath) { $watchPath } else { 'none' })" -ForegroundColor Cyan
Write-Host "═══════════════════════════════════════════════════" -ForegroundColor Cyan

while ($true) {
    $sessionCount++
    $msg = if ($first) { $first = $false; $startMsg } else { $continueMsg }

    Write-Host "`n[$(Get-Date -Format 'HH:mm:ss')] Session #$sessionCount starting..." -ForegroundColor Cyan
    $startTime = Get-Date

    kiro-cli chat --agent $agent --trust-all-tools --no-interactive "$msg"

    $duration = (Get-Date) - $startTime
    $durationStr = "{0:mm\:ss}" -f $duration

    # Reset backoff if session lasted > 2 min (healthy exit = context full or turn complete)
    if ($duration.TotalSeconds -gt 120) {
        $backoff = $minBackoff
        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Session lasted $durationStr (healthy). Restarting in ${backoff}s..." -ForegroundColor Green
    } elseif ($duration.TotalSeconds -gt 30) {
        # Medium session — probably a successful one-turn execution
        $backoff = $minBackoff
        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Session completed in $durationStr (normal turn). Restarting in ${backoff}s..." -ForegroundColor Yellow
    } else {
        $backoff = [Math]::Min($backoff * 2, $maxBackoff)
        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Quick exit ($durationStr). Possible crash. Backoff: ${backoff}s" -ForegroundColor Red
    }

    # Wait with FileSystemWatcher interrupt
    if ($watcher) {
        $result = $watcher.WaitForChanged([System.IO.WatcherChangeTypes]::Created, $backoff * 1000)
        if (-not $result.TimedOut) {
            Write-Host "[$(Get-Date -Format 'HH:mm:ss')] New file detected — waking early!" -ForegroundColor Green
        }
    } else {
        Start-Sleep -Seconds $backoff
    }
}
