# Exercise saved launches, manual joins and explicit removal in a private runtime.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$true
$asm=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
$sqlite=Join-Path (Split-Path -Parent $asm.Location) 'runtimes/win-x64/native/e_sqlite3.dll'
if(Test-Path -LiteralPath $sqlite){[void][Runtime.InteropServices.NativeLibrary]::Load($sqlite)}
$flags=[Reflection.BindingFlags]'Public,NonPublic,Instance'
$launchType=$asm.GetType('Vaw.Bridge.PairedChatResult',$true)
$pairType=$asm.GetType('Vaw.Bridge.Pairing',$true)
$base=[IO.Directory]::CreateTempSubdirectory('vaw-unavailable-').FullName
$runtime="$base\runtime"
$root="$base\Test Workspace"
$projects=[string[]]@("$root\Editor","$root\Engine")
$timeout=[Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(120))
$token=$timeout.Token
$original=@{}

function Invoke-PairStore([string]$Method,[object[]]$Arguments=@()) {
    $store.GetType().GetMethod($Method,$flags).Invoke($store,$Arguments)
}
function New-TestPair([string]$Kind) {
    $manual=$Kind -eq 'Manual'
    $pending=if($manual){$store.CreateWorkspacePairAsync('test',$root,$projects,$false,30)}
        else{Invoke-PairStore LaunchInvitationAsync @('test',$root,$projects,$false,30,$token)}
    $invite=$pending.GetAwaiter().GetResult()
    $thread=[guid]::NewGuid()
    $chat=[guid]::NewGuid()
    [void]$store.JoinAsync('codex',$thread,$invite.Code,$projects[0],$token).GetAwaiter().GetResult()
    [void]$store.JoinAsync('claude',$chat,$invite.Code,$projects[1],$token).GetAwaiter().GetResult()
    $launch=[Activator]::CreateInstance($launchType,@($invite.Id,$thread,$chat,$Kind,$projects[0],$projects[1]))
    if($Kind -eq 'Native'){
        $launchType.GetProperty('WorkspaceRoot',$flags).SetValue($launch,$root)
        $launchType.GetProperty('NativeClaude',$flags).SetValue($launch,$binding)
    }
    if(!$manual){Invoke-PairStore ConfirmLaunch @('test',$root,$projects,$launch,$token)}
    return $launch
}
function Set-DeletionMarker([guid]$Id) {
    [IO.File]::WriteAllText("$scope\deleted_$Id",[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds().ToString())
}
function Read-SessionDisplay {
    $rows=@{}
    foreach($row in (Invoke-PairStore DisplaySessions @($store.List('test',$root),$true))){$rows[$row.Id]=$row}
    return $rows
}
function Assert-Session($Row,[bool]$Unavailable) {
    if(!$Row -or $Row.Closed -or $Row.Enabled -eq $Unavailable -or
        $pairType.GetProperty('CodexUnavailable',$flags).GetValue($Row) -or
        $pairType.GetProperty('ClaudeUnavailable',$flags).GetValue($Row) -ne $Unavailable -or
        $pairType.GetProperty('Unavailable',$flags).GetValue($Row) -ne $Unavailable){
        throw "Unexpected session status for $($Row.SavedTitle). Expected Claude unavailable=$Unavailable."
    }
}
function Assert-RemovalDenied([string]$Path,$Row) {
    try {Invoke-PairStore RemovePairing @('test',$Path,$Row)}
    catch {if($_.Exception.GetBaseException() -is [InvalidOperationException]){return}; throw}
    throw 'An unsafe or stale removal was accepted.'
}

try {
    foreach($name in 'LOCALAPPDATA','APPDATA','USERPROFILE','CODEX_HOME'){
        $original[$name]=[Environment]::GetEnvironmentVariable($name)
        [void][IO.Directory]::CreateDirectory("$base\$name")
        [Environment]::SetEnvironmentVariable($name,"$base\$name")
    }
    $scope="$env:LOCALAPPDATA\Claude-Data\claude_test\claude-code-sessions\account\scope"
    [void][IO.Directory]::CreateDirectory($scope)
    [void][IO.Directory]::CreateDirectory("$runtime\scripts")
    [IO.File]::WriteAllText("$runtime\scripts\bridge-scope.ps1",@'
# vaw.bridge.scope-set/1
param($ScopeId,$ScopeRoot,$ProjectRoot,$ProjectRootsJson)
if($ScopeId -cne 'test' -or $ScopeRoot -ne (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'Test Workspace')){exit 1}
if(!$ProjectRootsJson){'allowed';return}
if(($ProjectRootsJson | ConvertFrom-Json).Count -ne 2){exit 1}
'allowed/2'
'@)
    foreach($project in $projects){git init --quiet --template= $project}
    $store=[Activator]::CreateInstance($asm.GetType('Vaw.Bridge.BridgeStore',$true),@($runtime))
    $store.SetEnabled('test',$root,$true)
    $desktop=[guid]::NewGuid()
    $cli=[guid]::NewGuid()
    $binding=[Activator]::CreateInstance($asm.GetType('Vaw.Bridge.NativeClaudeSession',$true),
        @($desktop,$cli,[guid]::NewGuid().ToString()))
    $legacy=New-TestPair Legacy
    $native=New-TestPair Native
    $manual=New-TestPair Manual
    Start-Sleep -Milliseconds 10
    foreach($id in $native.ClaudeSession,$cli,$manual.ClaudeSession){Set-DeletionMarker $id}
    $rows=Read-SessionDisplay
    foreach($pair in $native,$legacy,$manual){Assert-Session $rows[$pair.PairId] $false}
    if(@(Invoke-PairStore DisplayLinks).Count -ne 3){throw 'A healthy pairing was hidden'}
    Assert-RemovalDenied $root $rows[$native.PairId]
    'PASS Missing records, synthetic and CLI identities and manual joins do not imply deletion'

    Set-DeletionMarker $desktop
    Set-DeletionMarker $legacy.ClaudeSession
    $before=(Get-FileHash -LiteralPath $store.Database).Hash
    $rows=Read-SessionDisplay
    Assert-Session $rows[$native.PairId] $true
    Assert-Session $rows[$legacy.PairId] $true
    Assert-Session $rows[$manual.PairId] $false
    if(@(Invoke-PairStore DisplayLinks).Count -ne 1){throw 'Unavailable chats still appear in navigation'}
    if((Get-FileHash -LiteralPath $store.Database).Hash -cne $before -or
        @(Invoke-PairStore LinkedPairings).Count -ne 3 -or
        (Invoke-PairStore LaunchedChats (,$store.List('test',$root))).Count -ne 2){
        throw 'Status checks mutated the persisted pairings or receipts'
    }
    Assert-RemovalDenied "$root\Other" $rows[$native.PairId]
    $stale=$rows[$native.PairId]
    [IO.File]::WriteAllText("$scope\local_$desktop.json",'{}')
    Assert-RemovalDenied $root $stale
    $rows=Read-SessionDisplay
    Assert-Session $rows[$native.PairId] $false
    if(@(Invoke-PairStore DisplayLinks).Count -ne 2){throw 'Restored session missing from navigation'}
    'PASS Exact Desktop and legacy identity, read-only display, restored chat and stale removal rejection'

    Invoke-PairStore RemovePairing @('test',$root,$rows[$legacy.PairId])
    $rows=Read-SessionDisplay
    if($rows.Count -ne 2 -or $rows.ContainsKey($legacy.PairId)){throw 'Removal did not target one pairing'}
    Assert-Session $rows[$native.PairId] $false
    Assert-Session $rows[$manual.PairId] $false
    if(!(Invoke-PairStore LaunchedChats (,$store.List('test',$root))).ContainsKey($native.PairId)){
        throw 'A retained launch lost its receipt'
    }
    'PASS Explicit removal affects exactly one unavailable pairing and preserves other chats'

    Invoke-PairStore ReconcileDeleted @('test',$root,$token)
    if($store.List('test',$root).Count -ne 2){throw 'Restored session removed during reconciliation'}
    $kept=New-TestPair Retained
    [IO.File]::Delete("$scope\local_$desktop.json")
    Assert-Session ((Read-SessionDisplay)[$native.PairId]) $true
    Invoke-PairStore ReconcileDeleted @('test',"$root\Other",$token)
    if($store.List('test',$root).Count -ne 3){throw 'Reconciliation escaped its installation root'}
    Invoke-PairStore ReconcileDeleted @('test',$root,$token)
    $first=@(Invoke-PairStore RemovalHistory @('test',$root))
    if($first.Count -ne 2){throw 'Reconciliation did not archive exactly one confirmed deletion'}
    $store=[Activator]::CreateInstance($asm.GetType('Vaw.Bridge.BridgeStore',$true),@($runtime))
    Invoke-PairStore ReconcileDeleted @('test',$root,$token)
    $rows=Read-SessionDisplay
    if($rows.Count -ne 2 -or $rows.ContainsKey($native.PairId)){throw 'Confirmed deletion left an active pairing'}
    Assert-Session $rows[$kept.PairId] $false
    Assert-Session $rows[$manual.PairId] $false
    $history=@(Invoke-PairStore RemovalHistory @('test',$root))
    $auto=$history | Where-Object PairId -eq $native.PairId
    $explicit=$history | Where-Object PairId -eq $legacy.PairId
    if($history.Count -ne 2 -or !$first[0].Equals($history[0]) -or !$first[1].Equals($history[1]) -or
        $auto.Reason -cne 'claude-deleted' -or $auto.Title -cne 'Native' -or
        !$auto.RemovedAt -or !$auto.DeletedAt -or $explicit.Reason -cne 'manual' -or
        $explicit.Title -cne 'Legacy' -or !$explicit.RemovedAt -or
        @(Invoke-PairStore RemovalHistory @('test',"$root\Other")).Count -ne 0){
        throw 'Missing, duplicated or cross-root removal history'
    }
    'PASS Automatic reconciliation targets confirmed deletions and preserves scoped, durable removal history'
} finally {
    foreach($key in $original.Keys){[Environment]::SetEnvironmentVariable($key,$original[$key])}
    $timeout.Dispose()
    $resolved=(Resolve-Path -LiteralPath $base).ProviderPath
    $temp=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([IO.Path]::GetTempPath()))
    if($resolved -ine $base -or [IO.Path]::GetDirectoryName($resolved) -ine $temp -or
        [IO.Path]::GetFileName($resolved) -notlike 'vaw-unavailable-*' -or
        ((Get-Item -LiteralPath $resolved).Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-ChildItem -LiteralPath $resolved -Force -Recurse -Attributes ReparsePoint)){
        throw 'Unexpected temporary directory or link'
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
