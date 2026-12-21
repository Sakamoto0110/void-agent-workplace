# Render actual WPF controls without showing a window or connecting to a runtime.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$AssemblyPath,
    [Parameter(Mandatory)][string[]]$Catalog,
    [Parameter(Mandatory)][string]$Selection,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [switch]$Administration
)
$ErrorActionPreference = 'Stop'
if (Test-Path -LiteralPath $OutputDirectory) { throw 'Supply a new directory for the renders.' }
$OutputDirectory = [IO.Directory]::CreateDirectory($OutputDirectory).FullName
$env:VAW_SETUP_SETTINGS_DIR = Join-Path $OutputDirectory 'settings'
Add-Type -AssemblyName PresentationFramework
$assembly = [Reflection.Assembly]::LoadFrom($AssemblyPath)
$app = [Vaw.Setup.App]::new()
$app.InitializeComponent()
$window = [Vaw.Setup.MainWindow]::new()
. "$PSScriptRoot/ControlCenter.ps1"
Wait-ControlCenterPage $window
$type = $window.GetType()
$flags = [Reflection.BindingFlags]'NonPublic,Instance'
$rows = $assembly.GetType('Vaw.Setup.Installation')
$entries = [Collections.Generic.List[object]]::new()
$inspectionOnly = $false
$versions = foreach ($file in $Catalog) {
    $document = [Text.Json.Nodes.JsonNode]::Parse([IO.File]::ReadAllText($file))
    if ($document.get_Item('inspectionOnly') -and $document.get_Item('inspectionOnly').GetValue[bool]()) { $inspectionOnly = $true }
    foreach ($item in $document.get_Item('activations')) {
        $arguments = [object[]]::new(1)
        $arguments[0] = $item
        $entries.Add($rows.GetMethod('From').Invoke($null,$arguments))
    }
    $document.get_Item('version').ToString()
}
$version = @($versions | Sort-Object -Unique)
if ($version.Count -ne 1) { throw 'Use catalogs from the same runtime.' }
$legacy = $inspectionOnly -or [version]$version[0] -lt [version]'0.17.0.0'
$items = [Array]::CreateInstance($rows, $entries.Count)
$entries.CopyTo($items)
$list = $window.FindName('Installations')
$window.FindName('MainTabs').SelectedItem = $window.FindName('InstalledTab')
$type.GetField('fresh',$flags).SetValue($window,$true)
$type.GetField('inspectionOnly',$flags).SetValue($window,$legacy)
$window.FindName('SetupTab').IsEnabled = $window.FindName('McpTab').IsEnabled = !$legacy
$window.FindName('Status').Text = "VAW $($version[0])  ·  Offline preview"
$list.ItemsSource = $items
$type.GetMethod('UpdateToolMenus',$flags).Invoke($window,$null)
$type.GetField('navigator',$flags).GetValue($window).Filter()
$selected = @($entries | Where-Object Id -eq $Selection)
if ($selected.Count -ne 1) { throw 'Select a unique project.' }
$type.GetMethod('SelectScope',$flags).Invoke($window,@($selected[0].PSObject.BaseObject))
if ($list.SelectedItem.Id -ne $Selection -or $window.FindName('InstalledTitle').Text -ne $Selection) {
    throw 'Scope selection and detail panel disagree.'
}
$policy = $window.FindName('PolicyButton')
if (($legacy -and $policy.Content -ne 'View policies') -or
    (!$legacy -and $list.SelectedItem.IsMember -and $policy.Content -ne 'Project policies & skills')) {
    throw 'Policy controls do not match the selected runtime and project.'
}
$sizes = @(@(1050,780,1),@(740,580,1.25))
if ($Administration) {
    $argsForPanel = [object[]]::new(3)
    $argsForPanel[0] = $items
    $argsForPanel[1] = $list.SelectedItem
    $argsForPanel[2] = $legacy
    $panel = [Activator]::CreateInstance($assembly.GetType('Vaw.Setup.AdministrationPanel'),$argsForPanel)
    $list = $panel.FindName('AdministrationProjects')
    if ($list.SelectedItem.Id -ne $Selection -or $panel.FindName('Title').Text -ne $Selection) {
        throw 'Administration did not select the requested installation.'
    }
    $sizes = @(@(920,635,1),@(700,440,1.25))
} else {
    $panel = $window.Content
    $window.Content = $null
}
$canvas = [Windows.Controls.ContentControl]::new()
foreach ($name in 'Background','Foreground','FontSize','FontFamily') { $canvas.$name = $window.$name }
$canvas.HorizontalContentAlignment = 'Stretch'
$canvas.VerticalContentAlignment = 'Stretch'
$surface = [Windows.Controls.Border]::new()
$surface.Background = $window.Background
$surface.Child = $panel
$canvas.Content = $surface
foreach ($spec in $sizes) {
    $width,$height,$scale = $spec
    $canvas.Measure([Windows.Size]::new($width,$height))
    $canvas.Arrange([Windows.Rect]::new(0,0,$width,$height))
    $canvas.UpdateLayout()
    $list.ScrollIntoView($list.SelectedItem)
    $list.ItemContainerGenerator.ContainerFromItem($list.SelectedItem).BringIntoView()
    $canvas.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ContextIdle)
    $canvas.UpdateLayout()
    if ($window.IsLoaded -or !$list.ItemContainerGenerator.ContainerFromItem($list.SelectedItem)) {
        throw 'The offscreen view did not realize the selected row.'
    }
    $row = $list.ItemContainerGenerator.ContainerFromItem($list.SelectedItem)
    $offset = $row.TranslatePoint([Windows.Point]::new(0,0),$list)
    if ($offset.Y -lt -1 -or $offset.Y + $row.ActualHeight -gt $list.ActualHeight + 1 -or
        $offset.X -lt -1 -or $offset.X + $row.ActualWidth -gt $list.ActualWidth + 1) {
        throw "Selected project is clipped at width $width."
    }
    $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new([int]($width*$scale),[int]($height*$scale),
        96*$scale,96*$scale,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($canvas)
    $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $file = Join-Path $OutputDirectory "$Selection-$width.png"
    $stream = [IO.File]::OpenWrite($file)
    try { $encoder.Save($stream) } finally { $stream.Dispose() }
    "PASS $file"
}
$app.Shutdown()
