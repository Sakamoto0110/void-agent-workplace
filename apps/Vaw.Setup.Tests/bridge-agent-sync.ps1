# Run with pwsh -STA. No window is shown, no real profile or database is used.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$AssemblyPath,
    [Parameter(Mandatory)][string]$BridgePath
)
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$true
Add-Type -AssemblyName PresentationFramework
$asm=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
$binary=(Resolve-Path -LiteralPath $BridgePath).ProviderPath
$native=Join-Path (Split-Path -Parent $asm.Location) 'runtimes/win-x64/native/e_sqlite3.dll'
if(Test-Path -LiteralPath $native){[void][Runtime.InteropServices.NativeLibrary]::Load($native)}
$base=[IO.Directory]::CreateTempSubdirectory('vaw-bridge-sync-').FullName
$runtime="$base\runtime"
$repo="$base\Sample"
$processes=[Collections.Generic.List[Diagnostics.Process]]::new()
$flags=[Reflection.BindingFlags]'NonPublic,Instance'
$windowType=$asm.GetType('Vaw.Setup.BridgeWindow')
# Load only the theme. Pumping the real App's dispatcher would launch Setup.
$theme=Get-Content -LiteralPath "$PSScriptRoot/../Vaw.Setup/App.xaml" -Raw
$app=[Windows.Markup.XamlReader]::Parse($theme.Replace('x:Class="Vaw.Setup.App"',''))
$owner=[Windows.Window]::new()
$owner.ShowActivated=$false
$owner.ShowInTaskbar=$false
[void][Windows.Interop.WindowInteropHelper]::new($owner).EnsureHandle()
$previous=[Threading.SynchronizationContext]::Current
[Threading.SynchronizationContext]::SetSynchronizationContext([Windows.Threading.DispatcherSynchronizationContext]::new())

function Read-BridgeControl([string]$Name) { $windowType.GetField($Name,$flags).GetValue($window) }
function Wait-BridgeUi([string]$Stage,[scriptblock]$Ready){
    $deadline=[DateTimeOffset]::UtcNow.AddSeconds(25)
    do {
        $owner.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::Background)
        if (& $Ready) { return }
        if([DateTimeOffset]::UtcNow -ge $deadline){
            throw "Timeout in $Stage. $((Read-BridgeControl state).Text) $((Read-BridgeControl feedback).Text)"
        }
        Start-Sleep -Milliseconds 40
    } while($true)
}
# Exercise the menu and cards through their normal polling handler. Keep the
# main window unloaded so it cannot launch the real installation backend.
function Test-AgentNavigation([string]$Expected,[bool]$Linked) {
    $type=$main.GetType()
    foreach ($method in 'RefreshBridgeScopesAsync','RefreshBridgeLinksAsync') {
        $task=$type.GetMethod($method,$flags).Invoke($main,$null)
        Wait-BridgeUi $method { $task.IsCompleted }
        [void]$task.GetAwaiter().GetResult()
    }
    $status=$type.GetField('bridgeStatus',$flags).GetValue($main)['sample'].Item2
    $button=$main.FindName('BridgeButton')
    if(!$status -or $status.Text -ne $Expected -or $button.IsEnabled -ne $Linked -or
        ($button.Visibility -eq 'Visible') -ne $Linked -or $button.ContextMenu.Items.Count -ne [int]$Linked) {
        throw "Unexpected menu state or MCP card text '$($status.Text)', expected '$Expected'"
    }
    if ($script:cardStatus -and ![object]::ReferenceEquals($script:cardStatus,$status)) {
        throw 'Pairing activity rebuilt the card'
    }
    $script:cardStatus=$status
}
function New-AgentInvitation {
    $task=$admin.CreatePairAsync('sample',$repo,$repo,$false,1)
    Wait-BridgeUi 'create test invitation' { $task.IsCompleted }
    $task.GetAwaiter().GetResult()
}
function Send-AgentRequest($Peer,[hashtable]$Body) {
    $Body.jsonrpc='2.0'
    $Peer.StandardInput.WriteLine(($Body|ConvertTo-Json -Depth 10 -Compress))
    $Peer.StandardInput.Flush()
}
function Receive-AgentRequest($Peer,[int]$Id) {
    $line=$Peer.StandardOutput.ReadLineAsync()
    Wait-BridgeUi "MCP $Id" { $line.IsCompleted }
    $text=$line.GetAwaiter().GetResult()
    if (!$text){throw "MCP peer closed before response $Id"}
    $response=$text|ConvertFrom-Json
    if($response.id -ne $Id -or $response.error -or $response.result.isError){throw "MCP request $Id failed"}
    $response.result.structuredContent
}
function Start-AgentPeer([string]$Role) {
    $start=[Diagnostics.ProcessStartInfo]::new($binary)
    $start.UseShellExecute=$false
    $start.CreateNoWindow=$true
    $start.RedirectStandardInput=$start.RedirectStandardOutput=$start.RedirectStandardError=$true
    $start.WorkingDirectory=$repo
    $start.ArgumentList.Add($Role)
    $start.ArgumentList.Add($runtime)
    foreach($key in 'HOME','USERPROFILE','CODEX_HOME','CLAUDE_CONFIG_DIR','APPDATA','LOCALAPPDATA'){
        $start.Environment[$key]=Join-Path $base $Role
    }
    foreach($key in @($start.Environment.Keys | Where-Object {$_ -like 'GIT_*'})){ $start.Environment.Remove($key)|Out-Null }
    $start.Environment['GIT_CONFIG_NOSYSTEM']='1'
    $start.Environment['GIT_CONFIG_GLOBAL']='NUL'
    $peer=[Diagnostics.Process]::Start($start)
    $processes.Add($peer)
    [void]$peer.StandardError.ReadToEndAsync()
    Send-AgentRequest $peer @{id=1;method='initialize';params=@{protocolVersion='2025-06-18';capabilities=@{};clientInfo=@{name='VAW sync test';version='1'}}}
    [void](Receive-AgentRequest $peer 1)
    Send-AgentRequest $peer @{method='notifications/initialized'}
    $peer
}
function Send-AgentTool($Peer,[int]$Id,[string]$Name,[hashtable]$Parameters){
    Send-AgentRequest $Peer @{id=$Id;method='tools/call';params=@{name=$Name;arguments=$Parameters}}
}

function Test-DesktopScopes([bool]$Joined) {
    $oldLocal,$oldRoaming=$env:LOCALAPPDATA,$env:APPDATA
    try {
        $env:LOCALAPPDATA=$env:APPDATA=Join-Path $base 'profile'
        $sessions=[IO.Directory]::CreateDirectory("$env:APPDATA\Claude\claude-code-sessions\user\account")
        $workspace=[IO.Directory]::CreateDirectory("$base\SampleWorkspace").FullName
        $member=[IO.Directory]::CreateDirectory("$workspace\Sample").FullName
        $sibling=[IO.Directory]::CreateDirectory("$workspace\Other").FullName
        $desktopId=[guid]::NewGuid()
        $path=Join-Path $sessions.FullName "local_$desktopId.json"
        $url="https://claude.ai/epitaxy/local_$desktopId"
        $chat=[Activator]::CreateInstance($asm.GetType('Vaw.Setup.ClaudeChat'),@(0,[IntPtr]::Zero,$url,'Sample'))
        $match=$windowType.GetMethod('MatchesConversation',$flags)
        function Assert-ChatScope([bool]$Expected,[string[]]$Roots,$WorkspaceRoot=$null,$Pair=$null) {
            if ($match.Invoke($window,@($chat,$Roots,$WorkspaceRoot,$Pair)) -ne $Expected) {
                throw "Unexpected Desktop candidate for $Roots and workspace '$WorkspaceRoot'"
            }
        }
        function Set-ChatFolders([string]$Root,[string[]]$Extra=@()) {
            $metadata=@{sessionId="local_$desktopId";cliSessionId=$right;recordKind='ccd'
                originCwd=$Root;cwd=$Root;startListedFolders=$Extra}
            [IO.File]::WriteAllText($path,($metadata|ConvertTo-Json -Compress))
        }
        Assert-ChatScope $false @($repo)
        Set-ChatFolders $repo
        Assert-ChatScope (!$Joined) @($repo)
        if ($Joined) {
            Assert-ChatScope $true @($repo) $null $invite.Id
            Assert-ChatScope $false @($member,$sibling) $workspace $invite.Id
            return
        }
        Set-ChatFolders $workspace
        Assert-ChatScope $false @($repo)
        Assert-ChatScope $false @($member)
        Assert-ChatScope $true @($member,$sibling) $workspace
        Set-ChatFolders $member @($sibling)
        Assert-ChatScope $false @($member)
        Assert-ChatScope $true @($member,$sibling)
        Set-ChatFolders $member @($repo)
        Assert-ChatScope $false @($member,$sibling) $workspace
        Set-ChatFolders $repo
        $copy=[IO.Directory]::CreateDirectory("$env:APPDATA\Claude\claude-code-sessions\user\duplicate")
        [IO.File]::Copy($path,(Join-Path $copy.FullName "local_$desktopId.json"))
        Assert-ChatScope $false @($repo)
        'PASS Project, workspace root, subset, extra folders, metadata drift and duplicate Desktop identities'
    } finally {
        $env:LOCALAPPDATA,$env:APPDATA=$oldLocal,$oldRoaming
    }
}

try {
    [void][IO.Directory]::CreateDirectory("$runtime/scripts")
    [IO.File]::WriteAllText("$runtime/vaw.ps1",'')
    [IO.File]::WriteAllText("$runtime/scripts/bridge-scope.ps1",@'
param($ScopeId,$ScopeRoot,$ProjectRoot)
$repo=Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'Sample'
if($ScopeId -cne 'sample' -or $ScopeRoot -ne $repo -or $ProjectRoot -ne $repo){exit 1}
'allowed'
'@)
    git init --quiet $repo
    $admin=[Activator]::CreateInstance($asm.GetType('Vaw.Bridge.BridgeStore'),@($runtime))
    $admin.SetEnabled('sample',$repo,$true)
    $entry=[Text.Json.Nodes.JsonNode]::Parse('{"id":"sample","type":"project","status":"resolved","skillsEnabled":true}')
    $entry['root']=$repo
    $target=$asm.GetType('Vaw.Setup.Installation').GetMethod('From').Invoke($null,[object[]]@(,$entry))
    $client=[Activator]::CreateInstance($asm.GetType('Vaw.Setup.VawClient'),@($runtime,"$runtime/unused.exe"))
    $window=[Activator]::CreateInstance($windowType,@($owner,$client,$target))
    $settingsDirectory=$env:VAW_SETUP_SETTINGS_DIR
    try {
        $env:VAW_SETUP_SETTINGS_DIR=Join-Path $base 'preferences'
        $main=[Vaw.Setup.MainWindow]::new()
    } finally { $env:VAW_SETUP_SETTINGS_DIR=$settingsDirectory }
    $mt=$main.GetType()
    $rows=[Array]::CreateInstance($target.GetType(),1)
    $rows[0]=$target
    $settings=[Activator]::CreateInstance($asm.GetType('Vaw.Setup.LocalSettings'),[object[]]@($runtime,'',$rows,$null))
    $mt.GetField('client',$flags).SetValue($main,$client)
    $mt.GetField('settings',$flags).SetValue($main,$settings)
    $mt.GetField('fresh',$flags).SetValue($main,$true)
    $main.FindName('Installations').ItemsSource=$rows
    $list=Read-BridgeControl pairs
    $clock=Read-BridgeControl clock
    $diagnostics=Read-BridgeControl diagnostics
    $window.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.FrameworkElement]::LoadedEvent,$window))
    Wait-BridgeUi 'initial load' { $clock.IsEnabled -and !(Read-BridgeControl working) -and !(Read-BridgeControl stale) }
    if($list.Items.Count -ne 0){throw 'Expected an empty test database'}
    $invite=New-AgentInvitation
    $other=New-AgentInvitation
    Wait-BridgeUi 'pair list' { $list.Items.Count -eq 2 }
    Test-AgentNavigation 'No joined chats' $false
    if($list.SelectedItem.Pair.Id -eq $invite.Id){$list.SelectedItem=$list.Items|Where-Object {$_.Pair.Id -eq $other.Id}}
    $list.SelectedItem=$list.Items|Where-Object {$_.Pair.Id -eq $invite.Id}
    Wait-BridgeUi 'operator selection' { !(Read-BridgeControl working) -and $list.SelectedItem.Pair.Id -eq $invite.Id }
    'PASS Open Bridge picked up new invitations and retained a nondefault selection'
    $codex=Start-AgentPeer codex
    $claude=Start-AgentPeer claude
    $left=[guid]::NewGuid().ToString()
    $right=[guid]::NewGuid().ToString()
    Test-DesktopScopes $false
    Send-AgentTool $codex 2 bridge_connect @{chat=$left;worktree=$repo;code=$invite.Code}
    [void](Receive-AgentRequest $codex 2)
    Test-AgentNavigation 'Codex paired only  ·  Claude not joined' $true
    Send-AgentTool $claude 2 bridge_connect @{chat=$right;worktree=$repo;code=$invite.Code}
    [void](Receive-AgentRequest $claude 2)
    Test-DesktopScopes $true
    'PASS Active Claude identity excluded from invitations and retained for its own matching pair'
    Send-AgentTool $claude 3 bridge_wait @{chat=$right;waitSeconds=45}
    Wait-BridgeUi 'listener' {
        (Read-BridgeControl codexStatus).Text -like '*Paired only*Sample*' -and
        (Read-BridgeControl claudeStatus).Text -like '*Listening*Sample*' -and
        $list.SelectedItem.Label -like 'Codex paired only  ·  Claude listening*' -and
        $list.SelectedItem.Pair.Id -eq $invite.Id -and (Read-BridgeControl sendPing).IsEnabled
    }
    'PASS External joins and active Claude listener visible from the real timer'
    Test-AgentNavigation 'Codex paired only  ·  Claude listening' $true
    $request=[guid]::NewGuid().ToString()
    Send-AgentTool $codex 3 bridge_ask @{chat=$left;requestId=$request;message='test';waitSeconds=0}
    if((Receive-AgentRequest $codex 3).state -ne 'pending'){throw 'Send was not queued'}
    if((Receive-AgentRequest $claude 3).requestId -ne $request){throw 'Wrong request received'}
    Send-AgentTool $claude 4 bridge_reply @{chat=$right;requestId=$request;message='ACK'}
    [void](Receive-AgentRequest $claude 4)
    Send-AgentTool $codex 4 bridge_wait @{chat=$left;requestId=$request;waitSeconds=0}
    if((Receive-AgentRequest $codex 4).message -ne 'ACK'){throw 'Wrong reply'}
    $third=New-AgentInvitation
    Wait-BridgeUi 'diagnostic trace and selection' {
        $list.Items.Count -eq 3 -and $list.SelectedItem.Pair.Id -eq $invite.Id -and
        $diagnostics.FindName('TraceId').Text -eq $request -and
        $diagnostics.FindName('TraceStatus').Text -eq 'Round trip complete' -and
        $list.SelectedItem.Label -like 'Codex paired only  ·  Claude paired only*' -and
        (Read-BridgeControl claudeStatus).Text -like '*Paired only*Sample*'
    }
    'PASS Reply trace and idle chat state synchronized while a third pairing arrived'
    Test-AgentNavigation 'Codex paired only  ·  Claude paired only' $true
    Send-AgentTool $claude 5 bridge_leave @{chat=$right}
    if((Receive-AgentRequest $claude 5).state -ne 'disconnected'){throw 'Agent did not close the pair'}
    Wait-BridgeUi 'agent closed pairing' {
        $list.SelectedItem.Pair.Id -eq $invite.Id -and $list.SelectedItem.Label -like 'Closed*' -and
        !(Read-BridgeControl sendPing).IsEnabled -and !(Read-BridgeControl endPair).IsEnabled -and
        !(Read-BridgeControl copyTest).IsEnabled
    }
    if($window.IsVisible -or $owner.IsVisible -or !$clock.IsEnabled){throw 'Unexpected desktop or timer state'}
    'PASS Agent closure disabled actions on the original pairing without manual refresh'
    Test-AgentNavigation 'No joined chats' $false
    'PASS Main menu and MCP card tracked one join, listening, idle and closure without replacing the card'
    # Desktop links use a generated Bridge UUID, independent of either native ID.
    $desktop=[guid]::NewGuid()
    $url="https://claude.ai/epitaxy/local_$desktop"
    $link=[Activator]::CreateInstance($asm.GetType('Vaw.Bridge.DesktopLink'),@($url,[guid]::NewGuid()))
    $available=$admin.GetType().GetMethod('DesktopAvailable',$flags)
    [void]$admin.QueueDesktopProbe('sample',$repo,$other.Id,$link)
    if($available.Invoke($admin,@($url,$desktop,[guid]$right,$null)) -or
        !$available.Invoke($admin,@($url,$desktop,[guid]$right,$other.Id)) -or
        $available.Invoke($admin,@($url,$desktop,[guid]$right,$invite.Id))) {
        throw 'A Desktop link was reusable outside its pairing'
    }
    $admin.Revoke('sample',$other.Id)
    if(!$available.Invoke($admin,@($url,$desktop,[guid]$right,$null)) -or
        $available.Invoke($admin,@($url,$desktop,[guid]$right,$other.Id))) {
        throw 'A closed Desktop link can still dispatch a prompt or blocks a fresh invitation'
    }
    'PASS URL-backed Desktop invitations remain exclusive until closed'
} finally {
    if($main){$main.Close()}
    if($window){$window.Close()}
    foreach($peer in $processes){
        $peer.StandardInput.Close()
        if(!$peer.WaitForExit(5000)){$peer.Kill($true);$peer.WaitForExit()}
        $peer.Dispose()
    }
    [Threading.SynchronizationContext]::SetSynchronizationContext($previous)
    $app.Shutdown()
    $resolved=(Resolve-Path -LiteralPath $base).ProviderPath
    $temp=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([IO.Path]::GetTempPath()))
    if ($resolved -ine $base -or [IO.Path]::GetDirectoryName($resolved) -ine $temp -or
        [IO.Path]::GetFileName($resolved) -notlike 'vaw-bridge-sync-*' -or
        ((Get-Item -LiteralPath $resolved).Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-ChildItem -LiteralPath $resolved -Force -Recurse -Attributes ReparsePoint)) {
        throw 'Unexpected test directory or link. Inspect the fixture before cleanup.'
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
