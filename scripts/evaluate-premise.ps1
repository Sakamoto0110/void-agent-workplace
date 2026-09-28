[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$PremisePath,
    [Parameter(Mandatory = $true)][string]$RepositoryPath,
    [string]$OutputPath,
    [string]$AgentId = 'void-agent',
    [string]$AdapterId = 'platform',
    [string]$ProjectIdentity,
    [string]$ProfileId,
    [string]$ProfileRevision
)

$runtimeRoot = Join-Path $PSScriptRoot 'runtime'
$infrastructureRoot = if (Test-Path -LiteralPath $runtimeRoot -PathType Container) {
    $runtimeRoot
}
else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
Import-Module (Join-Path $infrastructureRoot 'src\VoidAgent.Premises\VoidAgent.Premises.psm1') -Force

$premise = Read-VoidAgentPremise -Path $PremisePath
$record = Test-VoidAgentPremise `
    -Premise $premise `
    -RepositoryPath $RepositoryPath `
    -AgentId $AgentId `
    -AdapterId $AdapterId `
    -ProjectIdentity $ProjectIdentity `
    -ProfileId $ProfileId `
    -ProfileRevision $ProfileRevision
if ($OutputPath) { Save-VoidAgentPremiseEvaluation -Record $record -Path $OutputPath | Out-Null }
$record | ConvertTo-Json -Depth 30
