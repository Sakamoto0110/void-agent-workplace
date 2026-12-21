#Requires -Version 7.2
<#
.SYNOPSIS
Prepares a read-only context update for one existing conversation.
.DESCRIPTION
Offline laboratory. The trusted caller resolves current access on every call
and supplies only fields the recipient explicitly confirmed it still has.
The optional delay evidence requires a matching review in the current grant.
No session discovery, transport, checkpoint writes or client startup.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RepositoryPath,
    [Parameter(Mandatory)][scriptblock]$ResolveAccess,
    [hashtable]$Confirmed,
    [System.Collections.IDictionary]$Retrieved
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$useRetrieval = $PSBoundParameters.ContainsKey('Retrieved')

function Get-Fingerprint([string]$Text) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text)))
}

function Get-Recipient {
    $access = & $ResolveAccess
    if ($access -isnot [Collections.IDictionary] -or $access['allowed'] -isnot [bool] -or !$access.allowed) {
        throw 'Current documentation access is required.'
    }
    foreach ($key in 'scope','installation','client','conversation') {
        if ($access[$key] -isnot [string] -or $access[$key] -cnotmatch '^[a-zA-Z0-9_.-]{1,128}$') {
            throw "Invalid recipient $key."
        }
    }
    if ($access.client -cnotin 'codex','claude') { throw 'Unknown recipient client.' }
    $config = $access.authority.documentationTrackingConfiguration
    if ($config -isnot [string] -or [string]::IsNullOrWhiteSpace($config)) { throw 'Missing tracking configuration.' }
    $key = @([IO.Path]::GetFullPath($RepositoryPath),$config,$access.scope,
        $access.installation,$access.client,$access.conversation)
    if (($access.psbase.Keys -contains 'retrieval') -ne $useRetrieval) { throw 'Retrieval requires both a grant and evidence.' }
    $grant = $null
    if ($useRetrieval) {
        $grant = $access['retrieval']
        if ($grant -isnot [Collections.IDictionary] -or $null -eq $Retrieved) { throw 'Missing retrieval inputs.' }
        foreach ($field in 'revision','epoch','handoffSha256','sectionSha256') {
            if ($grant[$field] -isnot [string] -or [string]::IsNullOrWhiteSpace($grant[$field])) {
                throw 'Incomplete retrieval grant.'
            }
            $key += $grant[$field]
        }
        if ($grant.revision -cnotmatch '\A[0-9a-f]{40}\z') { throw 'Invalid retrieval revision.' }
    }
    @{
        Recipient = Get-Fingerprint (ConvertTo-Json -InputObject $key -Compress)
        Config = $config
        Scope = $access.scope
        Client = $access.client
        Grant = $grant
    }
}

function Get-DelayEvidence($Decision, $Grant) {
    if ($Decision.HandoffStatus -cne 'current' -or $Decision.DecisionId -cne 'vaw::bridge-listening' -or
        !$Decision.HandoffSha256.Equals($Grant.handoffSha256)) { throw 'Unverified retrieval handoff.' }
    $path = $Decision.Source.Split('#')[0]
    $source = "$path#check-the-evidence"
    $pins = @{ identity=$Decision.DecisionId; source=$source; sha256=$Decision.Sha256
        revision=$Grant.revision; epoch=$Grant.epoch }
    if (!$source.Equals($Decision.Handoff.evidence)) { throw 'Wrong evidence reference in the current task.' }
    foreach ($name in $pins.Keys) {
        if ($Retrieved[$name] -isnot [string] -or !$pins[$name].Equals($Retrieved[$name])) {
            throw 'Retrieved evidence does not match the current source and grant.'
        }
    }

    # Reconstruct this pilot's one reviewed field from the authorized guide.
    # Neither a location nor markup in the supplied payload is a read instruction.
    $lines = $Decision.Guide.Split("`n")
    $headings = @(for ($i = 0; $i -lt $lines.Length; $i++) {
        if ($lines[$i] -eq '## Check the evidence') { $i }
    })
    if ($headings.Count -ne 1) { throw 'Missing or ambiguous evidence section.' }
    $start = $headings[0]
    $end = $start + 1
    while ($end -lt $lines.Length -and $lines[$end] -notmatch '^ {0,3}#{1,6}[ \t]+') { $end++ }
    while ([string]::IsNullOrWhiteSpace($lines[$end - 1])) { $end-- }
    $section = [string]::Join("`n", $lines, $start, ($end - $start))
    if (!(Get-Fingerprint $section).Equals($Grant.sectionSha256)) { throw 'Unreviewed evidence section.' }

    $paragraphs = @(for ($i = $start + 1; $i -lt $end;) {
        if ([string]::IsNullOrWhiteSpace($lines[$i])) { $i++; continue }
        $first = $i
        while ($i -lt $end -and ![string]::IsNullOrWhiteSpace($lines[$i])) { $i++ }
        $text = $lines[$first..($i - 1)].Trim() -join ' '
        if ($text.Contains('refresh delay')) {
            "$($pins.identity) VAW@$($pins.revision) clean $path`ndelay #check-the-evidence L$($first + 1)-$i`n$text`n"
        }
    })
    if ($paragraphs.Count -ne 1 -or $Retrieved['payload'] -isnot [string] -or
        !$paragraphs[0].Equals($Retrieved['payload'])) { throw 'Invalid or ambiguous delay evidence.' }
    return $paragraphs[0]
}

$route = Get-Recipient
$pilotArgs = @{ RepositoryPath=$RepositoryPath; ConfigPath=$route.Config; ScopeId=$route.Scope; IncludeText=$true }
$decision = & "$PSScriptRoot/Resolve-Pilot.ps1" @pilotArgs
if ($useRetrieval) { $evidence = Get-DelayEvidence $decision $route.Grant }
if ($decision.HandoffStatus -cne 'current') {
    if ((Get-Recipient).Recipient -cne $route.Recipient) { throw 'Recipient changed during preparation.' }
    return [pscustomobject]@{
        Status = $decision.HandoffStatus
        Payload = $null
        Offer = $null
        Fallback = "Read $($decision.Source) at revision $($decision.Revision). Verify the reader and regenerate the handoff."
    }
}

$task = $decision.Handoff
$sections = @([regex]::Split($decision.Guide, '(?m)(?=^## )') | Where-Object {
    $heading = ($_ -split "`n", 2)[0]
    $heading.StartsWith('## ') -and $heading.Substring(3).ToLowerInvariant().Replace(' ', '-') -ceq $decision.Source.Split('#')[-1]
})
if ($sections.Count -ne 1) { throw 'Resolve the selected section in the current guide.' }
$next = if ($task.Contains('assignments')) { $task.assignments[$route.Client] } else { $task.next }
$context = [ordered]@{
    goal = $task.goal
    scope = $task.scope
    constraints = $task.constraints
    decision = $sections[0].TrimEnd()
    completed = $task.completed
    evidence = if ($useRetrieval) { $evidence } else { $task.evidence }
    open = $task.open
    next = $next
}

# A matching recipient and decision allow field-by-field reuse across task edits.
# A delivery acknowledgement never confirms retention of any field.
$base = Get-Fingerprint (ConvertTo-Json -Compress -InputObject @(
    $route.Recipient, $decision.DecisionId, $decision.Source, $decision.Revision, $decision.Sha256, $task.id))
$known = @{}
if ($Confirmed -and $Confirmed['accepted'] -is [bool] -and $Confirmed.accepted -and
    $Confirmed['basis'] -is [string] -and $Confirmed.basis -ceq $base -and
    ($Confirmed['revision'] -is [long] -or $Confirmed['revision'] -is [int]) -and
    $Confirmed.revision -gt 0 -and $Confirmed.revision -le $task.revision -and
    $Confirmed['fields'] -is [Collections.IDictionary]) {
    $known = $Confirmed.fields
}

$values = [ordered]@{}
$hashes = @{}
$reused = [Collections.Generic.List[string]]::new()
foreach ($field in $context.Keys) {
    $hashes[$field] = Get-Fingerprint $context[$field]
    if ($field -notin 'scope','constraints','open','next' -and
        $known[$field] -is [string] -and $known[$field] -ceq $hashes[$field]) {
        $reused.Add($field)
    } else {
        $values[$field] = $context[$field]
    }
}
$mode = if ($reused.Count) { 'delta' } else { 'complete' }
$payload = [ordered]@{
    mode = $mode
    decision = $task.decision
    task = $task.id
    revision = $task.revision
    reused = $reused.ToArray()
    fields = $values
}
$current = Get-Recipient
if ($current.Recipient -cne $route.Recipient) { throw 'Recipient changed during preparation.' }
if ($useRetrieval) {
    $review = & "$PSScriptRoot/Resolve-Pilot.ps1" @pilotArgs
    if (!$evidence.Equals((Get-DelayEvidence $review $current.Grant))) { throw 'Evidence changed during preparation.' }
}
[pscustomobject]@{
    Status = $mode
    Payload = ConvertTo-Json -InputObject $payload -Depth 6 -Compress
    Offer = @{ basis = $base; revision = $task.revision; fields = $hashes }
    Fallback = $null
}
