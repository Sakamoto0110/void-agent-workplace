#Requires -Version 7.2
[CmdletBinding()]
param(
    [string]$RepositoryPath = (Join-Path $PSScriptRoot '..'),
    [scriptblock]$Measure
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = [IO.Path]::GetFullPath($RepositoryPath)
$reader = Join-Path $root 'tools/documentation/Get-Reinjection.ps1'
$config = Get-Content -LiteralPath (Join-Path $root 'docs/checkdocs.json') -Raw | ConvertFrom-Json -AsHashtable
$pilot = $config.documentationPilot
$taskRecord = Get-Content -LiteralPath (Join-Path $root $pilot.agentDirectory $pilot.handoff.file) -Raw | ConvertFrom-Json -AsHashtable
$basePath = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())
$leaf = 'vaw-reuse-' + [guid]::NewGuid().ToString('N')
$folder = Join-Path $basePath $leaf
$relative = 'policy/review.json'
$path = Join-Path $folder $relative
$guide = Join-Path $folder $pilot.decision.path
$entry = Join-Path $folder 'review/context/team/current'
$schema = Join-Path $root 'schemas/documentation/checkdocs.schema.json'
$binding = @{
    allowed = $true
    scope = 'vaw'
    installation = 'sample-workspace'
    conversation = 'first'
    client = 'codex'
    authority = @{documentationTrackingConfiguration = $relative}
}
function Assert-Case([bool]$Condition, [string]$Reason) {
    if (!$Condition) { throw $Reason }
}
function Save-Fixture {
    $config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path
    $taskRecord | ConvertTo-Json -Compress -Depth 8 | Set-Content -LiteralPath $entry
}
function Read-Update([hashtable]$Receipt, [string]$Step) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $result = & $reader -RepositoryPath $folder -ResolveAccess { $binding } -Confirmed $Receipt
    $timer.Stop()
    if ($Measure -and $Step) { & $Measure $Step $result.Payload $timer.ElapsedMilliseconds | Out-Null }
    return $result
}
function Assert-Blocked([scriptblock]$Run, [string]$Expected) {
    try { & $Run | Out-Null }
    catch { if ($_.Exception.Message -like $Expected) { return }; throw }
    throw "Expected access refusal: $Expected"
}
function Get-FixtureDigest([string]$Text) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text.Replace("`r`n","`n"))))
}
try {
    foreach ($item in $path,$guide,$entry) { [IO.Directory]::CreateDirectory((Split-Path $item)) | Out-Null }
    Copy-Item -LiteralPath (Join-Path $root $pilot.decision.path) -Destination $guide
    $pilot.agentDirectory = 'review/context'
    $pilot.handoff.file = 'team/current'
    $taskRecord.assignments = @{
        codex = 'Check the participant status table in the supplied guide.'
        claude = 'Check the observation requirements in the supplied guide.'
    }
    Save-Fixture
    Assert-Case (Test-Json -Path $path -SchemaFile $schema) 'Invalid configuration.'
    $offers = @{}
    foreach ($platform in 'codex','claude') {
        $binding.client = $platform
        $binding.conversation = "session-$platform"
        $other = if ($platform -eq 'codex') { 'claude' } else { 'codex' }
        $full = Read-Update $null "$platform-full"
        $packet = $full.Payload | ConvertFrom-Json -AsHashtable
        Assert-Case ($full.Status -eq 'complete' -and $packet.decision.id -ceq $pilot.decision.id -and
            $packet.decision.revision -eq 1 -and $packet.fields.next -ceq $taskRecord.assignments[$platform] -and
            !$full.Payload.Contains($taskRecord.assignments[$other]) -and $packet.fields.decision.Contains('Paired only')) 'Wrong destination.'
        Assert-Case ((Read-Update $full.Offer).Status -eq 'complete') 'Receipt alone suppressed context.'
        $confirmed = $full.Offer.Clone()
        $confirmed.accepted = $true
        $offers[$platform] = $confirmed
        $some = $confirmed.Clone()
        $some.fields = @{decision=$confirmed.fields.decision}
        $partial = Read-Update $some "$platform-partial"
        $subset = $partial.Payload | ConvertFrom-Json -AsHashtable
        Assert-Case ($subset.reused.Count -eq 1 -and $subset.reused[0] -ceq 'decision' -and
            $subset.fields.Contains('completed')) 'Partial possession suppressed another field.'
        $some.fields.decision = @($confirmed.fields.decision)
        Assert-Case ((Read-Update $some).Status -eq 'complete') 'Malformed field confirmation accepted.'
        $delta = Read-Update $confirmed "$platform-delta"
        $update = $delta.Payload | ConvertFrom-Json -AsHashtable
        $combined = $packet.fields.Clone()
        foreach ($key in $update.fields.Keys) { $combined[$key] = $update.fields[$key] }
        Assert-Case ($update.reused.Count -eq 4 -and $delta.Payload.Length -lt $full.Payload.Length -and
            $update.fields.Keys.Count -eq 4 -and $update.fields.constraints -ceq $taskRecord.constraints -and
            $update.fields.open -ceq $taskRecord.open -and $update.fields.scope -ceq $taskRecord.scope -and
            $update.fields.next -ceq $taskRecord.assignments[$platform] -and
            ($combined | ConvertTo-Json -Compress) -ceq ($packet.fields | ConvertTo-Json -Compress)) 'Reconstruction mismatch.'
        foreach ($key in 'conversation','installation','client') {
            $previous = $binding[$key]
            $binding[$key] = if ($key -eq 'client') { $other } else { 'different' }
            Assert-Case ((Read-Update $confirmed).Status -eq 'complete') "Cross-recipient reuse: $key"
            $binding[$key] = $previous
        }
        "PASS $platform route, extensionless record, partial and confirmed context, equivalent fields and isolated recipient"
    }

    $taskRecord.revision++
    $taskRecord.completed = 'Reviewed the updated source. No recent observation is available.'
    Save-Fixture
    foreach ($platform in 'claude','codex') {
        $binding.client = $platform
        $binding.conversation = "session-$platform"
        $changed = (Read-Update $offers[$platform] "$platform-change").Payload | ConvertFrom-Json -AsHashtable
        Assert-Case ($changed.fields.completed -ceq $taskRecord.completed -and $changed.reused.Count -eq 3 -and
            $changed.fields.next -ceq $taskRecord.assignments[$platform]) 'New work was not delivered to its recipient.'
    }
    $binding.allowed = $false
    Assert-Blocked { Read-Update $confirmed } '*access is required*'
    $binding.allowed = $true
    $binding.scope = 'different'
    Assert-Blocked { Read-Update $confirmed } '*selected scope*'
    $binding.scope = 'vaw'
    $binding.authority.documentationTrackingConfiguration = '../review.json'
    Assert-Blocked { Read-Update $confirmed } '*Invalid pilot path*'
    $binding.authority.documentationTrackingConfiguration = $relative
    $probe = @{calls=0}
    Assert-Blocked { & $reader -RepositoryPath $folder -ResolveAccess {
        $probe.calls++
        $binding.allowed = $probe.calls -eq 1
        $binding
    } } '*access is required*'
    $binding.allowed = $true
    'PASS changed field, rechecked access, revocation during preparation, scope and traversal'
    foreach ($format in 'unknown/2',$null) {
        if ($format) { $pilot.handoff.reader = $format } else { $pilot.handoff.Remove('reader') }
        Save-Fixture
        $fallback = Read-Update $confirmed
        Assert-Case (!$fallback.Offer -and !$fallback.Payload -and $fallback.Fallback.Contains($pilot.decision.path)) 'Unknown reader accepted.'
    }
    $pilot.handoff.reader = 'json-utf8/1'
    Save-Fixture
    [IO.File]::WriteAllText($entry, '{"id":"vaw::broken"}')
    Assert-Case ((Read-Update $confirmed).Status -eq 'unavailable') 'Malformed record accepted.'
    Save-Fixture
    $taskRecord.assignments.Remove('codex')
    Save-Fixture
    Assert-Case ((Read-Update $confirmed).Status -eq 'unavailable') 'Missing recipient task accepted.'
    $taskRecord.assignments.codex = 'Check the participant status table in the supplied guide.'
    Save-Fixture

    # Independent coordinates for revision 1, including the relocated, extensionless task.
    $lines = [IO.File]::ReadAllLines($guide)
    $revision = 'a' * 40
    $retrieval = @{
        revision = $revision; epoch = 'grant-1'
        handoffSha256 = Get-FixtureDigest ([IO.File]::ReadAllText($entry))
        sectionSha256 = Get-FixtureDigest ($lines[21..41] -join "`n")
    }
    $evidence = @{
        revision = $revision; epoch = 'grant-1'; identity = $pilot.decision.id
        source = $taskRecord.evidence; sha256 = $taskRecord.decision.sha256
        payload = "$($pilot.decision.id) VAW@$revision clean $($pilot.decision.path)`ndelay #check-the-evidence L31-36`n$($lines[30..35] -join ' ')`n"
    }
    $withEvidence = @{ RepositoryPath=$folder; ResolveAccess={ $binding }; Retrieved=$evidence }
    Assert-Blocked { & $reader @withEvidence } '*both a grant and evidence*'
    $binding.retrieval = $retrieval
    Assert-Blocked { Read-Update $confirmed } '*both a grant and evidence*'
    $full = & $reader @withEvidence -Confirmed $offers.codex
    Assert-Case ($full.Status -ceq 'complete' -and
        ($full.Payload | ConvertFrom-Json).fields.evidence.Equals($evidence.payload)) 'Wrong retrieved payload.'
    $accepted = $full.Offer.Clone()
    $accepted.accepted = $true
    Assert-Case ((& $reader @withEvidence -Confirmed $accepted).Status -ceq 'delta') 'Current evidence was not reused.'
    $text = $evidence.payload
    foreach ($wrong in $text.Replace('L31-36', 'L30-35'), $text.Replace('six', 'ten'), ($text + '<!-- stale -->')) {
        $evidence.payload = $wrong
        Assert-Blocked { & $reader @withEvidence -Confirmed $accepted } '*delay evidence*'
    }
    $evidence.payload = $text
    foreach ($key in 'epoch','revision') {
        $previous = $retrieval[$key]
        $retrieval[$key] = if ($key -eq 'epoch') { 'grant-2' } else { 'b' * 40 }
        Assert-Blocked { & $reader @withEvidence -Confirmed $accepted } '*current source and grant*'
        $evidence[$key] = $retrieval[$key]
        $evidence.payload = $text.Replace($previous, $retrieval[$key])
        Assert-Case ((& $reader @withEvidence -Confirmed $accepted).Status -ceq 'complete') "Prior confirmation survived $key."
        $evidence[$key] = $retrieval[$key] = $previous
        $evidence.payload = $text
    }
    $probe.calls = 0
    $withEvidence.ResolveAccess = {
        if (++$probe.calls -eq 2) { [IO.File]::AppendAllText($entry, ' ') }
        $binding
    }
    Assert-Blocked { & $reader @withEvidence -Confirmed $accepted } '*retrieval handoff*'
    $binding.Remove('retrieval')
    Save-Fixture
    'PASS exact delay evidence, paired grant, epoch and revision changes, handoff recheck before return'

    [IO.File]::AppendAllText($guide, "`nAn unreviewed edit.`n")
    $fallback = Read-Update $confirmed
    Assert-Case ($fallback.Status -eq 'stale' -and !$fallback.Payload -and !$fallback.Offer) 'Stale context accepted.'
    $taskRecord.decision.sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
        [Text.Encoding]::UTF8.GetBytes([IO.File]::ReadAllText($guide).Replace("`r`n","`n"))))
    Save-Fixture
    Assert-Case ((Read-Update $offers.codex).Status -eq 'complete') 'Prior decision receipt survived a changed digest.'
    'PASS missing and unknown readers, stale fallback and changed decision'
}
finally {
    $actual = [IO.Path]::GetFullPath($folder)
    if ((Split-Path $actual) -ne $basePath -or (Split-Path $actual -Leaf) -cne $leaf) { throw 'Unsafe fixture cleanup.' }
    if (Test-Path -LiteralPath $actual) { Remove-Item -LiteralPath $actual -Recurse -Force }
}
