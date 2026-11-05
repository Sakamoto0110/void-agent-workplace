[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [string]$WorkplacePath,

    [Parameter(Mandatory = $true)]
    [string]$WorkplaceId,

    [Parameter(Mandatory = $true)]
    [string]$WorkplaceRevision,

    [string]$BindingsPath,

    [string]$ProfilesPath,

    [string]$WorkplacesPath,

    [string[]]$PackageRoot = @(),

    [switch]$Force,

    [ValidateSet('All', 'Common')][string]$CompatibilityScope = 'All'
)

$ErrorActionPreference = 'Stop'
try {
    $runtimeRoot = Join-Path $PSScriptRoot 'runtime'
    $installed = Test-Path -LiteralPath $runtimeRoot -PathType Container
    $root = if ($installed) { $runtimeRoot } else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
    if ($installed -and ($ProfilesPath -or $WorkplacesPath)) {
        throw 'Installed registration uses its pinned definitions; -ProfilesPath and -WorkplacesPath are source-only.'
    }
    Import-Module (Join-Path $root 'src/VoidAgent.Workplace/VoidAgent.Workplace.psm1') -Force

    $parameters = @{
        WorkplacePath = $WorkplacePath
        WorkplaceId = $WorkplaceId
        WorkplaceRevision = $WorkplaceRevision
        PackageRoot = $PackageRoot
        Force = $Force
        CompatibilityScope = $CompatibilityScope
    }
    if ($BindingsPath) { $parameters.BindingsPath = $BindingsPath }
    if ($ProfilesPath) { $parameters.ProfilesPath = $ProfilesPath }
    if ($WorkplacesPath) { $parameters.WorkplacesPath = $WorkplacesPath }
    if ($WhatIfPreference) { $parameters.WhatIf = $true }

    $result = Register-VoidAgentWorkplaceBinding @parameters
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
