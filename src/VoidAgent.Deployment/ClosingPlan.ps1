function Get-DeployTopicWorktrees($Member, [string]$Branch, [string]$Disposition) {
    $inventory = (Invoke-DeployGit $Member.root @('worktree','list','--porcelain','-z') -ReadOnly) -join "`n"
    if (!$inventory.EndsWith("`0`0")) { throw 'The Git worktree inventory is incomplete.' }
    foreach ($record in $inventory.Split("`0`0", [StringSplitOptions]::RemoveEmptyEntries)) {
        $fields = $record.Split([char]0)
        if (!$fields[0].StartsWith('worktree ', [StringComparison]::Ordinal)) { throw 'Invalid Git worktree inventory.' }
        if ("branch refs/heads/$Branch" -cnotin $fields) { continue }
        $path = $fields[0].Substring('worktree '.Length)
        $entry = @{path=$path;gitState='unverified';activeUse='unverified';status='held';reason=$null}
        if ($Disposition -ceq 'retain') {
            $entry.status = 'retained'
            $entry.reason = 'workspace_policy'
        } elseif ($fields -cmatch '^(?:locked|prunable)(?: |$)') {
            $entry.reason = 'locked_or_unavailable'
        } else {
            try {
                Assert-DeployCheckout ([IO.Path]::GetFullPath($path)) $Branch -Clean -ReadOnly
                $entry.gitState = 'clean'
                $entry.reason = 'active_use_unverified'
            } catch {
                $entry.gitState = 'blocked'
                $entry.reason = $_.Exception.Message
            }
        }
        $entry
    }
}

function Get-DeployProjectClosingPlan($Member, $Item) {
    $result = @{
        profileId=$Member.id; repository=$Member.root; baseBranch=$Member.baseBranch; branch=$Item['branch']
        reviewedHead=$Item['head']; pullRequest=$Item['pr']; recordedMerge=$Item['mergeCommit']; observedBase=$null
        integration='unverified'; worktrees=@(); worktreeObservation='unverified'
        localBranch=@{status='held';tip=$null;reason='integration_unverified';activeUse='unverified'}
        remoteBranch=@{status='retained';tip=$null}
    }
    if ($Item['topic'] -eq $false) {
        $result.localBranch.status = $result.remoteBranch.status = $result.worktreeObservation = 'not_applicable'
        $result.localBranch.reason = 'unchanged_member'
        return $result
    }
    if ($Item['topic'] -ne $true -or !$Item['branch'] -or $Item['branch'] -ceq $Member.baseBranch -or
        !$Item['pr'] -or $Item['head'] -cnotmatch '^[a-f0-9]{40}$' -or $Item['mergeCommit'] -cnotmatch '^[a-f0-9]{40}$') {
        return $result
    }

    $worktreeDisposition = 'report'
    if ($Member.postDeployment) {
        $worktreeDisposition = $Member.postDeployment.worktrees
        if ($Member.postDeployment.localBranch -ceq 'retain') {
            $result.localBranch.status = 'retained'
            $result.localBranch.reason = 'workspace_policy'
        }
    }
    $topicRef = "refs/heads/$($Item.branch)"
    try {
        Invoke-DeployGit $Member.root @('check-ref-format',$topicRef) -ReadOnly | Out-Null
        $result.localBranch.tip = Invoke-DeployGit $Member.root @('for-each-ref','--format=%(objectname) %(refname)',$topicRef) -ReadOnly |
            Where-Object { $_.EndsWith(" $topicRef", [StringComparison]::Ordinal) } |
            ForEach-Object { ($_ -split ' ',2)[0] }
        $result.worktrees = @(Get-DeployTopicWorktrees $Member $Item.branch $worktreeDisposition)
        $result.worktreeObservation = 'observed'
    } catch {
        if ($result.localBranch.status -ceq 'held') { $result.localBranch.reason = 'local_observation_failed' }
        return $result
    }

    try {
        $result.remoteBranch.tip = Get-DeployRemoteTip $Member $topicRef -Optional
        $pull = Get-DeployPullRequest $Member $Item
        if ($pull.state -ceq 'MERGED' -and $pull.headRefOid -ceq $Item.head -and $pull.mergeCommit.oid -ceq $Item.mergeCommit) {
            $result.observedBase = Get-DeployRemoteTip $Member "refs/heads/$($Member.baseBranch)"
            Invoke-DeployGit $Member.root @('merge-base','--is-ancestor',$Item.mergeCommit,$result.observedBase) -ReadOnly | Out-Null
            $result.integration = 'verified'
        }
    } catch {
        $result.integration = 'unavailable'
    }

    $local = $result.localBranch
    if ($local.status -ceq 'held') {
        if (!$local.tip) {
            $local.status = 'absent'
            $local.reason = $null
        } elseif ($result.worktrees.Count) {
            $local.reason = 'checked_out'
        } elseif ($local.tip -cne $Item.head) {
            $local.reason = 'local_topic_moved'
        } elseif ($result.integration -ceq 'verified') {
            if ($result.remoteBranch.tip -ceq $Item.head) {
                $local.status = 'review'
                $local.reason = 'active_use_unverified'
            } else {
                $local.reason = 'remote_topic_changed_or_missing'
            }
        }
    }
    return $result
}

function Get-DeployClosingPlan($Record, $Workplace, [string]$PolicyPath, [bool]$DeploymentHeld) {
    $report = @{
        status='held'; mode='report_only'; id=$Record['id']; deploymentStatus=$Record['status']; phase=$Record['phase']
        deploymentHeld=$DeploymentHeld
        worktreeClosureFrozen=(Test-VoidAgentCapabilityFreeze -Capability 'worktree-closure' -RuntimeRoot $runtimeRoot)
        reason=$null; projects=[ordered]@{}
    }
    if ($Record['sourceMode'] -cne 'reconciled-branch') {
        $report.reason = 'legacy_record'
    } elseif ($Record['status'] -cne 'completed' -or $Record['phase'] -cne 'completed') {
        $report.reason = 'deployment_not_completed'
    } elseif ($Record['projects'] -isnot [System.Collections.IDictionary]) {
        $report.reason = 'missing_delivery_records'
    } elseif ($Record['workspaceId'] -cne $Workplace.workplaceId -or
        $Record['policySha256'] -cne (Get-VoidAgentFileHash -Path $PolicyPath)) {
        $report.reason = 'policy_or_workspace_changed'
    } else {
        $policy = Read-DeployMap $PolicyPath 'workspace-deployment-policy'
        foreach ($member in @(Get-DeployMembers $Workplace $policy)) {
            $item = $Record['projects'][$member.id]
            if ($item -isnot [System.Collections.IDictionary]) {
                $report.projects[$member.id] = @{profileId=$member.id;status='held';reason='missing_delivery_record'}
            } else {
                $report.projects[$member.id] = Get-DeployProjectClosingPlan $member $item
            }
        }
        $report.status = 'report'
    }
    return $report
}
