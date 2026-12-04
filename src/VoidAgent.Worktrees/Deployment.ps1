function Assert-DeploymentTopic {
    Assert-TaskIdentity
    $hold = Get-LocalHold
    if ($hold) { throw "Task '$Task' is held: $hold." }
    if ($ExpectedHead -and (Invoke-ClosureGit $state.path @('rev-parse','HEAD')) -cne $ExpectedHead) {
        throw "Task '$Task' no longer has the qualified head."
    }
    if (!$ExpectedHead -or $DeploymentStep -eq 'prepare') {
        if (Invoke-ClosureGit $state.path @('--no-optional-locks','status','--porcelain=v1','--untracked-files=all')) {
            throw "Task '$Task' has unstaged or untracked changes after preparation."
        }
    }
}

function Get-DeploymentPull {
    param([switch]$Merge)

    if (!$state.pr -or $state.commit -cne $ExpectedHead) { throw "Task '$Task' has no qualified pull request." }
    $verdict = Get-TaskIntegration $policy.delivery $state -ExactHead $ExpectedHead -ObserveOnly:(!$Merge)
    if ($verdict -ne 'merged') { return @{status=$verdict;pr=$state.pr;url=$state.url} }
    $pull = Get-TaskPullRequest $policy.delivery $state
    if ($pull.state -cne 'MERGED' -or $pull.headRefOid -cne $ExpectedHead -or
        !$pull.PSObject.Properties['mergeCommit'] -or $pull.mergeCommit.oid -cnotmatch '^[0-9a-f]{40}$') {
        throw "Provider has not confirmed the merge commit for task '$Task'."
    }
    return @{status='merged';pr=$state.pr;url=$state.url;mergeCommit=$pull.mergeCommit.oid}
}

function Remove-DeploymentTask {
    $pull = Get-DeploymentPull
    if ($pull.status -ne 'merged') { throw "Task '$Task' has no confirmed merge." }
    Assert-OrdinaryPath $repository
    Invoke-ClosureGit $repository @('merge-base','--is-ancestor',$pull.mergeCommit,$ExpectedBase) | Out-Null
    $ref = "refs/heads/$($state.branch)"
    $remaining = @(Invoke-ClosureGit $repository @('for-each-ref','--format=%(objectname) %(refname)',$ref) |
        Where-Object { $_.EndsWith(" $ref", [StringComparison]::Ordinal) })
    if ($remaining.Count -and $remaining[0] -cne "$ExpectedHead $ref") {
        return @{status='held';reason='topic_ref_changed'}
    }
    if ($state.phase -eq 'releasing' -and !(Test-Path -LiteralPath $state.path) -and !(Test-Path -LiteralPath $state.admin)) {
        $state.phase = 'released'
        Save-TaskState
    }
    if ($state.phase -ne 'released') {
        Assert-TaskIdentity
        $hold = Get-RemovalHold $ExpectedHead
        if ($hold) { return @{status='held';reason=$hold} }
        if ($state.disposition -ceq 'retain') { return @{status='held';reason='retained_by_owner'} }
        $state.phase = 'releasing'
        Save-TaskState
        Invoke-ClosureGit $repository @('worktree','remove','--',$state.path) | Out-Null
        $state.phase = 'released'
        Save-TaskState
    }
    if (@(Invoke-ClosureGit $repository @('worktree','list','--porcelain') | Where-Object { $_ -ceq "branch $ref" }).Count) {
        return @{status='held';reason='topic_in_use'}
    }
    $null = & git -C $repository merge-base --is-ancestor $ExpectedHead $ExpectedBase 2>$null
    if ($LASTEXITCODE) { return @{status='held';reason='topic_commits_not_reachable'} }
    if ($remaining.Count) { Invoke-ClosureGit $repository @('update-ref','-d',$ref,$ExpectedHead) | Out-Null }
    if (!$AllowRemoteTopicDeletion) { return @{status='released';remoteTopic='retained'} }
    $url = Get-DeliveryUrl $repository $policy.delivery
    $remote = @(Invoke-ClosureGit $repository @('ls-remote','--refs',$url,$ref))
    if ($remote.Count -and ($remote.Count -ne 1 -or $remote[0] -cne "$ExpectedHead`t$ref")) {
        return @{status='held';reason='remote_topic_ref_changed'}
    }
    if ($remote.Count) {
        Invoke-ClosureGit $repository @('push','--no-follow-tags','--recurse-submodules=no',"--force-with-lease=${ref}:$ExpectedHead",$url,":$ref") | Out-Null
        if (Invoke-ClosureGit $repository @('ls-remote','--refs',$url,$ref)) {
            throw "Remote topic deletion was not confirmed for '$Task'."
        }
    }
    return @{status='released';remoteTopic='deleted'}
}

function Invoke-DeploymentTaskStep {
    if ($DeploymentStep -eq 'release') { return Remove-DeploymentTask }
    if ($state.phase -ne 'open' -or $state.disposition -ceq 'retain') { throw "Task '$Task' is unavailable for deployment." }
    if ($DeploymentStep -eq 'prepare') {
        Assert-TaskIdentity
        $hold = Get-LocalHold
        if ($hold) { throw "Task '$Task' is held: $hold." }
        if (Invoke-ClosureGit $state.path @('diff','--name-only')) { throw "Task '$Task' has unstaged changes." }
        if (Invoke-ClosureGit $state.path @('ls-files','--others','--exclude-standard')) { throw "Task '$Task' has untracked files." }
        Complete-TaskCommit
        $ExpectedHead = $state.commit
        Assert-DeploymentTopic
        return @{status='prepared';head=$state.commit;branch=$state.branch;start=$state.start;path=$state.path}
    }
    if (!$ExpectedHead -or $state.commit -cne $ExpectedHead) { throw "Task '$Task' has no matching prepared commit." }
    Assert-DeploymentTopic
    if ($DeploymentStep -eq 'publish') {
        $pull = Publish-TaskCommit $repository $policy.delivery $state -ExpectedBase $ExpectedBase
        if ($pull.headRefOid -cne $ExpectedHead) { throw "Task '$Task' was delivered at a different head." }
        $state.pr = $pull.number
        $state.url = $pull.url
        Save-TaskState
        return @{status='delivered';pr=$state.pr;url=$state.url}
    }
    return Get-DeploymentPull -Merge:($DeploymentStep -eq 'merge')
}
