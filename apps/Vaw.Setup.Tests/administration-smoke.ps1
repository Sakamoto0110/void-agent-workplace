# Exercise the actual panel in memory. No window, client, server or runtime is started.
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
foreach ($name in 'Policies','Activity','Configuration') { Test-Action $name $name $entries[1] }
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
$entries = [Array]::CreateInstance($rowType,0)
$panel = New-Panel $false $null
if ($panel.FindName('Details').Visibility -ne 'Collapsed' -or $panel.FindName('Empty').Visibility -ne 'Visible') { throw 'Empty catalog has actions.' }
'PASS inspection lock, deep selection and empty catalog'
$app.Shutdown()
