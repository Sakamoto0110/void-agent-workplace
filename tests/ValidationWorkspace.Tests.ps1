$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot '..\src\VoidAgent.SharedStore\VoidAgent.SharedStore.psm1') -Force
$script:scriptPath = Join-Path $PSScriptRoot '..\scripts\shared-store.ps1'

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
function Get-Hash { param([string]$Path) (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash }
function Get-LinkType { param([string]$Path) [string](Get-Item -LiteralPath $Path -Force).LinkType }
function Invoke-Git {
    $repository, $arguments = $args
    $output = & git -C $repository -c user.name=vaw-test -c user.email=vaw-test@example.invalid -c core.autocrlf=false @arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "git $($arguments -join ' ') failed: $output" }
    return $output
}

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = [IO.Path]::GetFullPath((Join-Path $tempRoot ('VoidAgentWorkplace-workspace-tests-' + [Guid]::NewGuid().ToString('N'))))
if (-not $testRoot.StartsWith($tempRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Unsafe test directory '$testRoot'."
}
New-Item -ItemType Directory -Path $testRoot | Out-Null

try {
    $store = Join-Path $testRoot 'store'
    $attempts = Join-Path $testRoot 'attempts'

    # --- A frozen repository is snapshotted once, without being touched.
    $repository = Join-Path $testRoot 'repository'
    New-Item -ItemType Directory -Path $repository | Out-Null
    Invoke-Git $repository init --quiet | Out-Null
    New-BinaryFile (Join-Path $repository 'engine\core.bin') 300KB 1
    New-BinaryFile (Join-Path $repository 'assets dir ação\a[1].bin') 200KB 2
    [IO.File]::WriteAllText((Join-Path $repository 'README.md'), "small`n")
    Invoke-Git $repository add -A | Out-Null
    Invoke-Git $repository commit --quiet -m one | Out-Null

    $indexBefore = Get-Hash (Join-Path $repository '.git\index')
    $headBefore = Invoke-Git $repository rev-parse HEAD
    $tree = Invoke-Git $repository rev-parse 'HEAD^{tree}'
    $snapshot = Save-VoidAgentGitSnapshot -RepositoryPath $repository -StoreRoot $store
    Assert-True (-not $snapshot.reused) 'The first snapshot must seal a new entry.'
    Assert-Equal "git-tree:$tree" $snapshot.key 'Snapshot key must be the tree identity.'
    Assert-Equal 3 $snapshot.fileCount 'Snapshot file count mismatch.'
    Assert-Equal $indexBefore (Get-Hash (Join-Path $repository '.git\index')) 'Snapshot changed the repository index.'
    Assert-Equal $headBefore (Invoke-Git $repository rev-parse HEAD) 'Snapshot changed HEAD.'
    Assert-Equal '' ((Invoke-Git $repository status --porcelain) -join '') 'Snapshot dirtied the repository.'
    Assert-Equal 1 @(Invoke-Git $repository worktree list).Count 'Snapshot registered a worktree.'
    Assert-Equal 0 @(Get-ChildItem -LiteralPath (Join-Path $store 'tmp') -Force).Count 'Snapshot left temporary files.'

    Assert-True (Save-VoidAgentGitSnapshot -RepositoryPath $repository -StoreRoot $store).reused 'A sealed tree must be reused.'
    Invoke-Git $repository commit --quiet --allow-empty -m same-tree | Out-Null
    $sameTree = Save-VoidAgentGitSnapshot -RepositoryPath $repository -StoreRoot $store
    Assert-True ($sameTree.reused -and $sameTree.contentId -ceq $snapshot.contentId) 'A new commit with one tree must share its entry.'
    Assert-Throws { Save-VoidAgentGitSnapshot -RepositoryPath $repository -Revision 'does-not-exist' -StoreRoot $store } '*is not a commit*' 'An unknown revision must fail.'
    Assert-True (-not (Get-VoidAgentSharedEntry -Key 'tool:absent-1' -StoreRoot $store).found) 'Lookup must report a missing entry.'
    Assert-True (Get-VoidAgentSharedEntry -Key $snapshot.key -StoreRoot $store).found 'Lookup must find a sealed entry.'

    # --- Every attempt mounts the same bytes, including awkward real-world paths.
    $viewA = Join-Path $attempts 'run one\source'
    $viewB = Join-Path $attempts 'run-two\source'
    $mountA = Mount-VoidAgentSharedEntry -Key $snapshot.key -Destination $viewA -AttemptId 'run-one' -StoreRoot $store
    $mountB = Mount-VoidAgentSharedEntry -Key $snapshot.key -Destination $viewB -AttemptId 'run-two' -StoreRoot $store
    Assert-Equal 2 $mountA.linkedFiles 'Files above the threshold must be linked.'
    Assert-Equal 1 $mountA.copiedFiles 'Files below the threshold must be copied.'
    Assert-Equal (300KB + 200KB) $mountA.sharedBytes 'Shared byte count mismatch.'
    Assert-Equal "shared-entry:$($snapshot.contentId)" $mountB.evidenceReference 'Evidence reference mismatch.'
    $coreA = Join-Path $viewA 'engine\core.bin'
    $coreB = Join-Path $viewB 'engine\core.bin'
    $bracketed = Join-Path $viewB 'assets dir ação\a[1].bin'
    Assert-Equal 'HardLink' (Get-LinkType $coreA) 'A large input must be a link, not a copy.'
    Assert-Equal 'HardLink' (Get-LinkType $bracketed) 'Brackets and non-ASCII names must link.'
    Assert-Equal (Get-Hash (Join-Path $repository 'engine\core.bin')) (Get-Hash $coreB) 'Mounted content differs from the commit.'
    Assert-True ([IO.FileInfo]::new($coreA).IsReadOnly) 'Linked inputs must be read-only.'
    Assert-True ([IO.FileInfo]::new((Join-Path $viewA 'README.md')).IsReadOnly) 'Copied inputs must be read-only.'
    Assert-Equal 2 @(Get-ChildItem -LiteralPath (Join-Path $store 'attempts') -File).Count 'Each attempt must appear in the ledger.'
    Assert-Equal 0 @(Get-ChildItem -LiteralPath $attempts -Force -Directory -Recurse -Filter '*.vaw-mounting-*').Count 'A mount left its stage behind.'
    Assert-Throws { Mount-VoidAgentSharedEntry -Key $snapshot.key -Destination $viewA -AttemptId 'run-one' -StoreRoot $store } '*already exists*' 'A mount must not overwrite a destination.'
    Assert-Throws { Mount-VoidAgentSharedEntry -Key $snapshot.key -Destination (Join-Path $store 'inside') -AttemptId 'x' -StoreRoot $store } '*must not contain*' 'A mount must not land inside the store.'
    Assert-Throws { Mount-VoidAgentSharedEntry -Key $snapshot.key -Destination (Join-Path $attempts 'bad') -AttemptId '..\escape' -StoreRoot $store } '*Invalid attempt ID*' 'An unsafe attempt ID must fail.'

    $deepName = 'd' * 40
    $deepView = Join-Path $attempts (@(1..7 | ForEach-Object { $deepName }) -join '\')
    Assert-True ($deepView.Length -gt 260) 'The long-path case must exceed MAX_PATH.'
    Assert-Equal 2 (Mount-VoidAgentSharedEntry -Key $snapshot.key -Destination $deepView -AttemptId 'deep' -StoreRoot $store).linkedFiles 'A mount must work past MAX_PATH.'

    # --- An attempt adds beside the view but cannot alter the store through it.
    [IO.File]::WriteAllText((Join-Path $viewA 'engine\result.log'), 'attempt output')
    Assert-True (Test-VoidAgentSharedEntry -Key $snapshot.key -ViewPath $viewA -StoreRoot $store).valid 'New attempt files must not invalidate a view.'
    Assert-Throws { [IO.File]::WriteAllText($coreA, 'overwrite') } '*' 'Writing through a link must be refused.'
    Assert-Equal (Get-Hash (Join-Path $repository 'engine\core.bin')) (Get-Hash $coreB) 'A refused write changed shared bytes.'

    # --- Unlocking one file isolates a deliberate change to that attempt.
    Assert-Equal 'unlocked' (Unlock-VoidAgentSharedFile -Path $coreA -StoreRoot $store).status 'Unlock failed.'
    [IO.File]::WriteAllText($coreA, 'deliberate mutation')
    $mutated = Test-VoidAgentSharedEntry -Key $snapshot.key -ViewPath $viewA -StoreRoot $store
    Assert-True (-not $mutated.valid) 'A mutated view must not verify.'
    Assert-Equal 'engine/core.bin' @($mutated.modified)[0] 'Verification must name the changed file.'
    Assert-True (Test-VoidAgentSharedEntry -Key $snapshot.key -ViewPath $viewB -StoreRoot $store).valid 'A mutation leaked into another attempt.'
    Assert-True (Test-VoidAgentSharedEntry -Key $snapshot.key -StoreRoot $store).valid 'A mutation reached the store.'
    Assert-True ([IO.FileInfo]::new($coreB).IsReadOnly) 'Unlock must leave the remaining links read-only.'

    # --- Force-deleting a view clears the shared attribute; verification restores it.
    Remove-Item -LiteralPath (Join-Path $attempts 'run-two') -Recurse -Force
    Assert-True (Test-VoidAgentSharedEntry -Key $snapshot.key -StoreRoot $store).valid 'Deleting an attempt must not damage the store.'
    Assert-True ([IO.FileInfo]::new((Join-Path $deepView 'engine\core.bin')).IsReadOnly) 'Verification must restore the read-only attribute.'

    # --- One key names one content; unsealable sources are refused.
    $toolOne = Join-Path $testRoot 'tool-one'
    New-BinaryFile (Join-Path $toolOne 'bin\tool.dll') 100KB 3
    New-Item -ItemType Directory -Path (Join-Path $toolOne 'empty') | Out-Null
    $tool = Import-VoidAgentSharedTree -SourcePath $toolOne -Kind tool -Key 'tool:sample-1.0' -Description 'Sample tool' -StoreRoot $store
    Assert-True (-not $tool.reused) 'The first import must seal a new entry.'
    Assert-True (Import-VoidAgentSharedTree -SourcePath $toolOne -Kind tool -Key 'tool:sample-1.0' -Description 'Sample tool' -StoreRoot $store).reused 'Identical content must be reused.'
    Assert-Equal "content:$($tool.contentId)" (Import-VoidAgentSharedTree -SourcePath $toolOne -Kind fixture -Description 'No key' -StoreRoot $store).key 'A keyless import must use its content identity.'
    $toolView = Join-Path $attempts 'tool-view'
    Mount-VoidAgentSharedEntry -Key 'tool:sample-1.0' -Destination $toolView -AttemptId 'tool-run' -StoreRoot $store | Out-Null
    Assert-True (Test-Path -LiteralPath (Join-Path $toolView 'empty') -PathType Container) 'Empty directories must be preserved.'
    $toolTwo = Join-Path $testRoot 'tool-two'
    New-BinaryFile (Join-Path $toolTwo 'bin\tool.dll') 100KB 4
    Assert-Throws { Import-VoidAgentSharedTree -SourcePath $toolTwo -Kind tool -Key 'tool:sample-1.0' -Description 'Other' -StoreRoot $store } '*One key names one content*' 'A key must not be rebound to other content.'
    Assert-Throws { Import-VoidAgentSharedTree -SourcePath $toolTwo -Kind tool -Key 'Not A Key' -Description 'Bad' -StoreRoot $store } '*Invalid shared entry key*' 'An invalid key must fail.'
    Assert-Throws { Import-VoidAgentSharedTree -SourcePath $repository -Kind tool -Key 'tool:repo' -Description 'Checkout' -StoreRoot $store } '*Git checkout*' 'A live checkout must be snapshotted, not imported.'
    Assert-Throws { Import-VoidAgentSharedTree -SourcePath $store -Kind tool -Key 'tool:self' -Description 'Self' -StoreRoot $store } '*must not contain*' 'The store must not import itself.'
    if ($IsWindows) {
        $withJunction = Join-Path $testRoot 'with-junction'
        New-Item -ItemType Directory -Path $withJunction | Out-Null
        New-Item -ItemType Junction -Path (Join-Path $withJunction 'link') -Value $toolOne | Out-Null
        Assert-Throws { Import-VoidAgentSharedTree -SourcePath $withJunction -Kind tool -Key 'tool:junction' -Description 'Junction' -StoreRoot $store } '*reparse points*' 'Reparse points must not be sealed.'
    }

    # --- A damaged entry stops mounts; it is reported, not repaired.
    $sealedManifest = Join-Path $store ('entries\' + ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes('tool:sample-1.0'))).ToLowerInvariant()) + '.json')
    $entryDocument = Get-Content -Raw -LiteralPath $sealedManifest | ConvertFrom-Json
    $damagedSha = [string]$entryDocument.files[0].sha256
    $damagedBlob = Join-Path $store "blobs\$($damagedSha.Substring(0, 2))\$damagedSha"
    ([IO.FileInfo]::new($damagedBlob)).IsReadOnly = $false
    [IO.File]::WriteAllText($damagedBlob, 'damaged')
    $damaged = Test-VoidAgentSharedEntry -Key 'tool:sample-1.0' -StoreRoot $store
    Assert-True (-not $damaged.valid -and @($damaged.modified).Count -eq 1) 'Verification must detect a damaged blob.'
    Assert-Throws { Mount-VoidAgentSharedEntry -Key 'tool:sample-1.0' -Destination (Join-Path $attempts 'after-damage') -AttemptId 'x' -StoreRoot $store } '*failed verification*' 'A damaged entry must not mount.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $attempts 'after-damage'))) 'A refused mount must not expose a destination.'
    Assert-True (-not (Test-VoidAgentSharedEntry -Key 'tool:sample-1.0' -ViewPath $toolView -StoreRoot $store).valid) 'A view sharing a damaged blob must fail.'
    $tamperedManifest = Join-Path $testRoot 'store-tamper'
    Copy-Item -LiteralPath $store -Destination $tamperedManifest -Recurse
    $tamperedPath = Join-Path $tamperedManifest "entries\$(Split-Path -Leaf $sealedManifest)"
    $entryDocument.description = 'edited'
    $entryDocument.totalBytes = 1
    $entryDocument.files[0].length = 1
    [IO.File]::WriteAllText($tamperedPath, ($entryDocument | ConvertTo-Json -Depth 8))
    Assert-Throws { Get-VoidAgentSharedEntry -Key 'tool:sample-1.0' -StoreRoot $tamperedManifest } '*content identity*' 'An edited manifest must not be trusted.'

    # --- Adoption reclaims harness copies without changing what any path reads.
    $adoptStore = Join-Path $testRoot 'adopt-store'
    $harness = Join-Path $testRoot 'harness'
    foreach ($run in 1..3) {
        New-BinaryFile (Join-Path $harness "run-$run\bin\runtimes\native\shared lib [x].so") 2MB 7
        New-BinaryFile (Join-Path $harness "run-$run\unique.bin") 1200KB (100 + $run)
        New-BinaryFile (Join-Path $harness "run-$run\small.bin") 10KB 8
    }
    New-BinaryFile (Join-Path $harness 'checkout\file.bin') 2MB 7
    New-Item -ItemType Directory -Path (Join-Path $harness 'checkout\.git') | Out-Null
    $sharedPaths = @(1..3 | ForEach-Object { Join-Path $harness "run-$_\bin\runtimes\native\shared lib [x].so" })
    $hashesBefore = @{}
    foreach ($file in Get-ChildItem -LiteralPath $harness -Recurse -File -Force) { $hashesBefore[$file.FullName] = Get-Hash $file.FullName }

    $preview = Invoke-VoidAgentSharedAdoption -AttemptPath $harness -AttemptId 'harness' -StoreRoot $adoptStore -WhatIf
    Assert-Equal 'would_adopt' $preview.status 'A dry run must say so.'
    Assert-Equal (2 * 2MB) $preview.reclaimedBytes 'A dry run must report the reclaimable bytes.'
    Assert-Equal 0 $preview.alreadyShared 'A dry run must not count copies as shared.'
    Assert-True (-not (Test-Path -LiteralPath $adoptStore)) 'A dry run must not create the store.'
    Assert-True (-not [IO.FileInfo]::new($sharedPaths[0]).IsReadOnly) 'A dry run must not change attempt files.'
    Assert-Equal '' (Get-LinkType $sharedPaths[0]) 'A dry run must not link attempt files.'

    $adoption = Invoke-VoidAgentSharedAdoption -AttemptPath $harness -AttemptId 'harness' -StoreRoot $adoptStore
    Assert-Equal 'adopted' $adoption.status 'Adoption status mismatch.'
    Assert-Equal (2 * 2MB) $adoption.reclaimedBytes 'Adoption must reclaim every duplicate after the first.'
    Assert-Equal $preview.reclaimedBytes $adoption.reclaimedBytes 'A dry run must predict what adoption reclaims.'
    Assert-Equal $preview.alreadyShared $adoption.alreadyShared 'A dry run must predict what adoption finds shared.'
    Assert-Equal 2 $adoption.linkedFiles 'Adoption link count mismatch.'
    Assert-Equal 4 $adoption.newBlobs 'Each unique large file must become one blob.'
    Assert-Equal 1 $adoption.skipped.gitCheckouts 'A Git checkout must be skipped and reported.'
    foreach ($path in $sharedPaths) { Assert-Equal 'HardLink' (Get-LinkType $path) 'A duplicate was not replaced by a link.' }
    Assert-True (-not [IO.FileInfo]::new((Join-Path $harness 'checkout\file.bin')).IsReadOnly) 'Adoption reached into a Git checkout.'
    Assert-True (-not [IO.FileInfo]::new((Join-Path $harness 'run-1\small.bin')).IsReadOnly) 'Adoption reached below the threshold.'
    foreach ($item in $hashesBefore.GetEnumerator()) { Assert-Equal $item.Value (Get-Hash $item.Key) "Adoption changed what '$($item.Key)' reads." }

    $again = Invoke-VoidAgentSharedAdoption -AttemptPath $harness -AttemptId 'harness' -StoreRoot $adoptStore
    Assert-Equal 0 $again.reclaimedBytes 'A repeated adoption must reclaim nothing.'
    Assert-Equal 6 $again.alreadyShared 'A repeated adoption must recognize its links.'

    # Linked files must not read as reclaimable: the dry run has to match the run it previews.
    $previewAgain = Invoke-VoidAgentSharedAdoption -AttemptPath $harness -AttemptId 'harness' -StoreRoot $adoptStore -WhatIf
    Assert-Equal 0 $previewAgain.reclaimedBytes 'A dry run after adoption must report nothing reclaimable.'
    Assert-Equal $again.reclaimedBytes $previewAgain.reclaimedBytes 'A dry run must match a repeated adoption in bytes.'
    Assert-Equal $again.alreadyShared $previewAgain.alreadyShared 'A dry run must recognize links as a repeated adoption does.'

    # --- Force-deleting one attempt clears the attribute its links share; they remain links to the blob.
    $swept = Join-Path $testRoot 'swept'
    foreach ($run in 1..3) { New-BinaryFile (Join-Path $swept "run-$run\same.bin") 2MB 12 }
    Invoke-VoidAgentSharedAdoption -AttemptPath $swept -AttemptId 'swept' -StoreRoot $adoptStore | Out-Null
    Remove-Item -LiteralPath (Join-Path $swept 'run-3') -Recurse -Force
    $sweptLink = Join-Path $swept 'run-1\same.bin'
    $sweptHash = Get-Hash $sweptLink
    if ($IsWindows) {
        Assert-True (-not [IO.FileInfo]::new($sweptLink).IsReadOnly) 'This case needs the shared attribute cleared by the deletion.'
        $sweptPreview = Invoke-VoidAgentSharedAdoption -AttemptPath $swept -AttemptId 'swept' -StoreRoot $adoptStore -WhatIf
        Assert-Equal 0 $sweptPreview.reclaimedBytes 'A dry run must not count a link to the blob as reclaimable.'
        Assert-Equal 2 $sweptPreview.alreadyShared 'A dry run must recognize links without their attribute.'
        Assert-True (-not [IO.FileInfo]::new($sweptLink).IsReadOnly) 'A dry run must not restore the attribute.'
        $sweptResult = Invoke-VoidAgentSharedAdoption -AttemptPath $swept -AttemptId 'swept' -StoreRoot $adoptStore
        Assert-Equal 0 $sweptResult.reclaimedBytes 'Adoption must not claim bytes for a link to the blob.'
        Assert-Equal 2 $sweptResult.alreadyShared 'Adoption must recognize links without their attribute.'
        Assert-Equal 0 $sweptResult.linkedFiles 'Adoption must not relink a link to the blob.'
        Assert-True ([IO.FileInfo]::new($sweptLink).IsReadOnly) 'Adoption must restore the attribute on its links.'
        Assert-Equal $sweptHash (Get-Hash $sweptLink) 'Adoption changed what a link reads.'

        # A real copy beside those links is still reclaimable, with or without the attribute.
        Remove-Item -LiteralPath (Join-Path $swept 'run-2') -Recurse -Force
        New-BinaryFile (Join-Path $swept 'run-4\same.bin') 2MB 12
        ([IO.FileInfo]::new((Join-Path $swept 'run-4\same.bin'))).IsReadOnly = $true
        $mixedPreview = Invoke-VoidAgentSharedAdoption -AttemptPath $swept -AttemptId 'swept' -StoreRoot $adoptStore -WhatIf
        $mixedResult = Invoke-VoidAgentSharedAdoption -AttemptPath $swept -AttemptId 'swept' -StoreRoot $adoptStore
        Assert-Equal 2MB $mixedResult.reclaimedBytes 'Adoption must reclaim a real copy beside links.'
        Assert-Equal 1 $mixedResult.linkedFiles 'Adoption must link a real copy beside links.'
        Assert-Equal 1 $mixedResult.alreadyShared 'Adoption must count only the existing link as shared.'
        Assert-Equal $mixedResult.reclaimedBytes $mixedPreview.reclaimedBytes 'A dry run must match adoption beside links.'
        Assert-Equal $mixedResult.alreadyShared $mixedPreview.alreadyShared 'A dry run must count shared files as adoption does.'
        Assert-Equal 'HardLink' (Get-LinkType (Join-Path $swept 'run-4\same.bin')) 'A real copy was not replaced by a link.'
    }

    $locked = Join-Path $testRoot 'locked'
    New-BinaryFile (Join-Path $locked 'a\same.bin') 2MB 9
    New-BinaryFile (Join-Path $locked 'b\same.bin') 2MB 9
    $handle = [IO.File]::Open((Join-Path $locked 'b\same.bin'), 'Open', 'Read', 'None')
    try {
        $lockedPreview = Invoke-VoidAgentSharedAdoption -AttemptPath $locked -AttemptId 'locked' -StoreRoot $adoptStore -WhatIf
        $lockedResult = Invoke-VoidAgentSharedAdoption -AttemptPath $locked -AttemptId 'locked' -StoreRoot $adoptStore
        Assert-Equal 1 $lockedResult.skipped.inUse 'A file in use must be skipped and reported.'
        Assert-Equal $lockedResult.skipped.inUse $lockedPreview.skipped.inUse 'A dry run must report files in use as adoption does.'
        Assert-Equal $lockedResult.reclaimedBytes $lockedPreview.reclaimedBytes 'A dry run must not count a file in use as reclaimable.'
    }
    finally { $handle.Dispose() }
    Assert-Equal (Get-Hash (Join-Path $locked 'a\same.bin')) (Get-Hash (Join-Path $locked 'b\same.bin')) 'A skipped file changed.'

    $corrupt = Join-Path $testRoot 'corrupt'
    New-BinaryFile (Join-Path $corrupt 'first\good.bin') 2MB 11
    $goodHash = (Get-Hash (Join-Path $corrupt 'first\good.bin')).ToLowerInvariant()
    Invoke-VoidAgentSharedAdoption -AttemptPath (Join-Path $corrupt 'first') -AttemptId 'corrupt-1' -StoreRoot $adoptStore | Out-Null
    $badBlob = Join-Path $adoptStore "blobs\$($goodHash.Substring(0, 2))\$goodHash"
    New-BinaryFile (Join-Path $corrupt 'second\good.bin') 2MB 11
    $secondBefore = Get-Hash (Join-Path $corrupt 'second\good.bin')
    # Break the shared link first so the damage reaches only the stored blob.
    Unlock-VoidAgentSharedFile -Path (Join-Path $corrupt 'first\good.bin') -StoreRoot $adoptStore | Out-Null
    ([IO.FileInfo]::new($badBlob)).IsReadOnly = $false
    $damagedBytes = [byte[]]::new(2MB)
    [IO.File]::WriteAllBytes($badBlob, $damagedBytes)
    Assert-Throws { Invoke-VoidAgentSharedAdoption -AttemptPath (Join-Path $corrupt 'second') -AttemptId 'corrupt-2' -StoreRoot $adoptStore } '*does not match its identity*' 'Adoption must not replace good bytes with a damaged blob.'
    Assert-Equal $secondBefore (Get-Hash (Join-Path $corrupt 'second\good.bin')) 'A refused adoption changed the file.'
    Assert-Throws { Invoke-VoidAgentSharedAdoption -AttemptPath $adoptStore -AttemptId 'self' -StoreRoot $adoptStore } '*must not contain*' 'The store must not adopt itself.'

    # --- The runtime command exposes the same operations as JSON.
    $cliStore = Join-Path $testRoot 'cli-store'
    $cliSnapshot = & pwsh -NoProfile -NonInteractive -File $script:scriptPath snapshot -RepositoryPath $repository -StoreRoot $cliStore | ConvertFrom-Json
    Assert-Equal 0 $LASTEXITCODE 'CLI snapshot failed.'
    Assert-Equal $snapshot.contentId $cliSnapshot.contentId 'One tree must have one content identity.'
    $cliLookup = & pwsh -NoProfile -NonInteractive -File $script:scriptPath lookup -Key $cliSnapshot.key -StoreRoot $cliStore | ConvertFrom-Json
    Assert-True $cliLookup.found 'CLI lookup failed.'
    $cliView = Join-Path $attempts 'cli-view'
    $cliMount = & pwsh -NoProfile -NonInteractive -File $script:scriptPath mount -Key $cliSnapshot.key -Destination $cliView -AttemptId cli -StoreRoot $cliStore | ConvertFrom-Json
    Assert-Equal 'mounted' $cliMount.status 'CLI mount failed.'
    & pwsh -NoProfile -NonInteractive -File $script:scriptPath verify -Key $cliSnapshot.key -ViewPath $cliView -StoreRoot $cliStore | Out-Null
    Assert-Equal 0 $LASTEXITCODE 'CLI verification of a clean view must succeed.'
    Unlock-VoidAgentSharedFile -Path (Join-Path $cliView 'engine\core.bin') -StoreRoot $cliStore | Out-Null
    [IO.File]::WriteAllText((Join-Path $cliView 'engine\core.bin'), 'changed')
    & pwsh -NoProfile -NonInteractive -File $script:scriptPath verify -Key $cliSnapshot.key -ViewPath $cliView -StoreRoot $cliStore | Out-Null
    Assert-Equal 1 $LASTEXITCODE 'CLI verification of a changed view must exit nonzero.'
    $cliPreview = & pwsh -NoProfile -NonInteractive -File $script:scriptPath adopt -Path (Join-Path $testRoot 'tool-two') -AttemptId cli -StoreRoot (Join-Path $testRoot 'cli-preview') -MinimumBytes 1 -WhatIf | ConvertFrom-Json
    Assert-Equal 'would_adopt' $cliPreview.status 'CLI adoption must honor -WhatIf.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $testRoot 'cli-preview'))) 'CLI dry run created a store.'
}
finally {
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force }
}

Write-Output "PASS: $script:assertions validation workspace assertions"
