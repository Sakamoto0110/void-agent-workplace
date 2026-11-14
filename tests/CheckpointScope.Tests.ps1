param(
    [string]$InfrastructureRoot = (Join-Path $PSScriptRoot '..'),
    [string]$ScriptsPath = (Join-Path $PSScriptRoot '..\scripts')
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $InfrastructureRoot 'src\VoidAgent.State\VoidAgent.State.psm1') -Force
Import-Module (Join-Path $InfrastructureRoot 'src\VoidAgent.Continuity\VoidAgent.Continuity.psm1') -Force
Import-Module (Join-Path $InfrastructureRoot 'src\VoidAgent.Contracts\VoidAgent.Contracts.psm1') -Force
Import-Module (Join-Path $InfrastructureRoot 'src\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1') -Force
$PSDefaultParameterValues = @{}
foreach ($command in @('Move-VoidAgentWorkflowRecord','Save-VoidAgentWorkflowRecord','New-VoidAgentContinuityCheckpoint','Save-VoidAgentContinuityCheckpoint')) {
    $PSDefaultParameterValues[$command + ':ProfileId'] = 'sample'
    $PSDefaultParameterValues[$command + ':ProfileRevision'] = '1'
}
$definition = Join-Path $InfrastructureRoot 'capabilities\workflow-state\state-machine.json'
$script:assertions = 0
function Assert-True { param([bool]$Value, [string]$Message) $script:assertions++; if (-not $Value) { throw $Message } }
function Assert-Rejected { param([scriptblock]$Action, [string]$Message) $rejected = $false; try { & $Action | Out-Null } catch { $rejected = $true }; Assert-True $rejected $Message }
function Write-TestText { param([string]$Relative, [string]$Text) [IO.File]::WriteAllText((Join-Path $repository $Relative), $Text, [Text.UTF8Encoding]::new($false)) }
function Test-Resume { param($Record = $checkpoint) return Test-VoidAgentContinuityCheckpoint -Checkpoint $Record -RepositoryPath $repository -ProfileId sample -ProfileRevision 1 }

$temporaryBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = [IO.Path]::GetFullPath((Join-Path $temporaryBase ('VoidAgentWorkplace-checkpoint-tests-' + [Guid]::NewGuid().ToString('N'))))
if (-not $testRoot.StartsWith($temporaryBase + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or
    -not ([IO.Path]::GetFileName($testRoot)).StartsWith('VoidAgentWorkplace-checkpoint-tests-', [StringComparison]::Ordinal)) { throw 'Unsafe test root.' }
New-Item -ItemType Directory -Path $testRoot | Out-Null
try {
    $repository = Join-Path $testRoot 'repository'
    New-Item -ItemType Directory -Path (Join-Path $repository 'owned'), (Join-Path $repository 'outside') -Force | Out-Null
    & git -C $repository init --initial-branch=main | Out-Null
    & git -C $repository config user.email 'void-tests@example.test'
    & git -C $repository config user.name 'Void Tests'
    Write-TestText 'owned/input.txt' 'committed'
    Write-TestText 'outside/unrelated.txt' 'independent'
    & git -C $repository add .
    & git -C $repository commit -m baseline | Out-Null
    Write-TestText 'owned/input.txt' 'dirty-at-pause'
    $workflow = New-VoidAgentWorkflowRecord -DefinitionPath $definition -RecordId scoped-workflow -AgentId codex -AdapterId test -ProfileId sample -ProfileRevision 1
    $workflow = Move-VoidAgentWorkflowRecord -Record $workflow -DefinitionPath $definition -Event start -AgentId codex -AdapterId test -Reason 'Start.'
    $workflow = Move-VoidAgentWorkflowRecord -Record $workflow -DefinitionPath $definition -Event pause -AgentId claude -AdapterId test -Reason 'Pause.'
    $checkpoint = New-VoidAgentContinuityCheckpoint -WorkflowRecord $workflow -RecordId scoped-checkpoint -RepositoryPath $repository `
        -AgentId claude -AdapterId test -OwnedPaths @('owned', 'future.txt') `
        -PreExistingPaths @('owned/input.txt', 'outside/unrelated.txt') -NextAction 'Wait for acceptance.'
    $checkpointPath = Join-Path $testRoot 'checkpoint.json'
    Save-VoidAgentContinuityCheckpoint -Checkpoint $checkpoint -Path $checkpointPath | Out-Null
    $checkpoint = Read-VoidAgentContinuityCheckpoint -Path $checkpointPath
    $workflowPath = Join-Path $testRoot 'workflow.json'
    Save-VoidAgentWorkflowRecord -Record $workflow -Path $workflowPath | Out-Null
    $cliPath = Join-Path $testRoot 'cli-checkpoint.json'
    $cliSaved = @(& pwsh -NoProfile -File (Join-Path $ScriptsPath 'save-continuity-checkpoint.ps1') `
        -WorkflowRecordPath $workflowPath -RecordId cli-checkpoint -RepositoryPath $repository `
        -AgentId codex -AdapterId test -NextAction 'Stop.' -OwnedPaths owned -OutputPath $cliPath -ProfileId sample -ProfileRevision 1)
    Assert-True ($LASTEXITCODE -eq 0) 'Checkpoint creation CLI failed.'
    Assert-True ((Read-VoidAgentContinuityCheckpoint -Path $cliPath).payload.pathSnapshotVersion -eq 1) 'Checkpoint CLI omitted scoped snapshots.'
    Assert-True (Test-Resume).Compatible 'Dirty content at pause must remain compatible with itself.'
    Assert-True (@($checkpoint.payload.pathSnapshots | Where-Object { $_.path -like 'outside*' }).Count -eq 0) 'Independent pre-existing paths must not be fingerprinted.'
    Assert-True (@($checkpoint.payload.pathSnapshots | Where-Object { $_.path -ceq 'future.txt' -and $_.kind -ceq 'missing' }).Count -eq 1) 'Missing owned paths must be recorded.'
    Write-TestText 'outside/unrelated.txt' 'other-agent-change'
    & git -C $repository add outside/unrelated.txt
    & git -C $repository commit -m 'Independent work' | Out-Null
    Assert-True (Test-Resume).Compatible 'Independent committed changes must not block resumption.'
    Write-TestText 'outside/new.txt' 'other-agent-untracked'
    Assert-True (Test-Resume).Compatible 'Independent untracked changes must not block resumption.'
    $inputPath = Join-Path $repository 'owned/input.txt'
    $originalTime = [IO.File]::GetLastWriteTimeUtc($inputPath)
    Write-TestText 'owned/input.txt' 'changed-by-peer'
    [IO.File]::SetLastWriteTimeUtc($inputPath, $originalTime)
    Assert-True (-not (Test-Resume).Compatible) 'Content drift must be detected even with the same timestamp.'
    Write-TestText 'owned/input.txt' 'dirty-at-pause'
    Assert-True (Test-Resume).Compatible 'Restoring the captured bytes must restore path compatibility.'
    [IO.File]::SetLastWriteTimeUtc($inputPath, $originalTime.AddMinutes(1))
    Assert-True (Test-Resume).Compatible 'Timestamp-only changes are outside the promised content guarantee.'
    Move-Item -LiteralPath $inputPath -Destination (Join-Path $testRoot 'saved-input.txt')
    Assert-True (-not (Test-Resume).Compatible) 'Deleted owned file must invalidate resumption.'
    Move-Item -LiteralPath (Join-Path $testRoot 'saved-input.txt') -Destination $inputPath
    Write-TestText 'owned/new.txt' 'new member'
    Assert-True (-not (Test-Resume).Compatible) 'Added directory member must invalidate resumption.'
    Move-Item -LiteralPath (Join-Path $repository 'owned/new.txt') -Destination (Join-Path $testRoot 'saved-new.txt')
    Write-TestText 'future.txt' 'created after pause'
    Assert-True (-not (Test-Resume).Compatible) 'Creation of a formerly missing owned path must invalidate resumption.'
    Move-Item -LiteralPath (Join-Path $repository 'future.txt') -Destination (Join-Path $testRoot 'saved-future.txt')
    Move-Item -LiteralPath $inputPath -Destination (Join-Path $repository 'owned/renamed.txt')
    Assert-True (-not (Test-Resume).Compatible) 'Renamed owned file must invalidate resumption.'
    Move-Item -LiteralPath (Join-Path $repository 'owned/renamed.txt') -Destination $inputPath
    Move-Item -LiteralPath $inputPath -Destination (Join-Path $testRoot 'file-before-type-change.txt')
    New-Item -ItemType Directory -Path $inputPath | Out-Null
    Assert-True (-not (Test-Resume).Compatible) 'Changing a file into a directory must invalidate resumption.'
    Move-Item -LiteralPath $inputPath -Destination (Join-Path $testRoot 'saved-empty-directory')
    Move-Item -LiteralPath (Join-Path $testRoot 'file-before-type-change.txt') -Destination $inputPath

    foreach ($blockedPath in @('owned/input.txt/future.txt', 'owned/input.txt/nested/future.txt')) {
        Assert-Rejected { New-VoidAgentContinuityCheckpoint -WorkflowRecord $workflow -RecordId blocked-ancestor -RepositoryPath $repository -AgentId codex -AdapterId test -OwnedPaths @($blockedPath) -NextAction 'Stop.' } 'Scope capture accepted a file ancestor.'
    }
    $fileCheckpoint = New-VoidAgentContinuityCheckpoint -WorkflowRecord $workflow -RecordId selected-file -RepositoryPath $repository `
        -AgentId codex -AdapterId test -OwnedPaths @('owned/input.txt') -NextAction 'Stop.'
    Assert-True (Test-Resume $fileCheckpoint).Compatible 'A selected leaf may itself be a regular file.'

    $nestedCheckpoint = New-VoidAgentContinuityCheckpoint -WorkflowRecord $workflow -RecordId nested-missing -RepositoryPath $repository `
        -AgentId codex -AdapterId test -OwnedPaths @('future-parent/nested/future.txt') -NextAction 'Stop.'
    Assert-True (Test-Resume $nestedCheckpoint).Compatible 'Missing ancestors must not invalidate a genuinely missing selected path.'
    Write-TestText 'future-parent' 'blocks descendant creation'
    $blockedResume = Test-Resume $nestedCheckpoint
    Assert-True (-not $blockedResume.Compatible) 'A missing ancestor becoming a file must invalidate resumption.'
    Assert-True (($blockedResume.Errors -join ' ') -like '*non-directory ancestor*') 'The blocking ancestor must be identified instead of reported as a missing leaf.'
    Move-Item -LiteralPath (Join-Path $repository 'future-parent') -Destination (Join-Path $testRoot 'saved-ancestor-file.txt')
    New-Item -ItemType Directory -Path (Join-Path $repository 'future-parent/nested') -Force | Out-Null
    Assert-True (Test-Resume $nestedCheckpoint).Compatible 'Creating ordinary ancestor directories must preserve missing-leaf compatibility.'

    $directoryCheckpoint = New-VoidAgentContinuityCheckpoint -WorkflowRecord $workflow -RecordId nested-directory -RepositoryPath $repository `
        -AgentId codex -AdapterId test -OwnedPaths @('future-parent/nested/future.txt') -NextAction 'Stop.'
    $nestedCheckpointPath = Join-Path $testRoot 'nested-checkpoint.json'
    Save-VoidAgentContinuityCheckpoint -Checkpoint $directoryCheckpoint -Path $nestedCheckpointPath | Out-Null
    Move-Item -LiteralPath (Join-Path $repository 'future-parent/nested') -Destination (Join-Path $testRoot 'saved-ancestor-directory')
    Write-TestText 'future-parent/nested' 'replaces the ancestor directory'
    Assert-True (-not (Test-Resume $directoryCheckpoint).Compatible) 'An ancestor directory becoming a file must invalidate resumption even when the selected leaf stays absent.'
    $nestedOutput = @(& pwsh -NoProfile -File (Join-Path $ScriptsPath 'test-continuity-checkpoint.ps1') -CheckpointPath $nestedCheckpointPath -RepositoryPath $repository -ProfileId sample -ProfileRevision 1)
    Assert-True ($LASTEXITCODE -ne 0 -and -not (($nestedOutput -join "`n") | ConvertFrom-Json).Compatible) 'Checkpoint CLI must reject a file ancestor.'
    Assert-True (Test-Resume).Compatible 'A blocked path outside this checkpoint scope must not invalidate unrelated continuation.'

    $legacy = $checkpoint | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $legacy.payload.PSObject.Properties.Remove('pathSnapshotVersion')
    $legacy.payload.PSObject.Properties.Remove('pathSnapshots')
    Assert-True ($null -ne (Assert-VoidAgentJsonValue -Value $legacy -SchemaPath (Join-Path $InfrastructureRoot 'schemas\records\continuity-checkpoint.schema.json'))) 'Legacy records must remain structurally inspectable.'
    Assert-True (-not (Test-Resume $legacy).Compatible) 'Missing historical snapshot must not imply compatibility.'
    Assert-Rejected { Save-VoidAgentContinuityCheckpoint -Checkpoint $legacy -Path (Join-Path $testRoot 'legacy-write.json') } 'Save must not invent a legacy baseline.'
    $invalid = $checkpoint | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $invalid.payload.pathSnapshots[0].path = 'outside/unrelated.txt'
    Assert-True (-not (Test-Resume $invalid).Compatible) 'Out-of-scope snapshot entries must be rejected.'
    foreach ($unsafe in @('../escape', 'owned/*', '.', 'owned/../outside', '.git/config', 'owned/file:stream')) {
        Assert-Rejected { New-VoidAgentContinuityCheckpoint -WorkflowRecord $workflow -RecordId bad -RepositoryPath $repository -AgentId codex -AdapterId test -OwnedPaths @($unsafe) -NextAction 'Stop.' } 'Unsafe or unsupported scope must fail closed.'
    }
    $invalidWorkflow = $workflow | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $invalidWorkflow.payload.history = @()
    Assert-Rejected { New-VoidAgentContinuityCheckpoint -WorkflowRecord $invalidWorkflow -RecordId bad -RepositoryPath $repository -AgentId codex -AdapterId test -NextAction 'Stop.' } 'Impossible paused workflow must not produce a checkpoint.'

    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        $linkPath = Join-Path $repository 'owned/junction'
        New-Item -ItemType Junction -Path $linkPath -Target (Join-Path $repository 'outside') | Out-Null
        Assert-True (-not (Test-Resume).Compatible) 'A new junction must stop resumption without following it.'
        Assert-Rejected { New-VoidAgentContinuityCheckpoint -WorkflowRecord $workflow -RecordId link -RepositoryPath $repository -AgentId codex -AdapterId test -OwnedPaths @('owned/junction/unrelated.txt') -NextAction 'Stop.' } 'A selected file must not traverse a junction ancestor.'
        # Remove only the link itself, not the target directory.
        [IO.Directory]::Delete($linkPath)
    }
    $output = @(& pwsh -NoProfile -File (Join-Path $ScriptsPath 'test-continuity-checkpoint.ps1') -CheckpointPath $checkpointPath -RepositoryPath $repository -ProfileId sample -ProfileRevision 1)
    Assert-True ($LASTEXITCODE -eq 0 -and (($output -join "`n") | ConvertFrom-Json).Compatible) 'Packaged checkpoint CLI must accept unchanged scoped content.'
    Write-TestText 'owned/input.txt' 'CLI drift'
    $output = @(& pwsh -NoProfile -File (Join-Path $ScriptsPath 'test-continuity-checkpoint.ps1') -CheckpointPath $checkpointPath -RepositoryPath $repository -ProfileId sample -ProfileRevision 1)
    Assert-True ($LASTEXITCODE -ne 0 -and -not (($output -join "`n") | ConvertFrom-Json).Compatible) 'CLI must reject scoped drift.'
    Write-Output "PASS: $script:assertions checkpoint scope assertions"
}
finally { if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force } }
