[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('skills', 'baseline', 'installation', 'deploy', 'activation')][string]$Command,
    [Parameter(Mandatory = $true, Position = 1)]
    [ValidateSet('list', 'show', 'status', 'capture', 'approve', 'activate', 'register', 'sync', 'invoke', 'verify', 'propagate', 'run', 'requalify', 'cancel', 'resolve', 'plan')]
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
    [string]$IfNotChanged,
    [string]$RequestPath,
    [string]$DeploymentId,
    [ValidateRange(0,86400)][int]$WaitSeconds,
    [string]$ProfileId,
    [string]$ProfileRevision,
    [string[]]$Capability,
    [string]$RemoteName,
    [switch]$Local
)

$ErrorActionPreference = 'Stop'
try {
    $scriptName = $Command
    $allowed = if ($Command -eq 'skills') {
        @('Action', 'Name', 'Agent', 'RepositoryPath', 'BindingsPath', 'ProfilesPath', 'Json')
    }
    elseif ($Command -eq 'activation') {
        if ($Action -eq 'plan') {
            if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'scripts/runtime') -PathType Container) {
                throw 'Plan project activation from the VAW installation root.'
            }
            $scriptName = 'plan-project-activation'
            @('Action', 'RepositoryPath', 'Capability', 'ProfileId', 'ProfileRevision', 'ProfilesPath', 'BindingsPath', 'RemoteName', 'Local')
        } else { @('Action', 'Name') }
    }
    elseif ($Command -eq 'deploy') {
        $scriptName = 'workspace-deployment'
        @('Action', 'ActivationPath', 'RequestPath', 'DeploymentId', 'WaitSeconds', 'RepositoryPath')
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
        if ($key -eq 'Command' -or ($scriptName -eq 'plan-project-activation' -and $key -eq 'Action')) { continue }
        if ($key -notin $allowed) { throw "Parameter '-$key' does not belong to '$Command'." }
        $parameters[$key] = $PSBoundParameters[$key]
    }
    if ($scriptName -eq 'plan-project-activation' -and !$parameters.ContainsKey('RepositoryPath')) {
        $parameters.RepositoryPath = $RepositoryPath
    }
    if ($Command -eq 'baseline' -and
        ([string]::IsNullOrWhiteSpace($PolicyPath) -or [string]::IsNullOrWhiteSpace($LocationsPath))) {
        throw 'Baseline commands require explicit -PolicyPath and -LocationsPath.'
    }
    & (Join-Path $PSScriptRoot "scripts/$scriptName.ps1") @parameters
    exit $LASTEXITCODE
}
catch {
    [pscustomobject]@{ status = 'error'; message = $_.Exception.Message } | ConvertTo-Json
    exit 1
}
