[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$RecordPath,
    [Parameter(Mandatory = $true)][string]$Event,
    [Parameter(Mandatory = $true)][string]$AgentId,
    [Parameter(Mandatory = $true)][string]$AdapterId,
    [Parameter(Mandatory = $true)][string]$Reason,
    [string]$DefinitionPath,
    [int]$ExpectedRevision = -1,
    [string]$ProfileId,
    [string]$ProfileRevision
)

$runtimeRoot = Join-Path $PSScriptRoot 'runtime'
$infrastructureRoot = if (Test-Path -LiteralPath $runtimeRoot -PathType Container) {
    $runtimeRoot
}
else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
$modulePath = Join-Path $infrastructureRoot 'src\VoidAgent.State\VoidAgent.State.psm1'
Import-Module $modulePath -Force
if (-not $DefinitionPath) {
    $DefinitionPath = Join-Path $infrastructureRoot 'capabilities\workflow-state\state-machine.json'
}

$ErrorActionPreference = 'Stop'
$record = Read-VoidAgentWorkflowRecord -Path $RecordPath -DefinitionPath $DefinitionPath
$persistedRevision = if ($ExpectedRevision -ge 0) { $ExpectedRevision } else { [int]$record.revision }
$record = Move-VoidAgentWorkflowRecord `
    -Record $record `
    -DefinitionPath $DefinitionPath `
    -Event $Event `
    -AgentId $AgentId `
    -AdapterId $AdapterId `
    -Reason $Reason `
    -ExpectedRevision $persistedRevision -ProfileId $ProfileId -ProfileRevision $ProfileRevision
Save-VoidAgentWorkflowRecord -Record $record -Path $RecordPath -DefinitionPath $DefinitionPath -ExpectedRevision $persistedRevision -ProfileId $ProfileId -ProfileRevision $ProfileRevision | Out-Null
$record | ConvertTo-Json -Depth 30
