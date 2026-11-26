[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('skills', 'baseline', 'installation')][string]$Command,
    [Parameter(Mandatory = $true, Position = 1)]
    [ValidateSet('list', 'show', 'status', 'capture', 'approve', 'activate', 'register', 'sync', 'invoke', 'verify', 'propagate')]
    [string]$Action,
    [Parameter(Position = 2)][string]$Name,
    [ValidateSet('codex', 'claude')][string]$Agent,
    [string]$RepositoryPath = (Get-Location).Path,
    [string]$BindingsPath,
    [string]$ProfilesPath,
    [switch]$Json,
    [string]$PolicyPath,
    [string]$LocationsPath,
    [string]$CandidatePath,
    [string]$SnapshotId,
    [string]$ApprovalReference,
    [ValidateRange(0, [long]::MaxValue)][long]$ExpectedGeneration,
    [string]$Reason,
    [string]$WorkspacePath,
    [string]$WorkspaceId,
    [string]$Operation,
    [string]$ArgumentsPath,
    [string]$PlanPath,
    [string]$PlanSha256,
    [string]$ExpectedSnapshotId,
    [ValidateRange(0, 10000)][int]$LockTimeoutMilliseconds,
    [string]$InfrastructureRoot,
    [string]$ActivationPath,
    [ValidateSet('references', 'packages', 'registry', 'tree')][string]$Detail,
    [string]$IfNotChanged
)

$ErrorActionPreference = 'Stop'
try {
    $allowed = if ($Command -eq 'skills') {
        @('Action', 'Name', 'Agent', 'RepositoryPath', 'BindingsPath', 'ProfilesPath', 'Json')
    }
    elseif ($Command -eq 'installation') {
        @('Action', 'InfrastructureRoot', 'ActivationPath', 'Detail', 'IfNotChanged')
    }
    else {
        @('Action', 'PolicyPath', 'LocationsPath', 'CandidatePath', 'SnapshotId',
            'ApprovalReference', 'ExpectedGeneration', 'Reason', 'WorkspacePath',
            'WorkspaceId', 'Operation', 'ArgumentsPath', 'PlanPath', 'PlanSha256',
            'ExpectedSnapshotId', 'LockTimeoutMilliseconds')
    }
    $parameters = @{}
    foreach ($key in $PSBoundParameters.Keys) {
        if ($key -eq 'Command') { continue }
        if ($key -notin $allowed) { throw "Parameter '-$key' does not belong to '$Command'." }
        $parameters[$key] = $PSBoundParameters[$key]
    }
    if ($Command -eq 'baseline' -and
        ([string]::IsNullOrWhiteSpace($PolicyPath) -or [string]::IsNullOrWhiteSpace($LocationsPath))) {
        throw 'Baseline commands require explicit -PolicyPath and -LocationsPath.'
    }
    & (Join-Path $PSScriptRoot "scripts/$Command.ps1") @parameters
    exit $LASTEXITCODE
}
catch {
    [pscustomobject]@{ status = 'error'; message = $_.Exception.Message } | ConvertTo-Json
    exit 1
}
