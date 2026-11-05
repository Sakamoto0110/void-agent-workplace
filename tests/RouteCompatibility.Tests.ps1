$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
Import-Module (Join-Path $root 'src/VoidAgent.Binding/VoidAgent.Binding.psm1') -Force
Import-Module (Join-Path $root 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1') -Force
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
function Invoke-JsonCli([string]$Path, [string[]]$Arguments, [int]$ExitCode = 0) {
    $output = @(& pwsh -NoProfile -NonInteractive -File $Path @Arguments)
    Assert-True ($LASTEXITCODE -eq $ExitCode) "Unexpected CLI exit $LASTEXITCODE from '$Path': $($output -join ' ')"
    ($output -join "`n") | ConvertFrom-Json
}
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$fixture = [IO.Path]::GetFullPath((Join-Path $temp ('VAW-route-tests-' + [Guid]::NewGuid().ToString('N'))))
if (-not $fixture.StartsWith($temp + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or
    -not [IO.Path]::GetFileName($fixture).StartsWith('VAW-route-tests-', [StringComparison]::Ordinal)) { throw 'Unsafe route fixture.' }
New-Item -ItemType Directory -Path $fixture | Out-Null
try {
    $profiles = Join-Path $fixture 'profiles'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures/synthetic-profile/profiles') -Destination $profiles -Recurse
    $profilePath = Join-Path $profiles 'sample/profile.json'
    $profile = Get-Content -Raw -LiteralPath $profilePath | ConvertFrom-Json
    $profile.compatibility.requiredPaths += 'BASE.txt'
    $profile.authority | Add-Member policy 'POLICY.md'
    $profile.routes += [pscustomobject]@{id='ready'; match=@('src/**'); authority=@('READY.md')}
    $profile.routes += [pscustomobject]@{id='optional'; match=@('optional/**'); authority=@('optional/REFERENCE.md')}
    $profileText = $profile | ConvertTo-Json -Depth 12
    [IO.File]::WriteAllText($profilePath, $profileText)
    $repository = Join-Path $fixture 'repository'
    New-Item -ItemType Directory -Path $repository | Out-Null
    & git -C $repository init --initial-branch=main | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Fixture init failed.' }
    & git -C $repository remote add origin 'https://example.test/acme/sample.git'
    if ($LASTEXITCODE -ne 0) { throw 'Fixture remote failed.' }
    foreach ($name in @('PROJECT.md','BASE.txt','POLICY.md','READY.md')) {
        [IO.File]::WriteAllText((Join-Path $repository $name), "Fixture authority: $name")
    }
    $bindings = Join-Path $fixture 'bindings.json'
    $registration = @{RepositoryPath=$repository; RemoteName='origin'; ProfileId='sample'; ProfileRevision='1'; BindingsPath=$bindings; ProfilesPath=$profiles}
    Assert-Rejected { Register-VoidAgentBinding @registration } '*incompatible*optional/REFERENCE.md*'
    Assert-True (-not (Test-Path -LiteralPath $bindings)) 'Rejected full registration wrote a binding.'
    $commonArgs = @('-RepositoryPath',$repository,'-BindingsPath',$bindings)
    $sourceArgs = $commonArgs + @('-ProfilesPath',$profiles)
    $registered = Invoke-JsonCli (Join-Path $root 'scripts/register-project-binding.ps1') ($sourceArgs + @('-RemoteName','origin','-ProfileId','sample','-ProfileRevision','1','-CompatibilityScope','Common'))
    Assert-True ($registered.status -ceq 'registered' -and $registered.compatibilityScope -ceq 'common') 'Common registration did not disclose its scope.'
    $bindingHash = (Get-FileHash -LiteralPath $bindings).Hash
    $gitBefore = @(& git -C $repository status --porcelain=v1 --untracked-files=all) -join "`n"
    $resolve = @{RepositoryPath=$repository; BindingsPath=$bindings; ProfilesPath=$profiles}
    $all = Resolve-VoidAgentBinding @resolve
    Assert-True ($all.status -ceq 'profile_incompatible' -and $all.missingPaths -ccontains 'optional/REFERENCE.md') 'Default All stopped protecting route authority.'
    $common = Resolve-VoidAgentBinding @resolve -CompatibilityScope Common
    Assert-True ($common.status -ceq 'bound_scoped' -and $common.compatibility.scope -ceq 'common') 'Common incorrectly claimed full compatibility.'
    Assert-True ($common.compatibility.checkedRouteIds.Count -eq 0 -and $common.compatibility.uncheckedRouteIds.Count -eq 3) 'Common hid unchecked routes.'
    $ready = Resolve-VoidAgentBinding @resolve -CompatibilityScope Routes -RouteId @('repository','ready')
    Assert-True ($ready.status -ceq 'bound_scoped' -and $ready.compatibility.checkedRouteIds.Count -eq 2 -and $ready.compatibility.uncheckedRouteIds[0] -ceq 'optional') 'Multi-route selection included an unrelated missing route or lost scope.'
    $missing = Resolve-VoidAgentBinding @resolve -CompatibilityScope Routes -RouteId @('ready','optional')
    Assert-True ($missing.status -ceq 'profile_incompatible' -and $missing.missingPaths -ccontains 'optional/REFERENCE.md') 'A missing selected route was accepted.'
    foreach ($ids in @(@('unknown'),@('Ready'),@('ready','ready'))) {
        Assert-Rejected { Resolve-VoidAgentBinding @resolve -CompatibilityScope Routes -RouteId $ids } '*route*'
    }
    Assert-Rejected { Resolve-VoidAgentBinding @resolve -CompatibilityScope Routes } '*requires at least one*'
    Assert-Rejected { Resolve-VoidAgentBinding @resolve -CompatibilityScope Common -RouteId ready } '*only valid with Routes*'
    Assert-Rejected { Resolve-VoidAgentBinding @resolve -RouteId ready } '*only valid with Routes*'
    foreach ($name in @('BASE.txt','POLICY.md')) {
        $path = Join-Path $repository $name
        Move-Item -LiteralPath $path -Destination "$path.saved"
        try {
            foreach ($scope in @('All','Common','Routes')) {
                $argsByScope = @{CompatibilityScope=$scope}
                if ($scope -eq 'Routes') { $argsByScope.RouteId=@('ready') }
                $result = Resolve-VoidAgentBinding @resolve @argsByScope
                Assert-True ($result.status -ceq 'profile_incompatible' -and $result.missingPaths -ccontains $name) 'A common prerequisite was skipped by scoped resolution.'
            }
        }
        finally { Move-Item -LiteralPath "$path.saved" -Destination $path }
    }
    try {
        $profile.routes[-1].authority = @('../outside.md')
        $profile | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $profilePath -Encoding utf8NoBOM
        $unsafe = Resolve-VoidAgentBinding @resolve -CompatibilityScope Common
        Assert-True ($unsafe.status -ceq 'profile_incompatible' -and $unsafe.invalidPaths -ccontains '../outside.md') 'Common accepted unsafe unselected authority.'
        $duplicate = $profileText | ConvertFrom-Json
        $duplicate.routes += $duplicate.routes[0]
        $duplicate | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $profilePath -Encoding utf8NoBOM
        Assert-Rejected { Resolve-VoidAgentBinding @resolve -CompatibilityScope Common } '*duplicate route ID*'
    }
    finally { [IO.File]::WriteAllText($profilePath, $profileText) }
    $registryText = [IO.File]::ReadAllText($bindings)
    try {
        $registry = $registryText | ConvertFrom-Json
        $registry.bindings[0].profileRevision = 'stale'
        $registry | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $bindings -Encoding utf8NoBOM
        Assert-True ((Resolve-VoidAgentBinding @resolve -CompatibilityScope Common).status -ceq 'profile_revision_mismatch') 'Common skipped revision checks.'
    }
    finally { [IO.File]::WriteAllText($bindings, $registryText) }
    try {
        $wrongIdentity = $profileText | ConvertFrom-Json
        $wrongIdentity.acceptedRemoteIdentities = @('remote:example.test/another/repo')
        $wrongIdentity | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $profilePath -Encoding utf8NoBOM
        Assert-True ((Resolve-VoidAgentBinding @resolve -CompatibilityScope Common).status -ceq 'profile_remote_mismatch') 'Common skipped remote identity checks.'
    }
    finally { [IO.File]::WriteAllText($profilePath, $profileText) }

    $sourceResolver = Join-Path $root 'scripts/resolve-project-binding.ps1'
    $sourceScoped = Invoke-JsonCli $sourceResolver ($sourceArgs + @('-CompatibilityScope','Routes','-RouteId','ready'))
    Assert-True ($sourceScoped.status -ceq 'bound_scoped' -and $sourceScoped.compatibility.checkedRouteIds[0] -ceq 'ready') 'Source resolver wrapper lost selected scope.'
    $sourceFull = Invoke-JsonCli $sourceResolver $sourceArgs 8
    Assert-True ($sourceFull.status -ceq 'profile_incompatible') 'Source resolver default changed.'
    $rejectedInstall = Invoke-JsonCli (Join-Path $root 'scripts/install-profile-adapter.ps1') ($sourceArgs + @('-Adapter','codex','-DestinationRoot',(Join-Path $fixture 'rejected-install'))) 1
    Assert-True ($rejectedInstall.message -like '*profile_incompatible*' -and -not(Test-Path -LiteralPath (Join-Path $fixture 'rejected-install'))) 'Full installation bypassed route readiness.'

    foreach ($agent in @('codex','claude')) {
        $catalogArgs = $sourceArgs + @('-Agent',$agent,'-Json')
        $catalog = Invoke-JsonCli (Join-Path $root 'vaw.ps1') (@('skills','list') + $catalogArgs)
        Assert-True ($catalog.status -ceq 'catalog' -and $catalog.skills.Count -eq 8 -and $catalog.bindingCompatibility.scope -ceq 'common') 'Source discovery blocked on an unrelated route or hid binding scope.'
        $shown = Invoke-JsonCli (Join-Path $root 'vaw.ps1') (@('skills','show','sample-review') + $catalogArgs)
        Assert-True ($shown.skills[0].name -ceq 'sample-review' -and $shown.bindingCompatibility.uncheckedRouteIds -ccontains 'optional') 'Source inspection hid unchecked authority.'
        # Direct packaging has no project claim; the project-aware CLI above stays strict.
        $destination = Join-Path $fixture $agent
        Install-VoidAgentProfileAdapter -ProfilePath $profilePath -Adapter $agent -DestinationRoot $destination | Out-Null
        $installedResolver = Join-Path $destination 'project-binding/scripts/resolve-project-binding.ps1'
        $installed = Invoke-JsonCli $installedResolver ($commonArgs + @('-CompatibilityScope','Common'))
        Assert-True ($installed.status -ceq 'bound_scoped' -and $installed.compatibility.uncheckedRouteIds.Count -eq 3) 'Installed wrapper lost common scope.'
        $selected = Invoke-JsonCli $installedResolver ($commonArgs + @('-CompatibilityScope','Routes','-RouteId','optional')) 8
        Assert-True ($selected.status -ceq 'profile_incompatible') 'Installed wrapper accepted missing selected authority.'
        $installedFull = Invoke-JsonCli $installedResolver $commonArgs 8
        Assert-True ($installedFull.status -ceq 'profile_incompatible') 'Installed default lost full compatibility.'
        $entry = Join-Path $destination 'project-binding/vaw.ps1'
        $installedCatalog = Invoke-JsonCli $entry (@('skills','list') + $commonArgs + @('-Json'))
        Assert-True ($installedCatalog.skills.Count -eq 8 -and $installedCatalog.bindingCompatibility.scope -ceq 'common') 'Installed catalog did not use common binding.'
        $textArgs = @('skills','list') + $commonArgs
        $text = @(& pwsh -NoProfile -NonInteractive -File $entry @textArgs) -join "`n"
        Assert-True ($LASTEXITCODE -eq 0 -and $text -like '*common requirements only*') 'Text catalog concealed the limited binding check.'
        $newRegistry = Join-Path $fixture "$agent-bindings.json"
        $installedRegistration = Invoke-JsonCli (Join-Path $destination 'project-binding/scripts/register-project-binding.ps1') @('-RepositoryPath',$repository,'-BindingsPath',$newRegistry,'-RemoteName','origin','-ProfileId','sample','-ProfileRevision','1','-CompatibilityScope','Common')
        Assert-True ($installedRegistration.status -ceq 'registered' -and $installedRegistration.compatibilityScope -ceq 'common') 'Installed common registration failed.'
    }
    Assert-True ((Get-FileHash -LiteralPath $bindings).Hash -ceq $bindingHash) 'Resolution/catalog changed the original binding.'
    Assert-True ((@(& git -C $repository status --porcelain=v1 --untracked-files=all) -join "`n") -ceq $gitBefore) 'Resolution/catalog changed repository membership.'
    $optionalDirectory = Join-Path $repository 'optional'
    New-Item -ItemType Directory -Path $optionalDirectory | Out-Null
    [IO.File]::WriteAllText((Join-Path $optionalDirectory 'REFERENCE.md'), 'Restored route authority.')
    $restored = Resolve-VoidAgentBinding @resolve
    Assert-True ($restored.status -ceq 'bound' -and $restored.compatibility.scope -ceq 'all' -and $restored.compatibility.uncheckedRouteIds.Count -eq 0) 'Restoring all requirements did not restore full compatibility.'
    Write-Output "PASS: $script:assertions route compatibility assertions"
}
finally {
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
