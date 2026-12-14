[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [string]$RepositoryPath,

    [Parameter(Mandatory = $true)]
    [ValidateSet('codex', 'claude')]
    [string]$Adapter,

    [Parameter(Mandatory = $true)]
    [string]$DestinationRoot,

    [string]$BindingsPath,

    [string]$ProfilesPath,

    [string]$WorkplaceId,

    [string]$WorkplacesPath,

    [switch]$Replace
)

$bindingModulePath = Join-Path $PSScriptRoot '..\src\VoidAgent.Binding\VoidAgent.Binding.psm1'
$adapterModulePath = Join-Path $PSScriptRoot '..\src\VoidAgent.Adapters\VoidAgent.Adapters.psm1'
Import-Module $bindingModulePath -Force
Import-Module $adapterModulePath -Force

$resolveParameters = @{ RepositoryPath = $RepositoryPath }
if ($ProfilesPath) {
    $resolveParameters.ProfilesPath = $ProfilesPath
}

try {
    if (-not $BindingsPath) { $BindingsPath = Get-VoidAgentDefaultBindingsPath }
    $BindingsPath = [IO.Path]::GetFullPath($BindingsPath)
    $resolveParameters.BindingsPath = $BindingsPath
    $binding = Resolve-VoidAgentBinding @resolveParameters
    if ($binding.status -cne 'bound') {
        throw "Project binding must resolve as 'bound'; actual status is '$($binding.status)'."
    }
    $runtime = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    Import-Module (Join-Path $runtime 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
    Assert-VoidAgentActivationAllowsWork -Path $binding.repositoryRoot -RuntimeRoot $runtime

    $composition = Get-Content -LiteralPath $binding.compositionPath -Raw | ConvertFrom-Json
    Assert-VoidAgentPackagePolicy -Path $binding.repositoryRoot -RuntimeRoot $runtime -Agents $Adapter -Capabilities $composition.capabilities.id -Replace:$Replace

    $installParameters = @{
        ProfilePath = [string]$binding.profilePath
        Adapter = $Adapter
        DestinationRoot = $DestinationRoot
        BindingsPath = $BindingsPath
    }
    if ($WorkplaceId) {
        $installParameters.WorkplaceId = $WorkplaceId
    }
    if ($WorkplacesPath) {
        $installParameters.WorkplacesPath = $WorkplacesPath
    }
    if ($Replace) {
        $installParameters.Replace = $true
    }
    if ($WhatIfPreference) {
        $installParameters.WhatIf = $true
    }

    Install-VoidAgentProfileAdapter @installParameters | ConvertTo-Json -Depth 10
    exit 0
}
catch {
    [pscustomobject]@{
        status = 'error'
        message = $_.Exception.Message
    } | ConvertTo-Json -Depth 5
    exit 1
}
