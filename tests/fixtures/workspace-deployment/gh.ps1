$ErrorActionPreference = 'Stop'
$cli = @($args)
function Argument([string]$Name) { $cli[[array]::IndexOf($cli,$Name)+1] }
function Save { $state | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $file }
$kind = if ($cli[0] -eq 'pr') { Argument '--repo' } else { $cli | Where-Object { $_ -like 'repos/*' } }
if ($kind -cnotmatch '^(?:github\.com|repos)/fixture/(engine|consumer)(?:/|$)') { throw 'Unknown test provider.' }
$name = $Matches[1]
$file = Join-Path $env:VAW_DEPLOYMENT_FIXTURE "$name.provider.json"
$bare = Join-Path $env:VAW_DEPLOYMENT_FIXTURE "$name.git"
$state = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -AsHashtable
if ($cli[0] -eq 'pr') {
    switch ($cli[1]) {
        'list' {
            $matches = @($state.pulls | Where-Object {
                $_.headRefName -ceq (Argument '--head') -and $_.baseRefName -ceq (Argument '--base')
            })
            ConvertTo-Json -InputObject $matches -Depth 12 -Compress
        }
        'view' { $state.pulls | Where-Object number -eq $cli[2] | ConvertTo-Json -Depth 12 -Compress }
        'create' {
            $topic = Argument '--head'
            $head = & $env:VAW_DEPLOYMENT_GIT -C $bare rev-parse --verify "refs/heads/$topic"
            if ($LASTEXITCODE) { throw 'No matching remote topic.' }
            $number = 1 + $state.pulls.Count
            $state.pulls += @{
                number=$number; url="https://github.com/fixture/$name/pull/$number"; state='OPEN'
                headRefOid=$head; headRefName=$topic; baseRefName=(Argument '--base')
                isCrossRepository=$false; isDraft=$false; mergeStateStatus='CLEAN'; reviewDecision=''; mergeCommit=$null
            }
            Save
            if ($state.loseCreate) { throw 'Simulated lost create response.' }
        }
        default { throw 'Unexpected fixture PR operation.' }
    }
} elseif ($kind -ceq "repos/fixture/$name") {
    @{delete_branch_on_merge=[bool]$state['deleteBranchOnMerge']} | ConvertTo-Json -Compress
} elseif ($kind -match '/commits/([a-f0-9]{40})/check-runs\?') {
    $run = @{name='build';app=@{id=123};head_sha=$Matches[1];status='completed';conclusion=$state.check}
    ConvertTo-Json -InputObject @(@{check_runs=@($run)}) -Depth 12 -Compress
} elseif ($kind -match '/pulls/([0-9]+)/merge$' -and (Argument '--method') -ceq 'PUT') {
    $pr = $state.pulls | Where-Object number -eq $Matches[1]
    if ($cli -cnotcontains "sha=$($pr.headRefOid)" -or $state.denyMerge) { throw 'Simulated provider merge denial.' }
    $base = "refs/heads/$($pr.baseRefName)"
    $before = & $env:VAW_DEPLOYMENT_GIT -C $bare rev-parse $base
    & $env:VAW_DEPLOYMENT_GIT -C $bare merge-base --is-ancestor $before $pr.headRefOid
    if ($LASTEXITCODE) { throw 'Fixture only simulates fast-forwardable merges.' }
    & $env:VAW_DEPLOYMENT_GIT -C $bare update-ref $base $pr.headRefOid $before
    if ($LASTEXITCODE) { throw 'Fixture could not update base.' }
    $pr.state = 'MERGED'
    $pr.mergeCommit = @{oid=$pr.headRefOid}
    Save
    if ($state.loseMerge) { throw 'Simulated lost merge response.' }
    '{"merged":true}'
} else { throw "Unexpected provider route '$kind'." }
exit 0
