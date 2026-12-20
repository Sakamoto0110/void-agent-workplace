# Keep the WPF window unloaded. No runtime, projects or registrations are opened.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath)
$ErrorActionPreference = 'Stop'
$previous = $env:VAW_SETUP_SETTINGS_DIR
$folder = [IO.Directory]::CreateTempSubdirectory('vaw-health-').FullName
$env:VAW_SETUP_SETTINGS_DIR = $folder
try {
    Add-Type -AssemblyName PresentationFramework
    $asm = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).ProviderPath)
    $app = [Vaw.Setup.App]::new()
    $app.InitializeComponent()
    $window = [Vaw.Setup.MainWindow]::new()
    $flags = [Reflection.BindingFlags]'Instance,NonPublic'
    $type = $window.GetType()
    $rowType = $asm.GetType('Vaw.Setup.Installation')
    $settingsType = $asm.GetType('Vaw.Setup.LocalSettings')
    $restore = $asm.GetType('Vaw.Setup.InstallationFailure').GetMethod('Restore',[Reflection.BindingFlags]'NonPublic,Static')
    $record = $type.GetMethod('RecordInstallationCheck',$flags)
    $runtime = [IO.Path]::Combine($folder,'runtime')
    $client = [Activator]::CreateInstance($asm.GetType('Vaw.Setup.VawClient'),@($runtime,'never.exe'))
    $type.GetField('client',$flags).SetValue($window,$client)
    $type.GetField('fresh',$flags).SetValue($window,$true)
    $type.GetField('runtimeVersion',$flags).SetValue($window,'0.17.0.0')
    $list = $window.FindName('Installations')
    $json = [Text.Json.Nodes.JsonNode]::Parse(@'
{"id":"demo","type":"project","root":"C:\\Demo","status":"resolved","platformVersion":"0.16.0.0",
 "setup":"completed","profileId":"local-project","selectionPath":"C:\\Demo\\selection","skillsEnabled":true}
'@)
    $row = $rowType.GetMethod('From').Invoke($null,[object[]]@(,$json))
    $entries = [Array]::CreateInstance($rowType,1)
    $entries[0] = $row
    $settings = [Activator]::CreateInstance($settingsType,@($runtime,'',$entries,[DateTimeOffset]::Now))
    $type.GetField('settings',$flags).SetValue($window,$settings)
    $list.ItemsSource = $entries
    $list.SelectedIndex = 0
    $result = [Text.Json.Nodes.JsonNode]::Parse(@'
{"contractId":"void.installation-check/1","scope":"project","target":"C:\\Demo","status":"broken",
 "context":{"identity":{"id":"demo"}},"checks":{
 "packages":{"state":"broken","status":"package_invalid","message":"Failed to verify the receipt."},
 "binding":{"state":"working","detail":"irrelevant private inventory"}}}
'@)
    if (!$record.Invoke($window,@($row,$result))) { throw 'A failed check was discarded.' }
    $broken = $list.SelectedItem
    if ($broken.StateLabel -ne 'Broken' -or $row.StateLabel -ne 'Active' -or
        $window.FindName('InstalledSummary').Text -notlike '*Broken*0.16.0.0*local-project*' -or
        $window.FindName('BrokenDetails').Visibility -ne 'Visible' -or
        $window.FindName('FailedCheckSummary').Text -notlike '*package invalid*' -or
        $window.FindName('InstallationUpdate').Visibility -ne 'Visible' -or
        $window.FindName('RemovalActions').Visibility -ne 'Visible' -or
        !$window.FindName('RecheckButton').IsEnabled -or
        $window.FindName('InstalledActions').Visibility -ne 'Collapsed' -or
        $window.FindName('OptionalActions').Visibility -ne 'Collapsed' -or
        $window.FindName('DeploymentsButton').IsEnabled) { throw 'Broken state retained unsafe actions or lost diagnostics.' }
    'PASS Failed check updates Installed and keeps basic information and read-only diagnostics'

    $type.GetField('fresh',$flags).SetValue($window,$false)
    $type.GetMethod('UpdateInstallationDetails',$flags).Invoke($window,$null)
    if ($window.FindName('BrokenDetails').Visibility -ne 'Visible' -or
        $window.FindName('RecheckButton').IsEnabled -or
        $window.FindName('InstallationUpdate').Visibility -ne 'Collapsed' -or
        $window.FindName('RemovalActions').Visibility -ne 'Collapsed') { throw 'Cached failure enabled maintenance.' }
    $type.GetField('fresh',$flags).SetValue($window,$true)

    $cache = $settingsType.GetMethod('Read').Invoke($null,$null)
    $restored = $restore.Invoke($null,@($row,$cache,$runtime))
    if ($restored.StateLabel -ne 'Broken' -or $restored.Failure.Log -notlike '*Failed to verify the receipt.*' -or
        $restored.Failure.Log -like '*private inventory*') { throw 'Failed check evidence did not survive settings reload.' }
    foreach ($field in 'id','root','type','profileId','ownerId','selectionPath','platformVersion','status') {
        $changed = $json.DeepClone()
        $changed[$field] = 'different'
        $other = $rowType.GetMethod('From').Invoke($null,[object[]]@(,$changed))
        if ($restore.Invoke($null,@($other,$cache,$runtime)).Failure) { throw "Failure leaked across changed $field" }
    }
    if ($restore.Invoke($null,@($row,$cache,"$runtime-other")).Failure) { throw 'Failure leaked to another runtime.' }
    'PASS Error log survives refresh and restart for the same registration only'

    $result['status'] = 'working'
    $result['target'] = 'C:\Another'
    try { $null = $record.Invoke($window,@($broken,$result)); throw 'Wrong check cleared the failure.' }
    catch { if ($_.Exception.GetBaseException() -isnot [IO.InvalidDataException]) { throw } }
    $result['target'] = 'C:\Demo'
    $result['checks'] = [Text.Json.Nodes.JsonObject]::new()
    $result['status'] = 'tool_error'
    $null = $record.Invoke($window,@($broken,$result))
    $field = $type.GetField('settings',$flags)
    if (!$field.GetValue($window).Installations[0].Failure) { throw 'Tool error cleared a failed check.' }
    $result['status'] = 'attention'
    $type.GetField('inspectionOnly',$flags).SetValue($window,$true)
    $null = $record.Invoke($window,@($broken,$result))
    if (!$field.GetValue($window).Installations[0].Failure) { throw 'Inspection-only check cleared a failed check.' }
    $type.GetField('inspectionOnly',$flags).SetValue($window,$false)
    $result['status'] = 'working'
    if ($record.Invoke($window,@($broken,$result)) -or
        $restore.Invoke($null,@($row,$field.GetValue($window),$runtime)).Failure) { throw 'Recheck did not release stale status.' }
    if ($window.IsVisible -or (Test-Path -LiteralPath $runtime)) { throw 'Unexpected UI or filesystem access.' }
    'PASS Tool errors and unrelated results cannot clear a failure, a successful recheck allows a fresh list'
} finally {
    $env:VAW_SETUP_SETTINGS_DIR = $previous
    if ($window) { $window.Close() }
    if ($app) { $app.Shutdown() }
    $cacheFile = Join-Path $folder 'settings.json'
    if (Test-Path -LiteralPath $cacheFile) { Remove-Item -LiteralPath $cacheFile }
    [IO.Directory]::Delete($folder)
}
