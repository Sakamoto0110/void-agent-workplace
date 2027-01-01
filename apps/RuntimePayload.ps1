# Read the committed file list. Ignored profiles, local examples and installation
# records can coexist with source files in the checkout used by the operator.
function Get-VawRuntimeInputs {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)
    $ErrorActionPreference = 'Stop'
    $paths = @('src','adapters','capabilities','contracts','docs','examples','schemas','scripts',
        'Activate.ps1','AGENTS.md','README.md','version.json','vaw.ps1',
        'operations/installation.ps1','operations/maintenance.ps1')
    foreach ($template in 'local-project','managed-project') {
        foreach ($file in 'profile.json','composition.json','adapter-registry.json') {
            $paths += "profiles/$template/$file"
        }
    }
    $tree = & git --no-optional-locks -C $Root -c core.quotePath=false ls-tree -r HEAD -- @paths
    if ($LASTEXITCODE -or !$tree) { throw 'Cannot identify runtime inputs in the VAW source checkout.' }
    & git --no-optional-locks -C $Root diff --quiet --no-ext-diff HEAD -- @paths
    if ($LASTEXITCODE) { throw 'Commit or restore runtime source changes before packaging.' }
    foreach ($line in $tree) {
        if ($line -cnotmatch '^100(?:644|755) blob [a-f0-9]+\t([a-zA-Z0-9_./ -]+)$') {
            throw 'Unexpected runtime path, link or object type.'
        }
        $relative = $Matches[1]
        # The relocation inventory and its historical search roster are source-only.
        if ($relative -in 'docs/workspace-relocation-plan.md','docs/search-scope.json') { continue }
        if ($relative -match '(^|/)(\.local|\.governance|\.git|databases|registry|installations|recovery|__pycache__)(/|$)' -or
            ($relative -match '/worktrees/' -and $relative -notmatch '^contracts/worktrees/') -or
            $relative -notmatch '\.(ps1|psm1|md|json|py|yaml|txt)$') {
            throw "Review unexpected runtime input '$relative' before packaging."
        }
        $relative
    }
}
