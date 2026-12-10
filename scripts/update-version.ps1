[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('major', 'minor', 'patch', 'revision')]
    [string]$Component,
    [Parameter(Mandatory = $true)]
    [string]$VersionPath,
    [Parameter(Mandatory = $true)]
    [string]$ExpectedVersion
)

$runtimeRoot = Join-Path $PSScriptRoot 'runtime'
$infrastructureRoot = if (Test-Path -LiteralPath $runtimeRoot -PathType Container) {
    $runtimeRoot
}
else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
Import-Module (Join-Path $infrastructureRoot 'src\VoidAgent.Versioning\VoidAgent.Versioning.psm1') -Force
if (!$WhatIfPreference) {
    Import-Module (Join-Path $infrastructureRoot 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
    Assert-VoidAgentActivationAllowsWork -Path $VersionPath -RuntimeRoot $infrastructureRoot
}
$parameters = @{ Path = $VersionPath; Component = $Component; ExpectedVersion = $ExpectedVersion }
if ($WhatIfPreference) { $parameters.WhatIf = $true }
Update-VoidAgentVersion @parameters | ConvertTo-Json
