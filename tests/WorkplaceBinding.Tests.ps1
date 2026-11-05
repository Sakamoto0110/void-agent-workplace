$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
Import-Module (Join-Path $root 'src/VoidAgent.Binding/VoidAgent.Binding.psm1') -Force
Import-Module (Join-Path $root 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1') -Force
Import-Module (Join-Path $root 'src/VoidAgent.Workplace/VoidAgent.Workplace.psm1') -Force

$script:assertions = 0
function Assert-True([bool]$Condition, [string]$Message) {
    $script:assertions++
    if (-not $Condition) { throw $Message }
}
function Assert-Rejected([scriptblock]$Action, [string]$Pattern) {
    $message = $null
    try { & $Action | Out-Null } catch { $message = $_.Exception.Message }
    Assert-True ($null -ne $message -and $message -like $Pattern) "Expected rejection '$Pattern'; got '$message'."
}
function Assert-Finding($Result, [string]$Code, [string]$ProfileId, [string]$Message) {
    Assert-True ($Result.status -ceq 'workplace_misaligned') "$Message Status was '$($Result.status)'."
    $found = @($Result.findings | Where-Object { $_.code -ceq $Code -and (-not $ProfileId -or $_.profileId -ceq $ProfileId) })
    Assert-True ($found.Count -ge 1) "$Message Findings: $(@($Result.findings | ForEach-Object { $_.code }) -join ', ')."
}
function Invoke-JsonCli([string]$Path, [string[]]$Arguments, [int]$ExitCode = 0) {
    $output = @(& pwsh -NoProfile -NonInteractive -File $Path @Arguments)
    Assert-True ($LASTEXITCODE -eq $ExitCode) "Unexpected CLI exit $LASTEXITCODE from '$Path': $($output -join ' ')"
    ($output -join "`n") | ConvertFrom-Json
}

$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$fixture = [IO.Path]::GetFullPath((Join-Path $temp ('VAW-workplace-tests-' + [Guid]::NewGuid().ToString('N'))))
if (-not $fixture.StartsWith($temp + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or
    -not [IO.Path]::GetFileName($fixture).StartsWith('VAW-workplace-tests-', [StringComparison]::Ordinal)) {
    throw 'Unsafe workplace fixture.'
}
New-Item -ItemType Directory -Path $fixture | Out-Null

$platformVersion = [string](Get-Content -Raw -LiteralPath (Join-Path $root 'version.json') | ConvertFrom-Json).version
$sampleProfile = Join-Path $PSScriptRoot 'fixtures/synthetic-profile/profiles/sample'
$profiles = Join-Path $fixture 'profiles'
$workplaces = Join-Path $fixture 'workplaces'
New-Item -ItemType Directory -Path $profiles, $workplaces | Out-Null

function Write-Json($Value, [string]$Path) {
    [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
}
function Read-Json([string]$Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json }

function New-MemberProfile([string]$Id, [string]$Revision = '1') {
    $profileRoot = Join-Path $profiles $Id
    Copy-Item -LiteralPath $sampleProfile -Destination $profileRoot -Recurse
    $profile = Read-Json (Join-Path $profileRoot 'profile.json')
    $profile.id = $Id
    $profile.displayName = "Synthetic $Id"
    $profile.acceptedRemoteIdentities = @("remote:example.test/acme/$Id")
    Write-Json $profile (Join-Path $profileRoot 'profile.json')
    foreach ($name in @('composition.json', 'adapter-registry.json')) {
        $document = Read-Json (Join-Path $profileRoot $name)
        $document.profileId = $Id
        Write-Json $document (Join-Path $profileRoot $name)
    }
    Set-ProfileRevision $Id $Revision
}
function Set-ProfileRevision([string]$Id, [string]$Revision) {
    $profileRoot = Join-Path $profiles $Id
    $profile = Read-Json (Join-Path $profileRoot 'profile.json')
    $profile.revision = $Revision
    Write-Json $profile (Join-Path $profileRoot 'profile.json')
    foreach ($name in @('composition.json', 'adapter-registry.json')) {
        $document = Read-Json (Join-Path $profileRoot $name)
        $document.profileRevision = $Revision
        Write-Json $document (Join-Path $profileRoot $name)
    }
}
function New-Workplace([string]$Id, [string[]]$ProfileIds, [string]$Revision = '1', [string]$Version = $platformVersion, [string]$ProfileRevision = '1') {
    $workplaceRoot = Join-Path $workplaces $Id
    if (-not (Test-Path -LiteralPath $workplaceRoot)) { New-Item -ItemType Directory -Path $workplaceRoot | Out-Null }
    Write-Json ([pscustomobject]@{
        schemaVersion = 1
        id = $Id
        revision = $Revision
        displayName = "Synthetic $Id"
        platformVersion = $Version
        profileRevision = $ProfileRevision
        members = @($ProfileIds | ForEach-Object { [pscustomobject]@{ profileId = $_; remoteName = 'origin' } })
    }) (Join-Path $workplaceRoot 'workplace.json')
}
function New-MemberRepository([string]$Folder, [string]$Name, [string]$ProfileId = $Name) {
    $path = Join-Path $Folder $Name
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    & git -C $path init --initial-branch=main | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Fixture init failed.' }
    & git -C $path remote add origin "git@example.test:acme/$ProfileId.git"
    if ($LASTEXITCODE -ne 0) { throw 'Fixture remote failed.' }
    [IO.File]::WriteAllText((Join-Path $path 'PROJECT.md'), "Fixture authority for $ProfileId")
    return $path
}
function Use-Registry([string]$Name) {
    $directory = Join-Path $fixture "registry-$Name"
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
    return Join-Path $directory 'bindings.json'
}

try {
    foreach ($id in @('alpha', 'beta', 'gamma', 'solo', 'outsider')) { New-MemberProfile $id }
    New-Workplace 'trio' @('alpha', 'beta', 'gamma')
    New-Workplace 'single' @('solo')

    $folder = Join-Path $fixture 'folder'
    foreach ($id in @('alpha', 'beta', 'gamma')) { New-MemberRepository $folder $id | Out-Null }
    New-Item -ItemType Directory -Path (Join-Path $folder 'notes') | Out-Null
    $singleFolder = Join-Path $fixture 'single-folder'
    New-MemberRepository $singleFolder 'solo' | Out-Null

    $bindings = Use-Registry 'main'
    $common = @{ BindingsPath = $bindings; ProfilesPath = $profiles; WorkplacesPath = $workplaces }
    $register = @{ WorkplacePath = $folder; WorkplaceId = 'trio'; WorkplaceRevision = '1' } + $common
    $resolve = @{ WorkplacePath = $folder } + $common
    $workplaceRegistry = Get-VoidAgentWorkplaceBindingsPath -BindingsPath $bindings

    # An unregistered folder reports what it found and never guesses.
    $unbound = Resolve-VoidAgentWorkplaceBinding @resolve
    Assert-True ($unbound.status -ceq 'workplace_binding_required' -and @($unbound.repositories).Count -eq 3) 'An unregistered folder must require a binding.'

    # Preview writes nothing.
    $preview = Register-VoidAgentWorkplaceBinding @register -WhatIf
    Assert-True ($preview.status -ceq 'would_register') 'Preview status is wrong.'
    Assert-True (-not (Test-Path -LiteralPath $bindings) -and -not (Test-Path -LiteralPath $workplaceRegistry)) 'Preview wrote a registry.'

    # Several members.
    $registered = Register-VoidAgentWorkplaceBinding @register
    Assert-True ($registered.status -ceq 'registered' -and @($registered.members).Count -eq 3) 'Multi-member registration failed.'
    Assert-True (@((Read-Json $bindings).bindings).Count -eq 3) 'Registration must create one project binding per member.'
    $registryText = [IO.File]::ReadAllText($workplaceRegistry)
    Assert-True ($registryText.IndexOf($fixture, [StringComparison]::OrdinalIgnoreCase) -lt 0 -and
        $registryText.IndexOf(($fixture -replace '\\', '\\'), [StringComparison]::OrdinalIgnoreCase) -lt 0) 'The registry must not store a folder path.'
    Assert-True ((Test-Json -Json $registryText -SchemaFile (Join-Path $root 'schemas/platform/workplace-bindings.schema.json'))) 'The registry must satisfy its schema.'

    $bound = Resolve-VoidAgentWorkplaceBinding @resolve
    Assert-True ($bound.status -ceq 'workplace_bound' -and $bound.workplaceId -ceq 'trio' -and $bound.platformVersion -ceq $platformVersion) 'A registered aligned workplace did not resolve.'
    Assert-True (@($bound.members).Count -eq 3 -and $bound.packages.checked -eq $false) 'Resolution hid members or claimed unchecked packages.'
    Assert-True (@($bound.capabilities).Count -gt 0) 'Resolution must report the shared capabilities.'
    Assert-True ((Register-VoidAgentWorkplaceBinding @register).status -ceq 'already_bound') 'Repeating registration must be idempotent.'

    # Each member still resolves as an ordinary project, and says it belongs to the workplace.
    $project = Resolve-VoidAgentBinding -RepositoryPath (Join-Path $folder 'alpha') -BindingsPath $bindings -ProfilesPath $profiles
    Assert-True ($project.status -ceq 'bound' -and @($project.workplaces).Count -eq 1 -and $project.workplaces[0].workplaceId -ceq 'trio') 'A member must disclose its workplace.'

    # One member, using the same code path.
    $singleBindings = Use-Registry 'single'
    $singleCommon = @{ BindingsPath = $singleBindings; ProfilesPath = $profiles; WorkplacesPath = $workplaces }
    $singleRegistered = Register-VoidAgentWorkplaceBinding -WorkplacePath $singleFolder -WorkplaceId single -WorkplaceRevision 1 @singleCommon
    Assert-True ($singleRegistered.status -ceq 'registered') 'Single-member registration failed.'
    $single = Resolve-VoidAgentWorkplaceBinding -WorkplacePath $singleFolder @singleCommon
    Assert-True ($single.status -ceq 'workplace_bound' -and @($single.members).Count -eq 1 -and $single.members[0].profileId -ceq 'solo') 'Single-member resolution failed.'
    $singleJson = $single | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    Assert-True ($singleJson.members -is [array]) 'A single member must still serialize as an array.'

    # The folder is located by what it contains, not by its path.
    $moved = Join-Path $fixture 'moved-folder'
    Move-Item -LiteralPath $singleFolder -Destination $moved
    Assert-True ((Resolve-VoidAgentWorkplaceBinding -WorkplacePath $moved @singleCommon).status -ceq 'workplace_bound') 'Moving the folder must preserve the binding.'
    Move-Item -LiteralPath $moved -Destination $singleFolder

    # Membership.
    $extra = New-MemberRepository $folder 'outsider'
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve) 'unexpected_repository' '' 'An undeclared repository must block.'
    $noRemote = Join-Path $folder 'no-remote'
    New-Item -ItemType Directory -Path $noRemote | Out-Null
    & git -C $noRemote init --initial-branch=main | Out-Null
    Remove-Item -LiteralPath $extra -Recurse -Force
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve) 'unexpected_repository' '' 'A repository without remotes must block.'
    Remove-Item -LiteralPath $noRemote -Recurse -Force

    $clone = New-MemberRepository $folder 'beta-copy' 'beta'
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve) 'member_duplicated' 'beta' 'Two clones of one member must block.'
    Remove-Item -LiteralPath $clone -Recurse -Force

    $gammaPath = Join-Path $folder 'gamma'
    $parked = Join-Path $fixture 'parked-gamma'
    Move-Item -LiteralPath $gammaPath -Destination $parked
    $partial = Resolve-VoidAgentWorkplaceBinding @resolve
    Assert-Finding $partial 'member_missing' 'gamma' 'A missing member must block rather than require a new binding.'
    Assert-True ($partial.workplaceId -ceq 'trio') 'A partial folder must still identify its workplace.'
    Move-Item -LiteralPath $parked -Destination $gammaPath

    # A malformed .git below an enclosing repository must not adopt that repository's identity.
    & git -C $fixture init --initial-branch=main | Out-Null
    $broken = Join-Path $folder 'broken'
    New-Item -ItemType Directory -Path (Join-Path $broken '.git') -Force | Out-Null
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve) 'repository_unreadable' '' 'A malformed .git must block.'
    Remove-Item -LiteralPath $broken -Recurse -Force
    Remove-Item -LiteralPath (Join-Path $fixture '.git') -Recurse -Force

    # The folder cannot itself be a repository.
    $repositoryFolder = Join-Path $fixture 'repository-folder'
    New-MemberRepository $fixture 'repository-folder' 'alpha' | Out-Null
    Assert-Rejected { Resolve-VoidAgentWorkplaceBinding -WorkplacePath $repositoryFolder @common } '*itself a Git repository*'
    Assert-Rejected { Resolve-VoidAgentWorkplaceBinding -WorkplacePath (Join-Path $fixture 'absent') @common } '*does not exist*'

    # Profile revision and composition.
    Set-ProfileRevision 'beta' '2'
    $drift = Resolve-VoidAgentWorkplaceBinding @resolve
    Assert-Finding $drift 'profile_revision_mismatch' 'beta' 'One drifted profile revision must block.'
    Assert-Finding $drift 'member_binding_invalid' 'beta' 'The drifted project binding must also be reported.'
    Set-ProfileRevision 'beta' '1'
    $compositionPath = Join-Path $profiles 'alpha/composition.json'
    $compositionText = [IO.File]::ReadAllText($compositionPath)
    $composition = $compositionText | ConvertFrom-Json
    $composition.profileRevision = 'stale'
    Write-Json $composition $compositionPath
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve) 'composition_mismatch' 'alpha' 'A stale composition must block.'

    # Capabilities.
    $composition = $compositionText | ConvertFrom-Json
    $composition.capabilities = @($composition.capabilities | Where-Object { $_.id -cne 'premises' })
    Write-Json $composition $compositionPath
    $capabilityDrift = Resolve-VoidAgentWorkplaceBinding @resolve
    Assert-Finding $capabilityDrift 'capabilities_mismatch' '' 'Different capability sets must block.'
    $capabilityMessage = @($capabilityDrift.findings | Where-Object code -ceq 'capabilities_mismatch')[0].message
    Assert-True ($capabilityMessage -like '*alpha:*' -and $capabilityMessage -like '*beta*') 'The finding must name who differs.'
    [IO.File]::WriteAllText($compositionPath, $compositionText)

    # Platform version.
    New-Workplace 'trio' @('alpha', 'beta', 'gamma') -Version '999.0.0.0'
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve) 'platform_version_mismatch' '' 'Another platform version must block.'
    New-Workplace 'trio' @('alpha', 'beta', 'gamma')

    # Project binding drift.
    $bindingsText = [IO.File]::ReadAllText($bindings)
    $projectRegistry = $bindingsText | ConvertFrom-Json
    $projectRegistry.bindings = @($projectRegistry.bindings | Where-Object { $_.profileId -cne 'gamma' })
    Write-Json $projectRegistry $bindings
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve) 'member_binding_invalid' 'gamma' 'A member without its project binding must block.'
    [IO.File]::WriteAllText($bindings, $bindingsText)

    # All findings are reported together.
    New-Workplace 'trio' @('alpha', 'beta', 'gamma') -Version '999.0.0.0'
    Set-ProfileRevision 'beta' '2'
    $many = Resolve-VoidAgentWorkplaceBinding @resolve
    Assert-True (@($many.findings | Where-Object { $_.code -in @('platform_version_mismatch', 'profile_revision_mismatch') }).Count -eq 2) 'Resolution must not stop at the first finding.'
    Set-ProfileRevision 'beta' '1'
    New-Workplace 'trio' @('alpha', 'beta', 'gamma')

    # A definition revision change requires an explicit update.
    New-Workplace 'trio' @('alpha', 'beta', 'gamma') -Revision '2'
    $stale = Resolve-VoidAgentWorkplaceBinding @resolve
    Assert-True ($stale.status -ceq 'workplace_revision_mismatch' -and $stale.expectedRevision -ceq '1' -and $stale.actualRevision -ceq '2') 'A changed definition must not be adopted silently.'
    Assert-Rejected { Register-VoidAgentWorkplaceBinding @register } '*revision is ''2''*'
    $update = @{} + $register
    $update.WorkplaceRevision = '2'
    Assert-Rejected { Register-VoidAgentWorkplaceBinding @update } '*Use -Force*'
    Assert-True ((Register-VoidAgentWorkplaceBinding @update -Force).status -ceq 'registered') 'An explicit update failed.'
    Assert-True ((Resolve-VoidAgentWorkplaceBinding @resolve).status -ceq 'workplace_bound') 'The explicit update did not restore the binding.'
    New-Workplace 'trio' @('alpha', 'beta', 'gamma')
    $register.WorkplaceRevision = '1'
    Assert-True ((Register-VoidAgentWorkplaceBinding @register -Force).status -ceq 'registered') 'Restoring the fixture revision failed.'

    # A definition with changed members but the same revision does not match its pin.
    $entryText = [IO.File]::ReadAllText($workplaceRegistry)
    $entryRegistry = $entryText | ConvertFrom-Json
    $entryRegistry.workplaceBindings[0].members = @($entryRegistry.workplaceBindings[0].members | Select-Object -First 2)
    Write-Json $entryRegistry $workplaceRegistry
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve) 'member_pin_mismatch' '' 'Pinned members must match the members found.'
    [IO.File]::WriteAllText($workplaceRegistry, $entryText)

    # Registering misaligned folders writes nothing.
    $freshBindings = Use-Registry 'fresh'
    $fresh = @{ BindingsPath = $freshBindings; ProfilesPath = $profiles; WorkplacesPath = $workplaces }
    $freshRegistry = Get-VoidAgentWorkplaceBindingsPath -BindingsPath $freshBindings
    $extra = New-MemberRepository $folder 'outsider'
    $misaligned = Register-VoidAgentWorkplaceBinding -WorkplacePath $folder -WorkplaceId trio -WorkplaceRevision 1 @fresh
    Assert-Finding $misaligned 'unexpected_repository' '' 'Registration must reject an undeclared repository.'
    Assert-True (-not (Test-Path -LiteralPath $freshBindings) -and -not (Test-Path -LiteralPath $freshRegistry)) 'A rejected registration wrote a registry.'
    Remove-Item -LiteralPath $extra -Recurse -Force
    Set-ProfileRevision 'gamma' '2'
    Assert-Finding (Register-VoidAgentWorkplaceBinding -WorkplacePath $folder -WorkplaceId trio -WorkplaceRevision 1 @fresh) 'profile_revision_mismatch' 'gamma' 'Registration must reject a drifted profile.'
    Assert-True (-not (Test-Path -LiteralPath $freshBindings)) 'A drifted registration wrote project bindings.'
    Set-ProfileRevision 'gamma' '1'
    Assert-Rejected { Register-VoidAgentWorkplaceBinding -WorkplacePath $folder -WorkplaceId absent -WorkplaceRevision 1 @fresh } '*was not found*'
    Assert-Rejected { Register-VoidAgentWorkplaceBinding -WorkplacePath $folder -WorkplaceId '..\trio' -WorkplaceRevision 1 @fresh } '*not valid*'

    # Existing project bindings are not silently replaced.
    $conflictBindings = Use-Registry 'conflict'
    $conflict = @{ BindingsPath = $conflictBindings; ProfilesPath = $profiles; WorkplacesPath = $workplaces }
    Set-ProfileRevision 'alpha' '9'
    Register-VoidAgentBinding -RepositoryPath (Join-Path $folder 'alpha') -RemoteName origin -ProfileId alpha -ProfileRevision 9 -BindingsPath $conflictBindings -ProfilesPath $profiles | Out-Null
    Set-ProfileRevision 'alpha' '1'
    Assert-Rejected { Register-VoidAgentWorkplaceBinding -WorkplacePath $folder -WorkplaceId trio -WorkplaceRevision 1 @conflict } '*bound to ''alpha'' revision ''9''*'
    Assert-True ((Register-VoidAgentWorkplaceBinding -WorkplacePath $folder -WorkplaceId trio -WorkplaceRevision 1 @conflict -Force).status -ceq 'registered') 'Force must replace an older project binding.'

    # A second workplace over the same repositories would be ambiguous.
    New-Workplace 'trio-again' @('alpha', 'beta', 'gamma')
    Assert-Rejected { Register-VoidAgentWorkplaceBinding -WorkplacePath $folder -WorkplaceId trio-again -WorkplaceRevision 1 @common -Force } '*same members*'
    $ambiguous = [IO.File]::ReadAllText($workplaceRegistry) | ConvertFrom-Json
    $copy = $ambiguous.workplaceBindings[0] | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $copy.workplaceId = 'trio-again'
    $ambiguous.workplaceBindings = @($ambiguous.workplaceBindings) + $copy
    $entryText = [IO.File]::ReadAllText($workplaceRegistry)
    Write-Json $ambiguous $workplaceRegistry
    Assert-True ((Resolve-VoidAgentWorkplaceBinding @resolve).status -ceq 'workplace_binding_ambiguous') 'Two matching workplaces must not be guessed between.'
    [IO.File]::WriteAllText($workplaceRegistry, $entryText)

    # Definition validation.
    foreach ($case in @(
        @{ Name = 'empty'; Members = @(); Pattern = '*contract validation failed*' }
        @{ Name = 'repeated'; Pattern = '*more than once*'; Members = @([pscustomobject]@{ profileId = 'alpha'; remoteName = 'origin' }, [pscustomobject]@{ profileId = 'alpha'; remoteName = 'mirror' }) }
    )) {
        New-Item -ItemType Directory -Path (Join-Path $workplaces $case.Name) | Out-Null
        Write-Json ([pscustomobject]@{
            schemaVersion = 1; id = $case.Name; revision = '1'; displayName = 'Invalid'
            platformVersion = $platformVersion; profileRevision = '1'; members = $case.Members
        }) (Join-Path $workplaces "$($case.Name)/workplace.json")
        Assert-Rejected { Register-VoidAgentWorkplaceBinding -WorkplacePath $folder -WorkplaceId $case.Name -WorkplaceRevision 1 @fresh } $case.Pattern
        Assert-True (-not (Test-Path -LiteralPath $freshBindings)) 'An invalid definition wrote a registry.'
    }

    # Compatibility scope.
    $routeProfilePath = Join-Path $profiles 'alpha/profile.json'
    $routeProfileText = [IO.File]::ReadAllText($routeProfilePath)
    $routeProfile = $routeProfileText | ConvertFrom-Json
    $routeProfile.routes += [pscustomobject]@{ id = 'optional'; match = @('optional/**'); authority = @('optional/REFERENCE.md') }
    Write-Json $routeProfile $routeProfilePath
    $full = Resolve-VoidAgentWorkplaceBinding @resolve
    Assert-Finding $full 'member_binding_invalid' 'alpha' 'All must include route authority.'
    Assert-True (@($full.findings)[0].message -like '*optional/REFERENCE.md*') 'The finding must name the missing path.'
    $scoped = Resolve-VoidAgentWorkplaceBinding @resolve -CompatibilityScope Common
    Assert-True ($scoped.status -ceq 'workplace_bound_scoped' -and $scoped.compatibilityScope -ceq 'common') 'Common must disclose its scope.'
    Assert-Finding (Register-VoidAgentWorkplaceBinding -WorkplacePath $folder -WorkplaceId trio -WorkplaceRevision 1 @fresh) 'member_incompatible' 'alpha' 'Default registration must include route authority.'
    Assert-True ((Register-VoidAgentWorkplaceBinding -WorkplacePath $folder -WorkplaceId trio -WorkplaceRevision 1 @fresh -CompatibilityScope Common).compatibilityScope -ceq 'common') 'Common registration must disclose its scope.'
    New-Workplace 'trio' @('alpha', 'beta', 'gamma') -Version '999.0.0.0'
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve -CompatibilityScope Common) 'platform_version_mismatch' '' 'Common must not relax alignment.'
    New-Workplace 'trio' @('alpha', 'beta', 'gamma')
    [IO.File]::WriteAllText($routeProfilePath, $routeProfileText)

    # Source command line.
    $resolver = Join-Path $root 'scripts/resolve-workplace-binding.ps1'
    $registrar = Join-Path $root 'scripts/register-workplace-binding.ps1'
    $cliCommon = @('-BindingsPath', $bindings, '-ProfilesPath', $profiles, '-WorkplacesPath', $workplaces)
    $cliBound = Invoke-JsonCli $resolver (@('-WorkplacePath', $folder) + $cliCommon)
    Assert-True ($cliBound.status -ceq 'workplace_bound' -and @($cliBound.members).Count -eq 3) 'Source resolver failed.'
    $cliSingleArgs = @('-WorkplacePath', $singleFolder, '-BindingsPath', $singleBindings, '-ProfilesPath', $profiles, '-WorkplacesPath', $workplaces)
    Assert-True ((Invoke-JsonCli $resolver $cliSingleArgs).members -is [array]) 'Source resolver must emit an array for one member.'
    $emptyFolder = Join-Path $fixture 'empty-folder'
    New-Item -ItemType Directory -Path $emptyFolder | Out-Null
    Assert-True ((Invoke-JsonCli $resolver (@('-WorkplacePath', $emptyFolder) + $cliCommon) 4).status -ceq 'workplace_binding_required') 'Exit 4 mismatch.'
    New-Workplace 'trio' @('alpha', 'beta', 'gamma') -Revision '2'
    Assert-True ((Invoke-JsonCli $resolver (@('-WorkplacePath', $folder) + $cliCommon) 6).status -ceq 'workplace_revision_mismatch') 'Exit 6 mismatch.'
    New-Workplace 'trio' @('alpha', 'beta', 'gamma') -Version '999.0.0.0'
    Assert-True ((Invoke-JsonCli $resolver (@('-WorkplacePath', $folder) + $cliCommon) 9).status -ceq 'workplace_misaligned') 'Exit 9 mismatch.'
    New-Workplace 'trio' @('alpha', 'beta', 'gamma')
    Assert-True ((Invoke-JsonCli $resolver (@('-WorkplacePath', $repositoryFolder) + $cliCommon) 1).status -ceq 'error') 'Exit 1 mismatch.'
    $cliRegistryArgs = @('-WorkplacePath', $folder, '-WorkplaceId', 'trio', '-WorkplaceRevision', '1') + $cliCommon
    Assert-True ((Invoke-JsonCli $registrar $cliRegistryArgs).status -ceq 'already_bound') 'Source registrar failed.'
    $extra = New-MemberRepository $folder 'outsider'
    Assert-True ((Invoke-JsonCli $registrar $cliRegistryArgs 9).status -ceq 'workplace_misaligned') 'Registrar exit 9 mismatch.'
    Remove-Item -LiteralPath $extra -Recurse -Force

    # Installed packages: each member gets its own package, and all of them must agree.
    $packageRoots = @{}
    foreach ($agent in @('codex', 'claude')) {
        foreach ($id in @('alpha', 'beta', 'gamma')) {
            $destination = Join-Path $fixture "packages/$agent/$id"
            Install-VoidAgentProfileAdapter -ProfilePath (Join-Path $profiles "$id/profile.json") -Adapter $agent `
                -DestinationRoot $destination -WorkplaceId trio -WorkplacesPath $workplaces | Out-Null
            $packageRoots["$agent/$id"] = $destination
        }
    }
    $manifest = Read-Json (Join-Path $packageRoots['codex/alpha'] 'void-package.json')
    Assert-True ($manifest.workplace.id -ceq 'trio' -and $manifest.workplace.revision -ceq '1') 'The package must record its workplace.'
    Assert-True (Test-Path -LiteralPath (Join-Path $packageRoots['codex/alpha'] 'project-binding/scripts/runtime/profiles/gamma/profile.json')) 'The package must bundle every member profile.'

    $codexPackages = @($packageRoots['codex/alpha'], $packageRoots['codex/beta'], $packageRoots['codex/gamma'])
    $withPackages = Resolve-VoidAgentWorkplaceBinding @resolve -PackageRoot $codexPackages
    Assert-True ($withPackages.status -ceq 'workplace_bound' -and $withPackages.packages.checked -and @($withPackages.packages.agents)[0] -ceq 'codex') 'Aligned packages did not pass.'
    $allPackages = @($packageRoots.Values)
    Assert-True ((Resolve-VoidAgentWorkplaceBinding @resolve -PackageRoot $allPackages).status -ceq 'workplace_bound') 'Packages for both agents did not pass.'
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve -PackageRoot @($codexPackages[0], $codexPackages[1])) 'package_missing' 'gamma' 'A partial package set must block.'
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve -PackageRoot ($codexPackages + $codexPackages[0])) 'package_duplicated' 'alpha' 'A duplicated package must block.'
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve -PackageRoot (Join-Path $fixture 'absent-package')) 'package_invalid' '' 'An absent package must block.'
    $registeredWithPackages = Register-VoidAgentWorkplaceBinding @register -PackageRoot @($codexPackages[0])
    Assert-Finding $registeredWithPackages 'package_missing' 'beta' 'Registration must apply package checks.'

    $outsiderPackage = Join-Path $fixture 'packages/outsider'
    Install-VoidAgentProfileAdapter -ProfilePath (Join-Path $profiles 'outsider/profile.json') -Adapter codex -DestinationRoot $outsiderPackage | Out-Null
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve -PackageRoot ($codexPackages + $outsiderPackage)) 'package_unexpected' 'outsider' 'A non-member package must block.'

    foreach ($case in @(
        @{ Field = 'profileRevision'; Value = 'stale'; Code = 'package_profile_revision_mismatch' }
        @{ Field = 'platformVersion'; Value = '999.0.0.0'; Code = 'package_platform_mismatch' }
    )) {
        $packagePath = Join-Path $codexPackages[1] 'void-package.json'
        $packageText = [IO.File]::ReadAllText($packagePath)
        $package = $packageText | ConvertFrom-Json
        $package.($case.Field) = $case.Value
        Write-Json $package $packagePath
        Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve -PackageRoot $codexPackages) $case.Code 'beta' "Package $($case.Field) drift must block."
        [IO.File]::WriteAllText($packagePath, $packageText)
    }
    $packagePath = Join-Path $codexPackages[2] 'void-package.json'
    $packageText = [IO.File]::ReadAllText($packagePath)
    $package = $packageText | ConvertFrom-Json
    $package.capabilities = @($package.capabilities | Select-Object -First 1)
    Write-Json $package $packagePath
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve -PackageRoot $codexPackages) 'package_capabilities_mismatch' 'gamma' 'Package capability drift must block.'
    $package = $packageText | ConvertFrom-Json
    $package.workplace.revision = 'stale'
    Write-Json $package $packagePath
    Assert-Finding (Resolve-VoidAgentWorkplaceBinding @resolve -PackageRoot $codexPackages) 'package_workplace_mismatch' 'gamma' 'Package workplace drift must block.'
    [IO.File]::WriteAllText($packagePath, $packageText)

    # Installation refuses what resolution would block.
    Assert-Rejected { Install-VoidAgentProfileAdapter -ProfilePath (Join-Path $profiles 'outsider/profile.json') -Adapter codex -DestinationRoot (Join-Path $fixture 'refused') -WorkplaceId trio -WorkplacesPath $workplaces } '*not a member*'
    Set-ProfileRevision 'beta' '2'
    Assert-Rejected { Install-VoidAgentProfileAdapter -ProfilePath (Join-Path $profiles 'alpha/profile.json') -Adapter codex -DestinationRoot (Join-Path $fixture 'refused') -WorkplaceId trio -WorkplacesPath $workplaces } '*misaligned*'
    Set-ProfileRevision 'beta' '1'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture 'refused'))) 'A refused installation created its destination.'

    # Installed commands use the bundled definitions.
    foreach ($agent in @('codex', 'claude')) {
        $scripts = Join-Path $packageRoots["$agent/alpha"] 'project-binding/scripts'
        $installedArgs = @('-WorkplacePath', $folder, '-BindingsPath', $bindings)
        $installed = Invoke-JsonCli (Join-Path $scripts 'resolve-workplace-binding.ps1') $installedArgs
        Assert-True ($installed.status -ceq 'workplace_bound' -and @($installed.members).Count -eq 3) 'The installed resolver failed.'
        $installedRegistry = Join-Path $fixture "$agent-installed/bindings.json"
        $installedRegistered = Invoke-JsonCli (Join-Path $scripts 'register-workplace-binding.ps1') @('-WorkplacePath', $folder, '-WorkplaceId', 'trio', '-WorkplaceRevision', '1', '-BindingsPath', $installedRegistry)
        Assert-True ($installedRegistered.status -ceq 'registered') 'The installed registrar failed.'
        $rejected = Invoke-JsonCli (Join-Path $scripts 'resolve-workplace-binding.ps1') ($installedArgs + @('-ProfilesPath', $profiles)) 1
        Assert-True ($rejected.message -like '*source-only*') 'The installed resolver accepted a profile override.'
        $extra = New-MemberRepository $folder 'outsider'
        Assert-True ((Invoke-JsonCli (Join-Path $scripts 'resolve-workplace-binding.ps1') $installedArgs 9).status -ceq 'workplace_misaligned') 'The installed resolver accepted an undeclared repository.'
        Remove-Item -LiteralPath $extra -Recurse -Force
        $verification = Invoke-JsonCli (Join-Path $scripts 'verify-platform.ps1') @()
        Assert-True ($verification.Valid -eq $true) 'A package with a bundled workplace failed its platform verification.'
    }

    # A package installed without a workplace says so instead of guessing.
    $plainScripts = Join-Path $outsiderPackage 'project-binding/scripts'
    $plain = Invoke-JsonCli (Join-Path $plainScripts 'resolve-workplace-binding.ps1') @('-WorkplacePath', $folder, '-BindingsPath', $bindings) 1
    Assert-True ($plain.message -like '*was not found*') 'A package without the workplace must fail explicitly.'
    $plainRegistered = Invoke-JsonCli (Join-Path $plainScripts 'register-workplace-binding.ps1') @('-WorkplacePath', $folder, '-BindingsPath', (Join-Path $fixture 'plain/bindings.json')) 1
    Assert-True ($plainRegistered.message -like '*pins no workplace*') 'A package without a workplace must refuse to register.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture 'plain'))) 'A refused registration wrote a registry.'

    # An agent performs the binding from an installed package, with only the folder.
    foreach ($agent in @('codex', 'claude')) {
        $scripts = Join-Path $packageRoots["$agent/beta"] 'project-binding/scripts'
        $agentResolver = Join-Path $scripts 'resolve-workplace-binding.ps1'
        $agentRegistrar = Join-Path $scripts 'register-workplace-binding.ps1'
        $agentRegistry = Join-Path $fixture "agent-$agent/bindings.json"
        $agentArgs = @('-WorkplacePath', $folder, '-BindingsPath', $agentRegistry)

        Assert-True ((Invoke-JsonCli $agentResolver $agentArgs 4).status -ceq 'workplace_binding_required') 'The agent flow must start without a binding.'
        $agentRegistered = Invoke-JsonCli $agentRegistrar $agentArgs
        Assert-True ($agentRegistered.status -ceq 'registered' -and $agentRegistered.workplaceId -ceq 'trio' -and $agentRegistered.workplaceRevision -ceq '1') 'The package pin must supply the workplace.'
        $agentBound = Invoke-JsonCli $agentResolver $agentArgs
        Assert-True ($agentBound.status -ceq 'workplace_bound' -and @($agentBound.members).Count -eq 3) 'Resolving after the agent registered must succeed.'
        Assert-True ((Invoke-JsonCli $agentRegistrar $agentArgs).status -ceq 'already_bound') 'Repeating the agent registration must be safe.'

        # The pin cannot be overridden.
        $otherRegistry = Join-Path $fixture "agent-$agent-other/bindings.json"
        $overrideArgs = @('-WorkplacePath', $folder, '-BindingsPath', $otherRegistry)
        Assert-True ((Invoke-JsonCli $agentRegistrar ($overrideArgs + @('-WorkplaceId', 'single')) 1).message -like '*pins workplace ''trio''*') 'The package must reject another workplace.'
        Assert-True ((Invoke-JsonCli $agentRegistrar ($overrideArgs + @('-WorkplaceRevision', '2')) 1).message -like '*pins workplace ''trio''*') 'The package must reject another revision.'
        Assert-True (-not (Test-Path -LiteralPath (Split-Path -Parent $otherRegistry))) 'A rejected override wrote a registry.'

        # Starting without a binding, a misaligned folder is refused and leaves nothing behind.
        $refusedRegistry = Join-Path $fixture "agent-$agent-refused/bindings.json"
        $refusedArgs = @('-WorkplacePath', $folder, '-BindingsPath', $refusedRegistry)
        $extra = New-MemberRepository $folder 'outsider'
        $refused = Invoke-JsonCli $agentRegistrar $refusedArgs 9
        Assert-Finding $refused 'unexpected_repository' '' 'The agent registration must refuse a misaligned folder.'
        Assert-True (-not (Test-Path -LiteralPath (Split-Path -Parent $refusedRegistry))) 'A refused agent registration wrote a registry.'
        Remove-Item -LiteralPath $extra -Recurse -Force

        $otherFolder = Join-Path $fixture "agent-$agent-unrelated"
        New-MemberRepository $otherFolder 'outsider' | Out-Null
        Assert-Finding (Invoke-JsonCli $agentRegistrar @('-WorkplacePath', $otherFolder, '-BindingsPath', $refusedRegistry) 9) 'member_missing' 'alpha' 'The agent registration must refuse an unrelated folder.'
        Assert-True (-not (Test-Path -LiteralPath (Split-Path -Parent $refusedRegistry))) 'An unrelated folder wrote a registry.'

        # A conflict that would need -Force stops, without changing what exists.
        $conflictRegistry = Join-Path $fixture "agent-$agent-conflict/bindings.json"
        Set-ProfileRevision 'alpha' '9'
        Register-VoidAgentBinding -RepositoryPath (Join-Path $folder 'alpha') -RemoteName origin -ProfileId alpha -ProfileRevision 9 -BindingsPath $conflictRegistry -ProfilesPath $profiles | Out-Null
        Set-ProfileRevision 'alpha' '1'
        $conflictHash = (Get-FileHash -LiteralPath $conflictRegistry).Hash
        Assert-True ((Invoke-JsonCli $agentRegistrar @('-WorkplacePath', $folder, '-BindingsPath', $conflictRegistry) 1).message -like '*Use -Force*') 'The agent registration must stop at a conflict.'
        Assert-True ((Get-FileHash -LiteralPath $conflictRegistry).Hash -ceq $conflictHash) 'A stopped registration changed a project binding.'
    }

    # A source checkout has no pin, so it never guesses.
    Assert-True ((Invoke-JsonCli $registrar @('-WorkplacePath', $folder, '-BindingsPath', $bindings) 1).message -like '*specify -WorkplaceId*') 'A source registration must require an explicit workplace.'

    # Both skills tell the agent to register, and what stays with the owner.
    foreach ($agent in @('codex', 'claude')) {
        $skill = [IO.File]::ReadAllText((Join-Path $root "adapters/$agent/skills/project-binding/SKILL.md")) -replace '\s+', ' '
        foreach ($expected in @(
            'On `workplace_binding_required`, register the folder yourself',
            "'scripts/register-workplace-binding.ps1') -WorkplacePath <folder>`` without ``-Force``",
            'Running the registration script is allowed',
            'workplace_misaligned`, `workplace_binding_ambiguous`, `workplace_revision_mismatch`'
        )) {
            Assert-True ($skill.Contains($expected)) "The $agent skill omits: $expected"
        }
    }

    # Resolution and packaging leave the member repositories untouched.
    foreach ($id in @('alpha', 'beta', 'gamma')) {
        $status = @(& git -C (Join-Path $folder $id) status --porcelain=v1 --untracked-files=all) -join ','
        Assert-True ($status -ceq '?? PROJECT.md') "Member '$id' was modified: $status."
    }

    # The generic platform carries no project name.
    $source = [IO.File]::ReadAllText((Join-Path $root 'src/VoidAgent.Workplace/VoidAgent.Workplace.psm1'))
    foreach ($name in @('Pixie', 'NekoLib')) {
        Assert-True ($source.IndexOf($name, [StringComparison]::OrdinalIgnoreCase) -lt 0) "The workplace module names '$name'."
    }

    # A stale pin blocks a whole workplace only when someone resolves it, so a bump must fail here first.
    foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $root 'workplaces') -Filter workplace.json -Recurse -File)) {
        $definition = Get-Content -Raw -LiteralPath $file.FullName | ConvertFrom-Json
        Assert-True ([string]$definition.id -ceq $file.Directory.Name) "Workplace '$($file.FullName)' must live in a folder named after its ID."
        Assert-True ([string]$definition.platformVersion -ceq $platformVersion) "Workplace '$($definition.id)' pins '$($definition.platformVersion)', but the platform is '$platformVersion'."
        foreach ($member in @($definition.members)) {
            $memberProfile = Get-Content -Raw -LiteralPath (Join-Path $root "profiles/$($member.profileId)/profile.json") | ConvertFrom-Json
            Assert-True ([string]$memberProfile.revision -ceq [string]$definition.profileRevision) "Workplace '$($definition.id)' pins revision '$($definition.profileRevision)', but '$($member.profileId)' is at '$($memberProfile.revision)'."
        }
    }

    Write-Output "PASS: $script:assertions workplace binding assertions"
}
finally {
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
