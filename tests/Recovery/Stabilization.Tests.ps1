# Self-contained. Never register a real client, launch a listener or mutate a consumer.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Fixture,[string]$RepositoryFixture,[switch]$InspectNextHost)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
if (![IO.Path]::IsPathFullyQualified($Fixture) -or (Test-Path -LiteralPath $Fixture)) { throw 'Supply a new absolute fixture path.' }
$source = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$root = Join-Path $Fixture runtime
# The AppContainer uses an isolated drive for runtime packages. Git reports
# physical paths for its working copies. Keep both roots explicit and fresh.
if (!$RepositoryFixture) { $RepositoryFixture=$Fixture }
if (![IO.Path]::IsPathFullyQualified($RepositoryFixture) -or (Test-Path -LiteralPath $RepositoryFixture)) { throw 'Supply fresh repository storage.' }
$folder = Join-Path $RepositoryFixture workspace
$profiles = Join-Path $folder '.governance/profiles'
$workplaces = Join-Path $folder '.governance/workplaces'
$sampleProfile = Join-Path $source 'tests/fixtures/synthetic-profile/profiles/sample'
$platformVersion = (Get-Content "$source/version.json" -Raw | ConvertFrom-Json).version
$env:VAW_SETUP_SETTINGS_DIR = Join-Path $Fixture settings
$env:GIT_CONFIG_NOSYSTEM = '1'
$env:GIT_CONFIG_GLOBAL = if ($IsWindows) { 'NUL' } else { '/dev/null' }
$env:GIT_ALLOW_PROTOCOL = 'file'
$env:GIT_NO_LAZY_FETCH = '1'
$env:GIT_TERMINAL_PROMPT = '0'
. (Join-Path $source 'tests/fixtures/Workplace.ps1')
New-Item -ItemType Directory -Path $root,$profiles,$workplaces | Out-Null
foreach ($name in 'src','scripts','adapters','capabilities','contracts','schemas','version.json','vaw.ps1','Activate.ps1','examples') {
    Copy-Item -LiteralPath (Join-Path $source $name) -Destination $root -Recurse
}
New-Item -ItemType Directory -Path "$root/profiles" | Out-Null
foreach ($id in 'local-project','managed-project') {
    Copy-Item -LiteralPath "$source/profiles/$id" -Destination "$root/profiles" -Recurse
}
$backend = Join-Path $source 'apps/Vaw.Setup/Support/setup-backend.ps1'
foreach ($module in 'Filesystem','Adapters','Workplace','Activation') {
    Import-Module "$root/src/VoidAgent.$module/VoidAgent.$module.psm1"
}
function Require($Condition,[string]$Message) {
    if (!$Condition) { throw $Message }
    "PASS $Message"
}
function Backend($Body) {
    $PSNativeCommandUseErrorActionPreference = $false
    $result = $Body | ConvertTo-Json -Depth 10 | & pwsh -NoProfile -NonInteractive -File $backend -RuntimeRoot $root | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0) { throw "Backend $($Body.operation): $($result.message)" }
    $result
}
function Expect-Rejection([scriptblock]$Action,[string]$Match) {
    try { & $Action | Out-Null } catch {
        if ($_.Exception.Message -notmatch $Match) { throw }
        "PASS rejected $Match"
        return
    }
    throw "Unexpected acceptance. Expected $Match"
}
$ids = @('alpha','beta')
foreach ($id in $ids) {
    New-MemberProfile $id
    New-MemberRepository $folder $id | Out-Null
}
$bindings = Use-Registry main
New-Workplace group $ids
$registration = @{WorkplacePath=$folder; WorkplaceId='group';WorkplaceRevision='1'
    BindingsPath=$bindings;ProfilesPath=$profiles;WorkplacesPath=$workplaces}
$bound=Register-VoidAgentWorkplaceBinding @registration
Require ($bound.status -eq 'registered') 'Git-backed workspace membership'
$workspace = Register-VoidAgentLocalActivation -Root $folder -Id group -Type workspace -InfrastructureRoot $root
$project = Register-VoidAgentLocalActivation -Root "$folder/alpha" -Id alpha -Type project -InfrastructureRoot $root -DefinitionRoot $profiles -DefinitionId alpha
Require ((Test-Path "$root/registry/activations.json") -and (Test-Path "$folder/alpha/.governance/state/activation.json") -and
    (Test-Path "$root/profiles/alpha/profile.json") -and (Test-Path "$folder/alpha/.governance/profile.json") -and
    !(Test-Path "$root/.local") -and !(Test-Path "$folder/alpha/.governance/.local")) 'durable registry, state and dual identity'
Require ((& git -C "$folder/alpha" status --porcelain --untracked-files=all | Where-Object { $_ -match 'governance' }) -eq $null) 'private identity and state ignored by Git'
$packages = @(foreach ($id in $ids) {
    $composition=Read-Json "$profiles/$id/composition.json"
    if (@($composition.capabilities | Where-Object id -In 'workspace-deployment','deployment','worktree-closure').Count) { throw 'Invalid test composition.' }
    $destination = Join-Path $root "installations/deployments/stabilization-test/packages/$id/codex"
    Install-VoidAgentProfileAdapter -ProfilePath "$profiles/$id/profile.json" -Adapter codex -DestinationRoot $destination -BindingsPath $bindings -WorkplaceId group -WorkplacesPath $workplaces | Out-Null
    $destination
})
$files = @{}
foreach ($path in $packages) {
    foreach ($file in (Get-ChildItem $path -Recurse -Force -File)) {
        $files[$file.FullName]=(Get-FileHash $file.FullName).Hash.ToLowerInvariant()
    }
}
$inventory=Join-Path $root 'installations/deployments/stabilization-test/package-inventory.json'
Write-Json @{roots=$packages;files=$files} $inventory
$record=Get-Content $workspace.activationPath -Raw | ConvertFrom-Json -AsHashtable
$record.packages=$packages
$record.packageInventoryPath=$inventory
$record.packageInventorySha256=(Get-FileHash $inventory).Hash.ToLowerInvariant()
$record.platformVersion=$platformVersion
$record.artifactEdition='stabilization-test'
$record.profileRevision='1'
$record.workplaceRevision='1'
$record.bindingsPath=$bindings
Write-Json $record $workspace.activationPath
$catalog=Backend @{operation='list'}
Write-Json $catalog "$fixture/catalog.json"
Require (($catalog.activations.id -join ',') -ceq 'group,alpha,beta' -and $catalog.activations[0].childCount -eq 2 -and
    $catalog.activations[1].registered -and !$catalog.activations[2].registered -and
    @($catalog.activations | Where-Object status -ne 'resolved').Count -eq 0) 'one registered and one virtual member, each exactly once'
$target=Resolve-VoidAgentScope -Id beta -InfrastructureRoot $root
Require ($target.packageOwner -eq 'group' -and $target.identityState -eq 'legacy') 'virtual ID selects owner'
$before=(Get-FileHash $workspace.indexPath).Hash
$review=Backend @{operation='review-configuration'; id='beta';path=$target.root}
Require ($review.members.Count -eq 1 -and $review.members[0].profileId -eq 'beta' -and
    $review.members[0].skills.Count -gt 0 -and !$review.members[0].edit -and (Get-FileHash $workspace.indexPath).Hash -eq $before) 'read-only per-member configuration'
$check = & pwsh -NoProfile -NonInteractive -File "$root/vaw.ps1" check -Id beta | ConvertFrom-Json
Require ($check.status -eq 'working' -and $check.context.identity.packageOwner -eq 'group') 'real CLI check by virtual ID'
$scope = @{ScopeId='group';ScopeRoot=$folder;ProjectRoot=$target.root}
Require ((& pwsh -NoProfile -NonInteractive -File "$root/scripts/bridge-scope.ps1" @scope) -eq 'allowed') 'disconnected Bridge permission'
$parent=Get-VoidAgentOwnerPolicy -RuntimeRoot $root -Path $folder
Set-VoidAgentOwnerPolicy -RuntimeRoot $root -Id group -Path $folder -ExpectedToken $parent.token -Rules @('protectRemoval') | Out-Null
$query=@{operation='policy';id='beta';path=$target.root}
$policy=Backend $query
$skill=$policy.skillOptions | Select-Object -First 1
Require ($skill -and 'protectRemoval' -in $policy.inherited) 'adapter skill list and inherited policy'
$edit=$query + @{apply=$true;token=$policy.token;rules=@('blockClaude',$skill)}
$saved=Backend $edit
Require ($skill -in $saved.own -and 'protectRemoval' -in $saved.inherited -and 'blockClaude' -in $saved.effective) 'member policy persisted with inherited restrictions'
Expect-Rejection { Backend $edit } 'Policy changed'
$other=Get-VoidAgentOwnerPolicy -RuntimeRoot $root -Path "$folder/alpha"
Require ('blockClaude' -notin $other.effective -and $skill -notin $other.effective) 'member restrictions never leak to siblings'
$PSNativeCommandUseErrorActionPreference=$false
$denied=& pwsh -NoProfile -NonInteractive -File "$root/scripts/bridge-scope.ps1" @scope
Require ($denied -eq 'denied' -and $LASTEXITCODE -ne 0) 'policy revokes Bridge on next verification'
$PSNativeCommandUseErrorActionPreference=$true
$catalog=& pwsh -NoProfile -NonInteractive -File "$root/vaw.ps1" skills list -Agent codex -RepositoryPath $target.root -ProfilesPath $profiles -BindingsPath $bindings -Json | ConvertFrom-Json
Require ($skill.Split('/')[2] -in $catalog.suppressedByPolicy.name -and $skill.Split('/')[2] -notin $catalog.skills.name) 'policy reflected in real skill discovery'
Expect-Rejection { Resolve-VoidAgentScope -Id alpha -Path $target.root -InfrastructureRoot $root } 'No unique'
Expect-Rejection { Resolve-VoidAgentScope -Path "$folder/.governance" -InfrastructureRoot $root } 'No unique'
Expect-Rejection { Invoke-VoidAgentRollback -InfrastructureRoot $root -Id group } 'stabilization hold'
Import-Module "$root/src/VoidAgent.Filesystem/VoidAgent.Filesystem.psm1"
Require ((Test-VoidAgentCapabilityFreeze -Capability workspace-deployment -RuntimeRoot $root) -and
    (Test-VoidAgentCapabilityFreeze -Capability deployment -RuntimeRoot $root) -and
    (Test-VoidAgentCapabilityFreeze -Capability worktree-closure -RuntimeRoot $root)) 'independent hold and permanent retirement'
$marker = Join-Path $root 'policies/frozen-capabilities/versioning'
[IO.Directory]::CreateDirectory((Split-Path -Parent $marker)) | Out-Null
Require (!(Test-VoidAgentCapabilityFreeze -Capability versioning -RuntimeRoot $root)) 'no implicit versioning freeze'
[IO.File]::WriteAllText($marker,'Synthetic test restriction')
Require (Test-VoidAgentCapabilityFreeze -Capability versioning -RuntimeRoot $root) 'policy marker freezes an optional capability'
Remove-Item -LiteralPath $marker
Require (!(Test-VoidAgentCapabilityFreeze -Capability versioning -RuntimeRoot $root)) 'optional capability follows its policy marker'
$dual=Join-Path $fixture 'conflicting-root'
New-Item -ItemType Directory -Path "$dual/.local","$dual/registry" | Out-Null
foreach ($dir in '.local','registry') { Copy-Item $workspace.indexPath "$dual/$dir/activations.json" }
Expect-Rejection { Get-VoidAgentLocalActivation -InfrastructureRoot $dual } 'Conflicting Registry'
$extraWorkspace=Join-Path $RepositoryFixture 'standalone-group'
$solo=New-MemberRepository $extraWorkspace 'solo'
New-MemberProfile 'solo'
Register-VoidAgentLocalActivation -Root $extraWorkspace -Id standalone-group -Type workspace -InfrastructureRoot $root | Out-Null
Register-VoidAgentLocalActivation -Root $solo -Id solo -Type project -InfrastructureRoot $root -DefinitionRoot $profiles -DefinitionId solo -WorkspaceOwnerId standalone-group | Out-Null
$member=Resolve-VoidAgentScope -InfrastructureRoot $root -Id solo -Path $solo
Require ($member.ownerId -ceq 'standalone-group' -and $member.packageOwner -ceq 'solo') 'registered membership independent of package ownership'
$outside=New-MemberRepository (Join-Path $RepositoryFixture 'other') 'outside'
Expect-Rejection { Register-VoidAgentLocalActivation -Root $outside -Id outside -Type project -InfrastructureRoot $root -WorkspaceOwnerId standalone-group } 'cannot be added'
$resolved=& pwsh -NoProfile -NonInteractive -File "$root/vaw.ps1" activation resolve beta | ConvertFrom-Json
Require ($resolved.status -eq 'resolved' -and $resolved.ownerId -eq 'group' -and !$resolved.registered) 'activation resolve preserves virtual identity'
if ($InspectNextHost) {
    if ($platformVersion -cne '0.17.0.0') { throw 'This rehearsal needs a 0.17 fixture producer.' }
    $selector = Join-Path $root 'installations/installation.json'
    Write-Json @{schemaVersion=1; activationPath=$workspace.activationPath} $selector
    $operations = [IO.Directory]::CreateDirectory("$root/operations")
    Copy-Item -LiteralPath "$source/operations/installation.ps1" -Destination $operations.FullName
    $pins = @($selector,$workspace.activationPath,$workspace.indexPath,$inventory,$bindings) + @($files.Keys)
    $before = (Get-FileHash -LiteralPath $pins).Hash -join ','
    $versionPath = Join-Path $root 'version.json'
    $original = [IO.File]::ReadAllBytes($versionPath)
    $candidate = Read-Json $versionPath
    $candidate.version = '1.0.0.0'
    try {
        Write-Json $candidate $versionPath
        $status = & pwsh -NoProfile -NonInteractive -File "$root/operations/installation.ps1" | ConvertFrom-Json
        Require ($status.status -ceq 'inspection_only' -and $status.hostVersion -ceq '1.0.0.0' -and
            $status.platformVersion -ceq $platformVersion -and $status.verifiedManifests -eq $packages.Count) 'candidate identifies the original package selection'
        $view = Backend @{operation='list'}
        $members = @($view.activations | Where-Object { $_.id -in 'group','alpha','beta' })
        Require ($view.inspectionOnly -and $view.selectedVersion -ceq $platformVersion -and $members.Count -eq 3 -and
            @($members | Where-Object status -ne 'resolved').Count -eq 0) 'Setup can inspect the original workspace and both members'
        $PSNativeCommandUseErrorActionPreference=$false
        $review = & pwsh -NoProfile -NonInteractive -File "$root/vaw.ps1" check -Id beta | ConvertFrom-Json
        $code = $LASTEXITCODE
        $PSNativeCommandUseErrorActionPreference=$true
        Require ($code -eq 10 -and $review.context.mode -ceq 'inspection_only' -and
            $review.checks.packages.status -ceq 'inventory_verified' -and $review.checks.packages.detail.files -eq $files.Count -and
            $review.checks.skills.status -ceq 'older_adapters_not_executed') 'full CLI inspection checks every file without running the pinned adapters'
        Expect-Rejection { Backend $edit } 'inspection only'
        Expect-Rejection { Set-VoidAgentOwnerPolicy -RuntimeRoot $root -Id group -Path $folder -ExpectedToken $parent.token -Rules @() } 'inspection only'
    } finally {
        [IO.File]::WriteAllBytes($versionPath,$original)
    }
    $restored = & pwsh -NoProfile -NonInteractive -File "$root/operations/installation.ps1" | ConvertFrom-Json
    Require ($restored.status -ceq 'active_installation' -and !$restored.inspectionOnly -and
        ((Get-FileHash -LiteralPath $pins).Hash -join ',') -ceq $before) 'return to the original reader preserves registry, selectors, bindings and packages'
}
'PASS stabilization fixture'
