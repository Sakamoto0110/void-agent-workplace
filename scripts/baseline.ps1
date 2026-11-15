[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('status','capture','approve','activate','register','sync','invoke','verify')][string]$Action,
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
    [string]$ArgumentsPath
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
    }
    else { $runtimeRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')) }
    Import-Module (Join-Path $runtimeRoot 'src/VoidAgent.Baseline/VoidAgent.Baseline.psm1') -Force
    $common = @{PolicyPath=$PolicyPath;LocationsPath=$LocationsPath}
    $required = switch ($Action) {
        'capture' { @('CandidatePath') }
        'approve' { @('SnapshotId','ApprovalReference') }
        'activate' { @('SnapshotId','ExpectedGeneration','Reason') }
        'register' { @('WorkspacePath') }
        'sync' { @('WorkspaceId') }
        'invoke' { @('WorkspaceId','Operation') }
        'verify' { @('SnapshotId') }
        default { @() }
    }
    foreach ($name in $required) {
        if (-not $PSBoundParameters.ContainsKey($name) -or ($name -ne 'ExpectedGeneration' -and [string]::IsNullOrWhiteSpace([string]$PSBoundParameters[$name]))) { throw "baseline_argument_required: $name" }
    }
    $result = switch ($Action) {
        'status' { Get-VoidAgentBaseline @common }
        'capture' { New-VoidAgentBaselineSnapshot @common -CandidatePath $CandidatePath }
        'approve' { Approve-VoidAgentBaseline @common -SnapshotId $SnapshotId -ApprovalReference $ApprovalReference }
        'activate' { Set-VoidAgentBaseline @common -SnapshotId $SnapshotId -ExpectedGeneration $ExpectedGeneration -Reason $Reason }
        'register' { Register-VoidAgentBaselineWorkspace @common -WorkspacePath $WorkspacePath }
        'sync' { Sync-VoidAgentBaselineWorkspace @common -WorkspaceId $WorkspaceId }
        'invoke' { Invoke-VoidAgentBaselineOperation @common -WorkspaceId $WorkspaceId -Operation $Operation -ArgumentsPath $ArgumentsPath }
        'verify' { Test-VoidAgentBaselineSnapshot @common -SnapshotId $SnapshotId }
    }
    $result | ConvertTo-Json -Depth 64
    if ($result.status -in @('failed','blocked','superseded','policy-changed')) { exit 1 }
    exit 0
}
catch {
    @{status='error';message=$_.Exception.Message} | ConvertTo-Json -Depth 5
    exit 1
}
