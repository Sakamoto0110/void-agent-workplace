#Requires -Version 7.2
<#
.SYNOPSIS
Follows one Portuguese question from a clean review snapshot through two
offline recipient updates. The test owns a temporary Git repository.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$DataLab,
    [Parameter(Mandatory)][string]$Snapshot,
    [scriptblock]$Measure
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$sources = Join-Path $Snapshot 'sources/vaw'
$reader = Join-Path $repo 'tools/documentation/Get-Reinjection.ps1'
$fixture = Join-Path $PSScriptRoot 'fixtures/search/unseen.json'
$question = (Get-Content -LiteralPath $fixture -Raw | ConvertFrom-Json | Where-Object id -eq 'stale-chat-pt').query
$manifest = 'docs/search-scope.json'
$config = 'docs/checkdocs.json'
$policy = Get-Content -LiteralPath (Join-Path $repo $config) -Raw | ConvertFrom-Json -AsHashtable
$pilot = $policy.documentationPilot
$originalPath = $pilot.decision.path
$taskPath = "$($pilot.agentDirectory)/$($pilot.handoff.file)"
$head = git -C $repo rev-parse HEAD
if ($LASTEXITCODE -or $head -cne (Get-Content -LiteralPath (Join-Path $sources 'revision.txt') -Raw).Trim()) {
    throw 'Prepare a new search snapshot at the current VAW revision.'
}
$history = @{ receipts=@{}; previous=$null; grant=$null }
$epoch = 'grant-1'

function Get-Digest([string]$Text) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text)))
}
function Read-Text([string]$Path) {
    [IO.File]::ReadAllText($Path).Replace([string][char]13 + [char]10, [string][char]10)
}
function Invoke-SampleGit {
    git -C $checkout -c core.autocrlf=false -c core.hooksPath=$empty -c commit.gpgsign=false -c core.excludesFile=$empty/exclude `
        -c user.name=Workflow -c user.email=workflow@example.invalid @args
    if ($LASTEXITCODE) { throw "Sample Git operation failed at $($args[0])." }
}
function Save-Task([int]$Number) {
    $task.revision = $Number
    $task.decision.revision = $guideRevision
    $task.decision.source = "$($pilot.decision.path)#$($pilot.decision.anchor)"
    $task.evidence = "$($pilot.decision.path)#check-the-evidence"
    $task.decision.sha256 = Get-Digest $guide
    $task.assignments = @{
        codex = "Explain the display delay from the reviewed passage for task $Number."
        claude = "Check the observation limits against that passage for task $Number."
    }
    [IO.File]::WriteAllText((Join-Path $checkout $taskPath), ($task | ConvertTo-Json -Depth 8 -Compress))
}
function Assert-Rejected([scriptblock]$Operation, [string]$Pattern) {
    try { & $Operation | Out-Null }
    catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Replay unexpectedly succeeded. Expected $Pattern"
}

function Test-Stage([string]$Stage, [int]$Notices = 0) {
    if ($Stage -notin 'revoke','guide-only') {
        Invoke-SampleGit add -A
        Invoke-SampleGit commit -q -m $Stage
    }
    $revision = Invoke-SampleGit rev-parse HEAD
    if ((Invoke-SampleGit status --porcelain)) { throw 'Unexpected uncommitted sample change.' }
    if ($Stage -eq 'unrelated' -and (Invoke-SampleGit diff --name-only HEAD^ HEAD) -cne 'unrelated.txt') {
        throw 'Expected only the unrelated commit.'
    }
    $allowed = $Stage -ne 'revoke'
    $taskAllowed = $allowed -and $Stage -ne 'guide-only'
    $sectionHash = $null
    if ($allowed -and $Stage -notin 'absent','remove') {
        # The reviewed fixture is independent of both the FTS ranking and the returned evidence.
        $section = [regex]::Match($guide, '(?ms)^## Check the evidence\n.*?(?=^## |\z)').Value.TrimEnd()
        $sectionHash = Get-Digest $section
    }
    $request = @{
        stage=$Stage; revision=$revision; epoch=$epoch; allowed=$allowed
        taskAllowed=$taskAllowed; sectionSha256=$sectionHash
    }
    $json = $request | ConvertTo-Json -Compress | & $DataLab workflow $sandbox $fixture
    if ($LASTEXITCODE) { throw "Index comparison failed at $Stage." }
    $report = $json | ConvertFrom-Json -AsHashtable
    $evidence = $report.retrieved
    $report.Remove('retrieved')
    $report.origin = $head
    $report.section = ${evidence}?.source
    $report.guideRevision = if ($evidence) { $guideRevision }
    $report.taskRevision = if ($report.handoff) { $task.revision }
    $report.updates = @{}
    if ($report.notices -ne $Notices) { throw "Unexpected notices at $Stage." }
    # These counts refer to entries submitted to the passage extractor,
    # independently of the number of files opened to verify their digests.
    $expected = @{create=2; unrelated=0; stale=1; edit=1; move=2; replace=2; revoke=0; restore=1; remove=0}
    if ($expected.ContainsKey($Stage) -and $report.parsed -ne $expected[$Stage]) {
        throw "Unexpected incremental parse count at $Stage."
    }
    $texts = @{ query=$question }
    if ($evidence) {
        $texts.retrieval = $evidence.payload
        if (!$evidence.payload.Contains($expectedDelay) -or $evidence.source -cne "$($pilot.decision.path)#check-the-evidence") {
            throw "Wrong answer at $Stage."
        }
    }

    foreach ($client in 'codex','claude') {
        $binding = @{
            allowed=$allowed; scope='vaw'; installation='sample'; client=$client; conversation="existing-$client"
            authority=@{documentationTrackingConfiguration=$config}
            retrieval=@{
                revision=$revision; epoch=$epoch; sectionSha256=$sectionHash
                handoffSha256=if ($taskAllowed -and $evidence) { Get-Digest (Read-Text (Join-Path $checkout $taskPath)) }
            }
        }
        $options = @{ RepositoryPath=$checkout; ResolveAccess={ $binding }; Confirmed=$history.receipts[$client] }
        if (!$report.handoff) {
            if ($Stage -eq 'revoke') {
                Assert-Rejected { & $reader @options -Retrieved $history.previous } '*access is required*'
            } elseif ($Stage -eq 'guide-only') {
                Assert-Rejected { & $reader @options -Retrieved $evidence } '*Incomplete retrieval grant*'
            } elseif ($Stage -eq 'stale') {
                Assert-Rejected { & $reader @options -Retrieved $evidence } '*Unverified retrieval handoff*'
            } elseif ($Stage -eq 'remove') {
                Assert-Rejected { & $reader @options -Retrieved $history.previous } '*Incomplete retrieval grant*'
                # Even a resolver returning the last valid grant cannot recreate deleted evidence.
                $binding.retrieval = $history.grant
                try {
                    & $reader @options -Retrieved $history.previous | Out-Null
                    throw 'A removed guide was replayed.'
                } catch {
                    if ($_.Exception.GetBaseException() -isnot [IO.FileNotFoundException]) { throw }
                }
            }
            continue
        }
        if ($history.previous) {
            Assert-Rejected { & $reader @options -Retrieved $history.previous } '*current source and grant*'
        }
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $full = & $reader @options -Retrieved $evidence
        $completeMs = $timer.ElapsedMilliseconds
        $packet = $full.Payload | ConvertFrom-Json -AsHashtable
        if ($full.Status -cne 'complete' -or $packet.fields.evidence -cne $evidence.payload -or
            $packet.fields.next -cne $task.assignments[$client] -or $packet.revision -ne $task.revision -or
            $packet.decision.revision -ne $guideRevision -or $packet.decision.sha256 -cne $evidence.sha256) {
            throw "Incorrect $client update at $Stage."
        }
        # Simulate explicit retention, then check reconstruction field by field.
        $confirmed = $full.Offer.Clone()
        $confirmed.accepted = $true
        $history.receipts[$client] = $confirmed
        $options.Confirmed = $confirmed
        $timer.Restart()
        $delta = & $reader @options -Retrieved $evidence
        $deltaMs = $timer.ElapsedMilliseconds
        $patch = $delta.Payload | ConvertFrom-Json -AsHashtable
        if ($delta.Status -cne 'delta' -or $patch.reused.Count -ne 4 -or 'evidence' -cnotin $patch.reused) {
            throw "Failed to reuse confirmed evidence at $Stage."
        }
        foreach ($key in $patch.reused) { $patch.fields.Add($key, $packet.fields[$key]) }
        foreach ($key in $packet.fields.Keys) {
            if ($patch.fields[$key] -cne $packet.fields[$key]) { throw "Reconstruction failed for $key." }
        }
        $report.updates[$client] = @{completeMs=$completeMs; deltaMs=$deltaMs}
        $texts[$client] = $full.Payload
        $texts["$client-delta"] = $delta.Payload
    }
    if ($report.handoff) {
        $history.previous = $evidence
        $history.grant = $binding.retrieval
    }
    if ($Measure) { & $Measure $report $texts | Out-Null }
    "PASS $Stage at $revision, $($report.documents) entries, $($report.updates.Count) recipients"
}

foreach ($name in 'GIT_DIR','GIT_WORK_TREE','GIT_INDEX_FILE','GIT_OBJECT_DIRECTORY','GIT_COMMON_DIR') {
    if ([Environment]::GetEnvironmentVariable($name)) { throw "Use a shell without $name for this test." }
}
$sandbox = [IO.Directory]::CreateTempSubdirectory('vaw-workflow-').FullName
try {
    $checkout = [IO.Directory]::CreateDirectory((Join-Path $sandbox 'checkout')).FullName
    $empty = [IO.Directory]::CreateDirectory((Join-Path $sandbox 'empty')).FullName
    Invoke-SampleGit init -q -b test/doc-workflow "--template=$empty"
    $definition = Read-Text (Join-Path $repo $manifest)
    $entries = ($definition | ConvertFrom-Json).sources
    $files = @($manifest) + @($entries | Where-Object kind -ne 'pointer' | ForEach-Object path)
    foreach ($file in $files) {
        $target = [IO.Path]::GetFullPath($file, $checkout)
        if (!$target.StartsWith($checkout + [IO.Path]::DirectorySeparatorChar, [StringComparison]::Ordinal)) {
            throw 'Unexpected snapshot destination.'
        }
        $text = Read-Text (Join-Path $sources $file)
        if (!$text.Equals((Read-Text (Join-Path $repo $file)))) { throw "Snapshot mismatch for $file." }
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        if ($file -notin $originalPath,$taskPath) { [IO.File]::WriteAllText($target, $text) }
    }
    $guideRevision = 1
    $guide = Read-Text (Join-Path $sources $originalPath)
    $expectedDelay = 'every four seconds'
    $task = Read-Text (Join-Path $sources $taskPath) | ConvertFrom-Json -AsHashtable
    $guideFile = Join-Path $checkout $originalPath
    $configFile = Join-Path $checkout $config
    [IO.File]::WriteAllText($configFile, (Read-Text (Join-Path $repo $config)))
    Test-Stage absent 2
    [IO.File]::WriteAllText($guideFile, $guide)
    Save-Task 1
    Test-Stage create
    [IO.File]::WriteAllText((Join-Path $checkout 'unrelated.txt'), 'Outside the search manifest.')
    Test-Stage unrelated

    # These alternative polling intervals exist only in the isolated fixture.
    $guideRevision = 2
    $guide = $guide.Replace('**Revision:** 1','**Revision:** 2').Replace('every four seconds','every three seconds')
    $expectedDelay = 'every three seconds'
    [IO.File]::WriteAllText($guideFile, $guide)
    Test-Stage stale 1
    Save-Task 2
    Test-Stage edit

    $pilot.decision.path = 'docs/moved-listening.md'
    $moved = Join-Path $checkout $pilot.decision.path
    [IO.File]::Move($guideFile, $moved)
    [IO.File]::WriteAllText((Join-Path $checkout $manifest), $definition.Replace($originalPath, $pilot.decision.path))
    [IO.File]::WriteAllText($configFile, ($policy | ConvertTo-Json -Depth 30))
    Save-Task 3
    Test-Stage move

    $guideRevision = 3
    $guide = $guide.Replace('**Revision:** 2','**Revision:** 3').Replace('every three seconds','every nine seconds')
    $expectedDelay = 'every nine seconds'
    [IO.File]::WriteAllText($moved, $guide)
    Save-Task 4
    Test-Stage replace
    Test-Stage revoke
    $epoch = 'grant-2'
    Test-Stage guide-only
    Save-Task 5
    Test-Stage restore
    [IO.File]::Delete($moved)
    [IO.File]::Delete((Join-Path $checkout $taskPath))
    Test-Stage remove 2
}
finally {
    $owned = [IO.DirectoryInfo]::new($sandbox)
    if ($owned.Parent.FullName -cne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        !$owned.Name.StartsWith('vaw-workflow-') -or $owned.LinkTarget) { throw 'Unexpected test directory.' }
    # Git stores loose objects read-only on Windows.
    $objects = Join-Path $sandbox 'checkout/.git/objects'
    if ([IO.Directory]::Exists($objects)) {
        foreach ($file in Get-ChildItem -LiteralPath $objects -File -Recurse -ReadOnly) { $file.IsReadOnly = $false }
    }
    $owned.Delete($true)
}
