function Invoke-DeployGitHub([string[]]$Arguments) {
    $result = & gh @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "GitHub request failed: $($result -join ' ')" }
    return ($result -join [Environment]::NewLine)
}

function Get-DeployPullRequest($Member, $Item) {
    $target = "github.com/$($Member.delivery.repository)"
    $fields = 'number,url,state,headRefOid,headRefName,baseRefName,isCrossRepository,isDraft,mergeStateStatus,reviewDecision,mergeCommit'
    if ($Item.pr) {
        $pull = Invoke-DeployGitHub @('pr','view',([string]$Item.pr),'--repo',$target,'--json',$fields) | ConvertFrom-Json -AsHashtable
        if (!$pull -or $pull.number -ne $Item.pr) { throw "The recorded pull request is unavailable for '$($Member.id)'." }
    } else {
        $matching = @(Invoke-DeployGitHub @('pr','list','--repo',$target,'--head',$Item.branch,'--base',$Member.baseBranch,
            '--state','all','--json',$fields) | ConvertFrom-Json -AsHashtable |
            Where-Object { $_.isCrossRepository -eq $false -and $_.headRefName -ceq $Item.branch -and $_.baseRefName -ceq $Member.baseBranch })
        if (!$matching.Count) { return }
        if ($matching.Count -ne 1) { throw "Multiple pull requests match the delivery for '$($Member.id)'." }
        $pull = $matching[0]
    }
    if ($pull.isCrossRepository -ne $false -or $pull.headRefName -cne $Item.branch -or $pull.baseRefName -cne $Member.baseBranch) {
        throw "The pull request does not match the bound delivery for '$($Member.id)'."
    }
    return $pull
}

function Assert-DeployBranchRetention($Member) {
    $repository = Invoke-DeployGitHub @('api','--hostname','github.com',"repos/$($Member.delivery.repository)") |
        ConvertFrom-Json -AsHashtable
    if ($repository['delete_branch_on_merge'] -isnot [bool] -or $repository['delete_branch_on_merge']) {
        throw "Automatic branch deletion must be confirmed disabled for '$($Member.id)'."
    }
}

function Publish-DeployTopic($Member, $Item) {
    $pull = Get-DeployPullRequest $Member $Item
    if (!$pull) {
        $ref = "refs/heads/$($Item.branch)"
        $remoteHead = Get-DeployRemoteTip $Member $ref -Optional
        if (!$remoteHead) {
            # An empty expected value permits creation only.
            Invoke-DeployGit $Member.root @('push','--no-follow-tags','--recurse-submodules=no',
                "--force-with-lease=${ref}:",$Member.pushUrl,"$($Item.head):$ref") | Out-Null
        } elseif ($remoteHead -cne $Item.head) {
            throw "The remote topic already points to a different commit for '$($Member.id)'."
        }
        $title = Invoke-DeployGit $Member.root @('log','-1','--format=%s',$Item.head)
        Invoke-DeployGitHub @('pr','create','--repo',"github.com/$($Member.delivery.repository)",'--base',$Member.baseBranch,
            '--head',$Item.branch,'--title',$title,'--body',"Deliver reconciled commit $($Item.head).") | Out-Null
        $pull = Get-DeployPullRequest $Member $Item
    }
    if (!$pull -or $pull.headRefOid -cne $Item.head -or $pull.state -cnotin 'OPEN','MERGED') {
        throw "Delivery requires an open or merged pull request at the reviewed commit for '$($Member.id)'."
    }
    if ((Get-DeployRemoteTip $Member "refs/heads/$($Item.branch)" -Optional) -cne $Item.head) {
        throw "GitHub did not retain the exact delivery branch for '$($Member.id)'."
    }
    return $pull
}

function Get-DeployChecks($Member, [string]$Head) {
    $route = "repos/$($Member.delivery.repository)/commits/$Head"
    $checks = @($Member.delivery.expectedChecks | Where-Object { $_.Contains('appId') })
    if ($checks.Count) {
        $pages = Invoke-DeployGitHub @('api','--hostname','github.com','--paginate','--slurp',"$route/check-runs?filter=latest&per_page=100") |
            ConvertFrom-Json -AsHashtable
        $runs = @($pages | ForEach-Object { $_.check_runs } | Where-Object { $_ })
        foreach ($check in $checks) {
            $matching = @($runs | Where-Object { $_.name -ceq $check.name -and $_.app.id -eq $check.appId })
            if (!$matching.Count) { return 'awaiting_checks' }
            foreach ($run in $matching) {
                if ($run.head_sha -cne $Head) { return 'stale_checks' }
                if ($run.status -cne 'completed') { return 'awaiting_checks' }
                if ($run.conclusion -cne 'success') { return 'checks_not_passed' }
            }
        }
    }
    $checks = @($Member.delivery.expectedChecks | Where-Object { $_.Contains('creatorId') })
    if ($checks.Count) {
        $pages = Invoke-DeployGitHub @('api','--hostname','github.com','--paginate','--slurp',"$route/statuses?per_page=100") |
            ConvertFrom-Json -AsHashtable -NoEnumerate
        $statuses = foreach ($page in $pages) { $page }
        foreach ($check in $checks) {
            # GitHub returns newest statuses first.
            $latest = $statuses | Where-Object context -CEQ $check.context | Select-Object -First 1
            if (!$latest -or $latest.state -ceq 'pending') { return 'awaiting_checks' }
            if ($latest.creator.id -ne $check.creatorId -or $latest.state -cne 'success') { return 'checks_not_passed' }
        }
    }
    return 'passed'
}

function Get-DeployMergeResult($Member, $Item, [switch]$Merge) {
    $pull = Get-DeployPullRequest $Member $Item
    if (!$pull) { throw "The verified pull request could not be found for '$($Member.id)'." }
    if ($pull.headRefOid -cne $Item.head) { return @{status='delivery_replaced'} }
    if ($pull.state -cnotin 'OPEN','MERGED') { return @{status='closed'} }
    $verdict = Get-DeployChecks $Member $Item.head
    if ($verdict -ne 'passed') { return @{status=$verdict} }
    if ($pull.state -ceq 'OPEN') {
        if ($pull.isDraft -ne $false -or $pull.reviewDecision -cnotin @('', $null, 'APPROVED')) { return @{status='review_blocked'} }
        if ($pull.mergeStateStatus -ceq 'UNKNOWN') { return @{status='awaiting_provider'} }
        if ($pull.mergeStateStatus -cne 'CLEAN') { return @{status='merge_blocked'} }
        if (!$Merge) { return @{status='ready'} }
        Assert-DeployRefs
        Assert-DeployBranchRetention $Member
        $route = "repos/$($Member.delivery.repository)/pulls/$($pull.number)/merge"
        $answer = Invoke-DeployGitHub @('api','--hostname','github.com','--method','PUT',$route,'-f',"sha=$($Item.head)",
            '-f',"merge_method=$($Member.delivery.mergeMethod)") | ConvertFrom-Json -AsHashtable
        if ($answer.merged -ne $true) { return @{status='merge_blocked'} }
        $pull = Get-DeployPullRequest $Member $Item
    }
    if ($pull.state -cne 'MERGED' -or $pull.headRefOid -cne $Item.head -or $pull.mergeCommit.oid -cnotmatch '^[0-9a-f]{40}$') {
        throw "GitHub has not confirmed the exact merge for '$($Member.id)'."
    }
    Assert-DeployTopic $Member $Item
    return @{status='merged';mergeCommit=$pull.mergeCommit.oid}
}
