[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('register','status','use','release-use','handoff','accept','reopen','close')][string]$Action,
    [Parameter(Mandatory)][string]$Id,
    [Parameter(Mandatory)][string]$RepositoryPath,
    [string]$WorktreePath,
    [string]$Owner,
    [string]$OwnerTokenSha256,
    [string]$Reason,
    [string]$ExitCondition,
    [string]$Commit,
    [string]$Handoff,
    [string]$LeaseId,
    [switch]$ConfirmIdle
)

$ErrorActionPreference = 'Stop'
try {
    $options = @{
        register = @('WorktreePath','Owner','OwnerTokenSha256','Reason','ExitCondition')
        status = @()
        use = @('LeaseId','Reason')
        'release-use' = @('LeaseId')
        handoff = @('Commit','Handoff')
        accept = @('Commit','ConfirmIdle')
        reopen = @()
        close = @('ConfirmIdle')
    }
    foreach ($key in $PSBoundParameters.Keys) {
        if ($key -notin (@('Action','Id','RepositoryPath') + $options[$Action])) {
            throw "Parameter '-$key' does not belong to worktree release action '$Action'."
        }
    }
    $runtime = Join-Path $PSScriptRoot 'runtime'
    if (Test-Path -LiteralPath $runtime -PathType Container) {
        $manifest = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../../void-package.json') -Raw | ConvertFrom-Json
        if (@($manifest.capabilities | Where-Object { $_.id -ceq 'worktree-release' -and $_.version -ceq '1' }).Count -ne 1) {
            throw 'This installed profile does not select worktree-release/1.'
        }
    } else {
        $runtime = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    }
    if ($Action -ne 'status') {
        Import-Module (Join-Path $runtime 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
        Assert-VoidAgentActivationAllowsWork -Path $RepositoryPath -RuntimeRoot $runtime
    }
    Import-Module (Join-Path $runtime 'src/VoidAgent.WorktreeRelease/VoidAgent.WorktreeRelease.psm1')
    Invoke-VoidAgentWorktreeRelease @PSBoundParameters | ConvertTo-Json -Depth 12
    exit 0
} catch {
    @{status='error';message=$_.Exception.Message} | ConvertTo-Json
    exit 1
}
