[CmdletBinding()]
param(
    # Only Plan exists. Quarantine, restore, and purge each need the owner's own authorization first.
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('plan')]
    [string]$Action,
    [string]$PolicyPath,
    [string]$StoreRoot,
    [string]$DataRoot,
    [string[]]$Name = @(),
    # Persisting a plan is an explicit request; the file must not exist and its folder must.
    [string]$OutFile
)

$ErrorActionPreference = 'Stop'
$runtimeRoot = Join-Path $PSScriptRoot 'runtime'
$infrastructureRoot = if (Test-Path -LiteralPath $runtimeRoot -PathType Container) {
    $runtimeRoot
}
else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
Import-Module (Join-Path $infrastructureRoot 'src\VoidAgent.Cleanup\VoidAgent.Cleanup.psm1') -Force

try {
    $parameters = @{ Name = $Name }
    if ($PolicyPath) { $parameters.PolicyPath = $PolicyPath }
    if ($StoreRoot) { $parameters.StoreRoot = $StoreRoot }
    if ($DataRoot) { $parameters.DataRoot = $DataRoot }
    $plan = Get-VoidAgentCleanupPlan @parameters
    $json = $plan | ConvertTo-Json -Depth 12
    if ($OutFile) {
        $target = [IO.Path]::GetFullPath($OutFile)
        if (Test-Path -LiteralPath $target) { throw "Refusing to overwrite '$target'." }
        if (-not (Test-Path -LiteralPath (Split-Path -Parent $target) -PathType Container)) {
            throw "The folder of '$target' does not exist; plan creates no folder."
        }
        [IO.File]::WriteAllText($target, $json + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    }
    $json
    exit 0
}
catch {
    [pscustomobject]@{ status = 'error'; message = $_.Exception.Message } | ConvertTo-Json -Depth 4
    exit 1
}
