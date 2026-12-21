#Requires -Version 7.2
<#
.SYNOPSIS
Refreshes one existing Codex turn. Optional polling ends at completion or timeout.
.DESCRIPTION
Use -Dashboard and the original -RunKey when updating a shared report.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][string]$SessionPath,
    [Parameter(Mandatory)][guid]$TurnId,
    [ValidateRange(0,60)][int]$WatchMinutes = 0,
    [switch]$Dashboard,
    [string]$RunKey
)
$ErrorActionPreference = 'Stop'
if ($Dashboard) {
    . "$PSScriptRoot/Dashboard.ps1"
    $files = Get-DashboardFiles $Path $RunKey
} elseif ($RunKey) { throw 'Use -Dashboard with -RunKey.' }
$watch = [Diagnostics.Stopwatch]::StartNew()
do {
    if ($Dashboard) {
        $report = Read-DashboardJson $files.Metrics | ConvertFrom-Json -AsHashtable
    } else {
        $html = Get-Content -LiteralPath $Path -Raw
        $slot = [regex]::Match($html, '<script type="application/json" id="snapshot">(.+?)</script>')
        if (!$slot.Success) { throw 'Expected a VAW telemetry report.' }
        $report = $slot.Groups[1].Value | ConvertFrom-Json -AsHashtable
    }
    $matchesForTurn = @($report.turns | Where-Object { $_.id -ceq $TurnId.ToString() -and $_.client -ceq 'Codex' })
    if ($report.version -ne 1 -or $matchesForTurn.Count -ne 1) { throw 'Expected one matching Codex turn.' }
    $turn = $matchesForTurn[0]
    if ($turn.usage.status -eq 'Complete') { return 'Complete' }
    $usage = & "$PSScriptRoot/Read-CodexUsage.ps1" -Path $SessionPath -TurnId $TurnId
    # Keep the last valid observation if a write was in progress in the session.
    if ($usage.Status -ne 'Unavailable' -and ($usage.Status -ne $turn.usage.status -or
        $usage.Observations -ne $turn.usage.observations)) {
        $update = @{ Id = $turn.id; Client = $turn.client; Revision = $turn.revision; Usage = $usage }
        $target = @{ Path = $Path; Dashboard = $Dashboard; RunKey = $RunKey }
        & "$PSScriptRoot/Write-Report.ps1" @target -RunId $report.run -Turn $update -ObservedAt ([DateTimeOffset]::Now) | Out-Null
    }
    $remaining = 60 * $WatchMinutes - $watch.Elapsed.TotalSeconds
    if ($usage.Status -eq 'Complete' -or $remaining -le 0) { return $usage.Status }
    Start-Sleep -Seconds ([Math]::Min(60.0, $remaining))
} while ($true)
