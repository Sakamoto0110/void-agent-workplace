# Per-user monitoring begins when Setup creates the activity directory.
# Never serialize a command line, skill body, conversation or command output.
function Write-VawActivityEvent {
    param([string]$Runtime, [string]$Operation, [string]$Target, [string]$EventId, [string]$State, [string]$Source = 'CLI')
    try {
        $settings = $env:VAW_SETUP_SETTINGS_DIR
        if (!$settings -or ![IO.Path]::IsPathFullyQualified($settings)) {
            $settings = [IO.Path]::Combine([Environment]::GetFolderPath('LocalApplicationData'), 'VAW', 'Setup')
        }
        $folder = [IO.Path]::Combine($settings, 'activity')
        if (![IO.Directory]::Exists($folder)) { return }
        $now = [DateTimeOffset]::UtcNow
        $file = [IO.Path]::Combine($folder, $now.ToString('yyyy-MM-dd') + '.jsonl')
        $line = [ordered]@{Id=$EventId; Time=$now.ToString('o'); Source=$Source; Runtime=$Runtime; Operation=$Operation
            Target=$Target; State=$State; ProcessId=$PID} | ConvertTo-Json -Compress
        for ($attempt=0; $attempt -lt 5; $attempt++) {
            try { [IO.File]::AppendAllText($file, $line + [Environment]::NewLine); break }
            catch [IO.IOException] { [Threading.Thread]::Sleep(15) }
        }
    } catch { # A diagnostic failure must not change command behavior.
    }
}
