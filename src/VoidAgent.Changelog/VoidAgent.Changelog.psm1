#Requires -Version 7.3
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'History.ps1')
. (Join-Path $PSScriptRoot 'Render.ps1')

function Assert-Id([object]$Value) {
    if ($Value -isnot [string] -or $Value -cnotmatch '\A[a-z][a-z0-9-]{0,63}\z') {
        throw 'Expected a lowercase record identifier.'
    }
}

function Assert-Revision([object]$Value) {
    if ($Value -isnot [string] -or $Value -cnotmatch '\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z') {
        throw 'Expected a full source revision.'
    }
}

function Get-TextDigest([string]$Text) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text)))
}

function Assert-Build($Build, $Changes, $Assigned) {
    Assert-Id $Build.id
    if ($Build.origin -isnot [string] -or $Build.origin -cnotin 'ci','local','source' -or
        $Build.changes -isnot [array] -or !$Build.changes.Count -or
        $Build.revisions -isnot [Collections.IDictionary] -or !$Build.revisions.Count) {
        throw 'Invalid build identity, revisions or changes.'
    }
    foreach ($repo in $Build.revisions.Keys) {
        Assert-Id $repo
        Assert-Revision $Build.revisions[$repo]
    }
    $seen = @{}
    foreach ($id in $Build.changes) {
        Assert-Id $id
        if ($seen.ContainsKey($id) -or !$Changes.ContainsKey($id)) { throw 'Invalid build change list.' }
        $seen[$id] = $Assigned[$id] = $true
        $change = $Changes[$id]
        $commits = $change.commits
        if ($change.Contains('revertedBy')) { $commits += @($change.revertedBy) }
        $pairs = @{}
        foreach ($commit in $commits) {
            Assert-Id $commit.repo
            Assert-Revision $commit.hash
            $key = "$($commit.repo)/$($commit.hash)"
            if (!$Build.revisions.Contains($commit.repo) -or $pairs.ContainsKey($key)) {
                throw 'Missing repository revision or repeated commit in an effect.'
            }
            $pairs[$key] = $true
        }
    }
    if ($Build.origin -ceq 'source') {
        if ($Build.Contains('qualification') -or $Build.Contains('artifact')) { throw 'Source snapshots cannot claim a build.' }
        return
    }
    $result = $Build.qualification
    Assert-Id $result.receipt
    Assert-Id $result.build
    if ($Build.compiler -isnot [string] -or [string]::IsNullOrWhiteSpace($Build.compiler) -or
        $Build.artifact -isnot [string] -or $Build.artifact -cnotmatch '\A[0-9a-f]{64}\z' -or
        $result.artifact -isnot [string] -or $result.artifact -cne $Build.artifact -or $result.build -cne $Build.id -or
        $result.checks -isnot [Collections.IDictionary] -or !$result.checks.Count) {
        throw 'Invalid build identity or qualification receipt.'
    }
    foreach ($name in $result.checks.Keys) {
        Assert-Id $name
        $state = $result.checks[$name]
        if ($state -isnot [string] -or $state -cnotin 'passed','failed','skipped') { throw 'Unknown qualification result.' }
    }
}

function Assert-Publication($Release, $Selected) {
    Assert-Id $Release.receipt
    if ($Release.requiredChecks -isnot [array] -or !$Release.requiredChecks.Count) { throw 'Missing required checks.' }
    if ($Release.date -isnot [string]) { throw 'Expected a publication date.' }
    $null = [datetime]::ParseExact($Release.date, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)
    if ($Selected.origin -cne 'ci' -or $Release.artifact -isnot [string] -or $Release.artifact -cne $Selected.artifact) {
        throw 'Publication needs the exact qualified CI artifact.'
    }
    foreach ($name in $Release.requiredChecks) {
        Assert-Id $name
        if (!$Selected.qualification.checks.Contains($name)) { throw 'Missing required qualification result.' }
        if ($Selected.qualification.checks[$name] -cne 'passed') { throw 'Publication needs the exact qualified CI artifact.' }
    }
}

function Assert-HistoryCoverage($Repositories, $Selected, $Changes) {
    if ($Repositories.Count -ne $Selected.revisions.Count -or
        $Selected.bases -isnot [Collections.IDictionary] -or $Selected.bases.Count -ne $Selected.revisions.Count) {
        throw 'Provide one root and one base per selected repository.'
    }
    foreach ($repo in $Selected.revisions.Keys) {
        if ($repo -cnotin $Repositories.Keys -or !$Selected.bases.Contains($repo)) { throw "Missing root or base for $repo." }
        $base = $Selected.bases[$repo]
        if ($null -ne $base) { Assert-Revision $base }
        $range = Get-VawChangelogHistory -Repository $Repositories[$repo] -From $base -To $Selected.revisions[$repo]
        if ($range.head -cne $Selected.revisions[$repo] -or $range.base -cne $base) {
            throw "Use exact commit identities for $repo, not a tag object or abbreviated revision."
        }
        $remaining = @{}
        foreach ($entry in $range.commits) { $remaining[$entry.hash] = $true }
        foreach ($id in $Selected.changes) {
            $change = $Changes[$id]
            $commits = $change.commits
            if ($change.Contains('revertedBy')) { $commits += @($change.revertedBy) }
            foreach ($commit in $commits) {
                if ($commit.repo -cne $repo) { continue }
                if (!$remaining.ContainsKey($commit.hash)) { throw "Commit outside the selected range in $repo." }
                $remaining[$commit.hash] = $false
            }
        }
        if ($true -in $remaining.Values) { throw "Unclassified commits in $repo. Account for every commit, including merges." }
    }
}

function Get-VawChangelog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('draft','review','published')][string]$Action,
        [Parameter(Mandatory)][string]$Manifest,
        [Parameter(Mandatory)][string]$Copy,
        [string]$Build,
        [hashtable]$Repositories,
        [ValidateSet('Public','Evidence','Internal')][string]$View = 'Public'
    )
    if ($Action -eq 'review' -and $PSBoundParameters.ContainsKey('View')) {
        throw 'Review returns a single private review record. Use draft or published for public output.'
    }
    $source = Get-Content -LiteralPath $Manifest -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable -NoEnumerate
    $copybook = Get-Content -LiteralPath $Copy -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable -NoEnumerate
    if ($source -isnot [Collections.IDictionary] -or $copybook -isnot [Collections.IDictionary] -or
        $source.format -cne 'void.changelog/1' -or $source.version -isnot [string] -or
        $source.version -cnotmatch '\A(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){3}\z' -or
        $copybook.version -isnot [string] -or $source.version -cne $copybook.version -or
        $source.changes -isnot [array] -or $source.builds -isnot [array]) {
        throw 'Expected a changelog manifest and copy for the same canonical version.'
    }
    $draft = $Action -eq 'draft'
    $release = $null
    if (!$draft) {
        if ($Build) { throw 'Only a draft can override the selected build.' }
        $release = $source.publication
        Assert-Id $release.build
        $Build = $release.build
    }
    Assert-Id $Build
    $changes = @{}
    foreach ($change in $source.changes) {
        Assert-Id $change.id
        if ($changes.ContainsKey($change.id) -or $change.commits -isnot [array] -or !$change.commits.Count) {
            throw 'Each change needs a unique identity and supporting commits.'
        }
        if ($change.Contains('internalOnly') -and $change.internalOnly -isnot [bool]) { throw 'Expected a Boolean for internalOnly.' }
        if ($change.Contains('revertedBy') -and $change.revertedBy -isnot [Collections.IDictionary]) { throw 'Invalid reversal.' }
        $changes[$change.id] = $change
    }
    $builds = @{}
    $receipts = @{}
    $assigned = @{}
    foreach ($candidate in $source.builds) {
        Assert-Build $candidate $changes $assigned
        if ($builds.ContainsKey($candidate.id)) { throw 'Duplicate build identity.' }
        if ($candidate.origin -cne 'source') {
            $receipt = $candidate.qualification.receipt
            if ($receipts.ContainsKey($receipt)) { throw 'Duplicate qualification receipt.' }
            $receipts[$receipt] = $true
        }
        $builds[$candidate.id] = $candidate
    }
    $selected = $builds[$Build]
    if (!$selected -or $assigned.Count -ne $changes.Count) { throw 'Missing selected build or unassigned change.' }
    if (!$draft) { Assert-Publication $release $selected }
    if ($null -ne $Repositories) { Assert-HistoryCoverage $Repositories $selected $changes }

    $expected = @{}
    $excluded = foreach ($change in $source.changes) {
        if ($change.id -cnotin $selected.changes) {
            $reason = if ($draft) { 'outside-selected-build' } else { 'outside-published-build' }
            [ordered]@{ id = $change.id; reason = $reason; commits = $change.commits }
        } elseif ($change.Contains('revertedBy')) {
            [ordered]@{ id = $change.id; reason = 'reverted'; commits = $change.commits; revertedBy = $change.revertedBy }
        } elseif ($change['internalOnly']) {
            [ordered]@{ id = $change.id; reason = 'internal-only'; commits = $change.commits }
        } else {
            $expected[$change.id] = $change
        }
    }
    $result = Format-PublicNotes $copybook $release $expected $source
    $index = $result.entries
    $scope = [ordered]@{
        version = $source.version; build = $selected
        changes = @($selected.changes | ForEach-Object { $changes[$_] })
    }
    if (!$draft) { $scope.receipt = $release.receipt; $scope.requiredChecks = $release.requiredChecks }
    $pins = [ordered]@{
        publicSha256 = Get-TextDigest $result.markdown
        entryOrder = @($index.id)
        evidenceSha256 = Get-TextDigest (ConvertTo-Json -InputObject $scope -Depth 32 -Compress)
    }
    # A private ID swap can leave every byte of Markdown undisturbed.
    if ($Action -eq 'review') {
        return [ordered]@{
            proposedPublic = $result.markdown; pins = $pins; entries = $index; selected = $selected
            excluded = @($excluded); rangeVerified = ($null -ne $Repositories)
        } | ConvertTo-Json -Depth 32 -Compress
    }
    if (!$draft) {
        if ($release.entryOrder -isnot [array] -or $release.entryOrder.Count -ne $index.Count) { throw 'Missing reviewed entry order.' }
        for ($i = 0; $i -lt $index.Count; $i++) {
            Assert-Id $release.entryOrder[$i]
            if ($index[$i].id -cne $release.entryOrder[$i]) { throw 'Private mapping differs from the reviewed entry order.' }
        }
        if ($release.publicSha256 -isnot [string] -or $release.publicSha256 -cne $pins.publicSha256) {
            throw 'The public text differs from the reviewed release.'
        }
        if ($release.evidenceSha256 -isnot [string] -or $release.evidenceSha256 -cne $pins.evidenceSha256) {
            throw 'Private evidence differs from the reviewed release.'
        }
    }
    if ($View -eq 'Public') { return $result.markdown }
    $buildIndex = foreach ($candidate in $source.builds) {
        $state = if (!$draft -and $candidate.id -ceq $Build) { 'published' }
            elseif ($candidate.origin -ceq 'local') { 'local-candidate' }
            elseif ($candidate.origin -ceq 'source') { 'source' }
            else { 'publication-unverified' }
        $record = [ordered]@{ id = $candidate.id; state = $state; origin = $candidate.origin }
        foreach ($key in 'revisions','bases','changes','artifact','compiler','qualification') {
            if ($candidate.Contains($key)) { $record[$key] = $candidate[$key] }
        }
        $record
    }
    $trace = [ordered]@{
        format = 'void.changelog-evidence/1'; version = $source.version; selected = $Build
        rangeVerified = ($null -ne $Repositories); publication = $release; pins = $pins
        builds = @($buildIndex); entries = $index; excluded = @($excluded)
    }
    if ($View -eq 'Internal') { return Format-InternalNotes $trace }
    $trace | ConvertTo-Json -Depth 32 -Compress
}

Export-ModuleMember -Function Get-VawChangelog, Get-VawChangelogHistory
