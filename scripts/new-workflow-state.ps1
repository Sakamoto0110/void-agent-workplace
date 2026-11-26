[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$RecordId,
    [Parameter(Mandatory = $true)][string]$AgentId,
    [Parameter(Mandatory = $true)][string]$AdapterId,
    [string]$DefinitionPath,
    [string]$OutputPath,
    [string]$ProjectIdentity,
    [string]$ProfileId,
    [string]$ProfileRevision,
    [string]$Reason = 'Workflow record created.'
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

$record = New-VoidAgentWorkflowRecord `
    -DefinitionPath $DefinitionPath `
    -RecordId $RecordId `
    -AgentId $AgentId `
    -AdapterId $AdapterId `
    -ProjectIdentity $ProjectIdentity `
    -ProfileId $ProfileId `
    -ProfileRevision $ProfileRevision `
    -Reason $Reason
if ($OutputPath) {
    Save-VoidAgentWorkflowRecord -Record $record -Path $OutputPath -DefinitionPath $DefinitionPath -ProfileId $ProfileId -ProfileRevision $ProfileRevision | Out-Null
}
$record | ConvertTo-Json -Depth 30
