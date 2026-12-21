$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$source = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$fixture = Join-Path $temp ('vaw-local-' + [Guid]::NewGuid().ToString('N'))
$vaw = Join-Path $fixture 'infrastructure'
$workspace = Join-Path $fixture 'Workspace A'
$project = Join-Path $fixture 'Standalone A [test]'
$relocated = Join-Path $fixture 'Standalone B'
$governance = Join-Path $workspace '.governance'
$count = 0

function Assert([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
    $script:count++
}
function Invoke-FixtureGit([string]$Path, [string[]]$Arguments, [int]$ExpectedExit = 0) {
    $PSNativeCommandUseErrorActionPreference = $false
    $result = & git --no-optional-locks -C $Path @Arguments
    if ($LASTEXITCODE -ne $ExpectedExit) { throw "Git $($Arguments -join ' ') in '$Path' returned $LASTEXITCODE." }
    $result
}
function Invoke-FixtureActivation([string]$Script, [string[]]$Arguments, [int]$ExpectedExit = 0) {
    $output = @(& pwsh -NoProfile -NonInteractive -File $Script @Arguments)
    Assert ($LASTEXITCODE -eq $ExpectedExit) "Unexpected exit from '$Script': $($output -join ' ')"
    ($output | Where-Object { $_ -notlike 'What if:*' }) -join [Environment]::NewLine | ConvertFrom-Json -AsHashtable
}
function Assert-Excluded([string]$Repository,[string]$RelativePath) {
    Invoke-FixtureGit $Repository @('check-ignore','-q','--',$RelativePath) | Out-Null
    Assert (@(Invoke-FixtureGit $Repository @('--literal-pathspecs','ls-files','--',$RelativePath)).Count -eq 0) "Tracked local data: '$RelativePath'."
}
function Invoke-ReviewedRemoval($Review, [string]$Phrase, [string]$Path) {
    # Only the reviewed Setup contract can remove a fixture. CLI apply remains held.
    Assert ($Review.status -ceq 'preview' -and $Review.previewToken -cmatch '^[A-F0-9]{64}$' -and
        $Review.root.StartsWith($fixture + [IO.Path]::DirectorySeparatorChar)) 'Invalid fixture removal review.'
    $reviewed = @(if ($Review['members']) { $Review.members | ForEach-Object id })
    Invoke-VoidAgentActivationLifecycle -InfrastructureRoot $vaw -Id $Review.id -Action $Review.action `
        -ExpectedPreview $Review.previewToken -ConfirmedRemoval -PurgePhrase $Phrase -PurgePath $Path -ReviewedMemberIds $reviewed
}

$settings = $env:VAW_SETUP_SETTINGS_DIR
try {
$env:VAW_SETUP_SETTINGS_DIR = Join-Path $fixture 'settings'
foreach ($directory in $vaw,$project,$governance,(Join-Path $vaw 'scripts')) {
    [IO.Directory]::CreateDirectory($directory) | Out-Null
}
Copy-Item -LiteralPath @((Join-Path $source 'Activate.ps1'),(Join-Path $source 'vaw.ps1')) -Destination $vaw
Copy-Item -LiteralPath (Join-Path $source 'src') -Destination (Join-Path $vaw 'src') -Recurse
Copy-Item -LiteralPath (Join-Path $source 'profiles/managed-project') -Destination (Join-Path $vaw 'profiles/managed-project') -Recurse
foreach ($item in 'schemas','version.json','capabilities','contracts','adapters') {
    Copy-Item -LiteralPath (Join-Path $source $item) -Destination $vaw -Recurse
}
Copy-Item -LiteralPath @((Join-Path $source 'scripts/activation.ps1'),(Join-Path $source 'scripts/lifecycle.ps1')) -Destination (Join-Path $vaw 'scripts')
$entry = Join-Path $vaw 'Activate.ps1'
$command = Join-Path $vaw 'vaw.ps1'
$indexPath = Join-Path $vaw 'registry/activations.json'
$recordPath = Join-Path $project '.governance/state/activation.json'

foreach ($repository in $vaw,$project,$governance) { Invoke-FixtureGit $repository @('init','--quiet') }
$opts = @('-Type','Project','-Root',$project,'-ActivationId','example-project','-RegisterOnly')
Invoke-FixtureActivation $entry ($opts + '-ResolveOnly') | Out-Null
Invoke-FixtureActivation $entry ($opts + '-WhatIf') | Out-Null
Assert (!(Test-Path -LiteralPath $indexPath) -and !(Test-Path -LiteralPath $recordPath)) 'Preview wrote an activation record.'
$created = Invoke-FixtureActivation $entry $opts
Assert ($created.activation.activationPath -eq $recordPath -and $created.activation.indexPath -eq $indexPath) 'Activation did not record both locations.'
Assert ($created.resolution.id -eq 'example-project' -and $created.resolution.root -eq $project) 'Explicit activation did not automatically resolve its target.'
Assert-Excluded $vaw 'registry/activations.json'
Assert-Excluded $project '.governance/state/activation.json'
Assert-Excluded $project '.governance/profile.json'
$exclude = Get-Content -LiteralPath (Join-Path $project '.git/info/exclude') -Raw
Assert ($exclude -match '(?m)^/\.governance/state/\r?$' -and !$exclude.Contains($fixture)) 'Privacy rule stored an absolute machine path.'

# Resolve the same Git membership, profile IDs and inventory that removal will review.
. (Join-Path $source 'tests/fixtures/Workplace.ps1')
$profiles = Join-Path $governance 'profiles'
$workplaces = Join-Path $governance 'workplaces'
$sampleProfile = Join-Path $source 'tests/fixtures/synthetic-profile/profiles/sample'
$platformVersion = (Read-Json (Join-Path $vaw 'version.json')).version
$members = @('owned','shared')
New-Item -ItemType Directory -Path $profiles,$workplaces | Out-Null
foreach ($id in $members) {
    New-MemberProfile $id '5'
    New-MemberRepository $workspace $id | Out-Null
}
New-Workplace 'fixture-workplace' $members '3' $platformVersion '5'
$workspaceRecord = Join-Path $governance 'state/activation.json'
[IO.Directory]::CreateDirectory((Split-Path -Parent $workspaceRecord)) | Out-Null
$primary = Join-Path $vaw 'registry/test-primary/bindings.json'
$mirror = Join-Path $fixture 'machine-mirror/bindings.json'
$primaryRow = @{remoteName='origin';remoteIdentity='remote:example.test/acme/owned';profileId='owned';profileRevision='5'}
$sharedRow = @{remoteName='origin';remoteIdentity='remote:example.test/acme/shared';profileId='shared';profileRevision='5'}
$otherRow = @{remoteName='origin';remoteIdentity='remote:example.test/acme/other';profileId='other';profileRevision='1'}
$ownedPin = @{remoteName='origin';remoteIdentity=$primaryRow.remoteIdentity}
$sharedPin = @{remoteName='origin';remoteIdentity=$sharedRow.remoteIdentity}
foreach ($registry in $primary,$mirror) {
    $directory = Split-Path -Parent $registry
    [IO.Directory]::CreateDirectory($directory) | Out-Null
    @{schemaVersion=1; bindings=@($primaryRow,$sharedRow,$otherRow)} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $registry
    @{schemaVersion=1; workplaceBindings=@(
        @{workplaceId='fixture-workplace';workplaceRevision='3';members=@($ownedPin,$sharedPin)},
        @{workplaceId='other-workplace';workplaceRevision='1';members=@($sharedPin)}
    )} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $directory 'workplace-bindings.json')
}
$generation = Join-Path $vaw 'installations/deployments/selected-generation'
$packages = @(foreach ($id in $members) {
    $package = Join-Path $generation "packages/codex/$id"
    $binderPath = Join-Path $package 'project-binding'
    [IO.Directory]::CreateDirectory($binderPath) | Out-Null
    Write-Json @{schemaVersion=1; agentId='codex'; profileId=$id; profileRevision='5'; skills=@('project-binding')
        platformVersion=$platformVersion; capabilities=@(@{id='project-binding';version='2'})
        workplace=@{id='fixture-workplace';revision='3'}} (Join-Path $package 'void-package.json')
    Write-Json @{commandRoot=$binderPath;sourceRoot=$vaw;profileId=$id;profileRevision='5';bindingsPath=$primary} (Join-Path $binderPath 'runtime.json')
    $package
})
$inventory = Join-Path $generation 'package-inventory.json'
@{roots=$packages; files=@{}} | ConvertTo-Json | Set-Content -LiteralPath $inventory
$evidence = Join-Path $generation 'evidence.json'
$unrelatedGeneration = Join-Path $vaw 'installations/deployments/unrelated-generation'
[IO.Directory]::CreateDirectory($unrelatedGeneration) | Out-Null
Set-Content -LiteralPath $evidence 'Owned evidence stays after delete'
@{infrastructureRoot=$vaw; workplacePath=$workspace; workplaceId='fixture-workplace'; workplaceRevision='3'; profileRevision='5';
    platformVersion=$platformVersion;
    packages=$packages; bindingsPath=$primary; registryMirrors=@($primary,$mirror); packageInventoryPath=$inventory;
    packageInventorySha256=(Get-FileHash -LiteralPath $inventory).Hash.ToLowerInvariant()} |
    ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $workspaceRecord
$oldHash = (Get-FileHash $workspaceRecord).Hash
$workspaceOpts = @('-Type','Workspace','-Root',$workspace,'-ActivationId','example-workspace')
Invoke-FixtureActivation $entry $workspaceOpts | Out-Null
Assert ((Get-FileHash $workspaceRecord).Hash -ceq $oldHash) 'Registering a workspace rewrote its qualified selector.'
Assert-Excluded $governance 'state/activation.json'
$listed = Invoke-FixtureActivation $command @('activation','list')
Assert ($listed.activations.Count -eq 2) 'The index did not retain both activations.'
Push-Location -LiteralPath $fixture
try {
    $resolved = Invoke-FixtureActivation $command @('activation','resolve','example-project')
    Assert ($resolved.root -eq $project -and $resolved.infrastructureRoot -eq $vaw -and !$resolved.installedSelection) 'Project lookup depended on the working directory.'
    $resolved = Invoke-FixtureActivation $command @('activation','resolve','example-workspace')
    Assert ($resolved.root -eq $workspace -and $resolved.installedSelection) 'Workspace lookup did not reuse the qualified record.'
} finally { Pop-Location }

$binder = Join-Path $fixture 'package/project-binding'
$bundledScripts = Join-Path $binder 'scripts'
$bundledRuntime = Join-Path $bundledScripts 'runtime'
[IO.Directory]::CreateDirectory($bundledRuntime) | Out-Null
Copy-Item -LiteralPath $command -Destination (Join-Path $binder 'vaw.ps1')
Copy-Item -LiteralPath (Join-Path $source 'scripts/activation.ps1') -Destination $bundledScripts
Copy-Item -LiteralPath (Join-Path $source 'src') -Destination (Join-Path $bundledRuntime 'src') -Recurse
@{sourceRoot=$vaw} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $binder 'runtime.json')
$fromPackage = Invoke-FixtureActivation (Join-Path $binder 'vaw.ps1') @('activation','resolve','EXAMPLE-PROJECT')
Assert ($fromPackage.root -eq $project -and $fromPackage.infrastructureRoot -eq $vaw) 'The installed route did not follow its local VAW root.'

$initialHash = (Get-FileHash $indexPath).Hash
$again = Invoke-FixtureActivation $entry @('-Type','Project','-Root',$project,'-RegisterOnly')
Assert ($again.resolution.id -ceq 'example-project' -and (Get-FileHash $indexPath).Hash -ceq $initialHash) 'Implicit activation did not preserve the existing explicit ID.'
$duplicate = Invoke-FixtureActivation $entry @('-Type','Project','-Root',$project,'-ActivationId','unrelated-alias','-RegisterOnly') 1
Assert ($duplicate.message -match 'already registered') 'A project acquired an accidental alias.'

$paths = @($project,$relocated) | ForEach-Object { [IO.Path]::GetFullPath($_) }
Assert (@($paths | Where-Object { [IO.Path]::GetDirectoryName($_) -ne $fixture }).Count -eq 0) 'Unsafe relocation fixture paths.'
Move-Item -LiteralPath $paths[0] -Destination $paths[1]
$stale = Invoke-FixtureActivation $command @('activation','resolve','example-project') 4
Assert ($stale.status -ceq 'activation_missing') 'A moved project was resolved through a stale path.'
Invoke-FixtureActivation $entry @('-Type','Project','-Root',$relocated,'-Relocate','-RegisterOnly') | Out-Null
$resolved = Invoke-FixtureActivation $command @('activation','resolve','example-project')
Assert ($resolved.root -eq $relocated) 'Explicit relocation did not update both directions.'
Invoke-FixtureGit $relocated @('add','-f','--','.governance/state/activation.json')
$tracked = Invoke-FixtureActivation $entry @('-Type','Project','-Root',$relocated,'-ActivationId','example-project','-RegisterOnly') 1
Assert ($tracked.message -match 'is tracked') 'A force-added activation file was accepted.'
Invoke-FixtureGit $relocated @('rm','--cached','-f','--','.governance/state/activation.json') | Out-Null
Assert-Excluded $relocated '.governance/state/activation.json'

$unboundWorkspace = Join-Path $fixture 'Workspace B'
$unboundGovernance = Join-Path $unboundWorkspace '.governance'
[IO.Directory]::CreateDirectory($unboundWorkspace) | Out-Null
$implicit = Invoke-FixtureActivation $entry @('-Type','Workspace','-Root',$unboundWorkspace)
Assert ($implicit.activation.id -ceq 'workspace-b' -and $implicit.resolution.status -ceq 'resolved') 'Workspace did not resolve the implicit ID.'
Invoke-FixtureGit $unboundGovernance @('init','--quiet')
Assert-Excluded $unboundGovernance 'state/activation.json'
$namesake = Join-Path $fixture 'Other/Workspace B'
[IO.Directory]::CreateDirectory($namesake) | Out-Null
$collision = Invoke-FixtureActivation $entry @('-Type','Workspace','-Root',$namesake) 1
Assert ($collision.message -match 'workspace-b.*already registered' -and !(Test-Path -LiteralPath (Join-Path $namesake '.governance/state/activation.json'))) 'A same-name workspace took over the implicit ID.'
$override = Invoke-FixtureActivation $entry @('-Type','Workspace','-Root',$namesake,'-ActivationId','alternate-workspace')
Assert ($override.resolution.id -ceq 'alternate-workspace') 'An explicit ID did not disambiguate the workspace.'
Assert (!(Test-Path -LiteralPath (Join-Path $vaw 'installations/installation.json'))) 'Registering a locator changed the active-installation selector.'

$paused = Invoke-FixtureActivation $command @('pause','-Id','example-workspace')
Assert ($paused.status -ceq 'paused' -and $paused.operations -ceq 'refused' -and $paused.skills -ceq 'visible') 'Pause hid skills or failed to record its state.'
Import-Module (Join-Path $vaw 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
$child = Join-Path $workspace 'Member'
$restriction = Get-VoidAgentActivationRestrictions -Path $child -RuntimeRoot $vaw
Assert ($restriction.paused -and $restriction.skillsEnabled) 'The operation pause was not inherited by a member, or it hid skills.'
$exposureTarget = Join-Path $vaw 'installations/deployments/exposure-generation/packages/member/codex'
$exposureLink = Join-Path $workspace '.agents/skills'
if ($IsWindows) {
    [IO.Directory]::CreateDirectory($exposureTarget) | Out-Null
    [IO.Directory]::CreateDirectory((Split-Path -Parent $exposureLink)) | Out-Null
    New-Item -ItemType Junction -Path $exposureLink -Target $exposureTarget | Out-Null
}
[IO.Directory]::CreateDirectory($child) | Out-Null
Push-Location -LiteralPath $child
try { $full = Invoke-FixtureActivation $command @('pause','-All') } finally { Pop-Location }
Assert ($full.status -ceq 'paused_all' -and $full.id -ceq 'example-workspace' -and $full.skills -ceq 'hidden') 'pause -All did not resolve the containing installation or hide skills.'
$restriction = Get-VoidAgentActivationRestrictions -Path $child -RuntimeRoot $vaw
Assert ($restriction.paused -and !$restriction.skillsEnabled) 'pause -All did not refuse operations and hide skills.'
if ($IsWindows) {
    $swapped = [IO.Path]::GetFullPath([string]@((Get-Item -LiteralPath $exposureLink -Force).Target)[0])
    Assert ($swapped -like '*paused-skills*example-workspace*package' -and (Test-Path -LiteralPath (Join-Path $exposureLink 'vaw-resume/SKILL.md'))) 'pause -All did not expose only the resume skill.'
    Assert ($full.nativeExposure.swapped.Count -eq 1) 'pause -All did not report the swapped link.'
}
$sibling = Get-VoidAgentActivationRestrictions -Path $relocated -RuntimeRoot $vaw
Assert (!$sibling.paused -and $sibling.skillsEnabled) 'The state leaked into an unrelated activation.'
$outside = Invoke-FixtureActivation $command @('pause') 1
Assert ($outside.message -match 'not inside a registered installation') 'A pause outside any installation guessed a target.'
$running = Invoke-FixtureActivation $command @('resume','-Id','example-workspace')
Assert ($running.status -ceq 'resumed') 'Resume failed.'
$restriction = Get-VoidAgentActivationRestrictions -Path $child -RuntimeRoot $vaw
Assert (!$restriction.paused -and $restriction.skillsEnabled) 'Resume did not restore operations and skills.'
if ($IsWindows) {
    $back = [IO.Path]::GetFullPath([string]@((Get-Item -LiteralPath $exposureLink -Force).Target)[0])
    Assert ($back -eq $exposureTarget) 'Resume did not restore the original skill link.'
    [IO.Directory]::Delete($exposureLink)
}
Assert ((Get-FileHash $workspaceRecord).Hash -ceq $oldHash) 'Lifecycle operations rewrote the qualified selector.'

$targetGovernance = Join-Path $relocated '.governance'
$trackedFile = Join-Path $targetGovernance 'TRACKED.md'
$productFile = Join-Path $relocated 'product.txt'
Set-Content -LiteralPath $trackedFile 'Governance under version control'
Set-Content -LiteralPath $productFile 'Product files remain outside the deletion target'
Invoke-FixtureGit $relocated @('add','--','.governance/TRACKED.md')
$beforeDelete = (Get-FileHash -LiteralPath $indexPath).Hash
$preview = Invoke-FixtureActivation $command @('uninstall','-Id','example-project','-IncludeGovernance')
Assert ($preview.status -ceq 'preview' -and $preview.governancePath -eq $targetGovernance) 'Deletion preview did not show the exact governance path.'
$cliPurge = Invoke-FixtureActivation $command @('uninstall','-Id','example-project','-IncludeGovernance','-Apply') 1
Assert ($cliPurge.message -match "stabilization hold: 'purge'") 'CLI purge was not held.'
$cancelled = Invoke-ReviewedRemoval $preview 'no'
Assert ($cancelled.status -ceq 'cancelled') 'Declining the first confirmation did not cancel deletion.'
$cancelled = Invoke-ReviewedRemoval $preview 'PURGE example-project' 'wrong path'
Assert ($cancelled.status -ceq 'cancelled') 'Declining the second confirmation did not cancel deletion.'
Assert ((Get-FileHash -LiteralPath $indexPath).Hash -ceq $beforeDelete -and (Test-Path -LiteralPath $trackedFile)) 'Preview or cancellation changed the activation.'
if ($IsWindows) {
    $junction = Join-Path $targetGovernance 'product-link'
    New-Item -ItemType Junction -Path $junction -Target $relocated | Out-Null
    try {
        $unsafe = Invoke-FixtureActivation $command @('uninstall','-Id','example-project','-IncludeGovernance') 1
        Assert ($unsafe.message -match 'junction' -and (Test-Path -LiteralPath $productFile)) 'A junction allowed deletion to escape governance.'
    } finally { [IO.Directory]::Delete($junction) }
}
$cliDelete = Invoke-FixtureActivation $command @('uninstall','-Id','example-project','-Apply') 1
Assert ($cliDelete.message -match "stabilization hold: 'delete'" -and (Get-FileHash -LiteralPath $indexPath).Hash -ceq $beforeDelete) 'CLI deletion changed the activation.'
$deletePreview = Invoke-FixtureActivation $command @('uninstall','-Id','example-project')
$deleted = Invoke-ReviewedRemoval $deletePreview
Assert ($deleted.status -ceq 'deleted' -and (Test-Path -LiteralPath $trackedFile) -and
    !(Test-Path -LiteralPath (Join-Path $targetGovernance 'state/activation.json')) -and
    !(Test-Path -LiteralPath (Join-Path $targetGovernance 'profile.json'))) 'Delete destroyed authored governance or kept the locator.'
$restriction = Get-VoidAgentActivationRestrictions -Path $relocated -RuntimeRoot $vaw
Assert ($restriction.removed -and $restriction.paused -and !$restriction.skillsEnabled) 'Deletion left the activation usable.'
$preview = Invoke-FixtureActivation $command @('uninstall','-Id','example-project','-IncludeGovernance')
$purged = Invoke-ReviewedRemoval $preview 'PURGE example-project' $targetGovernance
Assert ($purged.status -ceq 'purged' -and !(Test-Path -LiteralPath $targetGovernance)) 'Double confirmation did not purge the governance directory.'
Assert ((Test-Path -LiteralPath $productFile) -and (Test-Path -LiteralPath $workspaceRecord)) 'Lifecycle deletion affected another owner.'
Assert (@(Get-ChildItem -LiteralPath (Join-Path $relocated 'recovery/vaw-deletions') -Directory -Force).Count -eq 0) 'Deleted governance remains in staging.'
Assert (@(Invoke-FixtureGit $relocated @('ls-files','--','.governance/TRACKED.md')).Count -eq 1) 'Deletion changed the Git index.'
$absence = Invoke-FixtureActivation $command @('activation','resolve','example-project') 4
Assert ($absence.status -ceq 'not_registered') 'Purge left an entry in the local activation index.'

$selector = Join-Path $vaw 'installations/installation.json'
@{schemaVersion=1; activationPath=$workspaceRecord} | ConvertTo-Json | Set-Content -LiteralPath $selector
$workspacePreview = Invoke-FixtureActivation $command @('uninstall','-Id','example-workspace')
Assert ($workspacePreview.packagePaths.Count -eq 2 -and $workspacePreview.registryPaths.Count -eq 4 -and
    ($workspacePreview.members.id -join ',') -ceq 'owned,shared') 'Preview omitted a package, member or registry mirror.'
$uninstalled = Invoke-ReviewedRemoval $workspacePreview
Assert ($uninstalled.status -ceq 'deleted' -and !(Test-Path -LiteralPath $selector) -and !(Test-Path -LiteralPath $workspaceRecord) -and
    !($packages | Where-Object { Test-Path -LiteralPath $_ }) -and (Test-Path -LiteralPath $evidence)) 'Delete left integration files behind or removed retained evidence.'
foreach ($registry in $primary,$mirror) {
    $rows = (Get-Content -LiteralPath $registry -Raw | ConvertFrom-Json).bindings
    $workplaces = (Get-Content -LiteralPath (Join-Path (Split-Path -Parent $registry) 'workplace-bindings.json') -Raw | ConvertFrom-Json).workplaceBindings
    Assert ($rows.Count -eq 2 -and 'owned' -cnotin $rows.profileId -and 'shared' -cin $rows.profileId -and 'other' -cin $rows.profileId) 'Teardown retained an owned binding or removed a shared binding.'
    Assert ($workplaces.Count -eq 1 -and $workplaces[0].workplaceId -ceq 'other-workplace') 'Teardown changed another workplace association.'
}
$workspacePurge = Invoke-FixtureActivation $command @('uninstall','-Id','example-workspace','-IncludeGovernance')
$full = Invoke-ReviewedRemoval $workspacePurge 'PURGE example-workspace' $governance
Assert ($full.status -ceq 'purged' -and !(Test-Path -LiteralPath $generation) -and !(Test-Path -LiteralPath $governance) -and
    (Test-Path -LiteralPath $workspace) -and (Test-Path -LiteralPath $unrelatedGeneration)) 'Purge missed owned artifacts or removed another root.'
$alternateGovernance = Join-Path $namesake '.governance'
$alternatePurge = Invoke-FixtureActivation $command @('uninstall','-Id','alternate-workspace','-IncludeGovernance')
$direct = Invoke-ReviewedRemoval $alternatePurge 'PURGE alternate-workspace' $alternateGovernance
Assert ($direct.status -ceq 'purged' -and !(Test-Path -LiteralPath $alternateGovernance) -and (Test-Path -LiteralPath $namesake)) 'Direct purge did not remove the active governance target.'
Write-Output "PASS: $count local activation assertions."
} finally {
    $env:VAW_SETUP_SETTINGS_DIR = $settings
    if ((Test-Path -LiteralPath $fixture) -and [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($fixture)) -eq [IO.Path]::TrimEndingDirectorySeparator($temp)) {
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}
