# done-check.ps1 — Evaluates done_criteria from a task YAML
# Returns: exit code 0 = all criteria met (DONE), exit code 1 = not done
# Usage: done-check.ps1 -taskFile ~/tasks/my-project/current.yaml
#
# Supported criteria types:
#   file_exists: check if a file/glob exists
#   file_contains: check if file contains pattern (regex)
#   tests_pass: run a command, check exit code 0
#   reviewer_approved: check if approved/ folder has files for this task
#   command: run arbitrary command, check exit code 0
#   git_diff: check if there are new commits since task started

param(
    [Parameter(Mandatory)][string]$taskFile
)

# Parse YAML (lightweight — no external deps, just key: value + list parsing)
function Parse-TaskYaml {
    param([string]$path)
    
    $content = Get-Content $path -Raw -Encoding UTF8
    $task = @{}
    $criteria = @()
    $inCriteria = $false
    $currentCriterion = $null
    
    foreach ($line in ($content -split "`n")) {
        $line = $line.TrimEnd()
        
        # Skip comments and empty lines
        if ($line -match '^\s*#' -or $line -match '^\s*$') { continue }
        
        # Done criteria block
        if ($line -match '^done_criteria:') {
            $inCriteria = $true
            continue
        }
        
        # New criterion item
        if ($inCriteria -and $line -match '^\s+-\s+type:\s+(.+)') {
            if ($currentCriterion) { $criteria += $currentCriterion }
            $currentCriterion = @{ type = $Matches[1].Trim() }
            continue
        }
        
        # Criterion property
        if ($inCriteria -and $currentCriterion -and $line -match '^\s+(\w+):\s+(.+)') {
            $key = $Matches[1].Trim()
            $val = $Matches[2].Trim().Trim('"').Trim("'")
            if ($key -ne 'type') {
                $currentCriterion[$key] = $val
            }
            continue
        }
        
        # End of criteria block (next top-level key)
        if ($inCriteria -and $line -match '^[a-z_]+:' -and $line -notmatch '^\s') {
            if ($currentCriterion) { $criteria += $currentCriterion }
            $inCriteria = $false
            $currentCriterion = $null
        }
        
        # Top-level scalar fields
        if (-not $inCriteria -and $line -match '^(\w+):\s+(.+)') {
            $key = $Matches[1].Trim()
            $val = $Matches[2].Trim().Trim('"').Trim("'")
            $task[$key] = $val
        }
    }
    
    # Flush last criterion
    if ($currentCriterion) { $criteria += $currentCriterion }
    
    $task['done_criteria'] = $criteria
    return $task
}

function Test-Criterion {
    param([hashtable]$criterion)
    
    $type = $criterion.type
    
    switch ($type) {
        'file_exists' {
            $path = $criterion.path -replace '~', $HOME
            $exists = (Get-ChildItem $path -ErrorAction SilentlyContinue).Count -gt 0
            return @{ passed = $exists; msg = "file_exists: $path -> $exists" }
        }
        
        'file_contains' {
            $path = $criterion.path -replace '~', $HOME
            if (-not (Test-Path $path)) {
                return @{ passed = $false; msg = "file_contains: $path does not exist" }
            }
            $content = Get-Content $path -Raw -ErrorAction SilentlyContinue
            $match = $content -match $criterion.pattern
            return @{ passed = $match; msg = "file_contains: '$($criterion.pattern)' in $path -> $match" }
        }
        
        'tests_pass' {
            $cmd = $criterion.command -replace '~', $HOME
            try {
                $output = Invoke-Expression $cmd 2>&1
                $passed = $LASTEXITCODE -eq 0
            } catch {
                $passed = $false
            }
            return @{ passed = $passed; msg = "tests_pass: '$cmd' -> exit=$LASTEXITCODE" }
        }
        
        'reviewer_approved' {
            $queue = $criterion.queue -replace '~', $HOME
            $files = Get-ChildItem "$queue*.json" -ErrorAction SilentlyContinue
            $passed = $files.Count -gt 0
            return @{ passed = $passed; msg = "reviewer_approved: $queue -> $($files.Count) files" }
        }
        
        'command' {
            $cmd = $criterion.command -replace '~', $HOME
            try {
                Invoke-Expression $cmd 2>&1 | Out-Null
                $passed = $LASTEXITCODE -eq 0
            } catch {
                $passed = $false
            }
            return @{ passed = $passed; msg = "command: '$cmd' -> exit=$LASTEXITCODE" }
        }
        
        'git_diff' {
            $path = if ($criterion.path) { $criterion.path -replace '~', $HOME } else { "." }
            Push-Location $path
            $diff = git diff --stat HEAD~1 2>&1
            Pop-Location
            $passed = $diff -and $diff.Length -gt 0
            return @{ passed = $passed; msg = "git_diff: changes detected -> $passed" }
        }
        
        default {
            return @{ passed = $false; msg = "UNKNOWN criterion type: $type" }
        }
    }
}

# === Main ===

if (-not (Test-Path $taskFile)) {
    Write-Host "[done-check] Task file not found: $taskFile" -ForegroundColor Red
    exit 1
}

$task = Parse-TaskYaml -path $taskFile
$criteria = $task['done_criteria']

if (-not $criteria -or $criteria.Count -eq 0) {
    Write-Host "[done-check] No done_criteria defined — assuming NOT done" -ForegroundColor Yellow
    exit 1
}

Write-Host "[done-check] Evaluating $($criteria.Count) criteria for: $($task['title'])" -ForegroundColor Cyan

$allPassed = $true
foreach ($c in $criteria) {
    $result = Test-Criterion -criterion $c
    $color = if ($result.passed) { "Green" } else { "Red" }
    $icon = if ($result.passed) { "PASS" } else { "FAIL" }
    Write-Host "  [$icon] $($result.msg)" -ForegroundColor $color
    if (-not $result.passed) { $allPassed = $false }
}

if ($allPassed) {
    Write-Host "[done-check] ALL CRITERIA MET - task complete!" -ForegroundColor Green
    exit 0
} else {
    Write-Host "[done-check] Not all criteria met - continuing..." -ForegroundColor Yellow
    exit 1
}
