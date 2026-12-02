# plan-to-yaml.ps1 — Converts a plan.md (from /plan output) into task YAML backlog
# Usage: plan-to-yaml.ps1 -planFile ~/tasks/my-project/plan.md -agent my-project
#
# The plan.md should contain structured output from kiro_planner:
#   - Task 1: title
#     - description/details
#     - Demo: what "done" looks like
#   - Task 2: title
#     ...
#
# Output: appends to ~/tasks/<agent>/backlog.yaml

param(
    [Parameter(Mandatory)][string]$planFile,
    [Parameter(Mandatory)][string]$agent,
    [string]$project = "",
    [string]$priority = "medium",
    [int]$maxIterations = 8
)

if (-not $project) { $project = $agent }

$taskDir = Join-Path $HOME "tasks\$agent"
$backlogFile = Join-Path $taskDir "backlog.yaml"
New-Item -Path $taskDir -ItemType Directory -Force | Out-Null

if (-not (Test-Path $planFile)) {
    Write-Host "[plan-to-yaml] Plan file not found: $planFile" -ForegroundColor Red
    exit 1
}

$planContent = Get-Content $planFile -Raw -Encoding UTF8

# Parse tasks from plan
# Supports formats:
#   "Task 1: Title" or "## Task 1: Title" or "- Task 1: Title" or numbered "1. Title"
$taskBlocks = @()
$currentTask = $null

foreach ($line in ($planContent -split "`n")) {
    $trimmed = $line.Trim()
    
    # Match task headers
    if ($trimmed -match '^(?:#{1,3}\s*)?(?:Task\s+\d+[:\.]?\s*|(\d+)[.\)]\s+)(.+)') {
        # Save previous task
        if ($currentTask) { $taskBlocks += $currentTask }
        $currentTask = @{
            title = $Matches[2].Trim().TrimEnd(':').Trim()
            body = @()
            demo = ""
        }
    }
    elseif ($currentTask) {
        # Check for demo/done criteria line
        if ($trimmed -match '^[-*]?\s*Demo[:\s]+(.+)' -or $trimmed -match '^[-*]?\s*Done[:\s]+(.+)' -or $trimmed -match '^[-*]?\s*Acceptance[:\s]+(.+)') {
            $currentTask.demo = $Matches[1].Trim()
        }
        elseif ($trimmed -ne '') {
            $currentTask.body += $trimmed
        }
    }
}
if ($currentTask) { $taskBlocks += $currentTask }

if ($taskBlocks.Count -eq 0) {
    Write-Host "[plan-to-yaml] No tasks found in plan. Expected 'Task N: title' format." -ForegroundColor Red
    Write-Host "[plan-to-yaml] Trying fallback: treating each ## header as a task..." -ForegroundColor Yellow
    
    # Fallback: any ## header = task
    $currentTask = $null
    foreach ($line in ($planContent -split "`n")) {
        $trimmed = $line.Trim()
        if ($trimmed -match '^##\s+(.+)') {
            if ($currentTask) { $taskBlocks += $currentTask }
            $currentTask = @{ title = $Matches[1].Trim(); body = @(); demo = "" }
        }
        elseif ($currentTask -and $trimmed -ne '') {
            $currentTask.body += $trimmed
        }
    }
    if ($currentTask) { $taskBlocks += $currentTask }
}

if ($taskBlocks.Count -eq 0) {
    Write-Host "[plan-to-yaml] Still no tasks found. Cannot convert." -ForegroundColor Red
    exit 1
}

Write-Host "[plan-to-yaml] Found $($taskBlocks.Count) tasks in plan" -ForegroundColor Cyan

# Generate YAML
$yamlEntries = @()
$taskNum = 1

foreach ($t in $taskBlocks) {
    $taskId = "$agent-$(Get-Date -Format 'yyyyMMdd')-$($taskNum.ToString('D3'))"
    $description = ($t.body -join "`n  ") -replace '"', '\"'
    $title = $t.title -replace '"', '\"'
    
    # Build done_criteria from demo description
    $criteria = ""
    if ($t.demo) {
        $criteria = @"
done_criteria:
  - type: reviewer_approved
    queue: ~/$project/review-queue/approved/
"@
    } else {
        $criteria = @"
done_criteria:
  - type: reviewer_approved
    queue: ~/$project/review-queue/approved/
"@
    }
    
    $yaml = @"
agent: $agent
project: $project
task_id: $taskId
title: "$title"
description: |
  $description
$criteria
max_iterations: $maxIterations
max_rejects: 3
timeout_minutes: 120
category: logic-bug
priority: $priority
status: pending
"@
    
    $yamlEntries += $yaml
    $taskNum++
}

# Write/append to backlog
$separator = "`n---`n"
$output = $yamlEntries -join $separator

if (Test-Path $backlogFile) {
    # Append to existing backlog
    Add-Content -Path $backlogFile -Value "`n---`n$output" -Encoding UTF8
    Write-Host "[plan-to-yaml] Appended $($taskBlocks.Count) tasks to $backlogFile" -ForegroundColor Green
} else {
    Set-Content -Path $backlogFile -Value $output -Encoding UTF8
    Write-Host "[plan-to-yaml] Created $backlogFile with $($taskBlocks.Count) tasks" -ForegroundColor Green
}

# Show summary
Write-Host ""
Write-Host "Tasks added to backlog:" -ForegroundColor Cyan
foreach ($t in $taskBlocks) {
    Write-Host "  - $($t.title)" -ForegroundColor White
}
Write-Host ""
Write-Host "Run 'jarvis-loop.ps1 -once' to assign first task, or 'smart-loop.ps1 -agent $agent' to start." -ForegroundColor DarkGray
