[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$RepositoryPath,

    [string]$BindingsPath,

    [string]$ProfilesPath,

    [ValidateSet('All', 'Common', 'Routes')][string]$CompatibilityScope = 'All',
    [string[]]$RouteId = @()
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
    ProfilesPath = $ProfilesPath
    CompatibilityScope = $CompatibilityScope
    RouteId = $RouteId
}
try {
    if (-not $BindingsPath) { $BindingsPath = Get-VoidAgentDefaultBindingsPath -RuntimePath $runtimePath }
    $parameters.BindingsPath = $BindingsPath
    $result = Resolve-VoidAgentBinding @parameters
    $result | ConvertTo-Json -Depth 20

    switch ($result.status) {
        'bound' { exit 0 }
        'bound_scoped' { exit 0 }
        'remote_required' { exit 3 }
        'binding_required' { exit 4 }
        'binding_ambiguous' { exit 5 }
        'profile_revision_mismatch' { exit 6 }
        'profile_remote_mismatch' { exit 7 }
        'profile_incompatible' { exit 8 }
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
