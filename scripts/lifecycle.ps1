<#
Installation commands for agents (VAW-OPS-R008). Called by vaw.ps1:

  vaw.ps1 pause [-All] [-Id <id>]          refuse changing operations; -All also hides skills (resume stays)
  vaw.ps1 resume [-Id <id>]
  vaw.ps1 check [-RepositoryPath|-WorkspacePath]      full read-only verification
  vaw.ps1 update -Check [-Id <id>]         read-only: what would change, and a check code
  vaw.ps1 update [-CheckId <code>|-Unchecked] [-DestinationRoot <dir>]   prepare and qualify a new generation
  vaw.ps1 update -Apply [-DestinationRoot <dir>]   switch to the prepared generation; restores on failure
  vaw.ps1 rollback [-Id <id>]
  vaw.ps1 uninstall [-IncludeGovernance] [-Apply] [-Id <id>]   preview unless -Apply
  vaw.ps1 relocate -To <folder> [-Apply] [-Id <id>]   move the folder; preview unless -Apply (needs pause -All)
  vaw.ps1 relocate -Undo [-Id <id>]       move it back

Without -Id the installation is the one containing the current directory. Exit codes:
0 done, 1 error, 2 cancelled, 7 update not checked or check stale, 10 update available, 11 update or relocation blocked.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('pause', 'resume', 'check', 'update', 'rollback', 'uninstall', 'relocate')][string]$Verb,
    [ValidatePattern('^[a-z0-9][a-z0-9._-]{0,79}$')][string]$Id,
    [switch]$All,
    [switch]$Check,
    [ValidatePattern('^[0-9a-f]{16}$')][string]$CheckId,
    [switch]$Unchecked,
    [switch]$Apply,
    [switch]$IncludeGovernance,
    [string]$DestinationRoot,
    [string]$ProfilesPath,
    [string]$WorkplacesPath,
    [string]$BindingsPath,
    [string]$RepositoryPath,
    [string]$WorkspacePath,
    [string]$ActivationPath,
    [string]$To,
    [switch]$Undo
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Send($Value, [int]$Code) { $Value | ConvertTo-Json -Depth 12; exit $Code }
function Test-Interactive {
    $commandLine = [Environment]::GetCommandLineArgs()
    return [Environment]::UserInteractive -and -not [Console]::IsInputRedirected -and
        -not ($commandLine | Where-Object { $_ -match '^-noni' })
}

try {
    $bundled = Join-Path $PSScriptRoot 'runtime'
    $installed = Test-Path -LiteralPath $bundled -PathType Container
    if ($installed) {
        $runtime = $bundled
        $infrastructure = [string](Get-Content -LiteralPath (Join-Path $PSScriptRoot '../runtime.json') -Raw | ConvertFrom-Json).sourceRoot
        $command = Join-Path (Split-Path -Parent $PSScriptRoot) 'vaw.ps1'
    } else {
        $runtime = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
        $infrastructure = $runtime
        $command = Join-Path $runtime 'vaw.ps1'
    }
    Import-Module (Join-Path $runtime 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
    $where = if ($WorkspacePath) { $WorkspacePath } elseif ($RepositoryPath) { $RepositoryPath } else { (Get-Location).ProviderPath }
    $scope = @{ InfrastructureRoot = $infrastructure; Path = $where }
    if ($Id) { $scope.Id = $Id }

    switch ($Verb) {
        'pause' { Send (Invoke-VoidAgentPause @scope -All:$All -CommandPath $command) 0 }
        'resume' { Send (Invoke-VoidAgentResume @scope) 0 }
        'check' {
            $arguments = @{ Action = 'status' }
            foreach ($name in 'RepositoryPath', 'WorkspacePath', 'BindingsPath', 'ProfilesPath', 'WorkplacesPath', 'ActivationPath') {
                if ($PSBoundParameters.ContainsKey($name)) { $arguments[$name] = $PSBoundParameters[$name] }
            }
            if ($Id -and !$arguments.ContainsKey('ActivationPath')) {
                $target = Resolve-VoidAgentInstallationTarget @scope
                $arguments.ActivationPath = $target.activationPath
                if ($target.type -ceq 'workspace' -and !$arguments.ContainsKey('WorkspacePath')) { $arguments.WorkspacePath = $target.root }
                elseif (!$arguments.ContainsKey('RepositoryPath')) { $arguments.RepositoryPath = $target.root }
            }
            & (Join-Path $PSScriptRoot 'inspect.ps1') @arguments
            exit $LASTEXITCODE
        }
        'rollback' { Send (Invoke-VoidAgentRollback @scope) 0 }
        'relocate' {
            if ($Undo) { Send (Undo-VoidAgentRelocation @scope) 0 }
            if (!$To) { throw "relocate needs -To <new folder> (or -Undo)." }
            $result = Invoke-VoidAgentRelocation @scope -To $To -Apply:$Apply
            Send $result $(if ($result.status -ceq 'blocked') { 11 } else { 0 })
        }
        'uninstall' {
            $target = Resolve-VoidAgentInstallationTarget @scope
            $action = if ($IncludeGovernance) { 'purge' } else { 'delete' }
            $result = Invoke-VoidAgentActivationLifecycle -InfrastructureRoot $infrastructure -Id $target.id -Action $action -WhatIf:(!$Apply)
            if (!$Apply) { $result['next'] = "Run again with -Apply to uninstall '$($target.id)'." }
            Send $result $(if ($result.status -eq 'cancelled') { 2 } else { 0 })
        }
        'update' {
            $checkArguments = @{} + $scope
            foreach ($name in 'ProfilesPath', 'WorkplacesPath') { if ($PSBoundParameters.ContainsKey($name)) { $checkArguments[$name] = $PSBoundParameters[$name] } }
            if ($Apply) {
                if ($Check -or $CheckId -or $Unchecked) { throw '-Apply switches to an already prepared update; do not combine it with -Check, -CheckId or -Unchecked.' }
                if ((Test-Interactive) -and (Read-Host 'Switch this installation to the prepared generation? [y/N]') -notmatch '^(y|yes|s|sim)$') {
                    Send @{ status = 'cancelled' } 2
                }
                Send (Invoke-VoidAgentUpdateApply @scope -DestinationRoot $DestinationRoot) 0
            }
            $report = Get-VoidAgentUpdateCheck @checkArguments
            if ($Check) {
                $code = @{ up_to_date = 0; update_available = 10; blocked = 11 }[$report.status]
                Send $report $code
            }
            if ($report.status -ceq 'blocked') { Send $report 11 }
            if ($report.status -ceq 'up_to_date') { Send $report 0 }
            if ($installed) { throw "Prepare an update from the VAW source checkout ($infrastructure)." }
            $verified = $CheckId -and $CheckId -ceq $report.checkId
            if (!$verified) {
                $why = if ($CheckId) { 'check_stale' } else { 'not_checked' }
                $message = if ($CheckId) { 'Something changed since that check.' } else { 'This update was not checked.' }
                if (Test-Interactive) {
                    if ((Read-Host "$message Continue anyway? [y/N]") -notmatch '^(y|yes|s|sim)$') { Send @{ status = 'cancelled'; reason = $why } 2 }
                    $Unchecked = $true
                } elseif (!$Unchecked) {
                    Send ([ordered]@{ status = $why; message = "$message Run 'vaw.ps1 update -Check' and pass its -CheckId, or pass -Unchecked to continue deliberately."
                        checkId = $report.checkId }) 7
                }
            }
            if (!$DestinationRoot) {
                $short = $report.to.sourceCommit.Substring(0, [Math]::Min(7, $report.to.sourceCommit.Length))
                $base = Join-Path $infrastructure ".local/deployments/$($report.id)-$($report.to.platformVersion)-$short"
                $DestinationRoot = $base
                for ($n = 2; Test-Path -LiteralPath $DestinationRoot; $n++) { $DestinationRoot = "$base-$n" }
            }
            $prepare = @('-NoProfile', '-NonInteractive', '-File', (Join-Path $PSScriptRoot 'prepare-workplace-update.ps1'),
                '-ActivationPath', (Resolve-VoidAgentInstallationTarget @scope).activationPath, '-DestinationRoot', $DestinationRoot,
                '-ProfilesPath', $report.profilesPath, '-WorkplacesPath', $report.workplacesPath)
            if (!$BindingsPath) {
                # Qualify against a rehearsal copy of the active registry that pins the new workplace revision;
                # the active registry changes only at 'update -Apply'.
                $activeRecord = Get-Content -LiteralPath (Resolve-VoidAgentInstallationTarget @scope).activationPath -Raw | ConvertFrom-Json
                $activeRegistry = [string]$activeRecord.bindingsPath
                $rehearsal = Join-Path $DestinationRoot 'rehearsal-registry'
                New-Item -ItemType Directory -Path $rehearsal -Force | Out-Null
                $BindingsPath = Join-Path $rehearsal 'bindings.json'
                Copy-Item -LiteralPath $activeRegistry -Destination $BindingsPath
                $companion = Join-Path (Split-Path -Parent $activeRegistry) 'workplace-bindings.json'
                if (Test-Path -LiteralPath $companion) { Copy-Item -LiteralPath $companion -Destination (Join-Path $rehearsal 'workplace-bindings.json') }
                Import-Module (Join-Path $runtime 'src/VoidAgent.Workplace/VoidAgent.Workplace.psm1')
                $workplaceId = [string](Get-Content -LiteralPath (Join-Path @($activeRecord.packages)[0] 'void-package.json') -Raw | ConvertFrom-Json).workplace.id
                $definition = Get-Content -LiteralPath (Join-Path $report.workplacesPath "$workplaceId/workplace.json") -Raw | ConvertFrom-Json
                $pinned = Register-VoidAgentWorkplaceBinding -WorkplacePath ([string]$activeRecord.workplacePath) -WorkplaceId $workplaceId `
                    -WorkplaceRevision ([string]$definition.revision) -BindingsPath $BindingsPath -ProfilesPath $report.profilesPath `
                    -WorkplacesPath $report.workplacesPath -Force -Confirm:$false
                if ($pinned.status -notin 'registered', 'already_bound') {
                    Send ([ordered]@{ status = 'error'; message = 'The rehearsal registry could not pin the new workplace revision; the active installation is unchanged.'; registry = $pinned }) 1
                }
            }
            $prepare += @('-BindingsPath', $BindingsPath)
            $output = @(& pwsh @prepare)
            $prepared = ($output -join "`n") | ConvertFrom-Json -AsHashtable
            if ($LASTEXITCODE -ne 0 -or $prepared.status -cne 'prepared') {
                Send ([ordered]@{ status = 'error'; message = 'Preparation failed; the active installation is unchanged.'; preparation = $prepared }) 1
            }
            $manifest = Get-Content -LiteralPath (Join-Path @($prepared.selection.packages)[0] 'void-package.json') -Raw | ConvertFrom-Json
            $update = [ordered]@{ schemaVersion = 1; id = $report.id; workplaceId = [string]$manifest.workplace.id
                checkId = $(if ($verified) { $report.checkId } else { $null }); unchecked = [bool]!$verified
                sourceHead = $report.to.sourceCommit; sourceVersion = $report.to.platformVersion
                profilesPath = $report.profilesPath; workplacesPath = $report.workplacesPath; preparedReceipt = $prepared.receiptPath
                createdAt = [DateTimeOffset]::UtcNow.ToString('o') }
            $update | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $DestinationRoot 'update.json') -Encoding utf8NoBOM
            Send ([ordered]@{ status = 'prepared'; id = $report.id; generation = $DestinationRoot; packages = @($prepared.selection.packages).Count
                platformVersion = $prepared.selection.platformVersion; checked = [bool]$verified
                next = "vaw.ps1 update -Apply -Id $($report.id)" }) 0
        }
    }
}
catch {
    [ordered]@{ status = 'error'; message = $_.Exception.Message } | ConvertTo-Json
    exit 1
}
