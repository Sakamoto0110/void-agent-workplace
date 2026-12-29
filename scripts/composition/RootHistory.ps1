#Requires -Version 7.5
# Read trees directly. A clean checkout or an ignore file cannot attest its ancestry.
function Invoke-RootGit {
    param([string]$Directory,[string[]]$Arguments)
    $result = @(& git --no-optional-locks --no-replace-objects --no-lazy-fetch -c core.fsmonitor=false -C $Directory @Arguments)
    if ($LASTEXITCODE) { throw "Git $($Arguments[0]) failed in '$Directory' (exit $LASTEXITCODE)." }
    $result
}

function Get-RootDigest([byte[]]$Bytes) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Get-RootObjectDigest($Value) {
    Get-RootDigest ([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Value -Depth 30 -Compress)))
}

function Get-RootRefs([string]$Directory, [switch]$IncludeRemoteTracking) {
    $refs = @(Invoke-RootGit $Directory @('for-each-ref','--format=%(objectname) %(refname)'))
    $pattern = if ($IncludeRemoteTracking) { '^[0-9a-f]{40} refs/(heads|tags|remotes)/' } else { '^[0-9a-f]{40} refs/(heads|tags)/' }
    foreach ($ref in $refs) {
        if ($ref -cnotmatch $pattern -or
            (Invoke-RootGit $Directory @('cat-file','-t',"$($ref.Split(' ')[0])^{}")) -cne 'commit') {
            throw "Unreviewed reference in '$Directory'."
        }
    }
    $refs
}

function Assert-RootGitContext {
    for ($i=0; $i -lt [int]$env:GIT_CONFIG_COUNT; $i++) {
        if ([Environment]::GetEnvironmentVariable("GIT_CONFIG_KEY_$i") -notmatch '^(credential|http)\.') {
            throw 'Conflicting injected Git configuration.'
        }
    }
    foreach ($key in 'GIT_DIR','GIT_WORK_TREE','GIT_COMMON_DIR','GIT_INDEX_FILE','GIT_OBJECT_DIRECTORY',
        'GIT_ALTERNATE_OBJECT_DIRECTORIES','GIT_CONFIG_PARAMETERS','GIT_TEMPLATE_DIR',
        'GIT_SHALLOW_FILE','GIT_NAMESPACE','GIT_REPLACE_REF_BASE') {
        if ([Environment]::GetEnvironmentVariable($key)) { throw "Conflicting Git context ($key)." }
    }
}

function Get-RootHistory {
    [CmdletBinding()]
    param([string]$Directory, [switch]$Source, [switch]$Audit)
    Assert-RootGitContext
    $git = Join-Path $Directory '.git'
    $lease = [VoidAgent.CompositionLease]::Open($git,$true,0)
    if (!$lease) { throw 'The composition must have its own Git directory.' }
    try {
        $top = Invoke-RootGit $Directory @('rev-parse','--show-toplevel')
        $actual = Invoke-RootGit $Directory @('rev-parse','--absolute-git-dir')
        if ([IO.Path]::GetFullPath($top) -ine $Directory -or [IO.Path]::GetFullPath($actual) -ine $git -or
            (Invoke-RootGit $Directory @('rev-parse','--is-shallow-repository')) -ne 'false') {
            throw 'Expected an independent full Git repository.'
        }
        foreach ($entry in 'objects/info/alternates','info/grafts','worktrees','commondir','MERGE_HEAD',
            'rebase-apply','rebase-merge','CHERRY_PICK_HEAD','REVERT_HEAD','sequencer','index.lock','BISECT_START') {
            if (Test-Path -LiteralPath (Join-Path $git $entry)) { throw "Unresolved or shared Git state: $entry." }
        }
        $keys = @(Invoke-RootGit $Directory @('config','--local','--list','--name-only'))
        if ($keys -match '^(?:extensions\.partialclone|remote\..*\.promisor|core\.worktree|include.*\.path)$') {
            throw 'Unreviewed repository configuration.'
        }
        $branch = Invoke-RootGit $Directory @('symbolic-ref','HEAD')
        $tip = Invoke-RootGit $Directory @('rev-parse','HEAD')
        if ($branch -cne 'refs/heads/main') { throw 'Review the composition branch before migration.' }
        # Audit all remote-tracking history of a clone. The offline migration
        # and its bundle comparison still require local branches and tags.
        $refs = @(Get-RootRefs $Directory -IncludeRemoteTracking:($Audit -and !$Source))
        $null = Invoke-RootGit $Directory @('fsck','--full','--no-dangling','--no-progress')
        $names = @('.gitattributes','README.md','composition.json','recipes/solution.json','workplace.json')
        $allowed = @($names + @('.gitignore','Bootstrap.ps1'))
        $scanned = @{}
        $revisions = @(Invoke-RootGit $Directory @('rev-list','--all'))
        foreach ($rev in $revisions) {
            if ($rev -cnotmatch '^[0-9a-f]{40}$') { throw 'Invalid commit identity.' }
            $tree = @(Invoke-RootGit $Directory @('ls-tree','-r','--full-tree',$rev))
            $docFolder = $null
            if ($Source -or ($tree.Count -eq 5 -and $rev -cne $tip)) { $expected = $names }
            else {
                $docFolder = Get-CompositionDocumentFolder $tree
                $expected = $allowed + @(Get-CompositionDocumentPaths $docFolder)
            }
            if ($tree.Count -ne $expected.Count) { throw "Unexpected file count at $rev." }
            $seen = @{}
            foreach ($line in $tree) {
                if ($line -cnotmatch '^100644 blob ([0-9a-f]{40})\t(.+)$' -or $Matches[2] -cnotin $expected) {
                    throw "Unexpected path or mode at $rev."
                }
                $oid = $Matches[1]
                $path = $Matches[2]
                $seen.Add($path,$oid)
                $key = "$docFolder/$path/$oid"
                if ($scanned.ContainsKey($key)) { continue }
                $size = [int64](Invoke-RootGit $Directory @('cat-file','-s',$oid))
                if ($size -gt 256KB) { throw "Oversized portable file '$path'." }
                if ($path -ceq 'Bootstrap.ps1') {
                    if (!(Test-CompositionLegacyBootstrap $oid $docFolder) -and
                        $oid -cne (Get-RootBlobId (Get-CompositionBootstrapBytes))) {
                        throw 'Bootstrap is not the approved generator output.'
                    }
                } elseif ($path -ceq '.gitignore') {
                    if ($oid -cne (Get-RootBlobId ([Text.Encoding]::UTF8.GetBytes((Get-CompositionIgnoreText $docFolder))))) {
                        throw 'Unexpected root ignore policy.'
                    }
                } else {
                    Assert-CompositionPublicText (@(Invoke-RootGit $Directory @('cat-file','blob',$oid)) -join "`n")
                }
                $scanned[$key]=$true
            }
            Assert-CompositionPublicText (@(Invoke-RootGit $Directory @('show','-s','--format=%B',$rev)) -join "`n")
        }
        # Reject forced staging, including masked index flags. Validate the exported archive separately.
        $tracked = @(Invoke-RootGit $Directory @('ls-files','-v','--stage'))
        $tipTree = @(Invoke-RootGit $Directory @('ls-tree','-r','--full-tree',$tip))
        $exact = if ($Source) { $names } else { $allowed + @(Get-CompositionDocumentPaths (Get-CompositionDocumentFolder $tipTree)) }
        if ($tracked.Count -ne $exact.Count) { throw 'Unexpected root index size.' }
        foreach ($row in $tracked) {
            if ($row -cnotmatch '^H 100644 [a-f0-9]{40} 0\t(.+)$' -or $Matches[1] -cnotin $exact) {
                throw 'Unexpected index entry or masked file.'
            }
        }
        $null = Invoke-RootGit $Directory @('diff-index','--cached','--quiet',$tip,'--')
        $statusArgs = @('status','--porcelain=v1','--untracked-files=all')
        if ($Source) { $statusArgs += '--ignored' }
        if (@(Invoke-RootGit $Directory $statusArgs).Count) { throw 'Composition has outstanding edits.' }
        $definition = Read-CompositionDefinition $Directory $tip
        if (($Source -and $definition.Definition.schemaVersion -ne 1) -or
            (!$Source -and $definition.Definition.schemaVersion -ne 2)) { throw 'Unexpected layout version.' }
        if (!$Source) {
            foreach ($exclude in @('.governance/state/example','.local/example','SDKs/example','Worktrees/example',
                    '.codex-attachments/example','Integration/example','recipes/unapproved.json','Docs/unapproved.md',
                    'docs/unapproved.json') + @($definition.Definition.sources.folder)) {
                $null = Invoke-RootGit $Directory @('check-ignore','--no-index','-q','--',$exclude)
            }
        }
        [pscustomobject]@{ Head=$tip; Branch=$branch; Refs=$refs; Commits=$revisions; GitId=$lease.Id
            Index=(Get-RootObjectDigest $tracked); Definition=$definition }
    } finally { $lease.Dispose() }
}

function Get-RootBlobId([byte[]]$Bytes) {
    # Git object identity for interoperability with an SHA-1 repository.
    $header = [Text.Encoding]::ASCII.GetBytes("blob $($Bytes.Length)`0")
    [Convert]::ToHexString([Security.Cryptography.SHA1]::HashData([byte[]]($header + $Bytes))).ToLowerInvariant()
}
