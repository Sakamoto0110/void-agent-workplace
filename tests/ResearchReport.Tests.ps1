#Requires -Version 7.0
$ErrorActionPreference = 'Stop'
$writer = Join-Path $PSScriptRoot '../tools/telemetry/Write-Report.ps1'
$file = Join-Path ([IO.Path]::GetTempPath()) ('vaw-research-' + [guid]::NewGuid().ToString('N') + '.html')
$run = @{ Path = $file; RunId = 'First run'; Tokenizer = 'fixture'; ObservedAt = [DateTimeOffset]::Now }

function Read-Snapshot {
    $page = [IO.File]::ReadAllText($file)
    $match = [regex]::Match($page, '<script type="application/json" id="snapshot">(.+?)</script>')
    if (!$match.Success) { throw 'Missing snapshot' }
    if ($page.Contains('<script>throw 42') -or $page.Contains('private text')) { throw 'Unexpected content' }
    return $match.Groups[1].Value | ConvertFrom-Json
}

function Assert-Rejected([scriptblock]$Attempt) {
    $before = (Get-FileHash -LiteralPath $file).Hash
    $failed = $false
    try { & $Attempt | Out-Null } catch { $failed = $true }
    if (!$failed -or (Get-FileHash -LiteralPath $file).Hash -ne $before) {
        throw 'Expected a rejected update and an unchanged file'
    }
}

try {
    $first = @{ Id = 'Q01'; Name = 'Lookup'; Tokens = 0; Milliseconds = 11; Prompt = 'private text' }
    $counts = @{ Original = 20; Prepared = @{ Tokens = 103; Source = 'Estimated' } }
    & $writer @run -Legend 'Q denotes a question' -Counts $counts -Steps @($first) | Out-Null
    & $writer @run -Steps @($first) | Out-Null
    $state = Read-Snapshot
    if ($state.steps.Count -ne 1 -or $state.steps[0].tokens -ne 0 -or $state.steps[0].ms -ne 11 -or
        $state.prepared.source -ne 'Estimated' -or $null -ne $state.output.tokens) { throw 'Incorrect retry or missing count' }

    $run.ObservedAt = $run.ObservedAt.AddSeconds(1)
    & $writer @run -Counts @{ Output = @{ Tokens = 200; Source = 'Reported' } } -Steps @(
        @{ Id = 'Q02'; Name = 'Test </script><script>throw 42</script>'; Tokens = 81; Source = 'Reported' }
        @{ Id = 'Q03'; Name = 'No counter' }
    ) | Out-Null
    $state = Read-Snapshot
    if ($state.steps.Count -ne 3 -or $state.original.tokens -ne 20 -or $state.output.tokens -ne 200 -or
        $state.steps[2].source -ne 'Unavailable' -or $state.legend -ne 'Q denotes a question') { throw 'History mismatch' }
    Assert-Rejected { & $writer @run -Steps @(@{ Id = 'Q01'; Name = 'Lookup'; Tokens = 42 }) }
    Assert-Rejected { & $writer @run -Counts @{ Original = -1 } }
    Assert-Rejected { & $writer @run -Steps @(@{ Id = 'Q04'; Name = 'Invalid'; Source = 'Unknown' }) }

    $turn = @{
        Id = 'turn-01'; Client = 'Fixture'; Revision = 'aa12abc'; Model = 'test'; Secret = 'private text'
        Requests = @(@{ Id = 'r1'; InputTokens = 80; CachedInputTokens = 35; OutputTokens = 10; Prompt = 'private text' })
        Usage = @{ Status = 'Partial'; InputTokens = 80; CachedInputTokens = 35; OutputTokens = 10; Observations = 1 }
    }
    $lookup = @{ Id = 'lookup'; Name = 'Status lookup'; RequestId = 'r1'; Outcome = 'Interrupted'; Milliseconds = 42 }
    & $writer @run -Turn $turn -Steps @($lookup) | Out-Null
    & $writer @run -Turn $turn -Steps @($lookup) | Out-Null
    $state = Read-Snapshot
    if ($state.turns[0].requests.Count -ne 1 -or $state.steps.Count -ne 4) { throw 'Replay duplicated an observation' }

    # A second invocation resumes the file. An aggregate covers both calls.
    $turn.Requests = @(@{ Id = 'r2'; RetryOf = 'r1'; InputTokens = 65; CachedInputTokens = 10; OutputTokens = 20; Reply = 'private text' })
    $turn.Usage = @{ Status = 'Complete'; InputTokens = 145; CachedInputTokens = 45; OutputTokens = 30; Observations = 2; Raw = 'private text' }
    $retry = @{ Id = 'expand'; Name = 'Evidence'; ParentId = 'lookup'; RequestId = 'r2'; Tokens = 14; Outcome = 'Succeeded' }
    & $writer @run -Turn $turn -Steps @($retry) | Out-Null
    & $writer @run -Turn $turn -Steps @($retry) | Out-Null
    $state = Read-Snapshot
    $t = $state.turns[0]
    if ($t.requests.Count -ne 2 -or $t.requests[1].attempt -ne 2 -or $t.requests[1].retryOf -cne 'r1' -or
        $state.steps[-1].parent -cne 'lookup' -or $state.steps[-1].turn -cne 'turn-01' -or
        $state.steps[-1].request -cne 'r2' -or $state.steps.Count -ne 5) { throw 'Incorrect retry or step linkage' }
    foreach ($key in 'inputTokens','cachedInputTokens','outputTokens') {
        if ($t.usage.$key -ne ($t.requests | Measure-Object -Property $key -Sum).Sum) { throw "Incorrect total for $key" }
    }
    Assert-Rejected { & $writer @run -Turn $turn -Steps @(@{ Id = 'x'; Name = 'Lookup'; ParentId = 'missing' }) }
    Assert-Rejected { & $writer @run -Turn $turn -Steps @(@{ Id = 'x'; Name = 'Lookup'; RequestId = 'missing' }) }
    $turn.Requests[0].OutputTokens = 99
    Assert-Rejected { & $writer @run -Turn $turn }
    $turn.Requests = @()
    $turn.Usage.InputTokens = 80
    Assert-Rejected { & $writer @run -Turn $turn }
    $turn.Id = 'turn-02'
    $turn.Usage.CachedInputTokens = 100
    Assert-Rejected { & $writer @run -Turn $turn }
    $turn.Usage = @{ Status = 'Unavailable' }
    & $writer @run -Turn $turn -Steps @(@{Id = 'local'; Name = 'Local only'; Tokens = 3; Milliseconds = 1}) | Out-Null
    $state = Read-Snapshot
    if ($state.turns.Count -ne 2 -or $null -ne $state.turns[-1].usage.inputTokens -or
        $state.steps[-1].ms -ne 1 -or $state.original.tokens -ne 20) { throw 'Lost local counts or invented usage' }
    Assert-Rejected { & $writer @run -Turn $turn -Steps @(@{ Id = 'cross'; Name = 'Lookup'; ParentId = 'lookup' }) }
    $run.RunId = 'Other run'
    Assert-Rejected { & $writer @run }
    $run.RunId = 'First run'
    Remove-Item -LiteralPath $file
    & $writer @run -Turn $turn | Out-Null
    & $writer @run -Turn $turn | Out-Null
    if ((Read-Snapshot).turns.Count -ne 1) { throw 'Cannot resume a turn without an optional legend' }
    'Research report checks passed.'
} finally {
    if ([IO.File]::Exists($file)) { Remove-Item -LiteralPath $file }
}
