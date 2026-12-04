function Invoke-ClosureGit {
    param([string]$Repository, [string[]]$Arguments)
    $output = & git -C $Repository -c core.fsmonitor=false -c core.untrackedCache=false @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Git $($Arguments[0]) failed: $($output -join ' ')" }
    if ($Arguments[0] -ceq 'status' -and @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }).Count) {
        throw 'Git could not inspect all local files for release.'
    }
    $output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }
}

function Get-AbsoluteGitPath($Repository, $Option) {
    [IO.Path]::GetFullPath((Invoke-ClosureGit $Repository @('rev-parse','--path-format=absolute',$Option)))
}

function Assert-OrdinaryPath([string]$Path) {
    for ($part = [IO.DirectoryInfo]::new($Path); $part; $part = $part.Parent) {
        $entry = Get-Item -LiteralPath $part.FullName -Force -ErrorAction SilentlyContinue
        if ($entry -and ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "A linked path cannot identify a task worktree: $($part.FullName)"
        }
    }
}

function Save-TaskState { Write-VoidAgentJsonFile -Path $record -Value $state | Out-Null }

function New-TaskWorktree {
    if (!$Path -or !$Kind -or [string]::IsNullOrWhiteSpace($Reason)) { throw 'Create requires Path, Kind and Reason.' }
    if ($Kind -eq 'test' -and !$IndependentInput) { throw 'Name the applicable validation-workspace exception with IndependentInput.' }
    if ($Kind -eq 'implementation') {
        if (!$Branch -or (!$policy.delivery -and $binding.bindingKind -ne 'local') -or
            ($policy.delivery -and $Branch -ieq $policy.delivery.base)) {
            throw 'Implementation requires a new topic branch and a local binding or delivery policy.'
        }
        $checkedBranch = Invoke-ClosureGit $repository @('check-ref-format','--branch',$Branch)
        if ($checkedBranch -cne $Branch) { throw 'Use a literal topic branch name.' }
        if ($policy.delivery -and $binding.bindingKind -ne 'local') {
            Invoke-ClosureGit $repository @('check-ref-format','--branch',$policy.delivery.base) | Out-Null
            Get-DeliveryUrl $repository $policy.delivery | Out-Null
        }
    } elseif ($Branch) { throw 'A test worktree uses detached HEAD.' }
    $target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    Assert-OrdinaryPath $target
    if ((Test-Path -LiteralPath $target) -or $target.StartsWith($common + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The destination must be new and outside Git administration.'
    }
    $start = Invoke-ClosureGit $repository @('rev-parse','--verify','--end-of-options',"$Revision^{commit}")
    $state = [ordered]@{
        schemaVersion=1; contractId='void.worktree-closure/1'
        task=$Task; token=[Guid]::NewGuid().ToString('N'); kind=$Kind; path=$target; reason=$Reason
        independentInput=$IndependentInput; branch=$Branch; requestedRevision=$Revision; start=$start; admin=$null; phase='creating'
        profile=$binding.profileId; revision=$binding.profileRevision; policyHash=$policyHash
        users=@(); disposition=$null; result=$null; evidence=$null; retainReason=$null; reviewAt=$null
        parent=$null; tree=$null; commit=$null; pushed=$false; pr=$null; url=$null
    }
    Save-TaskState
    return Resume-TaskCreation
}

function Resume-TaskCreation {
    if ($state.path -ne $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path) -or
        $state.kind -cne $Kind -or $state.branch -cne $Branch -or $state.requestedRevision -cne $Revision) {
        throw 'This task ID already identifies a different creation request.'
    }
    if ($state.phase -ne 'creating') {
        if ($state.phase -eq 'open') { Assert-TaskIdentity }
        return @{status=$state.phase;path=$state.path;task=$Task;revision=$state.start}
    }
    $target = $state.path
    $options = if ($Branch) { @('-b',$Branch) } else { @('--detach') }
    $claim = "VAW creation $($state.token)"
    if (!(Test-Path -LiteralPath $target)) {
        Invoke-ClosureGit $repository (@('worktree','add','--lock','--reason',$claim) + $options + @('--',$target,$state.start)) | Out-Null
    }
    Assert-OrdinaryPath $target
    $state.admin = Get-AbsoluteGitPath $target '--absolute-git-dir'
    if ((Split-Path -Parent $state.admin) -ne (Join-Path $common 'worktrees') -or
        (Get-AbsoluteGitPath $target '--show-toplevel') -ne $target) { throw 'Creation target no longer matches.' }
    $gitLock = Join-Path $state.admin 'locked'
    $tokenPath = Join-Path $state.admin 'vaw-task-token'
    if (Test-Path -LiteralPath $gitLock) {
        if ([IO.File]::ReadAllText($gitLock).TrimEnd() -cne $claim) { throw 'Worktree locked by another party.' }
        [IO.File]::WriteAllText($tokenPath, $state.token)
        Assert-TaskIdentity
        Invoke-ClosureGit $repository @('worktree','unlock','--',$target) | Out-Null
    } else { Assert-TaskIdentity }
    $state.phase = 'open'
    Save-TaskState
    return @{status='created';path=$target;task=$Task;revision=$state.start}
}

function Assert-TaskIdentity {
    Assert-OrdinaryPath $state.path
    Assert-OrdinaryPath $state.admin
    $admin = Get-AbsoluteGitPath $state.path '--absolute-git-dir'
    $link = Join-Path $state.path '.git'
    if ($admin -ne $state.admin -or (Split-Path -Parent $admin) -ne (Join-Path $common 'worktrees') -or
        (Get-AbsoluteGitPath $state.path '--git-common-dir') -ne $common -or
        (Get-AbsoluteGitPath $state.path '--show-toplevel') -ne $state.path -or
        [IO.Path]::GetFullPath([IO.File]::ReadAllText((Join-Path $admin 'gitdir')).Trim(),$admin) -ne $link -or
        [IO.File]::ReadAllText((Join-Path $admin 'vaw-task-token')) -cne $state.token) {
        throw 'Worktree identity differs from the creating task.'
    }
    $headRef = Invoke-ClosureGit $state.path @('rev-parse','--symbolic-full-name','HEAD')
    $expectedRef = if ($state.branch) { "refs/heads/$($state.branch)" } else { 'HEAD' }
    if ($headRef -cne $expectedRef) {
        throw 'The worktree no longer has its original branch or detached HEAD.'
    }
}

function Get-LocalHold {
    foreach ($name in 'locked','index.lock','MERGE_HEAD','CHERRY_PICK_HEAD','REVERT_HEAD','REBASE_HEAD','rebase-merge','rebase-apply','sequencer','BISECT_START') {
        if (Test-Path -LiteralPath (Join-Path $state.admin $name)) { return 'git_operation_or_lock' }
    }
}

function Get-RemovalHold($ExpectedHead) {
    if ($state.users.Count) { return 'active_users' }
    $hold = Get-LocalHold
    if ($hold) { return $hold }
    if ((Invoke-ClosureGit $state.path @('rev-parse','HEAD')) -cne $ExpectedHead) { return 'unpublished_head' }
    if (Invoke-ClosureGit $state.path @('status','--porcelain=v1','--ignored=matching','--untracked-files=all','--ignore-submodules=none')) {
        return 'local_files'
    }
    if (Invoke-ClosureGit $state.path @('ls-files','-v') | Where-Object { $_ -cmatch '^[a-zS] ' }) { return 'hidden_index_entries' }
    if ($state.kind -eq 'test' -and (Invoke-ClosureGit $state.path @('rev-list','-1',$ExpectedHead,'--not','--branches','--tags','--remotes'))) {
        return 'unreferenced_test_commit'
    }
    if (Test-Path -LiteralPath (Join-Path $state.admin 'config.worktree')) { return 'worktree_configuration' }
    # These refs belong only to this checkout, unlike ordinary branch and stash refs.
    if (Invoke-ClosureGit $state.path @('for-each-ref','--count=1','--format=%(refname)','refs/worktree','refs/bisect','refs/rewritten')) {
        return 'private_refs'
    }
    # Removal drops this worktree's HEAD reflog, including amended or reset commits.
    $heads = @(Invoke-ClosureGit $state.path @('reflog','show','--format=%H','HEAD') | Sort-Object -Unique)
    foreach ($old in $heads) {
        if ($old -cne $ExpectedHead -and (Invoke-ClosureGit $state.path @('rev-list','-1',$old,'--not',$ExpectedHead,'--branches','--tags','--remotes'))) {
            return 'unique_reflog'
        }
    }
}

function Complete-TaskCommit {
    $head = Invoke-ClosureGit $state.path @('rev-parse','HEAD')
    if ($state.commit) {
        if ($head -cne $state.commit) { throw 'Local HEAD changed after delivery was prepared.' }
        return
    }
    Invoke-ClosureGit $state.path @('merge-base','--is-ancestor',$state.start,$head) | Out-Null
    if (!$state.tree) {
        $indexTree = Invoke-ClosureGit $state.path @('write-tree')
        $headTree = Invoke-ClosureGit $state.path @('rev-parse','HEAD^{tree}')
        if ($indexTree -cne $headTree) {
            if ($state.users.Count) { throw 'The index is in use. Commit reviewed task changes before sharing the worktree.' }
            if ([string]::IsNullOrWhiteSpace($Message)) { throw 'Supply Message for the reviewed staged changes.' }
            $state.tree = $indexTree
            $state.parent = $head
            Save-TaskState
        }
    }
    if ($state.tree) {
        if ($head -ceq $state.parent) {
            if ((Invoke-ClosureGit $state.path @('write-tree')) -cne $state.tree -or !$Message) { throw 'The prepared index and commit message are required to resume.' }
            Invoke-ClosureGit $state.path @('commit','-m',$Message) | Out-Null
            $head = Invoke-ClosureGit $state.path @('rev-parse','HEAD')
        }
        if ((Invoke-ClosureGit $state.path @('rev-parse','HEAD^{tree}')) -cne $state.tree -or
            (Invoke-ClosureGit $state.path @('show','-s','--format=%P','HEAD')) -cne $state.parent) { throw 'Commit differs from the prepared delivery.' }
    }
    if ($head -ceq $state.start) { throw 'No implementation commit or reviewed staged changes to deliver.' }
    $state.commit = $head
    Save-TaskState
}

function Set-TaskDisposition {
    if (!$Disposition) {
        if ($state.kind -eq 'test' -and !$state.disposition) { throw 'Select a test evidence disposition before release.' }
        return
    }
    if ($Disposition -eq 'summary' -and [string]::IsNullOrWhiteSpace($Result)) {
        throw 'A reproducible test requires a compact result or diagnostic.'
    }
    if ($Disposition -eq 'retain' -and ([string]::IsNullOrWhiteSpace($Reason) -or !$ReviewAt -or $ReviewAt -le [DateTimeOffset]::UtcNow)) {
        throw 'Retention requires a reason and a review date.'
    }
    if ($Disposition -eq 'evidence') {
        if (!$EvidencePath) { throw 'Evidence requires a promoted file or directory.' }
        $proof = (Get-Item -LiteralPath $EvidencePath -Force).FullName
        Assert-OrdinaryPath $proof
        foreach ($excluded in $state.path,$common) {
            $separator = [IO.Path]::DirectorySeparatorChar
            if ($proof -eq $excluded -or $proof.StartsWith($excluded + $separator,[StringComparison]::OrdinalIgnoreCase) -or
                $excluded.StartsWith($proof.TrimEnd($separator) + $separator,[StringComparison]::OrdinalIgnoreCase)) {
                throw 'Promote evidence to a separate file or directory outside the worktree and Git administration.'
            }
        }
        $state.evidence = $proof
    }
    if ($Disposition -ne 'evidence') { $state.evidence = $null }
    $state.result = $Result
    $state.disposition = $Disposition
    $state.retainReason = $Reason
    $state.reviewAt = $ReviewAt
    Save-TaskState
}

function Close-TaskWorktree {
    if ($state.phase -eq 'released') { return @{status='released';pr=$state.url;commit=$state.commit} }
    if ($state.phase -eq 'releasing' -and !(Test-Path -LiteralPath $state.path) -and !(Test-Path -LiteralPath $state.admin)) {
        $state.phase = 'released'
        Save-TaskState
        return @{status='released';pr=$state.url;commit=$state.commit}
    }
    Assert-TaskIdentity
    Set-TaskDisposition
    if ($state.disposition -eq 'retain') {
        return @{status='retained';reason=$state.retainReason;reviewAt=$state.reviewAt;pr=$state.url}
    }
    $hold = Get-LocalHold
    if ($hold) { return @{status='held';reason=$hold;users=$state.users;pr=$state.url} }
    if ($state.users.Count -and !$state.commit) {
        # A consumer may be using the index. Publish only a reviewed, already committed HEAD.
        if ($state.kind -eq 'test' -or
            (Invoke-ClosureGit $state.path @('rev-parse','HEAD')) -ceq $state.start -or
            (Invoke-ClosureGit $state.path @('diff','--cached','--name-only'))) {
            return @{status='held';reason='active_users';users=$state.users;pr=$state.url}
        }
    }
    $expected = $state.start
    if ($state.kind -eq 'implementation') {
        Complete-TaskCommit
        if ($binding.bindingKind -eq 'local') {
            return @{status='held';reason='local_implementation';commit=$state.commit}
        }
        $pull = Publish-TaskCommit $repository $policy.delivery $state
        $state.pr = $pull.number
        $state.url = $pull.url
        Save-TaskState
        $expected = $state.commit
    }
    if ($state.users.Count) { return @{status='held';reason='active_users';users=$state.users;pr=$state.url} }
    if ($state.evidence) {
        Assert-OrdinaryPath $state.evidence
        if (!(Test-Path -LiteralPath $state.evidence)) { throw 'Promoted evidence is missing.' }
    }
    Assert-TaskIdentity
    $hold = Get-RemovalHold $expected
    if ($hold) { return @{status='held';reason=$hold;pr=$state.url;commit=$state.commit} }
    # Resolve and compare the absolute target immediately before ordinary Git removal.
    Assert-TaskIdentity
    $state.phase = 'releasing'
    Save-TaskState
    Invoke-ClosureGit $repository @('worktree','remove','--',$state.path) | Out-Null
    $state.phase = 'released'
    Save-TaskState
    return @{status='released';pr=$state.url;commit=$state.commit;evidence=$state.evidence}
}
