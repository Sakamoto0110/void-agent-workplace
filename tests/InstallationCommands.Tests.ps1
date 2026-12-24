$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# Exercise live read-only checks and verify the CLI stabilization hold before any mutation.
$source = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
. (Join-Path $PSScriptRoot 'fixtures/HeldOperations.ps1')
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
function Assert-Held([string[]]$Arguments, [string]$Action) {
    $response = Vaw $Arguments 1
    Assert ($response.status -ceq 'error' -and $response.message.StartsWith("VAW stabilization hold: '$Action' is suspended.")) `
        "Expected the $Action hold, got: $($response.message)"
}
function FixtureGit([string]$Root, [string[]]$Arguments) { & git -C $Root @Arguments 2>&1 | Out-Null; if ($LASTEXITCODE -ne 0) { throw "git $Arguments failed in $Root" } }
function LinkTarget([string]$Path) { [IO.Path]::GetFullPath([string]@((Get-Item -LiteralPath $Path -Force).Target)[0]) }

$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$fixture = Join-Path $temp ('VAW-installation-commands-' + [Guid]::NewGuid().ToString('N'))
if (-not $fixture.StartsWith($temp + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe fixture.' }
$saved = @{ LOCALAPPDATA = $env:LOCALAPPDATA; APPDATA = $env:APPDATA; VAW_SETUP_SETTINGS_DIR = $env:VAW_SETUP_SETTINGS_DIR }
try {
    $vaw = Join-Path $fixture 'vaw'
    $folder = Join-Path $fixture 'workspace'
    $governance = Join-Path $folder '.governance'
    New-Item -ItemType Directory -Path $vaw, $governance, (Join-Path $fixture 'local'), (Join-Path $fixture 'roaming') | Out-Null
    $env:LOCALAPPDATA = Join-Path $fixture 'local'; $env:APPDATA = Join-Path $fixture 'roaming'
    $env:VAW_SETUP_SETTINGS_DIR = Join-Path $fixture 'settings'
    foreach ($item in 'src', 'schemas', 'contracts', 'capabilities', 'examples', 'scripts', 'adapters', 'Activate.ps1', 'vaw.ps1', 'version.json') {
        Copy-Item -LiteralPath (Join-Path $source $item) -Destination $vaw -Recurse
    }
    Copy-Item -LiteralPath (Join-Path $source 'profiles/managed-project') -Destination (Join-Path $vaw 'profiles/managed-project') -Recurse
    Set-Content -LiteralPath (Join-Path $vaw '.gitignore') -Value '/.local/','/installations/','/registry/'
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

    $bindings = Join-Path $vaw 'registry/bindings/trio.json'
    $mirror = Join-Path $fixture 'machine/bindings.json'
    New-Item -ItemType Directory -Path (Split-Path -Parent $bindings), (Split-Path -Parent $mirror) | Out-Null
    $gen1 = Join-Path $vaw 'installations/deployments/gen1'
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
    $activationPath = Join-Path $governance 'state/activation.json'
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
    $registryRoot = Join-Path $vaw 'registry'
    $selectionRoot = Join-Path $vaw 'installations'
    $generationBefore = Get-HeldFixtureSnapshot $selectionRoot
    $registryBefore = Get-HeldFixtureSnapshot $registryRoot
    $mirrorBefore = Get-HeldFixtureSnapshot (Split-Path -Parent $mirror)

    # 1. update -Check is read-only and reports the change; the check code is stable.
    Set-Definition '2' $version
    $check = Vaw @('update', '-Check', '-Id', 'trio') 11
    Assert ($check.status -ceq 'blocked' -and $check.transitionHeld -and $check.blockers[0] -match 'suspended' -and
        @($check.changes | Where-Object { $_.item -ceq 'workplaceRevision' -and $_.to -ceq '2' }).Count -eq 1) 'The check must show both the revision change and the hold.'
    Assert ($check.checkId -cmatch '^[0-9a-f]{16}$' -and (Vaw @('update', '-Check', '-Id', 'trio') 11).checkId -ceq $check.checkId) 'The check code is not stable.'
    Assert ((Hash $activationPath) -ceq $originalActivation -and (Get-HeldFixtureSnapshot $selectionRoot) -ceq $generationBefore) 'update -Check wrote something.'

    # A checked, unchecked or stale request cannot bypass the preparation hold.
    Assert-Held @('update', '-Id', 'trio') 'prepare-update'
    $edited = Read-Json $definitionPath; $edited.displayName = 'Synthetic trio (edited)'; Write-Json $edited $definitionPath
    $changed = Vaw @('update', '-Check', '-Id', 'trio') 11
    Assert ($changed.checkId -cne $check.checkId) 'An edited definition did not invalidate the check.'
    Assert-Held @('update', '-Id', 'trio', '-CheckId', $check.checkId) 'prepare-update'
    Assert-Held @('update', '-Id', 'trio', '-CheckId', $changed.checkId) 'prepare-update'
    Assert-Held @('update', '-Id', 'trio', '-Unchecked') 'prepare-update'

    # Incompatible definitions are rejected at inspection time, before preparation.
    Set-Definition '2' '9.9.9.9'
    $blocked = Vaw @('update', '-Check', '-Id', 'trio') 11
    Assert ($blocked.status -ceq 'blocked' -and $blocked.blockers.Count -eq 1) 'A platform mismatch did not block.'
    $unchecked = Vaw @('update', '-Id', 'trio', '-Unchecked') 11
    Assert ($unchecked.status -ceq 'blocked' -and $unchecked.checkId -ceq $blocked.checkId) 'Unchecked update ignored the incompatible definition.'
    Set-Definition '2' $version

    # Explicit installation pauses do not replace the global hold. Check that an
    # attempt cannot alter packages, history, registry mirrors or native links.
    Assert-Held @('update', '-Apply', '-Id', 'trio') 'Invoke-VoidAgentUpdateApply'
    Assert-Held @('rollback', '-Id', 'trio') 'Invoke-VoidAgentRollback'
    Assert ((Get-HeldFixtureSnapshot $registryRoot) -ceq $registryBefore) 'A held command changed the registry.'
    Vaw @('pause', '-Id', 'trio') | Out-Null
    $paused = Get-HeldFixtureSnapshot $registryRoot
    $fresh = Vaw @('update', '-Check', '-Id', 'trio') 11
    Assert (@($fresh.warnings | Where-Object { $_ -match 'paused' }).Count -eq 1) 'The check did not warn about the pause.'
    Assert-Held @('update', '-Id', 'trio', '-CheckId', $fresh.checkId) 'prepare-update'
    Assert-Held @('update', '-Apply', '-Id', 'trio') 'Invoke-VoidAgentUpdateApply'
    Assert ((Get-HeldFixtureSnapshot $registryRoot) -ceq $paused) 'Update changed a paused registration.'
    Vaw @('resume', '-Id', 'trio') | Out-Null
    Assert ((Hash $activationPath) -ceq $originalActivation -and
        (Get-HeldFixtureSnapshot $selectionRoot) -ceq $generationBefore -and
        (Get-HeldFixtureSnapshot (Split-Path -Parent $mirror)) -ceq $mirrorBefore) 'A held transition changed the selected generation or its mirror.'
    if ($IsWindows) { Assert ((LinkTarget $link) -eq $alphaPackage) 'A held transition changed the skill link.' }
    $status = Vaw @('installation', 'status', '-InfrastructureRoot', $vaw, '-ActivationPath', $activationPath)
    Assert ($status.generation -ceq 'gen1' -and $status.packages.inventory -ceq 'ok') 'Status does not see the untouched generation.'

    # Exercise the read-only package guard shared by apply and rollback. Never
    # place the retired manifest in the selected generation or invoke its skills.
    $activationModule = Import-Module (Join-Path $vaw 'src/VoidAgent.Activation/VoidAgent.Activation.psm1') -PassThru
    $validate = { param($Selection) Assert-VoidAgentSelectablePackages $Selection }
    & $activationModule $validate (Read-Json $activationPath)
    $rejected = Join-Path $fixture 'rejected-manifest'
    [IO.Directory]::CreateDirectory($rejected) | Out-Null
    $manifest = Read-Json (Join-Path $packages[-1] 'void-package.json')
    $manifest.capabilities += @{ id = 'worktree-closure'; version = '1' }
    Write-Json $manifest (Join-Path $rejected 'void-package.json')
    $failure = $null
    try { & $activationModule $validate @{ packages = @($packages[0], $rejected) } }
    catch { $failure = $_.Exception.Message }
    Assert ($failure -match 'retired capability worktree-closure/1' -and (Hash $activationPath) -ceq $originalActivation) 'The package guard accepted a retired capability.'

    # Restore the enrolled definition before adding an independently registered member.
    Set-Definition '1' $version
    $indexPath = Join-Path $registryRoot 'activations.json'
    $selector = Join-Path $selectionRoot 'installation.json'
    Write-Json ([ordered]@{ schemaVersion = 1; activationPath = $activationPath }) $selector
    $locationsPath = Join-Path $folder '.governance/state/baseline/locations.json'
    New-Item -ItemType Directory -Path (Split-Path -Parent $locationsPath) -Force | Out-Null
    $shared = Join-Path $fixture 'shared-store'
    Write-Json ([ordered]@{ schemaVersion = 1; locations = [ordered]@{ store = (Join-Path $folder '.governance/state/baseline/store'); shared = $shared } }) $locationsPath
    $registration = Join-Path $folder '.governance/state/baseline/store/workspaces/alpha-canonical/registration.json'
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
    $nested = @(& pwsh -NoProfile -NonInteractive -File (Join-Path $vaw 'Activate.ps1') -Type Project -Root (Join-Path $folder 'beta') -ActivationId beta-project -ProfileId beta -ProfilesPath $profiles -RegisterOnly) -join "`n" | ConvertFrom-Json -AsHashtable
    Assert ($LASTEXITCODE -eq 0 -and $nested.activation.id -ceq 'beta-project') 'The nested project could not be registered.'
    New-Item -ItemType Directory -Path (Join-Path $fixture 'moved') | Out-Null
    $newFolder = Join-Path $fixture 'moved/TrioWorkspace'
    $newActivation = Join-Path $newFolder '.governance/state/activation.json'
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
    $nestedDestination = Join-Path $newFolder 'beta/.governance/state/activation.json'
    Assert (@($preview.vawToInstallation.index | Where-Object { $_.id -ceq 'beta-project' -and $_.to -eq $nestedDestination }).Count -eq 1) 'The preview lost the independently registered member.'
    $locationChanges = @($preview.installationToVaw.locations[0].changes)
    Assert ($locationChanges.Count -eq 1 -and $locationChanges[0].to -eq (Join-Path $newFolder '.governance/state/baseline/store')) 'The proposed locations include unrelated storage.'
    Assert-Held @('relocate', '-Id', 'trio', '-To', $newFolder, '-Apply') 'relocate'
    Assert (& $unchanged) 'A relocation without a full pause changed the fixture.'

    Vaw @('pause', '-All', '-Id', 'trio') | Out-Null
    $indexBefore = Hash $indexPath
    $pausedPreview = Vaw @('relocate', '-Id', 'trio', '-To', $newFolder)
    Assert ($pausedPreview.status -ceq 'preview' -and !$pausedPreview.requiresPauseAll) 'Relocation preview did not reflect the full pause.'
    if ($IsWindows) {
        Assert ($pausedPreview.vawToInstallation.pausedSkillLinks.Count -eq 1 -and
            (LinkTarget $link) -eq (Join-Path $selectionRoot 'paused-skills/trio/package')) 'Paused link missing from relocation plan.'
    }
    $occupied = Vaw @('relocate', '-Id', 'trio', '-To', $outsideRepo, '-Apply') 11
    Assert ($occupied.status -ceq 'blocked' -and @($occupied.blockers | Where-Object { $_ -match 'already exists' }).Count -eq 1 -and (& $unchanged)) 'An occupied destination was not refused.'
    $pausedSelection = Get-HeldFixtureSnapshot $selectionRoot
    Assert-Held @('relocate', '-Id', 'trio', '-To', $newFolder, '-Apply') 'relocate'
    Assert-Held @('relocate', '-Undo', '-Id', 'trio') 'Undo-VoidAgentRelocation'
    Assert ((& $unchanged) -and (Get-HeldFixtureSnapshot $selectionRoot) -ceq $pausedSelection -and
        (Hash $registration) -ceq $registrationHash) 'A held relocation changed a selection, journal or baseline.'
    $common = [IO.Path]::GetFullPath((& git -C $externalWorktree rev-parse --git-common-dir), $externalWorktree)
    $innerCommon = [IO.Path]::GetFullPath((& git -C $innerWorktree rev-parse --git-common-dir), $innerWorktree)
    Assert ($common -eq (Join-Path $folder 'alpha/.git') -and $innerCommon -eq (Join-Path $outsideRepo '.git')) 'A held relocation broke the worktrees.'
    Vaw @('resume', '-Id', 'trio') | Out-Null
    if ($IsWindows) { Assert ((LinkTarget $link) -eq $alphaPackage) 'Resume did not restore the original skill link.' }
    $resolved = Vaw @('activation', 'resolve', 'trio')
    Assert ($resolved.root -eq $folder -and (Read-Json $selector).activationPath -eq $activationPath) 'The original installation no longer resolves.'

    Write-Output "PASS: $script:count installation command assertions"
}
finally {
    foreach ($k in $saved.Keys) { if ($null -eq $saved[$k]) { Remove-Item "Env:$k" -ErrorAction SilentlyContinue } else { Set-Item "Env:$k" $saved[$k] } }
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
