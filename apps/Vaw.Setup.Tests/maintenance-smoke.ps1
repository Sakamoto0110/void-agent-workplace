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
    $parse=$type.GetMethod('RemovalTargets',[Reflection.BindingFlags]'Static,NonPublic')
    $dialogs=$assembly.GetType('Vaw.Setup.Dialogs')
    foreach($permanent in $false,$true) {
        $button=$owner.FindName($(if($permanent){'PermanentUninstallButton'}else{'UninstallButton'}))
        $effect=if($permanent){'Remove the entire .governance'}else{'Keep the .governance'}
        if(!$button.ToolTip.StartsWith($effect)){throw 'Missing governance tooltip.'}
        $folder='C:\Demo\Example\.governance'
        $sample=[Text.Json.Nodes.JsonNode]::Parse('{"packagePaths":["C:\\Demo\\Example\\.governance\\state\\packages\\codex"]}')
        $sample['governancePath']=$folder
        $targets=$parse.Invoke($null,@($broken,$sample,$permanent))
        $impact=$type.GetMethod('UninstallImpact',[Reflection.BindingFlags]'Static,NonPublic').Invoke($null,@($permanent))
        $summary="$($broken.Root)`n`n$impact`n`n$($targets[0].Details)"
        if($summary -notlike '*Managed packages*' -or $summary -notlike '*\packages\codex*'){throw 'Missing removal plan.'}
        $prompt=$dialogs.GetMethod('RemovalReview').Invoke($null,@($owner,'example',$permanent,$folder,$summary))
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
    $item['type']='workspace'
    $item['status']='resolved'
    $group=$install.GetMethod('From').Invoke($null,[object[]]@(,$item))
    $refresh.Invoke($owner,@($group))
    if($owner.FindName('RemovalScope').Text -notlike '*registered member projects*'){throw 'Missing workspace warning.'}
    $plan=[Text.Json.Nodes.JsonNode]::Parse(@'
{"governancePath":"C:\\Demo\\Example\\.governance","members":[
  {"id":"editor","registered":true,"action":"purge","root":"C:\\Demo\\Example\\Editor",
   "preservedRegistries":["C:\\Demo\\registry\\bindings.json"],"exposureLinks":["C:\\Demo\\Example\\Editor\\.agents\\skills"],
   "governancePath":"C:\\Demo\\Example\\Editor\\.governance","packagePaths":["C:\\Demo\\Example\\Editor\\.governance\\state\\packages\\codex"]},
  {"id":"engine","registered":true,"action":"delete","root":"C:\\Demo\\Example\\Engine",
   "governancePath":"C:\\Demo\\Example\\Engine\\.governance","managedFiles":["C:\\Demo\\Example\\Engine\\.governance\\state\\activation.json"]},
  {"id":"shared","registered":false,"action":"detach","root":"C:\\Demo\\Example\\Shared"}
]}
'@)
    function Assert-RejectedPlan($PlanToCheck,[bool]$Permanent) {
        try { $null=$parse.Invoke($null,@($group,$PlanToCheck,$Permanent)) }
        catch [Management.Automation.MethodInvocationException] {
            if($_.Exception.GetBaseException() -is [InvalidOperationException]){return}
            throw
        }
        throw 'Accepted an incomplete or inconsistent workspace removal plan.'
    }
    Assert-RejectedPlan $sample $true
    Assert-RejectedPlan $plan $false
    $invalid=$plan.DeepClone()
    $invalid['members'][0]['root']='C:\Demo\Other\Editor'
    Assert-RejectedPlan $invalid $true
    $invalid=$plan.DeepClone()
    $invalid['members'][0]['id']='engine'
    Assert-RejectedPlan $invalid $true
    $invalid=$plan.DeepClone()
    $invalid['members'][2]['action']='purge'
    Assert-RejectedPlan $invalid $true
    $confirm=$type.GetMethod('ConfirmedRemoval',[Reflection.BindingFlags]'Static,NonPublic')
    $answerType=$assembly.GetType('Vaw.Setup.PurgeAnswer')
    foreach($permanent in $true,$false) {
        if(!$permanent){$plan['members'][0]['action']='delete'}
        $targets=$parse.Invoke($null,@($group,$plan,$permanent))
        if(($targets.Id -join ',') -cne 'example,editor,engine,shared'){throw 'Missing reviewed member.'}
        $prompt=$dialogs.GetMethod('WorkspaceRemovalReview').Invoke($null,@($owner,$targets))
        $buttons=$prompt.Content.Children[1].Children
        $accept=$buttons[$buttons.Count-1]
        $cancel=$buttons[$buttons.Count-2]
        $cards=$prompt.Content.Children[2].Content.Children
        if(!$cancel.IsCancel -or !$cancel.IsDefault -or $cards.Count -ne 4 -or
           $cards[2].Child.Children[1].Text -notlike '*Keep .governance*' -or
           $cards[3].Child.Children[1].Text -notlike '*access only*' -or
           $cards[1].Child.Children[3].Content.Text -notlike '*links only*\.agents\skills*' -or
           $cards[1].Child.Children[3].Content.Text -notlike '*kept due to conflicting revisions*\registry\bindings.json*' -or
           $cards[1].Child.Children[3].Content.Text -notlike '*\packages\codex*' -or
           $cards[2].Child.Children[3].Content.Text -notlike '*activation.json*'){throw 'Incomplete workspace preview.'}
        Render-Dialog $prompt "workspace-$permanent"
        $boxes=@($cards | ForEach-Object { $_.Child.Children } | Where-Object { $_ -is [Windows.Controls.TextBox] })
        $answer=$null
        if($permanent) {
            if($boxes.Count -ne 2 -or $accept.IsEnabled){throw 'Only the workspace must require a phrase and path.'}
            if($null -ne $confirm.Invoke($null,@($group,$targets,'token',$answer))){throw 'Purge request lacks consent.'}
            $boxes[0].Text='PURGE editor'
            $boxes[1].Text=$targets[1].GovernancePath
            $childAnswer=[Activator]::CreateInstance($answerType,@($targets[1].Id,$boxes[0].Text,$boxes[1].Text))
            if($accept.IsEnabled -or $null -ne $confirm.Invoke($null,@($group,$targets,'token',$childAnswer))){
                throw 'A member cannot confirm the workspace removal.'
            }
            $boxes[0].Text='PURGE example'
            if($accept.IsEnabled){throw 'A member folder cannot confirm a workspace.'}
            $boxes[1].Text=$targets[0].GovernancePath
            if(!$accept.IsEnabled){throw 'The correct workspace confirmation was rejected.'}
            $answer=[Activator]::CreateInstance($answerType,@($targets[0].Id,$boxes[0].Text,$boxes[1].Text))
            $boxes[0].Text='PURGE EXAMPLE'
            if($accept.IsEnabled){throw 'A changed answer did not disable permanent removal.'}
        }elseif(!$accept.IsEnabled -or $boxes.Count){throw 'Ordinary review must need only one confirmation.'}
        $payload=$confirm.Invoke($null,@($group,$targets,'token',$answer))
        $request=[Text.Json.JsonSerializer]::Serialize($payload,$payload.GetType()) | ConvertFrom-Json
        if(!$request.apply -or !$request.confirmed -or $request.purge -ne $permanent -or
           ($request.reviewedMemberIds -join ',') -cne 'editor,engine,shared' -or $request.PSObject.Properties['memberConfirmations']){
            throw 'The request does not match the reviewed membership and mode.'
        }
        if($permanent -and ($request.phrase -cne 'PURGE example' -or $request.confirmedPath -cne $targets[0].GovernancePath)){
            throw 'Incorrect workspace consent sent.'
        }
        if($null -ne $prompt.Tag){throw 'Review without explicit consent produced answers.'}
        $prompt.Close()
    }
    'PASS Workspace member effects, incomplete plan refusal and single workspace confirmation'
    $type.GetField('runtimeVersion',$flags).SetValue($owner,'0.16.0.0')
    $item['setup']='selected_packages'
    $workspace=$install.GetMethod('From').Invoke($null,[object[]]@(,$item))
    $refresh.Invoke($owner,@($workspace))
    if($owner.FindName('InstallationUpdate').Visibility -ne 'Visible' -or
        $owner.FindName('InstallUpdateButton').Content -ne 'Check adapters'){
        throw 'A same-version workspace has no adapter check.'
    }
    $plan=[Text.Json.Nodes.JsonNode]::Parse(@'
{"fromVersion":"0.16.0.0","toVersion":"0.16.0.0","status":"review","workspaceCheck":"update_available",
"checkCommand":"& 'C:\\Demo\\vaw.ps1' update -Id 'example' -AdaptersOnly -Check","reason":"All members",
"token":"must-not-apply","canApply":true}
'@)
    foreach($status in 'update_available','blocked','up_to_date'){
        $plan['workspaceCheck']=$status
        $plan['status']=@{update_available='review';blocked='blocked';up_to_date='current'}[$status]
        $dialog=New-Review $workspace
        $command=$dialog.FindName('Changes').Children[1]
        if((Get-ReviewValue CanApply) -or $dialog.FindName('Continue').Visibility -ne 'Collapsed' -or
            $dialog.FindName('NoticeTitle').Text -notlike "*$($status.Split('_')[-1])" -or
            !$command.IsReadOnly -or $command.Text -notlike '*-AdaptersOnly -Check'){
            throw "Invalid workspace adapter review for $status."
        }
        Render-Dialog $dialog "adapters-$status"
        $dialog.Close()
    }
    'PASS Same-version workspace checks are read-only and show the scoped command'
    $refresh.Invoke($owner,@($row))
    if($owner.FindName('InstallationUpdate').Visibility -ne 'Collapsed' -or $owner.FindName('InstallUpdateButton').Content -ne 'Review update'){throw 'Same-version upgrade offered or workspace action retained.'}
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
