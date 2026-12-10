[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$CampaignPath,
    [Parameter(Mandatory = $true)][string]$RepositoryPath,
    [ValidateSet('pre-commit', 'post-commit')][string]$Phase = 'pre-commit',
    [switch]$Execute,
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
Import-Module (Join-Path $infrastructureRoot 'src\VoidAgent.Campaigns\VoidAgent.Campaigns.psm1') -Force
if ($Execute -or $OutputPath) {
    Import-Module (Join-Path $infrastructureRoot 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
    Assert-VoidAgentActivationAllowsWork -Path $RepositoryPath -RuntimeRoot $infrastructureRoot
}

$record = Invoke-VoidAgentCampaign `
    -CampaignPath $CampaignPath `
    -RepositoryPath $RepositoryPath `
    -Phase $Phase `
    -Execute:$Execute `
    -AgentId $AgentId `
    -AdapterId $AdapterId `
    -ProjectIdentity $ProjectIdentity `
    -ProfileId $ProfileId `
    -ProfileRevision $ProfileRevision
if ($OutputPath) { Save-VoidAgentCampaignRecord -Record $record -Path $OutputPath | Out-Null }
$record | ConvertTo-Json -Depth 30
