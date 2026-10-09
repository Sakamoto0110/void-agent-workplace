[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$RepositoryPath,

    [string]$BindingsPath,

    [string]$ProfilesPath,

    [ValidateSet('All', 'Common', 'Routes')][string]$CompatibilityScope = 'All',
    [string[]]$RouteId = @()
)

$modulePath = Join-Path $PSScriptRoot '..\src\VoidAgent.Binding\VoidAgent.Binding.psm1'
Import-Module $modulePath -Force

$parameters = @{ RepositoryPath = $RepositoryPath; CompatibilityScope = $CompatibilityScope; RouteId = $RouteId }
if ($BindingsPath) {
    $parameters.BindingsPath = $BindingsPath
}
if ($ProfilesPath) {
    $parameters.ProfilesPath = $ProfilesPath
}

try {
    $result = Resolve-VoidAgentBinding @parameters
    $result | ConvertTo-Json -Depth 10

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
