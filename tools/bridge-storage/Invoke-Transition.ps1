#Requires -Version 7.2
<#
.SYNOPSIS
Own the offline maintenance barrier for an isolated Bridge migration rehearsal.
.DESCRIPTION
An interrupted call keeps the pause. Repeat the same operation and lease to
resume. A rollback after release needs a fresh lease and the original operation.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('apply','rollback')][string]$Action,
    [Parameter(Mandatory)][string]$RuntimeRoot,
    [Parameter(Mandatory)][string]$Plan,
    [Parameter(Mandatory)][guid]$Operation,
    [guid]$Lease = $Operation,
    [ValidateRange(0,10000)][int]$StopAfter = 0,
    [string]$Python = 'python'
)
$ErrorActionPreference = 'Stop'
$runtime = (Resolve-Path -LiteralPath $RuntimeRoot).ProviderPath
$planPath = (Resolve-Path -LiteralPath $Plan).ProviderPath
$repo = (Resolve-Path -LiteralPath "$PSScriptRoot/../..").ProviderPath
if ($runtime -eq $repo -or !(Test-Path -LiteralPath "$runtime/bridge-rehearsal.flag" -PathType Leaf)) {
    throw 'Select an isolated runtime copy marked with bridge-rehearsal.flag.'
}
# Read the plan locally and reject real project locations before pausing.
$common = [IO.Directory]::GetParent($runtime).FullName
$sandbox = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$child = [IO.Path]::GetRelativePath($sandbox,$common)
if ($child -eq '.' -or $child.StartsWith('..') -or [IO.Path]::IsPathFullyQualified($child)) {
    throw 'Rehearse only under a temporary test directory.'
}
$owners = (Get-Content -LiteralPath $planPath -Raw | ConvertFrom-Json).installations
foreach ($owner in $owners) {
    foreach ($path in @($owner.root) + @($owner.projects)) {
        $relative = [IO.Path]::GetRelativePath($common, $path)
        if ($relative.StartsWith('..') -or [IO.Path]::IsPathFullyQualified($relative) -or $relative -eq '.') {
            throw 'Every output must belong to the same disposable fixture.'
        }
    }
}
. "$repo/scripts/bridge-maintenance.ps1"
$barrier = Enter-VawBridgeMaintenance -RuntimeRoot $runtime -Operation $Lease
try {
    $options = @('-B', "$PSScriptRoot/migrate.py", $Action.ToLowerInvariant(), '--runtime', $runtime,
        '--plan', $planPath, '--operation', $Operation.ToString(), '--lease', $Lease.ToString())
    if ($StopAfter) { $options += @('--stop-after', $StopAfter) }
    $result = & $Python @options
    if ($LASTEXITCODE -eq 3 -and $StopAfter) { $result; exit 3 }
    if ($LASTEXITCODE) { throw 'Storage transition stopped. The maintenance pause remains in effect.' }
    Exit-VawBridgeMaintenance -Lease $barrier -Operation $Lease
    $result
} finally {
    $barrier.Stream.Dispose()
}
