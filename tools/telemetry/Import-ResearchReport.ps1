#Requires -Version 7.0
<#
.SYNOPSIS
Copies a standalone VAW telemetry snapshot into a local dashboard.
.EXAMPLE
./tools/telemetry/Import-ResearchReport.ps1 -Path $dashboard -SourcePath $report -RunKey pilot-01
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][string]$SourcePath,
    [Parameter(Mandatory)][string]$RunKey
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Dashboard.ps1"
$files = Get-DashboardFiles $Path $RunKey
$html = Get-Content -LiteralPath $SourcePath -Raw
$slot = [regex]::Match($html, '<script type="application/json" id="snapshot">(.+?)</script>')
if (!$slot.Success) { throw 'Expected a standalone telemetry report.' }
Save-DashboardRun $files $slot.Groups[1].Value -Import
