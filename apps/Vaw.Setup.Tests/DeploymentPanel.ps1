# In-memory WPF harness. Never call Show, ShowDialog or any user configuration API.
function Initialize-DeploymentPanelTest([string]$AssemblyPath) {
    Add-Type -AssemblyName PresentationFramework
    $script:assembly = [Reflection.Assembly]::LoadFrom($AssemblyPath)
    $script:app = [Vaw.Setup.App]::new()
    $script:app.InitializeComponent()
    $script:panelType = $script:assembly.GetType('Vaw.Setup.DeploymentPanel',$true)
    $script:installation = $script:assembly.GetType('Vaw.Setup.Installation',$true)
    $script:requests = [Collections.Generic.List[object]]::new()
    $script:approve = $false
    $script:summary = ''
}

function New-DeploymentPanelTest($Target,[bool]$InspectionOnly,[scriptblock]$Backend,
                                 [Delegate]$CheckGitHub,[Delegate]$SignIn) {
    $script:testBackend = $Backend
    $json = [Text.Json.Nodes.JsonNode]::Parse(($Target | ConvertTo-Json -Depth 5 -Compress))
    $row = $script:installation.GetMethod('From').Invoke($null,[object[]]@(,$json))
    $request = [Func[string,object,Threading.Tasks.Task[Text.Json.Nodes.JsonObject]]]{
        param($Operation,$Payload)
        $r = [Text.Json.JsonSerializer]::Serialize($Payload,$Payload.GetType()) | ConvertFrom-Json -AsHashtable
        $r.operation = $Operation
        $script:requests.Add($r)
        $report = & $script:testBackend $r
        if ($report -is [Threading.Tasks.Task[Text.Json.Nodes.JsonObject]]) { return $report }
        $obj = [Text.Json.Nodes.JsonNode]::Parse(($report | ConvertTo-Json -Depth 50 -Compress)).AsObject()
        return [Threading.Tasks.Task]::FromResult[Text.Json.Nodes.JsonObject]($obj)
    }
    $confirm = [Func[string,string,bool]]{
        param($label,$details)
        $script:summary = $details
        return $script:approve
    }
    $constructor = [object[]]@($row,$Target.id,$InspectionOnly,$request,$confirm)
    $panel = if ($CheckGitHub -and $SignIn) {
        [Activator]::CreateInstance($script:panelType,[Reflection.BindingFlags]'Instance,NonPublic',$null,
            ($constructor + @($CheckGitHub,$SignIn)),$null)
    } else { [Activator]::CreateInstance($script:panelType,$constructor) }
    [void]$panel.RefreshAsync().GetAwaiter().GetResult()
    return $panel
}

function Invoke-DeploymentButton($Panel,[string]$Name) {
    $button = $Panel.FindName($Name)
    $button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent,$button))
}

function Assert-DeploymentTest([bool]$OK,[string]$Message,$Panel=$null) {
    if (!$OK) {
        if ($Panel) { $Message += " $($Panel.FindName('Notice').Text) $($Panel.FindName('EmptyReason').Text)" }
        throw $Message
    }
}

function Assert-DeploymentBlocked([scriptblock]$OperationUnderTest,[string]$Why) {
    try { & $OperationUnderTest | Out-Null }
    catch {
        if ($_.Exception.Message -notmatch $Why) { throw }
        return
    }
    throw "Expected refusal matching $Why."
}

function Save-DeploymentSurface($Panel,[string]$Path) {
    $size = [Windows.Size]::new(1000,690)
    $Panel.Measure($size)
    $Panel.Arrange([Windows.Rect]::new($size))
    $Panel.UpdateLayout()
    $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new(1000,690,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($Panel)
    $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream = [IO.File]::Open($Path,'CreateNew','Write','None')
    try { $encoder.Save($stream) } finally { $stream.Dispose() }
}

function Assert-DeploymentOverview($Panel, [ValidateSet('Passed','Pending')][string]$EditorCi = 'Passed') {
    Assert-DeploymentTest ($Panel.FindName('Pages').Visibility -eq 'Visible') 'Journal was not displayed.' $Panel
    Assert-DeploymentTest ($Panel.FindName('Pages').Items.Count -eq 6) 'Missing deployment pages.'
    foreach ($page in 'Overview','Projects','Builds','Releases','Recovery','History') {
        Assert-DeploymentTest ($Panel.FindName($page).Children.Count -gt 0) "$page was empty."
    }
    $rows = $Panel.FindName('Overview').Children[1].Child.Children
    $expected = @{engine='Passed'; lib='Passed'; inspector='Failed'; editor=$EditorCi}
    foreach ($entry in $rows | Select-Object -Skip 1) {
        $id = $entry.Children[0].Text
        Assert-DeploymentTest ($expected.ContainsKey($id)) "Unexpected or duplicate project '$id'."
        $actual = $entry.Children[2].Text
        Assert-DeploymentTest ($actual -ceq "CI   $($expected[$id])") "Expected $id to show $($expected[$id]), got '$actual'."
        $expected.Remove($id)
        Assert-DeploymentTest ($entry.Children[3].Text -eq 'Unpublished') 'Failed CI claimed publication.'
    }
    Assert-DeploymentTest ($expected.Count -eq 0) "Missing projects: $($expected.Keys -join ', ')."
}
