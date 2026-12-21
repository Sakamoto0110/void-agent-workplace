#Requires -Version 7.2
# Verify the extractive answer independently of the Markdown parser and ranking code.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$DataLab,
    [Parameter(Mandatory)][string]$Snapshot
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$fixture = Join-Path $PSScriptRoot 'fixtures/search/holdout.json'
$root = Join-Path $Snapshot 'sources/vaw'
$revision = [IO.File]::ReadAllText((Join-Path $root 'revision.txt')).Trim()
$path = 'contracts/validation-workspace/shared-input-contract.md'
$lines = [IO.File]::ReadAllLines((Join-Path $root $path))
if ($lines -cnotcontains 'Contract ID: `void.validation-workspace/1`') { throw 'Missing contract.' }
$records = @(& $DataLab retrieve $Snapshot $fixture)
if ($LASTEXITCODE -or $records.Count -ne 2) { throw 'Expected one decision per language.' }

function Test-AnswerText([string]$Text, [string[]]$Fields) {
    $parts = $Text.TrimEnd().Split("`n")
    if ($parts.Count -ne 1 + 2 * $Fields.Count -or
        $parts[0] -cne "vaw::contract.validation-workspace.shared-input-contract VAW@$revision clean $path") {
        return $false
    }
    for ($i=0; $i -lt $Fields.Count; $i++) {
        if ($parts[1+2*$i] -cnotmatch '^(?<field>\w+) #(?<anchor>[a-z-]+) L(?<start>\d+)-(?<end>\d+)$') { return $false }
        $field = $Matches.field
        $first = [int]$Matches.start - 1
        $last = [int]$Matches.end - 1
        $anchor = $Matches.anchor
        if ($field -cne $Fields[$i] -or $first -lt 1 -or $last -lt $first -or $last -ge $lines.Length) { return $false }
        $heading = @($lines[0..$first] | Where-Object { $_ -match '^#+ ' })[-1]
        $expected = ($heading -replace '^#+ ','').ToLowerInvariant().Replace(' ', '-')
        if ($expected -cne $anchor) { return $false }
        $quote = $lines[$first..$last] -join ' '
        if ($quote -cne $parts[2+2*$i] -or $lines[$first-1].Trim() -or
            ($last+1 -lt $lines.Length -and $lines[$last+1].Trim())) { return $false }
        $claims = switch ($field) {
            'rule' { 'read-only', 'unlock that file', 'private copy', 'leaves the store untouched', 'evidence must report it' }
            'reason' { 'must not multiply bytes', 'same sealed content', 'owns only what it produces' }
            'qualification' { 'not a security boundary', 'a mismatch stops the mount', 'reported, not repaired', 'not valid' }
            default { throw 'Unknown claim.' }
        }
        foreach ($claim in $claims) { if (!$quote.Contains($claim)) { return $false } }
    }
    return $true
}

$answers = @($records | ForEach-Object { $_ | ConvertFrom-Json })
if (($answers.id -join ',') -cne 'private-test-edit-en,private-test-edit-pt') { throw 'Unexpected questions.' }
foreach ($answer in $answers) {
    $size = [Text.Encoding]::UTF8.GetByteCount($answer.record + $answer.expansion)
    if ($answer.path -cne $path -or $answer.revision -cne $revision -or $answer.rank -notin (1..5) -or
        $answer.budget -ne 1600 -or $size -gt $answer.budget -or $size + $answer.remaining -ne $answer.budget) {
        throw 'Source selection or cumulative budget failed.'
    }
    if (!(Test-AnswerText $answer.record @('rule','reason')) -or
        !(Test-AnswerText $answer.expansion @('qualification'))) { throw 'Unsupported extract.' }
    foreach ($bad in @(
        $answer.record.Replace('private copy','shared edit'),
        $answer.record.Replace('evidence must report it',''),
        $answer.record.Replace($revision, 'outdated'),
        ($answer.record + "Additional advice`n"),
        $answer.expansion
    )) {
        if (Test-AnswerText $bad @('rule','reason')) { throw 'Accepted an altered answer.' }
    }
    "PASS $($answer.id) source present, rank $($answer.rank), contract answer and caveat supported, altered answers withheld"
}
