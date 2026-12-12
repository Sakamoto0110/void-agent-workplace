$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$stateModule = Join-Path $PSScriptRoot '..\src\VoidAgent.State\VoidAgent.State.psm1'
$continuityModule = Join-Path $PSScriptRoot '..\src\VoidAgent.Continuity\VoidAgent.Continuity.psm1'
$definitionPath = Join-Path $PSScriptRoot '..\capabilities\workflow-state\state-machine.json'
Import-Module $stateModule -Force
Import-Module $continuityModule -Force
$PSDefaultParameterValues = @{}
foreach ($command in @('Move-VoidAgentWorkflowRecord','Save-VoidAgentWorkflowRecord','New-VoidAgentContinuityCheckpoint','Save-VoidAgentContinuityCheckpoint')) {
    $PSDefaultParameterValues[$command + ':ProfileId'] = 'sample'
    $PSDefaultParameterValues[$command + ':ProfileRevision'] = '1'
}

$script:assertions = 0
function Assert-True { param([bool]$Value, [string]$Message) $script:assertions++; if (-not $Value) { throw $Message } }
function Assert-Equal { param($Expected, $Actual, [string]$Message) $script:assertions++; if ($Expected -cne $Actual) { throw "$Message Expected '$Expected', got '$Actual'." } }

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = Join-Path $tempRoot ('VoidAgentWorkplace-state-tests-' + [Guid]::NewGuid().ToString('N'))
$resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
if (-not $resolvedTestRoot.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -or
    -not ([IO.Path]::GetFileName($resolvedTestRoot)).StartsWith('VoidAgentWorkplace-state-tests-', [StringComparison]::Ordinal)) {
    throw "Refusing to use unsafe test directory '$resolvedTestRoot'."
}
New-Item -ItemType Directory -Path $resolvedTestRoot | Out-Null

try {
    $repository = Join-Path $resolvedTestRoot 'repository'
    New-Item -ItemType Directory -Path $repository | Out-Null
    & git -C $repository init --initial-branch=main | Out-Null
    & git -C $repository config user.email 'void-tests@example.test'
    & git -C $repository config user.name 'Void Tests'
    Set-Content -LiteralPath (Join-Path $repository 'PROJECT.md') -Value '# Project' -Encoding utf8NoBOM
    & git -C $repository add PROJECT.md
    & git -C $repository commit -m baseline | Out-Null

    $record = New-VoidAgentWorkflowRecord `
        -DefinitionPath $definitionPath `
        -RecordId workflow-1 `
        -AgentId codex `
        -AdapterId void-workflow `
        -ProjectIdentity 'remote:example.test/acme/sample' `
        -ProfileId sample `
        -ProfileRevision 1
    Assert-Equal 'ready' $record.payload.state 'New workflow state mismatch.'
    $platformVersion = (Get-Content -LiteralPath (Join-Path $PSScriptRoot '../version.json') -Raw | ConvertFrom-Json).version
    Assert-Equal $platformVersion $record.platformVersion 'Workflow platform version mismatch.'
    $record = Move-VoidAgentWorkflowRecord `
        -Record $record -DefinitionPath $definitionPath -Event start `
        -AgentId codex -AdapterId void-workflow -Reason 'Start test.' -ExpectedRevision 0
    $record = Move-VoidAgentWorkflowRecord `
        -Record $record -DefinitionPath $definitionPath -Event pause `
        -AgentId claude -AdapterId void-workflow -Reason 'Pause test.' -ExpectedRevision 1
    Assert-Equal 'paused' $record.payload.state 'Pause transition mismatch.'
    Assert-Equal 2 $record.revision 'Workflow revision mismatch.'
    Assert-Equal 3 @($record.payload.history).Count 'Workflow history mismatch.'

    $recordPath = Join-Path $resolvedTestRoot 'workflow.json'
    Save-VoidAgentWorkflowRecord -Record $record -Path $recordPath | Out-Null
    $readRecord = Read-VoidAgentWorkflowRecord -Path $recordPath
    Assert-Equal 'claude' $readRecord.producer.agentId 'Cross-agent producer was not preserved.'

    $checkpoint = New-VoidAgentContinuityCheckpoint `
        -WorkflowRecord $readRecord `
        -RecordId checkpoint-1 `
        -RepositoryPath $repository `
        -AgentId claude `
        -AdapterId void-workflow `
        -OwnedPaths @('PROJECT.md') `
        -Completed @('baseline') `
        -Pending @('resume') `
        -NextAction 'Resume the synthetic workflow.'
    $checkpointPath = Join-Path $resolvedTestRoot 'checkpoint.json'
    Save-VoidAgentContinuityCheckpoint -Checkpoint $checkpoint -Path $checkpointPath | Out-Null
    $readCheckpoint = Read-VoidAgentContinuityCheckpoint -Path $checkpointPath
    $compatible = Test-VoidAgentContinuityCheckpoint `
        -Checkpoint $readCheckpoint -RepositoryPath $repository -ProfileId sample -ProfileRevision 1
    Assert-True $compatible.Compatible "Checkpoint should be compatible: $($compatible.Errors -join ' | ')"

    & git -C $repository checkout --detach HEAD | Out-Null
    $detachedSnapshot = Get-VoidAgentRepositorySnapshot -RepositoryPath $repository
    Assert-Equal '(detached)' $detachedSnapshot.branch 'Detached snapshot branch mismatch.'
    Assert-Equal $readCheckpoint.payload.repository.head $detachedSnapshot.head 'Detaching must preserve HEAD.'
    $branchCheckpointAtDetachedHead = Test-VoidAgentContinuityCheckpoint -Checkpoint $readCheckpoint -RepositoryPath $repository
    Assert-True (-not $branchCheckpointAtDetachedHead.Compatible) 'A named-branch checkpoint must reject a detached checkout.'
    $detachedCheckpoint = New-VoidAgentContinuityCheckpoint `
        -WorkflowRecord $readRecord -RecordId detached-checkpoint -RepositoryPath $repository `
        -AgentId claude -AdapterId void-workflow -OwnedPaths @('PROJECT.md') -NextAction 'Verify detached continuity.'
    $detachedPath = Join-Path $resolvedTestRoot 'detached-checkpoint.json'
    Save-VoidAgentContinuityCheckpoint -Checkpoint $detachedCheckpoint -Path $detachedPath | Out-Null
    $detachedReadback = Read-VoidAgentContinuityCheckpoint -Path $detachedPath
    Assert-Equal '(detached)' $detachedReadback.payload.repository.branch 'Checkpoint must retain detached state.'
    $detachedCompatible = Test-VoidAgentContinuityCheckpoint -Checkpoint $detachedReadback -RepositoryPath $repository -ProfileId sample -ProfileRevision 1
    Assert-True $detachedCompatible.Compatible 'Detached checkpoint must validate against the same checkout.'
    & git -C $repository switch main | Out-Null
    $detachedAtNamedBranch = Test-VoidAgentContinuityCheckpoint -Checkpoint $detachedReadback -RepositoryPath $repository
    Assert-True (-not $detachedAtNamedBranch.Compatible) 'Reattaching must invalidate detached checkpoint compatibility.'

    & git -C $repository switch -c other | Out-Null
    $drifted = Test-VoidAgentContinuityCheckpoint -Checkpoint $readCheckpoint -RepositoryPath $repository
    Assert-True (-not $drifted.Compatible) 'A branch change must invalidate resumption compatibility.'
    Assert-True (@($drifted.Errors).Count -gt 0) 'Drift must produce a reason.'

    Write-Output "PASS: $script:assertions state and continuity assertions"
}
finally {
    if (Test-Path -LiteralPath $resolvedTestRoot) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}
