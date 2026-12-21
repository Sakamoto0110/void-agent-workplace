#Requires -Version 7.3
# Run under pwsh -STA. Mount real pages without showing the shell or starting discovery.
[CmdletBinding()]
param(
    [string]$AssemblyPath = "$PSScriptRoot/../Vaw.Setup/bin/Release/net10.0-windows/Vaw.Setup.dll",
    [switch]$Render
)
$ErrorActionPreference = 'Stop'
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { throw 'Use pwsh -STA.' }

Add-Type -AssemblyName PresentationFramework
$assembly = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
if ($assembly.GetName().Name -ne 'Vaw.Setup') { throw 'Expected the packaged desktop assembly.' }
$flags = [Reflection.BindingFlags]'Instance,NonPublic'
$previousSettings = $env:VAW_SETUP_SETTINGS_DIR
$env:VAW_SETUP_SETTINGS_DIR = Join-Path ([IO.Path]::GetTempPath()) ([IO.Path]::GetRandomFileName())
$preview = Join-Path $PSScriptRoot 'bin/renders'
if ($Render) { $null = [IO.Directory]::CreateDirectory($preview) }

function Wait-Section([string]$Expected) {
    $task = $window.GetType().GetProperty('NavigationReady',$flags).GetValue($window)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while (!$task.IsCompleted) {
        if ($timer.Elapsed.TotalSeconds -gt 8) { throw "Navigation timed out opening $Expected" }
        $canvas.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ApplicationIdle)
        if (!$task.IsCompleted) { Start-Sleep -Milliseconds 5 }
    }
    $task.GetAwaiter().GetResult() | Out-Null
    $page = [NekoLib.Navigation.NavigationService]::Current
    if ($window.IsLoaded -or $window.IsVisible -or !$page -or $page.Name -ne $Expected -or
        !$page.Content -or $page.Content -ne $navigation.SelectedItem.Pane -or
        $window.FindName('PageHost').Children -notcontains $page) {
        throw "Failed offline navigation to $Expected. $($window.FindName('Status').Text)"
    }
}

function Save-Preview([Windows.FrameworkElement]$Element,[string]$Name,[double]$Scale) {
    $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new(
        [int][Math]::Ceiling($Element.ActualWidth*$Scale),[int][Math]::Ceiling($Element.ActualHeight*$Scale),
        96*$Scale,96*$Scale,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($Element)
    $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream = [IO.File]::Create((Join-Path $preview "$Name.png"))
    try { $encoder.Save($stream) } finally { $stream.Dispose() }
}

function Test-Layout([int]$Width,[int]$Height,[double]$Scale = 1,[switch]$SkipRender) {
    $canvas.Measure([Windows.Size]::new($Width,$Height))
    $canvas.Arrange([Windows.Rect]::new(0,0,$Width,$Height))
    $canvas.UpdateLayout()
    $canvas.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ApplicationIdle)
    $canvas.UpdateLayout()
    $name = [NekoLib.Navigation.NavigationService]::Current.Name
    if ($window.IsLoaded -or $window.IsVisible -or $window.FindName('PageHost').ActualWidth -lt 490 -or
        ($window.FindName('BrandText').Visibility -eq 'Collapsed') -ne ($Width -lt 1000)) {
        throw "$name failed at $Width"
    }
    $dense = $Width -lt 900 -or $Height -lt 630
    if ($window.FindName('AddInstallation').MinHeight -ne $(if ($dense) {30} else {34})) {
        throw "Control spacing did not follow client size at $Width x $Height."
    }
    if ($window.FindName('InstalledTab').ActualHeight -lt 34) { throw 'Navigation style was lost.' }
    $more = $window.FindName('MoreButton')
    if (($more.Visibility -eq 'Visible') -ne ($Height -lt 430) -or
        ($window.FindName('AdminActions').Visibility -eq 'Visible') -ne ($Height -ge 430)) {
        throw 'Overflow commands missing or duplicated.'
    }
    $last = if ($window.FindName('BridgeButton').Visibility -eq 'Visible') {
        $window.FindName('BridgeButton')
    } else { $window.FindName('DeploymentsButton') }
    $bottom = if ($Height -lt 430) { $more } else { $window.FindName('AdvancedButton') }
    if ($last.TranslatePoint([Windows.Point]::new(0,$last.ActualHeight),$canvas).Y -gt
        $bottom.TranslatePoint([Windows.Point]::new(0,0),$canvas).Y) { throw 'Overlapping navigation entries.' }
    if ($Render -and !$SkipRender) {
        $suffix = if ($Width -lt 710 -and $name -eq 'InstallationsPage' -and $window.FindName('ShowDetails').IsChecked) {'-details'} else {''}
        Save-Preview $canvas "$name-$Width$suffix" $Scale
    }
}

try {
    $app = [Vaw.Setup.App]::new()
    $app.InitializeComponent()
    $window = [Vaw.Setup.MainWindow]::new()
    if ($window.Title -ne 'VAW Control Center') { throw 'The default shell is not Control Center.' }
    $type = $window.GetType()
    $type.GetField('monitor',$flags).GetValue($window).Stop()
    if ($app.MainWindow -ne $window) { throw 'The test host must own the only window.' }
    $canvas = [Windows.Controls.ContentControl]::new()
    foreach ($name in 'Background','Foreground','FontSize','FontFamily') { $canvas.$name = $window.$name }
    $canvas.HorizontalContentAlignment = $canvas.VerticalContentAlignment = 'Stretch'
    $panel = $window.Content
    $window.Content = $null
    $canvas.Content = $panel
    $navigation = $window.FindName('MainTabs')
    Wait-Section 'InstallationsPage'
    $initialPage = [NekoLib.Navigation.NavigationService]::Current

    $rows = $assembly.GetType('Vaw.Setup.Installation')
    $entries = [Array]::CreateInstance($rows,6)
    $index = 0
    foreach ($id in 'atlas','api','dashboard','worker','horizon','studio') {
        $member = $index -in 1,2,3
        $record = @{
            id=$id
            status='resolved'
            root=if ($member) { "C:\Projects\Atlas\$id" } else { "C:\Projects\$id" }
            platformVersion='0.17.0.0'
            type=if (!$index) { 'workspace' } else { 'project' }
            setup=if ($member) { 'workspace' } else { 'selected_packages' }
            ownerId=if ($member) { 'atlas' } else { '' }
            childCount=if (!$index) { 3 } else { 0 }
            paused=$index -eq 4
            skillsEnabled=$true
        }
        $arguments = [object[]]::new(1)
        $arguments[0] = [Text.Json.Nodes.JsonNode]::Parse(($record | ConvertTo-Json -Compress))
        $entries.SetValue($rows.GetMethod('From').Invoke($null,$arguments),$index++)
    }
    $type.GetField('fresh',$flags).SetValue($window,$true)
    $window.FindName('Status').Text = 'VAW 0.17.0.0   ·   Offline preview'
    $tree = $type.GetField('navigator',$flags).GetValue($window)
    $tree.Bind($entries,'atlas')
    $tree.Expand($entries[0],$true)
    $type.GetMethod('UpdateToolMenus',$flags).Invoke($window,$null)
    $list = $window.FindName('Installations')
    if ($list.Items.Count -ne 6 -or $window.FindName('InstalledTitle').Text -ne 'atlas') { throw 'Workspace display failed.' }
    Test-Layout 1152 760
    Test-Layout 740 580 1.25
    $links = [Array]::CreateInstance($rows,1)
    $links.SetValue($entries[1],0)
    $argsForLinks = [object[]]::new(1)
    $argsForLinks[0] = $links
    $type.GetMethod('SetBridgeConnections',$flags).Invoke($window,$argsForLinks)
    foreach ($height in 510,509,430,429) { Test-Layout 1000 $height -SkipRender }
    Test-Layout 570 350 1.5
    Test-Layout 1100 370
    $more = $window.FindName('MoreButton')
    $menu = $more.ContextMenu
    $menu.Measure([Windows.Size]::new(225,160))
    $menu.Arrange([Windows.Rect]::new([Windows.Point]::new(0,0),$menu.DesiredSize))
    $menu.UpdateLayout()
    if ($menu.IsOpen -or $menu.Items.Count -ne 2 -or $menu.Items[0].ActualHeight -lt 25 -or
        !$window.FindName('BridgeButton').IsEnabled) { throw 'Overflow menu or Bridge unreachable.' }
    if ($Render) { Save-Preview $menu 'More' 1.5 }
    $window.FindName('SettingsButton').IsEnabled = $false
    if ($menu.Items[1].IsEnabled -or !$menu.Items[0].IsEnabled) { throw 'Overflow lost action availability.' }
    $window.FindName('SettingsButton').IsEnabled = $true
    $argsForLinks[0] = [Array]::CreateInstance($rows,0)
    $type.GetMethod('SetBridgeConnections',$flags).Invoke($window,$argsForLinks)
    if ($window.FindName('BridgeButton').Visibility -ne 'Collapsed') { throw 'Disconnected Bridge remained visible.' }
    Test-Layout 580 460 1.5
    if ($window.FindName('ScopeDetails').Visibility -ne 'Collapsed') { throw 'Missing narrow layout.' }
    $type.GetMethod('ShowConfigurationReview',$flags).Invoke($window,$null)
    if (!$window.FindName('ShowDetails').IsChecked -or $window.FindName('ConfigurationReview').Visibility -ne 'Visible') {
        throw 'Configuration review opened in a hidden pane.'
    }
    $window.FindName('ConfigurationReview').Visibility = 'Collapsed'
    Test-Layout 580 460 1.5
    if ($window.FindName('ScopeContainer').Visibility -ne 'Collapsed' -or $window.FindName('ScopeDetails').ActualWidth -lt 480) {
        throw 'Details inaccessible on a narrow window.'
    }
    Test-Layout 1050 680
    if ($window.FindName('ScopeContainer').Visibility -ne 'Visible' -or $list.SelectedItem.Id -ne 'atlas') {
        throw 'The wide layout lost the selection.'
    }
    $window.FindName('ScopeSearch').Text = 'studio'
    if ($list.Items.Count -ne 1) { throw 'Filter failed.' }
    $click = [Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent)
    $window.FindName('AddInstallation').RaiseEvent($click)
    Wait-Section 'SetupPage'
    Test-Layout 1152 760
    Test-Layout 740 580 1.25
    Test-Layout 580 460 1.5
    $window.FindName('WorkspaceType').IsChecked = $true
    $window.FindName('TargetPath').Text = 'C:\Projects\Example'
    $navigation.SelectedItem = $window.FindName('McpTab')
    Wait-Section 'McpPage'
    Test-Layout 1152 760
    Test-Layout 740 580 1.25
    $window.FindName('ShowClients').IsChecked = $true
    Test-Layout 580 460 1.5
    if ($window.FindName('BridgeAccess').Visibility -ne 'Collapsed' -or $window.FindName('McpClients').ActualWidth -lt 480) {
        throw 'MCP clients inaccessible on a narrow window.'
    }
    Test-Layout 1050 680
    if ($window.FindName('BridgeAccess').Visibility -ne 'Visible') { throw 'Bridge access stayed hidden.' }
    $navigation.SelectedItem = $window.FindName('ActivityTab')
    Wait-Section 'ActivityPage'
    Test-Layout 1152 760
    Test-Layout 740 580 1.25
    $navigation.SelectedItem = $window.FindName('SetupTab')
    Wait-Section 'SetupPage'
    if (!$window.FindName('WorkspaceType').IsChecked -or $window.FindName('TargetPath').Text -ne 'C:\Projects\Example') {
        throw 'Navigation lost the installation draft.'
    }
    $window.FindName('SetupTab').IsEnabled = $window.FindName('McpTab').IsEnabled = $false
    if ([NekoLib.Navigation.NavigationService]::Current.IsEnabled) { throw 'Inspection mode left a page enabled.' }
    $navigation.SelectedItem = $window.FindName('InstalledTab')
    Wait-Section 'InstallationsPage'
    if (![object]::ReferenceEquals($initialPage,[NekoLib.Navigation.NavigationService]::Current)) {
        throw 'The installation page was recreated on return.'
    }
    if ($window.FindName('AddInstallation').IsEnabled -or $window.FindName('ScopeSearch').Text -ne 'studio') {
        throw 'Inspection override or filter retention failed.'
    }
    $navigation.SelectedItem = $window.FindName('ActivityTab')
    $navigation.SelectedItem = $window.FindName('InstalledTab')
    Wait-Section 'InstallationsPage'
    if ($type.GetField('client',$flags).GetValue($window) -or (Test-Path -LiteralPath $env:VAW_SETUP_SETTINGS_DIR)) {
        throw 'Offline verification reached the runtime or wrote settings.'
    }
    'PASS four NekoLib pages, workspace, filters, draft, inspection, quick switches, narrow, wide and overflow layouts'
}
finally {
    if ($window) { $window.Close() }
    if ($app) { $app.Shutdown() }
    $env:VAW_SETUP_SETTINGS_DIR = $previousSettings
}
