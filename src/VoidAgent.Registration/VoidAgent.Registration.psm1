Set-StrictMode -Version Latest
$modules = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $modules 'VoidAgent.Filesystem/VoidAgent.Filesystem.psm1')
$pathComparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
$idPattern = '^[a-z0-9][a-z0-9._-]{0,79}$'

. (Join-Path $PSScriptRoot 'Registration.ps1')
Export-ModuleMember -Function Get-VoidAgentProjectActivation, Register-VoidAgentLocalActivation
