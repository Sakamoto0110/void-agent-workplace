#Requires -Version 7.3
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../src/VoidAgent.Changelog/History.ps1')

function Assert([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
}
function Invoke-FixtureGit([string[]]$Arguments) {
    $result = & git -C $repo -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false -c tag.gpgsign=false -c core.hooksPath=disabled @Arguments
    if ($LASTEXITCODE) { throw "Fixture Git failed: $($Arguments[0])" }
    $result
}
function Assert-Rejected([hashtable]$Inputs) {
    try { $null = Get-VawChangelogHistory @Inputs } catch { return }
    throw 'An unsafe or unresolved range was accepted.'
}

if ($env:GIT_DIR -or $env:GIT_WORK_TREE -or $env:GIT_INDEX_FILE -or $env:GIT_OBJECT_DIRECTORY -or $env:GIT_COMMON_DIR) {
    throw 'Run the Git fixture outside an overridden Git environment.'
}
$temp = [IO.Directory]::CreateTempSubdirectory('vaw-changelog-')
$repo = [IO.Directory]::CreateDirectory((Join-Path $temp.FullName 'sample project')).FullName
try {
    Invoke-FixtureGit @('init','-q','-b','main','--template=')
    Assert-Rejected @{ Repository = $repo }
    [IO.File]::WriteAllText((Join-Path $repo 'start.txt'), 'Initial')
    Invoke-FixtureGit @('add','--','start.txt')
    Invoke-FixtureGit @('commit','-qm','Initial')
    $initial = Invoke-FixtureGit @('rev-parse','HEAD')
    Invoke-FixtureGit @('tag','-a','v1','-m','Base')
    $single = Get-VawChangelogHistory -Repository $repo -To v1
    Assert ($null -eq $single.base -and $single.head -ceq $initial -and $single.commits -is [array] -and
        $single.commits.Count -eq 1 -and $single.commits[0].paths -is [array] -and
        $single.commits[0].paths[0] -ceq 'start.txt') 'Initial tag or singleton arrays failed.'
    $empty = Get-VawChangelogHistory -Repository $repo -From v1
    Assert ($empty.base -ceq $initial -and $empty.commits -is [array] -and !$empty.commits.Count) 'Empty range failed.'

    $name = 'Mapa de São Paulo.txt'
    [IO.File]::WriteAllText((Join-Path $repo $name), 'Map')
    Invoke-FixtureGit @('add','--',$name)
    Invoke-FixtureGit @('commit','-qm','Área offline','-m','Private fixture body')
    $added = Invoke-FixtureGit @('rev-parse','HEAD')
    Invoke-FixtureGit @('commit','--allow-empty','-qm','Checkpoint')
    Invoke-FixtureGit @('revert','--no-edit',$added) | Out-Null
    $reverted = Invoke-FixtureGit @('rev-parse','HEAD')
    [IO.File]::WriteAllText((Join-Path $repo 'start.txt'), 'Uncommitted fixture')
    $history = Get-VawChangelogHistory -Repository $repo -From v1
    $a,$b,$c = $history.commits
    Assert ($history.base -ceq $initial -and $history.head -ceq $reverted -and $history.commits.Count -eq 3 -and
        $a.hash -ceq $added -and $a.subject -ceq 'Área offline' -and $a.paths[0] -ceq $name -and
        $null -eq $a.revertHint -and $b.subject -ceq 'Checkpoint' -and !$b.paths.Count -and
        $c.hash -ceq $reverted -and $c.revertHint -ceq $added -and $c.paths[0] -ceq $name) 'History or revert hint differs.'
    Assert (($history | ConvertTo-Json -Depth 6) -notmatch 'Private fixture body|Uncommitted fixture|vaw-changelog-') 'Unexpected private metadata.'
    Assert ((Invoke-FixtureGit @('status','--porcelain')) -ceq ' M start.txt') 'A read changed the checkout.'
    Assert-Rejected @{ Repository = $repo; From = $reverted; To = $initial }
    Assert-Rejected @{ Repository = $repo; From = 'missing' }
    Assert-Rejected @{ Repository = $repo; To = '--all' }
    Assert-Rejected @{ Repository = $repo; From = '--output=unexpected' }
    Assert-Rejected @{ Repository = [IO.Directory]::CreateDirectory((Join-Path $repo 'child')).FullName }
    Assert (!(Test-Path -LiteralPath (Join-Path $repo 'unexpected'))) 'A user revision was interpreted as an option.'
    Invoke-FixtureGit @('commit','-qam','Change start')
    $beforeMerge = Invoke-FixtureGit @('rev-parse','HEAD')
    Invoke-FixtureGit @('switch','-qc','feature')
    [IO.File]::WriteAllText((Join-Path $repo 'feature.txt'), 'New')
    Invoke-FixtureGit @('add','--','feature.txt')
    Invoke-FixtureGit @('commit','-qm','Feature')
    Invoke-FixtureGit @('switch','-q','main')
    Invoke-FixtureGit @('merge','-q','--no-ff','feature','-m','Integrate feature')
    $merge = Get-VawChangelogHistory -Repository $repo -From $beforeMerge
    Assert ($merge.commits.Count -eq 2 -and $merge.commits[0].subject -ceq 'Feature' -and
        $merge.commits[1].subject -ceq 'Integrate feature' -and $merge.commits[1].paths[0] -ceq 'feature.txt') 'Merge traversal failed.'
    Write-Output 'PASS local history, exact revisions, empty ranges, Unicode paths, revert hints, merges and input boundaries'

    $client = $repo
    $tagObject = Invoke-FixtureGit @('rev-parse','v1')
    $repo = [IO.Directory]::CreateDirectory((Join-Path $temp.FullName 'map library')).FullName
    Invoke-FixtureGit @('init','-q','-b','main','--template=')
    Invoke-FixtureGit @('commit','--allow-empty','-qm','Library delivery')
    $library = Invoke-FixtureGit @('rev-parse','HEAD')
    $manifest = [ordered]@{
        format = 'void.changelog/1'; version = '2.0.0.0'
        builds = @(@{ id = 'snapshot'; origin = 'source'; bases = @{ client = $beforeMerge; library = $null }
            revisions = @{ client = $merge.head; library = $library }; changes = @('map-view','integration') })
        changes = @(
            @{ id = 'map-view'; commits = @(@{ repo = 'client'; hash = $merge.commits[0].hash }, @{ repo = 'library'; hash = $library })
               sources = @('private-source.md') }
            @{ id = 'integration'; internalOnly = $true; commits = @(@{ repo = 'client'; hash = $merge.head }) }
        )
    }
    $copy = @{
        product = 'Maps'; version = '2.0.0.0'; summary = 'Use one map on both devices.'
        items = @(@{ id = 'map-view'; group = 'Features'; theme = 'Travel'; title = 'Shared maps'; text = 'C# and .NET 10 clients read UTF-8 labels.' })
    }
    $command = Join-Path $PSScriptRoot '../scripts/changelog.ps1'
    $argsDraft = @{
        Action = 'draft'; Manifest = Join-Path $temp.FullName 'manifest.json'
        Copy = Join-Path $temp.FullName 'copy.json'; Build = 'snapshot'
        Repositories = @{ client = $client; library = $repo }
    }
    [IO.File]::WriteAllText($argsDraft.Manifest, ($manifest | ConvertTo-Json -Depth 10))
    [IO.File]::WriteAllText($argsDraft.Copy, ($copy | ConvertTo-Json -Depth 10))
    $public = & $command @argsDraft
    $private = & $command @argsDraft -View Evidence | ConvertFrom-Json
    $internal = & $command @argsDraft -View Internal
    Assert ($public.Contains('Maps · Unreleased') -and $public.Contains('Features · Travel') -and
        $public -notmatch 'private-source|integration|map-view|2\.0\.0|snapshot|[0-9a-f]{7}' -and $private.rangeVerified -and
        $private.entries.Count -eq 1 -and $private.entries[0].commits.Count -eq 2 -and
        $private.entries[0].sources[0] -ceq 'private-source.md' -and $private.excluded[0].reason -ceq 'internal-only' -and
        $internal.Contains('integration') -and $internal.Contains($library.Substring(0,12))) 'Workspace draft or private reference differs.'
    $saved = Join-Path $temp.FullName 'public.md'
    [IO.File]::WriteAllText($saved, $public)
    Assert ((& $command @argsDraft -CheckPath $saved | ConvertFrom-Json).status -eq 'valid') 'Saved file did not match.'

    function Assert-DraftRejected([string]$Reason, [hashtable]$Extra = @{}) {
        [IO.File]::WriteAllText($argsDraft.Manifest, ($manifest | ConvertTo-Json -Depth 10))
        try { $null = & $command @argsDraft @Extra }
        catch { if ($_.Exception.Message -notlike "*$Reason*") { throw }; return }
        throw "Expected failure for $Reason."
    }
    [IO.File]::AppendAllText($saved, 'extra')
    Assert-DraftRejected 'Public file differs' @{CheckPath = $saved}
    $manifest.builds[0].bases.client = $tagObject
    Assert-DraftRejected 'exact commit identities'
    $manifest.builds[0].bases.client = $initial
    Assert-DraftRejected 'Unclassified commits'
    $manifest.builds[0].bases.client = $beforeMerge
    $manifest.changes[0].commits[0].hash = $initial
    Assert-DraftRejected 'outside the selected range'
    $argsDraft.Repositories.Remove('library')
    Assert-DraftRejected 'one root'
    Write-Output 'PASS cross-repository source draft, one effect, internal merge, exact file verification and range failures'
} finally {
    $resolved = (Resolve-Path -LiteralPath $temp.FullName).ProviderPath
    if ($resolved -ceq $temp.FullName -and $temp.Name.StartsWith('vaw-changelog-') -and !$temp.LinkType) {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
