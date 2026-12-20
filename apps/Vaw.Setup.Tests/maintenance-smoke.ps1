# Synthetic plans and unloaded WPF controls only. No backend or live projects.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath, [string]$RenderDirectory)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
$assembly=[Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
$old=$env:VAW_SETUP_SETTINGS_DIR
$empty=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$env:VAW_SETUP_SETTINGS_DIR=$empty
$app=[Vaw.Setup.App]::new()
$app.InitializeComponent()
$flags=[Reflection.BindingFlags]'Instance,NonPublic'
$owner=[Vaw.Setup.MainWindow]::new()
$owner.ShowInTaskbar=$false
[void][Windows.Interop.WindowInteropHelper]::new($owner).EnsureHandle()
$type=$owner.GetType()
$install=$assembly.GetType('Vaw.Setup.Installation')
$review=$assembly.GetType('Vaw.Setup.UpdateReview')
function New-Review([object]$Item) {
    [Activator]::CreateInstance($review,$flags,$null,@($owner,$Item,'0.17.0.0',$plan),$null)
}
function Get-ReviewValue([string]$Name) { $review.GetProperty($Name,$flags).GetValue($dialog) }
function Render-Dialog([Windows.Window]$Dialog,[string]$Name) {
    if(!$RenderDirectory){return}
    $width=[int]$Dialog.Width-16
    $height=[int]$Dialog.Height-39
    $panel=[Windows.Controls.Border]::new()
    $panel.Background=$app.FindResource('Background')
    $body=$Dialog.Content
    $Dialog.Content=$null
    $panel.Child=$body
    [Windows.Documents.TextElement]::SetForeground($panel,$app.FindResource('Ink'))
    [Windows.Documents.TextElement]::SetFontFamily($panel,$Dialog.FontFamily)
    [Windows.Documents.TextElement]::SetFontSize($panel,14)
    $panel.Measure([Windows.Size]::new($width,$height))
    $panel.Arrange([Windows.Rect]::new(0,0,$width,$height))
    $panel.UpdateLayout()
    $bitmap=[Windows.Media.Imaging.RenderTargetBitmap]::new($width,$height,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($panel)
    $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    [void][IO.Directory]::CreateDirectory($RenderDirectory)
    $stream=[IO.File]::Create((Join-Path $RenderDirectory "$Name.png"))
    try{$encoder.Save($stream)}finally{$stream.Dispose()}
}
try {
    $item=[Text.Json.Nodes.JsonNode]::Parse(@'
{"id":"example","root":"C:\\Demo\\Example","type":"project","status":"resolved","platformVersion":"0.16.0.0","setup":"completed","skillsEnabled":true}
'@)
    $row=$install.GetMethod('From').Invoke($null,[object[]]@(,$item))
    $item['status']='broken'
    $broken=$install.GetMethod('From').Invoke($null,[object[]]@(,$item))
    $plan=[Text.Json.Nodes.JsonNode]::Parse(@'
{"fromVersion":"0.16.0.0","toVersion":"0.17.0.0","status":"review","token":"reviewed","canApply":true,
"agents":["codex","claude"],
"added":[{"id":"docs","version":"1","title":"Project documentation","eligible":true,"selected":true},
{"id":"planning","version":"1","title":"Task planning","eligible":true,"selected":true,"required":true}],
"removed":[{"id":"retired-feature","version":"1","reason":"No longer available in this profile."}],
"changed":[{"id":"versioning","oldVersion":"1","version":"2"}],"retained":[{"id":"inventory","version":"1"}]}
'@)
    $dialog=New-Review $row
    if(!(Get-ReviewValue CanApply) -or (Get-ReviewValue NeedsReview) -or ((Get-ReviewValue Choices) -join ',') -ne 'docs,planning' -or
        $dialog.FindName('Changes').Children.Count -ne 3 -or $dialog.FindName('Retained').Children.Count -ne 1 -or
        $dialog.FindName('Continue').Content -ne 'Apply update'){throw 'Initial update choices or capability differences are wrong.'}
    $boxes=$review.GetField('additions',$flags).GetValue($dialog)
    if(!$boxes[0].IsEnabled -or $boxes[1].IsEnabled){throw 'Required additions must stay locked.'}
    $boxes[0].IsChecked=$false
    if(!(Get-ReviewValue NeedsReview) -or $dialog.FindName('Continue').Content -ne 'Review choices' -or
        ((Get-ReviewValue Choices) -join ',') -ne 'planning'){throw 'Choice change bypassed a fresh review.'}
    $boxes[0].IsChecked=$true
    Render-Dialog $dialog update
    $dialog.Close()
    'PASS Capability differences, opt-out, required choices and re-review'
    $dialog=New-Review $broken
    if((Get-ReviewValue CanApply) -or $dialog.FindName('Continue').Visibility -ne 'Collapsed' -or
        $dialog.FindName('Explanation').Text -notlike '*failed its last check*'){throw 'Broken project permits an update.'}
    $dialog.Close()
    $capture=$assembly.GetType('Vaw.Setup.InstallationFailure').GetMethod('Capture',[Reflection.BindingFlags]'Static,NonPublic')
    $report=[Text.Json.Nodes.JsonNode]::Parse('{"checks":{"packages":{"state":"broken","status":"installed_platform_older"}}}')
    $broken.Failure=$capture.Invoke($null,[object[]]@(,$report))
    $dialog=New-Review $broken
    if(!(Get-ReviewValue CanApply)){throw 'An older adapter set blocked its own verified update.'}
    $dialog.Close()
    $report['checks']['binding']=[Text.Json.Nodes.JsonNode]::Parse('{"state":"broken","status":"missing_identity"}')
    $broken.Failure=$capture.Invoke($null,[object[]]@(,$report))
    $dialog=New-Review $broken
    if((Get-ReviewValue CanApply)){throw 'An old version masked an independent failure.'}
    $dialog.Close()
    $plan['canApply']=$false
    $plan['status']='blocked'
    $plan['reason']='The installation is missing its project identity.'
    $dialog=New-Review $row
    if((Get-ReviewValue CanApply) -or $dialog.FindName('Continue').Visibility -ne 'Collapsed'){throw 'Blocked plan permits an update.'}
    Render-Dialog $dialog comparison
    $dialog.Close()
    'PASS Broken projects and blocked reviews are comparison only'
    $type.GetField('runtimeVersion',$flags).SetValue($owner,'0.17.0.0')
    $type.GetField('fresh',$flags).SetValue($owner,$true)
    $refresh=$type.GetMethod('UpdateMaintenanceActions',$flags)
    $refresh.Invoke($owner,@($broken))
    if($owner.FindName('InstallationUpdate').Visibility -ne 'Visible' -or $owner.FindName('RemovalActions').Visibility -ne 'Visible'){
        throw 'A failed check hid update review or uninstall previews.'
    }
    foreach($permanent in $false,$true) {
        $button=$owner.FindName($(if($permanent){'PermanentUninstallButton'}else{'UninstallButton'}))
        $effect=if($permanent){'Remove the entire .governance'}else{'Keep the .governance'}
        if(!$button.ToolTip.StartsWith($effect)){throw 'Missing governance tooltip.'}
        $folder='C:\Demo\Example\.governance'
        $sample=[Text.Json.Nodes.JsonNode]::Parse('{"packagePaths":["C:\\Demo\\Example\\.governance\\state\\packages\\codex"]}')
        $summary=$type.GetMethod('RemovalSummary',[Reflection.BindingFlags]'Static,NonPublic').Invoke($null,@($broken,$sample,$permanent))
        if($summary -notlike '*Managed packages*' -or $summary -notlike '*\packages\codex*'){throw 'Missing removal plan.'}
        $prompt=$assembly.GetType('Vaw.Setup.Dialogs').GetMethod('RemovalReview').Invoke($null,@($owner,'example',$permanent,$folder,$summary))
        $buttons=$prompt.Content.Children[0].Children
        if(!$buttons[0].IsDefault -or !$buttons[0].IsCancel -or $buttons[1].Content -ne $button.Content -or
            $prompt.Title -notlike "$($button.Content)*"){throw 'Missing safe confirmation.'}
        $fields=$prompt.Content.Children[1].Content.Children
        Render-Dialog $prompt "uninstall-$permanent"
        if($permanent){
            if($button.ToolTip -notlike '*cannot be undone*' -or $fields[6].Text -cne $folder -or
                $fields[1].Text -notlike '*cannot be undone*' -or $buttons[1].IsEnabled){throw 'Missing irreversible warning or target.'}
            $fields[4].Text='PURGE example'
            $fields[7].Text=$folder+'-other'
            if($buttons[1].IsEnabled){throw 'Wrong governance path accepted.'}
            $fields[4].Text='purge example'
            $fields[7].Text=$folder
            if($buttons[1].IsEnabled){throw 'Wrong confirmation accepted.'}
            $fields[4].Text='PURGE example'
            if(!$buttons[1].IsEnabled){throw 'Exact confirmations did not unlock permanent removal.'}
        } elseif(!$buttons[1].IsEnabled -or $summary -notlike '*keeps the .governance*'){throw 'Ordinary removal unavailable.'}
        $prompt.Close()
    }
    $type.GetField('runtimeVersion',$flags).SetValue($owner,'0.16.0.0')
    $refresh.Invoke($owner,@($row))
    if($owner.FindName('InstallationUpdate').Visibility -ne 'Collapsed'){throw 'Same-version upgrade offered.'}
    $type.GetField('fresh',$flags).SetValue($owner,$false)
    $refresh.Invoke($owner,@($row))
    if($owner.FindName('RemovalActions').Visibility -ne 'Collapsed'){throw 'Cached registration allows removal.'}
    if((Test-Path -LiteralPath $empty) -or $owner.IsVisible){throw 'Unexpected live access'}
    'PASS Both uninstall reviews, exact purge answers, tooltips and stale list protections'
} finally {
    $owner.Close()
    $app.Shutdown()
    $env:VAW_SETUP_SETTINGS_DIR=$old
}
