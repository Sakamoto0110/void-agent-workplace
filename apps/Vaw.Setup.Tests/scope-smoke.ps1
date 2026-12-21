[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath, [Parameter(Mandatory)][string]$Fixture)
$ErrorActionPreference='Stop'
$Fixture=[IO.Path]::GetFullPath($Fixture)
if (!(Test-Path "$Fixture/catalog.json") -or !(Test-Path "$Fixture/runtime/registry/activations.json")) {
    throw 'Supply a stabilization fixture.'
}
$env:VAW_SETUP_SETTINGS_DIR=Join-Path $Fixture 'wpf-settings'
Add-Type -AssemblyName PresentationFramework
$assembly=[Reflection.Assembly]::LoadFrom($AssemblyPath)
$app=[Vaw.Setup.App]::new()
$app.InitializeComponent()
$window=[Vaw.Setup.MainWindow]::new()
$flags=[Reflection.BindingFlags]'NonPublic,Instance'
$type=$window.GetType()
$list=$window.FindName('Installations')
$rows=$assembly.GetType('Vaw.Setup.Installation')
$catalog=[Text.Json.Nodes.JsonNode]::Parse([IO.File]::ReadAllText("$Fixture/catalog.json"))
$items=[Array]::CreateInstance($rows,3)
for ($i=0;$i -lt 3;$i++) {
    $arguments=[object[]]::new(1)
    $arguments[0]=$catalog.get_Item('activations').get_Item($i)
    $items.SetValue($rows.GetMethod('From').Invoke($null,$arguments), $i)
}
$list.ItemsSource=$items
$navigator=$type.GetField('navigator',$flags).GetValue($window)
$navigator.Filter()
if ($list.Items.Count -ne 1 -or $list.Items[0].Id -ne 'group') { throw 'Workspace not collapsed.' }
$navigator.Expand($items[0],$true)
if ($list.Items.Count -ne 3 -or $list.Items[2].OwnerId -ne 'group') { throw 'Members not expanded.' }
$navigator.Expand($items[0],$false)
$window.FindName('ScopeSearch').Text='beta'
if ($list.Items.Count -ne 2 -or $list.Items[1].Id -ne 'beta') { throw 'Search must keep the workspace with its matching child.' }
$type.GetMethod('SelectScope',$flags).Invoke($window,@($items[2]))
if ($list.SelectedItem.Id -ne 'beta' -or $list.Items.Count -ne 3) { throw "Member selection lost: selected=$($list.SelectedItem.Id); count=$($list.Items.Count); owner=$($items[2].OwnerId); expanded=$($items[0].Expanded); search=$($window.FindName('ScopeSearch').Text)."  }
'PASS hidden WPF collapse, expand, search and direct project selection'
$constructor = $assembly.GetType('Vaw.Bridge.BridgeStore').GetConstructor(
    [Reflection.BindingFlags]'Public,NonPublic,Instance',$null,[Type[]]@([string]),$null)
$store = $constructor.Invoke(@([string](Join-Path $Fixture 'runtime')))
$guard=$store.GetType().GetMethod('EnsureAllowed',$flags)
[string]$workspace=Join-Path $Fixture 'workspace'
$guard.Invoke($store,@('group',$workspace,[string](Join-Path $workspace 'alpha'),[Threading.CancellationToken]::None))
$denied=0
foreach ($name in 'beta','.governance') {
    try { $guard.Invoke($store,@('group',$workspace,[string](Join-Path $workspace $name),[Threading.CancellationToken]::None)) }
    catch { if ($_.Exception.GetBaseException().Message -notlike '*could not confirm*') { throw }; $denied++ }
}
if ($denied -ne 2) { throw 'Bridge permitted a restricted member or a non-member.' }
if ($store.Database -ne (Join-Path $Fixture 'runtime/mcp/bridge.sqlite') -or (Test-Path $store.Database)) {
    throw 'Authorization must leave the database uncreated.'
}
'PASS disconnected BridgeStore, denied member, denied non-member, no SQLite creation'
$dual=Join-Path $Fixture ('storage-check-' + [guid]::NewGuid().ToString('N'))
$store=$constructor.Invoke(@([string]$dual))
$new=Join-Path $dual 'mcp/bridge.sqlite'
$old=Join-Path $dual '.local/setup-bridge/bridge.sqlite'
[void](New-Item -ItemType Directory -Path (Split-Path $new),(Split-Path $old))
[IO.File]::WriteAllText($old,'legacy fixture')
if ($store.Database -ne $old) { throw 'Legacy bridge was shadowed.' }
[IO.File]::WriteAllText($new,'new fixture')
try { $store.GetType().GetProperty('Database').GetValue($store) | Out-Null; throw 'Two databases were accepted.' }
catch { if ($_.Exception.GetBaseException().Message -notlike 'Two Bridge databases*') { throw } }
'PASS legacy database preserved and split authority rejected'
$window.Close()
$app.Shutdown()
