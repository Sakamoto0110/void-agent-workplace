# A single local PR and commit-indexed provider replies. Every unknown call fails closed.
$ErrorActionPreference = 'Stop'
$file = Join-Path $env:VAW_CLOSURE_FIXTURE 'provider.json'
$fixture = Get-Content -Raw -LiteralPath $file | ConvertFrom-Json -AsHashtable
function Save { [IO.File]::WriteAllText($file, ($fixture | ConvertTo-Json -Depth 15)) }
function Field([string]$Name) { $argsList[[array]::IndexOf($argsList, $Name) + 1] }
$argsList = @($args)
if ($args[0] -eq 'pr') {
    if ((Field '--repo') -cne 'github.com/fixture/worktree-contract') { throw 'Wrong provider repository.' }
    switch ($args[1]) {
        'list' {
            $matches = @($fixture.pulls | Where-Object { $_.headRefName -ceq (Field '--head') -and $_.baseRefName -ceq (Field '--base') })
            ConvertTo-Json -InputObject $matches -Depth 10 -Compress
        }
        'view' { $fixture.pulls | Where-Object number -eq $args[2] | ConvertTo-Json -Depth 10 -Compress }
        'create' {
            $topic = Field '--head'
            $head = & $env:VAW_CLOSURE_GIT -C (Join-Path $env:VAW_CLOSURE_FIXTURE 'remote.git') rev-parse --verify "refs/heads/$topic"
            if ($LASTEXITCODE) { throw 'PR creation requires a pushed ref.' }
            $number = 1 + $fixture.pulls.Count
            $fixture.pulls += @{number=$number;url="https://github.com/fixture/worktree-contract/pull/$number";state='OPEN'
                headRefOid=$head;headRefName=$topic;baseRefName=(Field '--base');isCrossRepository=$false;isDraft=$false
                reviewDecision='';mergeStateStatus='CLEAN'}
            Save
            if ($fixture.loseReply) { throw 'Simulated loss of reply after PR creation.' }
        }
        default { throw 'Unsupported PR fixture command.' }
    }
} elseif ($args[0] -eq 'api' -and (Field '--hostname') -ceq 'github.com') {
    $route = @($args | Where-Object { $_ -like 'repos/*' })[0]
    switch -Regex ($route) {
        '^repos/fixture/worktree-contract/commits/([0-9a-f]{40})/check-runs\?filter=latest&per_page=100$' {
            if ($args -notcontains '--paginate' -or $args -notcontains '--slurp') { throw 'Missing pagination.' }
            $fixture.lastChecked = $Matches[1]
            Save
            ConvertTo-Json -InputObject @(@{check_runs=$fixture.runs}) -Depth 10 -Compress
        }
        '^repos/fixture/worktree-contract/commits/([0-9a-f]{40})/statuses\?per_page=100$' {
            $statuses = @($fixture.statuses | Where-Object sha -eq $Matches[1])
            ConvertTo-Json -InputObject @(,$statuses) -Depth 10 -Compress
        }
        '^repos/fixture/worktree-contract/compare/([0-9a-f]{40})\.\.\.([0-9a-f]{40})$' {
            $base = & $env:VAW_CLOSURE_GIT -C (Join-Path $env:VAW_CLOSURE_FIXTURE 'repository') merge-base $Matches[1] $Matches[2]
            @{status=$(if ($base -eq $Matches[1]) {'ahead'} else {'diverged'});merge_base_commit=@{sha=$base}} | ConvertTo-Json -Compress
        }
        '^repos/fixture/worktree-contract/pulls/([0-9]+)/merge$' {
            $pr = $fixture.pulls | Where-Object number -eq $Matches[1]
            if ($fixture.advanceOnMerge) {
                $pr.headRefOid = $fixture.advanceOnMerge
                $fixture.advanceOnMerge = $null
            }
            $fixture.mergeAttempts++
            Save
            if ((Field '--method') -ne 'PUT' -or $args -notcontains "sha=$($pr.headRefOid)" -or
                $args -notcontains 'merge_method=squash' -or $fixture.refuseMerge) { throw 'Provider rejected merge.' }
            $pr.state = 'MERGED'
            Save
            '{"merged":true}'
        }
        default { throw "Unsupported API fixture route $route" }
    }
} else { throw 'Unsupported provider command.' }
exit 0
