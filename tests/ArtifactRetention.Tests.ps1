[CmdletBinding()]
param([string]$Entry = (Join-Path $PSScriptRoot '../scripts/build-artifacts.ps1'))

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'fixtures/HeldOperations.ps1')

$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$fixture = Join-Path $temp ('vaw-retention-' + [guid]::NewGuid().ToString('N'))
$project = Join-Path $fixture 'project'
$runs = Join-Path $project '.local/runs'
$durable = Join-Path $project 'records'
$evidence = Join-Path $project 'proof.txt'
$seed = Join-Path $project 'build-seed.json'
$package = Join-Path $project 'delivery.zip'
$common = @{
    PolicyPath = Join-Path $fixture 'policy.json'
    DataRoot = Join-Path $fixture 'data'
    StoreRoot = Join-Path $fixture 'store'
}
$settings = @{ root=$project; workRoots=@('.local/runs','.local/other','records'); releaseBuildOutputs=$true }
$policy = @{ schemaVersion=2; contractId='void.workspace-cleanup/2'; mode='report'; projects=@($settings); holds=@() }
$checks = 0

function Assert-Retention([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
    $script:checks++
}

function Write-FixturePolicy {
    [IO.File]::WriteAllText($common.PolicyPath, ($policy | ConvertTo-Json -Depth 10))
}

function Invoke-Fixture([string]$Operation, [hashtable]$Options=@{}, [switch]$AllowRefusal) {
    $lines = @(& $Entry -Action $Operation @common @Options)
    $code = $LASTEXITCODE
    $value = ($lines -join [Environment]::NewLine) | ConvertFrom-Json
    if ($code -ne 0 -and !($AllowRefusal -and $code -eq 1 -and $value.status -in 'error','unavailable')) {
        throw "$Operation failed: $lines"
    }
    return $value
}

function New-FixtureItem([string]$Label, [hashtable]$Options=@{}, [switch]$AllowRefusal) {
    $create = @{ ItemName=$Label; By='tester'; Task='compile'; Purpose='Synthetic retention rehearsal'; Campaign='sample' }
    if (!$Options.ContainsKey('WorkRoot')) { $create.WorkRoot=$runs }
    if ($Options.ContainsKey('OutputKind') -and !$Options.ContainsKey('SeedPath')) { $create.SeedPath=$seed }
    return Invoke-Fixture new-item ($create + $Options) -AllowRefusal:$AllowRefusal
}

function New-FixtureOutput([string]$Label, [string]$Root=$runs, [switch]$Publish) {
    $options = if ($Publish) { @{ OutputKind='publish'; FinalPath=$package } } else { @{ OutputKind='build'; TemporaryOnly=$true } }
    $output = New-FixtureItem $Label ($options + @{ WorkRoot=$Root })
    [IO.File]::WriteAllText((Join-Path $output.path 'scratch.bin'), $Label)
    return $output
}

function Complete-FixtureOutput($Item, [hashtable]$Options=@{}, [string]$Outcome='succeeded', [switch]$AllowRefusal) {
    $finish = @{ Path=$Item.path; OutputId=$Item.record.outputId; Outcome=$Outcome; By='tester'; Task='compile'; EvidencePath=$evidence }
    if (!$Options.ContainsKey('Preview')) { $finish.Apply=$true }
    foreach ($key in $Options.Keys) { $finish[$key] = $Options[$key] }
    return Invoke-Fixture finish-output $finish -AllowRefusal:$AllowRefusal
}

function Assert-RefusedOutput($Item, [hashtable]$Options=@{}) {
    $before = Get-HeldFixtureSnapshot $Item.path
    $result = Complete-FixtureOutput $Item $Options -AllowRefusal
    Assert-Retention ($result.status -in 'error','held','report_only') "Unexpected refusal status for $($Item.path): $($result.status)"
    Assert-Retention ((Test-Path -LiteralPath $Item.path) -and (Get-HeldFixtureSnapshot $Item.path) -ceq $before) "Refusal modified $($Item.path)."
}

function Assert-ProtectedOutput($Item, [string]$Reason) {
    $before = Get-HeldFixtureSnapshot $fixture
    $preview = Complete-FixtureOutput $Item @{ Preview=$true }
    Assert-Retention ($preview.status -eq 'report_only' -and !$preview.eligible -and ($preview.reasons -join ' ') -match $Reason) "Preview missed $Reason."
    Assert-Retention ((Get-HeldFixtureSnapshot $fixture) -ceq $before) "Preview mutated the fixture for $Reason."
    Assert-RefusedOutput $Item
}

function Find-FixtureItem($Report, $Item) {
    $matchesByPath = @($Report.items | Where-Object path -EQ $Item.path)
    Assert-Retention ($matchesByPath.Count -eq 1) "Report lost or duplicated $($Item.path)."
    return $matchesByPath[0]
}

function Test-FixturePath([string]$Path) {
    $full = [IO.Path]::GetFullPath($Path)
    return $full.StartsWith($fixture + '\', [StringComparison]::OrdinalIgnoreCase)
}

function Set-FixtureAge($Item, [int]$Days) {
    # Preserve directory identity. Only content timestamps and the recorded interval move.
    $then = [DateTime]::UtcNow.AddDays(-$Days)
    $recordPath = Join-Path $Item.path 'vaw-item.json'
    $record = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json
    $record.createdAt = $then.AddHours(-1).ToString('o')
    if ($record.state -eq 'closed') { $record.closedAt = $then.ToString('o') }
    [IO.File]::WriteAllText($recordPath, ($record | ConvertTo-Json -Depth 10))
    foreach ($file in [IO.Directory]::GetFiles($Item.path)) {
        [IO.File]::SetCreationTimeUtc($file,$then)
        [IO.File]::SetLastWriteTimeUtc($file,$then)
    }
}

try {
    [void][IO.Directory]::CreateDirectory($runs)
    & git -C $project init -q -b main
    if ($LASTEXITCODE) { throw 'Could not initialize fixture repository.' }
    [IO.File]::WriteAllText($evidence, 'Synthetic validation passed.')
    $proofHash = (Get-FileHash -LiteralPath $evidence).Hash
    $recipe = @{contractId='void.build-seed/1'; revision='fixture-v1'; command='create scratch.bin'
        workingDirectory=$project; toolchain='PowerShell 7'; validation='Verify the synthetic payload'}
    [IO.File]::WriteAllText($seed, ($recipe | ConvertTo-Json))
    $seedHash = (Get-FileHash -LiteralPath $seed).Hash
    Write-FixturePolicy

    # Report mode without a root grant must not even create a control directory.
    $old = New-FixtureOutput before-grant
    $reader = Invoke-Fixture use @{ Path=$old.path; By='reader'; Task='verify'; Purpose='Hold during simulation' }
    $baseline = Get-HeldFixtureSnapshot $fixture
    $preview = Complete-FixtureOutput $old @{ Apply=$false }
    Assert-Retention ($preview.status -eq 'report_only' -and !$preview.eligible -and ($preview.reasons -join ' ') -match 'declared_use') 'Report bypassed consumer checks.'
    Invoke-Fixture plan | Out-Null
    Assert-Retention ((Get-HeldFixtureSnapshot $fixture) -ceq $baseline) 'Report mode wrote state.'
    Invoke-Fixture release @{ Path=$old.path; UseId=$reader.useId } | Out-Null

    $settings.finishOutputRoots=@('.local/not-declared')
    Write-FixturePolicy
    Assert-Retention ((Invoke-Fixture plan -AllowRefusal).status -eq 'error') 'An undeclared root was admitted.'
    $settings.finishOutputRoots=@('SDKs')
    $settings.workRoots+='SDKs'
    Write-FixturePolicy
    Assert-Retention ((Invoke-Fixture plan -AllowRefusal).status -eq 'error') 'A protected SDK root was admitted.'
    $settings.workRoots=@($settings.workRoots | Where-Object { $_ -ne 'SDKs' })
    $settings.finishOutputRoots=@('.local/runs')
    Write-FixturePolicy
    Assert-RefusedOutput $old
    $other = New-FixtureOutput excluded-root (Join-Path $project '.local/other')
    Assert-RefusedOutput $other
    $peer = @{ root=(Join-Path $fixture 'peer'); workRoots=@('.local/runs'); releaseBuildOutputs=$true }
    [void][IO.Directory]::CreateDirectory($peer.root)
    $policy.projects=@($settings,$peer)
    Write-FixturePolicy
    $sibling = New-FixtureOutput same-relative-path (Join-Path $peer.root '.local/runs')
    Assert-RefusedOutput $sibling
    $policy.projects=@($settings)
    Write-FixturePolicy
    $revoked = New-FixtureOutput revoked
    # The same absolute work root cannot carry a grant across projects.
    $policy.projects=@(@{root=$fixture; workRoots=@('project/.local/runs'); releaseBuildOutputs=$true
        finishOutputRoots=@('project/.local/runs')})
    Write-FixturePolicy
    $changedOwner = Complete-FixtureOutput $revoked @{ Preview=$true }
    Assert-Retention (!$changedOwner.authorized -and 'root_not_authorized' -in $changedOwner.reasons) 'A different project inherited an output grant.'
    Assert-RefusedOutput $revoked
    $policy.projects=@($settings)
    $settings.Remove('finishOutputRoots')
    Write-FixturePolicy
    Assert-RefusedOutput $revoked
    $settings.finishOutputRoots=@('.local/runs')
    Write-FixturePolicy

    # A successful preview is advisory. A consumer joining afterwards must still win.
    $build = New-FixtureOutput compile
    Assert-Retention ($build.record.category -ceq 'Temporary') 'Compile-only registration lost its category.'
    $baseline = Get-HeldFixtureSnapshot $fixture
    $implicit = Invoke-Fixture finish-output @{ Path=$build.path; OutputId=$build.record.outputId; Outcome='succeeded' }
    $incomplete = Find-FixtureItem (Invoke-Fixture plan) $build
    Assert-Retention ($null -eq $incomplete.finishEligible -and 'saved_evidence_required' -in $incomplete.finishReasons) 'Missing producer inputs presented as completed checks.'
    Assert-Retention ($implicit.status -eq 'report_only') 'A root grant alone authorized deletion.'
    $preview = Complete-FixtureOutput $build @{ Preview=$true }
    Assert-Retention ($preview.status -eq 'report_only' -and $preview.eligible) 'A clean preview failed.'
    $passive = Complete-FixtureOutput $build @{ Apply=$false }
    Assert-Retention ($passive.status -eq 'report_only' -and $passive.eligible) 'A complete preview without Apply released an item.'
    Assert-Retention ((Get-HeldFixtureSnapshot $fixture) -ceq $baseline) 'Successful preview took a claim or wrote proof.'
    Assert-RefusedOutput $build @{ By='other' }
    Assert-RefusedOutput $build @{ Task='other' }
    Assert-RefusedOutput $build @{ Preview=$true; Apply=$true }
    $reader = Invoke-Fixture use @{ Path=$build.path; By='reader'; Task='consume'; Purpose='Join after preview' }
    Assert-ProtectedOutput $build 'declared_use'
    $visible = Find-FixtureItem (Invoke-Fixture plan) $build
    Assert-Retention ($visible.uses.Count -eq 1 -and $visible.logicalBytes -gt 0 -and $visible.reclaimableBytes -gt 0 -and $visible.campaign -ceq 'sample') 'Use, size or campaign missing.'
    Invoke-Fixture release @{ Path=$build.path; UseId=$reader.useId } | Out-Null
    $released = Complete-FixtureOutput $build
    Assert-Retention ($released.status -eq 'released' -and !(Test-Path -LiteralPath $build.path)) 'Eligible output was not released.'
    Assert-Retention ((Get-FileHash -LiteralPath $evidence).Hash -eq $proofHash) 'Evidence changed during release.'
    Assert-Retention ((Get-FileHash -LiteralPath $seed).Hash -eq $seedHash) 'Release changed the durable seed.'

    foreach ($outcome in 'failed','cancelled') {
        $item = New-FixtureOutput $outcome
        $retained = Complete-FixtureOutput $item -Outcome $outcome
        $pendingReview = Find-FixtureItem (Invoke-Fixture plan) $item
        Assert-Retention (!$pendingReview.reviewAt -and !$pendingReview.eligibleAt -and !$pendingReview.finishEligible -and
            $pendingReview.outcome -eq $outcome) 'A retained open item acquired an expiry or lost its outcome.'
        Assert-RefusedOutput $item
        $wrongClose = Invoke-Fixture close-item @{ Path=$item.path; Outcome='succeeded' } -AllowRefusal
        Assert-Retention ($wrongClose.status -eq 'error') 'A success replaced retained work.'
        Assert-Retention ($retained.status -eq 'retained' -and (Test-Path -LiteralPath (Join-Path $item.path 'scratch.bin'))) "$outcome lost the reproduction."
        Invoke-Fixture close-item @{ Path=$item.path; Outcome=$outcome } | Out-Null
        Set-FixtureAge $item 100
        $review = Find-FixtureItem (Invoke-Fixture plan) $item
        Assert-Retention (!$review.reviewAt -and !$review.eligibleAt -and $review.retentionStatus -ne 'eligible' -and
            $review.outcome -eq $outcome) "$outcome became eligible with age."
        Assert-RefusedOutput $item
    }
    $noProof = New-FixtureOutput no-proof
    $unsafeDelivery = New-FixtureItem lost-package @{ OutputKind='publish'; FinalPath=(Join-Path $project '.local/packages/test.zip') } -AllowRefusal
    Assert-Retention ($unsafeDelivery.status -eq 'error') 'A delivery could land in disposable storage.'
    foreach ($nested in 'vaw-item.json','vaw-use-test.json','.governance','SDKs','toolchains') {
        $protected = New-FixtureOutput ('protected-' + $nested.TrimStart('.'))
        $child = [IO.Directory]::CreateDirectory((Join-Path $protected.path 'nested')).FullName
        $sentinel = Join-Path $child $nested
        if ($nested.EndsWith('.json')) { [IO.File]::WriteAllText($sentinel,'{}') }
        else { [void][IO.Directory]::CreateDirectory($sentinel) }
        Assert-ProtectedOutput $protected 'protected_entry'
    }
    Assert-RefusedOutput $noProof @{ EvidencePath='' }
    Assert-RefusedOutput $noProof @{ EvidencePath=(Join-Path $fixture 'absent.txt') }
    Assert-RefusedOutput $noProof @{ EvidencePath=(Join-Path $noProof.path 'scratch.bin') }
    $emptyProof = Join-Path $project 'empty.txt'
    [IO.File]::WriteAllText($emptyProof,'')
    Assert-RefusedOutput $noProof @{ EvidencePath=$emptyProof }
    Assert-RefusedOutput $noProof @{ EvidencePath=$seed }
    Assert-RefusedOutput $noProof @{ EvidencePath=$noProof.record.seed.snapshot }
    $savedSeed = [IO.File]::ReadAllBytes($seed)
    $changedRecipe = $recipe.Clone()
    $changedRecipe.revision = 'fixture-v2'
    [IO.File]::WriteAllText($seed, ($changedRecipe | ConvertTo-Json))
    Assert-RefusedOutput $noProof
    [IO.File]::WriteAllBytes($seed, $savedSeed)
    $archive = $noProof.record.seed.snapshot
    $savedSnapshot = [IO.File]::ReadAllBytes($archive)
    [IO.File]::AppendAllText($archive,' ')
    Assert-RefusedOutput $noProof
    [IO.File]::WriteAllBytes($archive, $savedSnapshot)
    $staged = New-FixtureOutput staged -Publish
    Assert-Retention ($staged.record.category -ceq 'Intermediate') 'Publish registration lost its category.'
    [IO.File]::WriteAllText($package,'package')
    $digest = (Get-FileHash -LiteralPath $package).Hash
    Assert-RefusedOutput $staged
    Assert-RefusedOutput $staged @{ ExpectedSha256=('0'*64) }
    $delivered = Complete-FixtureOutput $staged @{ ExpectedSha256=$digest }
    Assert-Retention ($delivered.status -eq 'released' -and (Get-FileHash -LiteralPath $package).Hash -eq $digest) 'Verified delivery failed.'

    $kept = New-FixtureOutput kept
    [IO.File]::WriteAllText((Join-Path $kept.path 'vaw-keep.json'), '{"by":"owner","reason":"Retain sample","until":"permanent"}')
    Assert-ProtectedOutput $kept 'keep|kept'
    $held = New-FixtureOutput held
    $policy.holds=@(@{ path=$held.path; reason='Compare builds'; date=[datetime]::UtcNow.ToString('yyyy-MM-dd') })
    Write-FixturePolicy
    Assert-ProtectedOutput $held 'hold|held'
    $hidden = Find-FixtureItem (Invoke-Fixture plan) $held
    Assert-Retention ($hidden.verdict -eq 'held' -and !$hidden.identity -and !$hidden.fileCount) 'A held directory was entered.'
    $policy.holds=@()
    Write-FixturePolicy
    $tracked = New-FixtureOutput tracked
    & git -C $project add -f -- (Join-Path $tracked.path 'scratch.bin')
    if ($LASTEXITCODE) { throw 'Could not stage a synthetic protected file.' }
    Assert-ProtectedOutput $tracked 'git_tracked'

    $linked = New-FixtureOutput linked
    $link = Join-Path $linked.path 'redirect'
    $outside = Join-Path $fixture 'junction-target'
    [void][IO.Directory]::CreateDirectory($outside)
    $sentinel = Join-Path $outside 'preserve.txt'
    [IO.File]::WriteAllText($sentinel,'untouched')
    New-Item -ItemType Junction -Path $link -Target $outside | Out-Null
    try {
        Assert-ProtectedOutput $linked 'reparse_point'
        Assert-Retention ([IO.File]::ReadAllText($sentinel) -ceq 'untouched') 'A linked target changed.'
    } finally {
        if ((Test-FixturePath $link) -and (Get-Item -LiteralPath $link -Force).LinkType -eq 'Junction') {
            [IO.Directory]::Delete($link)
        }
    }

    $replaced = New-FixtureOutput replaced
    $prior = Join-Path $fixture 'prior'
    if (!(Test-FixturePath $replaced.path) -or !(Test-FixturePath $prior)) { throw 'Invalid fixture move.' }
    [IO.Directory]::Move($replaced.path,$prior)
    [void][IO.Directory]::CreateDirectory($replaced.path)
    Copy-Item -LiteralPath (Join-Path $prior 'vaw-item.json') -Destination $replaced.path
    [IO.File]::WriteAllText((Join-Path $replaced.path 'replacement.bin'),'different owner')
    Assert-RefusedOutput $replaced

    # Force a real partial removal by denying delete sharing on one content file.
    $interrupted = New-FixtureOutput interrupted -Publish
    $pinned = @{ ExpectedSha256=$digest }
    $reader = [IO.File]::Open((Join-Path $interrupted.path 'scratch.bin'),'Open','Read','Read')
    try { $stopped = Complete-FixtureOutput $interrupted $pinned }
    finally { $reader.Dispose() }
    $claim = Join-Path $interrupted.path 'vaw-delete-claim.json'
    Assert-Retention ($stopped.status -eq 'held' -and (Test-Path -LiteralPath $claim)) 'Sharing violation did not preserve the claim.'
    $pending = Get-Content -Raw -LiteralPath $stopped.receipt | ConvertFrom-Json
    $claimData = Get-Content -Raw -LiteralPath $claim | ConvertFrom-Json
    Assert-Retention ($claimData.contractId -ceq 'void.build-artifacts/1' -and $pending.contractId -ceq 'void.build-artifacts/1' -and
        $pending.result -eq 'removal_failed') 'An interrupted operation lost its build artifact claim or receipt.'
    $late = Invoke-Fixture use @{ Path=$interrupted.path; By='reader'; Task='verify'; Purpose='Race with recovery' } -AllowRefusal
    Assert-Retention ($late.status -eq 'unavailable') 'A reader was admitted after the claim.'

    # Simulate an interruption after the registration was removed, leaving only proof and claim.
    Remove-Item -LiteralPath (Join-Path $interrupted.path 'vaw-item.json')
    $oldDate = [datetime]::UtcNow.AddDays(-100)
    [IO.File]::SetLastWriteTimeUtc($stopped.receipt,$oldDate)
    $oldProof = (Get-FileHash -LiteralPath $stopped.receipt).Hash
    $receipt = Get-Content -Raw -LiteralPath $released.receipt | ConvertFrom-Json
    Assert-Retention ($receipt.result -eq 'removed') 'Successful release has no terminal result.'
    $receipt.completedAt=$oldDate.ToString('o')
    $receipt.verifiedAt=$oldDate.AddMinutes(-1).ToString('o')
    [IO.File]::WriteAllText($released.receipt,($receipt | ConvertTo-Json -Depth 10))
    [IO.File]::SetLastWriteTimeUtc($released.receipt,$oldDate)
    $unknown = Join-Path (Split-Path -Parent $stopped.receipt) 'unknown.json'
    [IO.File]::WriteAllText($unknown,'{}')
    [IO.File]::SetLastWriteTimeUtc($unknown,$oldDate)
    # An absent item and an old verification are not sufficient proof of completion.
    $ambiguous = foreach ($result in 'pending','legacy') {
        $copy = Get-Content -Raw -LiteralPath $released.receipt | ConvertFrom-Json
        $copy.outputId = [guid]::NewGuid().ToString('N')
        $copy.PSObject.Properties.Remove('completedAt')
        if ($result -eq 'legacy') { $copy.PSObject.Properties.Remove('result') }
        else { $copy.result = $result }
        $file = Join-Path (Split-Path -Parent $stopped.receipt) "output-$($copy.outputId).json"
        [IO.File]::WriteAllText($file,($copy | ConvertTo-Json -Depth 10))
        [IO.File]::SetLastWriteTimeUtc($file,$oldDate)
        $file
    }
    $baseline = Get-HeldFixtureSnapshot $fixture
    $failed = Find-FixtureItem (Invoke-Fixture plan) $interrupted
    Assert-Retention ($failed.retentionStatus -eq 'removal_failed') 'The report concealed an interrupted removal.'
    $prune = Invoke-Fixture prune-receipts
    Assert-Retention ($prune.receipts.Count -eq 1 -and $prune.receipts[0] -eq "output-$($build.record.outputId)") 'Receipt preview selected an ambiguous proof.'
    Assert-Retention ((Get-HeldFixtureSnapshot $fixture) -ceq $baseline) 'Reporting pruned or modified a receipt.'
    Invoke-Fixture prune-receipts @{ Apply=$true } | Out-Null
    Assert-Retention (!(Test-Path -LiteralPath $released.receipt) -and (Test-Path -LiteralPath $delivered.receipt)) 'Receipt age threshold was ignored.'
    Assert-Retention ((Test-Path -LiteralPath $unknown) -and (Get-FileHash -LiteralPath $stopped.receipt).Hash -ceq $oldProof) 'Pruning modified pending or unknown proof.'
    foreach ($file in $ambiguous) { Assert-Retention (Test-Path -LiteralPath $file) 'Pruning discarded an unresolved receipt.' }
    [IO.File]::WriteAllText($package,'modified')
    Assert-RefusedOutput $interrupted $pinned
    [IO.File]::WriteAllText($package,'package')
    [IO.File]::WriteAllText($evidence,'Different qualification')
    Assert-RefusedOutput $interrupted $pinned
    [IO.File]::WriteAllText($evidence,'Synthetic validation passed.')
    [IO.File]::WriteAllText($seed, ($changedRecipe | ConvertTo-Json))
    Assert-RefusedOutput $interrupted $pinned
    [IO.File]::WriteAllBytes($seed, $savedSeed)
    $settings.finishOutputRoots=@()
    Write-FixturePolicy
    Assert-RefusedOutput $interrupted $pinned
    $settings.finishOutputRoots=@('.local/runs')
    Write-FixturePolicy
    $retry = Complete-FixtureOutput $interrupted $pinned
    Assert-Retention ($retry.status -eq 'released' -and $retry.resumed -and !(Test-Path -LiteralPath $interrupted.path)) 'Recovery did not release the original output.'
    Assert-Retention ((Get-FileHash -LiteralPath $package).Hash -eq $digest -and (Get-FileHash -LiteralPath $evidence).Hash -eq $proofHash -and
        (Get-FileHash -LiteralPath $seed).Hash -eq $seedHash) 'Recovery changed delivery, evidence or seed.'

    # Age alone can never promote a durable record or the latest useful incremental baseline.
    $preserved = foreach ($category in 'Evidence','Recovery','Persistent') {
        $rejected = New-FixtureItem $category @{ Category=$category } -AllowRefusal
        Assert-Retention ($rejected.status -eq 'error' -and !(Test-Path -LiteralPath (Join-Path $runs $category))) "$category allowed in disposable storage."
        $saved = New-FixtureItem $category @{ Category=$category; WorkRoot=$durable }
        Invoke-Fixture close-item @{ Path=$saved.path; Outcome='succeeded' } | Out-Null
        Set-FixtureAge $saved 100
        $saved
    }
    $fixtures = foreach ($days in 14,10,8) {
        $build = New-FixtureItem "inc-$days" @{ Category='Incremental'; FixtureKey='smoke' }
        $outcome = if ($days -eq 8) { 'failed' } else { 'succeeded' }
        Invoke-Fixture close-item @{ Path=$build.path; Outcome=$outcome } | Out-Null
        Set-FixtureAge $build $days
        $build
    }
    $open = New-FixtureItem open
    Set-FixtureAge $open 100
    $recent = New-FixtureItem recent @{ Dependencies=@($fixtures[1].record.artifactId) }
    Invoke-Fixture close-item @{ Path=$recent.path; Outcome='succeeded' } | Out-Null
    $plan = Invoke-Fixture plan
    foreach ($saved in $preserved) {
        Assert-Retention ((Find-FixtureItem $plan $saved).retentionStatus -eq 'protected') "$($saved.record.category) became eligible."
    }
    $unfinished = Find-FixtureItem $plan $open
    Assert-Retention ($unfinished.retentionStatus -eq 'protected' -and !$unfinished.eligibleAt) 'An idle but open item expired.'
    $closed = Find-FixtureItem $plan $recent
    Assert-Retention ($closed.verdict -eq 'review' -and !$closed.eligibleAt) 'An untyped closure acquired an expiry.'
    Assert-Retention ($closed.dependencies.Count -eq 1 -and $closed.dependencies[0] -eq $fixtures[1].record.artifactId) 'The producer dependency was lost.'
    $superseded = Find-FixtureItem $plan $fixtures[0]
    Assert-Retention (!$superseded.eligibleAt -and $superseded.verdict -eq 'review') 'Age authorized an untyped incremental build.'
    Assert-Retention ('current_fixture' -in (Find-FixtureItem $plan $fixtures[1]).reasons) 'A failed build displaced the last useful baseline.'

    # Select limits relative to measured bytes so variable-length records cannot shift a boundary.
    $bytes = [long]$plan.budgets[0].logicalBytes
    Assert-Retention ($bytes -gt 0) 'Missing budget usage.'
    foreach ($sample in @(@(0.6,'normal'),@(0.9,'warning'),@(0.98,'critical'),@(1.0,'exceeded'))) {
        $settings.budgetBytes = [long]($bytes / $sample[0])
        Write-FixturePolicy
        $budget = (Invoke-Fixture plan).budgets[0]
        Assert-Retention ($budget.level -eq $sample[1] -and !$budget.blockNew) "Unexpected threshold at $($sample[0])."
    }
    $settings.blockAtBudget=$true
    Write-FixturePolicy
    $baseline = Get-HeldFixtureSnapshot $fixture
    $blocked = New-FixtureItem over-budget @{ OutputKind='build'; TemporaryOnly=$true } -AllowRefusal
    Assert-Retention ($blocked.status -eq 'error' -and $blocked.message -match 'budget') 'The hard cap admitted more scratch.'
    Assert-Retention ((Get-HeldFixtureSnapshot $fixture) -ceq $baseline) 'A budget refusal modified existing work.'
    "PASS: $checks artifact retention assertions"
} finally {
    $target = [IO.Path]::GetFullPath($fixture)
    if ([IO.Path]::GetDirectoryName($target) -ne $temp -or
        [IO.Path]::GetFileName($target) -cnotmatch '^vaw-retention-[a-f0-9]{32}$') { throw 'Unsafe fixture directory.' }
    if ([IO.Directory]::Exists($target)) {
        if (Get-ChildItem -LiteralPath $target -Force -Recurse -Attributes ReparsePoint) { throw 'Unexpected link in fixture.' }
        Remove-Item -LiteralPath $target -Recurse -Force
    }
}
