#Requires -Version 7.3
# Offline cutover only. Preserve an interrupted transition under the same pause.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('apply','rollback','verify')][string]$Action,
    [Parameter(Mandatory)][guid]$Operation,
    [string]$RuntimeRoot = [IO.Path]::GetFullPath("$PSScriptRoot/../.."),
    [switch]$InitializeEmpty,
    [guid]$MaintenanceId = $Operation,
    $MaintenanceLease
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Invoke-Instance.ps1"
if ($Operation -eq [guid]::Empty -or ($InitializeEmpty -and $Action -ne 'apply')) { throw 'Invalid transition arguments.' }
$root = (Resolve-Path -LiteralPath $RuntimeRoot).ProviderPath
$controller = "$PSScriptRoot/../bridge-storage/integrate.py"
$owned = $null -eq $MaintenanceLease
if ($owned) { $MaintenanceLease = Enter-VawBridgeMaintenance -RuntimeRoot $root -Operation $MaintenanceId -IfIdle }
try {
    $params = @{RuntimeRoot=$root; Lease=$MaintenanceLease}
    $plan = Resolve-VawDatabasePlan -RuntimeRoot $root -InstallationId global
    $owners = @('global') + @($plan.routes | Where-Object { !$_.parentId } | ForEach-Object { $_.id })
    if ($MaintenanceLease.Operation -ne $MaintenanceId -or $owners.Length -le 1) { throw 'Invalid Bridge lease or missing owners.' }
    $null = Invoke-VawInstance @params -Action check -InstallationId global
    $journal = Join-Path $root "recovery/bridge-$Operation/integration.json"
    if ($Action -eq 'apply' -and !(Test-Path -LiteralPath $journal)) {
        foreach ($id in $owners) {
            $localPlan = Resolve-VawDatabasePlan -RuntimeRoot $root -InstallationId $id
            Confirm-VawPrivateStorage -Parent ([IO.Path]::GetDirectoryName($localPlan.directory))
            if ($id -ne 'global') { $null = Invoke-VawInstance @params -Action check -InstallationId $id }
        }
    }
    $options = @('--lease',$MaintenanceId.ToString())
    if ($InitializeEmpty) { $options += '--initialize-empty' }
    $result = python -B $controller $Action.ToLowerInvariant() $root $Operation @options
    if ($LASTEXITCODE) { throw 'Storage transition stopped. Keep the pause and inspect the migration journal.' }
    if ($Action -eq 'apply') {
        $null = python -B $controller verify $root $Operation --lease $MaintenanceId
        if ($LASTEXITCODE) { throw 'Integrated storage verification failed.' }
    }
    foreach ($id in $owners) { $null = Invoke-VawInstance @params -Action check -InstallationId $id }
    if ($owned) { Exit-VawBridgeMaintenance -Lease $MaintenanceLease -Operation $MaintenanceId }
    $result | ConvertFrom-Json
} finally {
    if ($owned) { $MaintenanceLease.Stream.Dispose() }
}
