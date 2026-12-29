# Discovery never executes the checkout's bootstrap, opens an installation or
# exports an archive. Use only the definition parser shipped in this runtime.
function Get-VoidAgentWorkspaceRootRecord([string]$Root) {
    $ErrorActionPreference = 'Stop'
    $rootPath = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Root))
    if (!(Test-Path -LiteralPath (Join-Path $rootPath 'workplace.json') -PathType Leaf)) {
        throw "Workplace folder '$rootPath' is itself a Git repository without a workspace declaration."
    }
    . (Join-Path $PSScriptRoot '../VoidAgent.Composition/Definition.ps1')
    Assert-CompositionGitEnvironment
    $gitPath = Join-Path $rootPath '.git'
    foreach ($item in $rootPath,$gitPath,(Join-Path $rootPath 'recipes')) {
        $directory = Get-Item -LiteralPath $item -Force
        if (!$directory.PSIsContainer -or ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Expected an ordinary workspace directory at '$item'."
        }
    }
    for ($parent = [IO.Path]::GetDirectoryName($rootPath); $parent; $parent = [IO.Path]::GetDirectoryName($parent)) {
        if ((Test-Path -LiteralPath (Join-Path $parent '.git')) -or
            ([IO.File]::GetAttributes($parent) -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'A workspace repository cannot be nested under another repository or redirected directory.'
        }
    }
    foreach ($name in 'HEAD','index','config') {
        $file = Get-Item -LiteralPath (Join-Path $gitPath $name) -Force
        if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Workspace Git metadata must be local regular files.'
        }
    }
    $gitArgs = @('--no-optional-locks','--no-lazy-fetch','--no-replace-objects','-C',$rootPath)
    $where = @(& git @gitArgs rev-parse --show-toplevel --absolute-git-dir --path-format=absolute --git-common-dir HEAD)
    if ($LASTEXITCODE -or $where.Count -ne 4 -or $where[3] -cnotmatch '^[0-9a-f]{40}$' -or
        ![IO.Path]::GetFullPath($where[0]).Equals($rootPath,$script:pathComparison) -or
        ![IO.Path]::GetFullPath($where[1]).Equals($gitPath,$script:pathComparison) -or
        ![IO.Path]::GetFullPath($where[2]).Equals($gitPath,$script:pathComparison)) {
        throw 'Expected an independent workspace Git root.'
    }
    $expected = @('.gitattributes','.gitignore','Bootstrap.ps1','README.md','composition.json','recipes/solution.json','workplace.json')
    $tree = @(& git @gitArgs ls-tree -r --full-tree $where[3])
    if ($LASTEXITCODE) { throw 'Unexpected workspace root tree.' }
    $docFolder = Get-CompositionDocumentFolder $tree
    if ($docFolder) {
        Assert-CompositionDocumentDirectory $rootPath $docFolder
        $expected += @(Get-CompositionDocumentPaths $docFolder)
        [Array]::Sort($expected, [StringComparer]::Ordinal)
    }
    $index = @(& git @gitArgs ls-files --stage -v)
    if ($LASTEXITCODE -or $index.Count -ne $tree.Count) { throw 'Unexpected workspace root index.' }
    $bytes = @{}
    for ($i = 0; $i -lt $tree.Count; $i++) {
        $name = $expected[$i]
        if ($tree[$i] -cnotmatch '^100644 blob ([0-9a-f]{40})\t(.+)\z' -or $Matches[2] -cne $name -or
            $index[$i] -cne "H 100644 $($Matches[1]) 0`t$name") {
            throw "Workspace root index or tree differs at '$name'."
        }
        $file = Get-Item -LiteralPath (Join-Path $rootPath $name) -Force
        if ($file.PSIsContainer -or $file.Length -gt 256KB -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe workspace input '$name'."
        }
        $bytes[$name] = [IO.File]::ReadAllBytes($file.FullName)
        # Match the exact bytes to the Git blob even if a clean filter or
        # cached stat information would hide an edit from git status.
        $hash = [Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA1)
        try {
            $hash.AppendData([Text.Encoding]::ASCII.GetBytes("blob $($bytes[$name].Length)`0"))
            $hash.AppendData($bytes[$name])
            if ([Convert]::ToHexString($hash.GetHashAndReset()) -ine $Matches[1]) {
                throw "Uncommitted workspace input '$name'."
            }
        } finally { $hash.Dispose() }
    }
    $utf8 = [Text.UTF8Encoding]::new($false,$true)
    if ($utf8.GetString($bytes['.gitignore']) -cne (Get-CompositionIgnoreText $docFolder) -or
        $utf8.GetString($bytes['.gitattributes']).Trim() -cne '* -text') {
        throw 'The root repository does not protect private state and independent checkouts.'
    }
    $manifest = Read-CompositionJson ($utf8.GetString($bytes['composition.json']))
    $workplace = Read-CompositionJson ($utf8.GetString($bytes['workplace.json']))
    if ($docFolder) {
        if ($docFolder -in $manifest.sources.folder) { throw 'A member cannot own the workspace document directory.' }
        foreach ($name in (Get-CompositionDocumentPaths $docFolder)) {
            Assert-CompositionPublicText ($utf8.GetString($bytes[$name]))
        }
        Assert-CompositionTracking ($utf8.GetString($bytes["$docFolder/tracking.json"])) $docFolder $workplace.id
    }
    $recipe = Read-CompositionJson ($utf8.GetString($bytes['recipes/solution.json']))
    $null = Get-CompositionOrder $workplace $manifest
    Assert-CompositionRecipe $recipe $manifest
    if ($manifest.schemaVersion -ne 2 -or
        $manifest.workplaceSha256 -cne (Get-CompositionDigest $bytes['workplace.json']) -or
        $manifest.recipeSha256 -cne (Get-CompositionDigest $bytes['recipes/solution.json'])) {
        throw 'Workspace layout, membership or recipe digest mismatch.'
    }
    return $manifest
}

function Assert-VoidAgentWorkspaceRoot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)
    $null = Get-VoidAgentWorkspaceRootRecord $Root
}
