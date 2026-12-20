# Use a framework-dependent Setup build. All identities and repos are disposable.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$true
$asm=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
$sqlite=Join-Path (Split-Path -Parent $asm.Location) 'runtimes/win-x64/native/e_sqlite3.dll'
if(Test-Path -LiteralPath $sqlite){[void][Runtime.InteropServices.NativeLibrary]::Load($sqlite)}
$flags=[Reflection.BindingFlags]'NonPublic,Instance'
$launchType=$asm.GetType('Vaw.Bridge.PairedChatResult',$true)
$nativeType=$asm.GetType('Vaw.Bridge.NativeClaudeSession',$true)
$workspaceProperty=$launchType.GetProperty('WorkspaceRoot',$flags)
$nativeProperty=$launchType.GetProperty('NativeClaude',$flags)
$base=[IO.Directory]::CreateTempSubdirectory('vaw-native-launch-').FullName
$runtime="$base\runtime"
$root="$base\Test Workspace"
$projects=[string[]]@('Editor','Engine','Inspector','Library' | ForEach-Object {Join-Path $root $_})
$timeout=[Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(120))
$token=$timeout.Token

function Invoke-LaunchStore([string]$Method,[object[]]$Arguments) {
    $store.GetType().GetMethod($Method,$flags).Invoke($store,$Arguments)
}
function New-PendingLaunch {
    $task=Invoke-LaunchStore LaunchInvitationAsync @('test',$root,$projects,$false,30,$token)
    $invite=$task.GetAwaiter().GetResult()
    $thread=[guid]::NewGuid()
    $chat=[guid]::NewGuid()
    [void]$store.JoinAsync('codex',$thread,$invite.Code,$projects[0],$token).GetAwaiter().GetResult()
    if(Invoke-LaunchStore HasClaudeJoin @($invite.Id,$chat,$projects[1])){throw 'Missing Claude join accepted'}
    [void]$store.JoinAsync('claude',$chat,$invite.Code,$projects[1],$token).GetAwaiter().GetResult()
    if(!(Invoke-LaunchStore HasClaudeJoin @($invite.Id,$chat,$projects[1])) -or
        (Invoke-LaunchStore HasClaudeJoin @($invite.Id,$chat,$projects[0])) -or
        (Invoke-LaunchStore HasClaudeJoin @($invite.Id,[guid]::NewGuid(),$projects[1]))){
        throw 'Claude join was not matched by invitation, UUID and checkout'
    }
    [Activator]::CreateInstance($launchType,@($invite.Id,$thread,$chat,'Launch',$projects[0],$projects[1]))
}
function Read-LaunchReceipts {
    Invoke-LaunchStore LaunchedChats (,$store.List('test',$root))
}
function Assert-LaunchDenied([scriptblock]$Action,[string]$Reason) {
    try { [void](& $Action) }
    catch {
        if($_.Exception.GetBaseException().Message -notlike "*$Reason*"){throw}
        return
    }
    throw "The store accepted an invalid launch. Expected $Reason"
}

try {
    [void][IO.Directory]::CreateDirectory("$runtime/scripts")
    [IO.File]::WriteAllText("$runtime/scripts/bridge-scope.ps1",@'
# vaw.bridge.scope-set/1
param($ScopeId,$ScopeRoot,$ProjectRoot,$ProjectRootsJson)
$expected=Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'Test Workspace'
if($ScopeId -cne 'test' -or $ScopeRoot -ne $expected){exit 1}
if(!$ProjectRootsJson){'allowed';return}
if(($ProjectRootsJson | ConvertFrom-Json).Count -ne 4){exit 1}
'allowed/4'
'@)
    foreach($project in $projects){git init --quiet --template= $project}
    $store=[Activator]::CreateInstance($asm.GetType('Vaw.Bridge.BridgeStore',$true),@($runtime))
    $store.SetEnabled('test',$root,$true)
    $old=New-PendingLaunch
    Invoke-LaunchStore ConfirmLaunch @('test',$root,$projects,$old,$token)
    if(!$old.Equals((Read-LaunchReceipts)[$old.PairId])){throw 'Legacy launch could not be read'}

    $launch=New-PendingLaunch
    $desktop=[guid]::NewGuid()
    $cli=[guid]::NewGuid()
    $binding=[Activator]::CreateInstance($nativeType,@($desktop,$cli,'local-test'))
    $workspaceProperty.SetValue($launch,$root)
    $nativeProperty.SetValue($launch,$binding)
    Invoke-LaunchStore ConfirmLaunch @('test',$root,$projects,$launch,$token)
    $saved=Read-LaunchReceipts
    if(!$launch.Equals($saved[$launch.PairId]) -or !$old.Equals($saved[$old.PairId])){throw 'Launch identities changed'}
    foreach($entry in $old,$launch){
        $allowed=Invoke-LaunchStore CheckReopen @('test',$root,$saved[$entry.PairId],$token)
        if(Compare-Object $projects $allowed){throw 'Incorrect repository scope during reopen'}
    }
    if(Invoke-LaunchStore HasClaudeJoin @($launch.PairId,$launch.ClaudeSession,$projects[1])){
        throw 'A confirmed session was mistaken for a pending join'
    }
    $nativeProperty.SetValue($launch,[Activator]::CreateInstance($nativeType,@($desktop,$cli,'other')))
    Assert-LaunchDenied {Invoke-LaunchStore CheckReopen @('test',$root,$launch,$token)} 'saved Claude session'
    $nativeProperty.SetValue($launch,$null)
    Assert-LaunchDenied {Invoke-LaunchStore CheckReopen @('test',$root,$launch,$token)} 'saved Claude session'
    'PASS Live join, native and legacy identity round trip, four repositories and stale reopen rejection'

    $url="https://claude.ai/epitaxy/local_$desktop"
    if((Invoke-LaunchStore DesktopAvailable @($url,$desktop,[guid]::NewGuid(),$null)) -or
        (Invoke-LaunchStore DesktopAvailable @('other',[guid]::NewGuid(),$cli,$null))){
        throw 'An active native session was offered for another invitation'
    }
    $duplicate=New-PendingLaunch
    $nativeProperty.SetValue($duplicate,$binding)
    Assert-LaunchDenied {Invoke-LaunchStore ConfirmLaunch @('test',$root,$projects,$duplicate,$token)} 'already paired'
    if((Read-LaunchReceipts).ContainsKey($duplicate.PairId) -or
        !(Invoke-LaunchStore HasClaudeJoin @($duplicate.PairId,$duplicate.ClaudeSession,$projects[1]))){
        throw 'Failed identity check committed part of a launch'
    }
    $store.Revoke('test',$duplicate.PairId)
    $store.Revoke('test',$launch.PairId)
    if(!(Invoke-LaunchStore DesktopAvailable @($url,$desktop,$cli,$null))){throw 'Closed identity remained reserved'}
    'PASS Native identity exclusion, transactional rollback and release after closure'
} finally {
    $timeout.Dispose()
    $resolved=(Resolve-Path -LiteralPath $base).ProviderPath
    $temp=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([IO.Path]::GetTempPath()))
    if($resolved -ine $base -or [IO.Path]::GetDirectoryName($resolved) -ine $temp -or
        [IO.Path]::GetFileName($resolved) -notlike 'vaw-native-launch-*' -or
        ((Get-Item -LiteralPath $resolved).Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-ChildItem -LiteralPath $resolved -Force -Recurse -Attributes ReparsePoint)){
        throw 'Unexpected temporary directory or link'
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
