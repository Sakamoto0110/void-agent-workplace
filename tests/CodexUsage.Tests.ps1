#Requires -Version 7.2
$ErrorActionPreference = 'Stop'
$adapter = Join-Path $PSScriptRoot '../tools/telemetry/Read-CodexUsage.ps1'
$path = Join-Path ([IO.Path]::GetTempPath()) ("private-fixture-$([guid]::NewGuid()).jsonl")
$turn = [guid]::NewGuid()
$other = [guid]::NewGuid()
$report = "$path.html"
$tools = Join-Path $PSScriptRoot '../tools/telemetry'

function New-FixtureEvent([hashtable]$Payload) {
    [ordered]@{ timestamp = '2026-01-01T00:00:00Z'; type = 'event_msg'; payload = $Payload } |
        ConvertTo-Json -Depth 8 -Compress
}

function New-FixtureCounter($Inputs, $Cached, $Outputs) {
    New-FixtureEvent @{
        type = 'token_count'
        info = @{
            total_token_usage = @{
                input_tokens = $Inputs
                cached_input_tokens = $Cached
                output_tokens = $Outputs
            }
            last_token_usage = @{ input_tokens = 777 }
        }
    }
}

function Assert-Usage($Status, $Inputs = $null, $Cached = $null, $Outputs = $null, $Observations = 0) {
    $result = @(& $adapter -Path $path -TurnId $turn *>&1)
    if ($result.Count -ne 1 -or ($result | ConvertTo-Json -Depth 8) -match 'private-fixture') {
        throw 'Unexpected output or content leak.'
    }
    $usage = $result[0]
    if ($usage.Status -cne $Status -or $Inputs -ne $usage.InputTokens -or $Cached -ne $usage.CachedInputTokens -or
        $Outputs -ne $usage.OutputTokens -or $Observations -ne $usage.Observations -or
        [bool]$usage.Reason -ne ($Status -eq 'Unavailable')) {
        throw "Unexpected usage for expected status $Status at line $($MyInvocation.ScriptLineNumber)."
    }
}

$start = New-FixtureEvent @{ type = 'task_started'; turn_id = $turn }
$end = New-FixtureEvent @{ type = 'task_complete'; turn_id = $turn; last_agent_message = 'private-fixture' }
$before = New-FixtureCounter 100 40 20
$first = New-FixtureCounter 120 55 22
$second = New-FixtureCounter 150 70 30
$empty = New-FixtureEvent @{ type = 'token_count'; info = $null }
$history = @(
    (New-FixtureEvent @{ type = 'task_started'; turn_id = $other })
    (New-FixtureCounter 90 30 10)
    $before
    (New-FixtureEvent @{ type = 'task_complete'; turn_id = $other })
    $empty
    $start
)

try {
    Assert-Usage Unavailable
    [IO.File]::WriteAllLines($path, [string[]]@($start, $first, $end))
    Assert-Usage Unavailable
    [IO.File]::WriteAllLines($path, [string[]]@($before, $first))
    Assert-Usage Unavailable
    [IO.File]::WriteAllLines($path, [string[]]($history + @($empty, $before, $end)))
    Assert-Usage Unavailable

    $partial = $history + @(
        $before
        $first
        $first
        $empty
        (New-FixtureEvent @{ type = 'agent_message'; message = 'private-fixture'; example = 'token_count' })
        '{"type":"response_item","payload":{"type":"token_count","info":"private-fixture"}}'
        $second
    )
    [IO.File]::WriteAllLines($path, [string[]]$partial)
    Assert-Usage Partial 50 30 10 2
    Assert-Usage Partial 50 30 10 2
    $context = @{ Id = $turn.ToString(); Client = 'Codex'; Revision = 'fixture' }
    & "$tools/Measure-DocumentationPilot.ps1" -Path $report -RunId 'T13' -Turn $context -RepositoryPath (Join-Path $PSScriptRoot '..') `
        -Question 'private-fixture input' -Answer 'private-fixture output' | Out-Null
    $update = @{ Path = $report; SessionPath = $path; TurnId = $turn }
    if ((& "$tools/Update-CodexReport.ps1" @update) -ne 'Partial') { throw 'Expected partial update.' }
    $original = (Get-FileHash -LiteralPath $report).Hash
    & "$tools/Update-CodexReport.ps1" @update | Out-Null
    if ((Get-FileHash -LiteralPath $report).Hash -ne $original) { throw 'A refresh rewrote unchanged counters.' }
    [IO.File]::AppendAllLines($path, [string[]]@($second, $end, $before, '{"type":'))
    Assert-Usage Complete 50 30 10 2
    if ((& "$tools/Update-CodexReport.ps1" @update) -ne 'Complete') { throw 'Expected completed update.' }
    $html = Get-Content -LiteralPath $report -Raw
    if ($html -match 'private-fixture|last_agent_message|Paired only|Read the participant status') { throw 'Private data in report.' }
    $snapshot = [regex]::Match($html,'id="snapshot">(.+?)</script>').Groups[1].Value | ConvertFrom-Json
    if ($snapshot.steps.Count -ne 7 -or $null -eq $snapshot.steps[1].ms -or $null -ne $snapshot.prepared.tokens -or
        $snapshot.turns[0].usage.inputTokens -ne 50 -or $snapshot.turns[0].usage.status -ne 'Complete') {
        throw 'Lost steps, invented a count or combined client usage incorrectly.'
    }
    [IO.File]::WriteAllLines($path, [string[]]($history + @((New-FixtureCounter 100 40 25), $end)))
    Assert-Usage Complete 0 0 5 1

    foreach ($bad in @(
        (New-FixtureCounter 149 70 31)
        (New-FixtureCounter 151 69 31)
        (New-FixtureCounter 151 70 29)
        (New-FixtureCounter 151 72 31)
        (New-FixtureCounter '151' 70 31)
        (New-FixtureCounter 151 $null 31)
        (New-FixtureCounter 151 70 31.5)
        (New-FixtureCounter 151 70 9007199254740992)
        (New-FixtureEvent @{ type = 'token_count'; info = @{ total_token_usage = @{} } })
        (New-FixtureEvent @{ type = 'task_started'; turn_id = $other })
        (New-FixtureEvent @{ type = 'task_complete'; turn_id = $other })
        $start
        '{"type":"event_msg","payload":{"type":"token_count","info":private-fixture}}'
        '{"type":"event_msg","payload":{"type":"token_count","info":'
        '{"type":'
    )) {
        [IO.File]::WriteAllLines($path, [string[]]($partial + $bad))
        Assert-Usage Unavailable
    }

    # Pin the first window boundary inside a UTF-8 character. The older
    # malformed record would invalidate the result if the whole file were read.
    $suffix = '"}}' + "`n" + (@($before, $start, $first, $end) -join "`n") + "`n"
    $padding = 'x' * (4MB - 1 - [Text.Encoding]::UTF8.GetByteCount($suffix))
    $prefix = "invalid`n" + '{"type":"response_item","payload":{"text":"'
    [IO.File]::WriteAllText($path, $prefix + [char]0x00E9 + $padding + $suffix)
    Assert-Usage Complete 20 15 2 1

    # Look back when the first window lacks only the baseline, then when it
    # also lacks the selected start. Repeated scans must preserve the delta.
    $large = '{"type":"response_item","payload":{"text":"' + ('x' * 4MB) + '"}}'
    [IO.File]::WriteAllLines($path, [string[]]@($before, $large, $start, $first, $end))
    Assert-Usage Complete 20 15 2 1
    [IO.File]::WriteAllLines($path, [string[]]@($before, $start, $first, $large, $large, $second))
    Assert-Usage Partial 50 30 10 2
    [IO.File]::WriteAllLines($path, [string[]]@($before, $start, $first, $end, $large, '{"type":'))
    Assert-Usage Complete 20 15 2 1
    'Codex usage checks passed.'
} finally {
    if ([IO.File]::Exists($report)) { Remove-Item -LiteralPath $report }
    if ([IO.File]::Exists($path)) { Remove-Item -LiteralPath $path }
}
