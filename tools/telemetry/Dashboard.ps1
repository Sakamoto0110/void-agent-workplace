# Shared by the report writer, replay, importer and client updater.
function Get-DashboardFiles([string]$Path, [string]$RunKey) {
    if ($RunKey -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9_.-]{0,95}\z' -or $RunKey.EndsWith('.') -or
        $RunKey -match '^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(\.|$)') { throw 'Choose a safe run key.' }
    $page = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if ([IO.Path]::GetExtension($page) -ne '.html' -or $page -match '^[\\/]{2}' -or
        [IO.DriveInfo]::new([IO.Path]::GetPathRoot($page)).DriveType -eq 'Network') {
        throw 'Choose a local HTML dashboard.'
    }
    $root = [IO.Path]::GetDirectoryName($page)
    $folder = Join-Path $root $RunKey
    $metrics = Join-Path $folder 'metrics.js'
    $index = Join-Path $root 'telemetry-index.js'
    foreach ($item in $folder, $metrics, $index, $page) {
        if ((Get-Item -LiteralPath $item -Force -ErrorAction SilentlyContinue).Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Dashboard files and run directories must not be links.'
        }
    }
    if ([IO.File]::Exists($page) -and ![IO.File]::ReadAllText($page).Contains('<!-- VAW telemetry dashboard v1 -->')) {
        throw 'Choose a new HTML file for the dashboard.'
    }
    @{ Page = $page; Index = $index; Metrics = $metrics; Key = $RunKey }
}

function Read-DashboardJson([string]$File) {
    $content = [IO.File]::ReadAllText($File)
    $prefix = 'document.currentScript.snapshot = '
    if (!$content.StartsWith($prefix) -or !$content.EndsWith(';')) { throw 'Unexpected dashboard data file.' }
    $content.Substring($prefix.Length, $content.Length - $prefix.Length - 1)
}

function Write-TelemetryFile([string]$File, [string]$Content) {
    $tmp = $File + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($tmp, $Content)
        [IO.File]::Move($tmp, $File, $true)
    } finally {
        if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) }
    }
}

function Save-DashboardRun($Files, [string]$Json, [switch]$Import) {
    # Only strict JSON may enter a local script, including on import.
    $document = [Text.Json.JsonDocument]::Parse($Json)
    try {
        $root = $document.RootElement
        $name = $root.GetProperty('run').GetString()
        $updated = $root.GetProperty('observed').GetDateTimeOffset().ToUnixTimeMilliseconds()
        if ($root.GetProperty('version').GetInt32() -ne 1 -or !$name -or $name.Length -gt 100 -or
            $root.GetProperty('steps').ValueKind -ne 'Array') { throw 'Expected a VAW telemetry snapshot.' }
    } finally { $document.Dispose() }

    $runs = @()
    if ([IO.File]::Exists($Files.Index)) {
        $catalog = Read-DashboardJson $Files.Index | ConvertFrom-Json -AsHashtable
        if ($catalog.version -ne 1 -or $catalog.runs -isnot [array]) { throw 'Unexpected dashboard index.' }
        $runs = $catalog.runs
    }
    $prior = $runs | Where-Object key -EQ $Files.Key
    if ($prior -and ($prior.key -cne $Files.Key -or $prior.run -cne $name -or ![IO.File]::Exists($Files.Metrics))) {
        throw 'Run key conflicts with an existing dashboard entry.'
    }
    $changed = $true
    if ([IO.File]::Exists($Files.Metrics)) {
        $original = Read-DashboardJson $Files.Metrics
        if ($Import -and $original -cne $Json) { throw 'Use a new key to import a different snapshot.' }
        $before = [Newtonsoft.Json.Linq.JToken]::Parse($original)
        $after = [Newtonsoft.Json.Linq.JToken]::Parse($Json)
        # Polls and retries with no new values must not advance the run clock.
        foreach ($snapshot in $before,$after) {
            $snapshot.Remove('observed') | Out-Null
            foreach ($turn in $snapshot['turns']) { $turn.Remove('observed') | Out-Null }
        }
        $changed = ![Newtonsoft.Json.Linq.JToken]::DeepEquals($before, $after)
        if (!$changed) { $Json = $original }
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $revision = [Convert]::ToBase64String($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Json))) }
    finally { $sha.Dispose() }
    if ($changed) {
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Files.Metrics)) | Out-Null
        Write-TelemetryFile $Files.Metrics ('document.currentScript.snapshot = ' + $Json + ';')
    }
    if ($prior.revision -cne $revision) {
        $entry = [ordered]@{ key = $Files.Key; run = $name; updated = $updated; revision = $revision }
        $catalog = [ordered]@{ version = 1; runs = @($entry) + @($runs | Where-Object key -NE $Files.Key) }
        $index = ConvertTo-Json -InputObject $catalog -Depth 5 -Compress -EscapeHandling EscapeHtml
        Write-TelemetryFile $Files.Index ('document.currentScript.snapshot = ' + $index + ';')
    }
    if (![IO.File]::Exists($Files.Page)) {
        $page = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'report.html'))
        $loader = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'dashboard.js'))
        $page = $page.Replace("script-src 'unsafe-inline'", "script-src 'unsafe-inline' file:")
        $page = $page.Replace('<script type="application/json" id="snapshot">{}</script>', '<!-- VAW telemetry dashboard v1 -->')
        $page = $page.Replace('  let refresh = () => location.reload();', '')
        $page = $page.Replace("  render(JSON.parse(el('snapshot').textContent));", $loader)
        $page = $page.Replace('The timer only reloads this file.', 'Refresh checks the local index and loads changed measurements.')
        Write-TelemetryFile $Files.Page $page
    }
    Get-Item -LiteralPath $Files.Page
}
