[CmdletBinding()]
param(
    # The general deletion sweep stays suspended. Reports are read-only.
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('plan', 'sweep', 'new-item', 'close-item', 'use', 'release', 'identity', 'finish-output', 'package-info', 'prune-receipts')]
    [string]$Action,
    [string]$PolicyPath,
    [string]$StoreRoot,
    [string]$DataRoot,
    # Version 1 plans only: exact paths or entry keys the owner named.
    [string[]]$Name = @(),
    # Persisting a plan is an explicit request; the file must not exist and its folder must.
    [string]$OutFile,
    [string]$WorkRoot,
    [string]$ItemName,
    [string]$Path,
    [string]$By,
    [string]$Task,
    [string]$Purpose,
    [string]$AttemptId,
    [ValidateSet('succeeded', 'failed', 'cancelled')][string]$Outcome,
    [string]$ClosedBy,
    [string]$UseId,
    [ValidateSet('build','publish')][string]$OutputKind,
    [string]$FinalPath,
    [switch]$TemporaryOnly,
    [string]$OutputId,
    [string]$ExpectedSha256,
    [ValidateSet('Temporary','Intermediate','Incremental','Evidence','Recovery','Persistent')][string]$Category,
    [string]$Campaign,
    [string]$FixtureKey,
    [string[]]$Dependencies,
    [string]$EvidencePath,
    [switch]$Preview,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
$runtimeRoot = Join-Path $PSScriptRoot 'runtime'
$infrastructureRoot = if (Test-Path -LiteralPath $runtimeRoot -PathType Container) {
    $runtimeRoot
}
else { [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
Import-Module (Join-Path $infrastructureRoot 'src\VoidAgent.Cleanup\VoidAgent.Cleanup.psm1') -Force

try {
    if (($OutputKind -or $Action -in @('finish-output','package-info','prune-receipts')) -and (Test-Path -LiteralPath $runtimeRoot -PathType Container)) {
        $manifest = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '../../void-package.json') | ConvertFrom-Json
        if (@($manifest.capabilities | Where-Object { $_.id -ceq 'workspace-cleanup' -and $_.version -ceq '2' }).Count -ne 1) {
            throw 'The installed profile does not select workspace-cleanup/2.'
        }
    }
    if ($OutFile -and $Action -cne 'plan') { throw 'OutFile persists plans only.' }
    if (($Apply -or $Preview) -and $Action -notin 'finish-output','prune-receipts') { throw 'Apply and Preview only apply to finish-output and prune-receipts.' }
    if ($Apply -and $Preview) { throw 'Select Apply or Preview.' }
    $roots = @{}
    if ($PolicyPath) { $roots.PolicyPath = $PolicyPath }
    if ($StoreRoot) { $roots.StoreRoot = $StoreRoot }
    if ($DataRoot) { $roots.DataRoot = $DataRoot }
    $result = switch ($Action) {
        'plan' {
            if ((Get-VoidAgentCleanupPolicyVersion @roots) -eq 2) { Get-VoidAgentCleanupReport @roots }
            else { Get-VoidAgentCleanupPlan @roots -Name $Name }
        }
        'sweep' {
            if ((Get-VoidAgentCleanupPolicyVersion @roots) -ne 2) { throw 'sweep needs a version 2 cleanup policy.' }
            Invoke-VoidAgentCleanupSweep @roots
        }
        'new-item' {
            $parameters = @{ WorkRoot = $WorkRoot; Name = $ItemName; By = $By; Task = $Task; Purpose = $Purpose } + $roots
            foreach ($option in 'OutputKind','FinalPath','TemporaryOnly','AttemptId','Category','FixtureKey','Campaign','Dependencies') {
                if ($PSBoundParameters.ContainsKey($option)) { $parameters[$option] = $PSBoundParameters[$option] }
            }
            New-VoidAgentCleanupItem @parameters
        }
        'close-item' {
            $parameters = @{ Path = $Path; Outcome = $Outcome }
            if ($ClosedBy) { $parameters.ClosedBy = $ClosedBy }
            Close-VoidAgentCleanupItem @parameters @roots
        }
        'use' { Add-VoidAgentCleanupUse @roots -Path $Path -By $By -Task $Task -Purpose $Purpose }
        'release' { Remove-VoidAgentCleanupUse @roots -Path $Path -UseId $UseId }
        'prune-receipts' { Invoke-VoidAgentReceiptMaintenance @roots -Apply:$Apply }
        'finish-output' {
            $options = @{}
            foreach ($option in 'ExpectedSha256','By','Task','EvidencePath','Apply','Preview') {
                if ($PSBoundParameters.ContainsKey($option)) { $options[$option] = $PSBoundParameters[$option] }
            }
            Complete-VoidAgentBuildOutput @roots -Path $Path -OutputId $OutputId -Outcome $Outcome @options
        }
        'package-info' { Get-VoidAgentPackageProof -Path $Path }
        'identity' { Get-VoidAgentCleanupIdentity -Path $Path }
    }
    $json = $result | ConvertTo-Json -Depth 12
    if ($OutFile) {
        $target = [IO.Path]::GetFullPath($OutFile)
        if (Test-Path -LiteralPath $target) { throw "Refusing to overwrite '$target'." }
        if (-not (Test-Path -LiteralPath (Split-Path -Parent $target) -PathType Container)) {
            throw "The folder of '$target' does not exist; plan creates no folder."
        }
        [IO.File]::WriteAllText($target, $json + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    }
    $json
    $status = if ($result.PSObject.Properties.Name -contains 'status') { [string]$result.status } else { '' }
    exit $(if ($status -in @('locked', 'unavailable')) { 1 } else { 0 })
}
catch {
    [pscustomobject]@{ status = 'error'; message = $_.Exception.Message } | ConvertTo-Json -Depth 4
    exit 1
}
