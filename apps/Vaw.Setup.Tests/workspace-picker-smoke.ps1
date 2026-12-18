# Exercise the real workspace picker without opening a window, creating a pairing or sending a prompt.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath, [string]$RenderPath)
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
$canvas.Content=$content
$width=835;$height=755
$canvas.Measure([Windows.Size]::new($width,$height))
$canvas.Arrange([Windows.Rect]::new(0,0,$width,$height))
$canvas.UpdateLayout()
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
$bridgeType.GetField('pairs',$flags).GetValue($bridge).Visibility='Collapsed'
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
$setProjects.Invoke($form,@($options,$null))
$create=$form.FindName('Create')
$codexList=$form.FindName('Codex')
$claudeList=$form.FindName('Claude')
if($create.IsEnabled -or $codexList.SelectedIndex -ne -1){throw 'Unexpected automatic workspace choice'}
$codexList.SelectedIndex=2
$selected=$form.GetType().GetProperty('Selected',$flags)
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
if($RenderPath){
    $bitmap=[Windows.Media.Imaging.RenderTargetBitmap]::new($width,$height,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($canvas)
    $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[IO.File]::Create($RenderPath)
    try {$encoder.Save($stream)} finally {$stream.Dispose()}
}
$different.IsChecked=$false
$different.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent,$different))
if($selected.GetValue($form).Count -ne 2 -or $selected.GetValue($form).Id -contains 'sample-studio'){throw 'Previous Claude project still shared'}
if ($owner.IsVisible -or $bridge.IsVisible -or (Test-Path $absent)){throw 'Unexpected desktop or runtime activity'}
'PASS New chats, shared or distinct project IDs, optional repositories and custom name'
$app.Shutdown()
