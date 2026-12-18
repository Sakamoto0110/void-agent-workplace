# Offline STA review tests. No windows, login, deployment files or external processes.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath)

$ErrorActionPreference = 'Stop'
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { throw 'Run with pwsh -STA.' }
. (Join-Path $PSScriptRoot 'DeploymentPanel.ps1')
Initialize-DeploymentPanelTest $AssemblyPath

# The host has neither a usable PowerShell executable nor a runtime. A UI submission
# cannot have a host ticket because the synthetic preview only enters ShowPlan.
$root = Join-Path ([IO.Path]::GetTempPath()) ('absent-' + [guid]::NewGuid().ToString('N'))
$target = @{id='demo'; type='workspace'; root="$root\workspace"; status='resolved'; skillsEnabled=$true}
$client = [Activator]::CreateInstance($assembly.GetType('Vaw.Setup.VawClient',$true),
    [object[]]@("$root\runtime","$root\unavailable.exe"))
$private = [Reflection.BindingFlags]'Instance,NonPublic'
$hostField = $panelType.GetField('host',$private)
$currentField = $panelType.GetField('current',$private)
$previewField = $panelType.GetField('preview',$private)
$script:session = [Vaw.Deployment.GitHubCliStatus]::new('authenticated','fixture-owner',41)
$probe = [Func[Threading.CancellationToken,Threading.Tasks.Task[Vaw.Deployment.GitHubCliStatus]]]{
    [Threading.Tasks.Task]::FromResult[Vaw.Deployment.GitHubCliStatus]($script:session)
}
$login = [Func[Threading.CancellationToken,Threading.Tasks.Task]]{ throw 'Unexpected login.' }
$script:view = @{
    status='deployment-view'; scope=$target.id; attempts=@(); held=$false; canMutate=$false
    hostedExecution='github_cli'; localBinding=@{state='bound';ownerId=$target.id;members=@('core','lib')}
}
function New-ReviewPanel($InstallationRow, [bool]$InspectionOnly=$false) {
    $control = New-DeploymentPanelTest $InstallationRow $InspectionOnly {
        param($r)
        if ($r.operation -ne 'deployment-view') { throw 'Unexpected mutation.' }
        $script:view
    } $probe $login
    if (!$InspectionOnly) {
        $owner = $panelType.GetField('scope',$private).GetValue($control)
        $hostField.SetValue($control,[Activator]::CreateInstance($hostField.FieldType,[object[]]@($client,$owner)))
        [void]$control.RefreshAsync().GetAwaiter().GetResult()
    }
    return $control
}
function Assert-ReviewBlocked($Control,[string]$Cause) {
    Assert-DeploymentTest ($null -ne $currentField.GetValue($Control)) "$Cause lost the journal." $Control
    foreach ($action in 'Deploy','Retry','Resume','Abort','Rollback') {
        $button = $Control.FindName($action)
        Assert-DeploymentTest ($button.Visibility -eq 'Collapsed' -or !$button.IsEnabled) "$Cause allowed $action." $Control
    }
}
function Show-ReviewFixture($Review) {
    $json = [Text.Json.Nodes.JsonNode]::Parse(($Review | ConvertTo-Json -Depth 25 -Compress)).AsObject()
    $panelType.GetMethod('ShowPlan',$private).Invoke($panel,[object[]]@($json,$currentField.GetValue($panel)))
    $panelType.GetMethod('LockControls',$private).Invoke($panel,[object[]]@($false))
    Assert-DeploymentTest ($panel.FindName('ReviewArea').Visibility -eq 'Visible' -and
        $panel.FindName('JournalArea').Visibility -eq 'Collapsed' -and
        !$panel.FindName('Refresh').IsEnabled -and !$panel.FindName('Attempts').IsEnabled) 'Review did not lock journal navigation.'
}
function Get-ReviewText($Element) {
    if ($Element -is [Windows.Controls.TextBox]) {
        Assert-DeploymentTest $Element.IsReadOnly 'A reviewed value was editable.'
        $Element.Text
    } elseif ($Element -is [Windows.Controls.TextBlock]) { $Element.Text }
    elseif ($Element -is [Windows.Controls.Border]) { Get-ReviewText $Element.Child }
    elseif ($Element -is [Windows.Controls.Panel]) {
        foreach ($child in $Element.Children) { Get-ReviewText $child }
    }
}
function Assert-ReviewPage([int]$Index,[string]$Body,[string[]]$Expected) {
    $panel.FindName('ReviewPages').SelectedIndex = $Index
    $size = [Windows.Size]::new(1000,690)
    $panel.Measure($size)
    $panel.Arrange([Windows.Rect]::new($size))
    $panel.UpdateLayout()
    $surface = [Windows.Media.Imaging.RenderTargetBitmap]::new(1000,690,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $surface.Render($panel)
    $pixels = [int[]]::new(800*200)
    $surface.CopyPixels([Windows.Int32Rect]::new(50,200,800,200),$pixels,3200,0)
    $colors = [Collections.Generic.HashSet[int]]::new($pixels)
    Assert-DeploymentTest ($colors.Count -gt 8) "$Body rendered without visible content."
    $content = $panel.FindName($Body)
    Assert-DeploymentTest ($content.ActualWidth -gt 0 -and $content.ActualHeight -gt 0 -and
        $panel.FindName('SubmitPlan').ActualWidth -gt 0) "Missing layout for $Body."
    $text = (Get-ReviewText $content) -join ' '
    foreach ($value in $Expected) { Assert-DeploymentTest ($text.Contains($value)) "Missing $value in $Body." }
}

Assert-ReviewBlocked (New-ReviewPanel $target $true) 'Inspection only'
foreach ($change in @(@{paused=$true},@{skillsEnabled=$false},@{ownerId='other'},@{status='activation_missing'})) {
    $inactive = $target.Clone()
    foreach ($key in $change.Keys) { $inactive[$key]=$change[$key] }
    $other = New-ReviewPanel $inactive
    Invoke-DeploymentButton $other CheckGitHub
    Assert-ReviewBlocked $other ($change.Keys -join ',')
}
$panel = New-ReviewPanel $target
Assert-ReviewBlocked $panel 'Unverified account'
Invoke-DeploymentButton $panel CheckGitHub
$deploy = $panel.FindName('Deploy')
Assert-DeploymentTest ($deploy.IsEnabled -and $deploy.Visibility -eq 'Visible') 'Active owner could not request a review.' $panel
# A late timer failure must not invalidate a newer manual reading.
$panel.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.FrameworkElement]::LoadedEvent,$panel))
$savedView = $script:view
$delayed = [Threading.Tasks.TaskCompletionSource[Text.Json.Nodes.JsonObject]]::new()
$script:view = $delayed.Task
$pending = $panelType.GetMethod('PollJournalAsync',$private).Invoke($panel,$null)
$script:view = $savedView
Assert-DeploymentTest (!$pending.IsCompleted -and $deploy.IsEnabled -and $panel.FindName('Refresh').IsEnabled) 'Polling locked an available action.'
$oldReport = $currentField.GetValue($panel)
[void]$panel.RefreshAsync().GetAwaiter().GetResult()
$newReport = $currentField.GetValue($panel)
$delayed.SetException([IO.IOException]::new('Stale read'))
Assert-DeploymentTest ($pending.Wait(2000) -and $deploy.IsEnabled -and $newReport -ne $oldReport -and
    $newReport -eq $currentField.GetValue($panel)) 'A late poll overwrote the manual reading.' $panel
foreach ($case in @(@($view,'held',$true),@($view,'hostedExecution','not_configured'),
    @($view.localBinding,'state','stale'),@($view.localBinding,'ownerId','other'))) {
    $map,$key,$value = $case
    $old = $map[$key]
    $map[$key] = $value
    Invoke-DeploymentButton $panel Refresh
    Assert-ReviewBlocked $panel $key
    $map[$key] = $old
}
Invoke-DeploymentButton $panel Refresh
Invoke-DeploymentButton $panel Deploy
Assert-DeploymentTest ($panel.FindName('Notice').Text -match 'Review unavailable' -and
    $panel.FindName('ReviewArea').Visibility -eq 'Collapsed' -and $deploy.IsEnabled) 'Invalid host opened a review or left controls locked.' $panel

$policy = @{scope='demo';maxRetries=2;recipes=@(@{path='build.ps1';sha256='b'*64});members=@(
    @{id='core';repository='Core';baseBranch='main';mergeMethod='merge';checks=@(@{name='compile'})}
    @{id='lib';repository='Lib';baseBranch='main';retainRelease=@{tag='v1.0';commit='3'*40}}
)}
$inputRequest = @{id='4-demo-review';attempt=1;key='4-demo-review-1';expectedGeneration=7;previousSnapshot='9'*64;sources=@(
    @{id='core';head='1'*40;base='2'*40;version='2.0';topic='review/core'}
    @{id='lib';head='4'*40;base='4'*40;version='1.0'}
)}
$review = @{
    approvalState='missing';planSha256='a'*64;policy=$policy;request=$inputRequest
    plan=@{root=$target.root;operation='run';accountId=41;attempt=$inputRequest.key;requestSha256='5'*64;policySha256='6'*64;controlsSha256='7'*64}
    destinations=@(
        @{member='core';repository=@{fullName='demo/Core';id=101};workflows=@(
            @{id=11;path='.github/workflows/ci.yml';blob='8'*40;publisherId=42;candidateEvent='pull_request';integratedEvent='push'}
        )}
        @{member='lib';repository=@{fullName='demo/Lib';id=102}}
    )
}
$consent = $panel.FindName('Consent')
$submit = $panel.FindName('SubmitPlan')
Show-ReviewFixture $review
Assert-DeploymentTest (!$submit.IsEnabled -and !$consent.IsChecked -and $submit.Content -eq 'Approve & Deploy' -and
    $panel.FindName('EffectsTab').Visibility -eq 'Collapsed') 'New review allowed implicit consent or implied published packages.'
Assert-ReviewPage 0 SummaryBody @('@fixture-owner','demo/Core','demo/Lib','Keep release','Candidate',$review.planSha256)
Assert-ReviewPage 1 SourceBody @('review/core','compile','v1.0','publisher 42',('8'*40),('3'*40))
Assert-ReviewPage 2 PinBody @('build.ps1',('b'*64),$target.root,('7'*64),'New attempt')
$reads = $requests.Count
Invoke-DeploymentButton $panel SubmitPlan
[void]$panel.RefreshAsync().GetAwaiter().GetResult()
Assert-DeploymentTest ($requests.Count -eq $reads -and $null -ne $previewField.GetValue($panel)) 'Review changed during refresh or without consent.'
$consent.IsChecked = $true
Assert-DeploymentTest $submit.IsEnabled 'Explicit consent failed to enable submission.'
$consent.IsChecked = $false
Assert-DeploymentTest (!$submit.IsEnabled) 'Revoked consent remained actionable.'
$consent.IsChecked = $true
Invoke-DeploymentButton $panel Back
Assert-DeploymentTest (!$submit.IsEnabled -and !$consent.IsChecked -and $null -eq $previewField.GetValue($panel) -and
    $deploy.IsEnabled -and $requests.Count -eq $reads+1) 'Back retained consent or skipped the journal refresh.'

$view.key = $inputRequest.key
$view.digest = 'c'*64
$view.state = @{status='CI_FAILED';policy=$policy;request=$inputRequest;retries=0;receipts=@{'push/core'=@{}}}
$view.attempts = @(@{key=$view.key;status=$view.state.status})
$view.verified = $false
Invoke-DeploymentButton $panel Refresh
Assert-ReviewBlocked $panel 'Unverified journal'
$view.verified = $true
Invoke-DeploymentButton $panel Refresh
Assert-DeploymentTest (!$deploy.IsEnabled -and $panel.FindName('Retry').IsEnabled -and
    !$panel.FindName('Abort').IsEnabled) 'A failed attempt did not enforce retry and push boundaries.' $panel
$view.state.retries = $policy.maxRetries
Invoke-DeploymentButton $panel Refresh
Assert-DeploymentTest (!$panel.FindName('Retry').IsEnabled) 'An exhausted retry budget allowed another attempt.'
$view.state.status = $view.attempts[0].status = 'BUILD_PENDING'
$view.state.receipts = @{}
Invoke-DeploymentButton $panel Refresh
Assert-DeploymentTest (!$deploy.IsEnabled -and !$panel.FindName('Abort').IsEnabled -and
    $panel.FindName('Resume').IsEnabled -and $panel.FindName('Rollback').IsEnabled -and
    $panel.FindName('Notice').Text -match 'integrated build') 'A pending build lost the reservation or recovery path.' $panel
$view.state.status = $view.attempts[0].status = 'AWAITING_APPROVAL'
Invoke-DeploymentButton $panel Refresh
$review.plan.operation = 'resume'
$review.plan.journalDigest = $view.digest
$review.plan.snapshot = 'd'*64
$review.journalStatus = $view.state.status
$review.snapshot = @{packages=@{core=@{version='2.0';commit='e'*40;tree='f'*40;builds=@(
    @{platform='windows-x64';configuration='Release';toolchain='fixture-compiler';artifacts=@(@{path='core.zip';sha256='0'*64})}
)}}}
foreach ($state in 'consumed','expired','available') {
    $review.approvalState = $state
    $review.approvalExpiresAt = '2030-01-01T00:00:00Z'
    Show-ReviewFixture $review
    if ($state -eq 'available') {
        $expiry = [DateTimeOffset]::Parse($review.approvalExpiresAt).ToLocalTime().ToString('g')
        Assert-DeploymentTest ($submit.IsEnabled -and $submit.Content -eq 'Publish releases' -and
            $consent.Visibility -eq 'Collapsed' -and $panel.FindName('ApprovalMessage').Text.Contains($expiry) -and
            $panel.FindName('Status').Text -ceq 'Approved') 'Existing grant was misrepresented.'
    } else {
        Assert-DeploymentTest (!$submit.IsEnabled -and !$consent.IsChecked -and $consent.Visibility -eq 'Visible' -and
            $submit.Content -eq 'Approve & Publish releases') "$state grant bypassed fresh consent."
        Invoke-DeploymentButton $panel Back
    }
}
Assert-ReviewPage 0 SummaryBody @('Publish releases','Integrated snapshot',('d'*64),('e'*10),'Keep release')
Assert-ReviewPage 3 EffectsBody @('core.zip','fixture-compiler',('0'*64),('f'*40))
# Even an apparently available grant cannot submit without the host's matching ticket.
Invoke-DeploymentButton $panel SubmitPlan
Assert-DeploymentTest ($panel.FindName('Notice').Text -match 'approval changed' -and
    $null -eq $previewField.GetValue($panel) -and !$submit.IsEnabled -and
    $panel.FindName('ProgressLabel').Visibility -eq 'Collapsed') 'Host rejection left an actionable preview.' $panel
$review.plan.operation = 'rollback'
$review.plan.recovery = $true
$review.approvalState = 'missing'
Show-ReviewFixture $review
Assert-DeploymentTest ($panel.FindName('EffectsTab').Header -eq 'Recovery' -and $submit.Content -eq 'Approve & Roll back') 'Rollback reused publication controls.'
Assert-ReviewPage 3 EffectsBody @('Prior package','Previous base',('2'*40))
$consent.IsChecked = $true
$panel.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.FrameworkElement]::UnloadedEvent,$panel))
Assert-DeploymentTest (!$submit.IsEnabled -and !$consent.IsChecked -and $null -eq $previewField.GetValue($panel)) 'Unloading retained an approval.'
Assert-DeploymentTest (!(Test-Path -LiteralPath $root) -and !@($requests | Where-Object operation -ne 'deployment-view').Count -and
    !$app.Windows.Count) 'The harness opened a window, created files or requested a mutation.'
[ordered]@{status='passed';journalReads=$requests.Count;checks='Access, hosted gates, off-screen review, consent, rejection and recovery'} | ConvertTo-Json -Compress
