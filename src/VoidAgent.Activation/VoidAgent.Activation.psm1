Set-StrictMode -Version Latest
$modules = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $modules 'VoidAgent.Filesystem/VoidAgent.Filesystem.psm1')
$pathComparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
$idPattern = '^[a-z0-9][a-z0-9._-]{0,79}$'

# Keep the existing Activation API while allowing Binding to load registration alone.
. (Join-Path $modules 'VoidAgent.Registration/Registration.ps1')
. (Join-Path $PSScriptRoot 'Policy.ps1')
. (Join-Path $PSScriptRoot 'Lifecycle.ps1')
. (Join-Path $PSScriptRoot 'Teardown.ps1')
. (Join-Path $PSScriptRoot 'WorkspaceTeardown.ps1')
. (Join-Path $PSScriptRoot 'Commands.ps1')
. (Join-Path $PSScriptRoot 'AdapterTransition.ps1')
. (Join-Path $PSScriptRoot 'Relocation.ps1')
. (Join-Path $PSScriptRoot 'Resolution.ps1')
. (Join-Path $PSScriptRoot 'DeploymentBinding.ps1')
Export-ModuleMember -Function New-VoidAgentDeploymentBinding, Get-VoidAgentDeploymentBinding, Assert-VawTransitionAllowed, Get-VoidAgentScopeCatalog, Resolve-VoidAgentScope, Copy-VoidAgentProjectDefinition, Get-VoidAgentProjectIdentity, Register-VoidAgentLocalActivation, Get-VoidAgentLocalActivation, Get-VoidAgentProjectActivation, Resolve-VoidAgentProjectPackageDestination, `
    Get-VoidAgentOwnerPolicy, Set-VoidAgentOwnerPolicy, Assert-VoidAgentPackagePolicy, `
    Get-VoidAgentActivationRestrictions, Assert-VoidAgentActivationAllowsWork, Invoke-VoidAgentActivationLifecycle, `
    Resolve-VoidAgentInstallationTarget, Get-VoidAgentExposureLinks, Invoke-VoidAgentPause, Invoke-VoidAgentResume, `
    Get-VoidAgentUpdateCheck, Invoke-VoidAgentWorkspaceAdapterUpdate, Invoke-VoidAgentUpdateApply, Invoke-VoidAgentRollback, `
    Get-VoidAgentRelocationPlan, Invoke-VoidAgentRelocation, Undo-VoidAgentRelocation
