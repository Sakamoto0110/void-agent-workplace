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

$modulePath = Join-Path $PSScriptRoot 'VoidAgent.Binding.psm1'
$runtimePath = Join-Path $PSScriptRoot '..\runtime.json'
Import-Module $modulePath -Force

if (-not $ProfilesPath) {
    if (-not (Test-Path -LiteralPath $runtimePath -PathType Leaf)) {
        throw "Installed project-binding runtime configuration is missing at '$runtimePath'."
    }
    $runtime = Get-Content -Raw -LiteralPath $runtimePath | ConvertFrom-Json
    $ProfilesPath = [string]$runtime.profilesPath
    if (-not [IO.Path]::IsPathRooted($ProfilesPath)) {
        $ProfilesPath = [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $runtimePath) $ProfilesPath))
    }
}

$parameters = @{
    RepositoryPath = $RepositoryPath
    RemoteName = $RemoteName
    Local = $Local
    ProfileId = $ProfileId
    ProfileRevision = $ProfileRevision
    ProfilesPath = $ProfilesPath
    Force = $Force
    CompatibilityScope = $CompatibilityScope
}
if ($WhatIfPreference) {
    $parameters.WhatIf = $true
}

try {
    if (-not $BindingsPath) { $BindingsPath = Get-VoidAgentDefaultBindingsPath -RuntimePath $runtimePath }
    $parameters.BindingsPath = $BindingsPath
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
