# Run with PowerShell 7 -STA and a framework-dependent Setup build.
# Exercise the actual WPF presenter with synthetic snapshots, no desktop or real MCP data.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath, [string]$RenderDirectory)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
$asm=[Reflection.Assembly]::LoadFrom($AssemblyPath)
# Pump the test dispatcher without running the real Setup startup handler.
$theme=Get-Content -LiteralPath "$PSScriptRoot/../Vaw.Setup/App.xaml" -Raw
$app=[Windows.Markup.XamlReader]::Parse($theme.Replace('x:Class="Vaw.Setup.App"',''))
$owner=[Windows.Window]::new()
$owner.ShowActivated=$false
$owner.ShowInTaskbar=$false
[void][Windows.Interop.WindowInteropHelper]::new($owner).EnsureHandle()
$flags=[Reflection.BindingFlags]'NonPublic,Instance'
$absent=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$entry=[Text.Json.Nodes.JsonNode]::Parse('{"id":"demo-workspace","type":"workspace","status":"resolved","root":"C:\\Demo","skillsEnabled":true,"childCount":4}')
$installation=$asm.GetType('Vaw.Setup.Installation')
$workspace=$installation.GetMethod('From').Invoke($null,[object[]]@(,$entry))
$client=[Activator]::CreateInstance($asm.GetType('Vaw.Setup.VawClient'),[object[]]@("$absent","$absent\never.exe"))
$windowType=$asm.GetType('Vaw.Setup.BridgeWindow')
$window=[Activator]::CreateInstance($windowType,[object[]]@($owner,$client,$workspace))
function Read-BridgeField([string]$Name) { $windowType.GetField($Name,$flags).GetValue($window) }
$projects=[string[]]@('C:\Demo\Calibrator','C:\Demo\CLI','C:\Demo\Engine','C:\Demo\Studio')
$members=[Array]::CreateInstance($installation,4)
$access=[Collections.Generic.Dictionary[string,bool]]::new()
foreach($i in 0..3) {
    $entry['id']='demo-'+[IO.Path]::GetFileName($projects[$i]).ToLowerInvariant()
    $entry['root']=$projects[$i]
    $entry['type']='project'
    $entry['ownerId']='demo-workspace'
    $members[$i]=$installation.GetMethod('From').Invoke($null,[object[]]@(,$entry))
    $access[$projects[$i]]=$true
}
$windowType.GetMethod('SetWorkspaceProjects',$flags).Invoke($window,[object[]]@(,$projects))
$new=Read-BridgeField newChats
$new.GetType().GetMethod('SetProjects',$flags).Invoke($new,@($members,$projects[2]))
$list=Read-BridgeField pairs
$draft=Read-BridgeField projects
$draft.SelectAll()
$diagnostics=Read-BridgeField diagnostics
$mcp=Read-BridgeField mcpControl
$activity=$mcp.GetType().GetField('activity',$flags).GetValue($mcp)
$tabs=Read-BridgeField tabs
$pairId=[guid]::NewGuid().ToString('N')
$codex=[guid]::NewGuid()
$claude=[guid]::NewGuid()
$now=[DateTimeOffset]::UtcNow
$history=[Array]::CreateInstance($asm.GetType('Vaw.Bridge.Exchange'),1)
$history[0]=[Activator]::CreateInstance($history.GetType().GetElementType(),@(
    [guid]::NewGuid().ToString(), $pairId, 'codex', $now.ToString('O'), $null, $null, $null, 'private message', $null, $false, $null))
$failures=[Array]::CreateInstance($asm.GetType('Vaw.Bridge.BridgeFailure'),0)
function Set-BridgeSnapshot([string]$State) {
    $allowed=$State -ne 'blocked'
    $enabled=$State -in 'waiting','joined','listening','codexOnly','both'
    $id=$null
    if($State -notin 'waiting','expired','starting'){$id=$claude.ToString()}
    $rows=[Array]::CreateInstance($asm.GetType('Vaw.Setup.BridgeWindow+PairRow'),[int]($State -ne 'empty'))
    $selection=$null
    if ($rows.Length) {
        $until=if($State -eq 'expired'){$now.AddMinutes(-5)}else{$now.AddMinutes(10)}
        $pair=[Activator]::CreateInstance($asm.GetType('Vaw.Bridge.Pairing'),@(
            $pairId,'demo-workspace','C:\Demo','group',$codex.ToString(),$id,
            $now.ToString('O'),$now.ToString('O'),$until.ToString('O'),$enabled,$false,30))
        $pair.Projects=$projects
        $pair.CodexCheckout=$projects[2]
        if($id){$pair.ClaudeCheckout=$projects[0]}
        $pair.CodexListening=$State -in 'codexOnly','both'
        $pair.ClaudeListening=$State -in 'listening','both'
        $pair.Starting=$State -eq 'starting'
        $pair.Expired=$State -eq 'expired'
        $pair.Closed=$State -eq 'closed'
        if ($State -eq 'unavailable') {
            $pair.GetType().GetProperty('CodexUnavailable',$flags).SetValue($pair,$true)
            $pair.SavedTitle='Model review'
        }
        if ($pair.Closed) { $pair.SavedTitle='Model review' }
        $launch=$null
        if ($enabled -and $id) {
            $launch=[Activator]::CreateInstance($asm.GetType('Vaw.Bridge.PairedChatResult'),@(
                $pairId,$codex,$claude,'Model review',$projects[2],$projects[0]))
        }
        $rows[0]=[Activator]::CreateInstance($rows.GetType().GetElementType(),@($pair,$launch))
        $selection=$pairId
    }
    $snapshot=[Activator]::CreateInstance($asm.GetType('Vaw.Setup.BridgeWindow+StatusSnapshot'),@(
        $allowed,$access,$rows,$selection,$history,$failures))
    $windowType.GetMethod('ApplyStatus',$flags).Invoke($window,[object[]]@(,$snapshot))
}
[void][Windows.Interop.WindowInteropHelper]::new($window).EnsureHandle()
$prompt=$windowType.GetMethod('EnvironmentPrompt',$flags).Invoke($window,[object[]]@('C:\Demo',$projects))
$footer=$prompt.Content.Children[0]
$buttons=$footer.Children[2].Children
$body=$prompt.Content.Children[1].Content
if ($buttons.Count -ne 2 -or $buttons[0].Content -cne 'Yes' -or $buttons[0].IsDefault -or
    $buttons[1].Content -cne 'Cancel' -or !$buttons[1].IsCancel -or !$buttons[1].IsDefault -or
    $body.Children[3].Text -cne 'C:\Demo' -or $body.Children[5].Text -cne ($projects -join [Environment]::NewLine) -or
    !$body.Children[3].IsReadOnly -or !$body.Children[5].IsReadOnly) {
    throw 'Manual Claude verification must show every folder with a safe default action.'
}
$prompt.Close()
'PASS Manual Claude prompt exposes the workspace root, four project folders and Yes / Cancel'
$canvas=[Windows.Controls.ContentControl]::new()
foreach($name in 'Background','Foreground','FontSize','FontFamily'){$canvas.$name=$window.$name}
$canvas.HorizontalContentAlignment=$canvas.VerticalContentAlignment='Stretch'
$content=$window.Content
$window.Content=$null
$surface=[Windows.Controls.Border]::new()
$surface.Background=$app.FindResource('Background')
$surface.Child=$content
$canvas.Content=$surface
function Test-BridgeLayout([string]$Name,[int]$Width=855,[int]$Height=755) {
    $canvas.Measure([Windows.Size]::new($Width,$Height))
    $canvas.Arrange([Windows.Rect]::new(0,0,$Width,$Height))
    $canvas.UpdateLayout()
    # ListBox.ScrollIntoView can post work after the presenter generates rows.
    $canvas.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ApplicationIdle)
    $canvas.UpdateLayout()
    if($tabs.ActualHeight -lt 165 -or $tabs.TranslatePoint([Windows.Point]::new(0,$tabs.ActualHeight),$canvas).Y -gt $Height+1){
        throw "Bridge controls clipped at $Width x $Height"
    }
    if(!$RenderDirectory){return}
    [void][IO.Directory]::CreateDirectory($RenderDirectory)
    $bitmap=[Windows.Media.Imaging.RenderTargetBitmap]::new($Width,$Height,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($canvas)
    $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[IO.File]::Create((Join-Path $RenderDirectory "$Name.png"))
    try{$encoder.Save($stream)}finally{$stream.Dispose()}
}

Set-BridgeSnapshot empty
Test-BridgeLayout empty
if($list.Visibility -ne 'Collapsed' -or (Read-BridgeField endPair).IsEnabled){throw 'Empty pairing controls'}
Set-BridgeSnapshot waiting
if($list.SelectedItem.Label -notlike 'Codex paired only  ·  Claude not joined*' -or
    (Read-BridgeField claudeStatus).Text -notlike '*Not joined*'){throw 'Missing join confused with idle chat'}
$windowType.GetField('preferredPair',$flags).SetValue($window,$pairId)
(Read-BridgeField invitation).Text='synthetic'
if(!(Read-BridgeField copyInvitation).IsEnabled -or (Read-BridgeField sendPing).IsEnabled){throw 'Invitation action mismatch'}
Set-BridgeSnapshot joined
if((Read-BridgeField invitation).Text -or !(Read-BridgeField copyTest).IsEnabled -or !(Read-BridgeField sendPing).IsEnabled){
    throw 'Fully joined invitation controls'
}
$selected=$list.SelectedItem
foreach($case in @(
    @('joined','Paired only','Paired only'),
    @('codexOnly','Listening','Paired only'),
    @('both','Listening','Listening'),
    @('listening','Paired only','Listening')
)){
    $snapshot,$left,$right=$case
    Set-BridgeSnapshot $snapshot
    if(![object]::ReferenceEquals($selected,$list.SelectedItem)){throw 'Polling replaced a selected pairing'}
    if($selected.Label -notlike "Codex $left  ·  Claude $right*" -or
        (Read-BridgeField codexStatus).Text -notlike "*Codex*$left*Engine*" -or
        (Read-BridgeField claudeStatus).Text -notlike "*Claude*$right*Calibrator*" -or
        [Windows.Automation.AutomationProperties]::GetName((Read-BridgeField codexStatus)) -notlike "Codex*$left*" -or
        [Windows.Automation.AutomationProperties]::GetName((Read-BridgeField claudeStatus)) -notlike "Claude*$right*" -or
        $activity.Text -notlike "*Codex*$left*Claude*$right*"){
        throw "Role, checkout or listener state disagreed for $snapshot"
    }
}
foreach($project in $projects){
    if(!(Read-BridgeField state).Text.Contains([IO.Path]::GetFileName($project))){throw 'Missing shared repository'}
}
Test-BridgeLayout connected
$windowType.GetField('offeredWorkspace',$flags).SetValue($window,$workspace.Root)
$allowedWorkspace=$windowType.GetMethod('ConversationWorkspace',$flags)
if($allowedWorkspace.Invoke($window,(,$projects)) -ne $workspace.Root -or
    $allowedWorkspace.Invoke($window,(,[string[]]@($projects[0])))){throw 'Only the full selection permits the workspace folder'}
$destinations=Read-BridgeField claudeChats
$chat=[Activator]::CreateInstance($asm.GetType('Vaw.Setup.ClaudeChat'),@(0,[IntPtr]::Zero,"https://claude.ai/epitaxy/local_$claude",'Sample'))
$destinations.ItemsSource=@($chat)
$destinations.Visibility='Visible'
if($destinations.SelectedIndex -ne -1 -or (Read-BridgeField link).IsEnabled){throw 'A single candidate was preselected'}
$destinations.SelectedIndex=0
if(!(Read-BridgeField link).IsEnabled){throw 'Explicit candidate selection ignored'}
[void]$draft.SelectedItems.Remove($projects[1])
if($destinations.Items.Count -or $destinations.Visibility -ne 'Collapsed' -or (Read-BridgeField link).IsEnabled){
    throw 'A Claude destination survived a change in invitation scope'
}
$draft.UnselectAll()
if((Read-BridgeField createInvitation).IsEnabled -or !(Read-BridgeField sendPing).IsEnabled -or !(Read-BridgeField copyTest).IsEnabled){
    throw 'Invitation draft and selected pairing became coupled'
}
$draft.SelectAll()
$tabs.SelectedItem=Read-BridgeField diagnosticsTab
Test-BridgeLayout traffic
if($diagnostics.FindName('TraceStatus').Text -ne 'Waiting for read' -or
    $diagnostics.FindName('TraceStages').Children.Count -ne 4 -or
    $diagnostics.FindName('Traffic').SelectedItem.Exchange.Question -or
    (Read-BridgeField messages).Text.Contains('private message')){throw 'Live trace or metadata regression'}
Set-BridgeSnapshot closed
Test-BridgeLayout closed
if($list.SelectedItem.Label -notlike '*Closed*Model review*' -or $new.FindName('Reopen').Visibility -ne 'Collapsed'){
    throw 'A closed chat lost its title or can still be reopened'
}
if($diagnostics.FindName('TraceStatus').Text -notlike '*Closed*' -or
    (Read-BridgeField endPair).IsEnabled -or (Read-BridgeField sendPing).IsEnabled -or
    (Read-BridgeField claudeStatus).Text -notlike '*Closed*'){throw 'Ended pairing still appears active'}
Set-BridgeSnapshot unavailable
Test-BridgeLayout unavailable
if($list.SelectedItem.Label -notlike 'Unavailable*Model review*' -or
    (Read-BridgeField codexStatus).Text -notlike '*Unavailable*' -or
    (Read-BridgeField claudeStatus).Text -like '*Unavailable*' -or
    !(Read-BridgeField removePair).IsEnabled -or (Read-BridgeField removePair).Visibility -ne 'Visible' -or
    (Read-BridgeField sendPing).IsEnabled -or (Read-BridgeField copyTest).IsEnabled -or
    $new.FindName('Reopen').Visibility -ne 'Collapsed'){throw 'Unavailable conversations must allow manual removal only'}
'PASS Unavailable chat identifies the missing side and permits removal without ping or reopen'
Set-BridgeSnapshot starting
if((Read-BridgeField endPair).IsEnabled -or $list.SelectedItem.Label -notlike '*Starting*'){throw 'Pending launch actions'}
Set-BridgeSnapshot expired
if(!(Read-BridgeField endPair).IsEnabled -or (Read-BridgeField sendPing).IsEnabled -or
    $list.SelectedItem.Label -notlike '*expired*'){throw 'Expired pairing cannot be ended'}
Set-BridgeSnapshot blocked
if(!(Read-BridgeField endPair).IsEnabled -or (Read-BridgeField createInvitation).IsEnabled -or
    $new.FindName('Create').IsEnabled -or $list.SelectedItem.Label -notlike '*blocked*'){throw 'Permission and pairing state mismatch'}
$access[$projects[2]]=$false
Set-BridgeSnapshot empty
if($new.FindName('Create').IsEnabled -or (Read-BridgeField createInvitation).IsEnabled){throw 'Disabled repository allowed'}
$access[$projects[2]]=$true
Set-BridgeSnapshot listening
$windowType.GetMethod('ShowNewChats',$flags).Invoke($window,@())
Test-BridgeLayout short 630 485
if(!$new.FindName('Create').IsEnabled -or $new.FindName('Reopen').Visibility -ne 'Visible'){throw 'New or existing chats unreachable'}
if($new.FindName('Reopen').Content -cne 'Reopen chats' -or $new.FindName('Reopen').ToolTip -match 'listen' -or
    !$new.FindName('CheckFolders').IsEnabled){throw 'Folder verification is not a separate action'}
$codexList=$new.FindName('Codex')
$chosen=$codexList.ItemContainerGenerator.ContainerFromIndex(2)
$top=$chosen.TranslatePoint([Windows.Point]::new(0,0),$codexList).Y
if($top -lt 0 -or $top+$chosen.ActualHeight -gt $codexList.ActualHeight+1){throw 'Selected checkout clipped in a compact window'}
$reportType=$asm.GetType('Vaw.Setup.ClaudeFolderReport',$true)
$report=[Activator]::CreateInstance($reportType,@('0 additional  ·  4 inside starting folder',
    ("Starting folder  ·  C:\Demo"+[Environment]::NewLine+(($projects|ForEach-Object {"Inside starting folder  ·  $_"}) -join [Environment]::NewLine)),$false))
$checkField=$windowType.GetField('folderCheck',$flags)
$tuple=[Nullable]::GetUnderlyingType($checkField.FieldType)
$checkField.SetValue($window,[Activator]::CreateInstance($tuple,@($pairId,$report)))
$new.GetType().GetMethod('SetWorkspace',$flags).Invoke($new,@($workspace.Root))
$new.FindName('WorkspaceStart').IsChecked=$true
Set-BridgeSnapshot listening
$panel=$new.FindName('FolderCheck')
if($panel.Visibility -ne 'Visible' -or $new.FindName('FolderSummary').Text -notlike 'Claude folders*0 additional*4 inside*' -or
    $new.FindName('FolderDetails').Text -ne $report.Details){throw 'Incomplete folder report'}
$panel.IsExpanded=$true
Set-BridgeSnapshot joined
if(!$panel.IsExpanded){throw 'Polling collapsed the folder details'}
Test-BridgeLayout folders
Test-BridgeLayout foldersShort 630 485
Set-BridgeSnapshot closed
if($panel.Visibility -ne 'Collapsed' -or $new.FindName('FolderDetails').Text -or $new.FindName('CheckFolders').IsEnabled){
    throw 'Folder details survived closure'
}
Set-BridgeSnapshot listening
'PASS Reopen label, independent per-pair Claude folder details and closed state'
if($window.IsVisible -or $owner.IsVisible -or (Test-Path -LiteralPath $absent)){throw 'Unexpected desktop or runtime activity'}
'PASS Bridge access, selection, listening, checkout identity, scope, expiry, close, diagnostics and small-window layout'

# Keep the same IDs across refreshes. The selected pairings move, close and
# disappear while the user keeps a sort order and an unrelated row arrives.
function Set-GridSnapshot([int[]]$Numbers,[bool]$Ended=$false) {
    $rows=[Array]::CreateInstance($asm.GetType('Vaw.Setup.BridgeWindow+PairRow'),$Numbers.Length)
    foreach($i in 0..($Numbers.Length-1)) {
        $number=$Numbers[$i]
        $expired=$number -eq 2
        $active=$number -in 1,3 -and !$Ended
        $chat=$expired ? $null : $claude.ToString()
        $id=$number.ToString('x8').PadRight(32,'0')
        $pair=[Activator]::CreateInstance($asm.GetType('Vaw.Bridge.Pairing'),@(
            $id,'demo-workspace','C:\Demo','group',$codex.ToString(),$chat,
            $now.ToString('O'),$now.ToString('O'),$now.AddMinutes(10).ToString('O'),$active,$false,30))
        $pair.Projects=$projects
        $pair.Closed=!$active -and !$expired
        $pair.Expired=$expired
        $pair.SavedTitle=@('','Workspace review','Build checks','Release notes','Integration','Studio','Documentation')[$number]
        $rows[$i]=[Activator]::CreateInstance($rows.GetType().GetElementType(),@($pair,$null))
    }
    $snapshot=[Activator]::CreateInstance($asm.GetType('Vaw.Setup.BridgeWindow+StatusSnapshot'),@(
        $true,$access,$rows,$null,$history,$failures))
    $windowType.GetMethod('ApplyStatus',$flags).Invoke($window,[object[]]@(,$snapshot))
}
$tabs.SelectedIndex=0
$table=Read-BridgeField pairingTable
$list.UnselectAll()
Set-GridSnapshot @(4,1,5,2,3)
if($list.SelectionMode -ne 'Extended'){throw 'Single selection only'}
$first=$list.Items[1]
$second=$list.Items[4]
[void]$list.SelectedItems.Add($first)
[void]$list.SelectedItems.Add($second)
if((Read-BridgeField endPair).Content -ne 'End (2)' -or !(Read-BridgeField endPair).IsEnabled -or
    (Read-BridgeField sendPing).Visibility -ne 'Visible' -or (Read-BridgeField removePair).Visibility -ne 'Collapsed'){
    throw 'Matching active selection actions'
}
foreach ($column in 'Projects','ID','Status') {
    $header=$table.FindName($column)
    $field=@{Projects='Title';ID='ShortCode';Status='Status'}[$column]
    foreach($reverse in $false,$true) {
        $header.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
        $values=@($list.Items | ForEach-Object { $_.$field })
        if(($values -join ',') -ne (($values | Sort-Object -Descending:$reverse) -join ',') -or
            $list.SelectedItems.Count -ne 2 -or !$list.SelectedItems.Contains($first) -or !$list.SelectedItems.Contains($second)){
            throw "Sort failed or changed the selection for $column"
        }
    }
}
Set-GridSnapshot @(6,4,1,5,2,3) $true
if((Read-BridgeField removePair).Content -ne 'Remove (2)' -or !(Read-BridgeField removePair).IsEnabled -or
    (Read-BridgeField endPair).Visibility -ne 'Collapsed' -or !$list.SelectedItems.Contains($first) -or
    !$list.SelectedItems.Contains($second)){throw 'Close lost the selection'}
Test-BridgeLayout pairing-grid
$list.SelectAll()
foreach($name in 'sendPing','endPair','removePair'){
    if((Read-BridgeField $name).Visibility -ne 'Collapsed'){throw "Mixed selection exposed $name"}
}
if(!(Read-BridgeField reload).IsEnabled -or $list.SelectedItems.Count -ne 6){throw 'Mixed selection lost refresh'}
Test-BridgeLayout mixed-grid 630 485
$list.UnselectAll()
[void]$list.SelectedItems.Add($first)
[void]$list.SelectedItems.Add($second)
Set-GridSnapshot @(6,4,5,2) $true
if($list.SelectedItems.Count){throw 'Removal silently selected another target'}
Set-BridgeSnapshot listening
'PASS Sort, multi-selection, mixed status, selection after close, removal and compact layout'

# Control continuation order on the STA. A failed read, a superseded poll and a
# completed read during shutdown must never grant access or change the selection.
function Complete-BridgeRead([Threading.Tasks.Task]$Task) {
    $dispatcher=[Windows.Threading.Dispatcher]::CurrentDispatcher
    $until=[DateTimeOffset]::UtcNow.AddSeconds(10)
    while (!$Task.IsCompleted) {
        if ([DateTimeOffset]::UtcNow -gt $until) {throw 'Bridge read did not yield to the dispatcher'}
        $dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::Background)
        Start-Sleep -Milliseconds 5
    }
}
$sync=[Threading.SynchronizationContext]::Current
[Threading.SynchronizationContext]::SetSynchronizationContext([Windows.Threading.DispatcherSynchronizationContext]::new())
try {
    $read=$windowType.GetMethod('ReadStatusAsync',$flags)
    $invalid=Join-Path $absent 'mcp/bridge.sqlite'
    [void][IO.Directory]::CreateDirectory($invalid)
    try {
        $failedRead=$read.Invoke($window,@($true))
        Complete-BridgeRead $failedRead
        if(!$failedRead.IsFaulted -or !$failedRead.Exception.GetBaseException().Message.Contains('regular file') -or
            (Read-BridgeField sendPing).IsEnabled -or (Read-BridgeField createInvitation).IsEnabled -or
            (Read-BridgeField endPair).IsEnabled -or (Read-BridgeField messages).Text -or
            (Read-BridgeField claudeStatus).ToolTip -or $activity.Text -like '*Listening*' -or
            [Windows.Automation.AutomationProperties]::GetName((Read-BridgeField claudeStatus))){
            throw 'A failed status read retained an actionable pairing'
        }
        $new.FindName('ChatName').Text='Draft'
        if($new.FindName('Create').IsEnabled){throw 'Editing a draft bypassed unavailable access'}
    } finally {
        [IO.Directory]::Delete($invalid)
        [IO.Directory]::Delete((Join-Path $absent 'mcp'))
        [IO.Directory]::Delete($absent)
    }
    $normal=$read.Invoke($window,@($true))
    Complete-BridgeRead $normal
    if(!$normal.IsCompletedSuccessfully -or !(Read-BridgeField enabled).IsEnabled -or $list.Items.Count){
        throw 'A later successful read did not recover from a stale result'
    }
    Set-BridgeSnapshot listening
    $superseded=$read.Invoke($window,@($true))
    $work=[Func[Threading.Tasks.Task]]{[Threading.Tasks.Task]::CompletedTask}
    $action=$windowType.GetMethod('RunAsync',$flags).Invoke($window,@($work))
    Complete-BridgeRead $action
    Complete-BridgeRead $superseded
    if(!$action.IsCompletedSuccessfully -or !$superseded.IsCompletedSuccessfully -or $list.SelectedItem.Pair.Id -ne $pairId){
        throw 'A superseded poll overwrote newer state'
    }
    $clock=Read-BridgeField clock
    $clock.Start()
    $last=$read.Invoke($window,@($true))
    $window.Close()
    Complete-BridgeRead $last
    if(!$last.IsCompletedSuccessfully -or $clock.IsEnabled -or $list.SelectedItem.Pair.Id -ne $pairId){
        throw 'A late result updated the closed window or left its timer running'
    }
} finally { [Threading.SynchronizationContext]::SetSynchronizationContext($sync) }
'PASS Read failure, recovery, superseded refresh and shutdown'
$app.Shutdown()
