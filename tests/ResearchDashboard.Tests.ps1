#Requires -Version 7.2
$ErrorActionPreference = 'Stop'
$tools = Join-Path $PSScriptRoot '../tools/telemetry'
. "$tools/Dashboard.ps1"
$root = Join-Path ([IO.Path]::GetTempPath()) ("vaw-dashboard-" + [guid]::NewGuid().ToString('N'))
$page = Join-Path $root 'telemetry.html'
$archive = Join-Path $root 'standalone.html'
$session = Join-Path $root 'fixture.jsonl'
$index = Join-Path $root 'telemetry-index.js'
$first = Join-Path $root 'first/metrics.js'
$second = Join-Path $root 'second/metrics.js'
$writer = "$tools/Write-Report.ps1"
$importer = "$tools/Import-ResearchReport.ps1"
$turnId = [guid]::NewGuid()
$turn = @{ Id = $turnId.ToString(); Client = 'Codex'; Revision = 'test' }
$time = [DateTimeOffset]::Now.AddMinutes(-5)
$dash = @{ Path = $page; Dashboard = $true; RunKey = 'second' }

function Assert-Rejected([scriptblock]$Action) {
    try { & $Action | Out-Null } catch { return }
    throw "Expected a rejected call at line $($MyInvocation.ScriptLineNumber)."
}

function New-TestCounter([int]$InputTokens) {
    @{ type = 'event_msg'; payload = @{ type = 'token_count'; info = @{ total_token_usage = @{
        input_tokens = $InputTokens; cached_input_tokens = 5; output_tokens = 3
    } } } } | ConvertTo-Json -Depth 6 -Compress
}

New-Item -ItemType Directory -Path $root | Out-Null
try {
    & $writer -Path $archive -RunId 'Archived </script>' -ObservedAt $time -Tokenizer 'fixture' -Turn $turn -Steps @(
        @{ Id = 'one'; Name = 'Initial'; Tokens = 100; Milliseconds = 9; Prompt = 'private text' }
    ) | Out-Null
    $old = [IO.File]::ReadAllText($archive)
    $expected = [regex]::Match($old, 'id="snapshot">(.+?)</script>').Groups[1].Value
    foreach ($key in '..','../escape','CON','nul.foo','x.','a\b','a:b','./test','https://bad','') {
        Assert-Rejected { & $writer -Path $page -Dashboard -RunKey $key -RunId 'Bad' -ObservedAt $time }
    }
    Assert-Rejected { & $writer -Path $archive -Dashboard -RunKey first -RunId 'Bad' -ObservedAt $time }
    $invalid = Join-Path $root 'invalid.html'
    [IO.File]::WriteAllText($invalid, $old.Replace($expected, $expected + ';throw 42'))
    Assert-Rejected { & $importer -Path $page -SourcePath $invalid -RunKey invalid }
    if ([IO.File]::Exists($page)) { throw 'Invalid source produced a dashboard.' }
    & $importer -Path $page -SourcePath $archive -RunKey first | Out-Null
    & $importer -Path $page -SourcePath $archive -RunKey first | Out-Null
    if ($old -cne [IO.File]::ReadAllText($archive) -or $expected -cne (Read-DashboardJson $first)) {
        throw 'The archived run must survive import byte for byte.'
    }
    $html = [IO.File]::ReadAllText($page)
    if ($html -match 'location.reload|private text|Archived|https?://' -or !$html.Contains("script-src 'unsafe-inline' file:")) {
        throw 'Expected a static local-only dashboard.'
    }
    $stamp = [datetime]::new(2024,1,1,0,0,0,[DateTimeKind]::Utc)
    [IO.File]::SetLastWriteTimeUtc($page, $stamp)
    & $writer @dash -RunId 'Current' -Turn $turn -ObservedAt $time.AddMinutes(1) | Out-Null
    foreach ($path in $index,$first,$second) { [IO.File]::SetLastWriteTimeUtc($path, $stamp) }
    & $writer @dash -RunId 'Current' -Turn $turn -ObservedAt $time.AddMinutes(2) | Out-Null
    Assert-Rejected { & $importer -Path $page -SourcePath $archive -RunKey second }
    Assert-Rejected { & $writer -Path $page -RunId 'Current' -ObservedAt $time }
    foreach ($path in $page,$index,$first,$second) {
        if ([IO.File]::GetLastWriteTimeUtc($path) -ne $stamp) { throw "Redundant write to $path" }
    }
    $events = @(
        (New-TestCounter 20)
        (@{ type = 'event_msg'; payload = @{ type = 'task_started'; turn_id = $turnId } } | ConvertTo-Json -Compress)
        (New-TestCounter 147)
        (@{ type = 'event_msg'; payload = @{ type = 'task_complete'; turn_id = $turnId } } | ConvertTo-Json -Compress)
    )
    [IO.File]::WriteAllLines($session, [string[]]$events)
    $result = & "$tools/Update-CodexReport.ps1" @dash -SessionPath $session -TurnId $turnId
    $data = Read-DashboardJson $second | ConvertFrom-Json
    $catalog = Read-DashboardJson $index | ConvertFrom-Json
    if ($result -ne 'Complete' -or $data.turns[0].usage.inputTokens -ne 127 -or $catalog.runs.Count -ne 2 -or
        $catalog.runs[0].key -ne 'second' -or [IO.File]::GetLastWriteTimeUtc($first) -ne $stamp -or
        [IO.File]::GetLastWriteTimeUtc($page) -ne $stamp) { throw 'Incorrect run selection or dashboard rewrite.' }
    $pilot = @{
        Path = $page; RunKey = 'pilot'; RunId = 'Replay'; Dashboard = $true; Turn = $turn
        RepositoryPath = (Join-Path $PSScriptRoot '..'); Question = 'private text'; Answer = 'private text'
    }
    & "$tools/Measure-DocumentationPilot.ps1" @pilot | Out-Null
    Assert-Rejected { & "$tools/Measure-DocumentationPilot.ps1" @pilot }
    $replay = Read-DashboardJson (Join-Path $root 'pilot/metrics.js')
    if ($replay -match 'private text' -or ($replay | ConvertFrom-Json).steps.Count -ne 7) {
        throw 'Expected seven measurements without the replay text.'
    }
    'Research dashboard checks passed.'
} finally {
    if ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($root)) -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -and
        [IO.Path]::GetFileName($root) -match '^vaw-dashboard-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $root -Force -Recurse
    }
}
