$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('vaw-release-' + [Guid]::NewGuid().ToString('N').Substring(0,8))
$repo = Join-Path $fixture 'repo'
$worktree = Join-Path $fixture 'worker one'
$other = Join-Path $fixture 'worker two'
$sourceCommand = Join-Path $root 'vaw.ps1'
$coordinator = '1' * 64
$owner = '2' * 64
$otherOwner = '3' * 64
$consumer = '4' * 64
$oldToken = $env:VAW_WORKTREE_RELEASE_TOKEN
$count = 0

function Assert([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
    $script:count++
}
function Invoke-FixtureGit([string]$Path, [string[]]$Arguments) {
    $result = & git -C $Path @Arguments
    if ($LASTEXITCODE) { throw "Fixture Git failed: $Arguments" }
    $result
}
function Hash-Token([string]$Token) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Convert]::FromHexString($Token))).ToLowerInvariant()
}
function Run([string]$Token, [string]$Action, [string[]]$Options = @(), [string]$Refusal, [string]$Entry = $sourceCommand, [string]$Id = 'assigned') {
    $env:VAW_WORKTREE_RELEASE_TOKEN = $Token
    $output = & pwsh -NoProfile -NonInteractive -File $Entry worktree-release $Action -Id $Id -RepositoryPath $repo @Options
    $code = $LASTEXITCODE
    $result = ($output -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($Refusal) {
        Assert ($code -eq 1 -and $result.message -match $Refusal) "Expected refusal '$Refusal' for $Action, observed $($output -join ' ')"
    } else {
        Assert ($code -eq 0) "Expected success for $Action, observed $($output -join ' ')"
        return $result
    }
}

try {
    [IO.Directory]::CreateDirectory($repo) | Out-Null
    Invoke-FixtureGit $repo @('init','-q','-b','main')
    Invoke-FixtureGit $repo @('config','user.name','Fixture')
    Invoke-FixtureGit $repo @('config','user.email','fixture@example.invalid')
    Invoke-FixtureGit $repo @('config','commit.gpgsign','false')
    [IO.File]::WriteAllText((Join-Path $repo '.gitignore'),'scratch.bin')
    Invoke-FixtureGit $repo @('add','--','.gitignore')
    Invoke-FixtureGit $repo @('commit','-qm','Initial source')
    $initial = Invoke-FixtureGit $repo @('rev-parse','HEAD')
    Invoke-FixtureGit $repo @('worktree','add','-qb','feat/assigned',$worktree)
    Invoke-FixtureGit $repo @('worktree','add','-qb','feat/parallel',$other)
    $store = Join-Path $repo '.git/vaw-worktree-release'
    $options = @('-WorktreePath',$worktree,'-Owner','worker-one','-OwnerTokenSha256',(Hash-Token $owner),'-Reason','Fixture task','-ExitCondition','Accepted handoff')
    $before = Run '' 'status'
    Assert ($before.status -ceq 'not_registered' -and !(Test-Path -LiteralPath $store)) 'Status created release state.'
    Run $coordinator 'register' $options 'owner-provisioned'
    [IO.Directory]::CreateDirectory($store) | Out-Null
    @{schemaVersion=1;coordinator='coordinator';tokenSha256=(Hash-Token $coordinator)} | ConvertTo-Json |
        Set-Content -LiteralPath (Join-Path $store 'authority.json')
    Run $otherOwner 'register' $options 'coordinator credential'
    $assignment = Run $coordinator 'register' $options
    Assert ($assignment.status -ceq 'registered' -and $assignment.owner -ceq 'worker-one') 'Coordinator assignment was not recorded.'
    Run $coordinator 'register' $options 'already has a release assignment' -Id 'duplicate'
    Run $owner 'handoff' @('-Commit',$initial,'-Handoff','handoff-1') 'new committed tip'
    Run $owner 'close' @('-ConfirmIdle') 'accepted handoff'

    $otherOptions = @('-WorktreePath',$other,'-Owner','worker-two','-OwnerTokenSha256',(Hash-Token $otherOwner),'-Reason','Parallel fixture','-ExitCondition','Accepted handoff')
    Run $coordinator 'register' $otherOptions -Id 'parallel' | Out-Null
    Run $consumer 'use' @('-LeaseId','review','-Reason','Reviewer is reading the checkout') | Out-Null
    Run $otherOwner 'release-use' @('-LeaseId','review') 'Only the credential'
    [IO.File]::WriteAllText((Join-Path $worktree 'PROJECT.md'),'Completed worker change')
    Invoke-FixtureGit $worktree @('add','--','PROJECT.md')
    Invoke-FixtureGit $worktree @('commit','-qm','Deliver assigned work')
    $head = Invoke-FixtureGit $worktree @('rev-parse','HEAD')
    [IO.File]::WriteAllText((Join-Path $worktree 'scratch.bin'),'ignored evidence')
    Run $owner 'handoff' @('-Commit',$head,'-Handoff','handoff-1') 'ignored files'
    [IO.File]::Delete((Join-Path $worktree 'scratch.bin'))
    Run $owner 'handoff' @('-Commit',$head,'-Handoff','handoff-1') | Out-Null
    Run $otherOwner 'accept' @('-Commit',$head,'-ConfirmIdle') 'coordinator credential'
    Run $coordinator 'accept' @('-Commit',$head,'-ConfirmIdle') 'registered uses'
    Run $consumer 'release-use' @('-LeaseId','review') | Out-Null
    Run $coordinator 'accept' @('-Commit',$head) 'confirming the worktree is idle'
    Run $coordinator 'accept' @('-Commit',$head,'-ConfirmIdle') | Out-Null
    Run $consumer 'use' @('-LeaseId','late','-Reason','Late access') 'closed to new uses'
    Run $coordinator 'close' @('-ConfirmIdle') 'assigned owner credential'
    Run $otherOwner 'close' @('-ConfirmIdle') 'assigned owner credential'
    Run $owner 'close' @() 'owner confirming'
    [IO.File]::AppendAllText((Join-Path $worktree 'PROJECT.md'),'A follow-up commit after acceptance')
    Invoke-FixtureGit $worktree @('add','--','PROJECT.md')
    Invoke-FixtureGit $worktree @('commit','-qm','Follow-up requires a fresh handoff')
    Run $owner 'close' @('-ConfirmIdle') 'no longer points to the accepted commit'
    Run $otherOwner 'reopen' @() 'coordinator credential'
    Run $coordinator 'reopen' | Out-Null
    Run $owner 'close' @('-ConfirmIdle') 'accepted handoff'
    $head = Invoke-FixtureGit $worktree @('rev-parse','HEAD')
    Run $owner 'handoff' @('-Commit',$head,'-Handoff','handoff-2') | Out-Null
    Run $coordinator 'accept' @('-Commit',$head,'-ConfirmIdle') | Out-Null

    $lock = [IO.File]::Open((Join-Path $store 'operations.lock'),'Open','ReadWrite','None')
    try { Run $owner 'close' @('-ConfirmIdle') 'operations.lock' }
    finally { $lock.Dispose() }
    Assert (Test-Path -LiteralPath $worktree) 'Competing release removed the checkout.'
    Push-Location -LiteralPath $worktree
    try { Run $owner 'close' @('-ConfirmIdle') 'Leave the target worktree' }
    finally { Pop-Location }
    Invoke-FixtureGit $repo @('worktree','lock',$worktree)
    Run $owner 'close' @('-ConfirmIdle') 'available linked worktree'
    Invoke-FixtureGit $repo @('worktree','unlock',$worktree)
    [IO.File]::AppendAllText((Join-Path $worktree 'PROJECT.md'),'Pending edits after acceptance')
    Run $owner 'close' @('-ConfirmIdle') 'modified, staged, untracked'
    Invoke-FixtureGit $worktree @('restore','--','PROJECT.md')

    $profiles = Join-Path $fixture 'profiles'
    [IO.Directory]::CreateDirectory($profiles) | Out-Null
    $profileRoot = Join-Path $profiles 'local-project'
    Copy-Item -LiteralPath (Join-Path $root 'profiles/local-project') -Destination $profileRoot -Recurse
    $compositionPath = Join-Path $profileRoot 'composition.json'
    $composition = Get-Content -LiteralPath $compositionPath -Raw | ConvertFrom-Json -AsHashtable
    $composition.capabilities += @{id='worktree-release';version='1'}
    $composition | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $compositionPath
    Import-Module (Join-Path $root 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1') -Force
    $entries = @{}
    foreach ($agent in 'codex','claude') {
        $package = Join-Path $fixture "packages/$agent"
        Install-VoidAgentProfileAdapter -ProfilePath (Join-Path $profileRoot 'profile.json') -Adapter $agent -DestinationRoot $package | Out-Null
        $entries[$agent] = Join-Path $package 'project-binding/vaw.ps1'
        $observed = Run '' 'status' -Entry $entries[$agent]
        Assert ($observed.status -ceq 'accepted' -and $observed.commit -ceq $head -and !$observed.activeUses.Count -and
            ($observed | ConvertTo-Json) -notmatch (Hash-Token $owner)) "The $agent route did not report the accepted assignment safely."
    }
    $refs = @(Invoke-FixtureGit $repo @('for-each-ref','--format=%(refname) %(objectname)'))
    $released = Run $owner 'close' @('-ConfirmIdle') -Entry $entries.codex
    Assert ($released.status -ceq 'closed' -and !(Test-Path -LiteralPath $worktree) -and (Test-Path -LiteralPath $other)) 'Release affected the wrong checkout.'
    Assert (!(Compare-Object $refs @(Invoke-FixtureGit $repo @('for-each-ref','--format=%(refname) %(objectname)')) -CaseSensitive)) 'Release changed a Git ref.'
    Invoke-FixtureGit $repo @('worktree','add','-q',$worktree,'feat/assigned')
    $retry = Run $owner 'close' -Entry $entries.claude
    Assert ($retry.status -ceq 'closed' -and (Test-Path -LiteralPath $worktree)) 'Retry removed a replacement checkout.'
    Write-Output "PASS: $count worktree release assertions. Evidence: $fixture"
} finally {
    [Environment]::SetEnvironmentVariable('VAW_WORKTREE_RELEASE_TOKEN',$oldToken)
}
