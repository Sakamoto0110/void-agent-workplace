# Exercise the panel and main window in memory. Never show UI or start a client, server or runtime.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
$assembly = [Reflection.Assembly]::LoadFrom($AssemblyPath)
$app = [Vaw.Setup.App]::new()
$app.InitializeComponent()
$rowType = $assembly.GetType('Vaw.Setup.Installation')
$panelType = $assembly.GetType('Vaw.Setup.AdministrationPanel')
$flags = [Reflection.BindingFlags]'Instance,NonPublic'
$entries = [Array]::CreateInstance($rowType,5)
$index = 0
foreach ($id in 'group','engine','editor','standalone','unavailable') {
    $member = $id -in 'engine','editor'
    $record = @{
        id=$id
        status=if ($id -eq 'unavailable') { 'error' } else { 'resolved' }
        root=if ($member) { "C:/EngineWorkspace/$id" } elseif ($id -eq 'group') { 'C:/EngineWorkspace' } else { "C:/Private/$id" }
        platformVersion='0.17.0.0'
        type=if ($id -eq 'group') { 'workspace' } else { 'project' }
        setup=if ($member) { 'workspace' } else { 'selected_packages' }
        ownerId=if ($member) { 'group' } else { '' }
        childCount=if ($id -eq 'group') { 2 } else { 0 }
        skillsEnabled=$true
    }
    $arguments = [object[]]::new(1)
    $arguments[0] = [Text.Json.Nodes.JsonNode]::Parse(($record | ConvertTo-Json -Compress))
    $entries.SetValue($rowType.GetMethod('From').Invoke($null,$arguments),$index++)
}
function New-Panel([bool]$ReadOnlyMode, $Selected) {
    $parameters = [object[]]::new(3)
    $parameters[0] = $entries
    $parameters[1] = $Selected
    $parameters[2] = $ReadOnlyMode
    [Activator]::CreateInstance($panelType,$parameters)
}
$panel = New-Panel $false $entries[3]
$list = $panel.FindName('AdministrationProjects')
$search = $panel.FindName('Search')
if ($list.Items.Count -ne 2 -or !$panel.FindName('Edit').IsEnabled) { throw 'Root selection or unresolved filtering failed.' }
$event = $panelType.GetEvent('Requested',$flags)
$callback = [Management.Automation.LanguagePrimitives]::ConvertTo({
    param($row,$action)
    $script:request = @($row,$action)
}, $event.EventHandlerType)
$event.GetAddMethod($true).Invoke($panel,@($callback))
function Test-Action([string]$Name, [string]$Expected, $Target) {
    $script:request = $null
    $button = $panel.FindName($Name)
    $button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if ($Expected) {
        if (![object]::ReferenceEquals($script:request[0],$Target) -or $script:request[1] -ne $Expected) {
            throw "Wrong action or installation for $Name."
        }
    } elseif ($script:request) { throw "Unexpected dispatch for $Name." }
}
Test-Action Edit 'Edit profile' $entries[3]
$search.Text = 'engine'
if ($list.Items.Count -ne 2 -or $list.Items[0].Id -ne 'group' -or $list.SelectedItem.Id -ne 'engine' -or
    $panel.FindName('Title').Text -ne 'engine' -or $panel.FindName('Edit').IsEnabled) { throw 'The ancestor path shadowed the requested project.' }
foreach ($name in 'Policies','Activity','Configuration','Deployments') { Test-Action $name $name $entries[1] }
Test-Action Edit '' $null
'PASS standalone profile and member actions target original installation objects'
$search.Text = 'no-such-scope'
if ($list.Items.Count -or $panel.FindName('Details').Visibility -ne 'Collapsed') { throw 'No-result state leaked the previous selection.' }
Test-Action Policies '' $null
$search.Text = 'C:/Private/'
if ($list.Items.Count -ne 1 -or $list.SelectedItem.Id -ne 'standalone') { throw 'Path search did not recover.' }
$search.Clear()
$list.SelectedIndex = 0
if ($panel.FindName('Edit').IsEnabled -or $entries[0].Expanded) { throw 'The panel mutated the original workspace or allowed a workspace edit.' }
Test-Action Policies 'Policies' $entries[0]
'PASS empty results, path search, workspace action and independent disclosure'
$panel = New-Panel $true $entries[3]
if ($panel.FindName('Edit').IsEnabled -or $panel.FindName('Mode').Text -ne 'Inspection only') { throw 'Read-only behavior changed.' }
$event.GetAddMethod($true).Invoke($panel,@($callback))
Test-Action Edit '' $null
$panel = New-Panel $false $entries[2]
if ($panel.FindName('AdministrationProjects').Items.Count -ne 4 -or $panel.FindName('Title').Text -ne 'editor') { throw 'Member did not open under its parent.' }

# Keep the window unloaded. Inspect the menu sources and resolve rows without invoking any tools.
$originalSettings = $env:VAW_SETUP_SETTINGS_DIR
try {
    $env:VAW_SETUP_SETTINGS_DIR = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
    $window = [Vaw.Setup.MainWindow]::new()
} finally { $env:VAW_SETUP_SETTINGS_DIR = $originalSettings }
$type = $window.GetType()
$installed = $window.FindName('Installations')
$installed.ItemsSource = $entries
$installed.SelectedItem = $entries[1]
$actions = $window.FindName('InstalledActions')
$resolve = $type.GetMethod('ToolOwner',$flags)
function Assert-ToolMenu([string]$Name,[bool]$Available,[string]$Owners='group,standalone') {
    $button = $window.FindName($Name)
    $rows = $button.ContextMenu.ItemsSource
    if (!$button -or $button.IsEnabled -ne $Available) { throw "Wrong availability for $Name." }
    if ($Available) {
        if ($rows.GetType() -ne $entries.GetType() -or (($rows.Id | Sort-Object) -join ',') -ne $Owners) {
            throw "$Name did not list exactly the expected owners ($Owners)."
        }
        $menu = $button.ContextMenu
        $menu.Measure([Windows.Size]::new(320,480))
        $menu.Arrange([Windows.Rect]::new([Windows.Point]::new(0,0),$menu.DesiredSize))
        $menu.UpdateLayout()
        for ($i=0; $i -lt $rows.Length; $i++) {
            $item = $menu.ItemContainerGenerator.ContainerFromIndex($i)
            if ($menu.IsOpen -or $item.ActualWidth -lt 240 -or ![object]::ReferenceEquals($item.DataContext,$rows[$i])) {
                throw "$Name did not render the expected owner row."
            }
        }
    } elseif ($rows) { throw "$Name retained unavailable owners." }
}
function Set-ConnectedProjects([int[]]$Indices) {
    $projects = [Array]::CreateInstance($rowType,$Indices.Length)
    for ($i=0; $i -lt $Indices.Length; $i++) { $projects[$i] = $entries[$Indices[$i]] }
    $parameters = [object[]]::new(1)
    $parameters[0] = $projects
    $type.GetMethod('SetBridgeConnections',$flags).Invoke($window,$parameters)
}
function Assert-BridgeAccess([string]$Owners,[bool]$Direct) {
    Assert-ToolMenu BridgeButton ([bool]$Owners) $Owners
    $menuVisibility = if ($Owners) { 'Visible' } else { 'Collapsed' }
    $directVisibility = if ($Direct) { 'Visible' } else { 'Collapsed' }
    $button = $window.FindName('OpenScopeBridge')
    if ($window.FindName('BridgeButton').Visibility -ne $menuVisibility -or
        $button.Visibility -ne $directVisibility -or $button.IsEnabled -ne $Direct) {
        throw "Unexpected bridge access for $($installed.SelectedItem.Id)."
    }
}
function Set-ToolAccess([bool]$Fresh,[bool]$Inspect) {
    $type.GetField('fresh',$flags).SetValue($window,$Fresh)
    $type.GetField('inspectionOnly',$flags).SetValue($window,$Inspect)
    $type.GetMethod('UpdateInstallationDetails',$flags).Invoke($window,$null)
    $type.GetMethod('UpdateToolMenus',$flags).Invoke($window,$null)
    Assert-ToolMenu DeploymentsButton $Fresh
    Assert-BridgeAccess '' $false
    if ($window.FindName('OpenScopeDeployments').IsEnabled -ne $Fresh) { throw 'Direct deployment access disagrees with the menu.' }
}
Set-ToolAccess $true $false
Set-ConnectedProjects @(1)
Assert-BridgeAccess 'group' $true
foreach ($name in 'OpenScopeDeployments','OpenScopeBridge') {
    $button = $window.FindName($name)
    if ($actions.Visibility -ne 'Visible' -or !$actions.Children.Contains($button) -or
        $button.Visibility -ne 'Visible') { throw "Missing direct installation action $name." }
}
if (![object]::ReferenceEquals($resolve.Invoke($window,@($entries[1])),$entries[0]) -or
    ![object]::ReferenceEquals($resolve.Invoke($window,@($entries[3])),$entries[3]) -or
    $resolve.Invoke($window,@($entries[4]))) { throw 'A tool resolved the wrong owner or accepted an unresolved row.' }
$installed.SelectedItem = $entries[2]
Assert-BridgeAccess 'group' $false
$installed.SelectedItem = $entries[0]
Assert-BridgeAccess 'group' $true
$installed.SelectedItem = $entries[3]
Assert-BridgeAccess 'group' $false
Set-ConnectedProjects @(1,3)
Assert-BridgeAccess 'group,standalone' $true
Set-ConnectedProjects @()
Assert-BridgeAccess '' $false
Set-ConnectedProjects @(3)
Assert-BridgeAccess 'standalone' $true
Set-ToolAccess $true $true
Set-ConnectedProjects @(1,3)
Assert-BridgeAccess '' $false
Set-ToolAccess $true $false
Set-ConnectedProjects @(3)
Assert-BridgeAccess 'standalone' $true
Set-ToolAccess $false $false
Set-ConnectedProjects @(1,3)
Assert-BridgeAccess '' $false
if ($resolve.Invoke($window,@($entries[1]))) { throw 'A stale catalog resolved a tool owner.' }
Set-ToolAccess $true $false
$remaining = [Array]::CreateInstance($rowType,1)
$remaining[0] = $entries[0]
$installed.ItemsSource = $remaining
if ($resolve.Invoke($window,@($entries[1]))) { throw 'A removed member still resolved through its workspace.' }
'PASS main tool menus, connection-scoped bridge actions and current owner resolution'

$entries = [Array]::CreateInstance($rowType,0)
$panel = New-Panel $false $null
if ($panel.FindName('Details').Visibility -ne 'Collapsed' -or $panel.FindName('Empty').Visibility -ne 'Visible') { throw 'Empty catalog has actions.' }
'PASS inspection lock, deep selection and empty catalog'
$app.Shutdown()
