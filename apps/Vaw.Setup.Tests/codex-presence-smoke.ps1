# Run in a dedicated PowerShell process with a framework-dependent Setup build.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference = 'Stop'
$asm = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
$folder = Split-Path -Parent $asm.Location
$sqlite = Join-Path $folder 'runtimes/win-x64/native/e_sqlite3.dll'
if (Test-Path -LiteralPath $sqlite) { [void][Runtime.InteropServices.NativeLibrary]::Load($sqlite) }
[void][Reflection.Assembly]::LoadFrom((Join-Path $folder 'Microsoft.Data.Sqlite.dll'))
$probe = $asm.GetType('Vaw.Setup.CodexSessionPresence',$true).GetMethod('Present',[Reflection.BindingFlags]'NonPublic,Static')
$original = $env:CODEX_HOME
$fixture = [IO.Directory]::CreateTempSubdirectory('vaw-codex-presence-').FullName
$thread = [Guid]::NewGuid()
$state = "$fixture\state_5.sqlite"
$catalog = "$fixture\sqlite\codex.db"

function Set-FixtureRows([string]$File, [string]$Sql) {
    $options = [Microsoft.Data.Sqlite.SqliteConnectionStringBuilder]::new()
    $options.DataSource = $File
    $options.Pooling = $false
    $connection = [Microsoft.Data.Sqlite.SqliteConnection]::new($options.ToString())
    try {
        $connection.Open()
        $query = $connection.CreateCommand()
        $query.CommandText = $Sql
        [void]$query.ExecuteNonQuery()
    } finally { $connection.Dispose() }
}
function Assert-CodexPresence($Expected, [string]$Case) {
    $actual = $probe.Invoke($null,@($thread))
    if (![object]::Equals($Expected,$actual)) { throw "$Case expected '$Expected', got '$actual'" }
}

try {
    $env:CODEX_HOME = $fixture
    [void][IO.Directory]::CreateDirectory("$fixture\sqlite")
    Assert-CodexPresence $null 'No databases'
    if ((Test-Path -LiteralPath $state) -or (Test-Path -LiteralPath $catalog)) { throw 'Probe created a database' }
    Set-FixtureRows $state "CREATE TABLE threads(id TEXT PRIMARY KEY, archived INTEGER); INSERT INTO threads VALUES('$thread',1)"
    Assert-CodexPresence $true 'Archived thread'
    Set-FixtureRows $state "UPDATE threads SET archived=0"
    Assert-CodexPresence $true 'Active thread'
    Set-FixtureRows $state "UPDATE threads SET id='other'"
    Assert-CodexPresence $null 'Catalog unavailable'
    Set-FixtureRows $catalog @"
CREATE TABLE local_thread_catalog(host_id TEXT, thread_id TEXT);
CREATE TABLE local_thread_catalog_hosts(host_id TEXT, host_kind TEXT);
CREATE TABLE local_thread_catalog_sync_state(host_id TEXT, initial_build_complete INTEGER);
INSERT INTO local_thread_catalog_hosts VALUES('local','local');
INSERT INTO local_thread_catalog_sync_state VALUES('local',0);
INSERT INTO local_thread_catalog VALUES('local','another'),('remote','$thread');
"@
    Assert-CodexPresence $null 'Catalog not ready'
    Set-FixtureRows $catalog "UPDATE local_thread_catalog_sync_state SET initial_build_complete=1"
    Assert-CodexPresence $false 'Absent from both local indexes'
    Set-FixtureRows $catalog "INSERT INTO local_thread_catalog VALUES('local','$thread')"
    Assert-CodexPresence $true 'Desktop catalog entry'
    Set-FixtureRows $catalog "DELETE FROM local_thread_catalog WHERE host_id='local'"
    Assert-CodexPresence $null 'Empty local catalog'
    Set-FixtureRows $catalog "INSERT INTO local_thread_catalog VALUES('local','another')"
    Set-FixtureRows $state 'DELETE FROM threads'
    Assert-CodexPresence $null 'Empty state database'
    Set-FixtureRows $state 'DROP TABLE threads'
    Assert-CodexPresence $null 'Changed schema'
    [IO.File]::WriteAllText($state,'invalid')
    Assert-CodexPresence $null 'Corrupt state database'
    'PASS Codex active, archived, catalog only, absent, unavailable, uninitialized, empty and unreadable indexes'
}
finally {
    $env:CODEX_HOME = $original
    if ((Resolve-Path -LiteralPath $fixture).ProviderPath -cne $fixture -or
        [IO.Path]::GetDirectoryName($fixture) -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        [IO.Path]::GetFileName($fixture) -notlike 'vaw-codex-presence-*') { throw 'Unexpected test directory' }
    Remove-Item -LiteralPath $fixture -Recurse
}
