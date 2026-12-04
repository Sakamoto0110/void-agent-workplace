# GitHub.com, same-repository pull requests. All provider operations address one PR or commit.
function Invoke-ClosureGh {
    param([string[]]$Arguments)
    $result = & gh @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "GitHub request failed: $($result -join ' ')" }
    return $result
}

function Get-DeliveryUrl($Repository, $Delivery) {
    if ($binding.remoteName -cne $Delivery.remote -or $binding.remoteIdentity -ine "remote:github.com/$($Delivery.repository)") {
        throw 'Delivery does not match the remote selected by the binding.'
    }
    $urls = @(Invoke-ClosureGit $Repository @('remote','get-url','--push','--all',$Delivery.remote))
    if ($urls.Count -ne 1 -or $urls[0] -cnotmatch '^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)') {
        throw 'Expected a single GitHub push destination.'
    }
    $identity = ConvertTo-VoidAgentRemoteIdentity -RemoteUrl $urls[0]
    if ($identity -ine "remote:github.com/$($Delivery.repository)") { throw 'Push destination differs from the selected project policy.' }
    return $urls[0]
}

function Get-TaskPullRequest($Delivery, $State) {
    $fields = 'number,url,state,headRefOid,headRefName,baseRefName,isCrossRepository,isDraft,mergeStateStatus,reviewDecision,mergeCommit'
    $target = "github.com/$($Delivery.repository)"
    if ($State.pr) {
        $json = Invoke-ClosureGh @('pr','view',([string]$State.pr),'--repo',$target,'--json',$fields)
        $pull = ($json -join "`n") | ConvertFrom-Json
    } else {
        $json = Invoke-ClosureGh @('pr','list','--repo',$target,'--head',$State.branch,'--base',$Delivery.base,'--state','all','--json',$fields)
        $matches = @(($json -join "`n" | ConvertFrom-Json) | Where-Object { $_ -and $_.isCrossRepository -eq $false -and $_.headRefName -ceq $State.branch -and $_.baseRefName -ceq $Delivery.base })
        if (!$matches.Count) { return $null }
        if ($matches.Count -ne 1) { throw 'Multiple pull requests match this delivery.' }
        $pull = $matches[0]
    }
    if ($pull.isCrossRepository -ne $false -or $pull.headRefName -cne $State.branch -or $pull.baseRefName -cne $Delivery.base) {
        throw 'The pull request no longer matches the project destination.'
    }
    return $pull
}

function Test-PullContainsDelivery($Delivery, $State, $Pull) {
    if ($Pull.headRefOid -ceq $State.commit) { return $true }
    if ($Pull.headRefOid -cnotmatch '^[0-9a-f]{40}$') { throw 'Missing valid PR HEAD.' }
    $route = "repos/$($Delivery.repository)/compare/$($State.commit)...$($Pull.headRefOid)"
    $json = Invoke-ClosureGh @('api','--hostname','github.com',$route)
    $comparison = ($json -join "`n") | ConvertFrom-Json
    return $comparison.status -ceq 'ahead' -and $comparison.merge_base_commit.sha -ceq $State.commit
}

function Publish-TaskCommit($Repository, $Delivery, $State, [string]$ExpectedBase) {
    $url = Get-DeliveryUrl $Repository $Delivery
    $pull = Get-TaskPullRequest $Delivery $State
    if ($pull) {
        if ((!$State.pushed -and !$State.pr -and $pull.headRefOid -cne $State.commit) -or
            $pull.state -cnotin @('OPEN','MERGED') -or !(Test-PullContainsDelivery $Delivery $State $pull)) {
            throw 'The existing pull request does not preserve this delivery.'
        }
        return $pull
    }
    if ($State.pr) { throw 'The recorded pull request is unavailable.' }
    $baseRef = "refs/heads/$($Delivery.base)"
    $base = @(Invoke-ClosureGit $Repository @('ls-remote','--refs',$url,$baseRef))
    if ($base.Count -ne 1 -or $base[0] -cnotmatch ('^([0-9a-f]{40,64})\t' + [regex]::Escape($baseRef) + '$')) {
        throw 'The authorized remote base branch is unavailable.'
    }
    $baseCommit = $Matches[1]
    if ($ExpectedBase -and $baseCommit -cne $ExpectedBase) { throw 'The remote base changed after qualification.' }
    # Only fetch objects when the primary checkout does not yet know the remote base.
    $null = & git -C $Repository cat-file -e "$baseCommit^{commit}" 2>$null
    if ($LASTEXITCODE) {
        Invoke-ClosureGit $Repository @('fetch','--no-write-fetch-head','--no-tags','--recurse-submodules=no',$url,$baseRef) | Out-Null
    }
    try { Invoke-ClosureGit $Repository @('merge-base','--is-ancestor',$State.start,$baseCommit) | Out-Null }
    catch { throw 'The topic starts with history outside the authorized base. Review it before publishing.' }

    $ref = "refs/heads/$($State.branch)"
    $remoteRef = @(Invoke-ClosureGit $Repository @('ls-remote','--refs',$url,$ref))
    if (!$remoteRef.Count) {
        # Compare-and-create. The empty lease cannot replace an existing ref, even in a race.
        Invoke-ClosureGit $Repository @('push','--no-follow-tags','--recurse-submodules=no',"--force-with-lease=${ref}:",$url,"$($State.commit):$ref") | Out-Null
    } elseif ($remoteRef.Count -ne 1 -or $remoteRef[0] -cne "$($State.commit)`t$ref") {
        throw 'The remote branch already points to a different commit.'
    }
    $State.pushed = $true
    Save-TaskState
    $title = Invoke-ClosureGit $Repository @('log','-1','--format=%s',$State.commit)
    $body = "Deliver task $($State.task) at $($State.commit)."
    Invoke-ClosureGh @('pr','create','--repo',"github.com/$($Delivery.repository)",'--base',$Delivery.base,'--head',$State.branch,'--title',$title,'--body',$body) | Out-Null
    $pull = Get-TaskPullRequest $Delivery $State
    if (!$pull -or $pull.headRefOid -cne $State.commit -or $pull.state -cnotin @('OPEN','MERGED')) {
        throw 'Delivery has no open or merged pull request verified at the delivered commit.'
    }
    return $pull
}

function Get-StatusVerdict($Api, $Head, $Expected) {
    $route = "$Api/commits/$Head/statuses?per_page=100"
    $json = Invoke-ClosureGh @('api','--hostname','github.com','--paginate','--slurp',$route)
    $pages = ConvertFrom-Json -InputObject ($json -join "`n") -NoEnumerate
    $statuses = foreach ($page in $pages) { $page }
    foreach ($check in $Expected) {
        # The endpoint returns newest first. An older success cannot override a newer publisher or failure.
        $latest = $statuses | Where-Object context -eq $check.context | Select-Object -First 1
        if (!$latest -or $latest.state -ceq 'pending') { return 'awaiting_checks' }
        if ($latest.creator.id -ne $check.creatorId -or $latest.state -cne 'success') { return 'checks_not_passed' }
    }
    return 'passed'
}

function Get-RunVerdict($Api, $Head, $Expected) {
    $endpoint = "$Api/commits/$Head/check-runs?filter=latest&per_page=100"
    $json = Invoke-ClosureGh @('api','--hostname','github.com','--paginate','--slurp',$endpoint)
    $pages = ($json -join "`n") | ConvertFrom-Json
    $runs = @($pages | ForEach-Object { $_.check_runs } | Where-Object { $_ })
    foreach ($check in $Expected) {
        $matching = @($runs | Where-Object { $_.name -ceq $check.name -and $_.app.id -eq $check.appId })
        if (!$matching.Count) { return 'awaiting_checks' }
        foreach ($run in $matching) {
            if ($run.head_sha -cne $Head) { return 'stale_checks' }
            if ($run.status -cne 'completed') { return 'awaiting_checks' }
            if ($run.conclusion -cne 'success') { return 'checks_not_passed' }
        }
    }
    return 'passed'
}

function Get-TaskIntegration($Delivery, $State, [switch]$ObserveOnly, [string]$ExactHead) {
    $pull = Get-TaskPullRequest $Delivery $State
    if (!$pull) { throw 'The verified pull request could not be found.' }
    if ($ExactHead -and $pull.headRefOid -cne $ExactHead) { return 'delivery_replaced' }
    if (!(Test-PullContainsDelivery $Delivery $State $pull)) { return 'delivery_replaced' }
    if ($pull.state -ceq 'MERGED' -and !$ExactHead) { return 'merged' }
    if ($pull.state -cnotin 'OPEN','MERGED') { return 'closed' }
    if (!$Delivery.expectedChecks.Count) { return 'open_no_ci' }
    $api = "repos/$($Delivery.repository)"
    $head = $pull.headRefOid
    $checks = @($Delivery.expectedChecks | Where-Object { $_.PSObject.Properties['appId'] })
    if ($checks.Count) {
        $verdict = Get-RunVerdict $api $head $checks
        if ($verdict -ne 'passed') { return $verdict }
    }
    $statuses = @($Delivery.expectedChecks | Where-Object { $_.PSObject.Properties['creatorId'] })
    if ($statuses.Count) {
        $verdict = Get-StatusVerdict $api $head $statuses
        if ($verdict -ne 'passed') { return $verdict }
    }
    if ($pull.state -ceq 'MERGED') { return 'merged' }
    if (!$Delivery.mergeMethod) { return 'passed_open' }
    if ($pull.isDraft -ne $false -or $pull.reviewDecision -cnotin @('', $null, 'APPROVED')) { return 'review_blocked' }
    if ($pull.mergeStateStatus -ceq 'UNKNOWN') { return 'awaiting_provider' }
    if ($pull.mergeStateStatus -cne 'CLEAN') { return 'merge_blocked' }
    if ($ObserveOnly) { return 'ready' }
    # The provider compares the SHA at mutation time and applies repository rules.
    $json = Invoke-ClosureGh @('api','--hostname','github.com','--method','PUT',"$api/pulls/$($pull.number)/merge",'-f',"sha=$head",'-f',"merge_method=$($Delivery.mergeMethod)")
    $answer = ($json -join "`n") | ConvertFrom-Json
    if ($answer.merged -ne $true) { return 'merge_blocked' }
    return 'merged'
}
