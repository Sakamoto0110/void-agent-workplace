# vaw.bridge.scope-set/1
# Internal read-only entry point for BridgeStore. Only a verified package owner
# may pair a repository. No invitation, message or client identity crosses here.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ScopeId, [Parameter(Mandatory)][string]$ScopeRoot,
      [Parameter(Mandatory)][string]$ProjectRoot, [string]$ProjectRootsJson)
$ErrorActionPreference='Stop'
try {
    $runtime = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $runtime 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $projects = @($ProjectRoot)
    if ($PSBoundParameters.ContainsKey('ProjectRootsJson')) {
        $projects = ConvertFrom-Json -InputObject $ProjectRootsJson -NoEnumerate
        if ($projects -isnot [array] -or $projects.Count -lt 2 -or $projects[0] -cne $ProjectRoot) {
            throw 'Malformed project list.'
        }
        # Resolve one current workspace snapshot. Every selected member must
        # match its own resolved row and the same owner. Never cache a grant.
        $catalog = @(Get-VoidAgentScopeCatalog -InfrastructureRoot $runtime -Path $ScopeRoot)
    }
    foreach ($project in $projects) {
        if ($projects.Count -gt 1) {
            if ($project -isnot [string] -or ![IO.Path]::IsPathFullyQualified($project)) { throw 'Invalid path.' }
            $rows = @($catalog | Where-Object { $_.root -and $_.root.Equals($project,$comparison) })
            if ($rows.Count -ne 1 -or !$rows[0].ownerId) { throw 'No unique workspace member.' }
            $target = $rows[0]
        } else {
            $target = Resolve-VoidAgentScope -InfrastructureRoot $runtime -Path $project
        }
        $expected = if ($target.ownerId) { $target.ownerRoot } else { $target.root }
        $owner = if ($target.ownerId) { $target.ownerId } else { $target.id }
        if ($target.status -cne 'resolved' -or $target.type -cne 'project' -or $owner -cne $ScopeId -or
            !$expected.Equals($ScopeRoot,$comparison) -or $target.setup -cnotin 'completed','workspace') {
            throw 'No verified project in this scope.'
        }
        if ($target.inspectionOnly -or $target.paused -or !$target.skillsEnabled -or
            @($target.rules | Where-Object { $_ -in 'blockCodex','blockClaude','readOnly','deny/bridge' }).Count) {
            throw 'Bridge access is restricted by the owner or lifecycle.'
        }
    }
    if ($projects.Count -gt 1) { "allowed/$($projects.Count)" } else { 'allowed' }
} catch { 'denied'; exit 1 }
