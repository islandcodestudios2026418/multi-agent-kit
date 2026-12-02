# jarvis-loop.ps1 — Supervisor outer loop
# Monitors all agents, detects stalls, handles escalations, assigns next tasks.
#
# Usage:
#   jarvis-loop.ps1                    # Normal: scan every 5 min
#   jarvis-loop.ps1 -once              # Single scan (for testing / cron)
#   jarvis-loop.ps1 -summary           # Generate daily summary and exit
#
# Reads: ~/tasks/jarvis-config.json
# Writes: ~/tasks/escalations/, ~/tasks/summaries/, ~/tasks/<agent>/current.yaml

param(
    [switch]$once = $false,
    [switch]$summary = $false
)

$configPath = Join-Path $HOME "tasks\jarvis-config.json"
$config = Get-Content $configPath -Raw -Encoding UTF8 | ConvertFrom-Json

function Resolve-Path-Home {
    param([string]$p)
    return $p -replace '~', $HOME -replace '/', '\'
}

# ═══════════════════════════════════════════════════════════════
# Agent State Scanner
# ═══════════════════════════════════════════════════════════════

function Get-AgentState {
    param([string]$agentName, [PSCustomObject]$agentConfig)
    
    $taskDir = Resolve-Path-Home $agentConfig.task_dir
    $currentYaml = Join-Path $taskDir "current.yaml"
    $progressFile = Join-Path $taskDir "progress.md"
    
    $state = @{
        agent = $agentName
        priority = $agentConfig.priority
        has_task = $false
        task_title = ""
        task_status = "idle"
        iteration = 0
        last_progress = $null
        stalled = $false
        escalated = $false
    }
    
    # Check current task
    if (Test-Path $currentYaml) {
        $content = Get-Content $currentYaml -Raw -Encoding UTF8
        $state.has_task = $true
        
        # Parse status
        if ($content -match 'status:\s+(\S+)') { $state.task_status = $Matches[1] }
        if ($content -match 'title:\s+"?([^"\n]+)"?') { $state.task_title = $Matches[1] }
        if ($content -match 'task_id:\s+(\S+)') { $state.task_id = $Matches[1] }
    }
    
    # Check progress
    if (Test-Path $progressFile) {
        $progContent = Get-Content $progressFile -Raw -Encoding UTF8
        $iterations = [regex]::Matches($progContent, '## Iteration (\d+)')
        if ($iterations.Count -gt 0) {
            $state.iteration = [int]$iterations[-1].Groups[1].Value
        }
        # Last modified time
        $state.last_progress = (Get-Item $progressFile).LastWriteTime
        
        # Stall detection: no progress in threshold minutes
        $threshold = $config.stall_thresholds.no_progress_minutes
        $minutesSince = ((Get-Date) - $state.last_progress).TotalMinutes
        if ($minutesSince -gt $threshold -and $state.task_status -eq 'active') {
            $state.stalled = $true
        }
    }
    
    # Check escalation
    if ($state.task_id) {
        $escalationFile = Join-Path (Resolve-Path-Home $config.escalation_dir) "$($state.task_id).md"
        if (Test-Path $escalationFile) {
            $state.escalated = $true
        }
    }
    
    return $state
}

# ═══════════════════════════════════════════════════════════════
# Escalation Handler
# ═══════════════════════════════════════════════════════════════

function Handle-Escalation {
    param([hashtable]$state, [PSCustomObject]$agentConfig)
    
    $escalationDir = Resolve-Path-Home $config.escalation_dir
    $escalationFile = Join-Path $escalationDir "$($state.task_id).md"
    
    if (-not (Test-Path $escalationFile)) { return }
    
    Write-Host "  [ESCALATION] $($state.agent): $($state.task_title)" -ForegroundColor Magenta
    Write-Host "    Action: Moving to backlog, assigning next task" -ForegroundColor Magenta
    
    # Move current task to "stalled" status
    $taskDir = Resolve-Path-Home $agentConfig.task_dir
    $currentYaml = Join-Path $taskDir "current.yaml"
    
    if (Test-Path $currentYaml) {
        # Archive the stalled task
        $stalledDir = Join-Path $taskDir "stalled"
        New-Item -Path $stalledDir -ItemType Directory -Force | Out-Null
        $archiveName = "$($state.task_id)_$(Get-Date -Format 'yyyyMMdd-HHmmss').yaml"
        Move-Item $currentYaml (Join-Path $stalledDir $archiveName) -Force
    }
    
    # Mark escalation as handled
    $handledDir = Join-Path $escalationDir "handled"
    New-Item -Path $handledDir -ItemType Directory -Force | Out-Null
    Move-Item $escalationFile (Join-Path $handledDir (Split-Path $escalationFile -Leaf)) -Force
    
    # Try to assign next task
    Assign-NextTask -agentName $state.agent -agentConfig $agentConfig | Out-Null
}

# ═══════════════════════════════════════════════════════════════
# Task Assignment
# ═══════════════════════════════════════════════════════════════

function Assign-NextTask {
    param([string]$agentName, [PSCustomObject]$agentConfig)
    
    $backlogPath = Resolve-Path-Home $agentConfig.backlog
    $taskDir = Resolve-Path-Home $agentConfig.task_dir
    $currentYaml = Join-Path $taskDir "current.yaml"
    
    # Don't assign if there's already an active task
    if (Test-Path $currentYaml) {
        $content = Get-Content $currentYaml -Raw -Encoding UTF8
        if ($content -match 'status:\s+active') {
            return $false
        }
    }
    
    # Read backlog
    if (-not (Test-Path $backlogPath)) {
        Write-Host "  [ASSIGN] ${agentName}: No backlog file found at $backlogPath" -ForegroundColor DarkGray
        return $false
    }
    
    $backlogContent = Get-Content $backlogPath -Raw -Encoding UTF8
    
    # Parse backlog: find first task with status "pending"
    # Backlog format: YAML list of tasks separated by ---
    $tasks = $backlogContent -split '---' | Where-Object { $_.Trim() -ne '' }
    
    $nextTask = $null
    $nextTaskIndex = -1
    
    for ($i = 0; $i -lt $tasks.Count; $i++) {
        $t = $tasks[$i]
        if ($t -match 'status:\s+pending') {
            $nextTask = $t
            $nextTaskIndex = $i
            break
        }
    }
    
    if (-not $nextTask) {
        Write-Host "  [ASSIGN] ${agentName}: Backlog empty (no pending tasks)" -ForegroundColor DarkGray
        return $false
    }
    
    # Extract title for logging
    $title = if ($nextTask -match 'title:\s+"?([^"\n]+)"?') { $Matches[1] } else { "untitled" }
    
    # Write as current.yaml (mark as active)
    $taskContent = $nextTask.Trim() -replace 'status:\s+pending', 'status: active'
    New-Item -Path $taskDir -ItemType Directory -Force | Out-Null
    Set-Content -Path $currentYaml -Value $taskContent -Encoding UTF8
    
    # Update backlog: mark this task as "assigned"
    $tasks[$nextTaskIndex] = $tasks[$nextTaskIndex] -replace 'status:\s+pending', 'status: assigned'
    $newBacklog = ($tasks | ForEach-Object { $_.Trim() }) -join "`n---`n"
    Set-Content -Path $backlogPath -Value $newBacklog -Encoding UTF8
    
    # Clear old progress
    $progressFile = Join-Path $taskDir "progress.md"
    if (Test-Path $progressFile) { Remove-Item $progressFile }
    
    Write-Host "  [ASSIGN] ${agentName}: '$title'" -ForegroundColor Green
    return $true
}

# ═══════════════════════════════════════════════════════════════
# Daily Summary
# ═══════════════════════════════════════════════════════════════

function Generate-Summary {
    $summaryDir = Resolve-Path-Home $config.summary_dir
    New-Item -Path $summaryDir -ItemType Directory -Force | Out-Null
    
    $date = Get-Date -Format "yyyy-MM-dd"
    $summaryFile = Join-Path $summaryDir "$date.md"
    
    $lines = @("# Daily Summary: $date", "", "## Agent Status", "")
    
    $completed = 0
    $active = 0
    $stalled = 0
    $idle = 0
    
    foreach ($prop in $config.agents.PSObject.Properties) {
        $agentName = $prop.Name
        $agentConfig = $prop.Value
        $state = Get-AgentState -agentName $agentName -agentConfig $agentConfig
        
        $icon = switch ($state.task_status) {
            'done' { '[DONE]'; $completed++ }
            'active' { if ($state.stalled) { '[STALL]'; $stalled++ } else { '[WORK]'; $active++ } }
            'escalated' { '[ESC]'; $stalled++ }
            default { '[IDLE]'; $idle++ }
        }
        
        $detail = if ($state.has_task) { "$($state.task_title) (iter $($state.iteration))" } else { "no task" }
        $lines += "| $icon | $agentName | $detail |"
    }
    
    $lines += @("", "## Totals", "- Active: $active", "- Completed today: $completed", "- Stalled/Escalated: $stalled", "- Idle: $idle", "")
    
    # Check escalations
    $escalationDir = Resolve-Path-Home $config.escalation_dir
    $escalations = Get-ChildItem "$escalationDir\*.md" -ErrorAction SilentlyContinue
    if ($escalations) {
        $lines += "## Pending Escalations"
        foreach ($e in $escalations) {
            $lines += "- $($e.Name)"
        }
        $lines += ""
    }
    
    $summaryText = $lines -join "`n"
    Set-Content -Path $summaryFile -Value $summaryText -Encoding UTF8
    Write-Host "[SUMMARY] Written to $summaryFile" -ForegroundColor Cyan
    return $summaryFile
}

# ═══════════════════════════════════════════════════════════════
# Main Scan
# ═══════════════════════════════════════════════════════════════

function Invoke-Scan {
    $ts = Get-Date -Format "HH:mm:ss"
    Write-Host "`n[$ts] === JARVIS SCAN ===" -ForegroundColor Cyan
    
    foreach ($prop in $config.agents.PSObject.Properties) {
        $agentName = $prop.Name
        $agentConfig = $prop.Value
        $state = Get-AgentState -agentName $agentName -agentConfig $agentConfig
        
        # Status line
        $statusIcon = switch ($state.task_status) {
            'done' { "DONE" }
            'active' { if ($state.stalled) { "STALL" } else { "OK" } }
            'escalated' { "ESC!" }
            'idle' { "IDLE" }
            default { "----" }
        }
        
        $color = switch ($statusIcon) {
            'DONE' { "Green" }
            'OK' { "White" }
            'STALL' { "Yellow" }
            'ESC!' { "Red" }
            'IDLE' { "DarkGray" }
            default { "White" }
        }
        
        $detail = if ($state.has_task) { 
            "$($state.task_title) [iter $($state.iteration)]" 
        } else { 
            "(no task)" 
        }
        
        Write-Host "  [$statusIcon] ${agentName}: $detail" -ForegroundColor $color
        
        # Handle escalated tasks
        if ($state.escalated) {
            Handle-Escalation -state $state -agentConfig $agentConfig
        }
        
        # Handle completed tasks: assign next
        if ($state.task_status -eq 'done') {
            $taskDir = Resolve-Path-Home $agentConfig.task_dir
            $currentYaml = Join-Path $taskDir "current.yaml"
            # Archive completed task
            $doneDir = Join-Path $taskDir "done"
            New-Item -Path $doneDir -ItemType Directory -Force | Out-Null
            $archiveName = "$($state.task_id)_$(Get-Date -Format 'yyyyMMdd').yaml"
            Move-Item $currentYaml (Join-Path $doneDir $archiveName) -Force -ErrorAction SilentlyContinue
            # Assign next
            Assign-NextTask -agentName $agentName -agentConfig $agentConfig | Out-Null
        }
        
        # Handle idle agents: try to assign from backlog
        if (-not $state.has_task -or $state.task_status -eq 'idle') {
            Assign-NextTask -agentName $agentName -agentConfig $agentConfig | Out-Null
        }
        
        # Handle stalled agents: log warning
        if ($state.stalled -and -not $state.escalated) {
            $minSince = [int]((Get-Date) - $state.last_progress).TotalMinutes
            Write-Host "    WARNING: No progress in ${minSince}m (threshold: $($config.stall_thresholds.no_progress_minutes)m)" -ForegroundColor Yellow
        }
    }
    
    Write-Host "[$ts] === SCAN COMPLETE ===" -ForegroundColor Cyan
}

# ═══════════════════════════════════════════════════════════════
# Entry Point
# ═══════════════════════════════════════════════════════════════

Write-Host ""
Write-Host "================================================================" -ForegroundColor Magenta
Write-Host " JARVIS SUPERVISOR v1" -ForegroundColor Magenta
Write-Host " Monitoring $($config.agents.PSObject.Properties.Count) agents" -ForegroundColor Magenta
Write-Host " Scan interval: $($config.scan_interval_seconds)s" -ForegroundColor Magenta
Write-Host "================================================================" -ForegroundColor Magenta

if ($summary) {
    Generate-Summary
    exit 0
}

if ($once) {
    Invoke-Scan
    exit 0
}

# Continuous monitoring loop
while ($true) {
    Invoke-Scan
    
    # Check if it's daily summary time
    $now = Get-Date -Format "HH:mm"
    if ($now -eq $config.daily_summary_time) {
        Generate-Summary
    }
    
    Start-Sleep -Seconds $config.scan_interval_seconds
}
