[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('create','close','use','release-use','follow','status')][string]$Action,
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
    [ValidateRange(0,86400)][int]$WaitSeconds = 0
)

$ErrorActionPreference = 'Stop'
try {
    $runtime = Join-Path $PSScriptRoot 'runtime'
    if (Test-Path -LiteralPath $runtime -PathType Container) {
        if ($ProfilesPath) { throw 'Installed commands use their pinned profiles.' }
        $package = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '../../void-package.json') | ConvertFrom-Json
        if (@($package.capabilities | Where-Object { $_.id -ceq 'worktree-closure' -and $_.version -ceq '1' }).Count -ne 1) {
            throw 'This package does not select worktree-closure/1.'
        }
        $PSBoundParameters['ProfilesPath'] = Join-Path $runtime 'profiles'
    } else {
        $runtime = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
        $package = $null
    }
    Import-Module (Join-Path $runtime 'src/VoidAgent.Worktrees/VoidAgent.Worktrees.psm1') -Force
    $deadline = [DateTimeOffset]::UtcNow.AddSeconds($WaitSeconds)
    do {
        $operationResult = Invoke-VoidAgentTaskWorktree @PSBoundParameters -Package $package
        $remaining = ($deadline - [DateTimeOffset]::UtcNow).TotalSeconds
        if ($Action -ne 'follow' -or $remaining -le 0 -or $operationResult.status -notin @('awaiting_checks','awaiting_provider')) { break }
        Start-Sleep -Seconds ([Math]::Min(60,$remaining))
    } while ($true)
    $operationResult | ConvertTo-Json -Depth 12
    exit 0
} catch {
    @{status='error';message=$_.Exception.Message} | ConvertTo-Json
    exit 1
}
