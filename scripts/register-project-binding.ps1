[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [string]$RepositoryPath,

    [string]$RemoteName,
    [switch]$Local,

    [Parameter(Mandatory = $true)]
    [string]$ProfileId,

    [Parameter(Mandatory = $true)]
    [string]$ProfileRevision,

    [string]$BindingsPath,

    [string]$ProfilesPath,

    [switch]$Force,

    [ValidateSet('All', 'Common')][string]$CompatibilityScope = 'All'
)

$modulePath = Join-Path $PSScriptRoot '..\src\VoidAgent.Binding\VoidAgent.Binding.psm1'
Import-Module $modulePath -Force

$parameters = @{
    RepositoryPath = $RepositoryPath
    RemoteName = $RemoteName
    Local = $Local
    ProfileId = $ProfileId
    ProfileRevision = $ProfileRevision
    Force = $Force
    CompatibilityScope = $CompatibilityScope
}
if ($BindingsPath) {
    $parameters.BindingsPath = $BindingsPath
}
if ($ProfilesPath) {
    $parameters.ProfilesPath = $ProfilesPath
}
if ($WhatIfPreference) {
    $parameters.WhatIf = $true
}

try {
    Register-VoidAgentBinding @parameters | ConvertTo-Json -Depth 10
    exit 0
}
catch {
    [pscustomobject]@{
        status = 'error'
        message = $_.Exception.Message
    } | ConvertTo-Json -Depth 5
    exit 1
}
