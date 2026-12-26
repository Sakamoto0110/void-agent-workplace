#Requires -Version 7.3
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$render = Join-Path $PSScriptRoot '../scripts/changelog.ps1'
$fixture = Join-Path $PSScriptRoot 'fixtures/release-notes'
$source = @{ Action = 'published'; Manifest = Join-Path $fixture 'synthetic.json'; Copy = Join-Path $fixture 'copy.json' }
$public = & $render @source
$trace = & $render @source -View Evidence | ConvertFrom-Json -AsHashtable
$expected = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '../examples/changelog/Harbor.md')).Replace([string][char]13,'')
if ($public -isnot [string] -or $public -cne $expected -or !$public.EndsWith([char]10) -or
    $public -match '[\r#]([0-9])|[\\/@]|<!--|https?:|\b[0-9a-f]{7,}\b|harbor-|build-|release-|qualification-|quick-filter|auto-cleanup|MSVC') {
    throw 'Unexpected public text or private material.'
}
$bytes = [Text.Encoding]::UTF8.GetBytes($public)
$digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
if ($trace.publication.publicSha256 -cne $digest -or $trace.version -cne '2.4.0.0' -or
    !$public.StartsWith('# Harbor 2.4.0' + [char]10) -or $trace.publication.build -cne 'build-42') {
    throw 'Release identity or digest mismatch.'
}
# Independent expected order and commit counts. The inventory contains extra events.
$shipped = [ordered]@{
    'offline-area' = 2; 'download-resume' = 1; queue = 2; merge = 2
    retry = 1; midnight = 1; migration = 1; export = 2
}
$lines = $public.Split([char]10)
$rows = @($lines | Where-Object { $_.StartsWith('| **') })
if ($rows.Count -ne $shipped.Count -or ($trace.entries.id -join ',') -cne ($shipped.Keys -join ',')) {
    throw 'Shipped effects differ from the expected release.'
}
$raw = [IO.File]::ReadAllText($source.Manifest)
$original = $raw | ConvertFrom-Json -AsHashtable
for ($i = 0; $i -lt $rows.Count; $i++) {
    $item = $trace.entries[$i]
    $change = $original.changes | Where-Object id -CEQ $item.id
    if ($lines[$item.line - 1] -cne $rows[$i] -or !$rows[$i].StartsWith("| **$($item.title)** | ") -or
        $item.commits.Count -ne $shipped[$item.id] -or
        ($item.commits | ConvertTo-Json -Compress) -cne ($change.commits | ConvertTo-Json -Compress)) {
        throw 'The private entry does not resolve its public row and commits.'
    }
}
if ($trace.excluded.Count -ne 2 -or $trace.excluded[0].reason -cne 'reverted' -or
    $trace.excluded[0].revertedBy.hash -cne $original.changes[8].revertedBy.hash -or
    $trace.excluded[1].id -cne 'quick-filter' -or $trace.excluded[1].reason -cne 'outside-published-build') {
    throw 'Private exclusions are incomplete.'
}
Write-Output 'PASS reviewed Markdown, eight unique effects, exact lines and source commits, two exclusions'
$ci, $local = $trace.builds
if ($ci.state -cne 'published' -or $local.state -cne 'local-candidate' -or $ci.compiler -ceq $local.compiler -or
    $ci.artifact -ceq $local.artifact -or $ci.qualification.receipt -ceq $local.qualification.receipt -or
    $ci.artifact -cne $trace.publication.artifact -or $local.id -cne 'build-43') {
    throw 'Same-version builds were conflated.'
}
foreach ($build in $trace.builds) {
    $inputBuild = $original.builds | Where-Object id -CEQ $build.id
    foreach ($field in 'changes','revisions','qualification','compiler','artifact','origin') {
        if (($build[$field] | ConvertTo-Json -Compress) -cne ($inputBuild[$field] | ConvertTo-Json -Compress)) {
            throw "Private evidence differs in $field."
        }
    }
}
Write-Output 'PASS separate source revisions, toolchains, artifacts and qualification for the same version'
$files = @{ Manifest = $source.Manifest; Copy = $source.Copy }
$review = & $render review @files | ConvertFrom-Json
if ($review.proposedPublic -cne $public -or $review.pins.evidenceSha256 -cne $original.publication.evidenceSha256 -or
    $review.rangeVerified -or $trace.rangeVerified) { throw 'Proposed public text, pins or range status differ.' }
$draft = & $render draft @files -Build build-42
$draftInternal = & $render draft @files -Build build-42 -View Internal
if ($draft -notmatch 'Unreleased' -or $draft -match 'Released 2026|2\.4\.0|build-42' -or
    $draftInternal -notmatch 'publication-unverified' -or $draftInternal -notmatch 'local-candidate') { throw 'Incorrect draft state.' }
foreach ($call in @(
    { & $render review @files -View Public }
    { Import-Module (Join-Path $PSScriptRoot '../src/VoidAgent.Changelog/VoidAgent.Changelog.psm1') -Force; Get-VawChangelog -Action review @files -View Public }
)) {
    try { $null = & $call; throw 'Unexpected public review.' }
    catch { if ($_.Exception.Message -notlike '*private review record*') { throw } }
}
Write-Output 'PASS private review boundaries and explicit draft state'

$directory = [IO.Directory]::CreateTempSubdirectory('vaw-notes-').FullName
$inputs = @{ Action = 'published'; Manifest = Join-Path $directory 'manifest.json'; Copy = Join-Path $directory 'copy.json' }
$words = [IO.File]::ReadAllText($source.Copy)
function Invoke-Case([scriptblock]$Change, [string]$Failure) {
    $m = $raw | ConvertFrom-Json -AsHashtable
    $c = $words | ConvertFrom-Json -AsHashtable
    & $Change $m $c | Out-Null
    [IO.File]::WriteAllText($inputs.Manifest, ($m | ConvertTo-Json -Depth 12))
    [IO.File]::WriteAllText($inputs.Copy, ($c | ConvertTo-Json -Depth 12))
    $emitted = [Collections.Generic.List[object]]::new()
    try { & $render @inputs | ForEach-Object { $emitted.Add($_) } }
    catch {
        if (!$Failure -or $emitted.Count -or $_.Exception.Message -notlike "*$Failure*") { throw }
        return
    }
    if ($Failure) { throw "Expected rejection for $Failure." }
    if ($emitted.Count -ne 1 -or $emitted[0] -cne $public) { throw 'Private changes altered public copy.' }
}
try {
    Invoke-Case { param($m) $m.publication.build = 'build-43'; $m.publication.artifact = $m.builds[1].artifact } 'exact qualified CI'
    Invoke-Case { param($m) $m.publication.artifact = $m.builds[1].artifact } 'exact qualified CI'
    Invoke-Case { param($m) $m.builds[0].qualification = $m.builds[1].qualification } 'qualification receipt'
    Invoke-Case { param($m) $m.builds[1].id = 'build-42'; $m.builds[1].qualification.build = 'build-42' } 'build identity'
    Invoke-Case { param($m) $m.builds[0].qualification.checks.upgrade = 'failed' } 'exact qualified CI'
    Invoke-Case { param($m) $m.builds[0].qualification.checks.Remove('upgrade') } 'Missing required'
    Invoke-Case { param($m) $m.builds[0].revisions.Remove('harbor-client') } 'repository revision'
    Invoke-Case { param($m) $m.changes[0].commits = @() } 'supporting commits'
    Write-Output 'PASS local promotion, artifact mismatch, swapped receipt, duplicate build and qualification failures blocked'
    Invoke-Case { param($m,$c) $c.items = $c.items[1..7] } 'Incomplete shipped'
    Invoke-Case { param($m,$c) $c.items[1].id = 'offline-area' } 'Duplicate, excluded'
    Invoke-Case { param($m,$c) $c.items[1].id = 'auto-cleanup' } 'Duplicate, excluded'
    Invoke-Case { param($m,$c) $c.items[1].id = 'quick-filter' } 'Duplicate, excluded'
    Invoke-Case { param($m,$c) $c.items[0].id = 'download-resume'; $c.items[1].id = 'offline-area' } 'entry order'
    Invoke-Case { param($m,$c) $c.items[1].text = $c.items[2].text } 'unique entries'
    Invoke-Case { param($m,$c) $c.summary = 'See C:\internal\receipt.md' } 'public prose'
    Invoke-Case { param($m,$c) $c.product = 'Harbor deadbeef' } 'public prose'
    Invoke-Case { param($m,$c) $c.items[0].title = 'PR #123' } 'public prose'
    Invoke-Case { param($m,$c) $c.items[1].theme = 'harbor-client' } 'public prose'
    Invoke-Case { param($m,$c) $c.summary = 'See offline-area for details.' } 'public prose'
    Invoke-Case { param($m,$c) $c.summary = 'See example.org for details.' } 'public prose'
    Invoke-Case { param($m,$c) $c.items[0].text = 'Corrected VAW-T12.' } 'public prose'
    Invoke-Case { param($m) $m.changes[0].commits[0].hash = $m.changes[1].commits[0].hash } 'Private evidence differs'
    Invoke-Case { param($m) $m.builds[0].compiler = 'Different compiler' } 'Private evidence differs'
    Invoke-Case { param($m,$c) $c.items[0].text = 'Read internal notes.' } 'reviewed release'
    Write-Output 'PASS missing, repeated or swapped entries, reversions, unpublished changes and altered public fields blocked'
    Invoke-Case { param($m) [array]::Reverse($m.builds); $m.builds[0].compiler = 'private-runner'; $m.builds[0].qualification.checks.upgrade = 'failed' }
    Write-Output 'PASS build order and private candidate results leave the public document unchanged'

    # Exercise a long changelog without keeping a large generated fixture.
    $many = $words | ConvertFrom-Json -AsHashtable
    $many.items = @(foreach ($n in 1..256) {
        @{ id = "row-$n"; group = 'Features'; theme = "Region $(1 + ($n % 12))"; title = "Area $n"; text = "Save area $n for offline use." }
    })
    $bulk = @{
        format = $original.format; version = $original.version
        changes = @(foreach ($item in $many.items) { @{id = $item.id; commits = $original.changes[0].commits} })
        builds = @(@{ id = 'bulk'; origin = 'source'; revisions = $original.builds[0].revisions; changes = @($many.items.id) })
    }
    [IO.File]::WriteAllText($inputs.Manifest, ($bulk | ConvertTo-Json -Depth 12))
    [IO.File]::WriteAllText($inputs.Copy, ($many | ConvertTo-Json -Depth 12))
    $inputs.Action = 'draft'
    $page = (& $render @inputs -Build bulk).Split([char]10)
    $evidence = & $render @inputs -Build bulk -View Evidence | ConvertFrom-Json
    if ($evidence.entries.Count -ne 256 -or @($page -like '### Features *').Count -ne 12) { throw 'Long draft lost a theme or row.' }
    foreach ($entry in $evidence.entries) {
        $n = $entry.id.Substring(4)
        if ($page[$entry.line - 1] -cne "| **Area $n** | Save area $n for offline use. |") { throw 'Theme grouping broke private references.' }
    }
    Write-Output 'PASS 256 entries regrouped under 12 themes with exact private row references'
} finally {
    [IO.File]::Delete($inputs.Manifest)
    [IO.File]::Delete($inputs.Copy)
    [IO.Directory]::Delete($directory)
}
