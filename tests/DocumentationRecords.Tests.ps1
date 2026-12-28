param(
    [string]$InfrastructureRoot = (Join-Path $PSScriptRoot '..'),
    [string]$CheckerScript = (Join-Path $PSScriptRoot '../scripts/checkdocs.ps1')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $InfrastructureRoot 'src/VoidAgent.Documentation/VoidAgent.Documentation.psm1') -Force
$base = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('/','\')
$fixture = Join-Path $base ('vaw-records-' + [Guid]::NewGuid().ToString('N'))
$selection = @{
    version = 1
    foundation = $true
    documents = @(
        # Deliberately select attempts before plans, and issues before findings.
        @{ kind = 'validations'; path = 'VALIDATIONS.md' }
        @{ kind = 'requirements'; path = 'VALIDATION_REQUIREMENTS.md' }
        @{ kind = 'issues'; path = 'ISSUES.md' }
        @{ kind = 'findings'; path = 'FINDINGS.md' }
        @{ kind = 'roadmap'; path = 'ROADMAP.md' }
    )
}
$documents = @{}
$documents['ROADMAP.md'] = @'
# Roadmap
<!-- vaw-tracking:1 -->
<!-- vaw:block id="W.1" -->
## Optional follow-up
**Work ID:** W.1
**Parent:** none
**Status:** planned
**Acceptance:** Readers can distinguish a retry from a duplicate.
**Child report:** none
<!-- vaw:end -->
'@
$documents['FINDINGS.md'] = @'
# Findings
## Original observation
**Status:** confirmed

<!-- vaw-tracking:1 -->
## Previously adopted
**Record ID:** F-0
**Scope:** sample
**Observation:** One packet is absent.
**Status:** open
**Evidence:** A gap at index 10.
**Disposition:** Check the sender.

<!-- vaw:block id="F-1" -->
## One retry
**Record ID:** F-1
**Scope:** sample
**Date:** 10/01/2026 11:45 +01:00
**Observation:** A retry appears twice.
**Status:** promoted
**Evidence:** Two output lines share one event ID.
**Disposition:** The deduplication rule forbids this.
**Investigation:** Replayed one input twice and checked the original trace.
**Outcome:** confirmed-defect
**Issue:** [Report](ISSUES.md#repeated-event)
<!-- vaw:end -->

<!-- vaw:block id="F-2" -->
## Different events
**Record ID:** F-2
**Scope:** sample
**Date:** 10/01/2026 12:00 +01:00
**Observation:** Two identical messages appear.
**Status:** dismissed
**Evidence:** The trace includes two input IDs.
**Disposition:** Each event gets its own entry.
**Investigation:** Compared IDs after replay.
**Outcome:** confirmed-behavior
<!-- vaw:end -->
'@
$documents['ISSUES.md'] = @'
# Issues
<!-- vaw-tracking:1 -->
<!-- vaw:block id="I-1" -->
## Repeated event
**Record ID:** I-1
**Scope:** sample
**Date:** 10/01/2026 12:10 +01:00
**Status:** confirmed
**Problem:** A retry duplicates an event.
**Severity:** high
**Trigger:** A retry arrives after the cache expires.
**Evidence:** Two rows for the same ID.
**Finding:** [Retry](FINDINGS.md#one-retry)
**Report:** [Expiration experiment](evidence.md#trace)
**Resolution:** pending
<!-- vaw:end -->
'@
$documents['VALIDATION_REQUIREMENTS.md'] = @'
# Validation requirements
<!-- vaw-tracking:1 -->
<!-- vaw:block id="R_1" -->
## Retries
**Record ID:** R_1
**Scope:** sample
**Date:** 10/01/2026 14:00 +02:00
**Target:** Event log
**Scenario:** Send one event twice after expiration.
**Expected:** One row.
**Expected failures:** Reject a retry with a changed body.
**Acceptance:** The log has one unchanged row for the ID.
<!-- vaw:end -->

<!-- vaw:block id="R_2" -->
## Distinct events
**Record ID:** R_2
**Scope:** sample
**Date:** 10/01/2026 14:00 +02:00
**Target:** Event log
**Scenario:** Send two events with unique IDs.
**Expected:** Two rows.
**Expected failures:** none
**Acceptance:** Each ID appears once.
<!-- vaw:end -->
'@
$documents['VALIDATIONS.md'] = @'
# Attempts
<!-- vaw-tracking:1 -->
<!-- vaw:block id="V-1" -->
## Initial attempt
**Record ID:** V-1
**Scope:** sample
**Date:** 10/01/2026 09:00 -03:00
**Requirement:** [Retries](VALIDATION_REQUIREMENTS.md#retries)
**Environment:** Synthetic logger on Linux
**Revision:** abc1234
**Tree state:** clean
**Seed:** 42
**Replay:** Run the retry fixture with an expired cache and seed 42.
**Expected:** One row.
**Actual:** Duplicate ID in rows 1 and 2.
**Evidence:** [Trace](evidence.md#trace)
**Result:** failed
**Gaps:** The second row violates deduplication.
<!-- vaw:end -->
'@
$documents['evidence.md'] = "# Trace`nA repeated ID appears after expiration."
$correction = @'
# History
<!-- vaw-tracking:1 -->
<!-- vaw:block id="H-1" -->
## Earlier trace
**Record ID:** H-1
**Scope:** sample
**Entry kind:** correction
**Date:** 11/01/2026 10:00 +00:00
**Work:** [Follow-up](ROADMAP.md#optional-follow-up)
**Corrects:** [Earlier claim](VALIDATIONS.md#initial-attempt)
**Summary:** The retry had a longer delay than stated.
**Reason:** The original clock was offset.
**Evidence:** [Trace](evidence.md#trace)
**Limitations:** The original run is preserved.
<!-- vaw:end -->
'@
$retry = @'
<!-- vaw:block id="V-2" -->
## Retry
**Record ID:** V-2
**Scope:** sample
**Date:** 10/01/2026 12:01 +00:00
**Requirement:** [Retries](VALIDATION_REQUIREMENTS.md#retries)
**Environment:** Synthetic logger on Linux
**Revision:** abc1235
**Tree state:** dirty
**Seed:** none
**Replay:** Repeat the expired cache fixture with a fixed ID and the new timeout.
**Expected:** One row.
**Actual:** Exactly one row and an unchanged payload.
**Evidence:** One row logged after two sends.
**Result:** passed
**Gaps:** none
<!-- vaw:end -->
'@
$newline = [Environment]::NewLine
$script:assertions = 0
function Write-Fixture([string]$name, [string]$value) {
    [IO.File]::WriteAllText((Join-Path $fixture $name), $value)
}
function Assert-Tracking([string]$errorText = '', [string]$state = 'failed', [int]$count = 1) {
    $result = Test-VoidAgentDocumentationTracking -RepositoryPath $fixture -Configuration $selection
    if ($errorText) {
        if ($result.Valid -or -not ($result.Errors -join ' ').Contains($errorText) -or $result.Coverage.Count) {
            throw "Expected '$errorText' and no coverage, got $($result.Errors -join ' | ')"
        }
    } else {
        if (-not $result.Valid) { throw "Unexpected error: $($result.Errors -join ' | ')" }
        $covered = @($result.Coverage | Where-Object RequirementId -CEQ 'R_1')
        $missing = @($result.Coverage | Where-Object RequirementId -CEQ 'R_2')
        if ($result.Coverage.Count -ne 2 -or $covered.Count -ne 1 -or $covered[0].State -cne $state -or
            $covered[0].AttemptCount -ne $count -or $missing.Count -ne 1 -or $missing[0].State -cne 'unattempted' -or
            $missing[0].AttemptCount -ne 0 -or $null -ne $missing[0].LatestDate) {
            throw "Coverage mismatch: $($result.Coverage | ConvertTo-Json -Compress)"
        }
    }
    $script:assertions++
}
function Assert-Changes([string]$name, [array]$cases) {
    foreach ($case in $cases) {
        if (-not $documents[$name].Contains($case[0])) { throw "Mutation missed $name / $($case[0])" }
        Write-Fixture $name $documents[$name].Replace($case[0], $case[1])
        Assert-Tracking $case[2]
    }
    Write-Fixture $name $documents[$name]
}
try {
    [void][IO.Directory]::CreateDirectory($fixture)
    foreach ($name in $documents.Keys) { Write-Fixture $name $documents[$name] }
    Assert-Tracking
    $selection.foundation = 'true'
    Assert-Tracking 'tracking.foundation must be a Boolean'
    $selection.foundation = $false
    Assert-Tracking 'requires tracking.foundation=true'
    $selection.foundation = $true
    $originalSelection = $selection.documents
    $selection.documents += @{kind = 'history'; path = 'HISTORY.md'}
    Write-Fixture 'HISTORY.md' $correction
    Assert-Tracking
    Write-Fixture 'HISTORY.md' $correction.Replace('VALIDATIONS.md#initial-attempt','VALIDATION_REQUIREMENTS.md#retries')
    Assert-Tracking
    $selection.documents = $originalSelection

    Assert-Changes 'FINDINGS.md' @(
        @('confirmed-behavior', 'dismissed', ''),
        @('confirmed-behavior', 'documented-limitation', ''),
        @('confirmed-behavior', 'confirmed', 'finding Outcome'),
        @('confirmed-defect', 'confirmed-behavior', 'finding Outcome'),
        @('confirmed-behavior', 'confirmed-defect', 'finding Outcome'),
        @('confirmed-behavior', ('confirmed-behavior' + $newline + '**Issue:** [Report](ISSUES.md#repeated-event)'), 'only a confirmed-defect'),
        @('**Investigation:**', '**Details:**', 'missing Investigation'),
        @('**Date:**', '**Other:**', 'Date must be'),
        @('Compared IDs after replay.', 'pending', 'Investigation requires'),
        @('Two output lines share one event ID.', 'none', 'Evidence requires'),
        @('ISSUES.md#repeated-event', 'ISSUES.md#missing', 'not a selected tracking entry'),
        @('<!-- vaw:end -->', '', 'nested tracking blocks'),
        @('<!-- vaw:block id="F-2" -->', '<!-- VAW:block id="F-2" -->', 'malformed tracking block marker'),
        @('<!-- vaw:block id="F-2" -->', ' <!-- vaw:block id="F-2" -->', 'malformed tracking block marker'),
        @('<!-- vaw:block id="F-2" -->', '<!-- vaw:block id="F-2" ', 'malformed tracking block marker'),
        @('id="F-2"', 'id="f-2"', 'block ID disagrees'),
        @('id="F-2"', 'id="!bad"', 'malformed tracking block marker'),
        @('## One retry', ($newline + '## One retry'), 'heading immediately'),
        @('## One retry', ('## One retry' + $newline + '## Nested entry'), 'heading immediately'),
        @('**Record ID:** F-2', '**Record ID:**F-2', 'exactly one Record ID'),
        @('**Record ID:** F-2', ('**Record ID:** F-2' + $newline + '**Work ID:** F-2'), 'exactly one Record ID'),
        @('**Record ID:** F-2', ('**Record ID:** F-2' + $newline + '**Record ID:** F-2'), 'duplicate field')
    )
    foreach ($outcome in @('pending','inconclusive')) {
        Write-Fixture 'FINDINGS.md' $documents['FINDINGS.md'].Replace('confirmed-behavior',$outcome).Replace('dismissed','open')
        Assert-Tracking
    }
    Write-Fixture 'FINDINGS.md' $documents['FINDINGS.md']
    Assert-Changes 'ISSUES.md' @(
        @('**Report:**', '**Other:**', 'missing Report'),
        @('[Expiration experiment](evidence.md#trace)', 'pending', 'Report requires'),
        @('**Trigger:**', '**Other:**', 'missing Trigger'),
        @('**Date:**', '**Other:**', 'Date must be'),
        @('high', 'unknown', 'invalid issue Severity'),
        @('confirmed', 'fixed', 'Resolution requires'),
        @('[Retry](FINDINGS.md#one-retry)', 'none', 'link back'),
        @('FINDINGS.md#one-retry', 'FINDINGS.md#different-events', 'promoted finding'),
        @('<!-- vaw:end -->', '', 'unterminated tracking block'),
        @('<!-- vaw:block id="I-1" -->', '', 'unmatched block end')
    )
    $issue = $documents['ISSUES.md']
    $other = $issue.Split('<!-- vaw-tracking:1 -->')[1].Replace('I-1','I-2').Replace('Repeated event','A second report')
    Write-Fixture 'ISSUES.md' ($issue + $newline + $other)
    Assert-Tracking 'link back'
    Write-Fixture 'ISSUES.md' ($issue + $newline + $other.Replace('[Retry](FINDINGS.md#one-retry)','none'))
    Assert-Tracking
    Write-Fixture 'ISSUES.md' $issue.Replace('<!-- vaw:block id="I-1" -->','').Replace('<!-- vaw:end -->','')
    Assert-Tracking 'marked issue report'
    Write-Fixture 'ISSUES.md' $issue
    Assert-Changes 'ROADMAP.md' @(
        @('id="W.1"', 'id="W.2"', 'block ID disagrees with Work ID'),
        @('W.1', 'R_1', 'duplicate identity')
    )
    Assert-Changes 'VALIDATION_REQUIREMENTS.md' @(
        @('**Acceptance:**', '**Other:**', 'missing Acceptance'),
        @('**Expected failures:**', '**Other:**', 'missing Expected failures'),
        @('**Expected failures:** none', '**Expected failures:** pending', 'Expected failures requires'),
        @('14:00 +02:00', '14:01 +02:00', 'attempt predates its requirement'),
        @('14:00 +02:00', '14:00 +15:00', 'Date must be'),
        @('<!-- vaw:block id="R_1" -->', '', 'requires explicit blocks')
    )
    Assert-Changes 'VALIDATIONS.md' @(
        @('**Requirement:**', '**Plan:**', 'missing Requirement'),
        @('[Retries](VALIDATION_REQUIREMENTS.md#retries)', 'R_1', 'one local entry link'),
        @('VALIDATION_REQUIREMENTS.md#retries', 'ISSUES.md#repeated-event', 'must target a validation requirement'),
        @('VALIDATION_REQUIREMENTS.md#retries', '../VALIDATION_REQUIREMENTS.md#retries', 'unsafe target'),
        @('VALIDATION_REQUIREMENTS.md#retries', '%2FVALIDATION_REQUIREMENTS.md#retries', 'unsafe target'),
        @('VALIDATION_REQUIREMENTS.md#retries', '\VALIDATION_REQUIREMENTS.md#retries', 'unsafe target'),
        @('VALIDATION_REQUIREMENTS.md#retries', 'VALIDATION_REQUIREMENTS.md#missing', 'not a selected tracking entry'),
        @('**Scope:** sample', '**Scope:** other', 'one record scope'),
        @('One row.', 'Two rows.', 'Expected differs'),
        @('09:00 -03:00', '08:59 -03:00', 'attempt predates its requirement'),
        @('**Result:** failed', '**Result:** passed', 'passed requires Gaps'),
        @('**Result:** failed', '**Result:** unknown', 'invalid validation Result'),
        @('The second row violates deduplication.', 'none', 'Gaps requires'),
        @('**Tree state:** clean', '**Tree state:** unknown', 'invalid Tree state'),
        @('**Seed:**', '**Other:**', 'missing Seed'),
        @('**Seed:** 42', '**Seed:** pending', 'Seed requires'),
        @('**Environment:**', '**Other:**', 'missing Environment'),
        @('**Replay:**', '**Other:**', 'missing Replay'),
        @('abc1234', 'pending', 'Revision requires'),
        @('[Trace](evidence.md#trace)', 'none', 'Evidence requires'),
        @('V-1', 'R_1', 'duplicate identity'),
        @('V-1', 'F-0', 'duplicate identity')
    )
    $first = $documents['VALIDATIONS.md']
    $both = $first + $newline + $retry
    Write-Fixture 'VALIDATIONS.md' $both
    Assert-Tracking -state passed -count 2
    Write-Fixture 'VALIDATIONS.md' $both.Replace('V-2','V-1')
    Assert-Tracking 'duplicate identity'
    Write-Fixture 'VALIDATIONS.md' $both.Replace('12:01','12:00')
    Assert-Tracking -state failed -count 2
    Write-Fixture 'VALIDATIONS.md' $both.Replace('passed','partial')
    Assert-Tracking 'Gaps requires'
    Write-Fixture 'VALIDATIONS.md' $both.Replace('passed','partial').Replace('**Gaps:** none','**Gaps:** Missing rejection test.')
    Assert-Tracking -state partial -count 2
    $reverse = '<!-- vaw-tracking:1 -->' + $newline + $retry + $newline + $first.Split('<!-- vaw-tracking:1 -->')[1]
    Write-Fixture 'VALIDATIONS.md' $reverse
    Assert-Tracking -state passed -count 2
    Write-Fixture 'VALIDATIONS.md' $reverse.Replace('12:01','12:00').Replace('failed','partial')
    Assert-Tracking -state partial -count 2
    foreach ($fence in @('~~~', ([string][char]96 * 3))) {
        $example = $fence + 'markdown' + $newline + $both + $newline + '<!-- vaw:block' + $newline + $fence + $fence[0]
        Write-Fixture 'VALIDATIONS.md' ($first + $newline + $example)
        Assert-Tracking
        Write-Fixture 'VALIDATIONS.md' ('<!-- vaw-tracking:1 -->' + $newline + $example)
        Assert-Tracking -state unattempted -count 0
    }
    $mixed = [regex]::Replace($first, '\r\n?|\n', [string][char]13).Replace('## Initial attempt', '##  Étude').Replace('**Date:**', ($newline + '**Date:**'))
    [IO.File]::WriteAllText((Join-Path $fixture 'VALIDATIONS.md'), $mixed, [Text.UTF8Encoding]::new($true))
    Assert-Tracking
    Write-Fixture 'VALIDATIONS.md' $first

    # Ordinary Markdown evidence links are checked by the combined CLI.
    & git -C $fixture init --quiet
    if ($LASTEXITCODE) { throw 'Could not initialize the disposable tracking repository.' }
    $config = Join-Path $fixture 'checkdocs.json'
    Write-Fixture 'checkdocs.json' (@{ tracking = $selection } | ConvertTo-Json -Depth 8)
    foreach ($broken in @($false, $true)) {
        if ($broken) { Write-Fixture 'evidence.md' '# Renamed' }
        $output = @(& pwsh -NoProfile -File $CheckerScript -RepositoryPath $fixture -ConfigPath $config -TrackingOnly 2>&1)
        if ($LASTEXITCODE -ne [int]$broken -or ($broken -and ($output -join ' ') -notlike '*missing anchor*')) {
            throw "Unexpected tracking CLI result: $output"
        }
        if (-not $broken -and (($output -join ' ') -notmatch 'R_1.*failed' -or ($output -join ' ') -notmatch 'R_2.*unattempted')) {
            throw "Missing CLI coverage: $output"
        }
        $script:assertions++
    }
    foreach ($file in $selection.documents) {
        if ([IO.File]::ReadAllText((Join-Path $fixture $file.path)) -cne $documents[$file.path]) {
            throw "Checking modified $($file.path)."
        }
    }
    $script:assertions++
    Write-Output "PASS: $script:assertions documentation record assertions"
} finally {
    $resolved = [IO.Path]::GetFullPath($fixture)
    if ((Split-Path $resolved) -ne $base -or (Split-Path $resolved -Leaf) -notmatch '^vaw-records-[0-9a-f]{32}$') {
        throw 'Unsafe fixture cleanup.'
    }
    if (Test-Path -LiteralPath $resolved -PathType Container) { Remove-Item -LiteralPath $resolved -Recurse -Force }
}
