[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('status','capture','approve','activate','register','retire','sync','invoke','verify','propagate')][string]$Action,
    [Parameter(Mandatory)][string]$PolicyPath,
    [Parameter(Mandatory)][string]$LocationsPath,
    [string]$CandidatePath,
    [string]$SnapshotId,
    [string]$ApprovalReference,
    [long]$ExpectedGeneration,
    [string]$Reason,
    [string]$WorkspacePath,
    [string]$WorkspaceId,
    [string]$Operation,
    [string]$ArgumentsPath,
    [string]$ExpectedSnapshotId,
    [ValidateRange(0,10000)][int]$LockTimeoutMilliseconds=10000,
    [string]$PlanPath,
    [string]$PlanSha256
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

try {
    $runtimeRoot = Join-Path $PSScriptRoot 'runtime'
    if (Test-Path -LiteralPath $runtimeRoot -PathType Container) {
        $manifestPath = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\void-package.json'))
        $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        $capability = @($manifest.capabilities | Where-Object { $_.id -ceq 'baseline-management' -and $_.version -ceq '1' })
        if ($capability.Count -ne 1) { throw 'baseline_capability_not_selected: this installed profile does not select baseline-management/1.' }
        if ($Action -ceq 'propagate' -and @($manifest.capabilities | Where-Object { $_.id -ceq 'baseline-propagation' -and $_.version -ceq '1' }).Count -ne 1) { throw 'baseline_propagation_capability_not_selected: this installed profile does not select baseline-propagation/1.' }
    }
    else { $runtimeRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
    Import-Module (Join-Path $runtimeRoot 'src/VoidAgent.Baseline/VoidAgent.Baseline.psm1') -Force
    $common = @{PolicyPath=$PolicyPath;LocationsPath=$LocationsPath}
    $required = switch ($Action) {
        'capture' { @('CandidatePath') }
        'approve' { @('SnapshotId','ApprovalReference') }
        'activate' { @('SnapshotId','ExpectedGeneration','Reason') }
        'register' { @('WorkspacePath') }
        'retire' { @('WorkspaceId','Reason') }
        'sync' { @('WorkspaceId') }
        'invoke' { @('WorkspaceId','Operation') }
        'verify' { @('SnapshotId') }
        'propagate' { @('PlanPath','PlanSha256','ExpectedGeneration') }
        default { @() }
    }
    foreach ($name in $required) {
        if (-not $PSBoundParameters.ContainsKey($name) -or ($name -ne 'ExpectedGeneration' -and [string]::IsNullOrWhiteSpace([string]$PSBoundParameters[$name]))) { throw "baseline_argument_required: $name" }
    }
    $guard = @{LockTimeoutMilliseconds=$LockTimeoutMilliseconds}
    if ($PSBoundParameters.ContainsKey('ExpectedGeneration')) { $guard.ExpectedGeneration=$ExpectedGeneration }
    if ($PSBoundParameters.ContainsKey('ExpectedSnapshotId')) { $guard.ExpectedSnapshotId=$ExpectedSnapshotId }
    $propagation = @{}
    if ($PSBoundParameters.ContainsKey('SnapshotId')) { $propagation.SnapshotId=$SnapshotId }
    if ($PSBoundParameters.ContainsKey('Reason')) { $propagation.Reason=$Reason }
    $result = switch ($Action) {
        'status' { Get-VoidAgentBaseline @common }
        'capture' { New-VoidAgentBaselineSnapshot @common -CandidatePath $CandidatePath }
        'approve' { Approve-VoidAgentBaseline @common -SnapshotId $SnapshotId -ApprovalReference $ApprovalReference }
        'activate' { Set-VoidAgentBaseline @common -SnapshotId $SnapshotId -ExpectedGeneration $ExpectedGeneration -Reason $Reason }
        'register' { Register-VoidAgentBaselineWorkspace @common -WorkspacePath $WorkspacePath }
        'retire' { Disable-VoidAgentBaselineWorkspace @common -WorkspaceId $WorkspaceId -Reason $Reason }
        'sync' { Sync-VoidAgentBaselineWorkspace @common @guard -WorkspaceId $WorkspaceId }
        'invoke' { Invoke-VoidAgentBaselineOperation @common @guard -WorkspaceId $WorkspaceId -Operation $Operation -ArgumentsPath $ArgumentsPath }
        'verify' { Test-VoidAgentBaselineSnapshot @common -SnapshotId $SnapshotId }
        'propagate' { Invoke-VoidAgentBaselinePropagation @common @propagation -PlanPath $PlanPath -PlanSha256 $PlanSha256 -ExpectedGeneration $ExpectedGeneration }
    }
    $result | ConvertTo-Json -Depth 64
    if ($result.status -in @('failed','blocked','superseded','policy-changed','incomplete','deferred')) { exit 1 }
    exit 0
}
catch {
    @{status='error';message=$_.Exception.Message} | ConvertTo-Json -Depth 5
    exit 1
}
