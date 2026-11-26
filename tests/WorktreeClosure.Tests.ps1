$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
Import-Module (Join-Path $root 'src/VoidAgent.Binding/VoidAgent.Binding.psm1')
Import-Module (Join-Path $root 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1')
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$fixture = Join-Path $temp ('vaw-worktree-' + [Guid]::NewGuid().ToString('N'))
$repository = Join-Path $fixture 'repository'
$profiles = Join-Path $fixture 'profiles'
$bindings = Join-Path $fixture 'bindings.json'
$profile = Join-Path $profiles 'sample/profile.json'
$composition = Join-Path $profiles 'sample/composition.json'
$policyFile = Join-Path $profiles 'sample/worktree-closure.json'
$providerFile = Join-Path $fixture 'provider.json'
$source = Join-Path $root 'scripts/worktree-closure.ps1'
$entry = $source
$checks = 0
function Check([bool]$Ok, [string]$Message) {
    if (!$Ok) { throw $Message }
    $script:checks++
}
function ReadJson($Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function WriteJson($Path,$Value) { [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 20)) }
function Cmd($Task,$Action,$Parameters=@{},$ErrorLike) {
    $arguments = @{RepositoryPath=$repository;BindingsPath=$bindings;Task=$Task;Action=$Action}
    if ($entry -eq $source) { $arguments.ProfilesPath=$profiles }
    $output = & $entry @arguments @Parameters
    $code = $LASTEXITCODE
    $response = ($output -join "`n") | ConvertFrom-Json
    if ($ErrorLike) {
        Check ($code -ne 0 -and $response.message -like $ErrorLike) "$Action expected '$ErrorLike': $output"
    } else {
        Check ($code -eq 0) "$Action failed: $output"
    }
    $response
}
function RunGit($Directory,[string[]]$Arguments) {
    $out = & $env:VAW_CLOSURE_GIT -C $Directory @Arguments
    if ($LASTEXITCODE) { throw "Fixture git $($Arguments[0]) failed" }
    $out
}
function TestTree($Id) {
    $options = @{Path=(Join-Path $fixture $Id);Kind='test';Reason='Exercise Git metadata';IndependentInput='git-or-checkout'}
    $answer = Cmd $Id create $options
    Check ($answer.status -eq 'created') 'Test tree was not created.'
    return $options.Path
}
function GreenRun($Name,$Sha) { @{name=$Name;app=@{id=123};status='completed';conclusion='success';head_sha=$Sha} }
function Follow($Expected) {
    $answer = Cmd delivery follow
    Check ($answer.status -ceq $Expected) "Expected $Expected, observed $($answer.status)."
}
$oldEnv = @{}
foreach ($name in 'PATH','VAW_CLOSURE_GIT','VAW_CLOSURE_FIXTURE','GIT_ALLOW_PROTOCOL') {
    $oldEnv[$name] = [Environment]::GetEnvironmentVariable($name)
}
try {
    [IO.Directory]::CreateDirectory($repository) | Out-Null
    $env:VAW_CLOSURE_GIT = (Get-Command git -CommandType Application | Select-Object -First 1).Source
    $env:VAW_CLOSURE_FIXTURE = $fixture
    $env:GIT_ALLOW_PROTOCOL = 'file'
    $env:PATH = (Join-Path $PSScriptRoot 'fixtures/worktree-closure') + [IO.Path]::PathSeparator + $env:PATH
    Check ((Get-Command gh).Source -eq (Join-Path $PSScriptRoot 'fixtures/worktree-closure/gh.ps1')) 'Fake provider missing.'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures/synthetic-profile/profiles') -Destination $profiles -Recurse
    $p = ReadJson $profile
    $p.acceptedRemoteIdentities = @('remote:github.com/fixture/worktree-contract')
    WriteJson $profile $p
    RunGit $repository @('init','-b','main') | Out-Null
    RunGit $fixture @('init','--bare','remote.git') | Out-Null
    RunGit $repository @('config','user.email','test@example.invalid')
    RunGit $repository @('config','user.name','Fixture')
    RunGit $repository @('config','commit.gpgsign','false')
    RunGit $repository @('remote','add','origin','https://github.com/fixture/worktree-contract.git')
    Set-Content (Join-Path $repository 'PROJECT.md') 'Initial project'
    Set-Content (Join-Path $repository '.gitignore') 'ignored.log'
    RunGit $repository @('add','.')
    RunGit $repository @('commit','-m','Initial project') | Out-Null
    $initial = RunGit $repository @('rev-parse','HEAD')
    RunGit $repository @('push',(Join-Path $fixture 'remote.git'),'refs/heads/main') | Out-Null
    Register-VoidAgentBinding -RepositoryPath $repository -RemoteName origin -ProfileId sample -ProfileRevision 1 `
        -BindingsPath $bindings -ProfilesPath $profiles | Out-Null
    Cmd unknown close @{} '*does not select*' | Out-Null
    $selection = ReadJson $composition
    $selection.capabilities += @{id='worktree-closure';version='1'}
    WriteJson $composition $selection
    $policy = @{contractId='void.worktree-closure/1';delivery=@{provider='github';remote='origin';repository='fixture/worktree-contract'
        base='main';expectedChecks=@(@{name='build';appId=123},@{name='test';appId=123},@{context='lint';creatorId=456});mergeMethod='squash'}}
    WriteJson $policyFile $policy
    WriteJson $providerFile @{pulls=@();runs=@();statuses=@();advanceOnMerge=$null;mergeAttempts=0;refuseMerge=$false;loseReply=$false}

    $answer = Cmd unknown close
    Check ($answer.status -eq 'not_created' -and !(Test-Path (Join-Path $repository '.git/vaw-task-worktrees'))) 'Unowned checkout caused a mutation.'

    foreach ($agent in 'codex','claude') {
        $package = Join-Path $fixture $agent
        Install-VoidAgentProfileAdapter -InfrastructureRoot $root -ProfilePath $profile -Adapter $agent -DestinationRoot $package | Out-Null
        $catalog = Join-Path $package 'project-binding/vaw.ps1'
        $list = & pwsh -NoProfile -File $catalog skills list -RepositoryPath $repository -BindingsPath $bindings -Json | ConvertFrom-Json
        Check ($list.complete -and $list.skills.name -ccontains 'void-worktree-closure') "Missing $agent catalog entry."
        $show = & pwsh -NoProfile -File $catalog skills show void-worktree-closure -RepositoryPath $repository -BindingsPath $bindings -Json | ConvertFrom-Json
        Check ($show.complete -and $show.skills[0].contracts[0].available) "Missing $agent contract or schema."
        $entry = Join-Path $package 'project-binding/scripts/worktree-closure.ps1'
        $path = TestTree "package-$agent"
        $answer = Cmd "package-$agent" close @{Disposition='summary';Result='Synthetic checkout probe passed'}
        Check ($answer.status -eq 'released' -and !(Test-Path $path)) "$agent package did not release its tree."
    }
    $entry = $source
    Cmd existing create @{Kind='test';Path=$repository;Reason='Exercise Git';IndependentInput='git-or-checkout'} '*destination must be new*' | Out-Null
    Cmd missing-exception create @{Kind='test';Path=(Join-Path $fixture 'absent');Reason='Test'} '*validation-workspace exception*' | Out-Null
    $tree = TestTree 'probe'
    Cmd probe close @{} '*disposition*' | Out-Null
    Cmd probe use @{UserId='neko-review'} | Out-Null
    $answer = Cmd probe close @{Disposition='summary';Result='git rev-parse HEAD passed'}
    Check ($answer.reason -eq 'active_users' -and (Test-Path $tree)) 'Second consumer lost its checkout.'
    Cmd probe release-use @{UserId='neko-review'} | Out-Null
    RunGit $repository @('worktree','lock',$tree)
    Check ((Cmd probe close).reason -eq 'git_operation_or_lock') 'Git lock was ignored.'
    RunGit $repository @('worktree','unlock',$tree)
    $ignored = Join-Path $tree 'ignored.log'
    Set-Content $ignored 'unique capture'
    Check ((Cmd probe close).reason -eq 'local_files') 'Ignored evidence was lost.'
    Cmd probe close @{Disposition='evidence';EvidencePath=$ignored} '*outside*' | Out-Null
    $proof = Join-Path $fixture 'capture.txt'
    $resolvedSource = (Resolve-Path -LiteralPath $ignored).Path
    if ([IO.Path]::GetDirectoryName($resolvedSource) -ne $tree -or [IO.Path]::GetDirectoryName($proof) -ne $fixture) { throw 'Unsafe test evidence move.' }
    Move-Item -LiteralPath $resolvedSource -Destination $proof
    $extra = Join-Path $tree 'local.txt'
    Set-Content $extra 'new file'
    Check ((Cmd probe close).reason -eq 'local_files') 'Untracked data was lost.'
    Remove-Item -LiteralPath $extra
    RunGit $tree @('update-index','--assume-unchanged','PROJECT.md')
    Check ((Cmd probe close).reason -eq 'hidden_index_entries') 'Hidden index entry was lost.'
    RunGit $tree @('update-index','--no-assume-unchanged','PROJECT.md')
    Cmd probe close @{Disposition='retain';Reason='Rare failure'} '*review date*' | Out-Null
    $review = [DateTimeOffset]::UtcNow.AddDays(2)
    $answer = Cmd probe close @{Disposition='retain';Reason='Rare failure';ReviewAt=$review}
    Check ($answer.status -eq 'retained' -and (Cmd probe status).retainReason -eq 'Rare failure') 'Retention was not recorded.'
    Check ((Cmd probe close).status -eq 'retained') 'Retry discarded retained evidence.'
    $lease = [IO.File]::Open((Join-Path $repository '.git/vaw-task-worktrees/task-probe.lock'),'Open','ReadWrite','None')
    try {
        Cmd probe close @{Disposition='evidence';EvidencePath=$proof} '*Open*' | Out-Null
        Check (Test-Path $tree) 'A concurrent operation released the checkout.'
    } finally { $lease.Dispose() }
    $answer = Cmd probe close @{Disposition='evidence';EvidencePath=$proof}
    Check ($answer.status -eq 'released' -and !(Test-Path $tree) -and (Get-Content $proof) -eq 'unique capture') 'Promoted evidence did not survive.'
    [IO.Directory]::CreateDirectory($tree) | Out-Null
    Check ((Cmd probe close).status -eq 'released' -and (Test-Path $tree)) 'Retry removed a replacement directory.'
    Check ((RunGit $repository @('rev-parse','HEAD')) -eq $initial -and (ReadJson $providerFile).pulls.Count -eq 0) 'Test-only delivery created a commit or PR.'

    $tree = TestTree 'reflog'
    RunGit $tree @('commit','--allow-empty','-m','Detached experimental commit') | Out-Null
    Check ((Cmd reflog close @{Disposition='summary';Result='Observed a detached commit'}).reason -eq 'unpublished_head') 'Detached commit was lost.'
    RunGit $tree @('reset','--hard',$initial) | Out-Null
    Check ((Cmd reflog close).reason -eq 'unique_reflog') 'Unreferenced reflog commit was lost.'

    $topic = 'task/qualified'
    $tree = Join-Path $fixture 'implementation'
    $request = @{Kind='implementation';Branch=$topic;Path=$tree;Reason='Deliver reviewed change'}
    Cmd delivery create $request | Out-Null
    Check ((Cmd delivery create $request).status -eq 'open') 'Creation retry failed.'
    Add-Content (Join-Path $tree 'PROJECT.md') 'Reviewed change'
    RunGit $tree @('add','PROJECT.md')
    $answer = Cmd delivery close @{Disposition='retain';Reason='Local candidate only';ReviewAt=[DateTimeOffset]::UtcNow.AddDays(1)}
    Check ($answer.status -eq 'retained' -and (RunGit $tree @('rev-parse','HEAD')) -eq $initial -and (ReadJson $providerFile).pulls.Count -eq 0) 'Deferring publication changed Git state.'
    $pushGuard = Join-Path $fixture 'deny-push'
    Set-Content $pushGuard 'Simulate a rejected push'
    Cmd delivery close @{Message='Reviewed change';Disposition='summary';Result='Reviewed task patch'} '*push*failed*' | Out-Null
    $delivered = RunGit $tree @('rev-parse','HEAD')
    Check ((RunGit $tree @('rev-list','--count',"$initial..HEAD")) -eq 1) 'Prepared more than one commit.'
    # Model a crash after Git committed but before the task record learned the new SHA.
    $taskRecord = Join-Path $repository '.git/vaw-task-worktrees/task-delivery.json'
    $saved = ReadJson $taskRecord
    $saved.commit = $null
    WriteJson $taskRecord $saved
    Remove-Item -LiteralPath $pushGuard
    $f = ReadJson $providerFile
    $f.loseReply=$true
    WriteJson $providerFile $f
    Cmd delivery close @{} '*loss of reply*' | Out-Null
    Check ((Test-Path $tree) -and (ReadJson $providerFile).pulls.Count -eq 1) 'Lost provider reply destroyed or duplicated delivery.'
    Cmd delivery use @{UserId='ongoing-review'} | Out-Null
    $answer = Cmd delivery close
    Check ($answer.status -eq 'held' -and $answer.pr -and (Test-Path $tree)) 'Publication or local release ignored a handoff.'
    Cmd delivery release-use @{UserId='ongoing-review'} | Out-Null
    $answer = Cmd delivery close
    Check ($answer.status -eq 'released' -and $answer.integration -eq 'follow' -and !(Test-Path $tree)) 'Worktree waited for CI.'
    Check ((RunGit $repository @('rev-parse',$topic)) -eq $delivered -and (ReadJson $providerFile).pulls[0].headRefOid -eq $delivered) 'Delivered SHA differs.'
    Check ((Cmd delivery close).status -eq 'released' -and (ReadJson $providerFile).pulls.Count -eq 1) 'Close retry duplicated delivery.'
    Follow 'awaiting_checks'
    $f = ReadJson $providerFile
    $build = GreenRun build $delivered
    $test = GreenRun test $delivered
    $f.runs = @($build)
    WriteJson $providerFile $f
    Follow 'awaiting_checks'
    $f.runs += $test
    foreach ($conclusion in 'failure','skipped','cancelled','neutral','action_required','timed_out') {
        $test.conclusion = $conclusion
        WriteJson $providerFile $f
        Follow 'checks_not_passed'
    }
    $test.conclusion = 'success'
    $test.status = 'in_progress'
    WriteJson $providerFile $f
    Follow 'awaiting_checks'
    $test.status = 'completed'
    $test.app.id = 99
    WriteJson $providerFile $f
    Follow 'awaiting_checks'
    $test.app.id = 123
    $pr = $f.pulls[0]
    $lint = @{context='lint';creator=@{id=456};state='failure';sha=$delivered}
    $f.statuses = @($lint, @{context='lint';creator=@{id=456};state='success';sha=$delivered})
    WriteJson $providerFile $f
    Follow 'checks_not_passed'
    $lint.state = 'pending'
    WriteJson $providerFile $f
    Follow 'awaiting_checks'
    $lint.state = 'success'
    $lint.creator.id = 999
    WriteJson $providerFile $f
    Follow 'checks_not_passed'
    $lint.creator.id = 456
    $pr.reviewDecision = 'REVIEW_REQUIRED'
    WriteJson $providerFile $f
    Follow 'review_blocked'
    $pr.reviewDecision = ''
    $pr.mergeStateStatus = 'BLOCKED'
    WriteJson $providerFile $f
    Follow 'merge_blocked'
    $pr.mergeStateStatus = 'CLEAN'
    $pr.isDraft = $true
    WriteJson $providerFile $f
    Follow 'review_blocked'
    $pr.isDraft = $false
    # An independently published correction advances the same PR.
    $treeId = RunGit $repository @('rev-parse',"$delivered^{tree}")
    $newHead = RunGit $repository @('commit-tree',$treeId,'-p',$delivered,'-m','Follow-up correction')
    $pr.headRefOid = $newHead
    WriteJson $providerFile $f
    Follow 'stale_checks'
    Check ((ReadJson $providerFile).lastChecked -eq $newHead -and (ReadJson $providerFile).mergeAttempts -eq 0) 'Old green or blocked review led to a merge attempt.'
    $build.head_sha = $newHead
    $test.head_sha = $newHead
    WriteJson $providerFile $f
    Follow 'awaiting_checks'
    $lint.sha = $newHead
    $f.refuseMerge = $true
    WriteJson $providerFile $f
    Cmd delivery follow @{} '*rejected merge*' | Out-Null
    $f = ReadJson $providerFile
    $f.refuseMerge = $false
    $lastHead = RunGit $repository @('commit-tree',$treeId,'-p',$newHead,'-m','Update during merge')
    $f.advanceOnMerge = $lastHead
    WriteJson $providerFile $f
    Cmd delivery follow @{} '*rejected merge*' | Out-Null
    Follow 'stale_checks'
    $f = ReadJson $providerFile
    foreach ($run in $f.runs) { $run.head_sha = $lastHead }
    $f.statuses[0].sha = $lastHead
    WriteJson $providerFile $f
    Follow 'merged'
    Follow 'merged'
    Check ((ReadJson $providerFile).mergeAttempts -eq 3) 'Expected two denied attempts and one accepted merge.'
    $policy.delivery.expectedChecks=@()
    WriteJson $policyFile $policy
    Cmd delivery follow @{} '*policy changed*' | Out-Null
    $tree = Join-Path $fixture 'no-ci'
    Cmd no-ci create @{Kind='implementation';Branch='task/no-ci';Path=$tree;Reason='No-CI project'} | Out-Null
    Add-Content (Join-Path $tree 'PROJECT.md') 'Another change'
    RunGit $tree @('add','PROJECT.md')
    $f = ReadJson $providerFile
    $f.loseReply=$false
    WriteJson $providerFile $f
    Set-Content (Join-Path $tree 'local-only.log') 'Unique debug capture'
    $answer = Cmd no-ci close @{Message='Deliver without CI'}
    Check ($answer.reason -eq 'local_files' -and $answer.pr) 'Local evidence was removed during publication.'
    Remove-Item -LiteralPath (Join-Path $tree 'local-only.log')
    $f = ReadJson $providerFile
    $original = $f.pulls[1].headRefOid
    $treeId = RunGit $repository @('rev-parse',"$original^{tree}")
    $f.pulls[1].headRefOid = RunGit $repository @('commit-tree',$treeId,'-p',$original,'-m','Later correction')
    WriteJson $providerFile $f
    $answer = Cmd no-ci close
    Check ($answer.integration -eq 'open_no_ci' -and !(Test-Path $tree)) 'No-CI checkout was retained.'
    Check ((Cmd no-ci follow).status -eq 'open_no_ci' -and (ReadJson $providerFile).pulls[1].state -eq 'OPEN') 'No-CI pull request merged.'
    $tree = Join-Path $fixture 'unpublished-base'
    Cmd unpublished create @{Kind='implementation';Branch='task/unpublished';Path=$tree;Revision=$delivered;Reason='Exercise an unpublished starting revision'} | Out-Null
    Add-Content (Join-Path $tree 'PROJECT.md') 'Task edit'
    RunGit $tree @('add','PROJECT.md')
    Cmd unpublished close @{Message='Task edit only'} '*outside the authorized base*' | Out-Null
    Check ((Test-Path $tree) -and (ReadJson $providerFile).pulls.Count -eq 2) 'Unrelated starting history escaped the task.'
    "PASS: $checks task worktree assertions"
} finally {
    foreach ($name in $oldEnv.Keys) { [Environment]::SetEnvironmentVariable($name,$oldEnv[$name]) }
    $target = [IO.Path]::GetFullPath($fixture)
    if ([IO.Path]::GetDirectoryName($target) -ne $temp.TrimEnd('\','/') -or
        [IO.Path]::GetFileName($target) -notmatch '^vaw-worktree-[a-f0-9]{32}$') { throw 'Unsafe fixture cleanup.' }
    if ([IO.Directory]::Exists($target)) { Remove-Item -LiteralPath $target -Recurse -Force }
}
