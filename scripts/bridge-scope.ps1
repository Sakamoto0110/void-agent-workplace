# Internal read-only entry point for BridgeStore. Only a verified package owner
# may pair a repository. No invitation, message or client identity crosses here.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ScopeId, [Parameter(Mandatory)][string]$ScopeRoot,
      [Parameter(Mandatory)][string]$ProjectRoot)
$ErrorActionPreference='Stop'
try {
    $runtime = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $runtime 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
    $target = Resolve-VoidAgentScope -InfrastructureRoot $runtime -Path $ProjectRoot
    $expected = if ($target.ownerId) { $target.ownerRoot } else { $target.root }
    $owner = if ($target.ownerId) { $target.ownerId } else { $target.id }
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    if ($target.type -cne 'project' -or $owner -cne $ScopeId -or
        !$expected.Equals($ScopeRoot,$comparison) -or $target.setup -cnotin 'completed','workspace') {
        throw 'No verified project in this scope.'
    }
    if ($target.inspectionOnly -or $target.paused -or !$target.skillsEnabled -or
        @($target.rules | Where-Object { $_ -in 'blockCodex','blockClaude','readOnly','deny/bridge' }).Count) {
        throw 'Bridge access is restricted by the owner or lifecycle.'
    }
    'allowed'
} catch { 'denied'; exit 1 }
