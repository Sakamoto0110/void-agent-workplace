Set-StrictMode -Version Latest
$runtime = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
foreach ($module in 'Binding','Contracts','Filesystem','Activation') {
    Import-Module (Join-Path $runtime "src/VoidAgent.$module/VoidAgent.$module.psm1")
}
. (Join-Path $PSScriptRoot 'TaskWorktree.ps1')
. (Join-Path $PSScriptRoot 'GitHub.ps1')
. (Join-Path $PSScriptRoot 'Deployment.ps1')

function Invoke-VoidAgentTaskWorktree {
    [CmdletBinding()]
    param(
    [Parameter(Mandatory)][ValidateSet('create','close','use','release-use','follow','status','deployment')][string]$Action,
    [Parameter(Mandatory)][string]$RepositoryPath,
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9][a-z0-9_-]{0,79}$')][string]$Task,
    [string]$BindingsPath,
    [string]$ProfilesPath,
    [string]$Path,
    [ValidateSet('implementation','test')][string]$Kind,
    [string]$Reason,
    [ValidateSet('changes-input','git-or-checkout','volume')][string]$IndependentInput,
    [string]$Branch,
    [string]$Revision = 'HEAD',
    [string]$Message,
    [string]$UserId,
    [ValidateSet('summary','evidence','retain')][string]$Disposition,
    [string]$Result,
    [string]$EvidencePath,
    [Nullable[DateTimeOffset]]$ReviewAt,
    [ValidateRange(0,86400)][int]$WaitSeconds = 0,
        $Package,
        [ValidateSet('prepare','publish','observe','merge','release')][string]$DeploymentStep,
        [string]$ExpectedHead,
        [string]$ExpectedBase,
        [switch]$AllowRemoteTopicDeletion
    )
    $ErrorActionPreference = 'Stop'
    $PSNativeCommandUseErrorActionPreference = $false
    $repository = Get-AbsoluteGitPath $RepositoryPath '--show-toplevel'
    if ($Action -ne 'status') { Assert-VoidAgentActivationAllowsWork -Path $repository -RuntimeRoot $runtime }
    $common = Get-AbsoluteGitPath $repository '--git-common-dir'
    if ((Get-AbsoluteGitPath $repository '--absolute-git-dir') -ne $common) {
        throw 'Use the primary checkout for task records, including after local release.'
    }
    $bindingArgs = @{RepositoryPath=$repository}
    if ($Action -eq 'deployment') { $bindingArgs.RemoteOnly = $true }
    if ($BindingsPath) { $bindingArgs.BindingsPath = $BindingsPath }
    if ($ProfilesPath) { $bindingArgs.ProfilesPath = $ProfilesPath }
    $binding = Resolve-VoidAgentBinding @bindingArgs
    if ($binding.status -cne 'bound') { throw "Project binding: $($binding.status)" }
    if ($Package -and ($binding.profileId -cne $Package.profileId -or $binding.profileRevision -cne $Package.profileRevision)) {
        throw 'Binding does not match the installed profile.'
    }
    $composition = (Read-VoidAgentJsonFile $binding.compositionPath).Value
    if ($composition.profileId -cne $binding.profileId -or $composition.profileRevision -cne $binding.profileRevision -or
        @($composition.capabilities | Where-Object { $_.id -ceq 'worktree-closure' -and $_.version -ceq '1' }).Count -ne 1) {
        throw 'The bound profile does not select worktree-closure/1.'
    }
    $policyPath = Join-Path (Split-Path -Parent $binding.profilePath) 'worktree-closure.json'
    $document = Read-VoidAgentJsonFile $policyPath
    $schema = Join-Path $runtime 'schemas/platform/worktree-closure-policy.schema.json'
    if (!($document.Text | Test-Json -SchemaFile $schema -ErrorAction Stop)) { throw 'Invalid worktree closure policy.' }
    $policy = $document.Value
    $workspaceDeployment = $policy.PSObject.Properties['workspaceDeployment'] -and $policy.workspaceDeployment
    $policyHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($document.Text)))

    $directory = Join-Path $common 'vaw-task-worktrees'
    $record = Join-Path $directory "task-$Task.json"
    Assert-OrdinaryPath $record
    if ($Action -ne 'create' -and !(Test-Path -LiteralPath $record -PathType Leaf)) {
        return @{status='not_created';task=$Task}
    }
    [IO.Directory]::CreateDirectory($directory) | Out-Null
    $lockPath = Join-Path $directory "task-$Task.lock"
    Assert-OrdinaryPath $lockPath
    $lease = [IO.File]::Open($lockPath,'OpenOrCreate','ReadWrite','None')
    try {
        if (!(Test-Path -LiteralPath $record)) {
            if ($Action -ne 'create') { return @{status='not_created';task=$Task} }
            return New-TaskWorktree
        }
        $saved = Read-VoidAgentJsonFile $record
        $stateSchema = Join-Path $runtime 'schemas/platform/task-worktree.schema.json'
        if (!($saved.Text | Test-Json -SchemaFile $stateSchema -ErrorAction Stop)) { throw 'Invalid worktree record.' }
        $state = $saved.Value
        if ($state.task -cne $Task -or $state.profile -cne $binding.profileId -or
            $state.revision -cne $binding.profileRevision -or $state.policyHash -cne $policyHash) {
            throw 'Task identity or project policy changed. Preserve the work and reconcile its authority.'
        }
        switch ($Action) {
            'status' { return $state }
            'create' { return Resume-TaskCreation }
            'close' {
                if ($workspaceDeployment -and $state.kind -eq 'implementation' -and $Disposition -ne 'retain') {
                    throw 'This task is enrolled in workspace deployment. Deliver and release it through the workspace coordinator.'
                }
                if ($state.phase -eq 'creating') { throw 'Resume creation before closing this task.' }
                $closure = Close-TaskWorktree
                if ($state.pr) {
                    $closure.integration = if ($policy.delivery.expectedChecks.Count) { 'follow' } else { 'open_no_ci' }
                }
                return $closure
            }
            'follow' {
                if ($binding.bindingKind -eq 'local') { throw 'A hosted remote binding is required to follow a pull request.' }
                if ($workspaceDeployment -and $state.kind -eq 'implementation') {
                    throw 'Follow the pull request through the workspace deployment coordinator.'
                }
                if (!$state.pr) { throw 'Follow requires a verified pull request.' }
                $integration = Get-TaskIntegration $policy.delivery $state
                return @{status=$integration;pr=$state.url;deliveredCommit=$state.commit}
            }
            'deployment' {
                if ($binding.bindingKind -ne 'remote' -or !$workspaceDeployment -or $state.kind -ne 'implementation' -or !$DeploymentStep) {
                    throw 'Workspace deployment requires an enrolled implementation task.'
                }
                return Invoke-DeploymentTaskStep
            }
            default {
                if ($state.phase -ne 'open') { throw 'Only an open worktree can change its users.' }
                Assert-TaskIdentity
                if ([string]::IsNullOrWhiteSpace($UserId)) { throw 'Supply the stable user or handoff ID.' }
                if ($Action -eq 'use' -and $state.users -cnotcontains $UserId) { $state.users += $UserId }
                if ($Action -eq 'release-use') { $state.users = @($state.users | Where-Object { $_ -cne $UserId }) }
                Save-TaskState
                return @{status='open';users=$state.users}
            }
        }
    } finally { $lease.Dispose() }
}
Export-ModuleMember -Function Invoke-VoidAgentTaskWorktree
