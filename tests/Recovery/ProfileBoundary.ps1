# The two generic templates ship with VAW. Private definitions can exist on disk,
# but must be excluded and must never enter the publication set.
function Assert-VawProfileBoundary([string]$Root) {
    $tracked=Test-Path -LiteralPath (Join-Path $Root '.git')
    $actual=@()
    if ($tracked) {
        $actual=@(& git --no-optional-locks -C $Root ls-files --cached --others --exclude-standard -- profiles workplaces)
        if ($LASTEXITCODE -ne 0) { throw 'Cannot enumerate the publication set.' }
        & git --no-optional-locks -C $Root check-ignore --no-index --quiet -- 'profiles/fixture-private/child/profile.json'
        if ($LASTEXITCODE -ne 0) { throw 'Private profile files are not excluded.' }
    } else {
        foreach ($name in 'profiles','workplaces') {
            $folder=Join-Path $Root $name
            if (Test-Path -LiteralPath $folder) {
                $actual+=@(Get-ChildItem -LiteralPath $folder -Force -Recurse -File |ForEach-Object {
                    [IO.Path]::GetRelativePath($Root,$_.FullName).Replace('\','/')
                })
            }
        }
    }
    if ($actual | Where-Object { $_ -cnotmatch '^profiles/(\.gitignore|(local-project|managed-project)/(adapter-registry|composition|profile|worktree-closure)\.json)$' }) {
        throw 'Consumer content would be published with the generic runtime.'
    }
    foreach ($name in 'managed-project','local-project') {
        $file="profiles/$name/profile.json"
        if ($file -cnotin $actual) { throw 'A built-in template is absent from the release.' }
        $profile=Get-Content -LiteralPath (Join-Path $Root $file) -Raw|ConvertFrom-Json -AsHashtable
        if ($profile.id -cne $name -or @($profile.acceptedRemoteIdentities |Where-Object {$_}).Count) {
            throw 'Built-in template changed its public identity.'
        }
    }
    return $true
}
