[CmdletBinding()]
param([string]$VersionPath)

$runtimeRoot = Join-Path $PSScriptRoot 'runtime'
$infrastructureRoot = if (Test-Path -LiteralPath $runtimeRoot -PathType Container) {
    $runtimeRoot
}
else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
Import-Module (Join-Path $infrastructureRoot 'src\VoidAgent.Versioning\VoidAgent.Versioning.psm1') -Force
if (-not $VersionPath) { $VersionPath = Join-Path $infrastructureRoot 'version.json' }

$version = Read-VoidAgentVersion -Path $VersionPath
[pscustomobject]@{
    productId = [string]$version.productId
    version = [string]$version.version
    publicVersion = Get-VoidAgentPublicVersion -Version ([string]$version.version)
} | ConvertTo-Json
