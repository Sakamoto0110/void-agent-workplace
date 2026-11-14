[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$WorkflowRecordPath,
    [Parameter(Mandatory = $true)][string]$RecordId,
    [Parameter(Mandatory = $true)][string]$RepositoryPath,
    [Parameter(Mandatory = $true)][string]$AgentId,
    [Parameter(Mandatory = $true)][string]$AdapterId,
    [Parameter(Mandatory = $true)][string]$NextAction,
    [string]$OutputPath,
    [string[]]$OwnedPaths = @(),
    [string[]]$PreExistingPaths = @(),
    [string[]]$Completed = @(),
    [string[]]$Pending = @(),
    [string[]]$Evidence = @(),
    [string[]]$Blockers = @(),
    [string]$DefinitionPath,
    [string]$ProfileId,
    [string]$ProfileRevision
)

$runtimeRoot = Join-Path $PSScriptRoot 'runtime'
$infrastructureRoot = if (Test-Path -LiteralPath $runtimeRoot -PathType Container) {
    $runtimeRoot
}
else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
Import-Module (Join-Path $infrastructureRoot 'src\VoidAgent.State\VoidAgent.State.psm1') -Force
Import-Module (Join-Path $infrastructureRoot 'src\VoidAgent.Continuity\VoidAgent.Continuity.psm1') -Force

$ErrorActionPreference = 'Stop'
$workflow = Read-VoidAgentWorkflowRecord -Path $WorkflowRecordPath -DefinitionPath $DefinitionPath
$checkpoint = New-VoidAgentContinuityCheckpoint `
    -WorkflowRecord $workflow `
    -RecordId $RecordId `
    -RepositoryPath $RepositoryPath `
    -AgentId $AgentId `
    -AdapterId $AdapterId `
    -OwnedPaths $OwnedPaths `
    -PreExistingPaths $PreExistingPaths `
    -Completed $Completed `
    -Pending $Pending `
    -NextAction $NextAction `
    -Evidence $Evidence `
    -Blockers $Blockers `
    -StateMachineDefinitionPath $DefinitionPath -ProfileId $ProfileId -ProfileRevision $ProfileRevision
$saveParameters = @{ Checkpoint = $checkpoint; ProfileId = $ProfileId; ProfileRevision = $ProfileRevision }
if ($OutputPath) { $saveParameters.Path = $OutputPath }
$savedPath = Save-VoidAgentContinuityCheckpoint @saveParameters
[pscustomobject]@{ path = $savedPath; checkpoint = $checkpoint } | ConvertTo-Json -Depth 30
