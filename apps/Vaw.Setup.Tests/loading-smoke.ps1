# Run in a fresh pwsh -STA process. Never attach the visual tree to a native window.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference = 'Stop'
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { throw 'Use pwsh -STA.' }
Add-Type -AssemblyName PresentationFramework
$assembly = [Reflection.Assembly]::LoadFrom([IO.Path]::GetFullPath($AssemblyPath))
$originalSettings = $env:VAW_SETUP_SETTINGS_DIR
$context = [Threading.SynchronizationContext]::Current
$env:VAW_SETUP_SETTINGS_DIR = Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString('N'))

function Assert-InstallationSurface {
    $canvas.UpdateLayout()
    $row = $list.ItemContainerGenerator.ContainerFromIndex(0)
    if (!$row -or $row.ActualHeight -lt 10 -or $list.Items.Count -ne 2) { throw 'Offline rows were not realized.' }
    # Sample the unoccupied list surface. A disabled system template can
    # paint white over a dark Background property, so check rendered pixels.
    $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new(1050,780,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($canvas)
    $at = $list.TranslatePoint([Windows.Point]::new($list.ActualWidth / 2,$list.ActualHeight - 32),$canvas)
    $pixels = [byte[]]::new(16 * 16 * 4)
    $bitmap.CopyPixels([Windows.Int32Rect]::new([int]$at.X,[int]$at.Y,16,16),$pixels,64,0)
    for ($i=0; $i -lt $pixels.Length; $i+=4) {
        if ($pixels[$i+3] -lt 240 -or $pixels[$i] + $pixels[$i+1] + $pixels[$i+2] -gt 480) {
            throw 'The installation list lost its dark background.'
        }
    }
}

try {
    $app = [Vaw.Setup.App]::new()
    $app.InitializeComponent()
    $window = [Vaw.Setup.MainWindow]::new()
    $run = $window.GetType().GetMethod('RunAsync',[Reflection.BindingFlags]'NonPublic,Instance')
    $window.FindName('MainTabs').SelectedItem = $window.FindName('InstalledTab')
    . "$PSScriptRoot/ControlCenter.ps1"
    Wait-ControlCenterPage $window
    $pane = $window.FindName('InstalledPane')
    $list = $window.FindName('Installations')
    $status = $window.FindName('Status')
    $indicator = $window.FindName('BusyIndicator')
    $type = $assembly.GetType('Vaw.Setup.Installation',$true)
    $items = [Array]::CreateInstance($type,2)
    foreach ($i in 0,1) {
        $node = [Text.Json.Nodes.JsonNode]::Parse((@{
            id="offline-$i"; root="C:\offline\project-$i"; type='project'; status='resolved'
            platformVersion='0.17.0.0'; skillsEnabled=$true; setup='complete'
        } | ConvertTo-Json))
        $arguments = [object[]]::new(1)
        $arguments[0] = $node
        $items.SetValue($type.GetMethod('From').Invoke($null,$arguments),$i)
    }
    $list.ItemsSource = $items
    $canvas = [Windows.Controls.ContentControl]::new()
    foreach ($name in 'Background','Foreground','FontSize','FontFamily') { $canvas.$name = $window.$name }
    $canvas.HorizontalContentAlignment = $canvas.VerticalContentAlignment = 'Stretch'
    $panel = $window.Content
    $window.Content = $null
    $surface = [Windows.Controls.Border]::new()
    $surface.Background = $window.Background
    $surface.Child = $panel
    $canvas.Content = $surface
    $canvas.Measure([Windows.Size]::new(1050,780))
    $canvas.Arrange([Windows.Rect]::new(0,0,1050,780))
    Assert-InstallationSurface
    # Complete the pending action inline on this STA. Do not pump startup,
    # timers, account checks or the window's Loaded handler.
    [Threading.SynchronizationContext]::SetSynchronizationContext($null)
    foreach ($loading in $true,$false) {
        $label = if ($loading) { 'Loading…' } else { 'Working…' }
        $gate = [Threading.Tasks.TaskCompletionSource]::new()
        $action = $gate.GetType().GetMethod('get_Task').CreateDelegate([Func[Threading.Tasks.Task]],$gate)
        $task = $run.Invoke($window,@($action,$loading))
        try {
            if ($task.IsCompleted -or $pane.IsEnabled -or $list.IsEnabled -or
                $indicator.Visibility -ne 'Visible' -or $status.Text -cne $label) { throw "Missing busy state for $label" }
            Assert-InstallationSurface
            $message = "Offline result for $label"
            $status.Text = $message
        }
        finally { $gate.SetResult() }
        if (!$task.IsCompletedSuccessfully -or !$pane.IsEnabled -or !$list.IsEnabled -or
            $indicator.Visibility -ne 'Collapsed' -or $status.Text -cne $message) { throw "Incorrect completion for $label" }
        Assert-InstallationSurface
    }
    if ($window.IsLoaded -or $window.IsVisible) { throw 'The test must remain offscreen.' }
    'PASS offline installation list, loading, working and completion feedback'
}
finally {
    [Threading.SynchronizationContext]::SetSynchronizationContext($context)
    if ($app) { $app.Shutdown() }
    $env:VAW_SETUP_SETTINGS_DIR = $originalSettings
}
