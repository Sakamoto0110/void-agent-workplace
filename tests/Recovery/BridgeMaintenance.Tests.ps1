# Native MCP startup and Setup store with a new isolated runtime. No client registration.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Fixture, [Parameter(Mandatory)][string]$Bridge,
      [Parameter(Mandatory)][string]$SetupAssembly,
      [ValidateSet('0.17.0.0','1.0.0.0')][string]$RuntimeVersion='0.17.0.0')
$ErrorActionPreference='Stop'
if (![IO.Path]::IsPathFullyQualified($Fixture) -or (Test-Path -LiteralPath $Fixture)) {throw 'Use a new absolute directory.'}
$root=[IO.Directory]::CreateDirectory($Fixture).FullName
. "$PSScriptRoot/../../scripts/bridge-maintenance.ps1"
Set-Content "$root/vaw.ps1" '# Offline fixture'
$op=[guid]::NewGuid()
$assembly=[Reflection.Assembly]::LoadFrom($SetupAssembly)
$native=Join-Path (Split-Path -Parent $SetupAssembly) 'runtimes/win-x64/native/e_sqlite3.dll'
if (Test-Path -LiteralPath $native) { [void][Runtime.InteropServices.NativeLibrary]::Load($native) }
$constructor=$assembly.GetType('Vaw.Bridge.BridgeStore').GetConstructors([Reflection.BindingFlags]'Public,NonPublic,Instance')[0]
$store=$constructor.Invoke(@($root))
function Start-FixtureBridge([string]$Role) {
    $info=[Diagnostics.ProcessStartInfo]::new($Bridge)
    $info.WorkingDirectory=$root
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$true
    $info.RedirectStandardInput=$info.RedirectStandardOutput=$info.RedirectStandardError=$true
    $info.ArgumentList.Add($Role)
    $info.ArgumentList.Add($root)
    [Diagnostics.Process]::Start($info)
}
function Test-Startup([string]$Role) {
    $p=Start-FixtureBridge $Role
    try {
        $p.StandardInput.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"offline","version":"1"}}}')
        $reply=$p.StandardOutput.ReadLineAsync().WaitAsync([timespan]::FromSeconds(20)).GetAwaiter().GetResult()
        if (!$reply -or ($reply|ConvertFrom-Json).result.serverInfo.name -ne 'vaw-bridge') {throw 'MCP initialization failed.'}
        return $p
    } catch { Stop-FixtureBridge $p; throw }
}
function Stop-FixtureBridge($Process) {
    if (!$Process) {return}
    if (!$Process.HasExited) {
        $Process.StandardInput.Close()
        if (!$Process.WaitForExit(5000)) {$Process.Kill(); $Process.WaitForExit()}
    }
    $Process.Dispose()
}
function Test-Refusal([string]$Role) {
    $p=Start-FixtureBridge $Role
    try {
        if (!$p.WaitForExit(8000) -or $p.ExitCode -ne 75 -or $p.StandardOutput.ReadToEnd()) {
            throw "The $Role server did not refuse startup."
        }
    } finally { Stop-FixtureBridge $p }
}
function Assert-Refused([scriptblock]$Action,[string]$Message) {
    try {& $Action}
    catch { if ($_.Exception.GetBaseException().Message -notlike "*$Message*") {throw}; return }
    throw 'Unexpectedly admitted the operation.'
}
foreach ($bad in '{}','[]','{"version":null}','{"version":["0.17.0.0"]}','{"version":1}',
    '{"version":"0.16.0.0"}','{"version":"0.17.0.1"}','{"version":"1.0.0"}','{"version":"1.0.0.1"}',
    '{"version":"1.0.0.0 "}','{"version":"1.0.0.0\u0000"}','{"version":"1.0.0.0-rc2"}',
    '{"version":"0.16.0.0","version":"1.0.0.0"}','{"Version":"0.17.0.0","version":"1.0.0.0"}') {
    Set-Content -LiteralPath "$root/version.json" -Value $bad
    Assert-Refused { Enter-VawBridgeMaintenance $root $op -IfIdle } 'Bridge maintenance requires'
}
if ((Test-Path -LiteralPath "$root/installations") -or (Test-Path -LiteralPath "$root/mcp")) {
    throw 'Rejected versions must not create any maintenance state.'
}
'PASS unsupported and ambiguous runtime versions fail before creating a pause or lock'
foreach ($pair in @('0.17.0.0','0.16.0.0'),@('1.0.0.0','0.17.0.0')) {
    $candidate=Join-Path $root "host-$($pair[0])"
    $workspace=Join-Path $candidate 'workspace'
    $activation=Join-Path $workspace '.governance/state/activation.json'
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($activation))
    [void][IO.Directory]::CreateDirectory("$candidate/installations")
    Set-Content "$candidate/vaw.ps1" '# Inspection fixture'
    Set-Content "$candidate/version.json" (@{version=$pair[0]} | ConvertTo-Json)
    Set-Content "$candidate/installations/installation.json" (@{schemaVersion=1;activationPath=$activation} | ConvertTo-Json)
    Set-Content $activation (@{platformVersion=$pair[1];infrastructureRoot=$candidate;workplacePath=$workspace} | ConvertTo-Json)
    Assert-Refused { Enter-VawBridgeMaintenance $candidate $op } 'inspection only'
    if ((Test-Path -LiteralPath "$candidate/installations/bridge.pause") -or (Test-Path -LiteralPath "$candidate/mcp")) {
        throw 'An inspection host created maintenance state.'
    }
}
'PASS inspection-only generations cannot take a maintenance lease'
Set-Content "$root/version.json" (@{version=$RuntimeVersion} | ConvertTo-Json)
$first=$second=$null
try {
    $first=Test-Startup codex
    $second=Test-Startup claude
    try { $unexpected=Enter-VawBridgeMaintenance $root $op; $unexpected.Stream.Dispose(); throw 'A running server was missed.' }
    catch { if ($_.Exception.GetBaseException() -isnot [IO.IOException]) {throw} }
    Test-Refusal codex
    Assert-Refused { $store.SetEnabled('sample',$root,$false) } 'suspended'
    if (Test-Path -LiteralPath $store.Database) { throw 'SQLite was created while paused.' }
    'PASS two initialized servers prevent exclusive access and the durable pause blocks new requests'
} finally { Stop-FixtureBridge $first; Stop-FixtureBridge $second }
$lease=Enter-VawBridgeMaintenance $root $op
try {
    Test-Refusal claude
    Assert-Refused {Exit-VawBridgeMaintenance $lease ([guid]::NewGuid())} 'matching'
} finally { $lease.Stream.Dispose() }
Test-Refusal codex
Assert-Refused {Enter-VawBridgeMaintenance $root ([guid]::NewGuid())} 'Another maintenance'
$lease=Enter-VawBridgeMaintenance $root $op
Exit-VawBridgeMaintenance $lease $op
Assert-Refused {Enter-VawBridgeMaintenance $root $op} 'new operation'
'PASS lease loss leaves the durable pause in force and a different owner cannot release it'
$window="$root/installations/maintenance-window.json"
foreach ($bad in '{"status":"paused"}','{"status":"failed"}','{"status":"unknown"}','{}','{','{"status":"paused","status":"completed"}') {
    Set-Content $window $bad
    Test-Refusal codex
}
Set-Content $window '{"status":"completed"}'
[void][IO.Directory]::CreateDirectory("$root/.local")
Set-Content "$root/.local/maintenance-window.json" '{"status":"completed"}'
Test-Refusal claude
[IO.File]::Move($window,"$root/window-tested.json")
Set-Content "$root/.local/maintenance-window.json" '{"status":"paused"}'
Test-Refusal claude
Set-Content "$root/.local/maintenance-window.json" '{"status":"completed"}'
Stop-FixtureBridge (Test-Startup codex)
Stop-FixtureBridge (Test-Startup claude)
'PASS malformed, duplicated, unknown, failed, paused and split windows block startup, then both roles recover'
$store.SetEnabled('sample',$root,$false)
$before=(Get-FileHash -LiteralPath $store.Database).Hash
$live=$store.GetType().GetMethod('Open',[Reflection.BindingFlags]'NonPublic,Instance').Invoke($store,@($false))
try {
    $op=[guid]::NewGuid()
    try { $unexpected=Enter-VawBridgeMaintenance $root $op; $unexpected.Stream.Dispose(); throw 'Open connection missed.' }
    catch { if ($_.Exception.GetBaseException() -isnot [IO.IOException]) {throw} }
} finally { $live.Dispose() }
$lease=Enter-VawBridgeMaintenance $root $op
try {
    Assert-Refused {$store.SetEnabled('sample',$root,$true)} 'suspended'
    if ((Get-FileHash -LiteralPath $store.Database).Hash -ne $before) {throw 'Paused database changed.'}
} finally { Exit-VawBridgeMaintenance $lease $op }
if ($store.IsEnabled('sample',$root)) {throw 'Paused change persisted.'}
'PASS Setup must drain its SQLite connection and denied writes leave the database unchanged'
