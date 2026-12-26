$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot '..\src\VoidAgent.SharedStore\VoidAgent.SharedStore.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\src\VoidAgent.Cleanup\VoidAgent.Cleanup.psm1') -Force
$script:cleanupModule = Get-Module VoidAgent.Cleanup
$script:planScript = Join-Path $PSScriptRoot '..\scripts\workspace-cleanup.ps1'
$script:storeScript = Join-Path $PSScriptRoot '..\scripts\shared-store.ps1'

$script:assertions = 0
function Assert-True { param([bool]$Value, [string]$Message) $script:assertions++; if (-not $Value) { throw $Message } }
function Assert-Equal { param($Expected, $Actual, [string]$Message) $script:assertions++; if ($Expected -cne $Actual) { throw "$Message Expected '$Expected', got '$Actual'." } }
function Assert-Throws {
    param([scriptblock]$Action, [string]$Like, [string]$Message)
    $script:assertions++
    try { & $Action | Out-Null }
    catch {
        if ($_.Exception.Message -notlike $Like) { throw "$Message Wrong error: $($_.Exception.Message)" }
        return
    }
    throw "$Message Nothing was thrown."
}
function New-BinaryFile {
    param([string]$Path, [int]$Length, [int]$Seed)
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    $bytes = [byte[]]::new($Length)
    ([Random]::new($Seed)).NextBytes($bytes)
    [IO.File]::WriteAllBytes($Path, $bytes)
}
function New-TextFile {
    param([string]$Path, [string]$Text)
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path, $Text)
}
function Invoke-Git {
    $repository, $arguments = $args
    $output = & git -C $repository -c user.name=vaw-test -c user.email=vaw-test@example.invalid -c core.autocrlf=false @arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "git $($arguments -join ' ') failed: $output" }
    return $output
}
function Set-Age {
    # Ages a whole tree; sets files first so directory times are not refreshed afterwards.
    param([string]$Path, [double]$Days)
    $time = [DateTime]::UtcNow.AddDays(-$Days)
    if (Test-Path -LiteralPath $Path -PathType Leaf) { [IO.File]::SetLastWriteTimeUtc($Path, $time); return }
    foreach ($file in [IO.Directory]::GetFiles($Path, '*', [IO.SearchOption]::AllDirectories)) { [IO.File]::SetLastWriteTimeUtc($file, $time) }
    foreach ($directory in @([IO.Directory]::GetDirectories($Path, '*', [IO.SearchOption]::AllDirectories) | Sort-Object Length -Descending)) {
        [IO.Directory]::SetLastWriteTimeUtc($directory, $time)
    }
    [IO.Directory]::SetLastWriteTimeUtc($Path, $time)
}
function New-LoneBlob {
    param([string]$Store, [byte[]]$Content, [string]$Sha)
    if (-not $Sha) { $Sha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Content)).ToLowerInvariant() }
    $path = Join-Path (Join-Path (Join-Path $Store 'blobs') $Sha.Substring(0, 2)) $Sha
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
    [IO.File]::WriteAllBytes($path, $Content)
    [IO.File]::SetCreationTimeUtc($path, [DateTime]::UtcNow.AddDays(-3))
    return [pscustomobject]@{ Sha = $Sha; Path = $path }
}
function Get-PlanItem {
    param($Plan, [string]$Path, [string]$Key)
    $found = @($Plan.items | Where-Object { ($Path -and $_.path -eq $Path) -or ($Key -and $_.key -ceq $Key) })
    if ($found.Count -ne 1) { throw "Expected one plan item for '$Path$Key', found $($found.Count)." }
    return $found[0]
}
function Assert-Item {
    param($Plan, [string]$Path, [string]$Verdict, [string]$Reason, [string]$Message, [string]$Key)
    $item = Get-PlanItem -Plan $Plan -Path $Path -Key $Key
    Assert-Equal $Verdict $item.verdict "$Message (verdict; reasons: $(@($item.reasons) -join ', '))"
    if ($Reason) { Assert-True (@($item.reasons) -ccontains $Reason) "$Message Missing reason '$Reason'; got: $(@($item.reasons) -join ', ')." }
    return $item
}
function Get-Listing {
    # Reads file times through a handle: a directory listing caches them per link name, so a
    # hard link can show a stale time that changes when anything opens the file.
    param([string]$Root)
    return @(Get-ChildItem -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object {
        if ($_ -is [IO.DirectoryInfo]) { return "$($_.FullName)|dir" }
        $handle = [IO.File]::OpenHandle($_.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
        try { "$($_.FullName)|$([IO.File]::GetLastWriteTimeUtc($handle).Ticks)|$([IO.RandomAccess]::GetLength($handle))" }
        finally { $handle.Dispose() }
    } | Sort-Object)
}
function Get-UniqueBytes {
    # Bytes held by distinct file identities: what a real removal frees, whatever the link layout.
    param([string]$Root)
    $seen = @{}
    $total = 0L
    foreach ($file in @(Get-ChildItem -LiteralPath $Root -Recurse -Force -File)) {
        $facts = & $script:cleanupModule { param($p) Get-Facts $p } $file.FullName
        if ($null -eq $facts) { throw "No identity for '$($file.FullName)'." }
        if (-not $seen.ContainsKey($facts.Identity)) { $seen[$facts.Identity] = $true; $total += $file.Length }
    }
    return $total
}
function Remove-PlanItem {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path -PathType Container) {
        foreach ($file in @(Get-ChildItem -LiteralPath $Path -Recurse -Force -File)) { $file.IsReadOnly = $false }
        Remove-Item -LiteralPath $Path -Recurse -Force
    }
    elseif (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
}

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = [IO.Path]::GetFullPath((Join-Path $tempRoot ('VoidAgentWorkplace-cleanup-tests-' + [Guid]::NewGuid().ToString('N'))))
if (-not $testRoot.StartsWith($tempRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Unsafe test directory '$testRoot'."
}
New-Item -ItemType Directory -Path $testRoot | Out-Null
$deniedPath = $null

try {
    $dataRoot = Join-Path $testRoot 'data'
    $store = Join-Path $dataRoot 'shared-store'
    New-TextFile (Join-Path $dataRoot 'continuity\checkpoint.json') '{ "note": "nothing cited here" }'

    # --- One managed project with Git, records, attempts, and build trees.
    $project = Join-Path $testRoot 'projects\Managed\proj'
    New-Item -ItemType Directory -Path $project | Out-Null
    Invoke-Git $project init --quiet | Out-Null
    New-TextFile (Join-Path $project '.gitignore') ".local/`nbuild/`noutside/`n.claude/`n"
    New-TextFile (Join-Path $project 'README.md') "tracked`n"
    New-TextFile (Join-Path $project 'docs\guide.md') "tracked`n"
    Invoke-Git $project add -A | Out-Null
    Invoke-Git $project commit --quiet -m one | Out-Null
    $validation = Join-Path $project '.local\validation'
    $builds = Join-Path $project '.local\builds'
    $records = Join-Path $project '.local\vaw'

    # A project absent from the policy is never scanned.
    $other = Join-Path $testRoot 'projects\Managed\other\.local\validation\old'
    New-BinaryFile (Join-Path $other 'old.bin') 1000 99
    Set-Age $other 60

    # --- Shared entries: one mounted, one never mounted, one cited.
    New-BinaryFile (Join-Path $testRoot 'inputs\tool-a\big.bin') 300KB 1
    New-TextFile (Join-Path $testRoot 'inputs\tool-a\small.txt') 'small'
    New-BinaryFile (Join-Path $testRoot 'inputs\tool-b\big.bin') 200KB 2
    New-BinaryFile (Join-Path $testRoot 'inputs\tool-c\big.bin') 100KB 3
    $entryA = Import-VoidAgentSharedTree -SourcePath (Join-Path $testRoot 'inputs\tool-a') -Kind tool -Description a -Key 'tool:a-1' -StoreRoot $store
    $entryB = Import-VoidAgentSharedTree -SourcePath (Join-Path $testRoot 'inputs\tool-b') -Kind tool -Description b -Key 'tool:b-1' -StoreRoot $store
    $entryC = Import-VoidAgentSharedTree -SourcePath (Join-Path $testRoot 'inputs\tool-c') -Kind tool -Description c -Key 'tool:c-1' -StoreRoot $store
    Remove-Item -LiteralPath (Join-Path $testRoot 'inputs') -Recurse -Force

    # --- Attempts.
    $run = @{}
    foreach ($number in 0..9) { $run[$number] = Join-Path $validation "run-$number" }
    Mount-VoidAgentSharedEntry -Key 'tool:a-1' -Destination (Join-Path $run[1] 'source') -AttemptId 'run-1' -StoreRoot $store | Out-Null
    New-BinaryFile (Join-Path $run[1] 'private.bin') 150KB 10
    New-BinaryFile (Join-Path $run[2] 'out\a.bin') 2MB 20
    Copy-Item -LiteralPath (Join-Path $run[2] 'out\a.bin') -Destination (Join-Path $run[2] 'out\b.bin')
    Invoke-VoidAgentSharedAdoption -AttemptPath $run[2] -AttemptId 'run-2' -StoreRoot $store | Out-Null
    New-TextFile (Join-Path $run[3] 'logs\result.txt') 'pass'
    New-BinaryFile (Join-Path $run[4] 'data.bin') 5000 40
    New-TextFile (Join-Path $run[4] 'keep\secret.txt') 'held'
    New-BinaryFile (Join-Path $project 'notes\kept.bin') 70KB 50
    New-Item -ItemType HardLink -Path (Join-Path $run[5] 'shared.bin') -Target (Join-Path $project 'notes\kept.bin') -Force | Out-Null
    New-Item -ItemType HardLink -Path (Join-Path $run[5] 'cross.bin') -Target (Join-Path $run[1] 'private.bin') -Force | Out-Null
    New-TextFile (Join-Path $run[0] 'log.txt') 'zero'
    New-TextFile (Join-Path $testRoot 'outside-target\file.txt') 'outside'
    foreach ($number in 6..9) { New-TextFile (Join-Path $run[$number] 'log.txt') "recent $number" }
    foreach ($number in 0..5) { Set-Age $run[$number] (41 - $number) }
    # Files written in one burst can share a timestamp, so recent attempts get distinct ages too.
    foreach ($number in 6..8) { Set-Age $run[$number] (9 - $number) }
    New-Item -ItemType Junction -Path (Join-Path $run[0] 'link') -Target (Join-Path $testRoot 'outside-target') | Out-Null
    [IO.Directory]::SetLastWriteTimeUtc($run[0], [DateTime]::UtcNow.AddDays(-41))

    # Attempt folders under .claude/worktrees are never reachable.
    $claudeRoot = Join-Path $project '.claude\worktrees'
    foreach ($number in 1..4) {
        New-TextFile (Join-Path $claudeRoot "wt$number\file.txt") "wt $number"
        Set-Age (Join-Path $claudeRoot "wt$number") (40 + $number)
    }

    # --- Build trees, registered before their output as the validation workspace contract requires.
    $tree = @{
        b1 = Join-Path $builds 'b1'; b2 = Join-Path $builds 'b2'; b3 = Join-Path $builds 'b3'; b5 = Join-Path $builds 'b5'
        main = Join-Path $project 'build'; outside = Join-Path $project 'outside\b4'
    }
    $first = Register-VoidAgentSharedBuildTree -Path $tree.b1 -AttemptId 'run-1' -StoreRoot $store
    Assert-Equal 'registered' $first.status 'A new build tree must register.'
    Assert-Equal 'already_registered' (Register-VoidAgentSharedBuildTree -Path $tree.b1 -AttemptId 'run-1' -StoreRoot $store).status 'Registration must be idempotent.'
    Register-VoidAgentSharedBuildTree -Path $tree.b2 -AttemptId 'run-1' -StoreRoot $store | Out-Null
    Register-VoidAgentSharedBuildTree -Path $tree.b2 -AttemptId 'run-7' -StoreRoot $store | Out-Null
    Register-VoidAgentSharedBuildTree -Path $tree.main -AttemptId 'run-2' -StoreRoot $store | Out-Null
    Register-VoidAgentSharedBuildTree -Path $tree.outside -AttemptId 'run-1' -StoreRoot $store | Out-Null
    $cli = & pwsh -NoProfile -File $script:storeScript register-build -Path $tree.b5 -AttemptId ghost -StoreRoot $store | Out-String | ConvertFrom-Json
    Assert-Equal 'registered' $cli.status 'The CLI must register a build tree.'
    $ledger = Get-Content -Raw -LiteralPath (Join-Path $store 'attempts\run-1.json') | ConvertFrom-Json
    Assert-True (@($ledger.uses | Where-Object { $_.operation -ceq 'build' -and $null -eq $_.contentId }).Count -eq 3) 'The ledger must record build uses with a null content ID.'
    Assert-True (@($ledger.uses | Where-Object { $_.operation -ceq 'mount' }).Count -eq 1) 'Registration must keep earlier uses.'
    New-TextFile (Join-Path $testRoot 'a-file.txt') 'x'
    Assert-Throws { Register-VoidAgentSharedBuildTree -Path (Join-Path $testRoot 'a-file.txt') -AttemptId 'run-1' -StoreRoot $store } '*is a file*' 'A file is not a build tree.'
    Assert-Throws { Register-VoidAgentSharedBuildTree -Path (Join-Path $store 'x') -AttemptId 'run-1' -StoreRoot $store } '*must not contain each other*' 'The store is not a build tree.'
    Assert-Throws { Register-VoidAgentSharedBuildTree -Path $tree.b1 -AttemptId '../bad' -StoreRoot $store } '*Invalid attempt ID*' 'An unsafe attempt ID must fail.'
    foreach ($name in @('b1', 'b2', 'b3', 'b5', 'main', 'outside')) {
        New-BinaryFile (Join-Path $tree[$name] 'obj.bin') 120KB (60 + $name.Length)
        Set-Age $tree[$name] 30
    }
    $orphan = Join-Path $builds 'wt-orphan'
    New-TextFile (Join-Path $orphan '.git') "gitdir: $(Join-Path $testRoot 'gone\.git\worktrees\wt-orphan')"
    New-TextFile (Join-Path $orphan 'file.txt') 'orphan'
    Set-Age $orphan 30

    # --- Store leftovers and loose blobs.
    New-TextFile (Join-Path $store 'tmp\old-left\part.bin') 'left over'
    Set-Age (Join-Path $store 'tmp\old-left') 3
    New-TextFile (Join-Path $store 'tmp\fresh.tmp') 'fresh'
    $lone = New-LoneBlob $store ([Text.Encoding]::UTF8.GetBytes('lone blob'))
    $damaged = New-LoneBlob $store ([Text.Encoding]::UTF8.GetBytes('actual bytes')) ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes('claimed bytes'))).ToLowerInvariant())
    $retiring = New-LoneBlob $store ([Text.Encoding]::UTF8.GetBytes('retiring blob'))
    New-TextFile (Join-Path $store 'retired\retiring.json') "{ `"state`": `"retiring`", `"files`": [ { `"sha256`": `"$($retiring.Sha)`" } ] }"
    $smallSha = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $run[1] 'source\small.txt')).Hash.ToLowerInvariant()

    # --- Records: a descendant citation of run-3 and a citation of entry C.
    New-TextFile (Join-Path $records 'record.json') (@{
        evidenceReferences = @('.local/validation/run-3/logs/result.txt', "shared-entry:$($entryC.contentId)")
    } | ConvertTo-Json)

    # --- Worktrees: one live, one whose folder is gone.
    $liveWorktree = Join-Path $testRoot 'worktrees\live'
    $goneWorktree = Join-Path $testRoot 'worktrees\gone'
    Invoke-Git $project worktree add --quiet -b live $liveWorktree | Out-Null
    Invoke-Git $project worktree add --quiet -b gone $goneWorktree | Out-Null
    Remove-Item -LiteralPath $goneWorktree -Recurse -Force

    # --- A held folder that cannot even be listed, so opening it would show.
    $held = Join-Path $run[4] 'keep'
    $policyPath = Join-Path $testRoot 'cleanup-policy.json'
    $policy = [ordered]@{
        schemaVersion = 1; contractId = 'void.workspace-cleanup/1'
        projects = @([ordered]@{
            root = $project
            attemptRoots = @('.local/validation', '.claude/worktrees')
            recordRoots = @('.local/vaw')
            buildTrees = @('build')
            attemptBuildRoots = @('.local/builds')
        })
        holds = @(
            [ordered]@{ path = $held; reason = 'owner keeps it'; date = '2026-11-09' },
            [ordered]@{ path = $run[9]; reason = 'owner keeps it'; date = '2026-11-09' }
        )
    }
    New-TextFile $policyPath ($policy | ConvertTo-Json -Depth 6)
    & icacls $held /deny "$($env:USERNAME):(OI)(CI)(RD)" | Out-Null
    $deniedPath = $held
    $listingDenied = $false
    try { [IO.Directory]::GetFileSystemEntries($held) | Out-Null } catch { $listingDenied = $true }
    Assert-True $listingDenied 'The fixture must make the held folder unlistable.'

    $names = @($run[3], $tree.main, $orphan, 'tool:a-1', 'tool:b-1', 'tool:c-1', 'tool:missing-1', (Join-Path $project 'docs'))
    $before = Get-Listing $testRoot
    $plan = Get-VoidAgentCleanupPlan -PolicyPath $policyPath -StoreRoot $store -DataRoot $dataRoot -Name $names
    $changed = @(Compare-Object $before (Get-Listing $testRoot) | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" })
    Assert-True ($changed.Count -eq 0) "A plan run must write nothing. Changed: $($changed -join '; ')"
    Assert-Equal 'plan' $plan.status 'Plan status mismatch.'
    Assert-Equal 'plan' (@($plan.implementedStages) -join ',') 'Only Plan is implemented.'

    # Attempts.
    Assert-Item $plan $run[0] 'blocked' 'contains_reparse_point' 'A junction inside an attempt must block it.' | Out-Null
    $run1 = Assert-Item $plan $run[1] 'eligible' $null 'An old, uncited attempt must be eligible.'
    Assert-Item $plan $run[2] 'eligible' $null 'An adopted attempt must be eligible.' | Out-Null
    $cited = Assert-Item $plan $run[3] 'named' $null 'A named attempt that is only cited must be named.'
    Assert-Equal 'cited-attempt' $cited.class 'A cited attempt must change class when named.'
    Assert-True (@($cited.citations).Count -gt 0) 'A cited attempt must list the evidence that stops being inspectable.'
    $run4 = Assert-Item $plan $run[4] 'blocked' 'contains_held_path' 'An attempt containing a hold must block.'
    Assert-True (-not (@($run4.reasons) -ccontains 'unreadable')) 'Plan must not open a held path.'
    $run5 = Assert-Item $plan $run[5] 'eligible' $null 'An attempt with outside links is still eligible.'
    # The held run-9 has an unknown age, so it takes one of the three newest slots.
    foreach ($number in 7..8) { Assert-Item $plan $run[$number] 'blocked' 'kept_newest' 'The newest attempts must be kept.' | Out-Null }
    $run6 = Assert-Item $plan $run[6] 'blocked' 'too_recent' 'A recent attempt must wait.'
    Assert-True (-not (@($run6.reasons) -ccontains 'kept_newest')) 'A held attempt must take a newest slot.'
    Assert-Item $plan $run[9] 'held' $null 'A held attempt must be reported as held.' | Out-Null
    Assert-Item $plan (Join-Path $claudeRoot 'wt4') 'blocked' 'refused_target' 'A .claude/worktrees folder is never reachable.' | Out-Null
    Assert-True (@($plan.items | Where-Object { $_.path -like (Join-Path $testRoot 'projects\Managed\other') + '*' }).Count -eq 0) 'An undeclared project must not be scanned.'

    # Link accounting: a cross-link counts once, and a file linked outside the removal set frees nothing.
    Assert-Equal 0L $run5.reclaimableBytes 'A file with a link outside the removal set must free nothing.'
    Assert-True ($run1.reclaimableBytes -ge 150KB) 'The cross-linked private file must be counted once, by its first owner.'
    # The adopted attempt's 2 MiB blob and the named entry B's 200 KiB blob are freed by the next cycle.
    Assert-Equal ([long](2MB + 200KB)) ([long]$plan.totals.reclaimableAfterBlobCycle) 'The next blob cycle must free what this removal leaves unused.'

    # Registered build trees.
    Assert-Item $plan $tree.b1 'eligible' $null 'A registered tree of an eligible attempt must be eligible.' | Out-Null
    Assert-Item $plan $tree.b2 'blocked' 'listing_attempt_kept' 'A tree also listed by a kept attempt must be kept.' | Out-Null
    Assert-Item $plan $tree.b5 'blocked' 'listing_attempt_unknown' 'A tree of an attempt that is gone without a receipt must block.' | Out-Null
    Assert-Item $plan $tree.outside 'blocked' 'outside_attempt_build_roots' 'A tree outside the attempt build roots must block.' | Out-Null
    $registeredMain = @($plan.items | Where-Object { $_.path -eq $tree.main -and $_.class -ceq 'registered-build-tree' })
    Assert-True ($registeredMain.Count -eq 1 -and @($registeredMain[0].reasons) -ccontains 'declared_build_tree') 'A declared build tree is never automatic.'
    Assert-True (@($plan.items | Where-Object { $_.path -eq $tree.b3 }).Count -eq 0) 'An unregistered tree must never be a candidate.'

    # Named instances.
    $namedMain = @($plan.items | Where-Object { $_.path -eq $tree.main -and $_.class -ceq 'build-tree' })
    Assert-True ($namedMain.Count -eq 1 -and $namedMain[0].verdict -ceq 'named') 'A named, ignored build tree must be named.'
    $orphanItem = Assert-Item $plan $orphan 'named' $null 'A named orphan worktree folder must be named.'
    Assert-Equal 'named-quarantine-only' $orphanItem.reach 'An orphan worktree folder is quarantine only.'
    Assert-Item $plan $null 'blocked' 'ledger_path_exists' 'A mounted entry must stay.' 'tool:a-1' | Out-Null
    Assert-Item $plan $null 'named' $null 'A named entry with no use must be named.' 'tool:b-1' | Out-Null
    Assert-Item $plan $null 'blocked' 'cited' 'A cited entry must stay.' 'tool:c-1' | Out-Null
    Assert-True (@($plan.coverage.unmatchedNames | Where-Object { $_.name -ceq 'tool:missing-1' }).Count -eq 1) 'An unknown key must be reported.'
    Assert-True (@($plan.coverage.unmatchedNames | Where-Object { $_.name -eq (Join-Path $project 'docs') }).Count -eq 1) 'A name outside every class must be reported.'

    # Store.
    Assert-Item $plan (Join-Path $store 'tmp\old-left') 'eligible' $null 'An old store leftover must be eligible.' | Out-Null
    Assert-Item $plan (Join-Path $store 'tmp\fresh.tmp') 'blocked' 'too_recent' 'A fresh leftover must wait for the grace period.' | Out-Null
    Assert-Item $plan $lone.Path 'eligible' $null 'An unused old blob must be eligible.' | Out-Null
    Assert-Item $plan $damaged.Path 'blocked' 'blob_damaged' 'A damaged blob must be reported, not cleaned.' | Out-Null
    Assert-True (@($plan.items | Where-Object { $_.path -like "*$($retiring.Sha)" }).Count -eq 0) 'A blob in a retiring manifest must be retained.'
    Assert-True (@($plan.items | Where-Object { $_.path -like "*$smallSha" }).Count -eq 0) 'A small-file blob in use must be retained.'

    # Worktrees are reported only.
    $live = Assert-Item $plan $liveWorktree 'report-only' $null 'A live worktree must be reported.'
    Assert-Equal 'registered-worktree' $live.class 'Live worktree class mismatch.'
    Assert-Equal $false $live.report.dirty 'A clean worktree must be reported clean.'
    $gone = Assert-Item $plan $goneWorktree 'report-only' $null 'A prunable worktree must be reported.'
    Assert-Equal 'prunable-worktree-metadata' $gone.class 'Prunable worktree class mismatch.'

    # One state gives one hash; plan persists only on request and creates nothing.
    $again = Get-VoidAgentCleanupPlan -PolicyPath $policyPath -StoreRoot $store -DataRoot $dataRoot -Name $names
    Assert-Equal $plan.planHash $again.planHash 'Two runs over one state must give one hash.'
    Assert-True ($plan.planHash -ne (Get-VoidAgentCleanupPlan -PolicyPath $policyPath -StoreRoot $store -DataRoot $dataRoot).planHash) 'Names must change the hash.'
    $missingData = Join-Path $testRoot 'no-data'
    $missingStore = Join-Path $testRoot 'no-store'
    $empty = Get-VoidAgentCleanupPlan -PolicyPath $policyPath -StoreRoot $missingStore -DataRoot $missingData
    Assert-True (-not (Test-Path -LiteralPath $missingData) -and -not (Test-Path -LiteralPath $missingStore)) 'Plan must create neither a store nor a folder.'
    Assert-True (@($empty.coverage.rootsNotScanned | Where-Object { $_.path -eq $missingStore }).Count -eq 1) 'A missing store must be reported as not scanned.'

    $outFile = Join-Path $testRoot 'plan.json'
    $cliPlan = & pwsh -NoProfile -File $script:planScript plan -PolicyPath $policyPath -StoreRoot $store -DataRoot $dataRoot -OutFile $outFile | Out-String | ConvertFrom-Json
    Assert-True ($LASTEXITCODE -eq 0 -and $cliPlan.status -ceq 'plan') 'The CLI must print a plan.'
    Assert-True (Test-Path -LiteralPath $outFile -PathType Leaf) 'The CLI must persist a plan on request.'
    $refusal = & pwsh -NoProfile -File $script:planScript plan -PolicyPath $policyPath -StoreRoot $store -DataRoot $dataRoot -OutFile $outFile | Out-String | ConvertFrom-Json
    Assert-True ($LASTEXITCODE -eq 1 -and $refusal.message -like '*Refusing to overwrite*') 'The CLI must not overwrite a persisted plan.'
    Remove-Item -LiteralPath $outFile -Force
    $beforeRetired = Get-Listing $testRoot
    $refusal = & pwsh -NoProfile -File $script:planScript new-item -PolicyPath $policyPath -StoreRoot $store -DataRoot $dataRoot -WorkRoot $project -ItemName synthetic -By codex -Task fixture -Purpose test | Out-String | ConvertFrom-Json
    Assert-True ($LASTEXITCODE -eq 1 -and $refusal.status -ceq 'error' -and $refusal.message -like '*retired*read-only*') 'Legacy registration must fail before resolving a version 1 policy.'
    Assert-True (!(Compare-Object $beforeRetired (Get-Listing $testRoot))) 'A retired operation modified the version 1 fixture.'

    # Citations: an unreadable record root blocks; an ancestor reference retains; an invalid ledger blocks trees.
    New-TextFile (Join-Path $records 'broken.json') '{ not json'
    $broken = Get-VoidAgentCleanupPlan -PolicyPath $policyPath -StoreRoot $store -DataRoot $dataRoot
    Assert-Item $broken $run[1] 'blocked' 'citation_root_unreadable' 'An invalid record must block its root.' | Out-Null
    Remove-Item -LiteralPath (Join-Path $records 'broken.json') -Force
    New-TextFile (Join-Path $records 'ancestor.json') '{ "evidenceReferences": [ ".local/builds" ] }'
    Assert-Item (Get-VoidAgentCleanupPlan -PolicyPath $policyPath -StoreRoot $store -DataRoot $dataRoot) $tree.b1 'blocked' 'cited' 'A citation of an ancestor must retain.' | Out-Null
    Remove-Item -LiteralPath (Join-Path $records 'ancestor.json') -Force
    New-TextFile (Join-Path $store 'attempts\broken.json') '{ "schemaVersion": 1 }'
    Assert-Item (Get-VoidAgentCleanupPlan -PolicyPath $policyPath -StoreRoot $store -DataRoot $dataRoot) $tree.b1 'blocked' 'ledger_invalid' 'An invalid ledger must block every registered tree.' | Out-Null
    Remove-Item -LiteralPath (Join-Path $store 'attempts\broken.json') -Force

    # Policy refusals.
    $unmanaged = Join-Path $testRoot 'unmanaged-policy.json'
    New-TextFile $unmanaged (([ordered]@{ schemaVersion = 1; contractId = 'void.workspace-cleanup/1'; projects = @(@{ root = (Join-Path $testRoot 'projects\Unmanaged\x') }) }) | ConvertTo-Json -Depth 4)
    Assert-Throws { Get-VoidAgentCleanupPlan -PolicyPath $unmanaged -StoreRoot $store -DataRoot $dataRoot } '*Unmanaged*' 'An Unmanaged project must be rejected.'
    Assert-Throws { Get-VoidAgentCleanupPlan -PolicyPath (Join-Path $testRoot 'absent.json') -StoreRoot $store -DataRoot $dataRoot } '*does not exist*' 'A missing policy must fail.'
    $relativePolicy = Join-Path $testRoot 'relative-policy.json'
    New-TextFile $relativePolicy (([ordered]@{ schemaVersion = 1; contractId = 'void.workspace-cleanup/1'; projects = @(@{ root = $project; attemptRoots = @('../escape') }) }) | ConvertTo-Json -Depth 4)
    Assert-Throws { Get-VoidAgentCleanupPlan -PolicyPath $relativePolicy -StoreRoot $store -DataRoot $dataRoot } '*unsafe*' 'An escaping root must be rejected.'

    # --- The prediction matches a real removal of the removal set inside the fixture.
    & icacls $held /remove:d $env:USERNAME | Out-Null
    $deniedPath = $null
    $final = Get-VoidAgentCleanupPlan -PolicyPath $policyPath -StoreRoot $store -DataRoot $dataRoot -Name $names
    $removal = @($final.items | Where-Object { $_.verdict -ceq 'eligible' -or $_.verdict -ceq 'named' })
    Assert-True ($removal.Count -ge 10) 'The fixture must exercise a broad removal set.'
    $bytesBefore = Get-UniqueBytes $testRoot
    foreach ($item in $removal) { Remove-PlanItem $item.path }
    $bytesAfter = Get-UniqueBytes $testRoot
    Assert-Equal ([long]$final.totals.reclaimableBytes) ([long]($bytesBefore - $bytesAfter)) 'reclaimableBytes must equal the measured removal.'

    Write-Output "PASS: $script:assertions workspace cleanup assertions"
}
finally {
    if ($deniedPath) { & icacls $deniedPath /remove:d $env:USERNAME | Out-Null }
    if (Test-Path -LiteralPath $testRoot) {
        Get-ChildItem -LiteralPath $testRoot -Recurse -Force -File -ErrorAction SilentlyContinue | ForEach-Object { $_.IsReadOnly = $false }
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}
