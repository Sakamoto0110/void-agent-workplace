#Requires -Version 7.0
<#
.SYNOPSIS
Writes one self-contained usage snapshot from supplied counts. No client access.
.EXAMPLE
./tools/telemetry/Write-Report.ps1 -Path $report -RunId 'Pilot 01' -ObservedAt $time -Tokenizer 'o200k_base' -Counts @{ Original = 28; Prepared = 172; Output = 51 } -Steps @(@{ Id = 'Q01'; Name = 'Lookup'; Tokens = 144; Milliseconds = 42 })
.DESCRIPTION
Counts are optional. Supply a number for local counts, or a hashtable with
Tokens and Source (Counted, Reported or Estimated). Steps add Name and optional
Milliseconds and require a stable Id. Use a short operation label without
message text. Send new measurements through one writer per report. Replaying
an identical step is safe. Give retries their own IDs. Counts are the latest
run values for each field, never sums computed from the steps.
Turn accepts Id, Client, Revision, optional Model, Requests and Usage.
Usage is a turn snapshot. Requests are individual calls with stable IDs.
Their totals are alternative views of the same activity. See tools/README.md.
Use -Dashboard -RunKey pilot-01 to keep a shared local HTML page and
write only changed run measurements. Use one writer per dashboard.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][ValidateLength(1,100)][string]$RunId,
    [Parameter(Mandatory)][DateTimeOffset]$ObservedAt,
    [string]$Tokenizer,
    [ValidateLength(1,180)][string]$Legend,
    [hashtable]$Counts = @{},
    [hashtable]$Turn,
    [hashtable[]]$Steps = @(),
    [switch]$Dashboard,
    [string]$RunKey
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Dashboard.ps1"
$file = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
if ([IO.Path]::GetExtension($file) -ne '.html') { throw 'Choose an .html destination.' }
$template = Join-Path $PSScriptRoot 'report.html'
if ($file -eq $template) { throw 'Choose a destination outside the report template.' }
$marker = '<script type="application/json" id="snapshot">'
$prior = $null
if ($Dashboard) {
    $files = Get-DashboardFiles $Path $RunKey
    if ([IO.File]::Exists($files.Metrics)) {
        $prior = Read-DashboardJson $files.Metrics | ConvertFrom-Json -AsHashtable
    }
} elseif ($RunKey) {
    throw 'Use -Dashboard with -RunKey.'
} elseif ([IO.File]::Exists($file)) {
    $previous = [IO.File]::ReadAllText($file)
    $slot = [regex]::Match($previous, [regex]::Escape($marker) + '(.+?)</script>')
    if (!$slot.Success) { throw 'Expected a standalone telemetry report.' }
    $prior = $slot.Groups[1].Value | ConvertFrom-Json -AsHashtable
    if (!$prior) { throw 'Expected a standalone telemetry report.' }
}
if ($prior) {
    if ($prior.run -cne $RunId -or $prior.version -ne 1) {
        throw 'Choose a new file for a different run.'
    }
    if ($prior.tokenizer -and $Tokenizer -and $prior.tokenizer -cne $Tokenizer) {
        throw 'Choose a separate report for a different tokenizer.'
    }
    if (!$Tokenizer) { $Tokenizer = $prior.tokenizer }
    if (!$Legend -and $prior.legend) { $Legend = $prior.legend }
    if ($ObservedAt -lt [DateTimeOffset]$prior.observed) { throw 'The report already has a newer observation.' }
}

function Read-CountValue($Value) {
    if ($null -eq $Value) { return $null }
    if (($Value -isnot [int] -and $Value -isnot [long]) -or $Value -lt 0 -or $Value -gt 9007199254740991) {
        throw 'Counts and milliseconds must be nonnegative safe integers.'
    }
    return $Value
}

function Get-ReportMetric($Value) {
    if ($Value -isnot [Collections.IDictionary]) { $Value = @{ Tokens = $Value } }
    $tokens = Read-CountValue $Value.Tokens
    $kind = $Value.Source ?? 'Counted'
    if ($kind -cnotin 'Counted', 'Reported', 'Estimated') { throw 'Invalid measurement source.' }
    if ($null -eq $tokens) { $kind = 'Unavailable' }
    if ($kind -eq 'Counted' -and !$Tokenizer) { throw 'Identify the tokenizer for local counts.' }
    $metric = [ordered]@{ tokens = $tokens; source = $kind }
    if ($Value.Method) {
        if ($Value.Method -isnot [string] -or $Value.Method.Length -gt 100) { throw 'Use a short method or gap label.' }
        $metric.method = $Value.Method
    }
    return $metric
}

function Confirm-Id($Id) {
    if ($Id -isnot [string] -or $Id -cnotmatch '\A[A-Za-z0-9._-]{1,64}\z') { throw 'Invalid observation ID.' }
}

function Read-Usage($Counter) {
    $values = [ordered]@{}
    foreach ($key in 'inputTokens','cachedInputTokens','outputTokens') {
        $values[$key] = Read-CountValue $Counter.$key
    }
    if ($null -ne $values.cachedInputTokens -and
        ($null -eq $values.inputTokens -or $values.cachedInputTokens -gt $values.inputTokens)) {
        throw 'Cached input must be part of input.'
    }
    return $values
}

$turns = [Collections.Generic.List[object]]::new()
foreach ($previousTurn in $prior.turns) { $turns.Add($previousTurn) }
if ($Turn) {
    Confirm-Id $Turn.Id
    Confirm-Id $Turn.Client
    Confirm-Id $Turn.Revision
    if ($Turn.Model) { Confirm-Id $Turn.Model }
    $current = $turns | Where-Object id -CEQ $Turn.Id
    if (!$current) {
        $current = [ordered]@{
            id = $Turn.Id; client = $Turn.Client; model = [string]$Turn.Model; revision = $Turn.Revision
            requests = @(); usage = $null
        }
        $turns.Add($current)
    } elseif ($current.client -cne $Turn.Client -or $current.revision -cne $Turn.Revision -or
        ($Turn.Model -and $current.model -cne $Turn.Model)) {
        throw 'Inconsistent turn identity.'
    }
    $calls = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($request in $current.requests) { $calls.Add($request.id, $request) }
    foreach ($request in $Turn.Requests) {
        Confirm-Id $request.Id
        $call = Read-Usage $request
        $call.id = $request.Id
        $call.attempt = 1
        if ($request.RetryOf) {
            Confirm-Id $request.RetryOf
            if (!$calls.ContainsKey($request.RetryOf)) { throw 'Unknown prior attempt.' }
            $call.retryOf = $request.RetryOf
            $call.attempt = 1 + $calls[$call.retryOf].attempt
        }
        if ($calls.ContainsKey($call.id)) {
            $priorCall = $calls[$call.id]
            foreach ($key in 'inputTokens','cachedInputTokens','outputTokens','retryOf') {
                if ($priorCall[$key] -cne $call[$key]) { throw 'Conflicting request ID.' }
            }
        } else {
            $calls.Add($call.id, $call)
            $current.requests += $call
        }
    }
    if ($Turn.Usage) {
        $usage = Read-Usage $Turn.Usage
        $usage.status = $Turn.Usage.Status
        $usage.observations = Read-CountValue $Turn.Usage.Observations
        if ($usage.status -isnot [string] -or $usage.status -cnotin 'Partial','Complete','Unavailable') { throw 'Invalid turn status.' }
        if ($usage.status -eq 'Unavailable' -and ($null -ne $usage.inputTokens -or $null -ne $usage.outputTokens)) {
            throw 'Unavailable counters must be empty.'
        }
        if ($usage.status -eq 'Unavailable') {
            $usage.reason = 'No usable counters for this turn.'
            if ($Turn.Usage.Reason -is [string] -and $Turn.Usage.Reason.Length -in 1..100) {
                $usage.reason = $Turn.Usage.Reason
            }
        }
        if ($current.usage -and $current.usage.status -ne 'Unavailable') {
            foreach ($key in 'inputTokens','cachedInputTokens','outputTokens','observations') {
                if ($usage[$key] -lt $current.usage[$key] -or
                    ($current.usage.status -eq 'Complete' -and $usage[$key] -ne $current.usage[$key])) {
                    throw 'Usage cannot regress or change after completion.'
                }
            }
            if ($current.usage.status -eq 'Complete' -and $usage.status -ne 'Complete') { throw 'Turn already complete.' }
        }
        $current.usage = $usage
    }
    $current.observed = $ObservedAt.ToUnixTimeMilliseconds()
}

$history = [Collections.Generic.List[object]]::new()
$seen = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
foreach ($entry in $prior.steps) {
    $seen.Add($entry.id, $entry)
    $history.Add($entry)
}
foreach ($step in $Steps) {
    Confirm-Id $step.Id
    if ($step.Name -isnot [string] -or [string]::IsNullOrWhiteSpace($step.Name) -or $step.Name.Length -gt 100) {
        throw 'Give each observation an ID and a short operation label.'
    }
    $metric = Get-ReportMetric $step
    $metric.id = [string]$step.Id
    $metric.name = [string]$step.Name
    $metric.ms = Read-CountValue $step.Milliseconds
    if ($Turn) { $metric.turn = $current.id }
    if ($step.RequestId) {
        Confirm-Id $step.RequestId
        if (!$Turn -or !$calls.ContainsKey($step.RequestId)) { throw 'Unknown request for step.' }
        $metric.request = $step.RequestId
    }
    if ($step.ParentId) {
        Confirm-Id $step.ParentId
        if (!$seen.ContainsKey($step.ParentId) -or $seen[$step.ParentId].turn -cne $metric.turn) {
            throw 'Unknown parent in this turn.'
        }
        $metric.parent = $step.ParentId
    }
    if ($step.Outcome) {
        if ($step.Outcome -isnot [string] -or $step.Outcome -cnotin 'Succeeded','Failed','Interrupted','Skipped','Unavailable') { throw 'Invalid outcome.' }
        $metric.outcome = $step.Outcome
    }
    if ($seen.ContainsKey($metric.id)) {
        foreach ($field in ($metric.Keys + @('turn','request','parent','outcome','method'))) {
            if ($seen[$metric.id][$field] -cne $metric[$field]) { throw 'Conflicting observation ID.' }
        }
        continue
    }
    $metric.time = $ObservedAt.ToUnixTimeMilliseconds()
    $seen.Add($metric.id, $metric)
    $history.Add($metric)
}
$data = [ordered]@{
    version = 1
    run = $RunId
    observed = $ObservedAt.ToString('o')
    tokenizer = $Tokenizer
    legend = $Legend
    turns = $turns.ToArray()
    steps = $history.ToArray()
}
foreach ($key in 'original','prepared','output') {
    $data[$key] = if ($Counts.ContainsKey($key)) { Get-ReportMetric $Counts[$key] }
        elseif ($prior) { $prior[$key] }
        else { Get-ReportMetric $null }
}
$json = ConvertTo-Json -InputObject $data -Depth 7 -Compress -EscapeHandling EscapeHtml
if ($Dashboard) {
    Save-DashboardRun $files $json
    return
}
$source = [IO.File]::ReadAllText($template)
if (!$source.Contains($marker + '{}</script>')) { throw 'Missing report template slot.' }
$page = $source.Replace($marker + '{}</script>', $marker + $json + '</script>')
Write-TelemetryFile $file $page
Get-Item -LiteralPath $file
