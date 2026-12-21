#Requires -Version 7.2
param([string]$RepositoryPath = (Join-Path $PSScriptRoot '..'))

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$reader = Join-Path $RepositoryPath 'tools/documentation/Resolve-Pilot.ps1'
$config = Get-Content -LiteralPath (Join-Path $RepositoryPath 'docs/checkdocs.json') -Raw | ConvertFrom-Json -AsHashtable
$pilot = $config.documentationPilot
$current = & $reader -RepositoryPath $RepositoryPath
if ($current.DecisionId -cne 'vaw::bridge-listening' -or $current.HandoffStatus -ne 'current' -or
    $current.Handoff.decision.revision -ne $current.Revision -or
    $current.Handoff.decision.source -cne $current.Source) {
    throw 'The configured handoff must identify the current human decision and revision.'
}
Write-Output "PASS $($current.DecisionId) revision $($current.Revision) at $($current.Source)"

$base = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('/','\')
$leaf = 'vaw-doc-pilot-' + [guid]::NewGuid().ToString('N')
$fixture = Join-Path $base $leaf
$configPath = Join-Path $fixture 'docs/checkdocs.json'
$guidePath = Join-Path $fixture $pilot.decision.path
$agentFile = Join-Path $RepositoryPath $pilot.agentDirectory $pilot.handoff.file
$pilot.agentDirectory = 'docs/other/records'
$recordPath = Join-Path $fixture $pilot.agentDirectory $pilot.handoff.file

function Assert-GuideFallback([string]$Status, [long]$Revision) {
    $result = & $reader -RepositoryPath $fixture
    if ($result.HandoffStatus -ne $Status -or $null -ne $result.Handoff -or
        $result.Source -cne $current.Source -or $result.Revision -ne $Revision) {
        throw "Expected only the current guide at revision $Revision when handoff is $Status."
    }
}

# Exercise the approved design only in the fixture. A real handoff contains
# reviewed work context which must never be silently re-pinned to new text.
function ConvertTo-FixtureViews($Decision, [string]$Original, $Table) {
    $schema = Join-Path $PSScriptRoot 'fixtures/documentation-pilot/participant-status.schema.json'
    $json = ConvertTo-Json -InputObject $Decision -Depth 4
    if (!(Test-Json -Json $json -SchemaFile $schema -ErrorAction SilentlyContinue)) {
        throw 'Invalid shared participant decision.'
    }
    $rows = foreach ($label in $Decision.labels.Keys) {
        "| **$label** | $($Decision.labels[$label]) |"
    }
    $text = $Original.Remove($Table.Index, $Table.Length).Insert($Table.Index, ($rows -join "`n"))
    $text = $text.Replace("**Revision:** $($current.Revision)", "**Revision:** $($Decision.revision)")
    $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text)))
    $record = [ordered]@{
        id = $pilot.handoff.id
        revision = $Decision.revision
        goal = $pilot.question
        scope = 'One participant in a single open and enabled Bridge pairing.'
        constraints = 'Read only the disposable documentation fixture. No runtime access.'
        decision = @{
            id = $Decision.id
            revision = $Decision.revision
            source = $current.Source
            sha256 = $digest
        }
        labels = $Decision.labels
        completed = 'Rendered the two fixture views.'
        evidence = "$($pilot.decision.path)#check-the-evidence"
        open = 'No current participant observation is available.'
        next = 'Check the referenced guide. Keep current listening unknown.'
    }
    return @{ Guide = $text; Agent = ConvertTo-Json -InputObject $record -Depth 5 -Compress }
}

try {
    [IO.Directory]::CreateDirectory((Split-Path $recordPath)) | Out-Null
    [IO.Directory]::CreateDirectory((Split-Path $guidePath)) | Out-Null
    $config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $configPath
    Copy-Item -LiteralPath $agentFile -Destination $recordPath
    $guide = [IO.File]::ReadAllText((Join-Path $RepositoryPath $pilot.decision.path)).Replace("`r`n","`n")
    [IO.File]::WriteAllText($guidePath, $guide.Replace("`n","`r`n"))
    if ((& $reader -RepositoryPath $fixture).HandoffStatus -ne 'current') {
        throw 'The directory must come from configuration and checkout line endings must not change the pin.'
    }
    Write-Output 'PASS relocated handoff and CRLF checkout without reading legacy or runtime evidence'

    $next = $current.Revision + 1
    $table = [regex]::Match($guide, '(?m)^\| \*\*[^\n]+ \|(?:\n\| \*\*[^\n]+ \|)*$')
    $labels = [ordered]@{}
    foreach ($row in $table.Value.Split("`n")) {
        if ($row -cnotmatch '^\| \*\*([^*]+)\*\* \| ([^|]+) \|$') { throw 'Unexpected status table.' }
        $labels.Add($Matches[1], $Matches[2])
    }
    $decision = @{ id = $current.DecisionId; revision = $current.Revision; labels = $labels }
    $first = ConvertTo-FixtureViews $decision $guide $table
    if ($first.Guide -cne $guide) { throw 'The original table must round-trip without editing the guide.' }
    [IO.File]::WriteAllText($recordPath, $first.Agent)
    if ((& $reader -RepositoryPath $fixture).HandoffStatus -ne 'current') { throw 'Initial handoff did not resolve.' }

    $decision.revision = $next
    $decision.labels['Paired only'] = 'A chat was saved. No wait was observed at this refresh.'
    $updated = ConvertTo-FixtureViews $decision $guide $table
    [IO.File]::WriteAllText($guidePath, $updated.Guide)
    Assert-GuideFallback stale $next
    [IO.File]::WriteAllText($recordPath, $updated.Agent)
    $resumed = & $reader -RepositoryPath $fixture -IncludeText
    if ($resumed.HandoffStatus -ne 'current' -or $resumed.Revision -ne $next -or
        $resumed.Handoff.labels.'Paired only' -cne $decision.labels['Paired only'] -or
        !$resumed.Guide.Contains("| **Paired only** | $($decision.labels['Paired only']) |")) {
        throw 'The human and agent views disagree after a single edit.'
    }
    $decision.labels.Remove('Listening')
    $rejected = $false
    try { ConvertTo-FixtureViews $decision $guide $table | Out-Null }
    catch { $rejected = $_.Exception.Message -eq 'Invalid shared participant decision.' }
    if (!$rejected) { throw 'An incomplete decision must fail before either view is rendered.' }
    Write-Output 'PASS one validated decision updates both views and invalidates the earlier handoff'

    [IO.File]::Copy($agentFile, $recordPath, $true)
    $edited = $guide.Replace("**Revision:** $($current.Revision)", "**Revision:** $next")
    [IO.File]::WriteAllText($guidePath, $edited)
    Assert-GuideFallback stale $next
    Write-Output "PASS stale handoff withheld, current source resolves at revision $next"
    [IO.File]::WriteAllText($guidePath, $guide + "`nFixture edit without a revision change.`n")
    Assert-GuideFallback stale $current.Revision
    Write-Output 'PASS unpublished edit with unchanged revision invalidates the handoff'

    [IO.File]::WriteAllText($guidePath, $guide)
    [IO.File]::WriteAllText($recordPath, '{')
    Assert-GuideFallback unavailable $current.Revision
    $incomplete = Get-Content -LiteralPath $agentFile -Raw | ConvertFrom-Json -AsHashtable
    $incomplete.Remove('constraints')
    $incomplete | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $recordPath
    Assert-GuideFallback unavailable $current.Revision
    $pilot.agentDirectory = 'docs/other/../other/records'
    Copy-Item -LiteralPath $agentFile -Destination $recordPath
    $config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $configPath
    Assert-GuideFallback unavailable $current.Revision
    Write-Output 'PASS malformed or incomplete handoff and directory traversal fall back to the guide'

    $pilot.agentDirectory = 'docs/other/records'
    $config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $configPath
    [IO.File]::WriteAllText($guidePath, '')
    $rejected = $false
    try { & $reader -RepositoryPath $fixture | Out-Null }
    catch { $rejected = $_.Exception.Message -like 'Check the decision identity*' }
    if (-not $rejected) { throw 'An unverifiable source cannot be replaced by the handoff.' }
    Write-Output 'PASS unavailable decision stops resolution'
}
finally {
    $resolved = [IO.Path]::GetFullPath($fixture)
    if ((Split-Path $resolved) -ne $base -or (Split-Path $resolved -Leaf) -cne $leaf) {
        throw 'Unsafe documentation fixture cleanup.'
    }
    if (Test-Path -LiteralPath $resolved) { Remove-Item -LiteralPath $resolved -Recurse -Force }
}
