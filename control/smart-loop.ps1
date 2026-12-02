# smart-loop.ps1 — Intelligent agent loop with done-criteria, circuit breaker, progress tracking
# Replaces agent-loop.ps1 for task-driven execution.
#
# Usage:
#   smart-loop.ps1 -taskFile ~/tasks/my-project/current.yaml
#   smart-loop.ps1 -agent my-project                         # auto-finds current.yaml
#
# Flow:
#   1. Load task YAML
#   2. Check if already done (skip if yes)
#   3. Build prompt from task + progress
#   4. Run kiro-cli session
#   5. After session ends: check done_criteria
#   6. If done → mark complete, exit
#   7. If not done → check circuit breaker (stall? max iterations?)
#   8. If breaker tripped → escalate, exit
#   9. Otherwise → update progress, restart from step 3

param(
    [string]$taskFile = "",
    [string]$agent = "",
    [switch]$dryRun = $false
)

$ErrorActionPreference = "Continue"
$doneCheckScript = Join-Path $PSScriptRoot "done-check.ps1"

# ═══════════════════════════════════════════════════════════════
# YAML Parser (lightweight)
# ═══════════════════════════════════════════════════════════════

function Parse-TaskYaml {
    param([string]$path)
    
    $content = Get-Content $path -Raw -Encoding UTF8
    $task = @{}
    $criteria = @()
    $inCriteria = $false
    $inMultiline = $false
    $multilineKey = ""
    $multilineVal = ""
    $currentCriterion = $null
    
    foreach ($line in ($content -split "`n")) {
        $raw = $line.TrimEnd()
        
        # Skip comments and empty lines outside multiline
        if (-not $inMultiline) {
            if ($raw -match '^\s*#' -or $raw -match '^\s*$') { continue }
        }
        
        # Multiline value (| block)
        if ($inMultiline) {
            if ($raw -match '^\S' -and $raw -match ':') {
                # End of multiline block
                $task[$multilineKey] = $multilineVal.TrimEnd()
                $inMultiline = $false
            } else {
                $multilineVal += "$raw`n"
                continue
            }
        }
        
        # Done criteria block
        if ($raw -match '^done_criteria:') {
            $inCriteria = $true
            continue
        }
        
        # New criterion item
        if ($inCriteria -and $raw -match '^\s+-\s+type:\s+(.+)') {
            if ($currentCriterion) { $criteria += $currentCriterion }
            $currentCriterion = @{ type = $Matches[1].Trim() }
            continue
        }
        
        # Criterion property
        if ($inCriteria -and $currentCriterion -and $raw -match '^\s+(\w+):\s+(.+)') {
            $key = $Matches[1].Trim()
            $val = $Matches[2].Trim().Trim('"').Trim("'")
            if ($key -ne 'type') {
                $currentCriterion[$key] = $val
            }
            continue
        }
        
        # End of criteria block
        if ($inCriteria -and $raw -match '^[a-z_]+:' -and $raw -notmatch '^\s') {
            if ($currentCriterion) { $criteria += $currentCriterion }
            $inCriteria = $false
            $currentCriterion = $null
        }
        
        # Multiline start
        if (-not $inCriteria -and $raw -match '^(\w+):\s*\|') {
            $multilineKey = $Matches[1].Trim()
            $multilineVal = ""
            $inMultiline = $true
            continue
        }
        
        # Top-level scalar
        if (-not $inCriteria -and $raw -match '^(\w+):\s+(.+)') {
            $key = $Matches[1].Trim()
            $val = $Matches[2].Trim().Trim('"').Trim("'")
            $task[$key] = $val
        }
    }
    
    if ($inMultiline) { $task[$multilineKey] = $multilineVal.TrimEnd() }
    if ($currentCriterion) { $criteria += $currentCriterion }
    $task['done_criteria'] = $criteria
    return $task
}

# ═══════════════════════════════════════════════════════════════
# Progress File Management
# ═══════════════════════════════════════════════════════════════

function Get-ProgressFile {
    param([hashtable]$task)
    $dir = Join-Path $HOME "tasks\$($task['agent'])"
    New-Item -Path $dir -ItemType Directory -Force | Out-Null
    return Join-Path $dir "progress.md"
}

function Read-Progress {
    param([string]$progressFile)
    if (Test-Path $progressFile) {
        return Get-Content $progressFile -Raw -Encoding UTF8
    }
    return ""
}

function Update-Progress {
    param([string]$progressFile, [int]$iteration, [string]$result, [string]$taskTitle)
    
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $entry = "## Iteration $iteration [$ts]`nResult: $result`n"
    
    if (-not (Test-Path $progressFile)) {
        $header = "# Progress: $taskTitle`n`n"
        Set-Content -Path $progressFile -Value "$header$entry" -Encoding UTF8
    } else {
        Add-Content -Path $progressFile -Value "`n$entry" -Encoding UTF8
    }
}

# ═══════════════════════════════════════════════════════════════
# Circuit Breaker
# ═══════════════════════════════════════════════════════════════

function Test-CircuitBreaker {
    param(
        [int]$iteration,
        [int]$maxIterations,
        [int]$consecutiveRejects,
        [int]$maxRejects,
        [datetime]$startTime,
        [int]$timeoutMinutes,
        [string]$progressFile
    )
    
    $reasons = @()
    
    # Max iterations
    if ($iteration -ge $maxIterations) {
        $reasons += "MAX_ITERATIONS: $iteration >= $maxIterations"
    }
    
    # Max rejects (same issue)
    if ($consecutiveRejects -ge $maxRejects) {
        $reasons += "MAX_REJECTS: $consecutiveRejects consecutive rejects (stall detected)"
    }
    
    # Timeout
    $elapsed = (Get-Date) - $startTime
    if ($elapsed.TotalMinutes -ge $timeoutMinutes) {
        $reasons += "TIMEOUT: $([int]$elapsed.TotalMinutes) min >= $timeoutMinutes min"
    }
    
    # Stall detection: check if last 3 iterations had identical result
    if ($iteration -ge 3 -and (Test-Path $progressFile)) {
        $content = Get-Content $progressFile -Raw
        $results = [regex]::Matches($content, 'Result: (.+)') | 
            Select-Object -Last 3 | 
            ForEach-Object { $_.Groups[1].Value }
        if ($results.Count -eq 3 -and ($results | Select-Object -Unique).Count -eq 1) {
            $reasons += "STALL: Last 3 iterations had identical result: '$($results[0])'"
        }
    }
    
    if ($reasons.Count -gt 0) {
        return @{ tripped = $true; reasons = $reasons }
    }
    return @{ tripped = $false; reasons = @() }
}

function Invoke-Escalation {
    param([hashtable]$task, [string[]]$reasons, [int]$iteration)
    
    $escalationFile = Join-Path $HOME "tasks\escalations\$($task['task_id']).md"
    $escalationDir = Split-Path $escalationFile -Parent
    New-Item -Path $escalationDir -ItemType Directory -Force | Out-Null
    
    $body = @"
# Escalation: $($task['title'])

**Task ID:** $($task['task_id'])
**Agent:** $($task['agent'])
**Iteration:** $iteration
**Time:** $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")

## Circuit Breaker Reasons
$($reasons | ForEach-Object { "- $_" } | Out-String)

## Task Description
$($task['description'])

## Action Required
Jarvis should review this task and decide:
1. Rephrase the task and retry
2. Reassign to a different agent
3. Break into smaller subtasks
4. Mark as blocked and move on
"@
    
    Set-Content -Path $escalationFile -Value $body -Encoding UTF8
    Write-Host "[ESCALATION] Written to $escalationFile" -ForegroundColor Magenta
}

# ═══════════════════════════════════════════════════════════════
# Main Loop
# ═══════════════════════════════════════════════════════════════

# Resolve task file
if (-not $taskFile -and $agent) {
    $taskFile = Join-Path $HOME "tasks\$agent\current.yaml"
}
if (-not $taskFile) {
    Write-Host "[smart-loop] ERROR: Provide -taskFile or -agent" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path $taskFile)) {
    Write-Host "[smart-loop] Task file not found: $taskFile" -ForegroundColor Red
    Write-Host "[smart-loop] Falling back to dumb loop (agent-loop.ps1 behavior)" -ForegroundColor Yellow
    # Fallback: if no task YAML, behave like old agent-loop.ps1
    if ($agent) {
        & (Join-Path $PSScriptRoot "agent-loop.ps1") -agent $agent
    }
    exit 1
}

# Parse task
$task = Parse-TaskYaml -path $taskFile
$agentName = $task['agent']
$maxIterations = if ($task['max_iterations']) { [int]$task['max_iterations'] } else { 8 }
$maxRejects = if ($task['max_rejects']) { [int]$task['max_rejects'] } else { 3 }
$timeoutMinutes = if ($task['timeout_minutes']) { [int]$task['timeout_minutes'] } else { 120 }
$progressFile = Get-ProgressFile -task $task

# Read existing progress to determine iteration count
$existingProgress = Read-Progress -progressFile $progressFile
$iteration = ([regex]::Matches($existingProgress, '## Iteration (\d+)')).Count

# Resolve working directory
$config = Get-Content "$HOME/.kiro/agents/$agentName.json" -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json
$workDir = if ($config.workingDir) { $config.workingDir -replace '~', $HOME } else { $HOME }

Write-Host ""
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host " SMART LOOP: $($task['title'])" -ForegroundColor Cyan
Write-Host " Agent: $agentName | Max: $maxIterations | Timeout: ${timeoutMinutes}m" -ForegroundColor Cyan
Write-Host " Progress: $progressFile" -ForegroundColor Cyan
Write-Host " Starting at iteration: $($iteration + 1)" -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan

$startTime = Get-Date
$consecutiveRejects = 0

# Pre-check: maybe already done?
& $doneCheckScript -taskFile $taskFile
if ($LASTEXITCODE -eq 0) {
    Write-Host "[smart-loop] Task already complete! Nothing to do." -ForegroundColor Green
    exit 0
}

Set-Location $workDir

while ($true) {
    $iteration++
    
    # Build prompt
    $progress = Read-Progress -progressFile $progressFile
    if ($iteration -eq 1 -and $task['start_msg']) {
        $msg = $task['start_msg'] -replace '\{title\}', $task['title'] -replace '\{description\}', $task['description'] -replace '\{iteration\}', $iteration -replace '\{max_iterations\}', $maxIterations
    } else {
        $lastResult = if ($progress -match 'Result: (.+)') { $Matches[1] } else { "unknown" }
        $msg = if ($task['continue_msg']) {
            $task['continue_msg'] -replace '\{title\}', $task['title'] -replace '\{description\}', $task['description'] -replace '\{iteration\}', $iteration -replace '\{max_iterations\}', $maxIterations -replace '\{last_result\}', $lastResult
        } else {
            "CONTINUE task: $($task['title']). Iteration $iteration/$maxIterations. Read progress.md for context. Keep working."
        }
    }
    
    # Add progress context to message
    if ($progress -and $iteration -gt 1) {
        $msg += "`n`n--- PROGRESS SO FAR ---`n$progress"
    }
    
    Write-Host "`n[$(Get-Date -Format 'HH:mm:ss')] Iteration $iteration/$maxIterations starting..." -ForegroundColor Cyan
    
    if ($dryRun) {
        Write-Host "[DRY RUN] Would run: kiro-cli chat --agent $agentName --trust-all-tools `"$($msg.Substring(0, [Math]::Min(80, $msg.Length)))...`"" -ForegroundColor DarkGray
        Start-Sleep -Seconds 2
    } else {
        kiro-cli chat --agent $agentName --trust-all-tools --no-interactive "$msg"
    }
    
    $sessionDuration = (Get-Date) - $startTime
    
    # === Check Done Criteria ===
    Write-Host "`n[$(Get-Date -Format 'HH:mm:ss')] Checking done criteria..." -ForegroundColor Yellow
    & $doneCheckScript -taskFile $taskFile
    
    if ($LASTEXITCODE -eq 0) {
        # DONE!
        Update-Progress -progressFile $progressFile -iteration $iteration -result "DONE - all criteria met" -taskTitle $task['title']
        Write-Host "`n[COMPLETE] Task finished in $iteration iterations!" -ForegroundColor Green
        
        # Update task status
        (Get-Content $taskFile -Raw) -replace 'status: active', 'status: done' | Set-Content $taskFile -Encoding UTF8
        exit 0
    }
    
    # Not done — determine what happened
    $result = "not_done (iteration $iteration)"
    
    # Check for new rejects
    $rejectQueue = $task['context_files'] | Where-Object { $_ -match 'rejected' } | Select-Object -First 1
    if ($rejectQueue) {
        $rejectPath = $rejectQueue -replace '~', $HOME
        $rejectFiles = Get-ChildItem $rejectPath -ErrorAction SilentlyContinue
        if ($rejectFiles) {
            $consecutiveRejects++
            $result = "rejected ($consecutiveRejects consecutive)"
        } else {
            $consecutiveRejects = 0
        }
    }
    
    Update-Progress -progressFile $progressFile -iteration $iteration -result $result -taskTitle $task['title']
    
    # === Circuit Breaker ===
    $breaker = Test-CircuitBreaker `
        -iteration $iteration `
        -maxIterations $maxIterations `
        -consecutiveRejects $consecutiveRejects `
        -maxRejects $maxRejects `
        -startTime $startTime `
        -timeoutMinutes $timeoutMinutes `
        -progressFile $progressFile
    
    if ($breaker.tripped) {
        Write-Host "`n[CIRCUIT BREAKER] Tripped!" -ForegroundColor Red
        foreach ($reason in $breaker.reasons) {
            Write-Host "  - $reason" -ForegroundColor Red
        }
        
        Invoke-Escalation -task $task -reasons $breaker.reasons -iteration $iteration
        Update-Progress -progressFile $progressFile -iteration $iteration -result "ESCALATED: $($breaker.reasons -join '; ')" -taskTitle $task['title']
        
        # Update task status
        (Get-Content $taskFile -Raw) -replace 'status: active', 'status: escalated' | Set-Content $taskFile -Encoding UTF8
        exit 2  # Exit code 2 = escalated
    }
    
    # === Backoff ===
    $backoff = 10
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Not done. Next iteration in ${backoff}s..." -ForegroundColor Yellow
    Start-Sleep -Seconds $backoff
}
