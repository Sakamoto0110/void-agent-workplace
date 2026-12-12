function Invoke-DeployGit([string]$Root, [string[]]$Arguments, [switch]$ReadOnly) {
    $options = @('--no-optional-locks')
    if ($ReadOnly) { $options += @('--no-lazy-fetch', '--no-replace-objects') }
    $output = & git @options -C $Root -c core.fsmonitor=false -c core.untrackedCache=false @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Git $($Arguments[0]) failed in '$Root': $($output -join ' ')" }
    if ($Arguments[0] -ceq 'status' -and @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }).Count) {
        throw "Git could not inspect all files at '$Root'."
    }
    $output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }
}

function Get-DeployRemoteTip($Member, [string]$Ref, [switch]$Optional) {
    $answer = @(Invoke-DeployGit $Member.root @('ls-remote','--refs',$Member.url,$Ref))
    if (!$answer.Count -and $Optional) { return }
    if ($answer.Count -ne 1 -or $answer[0] -cnotmatch ('^([a-f0-9]{40}(?:[a-f0-9]{24})?)\t' + [regex]::Escape($Ref) + '$')) {
        throw "Remote ref '$Ref' could not be verified for '$($Member.id)'."
    }
    return $Matches[1]
}

function Get-DeployBoundUrl([string]$Root, $Delivery, [switch]$Push) {
    $arguments = @('remote','get-url','--all')
    if ($Push) { $arguments += '--push' }
    $urls = @(Invoke-DeployGit $Root ($arguments + $Delivery.remote))
    if ($urls.Count -ne 1 -or $urls[0] -cnotmatch '^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)' -or
        (ConvertTo-VoidAgentRemoteIdentity -RemoteUrl $urls[0]) -ine "remote:github.com/$($Delivery.repository)") {
        throw 'The configured Git destination differs from the bound delivery repository.'
    }
    return $urls[0]
}

function Test-DeployAncestor([string]$Root, [string]$Ancestor, [string]$Tip) {
    $null = & git --no-optional-locks -C $Root merge-base --is-ancestor $Ancestor $Tip 2>$null
    if ($LASTEXITCODE -notin 0,1) { throw "Could not verify Git ancestry in '$Root'." }
    return $LASTEXITCODE -eq 0
}

function Get-DeployBase($Member) {
    $ref = "refs/heads/$($Member.baseBranch)"
    $tip = Get-DeployRemoteTip $Member $ref
    $null = & git --no-optional-locks -C $Member.root cat-file -e "$tip^{commit}" 2>$null
    if ($LASTEXITCODE) {
        Invoke-DeployGit $Member.root @('fetch','--no-write-fetch-head','--no-tags','--recurse-submodules=no',$Member.url,$ref) | Out-Null
        if ((Get-DeployRemoteTip $Member $ref) -cne $tip) { throw "The remote base moved during fetch for '$($Member.id)'." }
        Invoke-DeployGit $Member.root @('cat-file','-e',"$tip^{commit}") | Out-Null
    }
    return $tip
}

function Assert-DeployCheckout([string]$Root, [string]$Branch, [switch]$Clean, [switch]$ReadOnly) {
    Assert-DeployPath $Root
    $actualRoot = [IO.Path]::GetFullPath((Invoke-DeployGit $Root @('rev-parse','--show-toplevel') -ReadOnly:$ReadOnly))
    if ($actualRoot -ne $Root) { throw "Git checkout root changed: '$Root'." }
    $actual = Invoke-DeployGit $Root @('branch','--show-current') -ReadOnly:$ReadOnly
    if ($actual -cne $Branch) { throw "Expected branch '$Branch' at '$Root', observed '$actual'." }
    $admin = Invoke-DeployGit $Root @('rev-parse','--path-format=absolute','--absolute-git-dir') -ReadOnly:$ReadOnly
    foreach ($name in 'index.lock','MERGE_HEAD','CHERRY_PICK_HEAD','REVERT_HEAD','rebase-merge','rebase-apply','sequencer','BISECT_START') {
        if (Test-Path -LiteralPath (Join-Path $admin $name)) { throw "Git is busy at '$Root': $name." }
    }
    if ($Clean -and (Invoke-DeployGit $Root @('status','--porcelain=v1','--untracked-files=all') -ReadOnly:$ReadOnly)) {
        throw "The checkout is dirty: '$Root'."
    }
    if ($Clean -and (Invoke-DeployGit $Root @('ls-files','-v') -ReadOnly:$ReadOnly | Where-Object { $_ -cmatch '^[a-zS] ' })) {
        throw "The checkout has hidden index entries: '$Root'."
    }
}

function Assert-DeployBaseTracking($Member) {
    $ref = "refs/heads/$($Member.baseBranch)"
    $upstream = [string](Invoke-DeployGit $Member.root @('for-each-ref','--format=%(upstream:remotename) %(upstream:remoteref)',$ref))
    if ($upstream.Trim() -and $upstream -cne "$($Member.remote) $ref") {
        throw "Unexpected base upstream '$upstream' for '$($Member.id)'."
    }
}

function Assert-DeployTopic($Member, $Item) {
    $ref = "refs/heads/$($Item.branch)"
    if ((Invoke-DeployGit $Member.root @('show-ref','--verify','--hash',$ref)) -cne $Item.head) {
        throw "The reviewed delivery branch moved for '$($Member.id)'."
    }
    $upstream = [string](Invoke-DeployGit $Member.root @('for-each-ref','--format=%(upstream:remotename) %(upstream:remoteref)',$ref))
    $remoteTip = Get-DeployRemoteTip $Member $ref -Optional
    $topicUpstream = "$($Member.remote) $ref"
    if ($upstream.Trim() -and $upstream -cnotin @($topicUpstream, "$($Member.remote) refs/heads/$($Member.baseBranch)")) {
        throw "Unexpected upstream '$upstream' for '$($Member.id)/$($Item.branch)'."
    }
    if ($remoteTip -and $remoteTip -cne $Item.head) {
        throw "The selected topic already exists at a different remote commit for '$($Member.id)'."
    }
    if (!$remoteTip -and ($Item.delivered -or $upstream -ceq $topicUpstream)) {
        throw "The expected remote delivery branch for '$($Member.id)' is missing."
    }
}

function Get-DeploySources {
    $resolved = [ordered]@{}
    foreach ($member in $members) {
        $selection = $request.projects | Where-Object profileId -CEQ $member.id
        Assert-DeployCheckout $member.root $member.baseBranch -Clean
        Assert-DeployBaseTracking $member
        $base = Get-DeployBase $member
        $canonical = Invoke-DeployGit $member.root @('rev-parse','HEAD')
        if (!(Test-DeployAncestor $member.root $canonical $base)) { throw "The canonical base has unpublished work for '$($member.id)'." }
        $topic = $selection.branch -cne $member.baseBranch
        if ($topic) {
            Invoke-DeployGit $member.root @('check-ref-format',"refs/heads/$($selection.branch)") | Out-Null
        } elseif ($selection.commit -cne $base) {
            throw "An unchanged member must select the observed base commit for '$($member.id)'."
        }
        $resolved[$member.id] = @{
            profileId=$member.id; branch=$selection.branch; topic=$topic
            head=$selection.commit; base=$base; tree=$null
            delivered=$false; pr=$null; mergeCommit=$null; qualifiedBase=$null; synchronized=$null
        }
        if ($topic) { Assert-DeployTopic $member $resolved[$member.id] }
    }
    foreach ($member in $members) {
        $item = $resolved[$member.id]
        if ($item.topic) {
            $item.tree = Invoke-DeployGit $member.root @('merge-tree','--write-tree',$item.base,$item.head)
        } else {
            $item.tree = Invoke-DeployGit $member.root @('rev-parse',"$($item.base)^{tree}")
        }
        if ($item.tree -isnot [string] -or $item.tree -cnotmatch '^[a-f0-9]{40}([a-f0-9]{24})?$') {
            throw "The merge simulation did not produce a single valid tree for '$($member.id)'."
        }
    }
    return $resolved
}

function Assert-DeployRefs {
    foreach ($member in $members) {
        $item = $state.projects[$member.id]
        $tip = Get-DeployRemoteTip $member "refs/heads/$($member.baseBranch)"
        $expected = if ($item.synchronized) { $item.synchronized }
            elseif ($item.qualifiedBase) { $item.qualifiedBase }
            elseif ($item.mergeCommit) { $item.mergeCommit } else { $item.base }
        if ($tip -cne $expected) {
            throw "Base changed for '$($member.id)': expected $expected, observed $tip. Requalify the batch."
        }
        if ($item.synchronized) {
            Assert-DeployCheckout $member.root $member.baseBranch -Clean
            if ((Invoke-DeployGit $member.root @('rev-parse','HEAD')) -cne $item.synchronized) {
                throw "The synchronized primary checkout moved for '$($member.id)'."
            }
        }
        if ($item.topic) { Assert-DeployTopic $member $item }
    }
}

function Update-DeployQualificationInputs {
    $updated = [ordered]@{}
    foreach ($member in $members) {
        $item = $state.projects[$member.id]
        $copy = @{} + $item
        if ($item.topic) {
            Assert-DeployTopic $member $item
            if ($item.delivered -and !$item.mergeCommit) {
                $observed = Get-DeployMergeResult $member $item
                if ($observed.status -eq 'delivery_replaced') { throw "The remote topic changed for '$($member.id)'." }
                if ($observed.status -eq 'merged') { $copy.mergeCommit = $observed.mergeCommit }
            }
        }
        $tip = Get-DeployBase $member
        $prior = if ($copy.mergeCommit) { $copy.mergeCommit } else { $item.base }
        if (!(Test-DeployAncestor $member.root $prior $tip)) { throw "The remote base rewrote reviewed history for '$($member.id)'." }
        $copy.base = $tip
        $copy.qualifiedBase = if ($copy.mergeCommit) { $tip }
        $copy.synchronized = $null
        if ($copy.topic -and !$copy.mergeCommit) {
            $copy.tree = Invoke-DeployGit $member.root @('merge-tree','--write-tree',$tip,$item.head)
        } else {
            $copy.tree = Invoke-DeployGit $member.root @('rev-parse',"$tip^{tree}")
            if (!$copy.topic) { $copy.head = $tip }
        }
        if ($copy.tree -isnot [string] -or $copy.tree -cnotmatch '^[a-f0-9]{40}([a-f0-9]{24})?$') {
            throw "The refreshed merge simulation did not yield a valid tree for '$($member.id)'."
        }
        $updated[$member.id] = $copy
    }
    $state.projects = $updated
    $state.candidate = $null
    $state.integrated = $null
    $state.pending = $null
    $state.phase = 'qualification'
    Save-DeployState
}

function Sync-DeployBase($Member, $Item) {
    $common = Invoke-DeployGit $Member.root @('rev-parse','--path-format=absolute','--git-common-dir')
    $path = Join-Path $common 'vaw-base-sync.lock'
    Assert-DeployPath $path
    $lease = [IO.File]::Open($path,'OpenOrCreate','ReadWrite','None')
    try {
        Assert-DeployCheckout $Member.root $Member.baseBranch -Clean
        Assert-DeployBaseTracking $Member
        $head = Invoke-DeployGit $Member.root @('rev-parse','HEAD')
        $ref = "refs/heads/$($Member.baseBranch)"
        for ($attempt=0; $attempt -lt 3; $attempt++) {
            $tip = Get-DeployBase $Member
            $expected = if ($Item.mergeCommit) { $Item.mergeCommit } else { $Item.base }
            if (!(Test-DeployAncestor $Member.root $expected $tip) -or !(Test-DeployAncestor $Member.root $head $tip)) {
                throw "Fast-forward or merge ancestry verification failed for '$($Member.id)'."
            }
            Assert-DeployCheckout $Member.root $Member.baseBranch -Clean
            if ($head -cne $tip) {
                Invoke-DeployGit $Member.root @('merge','--ff-only','--no-edit',$tip) | Out-Null
            }
            $head = Invoke-DeployGit $Member.root @('rev-parse','HEAD')
            if ($head -ceq $tip -and (Get-DeployRemoteTip $Member $ref) -ceq $head) {
                $tracking = "refs/remotes/$($Member.remote)/$($Member.baseBranch)"
                $previous = [string](Invoke-DeployGit $Member.root @('for-each-ref','--format=%(objectname) %(refname)',$tracking) |
                    Where-Object { $_.EndsWith(" $tracking", [StringComparison]::Ordinal) } |
                    ForEach-Object { ($_ -split ' ',2)[0] })
                if ($previous -and !(Test-DeployAncestor $Member.root $previous $head)) {
                    throw "The recorded remote-tracking base diverged for '$($Member.id)'."
                }
                if ($previous -cne $head) {
                    $expectedTracking = if ($previous) { $previous } else { '0' * $head.Length }
                    Invoke-DeployGit $Member.root @('update-ref',$tracking,$head,$expectedTracking) | Out-Null
                }
                return $head
            }
        }
        throw "The remote base kept moving for '$($Member.id)'."
    } finally { $lease.Dispose() }
}
