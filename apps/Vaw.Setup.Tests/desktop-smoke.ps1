# Validate the packaged desktop workflow using Windows UI Automation.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$PackageRoot)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$package = (Get-Item -LiteralPath $PackageRoot).FullName
$fixture = [IO.Directory]::CreateTempSubdirectory('vaw-setup-ui-flow-')
$runtime = Join-Path $fixture.FullName 'vaw'
Copy-Item -LiteralPath (Join-Path $package 'runtime') -Destination $runtime -Recurse
$project = [IO.Directory]::CreateDirectory((Join-Path $fixture.FullName 'UI Project'))
& git -C $project.FullName init --quiet
if ($LASTEXITCODE) { throw 'Fixture Git initialization failed.' }
& git -C $project.FullName remote add origin 'https://example.invalid/vaw/setup-smoke.git'
if ($LASTEXITCODE) { throw 'Fixture Git remote setup failed.' }

$start = [Diagnostics.ProcessStartInfo]::new((Join-Path $package 'Vaw.Setup.exe'))
$start.WorkingDirectory = $runtime
$start.UseShellExecute = $false
$start.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
$start.Environment['VAW_SETUP_SETTINGS_DIR'] = Join-Path $fixture.FullName 'settings'
$gitCommand = Get-Command git -CommandType Application | Select-Object -First 1
$start.Environment['PATH'] = (Split-Path -Parent $gitCommand.Source) + [IO.Path]::PathSeparator + (Join-Path $env:SystemRoot 'System32')
$desktop = [Diagnostics.Process]::Start($start)

function Find-Control([string]$Name, [int]$Seconds = 32) {
    $deadline = [DateTime]::UtcNow.AddSeconds($Seconds)
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $Name)
    do {
        $desktop.Refresh()
        if ($desktop.HasExited) { throw "The app exited: $($desktop.ExitCode)" }
        if ($desktop.MainWindowHandle -ne 0) {
            $window = [Windows.Automation.AutomationElement]::FromHandle($desktop.MainWindowHandle)
            $element = $window.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
            if ($element -and $element.Current.IsEnabled) { return $element }
        }
        Start-Sleep -Milliseconds 250
    } until ([DateTime]::UtcNow -ge $deadline)
    $headings = if ($window) {
        $window.FindAll([Windows.Automation.TreeScope]::Descendants, [Windows.Automation.Condition]::TrueCondition) |
            ForEach-Object { $_.Current.Name } | Where-Object { $_ } | Select-Object -Unique
    }
    throw "Could not find an enabled '$Name' control. Window controls: $($headings -join ' · ')"
}

function Invoke-Button([string]$Name) {
    (Find-Control $Name).GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
}

try {
    $field = Find-Control 'Project or workspace path'
    $field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($project.FullName)
    Invoke-Button 'Discover'
    Invoke-Button 'Use local profile'
    (Find-Control 'Skills').GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    $versioning = 'void-versioning  ·  codex'
    $toggle = (Find-Control $versioning).GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern)
    if ($toggle.Current.ToggleState -ne [Windows.Automation.ToggleState]::On) { throw 'Eligible skills must start enabled.' }
    $toggle.Toggle()
    Invoke-Button 'Discover'
    $toggle = (Find-Control $versioning).GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern)
    if ($toggle.Current.ToggleState -ne [Windows.Automation.ToggleState]::Off) { throw 'Rediscovery must preserve a disabled skill.' }
    $toggle.Toggle()
    Invoke-Button 'Review installation'
    Invoke-Button 'Apply installation'
    $deadline = [DateTime]::UtcNow.AddSeconds(55)
    $receiptPath = Join-Path $project.FullName '.governance/.local/project-setup.json'
    do {
        Start-Sleep -Milliseconds 350
        $receipt = if (Test-Path -LiteralPath $receiptPath) { Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json }
    } until ($receipt.status -eq 'completed' -or [DateTime]::UtcNow -ge $deadline)
    if ($receipt.status -ne 'completed' -or $receipt.adapters.codex.status -ne 'validated' -or $receipt.adapters.claude.status -ne 'validated') {
        throw 'The desktop flow did not validate both adapters.'
    }
    if ($receipt.capabilities.id -cnotcontains 'versioning') { throw 'Selecting the skill did not install the versioning capability.' }
    if ($receipt.bindingKind -cne 'local') { throw 'The selected local profile was not preserved through review and apply.' }
    'PASS: WPF remote profile recovery, discovery, installation review and validated Codex / Claude adapters'
} finally {
    if (!$desktop.HasExited) {
        [void]$desktop.CloseMainWindow()
        if (!$desktop.WaitForExit(5000)) { $desktop.Kill() }
    }
}
