[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RepositoryPath,
    [Parameter(Mandatory)][ValidatePattern('^(feat|fix|docs|refactor|test|chore)/.+$')][string]$Branch,
    [string]$BaseBranch = 'main',
    [string]$Remote = 'origin',
    [ValidatePattern('^(?:[0-9a-f]{40}|[0-9a-f]{64})$')][string]$IntegratedHead,
    [ValidatePattern('^(?:[0-9a-f]{40}|[0-9a-f]{64})$')][string]$MergeCommit
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

function Read-Git {
    param([string[]]$Arguments)
    $output = & git --no-optional-locks --no-lazy-fetch --no-replace-objects -C $RepositoryPath @Arguments 2>$null
    if ($LASTEXITCODE -ne 0) { throw "Git observation failed: $($Arguments[0])." }
    return $output
}

function Get-RefVerdict([string]$Tip, [switch]$CheckedOut) {
    $reasons = @(
        if ($Tip) {
            if (!$mergeVerified) { 'integration_not_verified' }
            if ($IntegratedHead -and $Tip -cne $IntegratedHead) { 'topic_tip_differs' }
            if ($CheckedOut) { 'checked_out' }
        }
    )
    [ordered]@{
        tip = if ($Tip) { $Tip } else { $null }
        verdict = if (!$Tip) { 'absent' } elseif ($reasons.Count) { 'held' } else { 'eligible' }
        reasons = $reasons
    }
}

try {
    if ($Branch -ceq $BaseBranch) { throw 'The topic must differ from the integration branch.' }
    if ([bool]$IntegratedHead -ne [bool]$MergeCommit) { throw 'Supply both integration commit IDs together.' }
    if ($IntegratedHead) {
        $IntegratedHead = $IntegratedHead.ToLowerInvariant()
        $MergeCommit = $MergeCommit.ToLowerInvariant()
    }
    $topicRef = "refs/heads/$Branch"
    $baseRef = "refs/heads/$BaseBranch"
    Read-Git @('check-ref-format', $topicRef) | Out-Null
    Read-Git @('check-ref-format', $baseRef) | Out-Null
    if ($Remote -cnotin @(Read-Git @('remote'))) { throw 'Select a configured Git remote.' }

    $localTip = [string](Read-Git @('for-each-ref', '--format=%(objectname) %(refname)', $topicRef) |
        Where-Object { $_.EndsWith(" $topicRef", [StringComparison]::Ordinal) } |
        ForEach-Object { ($_ -split ' ', 2)[0] })
    $baseTip = $null
    $remoteTip = $null
    foreach ($line in @(Read-Git @('ls-remote', '--refs', '--', $Remote, $topicRef, $baseRef))) {
        $tip, $ref = $line -split "`t", 2
        if ($ref -ceq $baseRef) { $baseTip = $tip }
        if ($ref -ceq $topicRef) { $remoteTip = $tip }
    }
    $mergeCheck = if (!$MergeCommit) { 'not_provided' } elseif (!$baseTip) { 'base_missing' } else {
        & git --no-optional-locks --no-lazy-fetch --no-replace-objects -C $RepositoryPath merge-base --is-ancestor $MergeCommit $baseTip 2>$null
        switch ($LASTEXITCODE) {
            0 { 'verified' }
            1 { 'not_ancestor' }
            default { 'unavailable' }
        }
    }
    $mergeVerified = $mergeCheck -ceq 'verified'
    $checkedOut = "branch $topicRef" -cin @(Read-Git @('worktree', 'list', '--porcelain'))
    [ordered]@{
        status = 'report'
        branch = $Branch
        baseBranch = $BaseBranch
        remote = $Remote
        observedBase = $baseTip
        declaredIntegratedHead = $IntegratedHead
        declaredMergeCommit = $MergeCommit
        mergeCheck = $mergeCheck
        mergeOnObservedBase = $mergeVerified
        local = Get-RefVerdict $localTip -CheckedOut:$checkedOut
        remoteTopic = Get-RefVerdict $remoteTip -CheckedOut:$checkedOut
    } | ConvertTo-Json -Depth 5
    exit 0
} catch {
    [ordered]@{ status = 'error'; message = $_.Exception.Message } | ConvertTo-Json
    exit 1
}
