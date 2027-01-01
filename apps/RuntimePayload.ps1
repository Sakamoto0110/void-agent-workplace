# Read the committed file list. Ignored profiles, local examples and installation
# records can coexist with source files in the checkout used by the operator.
function Get-VawRuntimeInputs {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root,
          [ValidatePattern('^(HEAD|[a-f0-9]{40})$')][string]$Revision = 'HEAD')
    $ErrorActionPreference = 'Stop'
    $paths = @('src','adapters','capabilities','contracts','docs','examples','schemas','scripts',
        'Activate.ps1','AGENTS.md','README.md','version.json','vaw.ps1',
        'operations/installation.ps1','operations/maintenance.ps1')
    foreach ($template in 'local-project','managed-project') {
        foreach ($file in 'profile.json','composition.json','adapter-registry.json') {
            $paths += "profiles/$template/$file"
        }
    }
    $tree = & git --no-optional-locks -C $Root -c core.quotePath=false ls-tree -r $Revision -- @paths
    if ($LASTEXITCODE -or !$tree) { throw 'Cannot identify runtime inputs in the VAW source checkout.' }
    & git --no-optional-locks -C $Root diff --quiet --no-ext-diff $Revision -- @paths
    if ($LASTEXITCODE) { throw 'Commit or restore runtime source changes before packaging.' }
    # Historical planning records name local installations. Keep them and the
    # original index of reviewed sources in the repository, outside the bundle.
    $sourceOnly = @('docs/workspace-relocation-plan.md','docs/workspace-write-boundary-plan.md',
        'docs/deployment-1-plan.md','docs/deployment-1-qualification.md','docs/installation-commands-plan.md',
        'docs/upgrade-0.8.md','docs/search-scope.json')
    foreach ($line in $tree) {
        if ($line -cnotmatch '^100(?:644|755) blob [a-f0-9]+\t([a-zA-Z0-9_./ -]+)$') {
            throw 'Unexpected runtime path, link or object type.'
        }
        $relative = $Matches[1]
        if ($relative -in $sourceOnly) { continue }
        if ($relative -match '(^|/)(\.local|\.governance|\.git|databases|registry|installations|recovery|__pycache__)(/|$)' -or
            ($relative -match '/worktrees/' -and $relative -notmatch '^contracts/worktrees/') -or
            $relative -notmatch '\.(ps1|psm1|md|json|py|yaml|txt)$') {
            throw "Review unexpected runtime input '$relative' before packaging."
        }
        $relative
    }
}

function Export-VawRuntimeInputs {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root,
          [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string]$Revision,
          [Parameter(Mandatory)][string]$Destination)
    $ErrorActionPreference = 'Stop'
    $paths = @(Get-VawRuntimeInputs -Root $Root -Revision $Revision)
    if (!$paths.Count -or (Test-Path -LiteralPath $Destination)) { throw 'Expected runtime inputs and a new destination.' }
    # Materialize only the selected commit. Local edits during a long publish
    # cannot replace the reviewed bytes between enumeration and copying.
    $temporary = [IO.Path]::GetTempFileName()
    try {
        & git -C $Root archive --format=zip --output=$temporary $Revision -- @paths
        if ($LASTEXITCODE) { throw 'Cannot export the selected runtime revision.' }
        $archive = [IO.Compression.ZipFile]::OpenRead($temporary)
        try {
            $files = @($archive.Entries | Where-Object Name | ForEach-Object FullName)
            if (Compare-Object $paths $files -CaseSensitive) { throw 'Unexpected runtime archive membership.' }
            [IO.Compression.ZipFileExtensions]::ExtractToDirectory($archive,$Destination)
        } finally { $archive.Dispose() }
    } finally { [IO.File]::Delete($temporary) }
}
