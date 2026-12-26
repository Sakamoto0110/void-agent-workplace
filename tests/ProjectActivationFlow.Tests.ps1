$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$source = Split-Path -Parent $PSScriptRoot
$fixture = Join-Path $source ('.local/tests/project-activation/' + [Guid]::NewGuid().ToString('N'))
$platform = Join-Path $fixture 'vaw'
$local = Join-Path $fixture 'local'
$remote = Join-Path $fixture 'remote'
$filtered = Join-Path $fixture 'filtered'
$inherited = Join-Path $fixture 'inherited-remote'
$bindings = Join-Path $fixture 'registry/bindings.json'
$count = 0

function Assert([bool]$Condition,[string]$Message) {
    if (!$Condition) { throw $Message }
    $script:count++
}
function Invoke-FixtureGit([string]$At,[string[]]$Arguments) {
    & git --no-optional-locks -C $At @Arguments | Out-Null
    if ($LASTEXITCODE) { throw "Fixture Git failed: $Arguments." }
}
function Invoke-JsonCli([string]$Path,[string[]]$Arguments,[int]$ExpectedExit = 0) {
    $output = & pwsh -NoProfile -NonInteractive -File $Path @Arguments
    if ($LASTEXITCODE -ne $ExpectedExit) { throw "Unexpected exit from '$Path': $($output -join ' ')" }
    ($output -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable -Depth 50
}
function WriteJson([string]$Path,$Value) {
    $Value | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $Path
}

New-Item -ItemType Directory -Path $platform,$local,$remote,$filtered | Out-Null
foreach ($item in 'src','schemas','contracts','capabilities','examples','scripts','adapters','Activate.ps1','vaw.ps1','version.json') {
    Copy-Item -LiteralPath (Join-Path $source $item) -Destination $platform -Recurse
}
$templates = New-Item -ItemType Directory -Path (Join-Path $platform 'profiles')
foreach ($template in 'local-project','managed-project') {
    Copy-Item -LiteralPath (Join-Path $source "profiles/$template") -Destination $templates.FullName -Recurse
}
$activate = Join-Path $platform 'Activate.ps1'
$command = Join-Path $platform 'vaw.ps1'
$oldProtocols = $env:GIT_ALLOW_PROTOCOL
$env:GIT_ALLOW_PROTOCOL = 'file'
try {
    Invoke-FixtureGit $local @('init','--quiet','-b','main')
    Invoke-FixtureGit $local @('config','user.name','Fixture')
    Invoke-FixtureGit $local @('config','user.email','fixture@example.invalid')
    Invoke-FixtureGit $local @('config','commit.gpgsign','false')
    Set-Content -LiteralPath (Join-Path $local '.gitignore') '/.agents/skills/'
    Set-Content -LiteralPath (Join-Path $local 'README.md') 'Standalone local fixture'
    Invoke-FixtureGit $local @('add','--','.gitignore','README.md')
    Invoke-FixtureGit $local @('commit','--quiet','-m','Fixture source')

    $preview = Invoke-JsonCli $command @('activation','plan','-RepositoryPath',$local,'-BindingsPath',$bindings)
    Assert ($preview.bindingKind -eq 'local' -and $preview.adapters.Count -eq 2 -and
        @($preview.adapters | Where-Object available).Count -eq 2) 'Local preview did not offer both adapters.'
    Assert (!(Test-Path -LiteralPath (Join-Path $local '.governance'))) 'Activation preview wrote into the checkout.'
    $badDestination = Invoke-JsonCli $activate @('-Type','Project','-Root',$local,'-Adapter','codex','-CodexDestination','unignored',
        '-BindingsPath',$bindings) 1
    Assert ($badDestination.message -match 'ignored local directory' -and !(Test-Path -LiteralPath (Join-Path $local 'unignored'))) 'An unignored package destination was accepted.'
    $selected = Invoke-JsonCli $activate @('-Type','Project','-Root',$local,'-Adapter','codex','-CodexDestination','.agents/skills','-BindingsPath',$bindings)
    Assert ($selected.status -eq 'completed' -and $selected.activation.id -eq 'local' -and
        $selected.resolution.profileBinding.profileId -eq 'local-project' -and $selected.setup.adapters.codex.status -eq 'validated') 'Local activation did not complete.'
    Assert ($selected.setup.adapters.Count -eq 1 -and !(Test-Path -LiteralPath (Join-Path $local '.governance/state/packages/claude'))) 'Activation installed an unselected adapter.'
    Assert (!(Test-Path -LiteralPath $bindings)) 'Local activation wrote a remote binding.'
    $entry = $selected.setup.adapters.codex.commandPath
    $catalog = Invoke-JsonCli $entry @('skills','list','-RepositoryPath',$local,'-Json')
    $manifest = Join-Path $selected.setup.adapters.codex.destinationRoot 'void-package.json'
    $package = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
    $localProfile = Get-Content -LiteralPath (Join-Path $platform 'profiles/local-project/profile.json') -Raw | ConvertFrom-Json
    Assert ($catalog.complete -and $package.profileRevision -ceq $localProfile.revision -and
        'validation-workspace' -cin $catalog.capabilityIds -and 'worktree-closure' -cnotin $package.capabilities.id -and
        'void-worktree-closure' -cnotin $catalog.skills.name) 'The local package did not honor the migrated profile.'
    Assert ('build-artifacts' -cnotin $catalog.capabilityIds -and 'void-build-artifacts' -cnotin $catalog.skills.name) 'An unselected local profile gained the artifact skill.'
    $localCheck = Invoke-JsonCli $command @('check','-Id','local')
    Assert ($localCheck.status -ceq 'working' -and $localCheck.context.mode -ceq 'standalone_project' -and
        $localCheck.checks.packages.status -ceq 'project_setup_receipt' -and $localCheck.checks.skills.catalogs[0].agent -ceq 'codex') 'The check did not resolve the local setup receipt.'
    $installedCheck = Invoke-JsonCli $entry @('check','-RepositoryPath',$local)
    Assert ($installedCheck.status -ceq 'working' -and $installedCheck.checks.skills.catalogs[0].complete) 'The installed check did not resolve the standalone catalog.'
    $additionalAdapter = @('-Type','Project','-Root',$local,'-Adapter','claude','-BindingsPath',$bindings)
    # The global maintenance window also covers projects with no workspace or local pause.
    $selection = New-Item -ItemType Directory -Force -Path (Join-Path $platform 'installations')
    $window = Join-Path $selection.FullName 'maintenance-window.json'
    $registry = Join-Path $platform 'registry/activations.json'
    $beforeHold = (Get-FileHash -LiteralPath $registry).Hash
    foreach ($state in 'paused','failed') {
        WriteJson $window @{status=$state}
        $scope = Invoke-JsonCli $command @('check','-Id','local') 13
        Assert ($scope.status -eq 'paused' -and $scope.checks.lifecycle.state -eq 'paused' -and
            $scope.checks.installation.state -eq 'paused') 'Standalone check missed the global hold.'
        $heldCatalog = Invoke-JsonCli $entry @('skills','list','-RepositoryPath',$local,'-Json')
        Assert ($heldCatalog.lifecycle.paused -and $heldCatalog.skills.Count -eq $catalog.skills.Count) 'The installed reader missed the hold or hid the catalog.'
        $denied = Invoke-JsonCli $command @('resume','-Id','local') 1
        Assert ($denied.message -match 'maintenance' -and (Get-FileHash -LiteralPath $registry).Hash -eq $beforeHold) 'Resume changed the registration during maintenance.'
    }
    WriteJson $window @{status='completed'}
    Assert ((Invoke-JsonCli $command @('check','-Id','local')).status -eq 'working') 'A completed window left a stale global pause.'
    WriteJson $window @{status='paused'}
    $paused = Invoke-JsonCli $command @('pause','-Id','local')
    WriteJson $window @{status='completed'}
    $pausedCatalog = Invoke-JsonCli $entry @('skills','list','-RepositoryPath',$local,'-Json')
    Assert ($paused.status -ceq 'paused' -and $pausedCatalog.lifecycle.paused -and $pausedCatalog.skills.Count -eq $catalog.skills.Count) 'Pause removed the installed skill catalog.'
    $held = Invoke-JsonCli $activate $additionalAdapter 1
    Assert ($held.message -match 'paused' -and !(Test-Path -LiteralPath (Join-Path $local '.governance/state/packages/claude'))) 'A paused activation admitted adapter installation.'
    $full = Invoke-JsonCli $command @('pause','-All','-Id','local')
    $empty = Invoke-JsonCli $entry @('skills','list','-RepositoryPath',$local,'-Json')
    Assert ($full.status -ceq 'paused_all' -and !$empty.lifecycle.skillsEnabled -and $empty.lifecycle.paused -and !$empty.skills.Count -and
        !(Compare-Object $catalog.capabilityIds $empty.capabilityIds -CaseSensitive)) 'A full pause changed capability selection or left skills discoverable.'
    Assert (@($full.nativeExposure.unmanaged).Count -ge 1) 'A full pause did not report the native skill folder it cannot swap.'
    $unavailable = Invoke-JsonCli $entry @('skills','show','project-binding','-RepositoryPath',$local,'-Json') 9
    Assert ($unavailable.status -ceq 'skills_disabled') 'A hidden skill body was returned.'
    $stillHeld = Invoke-JsonCli $activate $additionalAdapter 1
    Assert ($stillHeld.message -match 'paused') 'A fully paused activation admitted adapter installation.'
    $resumed = Invoke-JsonCli $command @('resume','-Id','local')
    $enabled = Invoke-JsonCli $entry @('skills','list','-RepositoryPath',$local,'-Json')
    Assert ($resumed.status -ceq 'resumed' -and $enabled.lifecycle.skillsEnabled -and !$enabled.lifecycle.paused -and
        $enabled.skills.Count -eq $catalog.skills.Count) 'Resume did not return operations and the installed catalog.'
    $packagePause = Invoke-JsonCli $entry @('pause','-All','-RepositoryPath',$local)
    $packageHidden = Invoke-JsonCli $entry @('skills','list','-RepositoryPath',$local,'-Json')
    Assert ($packagePause.status -ceq 'paused_all' -and $packagePause.id -ceq 'local' -and !$packageHidden.skills.Count) 'The installed package could not pause its own installation.'
    $packageResume = Invoke-JsonCli $entry @('resume','-RepositoryPath',$local)
    $packageShown = Invoke-JsonCli $entry @('skills','list','-RepositoryPath',$local,'-Json')
    Assert ($packageResume.status -ceq 'resumed' -and $packageShown.skills.Count -eq $catalog.skills.Count) 'The installed package could not resume its own installation.'
    $codexBefore = (Get-FileHash $manifest).Hash
    $receipt = Join-Path $local '.governance/state/project-setup.json'
    $goodReceipt = (Get-FileHash -LiteralPath $receipt).Hash
    $staleDirectory = Join-Path $local '.governance/state/packages/claude'
    $staleManifest = Join-Path $staleDirectory 'void-package.json'
    New-Item -ItemType Directory -Path $staleDirectory -Force | Out-Null
    Copy-Item -LiteralPath $manifest -Destination $staleManifest
    try {
        $conflict = Invoke-JsonCli $activate @('-Type','Project','-Root',$local,'-BindingsPath',$bindings,'-ReplaceAdapters') 1
        Assert ($conflict.message -match "package for 'codex'" -and (Get-FileHash -LiteralPath $receipt).Hash -ceq $goodReceipt -and
            (Get-FileHash -LiteralPath $manifest).Hash -ceq $codexBefore) 'A destination conflict modified a working setup or its package.'
    } finally { Remove-Item -LiteralPath $staleManifest }
    Invoke-FixtureGit $local @('remote','add','origin','https://example.invalid/local/fixture.git')
    Invoke-FixtureGit $local @('worktree','add','--quiet','--detach',$inherited)
    $remoteRequired = Invoke-JsonCli $command @('activation','plan','-RepositoryPath',$inherited,'-RemoteName','origin','-BindingsPath',$bindings) 1
    Assert ($remoteRequired.message -match 'approved profile') 'An explicit remote selection silently switched to local binding.'
    $localWorktree = Invoke-JsonCli $activate @('-Type','Project','-Root',$inherited,'-Adapter','codex','-BindingsPath',$bindings)
    Assert ($localWorktree.status -eq 'completed' -and $localWorktree.setup.bindingKind -eq 'local' -and
        $localWorktree.setup.adapters.codex.status -eq 'validated' -and !(Test-Path -LiteralPath $bindings)) 'An unapproved inherited remote blocked local worktree activation.'
    $resumed = Invoke-JsonCli $activate @('-Type','Project','-Root',$local,'-BindingsPath',$bindings)
    Assert ($resumed.setup.bindingKind -eq 'local' -and $resumed.setup.adapters.Count -eq 2 -and
        $resumed.setup.adapters.codex.destinationRoot -ceq $selected.setup.adapters.codex.destinationRoot -and
        $resumed.setup.adapters.claude.status -eq 'validated' -and $codexBefore -ceq (Get-FileHash $manifest).Hash) 'Retry changed binding authority or rewrote a validated package.'
    foreach ($privatePath in '.governance/state/project-setup.json','.agents/skills/project-binding/runtime.json') {
        Invoke-FixtureGit $local @('check-ignore','-q','--',$privatePath)
    }
    Assert (!(& git -C $local ls-files --others --exclude-standard)) 'An activation file containing machine paths is visible to Git.'
    $receiptHash = (Get-FileHash $receipt).Hash
    Invoke-FixtureGit $local @('add','-f','--','.governance/state/project-setup.json')
    $tracked = Invoke-JsonCli $activate @('-Type','Project','-Root',$local,'-Adapter','codex','-BindingsPath',$bindings) 1
    Assert ($tracked.message -match 'activation path is tracked' -and (Get-FileHash $receipt).Hash -ceq $receiptHash) 'Activation wrote to a tracked setup receipt.'
    Invoke-FixtureGit $local @('rm','--cached','--','.governance/state/project-setup.json')

    Invoke-FixtureGit $remote @('init','--quiet','-b','main')
    Invoke-FixtureGit $fixture @('init','--quiet','--bare','origin.git')
    Invoke-FixtureGit $remote @('remote','add','origin',(Join-Path $fixture 'origin.git'))
    Import-Module (Join-Path $platform 'src/VoidAgent.Binding/VoidAgent.Binding.psm1')
    $remoteContext = Get-VoidAgentRepositoryContext -RepositoryPath $remote
    $profileRoot = Join-Path $platform 'profiles/remote-example'
    Copy-Item -LiteralPath (Join-Path $platform 'profiles/local-project') -Destination $profileRoot -Recurse
    foreach ($file in 'profile.json','composition.json','adapter-registry.json') {
        $path = Join-Path $profileRoot $file
        $doc = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
        if ($file -eq 'profile.json') {
            $doc.id = 'remote-example'
            $doc.allowLocalBinding = $false
            $doc.acceptedRemoteIdentities = @($remoteContext.Remotes[0].Identity)
        } else { $doc.profileId = 'remote-example' }
        if ($file -eq 'composition.json') {
            $doc.capabilities += @(@{id='workspace-deployment';version='1'},@{id='workspace-cleanup';version='2'})
        }
        WriteJson $path $doc
    }
    $remotePreview = Invoke-JsonCli $command @('activation','plan','-RepositoryPath',$remote,'-BindingsPath',$bindings)
    Assert ($remotePreview.bindingKind -eq 'remote' -and $remotePreview.profileId -eq 'remote-example' -and
        $remotePreview.remoteIdentity -like 'file:*') 'Preview did not select the accepted configured remote profile.'
    $localPreview = Invoke-JsonCli $command @('activation','plan','-RepositoryPath',$remote,'-BindingsPath',$bindings,'-Local')
    Assert ($localPreview.bindingKind -eq 'local' -and $localPreview.profileId -eq 'local-project' -and !$localPreview.remoteIdentity) 'An explicit local plan selected the configured remote profile.'
    Assert ('workspace-deployment' -cnotin $remotePreview.capabilities.id -and 'versioning' -cin $remotePreview.capabilityIds -and
        'worktree-closure' -cnotin $remotePreview.capabilityIds) 'The default capability selection exposed a retired capability.'
    Assert ('build-artifacts' -cin $remotePreview.capabilityIds -and 'workspace-cleanup' -cnotin $remotePreview.capabilities.id) 'The historical cleanup selection was not projected.'
    foreach ($retired in 'workspace-deployment','workspace-cleanup') {
        $unavailable = Invoke-JsonCli $command @('activation','plan','-RepositoryPath',$remote,'-BindingsPath',$bindings,'-Capability',$retired) 1
        Assert ($unavailable.message -match 'not_in_profile') "An explicitly retired capability was accepted: $retired."
    }
    $collisionRoot = Join-Path $remote '.governance/state/packages/claude/project-binding'
    New-Item -ItemType Directory -Path $collisionRoot -Force | Out-Null
    $collision = Join-Path $collisionRoot 'unrelated.txt'
    Set-Content -LiteralPath $collision 'Unrelated data'
    $remoteArgs = @('-Type','Project','-Root',$remote,'-BindingsPath',$bindings)
    $partial = Invoke-JsonCli $activate $remoteArgs 1
    Assert ($partial.status -eq 'incomplete' -and $partial.setup.adapters.codex.status -eq 'validated' -and
        (Get-Content -LiteralPath $collision) -eq 'Unrelated data') 'Adapter failure overwrote another file or lost completed progress.'
    $remoteIdentityPath = Join-Path $remote '.governance/profile.json'
    $identity = Get-Content -LiteralPath $remoteIdentityPath -Raw | ConvertFrom-Json
    $identityHash = (Get-FileHash -LiteralPath $remoteIdentityPath).Hash
    Assert ($identity.id -ceq 'remote' -and $identity.profileId -ceq $remotePreview.profileId -and
        $partial.setup.profileId -ceq $identity.profileId -and $partial.setup.profileRevision -ceq $remotePreview.profileRevision -and
        !(Test-Path -LiteralPath (Join-Path $platform 'profiles/remote'))) 'Automatic selection registered a different profile from the package receipt.'
    $remoteManifest = Join-Path $partial.setup.adapters.codex.destinationRoot 'void-package.json'
    $remoteCodex = (Get-FileHash $remoteManifest).Hash
    [IO.File]::Delete($collision)
    [IO.Directory]::Delete($collisionRoot)
    $complete = Invoke-JsonCli $activate $remoteArgs
    Assert ((Get-FileHash -LiteralPath $remoteIdentityPath).Hash -ceq $identityHash -and
        $complete.setup.profileId -ceq $identity.profileId) 'Retry changed the remote project identity.'
    Assert ($complete.status -eq 'completed' -and $complete.setup.bindingKind -eq 'remote' -and
        $complete.setup.adapters.claude.status -eq 'validated' -and $remoteCodex -ceq (Get-FileHash $remoteManifest).Hash) 'Configured remote activation did not resume cleanly.'
    foreach ($adapter in $complete.setup.adapters.Values) {
        $directory = $adapter.destinationRoot
        $installed = Get-Content -LiteralPath (Join-Path $directory 'void-package.json') -Raw | ConvertFrom-Json
        Assert ('workspace-deployment' -cnotin $installed.capabilities.id -and 'workspace-cleanup' -cnotin $installed.capabilities.id -and
            'void-workspace-cleanup' -cnotin $installed.skills -and !@($installed.contracts -match '^void\.workspace-cleanup/').Count -and
            !(Test-Path -LiteralPath (Join-Path $directory 'void-workspace-cleanup'))) 'The package included a retired selection.'
        Assert ('build-artifacts' -cin $installed.capabilities.id -and 'void-build-artifacts' -cin $installed.skills -and
            'void.build-artifacts/1' -cin $installed.contracts -and 'void.validation-workspace/1' -cin $installed.contracts -and
            (Test-Path -LiteralPath (Join-Path $directory 'project-binding/scripts/build-artifacts.ps1') -PathType Leaf)) 'The replacement skill or its contracts are incomplete.'
    }
    $originalIndex = [IO.File]::ReadAllBytes($registry)
    try {
        $rules = Get-Content -LiteralPath $registry -Raw | ConvertFrom-Json -AsHashtable
        $rules.activations.remote.ownerPolicy = @('hide/codex/void-workspace-cleanup')
        WriteJson $registry $rules
        foreach ($agent in 'codex','claude') {
            $catalog = Invoke-JsonCli $complete.setup.adapters[$agent].commandPath @('skills','list','-RepositoryPath',$remote,'-Json')
            Assert (('void-build-artifacts' -cin $catalog.skills.name) -eq ($agent -ceq 'claude')) "Historical skill visibility was lost for $agent."
        }
        $rules.activations.remote.ownerPolicy = @('deny/workspace-cleanup')
        WriteJson $registry $rules
        $catalog = Invoke-JsonCli $complete.setup.adapters.claude.commandPath @('skills','list','-RepositoryPath',$remote,'-Json')
        Assert ('void-build-artifacts' -cnotin $catalog.skills.name -and 'void-build-artifacts' -cin $catalog.suppressedByPolicy.name) 'A historical deny rule was bypassed.'
    } finally { [IO.File]::WriteAllBytes($registry,$originalIndex) }
    Assert (Test-Path -LiteralPath $bindings -PathType Leaf) 'Remote activation did not register its binding.'
    $remoteCheck = Invoke-JsonCli $command @('check','-Id','remote')
    Assert ($remoteCheck.status -ceq 'working' -and $remoteCheck.context.registry -ceq $bindings -and
        @($remoteCheck.checks.skills.catalogs).Count -eq 2) 'The check missed the standalone remote binding or either catalog.'

    Invoke-FixtureGit $filtered @('init','--quiet','-b','main')
    Rename-Item -LiteralPath (Join-Path $platform 'adapters/claude/manifest.json') -NewName 'manifest.unavailable.json'
    $remoteReceipt = Join-Path $remote '.governance/state/project-setup.json'
    $receiptHash = (Get-FileHash -LiteralPath $remoteReceipt).Hash
    $reduced = Invoke-JsonCli $activate $remoteArgs 1
    Assert ($reduced.message -match "installed 'claude'.*receipt" -and
        (Get-FileHash -LiteralPath $remoteReceipt).Hash -ceq $receiptHash) 'An unavailable adapter silently dropped an installed package from the receipt.'
    $filteredArgs = @('-Type','Project','-Root',$filtered,'-Capability','versioning','-BindingsPath',$bindings)
    $registryHash = (Get-FileHash -LiteralPath $registry).Hash
    $preview = Invoke-JsonCli $command @('activation','plan','-RepositoryPath',$filtered,'-BindingsPath',$bindings)
    $absent = $preview.adapters | Where-Object id -CEQ 'claude'
    Assert (!$absent.available -and $absent.reason -match 'Missing adapter manifest' -and !$absent.skills.Count -and
        ($preview.adapters | Where-Object id -CEQ 'codex').available) 'The preview lost adapter-specific availability.'
    $forced = Invoke-JsonCli $activate ($filteredArgs + @('-Adapter','claude')) 1
    Assert ($forced.message -match "Adapter 'claude' is unavailable" -and
        !(Test-Path -LiteralPath (Join-Path $filtered '.governance/profile.json'))) 'An explicit unavailable adapter registered a project.'
    $codexManifest = Join-Path $platform 'adapters/codex/manifest.json'
    Rename-Item -LiteralPath $codexManifest -NewName 'manifest.unavailable.json'
    try {
        $empty = Invoke-JsonCli $activate $filteredArgs 1
        Assert ($empty.message -match 'No project adapter is available' -and
            (Get-FileHash -LiteralPath $registry).Hash -ceq $registryHash) 'An empty adapter set changed the registration index.'
    } finally {
        Rename-Item -LiteralPath (Join-Path $platform 'adapters/codex/manifest.unavailable.json') -NewName 'manifest.json'
    }
    $filteredSetup = Invoke-JsonCli $activate $filteredArgs
    Assert ($filteredSetup.setup.adapters.Count -eq 1 -and $filteredSetup.setup.adapters.codex.status -eq 'validated') 'Default activation did not skip the unavailable adapter.'
    $filteredCatalog = Invoke-JsonCli $filteredSetup.setup.adapters.codex.commandPath @('skills','list','-RepositoryPath',$filtered,'-Json')
    Assert ($filteredCatalog.capabilities.Count -eq 3 -and 'versioning' -cin $filteredCatalog.capabilityIds -and
        'worktree-closure' -cnotin $filteredCatalog.capabilityIds -and 'void-worktree-closure' -cnotin $filteredCatalog.skills.name) 'The package did not honor the explicit capability selection.'
    $unmanaged = Join-Path $local '.agents/skills/user-managed'
    New-Item -ItemType Directory -Path $unmanaged | Out-Null
    Set-Content -LiteralPath (Join-Path $unmanaged 'SKILL.md') 'User-managed content'
    foreach ($id in 'local','remote') {
        $preview = Invoke-JsonCli $command @('uninstall','-Id',$id)
        Assert ($preview.status -eq 'preview' -and $preview.next -match 'stabilization hold' -and
            $preview.previewToken) 'Removal previews must report the hold and return a token as JSON.'
        $blocked = Invoke-JsonCli $command @('uninstall','-Id',$id,'-Apply') 1
        Assert ($blocked.message -match 'stabilization hold') 'Removal bypassed the stabilization hold.'
    }
    Assert ((Test-Path $manifest) -and (Test-Path $entry) -and (Test-Path (Join-Path $unmanaged 'SKILL.md'))) 'Removal changed local content.'
    Assert ((Test-Path $remoteManifest) -and @((Get-Content $bindings -Raw | ConvertFrom-Json).bindings).Count) 'The remote package or binding changed.'
    Write-Output "PASS: $count project activation flow assertions. Evidence: $fixture"
} finally { $env:GIT_ALLOW_PROTOCOL = $oldProtocols }
