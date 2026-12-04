[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$WorkplacePath,

    [string]$BindingsPath,

    [string]$ProfilesPath,

    [string]$WorkplacesPath,

    [string[]]$PackageRoot = @(),

    [ValidateSet('All', 'Common')][string]$CompatibilityScope = 'All'
)

$ErrorActionPreference = 'Stop'
try {
    $runtimeRoot = Join-Path $PSScriptRoot 'runtime'
    $installed = Test-Path -LiteralPath $runtimeRoot -PathType Container
    $root = if ($installed) { $runtimeRoot } else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
    if ($installed -and ($ProfilesPath -or $WorkplacesPath)) {
        throw 'Installed resolution uses its pinned definitions; -ProfilesPath and -WorkplacesPath are source-only.'
    }
    Import-Module (Join-Path $root 'src/VoidAgent.Workplace/VoidAgent.Workplace.psm1') -Force
    if ($installed -and -not $BindingsPath) {
        Import-Module (Join-Path $root 'src/VoidAgent.Binding/VoidAgent.Binding.psm1')
        $BindingsPath = Get-VoidAgentDefaultBindingsPath -RuntimePath (Join-Path $PSScriptRoot '../runtime.json')
    }

    $parameters = @{
        WorkplacePath = $WorkplacePath
        PackageRoot = $PackageRoot
        CompatibilityScope = $CompatibilityScope
    }
    if ($BindingsPath) { $parameters.BindingsPath = $BindingsPath }
    if ($ProfilesPath) { $parameters.ProfilesPath = $ProfilesPath }
    if ($WorkplacesPath) { $parameters.WorkplacesPath = $WorkplacesPath }

    $result = Resolve-VoidAgentWorkplaceBinding @parameters
    $result | ConvertTo-Json -Depth 10

    switch ($result.status) {
        'workplace_bound' { exit 0 }
        'workplace_bound_scoped' { exit 0 }
        'workplace_binding_required' { exit 4 }
        'workplace_binding_ambiguous' { exit 5 }
        'workplace_revision_mismatch' { exit 6 }
        'workplace_misaligned' { exit 9 }
        default { exit 1 }
    }
}
catch {
    [pscustomobject]@{
        status = 'error'
        message = $_.Exception.Message
    } | ConvertTo-Json -Depth 5
    exit 1
}
