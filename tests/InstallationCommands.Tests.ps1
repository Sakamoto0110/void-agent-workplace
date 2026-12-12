$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# update -Check / update / update -Apply / rollback and their interaction with pause, on a synthetic workspace
# served by a synthetic VAW copy. Nothing outside the temporary fixture is touched.
$source = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$script:count = 0
function Assert([bool]$Condition, [string]$Message) { $script:count++; if (!$Condition) { throw $Message } }
function Write-Json($Value, [string]$Path) { [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false)) }
function Read-Json([string]$Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable }
function Hash([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Vaw([string[]]$Arguments, [int]$ExpectedExit = 0) {
    $output = @(& pwsh -NoProfile -NonInteractive -File $script:command @Arguments)
    Assert ($LASTEXITCODE -eq $ExpectedExit) "Expected exit $ExpectedExit from vaw.ps1 $($Arguments -join ' '), got $LASTEXITCODE`: $($output -join ' ')"
    ($output -join "`n") | ConvertFrom-Json -AsHashtable -Depth 50
}
function FixtureGit([string]$Root, [string[]]$Arguments) { & git -C $Root @Arguments 2>&1 | Out-Null; if ($LASTEXITCODE -ne 0) { throw "git $Arguments failed in $Root" } }
function LinkTarget([string]$Path) { [IO.Path]::GetFullPath([string]@((Get-Item -LiteralPath $Path -Force).Target)[0]) }

$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$fixture = Join-Path $temp ('VAW-installation-commands-' + [Guid]::NewGuid().ToString('N'))
if (-not $fixture.StartsWith($temp + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe fixture.' }
$saved = @{ LOCALAPPDATA = $env:LOCALAPPDATA; APPDATA = $env:APPDATA }
try {
    $vaw = Join-Path $fixture 'vaw'
    $folder = Join-Path $fixture 'workspace'
    $governance = Join-Path $folder '.governance'
    New-Item -ItemType Directory -Path $vaw, $governance, (Join-Path $fixture 'local'), (Join-Path $fixture 'roaming') | Out-Null
    $env:LOCALAPPDATA = Join-Path $fixture 'local'; $env:APPDATA = Join-Path $fixture 'roaming'
    foreach ($item in 'src', 'schemas', 'contracts', 'capabilities', 'examples', 'scripts', 'adapters', 'profiles', 'Activate.ps1', 'vaw.ps1', 'version.json') {
        Copy-Item -LiteralPath (Join-Path $source $item) -Destination $vaw -Recurse
    }
    Set-Content -LiteralPath (Join-Path $vaw '.gitignore') -Value '/.local/'
    FixtureGit $vaw @('init', '--quiet', '--initial-branch=main'); FixtureGit $vaw @('-c', 'user.email=t@example.invalid', '-c', 'user.name=t', 'add', '-A')
    FixtureGit $vaw @('-c', 'user.email=t@example.invalid', '-c', 'user.name=t', 'commit', '--quiet', '-m', 'fixture platform')
    $script:command = Join-Path $vaw 'vaw.ps1'
    $version = [string](Read-Json (Join-Path $vaw 'version.json')).version

    # Workspace with three members, governance-owned profiles and workplace definition.
    $profiles = Join-Path $governance 'profiles'; $workplaces = Join-Path $governance 'workplaces'
    New-Item -ItemType Directory -Path $profiles, (Join-Path $workplaces 'trio') | Out-Null
    foreach ($id in 'alpha', 'beta', 'gamma') {
        $root = Join-Path $profiles $id
        Copy-Item -LiteralPath (Join-Path $source 'tests/fixtures/synthetic-profile/profiles/sample') -Destination $root -Recurse
        $profile = Read-Json (Join-Path $root 'profile.json'); $profile.id = $id; $profile.acceptedRemoteIdentities = @("remote:example.test/acme/$id")
        Write-Json $profile (Join-Path $root 'profile.json')
        foreach ($name in 'composition.json', 'adapter-registry.json') { $d = Read-Json (Join-Path $root $name); $d.profileId = $id; Write-Json $d (Join-Path $root $name) }
        $repository = Join-Path $folder $id
        New-Item -ItemType Directory -Path $repository | Out-Null
        FixtureGit $repository @('init', '--quiet', '--initial-branch=main'); FixtureGit $repository @('remote', 'add', 'origin', "git@example.test:acme/$id.git")
        [IO.File]::WriteAllText((Join-Path $repository 'PROJECT.md'), "Fixture authority for $id")
    }
    FixtureGit $governance @('init', '--quiet')
    $revision = [string](Read-Json (Join-Path $profiles 'alpha/profile.json')).revision
    $definitionPath = Join-Path $workplaces 'trio/workplace.json'
    function Set-Definition([string]$WorkplaceRevision, [string]$Platform) {
        Write-Json ([ordered]@{ schemaVersion = 1; id = 'trio'; revision = $WorkplaceRevision; displayName = 'Synthetic trio'
            platformVersion = $Platform; profileRevision = $revision
            members = @('alpha', 'beta', 'gamma' | ForEach-Object { [ordered]@{ profileId = $_; remoteName = 'origin' } }) }) $definitionPath
    }
    Set-Definition '1' $version

    $bindings = Join-Path $vaw '.local/bindings/trio.json'
    $mirror = Join-Path $fixture 'machine/bindings.json'
    New-Item -ItemType Directory -Path (Split-Path -Parent $bindings), (Split-Path -Parent $mirror) | Out-Null
    $gen1 = Join-Path $vaw '.local/deployments/gen1'
    $bind = @(& pwsh -NoProfile -NonInteractive -File (Join-Path $vaw 'scripts/bind-workplace.ps1') -WorkplacePath $folder -WorkplaceId trio `
        -WorkplaceRevision 1 -BindingsPath $bindings -ProfilesPath $profiles -WorkplacesPath $workplaces -Adapter 'codex,claude' `
        -DestinationTemplate "$gen1\packages\{profile}\{agent}") -join "`n" | ConvertFrom-Json -AsHashtable
    Assert ($bind.status -ceq 'bound') "Fixture binding failed: $($bind | ConvertTo-Json -Depth 5 -Compress)"
    Copy-Item -LiteralPath $bindings -Destination $mirror
    Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $bindings) 'workplace-bindings.json') -Destination (Split-Path -Parent $mirror)
    $packages = @($bind.packages | ForEach-Object { [string]$_.destination })
    $inventoryPath = Join-Path $gen1 'package-inventory.json'
    $files = [ordered]@{}
    foreach ($p in $packages) { foreach ($f in Get-ChildItem -LiteralPath $p -Recurse -File | Sort-Object FullName) { $files[$f.FullName] = Hash $f.FullName } }
    Write-Json ([ordered]@{ roots = $packages; files = $files }) $inventoryPath
    $activationPath = Join-Path $governance '.local/activation.json'
    New-Item -ItemType Directory -Path (Split-Path -Parent $activationPath) | Out-Null
    Write-Json ([ordered]@{ infrastructureRoot = $vaw; workplacePath = $folder; bindingsPath = $bindings; registryMirrors = @($bindings, $mirror)
        platformVersion = $version; profileRevision = $revision; workplaceRevision = '1'; packages = $packages
        packageInventoryPath = $inventoryPath; packageInventorySha256 = (Hash $inventoryPath); artifactEdition = 'gen1'; sourceCommit = 'older' }) $activationPath
    $registered = @(& pwsh -NoProfile -NonInteractive -File (Join-Path $vaw 'Activate.ps1') -Type Workspace -Root $folder -ActivationId trio) -join "`n" | ConvertFrom-Json -AsHashtable
    Assert ($LASTEXITCODE -eq 0 -and $registered.activation.id -ceq 'trio') 'The fixture workspace could not be registered.'
    $alphaPackage = ($packages | Where-Object { $_ -like '*\alpha\codex' })
    $link = Join-Path $folder 'alpha/.agents/skills'
    if ($IsWindows) { New-Item -ItemType Directory -Path (Split-Path -Parent $link) | Out-Null; New-Item -ItemType Junction -Path $link -Target $alphaPackage | Out-Null }
    $originalActivation = Hash $activationPath
    $originalRegistry = Hash (Join-Path (Split-Path -Parent $bindings) 'workplace-bindings.json')

    # 1. update -Check is read-only and reports the change; the check code is stable.
    Set-Definition '2' $version
    $before = Hash $activationPath
    $check = Vaw @('update', '-Check', '-Id', 'trio') 10
    Assert ($check.status -ceq 'update_available' -and @($check.changes | Where-Object { $_.item -ceq 'workplaceRevision' -and $_.to -ceq '2' }).Count -eq 1) 'The check did not report the workplace revision change.'
    Assert ($check.checkId -cmatch '^[0-9a-f]{16}$' -and (Vaw @('update', '-Check', '-Id', 'trio') 10).checkId -ceq $check.checkId) 'The check code is not stable.'
    Assert ((Hash $activationPath) -ceq $before -and !(Test-Path -LiteralPath (Join-Path $vaw '.local/deployments/trio-*'))) 'update -Check wrote something.'

    # 2. Without a current check, update refuses non-interactively; a stale code is named as such.
    $refused = Vaw @('update', '-Id', 'trio') 7
    Assert ($refused.status -ceq 'not_checked' -and $refused.checkId -ceq $check.checkId) 'An unchecked update was not refused.'
    $edited = Read-Json $definitionPath; $edited.displayName = 'Synthetic trio (edited)'; Write-Json $edited $definitionPath
    $stale = Vaw @('update', '-Id', 'trio', '-CheckId', $check.checkId) 7
    Assert ($stale.status -ceq 'check_stale') 'A stale check code was accepted.'

    # 3. A definition that pins another platform blocks both the check and the update.
    Set-Definition '2' '9.9.9.9'
    $blocked = Vaw @('update', '-Check', '-Id', 'trio') 11
    Assert ($blocked.status -ceq 'blocked' -and $blocked.blockers.Count -eq 1) 'A platform mismatch did not block.'
    Vaw @('update', '-Id', 'trio', '-Unchecked') 11 | Out-Null
    Set-Definition '2' $version

    # 4. A paused installation refuses update and apply.
    Vaw @('pause', '-Id', 'trio') | Out-Null
    $fresh = Vaw @('update', '-Check', '-Id', 'trio') 10
    Assert (@($fresh.warnings | Where-Object { $_ -match 'paused' }).Count -eq 1) 'The check did not warn about the pause.'
    $pausedPrepare = Vaw @('update', '-Id', 'trio', '-CheckId', $fresh.checkId) 1
    Assert ($pausedPrepare.preparation.message -match 'paused') 'A paused installation prepared an update.'
    Vaw @('resume', '-Id', 'trio') | Out-Null

    # 5. A checked update prepares a generation and changes nothing active.
    $fresh = Vaw @('update', '-Check', '-Id', 'trio') 10
    $prepared = Vaw @('update', '-Id', 'trio', '-CheckId', $fresh.checkId)
    Assert ($prepared.status -ceq 'prepared' -and $prepared.checked -and $prepared.packages -eq 6) 'The checked update was not prepared.'
    Assert ((Hash $activationPath) -ceq $originalActivation) 'Preparation changed the active selection.'
    $record = Read-Json (Join-Path $prepared.generation 'update.json')
    Assert ($record.checkId -ceq $fresh.checkId -and !$record.unchecked) 'The preparation did not record its check.'

    $preparedPath = Join-Path $prepared.generation 'prepared-update.json'
    $receipt = Read-Json $preparedPath
    $candidateManifest = Join-Path $receipt.selection.packages[0] 'void-package.json'
    $candidateInventory = $receipt.selection.packageInventoryPath
    $candidateBytes = [IO.File]::ReadAllBytes($candidateManifest)
    $inventoryBytes = [IO.File]::ReadAllBytes($candidateInventory)
    $receiptBytes = [IO.File]::ReadAllBytes($preparedPath)
    $legacyCandidate = Read-Json $candidateManifest
    $legacyCandidate.capabilities += @{id='worktree-closure';version='1'}
    Write-Json $legacyCandidate $candidateManifest
    $updatedInventory = Read-Json $candidateInventory
    $updatedInventory.files[$candidateManifest] = Hash $candidateManifest
    Write-Json $updatedInventory $candidateInventory
    $receipt.selection.packageInventorySha256 = Hash $candidateInventory
    Write-Json $receipt $preparedPath
    $refusedCandidate = Vaw @('update', '-Apply', '-Id', 'trio') 1
    Assert ($refusedCandidate.message -match 'retired capability' -and (Hash $activationPath) -ceq $originalActivation) 'Apply accepted a legacy package.'
    [IO.File]::WriteAllBytes($candidateManifest,$candidateBytes)
    [IO.File]::WriteAllBytes($candidateInventory,$inventoryBytes)
    [IO.File]::WriteAllBytes($preparedPath,$receiptBytes)

    # 6. A failing apply restores the selection, registries and skill links.
    $stray = Join-Path $folder 'stray'
    New-Item -ItemType Directory -Path $stray | Out-Null; FixtureGit $stray @('init', '--quiet')
    $failed = Vaw @('update', '-Apply', '-Id', 'trio') 1
    Assert ($failed.message -match 'restored' -and $failed.message -notmatch 'path is empty') "A failing apply did not fail on the stray member or did not restore: $($failed.message)"
    Assert ((Hash $activationPath) -ceq $originalActivation -and (Hash (Join-Path (Split-Path -Parent $bindings) 'workplace-bindings.json')) -ceq $originalRegistry) 'A failing apply left changed controls.'
    if ($IsWindows) { Assert ((LinkTarget $link) -eq $alphaPackage) 'A failing apply left a moved skill link.' }
    Remove-Item -LiteralPath $stray -Recurse -Force

    # 7. Apply switches selection, registry pins and native skill links.
    $applied = Vaw @('update', '-Apply', '-Id', 'trio')
    $active = Read-Json $activationPath
    Assert ($applied.status -ceq 'applied' -and $active.workplaceRevision -ceq '2' -and $active.artifactEdition -ceq (Split-Path -Leaf $prepared.generation)) 'Apply did not switch the selection.'
    foreach ($registryFile in (Join-Path (Split-Path -Parent $bindings) 'workplace-bindings.json'), (Join-Path (Split-Path -Parent $mirror) 'workplace-bindings.json')) {
        Assert (((Read-Json $registryFile).workplaceBindings | Where-Object { $_.workplaceId -ceq 'trio' }).workplaceRevision -ceq '2') "Apply did not update the registry pin in '$registryFile'."
    }
    if ($IsWindows) { Assert ((LinkTarget $link) -like "$($prepared.generation)*alpha*codex") 'Apply did not move the native skill link to the new package.' }
    $status = Vaw @('installation', 'status', '-InfrastructureRoot', $vaw, '-ActivationPath', $activationPath) 0
    Assert ($status.generation -ceq (Split-Path -Leaf $prepared.generation) -and $status.packages.inventory -ceq 'ok') 'Status does not see the applied generation.'

    # 8. Rollback returns to the previous selection and links; a second rollback is refused.
    $legacyManifest = Join-Path $packages[0] 'void-package.json'
    $originalManifest = [IO.File]::ReadAllBytes($legacyManifest)
    $legacyPackage = Read-Json $legacyManifest
    $legacyPackage.capabilities += @{id='worktree-closure';version='1'}
    Write-Json $legacyPackage $legacyManifest
    $activeHash = Hash $activationPath
    $refusedRollback = Vaw @('rollback', '-Id', 'trio') 1
    Assert ($refusedRollback.message -match 'retired capability' -and (Hash $activationPath) -ceq $activeHash) 'Rollback accepted a legacy package.'
    [IO.File]::WriteAllBytes($legacyManifest,$originalManifest)
    $window = Join-Path $vaw '.local/maintenance-window.json'
    Write-Json @{status='completed';generation='another-installation'} $window
    $otherWindow = Hash $window
    $rolled = Vaw @('rollback', '-Id', 'trio')
    Assert ($rolled.status -ceq 'rolled_back' -and (Hash $activationPath) -ceq $originalActivation -and
        (Hash (Join-Path (Split-Path -Parent $bindings) 'workplace-bindings.json')) -ceq $originalRegistry) 'Rollback did not restore the previous selection and registry.'
    Assert ((Hash $window) -ceq $otherWindow) 'Rollback overwrote the maintenance record of another installation.'
    if ($IsWindows) { Assert ((LinkTarget $link) -eq $alphaPackage) 'Rollback did not restore the skill link.' }
    $again = Vaw @('rollback', '-Id', 'trio') 1
    Assert ($again.message -match 'already rolled back') 'A second rollback was not refused.'

    # 9. -Unchecked is accepted deliberately and recorded.
    $unchecked = Vaw @('update', '-Id', 'trio', '-Unchecked')
    Assert ($unchecked.status -ceq 'prepared' -and !$unchecked.checked -and (Read-Json (Join-Path $unchecked.generation 'update.json')).unchecked) 'An explicit unchecked update was not recorded.'

    # 9b. A second apply appends to the history (one entry is already recorded) and rolls back again.
    $second = Vaw @('update', '-Apply', '-Id', 'trio')
    $history = Get-Content -Raw -LiteralPath (Join-Path $vaw '.local/updates/trio.json') | ConvertFrom-Json
    Assert ($second.status -ceq 'applied' -and $history.entries -is [array] -and $history.entries.Count -eq 3 -and $history.entries[2].action -ceq 'apply') 'A second apply did not append to the update history.'
    $back = Vaw @('rollback', '-Id', 'trio')
    Assert ($back.status -ceq 'rolled_back' -and (Hash $activationPath) -ceq $originalActivation) 'The second rollback did not restore the selection.'
    if ($IsWindows) { Assert ((LinkTarget $link) -eq $alphaPackage) 'The second rollback did not restore the skill link.' }

    # 10. Relocation moves the folder and keeps VAW -> workspace and workspace -> VAW mirrored.
    $indexPath = Join-Path $vaw '.local/activations.json'
    $selector = Join-Path $vaw '.local/installation.json'
    Write-Json ([ordered]@{ schemaVersion = 1; activationPath = $activationPath }) $selector
    $locationsPath = Join-Path $folder '.local/vaw/locations.json'
    New-Item -ItemType Directory -Path (Split-Path -Parent $locationsPath) -Force | Out-Null
    $shared = Join-Path $fixture 'shared-store'
    Write-Json ([ordered]@{ schemaVersion = 1; locations = [ordered]@{ store = (Join-Path $folder '.local/vaw/store'); shared = $shared } }) $locationsPath
    $registration = Join-Path $folder '.local/vaw/store/workspaces/alpha-canonical/registration.json'
    New-Item -ItemType Directory -Path (Split-Path -Parent $registration) -Force | Out-Null
    Write-Json ([ordered]@{ recordType = 'registration'; payload = [ordered]@{ workspace = [ordered]@{ id = 'alpha-canonical'; root = (Join-Path $folder 'alpha') } } }) $registration
    $registrationHash = Hash $registration
    $record = Read-Json $activationPath; $record.baseline = [ordered]@{ LocationsPath = $locationsPath }; Write-Json $record $activationPath
    $identity = @('-c', 'user.email=t@example.invalid', '-c', 'user.name=t')
    FixtureGit (Join-Path $folder 'alpha') ($identity + @('add', 'PROJECT.md')); FixtureGit (Join-Path $folder 'alpha') ($identity + @('commit', '--quiet', '-m', 'fixture'))
    $outsideRepo = Join-Path $fixture 'outside-repo'
    New-Item -ItemType Directory -Path $outsideRepo | Out-Null
    FixtureGit $outsideRepo @('init', '--quiet'); Set-Content -LiteralPath (Join-Path $outsideRepo 'a.txt') 'a'
    FixtureGit $outsideRepo ($identity + @('add', 'a.txt')); FixtureGit $outsideRepo ($identity + @('commit', '--quiet', '-m', 'outside'))
    $externalWorktree = Join-Path $fixture 'external-wt'
    FixtureGit (Join-Path $folder 'alpha') @('worktree', 'add', '--quiet', '--detach', $externalWorktree)
    $innerWorktree = Join-Path $folder '.local/inner-wt'
    FixtureGit $outsideRepo @('worktree', 'add', '--quiet', '--detach', $innerWorktree)
    $nested = @(& pwsh -NoProfile -NonInteractive -File (Join-Path $vaw 'Activate.ps1') -Type Project -Root (Join-Path $folder 'beta') -ActivationId beta-project -RegisterOnly) -join "`n" | ConvertFrom-Json -AsHashtable
    Assert ($LASTEXITCODE -eq 0 -and $nested.activation.id -ceq 'beta-project') 'The nested project could not be registered.'
    New-Item -ItemType Directory -Path (Join-Path $fixture 'moved') | Out-Null
    $newFolder = Join-Path $fixture 'moved/TrioWorkspace'
    $newActivation = Join-Path $newFolder '.governance/.local/activation.json'
    $unchanged = { (Hash $indexPath) -ceq $indexBefore -and (Hash $activationPath) -ceq $recordBefore -and (Test-Path -LiteralPath $folder) -and !(Test-Path -LiteralPath $newFolder) }
    $indexBefore = Hash $indexPath; $recordBefore = Hash $activationPath

    $preview = Vaw @('relocate', '-Id', 'trio', '-To', $newFolder)
    Assert ($preview.status -ceq 'preview' -and $preview.requiresPauseAll -and $preview.vawToInstallation.index.Count -eq 2 -and
        $preview.vawToInstallation.selector.to -eq $newActivation -and $preview.installationToVaw.records.Count -eq 2 -and
        $preview.installationToVaw.locations.Count -eq 1) "The preview missed a mirrored reference: $($preview | ConvertTo-Json -Depth 6 -Compress)"
    $gitRows = @($preview.gitWorktrees)
    Assert (@($gitRows | Where-Object { $_.repository -eq (Join-Path $folder 'alpha') -and $externalWorktree -in $_.worktrees }).Count -eq 1 -and
        @($gitRows | Where-Object { $_.repository -eq $outsideRepo -and $innerWorktree -in $_.worktrees }).Count -eq 1) 'The preview missed a worktree connection.'
    Assert (@($preview.baselineRegistrations).Count -eq 1 -and $preview.baselineRegistrations[0].workspaceId -ceq 'alpha-canonical' -and
        @($preview.warnings | Where-Object { $_ -match 'register those workspaces again' }).Count -eq 1) 'The preview did not report the immutable baseline registration.'
    Assert (& $unchanged) 'The preview changed something.'
    $unpaused = Vaw @('relocate', '-Id', 'trio', '-To', $newFolder, '-Apply') 1
    Assert ($unpaused.message -match 'pause -All' -and (& $unchanged)) 'A relocation ran without a full pause.'

    Vaw @('pause', '-All', '-Id', 'trio') | Out-Null
    $indexBefore = Hash $indexPath
    $occupied = Vaw @('relocate', '-Id', 'trio', '-To', $outsideRepo, '-Apply') 11
    Assert ($occupied.status -ceq 'blocked' -and @($occupied.blockers | Where-Object { $_ -match 'already exists' }).Count -eq 1 -and (& $unchanged)) 'An occupied destination was not refused.'
    if ($IsWindows) {
        $handle = [IO.File]::Open((Join-Path $folder 'alpha/PROJECT.md'), 'Open', 'Read', 'None')
        try { $busy = Vaw @('relocate', '-Id', 'trio', '-To', $newFolder, '-Apply') 1 } finally { $handle.Dispose() }
        Assert ($busy.message -match 'in use' -and (& $unchanged)) "A folder in use was not refused cleanly: $($busy.message)"
    }
    $strayMember = Join-Path $folder 'stray-member'
    New-Item -ItemType Directory -Path $strayMember | Out-Null; FixtureGit $strayMember @('init', '--quiet')
    $failedMove = Vaw @('relocate', '-Id', 'trio', '-To', $newFolder, '-Apply') 1
    Assert ($failedMove.message -match 'restored' -and $failedMove.message -match 'do not bind' -and (& $unchanged)) "A failed relocation was not restored: $($failedMove.message)"
    Assert ((& git -C $externalWorktree rev-parse --is-inside-work-tree) -eq 'true' -and (& git -C $innerWorktree rev-parse --is-inside-work-tree) -eq 'true') 'A restored relocation left a broken worktree.'
    Remove-Item -LiteralPath $strayMember -Recurse -Force

    $moved = Vaw @('relocate', '-Id', 'trio', '-To', $newFolder, '-Apply')
    Assert ($moved.status -ceq 'relocated' -and (Test-Path -LiteralPath $newFolder) -and !(Test-Path -LiteralPath $folder)) 'The folder was not moved.'
    $index = Read-Json $indexPath
    Assert ($index.activations.trio.activationPath -eq $newActivation -and
        $index.activations['beta-project'].activationPath -eq (Join-Path $newFolder 'beta/.governance/.local/activation.json') -and
        (Read-Json $selector).activationPath -eq $newActivation) 'VAW still points to the old folder.'
    $record = Read-Json $newActivation
    $locations = Read-Json (Join-Path $newFolder '.local/vaw/locations.json')
    Assert ($record.workplacePath -eq $newFolder -and $record.infrastructureRoot -eq $vaw -and
        $record.baseline.LocationsPath -eq (Join-Path $newFolder '.local/vaw/locations.json') -and
        $locations.locations.store -eq (Join-Path $newFolder '.local/vaw/store') -and $locations.locations.shared -eq $shared) 'The workspace record or its locations were not rewritten, or a path outside it was.'
    $common = [IO.Path]::GetFullPath((& git -C $externalWorktree rev-parse --git-common-dir), $externalWorktree)
    $inner = Join-Path $newFolder '.local/inner-wt'
    $innerCommon = [IO.Path]::GetFullPath((& git -C $inner rev-parse --git-common-dir), $inner)
    Assert ($common -eq (Join-Path $newFolder 'alpha/.git') -and $innerCommon -eq (Join-Path $outsideRepo '.git')) 'A worktree connection was not repaired in both directions.'
    Assert ((Hash (Join-Path $newFolder '.local/vaw/store/workspaces/alpha-canonical/registration.json')) -ceq $registrationHash) 'An immutable baseline registration was rewritten.'
    $resolved = Vaw @('activation', 'resolve', 'trio')
    Assert ($resolved.root -eq $newFolder) 'The moved installation does not resolve.'
    Vaw @('resume', '-Id', 'trio') | Out-Null
    $movedLink = Join-Path $newFolder 'alpha/.agents/skills'
    if ($IsWindows) { Assert ((LinkTarget $movedLink) -eq $alphaPackage) 'Resume did not restore the skill link at the new location.' }
    $movedStatus = Vaw @('installation', 'status', '-InfrastructureRoot', $vaw, '-ActivationPath', $newActivation)
    Assert ($movedStatus.packages.inventory -ceq 'ok') 'The moved installation lost its package inventory.'

    Vaw @('pause', '-All', '-Id', 'trio') | Out-Null
    $undone = Vaw @('relocate', '-Undo', '-Id', 'trio')
    Assert ($undone.status -ceq 'relocation_undone' -and (Test-Path -LiteralPath $folder) -and !(Test-Path -LiteralPath $newFolder) -and
        (Read-Json $activationPath).workplacePath -eq $folder -and (Read-Json $indexPath).activations.trio.activationPath -eq $activationPath) 'Undo did not move the installation back.'
    $twice = Vaw @('relocate', '-Undo', '-Id', 'trio') 1
    Assert ($twice.message -match 'already undid') 'A second undo was not refused.'
    Vaw @('resume', '-Id', 'trio') | Out-Null
    if ($IsWindows) { Assert ((LinkTarget $link) -eq $alphaPackage) 'The skill link is wrong after undo and resume.' }

    Write-Output "PASS: $script:count installation command assertions"
}
finally {
    foreach ($k in $saved.Keys) { if ($null -eq $saved[$k]) { Remove-Item "Env:$k" -ErrorAction SilentlyContinue } else { Set-Item "Env:$k" $saved[$k] } }
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
