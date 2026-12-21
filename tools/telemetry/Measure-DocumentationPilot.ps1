#Requires -Version 7.2
<#
.SYNOPSIS
Replays one documentation lookup with a supplied question and visible answer.
.DESCRIPTION
Pass text in memory. Only counts, operation labels and timings enter the HTML.
The optional Python interpreter needs tiktoken and cached o200k_base ranks.
This replay performs no model call. Use a fresh report for each replay
or supply -Dashboard with a new -RunKey for the shared page.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][string]$RunId,
    [Parameter(Mandatory)][hashtable]$Turn,
    [Parameter(Mandatory)][string]$Question,
    [Parameter(Mandatory)][string]$Answer,
    [string]$RepositoryPath = '.',
    [string]$Python,
    [switch]$Dashboard,
    [string]$RunKey
)
$ErrorActionPreference = 'Stop'
if ($Dashboard) {
    . "$PSScriptRoot/Dashboard.ps1"
    $files = Get-DashboardFiles $Path $RunKey
    if ([IO.File]::Exists($files.Metrics)) { throw 'Use a new run key for a new replay.' }
} elseif (Test-Path -LiteralPath $Path) { throw 'Use a new report for a new replay.' }

function Get-Section([string]$Guide, [string]$Anchor) {
    $sections = @([regex]::Split($Guide, '(?m)(?=^## )') | Where-Object {
        ($_ -split "`n", 2)[0].ToLowerInvariant().Replace(' ', '-') -ceq "##-$Anchor"
    })
    if ($sections.Count -ne 1) { throw 'Expected one authorized section.' }
    $sections[0].TrimEnd()
}

$timer = [Diagnostics.Stopwatch]::StartNew()
$decision = & "$PSScriptRoot/../documentation/Resolve-Pilot.ps1" -RepositoryPath $RepositoryPath -IncludeText
$discovery = $timer.ElapsedMilliseconds
if ($decision.DecisionId -cne 'vaw::bridge-listening') { throw 'This replay is for the Bridge decision only.' }
$timer.Restart()
$passage = Get-Section $decision.Guide ($decision.Source.Split('#')[-1])
$selection = $timer.ElapsedMilliseconds
$timer.Restart()
$evidence = Get-Section $decision.Guide 'check-the-evidence'
$expansion = $timer.ElapsedMilliseconds
$timer.Restart()
$handoff = if ($decision.Handoff) { $decision.Handoff | ConvertTo-Json -Compress -Depth 6 }
$prepared = (@($decision.Lookup, $handoff, $passage, $evidence) | Where-Object { $_ }) -join "`n`n"
$assembly = $timer.ElapsedMilliseconds

# Local stage counts are independent. No raw text is passed as a process argument.
$counts = @{}
$tokenizer = $null
if ($Python) {
    $count = @'
import json, sys, tiktoken, tiktoken.load
def offline(*args, **kwargs):
    raise RuntimeError("Tokenizer ranks are not cached")
tiktoken.load.read_file = offline
enc = tiktoken.get_encoding("o200k_base")
texts = json.load(sys.stdin)
print(json.dumps({"version": tiktoken.__version__, "counts":
    {k: len(enc.encode_ordinary(v)) for k, v in texts.items() if v is not None}}))
'@
    try {
        $payloads = @{
            question = $Question; lookup = $decision.Lookup; handoff = $handoff
            decision = $passage; evidence = $evidence; prepared = $prepared; answer = $Answer
        }
        $OutputEncoding = [Text.UTF8Encoding]::new($false)
        $json = ($payloads | ConvertTo-Json -Compress) | & $Python -B -X utf8 -c $count 2>$null
        if ($LASTEXITCODE -ne 0) { throw 'Cannot tokenize locally.' }
        $measured = $json | ConvertFrom-Json -AsHashtable
        $tokenizer = "o200k_base · tiktoken $($measured.version)"
        $counts = $measured.counts
    } catch {
        Write-Warning 'Local tokenizer unavailable. Recording timings only.'
    }
}
$steps = @(
    @{ Id = 'question'; Name = 'Submitted question'; Tokens = $counts.question }
    @{ Id = 'lookup'; ParentId = 'question'; Name = 'Configured English lookup'; Tokens = $counts.lookup; Milliseconds = $discovery; Method = 'Includes source verification' }
    @{ Id = 'handoff'; ParentId = 'lookup'; Name = 'Agent handoff'; Tokens = $counts.handoff; Method = $decision.HandoffStatus }
    @{ Id = 'decision'; ParentId = 'lookup'; Name = 'Participant status table'; Tokens = $counts.decision; Milliseconds = $selection }
    @{ Id = 'evidence'; ParentId = 'decision'; Name = 'Evidence requirements'; Tokens = $counts.evidence; Milliseconds = $expansion }
    @{ Id = 'prepared'; ParentId = 'evidence'; Name = 'Assembled lookup'; Tokens = $counts.prepared; Milliseconds = $assembly }
    @{ Id = 'answer'; ParentId = 'prepared'; Name = 'Supplied visible answer'; Tokens = $counts.answer }
)
foreach ($step in $steps) {
    $step.Outcome = if ($step.Id -eq 'handoff' -and !$handoff) { 'Skipped' } else { 'Succeeded' }
}
$summary = @{
    Original = @{ Tokens = $counts.question; Method = 'Text only' }
    Prepared = @{ Tokens = $counts.prepared; Method = 'Assembled once' }
    Output = @{ Tokens = $counts.answer; Method = 'Answer only' }
}
$legend = "Local replay of decision v$($decision.Revision). Prepared input includes the lookup and selected passages. Client usage covers the wider implementation turn."
if (!$tokenizer) { $legend = 'Local tokenizer unavailable. Timings cover document processing. Client counters are independent.' }
& "$PSScriptRoot/Write-Report.ps1" -Path $Path -RunId $RunId -Turn $Turn -ObservedAt ([DateTimeOffset]::Now) `
    -Tokenizer $tokenizer -Legend $legend -Counts $summary -Steps $steps -Dashboard:$Dashboard -RunKey $RunKey
