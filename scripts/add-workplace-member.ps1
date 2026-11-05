[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [string]$WorkplacePath,

    [Parameter(Mandatory = $true)]
    [string]$WorkplaceId,

    [Parameter(Mandatory = $true)]
    [string]$ExpectedWorkplaceRevision,

    [Parameter(Mandatory = $true)]
    [string]$ProfileId,

    [Parameter(Mandatory = $true)]
    [string]$RemoteName,

    [string]$BindingsPath,

    [string]$ProfilesPath,

    [string]$WorkplacesPath,

    [ValidateSet('All', 'Common')][string]$CompatibilityScope = 'All'
)

$ErrorActionPreference = 'Stop'
try {
    Import-Module (Join-Path $PSScriptRoot '../src/VoidAgent.Workplace/VoidAgent.Workplace.psm1') -Force

    $parameters = @{
        WorkplacePath = $WorkplacePath
        WorkplaceId = $WorkplaceId
        ExpectedWorkplaceRevision = $ExpectedWorkplaceRevision
        ProfileId = $ProfileId
        RemoteName = $RemoteName
        CompatibilityScope = $CompatibilityScope
    }
    if ($BindingsPath) { $parameters.BindingsPath = $BindingsPath }
    if ($ProfilesPath) { $parameters.ProfilesPath = $ProfilesPath }
    if ($WorkplacesPath) { $parameters.WorkplacesPath = $WorkplacesPath }
    if ($WhatIfPreference) { $parameters.WhatIf = $true }

    $result = Add-VoidAgentWorkplaceMember @parameters
    $result | ConvertTo-Json -Depth 10
    if ($result.status -ceq 'workplace_misaligned') { exit 9 }
    exit 0
}
catch {
    [pscustomobject]@{
        status = 'error'
        message = $_.Exception.Message
    } | ConvertTo-Json -Depth 5
    exit 1
}
