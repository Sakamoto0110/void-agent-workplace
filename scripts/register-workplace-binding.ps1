[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [string]$WorkplacePath,

    [string]$WorkplaceId,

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
    if ($installed) {
        # An agent registers from the package's own pin, so it never chooses what to bind.
        $package = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '../../void-package.json') | ConvertFrom-Json
        if ($package.PSObject.Properties.Name -notcontains 'workplace') {
            throw 'This package was installed without -WorkplaceId, so it pins no workplace to register.'
        }
        if (($WorkplaceId -and $WorkplaceId -cne [string]$package.workplace.id) -or
            ($WorkplaceRevision -and $WorkplaceRevision -cne [string]$package.workplace.revision)) {
            throw "This package pins workplace '$($package.workplace.id)' revision '$($package.workplace.revision)'."
        }
        $WorkplaceId = [string]$package.workplace.id
        $WorkplaceRevision = [string]$package.workplace.revision
    }
    elseif (-not $WorkplaceId -or -not $WorkplaceRevision) {
        throw 'A source checkout pins no workplace; specify -WorkplaceId and -WorkplaceRevision.'
    }
    Import-Module (Join-Path $root 'src/VoidAgent.Workplace/VoidAgent.Workplace.psm1') -Force
    if ($installed -and -not $BindingsPath) {
        Import-Module (Join-Path $root 'src/VoidAgent.Binding/VoidAgent.Binding.psm1')
        $BindingsPath = Get-VoidAgentDefaultBindingsPath -RuntimePath (Join-Path $PSScriptRoot '../runtime.json')
    }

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
