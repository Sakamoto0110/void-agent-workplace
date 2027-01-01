#Requires -Version 7.5
# Offline registration, resolution and uninstall on synthetic Git roots.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$source = Split-Path -Parent $PSScriptRoot
$temp = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([IO.Path]::GetTempPath()))
$fixture = Join-Path $temp ('vaw-root-discovery-' + [guid]::NewGuid().ToString('N'))
$workspace = Join-Path $fixture 'Root With Spaces'
$vaw = Join-Path $fixture 'Runtime'
$profiles = Join-Path $fixture 'profiles'
$workplaces = Join-Path $fixture 'workplaces'
$sampleProfile = Join-Path $source 'tests/fixtures/synthetic-profile/profiles/sample'
$platformVersion = (Get-Content -LiteralPath (Join-Path $source 'version.json') -Raw | ConvertFrom-Json).version
$script:assertions = 0
function Assert-Case([bool]$Condition,[string]$Description) {
    if (!$Condition) { throw $Description }
    $script:assertions++
}
function Assert-Refused([scriptblock]$Action,[string]$Pattern) {
    $failure = $null
    try { & $Action | Out-Null } catch { $failure = $_.Exception.Message }
    Assert-Case ($failure -and $failure -match $Pattern) "Expected refusal '$Pattern'. Got '$failure'."
}
function Invoke-TestGit([string]$Folder,[string[]]$Arguments) {
    $result = @(& git --no-optional-locks -C $Folder @Arguments)
    if ($LASTEXITCODE) { throw "Fixture Git command failed at '$Folder'." }
    $result
}
function Save-TestRevision([string]$Folder) {
    Invoke-TestGit $Folder @('-c','user.name=Test','-c','user.email=test@example.invalid','-c','commit.gpgSign=false',
        'commit','--quiet','-m','Synthetic source')
    Invoke-TestGit $Folder @('rev-parse','HEAD')
}

. (Join-Path $PSScriptRoot 'fixtures/Workplace.ps1')
. (Join-Path $source 'src/VoidAgent.Composition/Definition.ps1')
Import-Module (Join-Path $source 'src/VoidAgent.Workplace/VoidAgent.Workplace.psm1')
Import-Module (Join-Path $source 'src/VoidAgent.Activation/VoidAgent.Activation.psm1')
$settings = $env:VAW_SETUP_SETTINGS_DIR
try {
    $env:VAW_SETUP_SETTINGS_DIR = Join-Path $fixture 'settings'
    New-Item -ItemType Directory -Path $workspace,$vaw,$profiles,$workplaces | Out-Null
    Copy-Item -LiteralPath (Join-Path $source 'version.json') -Destination $vaw
    $members = @('alpha','beta')
    foreach ($id in $members) { New-MemberProfile $id }
    New-Workplace 'fixture' $members
    $projection = Join-Path $workplaces 'fixture/workplace.json'
    $record = Read-Json $projection
    $record | Add-Member -NotePropertyName governance -NotePropertyValue @{authority=@{instructions='README.md'}}
    Write-Json $record $projection
    Copy-Item -LiteralPath $projection -Destination $workspace
    $sources = @(foreach ($id in $members) {
        $checkout = New-MemberRepository $workspace $id
        Invoke-TestGit $checkout @('remote','set-url','origin',"https://example.test/acme/$id.git")
        Invoke-TestGit $checkout @('add','--','PROJECT.md')
        @{id=$id;folder=$id;repository="https://example.test/acme/$id.git";commit=(Save-TestRevision $checkout)}
    })
    $recipe = Join-Path $workspace 'recipes/solution.json'
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $recipe))
    Write-Json @{schemaVersion=1; name='Example'; configurations=@('Debug'); requiredFiles=@(); native=@()
        managed=@(foreach ($id in $members) { @{member=$id;folder=$id;source="$id.csproj"} })
    } $recipe
    Write-Json @{schemaVersion=2;layout='workspace-root';sources=$sources;dependencies=@();packages=@()
        workplaceSha256=(Get-FileHash $projection).Hash.ToLowerInvariant()
        recipeSha256=(Get-FileHash $recipe).Hash.ToLowerInvariant()
    } (Join-Path $workspace 'composition.json')
    [IO.File]::WriteAllText((Join-Path $workspace '.gitattributes'),'* -text')
    [IO.File]::WriteAllText((Join-Path $workspace '.gitignore'),(Get-CompositionIgnoreText))
    [IO.File]::WriteAllText((Join-Path $workspace 'Bootstrap.ps1'),'throw "Discovery must not execute the bootstrap."')
    $readme = Join-Path $workspace 'README.md'
    [IO.File]::WriteAllText($readme,'Fixture')
    Invoke-TestGit $workspace @('init','--quiet','--template=')
    Invoke-TestGit $workspace @('add','--','.gitattributes','.gitignore','Bootstrap.ps1','README.md',
        'composition.json','recipes/solution.json','workplace.json')
    $head = Save-TestRevision $workspace
    Assert-Case (@(Assert-VoidAgentWorkspaceRoot -Root $workspace).Count -eq 0) 'Unexpected root assertion output.'
    $clone = Join-Path $fixture 'Fresh'
    Invoke-TestGit $fixture @('clone','--quiet','--no-local','--',$workspace,$clone)
    Assert-Case ((Resolve-VoidAgentGovernanceLayout -Type Workspace -Root $clone).members.Count -eq 0) 'A fresh clone discovered a false member.'
    $layout = Resolve-VoidAgentGovernanceLayout -Type Workspace -Root $workspace
    Assert-Case ($layout.members.Count -eq 2 -and $workspace -notin $layout.members.root) 'Root enrolled as a member.'
    Copy-Item -LiteralPath (Join-Path $source 'Activate.ps1'),(Join-Path $source 'src') -Destination $vaw -Recurse
    $backend = Join-Path $source 'apps/Vaw.Setup/Support/setup-backend.ps1'
    $probe = @{operation='probe';type='Workspace';path=$workspace}
    $result = ($probe | ConvertTo-Json -Compress | & pwsh -NoProfile -NonInteractive -File $backend -RuntimeRoot $vaw) |
        ConvertFrom-Json -AsHashtable
    Assert-Case ($result.status -eq 'resolved' -and $result.members.Count -eq 2 -and !$result.folders.Count) 'Setup exposed nonmember folders.'
    $probe.type = 'Project'
    $result = ($probe | ConvertTo-Json -Compress | & pwsh -NoProfile -NonInteractive -File $backend -RuntimeRoot $vaw) |
        ConvertFrom-Json -AsHashtable
    Assert-Case ($result.status -eq 'error' -and $result.message -match 'Select Workspace') 'Setup offered to install a fifth project.'
    Invoke-TestGit "$workspace/alpha" @('remote','set-url','origin','https://example.test/acme/unexpected.git')
    Assert-Refused { Resolve-VoidAgentGovernanceLayout -Type Workspace -Root $workspace } 'declared owner'
    Invoke-TestGit "$workspace/alpha" @('remote','set-url','origin',$sources[0].repository)
    Assert-Refused { Resolve-VoidAgentGovernanceLayout -Type Project -Root $workspace } 'Select Workspace'
    Assert-Refused { Register-VoidAgentLocalActivation -InfrastructureRoot $vaw -Type project -Root $workspace } 'Select Workspace'
    $binding = @{WorkplacePath=$workspace;BindingsPath=(Use-Registry 'portable');ProfilesPath=$profiles;WorkplacesPath=$workplaces}
    Register-VoidAgentWorkplaceBinding @binding -WorkplaceId fixture -WorkplaceRevision 1 -Confirm:$false | Out-Null
    $resolved = Resolve-VoidAgentWorkplaceBinding @binding
    Assert-Case ($resolved.status -eq 'workplace_bound' -and $resolved.members.Count -eq 2) 'Workplace binding failed.'
    [IO.File]::AppendAllText($projection,' ')
    Assert-Refused { Resolve-VoidAgentWorkplaceBinding @binding } 'projection differs'
    Copy-Item -LiteralPath (Join-Path $workspace 'workplace.json') -Destination $projection -Force
    $baseline = Import-Module (Join-Path $source 'src/VoidAgent.Baseline/VoidAgent.Baseline.psm1') -PassThru
    $before = & $baseline { param($path) Get-BaselineSource $path $null } $workspace
    $memberFile = Join-Path $workspace 'alpha/PROJECT.md'
    $original = [IO.File]::ReadAllBytes($memberFile)
    [IO.File]::AppendAllText($memberFile,'Changed fixture')
    $after = & $baseline { param($path) Get-BaselineSource $path $null } $workspace
    Assert-Case (!$before.dirty -and $after.dirty -and $before.contentId -cne $after.contentId) 'A dirty member was hidden by the root ignore policy.'
    [IO.File]::WriteAllBytes($memberFile,$original)
    Assert-Refused { & $baseline { param($path) Get-BaselineSource $path $null } $clone } 'member_missing'
    [IO.File]::AppendAllText($readme,' ')
    Assert-Refused { Assert-VoidAgentWorkspaceRoot $workspace } 'Uncommitted'
    [IO.File]::WriteAllText($readme,'Fixture')
    $private = Join-Path $workspace '.governance'
    [void][IO.Directory]::CreateDirectory($private)
    [IO.File]::WriteAllText((Join-Path $private 'private.txt'),'Synthetic')
    Invoke-TestGit $workspace @('add','-f','--','.governance/private.txt')
    Assert-Refused { Assert-VoidAgentWorkspaceRoot $workspace } 'index'
    Invoke-TestGit $workspace @('restore','--staged','--','.governance/private.txt')
    Invoke-TestGit $private @('init','--quiet','--template=')
    $registration = @{InfrastructureRoot=$vaw;Root=$workspace;Type='workspace';Id='fixture'}
    Register-VoidAgentLocalActivation @registration | Out-Null
    $memberPath = Join-Path $workspace 'alpha'
    $adapter = Join-Path $memberPath '.governance/state/adapters'
    [void][IO.Directory]::CreateDirectory($adapter)
    [IO.File]::WriteAllText((Join-Path $memberPath '.gitignore'),'/.governance/')
    Assert-Case ((Resolve-VoidAgentProjectPackageDestination -RepositoryRoot $memberPath -Path $adapter) -eq $adapter) 'Nested Git ignores failed.'
    $purge = @{InfrastructureRoot=$vaw;Id='fixture';Action='purge'}
    $marker = Join-Path $private 'state/root-migration/pending.json'
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $marker))
    [IO.File]::WriteAllText($marker,'{}')
    Assert-Refused { Invoke-VoidAgentActivationLifecycle @purge -Preview } 'pending workspace root migration'
    Assert-Refused { Register-VoidAgentLocalActivation @registration } 'pending workspace root migration'
    [IO.File]::Delete($marker)
    $review = Invoke-VoidAgentActivationLifecycle @purge -Preview
    Assert-Case ($review.status -eq 'preview' -and $review.root -eq $workspace) 'Unexpected synthetic purge target.'
    $result = Invoke-VoidAgentActivationLifecycle @purge -ConfirmedRemoval -ExpectedPreview $review.previewToken -PurgePhrase 'PURGE fixture' -PurgePath $private
    Assert-Case ($result.status -eq 'purged' -and !(Test-Path -LiteralPath $private)) 'Permanent uninstall did not finish.'
    Assert-VoidAgentWorkspaceRoot $workspace
    Assert-Case ((Invoke-TestGit $workspace @('rev-parse','HEAD')) -ceq $head) 'Uninstall changed the workspace repository.'
    foreach ($item in $sources) {
        Assert-Case ((Invoke-TestGit (Join-Path $workspace $item.folder) @('rev-parse','HEAD')) -ceq $item.commit) 'Uninstall changed a member.'
    }
    $extra = New-MemberRepository $workspace 'extra'
    Assert-Refused { Resolve-VoidAgentGovernanceLayout -Type Workspace -Root $workspace } 'Unexpected or linked'

    # The fresh clone has no members or installation. Exercise committed trees
    # independently of the unlicensed workspace and its lifecycle above.
    $license = Join-Path $clone 'LICENSE'
    $ignore = Join-Path $clone '.gitignore'
    [IO.File]::WriteAllText((Join-Path $clone 'extra.txt'),'Synthetic license')
    Invoke-TestGit $clone @('add','-f','--','extra.txt')
    $null = Save-TestRevision $clone
    Assert-Refused { Assert-VoidAgentWorkspaceRoot $clone } 'file count|index or tree differs'

    Invoke-TestGit $clone @('mv','--','extra.txt','LICENSE')
    $null = Save-TestRevision $clone
    Assert-Refused { Assert-VoidAgentWorkspaceRoot $clone } 'does not protect'

    $policy = [IO.File]::ReadAllText($ignore).Replace("!/Bootstrap.ps1`n","!/Bootstrap.ps1`n!/LICENSE`n")
    [IO.File]::WriteAllText($ignore,$policy)
    Invoke-TestGit $clone @('add','--','.gitignore')
    $null = Save-TestRevision $clone
    Assert-Case (@(Assert-VoidAgentWorkspaceRoot $clone).Count -eq 0) 'Licensed workspace discovery returned unexpected output.'
    Assert-Case ((Resolve-VoidAgentGovernanceLayout -Type Workspace -Root $clone).members.Count -eq 0) 'LICENSE was treated as a member.'

    [IO.File]::WriteAllText($license,'Synthetic .governance/state/example')
    Assert-Refused { Assert-VoidAgentWorkspaceRoot $clone } 'Uncommitted workspace input.*LICENSE'
    Invoke-TestGit $clone @('add','--','LICENSE')
    $null = Save-TestRevision $clone
    Assert-Refused { Assert-VoidAgentWorkspaceRoot $clone } 'Private state'

    [IO.File]::WriteAllText($license,'Synthetic license')
    [IO.File]::WriteAllText((Join-Path $clone 'extra.txt'),'Unapproved')
    Invoke-TestGit $clone @('add','-f','--','LICENSE','extra.txt')
    $null = Save-TestRevision $clone
    Assert-Refused { Assert-VoidAgentWorkspaceRoot $clone } 'file count'
    "PASS: $script:assertions workspace root discovery assertions"
} finally {
    $env:VAW_SETUP_SETTINGS_DIR = $settings
    $resolvedFixture = [IO.Path]::GetFullPath($fixture)
    if ([IO.Path]::GetDirectoryName($resolvedFixture) -eq $temp -and
        [IO.Path]::GetFileName($resolvedFixture) -cmatch '^vaw-root-discovery-[a-f0-9]{32}$' -and
        [IO.Directory]::Exists($resolvedFixture)) {
        Remove-Item -LiteralPath $resolvedFixture -Recurse -Force
    }
}
