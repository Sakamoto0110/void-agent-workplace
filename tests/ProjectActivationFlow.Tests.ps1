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
foreach ($item in 'src','schemas','contracts','capabilities','examples','scripts','adapters','profiles','Activate.ps1','vaw.ps1','version.json') {
    Copy-Item -LiteralPath (Join-Path $source $item) -Destination $platform -Recurse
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
    Assert ($selected.setup.adapters.Count -eq 1 -and !(Test-Path -LiteralPath (Join-Path $local '.governance/.local/packages/claude'))) 'Activation installed an unselected adapter.'
    Assert (!(Test-Path -LiteralPath $bindings)) 'Local activation wrote a remote binding.'
    $entry = $selected.setup.adapters.codex.commandPath
    $catalog = Invoke-JsonCli $entry @('skills','list','-RepositoryPath',$local,'-Json')
    $closure = @($catalog.capabilities | Where-Object id -eq 'worktree-closure')[0]
    Assert ($catalog.complete -and $closure.available -and @($closure.operations | Where-Object {
        $_.id -eq 'deliver' -and $_.reason -eq 'hosted_remote_required' -and !$_.available
    }).Count -eq 1) 'The installed catalog did not distinguish local work from hosted delivery.'
    $shim = Join-Path (Split-Path -Parent $entry) 'scripts/worktree-closure.ps1'
    $tree = Join-Path $fixture 'local-worktree'
    $created = Invoke-JsonCli $shim @('-Action','create','-RepositoryPath',$local,'-Task','local-test','-Kind','implementation',
        '-Branch','local-test','-Path',$tree,'-Reason','Exercise the local checkout route')
    Assert ($created.status -eq 'created') 'The local worktree capability could not create a task.'
    Add-Content -LiteralPath (Join-Path $tree 'README.md') 'Reviewed local work'
    Invoke-FixtureGit $tree @('add','--','README.md')
    $closed = Invoke-JsonCli $shim @('-Action','close','-RepositoryPath',$local,'-Task','local-test','-Message','Commit reviewed local work')
    Assert ($closed.status -eq 'held' -and $closed.reason -eq 'local_implementation' -and
        $closed.commit -ceq (& git -C $tree rev-parse HEAD) -and (Test-Path -LiteralPath $tree)) 'Local close did not retain the reviewed commit and worktree.'
    $follow = Invoke-JsonCli $shim @('-Action','follow','-RepositoryPath',$local,'-Task','local-test') 1
    Assert ($follow.message -match 'hosted remote binding is required') 'A local checkout reached the hosted follow route.'
    $manifest = Join-Path $selected.setup.adapters.codex.destinationRoot 'void-package.json'
    $codexBefore = (Get-FileHash $manifest).Hash
    Invoke-FixtureGit $local @('remote','add','origin','https://example.invalid/local/fixture.git')
    Invoke-FixtureGit $local @('worktree','add','--quiet','--detach',$inherited)
    $remoteRequired = Invoke-JsonCli $command @('activation','plan','-RepositoryPath',$inherited,'-RemoteName','origin','-BindingsPath',$bindings) 1
    Assert ($remoteRequired.message -match 'approved profile') 'An explicit remote selection silently switched to local binding.'
    $localWorktree = Invoke-JsonCli $activate @('-Type','Project','-Root',$inherited,'-Adapter','codex','-BindingsPath',$bindings)
    Assert ($localWorktree.status -eq 'completed' -and $localWorktree.setup.bindingKind -eq 'local' -and
        $localWorktree.setup.adapters.codex.status -eq 'validated' -and !(Test-Path -LiteralPath $bindings)) 'An unapproved inherited remote blocked local worktree activation.'
    $resumed = Invoke-JsonCli $activate @('-Type','Project','-Root',$local,'-CodexDestination','.agents/skills','-BindingsPath',$bindings)
    Assert ($resumed.setup.bindingKind -eq 'local' -and $resumed.setup.adapters.Count -eq 2 -and
        $resumed.setup.adapters.claude.status -eq 'validated' -and $codexBefore -ceq (Get-FileHash $manifest).Hash) 'Retry changed binding authority or rewrote a validated package.'
    foreach ($privatePath in '.governance/.local/project-setup.json','.agents/skills/project-binding/runtime.json') {
        Invoke-FixtureGit $local @('check-ignore','-q','--',$privatePath)
    }
    Assert (!(& git -C $local ls-files --others --exclude-standard)) 'An activation file containing machine paths is visible to Git.'
    $receipt = Join-Path $local '.governance/.local/project-setup.json'
    $receiptHash = (Get-FileHash $receipt).Hash
    Invoke-FixtureGit $local @('add','-f','--','.governance/.local/project-setup.json')
    $tracked = Invoke-JsonCli $activate @('-Type','Project','-Root',$local,'-Adapter','codex','-BindingsPath',$bindings) 1
    Assert ($tracked.message -match 'activation path is tracked' -and (Get-FileHash $receipt).Hash -ceq $receiptHash) 'Activation wrote to a tracked setup receipt.'
    Invoke-FixtureGit $local @('rm','--cached','--','.governance/.local/project-setup.json')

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
        WriteJson $path $doc
    }
    $registryPath = Join-Path $platform 'capabilities/registry.json'
    $registry = Get-Content -LiteralPath $registryPath -Raw | ConvertFrom-Json -AsHashtable
    ($registry.capabilities | Where-Object id -CEQ 'validation-workspace').remoteRequirement = 'hosted'
    WriteJson $registryPath $registry
    $remotePreview = Invoke-JsonCli $command @('activation','plan','-RepositoryPath',$remote,'-BindingsPath',$bindings)
    Assert ($remotePreview.bindingKind -eq 'remote' -and $remotePreview.profileId -eq 'remote-example' -and
        $remotePreview.remoteIdentity -like 'file:*') 'Preview did not select the accepted configured remote profile.'
    $localPreview = Invoke-JsonCli $command @('activation','plan','-RepositoryPath',$remote,'-BindingsPath',$bindings,'-Local')
    Assert ($localPreview.bindingKind -eq 'local' -and $localPreview.profileId -eq 'local-project' -and !$localPreview.remoteIdentity) 'An explicit local plan selected the configured remote profile.'
    $deployment = $remotePreview.capabilities | Where-Object id -CEQ 'validation-workspace'
    Assert (!$deployment.available -and !$deployment.selected -and 'worktree-closure' -cin $remotePreview.capabilityIds) 'The default capability selection did not exclude hosted-only deployment.'
    $unavailable = Invoke-JsonCli $command @('activation','plan','-RepositoryPath',$remote,'-BindingsPath',$bindings,'-Capability','validation-workspace') 1
    Assert ($unavailable.message -match 'hosted_remote_required') 'An explicitly unavailable capability was accepted.'
    $collisionRoot = Join-Path $remote '.governance/.local/packages/claude/project-binding'
    New-Item -ItemType Directory -Path $collisionRoot -Force | Out-Null
    $collision = Join-Path $collisionRoot 'unrelated.txt'
    Set-Content -LiteralPath $collision 'Unrelated data'
    $remoteArgs = @('-Type','Project','-Root',$remote,'-BindingsPath',$bindings)
    $partial = Invoke-JsonCli $activate $remoteArgs 1
    Assert ($partial.status -eq 'incomplete' -and $partial.setup.adapters.codex.status -eq 'validated' -and
        (Get-Content -LiteralPath $collision) -eq 'Unrelated data') 'Adapter failure overwrote another file or lost completed progress.'
    $remoteManifest = Join-Path $partial.setup.adapters.codex.destinationRoot 'void-package.json'
    $remoteCodex = (Get-FileHash $remoteManifest).Hash
    [IO.File]::Delete($collision)
    [IO.Directory]::Delete($collisionRoot)
    $complete = Invoke-JsonCli $activate $remoteArgs
    Assert ($complete.status -eq 'completed' -and $complete.setup.bindingKind -eq 'remote' -and
        $complete.setup.adapters.claude.status -eq 'validated' -and $remoteCodex -ceq (Get-FileHash $remoteManifest).Hash) 'Configured remote activation did not resume cleanly.'
    Assert ('validation-workspace' -cnotin (Get-Content -LiteralPath $remoteManifest -Raw | ConvertFrom-Json).capabilities.id) 'The package included an unavailable capability.'
    Assert (Test-Path -LiteralPath $bindings -PathType Leaf) 'Remote activation did not register its binding.'

    Invoke-FixtureGit $filtered @('init','--quiet','-b','main')
    Rename-Item -LiteralPath (Join-Path $platform 'adapters/claude/manifest.json') -NewName 'manifest.unavailable.json'
    $filteredArgs = @('-Type','Project','-Root',$filtered,'-Capability','versioning','-BindingsPath',$bindings)
    $filteredSetup = Invoke-JsonCli $activate $filteredArgs
    Assert ($filteredSetup.setup.adapters.Count -eq 1 -and $filteredSetup.setup.adapters.codex.status -eq 'validated') 'Default activation did not skip the unavailable adapter.'
    $filteredCatalog = Invoke-JsonCli $filteredSetup.setup.adapters.codex.commandPath @('skills','list','-RepositoryPath',$filtered,'-Json')
    Assert ($filteredCatalog.capabilities.Count -eq 3 -and 'versioning' -cin $filteredCatalog.capabilityIds -and
        'worktree-closure' -cnotin $filteredCatalog.capabilityIds -and 'void-worktree-closure' -cnotin $filteredCatalog.skills.name) 'The package did not honor the explicit capability selection.'
    Write-Output "PASS: $count project activation flow assertions. Evidence: $fixture"
} finally { $env:GIT_ALLOW_PROTOCOL = $oldProtocols }
