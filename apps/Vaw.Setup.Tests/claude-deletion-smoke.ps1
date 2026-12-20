# Disposable Claude Desktop profiles, with no access to real clients or pairings.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference = 'Stop'
$asm = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
$method = $asm.GetType('Vaw.Setup.ClaudeSessionFolders',$true).GetMethod('DeletedAt',[Reflection.BindingFlags]'Static,NonPublic')
$originalLocal = $env:LOCALAPPDATA
$originalRoaming = $env:APPDATA
$base = [IO.Directory]::CreateTempSubdirectory('vaw-deleted-claude-').FullName
$desktop = [guid]::NewGuid()
$when = [DateTimeOffset]::UtcNow.AddMinutes(-3).ToUnixTimeMilliseconds()
function Assert-Deletion([bool]$Expected, [string]$Case, [guid]$Id = $desktop) {
    $actual = $method.Invoke($null,@($Id))
    if (($Expected -and (!$actual -or $actual.ToUnixTimeMilliseconds() -ne $when)) -or
        (!$Expected -and $null -ne $actual)) { throw "Unexpected deletion result for $Case" }
}
try {
    $env:LOCALAPPDATA = "$base\Local"
    $env:APPDATA = "$base\Roaming"
    $local = "$env:LOCALAPPDATA\Claude-Data\claude_one\claude-code-sessions\account\scope"
    $other = "$env:APPDATA\Claude\claude-code-sessions\account\scope"
    foreach ($path in $local,$other) { [void][IO.Directory]::CreateDirectory($path) }
    $marker = "$local\deleted_$desktop"
    $second = "$other\deleted_$desktop"
    $record = "$other\local_$desktop.json"
    $index = "$other\archived-sessions.idx"
    Assert-Deletion $false 'missing session'
    foreach ($invalid in '','0','123456789012','0000000000000','17000000000x0',"$when`n",'+700000000000','9999999999999') {
        [IO.File]::WriteAllText($marker,$invalid)
        Assert-Deletion $false 'invalid timestamp'
    }
    [IO.File]::WriteAllText($marker,"$when")
    Assert-Deletion $true 'positive marker'
    Assert-Deletion $false 'empty identity' ([guid]::Empty)
    Assert-Deletion $false 'different identity' ([guid]::NewGuid())
    $lease = [IO.File]::Open($marker,'Open','ReadWrite','None')
    try { Assert-Deletion $false 'marker in use' } finally { $lease.Dispose() }
    [IO.File]::Copy($marker,$second)
    Assert-Deletion $false 'duplicate marker'
    [IO.File]::Delete($marker)
    Assert-Deletion $true 'roaming marker'
    [IO.File]::Move($second,$marker)
    'PASS Missing, invalid, locked, duplicate and positive Claude deletion markers'

    [IO.File]::WriteAllText($record,'{}')
    Assert-Deletion $false 'live record in another profile'
    [IO.File]::Delete($record)
    [IO.File]::WriteAllText($index,(@{v=1; archived=@("local_$desktop")} | ConvertTo-Json -Compress))
    Assert-Deletion $false 'archived record'
    [IO.File]::WriteAllText($index,'{')
    Assert-Deletion $false 'unreadable index'
    [IO.File]::WriteAllText($index,'{"v":2,"archived":[]}')
    Assert-Deletion $false 'unknown index version'
    [IO.File]::WriteAllText($index,'{"v":1,"archived":[]}')
    Assert-Deletion $true 'unrelated index'
    $target = [IO.Directory]::CreateDirectory("$base\empty").FullName
    [void](New-Item -ItemType Junction -Path $record -Target $target)
    try { Assert-Deletion $false 'linked session' } finally { [IO.Directory]::Delete($record) }
    Assert-Deletion $true 'clean profile'
    'PASS Live, archived, linked and ambiguous Claude Desktop records prevent closure'
}
finally {
    $env:LOCALAPPDATA = $originalLocal
    $env:APPDATA = $originalRoaming
    if ((Resolve-Path -LiteralPath $base).ProviderPath -ne $base -or
        [IO.Path]::GetDirectoryName($base) -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        [IO.Path]::GetFileName($base) -notlike 'vaw-deleted-claude-*') { throw 'Unexpected fixture path' }
    Remove-Item -LiteralPath $base -Recurse
}
