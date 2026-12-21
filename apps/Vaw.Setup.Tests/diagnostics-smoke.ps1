# Verify the packaged diagnostics view while the fixture's MCP peers exchange a message.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PackageRoot,
    [Parameter(Mandatory)][string]$RuntimeRoot,
    [Parameter(Mandatory)][string]$InstallationId,
    [string]$RequestId,
    [string]$OppositeRequestId,
    [Parameter(Mandatory)][string]$ReadyPath,
    [switch]$ClaudeDispatch
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$package = (Get-Item -LiteralPath $PackageRoot).FullName
$start = [Diagnostics.ProcessStartInfo]::new((Join-Path $package 'Vaw.Setup.exe'))
$start.UseShellExecute = $false
$start.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
$start.WorkingDirectory = (Get-Item -LiteralPath $RuntimeRoot).FullName
# Give each diagnostics run a fresh selection of the fixture runtime.
$fixture = [IO.FileInfo]::new([IO.Path]::GetFullPath($ReadyPath)).Directory
$settings = $fixture.CreateSubdirectory('diagnostics-preferences-' + [IO.Path]::GetRandomFileName())
[IO.File]::WriteAllText((Join-Path $settings.FullName 'settings.json'), (@{ Root = $start.WorkingDirectory } | ConvertTo-Json))
$start.Environment['VAW_SETUP_SETTINGS_DIR'] = $settings.FullName
$desktop = [Diagnostics.Process]::Start($start)
$automation = [Windows.Automation.AutomationElement]
$conditionType = [Windows.Automation.PropertyCondition]
$processCondition = $conditionType::new($automation::ProcessIdProperty, $desktop.Id)

function Read-Window([string]$Title) {
    $titleCondition = $conditionType::new($automation::NameProperty, $Title)
    $windowCondition = [Windows.Automation.AndCondition]::new($processCondition, $titleCondition)
    $windows = $automation::RootElement.FindAll([Windows.Automation.TreeScope]::Children, $processCondition)
    foreach ($window in $windows) {
        if ($window.Current.Name -ceq $Title) { return $window }
        $owned = $window.FindFirst([Windows.Automation.TreeScope]::Descendants, $windowCondition)
        if ($owned) { return $owned }
    }
}

function Wait-Control([string]$Window, [string]$Name, [switch]$ById, [string]$Text, $ControlType) {
    $property = if ($ById) { $automation::AutomationIdProperty } else { $automation::NameProperty }
    $condition = $conditionType::new($property, $Name)
    if ($ControlType) {
        $typeCondition = $conditionType::new($automation::ControlTypeProperty, $ControlType)
        $condition = [Windows.Automation.AndCondition]::new($condition, $typeCondition)
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ([IO.File]::Exists("$ReadyPath.cancel")) { throw 'Diagnostics driver stopped.' }
        if ($desktop.HasExited) { throw "The desktop app exited before '$Name' was observed." }
        $root = Read-Window $Window
        if ($root) {
            try {
                $control = $root.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
                if ($control -and $control.Current.IsEnabled -and (!$Text -or $control.Current.Name -eq $Text)) {
                    # Only completed steps refresh the driver's inactivity deadline.
                    [IO.File]::WriteAllText("$ReadyPath.progress", $Name)
                    return $control
                }
            } catch [Windows.Automation.ElementNotAvailableException] {
                # A live refresh can replace a row while automation is reading it.
            }
        }
        Start-Sleep -Milliseconds 220
    } until ($timer.Elapsed.TotalSeconds -ge 28)
    throw "Could not observe '$Name' with text '$Text' in '$Window'."
}

function Assert-SelectedRequest([string]$Window, [string]$Expected) {
    $field = Wait-Control $Window 'Selected request ID'
    $actual = $field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value
    if ($actual -ne $Expected) { throw "Unexpected diagnostic request '$actual'." }
}

try {
    $shell = 'VAW Control Center'
    [void](Wait-Control $shell 'Filter installations')
    if ($ClaudeDispatch) {
        (Wait-Control $shell 'MCP' -ControlType ([Windows.Automation.ControlType]::ListItem)).
            GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        (Wait-Control $shell "BridgeAccess-$InstallationId" -ById -ControlType ([Windows.Automation.ControlType]::Button)).
            GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    } else {
        (Wait-Control $shell 'Installations' -ControlType ([Windows.Automation.ControlType]::ListItem)).
            GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        [void](Wait-Control $shell 'InstalledTitle' -ById -Text $InstallationId)
        (Wait-Control $shell 'OpenScopeBridge' -ById -ControlType ([Windows.Automation.ControlType]::Button)).
            GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    }

    $bridge = "$InstallationId · Claude ↔ Codex"
    if ($ClaudeDispatch) {
        $session = 'https://claude.ai/epitaxy/local_4f1e8552-4d92-48da-b43b-96afc1ef951e'
        (Wait-Control $bridge 'Find open Claude chats' -ControlType ([Windows.Automation.ControlType]::Button)).
            GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        (Wait-Control $bridge $session -ById -ControlType ([Windows.Automation.ControlType]::ListItem)).
            GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        (Wait-Control $bridge 'Link and test selected chat' -ControlType ([Windows.Automation.ControlType]::Button)).
            GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        # Separate invitation delivery from the peer response, as for the second ping.
        [void](Wait-Control $bridge 'TraceStatus' -ById -Text 'Waiting for read')
        $field = Wait-Control $bridge 'Selected request ID'
        $first = $field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value
        [IO.File]::WriteAllText("$ReadyPath.initial", $first)
        [void](Wait-Control $bridge 'TraceStatus' -ById -Text 'ACK confirmed')
        [void](Wait-Control $bridge 'TraceOrigin' -ById -Text 'VAW Setup')
        Assert-SelectedRequest $bridge $first
        (Wait-Control $bridge 'Send ping' -ControlType ([Windows.Automation.ControlType]::Button)).
            GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        [void](Wait-Control $bridge 'TraceStatus' -ById -Text 'Waiting for read')
        [IO.File]::WriteAllText($ReadyPath, $first)
        [void](Wait-Control $bridge 'TraceStatus' -ById -Text 'ACK confirmed')
        $field = Wait-Control $bridge 'Selected request ID'
        if ($field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value -eq $first) {
            throw 'The second ping did not have its own diagnostic request.'
        }
        'PASS: Control Center dispatched the Claude invitation and a later ping, then displayed both ACKs'
        return
    }
    (Wait-Control $bridge 'Diagnostics' -ControlType ([Windows.Automation.ControlType]::TabItem)).
        GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    [void](Wait-Control $bridge 'TraceStatus' -ById -Text 'Waiting for read')
    Assert-SelectedRequest $bridge $RequestId
    [IO.File]::WriteAllText($ReadyPath, $RequestId)

    [void](Wait-Control $bridge 'TraceStatus' -ById -Text 'Round trip complete')
    Assert-SelectedRequest $bridge $RequestId
    foreach ($stage in 'Request transmitted','Request received','Reply transmitted','Reply received') {
        [void](Wait-Control $bridge $stage)
    }
    (Wait-Control $bridge 'To Claude' -ControlType ([Windows.Automation.ControlType]::RadioButton)).
        GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    Assert-SelectedRequest $bridge $OppositeRequestId
    'PASS: live diagnostics advanced from a queued exchange to a confirmed round trip and filtered the reverse direction'
} finally {
    if (!$desktop.HasExited) {
        [void]$desktop.CloseMainWindow()
        if (!$desktop.WaitForExit(5000)) { $desktop.Kill() }
    }
}
