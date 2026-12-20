# Exercise the real workspace picker without opening a window, creating a pairing or sending a prompt.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath, [string]$RenderPath, [string]$LinkedRenderPath, [string]$WorkspaceRenderPath)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
$asm=[Reflection.Assembly]::LoadFrom($AssemblyPath)
$app=[Vaw.Setup.App]::new()
$app.InitializeComponent()
$owner=[Windows.Window]::new()
$owner.ShowActivated=$false
$owner.ShowInTaskbar=$false
[void][Windows.Interop.WindowInteropHelper]::new($owner).EnsureHandle()
$flags=[Reflection.BindingFlags]'NonPublic,Instance'
$absent=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$entry=[Text.Json.Nodes.JsonNode]::Parse('{"id":"sample","type":"workspace","status":"resolved","root":"C:\\Demo\\Sample","skillsEnabled":true,"childCount":4}')
$row=$asm.GetType('Vaw.Setup.Installation').GetMethod('From').Invoke($null,[object[]]@(,$entry))
$client=[Activator]::CreateInstance($asm.GetType('Vaw.Setup.VawClient'),[object[]]@("$absent","$absent\never.exe"))
$bridgeType=$asm.GetType('Vaw.Setup.BridgeWindow')
$bridge=[Activator]::CreateInstance($bridgeType,[object[]]@($owner,$client,$row))
$choose=$bridgeType.GetMethod('SelectMember',$flags)
$members=$bridgeType.GetField('projects',$flags).GetValue($bridge)
$projects=[string[]]@('C:\Demo\Sample\Calibrator','C:\Demo\Sample\CLI','C:\Demo\Sample\Engine','C:\Demo\Sample\Studio')
$bridgeType.GetMethod('SetWorkspaceProjects',$flags).Invoke($bridge,[object[]]@(,$projects))
$choose.Invoke($bridge,@($projects[1]))
$all=$bridgeType.GetField('selectAll',$flags).GetValue($bridge)
$clear=$bridgeType.GetField('clearSelection',$flags).GetValue($bridge)
$all.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent,$all))
if($members.SelectedItems.Count -ne 4 -or $all.IsEnabled -or !$clear.IsEnabled){throw 'Selection controls did not handle four members'}
$privateStatic=[Reflection.BindingFlags]'NonPublic,Static'
$message=$bridgeType.GetMethod('ChatInvitation',$privateStatic).Invoke($null,[object[]]@('sample-code',$projects))
$prompt=$bridgeType.GetMethod('SetupPrompt',$privateStatic).Invoke($null,[object[]]@([guid]::NewGuid(),$projects,[guid]::NewGuid(),'sample-code'))
foreach ($root in $projects) { if (!$prompt.Contains($root) -or !$message.Contains($root)){throw 'The invitation lost a valid repository root'} }
$canvas=[Windows.Controls.ContentControl]::new()
foreach($name in 'Background','Foreground','FontSize','FontFamily'){$canvas.$name=$bridge.$name}
$canvas.HorizontalContentAlignment=$canvas.VerticalContentAlignment='Stretch'
$content=$bridge.Content
$bridge.Content=$null
$surface=[Windows.Controls.Border]::new()
$surface.Background=$app.FindResource('Background')
$surface.Child=$content
$canvas.Content=$surface
$width=835;$height=755
function Set-PickerHeight([int]$Value) {
    $canvas.Measure([Windows.Size]::new($width,$Value))
    $canvas.Arrange([Windows.Rect]::new(0,0,$width,$Value))
    $canvas.UpdateLayout()
}
function Resize-PickerList($Grip,[double]$Delta) {
    $Grip.RaiseEvent([Windows.Controls.Primitives.DragDeltaEventArgs]::new(0,$Delta))
    $canvas.UpdateLayout()
}
function Send-PickerKey($Grip,[Windows.Input.Key]$Key) {
    $source=[Windows.Interop.HwndSource]::FromHwnd([Windows.Interop.WindowInteropHelper]::new($owner).Handle)
    $event=[Windows.Input.KeyEventArgs]::new([Windows.Input.Keyboard]::PrimaryDevice,$source,0,$Key)
    $event.RoutedEvent=[Windows.Input.Keyboard]::KeyDownEvent
    $Grip.RaiseEvent($event)
    $canvas.UpdateLayout()
    if (!$event.Handled -or !$Grip.Focusable -or !$Grip.IsTabStop -or ![Windows.Automation.AutomationProperties]::GetName($Grip)) {
        throw "The list grip did not support keyboard access for $Key."
    }
}
function Reset-PickerList($Grip) {
    $event=[Windows.Input.MouseButtonEventArgs]::new([Windows.Input.Mouse]::PrimaryDevice,0,[Windows.Input.MouseButton]::Left)
    $event.RoutedEvent=[Windows.Controls.Control]::MouseDoubleClickEvent
    $Grip.RaiseEvent($event)
    $canvas.UpdateLayout()
}
Set-PickerHeight $height
$bitmap=[Windows.Media.Imaging.RenderTargetBitmap]::new($width,$height,96,96,[Windows.Media.PixelFormats]::Pbgra32)
$bitmap.Render($canvas)
$last = $members.ItemContainerGenerator.ContainerFromIndex(3)
if (!$last -or $last.TranslatePoint([Windows.Point]::new(0,0),$members).Y + $last.ActualHeight -gt $members.ActualHeight + 1) { throw 'Four repositories should be visible together.' }
$clear.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent,$clear))
if($members.SelectedItems.Count -or !$all.IsEnabled -or $clear.IsEnabled){throw 'Clear failed'}
$method=$bridgeType.GetMethod('SelectProjects',$flags)
$testSet=[string[]]@($projects[1],$projects[3])
if(!$method.Invoke($bridge,[object[]]@(,$testSet)) -or $members.SelectedItems.Count -ne 2){throw 'Explicit subset failed'}
$badSet=[string[]]@($projects[2],'C:\Demo\Removed')
if($method.Invoke($bridge,[object[]]@(,$badSet)) -or $members.SelectedItems.Count -ne 0){throw 'Missing member silently narrowed the group'}
if ($owner.IsVisible -or $bridge.IsVisible -or (Test-Path $absent)){throw 'Unexpected desktop or runtime activity'}
'PASS Workspace selection, shared invitation, desktop prompt, subset and missing repository'
$bridgeType.GetMethod('ShowNewChats',$flags).Invoke($bridge,@())
$bridgeType.GetField('feedback',$flags).GetValue($bridge).Text=''
$pairs=$bridgeType.GetField('pairs',$flags).GetValue($bridge)
$pairGrip=$bridgeType.GetField('pairGrip',$flags).GetValue($bridge)
$pairs.Visibility='Collapsed'
$bridgeType.GetField('state',$flags).GetValue($bridge).Text='Create a pair in New chats or link existing conversations in Connection.'
$canvas.Background=$app.FindResource('Background')
$form=$bridgeType.GetField('newChats',$flags).GetValue($bridge)
$membersType=$asm.GetType('Vaw.Setup.Installation')
$options=[Array]::CreateInstance($membersType,4)
foreach($i in 0..3){
    $entry['id']='sample-'+[IO.Path]::GetFileName($projects[$i]).ToLowerInvariant()
    $entry['root']=$projects[$i]
    $entry['type']='project'
    $entry['ownerId']='sample'
    $options[$i]=$membersType.GetMethod('From').Invoke($null,[object[]]@(,$entry))
}
$setProjects=$form.GetType().GetMethod('SetProjects',$flags)
$setWorkspace=$form.GetType().GetMethod('SetWorkspace',$flags)
$setAccess=$form.GetType().GetMethod('SetAccess',$flags)
$atRoot=$form.GetType().GetProperty('AtWorkspaceRoot',$flags)
$first=$form.GetType().GetProperty('First',$flags)
$second=$form.GetType().GetProperty('Second',$flags)
$selected=$form.GetType().GetProperty('Selected',$flags)
$workspaceStart=$form.FindName('WorkspaceStart')
$setWorkspace.Invoke($form,@($row.Root))
$setProjects.Invoke($form,@($options,$null))
$create=$form.FindName('Create')
$codexList=$form.FindName('Codex')
$claudeList=$form.FindName('Claude')
if($create.IsEnabled -or $codexList.SelectedIndex -ne -1){throw 'Unexpected automatic workspace choice'}
if ($workspaceStart.Visibility -ne 'Visible' -or $workspaceStart.IsChecked -or $atRoot.GetValue($form) -or
    [Windows.Automation.AutomationProperties]::GetAutomationId($workspaceStart) -ne 'WorkspaceStart') {
    throw 'Workspace root must be an explicit, accessible choice.'
}
# Toggle just the state, without raising Click. This must work without a selected member.
$workspaceStart.IsChecked=$true
if (!$atRoot.GetValue($form) -or !$create.IsEnabled -or $selected.GetValue($form).Count -ne 4 -or
    $first.GetValue($form).Root -ne $projects[0] -or $second.GetValue($form).Root -ne $projects[0] -or
    $form.GetType().GetProperty('DefaultName',$flags).GetValue($form) -ne 'Sample' -or
    !$form.FindName('Locations').Text.Contains($row.Root) -or $form.FindName('WorkspaceNotice').Visibility -ne 'Visible' -or
    $form.FindName('MemberLists').Visibility -ne 'Collapsed' -or $form.FindName('Share').Visibility -ne 'Collapsed') {
    throw 'Workspace launch lost its starting folder, warning, title or Git checkout.'
}
foreach ($project in $options) {
    if ($selected.GetValue($form).Root -notcontains $project.Root -or !$form.FindName('Summary').Text.Contains($project.Id)) {
        throw 'Workspace launch omitted a member or its disclosure.'
    }
}
$workspaceStart.IsChecked=$false
if ($create.IsEnabled -or $codexList.SelectedIndex -ne -1 -or $selected.GetValue($form).Count -ne 0) {
    throw 'Turning off workspace launch silently chose a member.'
}
$codexList.SelectedIndex=2
if(!$create.IsEnabled -or $selected.GetValue($form).Count -ne 1 -or $form.FindName('Placeholder').Text -notlike '*sample-engine'){
    throw 'Shared starting project should set the default title'
}
$different=$form.FindName('Separate')
$different.IsChecked=$true
$different.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent,$different))
$claudeList.SelectedIndex=3
$extra=$form.FindName('Extra')
if($selected.GetValue($form).Count -ne 2 -or $extra.Children[2].IsEnabled -or $extra.Children[3].IsEnabled){
    throw 'Both client projects must be included'
}
$extra.Children[1].IsChecked=$true
$form.FindName('ChatName').Text='Model review'
$canvas.UpdateLayout()
if($selected.GetValue($form).Count -ne 3 -or $form.FindName('Placeholder').Visibility -ne 'Collapsed' -or $create.ActualHeight -lt 30){
    throw 'Optional shared repository, title or visible launch action missing'
}
function Save-PickerImage([string]$Path) {
    if (!$Path) { return }
    $bitmap=[Windows.Media.Imaging.RenderTargetBitmap]::new($width,$height,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($canvas)
    $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[IO.File]::Create($Path)
    try {$encoder.Save($stream)} finally {$stream.Dispose()}
}
Save-PickerImage $RenderPath
$permissions=[Collections.Generic.Dictionary[string,bool]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($project in $projects) { $permissions[$project]=$true }
$permissions[$projects[0]]=$false
$setAccess.Invoke($form,@($true,$permissions))
if (!$create.IsEnabled) { throw 'A disabled, unselected member blocked an otherwise valid subset.' }
$workspaceStart.IsChecked=$true
if ($create.IsEnabled -or $selected.GetValue($form).Count -ne 4 -or $permissions[$projects[0]]) {
    throw 'A disabled member must block workspace launch without changing permissions or dropping that member.'
}
$permissions[$projects[0]]=$true
$setAccess.Invoke($form,@($true,$permissions))
$canvas.UpdateLayout()
if (!$create.IsEnabled -or $form.FindName('ChatName').Text -ne 'Model review') {
    throw 'Restoring workspace access lost the custom chat name or failed to enable launch.'
}
Save-PickerImage $WorkspaceRenderPath
$workspaceStart.IsChecked=$false
$canvas.UpdateLayout()
if ($atRoot.GetValue($form) -or !$different.IsChecked -or $first.GetValue($form).Root -ne $projects[2] -or
    $second.GetValue($form).Root -ne $projects[3] -or $selected.GetValue($form).Count -ne 3 -or
    !$extra.Children[1].IsChecked -or $form.FindName('ChatName').Text -ne 'Model review') {
    throw 'Returning to member mode lost a starting project, extra folder or chat name.'
}
$projectGrip=$form.FindName('ProjectGrip')
if ($pairGrip.Visibility -ne 'Collapsed') { throw 'Empty conversation list left a floating grip.' }
Resize-PickerList $projectGrip 100
$expanded=$codexList.ActualHeight
if ($expanded -le 138 -or $expanded -ne $claudeList.ActualHeight) { throw 'Both project lists must grow beyond the original cap.' }
Send-PickerKey $projectGrip Up
if ($codexList.ActualHeight -ge $expanded -or $codexList.ActualHeight -ne $claudeList.ActualHeight) { throw 'Keyboard resize lost list alignment.' }
Reset-PickerList $projectGrip
if (![double]::IsNaN($codexList.Height) -or ![double]::IsNaN($claudeList.Height)) { throw 'Double-click did not restore automatic height.' }
$different.IsChecked=$false
$different.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent,$different))
if($selected.GetValue($form).Count -ne 2 -or $selected.GetValue($form).Id -contains 'sample-studio'){throw 'Previous Claude project still shared'}
Resize-PickerList $projectGrip 60
$different.IsChecked=$true
$different.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent,$different))
$canvas.UpdateLayout()
if ($claudeList.SelectedIndex -ne 3 -or $codexList.SelectedIndex -ne 2 -or $claudeList.ActualHeight -ne $codexList.ActualHeight) {
    throw 'Reopening the second picker lost the selected project or height.'
}

# Keep synthetic selection changes out of the journal reader.
$bridgeType.GetField('refreshing',$flags).SetValue($bridge,$true)
$pairs.ItemsSource=@(1..6 | ForEach-Object { [pscustomobject]@{Label="Example $_   ·   Linked conversations"} })
$pairs.SelectedIndex=1
$pairs.Visibility='Visible'
$canvas.UpdateLayout()
Resize-PickerList $pairGrip 70
$linkedHeight=$pairs.ActualHeight
if ($pairGrip.Visibility -ne 'Visible' -or $linkedHeight -le 78) { throw 'Linked conversations did not expand.' }
Save-PickerImage $LinkedRenderPath
Set-PickerHeight 485
Resize-PickerList $projectGrip 2000
$buttonBottom=$create.TranslatePoint([Windows.Point]::new(0,$create.ActualHeight),$canvas).Y
if ($pairs.ActualHeight -ge $linkedHeight -or $buttonBottom -gt 485 -or $create.ActualHeight -lt 30) {
    throw 'Short window did not constrain the list or keep the launch action visible.'
}
Set-PickerHeight $height
if ($pairs.ActualHeight -ne $linkedHeight) { throw 'A temporary height constraint discarded the conversation list size.' }
Send-PickerKey $pairGrip Home
if ($pairs.ActualHeight -ne $pairs.MinHeight) { throw 'The conversation list did not shrink to its lower bound.' }
Reset-PickerList $pairGrip
Send-PickerKey $projectGrip Enter
if (![double]::IsNaN($pairs.Height) -or $pairs.ActualHeight -le 78 -or $pairs.SelectedIndex -ne 1 -or
    $codexList.SelectedIndex -ne 2 -or $claudeList.SelectedIndex -ne 3 -or $selected.GetValue($form).Count -ne 3) {
    throw 'Auto-fit lost a selection or retained a fixed height.'
}
'PASS List grips, drag bounds, keyboard resize, automatic fit and selection retention'
$reversed=$options.Clone()
[array]::Reverse($reversed)
$setProjects.Invoke($form,@($reversed,$null))
$workspaceStart.IsChecked=$true
if ($first.GetValue($form).Root -ne $projects[0] -or $second.GetValue($form).Root -ne $projects[0]) {
    throw 'Workspace MCP checkout depends on registration order.'
}
$setWorkspace.Invoke($form,@($null))
$single=[Array]::CreateInstance($membersType,1)
$single[0]=$options[1]
$setProjects.Invoke($form,@($single,$null))
if ($workspaceStart.Visibility -ne 'Collapsed' -or $atRoot.GetValue($form) -or $workspaceStart.IsChecked -or
    !$create.IsEnabled -or $selected.GetValue($form).Count -ne 1 -or $first.GetValue($form).Root -ne $projects[1]) {
    throw 'A standalone project inherited workspace mode.'
}
'PASS Explicit workspace start, complete scope, disabled member, stable Git checkout and mode restoration'
if ($owner.IsVisible -or $bridge.IsVisible -or (Test-Path $absent)){throw 'Unexpected desktop or runtime activity'}
'PASS New chats, shared or distinct project IDs, optional repositories and custom name'
$app.Shutdown()
