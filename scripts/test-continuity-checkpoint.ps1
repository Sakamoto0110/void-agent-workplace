[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$CheckpointPath,
    [Parameter(Mandatory = $true)][string]$RepositoryPath,
    [string]$ProfileId,
    [string]$ProfileRevision
)

$runtimeRoot = Join-Path $PSScriptRoot 'runtime'
$infrastructureRoot = if (Test-Path -LiteralPath $runtimeRoot -PathType Container) {
    $runtimeRoot
}
else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
Import-Module (Join-Path $infrastructureRoot 'src\VoidAgent.Continuity\VoidAgent.Continuity.psm1') -Force

$checkpoint = Read-VoidAgentContinuityCheckpoint -Path $CheckpointPath
$result = Test-VoidAgentContinuityCheckpoint `
    -Checkpoint $checkpoint `
    -RepositoryPath $RepositoryPath `
    -ProfileId $ProfileId `
    -ProfileRevision $ProfileRevision
$result | ConvertTo-Json -Depth 20
if (-not $result.Compatible) { exit 1 }
