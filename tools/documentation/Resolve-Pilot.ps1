#Requires -Version 7.2
# Resolve one configured decision. This reader never enumerates files or calls Bridge.
[CmdletBinding()]
param(
    [string]$RepositoryPath = '.',
    [switch]$IncludeText,
    [string]$ConfigPath = 'docs/checkdocs.json',
    [string]$ScopeId = 'vaw'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RepositoryPath)

function Read-PilotText([string]$RelativePath) {
    # Only ordinary, durable paths under the selected checkout are eligible.
    $path = $root
    foreach ($part in $RelativePath.Split('/')) {
        if ($part -notmatch '^[a-z0-9_-]([a-z0-9_. -]*[a-z0-9_-])?$' -or $part -in 'node_modules','bin','obj') {
            throw "Invalid pilot path: $RelativePath"
        }
        $path = Join-Path $path $part
    }
    for ($item = $path; $item; $item = [IO.Path]::GetDirectoryName($item)) {
        if ([IO.File]::GetAttributes($item) -band [IO.FileAttributes]::ReparsePoint) {
            throw "Linked pilot path: $RelativePath"
        }
    }
    return [IO.File]::ReadAllText($path, [Text.UTF8Encoding]::new($false, $true)).Replace("`r`n", "`n")
}

$pilot = (Read-PilotText $ConfigPath | ConvertFrom-Json -AsHashtable).documentationPilot
$decision = $pilot.decision
if ($ScopeId -cnotmatch '^[a-z0-9][a-z0-9-]*$' -or $pilot.scope -cne $ScopeId -or
    $pilot.default -cne 'exclude' -or $decision.content -cne 'include') {
    throw 'The selected scope requires an included decision and default exclusion.'
}
$guide = Read-PilotText $decision.path
$ids = [regex]::Matches($guide, '(?m)^\*\*Document ID:\*\* ([a-z0-9-]+)$')
$revisions = [regex]::Matches($guide, '(?m)^\*\*Revision:\*\* ([1-9][0-9]*)$')
$anchors = @([regex]::Matches($guide, '(?m)^## (.+)$') | ForEach-Object {
    $_.Groups[1].Value.ToLowerInvariant().Replace(' ', '-')
})
if ($ids.Count -ne 1 -or $revisions.Count -ne 1 -or
    "$($pilot.scope)::$($ids[0].Groups[1].Value)" -cne $decision.id -or
    @($anchors -ceq $decision.anchor).Count -ne 1) {
    throw "Check the decision identity, revision and heading in $($decision.path)."
}
$revision = [long]$revisions[0].Groups[1].Value
$source = "$($decision.path)#$($decision.anchor)"
$digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($guide)))

$status = 'unavailable'
$handoff = $null
if ($pilot.handoff.content -ceq 'include') {
    try {
        if ($pilot.handoff.reader -cne 'json-utf8/1') { throw 'No supported handoff reader.' }
        $json = Read-PilotText "$($pilot.agentDirectory)/$($pilot.handoff.file)"
        $schema = Join-Path $PSScriptRoot '../../schemas/documentation/agent-handoff.schema.json'
        if (!(Test-Json -Json $json -SchemaFile $schema -ErrorAction Stop)) { throw 'Invalid task record.' }
        $record = $json | ConvertFrom-Json -AsHashtable
        $pin = $record.decision
        foreach ($field in 'goal','scope','constraints','completed','evidence','open','next') {
            if ($record[$field] -isnot [string] -or [string]::IsNullOrWhiteSpace($record[$field])) {
                throw "Missing handoff field: $field"
            }
        }
        if ($record.id.StartsWith($ScopeId + '::', [StringComparison]::Ordinal) -and
            $record.revision -is [long] -and $record.revision -gt 0 -and
            $pilot.handoff.id -ceq $record.id -and $decision.id -ceq $pin.id -and
            $source -ceq $pin.source -and $pin.revision -is [long] -and
            $revision -eq $pin.revision -and $digest -eq $pin.sha256) {
            $status = 'current'
            $handoff = $record
        } else {
            $status = 'stale'
        }
    } catch {
        # The handoff is optional. An unreadable record cannot replace the guide.
        Write-Verbose "Handoff unavailable. Read $source."
    }
}
$result = [ordered]@{
    DecisionId = $decision.id
    Revision = $revision
    Source = $source
    Sha256 = $digest
    HandoffStatus = $status
    Handoff = $handoff
}
if ($IncludeText) {
    # Return the same in-memory version that passed the identity and digest checks.
    $result.Lookup = $pilot.question
    $result.Guide = $guide
    if ($status -ceq 'current') {
        $result.HandoffSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($json)))
    }
}
[pscustomobject]$result
