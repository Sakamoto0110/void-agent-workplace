[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('skills', 'baseline', 'installation', 'deploy', 'deployment', 'worktree-release', 'worktree-links', 'activation', 'pause', 'resume', 'check', 'update', 'rollback', 'uninstall', 'relocate')][string]$Command,
    [Parameter(Position = 1)]
    [ValidateSet('list', 'show', 'status', 'prepare-update', 'capture', 'approve', 'activate', 'register', 'retire', 'sync', 'enable', 'disable', 'invoke', 'verify', 'propagate', 'run', 'cleanup-plan', 'requalify', 'cancel', 'resolve', 'plan', 'use', 'release-use', 'handoff', 'accept', 'reopen', 'close', 'auth', 'prepare', 'resume', 'retry', 'abort', 'rollback', 'supersede')]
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
    [string]$DestinationRoot,
    [string]$WorkplacesPath,
    [ValidateSet('references', 'packages', 'registry', 'tree')][string]$Detail,
    [string]$IfNotChanged,
    [string]$RequestPath,
    [string]$DeploymentId,
    [string]$WorktreePath,
    [string]$Owner,
    [string]$OwnerTokenSha256,
    [string]$ExitCondition,
    [string]$Commit,
    [string]$Handoff,
    [string]$LeaseId,
    [switch]$ConfirmIdle,
    [string]$ProfileId,
    [string]$ProfileRevision,
    [string[]]$Capability,
    [string]$RemoteName,
    [switch]$Local,
    [ValidateRange(0,86400)][int]$WaitSeconds,
    [string]$Id,
    [switch]$All,
    [switch]$Check,
    [string]$CheckId,
    [switch]$Unchecked,
    [switch]$AdaptersOnly,
    [string]$PlanId,
    [switch]$Recover,
    [switch]$Rollback,
    [switch]$Apply,
    [switch]$IncludeGovernance,
    [string]$To,
    [switch]$Undo
)

$ErrorActionPreference = 'Stop'
$activity = $null
try {
    $activityRoot = $PSScriptRoot
    $activitySource = $PSScriptRoot
    if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'scripts/runtime/version.json') -PathType Leaf) {
        $activityRoot = Join-Path $PSScriptRoot 'scripts/runtime'
        $activitySource = (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'runtime.json') | ConvertFrom-Json).sourceRoot
    }
    . (Join-Path $activityRoot 'src/VoidAgent.Activation/Activity.ps1')
    $activity = @{
        Runtime=$activitySource; Operation=("$Command $Action").Trim(); EventId=[Guid]::NewGuid().ToString('N')
        Target=$(if ($Id -cmatch '^[a-z0-9][a-z0-9._-]{0,79}$') { $Id } elseif ($WorkspacePath) { $WorkspacePath } else { $RepositoryPath })
    }
    if ($Command -eq 'deployment') { $activity = $null }
    else { Write-VawActivityEvent @activity -State 'Running' }
} catch { $activity = $null }
$activityState = 'Failed'
try {
    $scriptName = $Command
    $lifecycle = @{
        pause = @('Id', 'All', 'RepositoryPath', 'WorkspacePath')
        resume = @('Id', 'RepositoryPath', 'WorkspacePath')
        check = @('Id', 'InfrastructureRoot', 'RepositoryPath', 'WorkspacePath', 'BindingsPath', 'ProfilesPath', 'WorkplacesPath', 'ActivationPath')
        update = @('Id', 'Check', 'CheckId', 'Unchecked', 'Apply', 'DestinationRoot', 'ProfilesPath', 'WorkplacesPath', 'BindingsPath', 'RepositoryPath', 'WorkspacePath',
                   'AdaptersOnly', 'PlanId', 'Recover', 'Rollback')
        rollback = @('Id', 'RepositoryPath', 'WorkspacePath')
        uninstall = @('Id', 'IncludeGovernance', 'Apply', 'RepositoryPath', 'WorkspacePath')
        relocate = @('Id', 'To', 'Apply', 'Undo', 'RepositoryPath', 'WorkspacePath')
    }
    if ($lifecycle.ContainsKey($Command)) {
        if ($Action) { throw "'$Command' takes no action word. See 'vaw.ps1 $Command' options in the README." }
        $parameters = @{ Verb = $Command }
        foreach ($key in $PSBoundParameters.Keys) {
            if ($key -eq 'Command') { continue }
            if ($key -notin $lifecycle[$Command]) { throw "Parameter '-$key' does not belong to '$Command'." }
            $parameters[$key] = $PSBoundParameters[$key]
        }
        & (Join-Path $PSScriptRoot 'scripts/lifecycle.ps1') @parameters
        $activityState = if ($LASTEXITCODE) { 'Failed' } else { 'Completed' }
        exit $LASTEXITCODE
    }
    if (!$Action) { throw "'$Command' needs an action, for example 'vaw.ps1 $Command status'." }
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
    elseif ($Command -eq 'deployment') {
        @('Action','PolicyPath','RequestPath','RepositoryPath','DeploymentId','Operation','PlanSha256')
    }
    elseif ($Command -eq 'deploy') {
        $scriptName = 'workspace-deployment'
        @('Action', 'ActivationPath', 'RequestPath', 'DeploymentId', 'ProfilesPath', 'WorkplacesPath', 'WaitSeconds', 'RepositoryPath')
    }
    elseif ($Command -eq 'worktree-release') {
        @('Action','Id','RepositoryPath','WorktreePath','Owner','OwnerTokenSha256','Reason','ExitCondition','Commit','Handoff','LeaseId','ConfirmIdle')
    }
    elseif ($Command -eq 'worktree-links') {
        @('Action','RepositoryPath')
    }
    elseif ($Command -eq 'installation') {
        if ($Action -eq 'prepare-update') {
            # Low-level route kept for workspace activators; agents use 'vaw.ps1 update'.
            $scriptName = 'prepare-workplace-update'
            if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'scripts/runtime') -PathType Container) {
                throw 'Prepare an installation update from the VAW source checkout.'
            }
            if (-not $DestinationRoot) { throw 'Installation prepare-update requires -DestinationRoot.' }
            @('Action', 'ActivationPath', 'DestinationRoot', 'BindingsPath', 'ProfilesPath', 'WorkplacesPath')
        } else {
            @('Action', 'InfrastructureRoot', 'ActivationPath', 'Detail', 'IfNotChanged')
        }
    }
    else {
        @('Action', 'PolicyPath', 'LocationsPath', 'CandidatePath', 'SnapshotId',
            'ApprovalReference', 'ExpectedGeneration', 'Reason', 'WorkspacePath',
            'WorkspaceId', 'Operation', 'ArgumentsPath', 'PlanPath', 'PlanSha256',
            'ExpectedSnapshotId', 'LockTimeoutMilliseconds')
    }
    $parameters = @{}
    foreach ($key in $PSBoundParameters.Keys) {
        if ($key -eq 'Command' -or ($scriptName -in 'prepare-workplace-update','plan-project-activation' -and $key -eq 'Action')) { continue }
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
    $activityState = if ($LASTEXITCODE) { 'Failed' } else { 'Completed' }
    exit $LASTEXITCODE
}
catch {
    [pscustomobject]@{ status = 'error'; message = $_.Exception.Message } | ConvertTo-Json
    exit 1
} finally {
    if ($activity) { Write-VawActivityEvent @activity -State $activityState }
}
