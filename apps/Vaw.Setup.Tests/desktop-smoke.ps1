# Validate the packaged Control Center workflow using Windows UI Automation.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PackageRoot,
    [switch]$AdjustSelection,
    [switch]$Management
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$package = (Get-Item -LiteralPath $PackageRoot).FullName
$fixture = [IO.Directory]::CreateTempSubdirectory('vaw-setup-ui-flow-')
$runtime = Join-Path $fixture.FullName 'vaw'
Copy-Item -LiteralPath (Join-Path $package 'runtime') -Destination $runtime -Recurse
$project = [IO.Directory]::CreateDirectory((Join-Path $fixture.FullName 'UI Project'))
& git -C $project.FullName init --quiet
if ($LASTEXITCODE) { throw 'Fixture Git initialization failed.' }
if ($AdjustSelection) {
    & git -C $project.FullName remote add origin 'https://example.invalid/vaw/setup-smoke.git'
    if ($LASTEXITCODE) { throw 'Fixture Git remote setup failed.' }
}

$start = [Diagnostics.ProcessStartInfo]::new((Join-Path $package 'Vaw.Setup.exe'))
$start.WorkingDirectory = $runtime
$start.UseShellExecute = $false
$start.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
# Pin the test runtime even when the package is staged inside a live checkout.
$settings = $fixture.CreateSubdirectory('settings')
[IO.File]::WriteAllText((Join-Path $settings.FullName 'settings.json'), (@{ Root = $runtime } | ConvertTo-Json))
$start.Environment['VAW_SETUP_SETTINGS_DIR'] = $settings.FullName
$start.Environment['LOCALAPPDATA'] = Join-Path $fixture.FullName 'local-app-data'
$gitCommand = Get-Command git -CommandType Application | Select-Object -First 1
$start.Environment['PATH'] = (Split-Path -Parent $gitCommand.Source) + [IO.Path]::PathSeparator + (Join-Path $env:SystemRoot 'System32')
if ($Management) {
    $seed = & (Join-Path $package 'powershell/pwsh.exe') -NoProfile -File (Join-Path $runtime 'Activate.ps1') `
        -Type Project -Root $project.FullName -RegisterOnly -ActivationId 'ui-management' | ConvertFrom-Json
    if ($seed.resolution.status -ne 'resolved') { throw "Unable to register the test project." }
}
$desktop = [Diagnostics.Process]::Start($start)
# MainWindowHandle can be zero on an isolated desktop. Match only our shell.
$shellCondition = [Windows.Automation.AndCondition]::new(
    [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty, $desktop.Id),
    [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, 'VAW Control Center'))

function Find-Control([string]$Name, [int]$Seconds = 32, $ControlType) {
    $deadline = [DateTime]::UtcNow.AddSeconds($Seconds)
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $Name)
    if ($ControlType) {
        $typeFilter = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, $ControlType)
        $condition = [Windows.Automation.AndCondition]::new($condition, $typeFilter)
    }
    do {
        $desktop.Refresh()
        if ($desktop.HasExited) { throw "The app exited: $($desktop.ExitCode)" }
        $window = [Windows.Automation.AutomationElement]::RootElement.FindFirst([Windows.Automation.TreeScope]::Children, $shellCondition)
        if ($window) {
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
    (Find-Control $Name -ControlType ([Windows.Automation.ControlType]::Button)).GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
}

function Assert-MainPlan {
    $profile = Find-Control 'managed-project · Revision 1'
    $codex = Find-Control 'Codex planned skills. project-binding, void-baseline, void-baseline-propagation, void-campaigns, void-documentation, void-package-validation, void-premises, void-validation-workspace, void-versioning, void-workflow, void-workspace-cleanup, void-worktree-release'
    $claude = Find-Control 'Claude planned skills. project-binding, void-baseline, void-baseline-propagation, void-campaigns, void-documentation, void-package-validation, void-premises, void-validation-workspace, void-versioning, void-workflow, void-workspace-cleanup, void-worktree-release'
    $review = Find-Control 'Review installation'
    if (@($profile, $codex, $claude, $review).Current.IsOffscreen -contains $true) {
        throw 'The discovered profile, both skill lists and Review must be on the main screen.'
    }
    $details = (Find-Control 'View details').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
    if ($details.Current.ExpandCollapseState -ne [Windows.Automation.ExpandCollapseState]::Collapsed) {
        throw 'The catalog and settings must start collapsed.'
    }
}

function Select-ControlCenterPage([string]$Name) {
    $element = Find-Control $Name -ControlType ([Windows.Automation.ControlType]::ListItem)
    $element.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
}

function Find-PolicyDialogControl([string]$Name) {
    $deadline = [DateTime]::UtcNow.AddSeconds(35)
    $process = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty, $desktop.Id)
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $Name)
    do {
        $windows = [Windows.Automation.AutomationElement]::RootElement.FindAll([Windows.Automation.TreeScope]::Children, $process)
        foreach ($dialog in $windows) {
            $control = $dialog.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
            if ($control -and $control.Current.IsEnabled) { return $control }
        }
        Start-Sleep -Milliseconds 200
    } until ([DateTime]::UtcNow -ge $deadline)
    throw "Did not find policy control '$Name'."
}

try {
    # Wait for the initial Installations page and runtime discovery before switching pages.
    $null = Find-Control 'Filter installations'
    if ($Management) {
        Select-ControlCenterPage 'Installations'
        $null = Find-Control 'Policies'
        $null = Find-Control 'Hide skills'
        $null = Find-Control 'Uninstall'
        $null = Find-Control 'Permanent uninstall'
        Invoke-Button 'Administration'
        $null = Find-PolicyDialogControl 'Edit profile'
        $adminPolicy = Find-PolicyDialogControl 'Policies'
        $adminPolicy.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        $field = Find-PolicyDialogControl 'Prevent uninstall and governance removal'
        $field.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Toggle()
        $save = Find-PolicyDialogControl 'Save policies'
        $save.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        $null = Find-Control 'Policies'
        $index = Get-Content -LiteralPath (Join-Path $runtime 'registry/activations.json') -Raw | ConvertFrom-Json
        if ('protectRemoval' -cnotin $index.activations.'ui-management'.ownerPolicy) { throw 'Policy was not saved.' }
        Select-ControlCenterPage 'Activity'
        $null = Find-Control 'Setup   ·   Save policy'
        Select-ControlCenterPage 'MCP'
        $null = Find-Control 'Local MCP server'
        $null = Find-Control 'Verify MCP tools'
        $null = Find-Control 'Pairings and traffic'
        $access = (Find-Control 'Allow bridge').GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern)
        if ($access.Current.ToggleState -ne [Windows.Automation.ToggleState]::Off) { throw 'Unexpected bridge access.' }
        $access.Toggle()
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        do {
            Start-Sleep -Milliseconds 300
            $access = (Find-Control 'Allow bridge').GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern)
        } until ($access.Current.ToggleState -eq [Windows.Automation.ToggleState]::On -or [DateTime]::UtcNow -gt $deadline)
        if ($access.Current.ToggleState -ne [Windows.Automation.ToggleState]::On) { throw 'Bridge scope was not enabled.' }
        $access.Toggle()
        Select-ControlCenterPage 'Activity'
        $null = Find-Control 'Setup   ·   Turn off bridge'
        'PASS: installed controls, persisted policy, visible activity and per-project bridge on/off'
        return
    }
    Select-ControlCenterPage 'Setup'
    $field = Find-Control 'Project or workspace path'
    $field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($project.FullName)
    Invoke-Button 'Discover'
    if ($AdjustSelection) { Invoke-Button 'Use local profile' }
    Assert-MainPlan
    if ($AdjustSelection) {
        $details = (Find-Control 'View details').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
        $details.Expand()
        (Find-Control 'Paths and binding').GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        $null = Find-Control 'Profile ID'
        (Find-Control 'Skills').GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        $versioning = 'void-versioning  ·  codex'
        $toggle = (Find-Control $versioning).GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern)
        if ($toggle.Current.ToggleState -ne [Windows.Automation.ToggleState]::On) { throw 'Eligible skills must start enabled.' }
        $toggle.Toggle()
        $null = Find-Control 'Codex planned skills. project-binding, void-baseline, void-baseline-propagation, void-campaigns, void-documentation, void-package-validation, void-premises, void-validation-workspace, void-workflow, void-workspace-cleanup, void-worktree-release'
        $null = Find-Control 'Claude planned skills. project-binding, void-baseline, void-baseline-propagation, void-campaigns, void-documentation, void-package-validation, void-premises, void-validation-workspace, void-versioning, void-workflow, void-workspace-cleanup, void-worktree-release'
        Invoke-Button 'Discover'
        $null = Find-Control 'Codex planned skills. project-binding, void-baseline, void-baseline-propagation, void-campaigns, void-documentation, void-package-validation, void-premises, void-validation-workspace, void-workflow, void-workspace-cleanup, void-worktree-release'
        $details.Expand()
        (Find-Control 'Skills').GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        $toggle = (Find-Control $versioning).GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern)
        if ($toggle.Current.ToggleState -ne [Windows.Automation.ToggleState]::Off) { throw 'Rediscovery must preserve a disabled skill.' }
        $toggle.Toggle()
        $null = Find-Control 'Codex planned skills. project-binding, void-baseline, void-baseline-propagation, void-campaigns, void-documentation, void-package-validation, void-premises, void-validation-workspace, void-versioning, void-workflow, void-workspace-cleanup, void-worktree-release'
    }
    Invoke-Button 'Review installation'
    $apply = Find-Control 'Apply installation'
    if (Test-Path -LiteralPath (Join-Path $project.FullName '.governance')) { throw 'Discovery and review must be read-only.' }
    $apply.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    $deadline = [DateTime]::UtcNow.AddSeconds(55)
    $receiptPath = Join-Path $project.FullName '.governance/state/project-setup.json'
    do {
        Start-Sleep -Milliseconds 350
        if (Test-Path -LiteralPath $receiptPath) {
            try { $receipt = [IO.File]::ReadAllText($receiptPath) | ConvertFrom-Json }
            catch [IO.IOException] { continue }
        }
    } until ($receipt.status -eq 'completed' -or [DateTime]::UtcNow -ge $deadline)
    if ($receipt.status -ne 'completed' -or $receipt.adapters.codex.status -ne 'validated' -or $receipt.adapters.claude.status -ne 'validated') {
        throw 'The desktop flow did not validate both adapters.'
    }
    if ($receipt.capabilities.id -cnotcontains 'versioning') { throw 'Selecting the skill did not install the versioning capability.' }
    if ($receipt.bindingKind -cne 'local') { throw 'The selected local profile was not preserved through review and apply.' }
    if ($AdjustSelection) {
        'PASS: settings and catalog under View details, discovery summary updates, rediscovery preserves edits, and both packages validate'
    } else {
        'PASS: visible profile and adapter skills, followed by Review and Apply without opening View details'
    }
} finally {
    if (!$desktop.HasExited) {
        [void]$desktop.CloseMainWindow()
        if (!$desktop.WaitForExit(5000)) { $desktop.Kill() }
    }
}
