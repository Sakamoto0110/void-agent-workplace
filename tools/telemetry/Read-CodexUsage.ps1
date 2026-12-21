#Requires -Version 7.0
<#
.SYNOPSIS
Reads cumulative Codex usage for one explicitly selected local JSONL turn.
.DESCRIPTION
Observations count distinct advances of the cumulative counters. They do
not identify requests. Cached input is already included in input. A partial
snapshot can be replaced by rereading the same turn after it completes.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][guid]$TurnId
)
$ErrorActionPreference = 'Stop'

function New-UnavailableUsage([string]$Reason) {
    [pscustomobject]@{
        InputTokens = $null
        CachedInputTokens = $null
        OutputTokens = $null
        Observations = 0
        Status = 'Unavailable'
        Reason = $Reason
    }
}

function Read-TurnWindow([IO.StreamReader]$Reader, [bool]$FromBeginning) {
    $baseline = $last = $null
    $started = $complete = $false
    $observations = 0
    $failure = 'Invalid or incomplete usage data.'
    while ($null -ne ($line = $Reader.ReadLine())) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if (!$line.TrimEnd().EndsWith('}')) {
            # A completed turn may still be entirely before this window.
            if (!$started -and !$FromBeginning) { return }
            return New-UnavailableUsage $failure
        }

        # Filter before indexing JSON. Never deserialize response items, messages
        # or tool results into PowerShell objects.
        if (!$line.Contains('"event_msg"') -or $line -cnotmatch '"type"\s*:\s*"event_msg"' -or
            $line -cnotmatch '"type"\s*:\s*"(?:token_count|task_started|task_complete)"') { continue }
        $document = [Text.Json.JsonDocument]::Parse($line)
        try {
            $root = $document.RootElement
            if ($root.GetProperty('type').GetString() -cne 'event_msg') { continue }
            $payload = $root.GetProperty('payload')
            $kind = $payload.GetProperty('type').GetString()
            if ($kind -cin 'task_started', 'task_complete') {
                $id = $payload.GetProperty('turn_id').GetGuid()
                if (!$started) {
                    if ($id -ne $TurnId) { continue }
                    if ($kind -cne 'task_started') {
                        if (!$FromBeginning) { return }
                        return New-UnavailableUsage 'Turn start not found.'
                    }
                    if ($null -eq $last) {
                        if (!$FromBeginning) { return }
                        return New-UnavailableUsage 'Missing usage baseline.'
                    }
                    $baseline = $last
                    $started = $true
                    continue
                }
                if ($id -ne $TurnId -or $kind -cne 'task_complete') {
                    return New-UnavailableUsage 'Ambiguous turn boundary.'
                }
                $complete = $true
                break
            }
            if ($kind -cne 'token_count') { continue }
            $info = $payload.GetProperty('info')
            if ($info.ValueKind -eq 'Null') { continue }
            $total = $info.GetProperty('total_token_usage')
            $current = @(
                $total.GetProperty('input_tokens').GetInt64()
                $total.GetProperty('cached_input_tokens').GetInt64()
                $total.GetProperty('output_tokens').GetInt64()
            )
            if (($current -lt 0).Count -or ($current -gt 9007199254740991).Count -or $current[1] -gt $current[0]) {
                return New-UnavailableUsage $failure
            }
            if ($started) {
                if ($current[0] -lt $last[0] -or $current[1] -lt $last[1] -or $current[2] -lt $last[2] -or
                    ($current[1] - $last[1]) -gt ($current[0] - $last[0])) {
                    return New-UnavailableUsage 'Inconsistent cumulative counters.'
                }
                if ($current[0] -ne $last[0] -or $current[1] -ne $last[1] -or $current[2] -ne $last[2]) {
                    $observations++
                }
            }
            $last = $current
        } finally {
            $document.Dispose()
        }
    }
    if (!$started) {
        if (!$FromBeginning) { return }
        return New-UnavailableUsage 'Turn start not found.'
    }
    if (!$observations) { return New-UnavailableUsage 'No usage advances observed.' }
    [pscustomobject]@{
        InputTokens = $last[0] - $baseline[0]
        CachedInputTokens = $last[1] - $baseline[1]
        OutputTokens = $last[2] - $baseline[2]
        Observations = $observations
        Status = $complete ? 'Complete' : 'Partial'
        Reason = $null
    }
}

# Align the window to a complete record before decoding UTF-8. The first
# byte may be in the middle of a multi-byte character or a long tool result.
function Set-WindowStart([IO.FileStream]$Stream, [long]$Offset) {
    if (!$Offset) { $Stream.Position = 0; return }
    $Stream.Position = $Offset - 1
    $buffer = [byte[]]::new(64KB)
    while (($count = $Stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
        $newline = [Array]::IndexOf($buffer, [byte]10, 0, $count)
        if ($newline -ge 0) {
            $Stream.Position -= $count - $newline - 1
            return
        }
    }
}

$stream = $null
$failure = 'Cannot read the local JSONL file.'
try {
    $provider = $drive = $null
    $file = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path, [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem' -or [IO.Path]::GetExtension($file) -ne '.jsonl' -or
        $file -match '^[\\/]{2}' -or [IO.DriveInfo]::new([IO.Path]::GetPathRoot($file)).DriveType -eq 'Network') {
        return New-UnavailableUsage $failure
    }
    $stream = [IO.File]::Open($file, 'Open', 'Read', [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
    $length = $stream.Length
    $window = 4MB
    $failure = 'Invalid or incomplete usage data.'
    do {
        $offset = [Math]::Max(0L, $length - $window)
        Set-WindowStart $stream $offset
        $reader = [IO.StreamReader]::new($stream, [Text.UTF8Encoding]::new($false, $true), $true, 64KB, $true)
        try {
            $result = Read-TurnWindow $reader ($offset -eq 0)
            if ($null -ne $result) { return $result }
        } finally {
            $reader.Dispose()
        }
        # A missing start or baseline may lie just outside this window.
        $window *= 2
    } while ($offset -gt 0)
} catch {
    # IO and parser exceptions can contain paths or source fragments.
    New-UnavailableUsage $failure
} finally {
    if ($null -ne $stream) { $stream.Dispose() }
}
