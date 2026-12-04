[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RepositoryPath,
    [string[]]$Capability,
    [string]$ProfileId,
    [string]$ProfileRevision,
    [string]$ProfilesPath,
    [string]$BindingsPath,
    [string]$RemoteName,
    [switch]$Local
)
$ErrorActionPreference = 'Stop'
try {
    $module = Join-Path $PSScriptRoot '../src/VoidAgent.ProjectActivation/VoidAgent.ProjectActivation.psm1'
    Import-Module $module
    Get-VoidAgentProjectActivationPlan @PSBoundParameters | ConvertTo-Json -Depth 18
    exit 0
} catch {
    @{status='error';message=$_.Exception.Message} | ConvertTo-Json
    exit 1
}
