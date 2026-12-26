$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'fixtures/HeldOperations.ps1')

Import-Module (Join-Path $PSScriptRoot '..\src\VoidAgent.Cleanup\VoidAgent.Cleanup.psm1') -Force
$script:cleanupScript = Join-Path $PSScriptRoot '..\scripts\workspace-cleanup.ps1'
$script:artifactsScript = Join-Path $PSScriptRoot '..\scripts\build-artifacts.ps1'

$script:assertions = 0
function Assert-True { param([bool]$Value, [string]$Message) $script:assertions++; if (-not $Value) { throw $Message } }
function Assert-Equal { param($Expected, $Actual, [string]$Message) $script:assertions++; if ($Expected -cne $Actual) { throw "$Message Expected '$Expected', got '$Actual'." } }
function Assert-Throws {
    param([scriptblock]$Action, [string]$Like, [string]$Message)
    $script:assertions++
    try { & $Action | Out-Null }
    catch {
        if ($_.Exception.Message -notlike $Like) { throw "$Message Wrong error: $($_.Exception.Message)" }
        return
    }
    throw "$Message Nothing was thrown."
}
function New-TextFile {
    param([string]$Path, [string]$Text)
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path, $Text)
}
function Invoke-Git {
    $repository, $arguments = $args
    $output = & git -C $repository -c user.name=vaw-test -c user.email=vaw-test@example.invalid -c core.autocrlf=false @arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "git $($arguments -join ' ') failed: $output" }
    return $output
}
function Set-Age {
    # Ages every entry of a folder, the folder included, without crossing a link.
    param([string]$Path, [double]$Days)
    $time = [DateTime]::UtcNow.AddDays(-$Days)
    foreach ($entry in @(Get-ChildItem -LiteralPath $Path -Recurse -Force) + @(Get-Item -LiteralPath $Path -Force)) {
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        $entry.CreationTimeUtc = $time
        $entry.LastWriteTimeUtc = $time
    }
}
function Write-Record {
    param([string]$Item, [string]$State, [double]$Days)
    $record = [ordered]@{
        by = 'claude'; task = 'TASK-1'; purpose = 'synthetic output'
        createdAt = [DateTime]::UtcNow.AddDays(-$Days - 1).ToString('o'); state = $State
    }
    if ($State -ceq 'closed') { $record.closedAt = [DateTime]::UtcNow.AddDays(-$Days).ToString('o'); $record.outcome = 'succeeded' }
    [IO.File]::WriteAllText((Join-Path $Item 'vaw-item.json'), ($record | ConvertTo-Json))
}
function New-OldItem {
    # A work-root item that closed, or stayed open, long ago.
    param([string]$Name, [string]$State = 'closed', [double]$Days = 30)
    $item = (New-VoidAgentCleanupItem -WorkRoot $runs -Name $Name -By 'claude' -Task 'TASK-1' -Purpose 'synthetic output' @common).path
    New-TextFile (Join-Path $item 'out\result.bin') ('x' * 100)
    Write-Record $item $State $Days
    Set-Age $item $Days
    return $item
}
function Write-Policy {
    param([string]$Mode = 'report', $Holds = @(), $Adopted = @())
    $policy = [ordered]@{
        schemaVersion = 2; contractId = 'void.workspace-cleanup/2'; mode = $Mode
        projects = @(@{ root = $project; workRoots = @('.local/runs'); reviewRoots = @('.local') })
        holds = @($Holds | ForEach-Object { @{ path = $_; reason = 'synthetic hold'; date = '2026-11-20' } })
        adopted = @($Adopted)
    }
    [IO.File]::WriteAllText($policyPath, ($policy | ConvertTo-Json -Depth 6))
}
function Find-ReportItem {
    param($Report, [string]$Path)
    $found = @($Report.items | Where-Object { $_.path -ieq $Path })
    if ($found.Count -ne 1) { throw "Expected one report item for '$Path', found $($found.Count)." }
    return $found[0]
}

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = [IO.Path]::GetFullPath((Join-Path $tempRoot ('VoidAgentWorkplace-cleanup2-tests-' + [Guid]::NewGuid().ToString('N'))))
if (-not $testRoot.StartsWith($tempRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Unsafe test directory '$testRoot'."
}
New-Item -ItemType Directory -Path $testRoot | Out-Null
$lock = $null

try {
    $dataRoot = Join-Path $testRoot 'data'
    $policyPath = Join-Path $testRoot 'cleanup-policy.json'
    $common = @{ PolicyPath = $policyPath; DataRoot = $dataRoot }
    $project = Join-Path $testRoot 'projects\Managed\proj'
    New-Item -ItemType Directory -Path $project | Out-Null
    Invoke-Git $project init --quiet | Out-Null
    New-TextFile (Join-Path $project '.gitignore') ".local/`n"
    New-TextFile (Join-Path $project 'README.md') "tracked`n"
    Invoke-Git $project add -A | Out-Null
    Invoke-Git $project commit --quiet -m one | Out-Null
    $local = Join-Path $project '.local'
    $runs = Join-Path $local 'runs'

    # --- Invalid policies produce no report.
    $invalid = Join-Path $testRoot 'invalid-policy.json'
    $write = { param($projects, $adopted = @()) [IO.File]::WriteAllText($invalid, ([ordered]@{ schemaVersion = 2; contractId = 'void.workspace-cleanup/2'; projects = @($projects); adopted = @($adopted) } | ConvertTo-Json -Depth 6)) }
    & $write @(@{ root = $project; workRoots = @('.local/runs', '.local/runs/inner') })
    Assert-Throws { Get-VoidAgentCleanupReport -PolicyPath $invalid -DataRoot $dataRoot } '*overlap*' 'Overlapping work roots must be refused.'
    & $write @(@{ root = $project; workRoots = @('.git/objects') })
    Assert-Throws { Get-VoidAgentCleanupReport -PolicyPath $invalid -DataRoot $dataRoot } '*not allowed*' 'A root inside .git must be refused.'
    & $write @(@{ root = $project; workRoots = @('.local/runs'); reviewRoots = @('.local/runs/old') })
    Assert-Throws { Get-VoidAgentCleanupReport -PolicyPath $invalid -DataRoot $dataRoot } '*inside the work root*' 'A review root inside a work root must be refused.'
    & $write @(@{ root = (Join-Path $testRoot 'projects\Unmanaged\x'); workRoots = @('.local/runs') })
    Assert-Throws { Get-VoidAgentCleanupReport -PolicyPath $invalid -DataRoot $dataRoot } '*Unmanaged*' 'An Unmanaged project must be refused.'
    & $write @(@{ root = $project; workRoots = @('.local/runs'); reviewRoots = @('.local') }) @(@{ path = (Join-Path $testRoot 'elsewhere'); identity = 'x'; reason = 'r'; date = '2026-11-01' })
    Assert-Throws { Get-VoidAgentCleanupReport -PolicyPath $invalid -DataRoot $dataRoot } '*neither inside*' 'An adoption outside every root must be refused.'

    Write-Policy
    Assert-Throws { New-VoidAgentCleanupItem -WorkRoot $local -Name 'x' -By 'claude' -Task 't' -Purpose 'p' @common } '*not a declared work root*' 'Items are created only in work roots.'

    # --- New output, one item per state.
    $open = (New-VoidAgentCleanupItem -WorkRoot $runs -Name 'open-run' -By 'claude' -Task 'TASK-1' -Purpose 'synthetic output' @common).path
    $openRecord = Get-Content -Raw -LiteralPath (Join-Path $open 'vaw-item.json') | ConvertFrom-Json
    Assert-Equal 'open' ([string]$openRecord.state) 'A new item starts open.'
    Assert-Throws { New-VoidAgentCleanupItem -WorkRoot $runs -Name 'open-run' -By 'claude' -Task 't' -Purpose 'p' @common } '*already exists*' 'An item is never created twice.'
    $stale = New-OldItem 'stale-run' 'open' 20
    $recent = (New-VoidAgentCleanupItem -WorkRoot $runs -Name 'recent-run' -By 'claude' -Task 'TASK-2' -Purpose 'synthetic output' @common).path
    Close-VoidAgentCleanupItem -Path $recent -Outcome 'succeeded' | Out-Null
    Assert-Throws { Close-VoidAgentCleanupItem -Path $recent -Outcome 'failed' } '*one-way*' 'Closing is one-way.'
    $done = New-OldItem 'done-run'
    $agentKeep = New-OldItem 'agent-keep-run'
    New-TextFile (Join-Path $agentKeep 'vaw-keep.json') '{ "reason": "look later", "by": "claude", "until": "2099-01-01" }'
    Set-Age $agentKeep 40
    $ownerKeep = New-OldItem 'owner-keep-run'
    New-TextFile (Join-Path $ownerKeep 'vaw-keep.json') '{ "reason": "consumer project", "by": "owner", "until": "permanent" }'
    Set-Age $ownerKeep 40
    $invalidKeep = New-OldItem 'invalid-keep-run'
    New-TextFile (Join-Path $invalidKeep 'vaw-keep.json') 'not json'
    $nestedKeep = New-OldItem 'nested-keep-run'
    New-TextFile (Join-Path $nestedKeep 'part\vaw-keep.json') '{ "reason": "keep this part", "by": "owner", "until": "permanent" }'
    Set-Age $nestedKeep 30
    $held = New-OldItem 'held-run'
    New-TextFile (Join-Path $held 'sdk\sdk.json') '{}'
    Set-Age $held 30
    $used = New-OldItem 'used-run'
    $use = Add-VoidAgentCleanupUse -Path $used -By 'codex' -Task 'TASK-9' -Purpose 'reads the build'
    Assert-Equal 'declared' $use.status 'A use is declared when no claim exists.'
    $unregistered = Join-Path $runs 'loose-folder'
    New-TextFile (Join-Path $unregistered 'file.txt') 'x'
    Set-Age $unregistered 30
    New-TextFile (Join-Path $runs 'note.txt') 'loose'
    $gitRun = New-OldItem 'git-run'
    New-TextFile (Join-Path $gitRun 'nested\.git\HEAD') 'ref: refs/heads/main'
    Set-Age $gitRun 30
    $junctionRun = New-OldItem 'junction-run'
    $target = Join-Path $testRoot 'junction-target'
    New-TextFile (Join-Path $target 'keep.txt') 'target'
    New-Item -ItemType Junction -Path (Join-Path $junctionRun 'link') -Target $target | Out-Null
    $linked = New-OldItem 'linked-run'
    $blob = Join-Path $testRoot 'blobs\blob.bin'
    New-TextFile $blob ('b' * 4096)
    [void][IO.Directory]::CreateDirectory((Join-Path $linked 'data'))
    New-Item -ItemType HardLink -Path (Join-Path $linked 'data\blob.bin') -Target $blob | Out-Null
    Set-Age $linked 30
    (Get-Item -LiteralPath $blob).IsReadOnly = $true
    $claimed = New-OldItem 'claimed-run'
    $claimJson = { param($item, $identity) ([ordered]@{ schemaVersion = 1; contractId = 'void.workspace-cleanup/2'; sweepId = 'earlier'; policyHash = 'x'; path = $item; identity = $identity; createdAt = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json) }
    New-TextFile (Join-Path $claimed 'vaw-delete-claim.json') (& $claimJson $claimed (Get-VoidAgentCleanupIdentity -Path $claimed).identity)
    $wrongClaim = New-OldItem 'wrong-claim-run'
    New-TextFile (Join-Path $wrongClaim 'vaw-delete-claim.json') (& $claimJson $wrongClaim 'AAAA:0:2000-01-01T00:00:00.0000000Z')
    $claimUse = New-OldItem 'claim-use-run'
    New-TextFile (Join-Path $claimUse 'vaw-delete-claim.json') (& $claimJson $claimUse (Get-VoidAgentCleanupIdentity -Path $claimUse).identity)
    New-TextFile (Join-Path $claimUse 'vaw-use-0123456789abcdef0123456789abcdef.json') '{ "by": "codex", "task": "T", "purpose": "p", "since": "2026-11-01T00:00:00Z" }'

    # --- Legacy content in the review root.
    $oldRun = Join-Path $local 'old-run'
    New-TextFile (Join-Path $oldRun 'build\obj.bin') ('o' * 2048)
    New-TextFile (Join-Path $oldRun 'sdk\sdk.json') '{}'
    Set-Age $oldRun 60
    $otherRun = Join-Path $local 'other-run'
    New-TextFile (Join-Path $otherRun 'file.bin') 'x'
    Set-Age $otherRun 60
    New-TextFile (Join-Path $local 'vaw\workspace-policy.md') 'state'
    $build = Join-Path $oldRun 'build'
    $adopted = @(
        @{ path = $build; identity = (Get-VoidAgentCleanupIdentity -Path $build).identity; reason = 'regenerable build'; date = [DateTime]::UtcNow.AddDays(-30).ToString('o') }
        @{ path = $otherRun; identity = 'FFFF:0:2000-01-01T00:00:00.0000000Z'; reason = 'wrong identity'; date = [DateTime]::UtcNow.AddDays(-30).ToString('o') }
        @{ path = (Join-Path $local 'gone-run'); identity = 'EEEE:0:2000-01-01T00:00:00.0000000Z'; reason = 'already gone'; date = [DateTime]::UtcNow.AddDays(-30).ToString('o') }
    )
    Write-Policy -Holds @((Join-Path $held 'sdk')) -Adopted $adopted

    # --- The report.
    $report = Get-VoidAgentCleanupReport @common
    Assert-Equal 'void.workspace-cleanup/2' $report.contractId 'The report names version 2.'
    $expect = @{
        $open = 'in-use'; $stale = 'in-use'; $recent = 'review'; $done = 'review'; $agentKeep = 'review'; $ownerKeep = 'kept'
        $invalidKeep = 'kept'; $nestedKeep = 'kept'; $held = 'held'; $used = 'in-use'; $unregistered = 'unregistered'
        $gitRun = 'guarded'; $junctionRun = 'guarded'; $linked = 'review'; $oldRun = 'review'; $build = 'review'; $otherRun = 'review'
        (Join-Path $local 'vaw') = 'review'
    }
    foreach ($path in $expect.Keys) { Assert-Equal $expect[$path] (Find-ReportItem $report $path).verdict "Verdict of '$path'." }
    foreach ($path in $recent,$done,$agentKeep,$linked,$build) {
        $review = Find-ReportItem $report $path
        Assert-True ('manual_review' -cin $review.reasons) "Missing manual review reason at '$path'."
        Assert-Equal 'protected' $review.retentionStatus "An age threshold cannot release '$path'."
        Assert-True ($null -eq $review.eligibleAt -and $null -eq $review.reviewAt) "Unexpected timer at '$path'."
    }
    Assert-Equal 0 $report.totals.reclaimableExpireBytes 'No reviewed item may count toward automatic expiration.'
    Assert-True (-not (Find-ReportItem $report $open).interrupted) 'A fresh open item is not interrupted.'
    Assert-True (Find-ReportItem $report $stale).interrupted 'An idle open item is reported as interrupted.'
    Assert-True (@((Find-ReportItem $report $gitRun).reasons) -contains 'git_repository') 'A nested repository guards its item.'
    Assert-True (@((Find-ReportItem $report $junctionRun).reasons) -contains 'reparse_point') 'A reparse point guards its item.'
    Assert-True (@((Find-ReportItem $report $nestedKeep).reasons | Where-Object { $_ -like 'nested keep marker*' }).Count -eq 1) 'A nested marker is reported.'
    Assert-True (@((Find-ReportItem $report $invalidKeep).reasons | Where-Object { $_ -like 'invalid keep marker*' }).Count -eq 1) 'An invalid marker is reported.'
    $linkedItem = Find-ReportItem $report $linked
    Assert-True ($linkedItem.reclaimableBytes -lt $linkedItem.logicalBytes) 'A shared link reclaims nothing while the blob remains.'
    Assert-True (@((Find-ReportItem $report $claimed).reasons) -contains 'unfinished_deletion') 'An unfinished deletion is reported.'
    Assert-True (@($report.leaks.looseFiles | Where-Object { $_.path -ieq (Join-Path $runs 'note.txt') }).Count -eq 1) 'Loose files in a work root are reported.'
    Assert-Equal 0 @($report.leaks.uncoveredLocal).Count 'A .local covered by a review root has no uncovered bytes.'
    $status = @{}; foreach ($entry in $report.adoptedEntries) { $status[$entry.path] = $entry.status }
    Assert-Equal 'applies' $status[$build] 'A matching adoption applies.'
    Assert-Equal 'mismatch' $status[$otherRun] 'An adoption of another folder identity does not apply.'
    Assert-Equal 'done' $status[(Join-Path $local 'gone-run')] 'An adoption whose folder is gone is done.'
    Assert-True (@($report.items | Where-Object { $_.path -ieq $runs }).Count -eq 0) 'A work root inside a review root is not a review item.'

    $cli = & pwsh -NoProfile -File $script:cleanupScript plan -PolicyPath $policyPath -DataRoot $dataRoot
    Assert-Equal 0 $LASTEXITCODE 'plan succeeds through the script.'
    Assert-Equal 'void.workspace-cleanup/2' (($cli -join "`n") | ConvertFrom-Json).contractId 'The script dispatches version 2 policies.'

    # --- A use cannot start while a claim exists.
    $refused = Add-VoidAgentCleanupUse -Path $claimed -By 'codex' -Task 'T' -Purpose 'p'
    Assert-Equal 'unavailable' $refused.status 'A use backs off when it sees a claim.'
    Assert-Equal 0 @([IO.Directory]::GetFiles($claimed, 'vaw-use-*.json')).Count 'A refused use leaves no use file.'

    # --- Both entry points support inspection. Neither permits a sweep.
    $beforeReport = Get-HeldFixtureSnapshot $testRoot
    $holdMessage = 'Workspace cleanup is retired. Historical reports are read-only.'
    $reported = & pwsh -NoProfile -File $script:artifactsScript plan -PolicyPath $policyPath -DataRoot $dataRoot | Out-String | ConvertFrom-Json
    Assert-Equal 0 $LASTEXITCODE 'The active artifact entry point must support reports.'
    Assert-Equal $report.contractId $reported.contractId 'The report contract changed.'
    Assert-Equal 'report' $reported.mode 'The report records the active mode.'
    Assert-Equal $report.items.Count $reported.items.Count 'The two inventories differ.'
    Assert-True $reported.sweepDeletionSuspended 'The historical report shape must keep general deletion disabled.'
    $actions = (Get-Command $script:artifactsScript).Parameters.Action.Attributes | Where-Object { $_ -is [Management.Automation.ValidateSetAttribute] }
    Assert-True ($null -ne $actions -and 'sweep' -notin $actions.ValidValues) 'The active route must not expose sweep.'
    Assert-Throws { Invoke-VoidAgentCleanupSweep @common } $holdMessage 'Report mode cannot invoke a retired sweep.'
    $identity = & pwsh -NoProfile -File $script:cleanupScript identity -Path $build | Out-String | ConvertFrom-Json
    Assert-Equal 0 $LASTEXITCODE 'Historical identity inspection must remain available.'
    Assert-Equal $adopted[0].identity $identity.identity 'The historical identity did not match the adopted folder.'
    $refusal = & pwsh -NoProfile -File $script:cleanupScript close-item -Path $open -Outcome succeeded -PolicyPath $policyPath -DataRoot $dataRoot | Out-String | ConvertFrom-Json
    Assert-Equal 1 $LASTEXITCODE 'The historical script cannot close ordinary registrations.'
    Assert-Equal $holdMessage $refusal.message 'The old close command must report retirement.'
    Assert-True ((Get-HeldFixtureSnapshot $testRoot) -ceq $beforeReport) 'Inspection or a retired operation changed the fixture.'

    # --- A destructive sweep must be denied before lock acquisition, even with contention.
    Write-Policy -Mode 'delete' -Holds @((Join-Path $held 'sdk')) -Adopted $adopted
    $lockPath = Join-Path $dataRoot 'cleanup\sweep.lock'
    New-TextFile $lockPath 'existing lock'
    $before = Get-HeldFixtureSnapshot $testRoot
    $lock = [IO.File]::Open($lockPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    $blocked = & pwsh -NoProfile -File $script:cleanupScript sweep -PolicyPath $policyPath -DataRoot $dataRoot
    Assert-Equal 1 $LASTEXITCODE 'A held sweep must fail.'
    $errorReport = ($blocked -join "`n") | ConvertFrom-Json
    Assert-Equal 'error' $errorReport.status 'The CLI must surface the hold.'
    Assert-Equal $holdMessage $errorReport.message 'The hold precedes lock contention.'
    $lock.Dispose(); $lock = $null
    Assert-True ((Get-HeldFixtureSnapshot $testRoot) -ceq $before) 'The blocked CLI sweep changed the fixture.'

    # --- Neither a released use nor an old delete setting grants automatic disposal.
    Remove-VoidAgentCleanupUse -Path $used -UseId $use.useId | Out-Null
    $before = Get-HeldFixtureSnapshot $testRoot
    $plan = Get-VoidAgentCleanupReport @common
    foreach ($path in @($done, $agentKeep, $linked, $used, $build, $claimed)) {
        Assert-Equal 'review' (Find-ReportItem $plan $path).verdict "Expected a manual review at '$path'."
    }
    $mismatched = Find-ReportItem $plan $wrongClaim
    Assert-True ($mismatched.claim.identity -cne $mismatched.identity) 'The report lost a mismatched claim.'
    Assert-Equal 'in-use' (Find-ReportItem $plan $claimUse).verdict 'An active reader protects an unfinished deletion.'
    Assert-Throws { Invoke-VoidAgentCleanupSweep @common } $holdMessage 'The hold applies without a competing executor.'
    Assert-True ((Get-HeldFixtureSnapshot $testRoot) -ceq $before) 'Planning or a refused sweep changed files, claims, links or receipts.'
    Assert-True (Test-Path -LiteralPath (Join-Path $oldRun 'sdk\sdk.json')) 'Adopting a subfolder leaves the rest of the legacy folder.'
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'keep.txt')) 'A junction target is never touched.'
    Assert-True ((Get-Item -LiteralPath $blob).IsReadOnly) 'The shared blob must stay read-only.'
    Assert-Equal ('b' * 4096) ([IO.File]::ReadAllText($blob)) 'The shared blob bytes must stay intact.'
    Assert-True ([IO.File]::Exists((Join-Path $claimUse 'vaw-use-0123456789abcdef0123456789abcdef.json'))) 'A sweep never deletes a use file.'

    # --- Replace the directory within this fixture without invoking a destructive sweep.
    [IO.Directory]::Move($build, (Join-Path $oldRun 'previous-build'))
    New-TextFile (Join-Path $build 'new.bin') 'recreated'
    $after = Get-VoidAgentCleanupReport @common
    $status = @{}; foreach ($entry in $after.adoptedEntries) { $status[$entry.path] = $entry.status }
    Assert-Equal 'mismatch' $status[$build] 'A recreated folder has a new identity, so the old adoption does not apply.'
    Assert-True (Test-Path -LiteralPath (Join-Path $build 'new.bin')) 'The recreated folder stays.'

    Write-Output "PASS: $script:assertions workspace cleanup version 2 assertions"
}
finally {
    if ($lock) { $lock.Dispose() }
    if (Test-Path -LiteralPath $testRoot) {
        Get-ChildItem -LiteralPath $testRoot -Recurse -Force -File -ErrorAction SilentlyContinue | ForEach-Object { $_.IsReadOnly = $false }
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}
