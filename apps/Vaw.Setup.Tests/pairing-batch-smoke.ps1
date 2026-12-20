# Private SQLite fixture. No desktop clients, chat contents or live installations.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference = 'Stop'
$asm = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
$folder = Split-Path -Parent $asm.Location
$sqlite = Join-Path $folder 'runtimes/win-x64/native/e_sqlite3.dll'
if (Test-Path -LiteralPath $sqlite) { [void][Runtime.InteropServices.NativeLibrary]::Load($sqlite) }
[void][Reflection.Assembly]::LoadFrom((Join-Path $folder 'Microsoft.Data.Sqlite.dll'))
$flags = [Reflection.BindingFlags]'NonPublic,Instance'
$type = $asm.GetType('Vaw.Bridge.BridgeStore',$true)
$pairType = $asm.GetType('Vaw.Bridge.Pairing',$true)
$base = [IO.Directory]::CreateTempSubdirectory('vaw-pair-batch-').FullName
$runtime = "$base\runtime"
$root = "$base\Project"
$original = @{}
$source = [Threading.CancellationTokenSource]::new()
Add-Type -TypeDefinition @'
public sealed class BatchProgress : System.IProgress<int> {
    public int Count;
    public System.Threading.CancellationTokenSource Cancel;
    public void Report(int value) {
        if (value != ++Count) throw new System.Exception("Out-of-order progress");
        Cancel?.Cancel();
    }
}
'@

function Set-PairRows([string]$Sql) {
    $options = [Microsoft.Data.Sqlite.SqliteConnectionStringBuilder]::new()
    $options.DataSource = $store.Database
    $options.Pooling = $false
    $db = [Microsoft.Data.Sqlite.SqliteConnection]::new($options.ToString())
    try {
        $db.Open()
        $query = $db.CreateCommand()
        $query.CommandText = $Sql
        [void]$query.ExecuteNonQuery()
    } finally { $db.Dispose() }
}

function Read-PairRows {
    $rows = @{}
    $shown = $type.GetMethod('DisplaySessions',$flags).Invoke($store,@($store.List('test',$root),$true))
    foreach ($pair in $shown) { $rows[$pair.Id] = $pair }
    return $rows
}

function Invoke-PairBatch([string]$Action, $Pairs, [bool]$StopAfterOne=$false) {
    $selection = [Array]::CreateInstance($pairType,$Pairs.Count)
    for ($i=0; $i -lt $Pairs.Count; $i++) { $selection[$i] = $Pairs[$i] }
    $progress = [BatchProgress]::new()
    if ($StopAfterOne) { $progress.Cancel = $source }
    $operation = [Enum]::Parse($asm.GetType('Vaw.Bridge.PairAction'),$Action)
    $task = $type.GetMethod('ApplyPairBatchAsync',$flags).Invoke($store,
        @('test',$root,$selection,$operation,$progress,$source.Token))
    $result = $task.GetAwaiter().GetResult()
    if ($progress.Count -ne $selection.Length) { throw 'Missing batch progress' }
    return $result
}

function Assert-PairRefusal([string]$Action,$Pairs) {
    try { $null = Invoke-PairBatch $Action $Pairs }
    catch { if ($_.Exception.GetBaseException() -is [InvalidOperationException]) { return }; throw }
    throw "Accepted invalid $Action selection"
}

try {
    foreach ($name in 'LOCALAPPDATA','APPDATA','USERPROFILE','CODEX_HOME') {
        $original[$name] = [Environment]::GetEnvironmentVariable($name)
        [void][IO.Directory]::CreateDirectory("$base\$name")
        [Environment]::SetEnvironmentVariable($name,"$base\$name")
    }
    $scope = "$env:LOCALAPPDATA\Claude-Data\claude_test\claude-code-sessions\account\scope"
    foreach ($dir in $root,$scope,"$runtime\scripts") { [void][IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText("$runtime\scripts\bridge-scope.ps1",@'
param($ScopeId,$ScopeRoot,$ProjectRoot)
if ($ScopeId -cne 'test' -or $ScopeRoot -ne $ProjectRoot) { exit 1 }
'allowed'
'@)
    $store = [Activator]::CreateInstance($type,@($runtime))
    $store.SetEnabled('test',$root,$true)
    $now = [DateTimeOffset]::UtcNow.ToString('O')
    $later = [DateTimeOffset]::UtcNow.AddHours(1).ToString('O')
    $ids = @(1..13 | ForEach-Object { [guid]::NewGuid().ToString('N') })
    $a,$b,$c,$d,$e,$f,$g = $ids[0..6]
    $sqlRoot = $root.Replace("'","''")
    foreach ($id in $ids) {
        Set-PairRows @"
INSERT INTO pairing(id,scope,scope_root,project,repository,invite_until,keep_text,days)
VALUES('$id','test','$sqlRoot','$sqlRoot','$sqlRoot\.git','$later',0,30);
INSERT INTO member VALUES('$id','codex','$([guid]::NewGuid())','$sqlRoot','$now');
INSERT INTO member VALUES('$id','claude','$([guid]::NewGuid())','$sqlRoot','$now');
"@
    }
    Set-PairRows "DELETE FROM member WHERE pair='$g' AND role='claude'"
    $rows = Read-PairRows
    Assert-PairRefusal End @($rows[$a],$rows[$g])
    Assert-PairRefusal End @($rows[$a],$rows[$a])
    Assert-PairRefusal Remove @($rows[$b])
    Assert-PairRefusal Ping @($rows[$g])
    $result = Invoke-PairBatch Ping @($rows[$a],$rows[$b])
    if ($result.Completed -ne 2 -or $result.FailedIds.Length -or $store.History('test',$a).Count -ne 1 -or
        $store.History('test',$b).Count -ne 1 -or $store.History('test',$c).Count) { throw 'Incorrect ping targets' }
    'PASS Homogeneous selections, duplicate refusal and exact ping targets'

    $five = $ids[7..11]
    $result = Invoke-PairBatch End $rows[$five]
    $rows = Read-PairRows
    if ($result.Completed -ne 5 -or ($rows[$five] | Where-Object { !$_.Closed })) { throw 'Five-row close failed' }
    $result = Invoke-PairBatch Remove $rows[$five]
    $rows = Read-PairRows
    if ($result.Completed -ne 5 -or $rows.Count -ne 8 -or ($rows[$five] | Where-Object { $_ })) {
        throw 'Five-row removal failed'
    }
    'PASS Five pairings closed and removed one by one'

    Set-PairRows @"
UPDATE member SET checkout='$sqlRoot\changed' WHERE pair='$b' AND role='claude';
UPDATE member SET seen='$later' WHERE pair='$a' AND role='codex';
UPDATE member SET chat='$([guid]::NewGuid())' WHERE pair='$c' AND role='codex';
"@
    $result = Invoke-PairBatch End @($rows[$b],$rows[$a],$rows[$c],$rows[$d])
    if ($result.Completed -ne 2 -or ($result.FailedIds -join ',') -cne "$b,$c") { throw 'Stale row handling failed' }
    $rows = Read-PairRows
    if (!$rows[$a].Closed -or !$rows[$d].Closed -or $rows[$c].Closed -or $rows[$b].Closed) { throw 'Wrong rows ended' }
    $result = Invoke-PairBatch Remove @($rows[$a],$rows[$d])
    $history = $type.GetMethod('RemovalHistory',$flags).Invoke($store,@('test',$root))
    if ($result.Completed -ne 2 -or $history.Count -ne 7 -or $store.History('test',$a).Count -ne 1) {
        throw 'Historical records were lost'
    }
    'PASS Sequential stale skips, contact-only updates, closed removal and retained history'

    $rows = Read-PairRows
    $expires = [DateTimeOffset]::UtcNow.AddSeconds(5).ToString('O')
    Set-PairRows @"
CREATE TABLE bridge_listener(id TEXT PRIMARY KEY,pair TEXT,role TEXT,chat TEXT,expires TEXT);
INSERT INTO bridge_listener SELECT 'test',pair,role,chat,'$expires' FROM member WHERE pair='$e' AND role='claude';
"@
    $result = Invoke-PairBatch Ping @($rows[$e])
    if ($result.Completed -ne 0 -or $result.FailedIds[0] -ne $e -or $store.History('test',$e).Count) {
        throw 'A changed listener received a ping'
    }
    Set-PairRows @"
DELETE FROM bridge_listener;
CREATE TABLE paired_launch(pair TEXT PRIMARY KEY,title TEXT,codex TEXT,claude TEXT,codex_root TEXT,claude_root TEXT);
INSERT INTO paired_launch SELECT c.pair,'Test',c.chat,a.chat,c.checkout,a.checkout
FROM member c JOIN member a ON c.pair=a.pair WHERE c.pair='$e' AND c.role='codex' AND a.role='claude';
"@
    $marker = "$scope\deleted_$($rows[$e].Claude)"
    [IO.File]::WriteAllText($marker,[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds().ToString())
    $rows = Read-PairRows
    $result = Invoke-PairBatch Remove @($rows[$e])
    if ($result.Completed -ne 1 -or (Read-PairRows).ContainsKey($e)) { throw 'Unavailable removal failed' }
    'PASS Changed listener rejection and unavailable removal'

    $interrupted = $ids[12]
    Set-PairRows @"
CREATE TABLE pending_launch(pair TEXT PRIMARY KEY);
INSERT INTO pending_launch VALUES('$interrupted');
UPDATE pairing SET invite_until='2020-01-01T00:00:00Z' WHERE id IN ('$g','$interrupted');
"@
    $rows = Read-PairRows
    if (!$rows[$interrupted].Closed -or !$rows[$g].Expired -or (Invoke-PairBatch End @($rows[$g])).Completed -ne 1 -or
        !(Read-PairRows)[$g].Closed) { throw 'Expired launch was not closable' }
    'PASS Interrupted launches close automatically and expired invitations can be closed manually'

    $rows = Read-PairRows
    try { $null = Invoke-PairBatch End @($rows[$c],$rows[$f]) $true; throw 'Ignored cancellation' }
    catch { if ($_.Exception.GetBaseException() -isnot [OperationCanceledException]) { throw } }
    $rows = Read-PairRows
    if (!$rows[$c].Closed -or $rows[$f].Closed) { throw 'Cancellation affected a later row' }
    'PASS Cancellation stops before the next row'
} finally {
    foreach ($name in $original.Keys) { [Environment]::SetEnvironmentVariable($name,$original[$name]) }
    $source.Dispose()
    $resolved = (Resolve-Path -LiteralPath $base).ProviderPath
    if ($resolved -ine $base -or [IO.Path]::GetDirectoryName($resolved) -ine [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        [IO.Path]::GetFileName($resolved) -notlike 'vaw-pair-batch-*' -or
        ((Get-Item -LiteralPath $resolved).Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-ChildItem -LiteralPath $resolved -Force -Recurse -Attributes ReparsePoint)) { throw 'Unexpected fixture path' }
    Remove-Item -LiteralPath $resolved -Recurse
}
